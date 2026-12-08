# Home Assistant integration for the Xiaofang camera

The camera contributes four things to Home Assistant: a **1080p H.264 stream** at the
sensor's full 20 fps (relayed by go2rtc), an **on-device motion state** as JSON, a
**snapshot** endpoint, and **night/sharpness ISP profiles** that run on a schedule
without HA's involvement. The same JSON doubles as **health telemetry**, and the
relay can serve **pre-roll clips** that start before the motion trigger.

Motion is detected **on the camera** by `motiond.sh` reading `/proc/isp/md/`. HA only
polls the result. The firmware's own `monitor_action` daemon is not used — it is built
for a different SoC and dies with `Illegal instruction` on the SN98660AFG.

## Prerequisites

- go2rtc on dockge (see `community/examples/go2rtc/`), giving you
  `rtsp://192.168.60.37:8554/xiaofang` and a snapshot at
  `http://192.168.60.37:1984/api/frame.jpeg?src=xiaofang`.
- `snx_rtsp_server` running on the camera (see `docs/10-snx-rtsp-server.md`) so that
  go2rtc has a real 1080p source. The stock `sonix-proj` also works, but only at
  640x480 with a broken 720p SPS.
- `motiond.sh` running on the camera (see `docs/07-motion-detection.md`), serving
  `http://<camera>:8000/motion/state.json`.
- Network: HA on VLAN 61 must reach dockge (VLAN 60) on 1984/8554 and the camera
  (VLAN 30) on 8000. The IoT VLAN has a default allow rule, so both work out of the box.

**boa on the camera requires basic auth on every URL, including `/`.** Use
`root` / your WebAdmin password (`ismart12` on a fresh GrumpyMeow flash).

## The package

Drop this in `packages/xiaofang.yaml` and make sure `configuration.yaml` has

```yaml
homeassistant:
  ...
  packages: !include_dir_named packages
```

`packages:` must be **indented under `homeassistant:`** — a bare top-level
`packages:` key is silently ignored and you get no entities and no error.

```yaml
rest:
  - resource: http://192.168.30.50:8000/motion/state.json
    authentication: basic
    username: root
    password: !secret xiaofang_password
    scan_interval: 2
    binary_sensor:
      - name: Xiaofang Motion
        unique_id: xiaofang_motion
        value_template: "{{ 'on' if value_json.motion else 'off' }}"
        device_class: motion
    # Camera health, from the same poll. `svc`/`talk` are 1/0 in the JSON.
    sensor:
      - name: Xiaofang Stream
        unique_id: xiaofang_stream
        value_template: "{{ 'running' if value_json.svc else 'stopped' }}"
        icon: mdi:video
      - name: Xiaofang Talkback
        unique_id: xiaofang_talkback
        value_template: "{{ 'running' if value_json.talk else 'stopped' }}"
        icon: mdi:microphone
      - name: Xiaofang FPS
        unique_id: xiaofang_fps
        value_template: "{{ value_json.fps }}"
        unit_of_measurement: fps
        state_class: measurement
      - name: Xiaofang Free memory
        unique_id: xiaofang_memfree
        value_template: "{{ value_json.memfree }}"
        unit_of_measurement: kB
        state_class: measurement
      - name: Xiaofang Uptime
        unique_id: xiaofang_uptime
        value_template: "{{ value_json.uptime }}"
        unit_of_measurement: s
        device_class: duration
      - name: Xiaofang Load
        unique_id: xiaofang_load
        value_template: "{{ value_json.load | float(0) }}"
        state_class: measurement

camera:
  - platform: ffmpeg
    name: Xiaofang
    input: rtsp://192.168.60.37:8554/xiaofang
    extra_arguments: -rtsp_transport tcp
```

and add `xiaofang_password: ismart12` to `secrets.yaml`.

## Three traps that cost real time

1. **`camera: - platform: generic` no longer exists.** Since 2026.x the Generic Camera
   is config-flow (UI) only; a YAML platform entry logs
   `The generic platform for the camera integration does not support platform setup`
   and creates nothing. Use `platform: ffmpeg` (above), or add the Generic Camera from
   the UI.
2. **`json_attributes` is invalid on a `rest` binary_sensor.** It fails config
   validation for the whole block, so the sensor is never created and the only clue is
   one line in `ha core logs`. Put extra fields in a separate `sensor` if you need them.
3. **The value template must render literal `on` / `off`.**
   `value_template: "{{ value_json.motion }}"` renders `True` / `False`; HA treats any
   non-empty string as truthy, so the sensor sits permanently `on`. Use
   `{{ 'on' if value_json.motion else 'off' }}`.

## Camera entity

