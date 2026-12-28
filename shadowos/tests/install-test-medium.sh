#!/usr/bin/env bash
# The half of install-test.sh that runs on the installation medium: as root on
# the live system, from the service install-test.sh hands the machine. What
# it prints goes to the second serial port, where install-test.sh reads it.
# When it is done it switches the machine off, and install-test.sh starts the
# disk it leaves behind.
#
# It holds the installer to what it says:
#
#   - the only disk it offers is one it may erase, and it turns down the rest;
#   - its window opens from the desktop, for the live user, without a password;
#   - it installs with nobody at the keyboard and no network, and leaves the
#     disk closed, with nothing of the live session's secrets on it.
#
# The machine has three disks: the USB stick the live system runs from, a
# blank disk (NVMe or SATA: install-test.sh says which), and a virtio disk too
# small to install to.
set -uo pipefail
# Nothing here may wait for a key: no pagers, and no colours for a log.
export PAGER=cat SYSTEMD_PAGER=cat SYSTEMD_COLORS=0 NO_COLOR=1 TERM=dumb LC_ALL=C

echo "ShadowOS install test, on the installation medium"
echo "$(. /etc/os-release && echo "$PRETTY_NAME"), kernel $(uname -r), $(systemctl --version | head -n 1 | cut -d' ' -f1,2)"

failed=0 total=0
ok()   { total=$((total + 1)); printf '  ok    %s\n' "$1"; }
bad()  { total=$((total + 1)); failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"; shift; (( $# )) && printf '          %s\n' "$@"; }
# expect <what> <got> <want>
expect() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "got [$2], and should have got [$3]"; fi; }
# went <what>: the last run succeeded; if not, what it said.
run()  { said=$("$@" 2>&1); rc=$?; }
went() { if (( rc == 0 )); then ok "$1"; else bad "$1" "it ended with $rc and said:" "$said"; fi; }
finish() {
    echo
    if (( failed )); then
        echo "$failed of $total checks failed."
    else
        echo "All $total checks passed."
    fi
    systemctl poweroff
    exit 0
}

# What the person at the keyboard would choose, from install-test.sh.
settings="${CREDENTIALS_DIRECTORY:-/nonexistent}/shadowos.install-test.settings"
if [[ ! -r $settings ]]; then
    bad "the test's settings reached this machine" "$settings is not there"
    finish
fi
# shellcheck disable=SC1090
. "$settings"

# within <seconds> <command>: true as soon as the command is, for that long.
# An emulated machine is slow, and install-test.sh says how slow.
within() {
    local limit=$(( $1 * patience )) start=$SECONDS
    shift
    until "$@" > /dev/null 2>&1; do
        (( SECONDS - start >= limit )) && return 1
        sleep 1
    done
}

installer=/usr/local/bin/shadowos-install-to-disk
work=/run/shadowos-install-test
mkdir -p "$work"
chmod 700 "$work"

# ── The live system ──────────────────────────────────────────────────────────
echo
echo "The live system:"
settled() { [[ $(systemctl is-system-running 2> /dev/null) != @(starting|initializing) ]]; }
if within 300 settled; then
    ok "it finishes starting ($(cut -d. -f1 /proc/uptime) seconds after the kernel)"
else
    bad "it finishes starting" "still starting after $(cut -d. -f1 /proc/uptime) seconds, waiting for:" \
        "$(systemctl list-jobs --no-legend --no-pager 2>&1 | head -n 12)"
fi
# disk_of <device>: the whole disk a partition or a volume is on.
disk_of() { lsblk -nrspo NAME,TYPE "$1" 2> /dev/null | awk '$2 == "disk" { print $1; exit }'; }
# only <connection>: the one disk in this machine attached that way.
only() { lsblk -dnrpo NAME,TYPE,TRAN | awk -v t="$1" '$2 == "disk" && $3 == t { print $1 }'; }
stick=$(disk_of "$(findmnt -no SOURCE /run/archiso/bootmnt 2> /dev/null)")
target=$(only "$connection") small=$(only virtio)
expect "it runs from the USB stick"                        "$(lsblk -dnro TRAN "${stick:-/dev/null}" 2> /dev/null)" usb
if [[ -b $target && -b $small && $target != *$'\n'* && $small != *$'\n'* ]]; then
    ok "the machine's own disk is $target, and the small one is $small"
