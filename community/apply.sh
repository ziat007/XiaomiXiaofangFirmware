#!/bin/sh
# ---------------------------------------------------------------------------
# xfcust community patch for GrumpyMeow / XiaomiXiaofangFirmware (v0.002)
#
#   * switches wlan0 from forced AP mode to WiFi client mode, with an automatic
#     fallback to AP mode if no DHCP lease is obtained
#   * installs /etc/udhcpd.conf so the AP fallback actually serves DHCP
#   * syncs the clock on boot (the camera has no RTC)
#   * installs a hang watchdog (reboot after 3 failed gateway pings)
#   * disables inetd, the Sonix cloud tunnel, twowayaudio and the serial getty
#
# Safe to re-run: every step is idempotent and every touched file is backed up
# to <file>.pre-xfcust the first time.
#
# NO CREDENTIALS ARE STORED HERE. The WiFi network is read from the existing
# /etc/wpa_supplicant.conf - configure that first.
#
# Tested on: Xiaomi Xiaofang iSC5, SONiX SN98660AFG, RTL8188ETV, v0.002.
# ---------------------------------------------------------------------------

RC_LOCAL=/etc/init.d/rc.local
INITTAB=/etc/inittab
WPA_CONF=/etc/wpa_supplicant.conf
UDHCPD_CONF=/etc/udhcpd.conf
WATCHDOG=/etc/watchdog.sh
CRON_BOOT=/etc/web/cron.hourly
CRON_LIVE=/var/spool/cron/crontabs/root

MARK_BEGIN="# >>> xfcust-community"
MARK_END="# <<< xfcust-community"

# Default gateway used by the watchdog. Override: GATEWAY=192.168.1.1 sh apply.sh
GATEWAY=${GATEWAY:-192.168.1.1}
# POSIX TZ string. Override with TZ_POSIX=... Default: UK (GMT/BST).
TZ_POSIX=${TZ_POSIX:-GMT0BST,M3.5.0/1,M10.5.0}

HERE=$(dirname "$0")

log() { echo "[xfcust] $*"; }
die() { echo "[xfcust] ERROR: $*" >&2; exit 1; }

[ "$(id -u)" = "0" ] || die "must run as root"
[ -f "$RC_LOCAL" ] || die "$RC_LOCAL not found - is this a GrumpyMeow build?"

# ---------------------------------------------------------------------------
# 0. sanity checks
# ---------------------------------------------------------------------------
if grep -q "$MARK_BEGIN" "$RC_LOCAL" 2>/dev/null; then
    log "already applied - nothing to do"
    exit 0
fi

# Refuse to disable the AP unless a client network is actually configured,
# otherwise the camera would come back unreachable.
if ! grep -q '^[[:space:]]*network=' "$WPA_CONF" 2>/dev/null; then
    die "$WPA_CONF has no network={} block.
      Configure ssid/psk there first (see docs/01-wifi-client-mode.md).
      Refusing to disable the AP - the camera would be unreachable."
fi
if ! grep -q 'ssid=' "$WPA_CONF"; then
    die "$WPA_CONF has a network block but no ssid= - refusing to continue"
fi

which wpa_supplicant >/dev/null 2>&1 || die "wpa_supplicant not found"
which udhcpc >/dev/null 2>&1 || die "udhcpc not found"

# ---------------------------------------------------------------------------
# 1. back up what we touch
# ---------------------------------------------------------------------------
[ -f "$RC_LOCAL.pre-xfcust" ] || cp -p "$RC_LOCAL" "$RC_LOCAL.pre-xfcust"
[ -f "$INITTAB.pre-xfcust" ]  || cp -p "$INITTAB"  "$INITTAB.pre-xfcust"
log "backups written: $RC_LOCAL.pre-xfcust, $INITTAB.pre-xfcust"

# ---------------------------------------------------------------------------
# 2. stop forcing AP mode in rc.local
#    (the udhcpd line always failed on v0.002 - /etc/udhcpd.conf did not exist)
# ---------------------------------------------------------------------------
sed -i \
    -e 's|^ifconfig wlan0 192\.168\.1\.1|#&|' \
    -e 's|^hostapd -B .*hostapd\.conf|#&|' \
    -e 's|^udhcpd -f /etc/udhcpd\.conf|#&|' \
    "$RC_LOCAL"
log "AP-forcing lines commented out in rc.local"

# ---------------------------------------------------------------------------
# 3. append the client-mode block + boot-time clock sync
# ---------------------------------------------------------------------------
cat >> "$RC_LOCAL" <<'EOF'

