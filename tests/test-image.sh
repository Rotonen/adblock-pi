#!/bin/bash
# Inspect a finished image without modifying it.
set -euo pipefail

IMAGE="$(realpath "${1:?usage: test-image.sh <image.img.xz>}")"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
ROOT="$WORK/root"
LOOP=""

cleanup() {
  if mountpoint -q "$ROOT/boot/firmware"; then umount "$ROOT/boot/firmware"; fi
  if mountpoint -q "$ROOT"; then umount "$ROOT"; fi
  if [ -n "$LOOP" ]; then losetup -d "$LOOP"; fi
  rm -f "$WORK/image.img"
  rmdir "$ROOT" "$WORK"
}
trap cleanup EXIT

mkdir "$ROOT"
xz -dc "$IMAGE" > "$WORK/image.img"
LOOP="$(losetup -fP --read-only --show "$WORK/image.img")"
mount -o ro,noload "${LOOP}p2" "$ROOT"
mount -o ro "${LOOP}p1" "$ROOT/boot/firmware"

echo "==> Checking image configuration"
OVERLAY="$HERE/rootfs"
while IFS= read -r -d '' file; do
  cmp "$file" "$ROOT/${file#"$OVERLAY"/}"
done < <(find "$OVERLAY" -type f -print0)

echo "==> Checking enabled services"
for service in systemd-networkd systemd-resolved systemd-timesyncd nftables blocky; do
  systemctl --root="$ROOT" --quiet is-enabled "$service"
done

echo "==> Checking boot files"
test -s "$ROOT/boot/firmware/kernel8.img"
grep -qx 'dtoverlay=disable-wifi' "$ROOT/boot/firmware/config.txt"
grep -qx 'dtoverlay=disable-bt' "$ROOT/boot/firmware/config.txt"
grep -qw 'ipv6.disable=1' "$ROOT/boot/firmware/cmdline.txt"
