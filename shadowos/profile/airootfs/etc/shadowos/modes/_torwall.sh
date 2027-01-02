#!/usr/bin/env bash
# What privacy and ghost mode share: the Tor-only firewall, Tor's part in it,
# and the bookkeeping that lets a mode put back exactly what it changed.
# Sourced by the mode scripts and by shadow-mode — do not execute directly.

TORWALL_RULES=/etc/shadowos/modes/privacy/tor.nft
# What a mode remembers about the machine as it found it. Under /var/lib, so a
# reboot in the middle of a mode does not lose it.
MODE_STATE=/var/lib/shadowos/mode-state
# Where the system's Tor listens for Tor Browser in these modes. Not 9150: that
# is where the browser's own Tor listens in the other modes, and a machine may
# run both. shadow-torbrowser knows the same number.
TOR_BROWSER_PORT=9152
# There while the Tor firewall stands and Tor has not been told to connect yet:
# a live system starts like that (shadow-mode restore), until somebody has said
# how to connect (shadow-connect). Tor starting, by whatever hand, removes it
# (tor.service.d/shadowos-waits.conf).
TOR_WAITS=/run/shadowos/tor-waits

# torwall_is_up: is the Tor-only firewall in force right now?
torwall_is_up() {
    nft list table inet shadow_privacy > /dev/null 2>&1
}

# tor_user: the user Tor runs as, which is the last User line in torrc. The
# tor package's torrc names "tor"; a torrc without the line gets it from
# torwall_configure_tor.
tor_user() {
    local user
    user=$(awk 'tolower($1) == "user" { u = $2 } END { print u }' /etc/tor/torrc 2> /dev/null)
    echo "${user:-tor}"
}

# onion_range [torrc]: the addresses Tor's DNS port hands out in place of
# .onion names: the last VirtualAddrNetworkIPv4 line in torrc, or Tor's own
# default where there is none. The firewall sends that range to Tor.
onion_range() {
    local range
    range=$(awk 'tolower($1) ~ /^virtualaddrnetwork(ipv4)?$/ { r = $2 } END { print r }' "${1:-/etc/tor/torrc}" 2> /dev/null)
    [[ $range =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$ ]] || range=127.192.0.0/10
    echo "$range"
}

# torwall_up: after this returns, nothing leaves the machine except through
# Tor. It returns 1 if it had to settle for the emergency rules, which let
# nothing out at all: a mode that cannot route through Tor must not leave the
# machine talking in the clear instead.
torwall_up() {
    local user uid
    # Tables an earlier version of these scripts made.
    nft delete table ip6 shadow_ipv6_block 2> /dev/null || true
    nft delete table inet anonsurf 2> /dev/null || true
    nft delete table ip6 anonsurf_v6 2> /dev/null || true

    # The rules know Tor by the user it runs as. Root will not do: every
    # system service would then count as Tor.
    user=$(tor_user)
    if uid=$(id -u "$user" 2> /dev/null) && (( uid != 0 )) \
        && nft -D tor_uid="$uid" -D onion_net="$(onion_range)" -f "$TORWALL_RULES"; then
        vpn_stands_down
        return 0
    fi
    nft -f - << 'EOF'
table inet shadow_privacy
delete table inet shadow_privacy
table inet shadow_privacy {
    chain out {
        type filter hook output priority filter; policy drop;
        ip daddr 127.0.0.9 udp dport 9 reject with icmpx admin-prohibited
        oifname "lo" accept
    }
    chain in {
        type filter hook input priority filter; policy drop;
        iifname "lo" accept
    }
    chain through {
        type filter hook forward priority filter; policy drop;
    }
}
EOF
    vpn_stands_down
    return 1
}

# The VPN lock (shadow-vpn) lets out a tunnel and nothing else; this firewall
# lets out Tor and nothing else. Loaded together they would let out nothing.
# So once this firewall is up, the tunnel is taken down and the lock with it,
# and before this firewall goes the lock is loaded again: if it was on, or if
# a tunnel was connected when the mode began. There is no moment with neither.
vpn_stands_down() {
    [[ -x /usr/local/bin/shadow-vpn ]] || return 0
    /usr/local/bin/shadow-vpn tor-on || true
}
vpn_takes_over() {
    [[ -x /usr/local/bin/shadow-vpn ]] || return 0
    /usr/local/bin/shadow-vpn tor-off || true
}

