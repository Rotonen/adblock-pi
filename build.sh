#!/bin/bash
# Build the adblock-pi image. See README.md.
# Usage (as root, on Linux with loop devices and qemu-aarch64 binfmt): build.sh <output-dir>
set -euo pipefail

OUT_DIR="$(realpath "${1:?usage: build.sh <output-dir>}")"
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK=/var/tmp/adblock-pi

# shellcheck source=versions.txt
source "$HERE/versions.txt"
BASE_URL="https://downloads.raspberrypi.com/raspios_lite_arm64/images/raspios_lite_arm64-${RASPI_OS_IMAGE%/*}"
BASE_IMG="${RASPI_OS_IMAGE##*/}"

# What the appliance is for. Everything else not required by these is removed.
KEEP=(
  apt debconf login mount passwd tzdata          # priority "required", but not Essential
  systemd-sysv udev                              # init
  systemd-resolved systemd-timesyncd nftables    # DNS, time, firewall
  ca-certificates                                # DoT and blocklist downloads
  unattended-upgrades debian-archive-keyring raspberrypi-archive-keyring
  raspi-firmware linux-image-rpi-v8              # boot chain, Pi 3 kernel
  initramfs-tools zstd                           # initramfs rebuilds on kernel updates
  raspberrypi-sys-mods                           # first-boot partition grow
  e2fsprogs dosfstools                           # fsck for / and /boot/firmware
)
# Must be gone at the end.
FORBIDDEN=(openssh-server cloud-init network-manager avahi-daemon bluez wpasupplicant sudo)

ROOT="$WORK/root"
IMG="$WORK/adblock-pi.img"
LOOP=""

die() { echo "error: $*" >&2; exit 1; }

command -v flock >/dev/null || die "flock is required"
exec 9>"$WORK.lock"
flock -n 9 || die "another build is using $WORK"

cleanup() {
  for m in boot/firmware dev/pts dev proc sys; do
    if mountpoint -q "$ROOT/$m"; then umount -l "$ROOT/$m"; fi
  done
  if mountpoint -q "$ROOT"; then umount "$ROOT"; fi
  if [ -n "$LOOP" ]; then losetup -d "$LOOP"; LOOP=""; fi
}
trap cleanup EXIT

# Run in the image. SUDO_FORCE_REMOVE: sudo refuses removal while root has no password.
in_root() {
  chroot "$ROOT" /usr/bin/env -i PATH=/usr/sbin:/usr/bin DEBIAN_FRONTEND=noninteractive \
    LC_ALL=C.UTF-8 HOME=/root SUDO_FORCE_REMOVE=yes "$@"
}

mkdir -p "$ROOT"
cd "$WORK"

echo "==> Fetching base image and blocky"
BLOCKY_TGZ="blocky_${BLOCKY_VER}_Linux_arm64.tar.gz"
BLOCKY_URL="https://github.com/0xERR0R/blocky/releases/download/$BLOCKY_VER"
[ -f "$BASE_IMG.xz" ] || curl -fSLO "$BASE_URL/$BASE_IMG.xz"
[ -f "$BLOCKY_TGZ" ] || curl -fSLO "$BLOCKY_URL/$BLOCKY_TGZ"
curl -fsSLO "$BASE_URL/$BASE_IMG.xz.sha256"
curl -fsSLO "$BLOCKY_URL/blocky_checksums.txt"
sha256sum -c "$BASE_IMG.xz.sha256"
grep " $BLOCKY_TGZ\$" blocky_checksums.txt | sha256sum -c -
xz -dcT0 "$BASE_IMG.xz" > "$IMG"

LOOP="$(losetup -fP --show "$IMG")"
mount "${LOOP}p2" "$ROOT"
mount "${LOOP}p1" "$ROOT/boot/firmware"
for m in dev dev/pts proc sys; do mount --bind "/$m" "$ROOT/$m"; done

# "uninitialized" makes the first real boot a systemd first boot, which grows the root fs.
MACHINE_ID="$(cat "$ROOT/etc/machine-id")"

# Build-time only: DNS for apt, no daemons started, recommends not kept.
rm -f "$ROOT/etc/resolv.conf"
echo "nameserver 9.9.9.9" > "$ROOT/etc/resolv.conf"
printf '#!/bin/sh\nexit 101\n' > "$ROOT/usr/sbin/policy-rc.d"
chmod 755 "$ROOT/usr/sbin/policy-rc.d"
cat > "$ROOT/etc/apt/apt.conf.d/99build" <<'EOF'
APT::Install-Recommends "false";
APT::AutoRemove::RecommendsImportant "false";
APT::AutoRemove::SuggestsImportant "false";
EOF

