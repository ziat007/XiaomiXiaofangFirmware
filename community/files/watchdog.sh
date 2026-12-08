#!/bin/sh
# Gateway watchdog + RTSP server supervision
GW="${GW:-192.168.30.1}"
FAILFILE=/var/run/netfail
DEPLOY=/media/mmcblk0p1/deploy

# --- RTSP server supervision ------------------------------------------------
# /etc/stream-main.sh owns the video pipeline. snx_rtsp_server and sonix-proj
# cannot share the codec: whichever starts second leaves the encoder with no
# frames, and the first one keeps answering RTSP with an empty stream.
# So only supervise - never cross-start one while the other is running.
if ps | grep -q "[s]nx_rtsp_server"; then
  : # snx_rtsp_server owns the codec, nothing to do
elif ps | grep -q "[s]onix-proj"; then
  : # stock server running, nothing to do
else
  # Nothing is serving video. A copy of stream-main.sh that lost its exec bit
  # (easy to do when pushing files over wget) makes rc.local fail silently, so
  # repair that first, then treat it as a normal recovery.
  if [ -f /etc/stream-main.sh ] && [ ! -x /etc/stream-main.sh ]; then
    chmod +x /etc/stream-main.sh
    sync
    logger -t watchdog "stream-main.sh was not executable, fixed"
  fi
  if [ -x /etc/stream-main.sh ] && [ ! -f "$DEPLOY/DISABLE_SNX" ] \
     && [ "$(cut -d. -f1 /proc/uptime)" -gt 240 ]; then
    # snx_rtsp_server is gone and the camera has been up a while: the codec is
    # almost certainly wedged. Only a clean reboot clears that.
    logger -t watchdog "snx_rtsp_server gone, rebooting to recover stream"
    sync
    reboot
  else
    logger -t watchdog "sonix-proj not running, restarting"
    /bin/sonix-proj > /tmp/sp.log 2>&1 &
  fi
fi

# --- Talkback supervision ---------------------------------------------------
# audiosink is independent of the video pipeline: if it dies, restart it rather
# than reboot. /etc/talkback.sh is idempotent - it loads snx_i2s_gpio only when
# /dev/snx_aud_gpio is missing and re-execs gpio_ms1, which is harmless.
if [ -x /etc/talkback.sh ] && [ ! -e "$DEPLOY/DISABLE_TALKBACK" ]; then
  if ! ps | grep -q "[a]udiosink"; then
    logger -t watchdog "audiosink gone, restarting talkback"
    /etc/talkback.sh >/dev/null 2>&1 &
  fi
fi

# --- Log hygiene ------------------------------------------------------------
# /tmp is RAM-backed and snx_rtsp_server writes a line per second (~1 MB/day),
# so an unattended camera slowly eats free memory. Truncate in place instead of
# rotating: the server inherits an append fd from stream-main.sh, and renaming
# the file would leave it writing to an unlinked inode.
if [ -f /tmp/stream.log ]; then
  sz=$(ls -l /tmp/stream.log 2>/dev/null | tr -s ' ' | cut -d' ' -f5)
  if [ -n "$sz" ] && [ "$sz" -gt 1048576 ]; then
    logger -t watchdog "truncating /tmp/stream.log ($sz bytes)"
    : > /tmp/stream.log
  fi
fi

# --- Gateway watchdog -------------------------------------------------------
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
