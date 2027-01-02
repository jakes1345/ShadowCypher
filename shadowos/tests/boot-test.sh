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
#
# BOOT_TEST=wire runs another test in the same machine: wire-test-inside.sh. Its
# network has a way out (one that leads nowhere, in a network namespace of its
# own), so that programs try to use it. Everything the machine sends is recorded
# from the moment it is switched on, and the recording is what is judged: nothing
# but what it takes to get an address until somebody has said how to connect, and
# nothing but Tor's connections after that. Needs tcpdump and unshare.
set -euo pipefail

[[ $# -ge 1 && $# -le 2 ]] || { echo "usage: ${0##*/} <iso> [directory for the logs]" >&2; exit 2; }
iso=$1
here=$(cd "$(dirname "$0")" && pwd)
what=${BOOT_TEST:-boot}
case $what in
    boot) inside="$here/boot-test-inside.sh" ;;
    wire) inside="$here/wire-test-inside.sh" ;;
    *) echo "BOOT_TEST=$what: there is no such test" >&2; exit 2 ;;
esac

[[ -r $iso ]] || { echo "$iso: no such ISO" >&2; exit 2; }
[[ -r $inside ]] || { echo "$inside is missing" >&2; exit 2; }
command -v qemu-system-x86_64 > /dev/null || { echo "qemu-system-x86_64 is not installed" >&2; exit 2; }
if [[ $what == wire ]]; then
    for tool in tcpdump unshare; do
        command -v "$tool" > /dev/null || { echo "$tool is not installed" >&2; exit 2; }
    done
fi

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
#
# The wire test has the same network with a gateway and a name server, and nothing
# behind them: QEMU itself runs where there is no network. What the machine sends
# is written down by QEMU, so nothing inside can keep a packet out of it.
#
# The card is one the firmware has no driver for, and it gets none (romfile=).
# UEFI firmware asks the network for something to start before ShadowOS runs, with
# the card's own address, and this is about what ShadowOS sends.
around=()
network=(-nic user,model=virtio-net-pci,restrict=on)
if [[ $what == wire ]]; then
    around=(unshare --net)
    (( EUID == 0 )) || around=(unshare --map-current-user --net)
    network=(-netdev user,id=net0 -device e1000e,netdev=net0,romfile=
             -object "filter-dump,id=wire,netdev=net0,queue=rx,file=$logs/sent.pcap")
fi
"${around[@]}" qemu-system-x86_64 \
    -machine q35,smbios-entry-point-type=64 \
    "${speed[@]}" -smp "$cpus" -m 4096 \
    "${firmware[@]}" \
    -drive "file=$iso,format=raw,media=cdrom,readonly=on" \
    -vga none -device virtio-vga -display none \
    "${network[@]}" \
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

# ── What was on the wire ─────────────────────────────────────────────────────
# The script inside ends each part with an ARP question for an address nobody has.
wire_failed=0
if [[ $what == wire ]]; then
    sent="$logs/sent.pcap"
    # seen <filter>: the packets that match, a line each, with the time first.
    seen() { tcpdump -nn -tt -r "$sent" "$1" 2> /dev/null; }
    mark() { seen "arp and dst host 10.0.2.$1" | awk '{ print $1; exit }'; }
    # part <from> <to> <filter>: how many packets of each kind and to where.
    part() {
        seen "$3" | awk -v from="$1" -v to="$2" '$1 + 0 >= from + 0 && $1 + 0 < to + 0 { $1 = ""; print substr($0, 2, 110) }' \
            | sed -E 's/, (id|seq|ack|length|win|options) .*//' | sort | uniq -c | sort -rn
    }
    wire_ok()  { printf '  ok    %s\n' "$1"; }
    wire_bad() { wire_failed=1; printf '  FAIL  %s\n' "$1"; shift; printf '%s\n' "$@" | head -n 20 | sed 's/^/          /'; }
    none() { if [[ -z $2 ]]; then wire_ok "$1"; else wire_bad "$1" "$2"; fi; }
    some() { if [[ -n $2 ]]; then wire_ok "$1"; else wire_bad "$1" "there was none"; fi; }

    chosen=$(mark 201) direct=$(mark 202) hidden=$(mark 203) open=$(mark 204)
    lease='(udp and src port 68 and dst port 67)'
    echo
    echo "On the wire, from the moment it was switched on ($(seen "" | wc -l) packets):"
    if [[ -z $chosen || -z $direct || -z $hidden || -z $open ]]; then
        wire_bad "the recording has all four parts" "they end at: [$chosen] [$direct] [$hidden] [$open]"
    else
        some "it asks the network for an address"                          "$(part 0 "$chosen" "$lease")"
        none "and sends nothing else before somebody has said how to connect" "$(part 0 "$chosen" "not arp and not $lease")"
        # The list of what it would like to be told names these fields too; one that
        # it fills in is followed by its length.
        none "the request for an address does not say what machine it is"  "$(tcpdump -nn -v -r "$sent" "$lease" 2> /dev/null | grep -iE '^[[:space:]]*(hostname|vendor-class|(client-)?fqdn)[^,]*\([0-9]+\), length|shadow' | sort -u)"
        some "told to connect through Tor, it tries to"                    "$(part "$chosen" "$direct" "tcp[tcpflags] & tcp-syn != 0")"
        none "and sends nothing that is not a connection of Tor's"         "$(part "$chosen" "$direct" "not arp and not $lease and not tcp")"
        none "nor to the addresses that programs asked for"                "$(part 0 "$hidden" "ip host 9.9.9.9 or ip host 129.6.15.28 or ip6 host 2620:fe::fe or (ip host 10.0.2.2 and not $lease) or ip host 10.0.2.3")"
        bridges=$(results | sed -n 's/^  bridge \([0-9.]*\):.*/\1/p' | sort -u | sed 's/^/ or host /' | tr -d '\n')
        some "told to hide that, it goes to the bridges"                   "$([[ -z $bridges ]] || part "$direct" "$hidden" "${bridges# or }")"
        none "and to nothing else"                                         "$(part "$direct" "$hidden" "not arp and not $lease${bridges:+ and not (${bridges# or })}")"
        # Were the recording deaf, all of the above would be worth nothing.
        some "told to do without, what programs send is there to be seen"  "$(part "$hidden" "$open" "ip host 9.9.9.9 or ip host 10.0.2.3 or icmp")"
    fi
fi
if [[ $verdict == All* ]] && (( ! wire_failed )); then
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