else
    bad "the machine has one ${connection^^} disk and one small virtio disk" "$(lsblk -dnpo NAME,TYPE,TRAN,SIZE 2>&1)"
    finish
fi

# ── The disks ────────────────────────────────────────────────────────────────
echo
echo "The disks the installer offers:"
run "$installer" --list-disks
went "it lists them"
listing=$said
# reason <disk>: why the list says the disk cannot be used; nothing if it can.
reason() { awk -F'\t' -v d="$1" '$1 == d { print $6 }' <<< "$listing"; }
expect "the only one it offers is the blank drive"         "$(awk -F'\t' '$6 == "" { print $1 }' <<< "$listing" | paste -sd' ')" "$target"
expect "the stick it runs from is one it will not touch"   "$(reason "$stick")" "ShadowOS is running from this disk"
expect "the small disk is too small, and it says so"       "$(reason "$small")" "too small (16 GB or more is needed)"

# refuses <what> <what it has to say> <arguments>: the installer ends with an
# error that says why. Each try gets the passwords a real run would get, so
# that it is the thing named that stops it and not a missing password.
refuses() {
    local what=$1 why=$2
    shift 2
    said=$(printf 'user-password=%s\ndisk-passphrase=%s\n' "$password" "$passphrase" | "$installer" "$@" --secrets-stdin 2>&1)
    rc=$?
    if (( rc != 0 )) && grep -qE -- "^::error .*$why" <<< "$said"; then
        ok "it refuses $what"
    else
        bad "it refuses $what" "it ended with $rc, and should have said [$why]:" "$(tail -n 4 <<< "$said")"
    fi
}
refuses "the stick it runs from"                           'running from this disk'  --disk "$stick"  --username "$username" --yes
refuses "the disk that is too small"                       'too small'               --disk "$small"  --username "$username" --yes
refuses "a partition in place of a disk"                   'not a whole disk'        --disk "$(lsblk -nrpo NAME,TYPE "$stick" | awk '$2 == "part" { print $1; exit }')" --username "$username" --yes
refuses "to erase a disk it was not told twice to erase"   'without --yes'           --disk "$target" --username "$username"
refuses "an account named like one the system has"         'system account'          --disk "$target" --username root --yes
refuses "a keyboard layout that does not exist"            'keyboard'                --disk "$target" --username "$username" --keyboard zz --yes
refuses "a time zone that does not exist"                  'time zone'               --disk "$target" --username "$username" --timezone Mars/Olympus --yes
said=$(printf 'user-password=short\n' | "$installer" --disk "$target" --username "$username" --yes --secrets-stdin 2>&1); rc=$?
expect "it refuses a password of five characters"          "$rc $(grep -c '^::error ' <<< "$said")" "1 1"
said=$(printf 'user-password=%s\n' "$password" | "$installer" --disk "$target" --username "$username" --encrypt --yes --secrets-stdin 2>&1); rc=$?
expect "it refuses to encrypt without a passphrase"        "$rc $(grep -c '^::error ' <<< "$said")" "1 1"
# blkid -p ends with 2 when it finds nothing at all on a device.
blkid -p "$target" > /dev/null 2>&1
expect "after all that, the blank drive is still blank"    "$?" 2

