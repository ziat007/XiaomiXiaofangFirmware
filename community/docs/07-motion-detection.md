# 07 — On-device motion detection (ISP engine)

The camera's own motion daemon (`/usr/sbin/monitor_action`) is built for a different
SoC and crashes with `Illegal instruction` on the SN98660AFG. But the **ISP motion
detection engine** is exposed through `/proc/isp/md/` and works perfectly — no
binary required.

## How it works

The Sonix ISP has 3 motion-detection windows (0, 1, 2), each with block reports,
counts, thresholds and interrupt settings. They are readable as text files:

```
/proc/isp/md/enable              # 0x1 = enabled
/proc/isp/md/window              # window geometry
/proc/isp/md/0/block-reports     # 6 block values, 0x0 = no motion
/proc/isp/md/0/counts            # motion counter
/proc/isp/md/0/threshold        # sensitivity (0x10 default)
```

When motion occurs, `block-reports` contains non-zero values (e.g. `0x10000`).

## What `apply.sh` installs

- `/etc/motiond.sh` - a shell daemon that polls all 3 windows every second and
  writes `/tmp/motion/state.json`:
  ```json
  {"motion":true,"ts":1796465597,"last_motion":1796465597,"windows":"010","cells":2,
   "uptime":4925,"memfree":18320,"load":"0.42","fps":20,"svc":1,"talk":1}
  ```
  `windows` is a 3-character flag string (one per ISP window) and `cells` is how
  many of the 192 grid cells fired. Motion stays `true` until 4 consecutive clean
  polls, then flips to `false`. The last six keys are health telemetry (see
  *Health telemetry* below).
- Snapshots: taken on the rising edge of a motion event and then at most every
  `SNAP_EVERY` (10) seconds, with `wget -T 10`, keeping the newest 5 in
  `/tmp/motion/snap_<epoch>.jpg`. The timeout matters - an untimed request leaves
  a permanently blocked consumer on go2rtc and eventually stalls the video.
- A boa alias `Alias /motion /tmp/motion` so the state is reachable at
  `http://<camera>:8000/motion/state.json`.
- rc.local starts the daemon on boot and creates `/tmp/motion` early (before boa).

### Tuning variables (top of `/etc/motiond.sh`)

| Variable | Default | Meaning |
|---|---|---|
| `MIN_CELLS` | `12` | cells that must fire to count as motion (see the noise floor below) |
| `MIN_HITS` | `3` | consecutive polls above `MIN_CELLS` before motion is declared |
| `STARTUP_GRACE` | `20` | seconds after start where motion is ignored (the ISP re-init burst) |
| `CLEAR_AFTER` | `4` | clean polls before motion flips back to false |
| `SNAP_EVERY` | `10` | minimum seconds between snapshots during one event |
| `HEALTH_EVERY` | `10` | polls between refreshes of the health fields (`uptime`/`memfree`/`load`/`fps`/`svc`/`talk`) |
| `SNAP_TIMEOUT` | `10` | `wget -T` value for the snapshot request |
| `KEEP_SNAPS` | `5` | snapshots retained on disk |
| `MD_THRESHOLD` | *(empty)* | if set (e.g. `0x20`), written to all 3 windows at start |
| `MD_MASK` | *(empty)* | six hex words; cells to ignore (see below) |
| `SNAP_URL` | go2rtc `frame.jpeg` | where snapshots come from |

> **Fixed in v3:** earlier versions built the JSON with `echo "{\"motion\":...}"`,
> which the shell collapsed to `{motion:true,ts:...}` - invalid JSON that no
> client could parse. State is now written with `printf` and real quotes.

### Why the defaults are 12 cells, 3 polls and a startup grace

The detector is sensitive. Sampling `block-reports` every 2 s on a completely
static scene (a wall) gives an idle floor of **0-1 cells**, but with short
bursts of **3-6 cells** every minute or so from AE/NR3D pumping and near-field
blur. With `MIN_CELLS=3` and no debounce those bursts each produced a clip -
five recordings in ten minutes of an empty room, about 4 MB each.

`MIN_CELLS=6` alone still allows a single spiky poll through, so `MIN_HITS=2`
requires the count to stay high for two consecutive polls. Real subjects hold
several cells for seconds; noise does not. Even that was not enough: two
consecutive 6-cell polls do happen (measured twice), producing two clips in
three minutes, so the floor moved to **8 cells over three consecutive polls**
plus a 20 s `STARTUP_GRACE` that swallows the guaranteed burst while the ISP
re-initialises on daemon start.

That still left about one false clip an hour on an empty room. The event log
settled it: a hand waved in front of the camera reports `start cells=17` and
`start cells=18` with `windows=111`, while the surviving false positives never
exceeded the low teens. The default is therefore **12 cells over three
consecutive polls**, which keeps a wide margin under a real subject's 17-18
cells. If your scene is still twitchy, raise the driver threshold instead:

