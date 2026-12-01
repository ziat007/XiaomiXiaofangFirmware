# 01 - Joining your own WiFi (client / STA mode)

## Symptom

Firmware v0.002 always boots as an access point called `FangWifi`
(passphrase `fangwifi`) on `192.168.1.1`. The WebAdmin wireless page only offers
**master** and **adhoc** — there is no managed/client option, so the UI cannot
join your network. This is upstream issue #42 ("Can't connect to local wifi").

## Root cause

It is not `wpa_supplicant` — it is the tail of `/etc/init.d/rc.local`, which
unconditionally reconfigures `wlan0` as an AP on every boot:

```sh
ifconfig wlan0 192.168.1.1
hostapd -B -P /var/run/hostapd.pid /etc/hostapd.conf
udhcpd -f /etc/udhcpd.conf &
```

The third line is also broken by itself: **v0.002 ships no `/etc/udhcpd.conf`**,
so AP clients never get a DHCP lease and you have to configure a static IP.

Boot chain for reference:

```
/etc/inittab → /etc/init.d/rcS  (modprobe snx_vb2/vc/sd/wdt, run /etc/init.d/S??*)
             → /etc/init.d/S40network  (ifup -a)
             → /etc/init.d/rc.local
```

`/etc/network/interfaces` contains only the loopback stanza, so nothing else
configures `wlan0`.

## Fix

`apply.sh` comments out those three lines and appends this block:

```sh
ifconfig wlan0 down
iwconfig wlan0 mode managed
ifconfig wlan0 up
wpa_supplicant -Dwext -i wlan0 -c /etc/wpa_supplicant.conf -B
sleep 10
udhcpc -i wlan0 -b -t 5 -T 2
( sleep 8
  if ! ifconfig wlan0 | grep -q "inet addr"; then
    killall wpa_supplicant
    ifconfig wlan0 down
    iwconfig wlan0 mode master
    ifconfig wlan0 192.168.1.1 netmask 255.255.255.0 up
    hostapd -B -P /var/run/hostapd.pid /etc/hostapd.conf
    udhcpd -f /etc/udhcpd.conf &
  fi ) &
```

Notes:

* `-Dwext` is required — the RTL8188ETV driver on this kernel is a wext driver;
  `nl80211` fails (upstream issue #35).
* The background subshell is the safety net: if association or DHCP fails the
  camera returns to the original AP **within ~20 s of boot**, so a bad
  `wpa_supplicant.conf` never bricks it.
* There is exactly one wireless interface (`wlan0`). The wiki's "concurrent
  mode, wlan0 = client, wlan1 = AP" does not apply to this hardware.

## Configuring the network

Edit `/etc/wpa_supplicant.conf` (the file already exists and may already be
populated by a previous WebAdmin attempt):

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

`apply.sh` refuses to run when this file has no `network={}` / `ssid=` entry, so
it cannot strand the camera without a fallback.

## Verify

```sh
iwconfig wlan0          # Mode:Managed, ESSID:"YOUR_SSID"
ifconfig wlan0          # inet addr: ...
ps | grep -c hostapd    # 1 = only the grep itself, i.e. AP is off
```

Then reach the camera on its DHCP address: WebAdmin `http://<ip>/`, telnet
`<ip>:23`, RTSP `rtsp://<ip>:554/media/stream2`.

## Recovery

* No network at all → wait ~20 s after boot; `FangWifi` / `fangwifi` reappears on
  `192.168.1.1`.
* Telnet is open on `23` with the factory credentials `root` / `ismart12`.
* Full revert: `sh community/revert.sh` (restores `rc.local.pre-xfcust`) and reboot.
* Flash is only written on `sync`, so a power cut before `sync` loses the change,
  not the camera.
