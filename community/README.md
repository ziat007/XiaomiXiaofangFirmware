# Community add-ons: WiFi client mode, NTP, watchdog, service cleanup, performance, Home Assistant

Runtime toolkit for **GrumpyMeow / XiaomiXiaofangFirmware** (the Sonix SDK 1.60 build).

Everything here was developed and tested on real hardware:

| Item | Value |
|---|---|
| Camera | Xiaomi Xiaofang **iSC5** (FCC `SENISC5`), CMIIT 2016DP5557, early 2017 |
| SoC | **SONiX SN98660AFG** (ARM926EJ-S, `armv5tejl`, Linux `2.6.35.12`) |
| Sensor / WiFi | SC2035 / **RTL8188ETV** (2.4 GHz only, single `wlan0`) |
| Firmware | GrumpyMeow v0.002 (`FIRMWARE_660R.bin`, flashed from SD) |

> **Read this first:** the stock v0.002 image always boots as an access point
> (`FangWifi` / `fangwifi`, `192.168.1.1`) because `/etc/init.d/rc.local` hardcodes
> `hostapd`. The WebAdmin cannot change this — its wireless page only offers
> *master* and *adhoc*, no *managed*. `apply.sh` replaces that tail of `rc.local`
> with a client-mode block **plus an automatic fallback to AP mode**, so the camera
> stays reachable even if it cannot join your network.

> **Never restart the video pipeline in place.** Killing the running stream server
> and starting another one can leave the encoder unusable and hang the whole SoC —
> every port stops answering and only cutting power recovers it. Change settings by
> editing `stream.conf` and rebooting. Details and reproduction steps in
> `docs/10-snx-rtsp-server.md`, section 7.

> **Do not feed `/dev/watchdog` from a shell loop.** The obvious
> `while :; do echo -n u > /dev/watchdog; sleep 2; done` opens and closes the
> device on every write, and the `snx_wdt` driver resets the SoC when the device
> is closed without the magic sequence - the camera reset-loops inside `rc.local`
> and never reaches the network. That happened here on 2026-12-04 and required an
> SD reflash. `stream-main.sh` ships with `WATCHDOG=0` and never touches the
> device; if you must use it, hold one fd open. See
> `docs/11-recovery-and-reflash.md`.

## Why these changes