# torwall_down: take the firewall away again. Only its own table goes; whatever
# other rules the machine has were never touched and are still there.
torwall_down() {
    vpn_takes_over
    nft delete table inet shadow_privacy 2> /dev/null || true
    nft delete table ip6 shadow_ipv6_block 2> /dev/null || true
    nft delete table inet anonsurf 2> /dev/null || true
    nft delete table ip6 anonsurf_v6 2> /dev/null || true
}

# torwall_configure_tor: Tor has to run as its own user, which is how the
# firewall tells Tor's connections from everything else, and it has to listen
# where the firewall sends things. Adds what is missing to torrc, each setting
# only if the file does not make it already.
#
# Returns 0 if it changed torrc, so that the caller knows to restart Tor; 1 if
# there was nothing to change; 2 if Tor refused the result, in which case
# torrc is as it was.
torwall_configure_tor() {
    local torrc=/etc/tor/torrc new add="" data
    [[ -f $torrc ]] || return 2
    has() { grep -qiE "^[[:space:]]*$1[[:space:]]" "$torrc"; }
    has User        || add+=$'User tor\n'
    has TransPort   || add+=$'TransPort 127.0.0.1:9040\n'
    has DNSPort     || add+=$'DNSPort 127.0.0.1:5353\n'
    # Names are looked up through Tor's DNS port, which answers .onion names
    # with a stand-in address (onion_range above).
    has AutomapHostsOnResolve  || add+=$'AutomapHostsOnResolve 1\n'
    # A SOCKS port for Tor Browser (shadow-torbrowser), set up the way the
    # browser sets up its own Tor: each site gets circuits of its own. A torrc
    # with no SocksPort line has Tor's default one on 9050, which naming any
    # port switches off, so that one is then named as well.
    if ! tor_listens_for_the_browser; then
        has SocksPort || add+=$'SocksPort 9050\n'
        add+="SocksPort 127.0.0.1:$TOR_BROWSER_PORT IPv6Traffic PreferIPv6 KeepAliveIsolateSOCKSAuth"$'\n'
    fi
    unset -f has
    [[ -n $add ]] || return 1

    new=$(mktemp "$torrc.XXXXXX") || return 2
    {
        cat "$torrc"
        printf '\n## Added by ShadowOS privacy mode: Tor under its own user, listening where\n'
        printf '## the mode'"'"'s firewall hands it connections and DNS queries, and where\n'
        printf '## shadow-torbrowser points Tor Browser. Harmless in any other mode.\n%s' "$add"
    } > "$new"
    if tor --verify-config -f "$new" > /dev/null 2>&1; then
        chmod --reference="$torrc" "$new" 2> /dev/null || chmod 644 "$new"
        chown --reference="$torrc" "$new" 2> /dev/null || true
        mv "$new" "$torrc"
        # A Tor that ran without a User line ran as root and left its files
        # owned by root, which Tor running as its own user refuses to use.
        if [[ $add == *"User tor"* ]]; then
            data=$(awk 'tolower($1) == "datadirectory" { d = $2 } END { print d }' "$torrc")
            data=${data:-/var/lib/tor}
            [[ -d $data && $data == /var/lib/* ]] && chown -R tor:tor "$data" 2> /dev/null || true
        fi
        return 0
    fi
    rm -f "$new"
    return 2
}

# tor_listens_for_the_wall: does torrc send Tor where the firewall expects it?
# Someone's own TransPort or DNSPort on another port would leave the redirected
# connections with nothing listening: no leak, but no network either.
tor_listens_for_the_wall() {
    local torrc=/etc/tor/torrc
    grep -qiE '^[[:space:]]*TransPort[[:space:]]+(127\.0\.0\.1:)?9040([[:space:]]|$)' "$torrc" 2> /dev/null \
        && grep -qiE '^[[:space:]]*DNSPort[[:space:]]+(127\.0\.0\.1:)?5353([[:space:]]|$)' "$torrc" 2> /dev/null
}

# tor_listens_for_the_browser: does torrc give Tor Browser its SOCKS port?
tor_listens_for_the_browser() {
    grep -qiE "^[[:space:]]*SocksPort[[:space:]]+((127\.0\.0\.1|localhost):)?$TOR_BROWSER_PORT([[:space:]]|\$)" \
        /etc/tor/torrc 2> /dev/null
}

# tor_log: what the Tor that is running now has said. Only this run of the
# service counts: a line from before a restart says nothing about now.
tor_log() {
    local run
    run=$(systemctl show -p InvocationID --value tor 2> /dev/null)
    [[ -n $run ]] || return 1
    journalctl "_SYSTEMD_INVOCATION_ID=$run" --no-pager -o cat 2> /dev/null
}

# tor_is_connected: has it finished connecting?
# The log is read to its end first: "grep -q" stops at the first match, and
# in a script with pipefail the log then counts as failed.
tor_is_connected() { grep -q "Bootstrapped 100%" <<< "$(tor_log)"; }

# tor_progress: how far it has come, as "<percent> <what it is doing>".
tor_progress() { sed -n "s/.*Bootstrapped \\([0-9]*\\)%[^:]*: \\(.*\\)/\\1 \\2/p" <<< "$(tor_log)" | tail -n 1; }

# tor_blames_the_clock: does it say that this machine has the wrong time?
# Tor cannot connect then, and in these modes no time server can be asked.
tor_blames_the_clock() { grep -q "an accurate clock to work" <<< "$(tor_log)"; }

# say_clock_is_wrong <indent>: and what to do about it.
say_clock_is_wrong() {
    echo "$1Tor says the clock of this machine is wrong. It reads $(date -u "+%Y-%m-%d %H:%M") UTC."
    echo "$1Time servers cannot be asked from here, so look at another clock and set it:"
    echo "$1  sudo date -u -s \"YYYY-MM-DD HH:MM\"   (in UTC, not in your own time zone)"
    echo "$1  sudo hwclock --systohc && sudo systemctl restart tor"
}

# ── Putting things back ─────────────────────────────────────────────────────
# A mode starts services the machine's owner may already have been running for
# reasons of their own. It may only stop the ones it started.

# started_by_mode <service>: start it, and remember if it was not running.
# SHADOWOS_BOOT (set by "shadow-mode restore") makes the start non-blocking:
# early in boot, waiting for a service that waits for the network would hang.
started_by_mode() {
    local service=$1
    mkdir -p "$MODE_STATE"
    # Not running, and not set up to run at boot either: then the mode is what
    # started it. One the owner enabled is theirs even if it is not up yet,
    # which is how things stand when a mode is put back early in boot.
    if ! systemctl is-active --quiet "$service" && ! systemctl is-enabled --quiet "$service" 2> /dev/null \
        && [[ ! -e $MODE_STATE/started-$service ]]; then
        : > "$MODE_STATE/started-$service"
    fi
    systemctl ${SHADOWOS_BOOT:+--no-block} start "$service"
}

# stop_if_started_by_mode <service>
stop_if_started_by_mode() {
    local service=$1
    [[ -e $MODE_STATE/started-$service ]] || return 0
    systemctl stop "$service" 2> /dev/null || true
    rm -f "$MODE_STATE/started-$service"
}

# ── USB ─────────────────────────────────────────────────────────────────────
# USBGuard is what restricts USB, and only while a mode has it running: it is
# not started at boot. With the image's settings (/etc/usbguard) it leaves the
# devices it finds as they are, and judges the ones that come after by
# rules.conf.

# usb_policy_now: a policy that allows the devices in use at this moment and
# nothing else. A device that is plugged in but held back is not in use, and
# is left out: "usbguard generate-policy" with no device named lists it too.
usb_policy_now() {
    local device path
    for device in /sys/bus/usb/devices/*; do
        [[ ${device##*/} != *:* && -r $device/authorized ]] || continue
        [[ $(< "$device/authorized") == 1 ]] || continue
        path=$(readlink -f "$device")
        usbguard generate-policy -d "${path#/sys}" || return 1
    done
}