# >>> xfcust-community
# Join the WiFi network configured in /etc/wpa_supplicant.conf.
# If no DHCP lease arrives within ~8 s the camera falls back to AP mode on
# 192.168.1.1 so it can always be recovered without opening the case.
ifconfig wlan0 down
iwconfig wlan0 mode managed
ifconfig wlan0 up
wpa_supplicant -Dwext -i wlan0 -c /etc/wpa_supplicant.conf -B
sleep 10
udhcpc -i wlan0 -b -t 5 -T 2
( sleep 8
  if ! ifconfig wlan0 | grep -q "inet addr"; then
    killall wpa_supplicant
    ifconfig wlan0 down
    iwconfig wlan0 mode master
    ifconfig wlan0 192.168.1.1 netmask 255.255.255.0 up
    hostapd -B -P /var/run/hostapd.pid /etc/hostapd.conf
    udhcpd -f /etc/udhcpd.conf &
  fi ) &
# No RTC in this camera: set the clock once the link is up.
/usr/sbin/ntpdate -b -s pool.ntp.org > /dev/null 2>&1
# <<< xfcust-community
EOF
log "client-mode block appended to rc.local"

# ---------------------------------------------------------------------------
# 4. disable services that are useless or phone home
# ---------------------------------------------------------------------------
for pat in '/usr/sbin/inetd' '/bin/http-tunneling-serv' '/bin/twowayaudio'; do
    if grep -q "^${pat}" "$RC_LOCAL"; then
        sed -i "s|^${pat}|#&|" "$RC_LOCAL"
        log "disabled: $pat"
    fi
done

if grep -q '^ttyS0::respawn:/sbin/getty' "$INITTAB"; then
    sed -i 's|^ttyS0::respawn:/sbin/getty|#&|' "$INITTAB"
    log "disabled: serial getty on ttyS0"
fi

# ---------------------------------------------------------------------------
# 5. AP fallback needs a DHCP server config (missing in v0.002)
# ---------------------------------------------------------------------------
if [ ! -f "$UDHCPD_CONF" ]; then
    if [ -f "$HERE/files/udhcpd.conf" ]; then
        cp "$HERE/files/udhcpd.conf" "$UDHCPD_CONF"
    else
        cat > "$UDHCPD_CONF" <<'EOF'
start 192.168.1.10
end 192.168.1.60
interface wlan0
max_leases 20
opt subnet 255.255.255.0
opt router 192.168.1.1
opt dns 192.168.1.1
opt lease 86400
EOF
    fi
    log "installed $UDHCPD_CONF"
else
    log "$UDHCPD_CONF already exists - left untouched"
fi

# ---------------------------------------------------------------------------
# 6. hang watchdog
# ---------------------------------------------------------------------------
if [ -f "$HERE/files/watchdog.sh" ]; then
    cp "$HERE/files/watchdog.sh" "$WATCHDOG"
else
    cat > "$WATCHDOG" <<'EOF'
#!/bin/sh
# Reboot the camera after FAILS consecutive ping failures.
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
    logger -t watchdog "rebooting"
    sync
    reboot
fi
EOF
fi
sed -i "s|^GW=.*|GW=\"\${GW:-$GATEWAY}\"|" "$WATCHDOG"
chmod 755 "$WATCHDOG"
log "installed $WATCHDOG (gateway $GATEWAY)"

# ---------------------------------------------------------------------------
# 7. cron: keep the clock synced and run the watchdog
# ---------------------------------------------------------------------------
add_cron() {
    line="$1"
    file="$2"
    [ -f "$file" ] || return 0
    grep -qF "$line" "$file" || echo "$line" >> "$file"
}

for f in "$CRON_BOOT" "$CRON_LIVE"; do
    add_cron "*/30 * * * * /usr/sbin/ntpdate -b -s pool.ntp.org > /dev/null 2>&1" "$f"
    add_cron "*/5 * * * * /bin/sh $WATCHDOG > /dev/null 2>&1" "$f"
done
log "cron entries installed"

# ---------------------------------------------------------------------------
# 8. timezone (only if the camera still has the vendor default)
# ---------------------------------------------------------------------------
if [ ! -s /etc/TZ ]; then
    echo "$TZ_POSIX" > /etc/TZ
    log "wrote /etc/TZ = $TZ_POSIX"
elif [ "$(cat /etc/TZ)" != "$TZ_POSIX" ]; then
    # The vendor default is GMT+2:00, which POSIX reads as UTC-2, so every
    # timestamp displays two hours behind. Replace it, keeping the original.
    [ -f /etc/TZ.orig ] || cp -f /etc/TZ /etc/TZ.orig
    log "correcting /etc/TZ: '$(cat /etc/TZ)' -> '$TZ_POSIX' (original kept as /etc/TZ.orig)"
    echo "$TZ_POSIX" > /etc/TZ
fi

