#!/usr/bin/env bash
# ghost — privacy mode, plus: a home directory that lives in memory, USB locked
# to what is plugged in now, Bluetooth and the webcam off, a random hostname,
# the audit log, /var/tmp and the record of networks in memory with it,
# AppArmor profiles enforcing. (Memory is wiped in every mode: see below.)
set -e
# shellcheck source=/dev/null
source /etc/shadowos/modes/_torwall.sh
# shellcheck source=/dev/null
source /etc/shadowos/modes/_memory.sh

boot=${SHADOWOS_BOOT:-}
mkdir -p "$MODE_STATE"

# ── What a session writes down, besides the home directory ───────────────────
# Four places on the disk keep a record of what was done, and each gets a
# filesystem in memory over it while the mode lasts, as the home directory
# does. What is underneath is not touched, and is there again when the mode
# ends; what was written during the mode is gone with it.
#  - /var/log/audit. The audit log names every service that was started, every
#    sudo and every login. It is still kept while the mode lasts (ausearch
#    reads it), so the record of the session exists, and ends with it.
#  - /var/tmp, which is for temporary files that are to outlive a reboot.
#  - /var/lib/NetworkManager: which networks gave this machine an address and
#    when, and which Wi-Fi access points it has seen.
#  - /etc/NetworkManager/system-connections: the Wi-Fi networks joined, with
#    their passwords, and the connections saved. A network joined while the
#    mode lasts is forgotten when it ends.
# The last two are copied in first, so the networks known before work as they
# did. shadow-mode restore runs this before the network comes up, so at a boot
# in ghost mode NetworkManager starts on the copies.
#
# This comes before anything else the mode does: privacy mode, next, gives the
# network adapters new addresses, the network connects again, and the address
# it is given is the first thing that would be written down.
#
# At a boot in ghost mode the first of them is in memory already: the audit
# service starts long before the mode is put back, so
# shadowos-ghost-audit.service sees to it before that.
audit_log_in_memory
in_memory /var/tmp 1G "/var/tmp"
in_memory /var/lib/NetworkManager 16M "NetworkManager's record of networks" copy
# Only on a system installed from an earlier image, whose settings still have
# iwd run Wi-Fi: iwd keeps the networks it knows itself. It reads them when it
# starts, writes them down when it stops, and is not told when its directory
# changes under it. So it is stopped first, writing to the disk what was there
# anyway, and started again on the copy.
if [[ -d /var/lib/iwd ]]; then
    iwd_was_running=0
    if ! findmnt -n -t tmpfs /var/lib/iwd >/dev/null 2>&1 && systemctl is-active --quiet iwd 2>/dev/null; then
        iwd_was_running=1
        systemctl stop iwd 2>/dev/null || true
    fi
    in_memory /var/lib/iwd 16M "The Wi-Fi networks iwd knows" copy
    if (( iwd_was_running )); then
        systemctl start iwd 2>/dev/null || true
    fi
fi
in_memory /etc/NetworkManager/system-connections 16M "NetworkManager's saved connections" copy
# auditd has its log open, on the disk. Told to start a new one, it closes that
# and opens the one it finds in the directory now.
if grep -qxF /var/log/audit "$MODE_STATE/ghost-in-memory" 2>/dev/null \
    && systemctl is-active --quiet auditd 2>/dev/null; then
    auditctl --signal rotate >/dev/null 2>&1 || true
fi

# Everything privacy mode does, the Tor firewall first.
/etc/shadowos/modes/privacy/apply.sh

# ── USB: only what is connected right now ────────────────────────────────────
# The policy file is the owner's (or the ISO's). It is kept and put back by
# revert.sh; ghost mode works on a list of the devices in use at this moment.
# One that privacy mode blocked is plugged in but not in use, and is not on it.
#
# At a boot in ghost mode the list is there already, made when the mode was
# switched on, and it stays. This runs early, and a keyboard behind a slow hub
# may not have turned up yet: a list made now would be without it, USBGuard
# would block it, and nobody could log in.
if [[ -n $boot && -e $MODE_STATE/usbguard-rules.before-ghost ]]; then
    echo "  ✓ USBGuard: the devices allowed are those of when the mode was switched on"
