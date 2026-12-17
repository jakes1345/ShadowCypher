#!/usr/bin/env bash
# Builds the ShadowCypher Guard image for the Raspberry Pi (64-bit: Pi 5, Pi 4,
# Pi 3, Zero 2 W): Raspberry Pi OS Lite with shadowcypher-guard built, tested
# and installed as the only thing the box does.
#
#   sudo bash shadowcypher-qt/guard/pi/build-image.sh [output-dir]
#
# Needs an arm64 Linux machine (GitHub's ubuntu-24.04-arm runners are one),
# root, and: curl xz-utils parted e2fsprogs util-linux. The guard is compiled
# and its tests run inside the image itself, on the same Debian release and
# Qt it will run with.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
OUT="$(realpath -m "${1:-$REPO/out}")"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/sc-pi.XXXXXX")"
BASE_URL="${PI_OS_URL:-https://downloads.raspberrypi.com/raspios_lite_arm64_latest}"
GROW_MB=1536   # room to build in; the first boot grows the partition to the card anyway

[[ $EUID -eq 0 ]] || { echo "run as root (it mounts the image)" >&2; exit 1; }
[[ "$(uname -m)" == aarch64 ]] || { echo "run on an arm64 machine: the guard is built inside the image" >&2; exit 1; }

ROOT="$WORK/root"
LOOP=""
cleanup() {
    set +e
    for m in boot/firmware dev/pts dev proc sys run tmp/src; do
        mountpoint -q "$ROOT/$m" && umount -l "$ROOT/$m"
    done
    mountpoint -q "$ROOT" && umount -l "$ROOT"
    [[ -n "$LOOP" ]] && losetup -d "$LOOP"
    rm -rf "$WORK"
}
trap cleanup EXIT

echo "== Raspberry Pi OS Lite"
# The "latest" link redirects to the current release; its checksum sits next to it.
IMG_URL="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$BASE_URL")"
curl -fsSL "$IMG_URL" -o "$WORK/base.img.xz"
EXPECTED="$(curl -fsSL "$IMG_URL.sha256" | awk '{print $1}')"
echo "$EXPECTED  $WORK/base.img.xz" | sha256sum -c -
BASE_NAME="$(basename "$IMG_URL" .img.xz)"
xz -d "$WORK/base.img.xz"
IMG="$WORK/base.img"

echo "== Room to build"
truncate -s "+${GROW_MB}M" "$IMG"
parted -s "$IMG" resizepart 2 100%
LOOP="$(losetup -fP --show "$IMG")"
e2fsck -pf "${LOOP}p2" || [[ $? -le 1 ]]
resize2fs "${LOOP}p2"
mkdir -p "$ROOT"
mount "${LOOP}p2" "$ROOT"
mount "${LOOP}p1" "$ROOT/boot/firmware"
for m in dev dev/pts proc sys run; do mount --bind "/$m" "$ROOT/$m"; done
mkdir -p "$ROOT/tmp/src"
mount --bind "$REPO/shadowcypher-qt" "$ROOT/tmp/src"
cp --remove-destination /etc/resolv.conf "$ROOT/etc/resolv.conf.build"
mv "$ROOT/etc/resolv.conf" "$ROOT/etc/resolv.conf.orig" 2>/dev/null || true
cp "$ROOT/etc/resolv.conf.build" "$ROOT/etc/resolv.conf"

echo "== Build and test the guard inside the image"
chroot "$ROOT" /bin/bash -euxo pipefail <<'CHROOT'
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q --no-install-recommends avahi-daemon
apt-mark manual avahi-daemon
BUILD_DEPS="cmake ninja-build g++ qt6-base-dev libssl-dev"
apt-get install -y -q --no-install-recommends $BUILD_DEPS
cmake -S /tmp/src -B /tmp/build -G Ninja -DCMAKE_BUILD_TYPE=Release \
      -DSHADOWCYPHER_DESKTOP=OFF -DBUILD_TESTING=ON -DCMAKE_INSTALL_PREFIX=/usr/local
