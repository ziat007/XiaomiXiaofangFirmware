#!/bin/sh
# On-device motion detection using the Sonix ISP motion-detection engine.
# Reads /proc/isp/md/<n>/block-reports - no external binary required.
#
# The ISP splits the frame into a 16x12 grid (192 cells, 120x90 px each at
# 1080p) and reports one bit per cell in block-reports. Each of the three
# windows has its own threshold; a cell sets its bit when the change in that
# cell exceeds that window's threshold.
#
# state.json is polled by Home Assistant (boa serves /tmp/motion at /motion):
#   {"motion":true,"ts":1759...,"last_motion":1759...,"windows":"010",
#    "cells":3,"uptime":3600,"memfree":14708,"load":"0.42","fps":20,
#    "svc":1,"talk":1}
# The last six fields are camera health: uptime in seconds, MemFree in kB, the
# 1-minute load average, the fps the video server last reported, whether
# snx_rtsp_server runs and whether the talkback sink runs. They are refreshed
# every HEALTH_EVERY polls even when nothing moves, so Home Assistant can tell
# "no motion" apart from "the camera is wedged" without a second request.
#
# MIN_CELLS suppresses noise (sensor noise and AE pumping set one cell now and
# then, and short 3-6 cell bursts happen on a completely empty scene). Measured
# idle floor on this hardware is 0-1 cells with bursts that can reach 6 cells
# on two consecutive polls, so the default is 12 cells *and* MIN_HITS=3
# consecutive polls - a two-poll spike must not count as an event, and a real
# person walking through sets 17-18 cells for several seconds.
#
# Every event is appended to events.log (start cells and peak cells for the
# run) so a false positive can be diagnosed later instead of guessed at.
#
# Snapshots are taken on the rising edge and then at most every SNAP_EVERY
# seconds while motion continues. Every request spawns a consumer on go2rtc,
# so firing one per second (the old behaviour) piled up sessions on the camera
# and eventually stalled the video.

