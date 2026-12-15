#!/usr/bin/env bash
# ghost revert — drop the in-memory home, put back what ghost mode changed,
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
rfkill unblock bluetooth 2>/dev/null || true
systemctl is-enabled --quiet bluetooth 2>/dev/null && systemctl start bluetooth 2>/dev/null || true
modprobe uvcvideo 2>/dev/null || true

# ── Hostname ─────────────────────────────────────────────────────────────────
if [[ -f /var/lib/shadowos/ghost-pre-hostname ]]; then
    ORIG_HOST=$(cat /var/lib/shadowos/ghost-pre-hostname)
    hostnamectl set-hostname "$ORIG_HOST" 2>/dev/null || true
    rm -f /var/lib/shadowos/ghost-pre-hostname
    echo "  ✓ Hostname is $ORIG_HOST again"
fi

# ── Everything privacy mode did ──────────────────────────────────────────────
/etc/shadowos/modes/privacy/revert.sh
