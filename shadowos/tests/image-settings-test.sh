#!/usr/bin/env bash
# Does an update bring the image's settings to a machine that is already
# installed, and leave alone what somebody changed there?
#
#   shadowos/tests/image-settings-test.sh
#
# Some of the image's settings can belong to no package. shadowos-base carries
# them, and its program image-settings puts them in place whenever pacman
# installs or upgrades the package (packaging/arch/shadowos-base). This runs
# that program on machines made up in a temporary directory:
#
#   - one from before there was a record, with settings as an image had them,
#     edited ones, deleted ones, and ones that ShadowOS has dropped since;
#   - the same machine at the next releases;
#   - one that was not installed from the image.
#
# The settings of the DNS service and of Tor are the real files, and dnscrypt-proxy
# and Tor say themselves whether they can work with what comes out.
#
# Nothing outside a temporary directory is touched.
#
# Needs: awk, diffutils, dnscrypt-proxy, fontconfig and two fonts, tor.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
program=$here/../../packaging/arch/shadowos-base/image-settings
profile=$here/../profile/airootfs

for tool in awk cmp dnscrypt-proxy fc-list tor; do
    command -v "$tool" > /dev/null || { echo "Missing: $tool" >&2; exit 2; }
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failed=0 total=0
ok()    { total=$((total + 1)); printf '  ok    %s\n' "$1"; }
bad()   { total=$((total + 1)); failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"; shift; (( $# )) && printf '          %s\n' "$@"; }
check() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "got [$2], and should have got [$3]"; fi; }

root=$work/machine
image=$root/usr/share/shadowos/image
# has <path>: what the machine has there.
has() { if [[ -L $root/$1 ]]; then echo "-> $(readlink "$root/$1")"; elif [[ -e $root/$1 ]]; then cat "$root/$1"; else echo "(nothing)"; fi; }
sum()    { sha256sum | cut -d' ' -f1; }
update() { said=$(bash "$program" "$root" 2>&1); status=$?; }
says()   { if grep -qF -- "$2" <<< "$said"; then ok "$1"; else bad "$1" "it said:" "$said"; fi; }
# Every file and link in the machine's /etc, with its mode and what is in it.
state() {
    local path
    (cd "$root/etc" && find . \( -type f -o -type l \) | sort | while IFS= read -r path; do
        if [[ -L $path ]]; then echo "$path -> $(readlink "$path")"; else echo "$path $(stat -c %a "$path") $(sum < "$path")"; fi
    done)
}

# ── A machine from before there was a record ─────────────────────────────────
mkdir -p "$root"/etc/{shadowos/desktop,conf.d,units,old.d,dnscrypt-proxy} "$image"/etc/{conf.d,units,fresh.d,dnscrypt-proxy}
ln -s /etc/skel/.config/hypr/hyprland.lua "$root/etc/shadowos/desktop/hyprland.lua"

echo 'one, first version'  > "$root/etc/conf.d/untouched.conf"
chmod 600 "$root/etc/conf.d/untouched.conf"
echo 'one, second version' > "$image/etc/conf.d/untouched.conf"
echo 'mine'                > "$root/etc/conf.d/edited.conf"
echo 'two, second version' > "$image/etc/conf.d/edited.conf"
echo 'three'               > "$image/etc/conf.d/deleted.conf"
echo 'four'                > "$image/etc/fresh.d/fresh.conf"
chmod 640 "$image/etc/fresh.d/fresh.conf"
echo 'five'                > "$root/etc/conf.d/same.conf"
echo 'five'                > "$image/etc/conf.d/same.conf"
echo 'dropped'             > "$root/etc/old.d/dropped.conf"
echo 'dropped, but mine'   > "$root/etc/conf.d/dropped-edited.conf"
ln -s /usr/lib/systemd/system/gone.service "$root/etc/units/gone.service"
ln -s /usr/lib/systemd/system/kept.service "$image/etc/units/kept.service"
ln -s /dev/null "$image/etc/units/off.service"
echo "somebody's own"      > "$root/etc/conf.d/own.conf"

