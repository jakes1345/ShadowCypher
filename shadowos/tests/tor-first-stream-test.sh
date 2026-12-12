#!/usr/bin/env bash
# Does the real Tor stay up behind the firewall of privacy and ghost mode?
#
#   sudo shadowos/tests/tor-first-stream-test.sh
#
# tor-firewall-test.sh has stand-ins play Tor. This one runs the tor that is
# installed, with the torrc the ISO ships and the rules privacy mode loads, in
# a network namespace with no way out. Tor never reaches its network here,
# which is the state it is easiest to crash in: see
# profile/airootfs/usr/local/bin/shadowos-tor-first-stream, which this tests.
#
# It first says whether the installed Tor still has the fault at all, so that
# the day it is fixed is the day this output says the workaround can go.
#
# Nothing on the machine running the test is touched outside two namespaces
# and a temporary directory, and no packet leaves them.
#
# Needs root, and: tor, ip, nft, ss, setpriv, openssl, base32.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root=$here/../profile/airootfs
TORRC=$root/etc/tor/torrc
RULES=$root/etc/shadowos/modes/privacy/tor.nft
TORWALL=$root/etc/shadowos/modes/_torwall.sh
FIRST=$root/usr/local/bin/shadowos-tor-first-stream

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo $0" >&2; exit 2; }
for tool in tor ip nft ss setpriv openssl base32 od; do
    command -v "$tool" > /dev/null || { echo "Missing: $tool" >&2; exit 2; }
done
id tor > /dev/null 2>&1 || { echo "There is no tor user; is the tor package installed?" >&2; exit 2; }

BOX="tbox$$" NET="tnet$$"
USER_UID=4302       # an ordinary user
ROUTER=10.77.0.1    # the router of the local network
WORLD=203.0.113.10  # an address "on the internet"; nothing answers there
work="$(mktemp -d)"
chmod 755 "$work"
tor_pid=""

cleanup() {
    local ns
    [[ -n $tor_pid ]] && kill -9 "$tor_pid" 2> /dev/null
    for ns in "$BOX" "$NET"; do
        ip netns pids "$ns" 2> /dev/null | xargs -r kill -9 2> /dev/null
        ip netns del "$ns" 2> /dev/null
    done
    rm -rf "$work"
}
trap cleanup EXIT

box() { ip netns exec "$BOX" "$@"; }
as() { local uid=$1; shift; box setpriv --reuid="$uid" --regid="$uid" --clear-groups "$@"; }

# ── The machine, and a network that leads nowhere ───────────────────────────
ip netns add "$BOX" && ip netns add "$NET" || exit 2
ip link add vbox netns "$BOX" type veth peer name vnet netns "$NET"
box ip link set lo up
box ip addr add 10.77.0.2/24 dev vbox
box ip link set vbox up
ip netns exec "$NET" ip link set lo up
ip netns exec "$NET" ip addr add "$ROUTER/24" dev vnet
ip netns exec "$NET" ip link set vnet up
box ip route add default via "$ROUTER"

# ── Tor ─────────────────────────────────────────────────────────────────────
tor_version=$(tor --version | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | head -n 1)
# shellcheck source=/dev/null
onions=$(source "$TORWALL" && onion_range "$TORRC")

# start_tor: the ISO's torrc, with its files in the temporary directory.
start_tor() {
    rm -rf "$work/tor"
    install -d -o tor -g tor -m 700 "$work/tor"
    # Not through box(): a function in the background is a shell of its own,
    # and its process id would not be Tor's.
    ip netns exec "$BOX" tor -f "$TORRC" --DataDirectory "$work/tor" \
        --Log "notice file $work/tor/notice.log" > "$work/tor.out" 2>&1 &
    tor_pid=$!
    # Part 1 expects Tor to die; the shell is not to announce it.
    disown "$tor_pid"
    for _ in $(seq 1 120); do
        if box ss -ltn 2> /dev/null | grep -q '127.0.0.1:9040 ' \
            && box ss -ltn 2> /dev/null | grep -q '127.0.0.1:9050 ' \
            && [[ -s $work/tor/control_auth_cookie ]]; then
            return 0
        fi
        kill -0 "$tor_pid" 2> /dev/null || break
        sleep 0.25
    done
    echo "Tor did not start:" >&2
    tail -n 15 "$work/tor.out" "$work/tor/notice.log" >&2 2> /dev/null
    exit 2
}
stop_tor() {
    [[ -n $tor_pid ]] || return 0
    kill -INT "$tor_pid" 2> /dev/null
    for _ in $(seq 1 100); do
        kill -0 "$tor_pid" 2> /dev/null || break
        sleep 0.1
    done
    kill -9 "$tor_pid" 2> /dev/null
    tor_pid=""
}
tor_is_up() { kill -0 "$tor_pid" 2> /dev/null && echo up || echo DOWN; }
# logged <pattern>: how many lines of Tor's log match.
logged() { grep -cE "$1" "$work/tor/notice.log" 2> /dev/null || true; }
# control <command>: what Tor's control port answers.
control() {
    local cookie
    cookie=$(od -An -tx1 -v "$work/tor/control_auth_cookie" | tr -d ' \n')
    box env LC_ALL=C timeout 5 bash -c '
        exec 3<> /dev/tcp/127.0.0.1/9051 || exit 1
        printf "AUTHENTICATE %s\r\n%s\r\nQUIT\r\n" "$0" "$1" >&3
        cat <&3' "$cookie" "$1" 2> /dev/null | tr -d '\r'
}

