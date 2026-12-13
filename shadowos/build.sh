#!/usr/bin/env bash
# Build ShadowOS ISO via archiso.
# Requires: sudo pacman -S archiso
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PROFILE="$HERE/profile"
WORK="$HERE/work"
OUT="$HERE/out"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
ISO_OPT="$PROFILE/airootfs/opt/shadowcypher"
BUILD_DATE="$(date +%Y.%m.%d)"

if [[ $EUID -ne 0 ]]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

if ! command -v mkarchiso >/dev/null 2>&1; then
  echo "archiso not installed. Run: pacman -S archiso" >&2
  exit 1
fi

mkdir -p "$WORK" "$OUT"

# Copy releng base if profile is incomplete (first run helper)
if [[ ! -f "$PROFILE/pacman.conf" ]]; then
  echo "Seeding profile from /usr/share/archiso/configs/releng ..."
  cp -rn /usr/share/archiso/configs/releng/. "$PROFILE/"
fi

# The ISO used to carry a snapshot of the old Python/GTK app in
# /opt/shadowcypher. The desktop app is now Qt6 C++ (shadowcypher-qt), built
# and installed into the image below; make sure no stale copy is left behind.
rm -rf "$ISO_OPT"

# Stamp build metadata into os-release (visible in neofetch / welcome)
OSR="$PROFILE/airootfs/etc/os-release"
if [[ -f "$OSR" ]]; then
  sed -i "s/^PRETTY_NAME=.*/PRETTY_NAME=\"ShadowOS 0.3 (${BUILD_DATE})\"/" "$OSR"
  sed -i "s/^BUILD_ID=.*/BUILD_ID=${BUILD_DATE}/" "$OSR"
fi

# Stage GRUB theme into the ISO grub directory for live-boot display
GRUB_THEME_SRC="$PROFILE/airootfs/usr/share/grub/themes/shadowos"
GRUB_THEME_DST="$PROFILE/grub/themes/shadowos"
if [[ -d "$GRUB_THEME_SRC" ]]; then
  mkdir -p "$GRUB_THEME_DST"
  cp -r "$GRUB_THEME_SRC/." "$GRUB_THEME_DST/"
  echo ">> GRUB theme staged → profile/grub/themes/shadowos/"
fi

# ── Build the Qt6 desktop app and install it into airootfs ───────────────
# Installs /usr/bin/shadowcypher (+ shadowcypher-daemon, shadowcypher-runtime),
# the Ghost mode root helper in /usr/libexec/shadowcypher, its polkit policy,
# the menu entry and icon. The ISO is pointless without it, so a failed build
# stops here instead of producing an image with no app.
QT_APP_SRC="$REPO_ROOT/shadowcypher-qt"
QT_APP_BUILD="$QT_APP_SRC/_build"
AIROOTFS="$PROFILE/airootfs"

if ! command -v cmake >/dev/null 2>&1 || ! pkg-config --exists Qt6Widgets 2>/dev/null; then
  echo "cmake and Qt6 are required: pacman -S cmake make gcc pkgconf qt6-base qt6-websockets" >&2
  exit 1
fi
echo ">> Building ShadowCypher desktop app (shadowcypher-qt)"
cmake -S "$QT_APP_SRC" -B "$QT_APP_BUILD" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX=/usr \
  -DBUILD_TESTING=OFF \
  -Wno-dev
cmake --build "$QT_APP_BUILD" --parallel "$(nproc)"
DESTDIR="$AIROOTFS" cmake --install "$QT_APP_BUILD" --strip
for f in /usr/bin/shadowcypher /usr/bin/shadowcypher-daemon \
         /usr/libexec/shadowcypher/shadowcypher-privacy-helper; do
  [[ -x "$AIROOTFS$f" ]] || { echo "   missing after install: $f" >&2; exit 1; }
done
echo "   Installed into airootfs: shadowcypher, shadowcypher-daemon, privacy helper"

# ── Build the installer's window and stage it into airootfs ────────────────
# The installer is the only way the image gets onto a disk, so an image is
# not built without it. cmake and Qt6 were checked for above.
INSTALLER_SRC="$REPO_ROOT/shadowos/installer"
INSTALLER_BIN="$PROFILE/airootfs/usr/local/bin/shadowos-installer"
INSTALLER_BUILD="$INSTALLER_SRC/_build"

echo ">> Building the installer (shadowos/installer)"
cmake -S "$INSTALLER_SRC" -B "$INSTALLER_BUILD" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX=/usr \
  -Wno-dev
