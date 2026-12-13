#!/usr/bin/env bash
# Build the ShadowOS ISO.
#
#   sudo shadowos/build.sh
#
# On Arch, with: archiso base-devel git cmake ninja qt6-base qt6-websockets
# qt6-wayland wayland wayland-protocols. The ISO is written to shadowos/out.
#
# The image is made of three things:
#   - Arch's packages, the ones named in profile/packages.x86_64;
#   - ShadowOS's own packages (packaging/arch), built here from this checkout.
#     The image installs them like any other package, so a system installed
#     from it gets their updates from the [shadowos] repository;
#   - the files in profile/airootfs that no package installs: what is the
#     live medium's alone, and system configuration that is the image's.
#
# Nothing is written into the checkout outside shadowos/work and shadowos/out.
#
#   SHADOWOS_BUILD_USER=<user>     who builds the packages. makepkg refuses to
#                                  run as root; the default is whoever ran sudo.
#   SHADOWOS_PUBLISHED_URL=<url>   the published [shadowos] repository. A package
#                                  that is the published one is taken as
#                                  published, version and all. One that
#                                  differs is numbered just below the next
#                                  release (1.0-8.1 where 1.0-8 is
#                                  published), so a system installed from
#                                  the image is offered that release when
#                                  it comes, whatever the image held. Set
#                                  it to nothing to build without looking:
#                                  every package is then numbered below
#                                  its PKGBUILD's first release.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PROFILE="$HERE/profile"
WORK="$HERE/work"
OUT="$HERE/out"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
BUILD_DATE="$(date +%Y.%m.%d)"

PKG_REPO="$WORK/shadowos-repo"        # the [shadowos] packages the image is built from
STAGED="$WORK/staged-profile"         # the profile mkarchiso is given
INSTALLER_BUILD="$WORK/installer-build"
PUBLISHED_URL="${SHADOWOS_PUBLISHED_URL-https://github.com/jakes1345/ShadowCypher/releases/download/arch-repo}"

if [[ $EUID -ne 0 ]]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

if ! command -v mkarchiso >/dev/null 2>&1; then
  echo "archiso not installed. Run: pacman -S archiso" >&2
  exit 1
fi

BUILD_USER="${SHADOWOS_BUILD_USER:-${SUDO_USER:-}}"
if [[ -z "$BUILD_USER" ]] || ! BUILD_UID="$(id -u "$BUILD_USER" 2>/dev/null)" || [[ "$BUILD_UID" -eq 0 ]]; then
  echo "The packages are built with makepkg, which does not run as root." >&2
  echo "Run this through sudo from a normal account, or name one: SHADOWOS_BUILD_USER=<user> $0" >&2
  exit 1
fi
BUILD_HOME="$(getent passwd "$BUILD_USER" | cut -d: -f6)"

mkdir -p "$WORK" "$OUT"

# mkarchiso notes in $WORK what it has done and does not do it again. With an
# earlier build's notes there it would install none of the packages built
# below, and hand back that build's image as this one.
if compgen -G "$WORK/base._*" > /dev/null || compgen -G "$WORK/iso._*" > /dev/null; then
  echo "$WORK holds an earlier build, which mkarchiso would reuse instead of building this one." >&2
  echo "Remove it first, after checking that nothing is mounted below it: sudo rm -rf $WORK" >&2
  exit 1
fi

# ── ShadowOS's own packages ──────────────────────────────────────────────
# The same script and the same PKGBUILDs that publish the [shadowos]
# repository, so the image holds what a system later updates to. It checks
# what it built before it writes anything: every dependency resolves, no file
# is in two packages, every script a package starts is one a package installs.
# UNPUBLISHED: this build's packages go into an image and not into the
# repository, so none of them may take a release number the repository has
# yet to give out.
echo ">> Building the ShadowOS packages (packaging/arch) as $BUILD_USER"
install -d -o "$BUILD_USER" "$PKG_REPO"
runuser -u "$BUILD_USER" -- env HOME="$BUILD_HOME" USER="$BUILD_USER" LOGNAME="$BUILD_USER" \
  PACKAGER="ShadowCypher <admin@shadowcypher.site>" UNPUBLISHED=1 \
  ${PUBLISHED_URL:+PUBLISHED_URL="$PUBLISHED_URL"} \
  bash "$REPO_ROOT/packaging/arch/build-repo.sh" "$PKG_REPO"

