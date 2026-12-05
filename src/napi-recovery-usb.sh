#!/bin/sh
# napi-recovery-usb: restore a clean Napi Linux from a USB stick, on the onboard SD NAND
# or on the SD card (chosen when the stick is built: /napirecovery/target = nand | sd).
#
# How it is used: Ethernet loopback plug in the onboard port + this USB stick (+ the SD card
# for the sd target), power on. U-Boot on the NAND sees the plug and boots USB first
# (usb mmc0 mmc1), so this system starts from the stick. It writes the image to the target,
# checks the system partitions, formats Data and stops with the LED on steadily. It never
# reboots: power off, pull the plug and the stick, power on.
#   nand: Napi Linux starts from the NAND. Take the SD card out: without the plug the board
#         boots the SD card first.
#   sd:   Napi Linux starts from the SD card (without the plug the SD card boots first).
#
# Repeat guard: the stick remembers the disk it restored (CID). If the board is started
# again with the plug and the stick still in, and Napi Linux never ran on that disk (Data
# untouched), nothing is written, the LED is on steadily.
#
# Blue LED: very fast blink = writing, steady = done (power off, pull the plug and the stick),
# slow 1 s blink = error (log in /napirecovery/log on the stick).
set -u

STORE=/napirecovery
MANIFEST=$STORE/image/manifest
LOGDIR=$STORE/log
STATE=$STORE/state
TARGET=$(cat "$STORE/target" 2>/dev/null || echo nand)

LED=$(ls -d /sys/class/leds/*blue* 2>/dev/null | head -n 1)
LED=${LED:-/sys/class/leds/none}

mkdir -p "$LOGDIR" "$STATE"
LOG=$LOGDIR/recovery-$TARGET-$(date +%Y%m%d-%H%M%S).log
exec >>"$LOG" 2>&1
echo "== napi-recovery-usb $(date -Is), target $TARGET"

modprobe ledtrig-timer 2>/dev/null || true

led() {
	[ -d "$LED" ] || return 0
	case $1 in
	work) echo timer >"$LED/trigger"; echo 60 >"$LED/delay_on"; echo 60 >"$LED/delay_off" ;;
	done) echo none >"$LED/trigger"; echo 1 >"$LED/brightness" ;;
	fail) echo timer >"$LED/trigger"; echo 1000 >"$LED/delay_on"; echo 1000 >"$LED/delay_off" ;;
	esac
}

fail() {
	echo "FAILED: $*"
	led fail
	sync
	exit 1
}

led work

# RK3308: emmc = mmc@ff490000 (the SD NAND), sdmmc = mmc@ff480000 (the SD card slot).
case $TARGET in
nand) CTRL=ff490000.mmc; WHAT="SD NAND"; AFTER="pull the plug, the stick and the SD card" ;;
sd) CTRL=ff480000.mmc; WHAT="SD card"; AFTER="pull the plug and the stick, leave the SD card in" ;;
*) fail "unknown target '$TARGET' in $STORE/target (nand or sd)" ;;
esac

# The target disk: the mmc disk on that controller. Never the disk we run from.
DISK=""
for b in /sys/block/mmcblk[0-9]; do
	case $(readlink -f "$b/device") in */$CTRL/*) DISK=/dev/${b##*/} ;; esac
done
[ -n "$DISK" ] && [ -b "$DISK" ] || fail "no $WHAT ($CTRL)"
ROOTDISK=/dev/$(lsblk -n -o PKNAME "$(findmnt -n -o SOURCE /)")
[ "$DISK" != "$ROOTDISK" ] || fail "running from the $WHAT itself, refusing to overwrite it"
CID=$(cat "/sys/block/${DISK##*/}/device/cid" 2>/dev/null || echo unknown)
echo "$WHAT: $DISK (cid $CID, $(($(cat /sys/block/${DISK##*/}/size) / 2048)) MiB), running from $ROOTDISK"

[ -r "$MANIFEST" ] || fail "no manifest $MANIFEST"
. "$MANIFEST"
ZIP=$STORE/image/$IMAGE_ZIP
LAYOUT=$STORE/image/$IMAGE_LAYOUT
[ -r "$ZIP" ] || fail "no image $ZIP"
[ -r "$LAYOUT" ] || fail "no partition layout $LAYOUT"
echo "image: $IMAGE_ZIP ($IMAGE_NAME)"

# The system partitions plus some room for Data must fit.
NEED=$((DATA_START + 262144))
[ "$(cat /sys/block/${DISK##*/}/size)" -ge "$NEED" ] || fail "$WHAT too small: need at least $((NEED / 2048)) MiB"

part() { echo "${DISK}p$1"; }

# Data never used: only lost+found in it (Napi Linux fills it on its first start).
data_untouched() {
	d=$(part "$DATA_PART")
	[ -b "$d" ] || return 1
	mkdir -p /run/nr-data
	mount -o ro "$d" /run/nr-data 2>/dev/null || return 1
	n=$(ls -A /run/nr-data | grep -vx lost+found | wc -l)
	umount /run/nr-data
	[ "$n" -eq 0 ]
}

if [ -f "$STATE/restored-$CID" ]; then
	if data_untouched; then
		echo "this $WHAT is already restored and Napi Linux has not run on it yet: not writing again."
		echo "Power off, $AFTER, power on."
		led done
		sync
		exit 0
	fi
	echo "this $WHAT was restored before and has been used since: restoring again"
	rm -f "$STATE/restored-$CID"
	sync
fi

sha_of() {
	dd if="$DISK" bs=4M iflag=skip_bytes,count_bytes skip=$(($1 * 512)) count=$(($2 * 512)) status=none |
		sha256sum | cut -d' ' -f1
}

system_matches() {
	for n in $CHECK_PARTS; do
		eval "start=\$P${n}_START size=\$P${n}_SIZE want=\$P${n}_SHA"
		got_start=$(cat /sys/block/${DISK##*/}/${DISK##*/}p$n/start 2>/dev/null || echo none)
		got_size=$(cat /sys/block/${DISK##*/}/${DISK##*/}p$n/size 2>/dev/null || echo none)
		if [ "$got_start" != "$start" ] || [ "$got_size" != "$size" ]; then
			echo "partition $n: start/size $got_start/$got_size, image $start/$size"
			return 1
		fi
		[ "$(sha_of "$start" "$size")" = "$want" ] || { echo "partition $n: checksum differs"; return 1; }
		echo "partition $n: matches"
	done
}

# Old partitions of the SD card may be automounted: unmount them first.
for p in "$DISK"p*; do
	[ -b "$p" ] && umount "$p" 2>/dev/null
done

echo "writing the image to $DISK"
unzip -p "$ZIP" | dd of="$DISK" bs=4M conv=fsync status=none || fail "write image"
sfdisk --no-reread -q --wipe never --wipe-partitions never "$DISK" <"$LAYOUT" || fail "partition table"
blockdev --rereadpt "$DISK" || true
udevadm settle
echo "partition table written, Data up to the end of the $WHAT"
system_matches || fail "the written system does not match the image"
mkfs.ext4 -F -q -L Data "$(part "$DATA_PART")" || fail "mkfs Data"
echo "Data formatted"

touch "$STATE/restored-$CID"
sync
echo "DONE $(date -Is): power off, $AFTER, power on"
led done