# The DNS settings as an earlier release might have had them, in which
# shadowos-setup chose the service that blocks malware.
dns=etc/dnscrypt-proxy/dnscrypt-proxy.toml
malware="server_names = [
    'quad9-dnscrypt-ip4-filter-pri',
    'quad9-doh-ip4-port443-filter-pri',
]"
# with_choice <file> <server_names> <require_nofilter>
with_choice() {
    NAMES=$2 awk -v nofilter="$3" '
        /^server_names = \[/ { print ENVIRON["NAMES"]; skip = 1; next }
        skip { if (/^\]/) skip = 0; next }
        /^require_nofilter = / { print "require_nofilter = " nofilter; next }
        { print }' "$1"
}
cp "$profile/$dns" "$image/$dns"
{ echo '## The first line of an earlier release.'; cat "$profile/$dns"; } > "$work/earlier.toml"
with_choice "$work/earlier.toml" "$malware" false > "$root/$dns"
rest=$(awk '/^server_names = \[/ { list = 1 }
            !list && !/^require_nofilter = / { print }
            list && /^\]/ { list = 0 }' "$work/earlier.toml" | sum)

cat > "$root/usr/share/shadowos/image.before" <<EOF
# what images had
always etc/conf.d/untouched.conf
file:$(echo 'one, first version' | sum) etc/conf.d/untouched.conf
always etc/conf.d/edited.conf
file:$(echo 'two, first version' | sum) etc/conf.d/edited.conf
always etc/conf.d/deleted.conf
file:$(echo 'three' | sum) etc/conf.d/deleted.conf
file:$(echo 'four' | sum) etc/fresh.d/fresh.conf
file:$(echo 'five' | sum) etc/conf.d/same.conf
file:$(echo 'dropped' | sum) etc/old.d/dropped.conf
file:$(echo 'dropped, first version' | sum) etc/conf.d/dropped-edited.conf
link:/usr/lib/systemd/system/gone.service etc/units/gone.service
rest:$rest $dns
EOF

echo "The first update of a machine from before there was a record"
update
check "ends well" "$status" 0
check "a setting that is still the image's gets the new version" "$(has etc/conf.d/untouched.conf)" "one, second version"
check "and keeps the mode it has on this machine"        "$(stat -c %a "$root/etc/conf.d/untouched.conf")" 600
check "an edited one stays as it is"                     "$(has etc/conf.d/edited.conf)" "mine"
says  "and is named, with where the new one is"          "/etc/conf.d/edited.conf   (what ShadowOS has: /usr/share/shadowos/image/etc/conf.d/edited.conf)"
check "one that was deleted stays deleted"               "$(has etc/conf.d/deleted.conf)" "(nothing)"
check "one that is new since is there"                   "$(has etc/fresh.d/fresh.conf)" "four"
check "with the mode the package has it in"              "$(stat -c %a "$root/etc/fresh.d/fresh.conf")" 640
check "a unit that is started now has its link"          "$(has etc/units/kept.service)" "-> /usr/lib/systemd/system/kept.service"
check "and so has one that is switched off now"          "$(has etc/units/off.service)" "-> /dev/null"
check "a setting ShadowOS dropped is gone"               "$(has etc/old.d/dropped.conf)" "(nothing)"
check "with the directory that held nothing else"        "$([[ -e $root/etc/old.d ]] && echo there)" ""
check "and so is the link of a unit it no longer starts" "$(has etc/units/gone.service)" "(nothing)"
check "a dropped one that was edited stays"              "$(has etc/conf.d/dropped-edited.conf)" "dropped, but mine"
says  "and is named"                                     "/etc/conf.d/dropped-edited.conf   (ShadowOS no longer has this file)"
check "a file ShadowOS never had is not touched"         "$(has etc/conf.d/own.conf)" "somebody's own"
says  "it says to restart"                               "restart when it suits you"

echo "The DNS service chosen in shadowos-setup"
check "is kept"                                          "$(sed -n '/^server_names = \[/,/^\]/p' "$root/$dns")" "$malware"
check "with what it needs to work"                       "$(grep '^require_nofilter' "$root/$dns")" "require_nofilter = false"
check "and the rest of the file is the new one"          "$(diff <(with_choice "$image/$dns" "$malware" false) "$root/$dns" && echo same)" same
if dnscrypt-proxy -config "$root/$dns" -check > "$work/dns.log" 2>&1; then
    ok "dnscrypt-proxy accepts it"
else
    bad "dnscrypt-proxy accepts it" "$(tail -n 3 "$work/dns.log")"
fi

echo "The same update again"
before=$(state)
update
check "says nothing" "$said" ""
check "and changes nothing" "$(state)" "$before"

