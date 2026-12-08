#!/bin/sh
# Speak a phrase through the Xiaofang camera speaker.
#
#   sh /config/xiaofang_say.sh "some words"
#
# The core container's ffmpeg cannot fetch HTTPS (it exits with code 8 trying
# to open the translate_tts URL), so python3 downloads the MP3 and ffmpeg only
# decodes the local file. The camera side (audiosink on TCP 8004) wants raw
# 8000 Hz 8-bit unsigned mono PCM.
LOG=/config/say.log
P="$1"

: > "$LOG"
if [ -z "$P" ]; then
    echo "empty phrase, nothing to say" >> "$LOG"
    exit 2
fi

python3 - "$P" <<'PYEOF' >> "$LOG" 2>&1
import sys, urllib.parse, urllib.request

phrase = sys.argv[1]
url = ("https://translate.google.com/translate_tts?ie=UTF-8&client=tw-ob&tl=en&q="
       + urllib.parse.quote(phrase))
req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
data = urllib.request.urlopen(req, timeout=15).read()
with open("/tmp/say.mp3", "wb") as fh:
    fh.write(data)
print("downloaded %d bytes" % len(data))
PYEOF

if [ ! -s /tmp/say.mp3 ]; then
    echo "download failed, aborting" >> "$LOG"
    exit 3
fi

ffmpeg -nostdin -y -i /tmp/say.mp3 -f u8 -ar 8000 -ac 1 tcp://192.168.30.50:8004 >> "$LOG" 2>&1
echo "ffmpeg rc=$?" >> "$LOG"
