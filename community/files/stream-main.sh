#!/bin/sh
# stream-main.sh - start the camera's stream server.
#
# Prefers snx_rtsp_server (Live555 based, H.264 + A-law audio) and falls back
# to the stock sonix-proj when disabled, or when a previous attempt never
# stabilised.
#
# Do not restart the video pipeline in place: on this SoC an unclean codec
# shutdown can leave the encoder unusable until the next power cycle, so
# changes are applied by editing stream.conf and rebooting.
#
# WATCHDOG: leave this at 0. The snx_wdt driver resets the SoC when the timer
# is starved, and opening/closing /dev/watchdog from a shell loop is enough to
# put the board into a reset loop that never reaches WiFi init - which also
# means the boot-loop guard below can never run. A pipeline hang needs a
# manual power cycle; that is strictly better than an unreachable camera.

DEPLOY=/media/mmcblk0p1/deploy
CONF=$DEPLOY/stream.conf
# Log to tmpfs, not the SD card: this file is appended on every boot and the
# card is the only persistent store we have (firmware lives on cramfs + jffs2).
# Losing the log on reboot is cheaper than wearing the card out.
LOG=/tmp/stream.log
ATTEMPT=$DEPLOY/.attempt
STABLE=$DEPLOY/.stable

# defaults, overridable from $CONF.
# 1920x1080 @ 20 fps is the sensor's native mode and the same frame rate as
# 720p, so there is no reason to downscale. The ISP is fixed at 20 fps in the
# prebuilt driver; -F and -i above 20 produce nothing extra. -b 4096 is a safe
# ceiling (the server allocates bitrate<<8 bytes for its output buffer, so
# -b 16384 asks for 4 MB on a 36 MB device and fails to boot).
RES=1920x1080
FPS=20
ISP_FPS=20
BITRATE=4096
QUEUE=10
# Keyframe interval in frames. Default in snx_rtsp_server is the fps (1 s at 20).
# 10 halves the wait for the first IDR a new viewer needs.
GOP=10
PORT=554
PATH_URL=media/stream1
WATCHDOG=0
# Image orientation, 0-3: bit0 mirrors horizontally, bit1 mirrors vertically.
# Written to /proc/isp/mirror-flip/mode before the server starts, so a
# ceiling- or wall-mounted camera can be corrected without touching the ISP
# by hand. It also flips the motion-cell grid and the privacy mask, so masks
# must be set in the flipped coordinate space.
FLIP=0
AUTH_FILE=$DEPLOY/rtsp_auth

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }

# the SD card holds the binary, the config and the logs; wait for it to mount
i=0
while [ ! -d "$DEPLOY" ] && [ $i -lt 60 ]; do sleep 1; i=$((i+1)); done
mkdir -p "$DEPLOY" 2>/dev/null
[ -d "$DEPLOY" ] || echo "stream-main: $DEPLOY missing after 60s, using stock server" > /dev/console

[ -f "$CONF" ] && . "$CONF"

W=${RES%x*}
H=${RES#*x}
UP=$(cut -d. -f1 /proc/uptime)

# --- hardware watchdog (off by default, see the warning at the top).
#     The fd is opened once and held open: the driver resets the SoC if it is
#     closed without the magic-close sequence.
if [ "$WATCHDOG" = "1" ] && [ -c /dev/watchdog ]; then
    log "arming hardware watchdog (10s margin, fd held open)"
    ( exec 3>/dev/watchdog || exit 0
      while :; do printf u >&3 2>/dev/null || break; sleep 2; done
      sleep 86400 ) &
else
    log "hardware watchdog not used (stock rc.local removes the module)"
fi

use_stock() {
    log "starting stock /bin/sonix-proj ($1)"
    /bin/sonix-proj >/dev/null 2>&1 &
}

# --- safety valve: touch DISABLE_SNX on the SD card to always use sonix-proj
if [ -f "$DEPLOY/DISABLE_SNX" ]; then
    use_stock "DISABLE_SNX present"
    exit 0
fi

# --- boot loop guard
if [ -f "$ATTEMPT" ] && [ ! -f "$STABLE" ]; then
    log "boot=$UP previous snx attempt did not stabilise -> SAFE MODE"
    rm -f "$ATTEMPT"
    sync
    use_stock "safe mode"
    exit 0
fi

if [ ! -x "$DEPLOY/snx_rtsp_server" ]; then
    use_stock "snx_rtsp_server missing"
    exit 0
fi

rm -f "$STABLE"
touch "$ATTEMPT"
sync

# Note: /proc/isp/sensor/rate is writable but the ISP driver resets it to the
# sensor's configured mode (0x14 = 20 fps) as soon as the codec opens the
# pipeline, so 20 fps is a hard ceiling at every resolution on this SoC.

# Orientation, before the encoder starts. 0x1 mirrors horizontally, 0x2
# vertically, 0x3 both. Applied live, so it also takes effect without a reboot.
if [ -w /proc/isp/mirror-flip/mode ]; then
    eval "cur=\$(cat /proc/isp/mirror-flip/mode)"
    if [ "$cur" != "0x$FLIP" ] && [ "$cur" != "$FLIP" ]; then
        echo "0x$FLIP" > /proc/isp/mirror-flip/mode
        log "mirror-flip set to 0x$FLIP"
    fi
fi

ARGS="-W $W -H $H -F $FPS -i $ISP_FPS -b $BITRATE -Q $QUEUE -g $GOP -a -u $PATH_URL -P $PORT"
if [ -s "$AUTH_FILE" ]; then
    ARGS="$ARGS -A $(cat "$AUTH_FILE")"
fi

log "boot=$UP starting snx_rtsp_server $ARGS"
cd "$DEPLOY" || exit 0
LD_LIBRARY_PATH="$DEPLOY/lib" ./snx_rtsp_server $ARGS >> "$LOG" 2>&1 &
SNX_PID=$!

( sleep 60
  if [ -d "/proc/$SNX_PID" ]; then
      touch "$STABLE"
      sync
      log "snx_rtsp_server stable (pid $SNX_PID)"
  fi ) &

( while [ -d "/proc/$SNX_PID" ]; do sleep 5; done
  log "snx_rtsp_server exited unexpectedly; next boot will use sonix-proj" ) &

exit 0