elif command -v usbguard >/dev/null 2>&1 && [[ -d /dev/bus/usb ]]; then
    rules=/etc/usbguard/rules.conf
    new=$(mktemp "$rules.XXXXXX")
    if usb_policy_now > "$new" 2>/dev/null && [[ -s $new ]]; then
        [[ -e $MODE_STATE/usbguard-rules.before-ghost ]] || cp -p "$rules" "$MODE_STATE/usbguard-rules.before-ghost"
        chmod 600 "$new"
        mv "$new" "$rules"
        # The daemon reads its rules when it starts.
        systemctl ${boot:+--no-block} restart usbguard 2>/dev/null || true
        echo "  ✓ USBGuard: only the devices connected now are allowed"
    else
        rm -f "$new"
        echo "  - USBGuard could not list the connected devices; its policy is unchanged"
    fi
fi

# ── AppArmor ─────────────────────────────────────────────────────────────────
# Profiles that only report what they would have blocked (complain mode) are
# made to block it. Which ones those were is written down, so that leaving the
# mode puts back exactly them: profiles that were already enforcing stay
# enforcing, and ones the admin disabled are not touched.
if command -v aa-enforce >/dev/null 2>&1 && aa-enabled --quiet 2>/dev/null; then
    complaining=$MODE_STATE/apparmor-complain.before-ghost
    if [[ ! -e $complaining ]]; then
        : > "$complaining"
        for profile in /etc/apparmor.d/*; do
            [[ -f $profile ]] || continue
            [[ -e /etc/apparmor.d/disable/${profile##*/} ]] && continue
            if grep -qE '^[^#]*flags=\([^)]*complain' "$profile"; then
                echo "$profile" >> "$complaining"
            fi
        done
    fi
    if [[ -s $complaining ]]; then
        xargs -d '\n' aa-enforce < "$complaining" >/dev/null 2>&1 || true
        echo "  ✓ AppArmor: the profiles in $(wc -l < "$complaining") files moved from complain to enforce"
    else
        echo "  ✓ AppArmor: every enabled profile was enforcing already"
    fi
else
    echo "  - AppArmor is not active on this system; nothing to enforce"
fi

# ── A home directory in memory ───────────────────────────────────────────────
# For the person who switched the mode on (shadow-mode passes the name). What
# is written to it is gone when ghost mode ends or the machine is switched
# off; what was in the home directory before is untouched underneath.
ghost_user="${SHADOWOS_USER:-}"
[[ -z $ghost_user && -r $MODE_STATE/ghost-user ]] && ghost_user=$(< "$MODE_STATE/ghost-user")
ghost_home=""
[[ -n $ghost_user ]] && ghost_home=$(getent passwd "$ghost_user" | cut -d: -f6)
if [[ -n $ghost_home && -d $ghost_home && $ghost_home != / ]]; then
    echo "$ghost_user" > "$MODE_STATE/ghost-user"
    if ! mountpoint -q "$ghost_home"; then
        mount -t tmpfs -o "nosuid,nodev,size=2G,mode=700,uid=$(id -u "$ghost_user"),gid=$(id -g "$ghost_user")" tmpfs "$ghost_home"
        cp -a /etc/skel/. "$ghost_home/" 2>/dev/null || true
        chown -R "$ghost_user:" "$ghost_home" 2>/dev/null || true
        # cp -a gave the directory the mode of /etc/skel with the files, and
        # that one is for everybody to read.
        chmod 700 "$ghost_home"
        echo "  ✓ $ghost_home is in memory now: log out and in again to work in it"
    fi
else
    echo "  - No desktop user to give an in-memory home to (run shadow-mode from your own account)"
fi

# ── The system log ───────────────────────────────────────────────────────────
# Kept in memory while ghost mode lasts, so what happens in it is not written
# to disk. The setting is in /etc so that it also holds from the first moment
# of a boot in ghost mode.
mkdir -p /etc/systemd/journald.conf.d
if [[ ! -e /etc/systemd/journald.conf.d/00-shadowos-ghost.conf ]]; then
    printf '# Written by ghost mode, removed when it ends.\n[Journal]\nStorage=volatile\n' \
        > /etc/systemd/journald.conf.d/00-shadowos-ghost.conf
    [[ -n $boot ]] || systemctl restart systemd-journald 2>/dev/null || true
    echo "  ✓ System log kept in memory"
fi