# ── The window ───────────────────────────────────────────────────────────────
# Started the way the desktop starts it: by Hyprland, in the live user's
# session. That is what makes the live user "at this machine" to polkit, and
# what the rule that lets them in without a password asks for.
echo
echo "The installer's window:"
live_uid=$(id -u shadow 2> /dev/null)
compositor() { pgrep -u shadow -x Hyprland && [[ -n $(ls "/run/user/$live_uid/hypr" 2> /dev/null) ]]; }
if within 180 compositor; then
    desktop() {
        runuser -u shadow -- env XDG_RUNTIME_DIR="/run/user/$live_uid" \
            HYPRLAND_INSTANCE_SIGNATURE="$(ls "/run/user/$live_uid/hypr" | head -n 1)" hyprctl "$@"
    }
    entry=/usr/share/applications/install-shadowos.desktop
    command=$(sed -n 's/^Exec=//p' "$entry" 2> /dev/null | head -n 1)
    expect "the desktop's entry for it starts shadowos-install" "$command" shadowos-install
    # of_window <field>: that field of the installer's window, as Hyprland has it.
    of_window() { desktop -j clients 2> /dev/null | jq -r --arg f "$1" '.[] | select(.class == "shadowos-installer") | .[$f]' 2> /dev/null | head -n 1; }
    window() { [[ -n $(of_window title) ]]; }
    # By its command line: the kernel keeps only 15 characters of a program's
    # name, and this one's is longer.
    window_pids() { pgrep -d , -f '^/usr/local/bin/shadowos-installer( |$)'; }
    # Hyprland takes requests once it has a screen to show them on; one sent
    # earlier is lost, and nothing here would tell.
    listening() { [[ $(desktop -j monitors 2> /dev/null | jq 'length' 2> /dev/null) -gt 0 ]]; }
    within 60 listening
    answer=$(desktop dispatch "hl.dsp.exec_cmd(\"$command\")" 2>&1)
    if within 60 window; then
        ok "it opens from the desktop, and no password is asked for"
        expect "its title says what it is"                 "$(of_window title)" "Install ShadowOS"
        expect "it floats over the desktop, not tiled into it" "$(of_window floating)" true
        expect "it runs as root, to be able to write a disk" "$(ps -o user= -p "$(window_pids)" 2> /dev/null | sort -u | xargs)" root
    else
        bad "it opens from the desktop, and no password is asked for" \
            "Hyprland answered the request with [$answer]" \
            "windows: [$(desktop -j clients 2>&1 | jq -r '.[].class' 2>&1 | paste -sd' ')]" \
            "what polkit and pkexec said last:" \
            "$(journalctl -b -t pkexec -t polkitd --no-pager -o cat -n 4 2>&1 | cut -c1-220)"
    fi
    pkill -f '^/usr/local/bin/shadowos-installer( |$)'
    gone() { [[ -z $(window_pids) ]]; }
    if within 20 gone; then ok "and closes again"; else bad "and closes again" "$(ps -o pid=,args= -p "$(window_pids)" 2>&1)"; fi
else
    bad "the desktop is running" "what the display manager said last:" \
        "$(journalctl -b -u sddm --no-pager -o cat -n 6 2>&1 | cut -c1-200)"
fi

# ── The installation ─────────────────────────────────────────────────────────
# As the window runs it: every choice as an option, the two secrets on
# standard input, and nobody to ask.
echo
echo "The installation:"
options=(--disk "$target" --username "$username" --hostname "$hostname" --timezone "$timezone"
         --locale "$locale" --keyboard "$keyboard" --kernel-param "$kernel_param" --yes --secrets-stdin)
