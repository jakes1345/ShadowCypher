#!/usr/bin/env bash
# Put Tor's obfs4 transport into the ISO's file tree: lyrebird, which
# shadow-bridges points Tor at, and the Tor Project's list of built-in bridges.
#
#   shadowos/fetch-tor-transports.sh [<airootfs>]
#
# TRANSPORTS_RECIPE names the directory with that package's PKGBUILD when it is
# not at its place in the repository (build-docker.sh mounts it elsewhere).
#
# Installed systems get these files from the package shadowos-tor-transports.
# The image gets them here, from that package's own PKGBUILD: the same bundle
# from the Tor Project, the same checksum, the same key, and its package()
# puts the files in place. Nothing is copied into the tree unless the checksum
# matches and the signature is by the key the PKGBUILD names.
#
# The files this writes are not in git (see .gitignore).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
recipe="${TRANSPORTS_RECIPE:-$here/../packaging/arch/shadowos-tor-transports}"
[[ -r $recipe/PKGBUILD ]] || { echo "No PKGBUILD in $recipe" >&2; exit 2; }
root="${1:-$here/profile/airootfs}"
[[ -d $root ]] || { echo "No such directory: $root" >&2; exit 2; }
root="$(cd "$root" && pwd)"

# The PKGBUILD is this repository's own file. Sourced in a subshell, so its
# variables stay out of whatever calls this script.
(
    startdir=$recipe
    # shellcheck source=/dev/null
    source "$recipe/PKGBUILD"

    url=${source[0]}
    want=${sha256sums[0]}
    [[ $url == https://*.torproject.org/* && ${source[1]} == "$url.asc" && ${#want} -eq 64 ]] \
        || { echo "$recipe/PKGBUILD does not name a bundle, its signature and a checksum" >&2; exit 1; }

    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    bundle=$work/${url##*/}

    echo ">> Tor transports: the Tor Expert Bundle $pkgver, from ${url%/*}/"
    for file in "$url" "$url.asc"; do
        curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --tlsv1.2 \
            --retry 3 --retry-delay 5 -o "$work/${file##*/}" "$file"
    done

    echo "$want  $bundle" | sha256sum --check --quiet \
        || { echo "   the bundle is not the file the PKGBUILD pins ($want)" >&2; exit 1; }

    # A keyring for this one check, holding only the keys kept beside the
    # PKGBUILD. Good means: a good signature, by a key validpgpkeys names.
    mkdir -m 700 "$work/gnupg"
    gpg --homedir "$work/gnupg" --batch --quiet --no-autostart --import "$recipe"/keys/pgp/*.asc 2> /dev/null || true
    status=$(gpg --homedir "$work/gnupg" --batch --no-autostart --no-auto-key-retrieve \
        --status-fd 1 --verify "$bundle.asc" "$bundle" 2> /dev/null) || true
    signer=$(awk '$2 == "VALIDSIG" { print $NF }' <<< "$status")
    if ! grep -q '^\[GNUPG:\] GOODSIG ' <<< "$status" \
        || [[ -z $signer || " ${validpgpkeys[*]} " != *" $signer "* ]]; then
        echo "   the bundle's signature is not a good one by ${validpgpkeys[*]}" >&2
        exit 1
    fi
    echo "   checksum matches, signed by $signer"

    srcdir=$work/src
    pkgdir=$root
    mkdir "$srcdir"
    tar -xzf "$bundle" -C "$srcdir" --no-same-owner
    package
    echo "   installed: $("$root/usr/lib/shadowos/tor/lyrebird" -version 2> /dev/null || echo lyrebird)," \
        "$(grep -c '"obfs4 [0-9[]' "$root/usr/share/shadowos/tor/pt_config.json" || true) built-in obfs4 bridges"
)
