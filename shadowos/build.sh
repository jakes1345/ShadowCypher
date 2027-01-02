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
#     from it gets a new version of them with its other updates;
#   - the files in profile/airootfs that no package installs: what is the
#     live medium's alone, and system configuration that is the image's.
#
# The packages go through packaging/release/assemble.sh, which makes one release of
# them: the image holds what a system is updated to, and nothing beside it.
#
# Nothing is written into the checkout outside shadowos/work and shadowos/out.
#
#   SHADOWOS_SYSTEM=<directory>    a release that is put together already. The image is
#                                  made of that one, and no package is built here.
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

PKG_REPO="$WORK/shadowos-repo"        # ShadowOS's own packages
SYSTEM="${SHADOWOS_SYSTEM:-$WORK/system}"   # the release the image is made of
KEYRING="$WORK/gnupg"                 # the keys its packages are checked with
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

if [[ -n "${SHADOWOS_SYSTEM:-}" ]]; then
  if [[ ! -r "$SYSTEM/contents.tsv" || ! -r "$SYSTEM/shadowos-system.db" ]]; then
    echo "$SYSTEM holds no release: packaging/release/assemble.sh makes one." >&2
    exit 1
  fi
  SYSTEM="$(cd "$SYSTEM" && pwd)"
else
  BUILD_USER="${SHADOWOS_BUILD_USER:-${SUDO_USER:-}}"
  if [[ -z "$BUILD_USER" ]] || ! BUILD_UID="$(id -u "$BUILD_USER" 2>/dev/null)" || [[ "$BUILD_UID" -eq 0 ]]; then
    echo "The packages are built with makepkg, which does not run as root." >&2
    echo "Run this through sudo from a normal account, or name one: SHADOWOS_BUILD_USER=<user> $0" >&2
    exit 1
  fi
  BUILD_HOME="$(getent passwd "$BUILD_USER" | cut -d: -f6)"
fi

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
if [[ -z "${SHADOWOS_SYSTEM:-}" ]]; then
  echo ">> Building the ShadowOS packages (packaging/arch) as $BUILD_USER"
  install -d -o "$BUILD_USER" "$PKG_REPO"
  runuser -u "$BUILD_USER" -- env HOME="$BUILD_HOME" USER="$BUILD_USER" LOGNAME="$BUILD_USER" \
    PACKAGER="ShadowCypher <admin@shadowcypher.site>" UNPUBLISHED=1 \
    ${PUBLISHED_URL:+PUBLISHED_URL="$PUBLISHED_URL"} \
    bash "$REPO_ROOT/packaging/arch/build-repo.sh" "$PKG_REPO"

  # ── The release ──────────────────────────────────────────────────────────
  # Those packages and Arch's, at the versions Arch has at this moment. mkarchiso
  # installs them all in one pacman transaction, and that transaction is given up when
  # one download in it fails. So they are fetched before it, by a script that tries
  # again when a mirror drops a connection (fetch-packages.sh).
  echo ">> Putting the release together"
  SHADOWOS_BUILD_USER="$BUILD_USER" \
    bash "$REPO_ROOT/packaging/release/assemble.sh" "$PKG_REPO" "$(date -u +%Y.%m.%d)" "$SYSTEM"
fi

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
bash "$HERE/stage-profile.sh" "$PROFILE" "$SYSTEM" "$STAGED" \
  "$INSTALLER_BUILD/shadowos-installer=/usr/local/bin/shadowos-installer"

# The ISO used to carry a snapshot of the old Python/GTK app in
# /opt/shadowcypher. The desktop app is the package shadowcypher now; make
# sure a copy left in a checkout does not get into the image.
rm -rf "$STAGED/airootfs/opt/shadowcypher"

# ── Tor Browser ───────────────────────────────────────────────────────────────
# The one program on the image that is neither Arch's nor ShadowOS's: the Tor
# Project's own build. A live system that had to download it would do so at every
# start, through Tor. customize_airootfs.sh installs it once it has checked that
# it is signed with the Tor Project's key, and removes the download.
echo ">> Fetching Tor Browser"
bash "$HERE/fetch-tor-browser.sh" "$WORK/tor-browser"
install -d -m 700 "$STAGED/airootfs/root/tor-browser"
cp "$WORK/tor-browser/tor-browser.tar.xz" "$WORK/tor-browser/tor-browser.tar.xz.asc" "$STAGED/airootfs/root/tor-browser/"

# The GRUB theme, for the ISO's own boot menu. The installed system gets it
# from shadowos-branding; the ISO's GRUB looks in the profile's grub directory.
GRUB_THEME_SRC="$PROFILE/airootfs/usr/share/grub/themes/shadowos"
GRUB_THEME_DST="$STAGED/grub/themes/shadowos"
if [[ -d "$GRUB_THEME_SRC" ]]; then
  mkdir -p "$GRUB_THEME_DST"
  cp -r "$GRUB_THEME_SRC/." "$GRUB_THEME_DST/"
  echo ">> GRUB theme staged for the ISO's boot menu"
fi

# ── The keys ─────────────────────────────────────────────────────────────
# pacman checks each package again as it goes into the image: Arch's against the keys
# of Arch's packagers, ShadowOS's own, where they come signed, against ours. The
# machine's own keyring does not know ours, so there is one for this.
# shellcheck source=../packaging/release/keyring.sh
. "$REPO_ROOT/packaging/release/keyring.sh"
make_keyring "$KEYRING"
sed -i "/^\[options\]/a GPGDir = $KEYRING" "$STAGED/pacman.conf"

echo ">> Building ShadowOS ISO (mkarchiso)"
mkarchiso -v -w "$WORK" -o "$OUT" "$STAGED"

echo ">> Done. ISO in: $OUT"
ls -lh "$OUT"/*.iso 2>/dev/null || ls -lh "$OUT"
