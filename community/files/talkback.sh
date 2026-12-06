#!/bin/sh
# talkback.sh - one-way audio INTO the camera's speaker.
#
# The amplifier stays silent unless the I2S GPIO helper module is loaded:
#   snx_i2s_gpio.ko  ->  /dev/snx_aud_gpio  ->  gpio_ms1 can switch the amp on.
# Stock rc.local (and GrumpyMeow's) never loads it, which is why the vendor
# twowayaudio binary fails with "Open file is fail!" and nothing is audible.
#
# Once the amp is on, audiosink accepts a TCP connection and pipes the bytes
# straight into /dev/dsp.  The DAC on this board is 8 kHz, 8-bit unsigned,
# mono - send raw PCM with those parameters (see twa_beeps.py in the repo).

DEPLOY=/media/mmcblk0p1/deploy
MOD=/lib/modules/2.6.35.12/kernel/drivers/snx_i2s_gpio.ko
PORT=8004

# Wait for the SD card - audiosink lives there because / is read-only cramfs.
i=0
while [ ! -x "$DEPLOY/audiosink" ] && [ "$i" -lt 60 ]; do
    sleep 1
    i=$((i + 1))
done

if [ ! -x "$DEPLOY/audiosink" ]; then
    echo "talkback: $DEPLOY/audiosink missing, speaker disabled" > /dev/console
    exit 0
fi

if [ ! -e /dev/snx_aud_gpio ]; then
    insmod "$MOD" 2>/dev/null
    if [ -e /dev/snx_aud_gpio ]; then
        logger -t talkback "loaded snx_i2s_gpio, /dev/snx_aud_gpio present"
    else
        logger -t talkback "insmod snx_i2s_gpio failed - speaker will be silent"
    fi
fi

# gpio_ms1 exits 1 even on success, so the exit code says nothing.
/bin/gpio_ms1 -n 7 -m 1 -v 1 2>/dev/null

if [ ! -e /dev/dsp ]; then
    logger -t talkback "/dev/dsp missing, speaker disabled"
    exit 0
fi

# One client at a time; a new connection replaces the previous one.
"$DEPLOY/audiosink" "$PORT" > /tmp/asink.log 2>&1 &
logger -t talkback "audiosink listening on $PORT"
