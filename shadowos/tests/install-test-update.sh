#!/usr/bin/env bash
# The part of install-test.sh that updates the installed system: as root, on a
# disk that an older ISO was installed to, started on its own. What it prints
# goes to the second serial port, where install-test.sh reads it. When it is
# done it switches the machine off, and what comes up last has to pass
# everything a fresh installation does.
#
# Each update is the one a person makes: shadow-update, in a terminal of the
# account chosen at installation, with its password for sudo and Enter at each
# of pacman's questions. There are two releases of ShadowOS on a disk of their own, an
# older one and the one to be tested (packaging/release), and it goes through all that
# can happen to an installation from before there were releases:
#
#   1. the shadow-update it was installed with updates it from Arch, as Arch is today,
#      and from the [shadowos] repository;
#   2. the shadow-update that came with that moves it to ShadowOS's releases, and
#      installs the older one, which goes back a little from what Arch had;
#   3. it updates to the newer release;
#   4. shadow-update --undo goes back;
#
# and, when the machine has been started again:
#
#   5. it runs the older release, and shadow-update --redo takes the newer one after all.
#
# The releases and the repository are signed with a key made for this one run, which
# pacman is told to trust, so that it goes on refusing what has no signature. That and
# where the releases are read from is taken back at the end.
#
# After every step the system has to be exactly the release it is on, with nothing
# left to do and a boot image for both kernels, and after the third the browser the
# account had been using has ShadowOS's settings.
set -uo pipefail
# Nothing here may wait for a key: no pagers, and no colours for a log.
export PAGER=cat SYSTEMD_PAGER=cat SYSTEMD_COLORS=0 NO_COLOR=1 TERM=dumb LC_ALL=C

settings="${CREDENTIALS_DIRECTORY:-/nonexistent}/shadowos.install-test.settings"
# shellcheck disable=SC1090
[[ ! -r $settings ]] || . "$settings"
if [[ ${turn:-} == back ]]; then echo "ShadowOS install test, updating again"; else echo "ShadowOS install test, updating"; fi
echo "$(. /etc/os-release && echo "$PRETTY_NAME"), kernel $(uname -r), $(pacman -Qq | wc -l) packages"

failed=0 total=0
ok()   { total=$((total + 1)); printf '  ok    %s\n' "$1"; }
bad()  { total=$((total + 1)); failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"; shift; (( $# )) && printf '          %s\n' "$@"; }
# expect <what> <got> <want>
expect() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "got [$2], and should have got [$3]"; fi; }
finish() {
    echo
    if (( failed )); then
        echo "$failed of $total checks failed."
    else
        echo "All $total checks passed."
    fi
    systemctl poweroff
    exit 0
}

if [[ ! -r $settings ]]; then
    bad "the test's settings reached this machine" "$settings is not there"
    finish
fi

within() {
    local limit=$(( $1 * patience )) start=$SECONDS
    shift
    until "$@" > /dev/null 2>&1; do
        (( SECONDS - start >= limit )) && return 1
        sleep 1
    done
}

settled() { [[ $(systemctl is-system-running 2> /dev/null) != initializing && -z $(systemctl list-jobs --no-legend --no-pager 2> /dev/null) ]]; }
within 300 settled || bad "it finishes starting" "still starting after $(cut -d. -f1 /proc/uptime) seconds"

# ── Where the packages come from ─────────────────────────────────────────────
here=/run/shadowos-install-test
disk=$here/disk
mkdir -p "$disk" "$here/os"
mount -o ro /dev/disk/by-id/virtio-shadowos-repo "$disk"
if [[ ! -r $disk/shadowos/shadowos.db || ! -r $disk/os/$older/x86_64/shadowos-system.db || ! -r $disk/os/$newer/x86_64/shadowos-system.db ]]; then
    bad "the disk with the two releases is there" "it holds $(find "$disk" -maxdepth 2 2> /dev/null | paste -sd' ')"
    finish
fi
# gpg does not make the directory it is given, and reads no key without one.
mkdir -m 700 "$here/key"
signer=$(gpg --homedir "$here/key" --batch --show-keys --with-colons "$disk/test-key.asc" 2> "$here/key.log" | awk -F: '$1 == "fpr" { print $10; exit }')
if [[ -z $signer ]]; then
    bad "the test's key is on the disk" "$(tail -n 6 "$here/key.log")"
    finish
