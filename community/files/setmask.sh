#!/bin/sh
# Privacy mask helper for the Sonix ISP (works on this hardware,
# unlike private_mask.cgi which crashes with Illegal instruction).
# Usage:
#   setmask.sh on <color_hex> <m1> <m2> <m3> <m4> <m5> <m6>
#   setmask.sh off
#   setmask.sh status
# mask values are 6 hex integers. Color is 0xRRGGBB.
case "$1" in
  on)
    echo 0x1 > /proc/isp/pm/enable
    echo "$2" > /proc/isp/pm/color
    echo "$3 $4 $5 $6 $7 $8" > /proc/isp/pm/mask
    echo "privacy mask enabled: color=$2 mask=$3 $4 $5 $6 $7 $8"
    ;;
  off)
    echo 0x0 > /proc/isp/pm/enable
    echo "privacy mask disabled"
    ;;
  status)
    echo "enable=$(cat /proc/isp/pm/enable) color=$(cat /proc/isp/pm/color) mask=$(cat /proc/isp/pm/mask)"
    ;;
  *)
    echo "usage: setmask.sh on <color> <m1>..<m6> | off | status"
    ;;
esac