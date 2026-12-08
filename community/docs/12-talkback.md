# Talkback: audio into the camera's speaker

The Xiaofang has a speaker and a working DAC, but **stock firmware never turns the
amplifier on**, and the vendor daemon that is supposed to do it is broken. This
document covers what is actually going on and how to get audio out of the camera.

Everything here was verified on the iSC5 (SN98660AFG, GrumpyMeow v0.002).

---

## 1. Why nothing is audible out of the box

The board routes the SoC's audio output through an amplifier that is switched by
GPIO 7 of the "audio I2S GPIO" block. That block is a kernel module,
`snx_i2s_gpio.ko`, and **it is not loaded by stock rc.local**. Without it:

- `/dev/snx_aud_gpio` does not exist;
- `/bin/gpio_ms1 -n 7 -m 1 -v 1` cannot open its device and prints
  `Open file is fail!` / `Write file is fail` / `Close file is fail`;
- the amplifier stays off, so writes to `/dev/dsp` succeed but play into nothing.

You can confirm it in one line:

```sh
ls /dev/snx_aud_gpio 2>/dev/null || echo "amp module missing"
```

## 2. The vendor `twowayaudio` daemon cannot work

`/bin/twowayaudio` (32 KB, TCP 8004, config `/etc/twowayaudio.conf` with a single
`listen_port 8004`) is the vendor's client for this. It:

1. opens `/dev/dsp` **at startup** and keeps it open (fd 3);
2. on each client connection, tries to open `/dev/dsp` **again** and fails.

Its own log shows the sequence:

```
Twowayaudio: Get a client from 192.168.0.3 fd:6 Now have 1 clients.
Twowayaudio:enable DAC
Open file is fail!
Write file is fail
Close file is fail
Twowayaudio: Loss a client :192.168.0.3 fd:6 Now have 0 clients.
```

So even with the module loaded the shipped daemon drops every sample. Do not
bother with it - replace it with the sink below.

## 3. The audio format

Measured on the device: `dd if=/dev/zero of=/dev/dsp bs=1600 count=5` takes
**1.02 s** for 8000 bytes, i.e. ~7.8 kB/s. The DAC is therefore

```
8000 Hz, 8-bit unsigned, mono
```

16-bit audio will play at double speed and sound like noise. Speaker volume is
an ALSA control on card 0 (`snx_audio`), range 0..15; stock is 8 and unmuted.

## 4. `audiosink` - 100 lines of C that just work

`files/audiosink.c` listens on a TCP port, accepts one client at a time, opens
`/dev/dsp` **per client**, and pipes the bytes through. Build it statically with
the SDK toolchain:

```sh
arm-linux-gcc -static -O2 -o audiosink audiosink.c
```

Deploy it to the SD card (`/media/mmcblk0p1/deploy/audiosink`, chmod 755 - `/` is
read-only cramfs so it cannot live in `/usr/bin`), then run:

```sh
insmod /lib/modules/2.6.35.12/kernel/drivers/snx_i2s_gpio.ko
/bin/gpio_ms1 -n 7 -m 1 -v 1
/media/mmcblk0p1/deploy/audiosink 8004
```

`gpio_ms1` exits 1 even when it succeeds - ignore the exit code.

`files/talkback.sh` does all of the above, waits for the SD card to mount, and is
safe to call from `rc.local`:

```sh
/etc/talkback.sh >/dev/null 2>&1 &
```

## 5. Sending audio

The protocol is a raw PCM stream with **no handshake** - connect and write. Any
of these work:

```sh
# a WAV/TTS file, converted on the fly
ffmpeg -nostdin -y -i message.wav -f u8 -ar 8000 -ac 1 tcp://192.168.30.50:8004

# a test tone (see files/twa_beeps.py for the generator)
python3 twa_beeps.py
```

`twa_beeps.py` sends five 880 Hz beeps and is the quickest way to check the
whole chain; it paces the writes at playback speed so the receive buffer never
overruns.

### Home Assistant

go2rtc has no backchannel for this port, so there is no dashboard microphone
widget. The practical integration is a `shell_command` that plays a file which
is already on disk:

```yaml
shell_command:
  xiaofang_say: >-
    ffmpeg -nostdin -y -i /media/xiaofang/message.wav
    -f u8 -ar 8000 -ac 1 tcp://192.168.30.50:8004
```

Drop any WAV in `/media/xiaofang/` and call `shell_command.xiaofang_say`, or pair
it with an automation. A true live talkback would need a client that captures the
microphone and streams raw u8 PCM to port 8004.

This is tested working: with `message.wav` (1.5 s 880 Hz) on the media volume,
calling the service produced `audiosink: client 192.168.61.100` on the camera and
the tone was audible out of the speaker. Note the VLAN hop - Home Assistant runs
on VLAN 61 and the camera on VLAN 30, so TCP 8004 must be allowed between them,
the same as for the motion JSON on port 8000.

Verified after a full cold boot: `/etc/talkback.sh` runs at the end of `rc.local`, loads `snx_i2s_gpio` itself, switches GPIO 7 and starts `audiosink` on 8004, so the speaker is usable without any manual steps.

### Text to speech from Home Assistant

Typing into a helper is nicer than copying WAV files around. The working chain is:

```
input_text.xiaofang_say  ->  shell_command.xiaofang_say_tts  ->  /config/xiaofang_say.sh
                         ->  python3 downloads Google TTS mp3
                         ->  ffmpeg -f u8 -ar 8000 -ac 1 tcp://<camera>:8004
```

```yaml
# configuration.yaml
shell_command:
  xiaofang_say_tts: >-
    sh /config/xiaofang_say.sh '{{ states('input_text.xiaofang_say') }}'
```

`files/xiaofang_say.sh` takes the phrase as `$1`, fetches the MP3 with `python3`,
and pipes it through ffmpeg. Two things are easy to get wrong:

- **ffmpeg in the Home Assistant core container cannot open HTTPS URLs** — it
  exits with `return code: 8`. Do the download in `python3` (or `curl`) and give
  ffmpeg a local file.
- **The core container has no `curl`**; ffmpeg comes from the container image,
  while the HAOS host is the reverse (curl, no ffmpeg). `python3` + ffmpeg in the
  container is the combination that needs no extra packages.

The phrase is single-quoted in the YAML template, so keep it ASCII; anything
exotic should be written to the helper from an automation that already has the
text escaped. ffmpeg logs to `/config/say.log` (one line per run plus the usual
banner), which is the quickest way to tell a download failure from a network one.

Wire it to a script so it can be called by name and accepts a message:

```yaml
script:
  xiaofang_say:
    alias: "Xiaofang: say"
    mode: single
    fields:
      message: {required: true, selector: {text: {}}}
    sequence:
      - action: input_text.set_value
        target: {entity_id: input_text.xiaofang_say}
        data: {value: "{{ message }}"}
      - action: shell_command.xiaofang_say_tts
        data: {}
```

Because the script lives in `scripts.yaml`, `configuration.yaml` needs
`script: !include scripts.yaml` — without that line the script is saved by the UI
but never loaded, and `script.xiaofang_say` does not exist.

## 6. Limitations

- **One-way only.** The camera's microphone is a separate capture path; this
  document covers the speaker.
- **One client at a time.** A new connection displaces the current one.
- **Module must be loaded.** If `/dev/snx_aud_gpio` is missing after a firmware
  reflash, run the `insmod` line again - `talkback.sh` checks for it every boot.
- **Volume control** needs a tool: the stock image ships no `amixer`. `spkvol`
  (built from the SDK's `snx_audio_vol_ctl.c`) reads and sets it.