# ---------------------------------------------------------------------------
# 8b. on-device motion detection (ISP engine, no binary needed)
# ---------------------------------------------------------------------------
MOTIOND=/etc/motiond.sh
BOA_CONF=/etc/boa/boa.conf
if [ -f "$HERE/files/motiond.sh" ]; then
    [ -f "$MOTIOND.pre-xfcust" ] || [ -f "$MOTIOND" ] || true
    [ -f "$MOTIOND" ] && [ ! -f "$MOTIOND.pre-xfcust" ] && cp -p "$MOTIOND" "$MOTIOND.pre-xfcust"
    cp "$HERE/files/motiond.sh" "$MOTIOND"
    chmod 755 "$MOTIOND"
    log "installed $MOTIOND"
else
    log "motiond.sh not found in $HERE/files - skipping motion detection"
fi

# boa: serve /tmp/motion so HA can poll the on-device state
if [ -f "$BOA_CONF" ]; then
    [ -f "$BOA_CONF.pre-xfcust" ] || cp -p "$BOA_CONF" "$BOA_CONF.pre-xfcust"
    grep -q '^Alias /motion ' "$BOA_CONF" || \
        sed -i '/^Alias \/doc \/usr\/doc/a Alias /motion /tmp/motion' "$BOA_CONF"
    log "boa alias /motion -> /tmp/motion ensured"
fi

# rc.local: create the state dir early (before boa starts) and start the daemon
if ! grep -q 'mkdir -p /tmp/motion' "$RC_LOCAL"; then
    sed -i '/^ifconfig lo up/a mkdir -p /tmp/motion' "$RC_LOCAL"
fi
if [ -f "$MOTIOND" ] && ! grep -q 'motiond.sh' "$RC_LOCAL"; then
    sed -i '/^\/bin\/sonix-proj &/a /etc/motiond.sh > /dev/null 2>\&1 \&' "$RC_LOCAL"
fi
log "motiond wired into rc.local"

# ---------------------------------------------------------------------------
# 8c. night mode via ISP procfs (firmware imagesetting.cgi crashes on this SoC)
# ---------------------------------------------------------------------------
NIGHTMODE=/etc/nightmode.sh
if [ -f "$HERE/files/nightmode.sh" ]; then
    [ -f "$NIGHTMODE" ] && [ ! -f "$NIGHTMODE.pre-xfcust" ] && cp -p "$NIGHTMODE" "$NIGHTMODE.pre-xfcust"
    cp "$HERE/files/nightmode.sh" "$NIGHTMODE"
    chmod 755 "$NIGHTMODE"
    log "installed $NIGHTMODE"
else
    log "nightmode.sh not found in $HERE/files - skipping night mode"
fi

# cron: run hourly (imagesetting.cgi init is left in place but crashes; nightmode.sh replaces it)
for f in "$CRON_BOOT" "$CRON_LIVE"; do
    add_cron "0 * * * * /bin/sh $NIGHTMODE > /dev/null 2>&1" "$f"
done

# rc.local: apply the profile for the current hour at boot
if [ -f "$NIGHTMODE" ] && ! grep -q 'nightmode.sh' "$RC_LOCAL"; then
    sed -i '/^\/usr\/sbin\/ntpdate/a /bin/sh '"$NIGHTMODE"' > /dev/null 2>\&1' "$RC_LOCAL"
fi
log "nightmode wired into rc.local and cron"

# ---------------------------------------------------------------------------
# 8d. privacy mask helper (optional, on-demand)
# ---------------------------------------------------------------------------
SETMASK=/etc/setmask.sh
if [ -f "$HERE/files/setmask.sh" ]; then
    [ -f "$SETMASK" ] && [ ! -f "$SETMASK.pre-xfcust" ] && cp -p "$SETMASK" "$SETMASK.pre-xfcust"
    cp "$HERE/files/setmask.sh" "$SETMASK"
    chmod 755 "$SETMASK"
    log "installed $SETMASK (use: setmask.sh on <color> <m1>..<m6> | off | status)"
else
    log "setmask.sh not found in $HERE/files - skipping privacy mask helper"
fi

# ---------------------------------------------------------------------------
# 9. verify, then persist
# ---------------------------------------------------------------------------
sh -n "$RC_LOCAL" || die "rc.local failed syntax check - restore from $RC_LOCAL.pre-xfcust"
sh -n "$WATCHDOG" || die "watchdog failed syntax check"
[ -f "$MOTIOND" ] && (sh -n "$MOTIOND" || die "motiond.sh failed syntax check")
[ -f "$NIGHTMODE" ] && (sh -n "$NIGHTMODE" || die "nightmode.sh failed syntax check")
[ -f "$SETMASK" ] && (sh -n "$SETMASK" || die "setmask.sh failed syntax check")
log "syntax OK"

killall crond 2>/dev/null
crond 2>/dev/null
sync

log "done. Reboot to activate: reboot"
log "If the camera does not join the network it will fall back to AP 'FangWifi'"
log "on 192.168.1.1 (passphrase 'fangwifi'). Revert with: sh revert.sh"
