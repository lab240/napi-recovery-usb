#!/bin/sh
# napi-recovery-nand: restore a clean Napi Linux on the onboard SD NAND from a USB stick.
#
# How it is used: Ethernet loopback plug in the onboard port + this USB stick, power on.
# U-Boot on the NAND sees the plug and boots USB first (usb mmc0 mmc1), so this system
# starts from the stick. It writes the image to the NAND, checks the system partitions,
# formats Data and stops with the LED on steadily. It never reboots: power off, pull the
# plug and the stick, power on - Napi Linux starts from the NAND.
#
# Repeat guard: the stick remembers the NAND it restored (CID). If the board is started
# again with the plug and the stick still in, and Napi Linux never ran on that NAND (Data
# untouched), nothing is written, the LED is on steadily.
#
# Blue LED: very fast blink = writing, steady = done (power off, pull the plug and the stick),
# slow 1 s blink = error (log in /napirecovery/log on the stick).
set -u

STORE=/napirecovery
MANIFEST=$STORE/image/manifest
LOGDIR=$STORE/log
STATE=$STORE/state
NAND_CTRL=ff490000.mmc

LED=$(ls -d /sys/class/leds/*blue* 2>/dev/null | head -n 1)
LED=${LED:-/sys/class/leds/none}

mkdir -p "$LOGDIR" "$STATE"
LOG=$LOGDIR/recovery-nand-$(date +%Y%m%d-%H%M%S).log
exec >>"$LOG" 2>&1
echo "== napi-recovery-nand $(date -Is)"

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

# The NAND: the mmc disk on the eMMC controller. Never the disk we run from.
NAND=""
for b in /sys/block/mmcblk[0-9]; do
	case $(readlink -f "$b/device") in */$NAND_CTRL/*) NAND=/dev/${b##*/} ;; esac
done
[ -n "$NAND" ] && [ -b "$NAND" ] || fail "no SD NAND ($NAND_CTRL)"
ROOTDISK=/dev/$(lsblk -n -o PKNAME "$(findmnt -n -o SOURCE /)")
[ "$NAND" != "$ROOTDISK" ] || fail "running from the NAND itself, refusing to overwrite it"
CID=$(cat "/sys/block/${NAND##*/}/device/cid" 2>/dev/null || echo unknown)
echo "NAND: $NAND (cid $CID), running from $ROOTDISK"

[ -r "$MANIFEST" ] || fail "no manifest $MANIFEST"
. "$MANIFEST"
ZIP=$STORE/image/$IMAGE_ZIP
LAYOUT=$STORE/image/$IMAGE_LAYOUT
[ -r "$ZIP" ] || fail "no image $ZIP"
[ -r "$LAYOUT" ] || fail "no partition layout $LAYOUT"
echo "image: $IMAGE_ZIP ($IMAGE_NAME)"

part() { echo "${NAND}p$1"; }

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
		echo "this NAND is already restored and Napi Linux has not run on it yet: not writing again."
		echo "Power off, pull the plug and the stick, power on."
		led done
		sync
		exit 0
	fi
	echo "this NAND was restored before and has been used since: restoring again"
	rm -f "$STATE/restored-$CID"
	sync
fi

sha_of() {
	dd if="$NAND" bs=4M iflag=skip_bytes,count_bytes skip=$(($1 * 512)) count=$(($2 * 512)) status=none |
		sha256sum | cut -d' ' -f1
}

system_matches() {
	for n in $CHECK_PARTS; do
		eval "start=\$P${n}_START size=\$P${n}_SIZE want=\$P${n}_SHA"
		got_start=$(cat /sys/block/${NAND##*/}/${NAND##*/}p$n/start 2>/dev/null || echo none)
		got_size=$(cat /sys/block/${NAND##*/}/${NAND##*/}p$n/size 2>/dev/null || echo none)
		if [ "$got_start" != "$start" ] || [ "$got_size" != "$size" ]; then
			echo "partition $n: start/size $got_start/$got_size, image $start/$size"
			return 1
		fi
		[ "$(sha_of "$start" "$size")" = "$want" ] || { echo "partition $n: checksum differs"; return 1; }
		echo "partition $n: matches"
	done
}

echo "writing the image to $NAND"
unzip -p "$ZIP" | dd of="$NAND" bs=4M conv=fsync status=none || fail "write image"
sfdisk --no-reread -q --wipe never --wipe-partitions never "$NAND" <"$LAYOUT" || fail "partition table"
blockdev --rereadpt "$NAND" || true
udevadm settle
echo "partition table written, Data up to the end of the NAND"
system_matches || fail "the written system does not match the image"
mkfs.ext4 -F -q -L Data "$(part "$DATA_PART")" || fail "mkfs Data"
echo "Data formatted"

touch "$STATE/restored-$CID"
sync
echo "DONE $(date -Is): power off, pull the plug and the stick, power on"
led done
