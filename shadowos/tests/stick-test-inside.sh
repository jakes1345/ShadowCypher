#!/usr/bin/env bash
# The part of stick-test.sh that runs in the live session, as root: it leaves something to
# find in every place where a session keeps things, says so, and waits for the end.
#
# What it leaves is never written out, here or on the serial port: a copy in the text of
# this script would stay in the memory of the first program, which has read it. Each mark
# is the SHA-256 of a word, which stick-test.sh works out again for itself.
set -uo pipefail
export PAGER=cat SYSTEMD_PAGER=cat LC_ALL=C
# The firmware may have left the line unfinished.
echo; echo "ShadowOS stick test, inside the machine"
patience=$(cat "${CREDENTIALS_DIRECTORY:-/nonexistent}/shadowos.stick-test.patience" 2> /dev/null || echo 1)
user=shadow id=$(id -u shadow) here=/run/stick-test
mkdir -p "$here"; chmod 755 "$here"
mkfifo -m 666 "$here/never"
gunzip < "${CREDENTIALS_DIRECTORY:-/nonexistent}/shadowos.stick-test.holds" > "$here/holds" && chmod 755 "$here/holds"

within() {
    local limit=$(( $1 * patience )) start=$SECONDS
    shift
    until "$@" > /dev/null 2>&1; do
        (( SECONDS - start < limit )) || return 1
        sleep 1
    done
}
mark='mark() { printf "%s" "stick-test $1" | sha256sum | cut -c1-64; }; many() { awk -v m="$(mark "$1")" "BEGIN { for (i = 0; i < 20000; i++) print m }"; }'
# as <account> <what to run>: with mark and many, and never in this shell itself.
as() { runuser -u "$1" -- env HOME="$(getent passwd "$1" | cut -d: -f6)" XDG_RUNTIME_DIR="/run/user/$id" WAYLAND_DISPLAY="$(cd "/run/user/$id" 2> /dev/null && ls -d wayland-? 2> /dev/null | head -n 1)" bash -c "$mark; $2"; }

within 180 pgrep -xu "$user" waybar && sleep $(( 3 * patience )) || echo "note: the desktop did not come up"

# As after an update in the session: from here on the program is one of the session's own files,
# which are emptied at the end, while it runs.
if [[ $(cat "${CREDENTIALS_DIRECTORY:-/nonexistent}/shadowos.stick-test.way" 2> /dev/null) == button ]]; then
    cp -p /usr/lib/shadowos/shadowos-wipe /usr/lib/shadowos/newer
    mv /usr/lib/shadowos/newer /usr/lib/shadowos/shadowos-wipe
    systemctl restart shadowos-wipe.service || echo "note: shadowos-wipe did not start again"
fi
echo "watcher: $(systemctl show shadowos-wipe.service -p ActiveState --value) $(systemctl show shadowos-wipe.service -p StatusText --value)"

# Somebody's own drives: one as it is, and an encrypted one, whose key is in memory now.
mkdir -p /run/media/own /run/media/secret
mount /dev/disk/by-id/virtio-own /run/media/own
as root 'many drive > /run/media/own/new'
as root 'printf "%b" "$(printf "%s%s" "$(mark key1)" "$(mark key2)" | sed "s/../\\\\x&/g")" > /dev/shm/key'
cryptsetup open --type plain --cipher aes-xts-plain64 --key-size 512 --key-file /dev/shm/key /dev/disk/by-id/virtio-secret secret
: > /dev/shm/key
mkfs.ext4 -q /dev/mapper/secret && mount /dev/mapper/secret /run/media/secret && as root 'many secret > /run/media/secret/letter'

as "$user" 'many home > "$HOME/a letter.txt"; chmod 400 "$HOME/a letter.txt"'
as "$user" 'many temporary > /tmp/letter'
as "$user" 'many shared > /dev/shm/letter'
as "$user" 'm=$(mark program); for i in {1..12}; do m=$m$m; done; exec 3<> /run/stick-test/never; read -r -u 3 x; echo ${#m}' &
as "$user" 'mark registers | /run/stick-test/holds' &
as "$user" 'many clipboard | wl-copy' || echo "note: nothing could be copied to the clipboard"
# A program that has been swapped out, to the swap that is itself in memory. Each piece of
# it is different, so that there is nothing to gain from compressing it.
systemd-run --quiet --unit=stick-test-swap bash -c "$mark"'; m=$(mark swap); f=$(head -c 9000000 /dev/urandom | od -An -tx1 -v | sed "s/^/$m/"); : > /run/stick-test/asleep; exec 3<> /run/stick-test/never; read -r -u 3 x; echo ${#f}'
within 60 test -e "$here/asleep"
sleep 2
echo 60M > "/sys/fs/cgroup$(systemctl show stick-test-swap.service -p ControlGroup --value)/memory.reclaim" 2> /dev/null
echo "swapped: $(awk 'NR > 1 { used += $4 } END { print used + 0 }' /proc/swaps) KB"
sync
echo "everything is in place"
while :; do sleep 60; done
