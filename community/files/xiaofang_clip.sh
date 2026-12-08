#!/bin/sh
# Xiaofang clip fetcher with server-side pre-roll.
#
# The dockge pre-roll service keeps a ring of MPEG-TS segments from the
# go2rtc relay, so a clip can start before the motion trigger instead of
# at it.  Usage:  xiaofang_clip.sh [duration] [preroll]
#
# Falls back to a plain live recording if the service is unreachable.

DUR=${1:-30}
PRE=${2:-10}
DIR=/media/xiaofang
STAMP=$(date +%Y%m%d-%H%M%S)
OUT="$DIR/motion_$STAMP.mp4"

exec >/config/clip.log 2>&1
echo "--- $STAMP dur=$DUR pre=$PRE"

if python3 - "$DUR" "$PRE" "$OUT" <<'PYEOF'
import os
import sys
import urllib.request

dur, pre, out = sys.argv[1], sys.argv[2], sys.argv[3]
url = "http://192.168.60.37:8750/clip?dur=%s&pre=%s" % (dur, pre)
print("fetching " + url)
with urllib.request.urlopen(url, timeout=300) as resp:
    status = resp.status
    with open(out, "wb") as fh:
        while True:
            chunk = resp.read(65536)
            if not chunk:
                break
            fh.write(chunk)
size = os.path.getsize(out)
print("http=%s bytes=%d" % (status, size))
if size < 100000:
    raise SystemExit("clip too small")
PYEOF
then
    echo "pre-roll clip ok: $OUT"
    exit 0
fi

echo "pre-roll fetch failed, recording live only"
rm -f "$OUT"
if ffmpeg -nostdin -y -loglevel error -rtsp_transport tcp \
        -i rtsp://192.168.60.37:8554/xiaofang -t "$DUR" \
        -c:v copy -c:a aac -b:a 64k "$OUT"; then
    echo "fallback clip ok: $OUT"
    exit 0
fi

echo "fallback recording failed"
exit 1