cmake --build /tmp/build --parallel "$(nproc)"
ctest --test-dir /tmp/build --output-on-failure -R 'dns_tests|watch_tests|guard_tests'
install -m 0755 /tmp/build/guard/shadowcypher-guard /usr/local/bin/shadowcypher-guard
rm -rf /tmp/build
# What the guard needs to run stays: the packages holding the libraries it
# links and the TLS plugin Qt loads for HTTPS (package names change between
# Debian releases, so they are read from the files, not written here).
NEEDED="$(ldd /usr/local/bin/shadowcypher-guard | awk '/=> \//{print $3}' | xargs readlink -f)"
NEEDED="$NEEDED $(find /usr/lib -path '*qt6/plugins/tls/*openssl*' -name '*.so')"
dpkg -S $NEEDED | cut -d: -f1 | sort -u | xargs apt-mark manual
apt-get purge -y -q $BUILD_DEPS
apt-get autoremove -y -q --purge
apt-get clean
rm -rf /var/lib/apt/lists/*
/usr/local/bin/shadowcypher-guard --help > /dev/null
CHROOT

echo "== Make it a ShadowCypher Guard"
install -d -m 0755 "$ROOT/etc/shadowcypher"
install -m 0644 "$HERE/guard.ini" "$ROOT/etc/shadowcypher/guard.ini"
install -m 0644 "$HERE/shadowcypher-guard.service" "$ROOT/etc/systemd/system/"
install -m 0644 "$HERE/shadowcypher-console.service" "$ROOT/etc/systemd/system/"
install -m 0644 "$HERE/shadowcypher-setup-code.service" "$ROOT/etc/systemd/system/"
install -m 0644 "$HERE/shadowcypher-setup-code.path" "$ROOT/etc/systemd/system/"
install -m 0755 "$HERE/shadowcypher-console" "$ROOT/usr/local/bin/shadowcypher-console"
install -m 0755 "$HERE/shadowcypher-setup-code" "$ROOT/usr/local/bin/shadowcypher-setup-code"
install -m 0644 "$HERE/README.txt" "$ROOT/boot/firmware/SHADOWCYPHER-README.txt"

chroot "$ROOT" /bin/bash -euxo pipefail <<'CHROOT'
# The guard runs as its own user, with only the two capabilities it needs.
id shadowcypher-guard >/dev/null 2>&1 || useradd --system --no-create-home --home-dir /var/lib/shadowcypher-guard \
    --shell /usr/sbin/nologin shadowcypher-guard
echo shadowcypher > /etc/hostname
sed -i 's/\braspberrypi\b/shadowcypher/g' /etc/hosts
systemctl enable shadowcypher-guard.service shadowcypher-setup-code.path avahi-daemon.service
# The box's screen shows the status page, not a login prompt. There is no
# user to log in as and SSH is off: it is an appliance, set up from the page.
systemctl disable getty@tty1.service || true
systemctl enable shadowcypher-console.service
systemctl disable ssh.service 2>/dev/null || true
# Raspberry Pi OS asks for a user on first boot; this box has none to make.
systemctl mask userconfig.service 2>/dev/null || true
CHROOT
rm -f "$ROOT/boot/firmware/userconf.txt" "$ROOT/boot/firmware/ssh" "$ROOT/boot/firmware/ssh.txt"

# The box's own lookups (block lists, the DNS-over-HTTPS servers' names) use
# fixed resolvers, never the DNS the network hands out: once the router hands
# out this box as the DNS server, it would otherwise be asking itself how to
# reach its own upstream. Devices' lookups never go this way.
install -d "$ROOT/etc/NetworkManager/conf.d"
printf '[main]\ndns=none\n' > "$ROOT/etc/NetworkManager/conf.d/shadowcypher-dns.conf"
rm -f "$ROOT/etc/resolv.conf" "$ROOT/etc/resolv.conf.orig" "$ROOT/etc/resolv.conf.build"
printf 'nameserver 9.9.9.9\nnameserver 149.112.112.112\nnameserver 1.1.1.1\n' > "$ROOT/etc/resolv.conf"
cleanup_mounts() {
    for m in boot/firmware dev/pts dev proc sys run tmp/src; do umount "$ROOT/$m"; done
    umount "$ROOT"
}
cleanup_mounts
e2fsck -pf "${LOOP}p2" || [[ $? -le 1 ]]
losetup -d "$LOOP"
LOOP=""

echo "== Compress"
mkdir -p "$OUT"
STAMP="$(date -u +%Y%m%d)"
NAME="shadowcypher-guard-pi-$STAMP"
xz -T0 -6 -c "$IMG" > "$OUT/$NAME.img.xz"
(cd "$OUT" && sha256sum "$NAME.img.xz" > "$NAME.img.xz.sha256")
echo "based on $BASE_NAME" > "$OUT/$NAME.txt"
ls -la "$OUT"
