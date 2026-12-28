#!/usr/bin/env bash
# Finishes a join to a Wi-Fi network that wpa_supplicant has lost track of.
# shadowos-wifi-rejoin.service keeps this running next to NetworkManager.
#
# NetworkManager has wpa_supplicant scan as a connection ends, only to have a
# list of what is around. For the next connection the adapter then gets a new
# hardware address, and goes down and up for it. If it goes down just before
# that scan begins, the scan is dropped, but not the note that the next result
# is only for the list. The next result is the one of the join: the network is
# in it, wpa_supplicant puts it on the list and does nothing more, and
# NetworkManager waits for 25 seconds, then says that the network was not
# found. This is so in wpa_supplicant 2.12 (wpas_trigger_scan_cb leaves
# scan_res_handler set). ShadowOS makes up an address for every connection, so
# it can happen whenever one network is left for another.
#
# What it looks like from outside: the join's scan is over, and wpa_supplicant
# is back at doing nothing, while NetworkManager still waits for it. Told to
# carry on, it joins from the result it has.
set -u
export PATH=/usr/bin LC_ALL=C

supplicant=fi.w1.wpa_supplicant1

get() { # adapter's object, property
    busctl --json=short get-property "$supplicant" "$1" "$supplicant.Interface" "$2" 2> /dev/null |
        sed -n 's/^.*"data":"\([^"]*\)".*$/\1/p'
}

carry_on() { # adapter's object
    local adapter
    # NetworkManager ends a join by itself as well, which looks the same for a
    # moment.
    sleep 0.5
    [[ $(get "$1" State) == @(disconnected|inactive) ]] || return
    adapter=$(get "$1" Ifname)
    # 50: it is waiting for wpa_supplicant to join the network.
    [[ $(nmcli -g GENERAL.STATE device show "$adapter" 2> /dev/null) == 50\ * ]] || return
    busctl call "$supplicant" "$1" "$supplicant.Interface" Reassociate > /dev/null &&
        echo "$adapter: the join was left waiting, wpa_supplicant is told to carry on"
}

declare -A was
while read -r object signal what; do
    [[ $signal == org.freedesktop.DBus.Properties.PropertiesChanged ]] || continue
    [[ $what =~ \'State\':\ \<\'([a-z0-9_]+)\'\> ]] || continue
    object=${object%:} state=${BASH_REMATCH[1]}
    [[ ${was[$object]:-} == scanning && $state == @(disconnected|inactive) ]] && carry_on "$object"
    was[$object]=$state
done < <(exec gdbus monitor --system --dest "$supplicant")
echo "the message bus is gone" >&2
exit 1
