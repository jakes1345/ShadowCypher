#!/usr/bin/env bash
# Installs ShadowOS from an ISO onto a blank disk, then starts that disk on
# its own and checks the installed system from the inside.
#
#   tests/install-test.sh <iso> [directory for the logs]
#
# boot-test.sh shows that the ISO starts. This shows that what the ISO puts on
# a disk starts too, and is what the installer says it is. Up to eight machines run,
# one after the other:
#
#   1. The ISO on a USB stick, a blank disk, and a disk too small to install
#      to. On the live system the installer's window is opened the way the
#      desktop opens it, and the installation is run the way the window runs
#      it. What is checked is in install-test-medium.sh.
#   2. The disk alone, with the same firmware. Boot loader, kernel and first
#      start run as they will for the person who installed it, and the system
#      is checked from the inside. What is checked is in
#      install-test-installed.sh.
#   3. to 5. The disk again, three times: switched off in privacy mode, in ghost
#      mode and in normal mode. Each has to be what it was switched off as,
#      before anything leaves it. What is checked is in install-test-modes.sh.
#   6. to 8. With UEFI, the disk in a machine with firmware that can do Secure Boot:
#      shadowos-secureboot enable, a start with Secure Boot on, and one more in a
#      machine without a TPM, without ShadowOS's boot entries, and with things
#      left on the boot partition by somebody. What is checked is in
#      install-test-secureboot.sh.
#
# Nobody sits at any of them. As in boot-test.sh, QEMU hands each one
# systemd credentials (SMBIOS type 11), which add the one service that runs
# the checks. An encrypted disk is unlocked the same way, with the passphrase
# as the credential cryptsetup.passphrase: that is how a virtual machine is
# unlocked without a keyboard. A real machine asks at boot. Two things are typed,
# through QEMU, as at a keyboard: the account's password at the login screen of the
# installed system, to see that the account gets in, and the disk's passphrase at
# the starts with Secure Boot, which take no credentials.
#
#   INSTALL_TEST_FIRMWARE=uefi|bios   default: UEFI where OVMF is installed
#   INSTALL_TEST_ENCRYPT=yes|no       default: yes
#   INSTALL_TEST_UPDATE=<directory>   the ISO is an older one, and the directory holds
#                                     the [shadowos] repository as it is to be published
#                                     now (packaging/arch/build-repo.sh). Before the
#                                     second machine, two more start from the disk, and
#                                     update it, go back, and update it again. All that
#                                     follows is checked on the updated system: it has to
#                                     be what a fresh installation is. See
#                                     install-test-update.sh. These two machines are let
#                                     out to Arch's servers.
#   INSTALL_TEST_RELEASES="<directory> <directory>"
#                                     for the same: two releases of ShadowOS as
#                                     packaging/release/assemble.sh wrote them. An older
#                                     one, and the one to be tested.
#   INSTALL_TEST_MEDIUM=<script>      what is checked on the installation medium, for an
#                                     older ISO the install-test-medium.sh it came with
#
# The blank disk is an NVMe drive in the UEFI machine and a SATA disk in the
# BIOS one, so each way of naming partitions gets a run.
#
# Needs qemu-system-x86_64, with UEFI also swtpm, and 12 GB free where temporary
# files go (TMPDIR). An update also needs gpg and mke2fs, and 18 GB more.
# With KVM a run takes some fifteen minutes. Without it the machines are
# emulated, and it takes three hours or more.
set -euo pipefail