fi
# What stands for the server: the releases, and stable, which is one of them.
ln -s "$disk/os/$older" "$disk/os/$newer" "$here/os/"
stable_is() { ln -sfn "$disk/os/$1" "$here/os/stable"; }
SOURCE=/etc/pacman.d/shadowos-system KEPT=/var/lib/shadowos-install-test.source

# ── A person at the keyboard ─────────────────────────────────────────────────
# script gives shadow-update the terminal that sudo and pacman ask on, and writes down
# what is on it. The answers go in at the other end.
home=$(getent passwd "$username" | cut -d: -f6)
screen=$here/screen
log=/var/log/pacman.log
since() { tail -n "+$((logged + 1))" "$log"; }
last_line() { tail -c 300 "$screen" | sed -e 's/\x1b\[[0-9;?]*[A-Za-z]//g' | tr '\r' '\n' | tail -n 1; }
# person <what> <command>: runs it, and says how it went.
person() {
    local what=$1 command=$2 updating answered=0 start=$SECONDS size line rc
    : > "$screen"
    [[ -p $here/keys ]] || mkfifo "$here/keys"
    exec 7<> "$here/keys"
    logged=$(cat "$log" 2> /dev/null | wc -l)     # there is no log before the first update
    (
        cd "$home" || exit 1
        setpriv --reuid="$username" --regid="$username" --init-groups env -i HOME="$home" USER="$username" LOGNAME="$username" \
            PATH=/usr/local/sbin:/usr/local/bin:/usr/bin LANG="$locale" TERM=xterm \
            script -qefc "$command" /dev/null < "$here/keys" > "$screen" 2>&1
    ) &
    updating=$!
    # A question stands at the end of the screen, with nothing after it. It is in the
    # language chosen at installation. sudo names the account, and pacman shows the
    # answers it takes: [J/n], or a number as in (Standard=1):
    while kill -0 "$updating" 2> /dev/null; do
        sleep 1
        size=$(stat -c %s "$screen")
        if (( size > answered )); then
            line=$(last_line)
            if [[ $line == *"$username"*:* && $line != *[[:alnum:]] ]]; then
                printf '%s\n' "$password" >&7
                answered=$size
            elif [[ $line =~ \[[[:alpha:]]/[[:alpha:]]\]\ *$ || $line =~ =[0-9]+\):\ *$ ]]; then
                echo "        answered with Enter: $line"
                printf '\n' >&7
                answered=$size
            fi
        fi
        if (( SECONDS - start > 1800 * patience )); then
            kill "$updating"
            bad "it comes to an end" "still at it after $(( (SECONDS - start) / 60 )) minutes"
        fi
    done
    wait "$updating"
    rc=$?
    exec 7>&-
    # What it said, without the progress bars, which draw themselves over and over.
    said=$(sed -e 's/\x1b\[[0-9;?]*[A-Za-z]//g' "$screen" | tr '\r' '\n' | grep -vE '^[[:space:]]*$|[0-9]+%[[:space:]]*$')
    if (( rc == 0 )); then
        ok "$what goes through ($(( SECONDS - start )) s, $(since | grep -c ' upgraded ') packages upgraded, $(since | grep -c ' downgraded ') downgraded, $(pacman -Qq | wc -l) installed)"
    else
        bad "$what goes through" "it ended with $rc:" "$(tail -n 40 <<< "$said")"
    fi
}
screenful() { echo "        the end of what was on the screen:"; tail -n "${1:-25}" <<< "$said" | cut -c1-200 | sed 's/^/          /'; }

