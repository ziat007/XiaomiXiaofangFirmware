#!/bin/sh
# Restore everything apply.sh changed, using the .pre-xfcust backups.
# Run on the camera as root, then reboot.

RC_LOCAL=/etc/init.d/rc.local
INITTAB=/etc/inittab
UDHCPD_CONF=/etc/udhcpd.conf
WATCHDOG=/etc/watchdog.sh
CRON_BOOT=/etc/web/cron.hourly
CRON_LIVE=/var/spool/cron/crontabs/root

log() { echo "[xfcust] $*"; }

[ "$(id -u)" = "0" ] || { echo "must run as root" >&2; exit 1; }

if [ -f "$RC_LOCAL.pre-xfcust" ]; then
    cp -p "$RC_LOCAL.pre-xfcust" "$RC_LOCAL"
    log "restored $RC_LOCAL"
else
    log "no backup of $RC_LOCAL - leaving it alone"
fi

if [ -f "$INITTAB.pre-xfcust" ]; then
    cp -p "$INITTAB.pre-xfcust" "$INITTAB"
    log "restored $INITTAB"
fi

# Remove the cron lines this toolkit added
for f in "$CRON_BOOT" "$CRON_LIVE"; do
    [ -f "$f" ] || continue
    grep -v 'xfcust\|/etc/watchdog.sh\|ntpdate -b -s pool.ntp.org' "$f" > "$f.tmp"
    mv "$f.tmp" "$f"
done
log "cron entries removed"

[ -f "$WATCHDOG" ] && rm -f "$WATCHDOG" && log "removed $WATCHDOG"
[ -f "$UDHCPD_CONF" ] && mv "$UDHCPD_CONF" "$UDHCPD_CONF.removed" && log "removed $UDHCPD_CONF"

BOA_CONF=/etc/boa/boa.conf
if [ -f "$BOA_CONF.pre-xfcust" ]; then
    cp -p "$BOA_CONF.pre-xfcust" "$BOA_CONF"
    log "restored $BOA_CONF"
fi
[ -f /etc/motiond.sh ] && rm -f /etc/motiond.sh && log "removed /etc/motiond.sh"
[ -f /etc/nightmode.sh ] && rm -f /etc/nightmode.sh && log "removed /etc/nightmode.sh"
[ -f /etc/setmask.sh ] && rm -f /etc/setmask.sh && log "removed /etc/setmask.sh"
# also drop the nightmode cron line
for f in "$CRON_BOOT" "$CRON_LIVE"; do
    [ -f "$f" ] || continue
    grep -v '/etc/nightmode.sh' "$f" > "$f.tmp" 2>/dev/null && mv "$f.tmp" "$f"
done

killall crond 2>/dev/null
crond 2>/dev/null
sync

log "reverted. Reboot to return to the original AP-only behaviour: reboot"
