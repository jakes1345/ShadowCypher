#!/usr/bin/env bash
# fetch-tor-browser.sh <directory>: downloads the current Tor Browser for the
# image, with its signature.
#
# Only downloads. Whether it is the Tor Project's is checked where it is
# installed: customize_airootfs.sh has the image's own shadow-torbrowser do that,
# with the key the image ships, and an image whose Tor Browser does not check out
# is not built.
#
# Leaves tor-browser.tar.xz and tor-browser.tar.xz.asc in <directory>, and
# carries on with a download that was cut off.
set -euo pipefail

[[ $# -eq 1 ]] || { echo "usage: ${0##*/} <directory>" >&2; exit 2; }
to=$1
mkdir -p "$to"

get() { # <url> <file>
    local try
    for try in 1 2 3 4 5; do
        curl --fail --location --proto '=https' --proto-redir '=https' --tlsv1.2 --silent --show-error \
            --connect-timeout 60 --speed-limit 1000 --speed-time 60 --continue-at - -o "$2" "$1" && return 0
        echo "   try $try failed: $1" >&2
        sleep $(( try * 5 ))
    done
    return 1
}

rm -f "$to/release.json"
get https://aus1.torproject.org/torbrowser/update_3/release/download-linux-x86_64.json "$to/release.json"
read -r version url sig < <(jq -er '
    select((.version | test("^[0-9]+(\\.[0-9a-z]+)+$"))
       and (.binary  | test("^https://[a-z0-9.-]+\\.torproject\\.org/[A-Za-z0-9._/-]+\\.tar\\.xz$"))
       and (.sig     | test("^https://[a-z0-9.-]+\\.torproject\\.org/[A-Za-z0-9._/-]+\\.tar\\.xz\\.asc$")))
    | "\(.version) \(.binary) \(.sig)"' "$to/release.json") \
    || { echo "the Tor Project did not say which release is current" >&2; exit 1; }

# What is there from before is another release's unless it says otherwise.
if [[ $(cat "$to/version" 2> /dev/null) != "$version" ]]; then
    rm -f "$to/tor-browser.tar.xz" "$to/tor-browser.tar.xz.asc"
    echo "$version" > "$to/version"
fi
[[ -s $to/complete ]] && [[ $(cat "$to/complete") == "$version" && -s $to/tor-browser.tar.xz ]] || {
    rm -f "$to/tor-browser.tar.xz.asc"
    get "$sig" "$to/tor-browser.tar.xz.asc"
    get "$url" "$to/tor-browser.tar.xz"
    echo "$version" > "$to/complete"
}
echo "   Tor Browser $version ($(( $(stat -c %s "$to/tor-browser.tar.xz") / 1000000 )) MB)"