# While it runs, USBGuard has the kernel hold back whatever is plugged into a
# controller (authorized_default 0) and hand it over to be judged. It leaves
# that setting behind when it stops, so that a daemon that dies does not open
# the machine. Leaving the mode is the owner's decision, though: what each
# controller was set to is written down before the daemon first starts, and
# put back once the mode has stopped it. Without that, nothing plugged in
# after the mode would work until the next boot.
usb_defaults_remember() {
    local record=$MODE_STATE/usb-authorized-default controller
    [[ -e $record ]] && return 0
    # Already running: then the settings are USBGuard's, not the machine's.
    systemctl is-active --quiet usbguard && return 0
    for controller in /sys/bus/usb/devices/usb*; do
        [[ -r $controller/authorized_default ]] || continue
        printf '%s %s\n' "${controller##*/}" "$(< "$controller/authorized_default")"
    done > "$record"
}

usb_defaults_restore() {
    local record=$MODE_STATE/usb-authorized-default controller was fresh
    # For a controller that is not on record: what the kernel gives one it has
    # just found. -1, the kernel's own default, lets wired devices in.
    fresh=$(cat /sys/module/usbcore/parameters/authorized_default 2> /dev/null || true)
    [[ $fresh == [012] ]] || fresh=1
    for controller in /sys/bus/usb/devices/usb*; do
        [[ -w $controller/authorized_default ]] || continue
        was=$(awk -v name="${controller##*/}" '$1 == name { print $2; exit }' "$record" 2> /dev/null || true)
        [[ $was == [012] ]] || was=$fresh
        echo "$was" > "$controller/authorized_default" 2> /dev/null || true
    done
}