[[ $encrypt == yes ]] && options+=(--encrypt)
echo "        shadowos-install-to-disk ${options[*]}"
began=$SECONDS
(
    printf 'user-password=%s\ndisk-passphrase=%s\n' "$password" "$passphrase" | "$installer" "${options[@]}" > "$work/said" 2>&1
    echo $? > "$work/rc"
) &
# Its steps as it reaches them, and whether it holds the machine awake
# meanwhile: a live session that locks itself asks for a password nobody chose.
shown=0 held=no
while [[ ! -e $work/rc ]]; do
    mapfile -t steps < <(grep '^::step ' "$work/said" 2> /dev/null)
    while (( shown < ${#steps[@]} )); do
        printf '        %s\n' "${steps[shown]#::step }"
        shown=$((shown + 1))
    done
    [[ $held == yes ]] || { [[ $(systemd-inhibit --list --no-pager --no-legend 2> /dev/null | grep 'ShadowOS installer') == *sleep* ]] && held=yes; }
    sleep 2
done
wait
rc=$(cat "$work/rc")
took="$(( (SECONDS - began) / 60 )) min $(( (SECONDS - began) % 60 )) s"
if (( rc == 0 )); then
    ok "it finishes, with no network and nobody at the keyboard ($took)"
else
    bad "it finishes, with no network and nobody at the keyboard" "it ended with $rc after $took, and said last:" \
        "$(grep -v '^::percent ' "$work/said" | tail -n 25 | cut -c1-200)"
fi
expect "the last thing it says is that the disk is ready"  "$(tail -n 1 "$work/said")" "::done"
expect "it went through its nine steps"                    "$(grep -c '^::step ' "$work/said")" 9
expect "it kept the machine from sleeping and the screen from locking meanwhile" "$held" yes
expect "its hold on the machine ended with it"             "$(systemd-inhibit --list --no-pager --no-legend 2> /dev/null | grep -c 'ShadowOS installer')" 0
leaked=$(grep -lF -e "$password" -e "$passphrase" "$work/said" /var/log/shadowos-install.log 2> /dev/null | paste -sd' ')
expect "neither password is in what it printed or in its log" "$leaked" ""
expect "it left the disk unmounted"                        "$(lsblk -nro MOUNTPOINTS "$target" | xargs)" ""
expect "and closed"                                        "$(lsblk -nro TYPE "$target" | grep -c crypt)" 0

# ── The disk ─────────────────────────────────────────────────────────────────
echo
echo "The disk it leaves:"
part() { lsblk -nrpo NAME,PARTN "$target" | awk -v n="$1" '$2 == n { print $1 }'; }
# By the types' IDs: the names lsblk has for them differ between its versions.
# systemd says which one an EFI system partition has. Written out here, it once
# had the same wrong digit as in the installer, and neither was noticed.
bios_boot=2168614864496e6f744e656564454649
efi_system=$(systemd-id128 show --value esp)
if [[ $encrypt == yes ]]; then
    system_type=ca7d7ccb63ed4c53861c1742536059cc system_holds=crypto_LUKS    # LUKS
else
    system_type=$(systemd-id128 show --value root-x86-64) system_holds=ext4
fi
expect "three partitions: for a BIOS, for UEFI, and the system" \
    "$(lsblk -nro PARTTYPE "$target" | grep -v '^$' | tr -d - | tr A-F a-f | paste -sd';')" "$bios_boot;$efi_system;$system_type"
expect "the one firmware reads is FAT"                     "$(blkid -o value -s TYPE "$(part 2)" 2> /dev/null)" vfat
expect "the system's holds $system_holds"                  "$(blkid -o value -s TYPE "$(part 3)" 2> /dev/null)" "$system_holds"

# The system partition, opened read-only from here, to look for what must not
# have travelled: the live session's password is on the medium for anyone to
# read.
mkdir -p "$work/disk"
opened=no
if [[ $encrypt == yes ]]; then
    printf '%s' "not the passphrase" | cryptsetup open --test-passphrase --key-file=- "$(part 3)" > /dev/null 2>&1
    expect "without the passphrase it does not open"       "$?" 2
    printf '%s' "$passphrase" | cryptsetup open --readonly --key-file=- "$(part 3)" install-test > /dev/null 2>&1
    expect "with it, it does"                              "$?" 0
    mount -o ro /dev/mapper/install-test "$work/disk" 2> /dev/null && opened=yes
else
    mount -o ro "$(part 3)" "$work/disk" 2> /dev/null && opened=yes
fi
if [[ $opened == yes ]]; then
    live_password=$(cat /etc/shadowos/live-password 2> /dev/null)
    if [[ -n $live_password ]]; then
        found=$(grep -rlF -- "$live_password" "$work/disk/etc" "$work/disk/home" "$work/disk/root" "$work/disk/var" 2> /dev/null | head -n 5 | sed "s|^$work/disk||" | paste -sd' ')
        expect "the live session's password is nowhere in its /etc, /home, /root or /var" "$found" ""
    else
        bad "the live session's password is nowhere in its /etc, /home, /root or /var" "this medium has no /etc/shadowos/live-password to look for"
    fi
    expect "the live account is not in its password file"  "$(grep -c '^shadow:' "$work/disk/etc/passwd" "$work/disk/etc/shadow" | paste -sd' ' | sed "s|$work/disk||g")" "/etc/passwd:0 /etc/shadow:0"
    expect "the chosen account is"                         "$(grep -c "^$username:" "$work/disk/etc/passwd")" 1
    umount "$work/disk"
else
    bad "the system partition can be opened from here" "$(lsblk -po NAME,TYPE,FSTYPE "$target" 2>&1)"
fi
[[ ! -e /dev/mapper/install-test ]] || cryptsetup close install-test

finish
