#!/usr/bin/env bash
# Is it time for a new release of ShadowOS, and what is it called?
#
#   sudo packaging/release/look.sh <own packages> <lists>
#
#   <own packages>  the published [shadowos] repository, as for assemble.sh
#   <lists>         where publish.sh put the lists of the newest release: the address
#                   of the os-releases GitHub release, or a directory
#
# Prints release=<name>, or release= when there is nothing to do, and previous=<name>,
# the newest there is. Why goes to stderr. A new one is due
#
#   - at once, when a package named in the file urgent has a new version;
#   - a day after the last, when anything on a ShadowOS system has a new version;
#   - three days after the last in any case. Arch's lists for the programs people add
#     themselves are part of a release, and those change without the system.
#
# FORCE=1 makes one due now. Runs on Arch, as root, as assemble.sh does.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ $# -eq 2 ]] || { echo "usage: ${0##*/} <own packages> <lists>" >&2; exit 2; }
own=$1 lists=${2%/}
DAY=$(( 20 * 3600 ))     # a little less, or each day's release would be later than the last

tmp="$(mktemp -d)"
trap 'rm -rf -- "${tmp:?}"' EXIT
newest=""
due() { echo "A new release is due: $1" >&2; echo "release=$2"; echo "previous=$newest"; exit 0; }
today=$(date -u +%Y.%m.%d)

# Nothing there yet is one thing, and a server that cannot be asked is another.
if [[ $lists == *://* ]]; then
    code=$(curl -sSL --max-time 120 --retry 5 --retry-delay 10 -o "$tmp/stable" -w '%{http_code}' "$lists/stable.shadowos-system.db")
    [[ $code == 200 || $code == 404 ]] || { echo "look: $lists answered with $code" >&2; exit 1; }
    [[ $code == 200 ]] || rm -f "$tmp/stable"
elif [[ -e $lists/stable.shadowos-system.db ]]; then
    cp "$lists/stable.shadowos-system.db" "$tmp/stable"
fi
[[ -e $tmp/stable ]] || due "there is none so far" "$today"

bsdtar -xOf "$tmp/stable" '*/desc' | awk -v OFS='\t' '
    /^%NAME%$/ { getline name } /^%VERSION%$/ { getline version; print name, version }' | LC_ALL=C sort > "$tmp/has"
read -r newest made < <(bsdtar -xOf "$tmp/stable" 'shadowos-release-*/desc' | awk '
    /^%VERSION%$/ { getline v; sub(/-[^-]*$/, "", v) } /^%BUILDDATE%$/ { getline d } END { print v, d }')
[[ -n $newest && $made =~ ^[0-9]+$ ]] || { echo "look: the newest release has no name" >&2; exit 1; }
age=$(( $(date +%s) - made ))

# A second release on one day is that day's .2.
name=$today
if [[ $newest == "$today" ]]; then name=$today.2
elif [[ $newest == "$today".* ]]; then name=$today.$(( ${newest##*.} + 1 )); fi

bash "$here/assemble.sh" --list "$own" | cut -f2,3 | LC_ALL=C sort > "$tmp/would"
[[ -s $tmp/would ]] || { echo "look: nothing would be in a release" >&2; exit 1; }
# Name, version now, and the one before: new, changed and gone.
LC_ALL=C join -t $'\t' -a 1 -a 2 -e - -o 0,1.2,2.2 "$tmp/would" "$tmp/has" |
    awk -F'\t' '$2 != $3 && $1 != "shadowos-release"' > "$tmp/changed"
echo "$newest is $(( age / 3600 )) hours old. Changed since: $(wc -l < "$tmp/changed") packages" >&2
awk -F'\t' '{ printf "  %s %s -> %s\n", $1, $3, $2 }' "$tmp/changed" >&2

grep -vE '^[[:space:]]*(#|$)' "$here/urgent" > "$tmp/urgent"
urgent=$(cut -f1 "$tmp/changed" | grep -xFf "$tmp/urgent" | paste -sd' ' || true)
[[ ${FORCE:-0} != 1 ]] || due "it was asked for" "$name"
[[ -z $urgent ]] || due "$urgent" "$name"
if (( age >= DAY )) && [[ -s $tmp/changed ]]; then due "the last one is a day old" "$name"; fi
(( age < 72 * 3600 )) || due "the last one is three days old" "$name"
echo "Nothing is due." >&2
echo "release="
echo "previous=$newest"
