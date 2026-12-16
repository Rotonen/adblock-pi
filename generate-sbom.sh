#!/bin/bash
# Generate an SPDX SBOM from a finished image without modifying it.
set -euo pipefail

IMAGE="$(realpath "${1:?usage: generate-sbom.sh <image.img.xz> [syft]}")"
SYFT="${2:-syft}"
[ ! -e "$IMAGE.spdx.json" ] && [ ! -L "$IMAGE.spdx.json" ] || {
  echo "error: $IMAGE.spdx.json already exists" >&2
  exit 1
}
WORK="$(mktemp -d)"
ROOT="$WORK/root"
LOOP=""

cleanup() {
  if mountpoint -q "$ROOT/boot/firmware"; then umount "$ROOT/boot/firmware"; fi
  if mountpoint -q "$ROOT"; then umount "$ROOT"; fi
  if [ -n "$LOOP" ]; then losetup -d "$LOOP"; fi
  rm -f "$WORK/image.img" "$WORK/sbom.spdx.json"
  rmdir "$ROOT" "$WORK"
}
trap cleanup EXIT

mkdir "$ROOT"
xz -dc "$IMAGE" > "$WORK/image.img"
LOOP="$(losetup -fP --read-only --show "$WORK/image.img")"
mount -o ro,noload "${LOOP}p2" "$ROOT"
mount -o ro "${LOOP}p1" "$ROOT/boot/firmware"

"$SYFT" scan "dir:$ROOT" --source-name "$(basename "$IMAGE")" \
  --override-default-catalogers image -o "spdx-json=$WORK/sbom.spdx.json"
mv "$WORK/sbom.spdx.json" "$IMAGE.spdx.json"
echo "==> $IMAGE.spdx.json"
