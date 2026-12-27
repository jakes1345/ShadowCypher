#!/usr/bin/env bash
# Switches Wi-Fi Direct off in the running wpa_supplicant, before the first
# scan. shadowos.conf, next to this, says what it is and what it gives away.
#
#   shadowos-no-pairing.sh <adapter>   udev, as an adapter appears
#   shadowos-no-pairing.sh             wpa_supplicant.service, once it runs, for
#                                      the adapters that are there already
#
# wpa_supplicant has one switch for all adapters, and keeps to it until it is
# started again. But it takes the order only while it holds an adapter that
# could pair. So it is lent the adapter for a moment, told, and the adapter is
# taken back. NetworkManager learns of an adapter when udev is done with it,
# which is after this, so by the time anything can ask for a scan the switch is
# off. (Lending it sends nothing: without a network to look for there is no
# scan.)
set -u
export PATH=/usr/bin

sockets=/run/wpa_supplicant
global=/run/wpa_supplicant-global.sock
switched_off=/run/shadowos-wifi-no-pairing

# Not running yet: when it starts it runs this itself.
[[ -S $global ]] || exit 0
# Which wpa_supplicant was told. One that was started since has a new socket.
this_one=$(stat -c '%i %Z' "$global")
[[ $(cat "$switched_off" 2> /dev/null) == "$this_one" ]] && exit 0

if (( $# )); then
    adapters=("$1")
else
    adapters=()
    for phy in /sys/class/net/*/phy80211; do
        [[ -e $phy ]] || continue
        adapter=${phy%/phy80211}
        # Its name is not settled before udev is done with it.
        udevadm wait --timeout=5 "$adapter" 2> /dev/null && adapters+=("${adapter##*/}")
    done
fi

for adapter in "${adapters[@]}"; do
    # Only one that is there to join networks. An access point or a monitor
    # somebody has set up would be turned into something else.
    grep -qw 'type managed' <<< "$(iw dev "$adapter" info 2> /dev/null)" || continue
    lent=$(wpa_cli -g "$global" interface_add "$adapter" "" nl80211 2> /dev/null)
    told=$(wpa_cli -p "$sockets" -i "$adapter" p2p_set disabled 1 2> /dev/null)
    [[ $lent == OK ]] && wpa_cli -g "$global" interface_remove "$adapter" > /dev/null 2>&1
    if [[ $told == OK ]]; then
        echo "$this_one" > "$switched_off"
        break
    fi
    # FAIL: this one cannot pair, and there is nothing to switch off for it.
done
exit 0