cmake --build "$INSTALLER_BUILD" --parallel "$(nproc)"
install -D -m 0755 "$INSTALLER_BUILD/shadowos-installer" "$INSTALLER_BIN"
strip --strip-unneeded "$INSTALLER_BIN"
echo "   Installed into airootfs: shadowos-installer ($(du -sh "$INSTALLER_BIN" | cut -f1))"

# ── Build the living background and stage it into airootfs ────────────────
# shadowos-wallpaper starts it at login and shows a still picture where it is
# missing, so the desktop would come up without it. But it is what the image
# says its background is, so an image is not built without it either.
SKY_SRC="$REPO_ROOT/shadowos/sky"
SKY_BIN="$PROFILE/airootfs/usr/local/bin/shadowos-sky"
SKY_BUILD="$SKY_SRC/_build"

if ! pkg-config --exists wayland-client wayland-protocols wayland-scanner 2>/dev/null; then
  echo "wayland and wayland-protocols are required: pacman -S wayland wayland-protocols" >&2
  exit 1
fi
echo ">> Building the living background (shadowos/sky)"
cmake -S "$SKY_SRC" -B "$SKY_BUILD" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX=/usr \
  -DBUILD_TESTING=OFF \
  -Wno-dev
cmake --build "$SKY_BUILD" --parallel "$(nproc)"
install -D -m 0755 "$SKY_BUILD/shadowos-sky" "$SKY_BIN"
strip --strip-unneeded "$SKY_BIN"
echo "   Installed into airootfs: shadowos-sky ($(du -sh "$SKY_BIN" | cut -f1))"

# ── Tor's obfs4 transport ────────────────────────────────────────────────
# shadow-bridges points Tor at lyrebird, and Arch has no package of it. The
# files come from the Tor Project's signed bundle, the way the package
# shadowos-tor-transports gets them. Without them the image would offer
# bridges that cannot work, so a failure stops the build.
bash "$HERE/fetch-tor-transports.sh" "$AIROOTFS"

# ── BlackArch signing keys ───────────────────────────────────────────────
# The image takes secure-delete from BlackArch, and
# profile/pacman.conf requires signed packages from every repository.
# Keys this script adds are taken out again when it exits, so building an
# image does not leave the build machine trusting extra repositories.
ADDED_BLACKARCH=0
ADDED_CHAOTIC=0
remove_added_keys() {
  if [[ "$ADDED_BLACKARCH" == 1 ]]; then bash "$HERE/import-blackarch-keyring.sh" --remove || true; fi
  if [[ "$ADDED_CHAOTIC" == 1 ]]; then pacman-key --delete "$CHAOTIC_KEY" >/dev/null 2>&1 || true; fi
}
trap remove_added_keys EXIT

if ! pacman-key --list-keys 4345771566D76038C7FEB43863EC0ADBEA87E4E3 >/dev/null 2>&1; then
  ADDED_BLACKARCH=1
fi
bash "$HERE/import-blackarch-keyring.sh"

# ── Chaotic-AUR signing key ──────────────────────────────────────────────
# Chaotic-AUR must be signed too, so its key has to be in the keyring before
# mkarchiso runs. Fetched over HTTPS: keyserver UDP hangs in containers.
CHAOTIC_KEY=3056513887B78AEB
if ! pacman-key --list-keys "$CHAOTIC_KEY" >/dev/null 2>&1; then
  echo ">> Importing the Chaotic-AUR signing key"
  ADDED_CHAOTIC=1
  KEY_FILE="$(mktemp)"
  curl -fsSL --max-time 30 -o "$KEY_FILE" \
    "https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x${CHAOTIC_KEY}&options=mr"
  pacman-key --add "$KEY_FILE"
  pacman-key --lsign-key "$CHAOTIC_KEY"
  rm -f "$KEY_FILE"
fi

# ── The image's packages ─────────────────────────────────────────────────
# mkarchiso installs them all in one pacman transaction, and that transaction
# is given up when one download in it fails. So they are fetched into pacman's
# cache first, by a script that tries again when a mirror drops a connection.
# mkarchiso then finds them there. The keys above have to be in place: the
# fetch checks every signature, as the install does.
bash "$HERE/fetch-packages.sh" "$PROFILE"

echo ">> Building ShadowOS ISO (mkarchiso)"
mkarchiso -v -w "$WORK" -o "$OUT" "$PROFILE"

echo ">> Done. ISO in: $OUT"
ls -lh "$OUT"/*.iso 2>/dev/null || ls -lh "$OUT"
