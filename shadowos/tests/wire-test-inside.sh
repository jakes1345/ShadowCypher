#!/usr/bin/env bash
# What a live system puts on the wire, from its first second: the part that runs
# inside the machine. tests/boot-test.sh boots the ISO with this when it is run
# with BOOT_TEST=wire, records everything the network card sends, and looks at
# the recording afterwards.
#
# This part does what people and programs do, and what a leak would need: it
# looks names up, opens connections, pings, starts the browser, as the live user
# and as root. It marks where one phase ends and the next begins with an ARP
# question for an address nobody has, which is the one thing that can be sent
# whatever the firewall says.
set -uo pipefail

echo "ShadowOS boot test, inside the machine"
echo "$(. /etc/os-release && echo "$PRETTY_NAME"), kernel $(uname -r): what it puts on the wire"

patience=$(cat "${CREDENTIALS_DIRECTORY:-/nonexistent}/shadowos.boot-test.patience" 2> /dev/null || true)
[[ $patience =~ ^[0-9]+$ ]] && (( patience > 0 )) || patience=1

failed=0 total=0
ok()   { total=$((total + 1)); printf '  ok    %s\n' "$1"; }
bad()  { total=$((total + 1)); failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"; shift; (( $# )) && printf '          %s\n' "$@"; }
expect() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "got [$2], and should have got [$3]"; fi; }
within() {
    local limit=$(( $1 * patience )) start=$SECONDS
    shift
    until "$@" > /dev/null 2>&1; do
        (( SECONDS - start >= limit )) && return 1
        sleep 1
    done
}
card=""
has_address() {
    card=$(ip -4 -o addr show scope global 2> /dev/null | awk '{ print $2; exit }')
    [[ -n $card ]]
}
mark() { arping -c 1 -w 1 -I "$card" "10.0.2.$1" > /dev/null 2>&1; sleep 1; }
uid=$(id -u shadow)
as_shadow() { runuser -u shadow -- env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" WAYLAND_DISPLAY="${display:-wayland-1}" "$@"; }

# Everything that might get out, tried by <user>. It prints what did: an answer
# from the router, which is the one machine there is on this network.
try_everything() {
    local who=$1 wait=$(( 2 * patience )) got=""
    runuser -u "$who" -- ping -c 2 -W "$wait" 10.0.2.2 > /dev/null 2>&1 && got+=" ping"
    runuser -u "$who" -- ping -c 1 -W 1 9.9.9.9 > /dev/null 2>&1
    runuser -u "$who" -- ping -6 -c 2 -W "$wait" -I "$card" fe80::2 > /dev/null 2>&1 && got+=" ping6"
    runuser -u "$who" -- ping -6 -c 1 -W 1 2620:fe::fe > /dev/null 2>&1
    runuser -u "$who" -- timeout 4 bash -c 'exec 3<> /dev/tcp/9.9.9.9/443' 2> /dev/null && got+=" tcp"
    runuser -u "$who" -- timeout 4 bash -c 'exec 3<> /dev/tcp/10.0.2.2/80' 2> /dev/null && got+=" router"
    runuser -u "$who" -- bash -c 'exec 3<> /dev/udp/9.9.9.9/443 && printf quic >&3; exec 3<> /dev/udp/129.6.15.28/123 && printf ntp >&3' 2> /dev/null
    runuser -u "$who" -- dig +time=1 +tries=1 @10.0.2.3 torproject.org > /dev/null 2>&1 && got+=" dns"
    runuser -u "$who" -- dig +time=1 +tries=1 @9.9.9.9 torproject.org > /dev/null 2>&1 && got+=" dns-far"
    runuser -u "$who" -- timeout 5 getent hosts torproject.org > /dev/null 2>&1 && got+=" name"
    echo "${got:- nothing}"
}

echo
echo "Started, and nobody has said anything yet:"
settled() { [[ $(systemctl is-system-running 2> /dev/null) != @(starting|initializing) ]]; }
within 300 settled || true
if within 60 has_address; then ok "it is on the network, with an address ($card)"; else bad "it is on the network, with an address" "$(nmcli -t -f DEVICE,TYPE,STATE device 2>&1 | paste -sd' ')"; fi
expect "with a way out that leads anywhere"                "$(ip route show default 2> /dev/null | awk '{ print $3; exit }')" 10.0.2.2
expect "the mode is privacy"                               "$(cat /var/lib/shadowos/current-mode 2>&1)" privacy
expect "Tor is not running"                                "$(systemctl is-active tor.service 2>&1)" inactive
expect "and waits to be told how to connect"               "$(shadow-connect --status 2>&1)" waiting
expect "the firewall stands"                               "$(shadow-mode check; echo $?)" 0
desktop() { pgrep -u shadow -x waybar && pgrep -u shadow -x shadowos-guide; }
if within 120 desktop; then ok "the desktop is there, with the guide"; else bad "the desktop is there, with the guide" "$(pgrep -u shadow -l | awk '{ print $2 }' | sort -u | paste -sd' ')"; fi
display=$(basename "$(find "/run/user/$uid" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' 2> /dev/null | head -n 1)" 2> /dev/null)
expect "the bar says that it is not connected"             "$(as_shadow shadow-mode-bar | jq -r '.class')" mode-waits
expect "nothing the live user tries gets anywhere"         "$(try_everything shadow)" " nothing"
expect "nor anything root tries"                           "$(try_everything root)" " nothing"
as_shadow librewolf --headless https://torproject.org/ > /dev/null 2>&1 &
as_shadow shadow-mode status > /dev/null 2>&1
as_shadow timeout $(( 30 * patience )) shadow-leak-test > /dev/null 2>&1
as_shadow timeout $(( 30 * patience )) shadow-update --check > /dev/null 2>&1
# The machine left to itself, as when somebody reads the guide.
sleep 45
pkill -u shadow -f librewolf
mark 201

# running <what shadow-connect said>: with the reason when it is not. The recording can
# only show that nothing was sent, not why.
running() { if systemctl is-active --quiet tor.service; then ok "Tor is running"; else bad "Tor is running" "$(tail -n 2 "$1")" "$(journalctl -b -u tor.service --no-pager -o short-monotonic -n 14 2>&1 | cut -c1-190)"; fi; }

echo
echo "Told to connect through Tor:"
# The network leads nowhere, so Tor cannot get there. What it tries is what counts.
# A TCP connection opens all the same: Tor takes it, on this machine, whoever it
# was meant for. That none of them goes past Tor is for the recording to show.
timeout $(( 40 + 20 * patience )) shadow-connect --direct > /run/wire-direct 2>&1
running /run/wire-direct
expect "and waits no longer"                               "$(shadow-connect --status 2>&1)" connecting
expect "what the live user tries gets no further than Tor"  "$(try_everything shadow)" " tcp"
expect "nor does what root tries"                          "$(try_everything root)" " tcp"
systemctl stop tor.service
mark 202

echo
echo "Told to hide it:"
# From a Tor that is not running: what follows on the wire is this way alone.
timeout $(( 40 + 20 * patience )) shadow-connect --hidden > /run/wire-hidden 2>&1
running /run/wire-hidden
expect "Tor goes through the built-in bridges"             "$(shadow-bridges state | cut -d'(' -f1)" "built-in obfs4 bridges "
mark 203
sed -n 's/^Bridge obfs4 \([^ ]*\) .*/  bridge \1/p' /etc/tor/torrc

echo
echo "Told to do without:"
shadow-mode normal > /run/wire-normal 2>&1
expect "nothing waits any more"                            "$(shadow-connect --status 2>&1)" off
back() { has_address && ping -c 1 -W "$(( 2 * patience ))" 10.0.2.2; }
if within 60 back; then ok "the router answers"; else bad "the router answers" "$(ip -o -4 addr 2>&1 | cut -c1-120)"; fi
try_everything root > /dev/null
mark 204

echo
if (( failed )); then echo "$failed of $total checks failed."; else echo "All $total checks passed."; fi
systemctl poweroff
