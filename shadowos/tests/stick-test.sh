#!/usr/bin/env bash
# Does anything of a live session stay in the computer's memory when it ends?
#
#   tests/stick-test.sh <iso> [directory for the logs]
#
# Starts the ISO from a USB stick, twice, and lets stick-test-inside.sh leave something to
# find in every place where a session keeps things: the home directory, the clipboard, a
# running program, the processor's registers, swap, an encrypted drive that is open, and so
# on. The machine's memory is a file here, so all of it can be searched from outside.
# First while the session runs: everything has to be found, or finding nothing later would
# mean nothing. Then the session ends, once by pulling the stick out and once with the power
# button, there after an update of shadowos-wipe itself in the session. The machine has to
# switch itself off, and nothing may be found any more.
#
# Pulling out another stick must do nothing, and a drive of one's own keeps its files.
#
# The machine's memory is also the only thing this can look at. What a graphics card or a
# drive has in a memory of its own is not in there.
#
# Needs qemu-system-x86_64, e2fsprogs, a C compiler, and some 5 GB in /dev/shm or beside
# the logs. Without KVM the machine is emulated, and the two take an hour.
# STICK_TEST_WAYS=pull or =button does only one.
set -euo pipefail
[[ $# -ge 1 && $# -le 2 ]] || { echo "usage: ${0##*/} <iso> [directory for the logs]" >&2; exit 2; }
iso=$1
here=$(cd "$(dirname "$0")" && pwd)
[[ -r $iso ]] || { echo "$iso: no such ISO" >&2; exit 2; }
for tool in qemu-system-x86_64 mkfs.ext4 debugfs e2fsck cc; do
    command -v "$tool" > /dev/null || { echo "$tool is not installed" >&2; exit 2; }
done
work=$(mktemp -d)
logs=${2:-$work/logs}
mkdir -p "$logs"
ram=$work/memory qemu="" drain=""
(( $(df --output=avail -k /dev/shm | tail -n 1) < 5000000 )) || ram=$(mktemp /dev/shm/stick-test.XXXXXX)
cleanup() {
    [[ -z $qemu ]] || kill "$qemu" 2> /dev/null || true
    [[ -z $drain ]] || kill "$drain" 2> /dev/null || true
    rm -f -- "${ram:?}"
    rm -rf -- "${work:?}"
}
trap cleanup EXIT

if [[ -r /dev/kvm && -w /dev/kvm ]]; then
    speed=(-accel kvm -cpu host) patience=1
else
    speed=(-accel tcg,thread=multi -cpu max) patience=20
    echo "This machine is emulated, because /dev/kvm cannot be opened here. It takes a while."
fi
for pair in "/usr/share/edk2/x64/OVMF_CODE.4m.fd /usr/share/edk2/x64/OVMF_VARS.4m.fd" "/usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_VARS_4M.fd"; do
    read -r code vars <<< "$pair"
    [[ ! -r $code || ! -r $vars ]] || break
done
[[ -r $code && -r $vars ]] || { echo "no OVMF firmware is installed" >&2; exit 2; }

failed=0 total=0
# check <what> <got> <want>
check() {
    total=$((total + 1))
    if [[ $2 == "$3" ]]; then printf '  ok    %s\n' "$1"; else
        failed=$((failed + 1))
        printf '  FAIL  %s\n          got [%s], and should have got [%s]\n' "$1" "$2" "$3"
    fi
}

# ── What the machine is handed ───────────────────────────────────────────────
credentials=()
credential() {
    { printf 'io.systemd.credential.binary:%s=' "$1"; base64 -w 0 "$2"; } > "$work/credential.$1"
    credentials+=(-smbios "type=11,path=$work/credential.$1")
}
cat > "$work/unit" << 'UNIT'
[Unit]
Description=ShadowOS stick test
ConditionPathExists=!/etc/initrd-release

[Service]
Type=exec
ImportCredential=shadowos.stick-test*
ExecStart=/usr/bin/bash -c 'bash <(gunzip < %d/shadowos.stick-test) 2>&1 | cat'
StandardInput=null
StandardOutput=file:/dev/ttyS1
StandardError=inherit
UNIT
printf '[Unit]\nWants=shadowos-stick-test.service\n' > "$work/wants"
gzip -9 < "$here/stick-test-inside.sh" > "$work/inside.gz"
printf '%s' "$patience" > "$work/patience"
cc -O1 -static -nostdlib -ffreestanding -fno-stack-protector -o "$work/holds" "$here/stick-test-holds.c"
gzip -9 < "$work/holds" > "$work/holds.gz"
credential systemd.extra-unit.shadowos-stick-test.service "$work/unit"
credential systemd.unit-dropin.multi-user.target "$work/wants"
credential shadowos.stick-test "$work/inside.gz"
credential shadowos.stick-test.patience "$work/patience"
credential shadowos.stick-test.holds "$work/holds.gz"

# ── What is looked for ───────────────────────────────────────────────────────
places=(home temporary shared program registers clipboard swap drive secret)
mark() { printf '%s' "stick-test $1" | sha256sum | cut -c1-64; }
for place in "${places[@]}"; do mark "$place"; done > "$work/marks"
key="$(mark key1 | sed 's/../\\x&/g')|$(mark key2 | sed 's/../\\x&/g')"
# search: which of them are in the machine's memory, in the order above.
search() {
    LC_ALL=C grep -aoFf "$work/marks" "$ram" | sort | uniq -c > "$work/found" || true
    local place
    for place in "${places[@]}"; do
        ! grep -q "$(mark "$place")" "$work/found" || printf '%s ' "$place"
    done
    ! LC_ALL=C grep -qaP "$key" "$ram" || printf 'key'
}

# ── A session ────────────────────────────────────────────────────────────────
results() { tr -d '\r' < "$logs/$way.result.log" | sed -n '/^ShadowOS stick test, inside the machine$/,$p'; }
said() { results | sed -n "s/^$1: //p" | tail -n 1; }
tell() { echo "$1" >&9; }
runs() { kill -0 "$qemu" 2> /dev/null; }
session() {
    way=$1
    local start limit allowed bench=$work/$1
    echo
    if [[ $way == pull ]]; then echo "── The stick is pulled out"; else echo "── The power button"; fi
    : > "$logs/$way.console.log"
    : > "$logs/$way.result.log"
    mkdir -p "$bench/own"
    echo "a file of one's own" > "$bench/own/kept"
    truncate -s 64M "$bench/own.img" "$bench/secret.img" "$bench/other.img"
    mkfs.ext4 -q -d "$bench/own" "$bench/own.img"
    cp "$vars" "$bench/vars.fd"
    printf 'io.systemd.credential:shadowos.stick-test.way=%s' "$way" > "$bench/way"
    : > "$ram"
    mkfifo "$bench/monitor.in" "$bench/monitor.out"
    exec 9<> "$bench/monitor.in"
    cat "$bench/monitor.out" > /dev/null &
    drain=$!
    qemu-system-x86_64 \
        -machine q35,smbios-entry-point-type=64,memory-backend=ram "${speed[@]}" -smp "$(( $(nproc) > 4 ? 4 : $(nproc) ))" -m 4096 \
        -object "memory-backend-file,id=ram,size=4096M,mem-path=$ram,share=on" \
        -drive "if=pflash,format=raw,readonly=on,file=$code" -drive "if=pflash,format=raw,file=$bench/vars.fd" \
        -device qemu-xhci,id=usb,p2=8,p3=8 \
        -drive "if=none,id=stick,file=$iso,format=raw,readonly=on" -device usb-storage,bus=usb.0,id=thestick,drive=stick,removable=on,bootindex=0 \
        -drive "if=none,id=own,file=$bench/own.img,format=raw" -device virtio-blk-pci,drive=own,serial=own \
        -drive "if=none,id=secret,file=$bench/secret.img,format=raw" -device virtio-blk-pci,drive=secret,serial=secret \
        -drive "if=none,id=other,file=$bench/other.img,format=raw" \
        -vga none -device virtio-vga -display none -nic none -device virtio-rng-pci \
        "${credentials[@]}" -smbios "type=11,path=$bench/way" -serial "file:$logs/$way.console.log" -serial "file:$logs/$way.result.log" \
        -monitor "pipe:$bench/monitor" -parallel none -no-reboot < /dev/null &
    qemu=$!
    start=$SECONDS limit=$(( patience == 1 ? 600 : 3600 ))
    until results | grep -qx 'everything is in place'; do
        if ! runs || (( SECONDS - start > limit )); then
            results
            check "The session starts, and everything is put in place" no yes
            tr -d '\r' < "$logs/$way.console.log" | tail -n 30 | cut -c1-200
            ! runs || kill "$qemu"
            wait "$qemu" 2> /dev/null || true
            qemu=""
            return
        fi
        sleep 1
    done
    results | grep '^note:' || true
    check "The stick is watched" "$(said watcher)" "active Watching the stick ShadowOS runs from."
    check "Some of it is swapped out ($(said swapped))" "$([[ $(said swapped) != "0 KB" ]] && echo yes)" yes
    if [[ $way == pull ]]; then
        tell "device_add usb-storage,bus=usb.0,id=another,drive=other,removable=on"
        sleep $(( patience == 1 ? 5 : 30 ))
        tell "device_del another"
        sleep $(( patience == 1 ? 5 : 30 ))
        check "Pulling out another stick changes nothing" "$(runs && echo on)" on
    fi
    check "While it runs, all of it is in memory" "$(search)" "${places[*]} key"

    start=$SECONDS allowed=60
    if [[ $way == pull ]]; then allowed=10; tell "device_del thestick"; else tell system_powerdown; fi
    while runs && (( SECONDS - start < allowed * (patience == 1 ? 1 : 12) )); do sleep 0.2; done
    check "It switches itself off ($(( SECONDS - start )) s)" "$(runs && echo "still on" || echo off)" off
    ! runs || kill "$qemu"
    wait "$qemu" 2> /dev/null || true
    qemu=""
    check "Then nothing of it is in memory" "$(search)" ""
    [[ ! -s $work/found ]] || sed 's/^/          /' "$work/found"
    check "One's own drive has the file it had, and all of the new one" \
        "$(debugfs -R 'cat kept' "$bench/own.img" 2> /dev/null), $(debugfs -R 'cat new' "$bench/own.img" 2> /dev/null | grep -cx "$(mark drive)")" "a file of one's own, 20000"
    # Its journal is played back first, as the next computer it is put into would.
    e2fsck -fy "$bench/own.img" > /dev/null 2>&1 || true
    check "and is in order" "$(e2fsck -fn "$bench/own.img" > /dev/null 2>&1 && echo yes)" yes
}
for way in ${STICK_TEST_WAYS:-pull button}; do session "$way"; done
echo
if (( failed )); then echo "$failed of $total checks failed."; exit 1; fi
echo "All $total checks passed."
