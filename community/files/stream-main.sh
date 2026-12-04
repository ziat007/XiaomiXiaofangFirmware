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

DEPLOY=/media/mmcblk0p1/deploy
CONF=$DEPLOY/stream.conf
LOG=$DEPLOY/stream.log
ATTEMPT=$DEPLOY/.attempt
STABLE=$DEPLOY/.stable

# defaults, overridable from $CONF
RES=1280x720
FPS=25
ISP_FPS=25
BITRATE=2048
QUEUE=5
PORT=554
PATH_URL=media/stream1
WATCHDOG=1
AUTH_FILE=$DEPLOY/rtsp_auth

[ -f "$CONF" ] && . "$CONF"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }

W=${RES%x*}
H=${RES#*x}
UP=$(cut -d. -f1 /proc/uptime)

# the SD card holds the binary and the logs; wait for it to be mounted
i=0
while [ ! -d "$DEPLOY" ] && [ $i -lt 20 ]; do sleep 1; i=$((i+1)); done
mkdir -p "$DEPLOY" 2>/dev/null

# --- hardware watchdog: turns a pipeline hang into an automatic reboot so the
#     boot-loop guard below can fall back to the stock server.
if [ "$WATCHDOG" = "1" ] && [ -c /dev/watchdog ]; then
    log "arming hardware watchdog (10s margin)"
    ( while :; do echo -n u > /dev/watchdog 2>/dev/null || exit 0; sleep 2; done ) &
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
    use_stock "safe mode"
    exit 0
fi

if [ ! -x "$DEPLOY/snx_rtsp_server" ]; then
    use_stock "snx_rtsp_server missing"
    exit 0
fi

rm -f "$STABLE"
touch "$ATTEMPT"

ARGS="-W $W -H $H -F $FPS -i $ISP_FPS -b $BITRATE -Q $QUEUE -a -u $PATH_URL -P $PORT"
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
      log "snx_rtsp_server stable (pid $SNX_PID)"
  fi ) &

( while [ -d "/proc/$SNX_PID" ]; do sleep 5; done
  log "snx_rtsp_server exited unexpectedly; next boot will use sonix-proj" ) &

exit 0