# ── What a program on the machine sees ──────────────────────────────────────
# reach <uid> <address> <port>: "refused" if the connection is refused, "closed"
# if it is taken and then shut, "held" if it is still open two seconds later.
reach() {
    local said
    said=$(as "$1" env LC_ALL=C timeout 8 bash -c '
        exec 3<> "/dev/tcp/$0/$1" || exit 0
        read -r -t 2 -u 3 _
        (( $? > 128 )) && echo held || echo closed' "$2" "$3" 2>&1)
    case $said in
        held | closed) echo "$said" ;;
        *"Connection refused"*) echo refused ;;
        *) echo "${said:-no answer}" ;;
    esac
}
# lookup <uid> <name>: the address a DNS query for the name comes back with,
# sent to the router as any program would send it.
lookup() {
    as "$1" env LC_ALL=C timeout 8 bash -c '
        packet="\x12\x34\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00"
        IFS=. read -ra labels <<< "$1"
        for label in "${labels[@]}"; do packet+=$(printf "\\\\x%02x" "${#label}")$label; done
        packet+="\x00\x00\x01\x00\x01"
        exec 5<> "/dev/udp/$0/53" || exit 1
        printf "$packet" >&5
        timeout 4 dd bs=512 count=1 <&5 2> /dev/null | od -An -tu1 -v | tr -s " \n" " " \
            | awk "{ if (NF > 16 && \$8 >= 1) printf \"%d.%d.%d.%d\n\", \$(NF-3), \$(NF-2), \$(NF-1), \$NF }"
        ' "$ROUTER" "$2" 2> /dev/null
}
# within <address> <network/bits>
within() {
    local a b c d n bits
    IFS=./ read -r a b c d <<< "$1" || return 1
    [[ $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo no; return; }
    local ip=$(( (a << 24) | (b << 16) | (c << 8) | d ))
    IFS=./ read -r a b c d bits <<< "$2"
    n=$(( (a << 24) | (b << 16) | (c << 8) | d ))
    (( (ip >> (32 - bits)) == (n >> (32 - bits)) )) && echo yes || echo no
}
# A v3 .onion name that is well formed (a real key, the right checksum) and
# belongs to nobody.
onion_name() {
    openssl genpkey -algorithm ed25519 -out "$work/key.pem" 2> /dev/null || return 1
    openssl pkey -in "$work/key.pem" -pubout -outform DER 2> /dev/null | tail -c 32 > "$work/pub"
    { printf '.onion checksum'; cat "$work/pub"; printf '\x03'; } | openssl dgst -sha3-256 -binary | head -c 2 > "$work/sum"
    echo "$({ cat "$work/pub" "$work/sum"; printf '\x03'; } | base32 -w0 | tr 'A-Z' 'a-z').onion"
}

failed=0 total=0
check() {
    local what=$1 got=$2 want=$3
    total=$((total + 1))
    if [[ $got == "$want" ]]; then
        printf '  ok    %s\n' "$what"
    else
        printf '  FAIL  %s\n          expected: %s\n          got:      %s\n' "$what" "$want" "$got"
        failed=$((failed + 1))
    fi
}

# ── 1. Does this Tor still have the fault? ──────────────────────────────────
echo "Tor $tor_version, left as it starts:"
start_tor
reach "$USER_UID" 127.0.0.1 9040 > /dev/null
sleep 2
if [[ $(tor_is_up) == DOWN ]]; then
    echo "  note  one connection straight to its transparent port and it is gone"
    echo "        ($(grep -m 1 -oE 'died: Caught signal [0-9]+' "$work/tor/notice.log" "$work/tor.out" 2> /dev/null | head -n 1 | sed 's/^[^:]*://')): shadowos-tor-first-stream is still needed"
    needed=1
else
    echo "  note  it survives a connection straight to its transparent port:"
    echo "        this Tor no longer needs shadowos-tor-first-stream"
    needed=0
fi
stop_tor

# ── 2. With the first connection made for it ────────────────────────────────
echo
echo "Tor $tor_version, after shadowos-tor-first-stream:"
start_tor
box nft -D tor_uid="$(id -u tor)" -D onion_net="$onions" -f "$RULES" || { echo "  FAIL  nft does not accept the rules"; exit 1; }
box "$FIRST" "$TORRC"
check "the script reaches Tor's SOCKS ports"                 "$?" 0
sleep 0.5
check "Tor holds no connection because of it"                "$(control 'GETINFO stream-status' | grep -c '^250-stream-status=$')" 1
check "and has built no circuit for it"                      "$(control 'GETINFO circuit-status' | grep -c '^250-circuit-status=$')" 1
check "and has nothing to say about it in its log"           "$(grep -E '\[(warn|err)\]' "$work/tor/notice.log" | grep -ciE 'socks|stream|bug|invalid')" 0

before=$(logged 'Rejecting request|Fetching original destination failed')
check "a connection straight to the transparent port is shut" "$(reach "$USER_UID" 127.0.0.1 9040)" closed
check "Tor is the one that turned it away"                    "$(( $(logged 'Rejecting request|Fetching original destination failed') > before ))" 1
sleep 1
check "and Tor is still up"                                   "$(tor_is_up)" up

before=$(logged 'Missing mapping for virtual address')
check "a .onion stand-in address Tor never gave out is shut"  "$(reach "$USER_UID" 127.200.1.2 80)" closed
check "Tor is the one that turned it away"                    "$(( $(logged 'Missing mapping for virtual address') > before ))" 1
sleep 1
check "and Tor is still up"                                   "$(tor_is_up)" up

before=$(logged 'Rejecting request')
check "the local network is refused"                          "$(reach "$USER_UID" "$ROUTER" 80)" refused
check "by the firewall: Tor never saw the connection"         "$(logged 'Rejecting request')" "$before"

name=$(onion_name)
address=$(lookup "$USER_UID" "$name")
check "a .onion name gets an address from $onions" "$(within "${address:-none}" "$onions")" yes
reach "$USER_UID" "${address:-127.192.0.1}" 80 > "$work/onion.reach" &
sleep 1
check "Tor knows which site a connection to it is for"        "$(control 'GETINFO stream-status' | grep -q "${name%.onion}" && echo yes)" yes
wait $!
check "and holds the connection while it looks for the site" "$(cat "$work/onion.reach")" held
check "the internet goes to Tor as well"                      "$(reach "$USER_UID" "$WORLD" 80)" held

check "Tor is the process that was started"                   "$(tor_is_up)" up
check "and never logged a crash"                              "$(logged 'died: Caught signal')" 0

# ── 3. The script and torrc ─────────────────────────────────────────────────
echo
echo "shadowos-tor-first-stream, given other torrcs (Tor listens on 9050 and 9152):"
try() { printf '%b' "$1" > "$work/torrc.try"; box "$FIRST" "$work/torrc.try"; echo $?; }
check "no SocksPort line: Tor's default port, 9050"           "$(try 'User tor\n')" 0
check "only the browser's port, with its flags"               "$(try 'SocksPort 127.0.0.1:9152 IPv6Traffic PreferIPv6\n')" 0
check "upper case, and a port nobody listens on beside it"    "$(try 'SOCKSPORT 9\nSocksPort localhost:9050\n')" 0
check "SOCKS switched off: nothing to do, and it says so"     "$(try 'SocksPort 0\n')" 1
check "a port nobody listens on"                              "$(try 'SocksPort 9\n')" 1
check "a socket in a file is left alone"                      "$(try 'SocksPort unix:/run/tor/socks\n')" 1
check "after all that, Tor is still up"                       "$(tor_is_up)" up
stop_tor

echo
if (( failed )); then
    echo "$failed of $total checks failed."
    echo "Tor's log:"; tail -n 25 "$work/tor/notice.log" | sed 's/^/    /'
    exit 1
fi
echo "All $total checks passed."
(( needed )) || echo "Tor $tor_version survives without the first connection: the workaround can be removed."
