# 04 - Back up the flash before you experiment

The custom firmware is **not officially reversible to stock**, and this camera
has no USB recovery. Before changing anything, dump every MTD partition to the SD
card. It costs nothing and takes a minute.

## Layout (`cat /proc/mtd` on v0.002)

| Device | Size | Name | Contains |
|---|---|---|---|
| mtd0 | 0xC0000 (768 KB) | `uboot` | bootloader |
| mtd1 | 0x300000 (3 MB) | `kernel` | kernel + initramfs |
| mtd2 | 0x700000 (7 MB) | `rootfs` | squashfs root |
| mtd3 | 0x400000 (4 MB) | `rescue` | rescue rootfs |
| mtd4 | 0x100000 (1 MB) | `etc` | **jffs2, writable, ordinary config lives here** |
| mtd5 | 0x40000 (256 KB) | `userconfig` | user settings |

`/etc` is a real writable partition — that is why the WiFi patch survives
reboots — while `/` is a read-only squashfs (100 % "full" is normal).

## Script

Insert a FAT32 SD card (mounted at `/media/mmcblk0p1`), then:

```sh
mkdir -p /media/mmcblk0p1/cam-backup
cd /media/mmcblk0p1/cam-backup

for p in 0 1 2 3 4 5; do
    n=$(grep "^mtd$p:" /proc/mtd | sed 's/.*"\(.*\)"/\1/')
    dd if=/dev/mtd$p of=mtd$p-$n.bin bs=4096 2>/dev/null
done

tar -cf etc-backup.tar /etc
md5sum *.bin *.tar > MD5SUMS
sync
ls -l
```

Run it detached if your telnet session might drop:

```sh
start-stop-daemon -S -b -x /bin/sh -- -c '/path/to/backup.sh > /tmp/backup.log 2>&1'
```

A complete set is ~16 MB of flash plus ~1 MB for the `/etc` tarball.

## Restoring a partition

```sh
flash_eraseall /dev/mtd4
dd if=/media/mmcblk0p1/cam-backup/mtd4-etc.bin of=/dev/mtd4 bs=4096
```

Restoring `mtd0`/`mtd1`/`mtd2` needs a matching bootloader and is a last resort —
a bad write there requires a SPI programmer (CH341A + SOIC8 clip), which is
exactly what this backup exists to avoid needing.

## Also worth keeping

* `/etc/sonix/asic_sources.xml.orig` — copy of the stream config before experiments.
* The `FIRMWARE_660R.bin` you flashed, so you can rebuild the SD card.
