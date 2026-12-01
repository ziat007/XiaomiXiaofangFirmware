# 05 - Services, ports and what `apply.sh` disables

## Process list on v0.002 (idle)

```
init, telnetd, boa -f /etc/boa/boa.conf, /usr/sbin/inetd,
/bin/http-tunneling-serv, /bin/sonix-proj, /bin/twowayaudio,
crond, /usr/bin/IspService, wpa_supplicant, getty ttyS0,
syslogd, klogd, timing_cali
```

| Process | What it is | Verdict |
|---|---|---|
| `sonix-proj` | stream/RTSP/ONVIF engine (28 MB VSZ) | required |
| `boa` | WebAdmin HTTP server | required |
| `telnetd` | root shell on 23 | required for admin |
| `crond` | cron | required (watchdog, NTP) |
| `http-tunneling-serv` | Sonix **cloud** P2P tunnel | **disabled** — useless without the vendor cloud |
| `twowayaudio` | audio back-channel for the mobile app | **disabled** — frees ~4.7 MB VSZ |
| `inetd` | only entry is `swat`, pointing at a nonexistent samba binary | **disabled** — dead weight |
| `getty ttyS0` | serial console | **disabled** (comment `ttyS0::respawn:` in `/etc/inittab`) |

The camera never had `SnOnvif` installed, so ONVIF is absent rather than broken.

## Ports

From `/etc/web/port_settings.conf`:

| Port | Service |
|---|---|
| 23 | telnet (root / `ismart12`) |
| 80, 8000 | WebAdmin (boa) |
| 443 | WebAdmin HTTPS — **legacy TLS/cert, modern browsers usually refuse it**; use HTTP |
| 554 | RTSP |
| 8080 | sonix-proj internal HTTP |
| 4500/4501 | RTSP over UDP (RTP) |
| 8004 | twowayaudio (disabled by `apply.sh`) |
| 901 | inetd (disabled by `apply.sh`) |
| 5000 | miniupnpd |
| 82 | SnOnvif (not installed) |

## Re-enabling something

Every disabled line was **commented**, not deleted. On the camera:

```sh
grep -n 'http-tunneling-serv\|twowayaudio\|inetd' /etc/init.d/rc.local
sed -i 's|^#\(/bin/http-tunneling-serv\)|\1|' /etc/init.d/rc.local
sync && reboot
```

Serial console: `sed -i 's|^#\?ttyS0::respawn|ttyS0::respawn|' /etc/inittab`

## About the web live view

The WebAdmin Live View page embeds the **VLC NPAPI/ActiveX plugin**
(`/usr/web/js/VLCobject.js`, `whereisaxvlc.js`). Chromium removed NPAPI in 2015
and never supported ActiveX, so modern browsers show *"this plugin is not
supported"*. All **settings** pages work fine; only Live View and Playback need
the plugin.

Use instead:

* VLC desktop → `rtsp://<ip>:554/media/stream2`
* go2rtc (`../examples/go2rtc/`) → browser viewing over WebRTC/HLS/MJPEG with no
  plugin at all
