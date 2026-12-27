#!/usr/bin/env bash
# Switches Wi-Fi Direct off in wpa_supplicant, which runs this as it starts
# (wpa_supplicant.service.d/shadowos.conf). shadowos.conf, next to this, says
# what it is and what it gives away.
#
# wpa_supplicant has one switch for all adapters, and keeps to it until it is
# started again. But it takes the order only while it holds an adapter that
# could pair, and there may be none yet, or one that cannot. Waiting for one
# to be plugged in is too late: NetworkManager has it as soon as anything else
# does, and its first scan goes out with the ID. So wpa_supplicant is handed
# an adapter that the kernel makes up, told, and the adapter goes again. All of
# that is over before NetworkManager is started, and nothing is sent.
set -u
export PATH=/usr/bin

sockets=/run/wpa_supplicant
global=/run/wpa_supplicant-global.sock
simulated=/sys/devices/virtual/mac80211_hwsim

borrowed=no
if [[ ! -d $simulated ]]; then
    # One radio, of the kind that pairs without a device of its own for it:
    # that device would be set up from shadowos.conf, with nothing to switch.
    modprobe mac80211_hwsim radios=1 support_p2p_device=0 && borrowed=yes
fi

told=""
for adapter in "$simulated"/*/net/*; do
    [[ -e $adapter ]] || continue
    # Its name is not settled before udev is done with it.
    udevadm wait --timeout=10 "$adapter"
    adapter=${adapter##*/}
    wpa_cli -g "$global" interface_add "$adapter" "" nl80211 > /dev/null
    told=$(wpa_cli -p "$sockets" -i "$adapter" p2p_set disabled 1)
    wpa_cli -g "$global" interface_remove "$adapter" > /dev/null
    [[ $told == OK ]] && break
done
[[ $borrowed == yes ]] && rmmod mac80211_hwsim

if [[ $told == OK ]]; then
    echo "Wi-Fi Direct is switched off"
    exit 0
fi
echo "Wi-Fi Direct could not be switched off: scans may carry an ID (${told:-no simulated adapter})" >&2
exit 1
