#!/usr/bin/env bash
# The half of boot-test.sh that runs inside the booted ShadowOS: as root, from
# the service boot-test.sh hands the machine. What it prints goes to the
# second serial port, where boot-test.sh reads it. When it is done it switches
# the machine off.
#
# It holds ShadowOS to what it says about itself, on the system as it runs:
#
#   - it starts, and nothing it was meant to start has failed;
#   - the hardening it lists is in force on the kernel it booted;
#   - shadow-vpn, as installed, connects a tunnel, and nothing leaves around it;
#   - privacy mode, as installed, lets nothing leave except through Tor;
#   - Wi-Fi, on simulated adapters and an access point: an adapter plugged in
#     is taken up, joining works, nothing goes out on the air with the address
#     an adapter was made with or with an ID made from it, the machine's name
#     is not sent, the addresses and the ID it gives when it asks for IPv6
#     settings are new each time, and ghost mode forgets a
#     network joined while it lasts;
#   - a USB device plugged in works, except while privacy mode is on: then it
#     is blocked, and stays blocked.
#
# "Outside" is the gateway of the machine's network, 10.0.2.2, which answers
# pings. Nothing the test does needs the internet.
set -uo pipefail
# Nothing here may wait for a key: no pagers, and no colours for a log.
export PAGER=cat SYSTEMD_PAGER=cat SYSTEMD_COLORS=0 NO_COLOR=1 TERM=dumb

echo "ShadowOS boot test, inside the machine"
echo "$(. /etc/os-release && echo "$PRETTY_NAME"), kernel $(uname -r), $(systemctl --version | head -n 1 | cut -d' ' -f1,2)"

# How much longer than on real hardware to wait for things: an emulated
# machine is slow, and boot-test.sh says how slow.
patience=$(cat "${CREDENTIALS_DIRECTORY:-/nonexistent}/shadowos.boot-test.patience" 2> /dev/null || true)
[[ $patience =~ ^[0-9]+$ ]] && (( patience > 0 )) || patience=1

OUTSIDE=10.0.2.2
work=/run/shadowos-boot-test
# tshark may read captures in /tmp and nowhere else (AppArmor sees to that).
air=$(mktemp -d /tmp/shadowos-boot-test.XXXXXX)
mkdir -p "$work"
chmod 700 "$work"
# Every name anything on this machine looks up goes to the resolver on the
# loopback device. Listened to from here on; read before the test opens
# anything itself.
tcpdump -i lo -s 0 -U -w - "dst port 53" > "$air/asked.pcap" 2> /dev/null &

failed=0 total=0
ok()   { total=$((total + 1)); printf '  ok    %s\n' "$1"; }
bad()  { total=$((total + 1)); failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"; shift; (( $# )) && printf '          %s\n' "$@"; }
# expect <what> <got> <want>
expect() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "got [$2], and should have got [$3]"; fi; }
# went <what>: the last run succeeded; if not, what it said.
run()  { said=$("$@" 2>&1); rc=$?; }
went() { if (( rc == 0 )); then ok "$1"; else bad "$1" "it ended with $rc and said:" "$said"; fi; }
# within <seconds> <command>: true as soon as the command is, for that long.
within() {
    local limit=$(( $1 * patience )) start=$SECONDS
    shift
    until "$@" > /dev/null 2>&1; do
        (( SECONDS - start >= limit )) && return 1
        sleep 1
    done
}
# says <what> <text> <pattern>: the text has a line that matches.
says() { if grep -qE -- "$3" <<< "$2"; then ok "$1"; else bad "$1" "nothing matching [$3] in:" "$(head -n 6 <<< "$2")"; fi; }
# reaches <address> [user]: "yes" if a ping gets there and back, "no" if not.
reaches() {
    local address=$1 user=${2:-root}
    if runuser -u "$user" -- ping -c 1 -W $(( 3 * patience )) "$address" > /dev/null 2>&1; then echo yes; else echo no; fi
}
# nothing_failed <what>: no service has failed; if one has, which, and what it said.
nothing_failed() {
    local broken unit
    broken=$(systemctl list-units --failed --plain --no-legend --no-pager 2> /dev/null | awk '{ print $1 }')
    if [[ -z $broken ]]; then ok "$1"; return; fi
    bad "$1" "failed: $(paste -sd' ' <<< "$broken")"
    for unit in $broken; do
        journalctl -b -u "$unit" --no-pager -o cat -n 8 2>&1 | cut -c1-200 | sed "s/^/          $unit: /"
    done
}
# What AppArmor has refused so far to programs that belong to no login: the
# system's own, and what this test runs. With auditd running the kernel hands
# its audit messages to it, and without it they are in the kernel's own log.
#
# The desktop's programs are left out. They start while this test runs, and
# AppArmor's own profile for fusermount3 refuses them two capabilities on
# purpose (the profile says so, and that nothing is known to break). A refusal
# is told apart by the login session in the record of the system call it came
# with, which has the same number; one that came with no such record counts.
denials() {
    {
        cat /var/log/audit/audit.log 2> /dev/null
        journalctl -k -b --no-pager -o cat 2> /dev/null
    } | awk '
        match($0, /audit\([0-9.]+:[0-9]+\)/) {
            event = substr($0, RSTART, RLENGTH)
            if ($0 ~ /apparmor="DENIED"/) { line[++n] = $0; of[n] = event }
            else if (match($0, / ses=[0-9]+/)) session[event] = substr($0, RSTART + 5, RLENGTH - 5)
        }
        END {
            for (i = 1; i <= n; i++)
                if (!(of[i] in session) || session[of[i]] == 4294967295) print substr(line[i], 1, 240)
        }'
}

# ── It starts ────────────────────────────────────────────────────────────────
echo
echo "ShadowOS starts:"
settled() { [[ $(systemctl is-system-running 2> /dev/null) != @(starting|initializing) ]]; }
if within 300 settled; then
    ok "it finishes starting ($(cut -d. -f1 /proc/uptime) seconds after the kernel)"
else
    bad "it finishes starting" "still starting after $(cut -d. -f1 /proc/uptime) seconds, waiting for:" \
        "$(systemctl list-jobs --no-legend --no-pager 2>&1 | head -n 12)"
fi
nothing_failed "nothing it started has failed"
expect "the default boot entry is the hardened kernel" "$(uname -r | grep -c hardened)" 1
# ShadowOS has its own kernel. Arch's hardened one takes its place in a release when it
# has a newer version and ours has not followed; the package's version tells which it is.
kernel=""
[[ ! $(pacman -Q linux-hardened 2> /dev/null) =~ hardened[0-9]+\.[0-9]+- ]] || kernel=linux-hardened
[[ -z $kernel ]] || expect "and it is ShadowOS's own" "$(uname -r | grep -c shadowos)" 1

# ── Its own packages ─────────────────────────────────────────────────────────
# ShadowOS's own programs and settings are in the image as packages, the ones
# an installed system is updated with. A file that is only copied in is never
# updated again, and one copied in beside the packaged one hides it.
echo
echo "ShadowOS is made of its own packages:"
# rnp is the OpenPGP library shadowcypher needs, which Arch does not package;
# packaging/arch builds it with the rest. The kernel is one of them unless it is Arch's.
ours=$(pacman -Qq 2> /dev/null | grep -xE "shadowos-.+|shadowcypher|rnp${kernel:+|$kernel}")
expect "pacman knows them: the base, the tools, the app, the keyring, the servers and the release" \
    "$(grep -xE 'shadowos-(base|tools|keyring|mirrorlist|release)|shadowcypher' <<< "$ours" | sort | paste -sd' ')" \
    "shadowcypher shadowos-base shadowos-keyring shadowos-mirrorlist shadowos-release shadowos-tools"
# What the build changes after installing a package, the next version of the
# package would undo. Settings a package marks as the system's own to change
# are not counted: pacman keeps those.
# shellcheck disable=SC2086
altered=$(pacman -Qkk $ours 2>&1 | grep -vE '^backup file: |: [0-9]+ total files, 0 altered files$|^warning: database file for ')
if [[ -n $ours && -z $altered ]]; then
    ok "every file of theirs is as its package installed it"
else
    bad "every file of theirs is as its package installed it" "$(head -n 12 <<< "$altered")"
fi
expect "shadow-mode is the one from shadowos-tools" \
    "$(command -v shadow-mode) $(pacman -Qqo "$(command -v shadow-mode)" 2> /dev/null)" "/usr/bin/shadow-mode shadowos-tools"
hiding=""
for file in /usr/local/bin/*; do
    # Protected, the mode has the browser opened in its sandbox by such a link.
    [[ $(readlink "$file") == /usr/bin/firejail ]] && continue
    [[ -e /usr/bin/${file##*/} ]] && hiding+=" ${file##*/}"
done
expect "nothing in /usr/local/bin hides a packaged program" "${hiding# }" ""
# The installer is the exception: it belongs to the medium, and takes itself
# out of what it installs. Its own list says which files those are.
stays=$(sed -n '/^LIVE_ONLY=(/,/^)/p' "$(command -v shadowos-install-to-disk)" | grep -oE '/usr/local/bin/[^[:space:]]+' | sort)
copied=$(find /usr/local/bin -mindepth 1 -name 'shadow*' | sort)
expect "what is copied in there is the installer, which stays on the medium" \
    "$(comm -23 <(echo "$copied") <(echo "$stays") | paste -sd' ')" ""
expect "it says which release of ShadowOS it is" "$(shadowos-releases 2>&1 | grep -cE '^ShadowOS 20[0-9]{2}\.[0-9]{2}\.[0-9]{2}(\.[0-9]+)?, with Arch')" 1
expect "it is updated from ShadowOS's releases, where packages and lists have to be signed" \
    "$(pacman-conf --repo=shadowos-system 2> /dev/null | grep -E '^(SigLevel = .*Required|Server)' | sort | paste -sd' ')" \
    "Server = https://shadowcypher.site/os/stable/x86_64 SigLevel = DatabaseRequired SigLevel = PackageRequired"
expect "the build's own copy of the release is not in the settings" "$(cat /etc/pacman.conf /etc/pacman.d/shadowos-* 2> /dev/null | grep -cE '^[^#]*file://')" 0

# ── Where the rest came from ─────────────────────────────────────────────────
# Everything else on the image is other people's software, and it is accounted
# for. pacman records how it checked each package it installed: every one has
# to have come in on the signature of an Arch packager, except ShadowOS's own,
# which the build may have just made. The image trusts no repository but Arch's two
# and ShadowOS's, which comes before them, no account on it trusts an SSH key, and
# what was kept off it has not come back as something else's dependency.
echo
echo "Everything else on it is accounted for:"
unsigned=$(LC_ALL=C pacman -Qi 2> /dev/null | awk -F' *: ' '$1 == "Name" { name = $2 } $1 == "Validated By" && $2 !~ /(^| )Signature$/ { print name }' | grep -vxFf <(echo "$ours") | paste -sd' ')
expect "every package was installed on a packager's signature, but ShadowOS's own" "$unsigned" ""
expect "pacman takes packages from ShadowOS's releases and Arch's repositories, and no other" \
    "$(pacman-conf --repo-list 2> /dev/null | paste -sd' ')" "shadowos-system core extra"
expect "no account lets anybody in with an SSH key" \
    "$(find /root /home /etc/skel -maxdepth 3 -name 'authorized_keys*' -exec grep -lE '^[[:space:]]*[^#[:space:]]' {} + 2> /dev/null | paste -sd' ')" ""
expect "the SSH server is off"                             "$(systemctl is-enabled sshd.service 2>&1) $(systemctl is-active sshd.service 2>&1)" "disabled inactive"
# An app store, a second set of Qt, a whole browser engine nothing shows, a
# Windows-share client, a log watcher with nothing to watch, a second program
# to run Wi-Fi, a memory wiper
# the kernel has made redundant: each was on the image once.
expect "what was taken off for want of a use is not back" \
    "$(pacman -Qq flatpak qt5-base qt6-webengine smbclient fail2ban iwd secure-delete 2> /dev/null | paste -sd' ')" ""
expect "nothing is set to download software by itself" \
    "$(systemctl list-unit-files --no-legend 'shadowos-firstboot*' 2> /dev/null | wc -l) $(command -v pip pip3 2> /dev/null | wc -l)" "0 0"
# What stays on the machine: old temporary files, the index of the manual, and
# a look at the password files.
timers=$(systemctl list-units --type=timer --state=active --plain --no-legend 2> /dev/null | awk '{ print $1 }')
expect "no timer runs that would contact anybody" \
    "$(grep -cx 'systemd-tmpfiles-clean\.timer' <<< "$timers") [$(grep -vxE 'systemd-tmpfiles-clean\.timer|man-db\.timer|shadow\.timer|' <<< "$timers" | sort -u | paste -sd' ')]" "1 []"

# ── Its hardening ────────────────────────────────────────────────────────────
echo
echo "The hardening it lists is in force:"
# The boot entry lists the security modules in the order Arch documents, which
# includes "integrity". Only a kernel built to measure files (IMA) has that
# one, these are not, and asking for it changes nothing. The rest are counted
# on.
active=",$(cat /sys/kernel/security/lsm 2> /dev/null),"
missing=""
for module in landlock lockdown yama apparmor bpf; do
    [[ $active == *",$module,"* ]] || missing+=" $module"
done
if [[ -z $missing ]]; then
    ok "the kernel's security modules are active (landlock, lockdown, yama, apparmor, bpf)"
else
    bad "the kernel's security modules are active (landlock, lockdown, yama, apparmor, bpf)" "active: [$(cat /sys/kernel/security/lsm 2>&1)], missing:$missing"
fi
expect "AppArmor is on"                                    "$(cat /sys/module/apparmor/parameters/enabled 2> /dev/null)" Y
enforced=$(grep -c '(enforce)' /sys/kernel/security/apparmor/profiles 2> /dev/null || true)
if (( enforced > 0 )); then ok "and enforces its profiles ($enforced of them)"; else bad "and enforces its profiles" "no profile is in enforce mode"; fi

