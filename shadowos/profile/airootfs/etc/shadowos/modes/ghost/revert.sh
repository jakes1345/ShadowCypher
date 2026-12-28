#!/usr/bin/env bash
# ghost revert — drop the in-memory home and the other places kept in memory,
# put back what ghost mode changed,
# then revert privacy mode (unless that is the mode being switched to).
set -e
# shellcheck source=/dev/null
source /etc/shadowos/modes/_torwall.sh

# ── The in-memory home ───────────────────────────────────────────────────────
ghost_user=""
[[ -r $MODE_STATE/ghost-user ]] && ghost_user=$(< "$MODE_STATE/ghost-user")
ghost_home=""
[[ -n $ghost_user ]] && ghost_home=$(getent passwd "$ghost_user" | cut -d: -f6)
if [[ -n $ghost_home ]] && findmnt -n -t tmpfs "$ghost_home" >/dev/null 2>&1; then
    # Lazy: programs that still have files open there keep them until they
    # close, and then the memory is freed. Nothing of it reaches the disk.
    if umount "$ghost_home" 2>/dev/null || umount -l "$ghost_home" 2>/dev/null; then
        echo "  ✓ In-memory home of $ghost_user dropped. Log out and in again to be back in your own."
    else
        echo "  ! $ghost_home could not be unmounted; it goes at the next reboot"
    fi
fi
rm -f "$MODE_STATE/ghost-user"

# ── What else was kept in memory ─────────────────────────────────────────────
# The audit log, /var/tmp, NetworkManager's record of networks, and the Wi-Fi
# networks and connections saved. The filesystems in memory go, with what the
# session wrote to them, and what was on the disk before the mode is there
# again. Lazily where a program still has a file open: it keeps that file
# until it closes it, and nothing of it reaches the disk.
#
# The order matters: NetworkManager (and iwd, on a system from an earlier
# image that still runs Wi-Fi with it) writes down what it knows, and
# what it knows of the session has to go to memory, not to the disk.
#  1. The saved connections first, and NetworkManager reads them again: a
#     network joined in the session is forgotten, and Wi-Fi leaves it if it
#     is still connected. What NetworkManager writes about that goes to its
#     records, which are still in memory.
#  2. iwd, where there is one, is stopped while its directory is still the
#     one in memory, since it writes down the networks it knows as it stops.
#  3. Everything else, then iwd again, on the disk's networks.
drop() {
    findmnt -n -t tmpfs "$1" >/dev/null 2>&1 || return 0
    umount "$1" 2>/dev/null || umount -l "$1" 2>/dev/null \
        || echo "  ! $1 could not be unmounted; it goes at the next reboot"
}
if [[ -r $MODE_STATE/ghost-in-memory ]]; then
    was_in_memory=$(< "$MODE_STATE/ghost-in-memory")
    if grep -qxF /etc/NetworkManager/system-connections <<< "$was_in_memory"; then
        drop /etc/NetworkManager/system-connections
        if systemctl is-active --quiet NetworkManager 2>/dev/null; then
            nmcli connection reload >/dev/null 2>&1 || true
        fi
    fi
    iwd_was_running=0
    if grep -qxF /var/lib/iwd <<< "$was_in_memory" && systemctl is-active --quiet iwd 2>/dev/null; then
        iwd_was_running=1
        systemctl stop iwd 2>/dev/null || true
    fi
    while IFS= read -r dir; do
        [[ -n $dir ]] && drop "$dir"
    done <<< "$was_in_memory"
    rm -f "$MODE_STATE/ghost-in-memory"
    if (( iwd_was_running )); then
        systemctl start iwd 2>/dev/null || true
    fi
    # auditd still has the log it kept in memory open. Told to start a new
    # one, it closes that and goes on in the one on the disk, which it first
    # puts aside as audit.log.1, as it does whenever a log is full.
    if systemctl is-active --quiet auditd 2>/dev/null; then
        auditctl --signal rotate >/dev/null 2>&1 || true
    fi
    echo "  ✓ What the session wrote to the audit log, /var/tmp and the network records is gone, Wi-Fi networks joined in it included"