`camera.ffmpeg` decodes the stream on demand — no CPU is spent until someone opens the
card or a dashboard with live view. Snapshots come from the live stream, so the
`entity_picture` thumbnail works even when nothing is watching.

If you prefer to avoid ffmpeg on the HA host, add the go2rtc stream from the UI instead
(Settings -> Devices & Services -> go2rtc) — the relay is the same URL.

## Motion sensor

`motiond.sh` writes real JSON:

```json
{"motion":false,"ts":1796466302,"last_motion":1796466295,
 "windows":"010","cells":0,
 "uptime":4925,"memfree":18320,"load":"0.42","fps":20,"svc":1,"talk":1}
```

`windows` is one bit per detection window and `cells` is how many 120x90 cells in the
16x12 grid fired, so you can tune `MIN_CELLS` on the camera without touching HA.
Polling every 2 s is enough — the daemon itself polls at 1 Hz.

The last six fields are **health telemetry** added in v3.5 and refreshed every
`HEALTH_EVERY` (10) polls: `uptime` (seconds), `memfree` (kB), `load` (1-minute,
a string), `fps` (last value the video server printed to `/tmp/stream.log`), `svc`
(1 if `snx_rtsp_server` runs) and `talk` (1 if `audiosink` runs). They are what
makes an offline or wedged camera visible in HA instead of just "motion stopped
happening".

## Health sensors and the offline alert

The sensors in the package above expose that telemetry: `sensor.xiaofang_stream`,
`_talkback`, `_fps`, `_free_memory`, `_uptime` and `_load`. An `unavailable` state
on any of them means HA cannot reach the camera at all.

Pair them with one automation that shouts when the camera goes quiet:

```yaml
automation:
  - alias: "Xiaofang: camera offline alert"
    mode: single
    triggers:
      # HTTP endpoint gone for two minutes
      - trigger: state
        entity_id: sensor.xiaofang_stream
        to: "unavailable"
        for: "00:02:00"
      # camera answers but the encoder is dead
      - trigger: state
        entity_id: sensor.xiaofang_stream
        to: "stopped"
        for: "00:05:00"
    actions:
      - action: persistent_notification.create
        data:
          title: "Xiaofang camera offline"
          message: >-
            motiond is {{ states('sensor.xiaofang_stream') }},
            fps {{ states('sensor.xiaofang_fps') }},
            talkback {{ states('sensor.xiaofang_talkback') }}.
      - action: notify.send_message
        target:
          entity_id: notify.sam
        data:
          message: "Xiaofang camera is offline ({{ states('sensor.xiaofang_stream') }})."
```

`notify.send_message` is the modern notification action — `notify.mobile_app_*`
still works but the entity form keeps the automation portable.

## Dashboard card

See `community/examples/home-assistant/dashboard.yaml` — a `picture-glance` card with
the motion sensor overlaid.

## Automation example

Since HA 2026.7 use the purpose-specific motion triggers rather than `trigger: state`:

```yaml
automation:
  - alias: "Xiaofang motion -> notify"
    triggers:
      - trigger: motion.detected
        target:
          entity_id: binary_sensor.xiaofang_motion
    actions:
      - action: notify.mobile_app_your_phone
        data:
          title: "Xiaofang motion"
          message: "Motion detected at the camera"
          data:
            image: "http://192.168.60.37:1984/api/frame.jpeg?src=xiaofang"
```

## Recording motion clips with pre-roll

`camera.record` looks like the obvious choice and it works — but it **silently
drops the audio track**. The camera sends G.711 A-law (PCMA, 8 kHz mono) and the
stream/record path keeps only the video, so every clip comes out with an `avc1`
track and no `mp4a` track. Recording with `ffmpeg` keeps the audio.

A plain "start ffmpeg when motion fires" clip also starts too late: by the time
the sensor reports, whatever crossed the frame is already leaving. The fix is a
**rolling segment buffer** on the machine that already relays the stream.

### The pre-roll service (dockge)

`files/preroll.py` runs next to go2rtc and keeps the last two minutes of the
relay in 5-second MPEG-TS segments **in RAM** (`/dev/shm/xfseg`), then builds a
clip on demand:

```text
GET /clip?dur=30&pre=10   -> mp4: ~10 s of history + 30 s recorded live
GET /health               -> segments=12 segmenter=up
```

```ini
# /etc/systemd/system/xiaofang-preroll.service
[Unit]
Description=Xiaofang pre-roll clip service
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=simple
Environment=SRC=rtsp://127.0.0.1:8554/xiaofang
Environment=PORT=8750
ExecStart=/usr/bin/python3 /opt/xiaofang-preroll/preroll.py
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
```

How it works, and the three things that bite:

