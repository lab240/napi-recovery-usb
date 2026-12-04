#!/bin/sh
# Pack Napi Linux for the recovery stick: a zip with the system partitions, the manifest
# (their checksums) and the partition layout.
#
#   ./build-napilinux-zip.sh [napilinux-….rootfs.img.xz]
#
# Without an argument Napi Linux 0.5.0 is downloaded from download.napilinux.ru and checked
# against its SHA256SUMS. Output: out/<name>/.
# Needs: curl, xz, zip, sha256sum.
set -eu

URL=https://download.napilinux.ru/napilinux/0.5.0/napilinux-napi-rk3308b-s
FILE=napilinux-napi-rk3308b-s-0.5.0.rootfs.img.xz
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$HERE/out"

if [ $# -ge 1 ]; then
	XZ=$1
else
	XZ=$HERE/out/$FILE
	[ -f "$XZ" ] || { curl -fL -o "$XZ.part" "$URL/$FILE" && mv "$XZ.part" "$XZ"; }
	(cd "$HERE/out" && curl -fsS "$URL/SHA256SUMS" | grep " $FILE\$" | sha256sum -c -)
fi

NAME=$(basename "$XZ" .rootfs.img.xz)
OUT=$HERE/out/$NAME
IMG=$OUT/$NAME.img

# Napi Linux 0.5.0 layout (sectors). Another version: check with "sfdisk -d" and fix here
# and in layout.sfdisk.
P1_START=64       P1_SIZE=32768     # uboot
P5_START=45120    P5_SIZE=131072    # recovery (Napi Linux's own)
P6_START=176192   P6_SIZE=4194304   # rootfs
DATA_START=4370496                  # Data up to the end of the NAND

echo "== unpack the system partitions"
mkdir -p "$OUT"
xz -dc "$XZ" | head -c $((DATA_START * 512)) >"$IMG"
[ "$(stat -c %s "$IMG")" -eq $((DATA_START * 512)) ] || { echo "the image is too short"; exit 1; }
truncate -s 4G "$IMG" # sfdisk reads the table only if the disk is not shorter than it says
TABLE=$(sfdisk -d "$IMG" 2>/dev/null || true)
truncate -s $((DATA_START * 512)) "$IMG"
for p in "1 $P1_START" "5 $P5_START" "6 $P6_START" "7 $DATA_START"; do
	set -- $p
	echo "$TABLE" | grep -qE "img$1 : start= *$2," ||
		{ echo "partition $1 does not start at sector $2: another layout"; exit 1; }
done

echo "== manifest"
sha() { dd if="$IMG" bs=512 skip="$1" count="$2" status=none | sha256sum | cut -d' ' -f1; }
cat >"$OUT/manifest" <<EOF
IMAGE_NAME="$NAME"
IMAGE_ZIP=$NAME.img.zip
IMAGE_LAYOUT=layout.sfdisk
CHECK_PARTS="1 5 6"
P1_START=$P1_START
P1_SIZE=$P1_SIZE
P1_SHA=$(sha $P1_START $P1_SIZE)
P5_START=$P5_START
P5_SIZE=$P5_SIZE
P5_SHA=$(sha $P5_START $P5_SIZE)
P6_START=$P6_START
P6_SIZE=$P6_SIZE
P6_SHA=$(sha $P6_START $P6_SIZE)
DATA_PART=7
DATA_START=$DATA_START
EOF
cp "$HERE/layout.sfdisk" "$OUT/layout.sfdisk"

echo "== zip (several minutes)"
rm -f "$OUT/$NAME.img.zip"
(cd "$OUT" && zip -q -9 "$NAME.img.zip" "$NAME.img")
rm -f "$IMG"
ls -l "$OUT"
