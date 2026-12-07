#!/bin/sh
# On-device day/night ISP profile switching (v4: NR3D + DRC + AE tuning,
# sharper detail, OSD off - the OSD renderer on this build overflows the
# frame and cannot be sized down, so the burned-in timestamp was removed).
# imagesetting.cgi crashes on this SoC, so ISP params applied via /proc/isp.

hour=$(date +%H)
hour=${hour#0}

is_day=0
is_twilight=0
if [ "$hour" -ge 6 ] && [ "$hour" -le 15 ]; then is_day=1; fi
if [ "$hour" -eq 16 ] || [ "$hour" -eq 17 ]; then is_twilight=1; fi

if [ "$is_day" -eq 1 ]; then
  # DAY profile (AE on, auto exposure)
  echo 0x20 > /proc/isp/filter/contrast
  echo 6 > /proc/isp/filter/sharpness
  echo 0x40 > /proc/isp/filter/saturation
  echo 0x40 > /proc/isp/filter/brightness
  echo 0x0 > /proc/isp/filter/hue
  echo 0x64 > /proc/isp/filter/gamma
  echo 0x1 > /proc/isp/awb/enable
  echo 0x1 > /proc/isp/ae/enable
  echo 0x7a120 > /proc/isp/ae/exp_time
  echo 0x1200 > /proc/isp/ae/gain
  echo 8 > /proc/isp/ae/min_fps
  echo 0x2 > /proc/isp/nr3d/intensity
  echo 0x10 > /proc/isp/drc/intensity
  # Motion-detector sensitivity: the day profile can take the low threshold.
  echo 0x10 > /proc/isp/md/0/threshold
  echo 0x10 > /proc/isp/md/1/threshold
elif [ "$is_twilight" -eq 1 ]; then
  # TWILIGHT profile
  echo 0x24 > /proc/isp/filter/contrast
  echo 6 > /proc/isp/filter/sharpness
  echo 0x30 > /proc/isp/filter/saturation
  echo 0x48 > /proc/isp/filter/brightness
  echo 0x0 > /proc/isp/filter/hue
  echo 0x64 > /proc/isp/filter/gamma
  echo 0x1 > /proc/isp/awb/enable
  echo 0x1 > /proc/isp/ae/enable
  echo 0x90000 > /proc/isp/ae/exp_time
  echo 0x1200 > /proc/isp/ae/gain
  echo 6 > /proc/isp/ae/min_fps
  echo 0x3 > /proc/isp/nr3d/intensity
  echo 0x10 > /proc/isp/drc/intensity
  # Slightly raised MD threshold: dim scene, more sensor noise.
  echo 0x18 > /proc/isp/md/0/threshold
  echo 0x18 > /proc/isp/md/1/threshold
else
  # NIGHT profile (IR-optimized, AE off, fixed exposure)
  echo 0x28 > /proc/isp/filter/contrast
  echo 5 > /proc/isp/filter/sharpness
  # No IR-cut filter, so night is chroma-noise dominated: go mono. The encoder
  # then spends its bitrate on luma detail instead of noise in the colour planes.
  echo 0x0 > /proc/isp/filter/saturation
  echo 0x48 > /proc/isp/filter/brightness
  echo 0x0 > /proc/isp/filter/hue
  echo 0x64 > /proc/isp/filter/gamma
  echo 0x0 > /proc/isp/awb/enable
  echo 0x0 > /proc/isp/ae/enable
  echo 0x100000 > /proc/isp/ae/exp_time
  echo 0x1200 > /proc/isp/ae/gain
  echo 5 > /proc/isp/ae/min_fps
  echo 0x6 > /proc/isp/nr3d/intensity
  echo 0x10 > /proc/isp/drc/intensity
  # Highest MD threshold of the three profiles: fixed long exposure +
  # gain 0x1200 makes single cells flicker, and the 12-cell floor in motiond
  # still leaves plenty of margin above the 17-18 cells real motion produces.
  echo 0x20 > /proc/isp/md/0/threshold
  echo 0x20 > /proc/isp/md/1/threshold
fi

# The OSD renderer in this firmware overflows the 1080p frame (the timestamp
# runs off the right edge, and the smaller size renders corrupt glyphs), so it
# is disabled here. Re-enable with: echo 0x1 > /proc/isp/osd/0/enable
echo 0x0 > /proc/isp/osd/0/enable
echo 0x0 > /proc/isp/osd/1/enable

logger -t nightmode "applied profile for hour $hour" 2>/dev/null