fi

# ── The system log ───────────────────────────────────────────────────────────
# Back on disk from here on. What was logged in memory during ghost mode is
# deleted first, or the log daemon would copy it to disk when it restarts.
if [[ -e /etc/systemd/journald.conf.d/00-shadowos-ghost.conf ]]; then
    rm -f /etc/systemd/journald.conf.d/00-shadowos-ghost.conf
    find /run/log/journal -type f -name '*.journal*' -delete 2>/dev/null || true
    systemctl restart systemd-journald 2>/dev/null || true
    echo "  ✓ System log on disk again; the in-memory log of this session is gone"
fi

# ── AppArmor ─────────────────────────────────────────────────────────────────
# The profiles ghost mode moved from complain to enforce go back to complain.
# No others: what was enforcing before the mode is still enforcing after it.
complaining=$MODE_STATE/apparmor-complain.before-ghost
if [[ -s $complaining ]] && command -v aa-complain >/dev/null 2>&1; then
    xargs -d '\n' aa-complain < "$complaining" >/dev/null 2>&1 || true
    echo "  ✓ AppArmor: the profiles in $(wc -l < "$complaining") files are back in complain mode"
fi
rm -f "$complaining"

# ── Memory wipe ──────────────────────────────────────────────────────────────
# The kernel's, which is on in every mode and is not a mode's to switch off.
# What goes here is the shutdown unit an earlier ShadowOS's ghost mode put in.
systemctl disable shadowos-ramwipe.service 2>/dev/null || true
rm -f /etc/systemd/system/shadowos-ramwipe.service
systemctl daemon-reload 2>/dev/null || true

# ── USB: the policy that was there before ────────────────────────────────────
if [[ -e $MODE_STATE/usbguard-rules.before-ghost ]]; then
    cp -p "$MODE_STATE/usbguard-rules.before-ghost" /etc/usbguard/rules.conf
    rm -f "$MODE_STATE/usbguard-rules.before-ghost"
    systemctl try-restart usbguard 2>/dev/null || true
    echo "  ✓ USBGuard policy restored"
fi

# ── Radios and camera ────────────────────────────────────────────────────────
# What systemd-rfkill had on file for each adapter, and then the service itself.
if [[ -r $MODE_STATE/bluetooth-saved.before-ghost ]]; then
    while read -r state name; do
        [[ -z $name ]] || echo "$state" > "/var/lib/systemd/rfkill/$name"
    done < "$MODE_STATE/bluetooth-saved.before-ghost"
fi
systemctl unmask --runtime systemd-rfkill.socket systemd-rfkill.service 2>/dev/null || true
systemctl start systemd-rfkill.socket 2>/dev/null || true
# Bluetooth comes back only if it was on before.
if [[ $(cat "$MODE_STATE/bluetooth.before-ghost" 2>/dev/null || echo 1) != 0 ]]; then
    rfkill unblock bluetooth 2>/dev/null || true
fi
rm -f "$MODE_STATE/bluetooth.before-ghost" "$MODE_STATE/bluetooth-saved.before-ghost" \
    /run/modprobe.d/shadowos-ghost.conf
systemctl is-enabled --quiet bluetooth 2>/dev/null && systemctl start bluetooth 2>/dev/null || true
# udev loads the driver again if there is a webcam: video is USB's class 0e.
udevadm trigger --action=add --subsystem-match=usb --attr-match=bInterfaceClass=0e 2>/dev/null || true

# ── Hostname ─────────────────────────────────────────────────────────────────
if [[ -f /var/lib/shadowos/ghost-pre-hostname ]]; then
    ORIG_HOST=$(cat /var/lib/shadowos/ghost-pre-hostname)
    hostnamectl set-hostname "$ORIG_HOST" 2>/dev/null || true
    rm -f /var/lib/shadowos/ghost-pre-hostname
    echo "  ✓ Hostname is $ORIG_HOST again"
fi

# ── Everything privacy mode did ──────────────────────────────────────────────
/etc/shadowos/modes/privacy/revert.sh