# ── Radios and camera ────────────────────────────────────────────────────────
# Each is looked at afterwards: what is said here is how it is.
bluetooth_radios() {
    local radio
    for radio in /sys/class/rfkill/*; do
        [[ $(cat "$radio/type" 2>/dev/null) == bluetooth ]] || continue
        [[ $(cat "$radio/soft") == 1 || $(cat "$radio/hard") == 1 ]] && echo off || echo on
    done
}
# Whether it was on is for revert.sh, which leaves it the way it was.
if [[ -z $boot && ! -e $MODE_STATE/bluetooth.before-ghost ]]; then
    { bluetooth_radios | grep -cx on || true; } > "$MODE_STATE/bluetooth.before-ghost"
fi
# systemd-rfkill puts a radio back to how it was last time the moment it is
# plugged in: an adapter that had been in use would come on again. It is kept
# out of it while the mode lasts, and the kernel blocks new radios by itself.
# A boot in ghost mode runs it before this script, so what it has on file for
# Bluetooth says off meanwhile. revert.sh puts back what it said.
systemctl mask --runtime --now systemd-rfkill.socket systemd-rfkill.service 2>/dev/null || true
if [[ -z $boot && ! -e $MODE_STATE/bluetooth-saved.before-ghost ]]; then
    : > "$MODE_STATE/bluetooth-saved.before-ghost"
    for saved in /var/lib/systemd/rfkill/*bluetooth; do
        [[ -f $saved ]] || continue
        echo "$(< "$saved") ${saved##*/}" >> "$MODE_STATE/bluetooth-saved.before-ghost"
        echo 1 > "$saved"
    done
fi
# For every Bluetooth radio, and for one plugged in later.
rfkill block bluetooth 2>/dev/null || true
systemctl stop bluetooth 2>/dev/null || true
if grep -qx on <<< "$(bluetooth_radios)"; then
    echo "  ! Bluetooth is still on: rfkill list bluetooth"
else
    echo "  ✓ Bluetooth off"
fi

# The driver goes, and is refused if anything asks for it while the mode lasts.
mkdir -p /run/modprobe.d
printf '# Written by ghost mode, removed when it ends.\nblacklist uvcvideo\ninstall uvcvideo /usr/bin/false\n' \
    > /run/modprobe.d/shadowos-ghost.conf
modprobe -r uvcvideo 2>/dev/null || true
if [[ -d /sys/module/uvcvideo ]]; then
    echo "  ! The webcam is still on, because a program is using it. Close that program,"
    echo "    then run: sudo shadow-mode ghost"
else
    echo "  ✓ Webcam off: its driver is unloaded, and is not let back in"
fi

# ── Hostname ─────────────────────────────────────────────────────────────────
# A random one, so the local network cannot tell this session from the name.
# Not at boot: the one chosen when the mode was switched on is still set.
if [[ -z $boot && ! -e /var/lib/shadowos/ghost-pre-hostname ]]; then
    ORIG_HOST=$(hostnamectl hostname 2>/dev/null || cat /etc/hostname 2>/dev/null || echo "shadowos")
    echo "$ORIG_HOST" > /var/lib/shadowos/ghost-pre-hostname
    RAND_HOST="host-$(tr -dc 'a-f0-9' </dev/urandom 2>/dev/null | head -c8)"
    hostnamectl set-hostname "$RAND_HOST" 2>/dev/null || true
    echo "  ✓ Hostname is now $RAND_HOST"
fi

# ── Memory wipe ──────────────────────────────────────────────────────────────
# The kernel does it: with init_on_free it zeroes every page and every object
# of its own the moment they are released. What a program held is gone when
# the program closes, and at shutdown every program is closed. ShadowOS starts
# its kernels with init_on_free=1 (the boot menu of the image, /etc/default/grub
# of an installed system), and the hardened kernel does it without being told.
#
# An earlier ShadowOS filled the free memory with zeros at shutdown instead,
# with sdmem, from a package no installed system could update. Free memory is
# the part this kernel has already zeroed, so the unit that did it goes.
if [[ -e /etc/systemd/system/shadowos-ramwipe.service ]]; then
    systemctl disable shadowos-ramwipe.service 2>/dev/null || true
    rm -f /etc/systemd/system/shadowos-ramwipe.service
    [[ -n $boot ]] || systemctl daemon-reload 2>/dev/null || true
fi
# The last init_on_free on the command line decides, as it does for the
# kernel; without one, what the kernel was built to do.
wiped=""
for word in $(< /proc/cmdline); do
    case $word in
        init_on_free=[1yYtT]* | init_on_free=on) wiped=yes ;;
        init_on_free=*) wiped=no ;;
    esac
done
if [[ -z $wiped ]] && zcat /proc/config.gz 2>/dev/null | grep -qx 'CONFIG_INIT_ON_FREE_DEFAULT_ON=y'; then
    wiped=yes
fi
if [[ $wiped == yes ]]; then
    echo "  ✓ Memory is wiped as it is released"
else
    echo "  ! Memory is NOT wiped as it is released: this kernel was started without init_on_free=1"
fi

echo "  ✓ Ghost mode active"
