#!/bin/sh
# Hang watchdog for the Xiaomi Xiaofang (GrumpyMeow firmware).
#
# The camera occasionally stops responding (upstream issue #38) while the kernel
# keeps running. Pinging the default gateway is a cheap way to detect "the WiFi
# stack or the app died": after FAILS consecutive failures the box is rebooted.
#
# Installed to /etc/watchdog.sh by apply.sh, run every 5 minutes from cron:
#   */5 * * * * /bin/sh /etc/watchdog.sh > /dev/null 2>&1
#
# Override the gateway without editing this file:
#   GW=192.168.1.1 /bin/sh /etc/watchdog.sh

GW="${GW:-192.168.1.1}"
FAILS=3
STATE=/var/run/netfail

if ping -c 2 -W 3 "$GW" > /dev/null 2>&1; then
    [ -f "$STATE" ] && rm -f "$STATE"
    exit 0
fi

N=1
[ -f "$STATE" ] && N=$(( $(cat "$STATE") + 1 ))
echo "$N" > "$STATE"

logger -t watchdog "gateway $GW unreachable ($N/$FAILS)"

if [ "$N" -ge "$FAILS" ]; then
    logger -t watchdog "rebooting after $N failed checks"
    sync
    reboot
fi

exit 0
