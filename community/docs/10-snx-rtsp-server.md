# 10 - snx_rtsp_server: replacing sonix-proj (and what it costs)

The stock stream server on this firmware is `/bin/sonix-proj`, the Sonix "Galaxy
Streaming Server". It encodes correctly but **drops most of the frames it encodes
on the way out**, and its 720p mode emits a corrupt SPS. `snx_rtsp_server` - the
Live555-based example shipped inside the Sonix SDK - is a drop-in replacement that
fixes both. This document covers why, how to build it, what it actually delivers
on an iSC5, and the one failure mode that will cost you a power cycle.

Everything below was measured on the hardware described in the top-level README.

## 1. The problem with sonix-proj

| Symptom | Detail |
|---|---|
| Frames encoded but not sent | The encoder logs a steady 20 fps; RTSP clients receive 6-10 fps. The loss is after encoding, in the RTP sender, and is not congestion - it happens on loopback and on a quiet LAN alike. |
| 720p unusable | SDP advertises `profile-level-id=000042` with an 8-byte SPS (`Z2RAKawsqAU=`). Clients report `height overflow`, `non-existing PPS 0 referenced`, `decode_slice_header error`. |
| Only three endpoints | `/media/stream1` (video1, broken), `/media/stream2` (video2 640x480 + PCM a-law), `/media/stream3` (video3 MJPEG @ 20 fps). Nothing else exists. |
| No knobs | Resolution, fps, bitrate and GOP all come from `asic_sources.xml`. Changing resolution to a value the encoder table does not contain segfaults the process. |

The MJPEG stream (`stream3`) *does* deliver a true 20 fps, which is why the
pragmatic workaround is to pull MJPEG and transcode it server-side (see
`examples/go2rtc/`). `snx_rtsp_server` is the fix that avoids the transcode.

## 2. What snx_rtsp_server gives you

* Live555 RTSP/RTP server, H.264 over `/media/stream1` (path is a CLI argument).
* **Working 720p.** Valid High-profile SPS `644029` where sonix-proj produced 8
  bytes. This is the one resolution the stock firmware can never do.
* A-law PCM audio (`-a`), advertised as `pcm_s16le` 8000 Hz mono at the client.
* Real tuning knobs: `-W/-H/-F/-i/-b/-Q/-g/-s`.
* Optional RTSP basic auth via `-A user:pass`.

It does **not** give you more CPU. The encoder still has to produce the frames on
a 402 MHz ARM926; the gain comes from not throwing them away afterwards.

## 3. CLI

```
snx_rtsp_server [-A user:pass] [-a] [-j mjpeg_qp] [-m] [-P rtsp_port]
                [-T rtspt_port] [-Q queue] [-M group] [-b bitrate_kbps]
                [-W width] [-H height] [-F fps] [-i isp_fps] [-g gop]
                [-c] [-s scale] [device]
```

Defaults (version `V00.01.06p`): `-Q 10`, port `554`, `-F 30`, `-i 30`,
`-W 1280 -H 720`, `-b 1024`, `-g 30`, device `/dev/video1`.

| Flag | Meaning | Notes |
|---|---|---|
| `-W -H` | encode size | must match a size the encoder table supports; see the measured table below |
| `-F` | target fps | encoder-side |
| `-i` | ISP fps | **raise this to raise delivered fps** - see below |
| `-b` | bitrate kbps | 2048 is a good ceiling for this SoC |
| `-Q` | queue depth | **deeper queue measurably raises throughput**; 5 minimum, 20 best |
| `-a` | A-law audio | works, arrives as 8 kHz mono |
| `-u` | RTSP path | e.g. `media/stream1` |
| `-P` | RTSP port | 554 |
| `-A` | basic auth | `user:pass` |

## 4. Measured throughput

ffprobe packet counts over ~20 s, camera to a Linux host over RTSP/TCP. The
early rows were taken before the watchdog bug in section 7 was found, so they
under-report; the table is kept to show how the tuning went.

