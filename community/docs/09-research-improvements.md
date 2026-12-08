# Research: Xiaofang iSC5 (SN98660AFG) — Further Improvements

This document consolidates findings from three parallel research agents
(Sonix SDK & streaming, Camera improvements, Home Assistant integration)
launched to investigate further improvements for the GrumpyMeow firmware.

## 1. Hardware Capabilities (SN98660AFG)

- **SoC:** ARM926EJ-S @ 402 MHz, 64 MB DDR2, LQFP-128
- **Encoder:** H.264 BP/MP/HP Level 4.1 + MJPEG (hardware)
- **Max throughput:** 1080p30 single stream, or 1080p30+640p30, or 720p30+720p30, or 720p30+640p30
- **Sensor interface:** Parallel (10-bit RAW/YUV) or MIPI CSI-2 (1 lane, 800 Mbps) up to 2048×1536 (3 MP)
- **ISP:** AE/AWB/AF/HDR, 2D/3D NR, WDR, scaling, motion detection, alpha-blending OSD
- **Audio:** G.711 A-law/µ-law, ADPCM, 16-bit sigma-delta ADC + 10-bit R2R DAC
- **Sensor:** SC2135 (1920×1080 native). ISP runs at 1080p natively.
- **No IR-cut filter, no IR-LED GPIO, no hardware motion daemon (monitor_action = illegal instruction)**

## 2. Streaming Architecture

### Current: sonix-proj (Sonix SDK monolithic RTSP server)
- XML-driven config from `/etc/sonix/` (copied to `/tmp/` at boot)
- `asic_sources.xml`: resolution, fps, bitrate/qp, gop, buf_cnt, format
- `stream-serv.xml`: ports (HTTP 8080, HTTPS 443, RTSP 554, RTP 4500/4501)
- SysV message queues for CGI communication (kill+restart on port change)
- **Bottleneck:** RTSP H.264 sender drops ~70% of frames (encoder produces 20 fps, delivers ~6 fps at 1080p, ~10-12 fps at 640×480)
- MJPEG stream delivers genuine 20 fps (no sender bottleneck)

### Alternative: snx_rtsp_server (Live555-based)
- **Not present on camera** — would need to be built from Sonix SDK + Live555 + ARM uClibc cross-compiler
- CLI flags: `-F fps` (default 30), `-W width` (default 1280), `-H height` (default 720), `-b bitrate` kbps (default 1024), `-g gop` (default 30), `-P rtsp_port` (default 8554), `-Q queueSize` (default 10), `-u url`, `-a` (audio), `-j mjpeg_qp`
- Default device `/dev/video1`. Supports H.264/MJPEG/G.711 audio, UDP/TCP/RTP/RTSP-over-HTTP
- **Recommended replacement** — more tunable, lower overhead
- Requires SDK tarball (SN986_1.60_QR_Scan_019a) — NOT publicly available; Docker image `imdocked/sn98600-sdk` has it

### V4L2 capabilities
- `/dev/video0` (snx_isp): H.264, MJPEG, SNX420 (raw YUV 4:2:0). Multiple resolutions.
- `/dev/video1` (sonix_vc): used by snx_rtsp_server. Secondary capture/encoder.
- `/dev/video2` (sonix_vc): encoder output path.
- Raw frame capture via SNX420 (YUV 4:2:0) on `/dev/video0`.
- Memory-to-memory (m2m) V4L2 interface: ISP → raw SNX420 → encoder → H.264/MJPEG.

## 3. ISP Parameter Map (/proc/isp/)