| Problem | Fix |
|---|---|
| Camera never joins your WiFi (issue #42) | `apply.sh` rewrites the `rc.local` tail: managed mode + `wpa_supplicant` + `udhcpc`, AP fallback after 8 s |
| AP fallback gives no DHCP lease (needs a static IP on your laptop) | `/etc/udhcpd.conf` did not exist in v0.002 — one is installed |
| Clock resets to 1970 on every boot (no RTC), breaking recording timestamps | `ntpdate` on boot + cron |
| Camera hangs randomly (issue #38) | `watchdog.sh` reboots after 3 failed pings to the gateway, and supervises whichever RTSP server is running without ever cross-starting the other |
| Cloud/telemetry processes still start | `inetd`, `http-tunneling-serv`, `twowayaudio`, serial `getty` disabled |
| `sonix-proj` drops 50-70% of the frames it encodes; 720p emits a corrupt SPS | `stream-main.sh` + `snx_rtsp_server` (Live555): real 1080p at the sensor's full 20 fps - see `docs/10-snx-rtsp-server.md` |
| Speaker is silent; `twowayaudio` never plays anything | the amp GPIO module (`snx_i2s_gpio.ko`) is never loaded - `talkback.sh` loads it and runs `audiosink` on TCP 8004, see `docs/12-talkback.md` |
| Cron edits vanish after a reboot | `/var/spool` is tmpfs - rc.local recreates the crontab from `/etc/web/cron.hourly`, which is the file to edit |
| Motion fires at an empty room, image is soft, night has an IR colour cast | `MIN_CELLS=12` over three polls with a 20 s startup grace, per-profile MD thresholds, sharpness 6, monochrome night, and a `MD_MASK` / privacy-mask grid - see `docs/07-motion-detection.md` and `docs/08-night-mode.md` |

## Files

```
community/
├── apply.sh                  # idempotent patcher — run ON THE CAMERA as root
├── revert.sh                 # restores the pre-patch files
├── files/
│   ├── watchdog.sh           # installed to /etc/watchdog.sh by apply.sh
│   ├── firewall.sh           # installed to /etc/firewall.sh (port filter, rc.local)
│   ├── udhcpd.conf           # installed to /etc/udhcpd.conf (AP fallback DHCP)
│   ├── motiond.sh            # installed to /etc/motiond.sh (ISP motion daemon + health JSON)
│   ├── nightmode.sh          # installed to /etc/nightmode.sh (ISP profiles + per-profile MD thresholds)
│   ├── setmask.sh            # privacy mask helper (on/off/status)
│   ├── stream-main.sh        # boot launcher: snx_rtsp_server + watchdog + fallback + FLIP
│   ├── stream.conf           # the launcher's profile: RES, FPS, BITRATE, QUEUE, GOP, FLIP
│   ├── install-stream.sh     # one-shot installer, rewrites rc.local (backs it up)
│   ├── talkback.sh           # boot hook: amp GPIO + audiosink (audio into the speaker)
│   ├── audiosink.c           # 100-line TCP -> /dev/dsp bridge (build static with the SDK)
│   ├── twa_beeps.py          # five 880 Hz beeps: quick end-to-end talkback test
│   ├── xiaofang_say.sh       # HA helper: phrase -> Google TTS -> speaker (python3 + ffmpeg)
│   ├── xiaofang_clip.sh      # HA helper: fetch a pre-roll clip, fall back to live recording
│   ├── preroll.py            # dockge pre-roll service: segment ring + /clip endpoint
│   └── xiaofang-preroll.service # systemd unit for preroll.py
├── docs/
│   ├── 01-wifi-client-mode.md
│   ├── 02-performance.md
│   ├── 03-rtsp-streams.md
│   ├── 04-flash-backup.md
│   ├── 05-service-cleanup.md   # services/ports, plus exposure hardening (iptables, egress)
│   ├── 06-home-assistant.md    # camera entity, motion, health, pre-roll clips, automation
│   ├── 07-motion-detection.md  # on-device ISP motion detection + health telemetry (no binary)
│   ├── 08-night-mode.md        # ISP day/night profiles via /proc/isp
│   ├── 09-research-improvements.md # full research log, 14 sections
│   ├── 10-snx-rtsp-server.md   # replace sonix-proj: real 1080p @ 20 fps, and the lockup warning
│   ├── 11-recovery-and-reflash.md # reflash runbook: when the camera will not boot
│   └── 12-talkback.md          # audio into the speaker: the missing amp module, 8 kHz u8 PCM
└── examples/
    ├── go2rtc/               # plugin-free browser viewing via go2rtc
    │   ├── compose.yaml
    │   └── go2rtc.yaml
    └── home-assistant/       # camera + motion + dashboard YAML
        ├── camera.yaml
        └── dashboard.yaml
```

## Usage

1. Configure the network **once**, in `/etc/wpa_supplicant.conf` on the camera:

   ```
   ctrl_interface=/var/run/wpa_supplicant
   ctrl_interface_group=0
   ap_scan=1
   network={
           ssid="YOUR_SSID"
           key_mgmt=WPA-PSK
           pairwise=CCMP TKIP
           group=CCMP TKIP
           psk="YOUR_PASSPHRASE"
           priority=2
   }
   ```

   `apply.sh` refuses to run if this file has no `network=` block — it will not
   strand the camera without a fallback.

2. Copy `community/` to the camera (SD card, `scp` from the rescue shell, or paste
   through telnet) and run:

   ```sh
   cd /path/to/community
   sh apply.sh
   sync
   reboot
   ```

3. Revert at any time:

   ```sh
   sh community/revert.sh && reboot
   ```

## Security notes

* **No credentials live in this repo.** `apply.sh` reads the existing
  `/etc/wpa_supplicant.conf`; it never writes an SSID or passphrase anywhere.
  Only Xiaomi/Sonix *factory defaults* appear in the docs (`root` / `ismart12`,
  `FangWifi` / `fangwifi`, `10.42.0.1`) — those are printed on the vendor firmware
  and are safe to publish.
* The camera has a busybox shell: **no `base64`, `nohup`, `setsid`, `at`**, and
  `head -N` / `cat -n` do not work (use `head -n N`). Scripts here avoid all of them.
* Run long jobs detached with:
  `start-stop-daemon -S -b -x /bin/sh -- -c '<command>'`

## Tested behaviour

* `sh -n` clean on every generated file; `apply.sh` is idempotent (re-running is a no-op).
* Boot after patching: camera joins the client network and obtains DHCP; `hostapd`
  is not running; WebAdmin (port 80/8000), telnet (23) and RTSP (554) all answer.
* Deliberately broken `wpa_supplicant.conf` → AP fallback returns `192.168.1.1`
  within ~20 s of boot.
