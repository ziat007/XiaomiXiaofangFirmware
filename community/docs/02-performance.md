# 02 - Performance: what limits this camera, and what actually helps

Measured on an iSC5 (SN98660AFG, ARM926EJ-S @ 402 MHz, 36 MB RAM, RTL8188ETV).

## Summary

**The camera cannot deliver smooth H.264.** Its encoder really does produce
20 fps, but the RTSP/H.264 sender discards roughly 40 % of those frames before
they reach a client. Meanwhile the MJPEG pipeline delivers a genuine 20 fps.

So the fast setup is inverted from what you would expect: **take MJPEG off the
camera and transcode to H.264 once on a server.** That is a few percent of one
CPU core and gives every viewer ~20 fps. See `examples/go2rtc/`.

## The numbers

| Measurement | Result |
|---|---|
| `isp_fps.conf` setting | `isp_fps 20` |
| Stream config (`asic_sources.xml`) | video1 1280x720 h264 25 fps · video2 640x480 h264 25 fps · video3 640x480 mjpeg 25 fps |
| **Encoder's own report** (`/tmp/sp.log`) | `device: 640x480 Real fps = 20, bitrate = 1831 Kbps` — every path claims **20 fps** |
| **Delivered stream2 (H.264), one consumer** | **~10 fps** (146 RTP packets in 15 s; a second run measured 244 frames in 20 s = 12.2 fps) |
| Delivered stream2, 2–3 consumers | ~4–7 fps |
| **Delivered stream3 (MJPEG), one consumer** | **20 fps**, 2.1 Mbit/s, ~13 KB/frame |
| **Server-side transcode of stream3 → H.264** | **17–20 fps**, 8 % of one CPU core, 30 MB RAM (2 concurrent viewers: 20.2 and 17.4 fps) |
| CPU while streaming | `sonix-proj` ~21 %, `isp` ~7 %, **58 % idle** |
| WiFi | 2.412 GHz, 72.2 Mbit/s PHY, link quality ~52/100 |
| Camera load average during server transcode | **0.07** |

Two conclusions:

1. The CPU is not saturated and the radio is not bandwidth-bound.
2. The frame loss happens **after** encoding, inside the camera's RTSP sender,
   and no exposed setting moves it.

## The fix: MJPEG off the camera, H.264 on the server

```yaml
# go2rtc stream definition
xiaofang: "ffmpeg:rtsp://CAMERA_IP:554/media/stream3#video=h264#audio=pcmu"
```

go2rtc spawns one ffmpeg per stream and fans the result out to every consumer,
so the cost does not grow with viewer count. Verified with two simultaneous RTSP
readers: 20.2 fps and 17.4 fps, one transcode running.

`#audio=pcmu` matters: the camera's MJPEG profile carries G.726 audio, which
WebRTC cannot use. µ-law is 8 kHz mono, matches the camera's audio, and costs
almost nothing. Use `#audio=opus` if you prefer Opus.

## What helps, in order of impact

1. **Transcode MJPEG server-side** (above). This is the only change that
   actually raises the delivered frame rate.
2. **Use WebRTC or RTSP, not HLS.** HLS adds 6–20 s of latency because it
   segments the stream; WebRTC is sub-second.
3. **Do not pull the same stream twice.** Every extra RTSP/WebRTC consumer on the
   *native* camera stream costs frames. With the transcode this stops mattering,
   because the camera only ever sees one consumer (the server).
4. **Pick a clean 2.4 GHz channel.** The radio is 2.4 GHz only, 1x1, 20 MHz. A
   link quality around 50/100 costs frames; moving the camera or the AP helps
   more than any config tweak.
5. **`stream1` (720p) is broken and wasted.** See `03-rtsp-streams.md` — the
   encoder emits an invalid SPS, so nothing can decode it, yet the pipeline still
   runs it. **There is no way to switch it off:** `disabled="1"` on `video1`
   segfaults `sonix-proj`, and so does every resolution or codec change. The
   three encoders are fixed.

## What does NOT help (all tested)

| Change | Result |
|---|---|
| UDP instead of TCP transport | 12.2 vs 12.15 fps — no difference |
| video2 `<fps>` 25 → 40 | 12.45 fps — the field is best-effort |
| video2 `<bitrate>` 614 k → 2.5 M | 12.05 fps — rate control is not the limiter |
| video2 `<res>` 640x480 → 320x240 | 12.3 fps — resolution is not the limiter |
| video1 `<res>` 1280x720 → 720x480 | 12.2 fps — video1 does not steal throughput |
| video2 `<buf_cnt>` 2 → 8 | **segfault** — must stay 2 |
| `disabled="1"` on video1 | **segfault** |
| Lowering `<fps>` below the sensor rate | sensor is capped at `isp_fps 20` anyway |

## Measuring correctly

`ffmpeg -f null -` **undercounts**: its null muxer drops frames carrying
duplicate DTS, so the `frame=` counter lies. Count packets instead:

```sh
ffmpeg -rtsp_transport tcp -i rtsp://CAMERA_IP:554/media/stream2 \
       -t 15 -c copy -vsync 0 -y /tmp/test.mkv
ffprobe -v error -count_packets -select_streams v:0 \
        -show_entries stream=nb_read_packets -of csv=p=0 /tmp/test.mkv
```

## Reducing snapshot/MJPEG size

`/etc/web/quality_level.conf` ships with `MjpegQualityLevel 25 30 40 60 200`.
At the top setting a single 640x480 JPEG can reach ~1.1 MB, which is painful
over WiFi and pointless for thumbnails. Lowering it to the `40`–`60` band gives
~60–80 KB frames with little visible difference:

```
MjpegQualityLevel 25 30 40 60 120
```

Note this affects the MJPEG stream and therefore the transcode input — a lower
level also cuts the bandwidth the camera has to push.

## Boot time

`rc.local` starts `sonix-proj`, `boa`, telnetd and friends, then the WiFi block
waits `sleep 10` for association plus DHCP. Expect the camera to be reachable
~35–45 s after power-on. This is normal, not a fault.