| Config | Delivered |
|---|---|
| 1920x1080, `-F 15 -b 2048 -Q 5` | 8.6 fps (contaminated) |
| 1280x720, `-F 25 -b 2048 -Q 5` | 12.9 fps (contaminated) |
| 640x480, `-F 30 -b 1500 -Q 5` | 10-16 fps (noisy) |
| 640x480, `-F 30 -i 30 -Q 20 -b 1500` | 17-18 fps |
| 1280x720, `-F 25 -i 25 -b 2048 -Q 5`, watchdog fixed | 403 frames / 20.2 s = **20 fps**, held for 30 min |
| **1920x1080, `-F 20 -i 20 -b 4096 -Q 10`, watchdog fixed** | **20 fps** (797 frames / 41.0 s = 19.4 fps, then 793 / 40.2 s = 19.7 fps) |

Same stream through go2rtc (`rtsp://dockge:8554/xiaofang`, pure relay, no
transcode) reports `h264, High, 1920, 1080` and matches the direct figure, so
the relay adds no cost.

### 1080p, not 720p

Once the watchdog stopped cross-starting `sonix-proj`, 1080p turned out to run at
exactly the same frame rate as 720p. The old 8.6 fps number for 1080p was simply
taken while a competing stock server owned the codec. **Use 1920x1080** - same
smoothness, 2.25x the pixels, and it is the sensor's native mode.

### The 20 fps ceiling is the sensor, not the encoder

`/proc/isp/sensor/rate` reads `0x14` (20) and reports 20 fps no matter what the
encoder asks for. Writing `30`/`0x1e` appears to succeed but the driver resets it
to `0x14` as soon as streaming starts, even when written before the pipeline
opens. The ISP drivers ship as prebuilt `.ko` files with no source, so this is
not tunable from userspace. Raising `-F`/`-i` above 20 does not produce more
frames; it just wastes buffer.

One 60 s run once reported 25.9 fps at `-b 8192`. It never reproduced and is
treated as a timestamp artifact (most likely the NTP step during the run).

### Bitrate

`-b` sets the rate controller's target, not the delivered rate: on a static
scene the encoder settles around 700-1000 kbps whatever you ask for. `-b 4096`
is a sane ceiling. Do **not** go to `-b 16384`: the server sizes its output
packet buffer as `bitrate << 8`, so that asks for a 4 MB allocation on a 36 MB
device and the boot fails over to the stock server.

### Queue and fps knobs

* **`-Q 10`** - a deeper send queue absorbs the encoder's bursty output. `-Q 5`
  drops frames whenever a keyframe lands.
* **`-i` must equal `-F`** - starving the ISP fps starves the whole chain. Set
  both to 20.

Startup latency to first frame is **5-6 s** because the client waits for an IDR.
That is normal, not a hang.

**`-g` is a dead knob.** The CLI accepts it, and `stream-main.sh` passes
`-g 10`, but the prebuilt rate controller ignores or clamps it: two 20 s probes
with `-g 10` and with the default `gop = fps` both contained exactly **two
keyframes**, i.e. an IDR every ~10 s. So the 5-6 s startup wait cannot be
shortened from the command line - do not burn a reboot on it.

Bitrate is a ceiling, not a fixed rate. Measured on a static scene and through
a hand wave (six consecutive 15 s probes at `-b 6144`):

| Scene | Delivered |
|---|---|
| static | 750-825 kbps |
| real motion (waving) | 2994 kbps peak, falls straight back |

So even a lively scene stayed under the old 4096 ceiling, but `-b 6144` leaves
headroom for a busier view for the price of one 1.5 MB output buffer instead of
1 MB. The default `BITRATE=4096` in `stream.conf` is fine for a quiet scene;
raise it if you watch a busy one.

Recommended profile, and the one shipped in `stream.conf`:
**1920x1080 @ 20 fps, `-b 4096 -Q 10 -i 20`**.

`snx_rtsp_server` also serves several viewers at once (Live555
`StreamReplicator`): two concurrent consumers measured 18.9 and 18.4 fps, so
Home Assistant and go2rtc can both pull from the camera at the same time.

## 5. Building it

The binary is not on the camera and is not in the firmware image. You need the
Sonix SDK 1.60 tree and its cross toolchain. A prebuilt container exists:

