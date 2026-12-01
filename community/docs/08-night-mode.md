# 08 — Night mode via ISP procfs (no CGI needed)

The firmware's `imagesetting.cgi` crashes on the SN98660AFG (`Illegal instruction`),
and the `daylight` binary prints `Not use daylight in this machine` — so the stock
day/night image-profile switching never runs on this hardware. The IR-cut filter is
also absent, so "night mode" here means **ISP tuning for IR illumination**, not a
hardware switch.

## How it works

`/proc/isp/` exposes the ISP parameters as writable files. `/etc/nightmode.sh`
applies a profile based on the current hour:

| Hours | Profile | AWB | AE | Saturation | Brightness | Contrast | Sharpness | min_fps | NR3D | DRC |
|---|---|---|---|---|---|---|---|---|---|---|
| 6–15 | Day | on | on (exp 0x7a120, gain 0x780) | 0x40 (64) | 0x40 (64) | 0x20 (32) | 3 | 8 | 0x2 | 0x10 |
| 16–17 | Twilight | on | on (exp 0x7a120, gain 0x1200) | 0x30 (48) | 0x48 (72) | 0x24 (36) | 3 | 6 | 0x3 | 0x10 |
| 0–5, 18–23 | Night (IR-optimized) | off | off (fixed exp 0x100000, gain 0x1200) | 0x14 (20) | 0x48 (72) | 0x28 (40) | 4 | 5 | 0x6 | 0x10 |

Night profile: AWB off (prevents IR color tint), low saturation (IR is near-monochrome),
higher brightness/contrast/sharpness, lower min_fps (longer exposure for dark scenes).

## Running it

- Installed to `/etc/nightmode.sh` by `apply.sh` (section 8c).
- Runs once at boot (rc.local) and hourly via cron (`0 * * * * /bin/sh /etc/nightmode.sh`).
- Manual: `/bin/sh /etc/nightmode.sh` — applies the profile for the current hour.
- Verify: `cat /proc/isp/awb/enable` (0x0 = night, 0x1 = day), `cat /proc/isp/filter/saturation`.

## Tuning

Edit `/etc/nightmode.sh` and adjust the hex values (contrast 0x00–0x40, saturation 0x00–0x7f,
brightness 0x00–0x7f, sharpness 0–6, hue 0x00–0xff, gamma 0x00–0xff, min_fps integer).
Re-run `/bin/sh /etc/nightmode.sh` to apply immediately.

## Privacy mask (bonus, same interface)

`/proc/isp/pm/` exposes `enable`, `mask`, `color` — the ISP privacy mask can be
enabled and configured from the shell without the (crashing) `private_mask.cgi`:

    echo 1 > /proc/isp/pm/enable
    echo 0x000000 > /proc/isp/pm/color
    echo "0x... 0x... 0x... 0x... 0x... 0x..." > /proc/isp/pm/mask

A helper script is provided at `community/files/setmask.sh`:

    setmask.sh on 0x000000 0x... 0x... 0x... 0x... 0x... 0x...
    setmask.sh off
    setmask.sh status

Mask geometry is ISP-specific (6 hex ints = 3 regions x 2 coords). Use WebAdmin's
Private Mask editor first, then read back `/proc/isp/pm/mask` to capture the value,
then replicate via `setmask.sh`.

## Limitations

- No IR-cut filter → colors in daylight may be slightly pink if IR LEDs are always on.
- No auto IR-LED control (no software GPIO); LEDs are hardware-fixed.
- Profile switches only on the hour (cron), not continuously.
path">
C:\Users\Samuel\AppData\Local\Temp\opencode\xiaofang-fork\community\docs\08-night-mode.md