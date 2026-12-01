#!/bin/sh
# On-device day/night ISP profile switching.
# The firmware's imagesetting.cgi crashes on this SoC (illegal instruction),
# so ISP params are applied directly via /proc/isp.
# Runs hourly from cron (and once at boot from rc.local).

hour=$(date +%H)
hour=${hour#0}

case "$hour" in
  6|7|8|9|10|11|12|13|14|15)
    # DAY profile
    echo 0x20 > /proc/isp/filter/contrast
    echo 3 > /proc/isp/filter/sharpness
    echo 0x40 > /proc/isp/filter/saturation
    echo 0x40 > /proc/isp/filter/brightness
    echo 0x0 > /proc/isp/filter/hue
    echo 0x64 > /proc/isp/filter/gamma
    echo 0x1 > /proc/isp/awb/enable
    echo 8 > /proc/isp/ae/min_fps
    ;;
  16|17)
    # TWILIGHT profile
    echo 0x24 > /proc/isp/filter/contrast
    echo 3 > /proc/isp/filter/sharpness
    echo 0x30 > /proc/isp/filter/saturation
    echo 0x48 > /proc/isp/filter/brightness
    echo 0x0 > /proc/isp/filter/hue
    echo 0x64 > /proc/isp/filter/gamma
    echo 0x1 > /proc/isp/awb/enable
    echo 6 > /proc/isp/ae/min_fps
    ;;
  *)
    # NIGHT profile (IR-optimized: AWB off, low saturation, higher exposure)
    echo 0x28 > /proc/isp/filter/contrast
    echo 4 > /proc/isp/filter/sharpness
    echo 0x14 > /proc/isp/filter/saturation
    echo 0x48 > /proc/isp/filter/brightness
    echo 0x0 > /proc/isp/filter/hue
    echo 0x64 > /proc/isp/filter/gamma
    echo 0x0 > /proc/isp/awb/enable
    echo 5 > /proc/isp/ae/min_fps
    ;;
esac
logger -t nightmode "applied profile for hour $hour" 2>/dev/null
