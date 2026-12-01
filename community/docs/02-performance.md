# 02 - Performance: what limits this camera, and what actually helps

Measured on an iSC5 (SN98660AFG, ARM926EJ-S @ 402 MHz, 36 MB RAM, RTL8188ETV).

## The numbers

| Measurement | Result |
|---|---|
| `isp_fps.conf` setting | `isp_fps 20` |
| Stream config (`asic_sources.xml`) | video1 1280x720 h264 25 fps · video2 640x480 h264 25 fps · video3 640x480 mjpeg 25 fps |
| **Delivered rate, stream2, no other consumer** | **~10 fps** (145 frames in 15 s; the `fps=` ffmpeg prints is its decode speed, not the arrival rate) |
| Delivered rate, stream2, with 2–3 other consumers (WebRTC tab + MJPEG tab + snapshot poll) | ~4–7 fps |
| CPU while streaming | `sonix-proj` ~21 %, `isp` ~7 %, **58 % idle** |
| WiFi | 2.412 GHz, 72.2 Mbit/s PHY, link quality ~52/100 |

The important conclusion: **the CPU is not saturated and the link is not
bandwidth-bound.** The bottleneck is the shared video pipeline — the SoC runs
three encoders (720p H.264 + 640x480 H.264 + 640x480 MJPEG) off one sensor, and
every extra consumer steals frames from the others.

## What helps, in order of impact

1. **Use one consumer at a time.** Closing two extra browser tabs took the same
   stream from ~7 fps to ~13 fps. Do not leave a live view open on a dashboard
   "just in case", and never poll a snapshot endpoint every second.
2. **Never stream `stream3` (MJPEG) unless you need it.** It is a third encoder
   on the same silicon. `stream2` (H.264) is cheaper and smaller.
3. **Use WebRTC or RTSP, not HLS.** HLS adds 6–20 s of latency because it
   segments the stream; WebRTC is sub-second. go2rtc exposes all three from one
   place (`examples/go2rtc/`).
4. **Do not pull the same stream twice.** A camera tab in go2rtc *and* a VLC
   window *and* an RTSP recorder each count as separate consumers.
5. **`stream1` (720p) is broken and wasted.** See `03-rtsp-streams.md` — the
   encoder emits an invalid SPS, so nothing can decode it, yet the pipeline still
   runs it. **There is no way to switch it off:** setting `disabled="1"` on the
   `video1` source in `/etc/sonix/asic_sources.xml` segfaults `sonix-proj`
   (tested), and so does every resolution or codec change. The three encoders are
   fixed; the only lever is how many consumers you attach to them.
6. **Pick a clean 2.4 GHz channel.** The radio is 2.4 GHz only, 1x1, 20 MHz. A
   link quality around 50/100 with retries costs frames; moving the camera or the
   AP helps more than any config tweak.

## What does NOT help

* Lowering `<fps>` in `asic_sources.xml`. The sensor is capped at `isp_fps 20`
  and the delivered rate is limited by pipeline scheduling, not by the requested
  value.
* Raising the bitrate. 614 kbit/s at 640x480 is already generous for the
  delivered frame rate.
* Adding RAM-hungry services. The box has 36 MB total, ~12 MB free, no swap.

## Reducing snapshot/MJPEG size

`/etc/web/quality_level.conf` ships with `MjpegQualityLevel 25 30 40 60 200`.
At the top setting a single 640x480 JPEG is ~1.1 MB, which is painful over WiFi
and pointless for thumbnails. Lowering it to the `40`–`60` band gives ~60–80 KB
frames with little visible difference:

```
MjpegQualityLevel 25 30 40 60 120
```

## Boot time

`rc.local` starts `sonix-proj`, `boa`, telnetd and friends, then the WiFi block
waits `sleep 10` for association plus DHCP. Expect the camera to be reachable
~35–45 s after power-on. This is normal, not a fault.
