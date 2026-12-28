#!/usr/bin/env bash
# The part of install-test.sh that puts Secure Boot on the installed system: as
# root, on the disk the installation left, with firmware that can do Secure Boot
# and has no keys yet (Setup Mode). What it prints goes to the second serial port,
# where install-test.sh reads it. When it is done it switches the machine off.
#
# A mistake here is a computer that no longer starts, and it only shows at the
# next start. So it runs three times:
#
#   setup      shadowos-secureboot enable, as the README tells a person to
#   on         started with Secure Boot on, through ShadowOS's boot entry. At the
#              end somebody who has the disk in their hands leaves things on the
#              boot partition, which is not encrypted
#   fallback   started again with ShadowOS's entries gone, in a machine without a
#              TPM, as after moving the disk to another computer. The firmware is
#              asked to start an image somebody changed, and must not; it takes the
#              one at EFI/BOOT. Nothing that was left there may have an effect
#
# The first one gets this script and its settings from QEMU, as the other tests do.
# A signed start takes nothing from outside, so "setup" leaves both on the disk for
# the two after it.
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

kept=/var/lib/shadowos-install-test
settings="${CREDENTIALS_DIRECTORY:-/nonexistent}/shadowos.install-test.settings"
[[ ! -r $kept/settings ]] || settings=$kept/settings
step=""
# shellcheck disable=SC1090
[[ -r $settings ]] && . "$settings"
# From the disk, the first line was written while it started.
[[ $settings == "$kept"/* ]] || echo "ShadowOS install test, Secure Boot: ${step:-nothing}"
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

# Each kernel's image: the one that normally starts, and the other one.
normal=/boot/EFI/BOOT/BOOTX64.EFI
stock=/boot/EFI/Linux/shadowos-linux.efi
signed() { if grep -q "^✓ $1 is signed" <<< "$(sbctl verify "$1" 2>&1 | plain)"; then echo yes; else echo no; fi; }
# What systemd took from outside at this start: from QEMU, or from the boot partition.
outside() {
    local got
    got=$(find /run/credentials/@system /run/credentials/@encrypted -type f -printf '%f\n' 2> /dev/null | sort | paste -sd' ')
    echo "${got:-nothing}"
}
# How this computer starts, to see that it is left as it was.
how_it_starts() {
    find /boot /etc/mkinitcpio.d /etc/kernel /etc/initcpio /etc/pacman.d/hooks /var/lib/sbctl -type f -exec sha256sum {} + 2> /dev/null | sort
    efibootmgr | grep -v '^Boot\(Current\|Next\)'
}

# plant <key>: what somebody who has the disk in their hands could leave on the boot
# partition, to get at the passphrase or into the system: a service, in the small
# files systemd calls credentials. The two kinds of key are those that take no secret:
# "tpm2" is made with this computer's TPM, from any system that runs on it, and "null"
# is no key at all, which systemd takes where there is no TPM. And one more setting for
# the kernel, which is not signed.
plant() {
    local target at made=/tmp/planted addon=/usr/lib/systemd/boot/efi/addonx64.efi.stub
    rm -rf "$made" /boot/loader "$normal.extra.d"
    mkdir -p "$made" /boot/loader/credentials "$normal.extra.d"
    cat > "$made/service" << 'UNIT'
[Unit]
Description=Planted
DefaultDependencies=no

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'echo > /run/planted'
UNIT
    printf '[Unit]\nWants=planted.service\n' > "$made/wants"
    seal() { systemd-creds encrypt --with-key="$1" --tpm2-pcrs= --name="$2" "$3" "$4/$2.cred" 2>> "$made/log"; }
    # In the initramfs, before the passphrase, and in the system itself.
    for target in initrd sysinit; do
        seal "$1" "systemd.unit-dropin.$target.target" "$made/wants" /boot/loader/credentials
    done
    seal "$1" systemd.extra-unit.planted.service "$made/service" "$normal.extra.d"
    printf 'shadowos.planted=1' > "$made/setting"
    # The new section goes behind the last one, by the addresses in the file.
    at=$(LC_ALL=C objdump -p "$addon" | awk '$1 == "ImageBase" { base = $2 } $1 == "SizeOfImage" { size = $2 } END { print "0x" base, "0x" size }')
    at=$(printf '0x%x' $(( ${at% *} + ${at#* } )))
    objcopy --add-section .cmdline="$made/setting" --change-section-vma ".cmdline=$at" \
        "$addon" "$normal.extra.d/planted.addon.efi" 2>> "$made/log"
    if [[ $(find /boot -name '*.cred' -size +0 | wc -l) == 3 && -s $normal.extra.d/planted.addon.efi ]]; then
        ok "for the next start, a service and a setting are planted beside the image"
    else
        bad "for the next start, a service and a setting are planted beside the image" "$(find /boot -type f)" "$(tail -n 8 "$made/log")"
    fi
}
without_effect() {
    expect "the service planted beside the image did not run" \
        "$([[ -e /run/planted ]] && echo ran || echo no) $(systemctl show -P LoadState planted.service)" "no not-found"
    expect "nor does the planted setting count"        "$(grep -c 'shadowos\.planted' /proc/cmdline)" 0
    expect "it took nothing at all from outside, though the machine offered it more" "$(outside)" nothing
}

settled() { [[ $(systemctl is-system-running 2> /dev/null) != initializing && -z $(systemctl list-jobs --no-legend --no-pager 2> /dev/null) ]]; }
if within 300 settled; then
    ok "it finishes starting ($(cut -d. -f1 /proc/uptime) seconds after the kernel)"
else
    bad "it finishes starting" "still waiting for:" "$(systemctl list-jobs --no-legend --no-pager 2> /dev/null | head -n 12)"
fi

case $step in
    setup)
        expect "the firmware has no keys yet, and Secure Boot is off" "$(state)" "1 0"

        # From the next start on, all that the kernel and the log say goes to the first
        # serial port as well. When a start does not get to its end, install-test.sh shows
        # it: a kernel that has crashed says why there, and nowhere else. It also tells
        # install-test.sh when Linux has the keyboard. The question for the passphrase
        # stays on the screen.
        sed -i -E '/^\s*linux\s/ s/$/ loglevel=7 console=ttyS0 console=tty0 plymouth.ignore-serial-consoles/' /boot/grub/grub.cfg
        mkdir -p /etc/systemd/journald.conf.d
        printf '[Journal]\nForwardToConsole=yes\nTTYPath=/dev/ttyS0\n' > /etc/systemd/journald.conf.d/install-test.conf

        # Somebody else's keys, as from an earlier attempt: what they signed must
        # not start here afterwards.
        mkdir -p /var/lib/sbctl/keys
        echo old > /var/lib/sbctl/keys/from-before

        # Whatever goes wrong on the way has to leave a computer that starts. Here the
        # images are made, and then the firmware takes no boot entry.
        before=$(how_it_starts)
        # shellcheck disable=SC2016 # for the shell it starts
        said=$(unshare --mount bash -c 'mount --bind /usr/bin/false /usr/bin/efibootmgr && shadowos-secureboot enable' 2>&1)
        rc=$?
        after=$(how_it_starts)
        if [[ $rc != 0 && $before == "$after" && $said == *"boot entry"* && $(state) == "1 0" ]]; then
            ok "when it does not work out, all is as it was before"
        else
            bad "when it does not work out, all is as it was before" "it ended with $rc, the firmware says [$(state)], and what changed is:" \
                "$(diff <(echo "$before") <(echo "$after") | head -n 12)" "It said:" "$(plain <<< "$said" | tail -n 8)"
        fi

        said=$(shadowos-secureboot enable 2>&1)
        rc=$?
        if (( rc == 0 )); then
            ok "shadowos-secureboot enable does its work"
        else
            bad "shadowos-secureboot enable does its work" "it ended with $rc:" "$(plain <<< "$said" | tail -n 12)"
        fi
        expect "the firmware has keys now"                 "$(state | cut -d' ' -f1)" 0
        expect "each kernel has a signed image"            "$(signed "$normal") $(signed "$stock")" "yes yes"
        expect "on the boot partition is nothing else that starts" \
            "$(find /boot -type f ! -path "$normal" ! -path "$stock" ! -name "*-ucode.img" | sort | paste -sd' ')" ""
        expect "the keys from before are not in use any more" "$([[ -e /var/lib/sbctl/keys/from-before ]] && echo there || echo gone)" gone
        expect "the keys can be read by root only"         "$(find /var/lib/sbctl/keys -name '*.key' -perm /077 | wc -l) of $(find /var/lib/sbctl/keys -name '*.key' | wc -l)" "0 of 3"

        # From here on this machine takes nothing from the outside while it starts.
        # The next starts run this script from the disk, and somebody has to type
        # the passphrase. The first line is written as soon as the disk is open.
        mkdir -p "$kept"
        gunzip < "$CREDENTIALS_DIRECTORY/shadowos.install-test" > "$kept/run"
        { grep -v '^step=' "$settings"; echo step=on; } > "$kept/settings"
        cat > /etc/systemd/system/shadowos-install-test-open.service << 'UNIT'
[Unit]
Description=ShadowOS install test: the disk is open
DefaultDependencies=no
Before=sysinit.target

[Service]
Type=oneshot
ExecStart=/usr/bin/sh -c '. /var/lib/shadowos-install-test/settings; echo "ShadowOS install test, Secure Boot: $$step" > /dev/ttyS1'

[Install]
WantedBy=sysinit.target
UNIT
        cat > /etc/systemd/system/shadowos-install-test-again.service << 'UNIT'
[Unit]
Description=ShadowOS install test

[Service]
Type=exec
ExecStart=/usr/bin/bash -c 'bash /var/lib/shadowos-install-test/run 2>&1 | cat'
StandardInput=null
StandardOutput=file:/dev/ttyS1
StandardError=inherit

[Install]
WantedBy=multi-user.target
UNIT
        systemctl -q enable shadowos-install-test-open.service shadowos-install-test-again.service
        expect "the next start is prepared"                "$(stat -c %s "$kept/run" 2> /dev/null | sed 's/^[1-9][0-9]\{3,\}$/ready/') $(systemctl is-enabled shadowos-install-test-again.service)" "ready enabled"
        plant tpm2
        ;;
    on)
        expect "Secure Boot is on"                         "$(state)" "0 1"
        expect "the firmware started ShadowOS's own entry" "$(came_by)" ShadowOS
        expect "on the hardened kernel"                    "$(uname -r | grep -c hardened)" 1
        expect "nothing it started has failed" \
            "$(systemctl list-units --failed --plain --no-legend --no-pager 2> /dev/null | awk '{ print $1 }' | paste -sd' ')" ""
        expect "it runs with the settings it was installed with" "$(grep -cw 'shadowos.install_test=1' /proc/cmdline) $(grep -cw 'init_on_free=1' /proc/cmdline)" "1 1"
        # The services that do so are active once they have run. The checksums the firmware
        # and the start of the image leave there are another matter.
        expect "systemd does not record the start or the logins in the TPM" \
            "$(systemctl list-units --all --plain --no-legend --no-pager 'systemd-pcr*.service' 'systemd-tpm2-setup*.service' 2> /dev/null | awk '$3 != "inactive" { print $1 }' | paste -sd' ')" ""
        without_effect

        said=$(shadowos-secureboot status 2>&1 | plain)
        rc=$?
        expect "shadowos-secureboot status says that it is on, and that all is well" \
            "$rc $(grep -c '^Secure Boot:.*Enabled' <<< "$said") $(grep -c 'signed, and in the firmware' <<< "$said")" "0 1 2"

        # An update of a kernel, as pacman's hook does it: a new image, signed.
        touch /tmp/before-update
        echo "usr/lib/modules/$(basename "$(dirname "$(grep -lx linux /usr/lib/modules/*/pkgbase)")")/vmlinuz" \
            | (cd / && /usr/share/libalpm/scripts/mkinitcpio install) > /tmp/update.log 2>&1
        rc=$?
        if [[ $rc == 0 && $stock -nt /tmp/before-update && $(signed "$stock") == yes && ! -e /boot/vmlinuz-linux && ! -e /boot/initramfs-linux.img ]]; then
            ok "an update of a kernel puts a new signed image there, and nothing beside it"
        else
            bad "an update of a kernel puts a new signed image there, and nothing beside it" \
                "it ended with $rc, and on the boot partition is:" "$(find /boot -type f)" "$(tail -n 12 /tmp/update.log)"
        fi

        # The next machine has no TPM.
        plant null

        # ShadowOS's entry goes, and the firmware is asked to try an image first in
        # which one byte is another.
        disk=$(lsblk -npo PKNAME "$(findmnt -no SOURCE /boot)" | head -n 1)
        part=$(cat "/sys/class/block/$(basename "$(findmnt -no SOURCE /boot)")/partition")
        # The stock kernel's image goes too: the next start puts it back.
        rm -f "$stock"
        mkdir -p /boot/EFI/changed
        cp "$normal" /boot/EFI/changed/changed.efi
        middle=$(( $(stat -c %s /boot/EFI/changed/changed.efi) / 2 ))
        byte=$(od -An -tu1 -j "$middle" -N 1 /boot/EFI/changed/changed.efi | tr -d ' ')
        # shellcheck disable=SC2059 # the format is the byte
        printf "\\x$(printf %02x $(( (byte + 1) % 256 )))" | dd of=/boot/EFI/changed/changed.efi bs=1 seek="$middle" conv=notrunc status=none
        for number in $(entry ShadowOS) $(entry 'ShadowOS (linux)'); do efibootmgr -q -b "$number" -B; done
        efibootmgr -q -C -d "$disk" -p "$part" -L changed -l '\EFI\changed\changed.efi'
        efibootmgr -q -n "$(entry changed)"
        expect "its entries are gone, and a changed image is asked for" \
            "[$(entry ShadowOS)] $(cmp -s "$normal" /boot/EFI/changed/changed.efi && echo same || echo changed) $([[ $(efibootmgr | sed -n 's/^BootNext: //p') == "$(entry changed)" ]] && echo next)" \
            "[] changed next"
        sed -i 's/^step=.*/step=fallback/' "$settings"
        ;;
    fallback)
        expect "Secure Boot is on"                         "$(state)" "0 1"
        by=$(came_by)
        expect "the firmware did not start the image somebody changed" "$([[ -n $by && $by != changed ]] && echo "not that one" || echo "came by [$by]")" "not that one"
        expect "nor was there an entry of ShadowOS's to start: this was the copy at EFI/BOOT" "$(entry ShadowOS)" ""
        expect "on the hardened kernel"                    "$(uname -r | grep -c hardened)" 1
        expect "this machine has no TPM, and starts all the same" "$([[ -e /sys/class/tpm/tpm0 ]] && echo a TPM || echo none)" none
        without_effect

        # And the way back to a whole system.
        rm -rf /boot/EFI/changed /boot/loader "$normal.extra.d"
        said=$(shadowos-secureboot sign 2>&1)
        rc=$?
        expect "shadowos-secureboot sign makes the image and the entries that are missing" \
            "$rc $(signed "$normal") $(signed "$stock") $(entry ShadowOS | grep -c .) $(entry 'ShadowOS (linux)' | grep -c .)" "0 yes yes 1 1"
        (( rc == 0 )) || plain <<< "$said" | tail -n 12 | sed 's/^/          /'
        ;;
esac

finish
