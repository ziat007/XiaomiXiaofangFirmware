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

## Exposure hardening

`apply.sh` removes the vendor cloud client, but the camera is still an embedded
box with a **root telnet daemon on a fixed password** and boa basic auth on every
URL. Two independent layers keep that off everything except the machines that
actually need it.

### On the camera: narrow inbound filter

`files/firewall.sh` restricts exactly four ports to the admin/application
networks and drops them from everywhere else:

| Port | Service | Allowed from |
|---|---|---|
| 23 | telnet | `192.168.0.0/24`, `192.168.60.0/24`, `192.168.61.0/24` |
| 8000 | boa (WebAdmin + `/motion/state.json`) | same |
| 554 | RTSP | same |
| 8004 | talkback `audiosink` | same |

```sh
iptables -F INPUT                      # image boots with an empty table
# ACCEPT -p tcp -s <net> --dport <port>  for every net x port
# DROP   -p tcp --dport <port>           for every port
```

Deliberate choices:

- **Only those four ports are filtered.** The INPUT policy stays `ACCEPT`, so a
  mistake cannot make the camera unreachable through some unrelated path, and
  outbound/established traffic is untouched.
- **Rules are rebuilt from scratch on every run**, so the script is idempotent and
  safe to call at boot; it ends up as 18 rules (3 nets x 4 ports + 4 drops).
- Installed as `/etc/firewall.sh` (chmod 755) and called from the **end of
  `/etc/init.d/rc.local`**. `/var/spool` does not survive a reboot, so cron is the
  wrong place; `rc.local` is where the rest of the boot services live.
- Allowed networks are VLAN 0 (admin), VLAN 60 (dockge/go2rtc + pre-roll service)
  and VLAN 61 (Home Assistant).

Verify it survived a cold boot with `iptables -L INPUT -n | head`, or simply
confirm that a host outside those networks cannot open port 23.

### On the router: no outbound internet

The camera has no business talking to the internet, and it is the only device on
its VLAN that should be isolated. On OPNsense the interface is `opt4` (VLAN 30),
and the rules for that host are, in order:

1. **pass** `192.168.30.50` → `192.168.0.0/16` (all local VLANs, so go2rtc, Home
   Assistant, NTP and the admin LAN still work);
2. **block** `192.168.30.50` → `any`, logged;
3. the existing catch-all pass for the rest of the VLAN.

```text
seq 1203  pass   192.168.30.50 -> 192.168.0.0/16
seq 1303  block  192.168.30.50 -> any            (log)
...       pass   VLAN 30 net    -> any
```

Keep the block scoped to the single address: the same VLAN carries the Matter
server, a SwitchBot hub, ESP32 Bluetooth proxies and the Yeelight bulbs, which do
need the internet. New rules land at the bottom, so the block has to be moved
above the VLAN catch-all pass.

Confirmed on the camera: `ping 8.8.8.8` is 100 % loss while dockge, Home
Assistant and the gateway all answer, and NTP still synchronises from the local
server (stratum 2).
