#!/usr/bin/env bash
# Does the resolver ShadowOS ships start, and do its servers answer?
#
#   sudo shadowos/tests/dns-test.sh
#
# Outside privacy and ghost mode every name is looked up by dnscrypt-proxy on
# 127.0.0.1, with the file in profile/airootfs/etc/dnscrypt-proxy. That file
# was once one the ISO's dnscrypt-proxy could not read: it stopped at the
# first setting it did not understand, at every start, and nothing on the ISO
# could look up a name. Nothing noticed, because nothing ran it.
#
# This runs the dnscrypt-proxy that is installed on the file as it is:
#
#   - it reads the file, and keeps every resolver the file names;
#   - with no network at all, which is how a live system starts, it listens
#     at once and is still there later;
#   - every choice of resolvers shadowos-setup offers is one dnscrypt-proxy
#     starts with: three of them once stopped it, and with it every lookup;
#   - with a network, every resolver in the file answers on its own, and so
#     does the file as a whole, as it ships and as each of those choices
#     leaves it.
#
# The last part asks real resolvers a real question (example.com), so it needs
# the internet. It fails when a resolver is gone or shows another key than the
# file has for it, and that is the day its entry has to be replaced.
# DNS_TEST_OFFLINE=1 leaves that part out, for a machine without a network.
#
# It also runs the resolvconf that is installed (openresolv, as on the ISO) on
# the profile's /etc/resolvconf.conf and /etc/resolv.conf: a VPN tunnel's
# resolver, handed over the way shadow-vpn hands it, has to be asked first
# while the tunnel is up, and be gone again afterwards.
#
# Nothing on the machine running the test is touched outside two namespaces of
# its own (one without a network, one where /etc/resolv.conf is the
# profile's), a temporary directory and a few ports on 127.0.0.1.
#
# Needs root, and: dnscrypt-proxy, openresolv, ip, ss, dig, unshare.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root=$here/../profile/airootfs
CONFIG=$root/etc/dnscrypt-proxy/dnscrypt-proxy.toml
RESOLV=$root/etc/resolv.conf
RESOLVCONF=$root/etc/resolvconf.conf
BROWSER=$root/etc/librewolf/defaults/pref/shadowos.js
SETUP=$root/usr/local/bin/shadowos-setup

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo $0" >&2; exit 2; }
for tool in dnscrypt-proxy resolvconf ip ss dig unshare; do
    command -v "$tool" > /dev/null || { echo "Missing: $tool" >&2; exit 2; }
done
# systemd has a resolvconf of its own, which writes no file and reads no
# /etc/resolvconf.conf. It is not what ShadowOS ships.
resolvconf --version 2> /dev/null | grep -q '^openresolv' || { echo "The resolvconf installed here is not openresolv's." >&2; exit 2; }

BOX="dnsbox$$"
NAME=example.com
work="$(mktemp -d)"
pids=()

cleanup() {
    local pid
    for pid in "${pids[@]}"; do kill -9 "$pid" 2> /dev/null; done
    ip netns pids "$BOX" 2> /dev/null | xargs -r kill -9 2> /dev/null
    ip netns del "$BOX" 2> /dev/null
    rm -rf "$work"
}
trap cleanup EXIT

failed=0 total=0
ok()    { total=$((total + 1)); printf '  ok    %s\n' "$1"; }
bad()   { total=$((total + 1)); failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"; shift; (( $# )) && printf '          %s\n' "$@"; }
check() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "got [$2], and should have got [$3]"; fi; }
box()   { ip netns exec "$BOX" "$@"; }
# stop <pid>: end a dnscrypt-proxy this test started, and wait until it is gone.
stop()  { kill "$1" 2> /dev/null; wait "$1" 2> /dev/null; }
# nameservers <file>: who a resolv.conf sends lookups to, in its order.
nameservers() { awk '$1 == "nameserver" { print $2 }' "$1" 2> /dev/null | paste -sd' '; }

