#!/bin/sh
# install-stream.sh - run on the camera to install the guarded stream launcher.
# Served from http://192.168.0.3:8888/ during bring-up.
# Portable for this busybox: no awk, no od. Uses hexdump/md5sum/sed/tr/cut only.

BASE=${BASE:-http://192.168.0.3:8888}
DEPLOY=/media/mmcblk0p1/deploy
RCLOCAL=/etc/init.d/rc.local

set -e

mkdir -p "$DEPLOY/lib"
cd "$DEPLOY"

# the SD copy is preferred so this works with no network at all
if [ -f "$DEPLOY/stream-main.sh" ]; then
    echo "using $DEPLOY/stream-main.sh"
else
    wget -q -O stream-main.sh $BASE/stream-main.sh || { echo "ABORT: no stream-main.sh and no network"; exit 1; }
fi
chmod +x stream-main.sh

# rtsp credentials live on the device only; the repo documents the mechanism
if [ ! -s "$DEPLOY/rtsp_auth" ] || [ -z "$(cut -d: -f2- "$DEPLOY/rtsp_auth")" ]; then
    PASS=$( (date +%s; echo $$; cat /proc/uptime) | md5sum | cut -c1-16 )
    echo "cam:$PASS" > "$DEPLOY/rtsp_auth"
    chmod 600 "$DEPLOY/rtsp_auth"
fi

if [ ! -f "$DEPLOY/stream.conf" ]; then
    cat > "$DEPLOY/stream.conf" <<'EOF'
# stream profile, applied at boot by /etc/stream-main.sh
# 1080p and 720p both run at the sensor's fixed 20 fps, so 1080p is free.
# -i must equal -F; the ISP is pinned to 20 fps by the prebuilt driver.
RES=1920x1080
FPS=20
ISP_FPS=20
BITRATE=4096
QUEUE=10
PORT=554
PATH_URL=media/stream1
# 0 = do not touch /dev/watchdog. See the warning at the top of stream-main.sh:
# feeding it from a shell loop can put the board in a reset loop.
WATCHDOG=0
EOF
fi

# sanity: the binary and its libs must be on the SD card before we switch over
if [ ! -x "$DEPLOY/snx_rtsp_server" ]; then
    echo "ABORT: $DEPLOY/snx_rtsp_server missing or not executable"
    exit 1
fi

cp -f stream-main.sh /etc/stream-main.sh
chmod +x /etc/stream-main.sh

# keep the stock rc.local for rollback (only once)
[ -f "$RCLOCAL.pre-snx" ] || cp -f "$RCLOCAL" "$RCLOCAL.pre-snx"

# swap the stream launcher. The stock "rmmod snx_wdt" line is deliberately
# left alone: removing the watchdog module is what keeps a pipeline hang from
# turning into an unreachable reset loop.
NEW=/tmp/rc.local.new
: > $NEW
while IFS= read -r line || [ -n "$line" ]; do
    if [ "$line" = "/bin/sonix-proj &" ]; then
        echo "# stock server disabled by /etc/stream-main.sh" >> $NEW
        echo "/etc/stream-main.sh >/dev/null 2>&1 &" >> $NEW
    else
        echo "$line" >> $NEW
    fi
done < "$RCLOCAL.pre-snx"

if grep -q "stream-main.sh" $NEW; then
    cat $NEW > "$RCLOCAL"
    echo "rc.local rewritten from $RCLOCAL.pre-snx"
else
    echo "ABORT: did not find the '/bin/sonix-proj &' line; rc.local left alone"
    rm -f $NEW
    exit 1
fi
rm -f $NEW

echo "--- launcher lines in rc.local ---"
grep -n "sonix-proj\|stream-main\|snx_wdt" "$RCLOCAL"
echo "--- stream.conf ---"
cat "$DEPLOY/stream.conf"
sync
echo "INSTALL_DONE"
