#!/usr/bin/env bash
# What does a machine behind shadow-vpn let out?
#
#   sudo shadowos/tests/shadow-vpn-test.sh
#
# The answer is measured, not read off the rules. Two network namespaces are
# set up: "box" is the ShadowOS machine, "net" is its router and everything
# behind it: a website, a printer and a resolver on the local network, and
# three VPN servers running real WireGuard. shadow-vpn is run in box exactly
# as on a real machine, programs in box then try to get out in every way a
# real one might, and net records each packet that arrives: outside a tunnel,
# or through which one.
#
# The verdicts in these checks come from a small record written here, so that
# each kind (vetted, caution, avoid, nobody's) can be met on purpose. The real
# record is checked first, for its form.
#
# Outside the two namespaces the test touches /etc/netns/<box>, which is how
# "ip netns" gives a namespace its own hosts file and resolver, and removes
# it again. shadow-vpn's files all go to a temporary directory.
#
# Needs root, and: ip, nft, wg, wg-quick, jq, socat, setpriv, ping, getent.
# WireGuard itself comes from the kernel (modprobe wireguard). Where that is
# not to be had, name a userspace one: WG_QUICK_USERSPACE_IMPLEMENTATION.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root=$here/../profile/airootfs
VPN=$root/usr/local/bin/shadow-vpn
RECORD=$root/usr/share/shadowos/vpn/providers.json
TORWALL=$root/etc/shadowos/modes/_torwall.sh
OLD_NAME=$root/usr/local/bin/shadowos-vpn-killswitch

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo $0" >&2; exit 2; }
for tool in ip nft wg wg-quick jq socat setpriv ping getent; do
    command -v "$tool" > /dev/null || { echo "Missing: $tool" >&2; exit 2; }
done

BOX="vbox$$" NET="vnet$$"
USER_UID=4302          # an ordinary user
ROUTER=10.77.0.1       # the router: also the printer and the resolver of the local network
SITE=198.51.100.7      # a website
SITE6=2001:db8::7
SERVER_A=203.0.113.10 PORT_A=51820   # a vetted provider's server, named in the file
SERVER_B=203.0.113.20 PORT_B=51821   # nobody's, given by number; carries IPv6 too
SERVER_X=203.0.113.66 PORT_X=51822   # a provider marked avoid
WA="wa$$" WB="wb$$" WX="wx$$"        # the servers' WireGuard interfaces, in net
work="$(mktemp -d)"
chmod 755 "$work"

cleanup() {
    local ns
    for ns in "$BOX" "$NET"; do
        ip netns pids "$ns" 2> /dev/null | xargs -r kill -9 2> /dev/null
        ip netns del "$ns" 2> /dev/null
    done
    rm -rf "$work" "/etc/netns/$BOX"
    rmdir /etc/netns 2> /dev/null
    # A userspace WireGuard leaves its control socket behind when it is killed.
    rm -f "/var/run/wireguard/$WA.sock" "/var/run/wireguard/$WB.sock" "/var/run/wireguard/$WX.sock"
    for ns in good second bad fresh; do rm -f "/var/run/wireguard/$ns.sock"; done
}
trap cleanup EXIT

box() { ip netns exec "$BOX" "$@"; }
net() { ip netns exec "$NET" "$@"; }
# as <uid> <command...>: run in box as that user, with no privileges at all.
as() { local uid=$1; shift; box setpriv --reuid="$uid" --regid="$uid" --clear-groups "$@"; }

# ── The real record ─────────────────────────────────────────────────────────
failed=0 total=0
ok()   { total=$((total + 1)); printf '  ok    %s\n' "$1"; }
bad()  { total=$((total + 1)); failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"; shift; (( $# )) && printf '          %s\n' "$@"; }
# expect <what> <got> <want>
expect() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "got [$2], and should have got [$3]"; fi; }
# says <what> <text> <pattern>: the text has a line matching the pattern.
says() { if grep -qE -- "$3" <<< "$2"; then ok "$1"; else bad "$1" "nothing matching [$3] in:" "$(head -n 6 <<< "$2")"; fi; }
# record_has <what> <jq test>: true of the real record.
record_has() { if jq -e "$2" "$RECORD" > /dev/null 2>&1; then ok "$1"; else bad "$1" "not true of $RECORD: $2"; fi; }

echo "The record of providers (${RECORD#"$here"/../}):"
record_has "it is valid, and has providers"            '.providers | length > 0'
record_has "it says when it was reviewed"              '.reviewed | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$")'
record_has "it explains the three verdicts"            '[.criteria[].verdict] | sort == ["avoid", "caution", "vetted"]'
record_has "every id is a plain word, used once"       '[.providers[].id] | (all(test("^[a-z0-9][a-z0-9-]*$")) and (length == (unique | length)))'
record_has "every verdict is one of the three"         'all(.providers[]; .verdict | IN("vetted", "caution", "avoid"))'
record_has "every provider has a name, an owner and a summary" \
    'all(.providers[]; ([.name, .owner, .summary] | all(type == "string" and length > 0)))'
record_has "every verdict rests on something"          'all(.providers[]; (.evidence | length) > 0)'
record_has "every claim has a date and says what happened" \
    'all(.providers[].evidence[]; (.when | test("^[0-9]{4}(-[0-9]{2}){0,2}$")) and (.what | length > 20))'
record_has "every claim names its source"              'all(.providers[].evidence[]; .source | test("^https://[^ ]+$"))'
record_has "host names are lower-case domain names"    'all(.providers[] | .hosts[]?; test("^[a-z0-9-]+(\\.[a-z0-9-]+)+$"))'
record_has "DNS hints are addresses"                   'all(.providers[] | .dns[]?; test("^[0-9a-f.:]+$"))'
record_has "no host name is claimed by two providers"  '
    [.providers[] | .id as $id | .hosts[]? | {id: $id, host: .}] as $all
    | all($all[]; . as $a | all($all[]; . as $b
        | $a.id == $b.id or ($a.host != $b.host and ($a.host | endswith("." + $b.host) | not))))'
