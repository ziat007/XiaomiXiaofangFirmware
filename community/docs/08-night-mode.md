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
| 6–15 | Day | on | on (exp 0x7a120, gain 0x780) | 0x40 (64) | 0x40 (64) | 0x20 (32) | 6 | 8 | 0x2 | 0x10 |
| 16–17 | Twilight | on | on (exp 0x7a120, gain 0x1200) | 0x30 (48) | 0x48 (72) | 0x24 (36) | 6 | 6 | 0x3 | 0x10 |
| 0–5, 18–23 | Night (IR-optimized) | off | off (fixed exp 0x100000, gain 0x1200) | 0x14 (20) | 0x48 (72) | 0x28 (40) | 5 | 5 | 0x6 | 0x10 |

Sharpness is at its maximum in daylight: `/proc/isp/filter/sharpness` **clamps at 0x6**,
anything higher is silently truncated. At 1080p the difference between the stock 0x3 and
0x6 is obvious on edge detail (cables, wall texture), so the day and twilight profiles use
the maximum and the night profile uses 5 to avoid amplifying sensor noise.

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

## Hardware OSD is unusable at 1080p (disabled)

`/proc/isp/osd/0` and `/1` exist and accept text, but the renderer in this build is
broken for 1080p output, so `nightmode.sh` turns both regions off:

- `size 0x2` draws ~48 px glyphs that overflow the right edge of the frame
  (a timestamp renders as `2026/12/05 09:58:` and then gets cut).
- `size 0x1` renders corrupt glyphs inside a solid black bar.
- Setting `timestamp 0x0` and a custom `txt` still leaves the black bar with a
  mangled label.

    echo 0x0 > /proc/isp/osd/0/enable
    echo 0x0 > /proc/isp/osd/1/enable

Nothing is lost: Home Assistant overlays its own timestamp on the stream, and a
burned-in one only hurts readability at this resolution.

## Limitations

- No IR-cut filter → colors in daylight may be slightly pink if IR LEDs are always on.
- No auto IR-LED control (no software GPIO); LEDs are hardware-fixed.
- Profile switches only on the hour (cron), not continuously.
- Hardware OSD disabled — see above; do not build features that depend on it.
