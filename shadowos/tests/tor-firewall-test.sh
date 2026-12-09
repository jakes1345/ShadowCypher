#!/usr/bin/env bash
# What do the privacy and ghost modes let out of the machine?
#
#   sudo shadowos/tests/tor-firewall-test.sh [rules.nft]
#
# The answer is measured, not read off the rules. Two network namespaces are
# set up: "box" is the ShadowOS machine, "net" is its router and everything
# behind it. The rules are loaded in box exactly as privacy mode loads them,
# programs in box then try to get out in every way a real one might, and a
# counter in net records each packet that arrives there. Nothing on the
# machine running the test is touched outside those two namespaces.
#
# Tor is played by two listeners that run as the "tor" user, on the ports
# privacy mode gives Tor's TransPort and DNSPort, so the test needs neither a
# Tor network nor the internet.
#
# Needs root, and: ip, nft, socat, setpriv, ping.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RULES=${1:-$here/../profile/airootfs/etc/shadowos/modes/privacy/tor.nft}
# The firewall the ISO has loaded from boot. The mode's table is added to it.
BASE=$here/../profile/airootfs/etc/nftables.conf
# "shadow-mode check" is how the bar and "shadow-mode status" find out whether
# the firewall holds. It is tested here against the real thing.
SWITCH=$here/../profile/airootfs/usr/local/bin/shadow-mode
# The rules privacy mode falls back to when it cannot load the Tor ones.
TORWALL=$here/../profile/airootfs/etc/shadowos/modes/_torwall.sh

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo $0" >&2; exit 2; }
[[ -f $RULES ]] || { echo "No such rules file: $RULES" >&2; exit 2; }
for tool in ip nft socat setpriv ping; do
    command -v "$tool" > /dev/null || { echo "Missing: $tool" >&2; exit 2; }
done

BOX="sbox$$" NET="snet$$"
TOR_UID=4301        # stands in for the tor user
USER_UID=4302       # an ordinary user
WORLD=203.0.113.10  # an address "on the internet"
WORLD6=2001:db8::10
ROUTER=10.77.0.1    # the LAN side of the router
ONIONS=127.192.0.0/10  # where Tor's stand-in addresses for .onion names are
ONION=127.192.44.7     # one of them
work="$(mktemp -d)"
chmod 755 "$work"

cleanup() {
    local ns
    exec 9>&- 2> /dev/null
    for ns in "$BOX" "$NET"; do
        ip netns pids "$ns" 2> /dev/null | xargs -r kill -9 2> /dev/null
        ip netns del "$ns" 2> /dev/null
    done
    rm -rf "$work"
}
trap cleanup EXIT

box() { ip netns exec "$BOX" "$@"; }
net() { ip netns exec "$NET" "$@"; }
# as <uid> <command...>: run in box as that user, with no privileges at all.
as() { local uid=$1; shift; box setpriv --reuid="$uid" --regid="$uid" --clear-groups "$@"; }

# ── The two machines ────────────────────────────────────────────────────────
ip netns add "$BOX" && ip netns add "$NET" || exit 2
ip link add vbox netns "$BOX" type veth peer name vnet netns "$NET"
box ip link set lo up
net ip link set lo up
box ip addr add 10.77.0.2/24 dev vbox
# No router solicitations and no duplicate-address probes from box: they go out
# by themselves for the first ten seconds of a link and would be counted against
# whichever check happens to be running.
for quiet in router_solicitations dad_transmits accept_ra; do
    box bash -c "echo 0 > /proc/sys/net/ipv6/conf/vbox/$quiet" 2> /dev/null || true
done
have_ipv6=1
box ip -6 addr add fd77::2/64 dev vbox nodad 2> /dev/null || have_ipv6=0
box ip link set vbox up
net ip addr add "$ROUTER/24" dev vnet
(( have_ipv6 )) && net ip -6 addr add fd77::1/64 dev vnet nodad
net ip link set vnet up
net ip addr add "$WORLD/32" dev lo
(( have_ipv6 )) && net ip -6 addr add "$WORLD6/128" dev lo nodad
box ip route add default via "$ROUTER"
(( have_ipv6 )) && box ip -6 route add default via fd77::1

