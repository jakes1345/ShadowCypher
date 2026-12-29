#!/usr/bin/env bash
# The part of install-test.sh that updates the installed system: as root, on a
# disk that an older ISO was installed to, started on its own. What it prints
# goes to the second serial port, where install-test.sh reads it. When it is
# done it switches the machine off, and what comes up next has to pass
# everything a fresh installation does.
#
# The update is the one a person makes: shadow-update, in a terminal of the
# account chosen at installation, with its password for sudo and Enter at each
# of pacman's questions. Arch's packages are the ones its mirrors have today.
# ShadowOS's are the ones built from this checkout, on a disk of their own:
#
#   - the repository in /etc/pacman.conf gets that disk as its first server;
#   - they are signed with a key made for this one run, which pacman is told to
#     trust, so that it goes on refusing a package without a signature.
#
# Both are taken back afterwards. Then it holds the updated system to this:
#
#   - pacman finished, and has nothing left to do;
#   - ShadowOS's packages are the ones built from this checkout;
#   - the browser the account had been using has ShadowOS's settings;
#   - both kernels have a boot image to start with.
set -uo pipefail
# Nothing here may wait for a key: no pagers, and no colours for a log.
export PAGER=cat SYSTEMD_PAGER=cat SYSTEMD_COLORS=0 NO_COLOR=1 TERM=dumb LC_ALL=C

echo "ShadowOS install test, updating"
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

settings="${CREDENTIALS_DIRECTORY:-/nonexistent}/shadowos.install-test.settings"
if [[ ! -r $settings ]]; then
    bad "the test's settings reached this machine" "$settings is not there"
    finish
fi
# shellcheck disable=SC1090
. "$settings"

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

# ── Where ShadowOS's packages come from ──────────────────────────────────────
here=/run/shadowos-install-test
repo=$here/repo
mkdir -p "$repo"
mount -o ro /dev/disk/by-id/virtio-shadowos-repo "$repo"
if [[ ! -r $repo/shadowos.db ]]; then
    bad "the disk with ShadowOS's packages is there" "no shadowos.db on it"
    finish
fi
cp -p /etc/pacman.conf "$here/pacman.conf"
sed -i "/^\[shadowos\]/a Server = file://$repo" /etc/pacman.conf
# gpg does not make the directory it is given, and reads no key without one.
mkdir -m 700 "$here/key"
signer=$(gpg --homedir "$here/key" --batch --show-keys --with-colons "$repo/test-key.asc" 2> "$here/key.log" | awk -F: '$1 == "fpr" { print $10; exit }')
if [[ -z $signer ]] || ! pacman-key --add "$repo/test-key.asc" >> "$here/key.log" 2>&1 ||
   ! pacman-key --lsign-key "$signer" >> "$here/key.log" 2>&1; then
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

# ── The update ───────────────────────────────────────────────────────────────
# script gives shadow-update the terminal that sudo and pacman ask on, and
# writes down what is on it. The answers go in at the other end.
echo
echo "The update:"
screen=$here/screen
: > "$screen"
mkfifo "$here/keys"
exec 7<> "$here/keys"
home=$(getent passwd "$username" | cut -d: -f6)
(
    cd "$home" || exit 1
    setpriv --reuid="$username" --regid="$username" --init-groups env -i HOME="$home" USER="$username" LOGNAME="$username" \
        PATH=/usr/local/sbin:/usr/local/bin:/usr/bin LANG="$locale" TERM=xterm \
        script -qefc shadow-update /dev/null < "$here/keys" > "$screen" 2>&1
) &
updating=$!
# asks: a question stands at the end of the screen, with nothing after it. It
# is in the language chosen at installation. sudo names the account, and pacman
# shows the answers it takes: [J/n], or a number as in (Standard=1):
answered=0 start=$SECONDS log=/var/log/pacman.log
logged=$(cat "$log" 2> /dev/null | wc -l)     # there is no log before the first update
since() { tail -n "+$((logged + 1))" "$log"; }
last_line() { tail -c 300 "$screen" | sed -e 's/\x1b\[[0-9;?]*[A-Za-z]//g' | tr '\r' '\n' | tail -n 1; }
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
    ok "shadow-update goes through ($(( (SECONDS - start) / 60 )) min, $(since | grep -c ' upgraded ') packages upgraded, $(pacman -Qq | wc -l) installed)"
else
    bad "shadow-update goes through" "it ended with $rc:" "$(tail -n 40 <<< "$said")"
fi

cp -p "$here/pacman.conf" /etc/pacman.conf
pacman-key --delete "$signer" > /dev/null 2>&1

# ── What came of it ──────────────────────────────────────────────────────────
echo
echo "The updated system:"
expect "pacman has nothing left to update"                 "$(pacman -Qu 2> /dev/null | wc -l)" 0
older=""
while read -r name version; do
    has=$(pacman -Q "$name" 2> /dev/null | cut -d' ' -f2)
    [[ -z $has || $has == "$version" ]] || older+=" $name ($has, not $version)"
done < <(bsdtar -xOf "$repo/shadowos.db" '*/desc' | awk '/^%NAME%$/ { getline n } /^%VERSION%$/ { getline v; print n, v }')
expect "ShadowOS's own packages are the ones built here"   "${older# }" ""
expect "no script of a package failed"                     "$(since | grep -iE 'command failed to execute|error: ' | cut -c1-200)" ""
# Where a file is not as its package had it, pacman puts the package's new version
# beside it, for somebody to merge. In a file that ShadowOS has its own of, that
# would undo ShadowOS's settings. Others are for whoever looks after the machine:
# they depend on what Arch has changed by the day this runs, so they are only named.
ours="" others=""
while IFS= read -r file; do
    path=${file%.pac*}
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

for kernel in linux-hardened linux; do
    release=$(pacman -Qlq "$kernel" 2> /dev/null | sed -n "s|^/usr/lib/modules/\([^/]*\)/vmlinuz\$|\1|p")
    expect "$kernel ${release:-(not installed)} has a boot image made for it" \
        "$(lsinitcpio "/boot/initramfs-$kernel.img" 2> /dev/null | sed -n "s|^usr/lib/modules/\([^/]*\)/.*|\1|p" | sort -u | paste -sd" ")" "${release:-one}"
done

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

# What the update had to say, for whoever reads this log.
echo
echo "What was on the screen, the end of it:"
tail -n 60 <<< "$said" | cut -c1-200 | sed 's/^/    /'
umount "$repo"
finish