- **One background ffmpeg** writes segments with `-f segment -strftime 1`; without
  `-strftime 1` the `%Y%m%d_%H%M%S` template is rejected with
  `Invalid segment filename template`.
- **Audio must be re-encoded.** MPEG-TS cannot carry `pcm_alaw`: copying it emits a
  `data` stream that ffmpeg cannot read back, and the remux produces a silent clip.
  The segmenter maps explicitly — `-map 0:v:0 -map 0:a:0? -c:v copy -c:a aac -b:a 32k`
  — and so do the live recorder and the final remux.
- **Segments are ~8 s, not 5 s.** `-segment_time` cannot split below the keyframe
  interval, and this encoder only emits a keyframe every ~8 s (`-g`/GOP is inert,
  see `docs/10-snx-rtsp-server.md`). The service therefore measures each segment
  with `ffprobe` and walks backwards until it has the requested history, so
  `pre=10` really is ~16 s of footage. Plan for *up to* `pre + 8` seconds.

Segments are pruned to the newest 120 s by a second thread, the live part is
recorded to `/tmp`, all three parts are **byte-concatenated** (all-`copy` TS
concatenates losslessly) and remuxed to mp4 with `-c:a aac -movflags +faststart`.
Only one clip can be built at a time; concurrent requests get HTTP 429.

### The HA side

`files/xiaofang_clip.sh` fetches a clip and writes it to the media folder. It uses
`python3` (present in the core container) rather than `curl` (which is not):

```sh
# /config/xiaofang_clip.sh   [duration] [preroll]
# -> /media/xiaofang/motion_20261207-135011.mp4
```

If the pre-roll service is down or returns an error it **falls back to a plain
live recording** of the same length, so a clip is still produced. Everything it
does is logged to `/config/clip.log`.

```yaml
shell_command:
  xiaofang_record_clip: "sh /config/xiaofang_clip.sh 30 10"
  xiaofang_prune_clips: "find /media/xiaofang -maxdepth 1 -type f -name 'motion_*.mp4' -mtime +7 -delete"
```

A 30 s + 10 s pre-roll clip is ~4.3 MB, so a busy camera fills disk quickly — pair
it with the prune command above (daily, 03:30) and a 400-file cap. The call takes
about 40 s end to end, well inside the 60 s `shell_command` timeout; raise
`timeout` in the service data if you lengthen it.

Trigger it from the motion sensor, and keep recording while motion continues:

```yaml
automation:
  - alias: "Xiaofang: record motion clip"
    mode: single
    max_exceeded: silent
    triggers:
      - trigger: state
        entity_id: binary_sensor.xiaofang_motion
        to: "on"
    actions:
      - repeat:
          while:
            - condition: state
              entity_id: binary_sensor.xiaofang_motion
              state: "on"
          sequence:
            - action: shell_command.xiaofang_record_clip
```

Each loop iteration is a clip that starts before the previous one ended, so a
person walking around the garden produces one continuous recording split into
30 s files instead of a single clip that cuts off.

## Text to speech

The camera's speaker works, and HA can talk through it — see
`docs/12-talkback.md`, section *Text to speech from Home Assistant*. It needs one
`input_text` helper, one `shell_command`, and `script: !include scripts.yaml` in
`configuration.yaml`.

## On-device features that work without HA

- **Night profiles** — `nightmode.sh` runs at boot and hourly, switching AE/AWB/
  contrast/saturation between day, twilight and night (`docs/08-night-mode.md`).
- **Sharpness** — `/proc/isp/filter/sharpness`, clamps at `0x6` (maximum).
- **Privacy mask** — `/proc/isp/pm/` (`enable`, `color`, `mask`), helper
  `setmask.sh` on the camera.
- **Snapshots on motion** — `motiond.sh` keeps the newest 5 JPEGs in `/tmp/motion/`.

## Limitations (be honest)

- **Hardware OSD is unusable at 1080p.** At `size 0x2` the burned-in timestamp runs off
  the right edge; at `size 0x1` the font renders corrupt glyphs in a black bar. It is
  disabled in `nightmode.sh`. HA overlays its own timestamp anyway.
- **No IR-cut filter / no day-night switching.** `daylight` is not supported on this
  machine; the IR LEDs are always on or always off depending on the unit. Night mode is
  a fixed-exposure ISP profile, not true night vision.
- **No HTTP POST on the camera.** HA must poll; the camera cannot push events.
- **20 fps is the ceiling** — it is set in the prebuilt ISP driver and cannot be raised
  from userspace (`docs/10-snx-rtsp-server.md`).
- **One codec, one stream.** Only one process may own `/dev/video1`; never start
  `sonix-proj` alongside `snx_rtsp_server`.