# Every packet that reaches net from box is recorded here.
net nft -f - << 'EOF' || exit 2
table inet sniff {
    set seen { typeof meta l4proto . th dport; flags dynamic; size 1024; }
    counter other { }
    chain pre {
        type filter hook prerouting priority raw; policy accept;
        iifname "vnet" meta l4proto { tcp, udp } add @seen { meta l4proto . th dport }
        iifname "vnet" meta l4proto != { tcp, udp } counter name other
    }
}
EOF
# What net has received since the last forget: "tcp/80 udp/53 other" style.
arrived() {
    local out
    out=$(net nft list set inet sniff seen | grep -oE '(tcp|udp) \. [0-9]+' | sed 's/ \. /\//' | sort | paste -sd' ')
    if net nft list counter inet sniff other | grep -qE 'packets [1-9]'; then
        out="${out:+$out }other"
    fi
    echo "$out"
}
forget() { net nft flush set inet sniff seen; net nft reset counter inet sniff other > /dev/null; }

# Servers on the internet side. Each says who it is.
# serve <command...>: start a stand-in server and remember it.
servers=()
serve() { "$@" 2> "$work/server.${#servers[@]}.err" & servers+=("$!"); }
serve net socat TCP4-LISTEN:80,fork,reuseaddr SYSTEM:'echo internet'
serve net socat TCP4-LISTEN:9001,fork,reuseaddr SYSTEM:'echo relay'
serve net socat UDP4-LISTEN:53,bind="$WORLD",fork,reuseaddr SYSTEM:'read -r q; echo internet-dns'
# ipv6only: without it this server takes IPv4 connections to port 80 as well,
# and whichever of the two starts first gets the port.
(( have_ipv6 )) && serve net socat TCP6-LISTEN:80,ipv6only=1,fork,reuseaddr SYSTEM:'echo internet6'
serve net socat -u TCP4-LISTEN:8080,reuseaddr OPEN:"$work/stream",creat,append

# Tor's two ports, run as the tor user, and a service on the machine itself.
serve as "$TOR_UID" socat TCP4-LISTEN:9040,bind=127.0.0.1,fork,reuseaddr SYSTEM:'echo tor-transport'
serve as "$TOR_UID" socat UDP4-LISTEN:5353,bind=127.0.0.1,fork,reuseaddr SYSTEM:'read -r q; echo tor-dns'
serve box socat TCP4-LISTEN:22,fork,reuseaddr SYSTEM:'echo sshd'
sleep 0.5
# A server that did not start would show up below as a firewall failure.
for i in "${!servers[@]}"; do
    kill -0 "${servers[i]}" 2> /dev/null && continue
    echo "A stand-in server did not start: $(head -c 300 "$work/server.$i.err")" >&2
    exit 2
done
# A new IPv6 link also reports its multicast groups, which cannot be switched
# off. Start once a full second has passed with nothing arriving.
settled=0
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    forget
    sleep 1
    if [[ -z $(arrived) ]]; then settled=1; break; fi
done
(( settled )) || { echo "The test network keeps sending by itself: [$(arrived)]" >&2; exit 2; }

# ── Probes ──────────────────────────────────────────────────────────────────
# Each prints the first line the far end sent back, or nothing.
tcp() { as "$1" timeout 4 bash -c 'exec 3<>"/dev/tcp/$0/$1" && IFS= read -r -t 3 l <&3 && echo "$l"' "$2" "$3" 2> /dev/null; }
# A datagram has to be taken in one read: bash reads a socket a byte at a time
# and would throw the rest of the reply away.
udp() { as "$1" timeout 4 bash -c 'exec 3<>"/dev/udp/$0/$1" && echo hello >&3 && timeout 2 dd bs=512 count=1 <&3 2> /dev/null' "$2" "$3" 2> /dev/null; }
echo_request() { as "$1" ping -c 1 -W 1 "$2" > /dev/null 2>&1 && echo pong; }
# How a connection ends for the program that made it: "refused" if it is turned
# down at once, nothing if it connects or is left to time out.
refusal() {
    local said
    said=$(as "$1" env LC_ALL=C timeout 3 bash -c 'exec 3<>"/dev/tcp/$0/$1"' "$2" "$3" 2>&1)
    [[ $said == *"Connection refused"* ]] && echo refused
}
# What "shadow-mode check" concludes when that user runs it.
verdict() { if as "$1" bash "$SWITCH" check; then echo closed; else echo open; fi; }

