#!/usr/bin/env bash
# The part of install-test.sh that starts the installed system again in the
# mode it was switched off in: as root, on the disk the installation left.
# What it prints goes to the second serial port, where install-test.sh reads
# it. When it is done it switches the machine off.
#
# The Tor firewall and everything ghost mode keeps in memory are gone when a
# machine is switched off, and the mode is only a word on the disk. So a
# machine that was in privacy or ghost mode has to put all of it back by
# itself, before the first packet leaves. boot-test.sh cannot show that: a
# live system forgets the mode with everything else.
#
# It runs three times. install-test.sh says in $mode which mode the machine
# was switched off in, and each run leaves it in the next one:
#
#   privacy   left by install-test-installed.sh; goes on to ghost
#   ghost     goes on to normal
#   normal    nothing of the two may be left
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
mode=""
# shellcheck disable=SC1090
[[ -r $settings ]] && . "$settings"
echo "ShadowOS install test, started again in ${mode:-no} mode"
if [[ -z $mode ]]; then
    bad "the test's settings reached this machine" "$settings is not there, or names no mode"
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
# switch <mode>: as when the person who has the account runs "sudo shadow-mode".
switch() {
    said=$(SUDO_USER=$username shadow-mode "$1" 2>&1)
    rc=$?
    said=$(sed 's/\x1b\[[0-9;]*m//g' <<< "$said")
    if (( rc == 0 )); then
        ok "$2"
    else
        bad "$2" "it ended with $rc:" "$(tail -n 8 <<< "$said")"
    fi
}

# What the disk holds, whatever is mounted over its directories.
disk=/run/shadowos-test-disk
mkdir -p "$disk"
mount --bind / "$disk"
mount --make-private "$disk"
on_disk() { grep -rlaF -- "$1" "$disk/var" "$disk/etc" "$disk/home" "$disk/root" 2> /dev/null | sed "s|^$disk||" | paste -sd' '; }
home=/home/$username
ghost_places="$home /var/log/audit /var/tmp /var/lib/NetworkManager /etc/NetworkManager/system-connections"
in_memory() { local place; for place in $ghost_places; do findmnt -n -t tmpfs "$place" > /dev/null && echo "$place"; done | paste -sd' '; }
notes=/var/lib/shadowos-install-test
mkdir -p "$notes"

settled() { [[ $(systemctl is-system-running 2> /dev/null) != initializing && -z $(systemctl list-jobs --no-legend --no-pager 2> /dev/null) ]]; }
if within 300 settled; then
    ok "it finishes starting ($(cut -d. -f1 /proc/uptime) seconds after the kernel)"
else
    bad "it finishes starting" "still waiting for:" "$(systemctl list-jobs --no-legend --no-pager 2> /dev/null | head -n 12)"
fi
broken=$(systemctl list-units --failed --plain --no-legend --no-pager 2> /dev/null | awk '{ print $1 }' | paste -sd' ')
expect "nothing it started has failed"                     "$broken" ""
expect "the mode is still the one it was switched off in"  "$(cat /var/lib/shadowos/current-mode 2>&1)" "$mode"

# when <unit> <property>: microseconds since the kernel started.
when() { systemctl show -p "$2" --value "$1" 2> /dev/null; }
wall() { nft list chain inet shadow_privacy "$1" 2> /dev/null; }

