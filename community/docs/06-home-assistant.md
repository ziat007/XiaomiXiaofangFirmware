# Home Assistant integration for the Xiaofang camera

The camera's own motion-detection daemon (`/usr/sbin/monitor_action`) is built for a
different SoC and crashes with `Illegal instruction` on the SN98660AFG, and there is no
IR-cut filter on this hardware (`daylight` prints `Not use daylight in this machine`).
So motion detection runs in Home Assistant on the camera's stream, and the camera
contributes: the stream, OSD (timestamp/text), privacy mask, and SD recording.

## Prerequisites

- go2rtc running on dockge (see `community/examples/go2rtc/`) — this gives you
  `rtsp://192.168.60.37:8554/xiaofang` and a snapshot at
  `http://192.168.60.37:1984/api/frame.jpeg?src=xiaofang`.
- HA on VLAN 61 must be allowed to reach dockge (VLAN 60) on 1984/8554 and the
  camera (VLAN 30) on 554. IoT has a default allow rule, so 61 -> 30:554 works;
  add a scoped rule if your HA VLAN is locked down.

## Camera entity

See `community/examples/home-assistant/camera.yaml`. It registers the camera with a
snapshot (from go2rtc) and an RTSP stream source.

## Motion detection

HA's `ffmpeg` binary sensor analyses the camera stream. See the same file. Tune
`changes` / `reset` to your scene; verify the exact key names against your HA
version's ffmpeg integration docs if motion never triggers.

## Dashboard card

See `community/examples/home-assistant/dashboard.yaml` — a `picture-glance` card
with the motion sensor overlaid.

## Automation example

```yaml
automation:
  - alias: "Xiaofang motion -> notify"
    trigger:
      - platform: state
        entity_id: binary_sensor.xiaofang_motion
        to: "on"
    action:
      - service: notify.mobile_app_your_phone
        data:
          title: "Xiaofang motion"
          message: "Motion detected at the camera"
          data:
            image: "http://192.168.60.37:1984/api/frame.jpeg?src=xiaofang"
```

## On-device features that DO work

- **OSD** (timestamp + text) — configured in `/etc/web/image_set.conf`
  (`osd_text`, `osd_timestamp`, `osd_location`, `osd_offX/offY`).
- **Privacy mask** — WebAdmin -> Private Mask, or edit `pm_enable` / `pm_area` in
  `/etc/web/image_set.conf` and restart `sonix-proj` (standard copy-to-/tmp + restart).
- **SD recording** — `autorecord.conf` (`type starttime:timelength`); records to the
  SD card on motion if the firmware's recorder is triggered.
- **Two-way audio** — `twowayaudio` listens on port 8004; re-enable it in
  `/etc/init.d/rc.local` and add it to go2rtc if you want talkback.
- **Privacy/pause** — stop `sonix-proj` to blank the stream on demand.

## Limitations (be honest)

- **No hardware motion daemon** — `/usr/sbin/monitor_action` is an illegal
  instruction on the SN98660AFG, so the firmware's built-in motion detection,
  FTP/email alerts and motion OSD icon do not work.
- **No IR-cut / day-night switching** — `daylight` is not supported on this
  machine; the IR LEDs are either always on or always off depending on the unit.
- **640x480 ceiling** — 720p H.264 has an invalid 8-byte SPS and crashes the
  encoder; see `docs/03-rtsp-streams.md`.
- **No HTTP snapshot on the camera itself** — use go2rtc's `frame.jpeg` endpoint.
path">
D:\AI\Programs\OpenCode\HomeAssistant\community\docs\06-home-assistant.md