failed=0 total=0
# check <what> <reply the program got> <reply it should get> <what may have reached net>
check() {
    local what=$1 got=$2 want=$3 allowed=$4 reached
    reached=$(arrived)
    total=$((total + 1))
    if [[ $got == "$want" && $reached == "$allowed" ]]; then
        printf '  ok    %s\n' "$what"
    else
        failed=$((failed + 1))
        printf '  FAIL  %s\n' "$what"
        [[ $got == "$want" ]] || printf '          the program got "%s", expected "%s"\n' "$got" "$want"
        [[ $reached == "$allowed" ]] || printf '          reached the network: [%s], allowed: [%s]\n' "$reached" "$allowed"
    fi
    forget
}

# The base firewall first, as on a booted system. It also means connections
# are tracked from the start, which is what lets an open one survive a careless
# "established" rule.
box nft -f "$BASE" || { echo "nft does not accept $BASE" >&2; exit 2; }

echo "Before the mode is switched on (the base firewall only):"
forget
check "a program reaches the internet directly" "$(tcp $USER_UID $WORLD 80)" internet "tcp/80"
check "shadow-mode check sees that the machine is open"  "$(verdict $USER_UID)"         open "udp/9"

# A connection that is already open when the mode is switched on.
mkfifo "$work/keep"
as "$USER_UID" bash -c 'exec 3<>"/dev/tcp/$0/8080" && echo before >&3 && while IFS= read -r line; do echo "$line" >&3; done < "$1"' \
    "$WORLD" "$work/keep" 2> /dev/null &
exec 9> "$work/keep"
sleep 0.5
forget

echo
echo "With $RULES loaded:"
if ! box nft -D tor_uid="$TOR_UID" -D onion_net="$ONIONS" -f "$RULES"; then
    echo "  FAIL  nft does not accept the rules"
    exit 1
fi
forget

echo after >&9
sleep 1
total=$((total + 1))
if grep -qx after "$work/stream" 2> /dev/null || [[ -n $(arrived) ]]; then
    failed=$((failed + 1))
    echo "  FAIL  a connection opened before the switch keeps talking to the internet: [$(arrived)]"
else
    echo "  ok    a connection opened before the switch is cut off"
fi
forget

check "TCP to the internet goes to Tor"                 "$(tcp $USER_UID $WORLD 80)"     tor-transport ""
check "TCP to the internet from root goes to Tor"       "$(tcp 0 $WORLD 80)"             tor-transport ""
check "TCP to another port goes to Tor"                 "$(tcp $USER_UID $WORLD 9001)"   tor-transport ""
check "a .onion site's stand-in address goes to Tor"    "$(tcp $USER_UID $ONION 80)"     tor-transport ""
# Tor cannot reach these and turns them away, and the Tor in Arch (0.4.9.17)
# falls over if such a connection is the first it is handed. The resolver asks
# the router over TCP as soon as Tor is slow to answer, so that happened.
check "TCP to the router is refused, not handed to Tor" "$(refusal $USER_UID $ROUTER 80)" refused ""
check "the same from root"                              "$(refusal 0 $ROUTER 80)"        refused ""
check "DNS over TCP to the router is refused"           "$(refusal $USER_UID $ROUTER 53)" refused ""
for lan in 10.200.3.4 172.16.5.5 192.168.1.1 100.64.0.1 169.254.169.254; do
    check "TCP to $lan is refused, not handed to Tor"   "$(refusal $USER_UID $lan 80)"   refused ""
done
check "DNS to a resolver on the internet goes to Tor"   "$(udp $USER_UID $WORLD 53)"     tor-dns ""
check "DNS to the router goes to Tor"                   "$(udp $USER_UID $ROUTER 53)"    tor-dns ""
check "DNS to a resolver on this machine goes to Tor"   "$(udp $USER_UID 127.0.0.1 53)"  tor-dns ""
check "DNS to 127.0.0.53 (systemd-resolved) goes to Tor" "$(udp $USER_UID 127.0.0.53 53)" tor-dns ""
check "DNS from root goes to Tor"                       "$(udp 0 $WORLD 53)"             tor-dns ""
check "other UDP (QUIC, NTP, WebRTC) does not leave"    "$(udp $USER_UID $WORLD 443)"    "" ""
check "UDP from root does not leave"                    "$(udp 0 $WORLD 123)"            "" ""
check "ping does not leave"                             "$(echo_request $USER_UID $WORLD)" "" ""
check "ping from root does not leave"                   "$(echo_request 0 $WORLD)"       "" ""
if (( have_ipv6 )); then
    check "IPv6 TCP does not leave"                     "$(tcp $USER_UID $WORLD6 80)"    "" ""
    check "IPv6 ping does not leave"                    "$(echo_request 0 $WORLD6)"      "" ""