if [[ $mode == privacy || $mode == ghost ]]; then
    # ── The network was never open ───────────────────────────────────────────
    restored=$(when shadowos-mode-restore.service ActiveEnterTimestampMonotonic)
    early=""
    # Tor is not among these: the mode starts it, once the firewall is up.
    for unit in NetworkManager wpa_supplicant dnscrypt-proxy systemd-networkd sshd; do
        started=$(when "$unit.service" ExecMainStartTimestampMonotonic)
        (( ${started:-0} > 0 && started < ${restored:-0} )) && early+=" $unit"
    done
    expect "the mode was put back"                         "$(when shadowos-mode-restore.service Result) $(( ${restored:-0} > 0 ))" "success 1"
    expect "before anything that uses the network was started" "${early# }" ""
    expect "the Tor firewall is the full one, not the one for emergencies" \
        "$([[ -n $(wall to_tor) ]] && echo full || echo "none: $(nft list tables 2>&1 | paste -sd,)")" full
    connected() { grep -q ":ethernet:connected$" <<< "$(nmcli -t -f DEVICE,TYPE,STATE device 2> /dev/null)"; }
    if within 60 connected; then
        ok "the machine is on its network"
    else
        bad "the machine is on its network" "$(nmcli -t -f DEVICE,TYPE,STATE device 2>&1 | paste -sd' ')"
    fi
    expect "and shadow-mode check agrees that nothing can leave without Tor" "$(shadow-mode check > /dev/null 2>&1; echo $?)" 0
    listens() { [[ $(ss -H -ltn 'sport = :9040' | wc -l) -gt 0 && $(ss -H -lun 'sport = :5353' | wc -l) -gt 0 ]]; }
    if within 60 listens; then
        ok "Tor is running, and listens where the firewall sends everything"
    else
        bad "Tor is running, and listens where the firewall sends everything" "tor is $(systemctl is-active tor 2>&1):" \
            "$(journalctl -b -u tor --no-pager -o cat -n 6 2>&1 | cut -c1-200)"
    fi
    shown=""
    for card in /sys/class/net/*; do
        [[ -e $card/device ]] || continue
        own=$(macchanger -s "${card##*/}" 2> /dev/null | awk '/^Permanent MAC:/ { print $3 }')
        [[ $(< "$card/address") == "$own" ]] && shown+=" ${card##*/}:$own"
    done
    expect "no network adapter shows the address it was made with" "${shown# }" ""
    expect "USBGuard is running"                           "$(systemctl is-active usbguard.service 2>&1)" active
    # The one USB device this machine has is its keyboard.
    usb() {
        local device
        for device in /sys/bus/usb/devices/*-*; do
            [[ -r $device/authorized && ${device##*/} != *:* ]] || continue
            echo "authorized=$(< "$device/authorized") $([[ -e $device:1.0/driver ]] && echo "in use" || echo "no driver")"
        done | paste -sd';'
    }
    expect "and the USB keyboard still works"              "$(usb)" "authorized=1 in use"
    expect "new USB devices are held back until it has judged them" \
        "$(cat /sys/bus/usb/devices/usb*/authorized_default 2> /dev/null | sort -u | paste -sd' ')" 0
    expect "the browser opens in its sandbox: by its name, and from the launcher" \
        "$(readlink /usr/local/bin/librewolf) $(sed -n 's/^Exec=\([^ ]*\).*/\1/p' /usr/local/share/applications/librewolf.desktop 2> /dev/null | sort -u | paste -sd' ')" \
        "/usr/bin/firejail /usr/local/bin/librewolf"
fi

session() { [[ -n $(loginctl list-sessions --no-legend 2> /dev/null | awk -v user="$username" '$3 == user && $6 == "user"') ]]; }
# Not by its name alone: start-hyprland runs "Hyprland --version-json" three
# times before it starts the desktop. Only the desktop makes this directory.
desktop() { session && pgrep -u "$username" -x Hyprland && [[ -n $(ls "/run/user/$(id -u "$username")/hypr" 2> /dev/null) ]]; }
greeter() { pgrep -u sddm -x sddm-greeter-qt; }
# On the login screen, with the password install-test.sh types when it is asked to.
log_in() {
    within 180 greeter || true
    for _ in 1 2 3; do
        sleep $(( 10 * patience ))
        echo "::login"
        within 60 desktop && break
    done
}

