#!/usr/bin/env bash
# The part of install-test.sh that puts Secure Boot on the installed system: as
# root, on the disk the installation left, in a machine with a TPM and with
# firmware that can do Secure Boot and has no keys yet (Setup Mode). What it
# prints goes to the second serial port, where install-test.sh reads it. When
# it is done it switches the machine off.
#
# A mistake here is a computer that no longer starts, and it only shows at the
# next start. So it runs three times. install-test.sh says in $step which it is:
#
#   setup      shadowos-secureboot enable, as the README tells a person to
#   on         started with Secure Boot on, through ShadowOS's boot entry
#   fallback   started again with that entry gone, as after moving the disk to
#              another computer: the firmware takes the copy at EFI/BOOT. Before
#              that it is asked to start a GRUB somebody changed, and must not
set -uo pipefail
# Nothing here may wait for a key: no pagers, and no colours for a log.
export PAGER=cat SYSTEMD_PAGER=cat SYSTEMD_COLORS=0 NO_COLOR=1 TERM=dumb LC_ALL=C

failed=0 total=0
ok()   { total=$((total + 1)); printf '  ok    %s\n' "$1"; }
bad()  { total=$((total + 1)); failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"; shift; (( $# )) && printf '          %s\n' "$@"; }
# expect <what> <got> <want>
expect() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "got [$2], and should have got [$3]"; fi; }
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

settings="${CREDENTIALS_DIRECTORY:-/nonexistent}/shadowos.install-test.settings"
step=""
# shellcheck disable=SC1090
[[ -r $settings ]] && . "$settings"
echo "ShadowOS install test, Secure Boot: ${step:-nothing}"
if [[ -z $step ]]; then
    bad "the test's settings reached this machine" "$settings is not there, or names no step"
    finish
fi

within() {
    local limit=$(( $1 * patience )) start=$SECONDS
    shift
    until "$@" > /dev/null 2>&1; do
        (( SECONDS - start >= limit )) && return 1
        sleep 1
    done
}
plain() { sed 's/\x1b\[[0-9;]*m//g'; }

# What the firmware says: "<Setup Mode> <Secure Boot>", 1 for on. The value is
# the last byte, after four with the variable's attributes.
state() {
    local name
    for name in SetupMode SecureBoot; do
        tail -c 1 "/sys/firmware/efi/efivars/$name-8be4df61-93ca-11d2-aa0d-00e098032b8c" | od -An -tu1
    done | tr -d ' ' | paste -sd' '
}
# The name of the boot entry this start came through.
came_by() {
    local all; all=$(efibootmgr 2> /dev/null)
    sed -n "s/^Boot$(sed -n 's/^BootCurrent: //p' <<< "$all")\*\? \([^\t]*\).*/\1/p" <<< "$all"
}
entry() { efibootmgr 2> /dev/null | sed -n "s/^Boot\([0-9A-F]\{4\}\)\*\? $1\(\t.*\)\?\$/\1/p"; }

settled() { [[ $(systemctl is-system-running 2> /dev/null) != initializing && -z $(systemctl list-jobs --no-legend --no-pager 2> /dev/null) ]]; }
if within 300 settled; then
    ok "it finishes starting ($(cut -d. -f1 /proc/uptime) seconds after the kernel)"
else
    bad "it finishes starting" "still waiting for:" "$(systemctl list-jobs --no-legend --no-pager 2> /dev/null | head -n 12)"
fi