```sh
docker run -d --name sdk-build imdocked/sn98600-sdk:1.3
```

That image is Fedora 27 based and its entrypoint is `tail -f /dev/null`, so the
container stays up and you `docker exec` into it. Everything lives under `/root/`.

```sh
# 1. configure the SDK for this board
docker exec sdk-build bash -c 'cd /root/buildscript && make sn98660_402mhz_sf_defconfig'
#    (must be bash, not sh - the SDK Makefile needs bash)

# 2. build the middleware the RTSP server links against
docker exec sdk-build bash -c 'cd /root/buildscript && make distribute-pre'
docker exec sdk-build bash -c 'cd /root/buildscript && make middleware_video \
  middleware_rate_ctl middleware_audio middleware_gpio middleware_common \
  middleware_sdrecord'
#    -> ~48 libs in /root/middleware/_install/lib

# 3. fetch the server source (no git in the image by default)
docker exec sdk-build bash -c 'yum install -y git'
docker exec sdk-build bash -c 'mv /root/app/example/src/ipc_func/rtsp_server \
  /root/app/example/src/ipc_func/rtsp_server.old'
docker exec sdk-build bash -c 'git clone https://github.com/davidjb/snx_rtsp_server.git \
  /root/app/example/src/ipc_func/rtsp_server'

# 4. build
docker exec sdk-build bash -c 'PATH=/root/toolchain/crosstool-4.5.2/bin:/usr/bin:/bin; \
  cd /root/app/example/src/ipc_func/rtsp_server; make'
```

Result: `/root/app/example/src/ipc_func/rtsp_server/snx_rtsp_server`, ~1.1 MB,
ARM E5 little-endian, linked against uClibc (gcc 4.5.2).

### The `patchelf` step you will need

The middleware libraries are built **without SONAME entries**, so the linker
records the path it saw at build time:

```
NEEDED  ../../../../../middleware/_install/lib/libsnx_vc.so
```

That path does not exist on the camera, and `LD_LIBRARY_PATH` cannot satisfy a
relative `NEEDED` entry. Rewrite them:

```sh
apt-get install -y patchelf   # on the host, or in a container with the binary
patchelf --replace-needed ../../../../../middleware/_install/lib/libsnx_vc.so   libsnx_vc.so   snx_rtsp_server
patchelf --replace-needed ../../../../../middleware/_install/lib/libsnx_rc.so   libsnx_rc.so   snx_rtsp_server
patchelf --replace-needed ../../../../../middleware/_install/lib/libsnx_isp.so  libsnx_isp.so  snx_rtsp_server
patchelf --replace-needed ../../../../../middleware/_install/lib/libsnx_audio.so libsnx_audio.so snx_rtsp_server
```

After patching the `NEEDED` list is: `libsnx_vc.so`, `libsnx_rc.so`,
`libsnx_isp.so`, `libasound.so.2`, `libsnx_audio.so`, `libpthread.so.0`,
`libz.so.1`, `libstdc++.so.6`, `libm.so.0`, `libgcc_s.so.1`, `libc.so.0`.

### Libraries to ship

The camera already has `libsnx_vc.so`, `libsnx_rc.so`, `libsnx_isp.so`,
`libsnx_audio.so` and `libasound.so.2` in `/lib`. It does **not** have a plain
`libxml.so` (only `libxml**lib**.so`), so ship at minimum:

```
libsnx_vc.so  libsnx_rc.so  libsnx_isp.so  libsnx_audio.so  libxml.so
```

Ship them next to the binary and use `LD_LIBRARY_PATH` - do not overwrite
anything in `/lib`.

## 6. Deploying it

Two scripts in `community/files/`:

| File | Installed to | Purpose |
|---|---|---|
| `stream-main.sh` | `/etc/stream-main.sh` | boot launcher: waits for the SD card, arms the hardware watchdog, applies `stream.conf`, starts `snx_rtsp_server`, and falls back to `sonix-proj` when appropriate |
| `install-stream.sh` | run once from the camera | fetches the launcher, generates `/media/mmcblk0p1/deploy/rtsp_auth`, writes a default `stream.conf`, and rewrites `/etc/init.d/rc.local` |

