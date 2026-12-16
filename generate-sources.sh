#!/bin/bash
# Collect sources for a finished image. See README.md.
set -euo pipefail

IMAGE="$(realpath "${1:?usage: generate-sources.sh <image.img.xz> [go]}")"
GO="${2:-go}"
HERE="$(cd "$(dirname "$0")" && pwd)"
OUTPUT="$IMAGE.sources.tar.xz"
for output in "$OUTPUT" "$IMAGE.licenses.json" "$IMAGE.notices.tar.xz"; do
  [ ! -e "$output" ] && [ ! -L "$output" ] || {
    echo "error: $output already exists" >&2
    exit 1
  }
done
if ! git -c safe.directory="$HERE" -C "$HERE" diff --quiet HEAD -- ||
  [ -n "$(git -c safe.directory="$HERE" -C "$HERE" ls-files --others -- rootfs)" ]; then
  echo "error: source checkout must be clean" >&2
  exit 1
fi
WORK="$(mktemp -d /var/tmp/adblock-pi-sources.XXXXXXXX)"
ROOT="$WORK/root"
SOURCES="$WORK/sources"
LOOP=""

cleanup() {
  for dir in mnt/sources dev/pts dev proc sys boot/firmware; do
    if mountpoint -q "$ROOT/$dir"; then umount "$ROOT/$dir" || return; fi
  done
  if mountpoint -q "$ROOT"; then umount "$ROOT" || return; fi
  if [ -n "$LOOP" ]; then losetup -d "$LOOP" || return; fi
  find "$WORK" -xdev -depth -delete
}
trap cleanup EXIT

mkdir -p "$ROOT" "$SOURCES/debian" "$SOURCES/go" "$SOURCES/project"
xz -dc "$IMAGE" > "$WORK/image.img"
LOOP="$(losetup -fP --show "$WORK/image.img")"
mount "${LOOP}p2" "$ROOT"
mount "${LOOP}p1" "$ROOT/boot/firmware"
for dir in dev dev/pts proc sys; do mount --bind "/$dir" "$ROOT/$dir"; done

