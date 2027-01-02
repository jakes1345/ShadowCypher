#!/usr/bin/env bash
# Build the ShadowOS ISO on a host that is not Arch, in a container.
#
#   shadowos/build-docker.sh
#
# This runs build.sh in an Arch container, the way the CI workflow does, and
# nothing else: what goes into the image is decided in build.sh alone. The
# ISO is written to shadowos/out, and the packages pacman downloads are kept
# in shadowos/pkg-cache for the next build.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
IMAGE="shadowos-builder:latest"

mkdir -p "$HERE/out" "$HERE/work" "$HERE/pkg-cache"

echo ">> [1/2] Building the builder image ($IMAGE)"
docker build -t "$IMAGE" "$HERE"

echo ">> [2/2] Running build.sh in the container"
# build.sh reads the whole checkout: the packages it builds are made from
# packaging/arch, shadowcypher-qt and shadowos/profile.
docker run --rm --privileged --network=host \
  -v "$REPO_ROOT":/build \
  -v "$HERE/pkg-cache":/var/cache/pacman/pkg \
  -e SHADOWOS_PUBLISHED_URL \
  -w /build/shadowos \
  "$IMAGE" -ec '
    pacman-key --init
    pacman-key --populate archlinux

    # Upgrade the image, then install what the build needs. Installing new
    # packages without upgrading (pacman -Sy) fails as soon as one of them
    # needs a newer library than the image has.
    pacman -Syu --noconfirm --needed archiso base-devel curl jq git rsync grub cmake ninja make gcc pkgconf openssl \
        qt6-base qt6-websockets qt6-wayland wayland wayland-protocols

    # build.sh builds the ShadowOS packages the image installs. That is
    # makepkg, which refuses to run as root and installs what a package needs
    # to build through sudo.
    useradd -m builder
    echo "builder ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/builder

    SHADOWOS_BUILD_USER=builder bash build.sh
  '

echo ">> Done. ISO in: $HERE/out"
ls -lh "$HERE/out"