Layout on the SD card:

```
/media/mmcblk0p1/deploy/
  snx_rtsp_server      # patched binary
  lib/                 # the five .so files above
  stream.conf          # profile: RES, FPS, ISP_FPS, BITRATE, QUEUE, GOP, FLIP, PORT, ...
  rtsp_auth            # cam:<random>, generated on device, never committed
  audiosink            # talkback listener (see doc 12)
  DISABLE_SNX          # create this to force sonix-proj at next boot
  DISABLE_TALKBACK     # create this to stop the watchdog restarting talkback
```

The server log lives at **`/tmp/stream.log`**, not on the SD card: the server is
chatty and a card that never unmounts is a card that wears out. Read it over telnet
(`tail -n 40 /tmp/stream.log`) or copy it off before rebooting, since `/tmp` is tmpfs.

`stream.conf` also carries two knobs that are not server flags:

| Key | Meaning |
|---|---|
| `GOP` | passed as `-g`; measured as **inert** - the prebuilt rate controller keeps keyframes ~10 s apart whatever you ask for |
| `FLIP` | `0`–`3`, applied to `/proc/isp/mirror-flip/mode` before the server starts (bit 0 mirrors horizontally). It also mirrors the motion grid and privacy mask - set it before placing masks |

The installer rewrites exactly two things in `rc.local`, keeping a backup at
`/etc/init.d/rc.local.pre-snx`:

* the line `/bin/sonix-proj &` becomes a comment plus
  `/etc/stream-main.sh >/dev/null 2>&1 &`
* any `^rmmod snx_wdt` line is commented out, because the launcher now feeds the
  hardware watchdog instead of removing it

Roll back with `cp -f /etc/init.d/rc.local.pre-snx /etc/init.d/rc.local` (or just
create `DISABLE_SNX` on the SD card and reboot).

Two boot-time trims are worth doing by hand while you are in `rc.local`:

* `ntpdate` points at the router (`192.168.30.1`) instead of `pool.ntp.org` - the
  camera has no working resolver at that point in boot, and the local gateway is a
  stratum-2 server, so the step succeeds in ~0.1 s instead of timing out.
* the WiFi `sleep 10` after association drops to `sleep 4`. Measured boot to
  reachable RTSP went from ~150 s to **~105 s**. Do not cut it further: the
  association needs a couple of seconds before `udhcpc` asks for a lease.

## 7. **The failure mode: never restart the pipeline in place**

This is the most important thing in this document.

Killing the running video server and starting another one **hangs the entire
SoC**. Not just the video path - telnet, HTTP, RTSP and ping all stop answering,
and the only recovery is to cut power. It was reproduced three times:

1. `killall sonix-proj` then start `snx_rtsp_server`
2. `killall snx_rtsp_server` then start `snx_rtsp_server` at a different size
3. start `/bin/sonix-proj` after either of the above

After such a shutdown, `sonix-proj` fails on its own too:

```
snx_codec_init:2523: ioctl: Exec format error
snx_caplib_init video error
init video1 error
Segmentation fault
```

It reaches `snx_vc` buffer allocation (dmesg shows the channel setup) and then
dies at codec init. There is no source for the ioctl in the SDK - only the
prototype in `snx_vc_lib.h` and the symbol in `libsnx_vc.so`, which drives
`/proc/codec/%d_%c` - so the underlying cause is not understood beyond "the
encoder is left in an unusable state".

**Rules that follow from this:**

* Apply configuration changes by editing `stream.conf` and **rebooting**. A clean
  `reboot` is safe; it exercises the normal shutdown path and was verified to
  leave both servers working afterwards.
* Never `killall` the stream server to try a new setting.
* Never run two video servers at once - port 554 is not the only conflict, the
  codec itself is exclusive.
* If the camera stops answering on every port at once, stop troubleshooting over
  the network. It needs a power cycle; no amount of waiting helps.

### The stock watchdog steals the codec back