# ── The installer's window ───────────────────────────────────────────────
# The installer is the only way the image gets onto a disk, so an image is
# not built without it. It is the live medium's alone and is in no package.
if ! command -v cmake >/dev/null 2>&1 || ! pkg-config --exists Qt6Widgets 2>/dev/null; then
  echo "cmake and Qt6 are required: pacman -S cmake make gcc pkgconf qt6-base" >&2
  exit 1
fi
echo ">> Building the installer (shadowos/installer)"
cmake -S "$REPO_ROOT/shadowos/installer" -B "$INSTALLER_BUILD" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX=/usr \
  -Wno-dev
cmake --build "$INSTALLER_BUILD" --parallel "$(nproc)"
strip --strip-unneeded "$INSTALLER_BUILD/shadowos-installer"
echo "   Built: shadowos-installer ($(du -sh "$INSTALLER_BUILD/shadowos-installer" | cut -f1))"

# ── The profile mkarchiso is given ───────────────────────────────────────
# A copy of profile/, without the files the packages above install: see
# stage-profile.sh. The copy is this script's own and is made afresh.
rm -rf "$STAGED"
bash "$HERE/stage-profile.sh" "$PROFILE" "$PKG_REPO" "$STAGED" \
  "$INSTALLER_BUILD/shadowos-installer=/usr/local/bin/shadowos-installer"

# The ISO used to carry a snapshot of the old Python/GTK app in
# /opt/shadowcypher. The desktop app is the package shadowcypher now; make
# sure a copy left in a checkout does not get into the image.
rm -rf "$STAGED/airootfs/opt/shadowcypher"

# Stamp build metadata into os-release (visible in neofetch / welcome)
OSR="$STAGED/airootfs/etc/os-release"
if [[ -f "$OSR" ]]; then
  sed -i "s/^PRETTY_NAME=.*/PRETTY_NAME=\"ShadowOS 0.3 (${BUILD_DATE})\"/" "$OSR"
  sed -i "s/^BUILD_ID=.*/BUILD_ID=${BUILD_DATE}/" "$OSR"
fi

# The GRUB theme, for the ISO's own boot menu. The installed system gets it
# from shadowos-branding; the ISO's GRUB looks in the profile's grub directory.
GRUB_THEME_SRC="$PROFILE/airootfs/usr/share/grub/themes/shadowos"
GRUB_THEME_DST="$STAGED/grub/themes/shadowos"
if [[ -d "$GRUB_THEME_SRC" ]]; then
  mkdir -p "$GRUB_THEME_DST"
  cp -r "$GRUB_THEME_SRC/." "$GRUB_THEME_DST/"
  echo ">> GRUB theme staged for the ISO's boot menu"
fi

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
# pacman takes a package from its cache when a file of that name is there.
# A ShadowOS package built from another checkout can have the name of one
# built here and not be the same file, and pacman would stop over it. So the
# cache gives up its copies, and gets these.
CACHE_DIR="$(pacman-conf --config "$STAGED/pacman.conf" CacheDir | head -n 1)"
for package in "$PKG_REPO"/*.pkg.tar.zst; do
  rm -f -- "${CACHE_DIR%/}/${package##*/}" "${CACHE_DIR%/}/${package##*/}.sig"
done

# mkarchiso installs them all in one pacman transaction, and that transaction
# is given up when one download in it fails. So they are fetched into pacman's
# cache first, by a script that tries again when a mirror drops a connection.
# mkarchiso then finds them there. The keys above have to be in place: the
# fetch checks every signature, as the install does.
bash "$HERE/fetch-packages.sh" "$STAGED"

echo ">> Building ShadowOS ISO (mkarchiso)"
mkarchiso -v -w "$WORK" -o "$OUT" "$STAGED"

echo ">> Done. ISO in: $OUT"
ls -lh "$OUT"/*.iso 2>/dev/null || ls -lh "$OUT"
