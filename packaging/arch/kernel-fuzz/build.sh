#!/usr/bin/env bash
# The bug-catching build of ShadowOS's kernel, and the fuzzer that is set on it.
#
#   packaging/arch/kernel-fuzz/build.sh <output directory>
#
# The same source, patches and configuration as the kernel we ship (build-kernel.sh
# --source), with checks that are far too slow for a computer in use (config.bugs),
# without drivers nothing could reach (config.without), and everything in one file. The
# output directory gets:
#
#   bzImage, vmlinux   the kernel, and the one reports are read with
#   syzkaller/         syzkaller, which makes up system calls and learns from what they
#                      reach. It is what finds most bugs in Linux itself.
#
# Runs on Arch, as a user who can `sudo pacman`, with base-devel. Takes an hour on four
# processors, and some 15 GB.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
syzkaller=838cc5c1448a
die() { echo "kernel-fuzz: $*" >&2; exit 1; }
[[ $# -eq 1 ]] || { echo "usage: ${0##*/} <output directory>" >&2; exit 2; }
mkdir -p "$1"
out="$(cd "$1" && pwd)"
[[ -z $(ls -A "$out") ]] || die "$out is not empty"
work="$(mktemp -d "${TMPDIR:-/tmp}/kernel-fuzz.XXXXXX")"
chmod 755 "$work"
trap 'rm -rf -- "${work:?}"' EXIT

"$here/../build-kernel.sh" --source "$work/source"
sudo pacman -S --noconfirm --needed go git lz4 > /dev/null

git clone --quiet --filter=blob:none https://github.com/google/syzkaller "$work/syzkaller"
git -C "$work/syzkaller" checkout --quiet "$syzkaller"
make -C "$work/syzkaller" TARGETOS=linux TARGETARCH=amd64 manager executor
mkdir "$out/syzkaller"
cp -R "$work/syzkaller/bin" "$out/syzkaller/"
# The system calls it starts from
mkdir -p "$out/syzkaller/sys/linux"
cp -R "$work/syzkaller/sys/linux/test" "$out/syzkaller/sys/linux/"
[[ -x $out/syzkaller/bin/syz-manager && -x $out/syzkaller/bin/linux_amd64/syz-executor ]] || die "syzkaller was not built"
chmod -R u+w "$HOME/go" 2> /dev/null || true

cd "$work/source"
patch -Np1 < "$here/canary-and-kasan.patch"
merge() { scripts/kconfig/merge_config.sh -m .config "$@" > /dev/null; make -s LLVM=1 olddefconfig; }
merge "$here/config.without" "$here/config.bugs"
make -s LLVM=1 mod2yesconfig
merge "$here/config.without" "$here/config.bugs"
wrong=0
while read -r line; do
    [[ $line == CONFIG_*=* ]] || continue
    grep -qxF -- "$line" .config || { echo "config.bugs: $line did not hold" >&2; wrong=1; }
done < "$here/config.bugs"
(( ! wrong )) || die "the configuration is not what it was meant to be"

# Line numbers are all a report needs. Everything there is to know about the source makes
# a file of many GB.
make LLVM=1 KCFLAGS=-gline-tables-only -j"$(nproc)" vmlinux bzImage > "$work/log" 2>&1 \
    || { grep -E 'error:|Error ' "$work/log" | head -n 20; tail -n 20 "$work/log"; die "the kernel was not built"; }
cp vmlinux arch/x86/boot/bzImage "$out/"
ls -l "$out"