rm -f "$ROOT/etc/resolv.conf"
echo "nameserver 9.9.9.9" > "$ROOT/etc/resolv.conf"
for file in "$ROOT"/etc/apt/sources.list.d/*.sources; do
  sed -i 's/^Types: deb$/Types: deb deb-src/' "$file"
done
chroot "$ROOT" apt-get update -q

# The format fields are interpreted by dpkg-query, not the shell.
# shellcheck disable=SC2016
chroot "$ROOT" dpkg-query -W \
  -f '${db:Status-Abbrev}\t${binary:Package}\t${Version}\t${source:Package}\t${source:Version}\n' |
  awk -F '\t' '$1 ~ /^ii/ { print $2 "\t" $3 "\t" $4 "\t" $5 }' |
  sort > "$SOURCES/debian/installed-packages.tsv"
cut -f3,4 "$SOURCES/debian/installed-packages.tsv" |
  awk -F '\t' '{ print $1 "=" $2 }' | sort -u > "$SOURCES/debian/source-packages.txt"
mapfile -t packages < "$SOURCES/debian/source-packages.txt"
[ "${#packages[@]}" -gt 0 ]
mkdir -p "$ROOT/mnt/sources"
mount --bind "$SOURCES/debian" "$ROOT/mnt/sources"
chroot "$ROOT" sh -c 'cd /mnt/sources && apt-get source --download-only --only-source "$@"' sh "${packages[@]}"

"$GO" version -m "$ROOT/usr/local/bin/blocky" > "$SOURCES/go/blocky-build-info.txt"
awk '
  $1 == "mod" || $1 == "dep" {
    if (pending) print pending
    pending = $2 "\t" $3 "\t" $4
    next
  }
  $1 == "=>" { pending = $2 "\t" $3 "\t" $4; next }
  { if (pending) print pending; pending = "" }
  END { if (pending) print pending }
' "$SOURCES/go/blocky-build-info.txt" > "$SOURCES/go/modules.tsv"
[ -s "$SOURCES/go/modules.tsv" ]
revision=""
while IFS=$'\t' read -r module version expected; do
  [ -n "$module" ] && [[ "$version" == v* ]] || {
    echo "error: cannot resolve Go module $module $version" >&2
    exit 1
  }
  GOMODCACHE="$WORK/gomod" GOWORK=off GOPROXY=https://proxy.golang.org \
    "$GO" mod download -json "$module@$version" > "$WORK/module.json"
  actual="$(jq -er '.Sum' "$WORK/module.json")"
  if [ -n "$expected" ] && [ "$actual" != "$expected" ]; then
    echo "error: source checksum mismatch for $module@$version" >&2
    exit 1
  fi
  if [ "$module" = "github.com/0xERR0R/blocky" ]; then
    revision="$(awk '$1 == "build" && $2 ~ /^vcs.revision=/ { sub(/^vcs.revision=/, "", $2); print $2 }' \
      "$SOURCES/go/blocky-build-info.txt")"
    [ -n "$revision" ] && [ "$(jq -r '.Origin.Hash // ""' "$WORK/module.json")" = "$revision" ] || {
      echo "error: Blocky source revision does not match the binary" >&2
      exit 1
    }
    grep -qx $'\tbuild\tvcs.modified=false' "$SOURCES/go/blocky-build-info.txt" || {
      echo "error: Blocky binary was built from modified sources" >&2
      exit 1
    }
    curl -fsSL "https://github.com/0xERR0R/blocky/archive/$revision.tar.gz" \
      -o "$SOURCES/go/blocky-$revision.tar.gz"
  fi
done < "$SOURCES/go/modules.tsv"
[ -n "$revision" ] || { echo "error: Blocky module not found" >&2; exit 1; }
cp -a "$WORK/gomod/cache/download" "$SOURCES/go/modules"

go_version="$(head -1 "$SOURCES/go/blocky-build-info.txt" | awk '{ print $NF }')"
[[ "$go_version" =~ ^go[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || {
  echo "error: cannot resolve Go source for $go_version" >&2
  exit 1
}
go_source="$go_version.src.tar.gz"
curl -fsSL "https://go.dev/dl/?mode=json&include=all" > "$WORK/go-releases.json"
go_sha="$(jq -er --arg file "$go_source" \
  '[.[].files[] | select(.filename == $file) | .sha256] | first' "$WORK/go-releases.json")"
curl -fsSL "https://go.dev/dl/$go_source" -o "$SOURCES/go/$go_source"
echo "$go_sha  $SOURCES/go/$go_source" | sha256sum -c -

mkdir -p "$SOURCES/notices/usr/share"
cp -a "$ROOT/usr/share/doc" "$ROOT/usr/share/common-licenses" "$SOURCES/notices/usr/share/"
git -c safe.directory="$HERE" -C "$HERE" rev-parse HEAD > "$SOURCES/project/commit.txt"
git -c safe.directory="$HERE" -C "$HERE" archive HEAD > "$SOURCES/project/adblock-pi.tar"
python3 "$HERE/license-policy.py" inventory "$SOURCES" --notices "$SOURCES/notices" > "$WORK/license-inventory.json"
cp "$WORK/license-inventory.json" "$SOURCES/license-inventory.json"
tar -C "$SOURCES" -cJf "$WORK/notices.tar.xz" notices
tar -C "$SOURCES" -cJf "$WORK/sources.tar.xz" .
mv "$WORK/sources.tar.xz" "$OUTPUT"
mv "$WORK/license-inventory.json" "$IMAGE.licenses.json"
mv "$WORK/notices.tar.xz" "$IMAGE.notices.tar.xz"
echo "==> $OUTPUT"