else
    echo "  skip  IPv6: this kernel has none, so its two checks did not run"
fi
check "services on this machine stay reachable locally" "$(tcp $USER_UID 127.0.0.1 22)"  sshd ""
check "Tor itself reaches its relays"                   "$(tcp $TOR_UID $WORLD 9001)"    relay "tcp/9001"
check "Tor itself sends no UDP"                         "$(udp $TOR_UID $WORLD 53)"      "" ""
check "shadow-mode check sees that the firewall holds"   "$(verdict $USER_UID)"         closed ""
check "shadow-mode check, run by root, agrees"           "$(verdict 0)"                 closed ""

# DHCP renewals, or the machine drops off the network when its lease runs out.
box socat -u - UDP4-SENDTO:"$ROUTER":67,sourceport=68 <<< renew 2> /dev/null
sleep 0.3
check "DHCP can renew the lease"                        ""                                 "" "udp/67"

# From the outside in.
got=$(net timeout 3 bash -c 'exec 3<>/dev/tcp/10.77.0.2/22 && IFS= read -r -t 2 l <&3 && echo "$l"' 2> /dev/null)
net nft reset counters > /dev/null; forget
check "nothing on the network can connect to this machine" "$got" "" ""
got=$(net ping -c 1 -W 1 10.77.0.2 > /dev/null 2>&1 && echo pong)
forget
check "this machine does not answer ping"                 "$got" "" ""

# The stand-in range is torrc's to name. The firewall is loaded with whatever
# onion_range reads from there.
echo
echo "With a torrc that names another range for .onion stand-ins:"
echo 'VirtualAddrNetworkIPv4 10.192.0.0/10' > "$work/torrc"
range=$(source "$TORWALL" && onion_range "$work/torrc")
if ! box nft -D tor_uid="$TOR_UID" -D onion_net="$range" -f "$RULES"; then
    echo "  FAIL  nft does not accept the rules with the range \"$range\""
    exit 1
fi
forget
check "an address in that range goes to Tor"            "$(tcp $USER_UID 10.192.3.4 80)" tor-transport ""
check "the rest of 10.0.0.0/8 is still refused"         "$(refusal $USER_UID $ROUTER 80)" refused ""
check "a torrc that names none means Tor's default"     "$(source "$TORWALL" && onion_range /dev/null)" "$ONIONS" ""

echo
echo "After the rules are removed again:"
box nft delete table inet shadow_privacy
forget
check "the machine is open again"                       "$(tcp $USER_UID $WORLD 80)"     internet "tcp/80"
check "shadow-mode check sees that it is"                "$(verdict $USER_UID)"         open "udp/9"

echo
echo "With the emergency rules (what privacy mode loads if the Tor rules fail):"
if ! sed -n "/^    nft -f - << 'EOF'\$/,/^EOF\$/p" "$TORWALL" | sed '1d;$d' | box nft -f -; then
    echo "  FAIL  nft does not accept the emergency rules"
    exit 1
fi
forget
check "TCP does not leave"                               "$(tcp $USER_UID $WORLD 80)"     "" ""
check "DNS does not leave"                               "$(udp $USER_UID $WORLD 53)"     "" ""
check "not even as the tor user"                         "$(tcp $TOR_UID $WORLD 9001)"    "" ""
check "ping does not leave"                              "$(echo_request 0 $WORLD)"       "" ""
check "services on this machine stay reachable locally" "$(tcp $USER_UID 127.0.0.1 22)"  sshd ""
check "shadow-mode check sees that nothing leaves"       "$(verdict $USER_UID)"         closed ""

echo
if (( failed )); then
    echo "$failed of $total checks failed."
    exit 1
fi
echo "All $total checks passed."