# ── The next releases ────────────────────────────────────────────────────────
echo "The next release, now that there is a record"
echo 'one, third version'    > "$image/etc/conf.d/untouched.conf"
echo 'five, second version'  > "$image/etc/conf.d/same.conf"
echo 'three, second version' > "$image/etc/conf.d/deleted.conf"
echo 'six'                   > "$image/etc/conf.d/sixth.conf"
unlink "$image/etc/fresh.d/fresh.conf"
unlink "$root/etc/units/off.service"
ln -sfn /usr/lib/systemd/system/other.service "$image/etc/units/kept.service"
update
check "ends well" "$status" 0
check "a setting that is still ShadowOS's gets the new version" "$(has etc/conf.d/untouched.conf)" "one, third version"
check "also one the last release had left as it was"     "$(has etc/conf.d/same.conf)" "five, second version"
check "a link that is to lead elsewhere does"            "$(has etc/units/kept.service)" "-> /usr/lib/systemd/system/other.service"
check "a new one is there"                               "$(has etc/conf.d/sixth.conf)" "six"
check "one that was deleted long ago stays deleted"      "$(has etc/conf.d/deleted.conf)" "(nothing)"
check "and so does a link deleted since"                 "$(has etc/units/off.service)" "(nothing)"
check "one it brought before and has dropped is gone"    "$(has etc/fresh.d/fresh.conf)" "(nothing)"
check "the edited one stays, with nothing new to say about it" \
    "$(has etc/conf.d/edited.conf) $(grep -c edited.conf <<< "$said")" "mine 0"

echo "One that has something new for the edited file"
echo 'two, third version' > "$image/etc/conf.d/edited.conf"
update
check "leaves it"                                        "$(has etc/conf.d/edited.conf)" "mine"
says  "and says so"                                      "/etc/conf.d/edited.conf   (what ShadowOS has"

echo "A DNS service that is not in the file any more"
with_choice "$image/$dns" "server_names = [
    'a-resolver-that-is-gone',
]" true > "$root/$dns"
echo '## One more line in this release.' >> "$image/$dns"
update
check "gives way to the one ShadowOS uses, so that names can be looked up" \
    "$(cmp -s "$root/$dns" "$image/$dns" && echo same)" same
says  "and that is said"                                 "/$dns (what was set in it does not work any more: shadowos-setup)"

echo "The name of the system"
printf 'NAME="ShadowOS"\nPRETTY_NAME="ShadowOS 9"\n' > "$image/etc/os-release"
printf 'NAME="ShadowOS"\nPRETTY_NAME="ShadowOS 8"\nIMAGE_ID=shadowos\nIMAGE_VERSION=8.0-2026.01.01\n' > "$root/etc/os-release"
echo "rest:$(printf 'NAME="ShadowOS"\nPRETTY_NAME="ShadowOS 8"\n' | sum) etc/os-release" >> "$root/var/lib/shadowos/image-settings"
update
check "is the new one, and still says which image it was installed from" "$(has etc/os-release)" \
    "$(printf 'NAME="ShadowOS"\nPRETTY_NAME="ShadowOS 9"\nIMAGE_ID=shadowos\nIMAGE_VERSION=8.0-2026.01.01')"


