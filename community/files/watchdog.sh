#!/bin/sh
# Watchdog: restart sonix-proj if dead, reboot after 3 consecutive gateway failures.
GW="${GW:-192.168.1.1}"
FAILFILE=/var/run/netfail
# Restart sonix-proj if it died (keeps RTSP up)
if ! ps | grep -q "[s]onix-proj"; then
  logger -t watchdog "sonix-proj not running, restarting"
  /bin/sonix-proj > /tmp/sp.log 2>&1 &
fi
if ping -c 2 -W 3 "$GW" >/dev/null 2>&1; then
  rm -f "$FAILFILE"
  exit 0
fi
n=0
[ -f "$FAILFILE" ] && n=$(cat "$FAILFILE" 2>/dev/null)
n=$((n + 1))
echo "$n" > "$FAILFILE"
logger -t watchdog "gateway $GW unreachable ($n/3)"
if [ "$n" -ge 3 ]; then
  sync
  reboot
fi