STATE_DIR=/tmp/motion
SNAP_URL=${SNAP_URL:-http://192.168.60.37:1984/api/frame.jpeg?src=xiaofang}
SNAP_EVERY=${SNAP_EVERY:-10}
SNAP_TIMEOUT=${SNAP_TIMEOUT:-10}
CLEAR_AFTER=${CLEAR_AFTER:-4}
MIN_CELLS=${MIN_CELLS:-12}
# Consecutive polls that must exceed MIN_CELLS before motion is declared.
MIN_HITS=${MIN_HITS:-3}
# Seconds after startup to ignore motion while the ISP settles (re-init throws a
# large one-off burst that otherwise records a clip on every restart).
STARTUP_GRACE=${STARTUP_GRACE:-20}
KEEP_SNAPS=${KEEP_SNAPS:-5}
# Polls between health refreshes of state.json (1 poll = ~1 s).
HEALTH_EVERY=${HEALTH_EVERY:-10}
# Optional: force a threshold on every window (hex, e.g. 0x20). Empty = leave
# whatever the driver/WebAdmin configured.
MD_THRESHOLD=${MD_THRESHOLD:-}
# Optional: six hex words (the same row-major LSB-first packing the privacy
# mask uses: word = row/2, bit = (row%2)*16 + col) written to each window's
# block-masks. Masked cells are excluded from block-reports by the driver, so
# permanent noise sources (a road, a tree, a swinging cable) stop counting
# towards MIN_CELLS without blinding the whole window. Empty = leave as is.
# Example, ignore the top two rows:    MD_MASK="0xffff 0xffff 0x0 0x0 0x0 0x0"
MD_MASK=${MD_MASK:-}

mkdir -p "$STATE_DIR"

# Health values, refreshed by health() and embedded in every state write.
up=0
mf=0
ld=0.00
fps=0
svc=0
tlk=0

health() {
  up=$(cut -d. -f1 /proc/uptime 2>/dev/null)
  mf=$(sed -n 's/^MemFree: *\([0-9]*\).*/\1/p' /proc/meminfo 2>/dev/null | head -n 1)
  ld=$(cut -d' ' -f1 /proc/loadavg 2>/dev/null)
  # The video server prints "out ... fps: N, bandwidth: ..." once per second.
  # sed keeps every match, tail keeps the newest one.
  fps=$(sed -n 's/.*fps: *\([0-9][0-9]*\).*/\1/p' /tmp/stream.log 2>/dev/null | tail -n 1)
  svc=0
  ps | grep -q '[s]nx_rtsp_server' && svc=1
  tlk=0
  ps | grep -q '[a]udiosink' && tlk=1
  [ -z "$up" ] && up=0
  [ -z "$mf" ] && mf=0
  [ -z "$ld" ] && ld=0.00
  [ -z "$fps" ] && fps=0
}

write_state() {
  printf '{"motion":%s,"ts":%s,"last_motion":%s,"windows":"%s","cells":%s,"uptime":%s,"memfree":%s,"load":"%s","fps":%s,"svc":%s,"talk":%s}\n' \
    "$1" "$2" "$3" "$4" "$5" "$up" "$mf" "$ld" "$fps" "$svc" "$tlk" > "$STATE_DIR/state.json"
}

# Keep a rolling record of the last events so tuning is evidence based.
log_event() {
  printf '%s %s\n' "$1" "$2" >> "$STATE_DIR/events.log"
  tail -n 200 "$STATE_DIR/events.log" > "$STATE_DIR/events.log.tmp" 2>/dev/null &&
    mv -f "$STATE_DIR/events.log.tmp" "$STATE_DIR/events.log"
}

if [ -n "$MD_THRESHOLD" ]; then
  for w in 0 1 2; do
    [ -w "/proc/isp/md/$w/threshold" ] && echo "$MD_THRESHOLD" > "/proc/isp/md/$w/threshold"
  done
fi

if [ -n "$MD_MASK" ]; then
  for w in 0 1 2; do
    [ -w "/proc/isp/md/$w/block-masks" ] && echo "$MD_MASK" > "/proc/isp/md/$w/block-masks"
  done
fi

health
write_state false 0 0 "000" 0

clear=0
last=0
last_snap=0
motion_on=0
hits=0
peak=0
n=0
start_ts=$(date +%s)

while true; do
  br0=$(cat /proc/isp/md/0/block-reports 2>/dev/null)
  br1=$(cat /proc/isp/md/1/block-reports 2>/dev/null)
  br2=$(cat /proc/isp/md/2/block-reports 2>/dev/null)
  all="$br0 $br1 $br2"
  ts=$(date +%s)

  cells=$(echo "$all" | tr ' ' '\n' | grep -E '^0x' | grep -vc '^0x0$')

  w0=0; w1=0; w2=0
  echo "$br0" | grep -qE '0x[1-9a-fA-F]' && w0=1
  echo "$br1" | grep -qE '0x[1-9a-fA-F]' && w1=1
  echo "$br2" | grep -qE '0x[1-9a-fA-F]' && w2=1
  windows="$w0$w1$w2"

  if [ $((ts - start_ts)) -lt $STARTUP_GRACE ]; then
    cells=0
    hits=0
  fi

  if [ "$cells" -ge "$MIN_CELLS" ]; then
    hits=$((hits + 1))
  else
    hits=0
  fi

  if [ "$hits" -ge "$MIN_HITS" ]; then
    last=$ts
    clear=0
    [ "$cells" -gt "$peak" ] && peak=$cells
    write_state true "$ts" "$last" "$windows" "$cells"

    # Snapshot on the rising edge of an *event* (motion_on only clears once the
    # scene has been quiet for CLEAR_AFTER polls), then rate-limited while the
    # event continues. A single noisy dip must not count as a new event.
    if [ "$motion_on" -eq 0 ] || [ $((ts - last_snap)) -ge "$SNAP_EVERY" ]; then
      [ "$motion_on" -eq 0 ] && log_event "$ts start cells=$cells windows=$windows"
      motion_on=1
      last_snap=$ts
      (
        wget -q -T "$SNAP_TIMEOUT" -O "$STATE_DIR/snap_$ts.jpg" "$SNAP_URL" 2>/dev/null &&
        ls -t "$STATE_DIR"/snap_*.jpg 2>/dev/null | tail -n +$((KEEP_SNAPS + 1)) | xargs rm -f 2>/dev/null
      ) &
    fi
  else
    clear=$((clear + 1))
    if [ "$clear" -ge "$CLEAR_AFTER" ]; then
      [ "$motion_on" -eq 1 ] && log_event "$ts end peak=$peak"
      write_state false "$ts" "$last" "$windows" 0
      motion_on=0
      peak=0
    fi
  fi

  # Refresh health on a fixed cadence so state.json never goes stale while the
  # scene is quiet - an unchanging ts is then a real signal, not idleness.
  n=$((n + 1))
  if [ $((n % $HEALTH_EVERY)) -eq 0 ]; then
    health
    if [ "$motion_on" -eq 1 ]; then
      write_state true "$ts" "$last" "$windows" "$cells"
    else
      write_state false "$ts" "$last" "$windows" 0
    fi
  fi

  sleep 1
done
