#!/usr/bin/env bash
# Get a published release of ShadowOS, all of it, as assemble.sh had written it.
#
#   packaging/release/fetch.sh <release> <output directory>
#
# <release> is its name, such as 2026.12.30, or stable for the newest. It comes from the
# GitHub releases publish.sh puts it on; GH_REPO names the repository. The tests update a
# machine from the release people have to the one that is to follow it.
#
# Nothing is checked here but that it is all there: pacman checks the signatures, on the
# machine that installs from it.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=packaging/release/place.sh
. "$here/place.sh"
[[ $# -eq 2 ]] || { echo "usage: ${0##*/} <release> <output directory>" >&2; exit 2; }
release=$1 out=$2
from=https://github.com/${GH_REPO:-jakes1345/ShadowCypher}/releases/download
[[ ! -e $out || ( -d $out && -z $(ls -A "$out") ) ]] || { echo "$out is there already and is not empty" >&2; exit 1; }
mkdir -p "$out"
cd "$out"

# bring: reads file names, one a line, and downloads them, eight at a time.
bring() {
    placed "$release" | while IFS=$'\t' read -r file tag asset; do
        printf 'url = "%s/%s/%s"\noutput = "%s"\n' "$from" "$tag" "$asset" "$file"
    done | curl --fail --silent --show-error --location --parallel --parallel-max 8 \
        --retry 8 --retry-delay 10 --retry-all-errors --config -
}
printf '%s\n' {shadowos-system,core,extra,multilib}.{db,files} | bring
# ShadowOS's kernel has the name of Arch's, and one number more in its version.
tar -xOf shadowos-system.db --wildcards '*/desc' | awk -v OFS='\t' '
    function ours() {
        return name ~ /^(shadowos-.*|shadowcypher|rnp)$/ ||
            (name ~ /^linux-hardened(-headers)?$/ && version ~ /hardened[0-9]+\.[0-9]+-/)
    }
    /^%FILENAME%$/ { getline file } /^%NAME%$/ { getline name }
    /^%VERSION%$/ { getline version; print ours() ? "shadowos" : "arch", name, version, file }
' | LC_ALL=C sort -t$'\t' -k2,2 > contents.tsv
cut -f4 contents.tsv | sed 'p;s/$/.sig/' | bring
echo ">> $(awk -F'\t' '$2 == "shadowos-release" { print $3 }' contents.tsv): $(wc -l < contents.tsv) packages, $(du -sh . | cut -f1)" >&2