# A setting the kernel does not have is a failure too, with one exception: a
# kernel built without kexec has no switch to turn kexec off with.
no_kexec() { [[ -r /proc/config.gz ]] && ! grep -q '^CONFIG_KEXEC_CORE=y' <<< "$(zcat /proc/config.gz)"; }
wrong=()
while IFS= read -r line; do
    [[ $line =~ ^[[:space:]]*([a-z][a-z0-9_./-]*)[[:space:]]*=[[:space:]]*(.*[^[:space:]])[[:space:]]*$ ]] || continue
    key=${BASH_REMATCH[1]} want=$(xargs <<< "${BASH_REMATCH[2]}")
    if [[ ! -e /proc/sys/${key//.//} ]]; then
        [[ $key == kernel.kexec_load_disabled ]] && no_kexec && continue
        wrong+=("$key is not a setting this kernel has")
        continue
    fi
    got=$(sysctl -n "$key" 2>&1 | xargs)
    [[ $got == "$want" ]] || wrong+=("$key is [$got], and should be [$want]")
    # The first number of kernel.printk is set once more after this file was
    # applied: when the boot screen goes, Plymouth puts back what it found,
    # and what it found is what the boot entry's kernel options say.
    if [[ $key == kernel.printk && $got != "$want" && ${got#* } == "${want#* }" ]]; then
        wrong+=("its first number comes back from the boot entry when the boot screen goes: this entry needs loglevel=${want%% *}," \
                "and has [$(grep -oE '(^| )(quiet|loglevel=[0-9]+)' /proc/cmdline | xargs)]")
    fi
done < /etc/sysctl.d/99-shadowos.conf
if (( ${#wrong[@]} == 0 )); then
    ok "every kernel setting in /etc/sysctl.d/99-shadowos.conf is in effect"
else
    bad "every kernel setting in /etc/sysctl.d/99-shadowos.conf is in effect" "${wrong[@]}"
fi

expect "root cannot log in with a password"                "$(passwd -S root 2> /dev/null | awk '{ print $2 }')" L
# The live account's password is made up at every start. One in the image would
# be the same for everybody who has a copy of it.
image=/run/archiso/airootfs
expect "the image holds no password for the live account"  "$(awk -F: '$1 == "shadow" { print ($2 ~ /^[!*]/ ? "locked" : "has one") }' "$image/etc/shadow" 2>&1) $([[ -e $image/etc/shadowos/live-password ]] && echo "and a file with it" || echo "and no file")" "locked and no file"
live_password=$(cat /etc/shadowos/live-password 2> /dev/null)
expect "this start made one up, which only that account can read, and sudo takes it" \
    "$([[ $live_password =~ ^[a-z]{12}$ ]] && echo "12 letters" || echo "[$live_password]") $(stat -c '%U %a' /etc/shadowos/live-password 2>&1) $(sudo -u shadow sudo -k -S -p '' id -u <<< "$live_password" 2>&1 | tail -n 1)" \
    "12 letters shadow 400 0"
listening=$(ss -H -ltn 2> /dev/null | awk '{ print $4 }' | grep -vE '^(127\.[0-9.]+|\[::1\]|\[::ffff:127\.[0-9.]+\]):' | paste -sd' ')
expect "nothing listens for connections from other machines" "$listening" ""
# The kernel zeroes memory the moment it is released, so what a closed program
# held does not stay in RAM for whoever takes the machine next. The hardened
# kernel does it unasked and the stock one only when told, so every boot entry
# asks. The kernel says at its start what it will do.
expect "freed memory is wiped: the boot entry asks for it"  "$(grep -cw 'init_on_free=1' /proc/cmdline)" 1
expect "and the kernel says it does"                       "$({ journalctl -k -b -o cat; dmesg; } 2> /dev/null | grep -m 1 -oE 'heap free:(on|off)')" "heap free:on"
# It unpacks pages of swap in a buffer that is never given back.
expect "and zswap keeps none of it"                        "$(cat /sys/module/zswap/parameters/enabled 2>&1)" N
expect "memory is zeroed when it is handed out, too"       "$({ journalctl -k -b -o cat; dmesg; } 2> /dev/null | grep -m 1 -oE 'heap alloc:(on|off)')" "heap alloc:on"
# systemd switches these two on by itself on a first boot, which every start
# of a live system is, unless the image says otherwise. systemd-resolved
# answers name queries from the network (LLMNR, port 5355).
expect "NetworkManager is the only network manager running" "$(systemctl is-active systemd-networkd.service 2>&1)" inactive
expect "systemd-resolved is not running"                   "$(systemctl is-active systemd-resolved.service 2>&1)" inactive
expect "nothing answers name queries from the network (LLMNR)" "$(ss -H -lun 'sport = :5355' 2> /dev/null | wc -l)" 0
expect "the firewall refuses what comes in unasked"        "$(nft list chain inet shadowos input 2> /dev/null | grep -c 'policy drop')" 1

expect "the audit daemon is running"                       "$(systemctl is-active auditd.service 2>&1)" active
# Every rule ShadowOS lists is one the kernel now has. A rule the kernel
# refuses stops the ones after it from loading.
listed=$(grep -cE '^-[wa] ' /etc/audit/rules.d/shadowos.rules 2> /dev/null || true)
loaded=$(auditctl -l 2> /dev/null | grep -cE '^-[wa] ' || true)
if (( listed > 0 && loaded == listed )); then
    ok "with every rule in /etc/audit/rules.d/shadowos.rules loaded ($loaded of them)"
else
    bad "with every rule in /etc/audit/rules.d/shadowos.rules loaded" "the file lists $listed, the kernel has $loaded" \
        "$(journalctl -b -u audit-rules.service --no-pager -o cat -n 4 2>&1 | cut -c1-200)"
fi

# A card whose address was changed shows the one it was made with as permaddr.
cards=0 own=""
for card in /sys/class/net/*; do
    [[ -d $card/device ]] || continue
    cards=$((cards + 1))
    grep -q ' permaddr ' <<< "$(ip -o link show dev "${card##*/}")" || own+=" ${card##*/}"
done
if (( cards > 0 )) && [[ -z $own ]]; then
    ok "no network card shows the hardware address it was made with"
else
    bad "no network card shows the hardware address it was made with" "cards found: $cards; showing their own address:${own:- none}"
fi

resolvers=$(awk '$1 == "nameserver" { print $2 }' /etc/resolv.conf 2> /dev/null | paste -sd' ')
if [[ -n $resolvers && -z $(tr ' ' '\n' <<< "$resolvers" | grep -vE '^(127\.[0-9.]+|::1)$') ]]; then
    ok "names are looked up on this machine, not on the network's resolver"
else
    bad "names are looked up on this machine, not on the network's resolver" "/etc/resolv.conf asks [${resolvers:-nobody}]"
fi
expect "by dnscrypt-proxy, which is running"               "$(systemctl is-active dnscrypt-proxy.service 2>&1)" active
# There is no network here to reach its resolvers through. It has to be
# running all the same, so that names can be looked up the moment there is
# one: started without a network, it must neither wait for one before it
# listens nor give up.
answering() { grep -q '127\.0\.0\.1:53 ' <<< "$(ss -H -lun 'sport = :53' 2> /dev/null)"; }
if within 30 answering; then
    ok "and listening on 127.0.0.1, network or no network"
else
    bad "and listening on 127.0.0.1, network or no network" "what it said last:" \
        "$(journalctl -b -u dnscrypt-proxy.service --no-pager -o cat -n 5 2>&1 | cut -c1-200)"
fi

# ── Closed from the start ────────────────────────────────────────────────────
# A live system comes up with the Tor firewall in place and Tor waiting to be
# told how to connect. wire-test-inside.sh looks at what it sends from its first
# second. This is that it says so, and that the rest of the test, which needs
# the network open, gets it the way a person would.
echo
echo "Closed until somebody says how to connect:"
has_address() { grep -q ' inet ' <<< "$(ip -4 -o addr show scope global 2> /dev/null)"; }
if within 60 has_address; then ok "it is on the network"; else bad "it is on the network" "$(nmcli -t -f DEVICE,TYPE,STATE device 2>&1 | paste -sd' ')"; fi
expect "in privacy mode, which nobody had to switch on"    "$(cat /var/lib/shadowos/current-mode 2>&1)" privacy
expect "Tor is not running, and waits"                     "$(systemctl is-active tor.service 2>&1) $(shadow-connect --status 2>&1)" "inactive waiting"
expect "the outside is not reached, by root"               "$(reaches $OUTSIDE)" no
expect "nor by the live user"                              "$(reaches $OUTSIDE shadow)" no
run shadow-mode check
went "shadow-mode check agrees that nothing can leave"
expect "shadow-mode status says what it waits for"         "$(shadow-mode status 2>&1 | grep -c 'waiting for you to say how to connect')" 1
expect "the bar says that it is not connected"             "$(shadow-mode-bar | jq -r .class)" mode-waits
expect "USB is left open, for a keyboard that comes late or somebody's files" \
    "$(systemctl is-active usbguard.service 2>&1) $(cat /sys/bus/usb/devices/usb*/authorized_default 2> /dev/null | sort -u | paste -sd' ')" "inactive 1"
run shadow-mode normal
went "it can be told to do without Tor"
expect "which ends the waiting"                            "$(shadow-connect --status 2>&1) $(shadow-mode-bar | jq -r .class)" "off mode-normal"
expect "and opens the network"                             "$(reaches $OUTSIDE)" yes

# ── The network ──────────────────────────────────────────────────────────────
echo
echo "The network:"
# An address is all there is to wait for: the test's network hands out no
# gateway, because it leads nowhere.
connected() { grep -q ' inet ' <<< "$(ip -4 -o addr show scope global 2> /dev/null)"; }
if within 60 connected; then
    ok "a wired network comes up by itself, with an address from DHCP ($(ip -4 -o addr show scope global 2> /dev/null | awk '{ print $4; exit }'))"
else
    bad "a wired network comes up by itself, with an address from DHCP" "NetworkManager has:" \
        "$(nmcli -t -f DEVICE,TYPE,STATE device 2>&1 | paste -sd' ')" "$(ip -o addr show scope global 2>&1 | cut -c1-160)"
fi
# A card that something else switched on before NetworkManager found it is
# "connected (externally)" to NetworkManager, which then leaves it as it is:
# no DHCP, and none of the settings in /etc/NetworkManager.
left=$(nmcli -t -f TYPE,STATE,DEVICE device 2> /dev/null | awk -F: '$1 == "ethernet" && $2 != "connected" { print $3 " is " $2 }' | paste -sd';')
expect "brought up by NetworkManager, with its settings"   "${left:-every card}" "every card"
# IPv6, where the network offers it (the test's does: QEMU advertises a
# prefix). The machine makes its addresses from the router's advertisement,
# and uses a temporary one for connections out, which changes over time.
wired=$(nmcli -t -f DEVICE,TYPE device 2> /dev/null | awk -F: '$2 == "ethernet" { print $1; exit }')
v6() { ip -6 -o addr show dev "$wired" 2> /dev/null | grep -v 'scope link' | grep -v tentative; }
if within 60 v6; then
    ok "the wired network gives it an IPv6 address too ($(v6 | awk '{ print $4; exit }'))"
else
    bad "the wired network gives it an IPv6 address too" "it has: $(ip -6 -o addr show dev "$wired" 2>&1 | awk '{ print $4 }' | paste -sd' ')"
fi
temporary() { grep -q temporary <<< "$(v6)"; }
if within 30 temporary; then ok "and a temporary one, for connections out"; else bad "and a temporary one, for connections out" "$(v6 | cut -c1-160)"; fi
router=$(ip -6 route show default dev "$wired" 2> /dev/null | awk '{ print $3; exit }')
expect "which reach the network's router" \
    "$([[ -n $router ]] && ping -6 -c 1 -W $(( 3 * patience )) -I "$wired" "$router" > /dev/null 2>&1 && echo reached || echo "router [$router] not reached")" reached

# ── The desktop ──────────────────────────────────────────────────────────────
echo
echo "The desktop:"
session() { grep -qw shadow <<< "$(loginctl list-sessions --no-legend 2> /dev/null)"; }
if within 120 session; then ok "the live user is logged in without being asked"; else bad "the live user is logged in without being asked" "sessions: [$(loginctl list-sessions --no-legend 2>&1 | paste -sd';')]"; fi
# Not by its name alone: start-hyprland runs "Hyprland --version-json" three times
# before it starts the desktop. Only the desktop makes this directory.
compositor() { pgrep -u shadow -x Hyprland && [[ -n $(ls "/run/user/$(id -u shadow)/hypr" 2> /dev/null) ]]; }
if within 120 compositor; then
    ok "Hyprland is running"
else
    bad "Hyprland is running" "what the display manager said last:" \
        "$(journalctl -b -u sddm --no-pager -o cat -n 6 2>&1 | cut -c1-200)"
fi

# The background is the living one: shadowos-sky, which draws what this
# machine is connected to. It asks the kernel as the live user, with no
# privilege, and the compositor for the layer behind the windows. A machine
# of the test's own, in a network namespace at 10.97.0.1, is what there is to
# be connected to.
shadow_uid=$(id -u shadow)
display=$(basename "$(find "/run/user/$shadow_uid" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' 2> /dev/null | head -n 1)" 2> /dev/null)
as_shadow() { runuser -u shadow -- env XDG_RUNTIME_DIR="/run/user/$shadow_uid" WAYLAND_DISPLAY="${display:-wayland-1}" "$@"; }
sky()   { pgrep -u shadow -x shadowos-sky; }
still() { pgrep -u shadow -x hyprpaper || pgrep -u shadow -x swaybg; }
seen()  { sed -n "s/^$1: //p" <<< "$said"; }

if within 60 sky; then
    ok "the background is the living one"
else
    bad "the background is the living one" "what it said:" "$(journalctl -b -t shadowos-sky --no-pager -o cat -n 4 2>&1 | cut -c1-200)" \
        "drawing instead: [$(pgrep -u shadow -l -x 'hyprpaper|swaybg' | paste -sd' ')]"
fi
layer() { grep -q 'namespace: shadowos-sky' <<< "$(as_shadow hyprctl -i 0 layers)"; }
if within 30 layer; then ok "Hyprland has it behind the windows"; else bad "Hyprland has it behind the windows" "$(as_shadow hyprctl -i 0 layers 2>&1 | head -n 8)"; fi

ip netns add bt-sky
ip link add bt-sky0 type veth peer name bt-sky1 netns bt-sky
ip addr add 10.97.0.2/24 dev bt-sky0
ip link set bt-sky0 up
ip -n bt-sky link set lo up
ip -n bt-sky addr add 10.97.0.1/24 dev bt-sky1
ip -n bt-sky link set bt-sky1 up
ip netns exec bt-sky nc -lk 10.97.0.1 4433 > /dev/null 2>&1 &
listener=$!
# Held open by a program of the live user's, long enough to be looked at.
as_shadow bash -c 'exec 3<> /dev/tcp/10.97.0.1/4433 && exec sleep 600' > /dev/null 2>&1 &
holder=$!
connected() { [[ -n $(ss -Htn state established dst 10.97.0.1) ]]; }
within 20 connected

# Somebody new: the guide opens by itself, in front of everything, and once it
# has been closed it stays away until it is asked for.
window()      { as_shadow hyprctl -i 0 clients 2> /dev/null | awk -v want="$1" '/^Window /{ f = "" } $1 == "floating:"{ f = $2 } $1 == "class:" && $2 == want{ print f; exit }'; }
guide()       { [[ -n $(window shadowos-guide) ]]; }
guide_gone()  { ! guide; }
stamp=/home/shadow/.config/shadowos/welcome.stamp
guide_said()  { journalctl -b -t shadowos-guide -t shadowos-welcome --no-pager -o cat -n 6 2>&1 | cut -c1-200; }
if within 60 guide; then ok "the guide opens by itself"; else bad "the guide opens by itself" "$(guide_said)" "windows: $(as_shadow hyprctl -i 0 clients 2>&1 | grep class: | paste -sd" ")"; fi
expect "as a window of its own, not one of the tiles"     "$(window shadowos-guide)" 1
expect "and it is not taken for read while it is open"    "$([[ -e $stamp ]] && echo read)" ""
as_shadow hyprctl -i 0 dispatch "hl.dsp.window.close()" > /dev/null 2>&1
if within 20 guide_gone; then ok "it closes like any window"; else bad "it closes like any window" "$(guide_said)"; fi
written() { [[ -e $stamp ]]; }
within 10 written || true
run as_shadow timeout 20 shadowos-welcome
expect "the next start does without it"                   "$rc $(guide && echo open)" "0 "
as_shadow hyprctl -i 0 dispatch "hl.dsp.exec_cmd([[$(sed -n 's/^run(mod .. " + F1", *"\(.*\)")$/\1/p' /home/shadow/.config/hypr/hyprland.lua)]])" > /dev/null 2>&1
if within 30 guide; then ok "Windows + F1 opens it again"; else bad "Windows + F1 opens it again" "$(guide_said)"; fi
pkill -u shadow -x shadowos-guide
within 20 guide_gone || true

# The font the icons of the bar are in. An image once had it and did not know:
# every icon was a box with a number.
says "the font with the icons is found"                    "$(as_shadow fc-match --format "%{family}" "JetBrainsMono Nerd Font")" "JetBrainsMono Nerd Font"
expect "every directory of fonts is in the list"           "$(for d in /usr/share/fonts/*/; do compgen -G "$d*.[ot]t[fc]" > /dev/null && { as_shadow fc-list --format "%{file}\n" | grep -qF "$d" || echo "$d"; }; done)" ""

# A graphics card that cannot do what Ghostty needs, which is what asking Mesa
# for an old OpenGL makes of this one: Ghostty gives up, and foot has to open.
opened=/run/user/$shadow_uid/opened-by
as_shadow env MESA_GL_VERSION_OVERRIDE=3.0 shadow-term -e bash -c "ps -o comm= -p \$PPID > $opened" > /dev/null 2>&1 &
there() { [[ -s $opened ]]; }
within 60 there || true
expect "where the first terminal cannot open, the second does" "$(cat "$opened" 2> /dev/null)" foot
rm -f "$opened"
run as_shadow timeout $(( 60 * patience )) shadow-term -e bash -c "ps -o comm= -p \$PPID > $opened"
expect "and where it can, it is the first"                 "$(cat "$opened" 2> /dev/null)" ghostty
rm -f "$opened"

run as_shadow shadowos-sky --status --wait 2
went "the kernel tells the live user what the machine is connected to"
expect "it is watching"                                    "$(seen watching)" yes
says "it sees the connection the live user made"         "$(seen connections)" '^[1-9]'
says "and the program that holds it"                       "$(seen programs)" '(^| )sleep( |$)'
says "a machine on the local network is near, not far"   "$(seen places)" ', [1-9][0-9]* near$'
expect "it hears when a connection ends"                   "$(seen endings)" heard

run as_shadow shadowos-wallpaper still
went "shadowos-wallpaper still turns it off"
gone() { ! sky; }
if within 20 gone && within 30 still; then
    ok "a still picture takes its place"
else
    bad "a still picture takes its place" "running: [$(pgrep -u shadow -l -x 'shadowos-sky|hyprpaper|swaybg' | paste -sd' ')]"
fi
says "and it stays off: the choice is kept"               "$(as_shadow shadowos-wallpaper status)" '^chosen: still$'
run as_shadow shadowos-wallpaper live
went "shadowos-wallpaper live turns it on again"
if within 30 sky && within 30 layer; then
    ok "the living background is back"
else
    bad "the living background is back" "running: [$(pgrep -u shadow -l -x 'shadowos-sky|hyprpaper|swaybg' | paste -sd' ')]"
fi
# This is a virtual machine, where every frame is the processor's work: there
# the living background is started with nothing moving in it.
says "and calm, as in every virtual machine"               "$(as_shadow shadowos-wallpaper status)" '^drawing: the living background, calm'

kill "$holder" "$listener" 2> /dev/null
ip netns del bt-sky 2> /dev/null

# ── What it runs is there to run ─────────────────────────────────────────────
# A package taken off the image takes its dependencies with it, and something
# that stays may have been living on one of those without declaring it. It
# happened: the login screen ran on a Qt5 that only an unused package had
# brought, the browser's sandbox filtered D-Bus through a program the app
# store had brought, the power switch was written with a library that came
# the same way, and the app's WHOIS came with a log watcher. So each of these
# is used here, the way ShadowOS uses it.
echo
echo "What it runs is there to run:"
# The live session logs in by itself, so nothing here ever shows the login
# screen; an installed system shows it at every start. SDDM has two programs
# for it and takes the one the theme's QtVersion names (the Qt5 one when it
# names none). That program has to load, and has to accept the theme: when it
# cannot read one it says so and shows its own instead.
theme=/usr/share/sddm/themes/shadowos
qt=$(sed -n 's/^QtVersion=//p' "$theme/metadata.desktop" 2> /dev/null | head -n 1)
if [[ -z $qt || $qt == 5 ]]; then greeter=/usr/bin/sddm-greeter; else greeter=/usr/bin/sddm-greeter-qt$qt; fi
expect "the login screen's program is there, with every library it needs" \
    "$([[ -x $greeter ]] && echo there) $(ldd "$greeter" 2> /dev/null | grep -c 'not found')" "there 0"
greeter_log=$work/greeter.log
: > "$greeter_log"
# It writes what it does to a terminal when it has one, so it is given one.
XDG_RUNTIME_DIR=$work QT_QPA_PLATFORM=offscreen script -qec "$greeter --test-mode --theme $theme" /dev/null > "$greeter_log" 2>&1 &
greeter_shell=$!
greeter_shown() { grep -q 'Adding view for' "$greeter_log"; }
within 30 greeter_shown || true
pkill -f "$greeter --test-mode" 2> /dev/null
wait "$greeter_shell" 2> /dev/null
if [[ $(grep -c 'Adding view for' "$greeter_log") == 1 && $(grep -c 'Fallback to embedded theme' "$greeter_log") == 0 ]]; then
    ok "and it shows the ShadowOS login screen"
else
    bad "and it shows the ShadowOS login screen" "what it said:" "$(grep -vE '^$|locale|UTF-8|for more information' "$greeter_log" | head -n 8)"
fi
# Privacy mode starts the browsers inside firejail. Its profiles for them
# filter what the browser may say on D-Bus, and firejail hands that to another
# program. Without it firejail says so and lets everything through.
expect "firejail filters a sandboxed program's D-Bus, as its browser profiles ask" \
    "$(firejail --noprofile --dbus-system=filter /usr/bin/true 2>&1 | grep -c 'downgrading')" 0
expect "the power profile switch in the settings menu answers" \
    "$(powerprofilesctl get 2>&1 | grep -cxE 'performance|balanced|power-saver')" 1
# The programs ShadowCypher runs for its scans and lookups: commandOutput in
# shadowcypher-qt/core/NativeTools.cpp, which validate.sh holds these two lists
# to. Three of them are in no Arch repository and are not on the image; the app
# says so when it finds one missing. The rest have to be where the app looks,
# which is the path of the session it is started from.
app_runs="ip arp nmap whois dig lynis rkhunter iw nmcli sha256sum exiftool strings binwalk"
app_runs_unpackaged="subfinder amass nuclei"
session_path=$(tr '\0' '\n' < "/proc/$(compositor | head -n 1)/environ" 2> /dev/null | sed -n 's/^PATH=//p')
missing=""
for program in $app_runs; do
    PATH=$session_path command -v "$program" > /dev/null 2>&1 || missing+=" $program"
done
if [[ -n $session_path && -z $missing ]]; then
    ok "every program ShadowCypher runs for its scans and lookups is in the desktop's path"
else
    bad "every program ShadowCypher runs for its scans and lookups is in the desktop's path" "not found:${missing:- (the session has no path)}" "the path: [$session_path]"
fi
# The image has Ollama and no AI model. SUPER+Space has to say so, where it
# once showed an empty answer, and the setup has to say why it does nothing on
# the live system.
run as_shadow shadow-ai-overlay
# makoctl lists titles only; mako itself also gives the text.
told() { as_shadow busctl --user call org.freedesktop.Notifications /fr/emersion/Mako fr.emersion.Mako ListNotifications 2>&1 | grep -c 'shadowos-ai-setup'; }
expect "asked something with no AI model there, it says how to get one" "$rc $(told | sed 's/^[1-9][0-9]*$/told/')" "1 told"
run shadowos-ai-setup
expect "which the live system has no room for, and says so" "$rc $(grep -c 'Install ShadowOS first' <<< "$said")" "1 1"
# The live system can look, which tells somebody what they would get, and
# Ollama is off until somebody sets it up. It would ask ollama.com which models
# to recommend, every four hours and signed with this machine's own key.
run as_shadow shadowos-ai-setup --show
# A model or, on a machine this small, that there is none for it.
expect "it does say what this PC could run" "$(grep -c '^  Processor ' <<< "$said") $(grep -cE ' to download$|^That is too little memory' <<< "$said")" "1 1"
expect "and AI is off until then" "$(systemctl is-enabled ollama.service 2>&1) $(systemctl is-active ollama.service 2>&1) $(pgrep -xc ollama)" "disabled inactive 0"
expect "when it is on, Ollama asks nobody for anything by itself" "$(systemctl show -p Environment --value ollama.service | tr ' ' '\n' | grep -xc 'OLLAMA_NO_CLOUD=1')" 1
as_shadow makoctl dismiss --all > /dev/null 2>&1
# The browser, opened the ways a person opens it: with its key, from the
# launcher, and by a link in another program. It once opened from the launcher
# only: an AppArmor profile let it be read by its name, but not started.
session_env() { tr '\0' '\n' < "/proc/$(compositor | head -n 1)/environ" 2> /dev/null | sed -n "s/^$1=//p" | head -n 1; }
# The entry the launcher and a link go by: the first there is in the
# directories the session names.
browser_entry() {
    local dir dirs
    dirs=$(session_env XDG_DATA_DIRS)
    IFS=: read -ra dirs <<< "/home/shadow/.local/share:${dirs:-/usr/local/share:/usr/share}"
    for dir in "${dirs[@]}"; do
        [[ -r ${dir%/}/applications/librewolf.desktop ]] && { echo "${dir%/}/applications/librewolf.desktop"; return; }
    done
}
# What each way runs.
way() {
    case $1 in
        key)      sed -n 's/^local browser *= *"\(.*\)"$/\1/p' /home/shadow/.config/hypr/hyprland.lua ;;
        launcher) sed -n 's/^Exec=//p' "$(browser_entry)" | head -n 1 | sed 's/ %[a-zA-Z]//g' ;;
        link)     echo "xdg-open http://$OUTSIDE/" ;;
    esac
}
browser() { pgrep -u shadow -x librewolf; }
browser_window() { grep -qi 'class: *librewolf' <<< "$(as_shadow hyprctl -i 0 clients 2> /dev/null)"; }
no_browser() { ! browser; }
# opens <way>: started by the desktop itself, as it starts what a key is bound
# to; true once there is a window.
opens() { as_shadow hyprctl -i 0 dispatch "hl.dsp.exec_cmd([[$(way "$1")]])" > /dev/null 2>&1; within 60 browser_window; }
close_browser() { pkill -u shadow -x librewolf 2> /dev/null; within 20 no_browser || pkill -9 -u shadow -x librewolf 2> /dev/null; within 10 no_browser || true; }
# How it went when it did not: what was run, and what refused it.
browser_trouble() {
    printf '%s\n' "it runs [$(way "$1")]; processes: [$(browser | paste -sd' ')]" \
        "$(grep -a 'apparmor="DENIED"' /var/log/audit/audit.log 2> /dev/null | grep -i librewolf | tail -n 2 | cut -c1-230)"
}
# Nobody has done anything yet but log in, and the bar is up, which is where
# something once asked shadowcypher.site and an Arch mirror every quarter of
# an hour. The test's own lookup shows that it was listening.
bar() { pgrep -u shadow -x waybar; }
within 60 bar || true
sleep 5
getent hosts listening.invalid > /dev/null 2>&1
looked_up() { tshark -r "$air/asked.pcap" -Y 'dns.flags.response == 0' -T fields -e dns.qry.name 2> /dev/null | sort -u; }
heard_own() { looked_up | grep -x listening.invalid; }
within 20 heard_own || true
expect "left alone, the machine looks up nothing but a time server" \
    "$(looked_up | grep -c -x listening.invalid) [$(looked_up | grep -vxE 'listening\.invalid|([0-3]\.)?arch\.pool\.ntp\.org' | paste -sd' ')]" "1 []"
# AppArmor keeps tshark to capture files: one of those opens wherever it is, and
# a file of another name does not.
reads() { install -o shadow -m 600 "$air/asked.pcap" "/home/shadow/$1"; sudo -u shadow tshark -r "/home/shadow/$1" -c 1 2> /dev/null | wc -l; }
expect "tshark opens a capture in the home directory, and nothing that is not one" "$(reads capture.pcapng) $(reads letter.txt)" "1 0"
# AppArmor keeps an eye on tar too, and / itself is the one place it forgot.
expect "root can unpack an archive into /, as a backup is put back" "$(tar -cf - -C / etc/hostname 2>&1 | tar -xf - -C / 2>&1; echo "$?")" 0
for how in key launcher link; do
    if opens "$how"; then ok "the browser opens ($how)"; else bad "the browser opens ($how)" "$(browser_trouble "$how")"; fi
    close_browser
done

# What the browser has in force, in an account that has used it. ShadowOS's
# settings are in /etc for every account; they were once a profile for new
# accounts, which the browser never opened.
# shellcheck source=shadowos/tests/ask-browser.sh
. "${CREDENTIALS_DIRECTORY:-/nonexistent}/shadowos.boot-test.browser"
# shellcheck disable=SC2086
expect "ShadowOS's settings are in force in the browser"     "$(browser_settings shadow $browser_ours)" "$browser_ours_are"
# shellcheck disable=SC2086
expect "and so are LibreWolf's own that ShadowOS counts on"  "$(browser_settings shadow $browser_theirs)" "$browser_theirs_are"
ask_browser shadow "const p = Services.prefs; p.setBoolPref('webgl.disabled', false); p.setIntPref('network.http.referer.XOriginPolicy', 1); return 'done'" > /dev/null
expect "what somebody sets themselves stays, the next time too" "$(browser_settings shadow webgl.disabled network.http.referer.XOriginPolicy)" "false 1"
ask_browser shadow "const p = Services.prefs; p.clearUserPref('webgl.disabled'); p.clearUserPref('network.http.referer.XOriginPolicy'); return 'done'" > /dev/null
browser_visits shadow visited > /dev/null
expect "closed, it has forgotten where one was, and kept the bookmark" "$(browser_remembers shadow visited)" "gone there"

# Tor Browser is on the image, as the Tor Project built it, and opens. In this mode
# it has a Tor of its own, which connects to nothing until it is told to.
run as_shadow shadow-torbrowser status
said=$(sed 's/\x1b\[[0-9;]*m//g' <<< "$said")
says "Tor Browser is on the image"                         "$said" '^installed: +[0-9]+\.[0-9]'
expect "with every library it needs"                       "$(grep -c 'cannot start' <<< "$said")" 0
expect "and nobody but root can change it"                 "$(find /opt/shadowos/tor-browser \( ! -user root -o -perm /022 \) ! -type l 2>&1 | head -n 3)" ""
tor_browser_window() { grep -qi 'class: *tor.browser' <<< "$(as_shadow hyprctl -i 0 clients 2> /dev/null)"; }
no_tor_browser() { ! pgrep -u shadow -f '^/opt/shadowos/tor-browser/'; }
as_shadow hyprctl -i 0 dispatch "hl.dsp.exec_cmd([[shadow-torbrowser]])" > /dev/null 2>&1
if within 90 tor_browser_window; then
    ok "it opens"
else
    bad "it opens" "processes: [$(pgrep -u shadow -f '^/opt/shadowos/tor-browser/' | paste -sd' ')]; windows: [$(as_shadow hyprctl -i 0 clients 2>&1 | grep class: | paste -sd' ')]"
fi
pkill -u shadow -f '^/opt/shadowos/tor-browser/' 2> /dev/null
within 20 no_tor_browser || pkill -9 -u shadow -f '^/opt/shadowos/tor-browser/' 2> /dev/null

# ── shadow-vpn ───────────────────────────────────────────────────────────────
# A WireGuard server of the test's own, in a network namespace of this
# machine, at 10.99.0.1. Behind it, and nowhere else, is 198.51.100.7: what is
# only reachable through the tunnel.
echo
echo "shadow-vpn, as installed:"
SERVER=10.99.0.1 BEHIND=198.51.100.7

run shadow-vpn list
says "it has its record of providers"                      "$said" 'Mullvad'

ip netns add bt-server
ip link add bt-host type veth peer name bt-peer netns bt-server
ip addr add 10.99.0.2/24 dev bt-host
ip link set bt-host up
ip -n bt-server link set lo up
ip -n bt-server addr add "$SERVER/24" dev bt-peer
ip -n bt-server link set bt-peer up
server_key=$(wg genkey) client_key=$(wg genkey)
server_public=$(wg pubkey <<< "$server_key") client_public=$(wg pubkey <<< "$client_key")
ip -n bt-server link add bt-wg type wireguard
# The key goes in through a pipe: AppArmor lets wg open files in
# /etc/wireguard and nowhere else.
ip netns exec bt-server wg set bt-wg listen-port 51820 private-key /dev/stdin \
    peer "$client_public" allowed-ips 10.98.0.2/32 <<< "$server_key"
ip -n bt-server addr add 10.98.0.1/24 dev bt-wg
ip -n bt-server link set bt-wg up
ip -n bt-server addr add "$BEHIND/32" dev lo

# The file a provider would hand out, with a line that runs a command as root.
cat > "$work/provider.conf" << EOF
[Interface]
PrivateKey = $client_key
Address = 10.98.0.2/32
DNS = 10.98.0.1
PostUp = touch $work/ran-as-root

[Peer]
PublicKey = $server_public
Endpoint = $SERVER:51820
AllowedIPs = 0.0.0.0/0
EOF
chmod 600 "$work/provider.conf"

asked_for_names() { awk '$1 == "nameserver" { print $2 }' /etc/resolv.conf 2> /dev/null | paste -sd' '; }
resolvers_before=$(asked_for_names)
denied_before=$(denials | wc -l)
expect "before any tunnel, the outside is within reach"    "$(reaches $OUTSIDE)" yes
expect "and what is behind the server is not"              "$(reaches $BEHIND)" no

run shadow-vpn import "$work/provider.conf" boottest
went "import installs a provider's file"
expect "readable by root only"                             "$(stat -c '%a %U' /etc/wireguard/boottest.conf 2> /dev/null)" "600 root"
run shadow-vpn up boottest
went "up connects"
says "and says the server answered"                        "$said" '^. Connected: '
expect "what is behind the server is reached, through the tunnel" "$(reaches $BEHIND)" yes
expect "the outside is not reached around the tunnel, by root" "$(reaches $OUTSIDE)" no
expect "nor by the live user"                              "$(reaches $OUTSIDE shadow)" no
expect "the command in the provider's file was not run"    "$([[ -e $work/ran-as-root ]] && echo run || echo not)" not
if [[ $said == *"DNS setting was left out"* ]]; then
    bad "the tunnel's DNS setting is applied" "$(grep -A1 'DNS setting was left out' <<< "$said")"
else
    expect "the tunnel's DNS setting is applied: its resolver is asked first" "$(asked_for_names)" "10.98.0.1 127.0.0.1"
fi
mapfile -t denied < <(denials | tail -n +$(( denied_before + 1 )))
if (( ${#denied[@]} == 0 )); then
    ok "AppArmor refused it nothing while it connected"
else
    bad "AppArmor refused it nothing while it connected" "${#denied[@]} refusals, the last of them:" "${denied[@]: -5}"
fi

run shadow-vpn down
went "down disconnects"
expect "the tunnel is gone"                                "$(ip link show dev boottest > /dev/null 2>&1 && echo there || echo gone)" gone
expect "the outside is within reach again"                 "$(reaches $OUTSIDE)" yes
expect "names are looked up where they were before"        "$(asked_for_names)" "$resolvers_before"

run shadow-vpn lock on
went "lock on closes the machine with no tunnel up"
expect "the outside is not reached"                        "$(reaches $OUTSIDE)" no
expect "the lock is set to come back after a restart"      "$(systemctl is-enabled shadowos-vpn-killswitch.service 2>&1)" enabled
systemctl restart nftables.service
expect "the machine's own firewall being loaded again leaves it closed" "$(reaches $OUTSIDE)" no
run shadow-vpn up boottest
went "a tunnel connects with the lock on"
expect "and carries traffic"                               "$(reaches $BEHIND)" yes
run shadow-vpn down
expect "taking it down leaves the machine closed"          "$(reaches $OUTSIDE)" no
run shadow-vpn lock off
went "lock off opens it"
expect "the outside is within reach again"                 "$(reaches $OUTSIDE)" yes

# ── Remote help ──────────────────────────────────────────────────────────────
# shadow-help-me gives somebody this account for a while, over Tor. There is
# no Tor network here, so the login goes to where the onion service would hand
# it: the session's own SSH server, inside the machine.
echo
echo "Remote help:"
accepted=$(sshd -G 2>&1)
expect "the SSH server, if it were on, would take keys only, for any account but root" \
    "$(grep -cixE '(password|kbdinteractive)authentication no|permitrootlogin no' <<< "$accepted") [$(grep -iE '^allowusers|deprecated|unsupported|bad config' <<< "$accepted" | paste -sd' ')]" "3 []"
from_outside() { ss -H -ltn 2> /dev/null | awk '{ print $4 }' | grep -vE '^(127\.[0-9.]+|\[::1\]|\[::ffff:127\.[0-9.]+\]):' | paste -sd' '; }
own_password=$(getent shadow shadow | cut -d: -f2)
run env SUDO_USER=shadow shadow-help-me 60
went "a session opens"
told=$(sed 's/\x1b\[[0-9;]*m//g' <<< "$said")
one_time=$(grep -oE '\b[A-Z2-7]{4}(-[A-Z2-7]{4}){3}\b' <<< "$told" | head -n 1)
help_port=$(sed -n 's/^HiddenServicePort 22 127\.0\.0\.1://p' /etc/tor/torrc.d/shadowos-help-me.conf 2> /dev/null)
expect "with an onion address and a password for the helper" \
    "$(grep -cE '^ *address +[a-z2-7]{56}\.onion$' <<< "$told") ${#one_time}" "1 19"
expect "no port is open to the network, and the machine's own SSH server is still off" \
    "[$(from_outside)] $(systemctl is-active sshd.service 2>&1)" "[] inactive"
printf '#!/bin/sh\ncat %s\n' "$work/said-over-the-phone" > "$work/askpass"
chmod 700 "$work/askpass"
helper() {
    printf '%s\n' "$2" > "$work/said-over-the-phone"
    SSH_ASKPASS="$work/askpass" SSH_ASKPASS_REQUIRE=force timeout $((30 * patience)) \
        ssh -p "${help_port:-1}" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
        -o NumberOfPasswordPrompts=1 -o PreferredAuthentications=password "$1@127.0.0.1" id -un < /dev/null 2>&1
}
expect "the helper gets in with it"                        "$(helper shadow "$one_time")" shadow
expect "not with another one, and not as root"             "$(helper shadow AAAA-BBBB-CCCC-DDDD | grep -c 'Permission denied') $(helper root "$one_time" | grep -c 'Permission denied')" "1 1"
run shadow-help-me-stop
went "shadow-help-me-stop ends it"
left_of_it() {
    ls -d /run/shadow-help-me /etc/tor/torrc.d/shadowos-help-me.conf /var/lib/tor/shadowos-help-me /var/lib/shadowos/help-me.state 2> /dev/null
    ss -H -ltn "sport = :${help_port:-1}"
    [[ $(getent shadow shadow | cut -d: -f2) == "$own_password" ]] || echo "the one-time password"
}
expect "nothing is left of it, and the account has its own password again" "$(left_of_it | paste -sd' ')" ""
run env SUDO_USER=shadow shadow-help-me 1
help_port=$(sed -n 's/^HiddenServicePort 22 127\.0\.0\.1://p' /etc/tor/torrc.d/shadowos-help-me.conf 2> /dev/null)
nothing_left() { [[ -z $(left_of_it) ]]; }
expect "a session of one minute is there"                  "$rc $(nothing_left && echo no || echo yes)" "0 yes"
within 100 nothing_left || true
expect "and ends by itself"                                "$(left_of_it | paste -sd' ')" ""

# ── USB devices ──────────────────────────────────────────────────────────────
# The machine has a USB controller with a keyboard on it. For each "plug_in"
# here, boot-test.sh outside plugs in one more: it watches for the line that
# plug_in writes.
#
# A device the kernel lets in gets a driver for its first interface. One that
# is held back has no interfaces at all.
usb_devices() {
    local device
    for device in /sys/bus/usb/devices/*; do
        [[ ${device##*/} == usb* || ${device##*/} == *:* ]] || echo "${device##*/}"
    done
}
usb_works() { [[ -e /sys/bus/usb/devices/$1:1.0/driver ]]; }
usb_state() {
    local device=/sys/bus/usb/devices/$1
    [[ -e $device ]] || { echo "not there"; return; }
    if usb_works "$1"; then echo "in use"; else echo "authorized=$(cat "$device/authorized" 2>&1), no driver"; fi
}
# plug_in: sets $plugged to the name of the keyboard that turned up (1-3, say),
# or to nothing if none did.
plug_in() {
    local before
    before=$(usb_devices | sort)
    plugged=""
    echo "        (the test bench is asked to plug in a USB keyboard)"
    arrived() { plugged=$(comm -13 <(echo "$before") <(usb_devices | sort) | head -n 1); [[ -n $plugged ]]; }
    within 60 arrived || true
}
# What USBGuard has decided about a device: allow, block, or nothing yet.
usbguard_says() { usbguard list-devices 2> /dev/null | awk -v port="via-port \"$1\"" 'index($0, port) { print $2 }'; }
controllers_let_in() { cat /sys/bus/usb/devices/usb*/authorized_default 2> /dev/null | sort -u | paste -sd' '; }

echo
echo "USB devices:"
first_keyboard=$(usb_devices | head -n 1)
if [[ -n $first_keyboard ]] && within 30 usb_works "$first_keyboard"; then
    ok "the keyboard the machine started with is in use"
else
    bad "the keyboard the machine started with is in use" "USB devices: [$(usb_devices | paste -sd' ')]; ${first_keyboard:-none}: $(usb_state "${first_keyboard:-none}")"
fi
expect "USBGuard is not started at boot: with no mode on, USB is not restricted" \
    "$(systemctl is-enabled usbguard.service 2>&1) $(systemctl is-active usbguard.service 2>&1)" "disabled inactive"
# The daemon refuses to start if anyone else can read either.
expect "its settings and its policy are root's alone" \
    "$(stat -c '%a %U' /etc/usbguard/usbguard-daemon.conf /etc/usbguard/rules.conf 2>&1 | paste -sd' ')" "600 root 600 root"
plug_in
if [[ -n $plugged ]] && within 30 usb_works "$plugged"; then
    ok "a keyboard plugged in now works"
else
    bad "a keyboard plugged in now works" "${plugged:-no new USB device turned up}: $(usb_state "${plugged:-none}")"
fi

# ── Privacy mode ─────────────────────────────────────────────────────────────
# Tor has no network to reach here, so it never connects, and the mode says
# so after waiting for it. What is checked is that nothing gets out meanwhile.
echo
echo "Privacy mode, as installed:"
run shadow-mode privacy
went "it switches on"
says "with the Tor-only firewall"                          "$said" 'Firewall: only Tor may leave'
says "and USB devices blocked from now on"                 "$said" 'USBGuard: devices plugged in from now on are blocked'
expect "Tor is running"                                    "$(systemctl is-active tor.service 2>&1)" active
# What privacy mode looks for in Tor's log to tell someone their clock is wrong.
expect "Tor still names the clock in the words the mode looks for" "$(grep -qa "an accurate clock to work" /usr/bin/tor && echo yes)" yes
expect "USBGuard is running"                               "$(systemctl is-active usbguard.service 2>&1)" active
expect "the keyboards that were there are still in use"    "$(usb_state "$first_keyboard"), $(usb_state "${plugged:-none}")" "in use, in use"
plug_in
blocked=$plugged
# Not before USBGuard has had its say: until then every new device is held
# back, the ones it is about to let in included.
judged() { [[ -n $(usbguard_says "$blocked") ]]; }
if [[ -n $blocked ]] && within 30 judged; then
    expect "a keyboard plugged in now is blocked" "$(usbguard_says "$blocked"), $(usb_state "$blocked")" "block, authorized=0, no driver"
else
    bad "a keyboard plugged in now is blocked" "${blocked:-no new USB device turned up}: USBGuard says [$(usbguard_says "${blocked:-none}")], $(usb_state "${blocked:-none}")"
fi
expect "the outside is not reached, by root"               "$(reaches $OUTSIDE)" no
expect "nor by the live user"                              "$(reaches $OUTSIDE shadow)" no
# The browser is in its sandbox whichever way it is opened: what it sees of
# the home directory is its own profile and the Downloads folder. Asked of the
# process itself, through the filesystem it has.
sudo -u shadow sh -c 'echo private > "$HOME/private.txt"'
sees_home() {
    local pid
    for pid in $(browser); do
        [[ -e /proc/$pid/root/home/shadow/private.txt ]] && { echo "pid $pid sees it"; return; }
    done
    echo no
}
for how in key launcher link; do
    if opens "$how"; then
        expect "the browser opens in its sandbox ($how)" "$(sees_home)" no
    else
        bad "the browser opens in its sandbox ($how)" "it does not open" "$(browser_trouble "$how")"
    fi
    close_browser
done
# shellcheck disable=SC2086
expect "ShadowOS's settings are in force in the sandbox too" "$(browser_settings shadow $browser_ours)" "$browser_ours_are"
run as_shadow shadowos-sky --status --wait 1
expect "the living background knows the mode it is in"     "$(seen mode)" privacy
run shadow-mode check
went "shadow-mode check agrees that nothing can leave"
# shadow-leak-test tells somebody whether they are safe, so it is held to what
# it says: nothing found while the mode stands, and the gap named when there
# is one. (With no way to the internet here, what it asks through Tor cannot
# be told, and it has to say that too.)
run as_shadow shadow-leak-test
expect "shadow-leak-test finds nothing that gives the machine away" \
    "$rc $(grep -c '✗' <<< "$said") $(grep -c 'a test packet was refused' <<< "$said") $(grep -c 'could not be told' <<< "$said")" "0 0 1 1"
nft delete table inet shadow_privacy 2> /dev/null
run as_shadow shadow-leak-test
expect "and says so when the mode's firewall is gone"      "$rc $(grep -c '✗ the Tor firewall is not there: connections can leave this machine without Tor' <<< "$said")" "1 1"
run as_shadow shadow-update --check
expect "nor does shadow-update fetch anything then"         "$rc $(grep -c 'Nothing was fetched' <<< "$said")" "1 1"
shadow-mode firewall > /dev/null 2>&1
expect "which is loaded again and holds"                   "$(reaches $OUTSIDE) $(shadow-mode check; echo $?)" "no 0"
# After an update that came with other rules, the ones in the kernel are still those
# of the version before, and shadow-mode cannot make itself heard in them. The
# package loads them again when it is updated.
sed "/127\.0\.0\.9/d" /etc/shadowos/modes/privacy/tor.nft | nft -D tor_uid="$(id -u tor)" -D onion_net=127.192.0.0/10 -f -
before=$(shadow-mode check > /dev/null 2>&1; echo $?)
bash -c 'source "$1" && post_upgrade' - /var/lib/pacman/local/shadowos-tools-[0-9]*/install > /dev/null 2>&1
expect "an update of the package brings in the rules it came with" "$before $(shadow-mode check > /dev/null 2>&1; echo $?) $(reaches $OUTSIDE)" "1 0 no"
run shadow-vpn up boottest
expect "a VPN tunnel is refused in this mode"              "$rc $(ip link show dev boottest > /dev/null 2>&1 && echo up || echo none)" "1 none"
systemctl restart nftables.service
expect "the machine's own firewall being loaded again leaves it closed" "$(reaches $OUTSIDE)" no
# Bridges: Tor has to start the program that disguises its traffic, from inside
# the service it is confined to, and the firewall has to hold as it does. (None
# of them can be reached from here, so that Tor connects is not shown.)
torrc() { sha256sum < /etc/tor/torrc; }
torrc_before=$(torrc)
disguise() { [[ $(ps -o user= -C lyrebird 2> /dev/null | sort -u) == tor ]]; }
no_disguise() { ! pgrep -x lyrebird; }
run shadow-bridges use "192.0.2.1:443; id"
expect "a line that is not a bridge changes nothing"       "$rc $([[ $(torrc) == "$torrc_before" ]] && echo same || echo changed)" "1 same"
run shadow-bridges builtin
went "the bridges that ship with Tor Browser can be switched on"
expect "all of them"                                       "$(shadow-bridges state)" "built-in obfs4 bridges ($(jq '.bridges.obfs4 | length' /usr/share/shadowos/tor/pt_config.json))"
if within 60 disguise; then
    ok "Tor runs the program that disguises them, as its own user"
else
    bad "Tor runs the program that disguises them, as its own user" "tor is $(systemctl is-active tor); lyrebird: [$(ps -o user=,pid= -C lyrebird | paste -sd,)]" \
        "$(journalctl -b -u tor --no-pager -o cat -n 6 | cut -c1-200)"
fi
expect "with bridges nothing leaves beside Tor either"     "$(reaches $OUTSIDE) $(shadow-mode check; echo $?)" "no 0"
run shadow-bridges off
went "they can be switched off"
expect "which leaves Tor's settings as they were"          "$([[ $(torrc) == "$torrc_before" ]] && echo same || echo changed) $(within 30 no_disguise && echo stopped || echo running)" "same stopped"
run shadow-mode normal
went "normal mode switches back"
ending=$said
expect "the browser is opened as it was installed again" \
    "$(browser_entry) $([[ -e /usr/local/bin/librewolf ]] && echo "a link by its name" || echo "nothing by its name")" \
    "/usr/share/applications/librewolf.desktop nothing by its name"
rm -f /home/shadow/private.txt
expect "the outside is within reach again"                 "$(reaches $OUTSIDE)" yes
# A card that shows the address it was made with, which is what somebody would
# want to be told about.
card=$(nmcli -t -f DEVICE,TYPE device 2> /dev/null | awk -F: '$2 == "ethernet" { print $1; exit }')
made_up=$(cat "/sys/class/net/$card/address" 2> /dev/null)
own=$(ip -o link show dev "$card" 2> /dev/null | sed -n 's/.* permaddr \([0-9a-f:]*\).*/\1/p')
ip link set dev "$card" address "$own" 2> /dev/null
run as_shadow shadow-leak-test
expect "shadow-leak-test finds a card that shows its own address" "$rc $(grep -c "✗ $card shows the address it was made with: $own" <<< "$said")" "1 1"
ip link set dev "$card" address "$made_up" 2> /dev/null
run as_shadow shadow-leak-test
expect "and not one that shows a made-up one"              "$(grep -c "✓ $card shows a made-up address: $made_up" <<< "$said") $(grep -c "✗ $card" <<< "$said")" "1 0"
expect "Tor is stopped again"                              "$(systemctl is-active tor.service 2>&1)" inactive
expect "and so is USBGuard"                                "$(systemctl is-active usbguard.service 2>&1)" inactive
# USBGuard leaves the controllers holding back whatever is plugged in. The
# mode has to undo that, or no USB device would work again until a restart.
expect "the controllers let new devices in again"          "$(controllers_let_in)" 1
says "it says that the blocked keyboard stays off"       "$ending" '1 USB device that was blocked stays off until it is plugged in again'
expect "which it does: the mode ending lets nothing in"    "$(usb_state "${blocked:-none}")" "authorized=0, no driver"
plug_in
if [[ -n $plugged ]] && within 30 usb_works "$plugged"; then
    ok "a keyboard plugged in now works again"
else
    bad "a keyboard plugged in now works again" "${plugged:-no new USB device turned up}: $(usb_state "${plugged:-none}")"
fi
# Switched on a second time, the mode finds the blocked keyboard still plugged
# in. It was there before the mode this time, and is not let in for that.
run shadow-mode privacy
went "privacy mode switches on a second time"
expect "the keyboard it blocked the first time is still blocked" "$(usb_state "${blocked:-none}")" "authorized=0, no driver"
expect "and the one plugged in between the two is in use"  "$(usb_state "${plugged:-none}")" "in use"
run shadow-mode normal
went "and off again"
expect "with USBGuard stopped, not failed"                 "$(systemctl is-active usbguard.service 2>&1)" inactive

# ── Through a Tor network ────────────────────────────────────────────────────
# A Tor network of the test's own, in a network namespace that plays the
# internet: six relays, three of which also keep the list of them, and a
# bridge. Beyond it are a web page that says which address it was asked from, a
# name server that knows the page's name, and somebody with a Tor of their own,
# who has an onion service. ShadowOS's Tor is told to use this network; nothing
# else about the machine is changed.
echo
echo "Through a Tor network:"
US=198.51.100.1 PAGE=203.0.113.80 PAGE_NAME=page.example BRIDGE=198.51.100.17
tornet=$(mktemp -d /run/shadowos-tor-network.XXXXXX)
there() { ip netns exec bt-tor "$@"; }
ip netns add bt-tor
ip link add bt-out type veth peer name bt-in netns bt-tor
ip addr add "$US/24" dev bt-out
ip link set bt-out up
ip -n bt-tor link set lo up
ip -n bt-tor link set bt-in up
for i in 11 12 13 14 15 16 17; do ip -n bt-tor addr add "198.51.100.$i/24" dev bt-in; done
ip -n bt-tor addr add "$PAGE/32" dev lo
# The way out, for everything: the machine's own network hands out none.
ip route add default via 198.51.100.11 dev bt-out

# Who keeps the list, which every Tor in here is told.
for i in 11 12 13; do
    mkdir -p "$tornet/$i/keys"
    (cd "$tornet/$i/keys" && tor-gencert --create-identity-key -m 12 -a "198.51.100.$i:7000" --passphrase-fd 0 <<< boottest > /dev/null 2>&1)
    printf 'TestingTorNetwork 1\nDataDirectory %s\nORPort 198.51.100.%s:5000\nDirAuthority x %s:7000 %040d\n' \
        "$tornet/$i" "$i" "198.51.100.$i" 0 > "$tornet/$i/first"
    printf 'DirAuthority keeper%s orport=5000 no-v2 v3ident=%s 198.51.100.%s:7000 %s\n' "$i" \
        "$(awk '$1 == "fingerprint" { print $2 }' "$tornet/$i/keys/authority_certificate")" "$i" \
        "$(tor --list-fingerprint -f "$tornet/$i/first" --quiet 2> /dev/null | tail -n 1 | cut -d' ' -f2- | tr -d ' ')"
done > "$tornet/keepers"
{ echo "TestingTorNetwork 1"; cat "$tornet/keepers"; } > "$tornet/network"
another_tor() { # name, its settings on standard input
    mkdir -p "$tornet/$1"
    { cat "$tornet/network"; printf 'DataDirectory %s\nRunAsDaemon 1\nLog notice file %s\n' "$tornet/$1" "$tornet/$1/log"; cat; } > "$tornet/$1/torrc"
    there tor -f "$tornet/$1/torrc" --quiet || echo "  (the Tor of $1 did not start)"
}
echo "nameserver 198.51.100.11" > "$tornet/resolv.conf"
for i in 11 12 13 14 15 16; do
    {
        printf 'Nickname relay%s\nAddress 198.51.100.%s\nORPort 198.51.100.%s:5000\nOutboundBindAddress 198.51.100.%s\nSocksPort 0\n' "$i" "$i" "$i" "$i"
        printf 'ExitRelay 1\nExitPolicy accept *:*\nServerDNSResolvConfFile %s\nServerDNSDetectHijacking 0\n' "$tornet/resolv.conf"
        (( i > 13 )) || printf '%s\n' "DirPort 198.51.100.$i:7000" "AuthoritativeDirectory 1" "V3AuthoritativeDirectory 1" \
            "ContactInfo nobody@page.example" "TestingV3AuthInitialVotingInterval 20" "TestingV3AuthInitialVoteDelay 4" \
            "TestingV3AuthInitialDistDelay 4" "V3AuthVotingInterval 20" "V3AuthVoteDelay 4" "V3AuthDistDelay 4" \
            "TestingDirAuthVoteGuard *" "TestingDirAuthVoteExit *" "TestingDirAuthVoteHSDir *" "TestingMinExitFlagThreshold 0"
    } | another_tor "$i"
done
printf '%s %s\n' "$PAGE_NAME" "$PAGE" > "$tornet/names"
# It asks nobody itself, so it is not to wait for a network first: it looks for one
# at an address on the real internet, for a minute.
printf 'listen_addresses = ["198.51.100.11:53"]\noffline_mode = true\nnetprobe_timeout = 0\ncloaking_rules = "%s"\n' "$tornet/names" > "$tornet/names.toml"
there dnscrypt-proxy -config "$tornet/names.toml" > "$tornet/names.log" 2>&1 &
printf '#!/bin/sh\nprintf "HTTP/1.0 200 OK\\r\\n\\r\\nasked from %%s\\n" "$NCAT_REMOTE_ADDR"\n' > "$tornet/page"
chmod 755 "$tornet" "$tornet/page"
there ncat --listen --keep-open --exec "$tornet/page" "$PAGE" 80 > "$tornet/page.log" 2>&1 &
# asked_from <host> [user]: where the page there says it was asked from.
asked_from() {
    runuser -u "${2:-shadow}" -- timeout $(( 30 * patience )) bash -c '
        exec 3<> "/dev/tcp/$0/80" && printf "GET / HTTP/1.0\r\n\r\n" >&3 && sed -n "s/^asked from \([0-9.]*\).*/\1/p" <&3' "$1" 2> /dev/null
}
a_relay()  { [[ $1 =~ ^198\.51\.100\.1[1-6]$ ]]; }
agreed()   { [[ $(grep -c '^r ' "$tornet/11/cached-microdesc-consensus") == 6 ]]; }
connected() { journalctl "_SYSTEMD_INVOCATION_ID=$(systemctl show -P InvocationID tor)" --no-pager -o cat | grep 'Bootstrapped 100%'; }
tor_said() { journalctl -b -u tor --no-pager -o cat -n 12 | cut -c1-200; }
if within 150 agreed; then
    ok "there is a Tor network of six relays to use"
else
    bad "there is a Tor network of six relays to use" "$(tail -n 5 "$tornet/11/log")"
fi
names_told() { [[ $(there dig +short +time=2 +tries=1 @198.51.100.11 "$PAGE_NAME" A 2> /dev/null) == "$PAGE" ]]; }
if within 30 names_told; then ok "with a name server that knows the page's name"; else bad "with a name server that knows the page's name" "$(tail -n 4 "$tornet/names.log")"; fi
expect "asked without Tor, the page sees this machine's address" "$(asked_from $PAGE)$(cat "$tornet/page.log")" "$US"
printf 'SocksPort 127.0.0.1:9050\nHiddenServiceDir %s\nHiddenServicePort 80 %s:80\n' "$tornet/somebody/onion" "$PAGE" | another_tor somebody

cp -a /etc/tor/torrc "$work/torrc-as-it-was"
cat "$tornet/network" >> /etc/tor/torrc
run shadow-mode privacy
answered=$(date +%s)
went "privacy mode switches on"
within 120 connected || true
if connected > /dev/null; then
    ok "and its Tor connects"
else
    bad "and its Tor connects" "$(tor_said)"
fi
# shadow-mode waits 45 seconds for that, and a slow machine can need longer. What
# it says has to be what was so when it said it, give or take its last look.
connected_at() { journalctl "_SYSTEMD_INVOCATION_ID=$(systemctl show -P InvocationID tor)" --no-pager -o short-unix | grep -m 1 'Bootstrapped 100%' | cut -d. -f1; }
since=$(connected_at)
case $said in
    *'Tor is connected. Everything now goes through it'*) told=connected; [[ -n $since ]] && (( since <= answered )) && was=connected || was="not yet" ;;
    *'Tor has not connected yet. Nothing leaves'*)        told="not yet"; [[ -n $since ]] && (( since < answered - 2 )) && was=connected || was="not yet" ;;
    *)                                                    told="neither: $(tail -n 4 <<< "$said")"; was="one of the two" ;;
esac
expect "and shadow-mode says whether it had by then ($told)" "$told" "$was"
# All that leaves for that internet from here on.
tcpdump -i bt-out -s 0 -U -w - "ip or ip6" > "$air/tor.pcap" 2> /dev/null &
tcpdump_pid=$!
within 20 test -s "$air/tor.pcap" || true
seen_as=$(asked_from $PAGE)
if a_relay "$seen_as"; then
    ok "the page sees the address of a relay now, not this machine's"
else
    bad "the page sees the address of a relay now, not this machine's" "it says [$seen_as]" "$(tor_said)"
fi
seen_as=$(asked_from $PAGE_NAME)
if a_relay "$seen_as"; then ok "by its name as well"; else bad "by its name as well" "it says [$seen_as]" "$(tail -n 2 "$tornet/names.log")"; fi
seen_as=$(asked_from $PAGE root)
if a_relay "$seen_as"; then ok "and when root asks"; else bad "and when root asks" "it says [$seen_as]"; fi
expect "a name server asked directly is answered by Tor in its place" \
    "$(dig +short +time=$(( 15 * patience )) +tries=1 @192.0.2.53 $PAGE_NAME A 2> /dev/null)" "$PAGE"
onion=$(cat "$tornet/somebody/onion/hostname" 2> /dev/null)
reaches_onion() { [[ -n $(asked_from "$onion") ]]; }
if [[ -n $onion ]] && within 120 reaches_onion; then
    ok "an onion service is reached by any program"
else
    bad "an onion service is reached by any program" "[$onion]" "$(tail -n 3 "$tornet/somebody/log")"
fi
run shadow-mode check
went "shadow-mode check agrees that nothing leaves beside Tor"
kill "$tcpdump_pid" 2> /dev/null
wait "$tcpdump_pid" 2> /dev/null
# leaves_for <file>: where what this machine sent went, and by what protocol.
# The recording has both directions, and the far end sends things of its own
# accord too (it asks for IPv6 routers). Which end a packet is from is told by
# the address of the card, whatever IP address it carries.
leaves_for() {
    tcpdump -nr "$1" "ether src $(cat /sys/class/net/bt-out/address)" 2> /dev/null \
        | awk '{ to = $5; sub(/:$/, "", to); print ($2 == "IP" && /Flags/ ? "tcp" : "other"), to }' \
        | sort | uniq -c | sort -rn
}
beside=$(leaves_for "$air/tor.pcap" | grep -vE ' tcp 198\.51\.100\.1[1-6]\.(5000|7000)$')
to_relays=$(leaves_for "$air/tor.pcap" | grep -cE ' tcp 198\.51\.100\.1[1-6]\.(5000|7000)$')
if [[ -z $beside ]] && (( to_relays > 0 )); then
    ok "on the wire there were connections to relays all the while, and nothing else"
else
    bad "on the wire there were connections to relays all the while, and nothing else" "relays: $to_relays" "$beside"
fi

# A bridge, which is not on the list, behind the disguise.
printf '%s\n' "Nickname bridge" "Address $BRIDGE" "BridgeRelay 1" "PublishServerDescriptor 0" "ORPort $BRIDGE:5000" "SocksPort 0" "ExtORPort auto" \
    "OutboundBindAddress $BRIDGE" "ServerTransportPlugin obfs4 exec /usr/lib/shadowos/tor/lyrebird" \
    "ServerTransportListenAddr obfs4 $BRIDGE:4430" | another_tor bridge
bridge_line() {
    sed -n 's/^Bridge \(obfs4 .*\)$/\1/p' "$tornet/bridge/pt_state/obfs4_bridgeline.txt" 2> /dev/null \
        | sed "s/<IP ADDRESS>:<PORT>/$BRIDGE:4430/; s/<FINGERPRINT>/$(cut -d' ' -f2 "$tornet/bridge/fingerprint")/"
}
has_a_line() { [[ -n $(bridge_line) ]]; }
within 30 has_a_line || true
run shadow-bridges use "$(bridge_line)"
went "a bridge of one's own can be set"
tcpdump -i bt-out -s 0 -U -w - "ip or ip6" > "$air/bridge.pcap" 2> /dev/null &
tcpdump_pid=$!
if within 120 connected; then ok "Tor connects through it"; else bad "Tor connects through it" "$(bridge_line)" "$(tor_said)"; fi
seen_as=$(asked_from $PAGE)
if a_relay "$seen_as"; then ok "and carries a program's connection"; else bad "and carries a program's connection" "it says [$seen_as]"; fi
kill "$tcpdump_pid" 2> /dev/null
wait "$tcpdump_pid" 2> /dev/null
expect "somebody on the line sees one address, which is not on the list" \
    "$(leaves_for "$air/bridge.pcap" | awk '{ print $2, $3 }' | paste -sd,)" "tcp $BRIDGE.4430"
run shadow-bridges off
went "and it can be switched off"
# Ghost mode, from here: Tor goes on, or starts again, and carries what is asked.
run shadow-mode ghost
went "ghost mode switches on"
within 120 connected || true
seen_as=$(asked_from $PAGE_NAME)
if a_relay "$seen_as"; then ok "and what is asked in it comes from a relay too"; else bad "and what is asked in it comes from a relay too" "it says [$seen_as]" "$(tail -n 2 "$tornet/names.log")" "$(tor_said)"; fi
run shadow-mode normal
went "ghost mode switches off"
expect "the page sees this machine's address again"        "$(asked_from $PAGE)" "$US"

# From the start once more, as a live system makes it: closed, until whoever sits
# at it has said how. Saying so takes no password, from the desktop's session.
in_session() { # <seconds to wait> <command>: what it said is in $said, how it ended in $rc
    local wait=$1 out=/home/shadow/in-session
    rm -f "$out" "$out.rc"
    as_shadow hyprctl -i 0 dispatch "hl.dsp.exec_cmd([[sh -c '$2 > $out 2>&1; echo \$? > $out.rc']])" > /dev/null 2>&1
    within "$wait" test -s "$out.rc" || true
    said=$(cat "$out" 2>&1)
    rc=$(cat "$out.rc" 2> /dev/null || echo "nothing")
    rm -f "$out" "$out.rc"
}
rm -f /var/lib/shadowos/current-mode /run/shadowos/mode-restored
run shadow-mode restore
expect "started again from the beginning, Tor waits"       "$rc $(shadow-connect --status) $(cat /var/lib/shadowos/current-mode)" "0 waiting privacy"
expect "and the page is not reached"                       "$(asked_from $PAGE)$(asked_from $PAGE_NAME)" ""
run shadow-mode ghost
expect "switching to ghost mode does not connect it either" "$rc $(shadow-connect --status) $(systemctl is-active tor.service)" "0 waiting inactive"
in_session 30 "shadow-connect --direct"
if [[ $rc == 0 && $said == *"100 "* ]]; then ok "told to connect, by the live user and without a password, it does"; else bad "told to connect, by the live user and without a password, it does" "it ended with $rc and said:" "$said" "$(tor_said)"; fi
expect "and says so"                                       "$(shadow-connect --status)" connected
seen_as=$(asked_from $PAGE_NAME)
if a_relay "$seen_as"; then ok "the page sees the address of a relay"; else bad "the page sees the address of a relay" "it says [$seen_as]" "$(tor_said)"; fi
in_session 10 "shadow-connect --hidden"
expect "once it is connected, this changes nothing any more" "$rc $(shadow-bridges state)" "0 off"
run shadow-mode normal
went "and back to normal mode"

# Remote help, from the other end: somebody with the address and the password
# that were read out to them, and a Tor of their own.
run env SUDO_USER=shadow shadow-help-me 30
told=$(sed 's/\x1b\[[0-9;]*m//g' <<< "$said")
one_time=$(grep -oE '\b[A-Z2-7]{4}(-[A-Z2-7]{4}){3}\b' <<< "$told" | head -n 1)
address=$(grep -oE '\b[a-z2-7]{56}\.onion\b' <<< "$told" | head -n 1)
printf '%s\n' "$one_time" > "$work/said-over-the-phone"
from_far() {
    [[ $(SSH_ASKPASS="$work/askpass" SSH_ASKPASS_REQUIRE=force ip netns exec bt-tor timeout $(( 60 * patience )) \
        ssh -o ProxyCommand="ncat --proxy-type socks5 --proxy-dns remote --proxy 127.0.0.1:9050 %h %p" -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o NumberOfPasswordPrompts=1 \
        -o PreferredAuthentications=password "shadow@$address" id -un < /dev/null 2> "$work/from-far") == shadow ]]
}
if [[ -n $address ]] && within 150 from_far; then
    ok "somebody far away gets in with the address and password of a help session"
else
    bad "somebody far away gets in with the address and password of a help session" "[$address] $(tail -n 2 "$work/from-far" 2> /dev/null)" "$(tor_said)"
fi
run shadow-help-me-stop
went "and is out when it ends"
if from_far; then bad "the address leads nowhere then" "it still answers"; else ok "the address leads nowhere then"; fi

# The network goes, and with it what ShadowOS's Tor remembers of it.
systemctl stop tor
cat "$work/torrc-as-it-was" > /etc/tor/torrc
find /var/lib/tor -maxdepth 1 -type f \( -name 'cached-*' -o -name state \) -delete
ip netns pids bt-tor | xargs -r kill
ip netns del bt-tor
ip link del bt-out 2> /dev/null

# ── Developer and gaming mode ────────────────────────────────────────────────
echo
echo "Developer and gaming mode, as installed:"
ip netns add bt-lan
ip link add bt-dev type veth peer name bt-devpeer netns bt-lan
ip addr add 10.96.0.2/24 dev bt-dev
ip link set bt-dev up
ip -n bt-lan addr add 10.96.0.1/24 dev bt-devpeer
ip -n bt-lan link set bt-devpeer up
nc -lk 0.0.0.0 3000 > /dev/null 2>&1 &
listeners=$!
nc -lk 0.0.0.0 3001 > /dev/null 2>&1 &
listeners+=" $!"
served() { [[ $(ss -H -ltn 'sport = :3000 or sport = :3001' | wc -l) == 2 ]]; }
within 10 served || true
# Another machine on the network, asking for a port of this one.
from_lan() { ip netns exec bt-lan timeout $((5 * patience)) bash -c "exec 3<> /dev/tcp/10.96.0.2/$1" 2> /dev/null && echo open || echo closed; }
expect "in normal mode, what listens here is not reached from the network" "$(from_lan 3000) $(from_lan 3001)" "closed closed"
run shadow-mode dev
went "dev mode switches on"
expect "a port it says is open is, and another is not"     "$(from_lan 3000) $(from_lan 3001)" "open closed"
run shadow-mode gaming
went "gaming mode switches on"
expect "the port is closed again with dev mode gone"       "$(from_lan 3000)" closed
run shadow-mode normal
went "and normal mode switches back"
# shellcheck disable=SC2086
kill $listeners 2> /dev/null
ip netns del bt-lan 2> /dev/null

# ── Ghost mode ───────────────────────────────────────────────────────────────
# Privacy mode with nothing kept. It says that the home directory, the system
# log, the audit log, /var/tmp and NetworkManager's record of networks live in
# memory while it lasts, and are gone when it ends. That is looked for where
# it would show: on the disk, while the mode is on, through a second view of
# the root filesystem that has nothing mounted over its directories. (On this
# live system the "disk" is the medium's own layer of changes; on an installed
# one it is the disk.)
echo
echo "Ghost mode, as installed:"
under=$work/under
mkdir -p "$under"
mount --bind / "$under"
# Its own from here on: what is mounted over a directory later is not mounted
# over this view of it.
mount --make-private "$under"
sudo -u shadow sh -c 'echo kept > "$HOME/from-before.txt"'
complaining=$(grep -c '(complain)' /sys/kernel/security/apparmor/profiles 2> /dev/null)
ghost_places="/var/log/audit /var/tmp /var/lib/NetworkManager /etc/NetworkManager/system-connections"
# A Bluetooth radio, simulated, that is switched on, and a webcam's driver. (It
# loads without a webcam.)
bluetooth() {
    local radio
    for radio in /sys/class/rfkill/*; do
        [[ $(cat "$radio/type" 2> /dev/null) == bluetooth ]] && { [[ $(< "$radio/soft") == 0 ]] && echo on || echo off; }
    done | paste -sd' '
}
webcam() { [[ -d /sys/module/uvcvideo ]] && echo driver || echo none; }
modprobe hci_vhci 2> /dev/null
exec 7<> /dev/vhci
printf '\xff\x00' >&7
there_is_bluetooth() { [[ -n $(bluetooth) ]]; }
within 10 there_is_bluetooth || true
rfkill unblock bluetooth
modprobe uvcvideo 2> /dev/null
expect "there is a Bluetooth radio, switched on, and a webcam's driver" "$(bluetooth) $(webcam)" "on driver"
# And an adapter that is used now, and is not plugged in when the mode starts.
# systemd-rfkill notes for each adapter whether it was on, a few seconds later,
# and puts it back to that when it is plugged in again. It tells adapters apart
# by where they are plugged in, which a simulated one has to be given.
mkdir -p /run/udev/rules.d
echo 'SUBSYSTEM=="rfkill", ATTR{name}=="hci1", ENV{ID_PATH}="boot-test"' > /run/udev/rules.d/90-boot-test.rules
udevadm control --reload
two_radios() { [[ $(bluetooth) == *" "* ]]; }
one_radio() { [[ $(bluetooth) != *" "* ]]; }
plug_in() { exec 8<> /dev/vhci; printf '\xff\x00' >&8; within 10 two_radios || true; }
unplug() { exec 8>&-; within 10 one_radio || true; }
noted() { cat /var/lib/systemd/rfkill/boot-test:bluetooth 2> /dev/null; }
noted_on() { [[ $(noted) == 0 ]] && ! systemctl is-active --quiet systemd-rfkill.service; }
plug_in
rfkill unblock bluetooth
within 30 noted_on || true
unplug
expect "one that was used and unplugged is down as on"     "$(noted)" 0
before=$work/ghost-before
touch "$before"
sleep 1
# As when the live user runs "sudo shadow-mode ghost": sudo names them.
run env SUDO_USER=shadow shadow-mode ghost
went "it switches on"
expect "and says that freed memory is wiped"               "$(grep -c 'Memory is wiped as it is released' <<< "$said") $(grep -c 'NOT wiped' <<< "$said")" "1 0"
expect "it says that Bluetooth and the webcam are off, and they are" \
    "$(grep -cE '✓ (Bluetooth|Webcam) off' <<< "$said") $(bluetooth) $(webcam)" "2 off none"
# The kernel blocks a radio as it is plugged in, and systemd-rfkill would switch
# it on again a moment later: looked at right away, it is off either way.
plug_in
sleep 3
expect "a Bluetooth adapter that was in use before stays off when it is plugged in now" "$(bluetooth)" "off off"
unplug
expect "and is down as off for a start in this mode"       "$(noted)" 1
expect "the webcam's driver is refused" \
    "$(modprobe uvcvideo 2> /dev/null && echo loaded || echo refused) $(webcam)" "refused none"
expect "shadow-mode check agrees that nothing can leave"   "$(shadow-mode check; echo $?)" 0
expect "the home directory is in memory, its owner's alone, with no devices and no programs that run as root" \
    "$(findmnt -n -o FSTYPE /home/shadow 2>&1) $(stat -c '%U %a' /home/shadow) $(findmnt -n -o OPTIONS /home/shadow | tr ',' '\n' | grep -cxE 'nosuid|nodev')" "tmpfs shadow 700 2"
expect "it starts as a new account's does, without what was in the real one" \
    "$([[ -e /home/shadow/.config/hypr/hyprland.lua ]] && echo settings) $([[ -e /home/shadow/from-before.txt ]] && echo old || echo new)" "settings new"
expect "the audit log, /var/tmp, and NetworkManager's records of networks are in memory too" \
    "$(for place in $ghost_places; do findmnt -n -o FSTYPE "$place" 2>&1; done | paste -sd' ')" "tmpfs tmpfs tmpfs tmpfs"
expect "each as it was: /var/tmp anybody's to write in, the others root's alone" \
    "$(stat -c '%a' /var/tmp) $(for place in /var/log/audit /var/lib/NetworkManager /etc/NetworkManager/system-connections; do stat -c '%U %a' "$place"; done | paste -sd' ')" "1777 root 700 root 700 root 700"
expect "NetworkManager has everything it had" \
    "$(comm -23 <(ls -A "$under/var/lib/NetworkManager" | sort) <(ls -A /var/lib/NetworkManager | sort) | paste -sd' ')" ""
# Switching the mode on gave the network adapter a new address and connected
# again, and NetworkManager writes down the address it is given.
wrote_lease() { [[ -n $(find /var/lib/NetworkManager -type f -newer "$before" 2> /dev/null | head -n 1) ]]; }
if within 60 wrote_lease; then
    ok "the address the network gave it is written down, in memory"
else
    bad "the address the network gave it is written down, in memory" "nothing in /var/lib/NetworkManager is newer than the switch"
fi
expect "and not on the disk"                               "$(find "$under/var/lib/NetworkManager" -type f -newer "$before" 2> /dev/null | wc -l)" 0
expect "the machine has a name made up for the session"    "$(hostnamectl hostname 2> /dev/null | grep -cE '^host-[0-9a-f]{8}$')" 1
expect "AppArmor enforces the profiles it had only been watching ($complaining of them)" \
    "$(grep -c '(complain)' /sys/kernel/security/apparmor/profiles 2> /dev/null)" 0
# A session: a file kept, a temporary file, a line in the log, a program
# started as a service, a login. Each is written down somewhere.
stamp=$work/ghost-stamp
touch "$stamp"
sleep 1
marker=ghost$RANDOM$RANDOM
sudo -u shadow sh -c "echo $marker > \"\$HOME/note.txt\"; echo $marker > /var/tmp/$marker.txt"
logger -t ghost-test "$marker"
systemd-run --quiet --wait --collect --unit="$marker" /usr/bin/true 2> /dev/null
su -s /bin/sh -c true shadow 2> /dev/null
sync
sleep 2
expect "the session is in the system log while the mode lasts" "$(journalctl -t ghost-test --no-pager -o cat 2> /dev/null | grep -c "$marker")" 1
recorded() { grep -q "unit=$marker" /var/log/audit/audit.log 2> /dev/null; }
if within 20 recorded; then
    ok "and in the audit log, which is still kept"
else
    bad "and in the audit log, which is still kept" "auditd is $(systemctl is-active auditd 2>&1); /var/log/audit has: $(ls -la /var/log/audit 2>&1 | tail -n +2 | paste -sd';')"
fi
# What may be written to the disk in a session: Tor's own state (the relays
# it has chosen to enter the network through, which it keeps on purpose), the
# time of the clock and of the last run of a timer, whether a radio is blocked, and
# the mode's record of itself.
written=$(find "$under" -xdev \( -type f -o -type l \) -newer "$stamp" 2> /dev/null | sed "s|^$under||" \
    | grep -vE '^/var/lib/tor/|^/var/lib/systemd/(timesync/clock|random-seed|timers/[^/]+|rfkill/[^/]+)$|^/var/lib/shadowos/' | sort)
expect "none of it was written to the disk" "$(paste -sd' ' <<< "$written")" ""
expect "and the disk does not hold a word of it" \
    "$(grep -rlaF "$marker" "$under/var" "$under/etc" "$under/home" "$under/root" 2> /dev/null | sed "s|^$under||" | paste -sd' ')" ""

run shadow-mode normal
went "it switches off"
expect "Bluetooth is on again, as it was, and a webcam would work" \
    "$(bluetooth) $(modprobe uvcvideo 2> /dev/null && webcam)" "on driver"
expect "and what is on file for it is what was, with systemd-rfkill back to keep it" \
    "$(noted) $(systemctl is-active systemd-rfkill.socket)" "0 active"
exec 7>&-
rm -f /run/udev/rules.d/90-boot-test.rules
expect "the home directory is the real one again, with what was in it" \
    "$(findmnt -n -t tmpfs /home/shadow | wc -l) $(cat /home/shadow/from-before.txt 2>&1)" "0 kept"
expect "what the session kept there is gone, and so is its temporary file" \
    "$([[ -e /home/shadow/note.txt ]] && echo note) $([[ -e /var/tmp/$marker.txt ]] && echo temporary)" " "
expect "no place is left in memory that the mode had put there" \
    "$(for place in $ghost_places; do findmnt -n -t tmpfs "$place"; done | wc -l)" 0
expect "the system log has none of the session"            "$(journalctl -t ghost-test --no-pager -o cat 2> /dev/null | grep -c "$marker") $(grep -rlaF "$marker" /var/log/journal /run/log/journal 2> /dev/null | wc -l)" "0 0"
expect "nor has the audit log"                             "$(grep -rlaF "$marker" /var/log/audit 2> /dev/null | wc -l)" 0
after=after$RANDOM$RANDOM
systemd-run --quiet --wait --collect --unit="$after" /usr/bin/true 2> /dev/null
recorded_on_disk() { grep -q "unit=$after" "$under/var/log/audit/audit.log" 2> /dev/null; }
if within 20 recorded_on_disk; then
    ok "which is written to the disk again from here on"
else
    bad "which is written to the disk again from here on" "auditd is $(systemctl is-active auditd 2>&1); on the disk: $(ls -la "$under/var/log/audit" 2>&1 | tail -n +2 | paste -sd';')"
fi
expect "the machine has its own name back"                 "$(hostnamectl hostname 2> /dev/null)" shadowos
expect "AppArmor is watching again what it was watching before" "$(grep -c '(complain)' /sys/kernel/security/apparmor/profiles 2> /dev/null)" "$complaining"
nothing_failed "and nothing is left failed"
rm -f /home/shadow/from-before.txt
umount "$under" 2> /dev/null

# ── Wi-Fi ────────────────────────────────────────────────────────────────────
# Most machines join networks over Wi-Fi, and the test's machine has no Wi-Fi
# adapter. The kernel can make some (mac80211_hwsim): radios that hear only
# each other, and a device, hwsim0, on which everything they send can be read,
# as anybody near a real one can with a receiver. So the test does not take
# the settings' word for what goes out: it listens.
echo
echo "Wi-Fi, on simulated adapters:"
unknown_keys=$(journalctl -b -u NetworkManager --no-pager -o cat 2> /dev/null | grep -F "config: unknown key" | sed 's/.*unknown key //' | sort -u)
expect "NetworkManager reads every line of its configuration" "$(paste -sd';' <<< "$unknown_keys")" ""
# ShadowOS borrows such an adapter itself for a moment, as Wi-Fi starts, to
# switch Wi-Fi Direct off (/etc/wpa_supplicant/shadowos-no-pairing.sh).
expect "Wi-Fi Direct was switched off as Wi-Fi started, and the borrowed adapter is gone" \
    "$(journalctl -b -u wpa_supplicant --no-pager -o cat 2> /dev/null | grep '^Wi-Fi Direct ' | tail -n 1), $([[ -d /sys/devices/virtual/mac80211_hwsim ]] && echo there || echo gone)" \
    "Wi-Fi Direct is switched off, gone"
wifi_ifaces() { iw dev 2> /dev/null | awk '$1 == "Interface" { print $2 }' | sort; }
wifi_waiting() { nmcli -t -f DEVICE,TYPE,STATE device 2> /dev/null | awk -F: '$2 == "wifi" && $3 == "disconnected" { print $1 }' | sort; }
# taken_up <how many>: that many adapters, each with one interface, and
# NetworkManager has every one of them waiting to be used.
taken_up() { [[ $(wifi_ifaces | wc -l) == "$1" && $(wifi_waiting) == "$(wifi_ifaces)" ]]; }
no_wifi() { [[ -z $(wifi_ifaces) ]]; }
# The addresses the adapters were made with. The simulated ones have three each.
built_in() { cat /sys/class/ieee80211/*/addresses 2> /dev/null | sort -u; }
address() { cat "/sys/class/net/$1/address" 2> /dev/null; }
# add_radios <how many> [option of the module...]: and listen from then on.
plugged_in=0
add_radios() {
    local radios=$1
    shift
    plugged_in=$((plugged_in + 1))
    modprobe mac80211_hwsim radios="$radios" "$@" 2> /dev/null
    ip link set hwsim0 up 2> /dev/null
    tcpdump -i hwsim0 -s 0 -U -w - > "$air/$plugged_in.pcap" 2> /dev/null &
    built_in >> "$work/built-in"
}
remove_radios() { rmmod mac80211_hwsim 2> /dev/null; within 10 no_wifi || true; }

# Plugged in while ShadowOS runs, as a USB adapter is, again and again: one,
# and two at the same moment; and of both kinds there are, those with a
# device of their own for pairing with phones and printers and those without.
stuck="" shown=""
for round in 1 2; do
    for kind in "1 support_p2p_device=1" "1 support_p2p_device=0" "2 support_p2p_device=1" "2 support_p2p_device=0"; do
        read -r radios option <<< "$kind"
        add_radios "$radios" "$option"
        if within 30 taken_up "$radios"; then
            for dev in $(wifi_ifaces); do
                grep -qxF "$(address "$dev")" <<< "$(built_in)" && shown+=" $dev:$(address "$dev")"
            done
            # Long enough to look for networks, which is what is listened to.
            sleep 2
        else
            stuck+=" [round $round, $kind: $(nmcli -t -f DEVICE,TYPE,STATE device 2> /dev/null | grep ':wifi:' | paste -sd' '), interfaces $(wifi_ifaces | paste -sd' ')]"
        fi
        remove_radios
    done
done
expect "adapters plugged in while it runs are taken up, one or two at a time ($plugged_in times)" "${stuck# }" ""
expect "none of them shows the hardware address it was made with" "${shown# }" ""
# An adapter that is there before Wi-Fi starts, as a built-in one is at boot.
add_radios 1 support_p2p_device=0
within 30 taken_up 1 || true
run systemctl restart wpa_supplicant.service
sleep 1
if (( rc == 0 )) && within 60 taken_up 1; then
    ok "one that is there when Wi-Fi starts is taken up too"
    sleep 2
else
    bad "one that is there when Wi-Fi starts is taken up too" "restarting it ended with $rc: ${said:-nothing said}" \
        "$(nmcli -t -f DEVICE,TYPE,STATE device 2>&1 | paste -sd' ')"
fi
remove_radios

# Two adapters from here on. One is the test bench's access point, with a
# DHCP server behind it (systemd-networkd, which is on the image and otherwise
# not used); the other is the machine's, used the way a person uses one.
add_radios 2
if within 60 taken_up 2; then
    ap=$(wifi_ifaces | head -n 1)
    sta=$(wifi_ifaces | tail -n 1)
else
    bad "the two adapters of the test bench are taken up" "adapters: [$(wifi_ifaces | paste -sd' ')]" \
        "$(nmcli -t -f DEVICE,TYPE,STATE device 2>&1 | paste -sd' ')"
    ap="" sta=""
fi
if [[ -n $sta ]]; then
    psk=correct-horse-battery
    # ap_up <network name>: the access point, WPA2 with a password.
    ap_started() {
        [[ $(iw dev "$ap" info 2> /dev/null) == *"type AP"* \
            && $(nmcli -t -f GENERAL.STATE connection show bt-ap 2> /dev/null) == *activated* ]]
    }
    ap_up() {
        for _ in 1 2 3; do
            nmcli connection delete bt-ap > /dev/null 2>&1
            nmcli connection add save no type wifi ifname "$ap" con-name bt-ap autoconnect no ssid "$1" mode ap \
                wifi.band bg wifi.channel 1 wifi-sec.key-mgmt wpa-psk wifi-sec.psk "$psk" \
                ipv4.method manual ipv4.addresses 10.77.0.1/24 ipv6.method link-local > /dev/null 2>&1 \
                && nmcli -w $(( 60 * patience )) connection up bt-ap > /dev/null 2>&1
            within 10 ap_started && return 0
        done
        echo "          (the test bench's access point did not start: $(nmcli -t -f DEVICE,TYPE,STATE device 2> /dev/null | grep ':wifi:' | paste -sd' '))"
        return 1
    }
    # join <network name>: what a person does, with NetworkManager's own tool.
    join() {
        for _ in $(seq 1 $(( 15 * patience ))); do
            nmcli device wifi rescan ifname "$sta" > /dev/null 2>&1
            grep -qxF "$1" <<< "$(nmcli -t -f SSID device wifi list ifname "$sta" 2> /dev/null)" && break
            sleep 2
        done
        nmcli -w $(( 90 * patience )) device wifi connect "$1" password "$psk" ifname "$sta"
    }
    address_of() { ip -4 -o addr show dev "$1" 2> /dev/null | awk '{ print $4; exit }'; }
    link_local_of() { ip -6 -o addr show dev "$1" scope link 2> /dev/null | grep -v tentative | awk '{ print $4; exit }'; }
    # The hardware address whoever runs the network sees.
    seen_by_ap() { iw dev "$ap" station dump 2> /dev/null | awk '$1 == "Station" { print $2 }' | paste -sd' '; }
    known() { nmcli -t -f NAME connection show 2> /dev/null | grep -cxF -- "$1"; }
    ap_up shadowtest
    mkdir -p /run/systemd/network
    # It offers IPv6 as well, and says that there are more settings to ask for
    # (DHCPv6).
    cat > /run/systemd/network/10-boot-test-ap.network << EOF
[Match]
Name=$ap
[Network]
Address=10.77.0.1/24
DHCPServer=yes
ConfigureWithoutCarrier=yes
IPv6SendRA=yes
[DHCPServer]
PoolOffset=10
PoolSize=20
EmitDNS=no
EmitRouter=no
[IPv6SendRA]
OtherInformation=yes
RouterLifetimeSec=0
EmitDNS=no
[IPv6Prefix]
Prefix=fd77::/64
EOF
    systemctl start systemd-networkd 2> /dev/null
    # The access point's DHCP server runs on this machine, behind its firewall.
    nft insert rule inet shadowos input iifname "$ap" udp dport 67 accept 2> /dev/null

    # NetworkManager starts joining by the router's button (WPS) by itself at
    # every join, while it looks up the password, and a scan that goes out then
    # carries an ID. It is kept from it (/etc/dbus-1/system.d/shadowos-no-wps.conf).
    # A wrong password is where it would go on for longest; what goes out
    # meanwhile is looked at with everything else, below.
    wifi_object=$(busctl call fi.w1.wpa_supplicant1 /fi/w1/wpa_supplicant1 fi.w1.wpa_supplicant1 GetInterface s "$sta" 2> /dev/null | cut -d'"' -f2)
    run busctl call fi.w1.wpa_supplicant1 "$wifi_object" fi.w1.wpa_supplicant1.Interface.WPS Start 'a{sv}' 2 Role s enrollee Type s pbc
    expect "nothing can start joining by the router's button (WPS)" \
        "${wifi_object:+adapter} $rc $(grep -ciE 'access denied|not allowed' <<< "$said")" "adapter 1 1"
    nmcli device wifi rescan ifname "$sta" > /dev/null 2>&1
    run nmcli -w $(( 60 * patience )) device wifi connect shadowtest password not-the-password ifname "$sta"
    expect "a wrong password does not get in"                 "$(( rc != 0 )) [$(address_of "$sta")]" "1 []"
    nmcli connection delete shadowtest > /dev/null 2>&1

    # Who asks for IPv6 settings gives an ID. NetworkManager's own choice is one
    # made from the machine's ID, the same on every network for good.
    # listen_v6 <name>, then asked_with <name>: the ID given since.
    listen_v6() { tcpdump -i "$ap" -s 0 -U -w - "udp dst port 547" > "$air/dhcpv6-$1.pcap" 2> /dev/null & }
    ids_given() { tshark -r "$air/dhcpv6-$1.pcap" -T fields -e dhcpv6.duid.bytes 2> /dev/null | grep . | sort -u; }
    asked_with() { within 20 ids_given "$1" || true; ids_given "$1" | paste -sd' '; }
    listen_v6 first

    tcpdump -i "$ap" -n -vvv -l -U "udp dst port 67" > "$work/wifi-dhcp.txt" 2>&1 &
    capture=$!
    run join shadowtest
    if (( rc == 0 )) && [[ $(address_of "$sta") == 10.77.0.* ]]; then
        ok "it joins a network with a password (WPA2), and is given an address"
    else
        bad "it joins a network with a password (WPA2), and is given an address" "it ended with $rc and said: $said" "address: [$(address_of "$sta")]"
    fi
    first_seen=$(seen_by_ap)
    expect "whoever runs the network sees a made-up hardware address, not the adapter's own" \
        "$([[ $first_seen =~ ^[0-9a-f]{2}(:[0-9a-f]{2}){5}$ ]] && ! grep -qxF "$first_seen" <<< "$(built_in)" && echo made-up || echo "[$first_seen]") $(( (0x0${first_seen:0:2} & 2) ? 1 : 0 ))" "made-up 1"
    sleep 2
    kill "$capture" 2> /dev/null
    wait "$capture" 2> /dev/null
    # A request for an address may carry the machine's name (option 12, or
    # 81 as a domain name), and many routers show it to whoever runs them.
    # Asking the server for its own options (the parameter list) is not that.
    expect "its request for an address does not carry the machine's name" \
        "$(grep -c 'BOOTP/DHCP, Request' "$work/wifi-dhcp.txt" | sed 's/^[1-9][0-9]*$/sent/') $(grep -cE 'Hostname \(12\), length|FQDN \(81\), length' "$work/wifi-dhcp.txt")" "sent 0"
    expect "it is remembered for next time" \
        "$(known shadowtest) $(nmcli -t -f NAME,FILENAME connection show 2> /dev/null | grep -c '^shadowtest:/etc/NetworkManager/system-connections/')" "1 1"
    # An IPv6 link-local address goes out on every network joined (in router
    # solicitations and neighbour discovery). Made from a key kept on the disk
    # and the profile, it would be the same at every visit to a network, which
    # undoes the made-up hardware address for whoever runs that network.
    has_link_local() { [[ -n $(link_local_of "$sta") ]]; }
    within 30 has_link_local || true
    first=$(link_local_of "$sta")
    first_id=$(asked_with first)
    nmcli device disconnect "$sta" > /dev/null 2>&1
    listen_v6 second
    run nmcli -w $(( 90 * patience )) connection up shadowtest
    within 30 has_link_local || true
    second=$(link_local_of "$sta")
    second_seen=$(seen_by_ap)
    second_id=$(asked_with second)
    if [[ -n $first && -n $second && $first != "$second" ]]; then
        ok "joined again, it has a new IPv6 link-local address"
    else
        bad "joined again, it has a new IPv6 link-local address" "[$first] then [$second]; joining again ended with $rc: $said" \
            "$(nmcli -t -f DEVICE,TYPE,STATE,CONNECTION device 2> /dev/null | grep ':wifi:' | paste -sd' ')"
    fi
    if [[ -n $first_seen && -n $second_seen && $first_seen != "$second_seen" ]]; then
        ok "and a new hardware address: the network cannot tell that it was there before"
    else
        bad "and a new hardware address: the network cannot tell that it was there before" "[$first_seen] then [$second_seen]"
    fi

    if [[ -n $first_id && -n $second_id && $first_id != "$second_id" ]]; then
        ok "asking for IPv6 settings, it gives a new ID each time"
    else
        bad "asking for IPv6 settings, it gives a new ID each time" "[$first_id] then [$second_id]"
    fi

    # What the kernel and the programs that run Wi-Fi said of the two adapters
    # since then, for a join that did not work.
    wifi_log() {
        journalctl -b --since "@$1" --no-pager -o short-precise 2> /dev/null | grep -wE "$sta|$ap" \
            | grep -vE 'audit|policy: |dhcp[46]' | cut -d' ' -f3- | cut -c1-190 | tail -n 60
    }
    # The README's way to let one network know the machine again.
    nmcli connection modify shadowtest connection.stable-id '${CONNECTION}' wifi.cloned-mac-address stable > /dev/null 2>&1
    began=$(date +%s)
    run nmcli -w $(( 90 * patience )) connection up shadowtest
    kept=$(seen_by_ap)
    first_join="joining with it ended with $rc: $said"
    mapfile -t first_log < <(wifi_log "$began")
    nmcli device disconnect "$sta" > /dev/null 2>&1
    run nmcli -w $(( 90 * patience )) connection up shadowtest
    again=$(seen_by_ap)
    if [[ -n $kept && $kept == "$again" ]] && ! grep -qxF "$kept" <<< "$(built_in)"; then
        ok "a network can be given one made-up address to keep, as the README says"
    else
        bad "a network can be given one made-up address to keep, as the README says" "[$kept] then [$again]" \
            "$first_join" "joining again ended with $rc: $said" "${first_log[@]}"
    fi
    nmcli connection modify shadowtest connection.stable-id '' wifi.cloned-mac-address '' > /dev/null 2>&1

    # wpa_supplicant loses a join when the adapter goes down, for its next
    # address, just before the scan that only lists the networks begins
    # (/etc/wpa_supplicant/shadowos-rejoin.sh). It is held still here until both
    # wait for it, and told to go by no scan but the join's own. NetworkManager
    # is waiting for the join by then, so no scan of its own gets in between.
    # Where one still ran, the join is not lost and the service has nothing to
    # do: that shows nothing, and is tried again.
    supplicant() { # verb, member, and what goes with it
        busctl --expect-reply="${reply:-yes}" "$1" fi.w1.wpa_supplicant1 "$supplicant_object" \
            fi.w1.wpa_supplicant1.Interface "${@:2}"
    }
    no_scan()        { [[ $(supplicant get-property Scanning) == "b false" ]]; }
    saw_it_down()    { [[ $(supplicant get-property State) == *interface_disabled* ]]; }
    waits_for_join() { [[ $(nmcli -g GENERAL.STATE device show "$sta") == 50\ * ]]; }
    lose_a_join() {
        nmcli device disconnect "$sta" > /dev/null 2>&1
        sleep "$patience"
        within 30 no_scan || true
        began=$(date +%s)
        kill -STOP "$supplicant_pid"
        nmcli -w $(( 90 * patience )) connection up shadowtest > "$work/lost-join" 2>&1 &
        join_pid=$!
        within 20 waits_for_join || true
        reply=no supplicant call Scan 'a{sv}' 2 Type s active AllowRoam b false
        ip link set "$sta" down
        kill -CONT "$supplicant_pid"
        within 10 saw_it_down || true
        ip link set "$sta" up
        wait "$join_pid"; rc=$?
        told=$(journalctl -b -u shadowos-wifi-rejoin.service --since "@$began" --no-pager -o cat 2> /dev/null)
    }
    supplicant_object=$(busctl call fi.w1.wpa_supplicant1 /fi/w1/wpa_supplicant1 fi.w1.wpa_supplicant1 \
        GetInterface s "$sta" 2> /dev/null | cut -d'"' -f2)
    supplicant_pid=$(systemctl show -P MainPID wpa_supplicant.service)
    supplicant set-property ScanResValidForConnect s 0
    for _ in 1 2 3 4 5; do
        lose_a_join
        (( rc == 0 )) && [[ $told != *"$sta: the join was left waiting"* ]] || break
    done
    if (( rc == 0 )) && [[ $told == *"$sta: the join was left waiting"* ]]; then
        ok "a join that wpa_supplicant loses track of is finished"
    else
        mapfile -t first_log < <(wifi_log "$began")
        bad "a join that wpa_supplicant loses track of is finished" "it ended with $rc: $(head -n 1 "$work/lost-join")" \
            "shadowos-wifi-rejoin.service is $(systemctl is-active shadowos-wifi-rejoin.service) and said: [$told]" "${first_log[@]}"
    fi
    supplicant set-property ScanResValidForConnect s 5

    # Ghost mode keeps no record of a network joined while it lasts.
    under=$work/under-wifi
    mkdir -p "$under"
    mount --bind / "$under"
    mount --make-private "$under"
    run env SUDO_USER=shadow shadow-mode ghost
    went "ghost mode switches on"
    # Switching on gives every adapter a new hardware address, the access
    # point's included, which stops it. The test bench starts it again, and
    # lets its DHCP server through the Tor firewall: the access point is not
    # part of the machine being tested.
    ap_up ghostnet
    nft insert rule inet shadow_privacy in iifname "$ap" udp dport 67 accept 2> /dev/null
    nft insert rule inet shadow_privacy out oifname "$ap" udp sport 67 accept 2> /dev/null
    run join ghostnet
    if (( rc == 0 )) && [[ $(address_of "$sta") == 10.77.0.* ]]; then
        ok "a new network can be joined in ghost mode"
    else
        bad "a new network can be joined in ghost mode" "it ended with $rc and said: $said" "address: [$(address_of "$sta")]"
    fi
    ghost_uuid=$(nmcli -g connection.uuid connection show ghostnet 2> /dev/null)
    expect "while the mode lasts, it is known"                 "$(known ghostnet)" 1
    remembered() { grep -rlaF -e ghostnet ${ghost_uuid:+-e "$ghost_uuid"} "$@" 2> /dev/null | paste -sd' '; }
    expect "and none of it is on the disk" \
        "$(remembered "$under/etc" "$under/var" | sed "s|$under||g")" ""
    run shadow-mode normal
    went "ghost mode switches off"
    expect "the network joined in it is forgotten" \
        "$(known ghostnet) [$(remembered /etc /var)]" "0 []"
    expect "the one joined before it is still known"           "$(known shadowtest)" 1
    umount "$under" 2> /dev/null

    # The test bench goes.
    nmcli connection delete bt-ap shadowtest > /dev/null 2>&1
    handle=$(nft -a list chain inet shadowos input 2> /dev/null | awk -v i="$ap" 'index($0, "iifname \"" i "\" udp dport 67") { print $NF }')
    [[ -n $handle ]] && nft delete rule inet shadowos input handle "$handle" 2> /dev/null
    rm -f /run/systemd/network/10-boot-test-ap.network
    systemctl stop systemd-networkd systemd-networkd.socket 2> /dev/null
fi
remove_radios
wait_for_listeners() { ! pgrep -f 'tcpdump -i hwsim0' > /dev/null; }
within 10 wait_for_listeners || true

# What a receiver nearby would have heard in all of that: the plug-ins, the
# looking for networks, the joining, ghost mode. Every frame names its sender.
senders=$(for heard in "$air"/[0-9]*.pcap; do tcpdump -r "$heard" -e -n 2> /dev/null; done | grep -o -E '(SA|TA):[0-9a-f:]{17}' | cut -d: -f2- | sort | uniq -c)
sort -u -o "$work/built-in" "$work/built-in"
if [[ -z $senders ]]; then
    bad "on the air, no adapter ever used the address it was made with" "nothing was heard at all, so there is nothing to go by"
else
    expect "on the air, no adapter ever used the address it was made with ($(awk '{ n += $1 } END { print n }' <<< "$senders") frames heard)" \
        "$(awk '{ print $2 }' <<< "$senders" | grep -xFf "$work/built-in" | paste -sd' ')" ""
fi
# A scan can carry an offer to pair with phones and printers, and that offer an
# ID, which says that this is the same machine whatever its address. None may.
scans=$(for heard in "$air"/[0-9]*.pcap; do tshark -r "$heard" -Y 'wlan.fc.type_subtype == 4' -T fields -e wps.uuid_e -e wlan.sa 2> /dev/null; done)
if [[ -z $scans ]]; then
    bad "nor did any scan carry an ID" "no scan was heard, so there is nothing to go by"
else
    expect "nor did any scan carry an ID ($(wc -l <<< "$scans") scans from $(awk '{ print $NF }' <<< "$scans" | sort -u | wc -l) addresses heard)" \
        "$(awk 'NF > 1 { n[$1]++ } END { for (id in n) print id " in " n[id] " scans" }' <<< "$scans" | paste -sd';')" ""
fi
rm -rf "$air"

shadow-vpn forget boottest > /dev/null 2>&1
ip netns del bt-server 2> /dev/null

echo
if (( failed )); then
    echo "$failed of $total checks failed."
else
    echo "All $total checks passed."
fi
systemctl poweroff