# ── What a system has to be after each step ──────────────────────────────────
# is_release <name>: every installed package that the release has is the release's.
is_release() {
    expect "it says that it has $1" "$(sed -n 's/^RELEASE=//p' /usr/share/shadowos/release 2> /dev/null)" "$1"
    expect "and every package is that release's" \
        "$(join -j 1 <(pacman -Q | sort -k 1,1) <(bsdtar -xOf "$disk/os/$1/x86_64/shadowos-system.db" '*/desc' |
            awk '/^%NAME%$/ { getline n } /^%VERSION%$/ { getline v; print n, v }' | sort -k 1,1) | awk '$2 != $3 { print $1, "is", $2, "and not", $3 }' | paste -sd,)" ""
}
in_order() {
    expect "pacman has nothing left to update"             "$(pacman -Qu 2> /dev/null | wc -l)" 0
    expect "every package has what it needs"               "$(pacman -Dk 2>&1 | grep -vE '^(Keine|No) ' | head -n 5)" ""
    expect "no script of a package failed"                 "$(since | grep -iE 'command failed to execute|error: ' | cut -c1-200)" ""
    local kernel release
    for kernel in linux-hardened linux; do
        release=$(pacman -Qlq "$kernel" 2> /dev/null | sed -n "s|^/usr/lib/modules/\([^/]*\)/vmlinuz\$|\1|p")
        expect "$kernel ${release:-(not installed)} has a boot image made for it" \
            "$(lsinitcpio "/boot/initramfs-$kernel.img" 2> /dev/null | sed -n "s|^usr/lib/modules/\([^/]*\)/.*|\1|p" | sort -u | paste -sd" ")" "${release:-one}"
    done
}
# What is installed, and why.
installed() { LC_ALL=C pacman -Qe | sed 's/^/explicit /'; LC_ALL=C pacman -Qd | sed 's/^/dependency /'; }

# ── 5. After undo, and a restart ─────────────────────────────────────────────
if [[ ${turn:-} == back ]]; then
    echo
    echo "Started again after undo:"
    is_release "$older"
    expect "the kernel that runs is that release's" "$(uname -r)" \
        "$(bsdtar -tf "$disk/os/$older/x86_64/$(awk -F'\t' '$2 == "linux-hardened" { print $4 }' "$disk/os/$older/x86_64/contents.tsv")" | sed -n 's|^usr/lib/modules/\([^/]*\)/vmlinuz$|\1|p')"
    expect "and nothing that it started has failed" "$(systemctl --failed --plain --no-legend --no-pager | awk '{ print $1 }' | paste -sd' ')" ""
    stable_is "$newer"
    person "shadow-update, with only the release that was left to be had," shadow-update
    is_release "$older"
    echo
    echo "Redo:"
    person "shadow-update --redo" "shadow-update --redo"
    is_release "$newer"
    in_order
    cp "$KEPT" "$SOURCE"
    rm -f "$KEPT"
    pacman-key --delete "$signer" > /dev/null 2>&1
    screenful
    umount "$disk"
    finish
fi

if ! pacman-key --add "$disk/test-key.asc" >> "$here/key.log" 2>&1 || ! pacman-key --lsign-key "$signer" >> "$here/key.log" 2>&1; then
    bad "pacman can be told to trust the test's key" "$(tail -n 6 "$here/key.log")"
    finish
fi

# ── The account's browser, before the update ─────────────────────────────────
# It has been used, with a page visited and a setting changed. It is started as the
# launcher does it, here and after the update: the older image has an AppArmor
# profile that does not let it start by its name. An update removes that file, and
# the kernel forgets the profile at the next start. install-test-installed.sh,
# which runs then, starts it by its name.
# shellcheck source=shadowos/tests/ask-browser.sh
. "${CREDENTIALS_DIRECTORY:-/nonexistent}/shadowos.install-test.browser"
browser_program=/usr/lib/librewolf/librewolf
its_profile="return Services.dirsvc.get('ProfD', Ci.nsIFile).path"
browser_visits "$username" visited > /dev/null
profile=$(ask_browser "$username" "Services.prefs.setIntPref('network.http.referer.XOriginPolicy', 1); $its_profile")
echo "        the account's browser keeps its things in $profile"

# ── 1. The way it was installed to update ────────────────────────────────────
echo
echo "The update it was installed with:"
cp -p /etc/pacman.conf "$here/pacman.conf"
sed -i "/^\[shadowos\]/a Server = file://$disk/shadowos" /etc/pacman.conf
person "shadow-update" shadow-update
cp -p "$here/pacman.conf" /etc/pacman.conf
# This installation has Arch's repositories before ShadowOS's, so of what both have under
# one name, which is the kernel, it takes Arch's. The next step brings ShadowOS's.
theirs=$(pacman -Sl core 2> /dev/null; pacman -Sl extra 2> /dev/null)
older_ones=""
while read -r name version; do
    has=$(pacman -Q "$name" 2> /dev/null | cut -d' ' -f2)
    arch=$(awk -v n="$name" '$2 == n { print $3; exit }' <<< "$theirs")
    [[ -z $has || $has == "${arch:-$version}" ]] || older_ones+=" $name ($has, not ${arch:-$version})"