```sh
echo 0x20 > /proc/isp/md/0/threshold
echo 0x20 > /proc/isp/md/1/threshold
echo 0x20 > /proc/isp/md/2/threshold
```

## Ignoring part of the frame (`MD_MASK`)

The whole 16x12 grid is sampled, so a tree, a road or a screen that flickers
will fire the detector forever. Each of the three windows has a `block-masks`
node with the **same packing as the privacy mask** (see doc 08): six 32-bit
words, row-major, LSB first, `word = row / 2`, `bit = (row % 2) * 16 + col`.
Setting a bit tells the engine to skip that cell.

```sh
MD_MASK="0xffff 0xffff 0x0 0x0 0x0 0x0"   # ignore the top two rows
```

`motiond.sh` writes the six words into `block-masks` of all three windows at
startup when `MD_MASK` is non-empty; leaving it empty keeps the driver values.
Because the grid is coarse (120x90 px cells at 1080p), masking is a blunt
instrument - prefer raising `MIN_CELLS` first, and mask only when the offender
sits in a fixed part of the frame.

## Event log (tuning without guesswork)

`/etc/motiond.sh` appends one line per event to `/tmp/motion/events.log` (kept
at the last 200 lines, so it stays tiny on tmpfs):

```
1796468260 start cells=12 windows=110
1796468288 end peak=19
```

`start` is the poll that tripped the detector, `cells` is how many 120x90 px
cells fired in that poll, and `peak` is the highest count seen before the event
cleared. A false positive looks like `start cells=8` that never exceeds 8; a
real subject usually peaks well above the trigger value. That is the difference
between tuning blind and tuning from evidence.

## Health telemetry (v3.5)

`state.json` carries six extra fields so a single 2-second poll tells you both
"was there motion" and "is the camera healthy":

| Field | Source | Notes |
|---|---|---|
| `uptime` | `/proc/uptime` | seconds since boot; a small number means it rebooted |
| `memfree` | `/proc/meminfo` `MemFree` | kB; the camera has ~19 MB free when idle |
| `load` | `/proc/loadavg` field 1 | 1-minute average, **a string** |
| `fps` | last `fps: N` in `/tmp/stream.log` | what `snx_rtsp_server` actually achieved |
| `svc` | `ps | grep snx_rtsp_server` | `1` = video server alive |
| `talk` | `ps | grep audiosink` | `1` = talkback sink alive |

They are recomputed every `HEALTH_EVERY` polls (default 10 ≈ 10 s) and cached in
between, because each one costs a `cat` of `/proc` or a `ps` sweep — cheap on a
1 Hz loop, but there is no reason to do it four times a second.

Why this beats watching motion alone:

- **`fps` collapsing to 0-2 while `svc=1`** is the classic wedged-encoder state;
  the process is alive, the stream is not. Only a reboot fixes it (never restart
  the stream in place — see `docs/03-rtsp-streams.md`).
- **`svc=0`** means the video server died and the camera is dark even though the
  web UI still answers.
- **`talk=0`** means only the speaker is broken, which is easy to mistake for a
  network problem when a TTS message silently plays into nothing.
- **`uptime` dropping** is a reboot you did not do — the watchdog, a brownout or
  the ISP driver panicking.

`/tmp/stream.log` is the same file the watchdog caps at 1 MB (`files/watchdog.sh`),
which is why `fps` keeps working for weeks without filling the tmpfs.

## Home Assistant integration

Poll the on-device state with a REST resource (see
`community/examples/home-assistant/camera.yaml`). The resource form is required -
the legacy `binary_sensor: - platform: rest` is rejected, and the template must
render literal `on`/`off`:

```yaml
rest:
  - resource: http://192.168.30.50:8000/motion/state.json
    authentication: basic
    username: root
    password: !secret xiaofang_password
    scan_interval: 2
    binary_sensor:
      - name: Xiaofang motion (on-device)
        unique_id: xiaofang_motion
        value_template: "{{ 'on' if value_json.motion else 'off' }}"
        device_class: motion
```

This gives you a real motion sensor driven by the camera's hardware ISP, with no
server-side processing.

## Tuning

- Sensitivity: `/proc/isp/md/0/threshold` (default `0x10`). Lower = more sensitive.
  Write a new value: `echo 0x08 > /proc/isp/md/0/threshold`.
- Window geometry: `/proc/isp/md/window` and `/proc/isp/md/0/block-masks`.
- All three windows (0, 1, 2) are monitored; motion in any window triggers.

## Limitations

- The motion daemon runs as a shell loop (1 s polling, negligible CPU).
- State is in tmpfs (`/tmp/motion`) — lost on reboot, recreated by the daemon.
- No HTTP POST from the camera (wget has no `--post-data`), so HA must poll.