case $mode in
    privacy)
        expect "none of what only ghost mode does is done" "$(in_memory)" ""
        # For the way back: a file in the real home, and the name the machine
        # has. Then ghost mode, and a session that must be nowhere after it.
        sudo -u "$username" sh -c 'echo kept > "$HOME/from-before.txt"'
        switch ghost "ghost mode switches on, from here"
        marker=ghost$RANDOM$RANDOM
        # Backwards, so that the note is not what is found on the disk later.
        rev <<< "$marker" > "$notes/marker.rev"
        hostnamectl hostname > "$notes/ghost-name" 2> /dev/null
        sha256sum < /etc/usbguard/rules.conf > "$notes/usb-list"
        expect "with the keyboard on its list of USB devices" "$(usbguard list-rules 2>&1 | grep -c "QEMU USB Keyboard")" 1
        sudo -u "$username" sh -c "echo $marker > \"\$HOME/note.txt\"; echo $marker > /var/tmp/$marker.txt"
        logger -t ghost-test "$marker"
        systemd-run --quiet --wait --collect --unit="$marker" /usr/bin/true 2> /dev/null
        ;;
    ghost)
        expect "home, audit log, /var/tmp and NetworkManager's records are in memory" "$(in_memory)" "$ghost_places"
        expect "the home directory is its owner's alone, and starts as a new account's does" \
            "$(stat -c '%U %a' "$home") $([[ -e $home/.config/hypr/hyprland.lua ]] && echo settings) $([[ -e $home/from-before.txt || -e $home/note.txt ]] && echo old || echo new)" \
            "$username 700 settings new"
        # The real one can still be read underneath, by root.
        expect "the real one is untouched underneath"      "$(cat "$disk$home/from-before.txt" 2>&1)" kept
        expect "the USB devices allowed are those of when the mode was switched on" \
            "$(sha256sum < /etc/usbguard/rules.conf)" "$(cat "$notes/usb-list" 2>&1)"
        marker=$(rev "$notes/marker.rev")
        expect "of the session before the restart the disk does not hold a word" "$(on_disk "$marker")" ""
        expect "nor does the log"                          "$(journalctl -t ghost-test --no-pager -o cat 2> /dev/null | grep -c "$marker")" 0
        expect "the system log of this start is in memory, and only there" \
            "$(journalctl -b --no-pager -o cat 2> /dev/null | head -n 1 | wc -l) $(find "$disk/var/log/journal" -type f -newermt "$(uptime -s)" 2> /dev/null | wc -l)" "1 0"
        expect "the machine still has the name made up for ghost mode" "$(hostnamectl hostname 2> /dev/null)" "$(cat "$notes/ghost-name")"
        expect "Bluetooth is blocked, and the webcam's driver is refused" \
            "$(systemctl is-active bluetooth 2> /dev/null) $(modprobe uvcvideo 2> /dev/null && echo loaded || echo refused)" "inactive refused"
        # The audit service starts long before the mode is put back, and its log
        # has to be in memory by then.
        started=$(awk -v up="$(cut -d" " -f1 /proc/uptime)" -v now="$(date +%s)" 'BEGIN { printf "%d", now - up }')
        records() { cat "$1"/audit.log* 2> /dev/null | sed -n 's/.*msg=audit(\([0-9]*\)\..*/\1/p' | awk -v from="$started" '$1 >= from' | wc -l; }
        expect "the audit service writes its log, and not a line of this start is on the disk" \
            "$(systemctl is-active auditd 2>&1) $(( $(records /var/log/audit) > 0 )) $(records "$disk/var/log/audit")" "active 1 0"
        # The person can log in: the desktop starts in a home made a minute ago.
        log_in
        if desktop > /dev/null; then
            ok "the account gets in with its password, and its desktop starts in the home in memory"
        else
            bad "the account gets in with its password, and its desktop starts in the home in memory" \
                "$(journalctl -b -u sddm --no-pager -o cat -n 8 2>&1 | cut -c1-200)"
        fi
        switch normal "normal mode switches on, from here"
        ;;
    normal)
        expect "the Tor firewall is gone"                  "$(nft list tables 2> /dev/null | grep -c shadow_privacy)" 0
        expect "and the firewall that refuses what comes in unasked is there" \
            "$(nft list chain inet shadowos input 2> /dev/null | grep -c 'policy drop')" 1
        expect "nothing is in memory that ghost mode had put there" "$(in_memory)" ""
        expect "the home directory is the real one, with what was in it" \
            "$(cat "$home/from-before.txt" 2>&1) $([[ -e $home/note.txt ]] && echo note || echo "no note")" "kept no note"
        expect "the machine has the name chosen at installation" "$(hostnamectl hostname 2> /dev/null)" "$hostname"
        expect "USBGuard is off"                           "$(systemctl is-active usbguard.service 2>&1)" inactive
        expect "the browser opens without the modes' sandbox" "$([[ -e /usr/local/bin/librewolf || -e /usr/local/share/applications/librewolf.desktop ]] && echo sandbox || echo none)" none
        expect "the system log is on the disk again"       "$([[ -n $(find "$disk/var/log/journal" -type f -newermt "$(uptime -s)" 2> /dev/null | head -n 1) ]] && echo yes || echo no)" yes
        marker=$(rev "$notes/marker.rev")
        expect "of the ghost session the disk does not hold a word" "$(on_disk "$marker")" ""
        log_in
        if desktop > /dev/null; then
            ok "the account gets in with its password"
        else
            bad "the account gets in with its password" "$(journalctl -b -u sddm --no-pager -o cat -n 8 2>&1 | cut -c1-200)"
        fi
        # As "Log out" in the power menu does it.
        run=/run/user/$(id -u "$username")
        said=$(runuser -u "$username" -- env XDG_RUNTIME_DIR="$run" HYPRLAND_INSTANCE_SIGNATURE="$(ls "$run/hypr" 2> /dev/null | head -n 1)" \
            hyprctl dispatch 'hl.dsp.exit()' 2>&1)
        logged_out() { ! session && greeter; }
        if within 90 logged_out; then
            ok "logging out leads back to the login screen"
        else
            bad "logging out leads back to the login screen" "the desktop said: $said" "$(journalctl -b -u sddm --no-pager -o cat -n 8 2>&1 | cut -c1-200)"
        fi
        expect "which still does not run as root"          "$(ps -o user= -C cage,sddm-greeter-qt | sort -u | paste -sd' ') $(pgrep -u root -x 'Xorg|X' | wc -l)" "sddm 0"
        ;;
esac

finish
