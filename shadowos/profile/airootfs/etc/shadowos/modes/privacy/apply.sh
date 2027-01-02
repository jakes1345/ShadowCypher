#!/usr/bin/env bash
# privacy — every connection goes through Tor or does not leave the machine.
# Also: MAC addresses randomized, browsers sandboxed, nothing announced on
# the local network, new USB devices blocked.
set -e
# shellcheck source=/dev/null
source /etc/shadowos/modes/_torwall.sh
# shellcheck source=/dev/null
source /etc/shadowos/modes/_browsers.sh

# Set by "shadow-mode restore", which runs this before the network is up.
boot=${SHADOWOS_BOOT:-}

# ── 1. The firewall, before anything else ────────────────────────────────────
# From this line on nothing leaves except through Tor, the rest of this script
# included. Connections that were open are cut off, not left to finish.
if torwall_up; then
    echo "  ✓ Firewall: only Tor may leave this machine"
else
    echo "  ✗ The Tor firewall could not be loaded. Is tor installed, and does it run as its own user?"
    echo "    All network traffic is blocked rather than left open."
    echo "    To get the network back: shadow-mode normal"
    exit 1
fi

# ── 2. Tor ───────────────────────────────────────────────────────────────────
# On a live system Tor waits until somebody has said how it is to connect. Its
# settings are made ready here all the same.
waits=${SHADOWOS_TOR_WAITS:-}
tor_was_running=0
systemctl is-active --quiet tor && tor_was_running=1
torrc=0
torwall_configure_tor || torrc=$?
case $torrc in
    0)  echo "  ✓ /etc/tor/torrc: Tor now listens where the firewall sends connections" ;;
    2)  echo "  ✗ Tor does not accept the settings this mode needs in /etc/tor/torrc."
        echo "    Nothing leaves this machine. See: tor --verify-config"
        echo "    To get the network back: shadow-mode normal"
        exit 1 ;;
esac
if ! tor_listens_for_the_wall; then
    echo "  ! /etc/tor/torrc sets a TransPort or DNSPort of its own. The firewall hands"
    echo "    connections to 127.0.0.1:9040 and DNS to 127.0.0.1:5353; with Tor listening"
    echo "    elsewhere nothing will get out. Nothing leaks either."
fi
if [[ -n $waits ]]; then
    echo "  ✓ Tor waits: it connects when you have said how (the guide, or shadow-connect)"
elif (( torrc == 0 && tor_was_running )); then
    systemctl ${boot:+--no-block} restart tor || tor_failed=1
else
    started_by_mode tor || tor_failed=1
fi
if [[ -n ${tor_failed:-} ]]; then
    echo "  ✗ Tor did not start. Nothing leaves this machine until it does."
    echo "    See: systemctl status tor      To get the network back: shadow-mode normal"
    exit 1
fi
# Bridges are a setting of Tor's, not of the mode: they hold in every mode.
bridges=$(/usr/local/bin/shadow-bridges state 2> /dev/null || true)
if [[ -n $bridges && $bridges != off ]]; then
    echo "  ✓ Tor reaches its network through $bridges"
fi

# ── 3. The rest ──────────────────────────────────────────────────────────────
if [[ -z $boot ]]; then
    # A new MAC address on every interface. Not at boot: the interfaces are
    # not up yet, and NetworkManager gives each a new one as it connects it
    # (/etc/NetworkManager/conf.d/privacy.conf).
    for iface in /sys/class/net/*; do
        iface=$(basename "$iface")
        [[ "$iface" == "lo" ]] && continue
        [[ -d "/sys/class/net/$iface/device" ]] || continue
        ip link set "$iface" down 2>/dev/null || true
        macchanger -r "$iface" >/dev/null 2>&1 || true
        ip link set "$iface" up 2>/dev/null || true
    done
    echo "  ✓ MAC addresses randomized"
fi

# Browsers opened from now on run in a sandbox, however they are opened.
browsers_sandboxed

# Stop services that announce this machine on the local network.
for svc in avahi-daemon cups cups-browsed; do
    systemctl stop "$svc" 2>/dev/null || true
done

# Not at the start of a live system: see live_start in shadow-mode.
[[ -n ${SHADOWOS_LIVE_START:-} ]] || usb_guard_on

# ── 4. Say what is true ──────────────────────────────────────────────────────
[[ -n $boot ]] && exit 0
if [[ -n $waits ]]; then
    echo "  ✓ Privacy mode active: nothing leaves this machine until you have said how to connect"
    exit 0
fi

# Tor needs a moment to build its first circuits. Until it has, the firewall
# keeps everything in, so there is no leak in waiting; only no network yet.
printf '  … waiting for Tor to connect'
connected=0
for _ in $(seq 1 45); do
    if tor_is_connected; then
        connected=1
        break
    fi
    printf '.'
    sleep 1
done
echo
if (( connected )); then
    echo "  ✓ Tor is connected. Everything now goes through it."
    echo "    For the web: Tor Browser (Super+Shift+B, or shadow-torbrowser)"
else
    echo "  ! Tor has not connected yet. Nothing leaves this machine until it does."
    echo "    Watch it: journalctl -fu tor      Give up: shadow-mode normal"
    if tor_blames_the_clock; then
        say_clock_is_wrong "    "
    elif [[ -z $bridges || $bridges == off ]]; then
        echo "    If this network blocks Tor, bridges may get through: shadow-bridges builtin"
    else
        echo "    Bridges take longer. If these are blocked too, get your own: shadow-bridges --help"
    fi
fi
echo "  ✓ Privacy mode active"
