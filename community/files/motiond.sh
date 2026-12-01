#!/bin/sh
# On-device motion detection using the Sonix ISP motion-detection engine.
# Reads /proc/isp/md/<n>/block-reports (no external binary required).
STATE_DIR=/tmp/motion
mkdir -p "$STATE_DIR"
echo {"motion":false,"ts":0,"last_motion":0} > "$STATE_DIR/state.json"
CLEAR_AFTER=4
clear=0
last=0
while true; do
  br0=$(cat /proc/isp/md/0/block-reports 2>/dev/null)
  br1=$(cat /proc/isp/md/1/block-reports 2>/dev/null)
  br2=$(cat /proc/isp/md/2/block-reports 2>/dev/null)
  all="$br0 $br1 $br2"
  ts=$(date +%s)
  if echo "$all" | grep -qE "0x[1-9a-fA-F]"; then
    last=$ts
    echo {"motion":true,"ts":$ts,"last_motion":$last} > "$STATE_DIR/state.json"
    (wget -q -O "$STATE_DIR/snap_$ts.jpg" "http://192.168.60.37:1984/api/frame.jpeg?src=xiaofang" 2>/dev/null && ls -t "$STATE_DIR"/snap_*.jpg 2>/dev/null | tail -n +6 | xargs rm -f 2>/dev/null) &
    clear=0
  else
    clear=$((clear + 1))
    if [ "$clear" -ge "$CLEAR_AFTER" ]; then
      echo {"motion":false,"ts":$ts,"last_motion":$last} > "$STATE_DIR/state.json"
    fi
  fi
  sleep 1
done