done < <(bsdtar -xOf "$disk/shadowos/shadowos.db" '*/desc' | awk '/^%NAME%$/ { getline n } /^%VERSION%$/ { getline v; print n, v }')
expect "ShadowOS's own packages are the ones built here"   "${older_ones# }" ""
in_order

# ── 2. To ShadowOS's releases ────────────────────────────────────────────────
echo
echo "The next one, to ShadowOS's own releases:"
if [[ ! -r $SOURCE ]]; then
    bad "it brought the address of the releases" "$SOURCE is not there"
    finish
fi
cp -p "$SOURCE" "$KEPT"
sed -i "s|^Server = https://shadowcypher.site/os/|Server = file://$here/os/|" "$SOURCE"
stable_is "$older"
person "shadow-update" shadow-update
is_release "$older"
in_order
expect "from now on packages come from there first, and nowhere else but Arch" \
    "$(pacman-conf --repo-list 2> /dev/null | paste -sd' ')" "shadowos-system core extra"
screenful 12
had=$(installed)

# ── 3. On to the newer release ───────────────────────────────────────────────
echo
echo "The update from release to release:"
stable_is "$newer"
person "shadow-update" shadow-update
is_release "$newer"
in_order
# Where a file is not as its package had it, pacman puts the package's new version
# beside it, for somebody to merge. In a file that ShadowOS has its own of, that
# would undo ShadowOS's settings. Others are for whoever looks after the machine:
# they depend on what Arch has changed by the day this runs, so they are only named.
ours="" others=""
while IFS= read -r file; do
    path=${file%.pac*}
    # The address was changed above, by this test.
    [[ $path != "$SOURCE" ]] || continue
    if [[ -e /usr/share/shadowos/image$path || -L /usr/share/shadowos/image$path || $(pacman -Qqo "$path" 2> /dev/null) == shadow* ]]; then
        ours+=" $file"
    else
        others+=" $file"
    fi
done < <(find /etc -xdev \( -name '*.pacnew' -o -name '*.pacsave' \) 2> /dev/null | sort)
expect "none of ShadowOS's settings is left for somebody to merge" "${ours# }" ""
[[ -z $others ]] || echo "        left by other packages:$others"

# The browser of an account that was there before: what ShadowOS sets reaches it,
# in the profile it has, and what was set in it by hand stays.
expect "the update has taken nothing out of the account's browser" "$(browser_remembers "$username" visited)" "there there"
expect "which forgets the history from now on, and keeps the bookmark" "$(browser_remembers "$username" visited)" "gone there"
# shellcheck disable=SC2086
expect "ShadowOS's settings are in force in the account's browser, but for the one changed in it" \
    "$(browser_settings "$username" $browser_ours)" "$(sed 's/ 2 5 / 1 5 /' <<< "$browser_ours_are")"
expect "which still has the profile it had"                "$(ask_browser "$username" "$its_profile")" "$profile"
ask_browser "$username" "Services.prefs.clearUserPref('network.http.referer.XOriginPolicy'); return 'done'" > /dev/null

# The installer gave the boot partition a wrong type until the end of 2026, and
# an update does not write to the disk's partition table by itself. Setting up
# Secure Boot says so, and with which command to put it right. That command is
# run here, as somebody reading it would, for the starts with Secure Boot later.
if [[ $firmware == uefi && $(lsblk -dno PARTTYPENAME "$(findmnt -no SOURCE /boot | tail -n 1)") != "EFI System" ]]; then
    advice=$(shadowos-secureboot enable 2>&1 | sed 's/\x1b\[[0-9;]*m//g')
    command=$(grep -oE 'sfdisk --no-reread --part-type /dev/[a-z0-9]+ [0-9]+ uefi' <<< "$advice")
    if [[ -n $command ]] && $command > "$here/sfdisk.log" 2>&1; then
        ok "Secure Boot's setup says how to mark the boot partition, and that works"
    else
        bad "Secure Boot's setup says how to mark the boot partition, and that works" "$(tail -n 5 <<< "$advice")" "$(cat "$here/sfdisk.log" 2> /dev/null)"
    fi
fi
screenful 40

# ── 4. And back ──────────────────────────────────────────────────────────────
echo
echo "Undo:"
person "shadow-update --undo" "shadow-update --undo"
is_release "$older"
in_order
difference=$(diff <(echo "$had") <(installed) | grep '^[<>]' | head -n 12)
expect "every package is there again, for the reason it was" "$difference" ""
screenful
umount "$disk"
finish
