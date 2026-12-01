# 03 - RTSP streams: which ones work, and why 720p never will

## The three endpoints

`/etc/sonix/profiles.xml` maps `media/streamN` to the sources in
`/etc/sonix/asic_sources.xml`:

| URL | Source | Format | Status |
|---|---|---|---|
| `rtsp://<ip>:554/media/stream2` | video2 + audio2 | H.264 640x480 + PCM a-law | **works** — use this |
| `rtsp://<ip>:554/media/stream3` | video3 + audio3 | MJPEG 640x480 @ 20 fps + G.726 | works, expensive (third encoder) |
| `rtsp://<ip>:554/media/stream1` | video1 + audio1 | H.264 1280x720 | **broken — undecodable** |

Only those three paths exist. `/99.3gp`, `/media/stream-h264-g711` and
`/media/stream-mjpeg-g711` (all referenced in the shipped web UI) return
`404 Content Not Found`.

## Why stream1 is broken

The SDP looks like this:

```
a=rtpmap:96 H264/90000
a=fmtp:96 packetization-mode=1;profile-level-id=000042;
             sprop-parameter-sets=Z2RAKawsqAU=,aO44gA==
```

`Z2RAKawsqAU=` decodes to **8 bytes** of SPS. A valid 720p High-profile SPS needs
roughly 24. Clients report:

```
[h264] height overflow
[h264] non-existing PPS 0 referenced
[h264] decode_slice_header error
```

The camera's own encoder log proves where it comes from — `sonix-proj` prints
during 720p start-up:

```
0x680xee0x380x80
aO44gA==
8
snapshot res is 1280x720
```

So the **encoder** generates the truncated parameter set; it is not a bug in the
SDP builder that a client could work around.

## What was tried (all failed)

| Change to `video1` | Result |
|---|---|
| `res` 1280x720 → 960x540 | `sonix-proj` **segfaults** |
| `res` 1280x720 → 640x480 | **segfaults** (duplicate of video2) |
| `<format>h264` → `mjpeg`, keep 1280x720 | **segfaults** |
| `disabled="1"` on the video1 source | **segfaults** — the pipeline needs all three sources |
| Restore original | fine |

Only resolutions present in the firmware's fixed encoder table are accepted, and
the 720p entry itself produces a corrupt SPS. **640x480 is the ceiling of this
build.** Treat 720p as permanently unavailable unless someone replaces the
encoder.

## Experiment procedure (and how to undo it)

`rc.local` runs `cp -f /etc/sonix/* /tmp/` before starting `sonix-proj`, so the
running process reads the XML from `/tmp`, not `/etc`:

```sh
cp -p /etc/sonix/asic_sources.xml /etc/sonix/asic_sources.xml.orig   # once
# ...edit /etc/sonix/asic_sources.xml...
rm -f /tmp/asic_sources.xml /tmp/sources.conf
cp -f /etc/sonix/* /tmp/
start-stop-daemon -S -b -x /bin/sh -- -c "/bin/sonix-proj > /tmp/sp.log 2>&1"
sleep 8
ps | grep "[s]onix-proj" || echo CRASHED
```

Restore:

```sh
cp -f /etc/sonix/asic_sources.xml.orig /etc/sonix/asic_sources.xml
rm -f /tmp/asic_sources.xml /tmp/sources.conf
cp -f /etc/sonix/* /tmp/
start-stop-daemon -S -b -x /bin/sh -- -c "/bin/sonix-proj > /tmp/sp.log 2>&1"
```

`ps` must show `[s]onix-proj` — if it says `CRASHED`, restore immediately.
Telnet/WebAdmin stay up regardless because they are separate processes.

## `disabled="1"` on video1 — tested, crashes

`video1` carries `disabled="0"`. Setting it to `disabled="1"` was expected to stop
the 720p encoder from being instantiated at all and free cycles for `stream2`.
**It segfaults `sonix-proj` instead** (`ps` shows nothing after the restart, telnet
and WebAdmin stay up because they are separate processes). The encoder pipeline
requires all three sources to be present, so switching one off is not an option.

## Quick test commands

```sh
ffprobe -rtsp_transport tcp -v error \
        -show_entries stream=codec_name,width,height,avg_frame_rate \
        rtsp://<ip>:554/media/stream2

# real delivered frame rate over 10 s
ffmpeg -rtsp_transport tcp -v error -stats -i rtsp://<ip>:554/media/stream2 \
       -t 10 -f null -
```