[[ $# -ge 1 && $# -le 2 ]] || { echo "usage: ${0##*/} <iso> [directory for the logs]" >&2; exit 2; }
iso=$1
here=$(cd "$(dirname "$0")" && pwd)
on_medium=${INSTALL_TEST_MEDIUM:-$here/install-test-medium.sh}
on_disk="$here/install-test-installed.sh"
in_modes="$here/install-test-modes.sh"
in_secureboot="$here/install-test-secureboot.sh"
in_update="$here/install-test-update.sh"
packages=${INSTALL_TEST_UPDATE:-}

[[ -r $iso ]] || { echo "$iso: no such ISO" >&2; exit 2; }
[[ -r $on_medium ]] || { echo "$on_medium is missing" >&2; exit 2; }
[[ -r $on_disk ]] || { echo "$on_disk is missing" >&2; exit 2; }
[[ -r $in_modes ]] || { echo "$in_modes is missing" >&2; exit 2; }
[[ -r $in_secureboot ]] || { echo "$in_secureboot is missing" >&2; exit 2; }
command -v qemu-system-x86_64 > /dev/null || { echo "qemu-system-x86_64 is not installed" >&2; exit 2; }
need=12
if [[ -n $packages ]]; then
    need=30
    [[ -r $in_update ]] || { echo "$in_update is missing" >&2; exit 2; }
    [[ -r $packages/shadowos.db ]] || { echo "$packages holds no [shadowos] repository" >&2; exit 2; }
    read -r older_dir newer_dir <<< "${INSTALL_TEST_RELEASES:-}"
    for dir in "$older_dir" "$newer_dir"; do
        [[ -r $dir/shadowos-system.db && -r $dir/contents.tsv ]] || { echo "INSTALL_TEST_RELEASES names two releases that assemble.sh wrote, the older one first; [$dir] is none" >&2; exit 2; }
    done
    for tool in gpg mke2fs; do
        command -v "$tool" > /dev/null || { echo "$tool is not installed" >&2; exit 2; }
    done
fi

encrypt=${INSTALL_TEST_ENCRYPT:-yes}
[[ $encrypt == yes || $encrypt == no ]] || { echo "INSTALL_TEST_ENCRYPT is yes or no, not [$encrypt]" >&2; exit 2; }

work=$(mktemp -d)
logs=${2:-$work/logs}
mkdir -p "$logs"
qemu="" swtpm=""
cleanup() {
    [[ -z $qemu ]] || kill "$qemu" 2> /dev/null || true
    [[ -z $swtpm ]] || kill "$swtpm" 2> /dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT

free=$(df --output=avail -k "$work" | tail -n 1)
if (( free < need * 1024 * 1024 )); then
    echo "$work has $(( free / 1024 / 1024 )) GB free, and this needs $need. Point TMPDIR somewhere with more room." >&2
    exit 2
fi

# ── The machines ─────────────────────────────────────────────────────────────
if [[ -r /dev/kvm && -w /dev/kvm ]]; then
    speed=(-accel kvm -cpu host)
    patience=1
    echo "Machine: KVM"
else
    speed=(-accel tcg,thread=multi -cpu max)
    patience=20
    echo "Machine: emulated, because /dev/kvm cannot be opened here. This takes hours."
fi
cpus=$(nproc)
(( cpus > 4 )) && cpus=4

# UEFI firmware as Arch and as Debian and Ubuntu install it: the code, and a
# copy of the variables. All machines get the same copy, as one computer
# keeps its own: the boot entry the installer adds is there when the disk
# starts.
firmware=()
want=${INSTALL_TEST_FIRMWARE:-}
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
    booted=uefi
elif [[ $want == uefi ]]; then
    echo "INSTALL_TEST_FIRMWARE=uefi, but no OVMF firmware is installed" >&2
    exit 2
else
    booted=bios
fi
# The same firmware as it is built for Secure Boot. It keeps its variables where
# only its own code can write, which takes SMM. It starts without keys, in what
# firmware calls Setup Mode.
board=(-machine q35,smbios-entry-point-type=64)
secure_firmware=()
if [[ $booted == uefi ]]; then
    for pair in \
        "/usr/share/edk2/x64/OVMF_CODE.secboot.4m.fd /usr/share/edk2/x64/OVMF_VARS.4m.fd" \
        "/usr/share/OVMF/OVMF_CODE_4M.secboot.fd /usr/share/OVMF/OVMF_VARS_4M.fd"; do
        read -r code vars <<< "$pair"
        if [[ -r $code && -r $vars ]]; then
            cp "$vars" "$work/secure-vars.fd"
            secure_firmware=(-global driver=cfi.pflash01,property=secure,value=on
                             -drive "if=pflash,format=raw,readonly=on,file=$code"
                             -drive "if=pflash,format=raw,file=$work/secure-vars.fd")
            break
        fi
    done
    if (( ! ${#secure_firmware[@]} )) || ! command -v swtpm > /dev/null; then
        echo "With UEFI this also tests Secure Boot, which needs swtpm and OVMF built for it" >&2
        exit 2
    fi
fi
# The machine's own disk: an NVMe drive with UEFI, a SATA disk with a BIOS,
# which is what a computer with a BIOS has. The two name their partitions
# differently (nvme0n1p2, sda2). QEMU's BIOS could not start an NVMe drive
# here in any case: in a machine with this much memory it gives the drive's
# controller an address above 4 GB, where the BIOS itself cannot reach, and
# then finds no disk to start from.
# own_disk <its place in the boot order>: the device for QEMU.
if [[ $booted == uefi ]]; then
    connection=nvme
    own_disk() { echo "nvme,drive=disk,serial=shadowos-test,bootindex=$1"; }
else
    connection=sata
    own_disk() { echo "ide-hd,drive=disk,bus=ide.0,serial=shadowos-test,bootindex=$1"; }
fi
echo "Firmware: ${booted^^}. Disk: ${connection^^}. Disk encryption: $encrypt."

# The disk to install to, and one the installer has to turn down. Both are
# sparse files: they take the room of what is written to them.
truncate -s 24G "$work/disk.img"
truncate -s 2G "$work/small.img"

# ── What the machines are handed ─────────────────────────────────────────────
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

# What the person at the keyboard would choose. Everything is something other
# than the installer's default, and the two secrets have spaces and capitals
# in them, so that a choice the installer drops or mangles shows.
cat > "$work/settings" << EOF
patience=$patience
firmware=$booted
connection=$connection
encrypt=$encrypt
username=river
password='paper-Lantern 7'
passphrase='seven quiet Harbours 19'
hostname=nightjar
timezone=America/Halifax
locale=de_DE.UTF-8
keyboard=de:nodeadkeys
kernel_param=shadowos.install_test=1
EOF
printf '%s' 'seven quiet Harbours 19' > "$work/passphrase"

# Type=exec: the service counts as started once the script runs, so the boot
# it is there to judge is not held up waiting for it. The script writes into
# a pipe, not to the serial port itself: a program that finds itself on a
# terminal may open a pager and wait for a key nobody will press. The
# installed system starts from an initramfs that runs systemd too, and the
# service is not for that one.
cat > "$work/unit" << 'EOF'
[Unit]
Description=ShadowOS install test
ConditionPathExists=!/etc/initrd-release

[Service]
Type=exec
ImportCredential=shadowos.install-test*
ExecStart=/usr/bin/bash -c 'bash <(gunzip < %d/shadowos.install-test) 2>&1 | cat'
StandardInput=null
StandardOutput=file:/dev/ttyS1
StandardError=inherit
EOF
cat > "$work/wants" << 'EOF'
[Unit]
Wants=shadowos-install-test.service
EOF

# hand <script>: the credentials for a machine that is to run that script.
hand() {
    credentials=()
    credential systemd.extra-unit.shadowos-install-test.service "$work/unit"
    credential systemd.unit-dropin.multi-user.target "$work/wants"
    script_credential shadowos.install-test "$1"
    credential shadowos.install-test.settings "$work/settings"
    credential shadowos.install-test.browser "$here/ask-browser.sh"
}

# ── Running one ──────────────────────────────────────────────────────────────
# say <command>: to QEMU's monitor, which listens on a pair of pipes. machine()
# keeps its own hold on the one for commands: opened for each command, it would wait
# for ever for a reader as soon as the machine has switched itself off.
mkfifo "$work/monitor.in" "$work/monitor.out"
say() { printf '%s\n' "$1" >&9; }

# plain: a serial port's text without the colours and cursor movements meant for a
# terminal.
plain() { tr -d '\r' | sed -e 's/\x1b\[[0-9;?=]*[A-Za-z]//g' -e 's/\x1b[()][A-Za-z0-9]//g'; }

# press <key...>: one after the other, as QEMU calls them.
press() {
    local key
    for key in "$@"; do
        say "sendkey $key"
        sleep 0.3
    done
}
# The keys that spell the account's password on the keyboard layout chosen
# above, a German one: its hyphen is where a US keyboard has the slash. The
# script on the installed system asks for them at the login screen.
password_keys=(p a p e r slash shift-l a n t e r n spc 7 ret)
type_password() { press "${password_keys[@]}"; }
# The disk's passphrase, at the start. It is typed from the moment Linux says on the
# first serial port that it has the keyboard, and never before: after the firmware has
# stopped the USB controller, QEMU's still writes one more key into the memory the
# firmware had for it. By then that memory can be the kernel's, which finds a page that
# should be empty and is not, and stops. Nothing says when the question is on the
# screen, so it is typed again and again until the disk is open, each time after
# Ctrl-U, which empties the line. What is typed before the question is lost.
passphrase_keys=(ctrl-u s e v e n spc q u i e t spc shift-h a r b o u r s spc 1 9 ret)
asks=""

has_keyboard() { [[ $(plain < "$1" | grep -acE '^\[ *[0-9.]+\] input: .*USB Keyboard') != 0 ]]; }

# What the machines' network leads to: nothing (restrict=on). The installer says it
# needs none, and gets none. Only an update is let out.
network=restrict=on
# machine <name> <first line of its results> <minutes with KVM> <minutes emulated> <drives...>
# Runs until the machine switches itself off, shows what the script inside
# writes as it arrives, and succeeds if that ends in "All N checks passed."
machine() {
    local name=$1 first=$2 limit=$(( $3 * 60 ))
    (( patience == 1 )) || limit=$(( $4 * 60 ))
    shift 4
    local console="$logs/$name-console.log" result="$logs/$name-result.log"
    : > "$console"
    : > "$result"
    exec 9<> "$work/monitor.in"

    qemu-system-x86_64 \
        "${board[@]}" \
        "${speed[@]}" -smp "$cpus" -m 4096 \
        "${firmware[@]}" \
        "$@" \
        -vga none -device virtio-vga -display none \
        -nic user,model=virtio-net-pci,"$network" \
        -device virtio-rng-pci \
        "${credentials[@]}" \
        -serial "file:$console" \
        -serial "file:$result" \
        -monitor "pipe:$work/monitor" -parallel none -no-reboot &
    qemu=$!

    # The firmware and the boot menu write to every serial port there is. What
    # counts on the second one starts with the first line of the script inside.
    # A colour that one of them ends with stands at the start of that line.
    results() { plain < "$result" | sed -n "/^$first\$/,\$p"; }

    echo
    echo "── $first: up to $(( limit / 60 )) minutes ──"
    local started=$SECONDS shown=0 have asked typed=$SECONDS
    while kill -0 "$qemu" 2> /dev/null; do
        if (( SECONDS - started > limit )); then
            echo
            echo "The machine was still running after $(( limit / 60 )) minutes, and was stopped."
            # What was on its screen says more than the logs do when it is
            # stuck before the script inside could write anything.
            say "screendump $logs/$name-screen.ppm"
            sleep 3
            [[ -s $logs/$name-screen.ppm ]] && echo "What was on its screen is in $logs/$name-screen.ppm."
            kill "$qemu" 2> /dev/null || true
            break
        fi
        have=$(results | wc -l)
        if [[ -n $asks && $have == 0 ]] && (( SECONDS - typed > 10 * patience )) \
            && has_keyboard "$console"; then
            press "${passphrase_keys[@]}"
            typed=$SECONDS
        fi
        if (( have > shown )); then
            # "::login" is the script inside asking for the password to be typed.
            results | sed -n "$(( shown + 1 )),${have}p" | grep -avx '::login' || true
            asked=$(results | sed -n "$(( shown + 1 )),${have}p" | grep -acx '::login' || true)
            shown=$have
            for (( ; asked > 0; asked-- )); do type_password; done
        fi
        sleep 2
    done
    wait "$qemu" 2> /dev/null || true
    qemu=""
    # Closed on both ends, the pipe is empty again for the next machine.
    exec 9>&-
    results | sed -n "$(( shown + 1 )),\$p" | grep -avx '::login' || true
    echo
    echo "It ran for $(( (SECONDS - started) / 60 )) min $(( (SECONDS - started) % 60 )) s."

    local verdict
    verdict=$(results | grep -aE '^(All [0-9]+ checks passed\.|[0-9]+ of [0-9]+ checks failed\.)$' | tail -n 1 || true)
    [[ $verdict == All* ]] && return 0
    if [[ -z $verdict ]]; then
        echo "The checks inside the machine did not finish, so there is no verdict."
        echo "The last of what the machine wrote to its console:"
        plain < "$console" | grep -av '^[[:space:]]*$' | tail -n 120 | cut -c1-200 | sed 's/^/    /'
    fi
    return 1
}

failed() {
    [[ $logs == "$work"/* ]] || echo "Consoles and results are in $logs."
    exit 1
}

# ── 1. The installation ──────────────────────────────────────────────────────
# The ISO is a USB stick here, which is what most people start it from, and
# the one disk in the machine the installer must never offer. snapshot=on:
# what the machine writes to the stick goes to a temporary file, and the ISO
# stays as it is.
hand "$on_medium"
machine medium "ShadowOS install test, on the installation medium" 30 240 \
    -device qemu-xhci \
    -drive "if=none,id=stick,format=raw,snapshot=on,file=$iso" \
    -device usb-storage,drive=stick,removable=on,bootindex=0 \
    -drive "if=none,id=disk,format=raw,discard=unmap,file=$work/disk.img" \
    -device "$(own_disk 1)" \
    -drive "if=virtio,format=raw,file=$work/small.img" \
    || failed

# From here on the machine has a USB keyboard, as most computers do. QEMU types
# the password on that one, so it has to work for anybody to log in.
usb=(-device qemu-xhci -device usb-kbd)

# ── The update, for an older ISO ─────────────────────────────────────────────
# ShadowOS's packages and the two releases go in on a disk, signed with a key that
# exists for this run only: pacman takes no package of ours without a signature it trusts,
# and no list of a release. That stays as it is.
if [[ -n $packages ]]; then
    mkdir -m 700 "$work/key"
    name_of() { awk -F'\t' '$2 == "shadowos-release" { sub(/-[^-]*$/, "", $3); print $3 }' "$1/contents.tsv"; }
    older=$(name_of "$older_dir") newer=$(name_of "$newer_dir")
    [[ -n $older && $older != "$newer" ]] || { echo "The two releases are [$older] and [$newer]" >&2; exit 2; }
    disk=$work/packages
    mkdir -p "$disk/shadowos" "$disk/os/$older/x86_64" "$disk/os/$newer/x86_64"
    # As links, where that can be: the two releases are 4 GB, and most of it is in both.
    take() { cp -lL "$@" 2> /dev/null || cp -L "$@"; }
    take "$packages"/shadowos.db "$packages"/*.pkg.tar.zst "$disk/shadowos/"
    take "$older_dir"/* "$disk/os/$older/x86_64/"
    take "$newer_dir"/* "$disk/os/$newer/x86_64/"
    for file in "$disk/os/$newer/x86_64"/*.pkg.tar.zst{,.sig}; do
        if cmp -s "$file" "$disk/os/$older/x86_64/${file##*/}"; then ln -f "$disk/os/$older/x86_64/${file##*/}" "$file"; fi
    done
    key=(gpg --homedir "$work/key" --batch --quiet --yes --pinentry-mode loopback --passphrase "")
    "${key[@]}" --quick-generate-key "ShadowOS install test, this run only" ed25519 sign 2d
    "${key[@]}" --armor --export > "$disk/test-key.asc"
    for file in "$disk"/shadowos/*.pkg.tar.zst "$disk"/os/*/x86_64/*.pkg.tar.zst "$disk"/shadowos/shadowos.db "$disk"/os/*/x86_64/*.db; do
        [[ -e $file.sig && $file != *.db ]] || "${key[@]}" --detach-sign "$file"
    done
    chmod -R a+rX "$disk"
    mke2fs -q -t ext4 -m 0 -d "$disk" "$work/packages.img" "$(( $(du -sm "$disk" | cut -f1) * 21 / 20 + 128 ))M"
    printf 'older=%s\nnewer=%s\n' "$older" "$newer" >> "$work/settings"
    network=restrict=off
    for turn in "" back; do
        echo "turn=$turn" >> "$work/settings"
        hand "$in_update"
        [[ $encrypt == no ]] || credential cryptsetup.passphrase "$work/passphrase"
        machine "update${turn:+-$turn}" "ShadowOS install test, updating${turn:+ again}" 75 600 \
            "${usb[@]}" \
            -drive "if=none,id=disk,format=raw,discard=unmap,file=$work/disk.img" \
            -device "$(own_disk 0)" \
            -drive "if=none,id=packages,format=raw,readonly=on,file=$work/packages.img" \
            -device virtio-blk-pci,drive=packages,serial=shadowos-repo \
            || failed
    done
    network=restrict=on
    updated=", updated"
fi

# ── 2. The installed system ──────────────────────────────────────────────────
hand "$on_disk"
[[ $encrypt == no ]] || credential cryptsetup.passphrase "$work/passphrase"
machine installed "ShadowOS install test, on the installed system" 15 90 \
    "${usb[@]}" \
    -drive "if=none,id=disk,format=raw,discard=unmap,file=$work/disk.img" \
    -device "$(own_disk 0)" \
    || failed

# ── 3. to 5. Started again in the mode it was switched off in ────────────────
# All three run, whatever the first one finds: each leaves the machine in the
# mode the next one starts in, also when some of its checks fail.
amiss=()
for mode in privacy ghost normal; do
    echo "mode=$mode" >> "$work/settings"
    hand "$in_modes"
    [[ $encrypt == no ]] || credential cryptsetup.passphrase "$work/passphrase"
    machine "$mode" "ShadowOS install test, started again in $mode mode" 15 90 \
        "${usb[@]}" \
        -drive "if=none,id=disk,format=raw,discard=unmap,file=$work/disk.img" \
        -device "$(own_disk 0)" \
        || amiss+=("$mode")
done
if (( ${#amiss[@]} )); then
    echo
    echo "Not all is well after a restart in: ${amiss[*]}."
    failed
fi

echo
# ── 6. to 8. With Secure Boot ────────────────────────────────────────────────
if [[ $booted == uefi ]]; then
    board=(-machine q35,smm=on,smbios-entry-point-type=64)
    firmware=("${secure_firmware[@]}")
    mkdir "$work/tpm"
    for step in setup on fallback; do
        # From the second start on nobody but the person at the keyboard can open the
        # disk. The credentials are offered all the same, and must not be taken.
        [[ $step == setup || $encrypt == no ]] || asks=passphrase
        tpm=()
        if [[ $step != fallback ]]; then
            # The TPM keeps its state from one start to the next. It goes when the
            # machine does.
            swtpm socket --tpm2 --terminate --flags startup-clear \
                --tpmstate "dir=$work/tpm" --ctrl "type=unixio,path=$work/tpm.sock" &
            swtpm=$!
            for _ in {1..50}; do [[ -S $work/tpm.sock ]] && break; sleep 0.1; done
            tpm=(-chardev "socket,id=tpm,path=$work/tpm.sock"
                 -tpmdev emulator,id=tpm0,chardev=tpm -device tpm-crb,tpmdev=tpm0)
        fi
        echo "step=$step" >> "$work/settings"
        hand "$in_secureboot"
        [[ $encrypt == no ]] || credential cryptsetup.passphrase "$work/passphrase"
        machine "secureboot-$step" "ShadowOS install test, Secure Boot: $step" 15 90 \
            "${usb[@]}" \
            "${tpm[@]}" \
            -drive "if=none,id=disk,format=raw,discard=unmap,file=$work/disk.img" \
            -device "$(own_disk 0)" \
            || failed
    done
    secured=", and with Secure Boot on"
fi

echo
echo "ShadowOS installed${updated:-}, started from its disk, came back in each mode${secured:-}: $booted firmware, $connection disk, encryption $encrypt."