# shadow-bridges and shadow-help-me write into Tor's settings. That is not
# somebody editing them, and a machine that loses its bridges in an update would
# connect to Tor for everybody on the network to see.
echo "What ShadowOS's own commands wrote into Tor's settings"
torrc=etc/tor/torrc
bridges='## >>> shadow-bridges own — written by "shadow-bridges"; change it with that command
UseBridges 1
ClientTransportPlugin obfs4 exec /usr/lib/shadowos/tor/lyrebird
Bridge obfs4 192.0.2.7:443 0123456789ABCDEF0123456789ABCDEF01234567 cert=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA iat-mode=0
Bridge obfs4 [2001:db8::7]:443 89ABCDEF0123456789ABCDEF0123456789ABCDEF cert=BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB iat-mode=1
## <<< shadow-bridges'
help='## Added by shadow-help-me.
%include /etc/tor/torrc.d/*.conf'
mkdir -p "$root/etc/tor" "$image/etc/tor"
# As image.before has it for the machines that have no record yet.
grep " $torrc\$" "${program%-settings}.before" >> "$root/var/lib/shadowos/image-settings"
cp "$profile/$torrc" "$image/$torrc"
{ cat "$profile/$torrc"; printf '\n%s\n' "$help"; printf '%s\n' "$bridges"; } > "$root/$torrc"
before=$(state)
update
check "is no edit: with nothing new, nothing is said"    "$said" ""
check "and nothing changed"                              "$(state)" "$before"
{ cat "$profile/$torrc"; echo '# A line that is new in this release.'; } > "$image/$torrc"
update
check "stays when the settings around it get the new version" \
    "$(diff <(cat "$image/$torrc"; printf '%s\n%s\n' "$help" "$bridges") "$root/$torrc" && echo same)" same
says  "and that is said"                                 "/$torrc (what was set in it is kept)"
if tor --verify-config -f "$root/$torrc" > "$work/tor.log" 2>&1; then
    ok "Tor accepts it"
else
    bad "Tor accepts it" "$(tail -n 3 "$work/tor.log")"
fi
echo 'ThisIsNoSetting 1' >> "$image/$torrc"
before=$(state)
update
check "a file Tor would not accept is not put there, and the bridges stay" "$(state)" "$before"
says  "which is said"                                    "/$torrc   (what ShadowOS has"
{ cat "$profile/$torrc"; echo '# The release that puts it right.'; } > "$image/$torrc"
update
check "and the next release still gets through" \
    "$(diff <(cat "$image/$torrc"; printf '%s\n%s\n' "$help" "$bridges") "$root/$torrc" && echo same)" same
cp "$profile/$torrc" "$image/$torrc"; cp "$profile/$torrc" "$root/$torrc"
update
{ cat "$profile/$torrc"; echo 'ExitNodes {is}'; } > "$root/$torrc"
{ cat "$profile/$torrc"; echo '# Another new line.'; } > "$image/$torrc"
before=$(state)
update
check "a setting somebody made there by hand is an edit"  "$(state)" "$before"

# Some of the files are ones of Arch's packages. When Arch changes its version,
# pacman puts that next to ShadowOS's as .pacnew, for somebody to merge. There is
# nothing to merge where ShadowOS has a file of its own.
echo "Arch's new version of a file that ShadowOS has its own of"
cp "$profile/$torrc" "$image/$torrc"
{ cat "$profile/$torrc"; printf '%s\n' "$bridges"; } > "$root/$torrc"
update
for path in etc/conf.d/untouched.conf etc/conf.d/edited.conf etc/conf.d/own.conf "$torrc"; do echo "Arch's" > "$root/$path.pacnew"; done
before=$(state | grep -v pacnew)
update
check "is not left for somebody to merge"                "$(has etc/conf.d/untouched.conf.pacnew)" "(nothing)"
says  "which is said"                                    "    /etc/conf.d/untouched.conf"
check "nor where only bridges were added"                "$(has "$torrc.pacnew")" "(nothing)"
check "next to an edited file it stays"                  "$(has etc/conf.d/edited.conf.pacnew)" "Arch's"
check "and next to a file ShadowOS never had"            "$(has etc/conf.d/own.conf.pacnew)" "Arch's"
check "the files in use stay as they are"                "$(state | grep -v pacnew)" "$before"

# ── The browser ──────────────────────────────────────────────────────────────
# LibreWolf reads /etc/librewolf/defaults/pref, and after it its own
# configuration, which sets some of the same settings again. This is that
# configuration, made up; the boot test reads what is in force in the real one.
echo "The browser's settings, on a machine whose accounts got a copy that was never read"
theirs=usr/lib/librewolf/librewolf.cfg cfg=etc/librewolf/librewolf.cfg prefs=etc/librewolf/defaults/pref/shadowos.js
old=etc/skel/.librewolf/shadow.default/user.js
mkdir -p "$root/usr/lib/librewolf" "$image/etc/librewolf/defaults/pref" "$root/${old%/*}" "$root/home/someone/.librewolf/shadow.default"
echo 'user_pref("geo.enabled", false);' | tee "$root/$old" > "$root/home/someone/.librewolf/shadow.default/user.js"
echo "file:$(sum < "$root/$old") $old" >> "$root/var/lib/shadowos/image-settings"
librewolf() {
    cat <<LW
/* LibreWolf's settings, release $1 */
defaultPref("privacy.resistFingerprinting", true);
defaultPref("privacy.resistFingerprinting.letterboxing", false);
pref("webgl.disabled", false); // some reason
lockPref("network.trr.mode", 5);
defaultPref(
  "a.long.one",
  "webgl.disabled"
);
defaultPref("webgl.disabled.not", false);
LW
}
librewolf 1 > "$root/$theirs"
cp "$profile/$prefs" "$image/$prefs"
update
check "ends well" "$status" 0
check "the settings are there for every account"         "$(cmp -s "$root/$prefs" "$profile/$prefs" && echo same)" same
check "LibreWolf's own configuration sets none of them again, and has all the rest" \
    "$(grep -v '^// ' "$root/$cfg")" "$(librewolf 1 | grep -vE '^(defaultPref|pref)\("(privacy\.resistFingerprinting\.letterboxing|webgl\.disabled)",')"
