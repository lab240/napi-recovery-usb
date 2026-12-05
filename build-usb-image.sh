#!/bin/bash
# Build a USB stick image that restores a clean Napi Linux on the onboard SD NAND (default)
# or, with TARGET=sd, on the SD card.
#   Armbian compact + napi-recovery-usb service + the Napi Linux zip in /napirecovery/image.
# Use: loopback plug in the onboard port + this stick, power on. U-Boot (on the NAND) boots
# USB first, the stick writes the target and stops (LED steady). Then power off, pull the plug
# and the stick, power on.
#
# Usage: [TARGET=nand|sd] [SSH_KEY=key.pub] ./build-usb-image.sh <armbian-compact.img> \
#            <out/<name> dir with zip+manifest+layout> [output.img]
# Needs: sudo, rsync, e2fsprogs, sfdisk, uuidgen.
set -euo pipefail

TARGET=${TARGET:-nand}
case $TARGET in nand|sd) ;; *) echo "TARGET must be nand or sd"; exit 1 ;; esac
ARMBIAN=$(realpath "$1")
PAYLOAD=$(realpath "$2")
OUT=$(realpath -m "${3:-out/napi-recovery-usb-$TARGET-$(basename "$PAYLOAD").img}")
HERE=$(cd "$(dirname "$0")" && pwd)
DEBS=$HERE/debs
START=32768   # as in Armbian: nothing on the stick needs the space at 16 MiB

for f in "$PAYLOAD"/manifest "$PAYLOAD"/layout.sfdisk; do
	[ -f "$f" ] || { echo "missing $f"; exit 1; }
done
ls "$PAYLOAD"/*.zip "$DEBS"/unzip_*.deb >/dev/null

TMP=$(mktemp -d); SRC=$TMP/src; DST=$TMP/dst; mkdir "$SRC" "$DST"
LS=""; LD=""
cleanup() {
	mountpoint -q "$DST" && sudo umount "$DST"
	mountpoint -q "$SRC" && sudo umount "$SRC"
	[ -n "$LD" ] && sudo losetup -d "$LD"
	[ -n "$LS" ] && sudo losetup -d "$LS"
	rm -rf "$TMP"
}
trap cleanup EXIT

LS=$(sudo losetup -r -f --show -P "$ARMBIAN"); sudo mount -o ro "${LS}p1" "$SRC"
OLDUUID=$(sudo blkid -s UUID -o value "${LS}p1")
# A new UUID: the recovery system on the NAND may carry the compact UUID too.
UUID=$(uuidgen)

USED=$(sudo du -sxm "$SRC" | cut -f1)
ZIPM=$(du -cm "$PAYLOAD"/* | tail -1 | cut -f1)
SIZEM=$(( (USED + ZIPM + 256 + 15) / 16 * 16 ))
echo "system ${USED}M + image ${ZIPM}M -> partition ${SIZEM}M, UUID $UUID"

rm -f "$OUT"; mkdir -p "$(dirname "$OUT")"
truncate -s $(( START * 512 + SIZEM * 1024 * 1024 )) "$OUT"
# Armbian's U-Boot area as is (not used when booting from USB, harmless)
dd if="$ARMBIAN" of="$OUT" bs=512 skip=64 seek=64 count=$(( START - 64 )) conv=notrunc status=none
sudo sfdisk -q "$OUT" <<EOF
label: dos
start=$START, type=83, bootable
EOF

PART=$TMP/part.ext4
truncate -s ${SIZEM}M "$PART"
mkfs.ext4 -q -F -U "$UUID" -L napirecovery "$PART"
LD=$(sudo losetup -f --show "$PART"); sudo mount "$LD" "$DST"

sudo rsync -aHAX --numeric-ids --exclude='/lost+found' "$SRC"/ "$DST"/
sudo sed -i "s/$OLDUUID/$UUID/g" "$DST"/boot/armbianEnv.txt "$DST"/etc/fstab
grep -q "$UUID" "$DST"/boot/armbianEnv.txt || { echo "rootdev not updated"; exit 1; }
for d in "$DEBS"/unzip_*.deb; do sudo dpkg-deb -x "$d" "$DST"; done
sudo install -m 755 "$HERE"/src/napi-recovery-usb.sh "$DST"/usr/local/sbin/napi-recovery-usb
sudo install -m 644 "$HERE"/src/napi-recovery-usb.service "$DST"/etc/systemd/system/napi-recovery-usb.service
sudo ln -sf /etc/systemd/system/napi-recovery-usb.service \
	"$DST"/etc/systemd/system/multi-user.target.wants/napi-recovery-usb.service
sudo rm -f "$DST"/etc/systemd/system/multi-user.target.wants/mosquitto.service \
	"$DST"/etc/systemd/network/10-end0-mac.link "$DST"/root/.not_logged_in_yet
echo napi-recovery-usb | sudo tee "$DST"/etc/hostname >/dev/null
sudo sed -i 's/^\(127\.0\.1\.1\s\+\).*/\1napi-recovery-usb/' "$DST"/etc/hosts
# SSH: own host keys on the first boot; root login only with SSH_KEY=<file.pub> given at build time.
sudo rm -f "$DST"/etc/ssh/ssh_host_* "$DST"/etc/.resolv.conf.systemd-resolved.bak
printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\n' |
	sudo tee "$DST"/etc/ssh/sshd_config.d/10-napi-recovery.conf >/dev/null
if [ -n "${SSH_KEY:-}" ]; then
	sudo install -d -m 700 "$DST"/root/.ssh
	sudo install -m 600 "$SSH_KEY" "$DST"/root/.ssh/authorized_keys
fi
sudo install -d "$DST"/napirecovery/image "$DST"/napirecovery/log "$DST"/napirecovery/state
sudo cp "$PAYLOAD"/* "$DST"/napirecovery/image/
echo "$TARGET" | sudo tee "$DST"/napirecovery/target >/dev/null
ls "$DST"/usr/bin/unzip >/dev/null
df -h "$DST" | tail -1

sudo umount "$DST"; sudo e2fsck -fy "$LD" >/dev/null || [ $? -le 1 ]
sudo losetup -d "$LD"; LD=""
dd if="$PART" of="$OUT" bs=4M seek=$(( START * 512 / 4194304 )) conv=notrunc,fsync status=none

( cd "$(dirname "$OUT")" && sha256sum "$(basename "$OUT")" >"$(basename "$OUT")".sha256 )
ls -la "$OUT"