echo "==> Reducing packages to KEEP and its dependencies"
in_root apt-get update -q
in_root apt-get install -y -q "${KEEP[@]}"
in_root apt-get upgrade -y -q
in_root sh -c 'apt-mark showmanual | xargs apt-mark auto >/dev/null'
in_root apt-mark manual "${KEEP[@]}" >/dev/null
# apt shields kernel packages from autoremove: drop the Pi 5 kernel and all headers explicitly.
# Dollar expressions below belong to the commands inside the chroot.
# shellcheck disable=SC2016
in_root sh -c 'dpkg-query -W -f "\${Package}\n" \
  | grep -E "^linux-(headers|kbuild)-|^linux-(image|base)-.*rpi-2712" \
  | xargs apt-get purge -y -q'
in_root apt-get autoremove --purge -y -q
# shellcheck disable=SC2016
in_root sh -c 'dpkg -l | awk "/^rc/{print \$2}" | xargs -r dpkg --purge'
in_root apt-get clean

echo "==> Installing blocky and configuration"
tar -xzf "$BLOCKY_TGZ" -C "$ROOT/usr/local/bin" --no-same-owner blocky
rm -f "$ROOT/etc/resolv.conf"   # systemd-resolved made it a symlink; cp would write through it
cp -a "$HERE/rootfs/." "$ROOT/"
ln -sf /usr/share/zoneinfo/Etc/UTC "$ROOT/etc/localtime"
echo "LANG=C.UTF-8" > "$ROOT/etc/default/locale"
in_root sh -c 'if id pi >/dev/null 2>&1; then userdel -r pi; fi'   # first-boot wizard placeholder
in_root systemctl enable systemd-networkd systemd-resolved systemd-timesyncd nftables blocky
in_root systemctl mask sshswitch.service regenerate_ssh_host_keys.service   # from raspberrypi-sys-mods

CFG="$ROOT/boot/firmware/config.txt"
sed -i -E \
  -e '/^(dtoverlay=vc4-kms-v3d|max_framebuffers|disable_fw_kms_setup|camera_auto_detect|display_auto_detect)/d' \
  -e 's/^dtparam=audio=on/dtparam=audio=off/' "$CFG"
printf 'dtoverlay=disable-wifi\ndtoverlay=disable-bt\ngpu_mem=16\n' >> "$CFG"
sed -i '1 s/$/ ipv6.disable=1/' "$ROOT/boot/firmware/cmdline.txt"
rm -f "$ROOT"/boot/firmware/{user-data,meta-data,network-config}   # cloud-init seed files

echo "==> Checking"
in_root /usr/local/bin/blocky validate --config /etc/blocky/config.yml
unshare -n nft -c -f "$ROOT/etc/nftables.conf"   # host nft: qemu-user has no netlink
test -f "$ROOT/boot/firmware/kernel8.img" || die "no kernel8.img"
in_root lsinitramfs /boot/firmware/initramfs8 > initramfs.list
grep -q 'local-premount/resize_early' initramfs.list || die "initramfs cannot grow the root partition"
if [ -L "$ROOT/etc/resolv.conf" ] || ! grep -qx 'nameserver 127.0.0.1' "$ROOT/etc/resolv.conf"; then
  die "resolv.conf does not point at blocky"
fi
if grep -qE '^hosts:.*\bresolve\b' "$ROOT/etc/nsswitch.conf"; then
  die "nss-resolve would bypass blocky"
fi
in_root dpkg-query -W -f "\${Package}\n" > packages.list
if grep -Fx -f <(printf '%s\n' "${FORBIDDEN[@]}") packages.list; then
  die "forbidden packages installed"
fi

echo "==> Finishing"
rm -f "$ROOT/usr/sbin/policy-rc.d" "$ROOT/etc/apt/apt.conf.d/99build" "$ROOT/var/lib/dbus/machine-id"
echo "$MACHINE_ID" > "$ROOT/etc/machine-id"
mountpoint -q "$ROOT" || die "image root is not mounted"
for dir in "$ROOT/var/lib/apt/lists" "$ROOT/run" "$ROOT/tmp" "$ROOT/var/tmp"; do
  if mountpoint -q "$dir"; then die "unexpected mount at $dir"; fi
done
find "$ROOT/var/lib/apt/lists" "$ROOT/run" "$ROOT/tmp" "$ROOT/var/tmp" -xdev -mindepth 1 -delete
find "$ROOT/var/log" -type f -delete
echo "$(wc -l < packages.list) packages, $(df -h --output=used "$ROOT" | tail -1 | tr -d ' ') used"
fstrim "$ROOT"
cleanup

OUT="$OUT_DIR/adblock-pi-$(date -u +%Y%m%dT%H%M%SZ).img.xz"
[ ! -e "$OUT" ] || die "$OUT exists"
xz -T0 -c "$IMG" > "$OUT"
(cd "$OUT_DIR" && sha256sum "$(basename "$OUT")" > "$OUT.sha256")
rm "$IMG"
echo "==> $OUT"
