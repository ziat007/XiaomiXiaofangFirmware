# 11 - Recovering a camera that will not boot

This document exists because I bricked one. The camera stopped answering on every
port, broadcast no AP, and needed a firmware reflash from the SD card. Everything
below is what actually worked, in order, with the dead ends removed.

Read [10-snx-rtsp-server.md](10-snx-rtsp-server.md) section 8 first if you are
here because of `/dev/watchdog` - that is the most common way to get a camera
that powers on, does nothing, and never appears on the network.

## 1. Confirm it is really dead

A camera that is hung looks identical to one that is on the wrong IP. Rule the
network out before you touch the hardware:

```powershell
# from a machine on the same VLAN as the camera
$p = New-Object System.Net.NetworkInformation.Ping
$p.Send("192.168.30.50", 1500).Status        # TimedOut = not answering
```

```powershell
# ports, all four should fail if it is hung
foreach ($port in 23,80,554,8000) {
    Test-NetConnection -ComputerName 192.168.30.50 -Port $port -InformationLevel Quiet
}
```

Then check whether it fell back to AP mode - the fallback is at 192.168.1.1 with
SSID `FangWifi`:

```powershell
netsh wlan show networks mode=bssid | Select-String -Pattern "FangWifi|34:ce:00"
```

If the AP is there, it is **not** bricked: connect and fix it over telnet
(section 5). If the AP is not there and the DHCP reservation has no active lease,
it died before the WiFi block in `rc.local` ran. That is a reflash.

A full subnet sweep is worth 30 seconds to rule out a moved address:

```powershell
1..254 | ForEach-Object {
    $p = New-Object System.Net.NetworkInformation.Ping
    if ($p.SendAsync("192.168.30.$_", 1200).Result.Status -eq "Success") { "192.168.30.$_" }
}
```

## 2. Stage the SD card

You need a FAT32 card the camera can read. Everything below lives on the card, so
the camera needs no network to recover.

```
E:\
  FIRMWARE_660R.bin          <- stock v0.002 image, ~12.7 MB
  deploy\
    snx_rtsp_server          <- optional, the stream binary
    lib\                     <- its shared libraries
    stream-main.sh
    stream.conf
    DISABLE_SNX              <- create this: forces stock sonix-proj on first boot
  restore\
    postflash.sh             <- one-shot restore, run after the reflash
    wpa_supplicant.conf      <- your WiFi credentials
    community\               <- copy of this toolkit (apply.sh etc.)
    install-stream.sh
    stream-main.sh
```

**Create `deploy\DISABLE_SNX` for the first boot after a reflash.** It makes the
launcher start stock `sonix-proj` instead of `snx_rtsp_server`, so you can prove
the camera is genuinely healthy before you risk the custom stream again. Delete
it later, when you want snx.

The firmware image is `FIRMWARE_660R.bin` (underscore). The name matters - the
bootloader looks for exactly that string in the card root.

All shell scripts must be **LF line endings**. CRLF makes busybox fail with
cryptic errors like `: not found` on lines that plainly exist.

## 3. Flash

1. Unplug the camera.
2. Insert the card.
3. **Hold the setup button down, then apply power, and keep holding** for several
   seconds after power comes on.
4. Wait ~3 minutes. The camera reboots itself into AP mode when it is done.

The failure mode to watch for: nothing happens, no AP appears, five minutes pass.
That means the button hold did not register and the bootloader never entered its
flash path - it just booted the broken firmware again. Retry with a firmer, longer
hold. This happened twice during my recovery; the third attempt worked.

## 4. Join the AP

The fresh firmware always boots as an access point:

* SSID `FangWifi`
* passphrase `fangwifi`
* camera at `192.168.1.1`

Windows, from an elevated prompt (the profile is at `fangwifi.xml` in the working
files of the project that produced this doc):

