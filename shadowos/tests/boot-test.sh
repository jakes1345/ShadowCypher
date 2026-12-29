#!/usr/bin/env bash
# Boots a ShadowOS ISO the way a machine boots it, and checks the running
# system from the inside.
#
#   tests/boot-test.sh <iso> [directory for the logs]
#
# The other tests in this directory each check one part, in a container, with
# stand-ins for the system around it. This one checks what only a boot shows:
# that the ISO starts at all, that the hardening it promises is in force on
# the kernel it starts, and that privacy mode and shadow-vpn hold where they
# are installed, with the real systemd, AppArmor, resolver and firewall
# around them. What is checked is in boot-test-inside.sh.
#
# The ISO is not changed and nothing is typed into it: firmware, boot menu and
# default entry run as they would on a real machine. QEMU hands the machine
# systemd credentials, as a hypervisor may (SMBIOS type 11). They add one
# service, which runs boot-test-inside.sh as root, writes what it finds to the
# second serial port and switches the machine off. A machine whose hypervisor
# is not the tester's gets no such thing.
#
# The machine has a USB controller with a keyboard on it. The script inside
# asks for another to be plugged in, by a line it writes, each time it wants
# to see what ShadowOS does with a USB device that turns up: this script
# watches for the line and plugs one in through QEMU's monitor.
#
# Needs qemu-system-x86_64. Uses KVM where /dev/kvm can be opened; without it
# the machine is emulated, which takes some twenty times as long. Boots with
# UEFI firmware (OVMF) where that is installed and with the BIOS otherwise;
# BOOT_TEST_FIRMWARE=uefi or =bios insists on one.
set -euo pipefail

