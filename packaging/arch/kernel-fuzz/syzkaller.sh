#!/usr/bin/env bash
# syzkaller, which makes up system calls for a kernel and learns from what they reach. It
# is what finds most bugs in Linux itself.
#
#   packaging/arch/kernel-fuzz/syzkaller.sh <output directory>
#
# Runs on Arch, as a user who can `sudo pacman`, with base-devel. Takes a few minutes.
set -euo pipefail

version=838cc5c1448a
[[ $# -eq 1 ]] || { echo "usage: ${0##*/} <output directory>" >&2; exit 2; }
mkdir -p "$1"
out="$(cd "$1" && pwd)"
[[ -z $(ls -A "$out") ]] || { echo "kernel-fuzz: $out is not empty" >&2; exit 1; }
work="$(mktemp -d "${TMPDIR:-/tmp}/syzkaller.XXXXXX")"
trap 'chmod -R u+w "${work:?}"; rm -rf -- "${work:?}"' EXIT
export GOPATH=$work/go GOCACHE=$work/cache

sudo pacman -Sy --noconfirm --needed go git > /dev/null
git clone --quiet --filter=blob:none https://github.com/google/syzkaller "$work/source"
git -C "$work/source" checkout --quiet "$version"
make -C "$work/source" TARGETOS=linux TARGETARCH=amd64 manager executor execprog
mkdir -p "$out"/{bin/linux_amd64,sys/linux}
cp "$work/source/bin/syz-manager" "$out/bin/"
cp "$work"/source/bin/linux_amd64/syz-{executor,execprog} "$out/bin/linux_amd64/"
# The system calls it starts from
cp -R "$work/source/sys/linux/test" "$out/sys/linux/"
du -sh "$out"
