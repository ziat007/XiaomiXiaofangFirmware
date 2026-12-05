# Home Assistant integration for the Xiaofang camera

The camera contributes four things to Home Assistant: a **1080p H.264 stream** at the
sensor's full 20 fps (relayed by go2rtc), an **on-device motion state** as JSON, a
**snapshot** endpoint, and **night/sharpness ISP profiles** that run on a schedule
without HA's involvement.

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
{"motion":false,"ts":1796466302,"last_motion":1796466295,"windows":"010","cells":0}
```

`windows` is one bit per detection window and `cells` is how many 120x90 cells in the
16x12 grid fired, so you can tune `MIN_CELLS` on the camera without touching HA.
Polling every 2 s is enough — the daemon itself polls at 1 Hz.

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

## Recording motion clips (with audio)

`camera.record` looks like the obvious choice and it works — but it **silently
drops the audio track**. The camera sends G.711 A-law (PCMA, 8 kHz mono) and the
stream/record path keeps only the video, so every clip comes out with an `avc1`
track and no `mp4a` track.

Record with `ffmpeg` instead. It is already in the core container (the `ffmpeg`
camera platform depends on it), and `-c:v copy` means no re-encode, so the CPU
cost is the same as `camera.record`.

Add to the existing `shell_command:` block in `configuration.yaml` (a package
cannot override a domain that `configuration.yaml` already defines):

```yaml
shell_command:
  xiaofang_record_clip: "ffmpeg -nostdin -y -rtsp_transport tcp -i rtsp://192.168.60.37:8554/xiaofang -t 20 -c:v copy -c:a aac -b:a 64k /media/xiaofang/motion_$(date +%Y%m%d-%H%M%S).mp4"
  xiaofang_prune_clips: "find /media/xiaofang -maxdepth 1 -type f -name 'motion_*.mp4' -mtime +7 -delete"
```

and trigger it from the motion sensor:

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
      - action: shell_command.xiaofang_record_clip
```

A 20 s clip is ~4.3 MB including the AAC track, so a busy camera fills disk
quickly — pair it with the prune command above (daily, 03:30) and keep an eye on
`/mnt/data`. Note `shell_command` has a 60 s default timeout, which is ample for
a 20 s capture; raise `timeout` in the service data if you lengthen the clip.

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