record_has "no DNS hint is claimed by two providers"   '[.providers[] | .dns[]?] | length == (unique | length)'

real() { SHADOW_VPN_DATA=$RECORD SHADOW_VPN_DIR=$work/none bash "$VPN" "$@" 2>&1; }
listed=$(real list)
missing=$(jq -r '.providers[].id' "$RECORD" | while read -r id; do grep -qE "^  $id " <<< "$listed" || echo "$id"; done | paste -sd' ')
expect "shadow-vpn list shows every one of them" "$missing" ""
unexplained=$(jq -r '.providers[].id' "$RECORD" | while read -r id; do
    text=$(real why "$id")
    grep -q 'https://' <<< "$text" || echo "$id"
done | paste -sd' ')
expect "shadow-vpn why <id> gives the sources for each" "$unexplained" ""
says "shadow-vpn criteria says how the verdicts are reached" "$(real criteria)" '^vetted$'
# A file that names a server under each vetted provider's first host name is
# recognised as that provider's.
unrecognised=$(jq -r '.providers[] | select(.verdict == "vetted" and (.hosts | length) > 0) | "\(.id) \(.hosts[0]) \(.name)"' "$RECORD" \
    | while read -r id host name; do
        printf '[Interface]\nPrivateKey = x\n[Peer]\nPublicKey = y\nEndpoint = se1.%s:51820\nAllowedIPs = 0.0.0.0/0, ::/0\n' "$host" > "$work/real.conf"
        text=$(real check "$work/real.conf")
        grep -qF "This is a $name configuration" <<< "$text" || echo "$id"
    done | paste -sd' ')
expect "a vetted provider's file is recognised by its server's name" "$unrecognised" ""

# ── The two machines ────────────────────────────────────────────────────────
ip netns add "$BOX" && ip netns add "$NET" || exit 2
ip link add vbox netns "$BOX" type veth peer name vnet netns "$NET"
box ip link set lo up
net ip link set lo up
# ShadowOS checks the way back of every packet (rp_filter = 1 in its sysctl
# settings), so box does: a VPN server's answers have to get past that.
box bash -c 'for scope in all default; do echo 1 > /proc/sys/net/ipv4/conf/$scope/rp_filter; done'
box ip addr add 10.77.0.2/24 dev vbox
# No router solicitations and no duplicate-address probes from box: they go
# out by themselves and would be counted against whichever check is running.
for quiet in router_solicitations dad_transmits accept_ra; do
    box bash -c "echo 0 > /proc/sys/net/ipv6/conf/vbox/$quiet" 2> /dev/null || true
done
have_ipv6=1
box ip -6 addr add fd77::2/64 dev vbox nodad 2> /dev/null || have_ipv6=0
box ip link set vbox up
net ip addr add "$ROUTER/24" dev vnet
(( have_ipv6 )) && net ip -6 addr add fd77::1/64 dev vnet nodad
net ip link set vnet up
for address in "$SITE" "$SERVER_A" "$SERVER_B" "$SERVER_X"; do net ip addr add "$address/32" dev lo; done
(( have_ipv6 )) && net ip -6 addr add "$SITE6/128" dev lo nodad
box ip route add default via "$ROUTER"
(( have_ipv6 )) && box ip -6 route add default via fd77::1

# WireGuard: the kernel's, or the userspace one that was named.
userspace=""
if net ip link add "$WA" type wireguard 2> /dev/null; then
    net ip link delete dev "$WA"
else
    userspace=${WG_QUICK_USERSPACE_IMPLEMENTATION:-$(command -v wireguard-go || true)}
    if [[ -z $userspace ]] || ! command -v "$userspace" > /dev/null; then
        echo "There is no WireGuard here to test with. Load the kernel's (modprobe wireguard)," >&2
        echo "or name a userspace one in WG_QUICK_USERSPACE_IMPLEMENTATION." >&2
        exit 2
    fi
    export WG_QUICK_USERSPACE_IMPLEMENTATION=$userspace
fi
# wg_server <interface> <port> <key file> <client's public key> <client's addresses> <own addresses...>
wg_server() {
    local name=$1 port=$2 key=$3 peer=$4 allowed=$5 address
    shift 5
    if [[ -n $userspace ]]; then
        net "$userspace" "$name" > /dev/null 2>&1 || return 1
    else
        net ip link add "$name" type wireguard || return 1
    fi
    # The key goes to wg through a pipe. Where AppArmor confines wg (ShadowOS
    # does, and so does the Ubuntu this runs on in CI, containers included),
    # it may open files in /etc/wireguard and no others, and this test keeps
    # out of there.
    cat "$key" | net wg set "$name" listen-port "$port" private-key /dev/stdin peer "$peer" allowed-ips "$allowed" || return 1
    for address; do net ip addr add "$address" dev "$name" nodad 2> /dev/null || net ip addr add "$address" dev "$name"; done
    net ip link set "$name" up
}
umask 077
for who in client a b x; do
    made=$(wg genkey) || exit 2
    printf '%s\n' "$made" > "$work/$who.key"
    made=$(printf '%s\n' "$made" | wg pubkey) || exit 2
    printf '%s\n' "$made" > "$work/$who.pub"
done
umask 022
client_key=$(< "$work/client.key") client_pub=$(< "$work/client.pub")
if (( have_ipv6 )); then
    wg_server "$WB" "$PORT_B" "$work/b.key" "$client_pub" 10.98.0.2/32,fd98::2/128 10.98.0.1/24 fd98::1/64 || exit 2
else
    wg_server "$WB" "$PORT_B" "$work/b.key" "$client_pub" 10.98.0.2/32 10.98.0.1/24 || exit 2