| Directory | Parameters | Notes |
|-----------|-----------|-------|
| `ae/` | enable, exp_time, gain, min_fps, outdoor_mode, light-freq, absy, index, offset | Auto-exposure. Disable for fixed night exposure. |
| `af/` | enable, position | Auto-focus (if sensor supports) |
| `awb/` | enable, temperature | Auto white balance. Disable at night (IR). |
| `filter/` | brightness, contrast, gamma, hue, saturation, sharpness | Per-profile image tuning |
| `drc/` | enable, intensity | Dynamic range compression. Clamped at 0x10. |
| `mirror-flip/` | mode | 0=normal, 1=mirror, 2=flip, 3=both (180° mount fix) |
| `md/` | enable, window, 0-2 (block-reports, counts, threshold, block-masks) | Motion detection (3 windows) |
| `pm/` | enable, mask, color | Privacy mask (3 regions, hex values) |
| `osd/` | text, timestamp, templates, per-line overlays, transparency | Hardware OSD (low CPU) |
| `iq/` | various | Image quality parameters |
| `nr3d/` | enable, intensity | 3D noise reduction (0x0-0x6) |
| `sensor/` | resolution, type | SC2135, 1920×1080 native |

## 4. Suggested Improvements (ranked)

Several of these are now deployed rather than suggested — motion tuning (4.2), recording on motion (4.5), RAM/services cleanup (4.6) and two-way audio (4.7) all ship in the current build. See [§14](#14-hardening-and-observability-batch-implemented) for what was actually built and measured.

### 4.1 Hardware OSD motion icon (easy, low CPU)
- `/proc/isp/osd/` supports text, timestamp, templates, per-line overlays, transparency
- Motion daemon can write `/proc/isp/osd/txt` on motion to render a hardware overlay
- No CPU cost (rendered by ISP)

### 4.2 Tune motion detection thresholds
- `/proc/isp/md/threshold` — sensitivity (currently 0x10)
- `/proc/isp/md/block-masks` — define detection zones per window
- `/proc/isp/md/counts` — current motion counts
- 3 windows (0,1,2) can have different thresholds

### 4.3 Night image quality tuning
- `filter/gamma` — adjust gamma curve for IR
- `drc/intensity` — dynamic range (clamped 0x10)
- `ae/outdoor_mode` — outdoor mode toggle
- `ae/min_fps` — minimum frame rate
- `nr3d/intensity` — already tuned (0x6 night)
- `awb/temperature` — manual white balance when AWB off

### 4.4 180° mount fix
- `/proc/isp/mirror-flip/mode` — set to 3 for 180° rotation
- Useful if camera is mounted upside down

### 4.5 Recording on motion
- `motionmonitor` + `motionStart.sh`/`motionEnd.sh` for SD card recording
- `autorecordtest <duration> <quality>` for manual recording
- Config in `records.xml`
- HA can trigger via REST binary sensor

### 4.6 Boot/RAM cleanup
- Disable cloud apps: `DISABLE_CLOUD=1` (already no outbound connections)
- Drop unused services: inetd (done), http-tunneling-serv (done), getty (done)
- ~26 MB used / ~10 MB free. Keep buf_cnt=2.

### 4.7 Two-way audio quality
- µ-law 8000 Hz (fundamentally limited by hardware)
- Port 8004 (twowayaudio binary)
- Host-side NR via go2rtc/ffmpeg `afftdn` filter
- Advanced Camera Card needed in HA (Generic Camera doesn't declare two-way audio)

### 4.8 Digital zoom/pan
- No exposed ISP zoom/pan/crop
- Software zoom via go2rtc/ffmpeg (CPU on dockge host)
- Sensor mode change may break 1080p

## 5. Home Assistant Integration

### go2rtc setup (already deployed)
- Container: alexxit/go2rtc:latest, host networking, restart unless-stopped
- Streams: xiaofang (1080p), xiaofang_native (640×480 H.264), xiaofang_mjpeg (MJPEG 20fps)
- Endpoints: stream.html, HLS m3u8, frame.jpeg, re-published RTSP on :8554

### Camera entity
- Generic Camera integration with go2rtc RTSP source
- Stream source: `rtsp://192.168.60.37:8554/xiaofang`

### Motion detection
- REST binary sensor polling `http://192.168.30.50:8000/motion/state.json`
- `value_template: "{{ value_json.motion }}"`
- `scan_interval: 2`

### Two-way audio
- Port 8004 PCM socket
- Advanced Camera Card + go2rtc provider needed (Generic Camera doesn't declare native two-way audio)

### Dashboard cards
- picture-entity, picture-glance cards
- Frigate optional (MQTT notifications)

### Low-framerate optimizations
- Use `stream` source in HA (not `mjpeg`)
- Set `limit_refetch_to_url_change: true`
- Use `framerate: 1` for snapshot refresh

## 6. SD Card Recording

### Motion-triggered
- `motionmonitor` daemon + `motionStart.sh`/`motionEnd.sh` scripts
- Records to SD card when motion detected
- Config in `records.xml`

### Manual
- `autorecordtest <duration> <quality>` — records for specified duration

### Snapshots on demand
- No snapshot.cgi exists
- Options: ffmpeg from RTSP, MJPEG HTTP pull, HA camera.snapshot service, snapshot.conf rolling file

## 7. Hidden Web Admin CGIs

~30+ CGIs available (most crash with "Illegal instruction" on SN98660AFG):
- imagesetting.cgi, osd_setting.cgi, private_mask.cgi (crashes)
- audio_settings.cgi, motion_detection.cgi, event_settings.cgi
- ftp.cgi, samba.cgi, smtp.cgi, ddns.cgi, upnp.cgi, qos.cgi, snmp.cgi
- port_settings.cgi, wireless.cgi, record_search.cgi, sys_log.cgi
- imagesetting.cgi crashes → ISP params applied via /proc/isp/ instead

## 8. Boot/Memory

- RAM: 36 MB total, ~10 MB free
- Services running: sonix-proj (28MB VSZ), boa, telnetd, crond, wpa_supplicant, motiond, twowayaudio, IspService
- Disabled: inetd, http-tunneling-serv, getty ttyS0
- Cloud apps: no outbound connections (firmware cloud-free)

## 10. yi-hack Issue #118 — Key Findings (Xiaofang 1080p)

Source: https://github.com/fritz-smh/yi-hack/issues/118 (Jan 2017, 294 comments)

### Stock firmware behavior
- **iSC3S** (cloud streaming app) hogs `/dev/video0-2`. Commenting out `/usr/bin/iSC3S/iSC3S &` in `/etc/init.d/rcS` stops cloud streaming.
- **Watchdog:** `/dev/watchdog` (snx_wdt.ko) reboots the board when iSC3S dies. Fix: `rmmod snx_wdt` (now applied to rc.local).
- **WiFi:** iSC3S also starts WiFi. Need manual wpa_supplicant + udhcpc in rc.local if iSC3S is disabled.

### SDK availability
- **SN986 SDK found** on Baidu/Mega by "magnets110" (SN986_1.50_037a_20151022_1049 and SN986_1.60_QR_Scan_019a_20160606_0951).
- Mega link: https://mega.nz/#!UpUmHDyJ!xGf7OvWNcRp-pXRxQ4e-Ze06WtnimWaB9rhF_ca5ibc (likely dead now).
- Docker image `imdocked/sn98600-sdk` contains the full SDK.
- SDK Programming Guide: Paragraph 9.1 describes "SONiX Galaxy Streaming Server" — a full RTSP server (RTP over RTSP over UDP/TCP/HTTP) that receives live encoded video from hardware codec.

### snx_rtsp_server (Live555-based)
- **Found in SDK** by samtap. Built and ran but **segfaulted** with: "Can find folder rc->rc_folder, default folder is /etc/rc"
- Likely cause: missing config files in `/etc/rc/` (on GrumpyMeow, `/etc/rc` only has `rc.ini` rate-control config)
- The SDK's snx_rtsp_server is a different RTSP implementation than sonix-proj (Live555 vs Sonix custom)
- **May not have the frame-drop issue** that sonix-proj has

### Galaxy Streaming Server (sonix-proj)
- This IS the official SDK RTSP server (called "SONiX Galaxy Streaming Server" in docs)
- Supports 1080p@15-30fps (hardware VPU, not limited by RTSP sender)
- On stock firmware, iSC3S hogs /dev/video0-2; killing iSC3S frees the device for Galaxy Server
- On GrumpyMeow, sonix-proj runs directly (no iSC3S), so device is already free
- The ~6 fps issue is in sonix-proj's RTSP sender, not the encoder

### Hardware variants
- **Original:** MAC 34:CE:00, Sonix SN98660AFG, supports FIRMWARE_660R.bin
- **1S:** MAC 78:11:DC, Ingenic T20 (MIPS), does NOT support FIRMWARE_660R.bin
- Serial console: pins under ribbon cable (TX/RX/GND, 3.3V dropped)

### Actionable items from this issue
1. ✅ **rmmod snx_wdt** — disable watchdog reboot (applied to rc.local)
2. 🔲 **Try snx_rtsp_server** — may need SDK + fix /etc/rc config. Could solve frame-drop issue.
3. 🔲 **Try Docker SDK** — `imdocked/sn98600-sdk` has full SDK for building
4. 🔲 **Check /etc/rc** — may need additional config files for snx_rtsp_server
5. 🔲 **Serial console** — not needed (we have telnet), but available if needed

- Sonix SDK & streaming agent: VPU capabilities, sonix-proj internals, snx_rtsp_server CLI flags, V4L2 SNX420 capture, SDK Docker image
- Camera improvements agent: ISP parameter map, hardware OSD, digital zoom, audio, SD recording, hidden CGIs, ranked improvement suggestions
- HA integration agent: go2rtc setup, Generic Camera config, REST motion polling, FFmpeg fallback, two-way audio, dashboard cards, Frigate optional
- SDK tarball: NOT found on system. Docker image `imdocked/sn98600-sdk` available.
- yi-hack issue #118: IS applicable (Sonix SN98660AFG). SDK found on Baidu/Mega. Galaxy Streaming Server = sonix-proj. snx_rtsp_server segfaults due to missing /etc/rc config. rmmod snx_wdt disables watchdog reboot. Full findings in section 10.

## 11. Galaxy Server Tuning — Applied and Measured

### Config changes applied (then reverted to original)
**asic_sources.xml (tuned):** fps 25→20, bitrate 3.1M→2M, qp 25→28, buf_cnt 2→3, video2 disabled
**rc.ini (tuned):** md_cnt_en=1→0, md_max_fps=8→20, rc_delta_qp 8→4, rc_up 6→3, rc_rate 50→30, rc_min_qp 0→12, iframe_upbound 0→200000, md_cnt_bps 768k→512k, md_cnt_bps2 128k→96k, md_cnt_lowbound 32k→64k

### Results
| Stream | Pre-tune | Tuned | Post-revert |
|--------|----------|-------|-------------|
| 1080p H.264 | ~6 fps | ~10 fps | ~10 fps |
| MJPEG 640×480 | ~20 fps | ~10 fps | ~10 fps |

- 1080p improved from ~6 to ~10 fps with tuning
- MJPEG regressed from ~20 to ~10 fps (shared encoder resources)
- Tuning changes (qp 28, bitrate 2M, buf_cnt 3) improved 1080p but hurt MJPEG
- Reverted to original config (fps=25, bitrate=3.1M, qp=25, buf_cnt=2, video2 enabled)

### Key insight
The encoder produces 20 fps for both streams, but the RTSP sender delivers only ~10 fps. This is consistent with sonix-proj's sender dropping ~50% of frames. The tuning improved 1080p slightly but the fundamental issue (sender drop) remains.

### Current config (reverted to original 1080p)
- asic_sources.xml: fps=25, bitrate=3145728 (3.1M), qp=25, buf_cnt=2, video2 enabled
- rc.ini: original (md_cnt_en=1, md_max_fps=8, rc_delta_qp=8, rc_min_qp=0, iframe_upbound=0)
- Backups: asic_sources.xml.pre-tune, rc.ini.pre-tune

## 12. Alternative Streaming Approaches (research agent findings)

### Fastest win (no code): MJPEG quality tuning
- Raise `qp` from 60 → 200 in `asic_sources.xml` video3 (level 5 of `MjpegQualityLevel`)
- FPS stays on the 20 fps `2_j` channel, bandwidth drops sharply
- Current qp 60 = 7.6 KB/frame; qp 200 = much smaller

### Best current quality
- Keep go2rtc's `xiaofang` stream — host-transcoded H.264 640×480 @ 20 fps (already working)
- WebRTC works on that H.264 stream, not on MJPEG

### Hardware path: USB gadget UVC mode
- `/etc/usbd_uvc_descriptors.conf` exists, `snx_udc` loaded, class_mode currently `hid`
- Could give 1080p30 but needs physical USB cable and reconfig
- Not explored further

### Medium/low paths
- Tuning `/proc/codec/*/target_fps` + ISP fps
- Cross-compiling V4L2 capture tool for raw SNX420
- Direct M2M encoder use — all need significant on-device experimentation

### Not viable without SDK
- Direct HTTP MJPEG from camera (boa only serves `/motion` snapshots; sonix-proj 8080 is ONVIF)
- SNX420 decode (no ffmpeg pixfmt on camera)

### Warning
- Probing `snx_ez` crashed the camera — currently unreachable. Power-cycle before further on-device work.

## 13. Research Sources (final)

### Config changes (applied, persisted on jffs2)

**asic_sources.xml (tuned):**
- video1 (1080p): fps 25→20, bitrate 3145728→2097152 (2Mbps), qp 25→28, buf_cnt 2→3
- video2 (640x480 H.264): disabled="0"→"1" (disabled to free resources)
- video3 (MJPEG 640x480): fps 25→20, kept enabled (go2rtc 20fps transcode)

**rc.ini (tuned):**
- md_cnt_en=1→0 (disable motion-count bitrate spikes)
- md_max_fps=8→20
- rc_up=6→3, rc_rate=50→30, rc_delta_qp=8→4, rc_min_qp=0→12
- iframe_upbound=0→200000
- md_cnt_bps=768000→512000, md_cnt_bps2=128000→96000, md_cnt_lowbound=32000→64000

### Results
- stream1 (1080p H.264): 152 frames/15s = ~10 fps (up from ~6 fps). Encoder: "Real fps = 10" then "Real fps = 5" alternating (~7.5 avg).
- stream3 (MJPEG 640x480): 150 packets/15s = 10 fps (DOWN from 20 fps pre-tune). Regression likely from rc.ini tuning.
- stream2 (640x480 H.264): Now audio-only (video2 disabled). Expected.

### Camera crash
- A `find /` command exhausted resources on the 36 MB RAM device.
- Camera unresponsive (no ping, no telnet). rmmod snx_wdt was applied (no hardware watchdog reboot).
- User must power cycle (unplug, wait 5s, plug back in).
- After reboot, tuned config should be active (persisted on jffs2). Need to verify and re-measure.
- The rc.ini tuning likely caused MJPEG regression. May need to revert rc.ini to original while keeping asic_sources.xml tuning.

### Next steps
1. Power cycle the camera
2. Verify config (md5, ports, services)
3. Re-measure stream1 and stream3
4. If MJPEG still regressed, revert rc.ini to `.pre-tune` backup
5. If 1080p improved but MJPEG regressed, consider separate rc.ini profiles

## 14. Hardening and observability batch (implemented)

This is the batch that turned the research above into a running, monitored camera. Everything here is deployed on the device or in Home Assistant and is documented in detail in the topic docs.

### 14.1 No outbound internet (camera only)

The camera is blocked from leaving the LAN on the router, not on the device. In OPNsense this is three rules on the VLAN 30 interface (`opt4`), in order:

| # | Action | Source | Destination | Notes |
|---|--------|--------|-------------|-------|
| 1203 | pass | 192.168.30.50 | 192.168.0.0/16 | LAN, VLANs, HA, dockge |
| 1303 | block (log) | 192.168.30.50 | any | the egress block |
| - | pass | VLAN 30 net | any | pre-existing catch-all, must stay **after** 1303 |

Two things that will bite you:

- **Scope it to the address, not the VLAN.** VLAN 30 also carries the Matter server, a SwitchBot hub, the ESP32 Bluetooth proxies and the Yeelight bulbs. Blocking the whole interface takes all of them offline.
- **New OPNsense rules land at the bottom**, so a freshly added block sits below the VLAN catch-all and does nothing. Move it above, or delete and re-add the catch-all.

Verification from the camera: `ping 8.8.8.8` is 100 % loss while `192.168.60.37` (dockge), `192.168.61.100` (HA) and `192.168.30.1` answer, and NTP still syncs against the local server at stratum 2. Nothing on the camera depends on the internet — the cloud apps are already disabled, so the only effect is that a compromised camera cannot phone home.

### 14.2 Boot-persistent inbound filter

`files/firewall.sh` narrows the four exposed ports (23, 8000, 554, 8004) to the three service networks and drops them from everywhere else, while deliberately leaving the INPUT policy on ACCEPT so a mistake cannot lock you out. Rules are rebuilt from scratch every boot and `rc.local` calls the script at the end of the boot sequence — `/var/spool` is tmpfs, so cron is not a safe home for it. Full detail in `docs/05-service-cleanup.md` (*Exposure hardening*).

### 14.3 Health telemetry (motiond v3.5)

The motion daemon's JSON is now both an event feed and a heartbeat. Every poll it writes `state.json`; every tenth poll (`HEALTH_EVERY`) it also refreshes `uptime`, `memfree`, `load`, `fps`, `svc` and `talk`. HA turns those into six sensors and an alert, so a wedged encoder announces itself instead of being discovered days later. See `docs/07-motion-detection.md` (*Health telemetry*) and `docs/06-home-assistant.md` (*Health sensors and the offline alert*).

Why `fps` and not just "is the process alive": the failure mode on this hardware is `snx_rtsp_server` alive at 0-2 fps after a codec wedge. Process checks call that healthy. The FPS counter does not.

### 14.4 Log capping

`/tmp/stream.log` used to grow forever until the tmpfs filled. `files/watchdog.sh` now truncates it in place at 1 MB on every 2 minute pass, before checking the stream. Truncate, not rotate: the log is opened with `>>` by the stream script, so `>` keeps the same inode and nothing needs restarting.

### 14.5 Pre-roll clips

A motion clip that starts at the trigger is too late — the interesting part already happened. The dockge-side pre-roll service (`files/preroll.py`, port 8750) keeps a two minute ring of 5 s MPEG-TS segments in RAM and, on request, concatenates the newest few with a live recording before remuxing to MP4 with AAC audio. HA calls it from `files/xiaofang_clip.sh`, falls back to a plain live recording if the service is down, and prunes after 7 days.

The three things that cost time:

- `-f segment` needs `-strftime 1` for the `%Y%m%d_%H%M%S` template.
- MPEG-TS cannot carry the camera's `pcm_alaw` track, so audio must be re-encoded (`-c:a aac`) at segmentation time or the clips come out silent.
- Segments are ~8 s, not the requested 5 s, because the encoder only emits keyframes every ~8 s and `-g` is inert on this hardware. The service ffprobes each segment and walks back by duration instead of counting files.

### 14.6 Text to speech

`input_text.xiaofang_say` → `shell_command.xiaofang_say_tts` → `files/xiaofang_say.sh` (python3 fetches the MP3, ffmpeg pipes 8 kHz unsigned PCM to port 8004) → camera speaker. Wrapped in a `script` with a `message` field so it is usable from the UI and from automations. The container's ffmpeg cannot fetch HTTPS (`return code: 8`) and the container has no curl, so the download has to happen in python3 — see `docs/12-talkback.md`.

One configuration trap worth repeating: if `configuration.yaml` has no `script: !include scripts.yaml`, a script created through the UI is written to disk but never loaded, and `script.<name>` does not exist. Two hours of that, once.