# A machine with no network: loopback and nothing else.
ip netns add "$BOX" || exit 2
box ip link set lo up

echo "dnscrypt-proxy $(dnscrypt-proxy -version 2> /dev/null), on $(realpath --relative-to="$here/.." "$CONFIG")"

# ── 1. The file ──────────────────────────────────────────────────────────────
echo
echo "The file:"
said=$(box dnscrypt-proxy -config "$CONFIG" -check 2>&1)
if [[ $? -eq 0 ]]; then
    ok "dnscrypt-proxy reads it"
else
    bad "dnscrypt-proxy reads it" "$(grep -E 'FATAL|ERROR' <<< "$said" | head -n 3 | cut -c1-200)"
fi

# The resolvers the file carries, each with the stamp that says where it is
# and what it has to show.
mapfile -t entries < <(sed -n "s/^\[static\.'\([^']*\)'\]$/\1/p" "$CONFIG")
stamp_of() { awk -v want="[static.'$1']" '$0 == want { found = 1; next } found && /^stamp[ =]/ { gsub(/^[^'\'']*'\''|'\''.*$/, ""); print; exit }' "$CONFIG"; }
if (( ${#entries[@]} >= 2 )); then
    ok "it carries its resolvers itself (${#entries[@]} of them), so none has to be found on the network first"
else
    bad "it carries its resolvers itself, so none has to be found on the network first" "found ${#entries[@]} [static] entries"
fi
check "and has no list of resolvers to download before it can start" "$(grep -cE '^\[sources' "$CONFIG")" 0

# The resolvers it uses, out of those it carries: the others are there for
# shadowos-setup to choose. What is left after the file's own demands
# (DNSSEC, no logging, no filtering) have been applied to them: a resolver
# that does not meet them is dropped without a word.
named_in() { sed -n '/^server_names *= *\[/,/\]/p' "$1" | grep -o "'[^']*'" | tr -d "'" | sort | paste -sd' '; }
left_of() { box dnscrypt-proxy -config "$1" -list 2> /dev/null | sort | paste -sd' '; }
check "every resolver it names passes its own demands"        "$(left_of "$CONFIG")" "$(named_in "$CONFIG")"
check "and is one it carries"                                 "$(comm -23 <(named_in "$CONFIG" | tr ' ' '\n') <(printf '%s\n' "${entries[@]}" | sort) | paste -sd' ')" ""

listen=$(sed -n "s/^listen_addresses *= *\['\([^']*\)'\].*/\1/p" "$CONFIG")
check "it listens on this machine only"                       "$listen" "127.0.0.1:53"
check "which is where /etc/resolv.conf sends every lookup"    "$(nameservers "$RESOLV")" "127.0.0.1"
# resolvconf will not touch a file whose first line is not its own, and a VPN
# tunnel's resolver would then be left out.
check "in a file resolvconf takes for its own"                "$(head -n 1 "$RESOLV" 2> /dev/null)" "# Generated by resolvconf"
# The browser has DNS over HTTPS of its own. Told to use nothing else (3), and
# given a resolver that is not there, it finds no name at all; told to try it
# first (2), it goes around this resolver, and around Tor in privacy mode.
check "and LibreWolf leaves its lookups to the machine (network.trr.mode 5)" \
    "$(sed -n 's/^pref("network\.trr\.mode", *\([0-9]*\));.*/\1/p' "$BROWSER" 2> /dev/null | paste -sd' ')" 5

# ── The choices in shadowos-setup ────────────────────────────────────────────
# shadowos-setup writes the resolvers somebody chooses into the file. It is run
# here as it is, on a copy of the file; what it calls on a real system (sudo,
# systemctl, shadow-mode) is played by stand-ins.
echo
echo "The choices in shadowos-setup:"
stand_ins=$work/stand-ins
mkdir -p "$stand_ins" "$work/home"
printf '#!/bin/sh\nexec "$@"\n' > "$stand_ins/sudo"
printf '#!/bin/sh\nexit 0\n' > "$stand_ins/shadow-mode"
cat > "$stand_ins/systemctl" << 'EOF'
#!/bin/sh
# Starts nothing, and says that nothing started where the test asks for that.
[ "$RESOLVER_STARTS" = no ] && case $1 in restart | is-active) exit 3 ;; esac
exit 0
EOF
chmod +x "$stand_ins"/*
# choose <answer>: what shadowos-setup makes of the file for it, in $chosen,
# and what it says, in $said.
export RESOLVER_STARTS=yes
choose() {
    chosen=$work/chosen-$1.toml
    cp "$CONFIG" "$chosen"
    printf 'MODE="normal"\nDNS="%s"\nAPPS=""\nAI="no"\n' "$1" > "$work/answers.conf"
    said=$(HOME=$work/home XDG_CONFIG_HOME=$work/home/.config SHADOWOS_DNSCRYPT_CONF=$chosen PATH="$stand_ins:$PATH" \
        bash "$SETUP" --apply "$work/answers.conf" 2>&1 | sed 's/\x1b\[[0-9;]*m//g')
}
mapfile -t choices < <(sed -n '/^DNS_CHOICES=(/,/^)/p' "$SETUP" | sed -n 's/^ *"\([^|"]*\)|.*/\1/p')
if (( ${#choices[@]} >= 1 )); then ok "it offers some (${choices[*]})"; else bad "it offers some" "none found in $SETUP"; fi
for choice in "${choices[@]}"; do
    choose "$choice"
    left=$(left_of "$chosen")
    if [[ -n $left && $left == "$(named_in "$chosen")" ]] && box dnscrypt-proxy -config "$chosen" -check > /dev/null 2>&1; then
        ok "$choice: dnscrypt-proxy starts with it, and with every resolver it names ($(wc -w <<< "$left"))"
    else
        bad "$choice: dnscrypt-proxy starts with it, and with every resolver it names" \
            "it names [$(named_in "$chosen")], of which are left [$left]" \
            "$(box dnscrypt-proxy -config "$chosen" -check 2>&1 | grep -E 'FATAL|ERROR' | head -n 2 | cut -c1-200)"
    fi
    check "$choice: and shadowos-setup says it is set"        "$(grep -c "✓ DNS: $choice\$" <<< "$said")" 1
done
choose mullvad
check "an answer saved when there were others is taken for the default" "$(named_in "$chosen")" "$(named_in "$CONFIG")"
RESOLVER_STARTS=no choose "${choices[-1]}"
if [[ $(sha256sum < "$chosen") == "$(sha256sum < "$CONFIG")" ]]; then
    ok "when dnscrypt-proxy does not start with a choice, the file is put back"
else
    bad "when dnscrypt-proxy does not start with a choice, the file is put back" "not in the file as it ships: $(grep -vxFf "$CONFIG" "$chosen" | head -n 6 | paste -sd" ")"
fi
check "and shadowos-setup says so, not that it is set"        "$(grep -c 'DNS is back to what it was' <<< "$said") $(grep -c '✓ DNS:' <<< "$said")" "1 0"

# ── 2. A VPN tunnel's resolver ───────────────────────────────────────────────
# shadow-vpn hands the DNS setting of a tunnel to resolvconf, and takes it
# back when the tunnel goes. What resolvconf makes of it is decided by
# /etc/resolvconf.conf: as openresolv comes, a resolver on 127.0.0.1 is
# written first and no other one after it, the tunnel's included.
#
# resolvconf writes the /etc/resolv.conf of the machine it runs on. So it runs
# where that file and /etc/resolvconf.conf are the profile's, where it has no
# record of other networks and no service to tell, and where nothing it
# writes is kept: a mount namespace with an empty /run.
TUNNEL_DNS=10.98.0.1
tunnel_trial() {
    local file
    file=$(realpath -m /etc/resolv.conf)
    mount -t tmpfs tmpfs /run || return
    # Where /etc/resolv.conf is a link into /run, what it points to went with
    # the old /run.
    mkdir -p "${file%/*}" && touch "$file" || return
    cp "$RESOLV" /run/as-shipped || return
    mount --bind /run/as-shipped "$file" || return
    mount --bind "$RESOLVCONF" /etc/resolvconf.conf || return
    printf 'nameserver %s\n' "$TUNNEL_DNS" | resolvconf -a shadowos-test -m 0 -x || echo "resolvconf -a ended with $?"
    echo "up $(nameservers /etc/resolv.conf)"
    resolvconf -d shadowos-test -f || echo "resolvconf -d ended with $?"
    echo "down $(nameservers /etc/resolv.conf)"
}
export -f tunnel_trial nameservers
export RESOLV RESOLVCONF TUNNEL_DNS

echo
echo "A VPN tunnel's resolver, handed to resolvconf as shadow-vpn hands it:"
trial=$(unshare --mount bash -c tunnel_trial 2>&1)
up=$(sed -n 's/^up //p' <<< "$trial") down=$(sed -n 's/^down //p' <<< "$trial")
mapfile -t other < <(grep -vE '^(up|down)( |$)' <<< "$trial" | head -n 3 | cut -c1-200)
if [[ $up == "$TUNNEL_DNS 127.0.0.1" ]]; then
    ok "it is asked first while the tunnel is up, with this machine's own behind it"
else
    bad "it is asked first while the tunnel is up, with this machine's own behind it" \
        "/etc/resolv.conf asked [$up], and should have asked [$TUNNEL_DNS 127.0.0.1]" "${other[@]}"
fi
if [[ $down == "127.0.0.1" ]]; then
    ok "and this machine's own is all that is left when the tunnel goes"
else
    bad "and this machine's own is all that is left when the tunnel goes" \
        "/etc/resolv.conf asked [$down], and should have asked [127.0.0.1]" "${other[@]}"
fi

# ── 3. With no network ───────────────────────────────────────────────────────
echo
echo "Started with no network, as a live system starts:"
box dnscrypt-proxy -config "$CONFIG" > "$work/offline.log" 2>&1 &
offline=$!
pids+=("$offline")
listening() { box ss -H -l"$1"n 'sport = :53' 2> /dev/null | grep -q '127\.0\.0\.1:53 '; }
waited=0
until listening u || (( waited >= 5 )); do sleep 1; waited=$((waited + 1)); done
if listening u && listening t; then
    ok "it listens at once (within $waited s), without waiting for a network"
else
    bad "it listens at once, without waiting for a network" "after $waited s nothing listens on 127.0.0.1:53; it said:" \
        "$(tail -n 4 "$work/offline.log" | cut -c1-200)"
fi
sleep 15
if kill -0 "$offline" 2> /dev/null; then
    ok "and has not given up a quarter of a minute later"
else
    bad "and has not given up a quarter of a minute later" "it ended, and said:" "$(tail -n 4 "$work/offline.log" | cut -c1-200)"
fi
check "nor said that anything was fatal"                      "$(grep -c 'FATAL' "$work/offline.log")" 0
stop "$offline"

# ── 4. With a network ────────────────────────────────────────────────────────
# asks <port>: does the dnscrypt-proxy on that port come back with an address
# for the name? It gets half a minute: the first answer needs the resolver's
# certificate fetched first.
asks() {
    local port=$1 tries=0 answer
    while (( tries < 6 )); do
        answer=$(dig +short +tries=1 +time=4 -p "$port" @127.0.0.1 "$NAME" A 2> /dev/null | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1)
        [[ -n $answer ]] && { echo "$answer"; return 0; }
        tries=$((tries + 1))
        sleep 1
    done
    return 1
}

if [[ ${DNS_TEST_OFFLINE:-} == 1 ]]; then
    echo
    echo "With a network: left out (DNS_TEST_OFFLINE=1). Whether the resolvers answer was not checked."
else
    echo
    echo "With a network, asked for $NAME:"
    port=5390
    # one_answers <entry> <log level>: with that resolver and no other. The
    # answer is left in $answer, and what dnscrypt-proxy said in a log.
    one_answers() {
        local entry=$1 one status=0
        port=$((port + 1))
        cat > "$work/one.toml" << EOF
listen_addresses = ['127.0.0.1:$port']
server_names = ['$entry']
netprobe_timeout = 0
ignore_system_dns = true
log_level = $2

[static.'$entry']
stamp = '$(stamp_of "$entry")'
EOF
        dnscrypt-proxy -config "$work/one.toml" > "$work/$entry.log" 2>&1 &
        one=$!
        pids+=("$one")
        answer=$(asks "$port") || status=1
        stop "$one"
        return "$status"
    }
    silent=()
    for entry in "${entries[@]}"; do
        if one_answers "$entry" 2; then ok "$entry answers ($answer)"; else silent+=("$entry"); fi
    done
    # A resolver can be out for some minutes, or have had enough of the address
    # this is asked from, without being gone. One that is gone, or has another
    # key now, is still that after all of these.
    for minutes in 1 5; do
        (( ${#silent[@]} )) || break
        echo "  ...   no answer in half a minute from ${silent[*]}; asking again in $minutes min"
        sleep $((minutes * 60))
        still=()
        for entry in "${silent[@]}"; do
            if one_answers "$entry" 0; then ok "$entry answers ($answer), asked again"; else still+=("$entry"); fi
        done
        silent=("${still[@]}")
    done
    for entry in "${silent[@]}"; do
        bad "$entry answers" "no answer in half a minute, three times. dnscrypt-proxy said:" \
            "$(grep -vE 'Now listening|Hot reload|Firefox workaround|load balancing' "$work/$entry.log" | tail -n 12 | cut -c1-200)" \
            "If this resolver is gone or has changed its key or certificate, copy its entry in" \
            "dnscrypt-proxy.toml again from the list named there, or take it out."
    done

    port=$((port + 1))
    sed "s/^listen_addresses *=.*/listen_addresses = ['127.0.0.1:$port']/" "$CONFIG" > "$work/whole.toml"
    dnscrypt-proxy -config "$work/whole.toml" > "$work/whole.log" 2>&1 &
    whole=$!
    pids+=("$whole")
    if answer=$(asks "$port"); then
        ok "the file as it ships answers ($answer)"
    else
        bad "the file as it ships answers" "no answer in half a minute. dnscrypt-proxy said:" "$(tail -n 4 "$work/whole.log" | cut -c1-200)"
    fi
    stop "$whole"

    # And as each choice in shadowos-setup leaves it. isitblocked.org is
    # Quad9's own name for trying out whether its blocking is on.
    declare -A blocked=()
    for choice in "${choices[@]}"; do
        port=$((port + 1))
        choose "$choice"
        sed -i "s/^listen_addresses *=.*/listen_addresses = ['127.0.0.1:$port']/" "$chosen"
        dnscrypt-proxy -config "$chosen" > "$work/chosen.log" 2>&1 &
        one=$!
        pids+=("$one")
        if answer=$(asks "$port"); then
            ok "with $choice chosen, it answers ($answer)"
        else
            bad "with $choice chosen, it answers" "no answer in half a minute. dnscrypt-proxy said:" "$(tail -n 4 "$work/chosen.log" | cut -c1-200)"
        fi
        blocked[$choice]=$(dig +tries=2 +time=5 -p "$port" @127.0.0.1 isitblocked.org A 2> /dev/null | sed -n 's/.*status: \([A-Z]*\),.*/\1/p' | head -n 1)
        stop "$one"
    done
    check "and only the one that blocks says that Quad9's test name for a blocked site does not exist" \
        "$(for choice in "${choices[@]}"; do printf '%s ' "$choice:${blocked[$choice]:-nothing}"; done)" "quad9:NOERROR quad9-malware:NXDOMAIN "
fi

echo
if (( failed )); then
    echo "$failed of $total checks failed."
    exit 1
fi
echo "All $total checks passed."