check "everybody can read it"                            "$(stat -c %a "$root/$cfg")" 644
check "new accounts get no copy any more"                "$([[ -e $root/etc/skel/.librewolf ]] && echo there)" ""
check "and nothing in a home directory is touched"       "$(has home/someone/.librewolf/shadow.default/user.js)" 'user_pref("geo.enabled", false);'
before=$(state)
update
check "the same update again says nothing"               "$said" ""
check "and changes nothing"                              "$(state)" "$before"
librewolf 2 > "$root/$theirs"
update
check "a new LibreWolf's configuration is taken over"    "$(grep -c 'release 2' "$root/$cfg") $(grep -c '"webgl.disabled", false' "$root/$cfg")" "1 0"
check "which there is nothing to say about"              "$said" ""
echo 'pref("a.long.one", "mine");' >> "$root/$prefs"
update
check "a setting somebody added to the file stays"       "$(tail -n 1 "$root/$prefs")" 'pref("a.long.one", "mine");'
: > "$root/$prefs"
update
check "with that file emptied, LibreWolf's configuration is all there" \
    "$(grep -v '^// ' "$root/$cfg")" "$(librewolf 2)"
mv "$root/$theirs" "$work/librewolf.cfg"
update
check "without LibreWolf there is no configuration for it" "$(has "$cfg")" "(nothing)"
mv "$work/librewolf.cfg" "$root/$theirs"
echo '// my own' > "$root/$cfg"
update
check "one that somebody wrote stays as it is"           "$(has "$cfg")" "// my own"
unlink "$root/$cfg"
unlink "$root/$prefs"
update
check "without ShadowOS's settings, LibreWolf's configuration is LibreWolf's" "$(has "$cfg")" "(nothing)"

# ── The list of fonts ────────────────────────────────────────────────────────
# As the image had it: made when one package of fonts was there, and with the
# same date on every directory ever since.
echo "The list of fonts"
fonts=$root/usr/share/fonts
mapfile -t font < <(fc-list --format "%{file}\n" | grep -E "[.](ttf|otf)$" | head -n 2)
mkdir -p "$fonts"/{first,second} "$root/etc/fonts" "$root/var/cache/fontconfig"
echo "<fontconfig><dir>/usr/share/fonts</dir><cachedir>/var/cache/fontconfig</cachedir></fontconfig>" > "$root/etc/fonts/fonts.conf"
list() { FONTCONFIG_SYSROOT=$root fc-list --format "%{file}\n" | grep -oE "/(first|second)/" | sort | paste -sd" "; }
cp "${font[0]}" "$fonts/first/"
touch -d 2026-12-31 "$fonts" "$fonts"/*
FONTCONFIG_SYSROOT=$root fc-cache -s
cp "${font[1]}" "$fonts/second/"
touch -d 2026-12-31 "$fonts" "$fonts"/*
check "the machine does not know all its fonts"         "$(list)" "/first/"
update
check "after the update it does"                        "$(list)" "/first/ /second/"
says  "and it says so"                                   "/var/cache/fontconfig"
made=$(stat -c "%n %y" "$root"/var/cache/fontconfig/*)
sleep 0.1
update
check "a list that is right is left alone"              "$(stat -c "%n %y" "$root"/var/cache/fontconfig/*)" "$made"

# ── A machine that was not installed from the image ──────────────────────────
echo "A machine that was not installed from the image"
root=$work/other
mkdir -p "$root/usr/share" "$root/etc/conf.d"
cp -a "$work/machine/usr/share/shadowos" "$root/usr/share/"
echo 'one, first version' > "$root/etc/conf.d/untouched.conf"
before=$(state)
update
check "ends well" "$status" 0
check "nothing is said" "$said" ""
check "nothing on it is changed" "$(state)" "$before"
check "and nothing is recorded" "$([[ -e $root/var ]] && echo there)" ""

echo
if (( failed )); then
    echo "$failed of $total checks failed."
    exit 1
fi
echo "All $total checks passed."