# usb_guard_on: block USB devices that are plugged in from now on.
usb_guard_on() {
    command -v usbguard > /dev/null 2>&1 || { echo "  - USBGuard is not installed; USB devices are not restricted"; return 0; }
    [[ -d /dev/bus/usb ]] || return 0
    local rules=/etc/usbguard/rules.conf new
    mkdir -p "$MODE_STATE"
    # USBGuard's own default is to block every device, the keyboard included,
    # and an empty rule file is what its package installs. So it is never
    # started on an empty policy: one is written first that allows what is in
    # use now.
    if ! systemctl is-active --quiet usbguard && [[ ! -s $rules ]]; then
        new=$(mktemp "$rules.XXXXXX") || return 0
        if usb_policy_now > "$new" 2> /dev/null && [[ -s $new ]]; then
            chmod 600 "$new"
            mv "$new" "$rules"
            : > "$MODE_STATE/usbguard-rules-generated"
        else
            rm -f "$new"
            echo "  - USBGuard has no policy and one could not be made; left off so the keyboard keeps working"
            return 0
        fi
    fi
    usb_defaults_remember
    started_by_mode usbguard 2> /dev/null || { echo "  - USBGuard did not start; USB devices are not restricted"; return 0; }
    echo "  ✓ USBGuard: devices plugged in from now on are blocked"
}

# usb_guard_off: undo usb_guard_on, and only what it did. A USBGuard the
# owner runs for themselves is left running, with the machine as it has it.
usb_guard_off() {
    local device held=0
    if [[ -e $MODE_STATE/started-usbguard ]]; then
        stop_if_started_by_mode usbguard
        usb_defaults_restore
        echo "  ✓ USBGuard stopped: USB devices are no longer restricted"
        # What was blocked is not let in behind the owner's back because the
        # mode ended: it would start working at the moment nobody is looking.
        for device in /sys/bus/usb/devices/*; do
            [[ ${device##*/} != *:* && -r $device/authorized ]] || continue
            if [[ $(< "$device/authorized") == 0 ]]; then held=$((held + 1)); fi
        done
        if (( held == 1 )); then
            echo "  - 1 USB device that was blocked stays off until it is plugged in again"
        elif (( held > 1 )); then
            echo "  - $held USB devices that were blocked stay off until they are plugged in again"
        fi
    fi
    rm -f "$MODE_STATE/usb-authorized-default"
    if [[ -e $MODE_STATE/usbguard-rules-generated ]]; then
        # The policy named the devices of that moment. Empty again, so the next
        # time lists what is connected then.
        : > /etc/usbguard/rules.conf
        rm -f "$MODE_STATE/usbguard-rules-generated"
    fi
}