[[ $# -ge 1 && $# -le 2 ]] || { echo "usage: ${0##*/} <iso> [directory for the logs]" >&2; exit 2; }
iso=$1
here=$(cd "$(dirname "$0")" && pwd)
inside="$here/boot-test-inside.sh"

[[ -r $iso ]] || { echo "$iso: no such ISO" >&2; exit 2; }
[[ -r $inside ]] || { echo "$inside is missing" >&2; exit 2; }
command -v qemu-system-x86_64 > /dev/null || { echo "qemu-system-x86_64 is not installed" >&2; exit 2; }

work=$(mktemp -d)
logs=${2:-$work/logs}
mkdir -p "$logs"
: > "$logs/console.log"
: > "$logs/result.log"
qemu=""
drain=""
cleanup() {
    [[ -z $qemu ]] || kill "$qemu" 2> /dev/null || true
    [[ -z $drain ]] || kill "$drain" 2> /dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT

# ── The machine ──────────────────────────────────────────────────────────────
if [[ -r /dev/kvm && -w /dev/kvm ]]; then
    speed=(-accel kvm -cpu host)
    patience=1
    echo "Machine: KVM"
else
    speed=(-accel tcg,thread=multi -cpu max)
    patience=20
    echo "Machine: emulated, because /dev/kvm cannot be opened here. This takes a while."
fi
cpus=$(nproc)
(( cpus > 4 )) && cpus=4

# UEFI firmware as Arch and as Debian and Ubuntu install it: the code, and a
# copy of the variables for this machine to write to.
firmware=()
want=${BOOT_TEST_FIRMWARE:-}
if [[ $want != bios ]]; then
    for pair in \
        "/usr/share/edk2/x64/OVMF_CODE.4m.fd /usr/share/edk2/x64/OVMF_VARS.4m.fd" \
        "/usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_VARS_4M.fd" \
        "/usr/share/OVMF/OVMF_CODE.fd /usr/share/OVMF/OVMF_VARS.fd"; do
        read -r code vars <<< "$pair"
        if [[ -r $code && -r $vars ]]; then
            cp "$vars" "$work/vars.fd"
            firmware=(-drive "if=pflash,format=raw,readonly=on,file=$code"
                      -drive "if=pflash,format=raw,file=$work/vars.fd")
            break
        fi
    done
fi
if (( ${#firmware[@]} )); then
    echo "Firmware: UEFI, so the boot menu is GRUB's"
elif [[ $want == uefi ]]; then
    echo "BOOT_TEST_FIRMWARE=uefi, but no OVMF firmware is installed" >&2
    exit 2
else
    echo "Firmware: BIOS, so the boot menu is syslinux's"
fi

# ── What the machine is handed ───────────────────────────────────────────────
# One SMBIOS string per credential, each in a file: QEMU takes a string of any
# length that way, and base64 keeps line breaks out of it.
credential() {
    local name=$1 file=$2
    {
        printf 'io.systemd.credential.binary:%s=' "$name"
        base64 -w 0 "$file"
    } > "$work/credential.$name"
    credentials+=(-smbios "type=11,path=$work/credential.$name")
}
# The script that runs inside goes over compressed. All credentials together
# have to stay under 128 KB: with more, the kernel stops in its first line, and
# all there is to see is a machine that hangs.
script_credential() {
    gzip -9 < "$2" > "$work/script.gz"
    credential "$1" "$work/script.gz"
    if (( $(stat -c %s "$work/credential.$1") > 100000 )); then
        echo "$2 is too large to hand to a virtual machine, even compressed" >&2
        exit 2
    fi
}
credentials=()

# Type=exec: the service counts as started once the script runs, so the boot
# it is there to judge is not held up waiting for it. The script writes into
# a pipe, not to the serial port itself: a program that finds itself on a
# terminal may open a pager and wait for a key nobody will press.
cat > "$work/unit" << 'EOF'
[Unit]
Description=ShadowOS boot test
ConditionPathExists=!/etc/initrd-release

[Service]
Type=exec
ImportCredential=shadowos.boot-test*
ExecStart=/usr/bin/bash -c 'bash <(gunzip < %d/shadowos.boot-test) 2>&1 | cat'
StandardInput=null
StandardOutput=file:/dev/ttyS1
StandardError=inherit
EOF
cat > "$work/wants" << 'EOF'
[Unit]
Wants=shadowos-boot-test.service
EOF
# How many times longer than on real hardware the script should wait for
# things.
printf '%s' "$patience" > "$work/patience"

credential systemd.extra-unit.shadowos-boot-test.service "$work/unit"
credential systemd.unit-dropin.multi-user.target "$work/wants"
script_credential shadowos.boot-test "$inside"
credential shadowos.boot-test.patience "$work/patience"
credential shadowos.boot-test.browser "$here/ask-browser.sh"

# ── A hand to plug things in with ────────────────────────────────────────────
# QEMU's monitor, on a pair of pipes: commands go in through one, and what it
# answers is read off the other so that it never fills. The one for commands
# is held open here for reading as well as writing: a write to it then never
# waits for a QEMU that has gone.
mkfifo "$work/monitor.in" "$work/monitor.out"
exec 9<> "$work/monitor.in"
cat "$work/monitor.out" > /dev/null &
drain=$!
# The line the script inside writes when it wants a keyboard plugged in.
PLUG='(the test bench is asked to plug in a USB keyboard)'
plugged=0

# ── Boot ─────────────────────────────────────────────────────────────────────
# The network is QEMU's own: a DHCP server that hands out an address, and a
# host at 10.0.2.2 that answers pings. It leads nowhere (restrict=on), so no
# gateway is handed out. The test needs an "outside" to try to reach, not the
# internet.
qemu-system-x86_64 \
    -machine q35,smbios-entry-point-type=64 \
    "${speed[@]}" -smp "$cpus" -m 4096 \
    "${firmware[@]}" \
    -drive "file=$iso,format=raw,media=cdrom,readonly=on" \
    -vga none -device virtio-vga -display none \
    -nic user,model=virtio-net-pci,restrict=on \
    -device virtio-rng-pci \
    -device qemu-xhci,id=usb,p2=8,p3=8 -device usb-kbd,bus=usb.0 \
    "${credentials[@]}" \
    -serial "file:$logs/console.log" \
    -serial "file:$logs/result.log" \
    -monitor "pipe:$work/monitor" -parallel none -no-reboot &
qemu=$!

# The firmware and the boot menu write to every serial port there is. What
# counts on the second one starts with the first line of the script inside.
results() { tr -d '\r' < "$logs/result.log" | sed -n '/^ShadowOS boot test, inside the machine$/,$p'; }

# A quarter of an hour with KVM, where the whole run takes three or four
# minutes; an hour and a half emulated, where it takes half an hour.
if (( patience == 1 )); then limit=900; else limit=5400; fi
echo "Booting $(basename "$iso"); giving it up to $(( limit / 60 )) minutes."
started=$SECONDS
shown=0
while kill -0 "$qemu" 2> /dev/null; do
    if (( SECONDS - started > limit )); then
        echo
        echo "The machine was still running after $(( limit / 60 )) minutes, and was stopped."
        kill "$qemu" 2> /dev/null || true
        break
    fi
    # A keyboard for each time the script inside has asked for one.
    asked=$(results | grep -cF -- "$PLUG" || true)
    while (( plugged < asked )); do
        plugged=$((plugged + 1))
        echo "device_add usb-kbd,bus=usb.0,id=plugged$plugged" >&9
    done
    # What the script inside has written so far, as it arrives.
    have=$(results | wc -l)
    if (( have > shown )); then
        results | sed -n "$(( shown + 1 )),${have}p"
        shown=$have
    fi
    sleep 2
done
wait "$qemu" 2> /dev/null || true
qemu=""
drain=""
results | sed -n "$(( shown + 1 )),\$p"
echo
echo "It ran for $(( (SECONDS - started) / 60 )) min $(( (SECONDS - started) % 60 )) s."

# ── The verdict ──────────────────────────────────────────────────────────────
verdict=$(results | grep -E '^(All [0-9]+ checks passed\.|[0-9]+ of [0-9]+ checks failed\.)$' | tail -n 1 || true)
if [[ $verdict == All* ]]; then
    exit 0
fi
if [[ -z $verdict ]]; then
    echo "The test inside the machine did not finish, so there is no verdict."
    echo "The last of what the machine wrote to its console:"
    # Without the colours and cursor movements meant for a terminal.
    tr -d '\r' < "$logs/console.log" | sed -e 's/\x1b\[[0-9;?]*[A-Za-z]//g' -e 's/\x1b[()][A-Za-z0-9]//g' \
        | grep -v '^[[:space:]]*$' | tail -n 60 | cut -c1-200 | sed 's/^/    /'
fi
[[ $logs == "$work"/* ]] || echo "Console and results are in $logs."
exit 1