case $step in
    setup)
        expect "the firmware has no keys yet, and Secure Boot is off" "$(state)" "1 0"
        expect "this machine has a TPM"                    "$([[ -e /sys/class/tpm/tpm0 ]] && echo yes || echo no)" yes

        # Without a TPM the machine would not start afterwards.
        # shellcheck disable=SC2016 # for the shell it starts
        said=$(unshare --mount bash -c 'mount -t tmpfs none /sys/class/tpm && shadowos-secureboot enable' 2>&1)
        rc=$?
        expect "with no TPM to be seen it says so and changes nothing" \
            "$rc $(plain <<< "$said" | grep -c 'shows no TPM') $([[ -e /var/lib/sbctl/keys ]] && echo keys || echo "no keys") $(state)" "1 1 no keys 1 0"

        said=$(shadowos-secureboot enable 2>&1)
        rc=$?
        if (( rc == 0 )); then
            ok "shadowos-secureboot enable does its work"
        else
            bad "shadowos-secureboot enable does its work" "it ended with $rc:" "$(plain <<< "$said" | tail -n 12)"
        fi
        expect "the firmware has keys now"                 "$(state | cut -d' ' -f1)" 0
        left=()
        for file in /boot/EFI/ShadowOS/grubx64.efi /boot/EFI/BOOT/BOOTX64.EFI /boot/vmlinuz-linux-hardened /boot/vmlinuz-linux; do
            said=$(sbctl verify "$file" 2>&1 | plain)
            [[ $said == "✓ $file is signed" ]] || left+=("$file: $said")
        done
        if (( ${#left[@]} == 0 )); then
            ok "every boot file is signed: both copies of GRUB and both kernels"
        else
            bad "every boot file is signed: both copies of GRUB and both kernels" "${left[@]}"
        fi
        ;;
    on)
        expect "Secure Boot is on"                         "$(state)" "0 1"
        expect "it started through ShadowOS's own boot entry" "$(came_by)" ShadowOS
        expect "on the hardened kernel"                    "$(uname -r | grep -c hardened)" 1
        expect "nothing it started has failed" \
            "$(systemctl list-units --failed --plain --no-legend --no-pager 2> /dev/null | awk '{ print $1 }' | paste -sd' ')" ""
        expect "shadowos-secureboot status says that it is on" \
            "$(shadowos-secureboot status 2>&1 | plain | grep -c '^Secure Boot:.*Enabled')" 1

        # For the next start: ShadowOS's entry goes, and the firmware is asked to
        # try a copy of GRUB first in which one byte is another.
        disk=$(lsblk -npo PKNAME "$(findmnt -no SOURCE /boot)" | head -n 1)
        part=$(cat "/sys/class/block/$(basename "$(findmnt -no SOURCE /boot)")/partition")
        mkdir -p /boot/EFI/changed
        cp /boot/EFI/ShadowOS/grubx64.efi /boot/EFI/changed/grubx64.efi
        middle=$(( $(stat -c %s /boot/EFI/changed/grubx64.efi) / 2 ))
        byte=$(od -An -tu1 -j "$middle" -N 1 /boot/EFI/changed/grubx64.efi | tr -d ' ')
        # shellcheck disable=SC2059 # the format is the byte
        printf "\\x$(printf %02x $(( (byte + 1) % 256 )))" | dd of=/boot/EFI/changed/grubx64.efi bs=1 seek="$middle" conv=notrunc status=none
        efibootmgr -q -b "$(entry ShadowOS)" -B
        efibootmgr -q -C -d "$disk" -p "$part" -L changed -l '\EFI\changed\grubx64.efi'
        efibootmgr -q -n "$(entry changed)"
        expect "for the next start its entry is gone, and a changed GRUB is asked for" \
            "[$(entry ShadowOS)] $(cmp -s /boot/EFI/ShadowOS/grubx64.efi /boot/EFI/changed/grubx64.efi && echo same || echo changed) $([[ $(efibootmgr | sed -n 's/^BootNext: //p') == "$(entry changed)" ]] && echo next)" \
            "[] changed next"
        ;;
    fallback)
        expect "Secure Boot is on"                         "$(state)" "0 1"
        by=$(came_by)
        expect "the firmware did not start the GRUB somebody changed" "$([[ -n $by && $by != changed ]] && echo "not that one" || echo "came by [$by]")" "not that one"
        expect "nor was there an entry of ShadowOS's to start: this was the copy at EFI/BOOT" "$(entry ShadowOS)" ""
        expect "on the hardened kernel"                    "$(uname -r | grep -c hardened)" 1
        ;;
esac

finish
