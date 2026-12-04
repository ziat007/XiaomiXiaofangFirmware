#!/bin/sh
# install-stream.sh - run on the camera to install the guarded stream launcher.
# Served from http://192.168.0.3:8888/ during bring-up.

set -e
# Base URL of the host serving stream-main.sh (a machine the camera can reach).
# Override on the command line:  BASE=http://10.0.0.5:8888 sh install-stream.sh
BASE=${BASE:-http://192.168.0.3:8888}
DEPLOY=/media/mmcblk0p1/deploy
RCLOCAL=/etc/init.d/rc.local

mkdir -p "$DEPLOY/lib"
cd "$DEPLOY"

wget -q -O stream-main.sh $BASE/stream-main.sh
chmod +x stream-main.sh

# rtsp credentials live on the device only; the repo documents the mechanism
if [ ! -f "$DEPLOY/rtsp_auth" ]; then
    echo "cam:$(od -An -tx1 -N 12 /dev/urandom | tr -d ' \n')" > "$DEPLOY/rtsp_auth"
fi

if [ ! -f "$DEPLOY/stream.conf" ]; then
    cat > "$DEPLOY/stream.conf" <<'EOF'
# stream profile, applied at boot by /etc/stream-main.sh
# measured: 1920x1080 ~9 fps, 1280x720 ~13 fps, 640x480 ~18 fps
RES=1280x720
FPS=25
ISP_FPS=25
BITRATE=2048
QUEUE=5
PORT=554
PATH_URL=media/stream1
WATCHDOG=1
EOF
fi

cp -f stream-main.sh /etc/stream-main.sh
chmod +x /etc/stream-main.sh

# keep the stock rc.local for rollback
[ -f "$RCLOCAL.pre-snx" ] || cp -f "$RCLOCAL" "$RCLOCAL.pre-snx"

# swap the stream launcher, and stop removing the watchdog module
awk '
  $0 == "/bin/sonix-proj &" {
      print "# stock server disabled by /etc/stream-main.sh";
      print "/etc/stream-main.sh >/dev/null 2>&1 &";
      next
  }
  $0 ~ /^rmmod snx_wdt/ {
      print "# watchdog module kept: /etc/stream-main.sh feeds it";
      next
  }
  { print }
' "$RCLOCAL.pre-snx" > /tmp/rc.local.new

cat /tmp/rc.local.new > "$RCLOCAL"
rm -f /tmp/rc.local.new

echo "--- launcher lines in rc.local ---"
grep -n "sonix-proj\|stream-main\|snx_wdt" "$RCLOCAL"
sync
echo "INSTALL_DONE"
