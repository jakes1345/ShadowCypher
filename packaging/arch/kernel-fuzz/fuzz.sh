#!/usr/bin/env bash
# Makes up system calls and sets them on ShadowOS's kernel, to find what breaks it.
#
#   packaging/arch/kernel-fuzz/fuzz.sh <kernel> <syzkaller> <work directory> <minutes>
#
# <kernel> is what build.sh made, and <syzkaller> what syzkaller.sh made. Two virtual
# machines start the kernel with the settings a ShadowOS system has (sysctl.d), and run
# what syzkaller makes up, as an account without rights. So it looks for what somebody
# can do to the kernel who has got into a program, which is the way in that the kernel
# has to hold. The work directory keeps what it has learned (corpus.db); give it to the
# next run.
#
# Exits with 1 when something was found. The reports are in <work directory>/found.
#
# Runs on Arch as root, with qemu-system-x86_64, openssh, e2fsprogs, iproute2, procps-ng
# and llvm. With KVM it gets through many times as much as without.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
settings=$here/../../../shadowos/profile/airootfs/etc/sysctl.d/99-shadowos.conf
die() { echo "kernel-fuzz: $*" >&2; exit 2; }
[[ $# -eq 4 && $4 =~ ^[1-9][0-9]*$ ]] || { echo "usage: ${0##*/} <kernel> <syzkaller> <work directory> <minutes>" >&2; exit 2; }
[[ -s $1/bzImage && -s $1/vmlinux ]] || die "$1 does not hold what build.sh makes"
[[ -x $2/bin/syz-manager ]] || die "$2 does not hold what syzkaller.sh makes"
[[ -s $settings ]] || die "there is no $settings"
kernel="$(cd "$1" && pwd)"
syzkaller="$(cd "$2" && pwd)"
mkdir -p "$3"
work="$(cd "$3" && pwd)"
minutes=$4
temporary="$(mktemp -d)"
trap 'rm -rf -- "${temporary:?}"' EXIT

# ── the disk: a shell, a way to log in, and ShadowOS's settings ──
root=$temporary/root
mkdir -p "$root"/{proc,sys,dev,tmp,run,root/.ssh,etc/ssh,usr/{bin,lib/ssh,share/empty.sshd}}
for link in bin:usr/bin sbin:usr/bin lib:usr/lib lib64:usr/lib usr/lib64:lib usr/sbin:bin; do ln -s "${link#*:}" "$root/${link%%:*}"; done
put() {
    local library
    cp -L "$1" "$root$2"
    while read -r library; do [[ -e $root/usr/lib/${library##*/} ]] || cp -L "$library" "$root/usr/lib/"; done < <(ldd "$1" 2> /dev/null | grep -oE '/[^ ]+')
}
for tool in bash mount umount mountpoint cat ls mkdir chmod cp mv rm ln pwd uname dmesg grep sleep ip sshd scp id env touch head tail sed stat timeout sysctl; do
    put "/usr/bin/$tool" "/usr/bin/$tool"
done
for tool in sftp-server sshd-session sshd-auth; do put "/usr/lib/ssh/$tool" "/usr/lib/ssh/$tool"; done
ln -s bash "$root/usr/bin/sh"
printf '%s\n' 'root::0:0::/root:/bin/bash' 'sshd:x:33:33::/:/bin/false' 'nobody:x:65534:65534::/:/bin/false' > "$root/etc/passwd"
printf '%s\n' 'root:x:0:' 'sshd:x:33:' 'nobody:x:65534:' > "$root/etc/group"
echo 'root::1::::::' > "$root/etc/shadow"
ssh-keygen -q -t ed25519 -N '' -f "$temporary/key"
ssh-keygen -q -t ed25519 -N '' -f "$root/etc/ssh/host"
cp "$temporary/key.pub" "$root/root/.ssh/authorized_keys"
chmod 700 "$root/root" "$root/root/.ssh"
printf '%s\n' 'HostKey /etc/ssh/host' 'PermitRootLogin yes' 'PasswordAuthentication no' 'StrictModes no' \
    'Subsystem sftp /usr/lib/ssh/sftp-server' > "$root/etc/ssh/sshd_config"
cp "$settings" "$root/etc/sysctl.conf"
cat > "$root/init" << 'INIT'
#!/bin/bash
export PATH=/usr/bin HOME=/root
mount -t proc proc /proc
mount -t sysfs sys /sys
mountpoint -q /dev || mount -t devtmpfs dev /dev
mkdir -p /dev/pts /dev/shm
mount -t devpts pts /dev/pts
mount -t tmpfs shm /dev/shm
mount -t tmpfs run /run
mount -t debugfs debug /sys/kernel/debug
mount -t securityfs security /sys/kernel/security
mount -t configfs config /sys/kernel/config
mount -t binfmt_misc binfmt /proc/sys/fs/binfmt_misc
mount -t cgroup2 cgroup /sys/fs/cgroup
mount -t fusectl fuse /sys/fs/fuse/connections
mkdir -p /run/sshd
chmod 1777 /tmp
ip link set lo up
# The network card. Other interfaces are only software, and have no device.
for card in /sys/class/net/*/device; do
    card=${card%/device} card=${card##*/}
    ip link set "$card" up
    ip address add 10.0.2.15/24 dev "$card"
    ip route add default via 10.0.2.2
    break
done
sysctl -qe -p /etc/sysctl.conf
echo "ready: $(uname -r)"
while :; do /usr/bin/sshd -D -e; sleep 1; done
INIT
chmod +x "$root/init"
truncate -s 512M "$temporary/disk"
mkfs.ext4 -q -F -d "$root" "$temporary/disk"

# ── the fuzzer ──
accelerator="-enable-kvm -cpu host,migratable=off"
[[ -w /dev/kvm ]] || { accelerator="-accel tcg,thread=multi -cpu max"; echo "No KVM: this will be slow."; }
# slab_debug: KASAN writes its notes on a freed object of less than 16 bytes over the
# canary that stands behind it. It keeps them elsewhere when slab debugging is on, and
# naming a cache that does not exist turns that on and nothing else.
cat > "$temporary/config" << CONFIG
{
    "target": "linux/amd64",
    "http": "127.0.0.1:56741",
    "workdir": "$work",
    "kernel_obj": "$kernel",
    "image": "$temporary/disk",
    "sshkey": "$temporary/key",
    "ssh_user": "root",
    "syzkaller": "$syzkaller",
    "procs": 4,
    "sandbox": "setuid",
    "reproduce": false,
    "type": "qemu",
    "vm": {
        "count": 2,
        "cpu": 2,
        "mem": 2048,
        "kernel": "$kernel/bzImage",
        "cmdline": "root=/dev/sda rw init=/init slab_debug=F,nosuchcache",
        "qemu_args": "-machine pc $accelerator",
        "network_device": "virtio-net-pci"
    }
}
CONFIG
rm -rf -- "${work:?}/crashes" "${work:?}/found"
echo "Fuzzing for $minutes minutes"
status=0
timeout --signal=INT --kill-after=120 "$((minutes * 60))" "$syzkaller/bin/syz-manager" -config "$temporary/config" > "$temporary/log" 2>&1 || status=$?
grep -E '^(Sandbox|Coverage|KcovResetIoctl|syscalls) ' "$temporary/log" | grep -E 'Setuid|Coverage|syscalls' || true
last=$(grep -oE 'corpus=[0-9]+ coverage=[0-9]+ exec total=[0-9]+' "$temporary/log" | tail -n 1 || true)
echo "${last:-It ran nothing}"
# 124: the time was up, which is how it is meant to end.
if [[ $status -ne 124 || -z $last || ${last##*=} -lt 1000 ]]; then
    tail -n 30 "$temporary/log"
    die "the fuzzer did not do its work (exit $status)"
fi

# ── what it found ──
# Not bugs of the kernel: the machine or the connection to it gave out, or the check of
# locks ran out of room.
trouble='^(no output from test machine|lost connection to test machine|test machine is not executing programs|suppressed report|SYZFAIL.*|SYZFATAL.*|timed out|BUG: MAX_LOCKDEP_.* too low!)$'
mkdir "$work/found"
found=0
for crash in "$work"/crashes/*/; do
    [[ -s $crash/description ]] || continue
    title=$(< "$crash/description")
    if [[ $title =~ $trouble ]]; then echo "  (not the kernel) $title"; continue; fi
    found=$((found + 1))
    echo "  FOUND  $title"
    report=("$crash"/report*)
    { echo "$title"; echo; if [[ -e ${report[0]} ]]; then cat "${report[0]}"; fi; } > "$work/found/$found.txt"
done
if (( found )); then echo "$found found. The reports are in $work/found"; exit 1; fi
echo "Nothing found."
