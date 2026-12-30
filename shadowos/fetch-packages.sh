#!/usr/bin/env bash
# Download the packages the ISO is made of into pacman's cache, before
# mkarchiso installs them.
#
#   sudo shadowos/fetch-packages.sh [<profile>]
#
# mkarchiso installs every package in one pacman transaction, and
# profile/pacman.conf has pacman hand each download to curl. pacman then asks
# for a package's signature once, from the mirror the package came from, and
# gives up the whole transaction when that one request fails. The image is
# some 780 packages, so one connection dropped by a mirror among 1500 ended
# the build, with nothing wrong in the image.
#
# This fetches the same packages with the same settings into the same cache,
# and tries again when a download fails. A new try fetches only what is not in
# the cache yet. mkarchiso then finds every package there and downloads the
# package lists and nothing else.
#
# Only a failed download is tried again. Anything else pacman stops for (a
# package that does not exist, a signature that does not check, a full disk)
# ends this at once, with what pacman said.
#
# Nothing is installed and nothing outside the cache is written: the package
# lists go to a temporary directory. Signatures are checked as they are in the
# build. The repositories in pacman.conf are Arch's own, whose keys are in
# pacman's keyring on any Arch system, and ShadowOS's, which build.sh has just
# built.
#
#   FETCH_TRIES   how many times to try (default 5)
#   FETCH_WAIT    seconds to wait before the second try; the wait before each
#                 later try is that much longer (default 15)
#   FETCH_NODEPS  1: the list names every package already, so none is added for
#                 being needed by another
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
profile="${1:-$here/profile}"
conf=$profile/pacman.conf
list=$profile/packages.x86_64
tries=${FETCH_TRIES:-5}
wait=${FETCH_WAIT:-15}
nodeps=()
[[ ${FETCH_NODEPS:-0} == 1 ]] && nodeps=(--nodeps --nodeps)

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo $0" >&2; exit 2; }
[[ -r $conf && -r $list ]] || { echo "No pacman.conf and packages.x86_64 in $profile" >&2; exit 2; }
[[ $tries =~ ^[1-9][0-9]*$ && $wait =~ ^[0-9]+$ ]] || { echo "FETCH_TRIES and FETCH_WAIT are whole numbers, and FETCH_TRIES is at least 1" >&2; exit 2; }

# The list as mkarchiso reads it: one package a line, comments left out.
mapfile -t packages < <(sed 's/#.*//;s/^[[:blank:]]*//;s/[[:blank:]]*$//;/^$/d' "$list")
(( ${#packages[@]} )) || { echo "$list names no packages" >&2; exit 2; }

# An empty root of its own, as mkarchiso starts from: with nothing installed,
# pacman works out the same packages as it will for the image.
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
mkdir -p "$root/var/lib/pacman" "$root/var/log"
said=$root/pacman.out

for (( try = 1; try <= tries; try++ )); do
    echo ">> Fetching the image's packages (${#packages[@]} named, try $try of $tries)"
    # In English, whatever the machine's language: what pacman says is read below.
    if LC_ALL=C pacman --root "$root" --dbpath "$root/var/lib/pacman" --config "$conf" \
                       --noconfirm --sync --refresh --downloadonly "${nodeps[@]}" "${packages[@]}" 2>&1 | tee "$said"; then
        echo ">> Every package the image needs is in pacman's cache"
        exit 0
    fi
    # These two are what pacman says when a package, or a package list, could
    # not be downloaded from any mirror it has for it.
    if ! grep -qE 'failed to retrieve some files|failed to synchronize all databases' "$said"; then
        echo "pacman did not stop over a download, so this is not tried again." >&2
        exit 1
    fi
    (( try < tries )) || break
    pause=$(( wait * try ))
    echo ">> A download failed. What was fetched is kept; trying again in $pause s." >&2
    sleep "$pause"
done

echo "The image's packages could not be fetched in $tries tries." >&2
exit 1