`apply.sh` installs `/etc/watchdog.sh` and the cron entry
`*/5 * * * * /bin/sh /etc/watchdog.sh`. The stock script only knows about
`sonix-proj`:

```sh
if ! ps | grep -q "[s]onix-proj"; then
  logger -t watchdog "sonix-proj not running, restarting"
  /bin/sonix-proj > /tmp/sp.log 2>&1 &
fi
```

With `snx_rtsp_server` running, `sonix-proj` is by definition not running, so
**five minutes after every boot cron starts the stock server on top of the live
one.** Both processes keep running and both answer RTSP, but the encoder only
feeds whoever grabbed it: snx carries on serving audio and an empty video track,
while `/tmp/sp.log` fills with `snapshot got error resolution: 0x0`.

The symptom is nasty because it looks like a random stall: the stream is fine
for a few minutes after a reboot, then video silently stops while RTSP control,
audio and the web UI all keep working. It is what made the first measurement
runs look flaky - 17 fps on one run, 0 fps on the next, with nothing changed.

The shipped `watchdog.sh` supervises both servers and never cross-starts:

* `snx_rtsp_server` running -> do nothing
* `sonix-proj` running -> do nothing
* neither running, `stream-main.sh` installed, no `DISABLE_SNX`, uptime > 240 s
  -> `sync; reboot` (the codec is wedged; only a reboot clears it)
* otherwise (early boot, or a stock-only setup) -> start `sonix-proj`

The uptime gate prevents a reboot loop if the server crashes immediately at
boot; `stream-main.sh`'s own `.attempt`/`.stable` guard then falls back to the
stock server on the next boot.

**If you install the RTSP server by hand, patch `/etc/watchdog.sh` first.**
Leaving the stock version in place guarantees the video dies five minutes after
every boot.

## 8. Hardware watchdog - do not feed it from a shell loop

`/dev/watchdog` exists (`snx_wdt`, 10 s margin). Stock `rc.local` *removes* the
module (`rmmod snx_wdt`) for a reason.

**An earlier version of this project fed the watchdog from a shell loop:**

```sh
( while :; do echo -n u > /dev/watchdog 2>/dev/null || exit 0; sleep 2; done ) &
```

This **bricked the camera and needed an SD reflash.** The driver arms the timer
when the device is opened and resets the SoC if it is closed without the
magic-close sequence. `echo -n u > /dev/watchdog` opens and closes the device on
every iteration, so instead of petting the timer the loop forced a reset roughly
every two seconds. The board died inside `rc.local`, long before the WiFi block,
so it never joined the network and never fell back to AP mode - and because the
feeder started *before* the boot-loop guard, the guard could never save it.

Consequences that are now baked into `stream-main.sh` and `install-stream.sh`:

* `WATCHDOG=0` is the default and the code never opens `/dev/watchdog`.
* `install-stream.sh` leaves `rmmod snx_wdt` in `rc.local` untouched.
* If you ever do want the watchdog, keep **one** fd open for the lifetime of the
  feeder - `exec 3>/dev/watchdog` then `printf u >&3` - never reopen per write,
  and always `printf V >&3` (magic close) before exiting.

The boot-loop guard (`.attempt` without `.stable` -> safe mode -> stock server)
still exists and works; it just is not backed by a watchdog. A hung pipeline
therefore needs physical access. That is the correct trade: a camera that hangs
is recoverable, a camera that reset-loops is not.

## 9. What is still unknown

* **The codec lockup.** Root cause unidentified; see section 7. If you find a
  clean way to re-initialise the encoder without a power cycle, this whole
  document gets simpler.
* **Two-way audio talkback** with `snx_rtsp_server` is untested; the stock
  `twowayaudio` binary is disabled by the service-cleanup step in `apply.sh`.
* **Audio quality** - A-law 8 kHz mono works but the stock PCM a-law path on
  `stream2` sounds the same; there is no obvious win.
* **Long-run stability.** The 60 s stability gate is a heuristic, not a soak
  test. Nothing here has run for days yet.
* **1080p remains ~9 fps.** The encoder, not the sender, is the limit at that
  size. Do not expect `snx_rtsp_server` to make 1080p smooth.