```powershell
netsh wlan add profile filename="fangwifi.xml" user=all
netsh wlan connect name=FangWifi ssid=FangWifi
Start-Sleep -Seconds 8
netsh wlan show interfaces          # State: connected, Signal: 99%
$p = New-Object System.Net.NetworkInformation.Ping
$p.Send("192.168.1.1", 2000).Status  # Success
```

Your wired connection stays up, so LAN access is unaffected while the WiFi
adapter is parked on the camera's AP.

## 5. Restore over telnet

```powershell
& .\cam_telnet.ps1 -HostIP 192.168.1.1 -Cmds @("sh /media/mmcblk0p1/restore/postflash.sh") -CmdTimeout 240000
```

`postflash.sh` copies `wpa_supplicant.conf`, runs `community/apply.sh`, then
`install-stream.sh`, and prints the resulting `rc.local` lines plus whether
`DISABLE_SNX` is present.

**Known trap:** `apply.sh` used `command -v` to probe for `wpa_supplicant` and
`udhcpc`. This busybox has no `command` builtin, so the probe always failed and
the script died with `ERROR: wpa_supplicant not found` even though the binary is
at `/sbin/wpa_supplicant`. It now uses `which`. If you have an older copy, patch
it on the card:

```sh
sed -i 's/^command -v /which /' /media/mmcblk0p1/restore/community/apply.sh
```

## 6. Reboot and verify

```sh
sync; reboot
```

Wait ~60 s. The camera leaves the AP, joins your IoT VLAN, and reappears on its
reserved address. Then check that the stock server is what is running:

```sh
date; ps | grep -E "sonix-proj|snx_rtsp" | grep -v grep
tail -n 5 /media/mmcblk0p1/deploy/stream.log
ls /media/mmcblk0p1/deploy/DISABLE_SNX
```

Expected: `/bin/sonix-proj` running, and a log line saying
`starting stock /bin/sonix-proj (DISABLE_SNX present)`.

Verify the picture itself, not just the process. On stock firmware `stream2` is
H.264 and `stream3` is MJPEG:

```powershell
C:\ffmpeg\bin\ffprobe.exe -v error -rtsp_transport tcp -select_streams v:0 `
  -show_entries stream=codec_name,width,height -of csv=p=0 `
  "rtsp://192.168.30.50:554/media/stream2"
# h264,640,480
```

`stream1` on stock firmware always fails with `height overflow` - that is the
corrupt SPS described in [10-snx-rtsp-server.md](10-snx-rtsp-server.md) section 1,
not a sign of damage.

## 7. Back to snx_rtsp_server

Once stock is confirmed working:

```sh
rm -f /media/mmcblk0p1/deploy/DISABLE_SNX
sync; reboot
```

After the reboot the launcher starts `snx_rtsp_server` and writes
`.stable` once it has survived 60 s. Confirm with:

```sh
ps | grep snx_rtsp | grep -v grep
tail -n 6 /media/mmcblk0p1/deploy/stream.log
```

The log should show a valid High-profile SPS (`profile-level-id=644029`) and
`snx_rtsp_server stable (pid NNN)`.

The stream is now at `rtsp://<user>:<pass>@192.168.30.50:554/media/stream1`, with
the credentials in `/media/mmcblk0p1/deploy/rtsp_auth`.

## 8. What you cannot recover

* The camera is not revertible to Xiaomi firmware. The bootloader was replaced.
* `cam-backup/` on the SD card is a **stock** `/etc` dump taken before any
  customisation. It restores the factory config, not your setup - your motion
  daemon, night mode and WiFi credentials are gone if you restore it.
* Nothing on the SD card survives a reformat. Keep the backup elsewhere too.

## 9. Checklist for next time

- [ ] `DISABLE_SNX` present before the first boot after any reflash
- [ ] `WATCHDOG=0` in `stream.conf`
- [ ] scripts have LF endings (`sh -n` on each before you trust them)
- [ ] `apply.sh` uses `which`, not `command -v`
- [ ] `rtsp_auth` has a non-empty password after the installer runs
- [ ] stock `stream2` verified before removing `DISABLE_SNX`