fi
wg_server "$WA" "$PORT_A" "$work/a.key" "$client_pub" 10.99.0.2/32 10.99.0.1/24 || exit 2
wg_server "$WX" "$PORT_X" "$work/x.key" "$client_pub" 10.66.0.2/32 10.66.0.1/24 || exit 2
# Each server answers from the address it was reached at, as one on the
# internet does. The kernel's WireGuard does that by itself; a userspace one
# answers from whichever address the route out suggests, so the route is told.
table=100
for pair in "$SERVER_A $PORT_A" "$SERVER_B $PORT_B" "$SERVER_X $PORT_X"; do
    table=$((table + 1))
    net ip route add 10.77.0.0/24 dev vnet src "${pair% *}" table "$table" || exit 2
    net ip rule add ipproto udp sport "${pair#* }" lookup "$table" || exit 2
done

# Every packet that reaches net from box is recorded here: what arrived
# outside any tunnel, what arrived through each one, and each tunnel's own
# packets to its server. Finding the neighbours (IPv6's neighbour discovery
# and its multicast reports) is not counted: a network card does that whether
# or not anyone is using it, and it says nothing about what the machine does.
net nft -f - << EOF || exit 2
table inet sniff {
    set outside { typeof meta l4proto . th dport; flags dynamic; size 4096; }
    set through_a { typeof meta l4proto . th dport; flags dynamic; size 4096; }
    set through_b { typeof meta l4proto . th dport; flags dynamic; size 4096; }
    set through_x { typeof meta l4proto . th dport; flags dynamic; size 4096; }
    counter outside_other { }
    # What the packets counted as "other" outside a tunnel were, for the
    # message when one turns up that should not have.
    set other_icmp { typeof icmp type; flags dynamic; size 64; }
    set other_icmp6 { typeof icmpv6 type; flags dynamic; size 64; }
    set other_protocol { typeof meta l4proto; flags dynamic; size 64; }
    counter through_a_other { }
    counter through_b_other { }
    counter through_x_other { }
    counter to_a { }
    counter to_b { }
    counter to_x { }
    chain pre {
        type filter hook prerouting priority raw; policy accept;
        iifname "vnet" ip daddr $SERVER_A udp dport $PORT_A counter name to_a accept
        iifname "vnet" ip daddr $SERVER_B udp dport $PORT_B counter name to_b accept
        iifname "vnet" ip daddr $SERVER_X udp dport $PORT_X counter name to_x accept
        iifname "vnet" icmpv6 type { nd-router-solicit, nd-neighbor-solicit, nd-neighbor-advert, mld-listener-report, mld2-listener-report } accept
        iifname "vnet" meta l4proto { tcp, udp } add @outside { meta l4proto . th dport } accept
        iifname "vnet" meta l4proto icmp add @other_icmp { icmp type } counter name outside_other accept
        iifname "vnet" meta l4proto ipv6-icmp add @other_icmp6 { icmpv6 type } counter name outside_other accept
        iifname "vnet" add @other_protocol { meta l4proto } counter name outside_other accept
        iifname "$WA" meta l4proto { tcp, udp } add @through_a { meta l4proto . th dport } accept
        iifname "$WA" counter name through_a_other accept
        iifname "$WB" meta l4proto { tcp, udp } add @through_b { meta l4proto . th dport } accept
        iifname "$WB" counter name through_b_other accept
        iifname "$WX" meta l4proto { tcp, udp } add @through_x { meta l4proto . th dport } accept
        iifname "$WX" counter name through_x_other accept
    }
}
EOF
# seen <set> <counter>: "tcp/80 udp/53 other" style.
seen() {
    local out
    out=$(net nft list set inet sniff "$1" | grep -oE '(tcp|udp) \. [0-9]+' | sed 's/ \. /\//' | sort | paste -sd' ')
    if net nft list counter inet sniff "$2" | grep -qE 'packets [1-9]'; then
        out="${out:+$out }other"
    fi
    echo "$out"
}
# outside: what net received from box that was in no tunnel.
outside() { seen outside outside_other; }
# others: what the "other" packets outside a tunnel were: "icmp destination-unreachable".
others() {
    local set kind
    for set in other_icmp other_icmp6 other_protocol; do
        kind=${set#other_}
        net nft list set inet sniff "$set" | sed -n 's/.*elements = { \(.*\) }.*/\1/p' | tr -d ',' | tr ' ' '\n' \
            | sed "/^$/d; s/^/$kind /"
    done | paste -sd, | sed 's/,/, /g'
}
# inside: what net received through the tunnels: "A:tcp/80 B:udp/53".
inside() {
    local letter out="" part
    for letter in a b x; do
        for part in $(seen "through_$letter" "through_${letter}_other"); do
            out+="${out:+ }${letter^^}:$part"
        done
    done
    echo "$out"
}
# tunnel_packets <a|b|x>: "yes" if that server was sent WireGuard packets.
tunnel_packets() { net nft list counter inet sniff "to_$1" | grep -qE 'packets [1-9]' && echo yes; }
forget() {
    local set
    for set in outside through_a through_b through_x other_icmp other_icmp6 other_protocol; do net nft flush set inet sniff "$set"; done
    net nft reset counters table inet sniff > /dev/null
}

# Servers. Each says who it is.
#
# shut-none on the two UDP ones: without it socat follows the reply with an
# empty datagram when the shell command ends. If that second datagram arrives
# after the probe has closed its socket, the machine answers it with an ICMP
# "port unreachable", and the watcher counts a packet that no lookup sent.
servers=()
serve() { "$@" 2> "$work/server.${#servers[@]}.err" & servers+=("$!"); }
serve net socat TCP4-LISTEN:80,bind="$SITE",fork,reuseaddr SYSTEM:'echo internet'
serve net socat UDP4-LISTEN:53,bind="$SITE",fork,reuseaddr,shut-none SYSTEM:'read -r q; echo internet-dns'
serve net socat TCP4-LISTEN:631,bind="$ROUTER",fork,reuseaddr SYSTEM:'echo printer'
serve net socat UDP4-LISTEN:53,bind="$ROUTER",fork,reuseaddr,shut-none SYSTEM:'read -r q; echo lan-dns'
serve net socat TCP4-LISTEN:53,bind="$ROUTER",fork,reuseaddr SYSTEM:'echo lan-dns'
(( have_ipv6 )) && serve net socat TCP6-LISTEN:80,bind="[$SITE6]",ipv6only=1,fork,reuseaddr SYSTEM:'echo internet6'
serve box socat TCP4-LISTEN:22,bind=127.0.0.1,fork,reuseaddr SYSTEM:'echo sshd'
sleep 0.5
for i in "${!servers[@]}"; do
    kill -0 "${servers[i]}" 2> /dev/null && continue
    echo "A stand-in server did not start: $(head -c 300 "$work/server.$i.err")" >&2
    exit 2
done

# Names. box looks them up in its own hosts file and then asks the resolver
# of its local network, the way a laptop on somebody's Wi-Fi does.
mkdir -p "/etc/netns/$BOX"
printf '127.0.0.1 localhost\n%s se1.good.example\n%s nl1.bad.example\n' "$SERVER_A" "$SERVER_X" > "/etc/netns/$BOX/hosts"
printf 'passwd: files\ngroup: files\nshadow: files\nhosts: files dns\n' > "/etc/netns/$BOX/nsswitch.conf"
printf 'nameserver %s\noptions timeout:1 attempts:1\n' "$ROUTER" > "/etc/netns/$BOX/resolv.conf"

# A stand-in for resolvconf. shadow-vpn hands it a tunnel's DNS setting, and
# the real one would rewrite the resolv.conf of the machine running this test.
# This one writes down what it was told, and refuses while the file
# resolvconf-refuses is there, as openresolv does with an /etc/resolv.conf it
# did not write.
mkdir "$work/bin" "$work/hand"
cat > "$work/bin/resolvconf" << EOF
#!/bin/sh
echo "\$*" >> "$work/resolvconf.log"
if [ "\$1" = -a ]; then
    cat >> "$work/resolvconf.log"
    [ ! -e "$work/resolvconf-refuses" ] || { echo "resolvconf: signature mismatch: /etc/resolv.conf" >&2; exit 1; }
fi
exit 0
EOF
chmod 755 "$work/bin/resolvconf"
# shadow-vpn is not to call wg-quick: where AppArmor confines it, wg-quick
# reads tunnel files in /etc/wireguard and no others. The one shadow-vpn would
# find writes down that it was called, and fails.
cat > "$work/bin/wg-quick" << EOF
#!/bin/sh
echo "\$*" >> "$work/wg-quick.log"
exit 1
EOF
chmod 755 "$work/bin/wg-quick"
# The real wg-quick, for the checks in which somebody brings a tunnel up or
# down by hand. A copy, so that it is the one program here that reads this
# test's files where the real one would be held to /etc/wireguard; and it
# looks for programs next to itself first, so the stand-in for resolvconf is
# put there too.
cp "$(command -v wg-quick)" "$work/hand/wg-quick"
ln -s "$work/bin/resolvconf" "$work/hand/resolvconf"
by_hand() { box "$work/hand/wg-quick" "$@" > /dev/null 2>&1; }
# And every program of this machine but resolvconf, for the check of what
# shadow-vpn does where it is not installed.
mkdir "$work/without"
for dir in /usr/local/sbin /usr/local/bin /usr/sbin /usr/bin /sbin /bin; do
    [[ -d $dir && ! -L $dir ]] && cp -rsn "$dir/." "$work/without/" 2> /dev/null
done
rm -f "$work/without/resolvconf"
ln -sf "$work/bin/wg-quick" "$work/without/wg-quick"

# The record these checks go by.
cat > "$work/record.json" << 'EOF'
{
  "reviewed": "2026-01-01",
  "criteria": [
    {"verdict": "vetted", "means": "The evidence backs the promise."},
    {"verdict": "caution", "means": "Something you should know first."},
    {"verdict": "avoid", "means": "On record for betraying its users."}
  ],
  "notes": ["A provider that is not listed has not been looked at."],
  "providers": [
    {"id": "good", "name": "Good VPN", "owner": "Good AB, Sweden", "verdict": "vetted",
     "summary": "Police took its servers and found nothing on them.",
     "evidence": [{"when": "2025-03", "what": "Servers seized; no user data was on them.", "source": "https://example.org/good"}],
     "configs": "The account page gives WireGuard files.",
     "hosts": ["good.example"], "dns": ["10.99.0.1"]},
    {"id": "soso", "name": "Soso VPN", "owner": "Soso Inc, USA", "verdict": "caution",
     "summary": "No record of betraying users; never audited.",
     "evidence": [{"when": "2024", "what": "Has published no audit of its no-logs claim.", "source": "https://example.org/soso"}],
     "hosts": ["soso.example"]},
    {"id": "bad", "name": "Bad VPN", "also": ["Worse VPN"], "owner": "Nobody Ltd", "verdict": "avoid",
     "summary": "Handed over the logs it said it did not keep.",
     "evidence": [{"when": "2023-11", "what": "Court filings show it gave police connection logs.", "source": "https://example.org/bad"}],
     "hosts": ["bad.example"], "dns": ["10.66.0.1"]}
  ]
}
EOF

# The files a provider hands out.
mkdir "$work/files"
cat > "$work/files/good.conf" << EOF
[Interface]
PrivateKey = $client_key
Address = 10.99.0.2/32
PostUp = touch $work/ran-as-root
postdown = touch $work/ran-as-root

[Peer]
PublicKey = $(< "$work/a.pub")
AllowedIPs = 0.0.0.0/0
Endpoint = se1.good.example:$PORT_A
EOF
cat > "$work/files/second.conf" << EOF
[Interface]
PrivateKey = $client_key
Address = 10.98.0.2/32$( (( have_ipv6 )) && echo ", fd98::2/128")
DNS = 10.98.0.1

[Peer]
PublicKey = $(< "$work/b.pub")
AllowedIPs = 0.0.0.0/0$( (( have_ipv6 )) && echo ", ::/0")
Endpoint = $SERVER_B:$PORT_B
EOF
cat > "$work/files/bad.conf" << EOF
[Interface]
PrivateKey = $client_key
Address = 10.66.0.2/32

[Peer]
PublicKey = $(< "$work/x.pub")
AllowedIPs = 0.0.0.0/0
Endpoint = nl1.bad.example:$PORT_X
EOF
# The same provider with its server given by number: only the DNS address
# its tunnels use gives it away.
sed -e "s/^Endpoint.*/Endpoint = $SERVER_X:$PORT_X/" -e 's/^Address.*/&\nDNS = 10.66.0.1/' "$work/files/bad.conf" > "$work/files/numbered.conf"
sed -e 's/se1\.good\.example/new.good.example/' -e '/^[Pp]ost/d' "$work/files/good.conf" > "$work/files/fresh.conf"
printf 'client\ndev tun\nremote nl1.bad.example 1194 udp\n' > "$work/files/bad.ovpn"
printf 'client\ndev tun\nremote se1.good.example 1194 udp\n' > "$work/files/good.ovpn"
echo "not a configuration" > "$work/files/notes.txt"
cp "$work/files/second.conf" "$work/files/A very long name for a file.conf"
chmod 644 "$work/files"/*

# vpn <arguments>: shadow-vpn in box, as root, with its files under $work.
settings=(SHADOW_VPN_DATA="$work/record.json" SHADOW_VPN_DIR="$work/wireguard"
    SHADOW_VPN_STATE="$work/state" SHADOW_VPN_RUN="$work/run" SHADOW_VPN_UNIT="")
vpn() { box env "${settings[@]}" PATH="$work/bin:$PATH" bash "$VPN" "$@" 2>&1; }
vpn_as_user() { as "$USER_UID" env "${settings[@]}" PATH="$work/bin:$PATH" bash "$VPN" "$@" 2>&1; }
vpn_without_resolvconf() { box env "${settings[@]}" PATH="$work/without" bash "$VPN" "$@" 2>&1; }
# The same for what calls shadow-vpn by its installed path: the Tor firewall
# of privacy and ghost mode, and the command's old name.
cat > "$work/shadow-vpn" << EOF
#!/usr/bin/env bash
exec env $(printf '%q ' "${settings[@]}") PATH=$(printf '%q' "$work/bin:$PATH") bash $(printf '%q' "$VPN") "\$@"
EOF
chmod 755 "$work/shadow-vpn"
sed "s|/usr/local/bin/shadow-vpn|$work/shadow-vpn|g" "$TORWALL" > "$work/_torwall.sh"
sed "s|/usr/local/bin/shadow-vpn|$work/shadow-vpn|g" "$OLD_NAME" > "$work/shadowos-vpn-killswitch"
grep -q "$work/shadow-vpn" "$work/_torwall.sh" || { echo "$TORWALL does not call shadow-vpn" >&2; exit 2; }
# tor_mode up|down: what privacy and ghost mode do to the firewall.
tor_mode() {
    box bash -c 'source "$0"; TORWALL_RULES=$1; "torwall_$2"' "$work/_torwall.sh" "$root/etc/shadowos/modes/privacy/tor.nft" "$1" 2>&1
}

# A new IPv6 link reports its multicast groups for a while. Start once a full
# second has passed with nothing arriving.
settled=0
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    forget
    sleep 1
    if [[ -z $(outside) ]]; then settled=1; break; fi
done
(( settled )) || { echo "The test network keeps sending by itself: [$(outside)]" >&2; exit 2; }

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
# stream_on / stream_off: a program in box that sends to the website a hundred
# times a second, for catching a gap that lasts a moment.
stream_on() {
    ip netns exec "$BOX" setpriv --reuid="$USER_UID" --regid="$USER_UID" --clear-groups bash -c 'while :; do (exec 3<> "/dev/udp/$0/7777" && echo x >&3) 2> /dev/null; sleep 0.01; done' "$SITE" &
    stream=$!
    sleep 0.5
}
stream_off() { sleep 0.5; kill "$stream" 2> /dev/null; wait "$stream" 2> /dev/null; }

# check <what> <reply the program got> <reply it should get> [<what may arrive outside a tunnel>] [<what must arrive through one>]
check() {
    local what=$1 got=$2 want=$3 out_want=${4:-} in_want=${5:-} out in
    out=$(outside) in=$(inside)
    if [[ $got == "$want" && $out == "$out_want" && $in == "$in_want" ]]; then
        ok "$what"
    else
        bad "$what"
        [[ $got == "$want" ]] || printf '          the program got [%s], and should have got [%s]\n' "$got" "$want"
        [[ $out == "$out_want" ]] || printf '          outside any tunnel the network saw [%s], and should have seen [%s]\n' "$out" "$out_want"
        [[ $out == "$out_want" || $out != *other* ]] || printf '          "other" was: %s\n' "$(others)"
        [[ $in == "$in_want" ]] || printf '          through the tunnels it saw [%s], and should have seen [%s]\n' "$in" "$in_want"
    fi
    forget
}
# run <arguments>: shadow-vpn as root; its output in $said, its exit status in $rc.
run() { said=$(vpn "$@"); rc=$?; }
# went <what>: the last run succeeded; if not, what it said.
went() { if (( rc == 0 )); then ok "$1"; else bad "$1" "it ended with $rc and said:" "$said"; fi; }
# have <test arguments>: "yes" if the test holds.
have() { test "$@" && echo yes; }
lock_loaded() { box nft list table inet shadow_vpn > /dev/null 2>&1 && echo yes; }
link_up() { box ip link show dev "$1" > /dev/null 2>&1 && echo yes; }

echo
echo "Before any of it:"
check "the test network works, and sees what leaves"     "$(tcp $USER_UID $SITE 80)" internet "tcp/80"
check "a name lookup goes to the local network's resolver" "$(udp $USER_UID $ROUTER 53)" lan-dns "udp/53"

echo
echo "Whose configuration is it? (shadow-vpn check)"
run check "$work/files/good.conf"
says   "a file is known by the server it names"            "$said" 'This is a Good VPN configuration'
expect "a vetted provider's file passes"                   "$rc" 0
says   "it says that the file carries IPv4 only"           "$said" 'carries IPv4 only'
says   "and that it has lines that would run as root"      "$said" 'It has 2 lines that would run commands as root'
run check "$work/files/bad.conf"
says   "a provider marked avoid is named, with the verdict" "$said" 'verdict: avoid'
expect "and the check fails"                               "$rc" 1
run check "$work/files/numbered.conf"
says   "a server given by number is known by the tunnel's DNS address" "$said" 'looks like a Bad VPN configuration'
expect "which fails the check as well"                     "$rc" 1
run check "$work/files/bad.ovpn"
says   "an OpenVPN file is read too"                       "$said" 'This is a Bad VPN configuration'
expect "and fails the same way"                            "$rc" 1
run check "$work/files/second.conf"
says   "a server nobody on record owns is not given a verdict" "$said" 'Nothing on record matches. That is not a verdict'
expect "and passes"                                        "$rc" 0
run check "$work/files/notes.txt"
expect "a file that is no configuration is turned down"    "$rc" 1
run why worse
says   "a provider is found by its other names"            "$said" 'Bad VPN'
run why nobody-at-all
says   "one that is not on record is said not to have been looked at" "$said" 'not on record'

echo
echo "Installing one (shadow-vpn import):"
said=$(vpn_as_user import "$work/files/good.conf"); rc=$?
says   "anyone may ask for the verdict"                    "$said" 'Good VPN'
says   "installing needs root"                             "$said" 'needs root'
expect "and without it nothing is installed"               "$rc $(have -e "$work/wireguard/good.conf")" "1 "
run import "$work/files/bad.conf"
says   "a provider marked avoid is not installed"          "$said" 'Not installed'
expect "its file is not there"                             "$rc $(have -e "$work/wireguard/bad.conf")" "1 "
run import "$work/files/numbered.conf"
expect "nor is one known only by its DNS address"          "$rc $(have -e "$work/wireguard/numbered.conf")" "1 "
run import "$work/files/bad.ovpn"
says   "an OpenVPN file is not installed"                  "$said" 'That is an OpenVPN configuration'
run import "$work/files/good.conf"
expect "a vetted provider's file is installed"             "$rc $(have -s "$work/wireguard/good.conf")" "0 yes"
expect "readable by root only"                             "$(stat -c %a "$work/wireguard/good.conf")" 600
expect "without the lines that would have run commands"    "$(grep -ci '^ *post' "$work/wireguard/good.conf")" 0
says   "and it says so"                                    "$said" 'The 2 lines that would have run commands were left out'
run import "$work/files/good.conf"
says   "a tunnel is not overwritten"                       "$said" 'is there already'
run import "$work/files/second.conf"
says   "nobody's file is installed on your word"           "$said" 'It is installed on your word'
run import "$work/files/A very long name for a file.conf"
expect "a long file name is cut to what an interface can be called" "$rc $(have -e "$work/wireguard/A-very-long-nam.conf")" "0 yes"
run forget A-very-long-nam
expect "forget removes one"                                "$rc $(have -e "$work/wireguard/A-very-long-nam.conf")" "0 "
forget

echo
echo "Connected (shadow-vpn up good):"
run up good
says   "it connects, and the server answers"               "$said" 'Connected: .*good.*Good VPN, vetted'
went   "it succeeds"
expect "what the file wanted run as root was not run"      "$(have -e "$work/ran-as-root")" ""
expect "the key is written nowhere but in the installed file" "$(grep -rlF -- "$client_key" "$work/run" "$work/state" 2> /dev/null | wc -l)" 0
expect "its packets are sized to fit the way to the server" "$(box ip -o link show dev good | sed -n 's/.* mtu \([0-9]*\) .*/\1/p')" 1420
expect "the tunnel's own packets went to its server"       "$(tunnel_packets a)" yes
check "connecting sent nothing else outside the tunnel"    "" "" "" "A:udp/9"
check "a program reaches the internet, through the tunnel" "$(tcp $USER_UID $SITE 80)" internet "" "A:tcp/80"
check "so does a name lookup sent to the internet"         "$(udp $USER_UID $SITE 53)" internet-dns "" "A:udp/53"
check "and ping"                                           "$(echo_request 0 $SITE)" pong "" "A:other"
check "root's programs go the same way"                    "$(tcp 0 $SITE 80)" internet "" "A:tcp/80"
check "the local network is refused"                       "$(refusal $USER_UID $ROUTER 631)" refused
check "a name lookup sent to its resolver does not leave"  "$(udp $USER_UID $ROUTER 53)" ""
check "not over TCP either"                                "$(refusal $USER_UID $ROUTER 53)" refused
if (( have_ipv6 )); then
    check "IPv6, which this tunnel does not carry, is refused" "$(refusal $USER_UID $SITE6 80)" refused
fi
check "services on this machine stay reachable locally"    "$(tcp $USER_UID 127.0.0.1 22)" sshd
run status
says   "status names the tunnel and the lock"              "$said" 'connected +good'
says   "and whose it is"                                   "$said" 'good +Good VPN +vetted +connected'

echo
echo "The tunnel is taken away behind shadow-vpn's back (ip link delete):"
box ip link delete dev good
forget
check "what programs send does not fall back to the open network" "$(refusal $USER_UID $SITE 80)" refused
check "a name lookup does not leave"                       "$(udp $USER_UID $SITE 53)" ""
check "nor one to the local network"                       "$(udp $USER_UID $ROUTER 53)" ""
check "nor anything sent to a VPN's usual port"            "$(udp $USER_UID $SITE 51820)" ""
check "nor to the server's address on another port"        "$(udp $USER_UID $SERVER_A 53)" ""
check "nor ping"                                           "$(echo_request 0 $SITE)" ""
run status
says   "status says the tunnel is gone and nothing can leave" "$said" 'its tunnel is gone'
run up good
went   "up brings it back"
forget
check "and the internet is reached through it again"       "$(tcp $USER_UID $SITE 80)" internet "" "A:tcp/80"

echo
echo "Taken down by wg-quick, behind shadow-vpn's back:"
by_hand down "$work/wireguard/good.conf"
expect "the tunnel is gone"                                "$(link_up good)" ""
forget
check "nothing leaves then either"                         "$(refusal $USER_UID $SITE 80)" refused
run up good
forget

echo
echo "Disconnected (shadow-vpn down):"
run down
says   "it says the machine is open again"                 "$said" 'Traffic leaves this machine directly again'
expect "the tunnel and the lock are gone"                  "$(link_up good)$(lock_loaded)" ""
check "and it is"                                          "$(tcp $USER_UID $SITE 80)" internet "tcp/80"

echo
echo "With the local network let in (shadow-vpn up good --lan):"
run up good --lan
forget
check "a printer on the local network is within reach"     "$(tcp $USER_UID $ROUTER 631)" printer "tcp/631"
check "a name lookup sent to its resolver is still refused" "$(udp $USER_UID $ROUTER 53)" ""
check "over TCP as well"                                   "$(refusal $USER_UID $ROUTER 53)" refused
check "the internet still goes through the tunnel"         "$(tcp $USER_UID $SITE 80)" internet "" "A:tcp/80"
run up good
says   "up again without --lan"                            "$said" 'is connected already'
check "closes the local network again"                     "$(refusal $USER_UID $ROUTER 631)" refused

echo
echo "From one tunnel to another (shadow-vpn up second, while good is connected):"
stream_on
run up second
stream_off
went   "it connects"
expect "the first tunnel is gone"                          "$(link_up good)" ""
expect "its DNS setting was handed to resolvconf"          "$(grep -c -e '^-a second' -e '^nameserver 10.98.0.1' "$work/resolvconf.log" 2> /dev/null)" 2
check "a program that kept sending was never in the clear" "" "" "" "A:udp/7777 B:udp/7777 B:udp/9"
check "the internet is now reached through the second"     "$(tcp $USER_UID $SITE 80)" internet "" "B:tcp/80"
if (( have_ipv6 )); then
    check "IPv6 goes through a tunnel that carries it"     "$(tcp $USER_UID $SITE6 80)" internet6 "" "B:tcp/80"
fi
run down
says   "its DNS setting is taken back on the way down"     "$(cat "$work/resolvconf.log")" '^-d second'

echo
echo "A tunnel that sets its own DNS server, where that cannot be applied:"
: > "$work/resolvconf-refuses"
run up second
went   "resolvconf refuses: the tunnel comes up all the same"
says   "and says its DNS setting was left out"             "$said" 'resolvconf would not apply it'
says   "and that names cannot be looked up: the resolver is on the local network" "$said" "Names cannot be looked up. This machine asks $ROUTER"
forget
check "the internet is reached through it"                 "$(tcp $USER_UID $SITE 80)" internet "" "B:tcp/80"
run down
rm -f "$work/resolvconf-refuses"
said=$(vpn_without_resolvconf up second); rc=$?
went   "resolvconf is not installed: the tunnel comes up all the same"
says   "and says why its DNS setting was left out"         "$said" 'resolvconf, which would apply it, is not installed'
forget
check "the internet is reached through it"                 "$(tcp $USER_UID $SITE 80)" internet "" "B:tcp/80"
vpn_without_resolvconf down > /dev/null
# The resolver ShadowOS has: one on the machine itself.
printf 'nameserver 127.0.0.1\n' > "/etc/netns/$BOX/resolv.conf"
: > "$work/resolvconf-refuses"
run up second
says   "with a resolver on this machine, names go on being looked up" "$said" 'Names are looked up the way they were'
expect "and there is no warning about them"                "$(grep -c 'Names cannot be looked up' <<< "$said")" 0
run down
rm -f "$work/resolvconf-refuses"
printf 'nameserver %s\noptions timeout:1 attempts:1\n' "$ROUTER" > "/etc/netns/$BOX/resolv.conf"

echo
echo "Locked between tunnels (shadow-vpn lock on):"
run up good
run lock on
says   "lock on says how long it holds"                    "$said" 'Locked until the next restart'
run down
says   "down says the lock stays"                          "$said" 'The lock stays on'
forget
check "with no tunnel, a program cannot reach the internet" "$(refusal $USER_UID $SITE 80)" refused
check "a name lookup does not leave"                       "$(udp $USER_UID $SITE 53)" ""
check "nor one to the local network"                       "$(udp $USER_UID $ROUTER 53)" ""
check "nor ping"                                           "$(echo_request 0 $SITE)" ""
check "nor root's programs"                                "$(refusal 0 $SITE 80)" refused
if (( have_ipv6 )); then
    check "nor IPv6"                                       "$(refusal $USER_UID $SITE6 80)" refused
fi
check "services on this machine stay reachable locally"    "$(tcp $USER_UID 127.0.0.1 22)" sshd
run status
says   "status says the lock is on"                        "$said" '^lock +on'

# The avoid provider's file, put in place by hand.
install -m 600 "$work/files/bad.conf" "$work/wireguard/bad.conf"
run up bad
says   "a provider marked avoid is not connected, however its file got there" "$said" 'marked avoid'
expect "up fails for it"                                   "$rc" 1
run status
says   "status says so"                                    "$said" 'bad +Bad VPN +avoid +will not be connected'
by_hand up "$work/wireguard/bad.conf"
expect "brought up by hand with wg-quick, its tunnel exists" "$(link_up bad)" yes
box bash -c "exec 3<> /dev/udp/$SITE/9 && echo x >&3" 2> /dev/null
sleep 1
expect "but its packets to its server do not leave"        "$(tunnel_packets x)" ""
check "and nothing gets out through it"                    "$(tcp $USER_UID $SITE 80)" ""
by_hand down "$work/wireguard/bad.conf"
rm -f "$work/wireguard/bad.conf"
vpn lock restore > /dev/null

# A tunnel whose server has a name that was never looked up.
run import "$work/files/fresh.conf"
run up fresh
says   "a server that was never found cannot be found now" "$said" 'has never been found'
expect "up fails for it"                                   "$rc" 1
check "and the question was not sent anywhere"             "" ""
# The name is gone from the hosts file: only the resolver could answer now,
# and the lock does not let the question out.
sed -i '/good\.example/d' "/etc/netns/$BOX/hosts"
run up good
went   "a server found before is connected to where it was"
check "without a lookup having left"                       "" "" "" "A:udp/9"
check "and the internet is reached through the tunnel"     "$(tcp $USER_UID $SITE 80)" internet "" "A:tcp/80"
printf '%s se1.good.example\n' "$SERVER_A" >> "/etc/netns/$BOX/hosts"

echo
echo "The machine's own rules are loaded again (nft flush ruleset):"
box nft flush ruleset
run status
says   "status says the lock is not loaded"                "$said" 'not loaded, though it should be'
run lock restore
expect "lock restore loads it"                             "$(lock_loaded)" yes
forget
check "and the local network is refused again"             "$(refusal $USER_UID $ROUTER 631)" refused
run lock off
says   "lock off, with a tunnel connected, waits for it"   "$said" 'The lock will go when you disconnect'
run down
check "after down the machine is open"                     "$(tcp $USER_UID $SITE 80)" internet "tcp/80"

echo
echo "Into privacy mode and out again, with a tunnel connected:"
run up good
forget
stream_on
said=$(tor_mode up)
stream_off
says   "the mode says the tunnel was disconnected"         "$said" 'good disconnected'
expect "the Tor firewall is up, the tunnel and the VPN lock are gone" \
    "$(box nft list table inet shadow_privacy > /dev/null 2>&1 && echo tor)$(link_up good)$(lock_loaded)" tor
check "a program that kept sending was never in the clear" "" "" "" "A:udp/7777"
run up good
says   "up is refused: in this mode everything goes through Tor" "$said" 'everything through Tor'
run status
says   "status says which firewall is in force"            "$said" 'the Tor firewall of this mode is in force'
stream_on
said=$(tor_mode down)
stream_off
says   "leaving the mode says what to do"                  "$said" 'sudo shadow-vpn up good'
expect "the Tor firewall is gone and the VPN lock is loaded" \
    "$(box nft list table inet shadow_privacy > /dev/null 2>&1 && echo tor)$(lock_loaded)" yes
check "the machine came out closed: nothing was in the clear" "" ""
check "and stays closed"                                   "$(refusal $USER_UID $SITE 80)" refused
run up good
forget
check "up brings the tunnel back"                          "$(tcp $USER_UID $SITE 80)" internet "" "A:tcp/80"

run up good --lan
said=$(tor_mode down)
forget
check "a mode that only makes sure the Tor firewall is gone leaves a tunnel as it is" \
    "$(tcp $USER_UID $ROUTER 631)" printer "tcp/631"
tor_mode up > /dev/null
run down
says   "down, in the mode, drops the tunnel that was waiting" "$said" 'will not be waited for'
tor_mode down > /dev/null
forget
check "and the machine comes out open"                     "$(tcp $USER_UID $SITE 80)" internet "tcp/80"

echo
echo "Into privacy mode and out again, with the lock on and no tunnel:"
run lock on
tor_mode up > /dev/null
expect "in the mode the VPN lock stands down"              "$(lock_loaded)" ""
stream_on
tor_mode down > /dev/null
stream_off
expect "and it is back when the mode ends"                 "$(lock_loaded)" yes
check "with nothing in the clear in between"               "" ""
run lock off
says   "lock off opens the machine"                        "$said" 'Unlocked'
check "and it is open"                                     "$(tcp $USER_UID $SITE 80)" internet "tcp/80"

echo
echo "The command's old name (shadowos-vpn-killswitch):"
# The table it used to load, which let out DNS and anything to a VPN's port.
box nft -f - << 'EOF'
table inet killswitch {
    chain output {
        type filter hook output priority -100; policy drop;
        oifname "lo" accept
        udp dport { 53, 51820 } accept
    }
}
EOF
box bash "$work/shadowos-vpn-killswitch" enable > /dev/null 2>&1
expect "enable removes the old table and loads the lock"   "$(box nft list table inet killswitch > /dev/null 2>&1 && echo old)$(lock_loaded)" yes
forget
check "a name lookup does not leave, as it did before"     "$(udp $USER_UID $SITE 53)" ""
check "nor anything sent to a VPN's usual port"            "$(udp $USER_UID $SITE 51820)" ""
box bash "$work/shadowos-vpn-killswitch" disable > /dev/null 2>&1
check "disable opens the machine"                          "$(tcp $USER_UID $SITE 80)" internet "tcp/80"

echo
echo "Removing one (shadow-vpn forget):"
run up good
run forget good
says   "a connected tunnel is not removed"                 "$said" 'good is connected'
run down
run forget good
expect "a disconnected one is, with what was known of its server" \
    "$rc $(have -e "$work/wireguard/good.conf")$(have -e "$work/state/good")" "0 "

echo
echo "In all of the above:"
expect "shadow-vpn never called wg-quick"                  "$(cat "$work/wg-quick.log" 2> /dev/null)" ""

echo
if (( failed )); then
    echo "$failed of $total checks failed."
    exit 1
fi
echo "All $total checks passed."
