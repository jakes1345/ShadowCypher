#!/usr/bin/env bash
# Put a release of ShadowOS together: every package a ShadowOS system is made of,
# at one version each, and the list pacman reads them from.
#
#   sudo packaging/release/assemble.sh <own packages> <release> <output directory>
#   sudo packaging/release/assemble.sh --list <own packages>
#
#   <own packages>  the [shadowos] repository: a directory build-repo.sh wrote, or
#                   the address it is published at
#   <release>       its name, the day it was made: 2026.12.30, and 2026.12.30.2 for
#                   a second one that day
#   --list          only work out what the release would hold, and print it: where
#                   from, name and version, with tabs between. Downloads no package.
#
# ShadowOS is a small number of packages of its own on top of some 740 of Arch's.
# Arch replaces its packages all day long, so a system that updates from Arch gets a
# mixture nobody has run before. A release is a mixture that stays as it is:
#
#   [shadowos-system]   everything the image installs, and all of ShadowOS's own
#                       packages. A package of our own comes before Arch's of the same
#                       name, unless Arch has had a newer version for half a day and
#                       ours has not followed (behind.sh). The kernel is one of those.
#   [core] [extra] [multilib]
#                       Arch's lists as they were at that moment, for the programs
#                       people add themselves. Those are fetched from Arch (it keeps
#                       every version), at the version that goes with this system's
#                       libraries.
#
# Arch's packages are taken as they are, with the signature of the packager who made
# them: pacman checks it here and again on every machine. Nothing is signed here.
# publish.sh does that, once the release has been tested.
#
# Written to the output directory, which has to be empty or new:
#   the packages and their signatures; shadowos-system, core, extra and multilib, each
#   as .db and .files; and contents.tsv, one line a package: shadowos, core or extra,
#   its name, its version, and its file.
#
#   SHADOWOS_BUILD_USER=<user>  who runs makepkg, which refuses to run as root; the
#                               default is whoever ran sudo
#   ARCH_SERVER=<url>           take Arch's packages from here, as in a mirrorlist. The
#                               default is this machine's mirrors
#
# Runs on Arch, as root, with base-devel. Needs some 4 GB. Nothing on the machine is
# changed but pacman's package cache, which gets Arch's packages.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
profile=${SHADOWOS_PROFILE:-$root/shadowos/profile}
SYSTEM=shadowos-system
# Every package file there ever was, for the moments in which a mirror no longer has
# one its list names.
ARCHIVE=https://archive.archlinux.org/packages/.all

# shellcheck source=packaging/release/place.sh
. "$here/place.sh"
# shellcheck source=packaging/release/keyring.sh
. "$here/keyring.sh"
# shellcheck source=packaging/release/behind.sh
. "$here/behind.sh"

usage() { echo "usage: ${0##*/} <own packages> <release> <output directory> | --list <own packages>" >&2; exit 2; }
die()   { echo "assemble: $*" >&2; exit 1; }
say()   { echo ">> $*" >&2; }

list_only=0
if [[ ${1:-} == --list ]]; then
    list_only=1
    [[ $# -eq 2 ]] || usage
    own=$2
else
    [[ $# -eq 3 ]] || usage
    own=$1 release=$2 out=$3
    [[ $release =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]{2}(\.[0-9]+)?$ ]] ||
        die "a release is named after its day, as in 2026.12.30, and not $release"
    [[ ! -e $out || ( -d $out && -z $(ls -A "$out") ) ]] || die "$out is there already and is not empty"
    builder=${SHADOWOS_BUILD_USER:-${SUDO_USER:-}}
    [[ -n $builder && $(id -u "$builder" 2> /dev/null || echo 0) -ne 0 ]] ||
        die "makepkg does not run as root: name an account, SHADOWOS_BUILD_USER=<user>"
fi
[[ $EUID -eq 0 ]] || die "run as root"
if [[ $own != *://* ]]; then
    [[ -r $own/shadowos.db ]] || die "$own holds no [shadowos] repository"
    own=$(cd "$own" && pwd)
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/shadowos-release.XXXXXX")"
chmod 755 "$work"
finish() {
    gpgconf --homedir "$work/gnupg" --kill all 2> /dev/null || true
    rm -rf -- "${work:?}"
}
trap finish EXIT
mkdir -p "$work"/{db,root,arch,fetch,own,made,alone}

# ── Arch, as it is now ───────────────────────────────────────────────────────
# Its lists are read once. All that follows goes by that copy, so that a mirror which
# updates in the meantime changes nothing. The settings are the ones the image is
# built with (profile/pacman.conf): every package signed.
say "Reading Arch's lists"
make_keyring "$work/gnupg" || die "no keyring could be made to check the packages with"
settings() {
    awk '/^\[/ && $0 != "[options]" { exit } { print }' "$profile/pacman.conf"
    printf 'GPGDir = %s\n' "$work/gnupg"
}
{
    settings
    for repo in core extra multilib; do
        printf '\n[%s]\n' "$repo"
        if [[ -n ${ARCH_SERVER:-} ]]; then
            printf 'Server = %s\n' "$ARCH_SERVER"
        else
            printf 'Include = /etc/pacman.d/mirrorlist\n'
        fi
    done
} > "$work/live.conf"

# with <config> <arguments>: pacman in an empty system of its own, which is what the
# image is made from, so it works out the same packages.
with() {
    local conf=$1
    shift
    LC_ALL=C pacman --config "$conf" --root "$work/root" --dbpath "$work/db" \
        --logfile /dev/null --noconfirm "$@"
}
# often <command>: again when it fails, for what a mirror may drop.
often() {
    local n
    for n in 1 2 3 4 5; do
        "$@" && return 0
        (( n < 5 )) || return 1
        say "That failed; once more in $(( 15 * n )) s"
        sleep $(( 15 * n ))
    done
}
often with "$work/live.conf" -Syy >&2 || die "Arch's lists could not be fetched"
(( list_only )) || often with "$work/live.conf" -Fyy >&2 || die "Arch's lists of files could not be fetched"
as_of=$(date -u +%Y-%m-%dT%H:%M:%SZ)
cp "$work"/db/sync/{core,extra,multilib}.db "$work/arch/"
(( list_only )) || cp "$work"/db/sync/{core,extra,multilib}.files "$work/arch/"

arch_repositories() {
    local repo
    for repo in core extra; do
        printf '\n[%s]\n' "$repo"
        pacman-conf --config "$work/live.conf" --repo "$repo" Server | sed 's/^/CacheServer = /'
        printf 'CacheServer = %s\nServer = file://%s\n' "$ARCHIVE" "$work/arch"
    done
}
{ settings; arch_repositories; } > "$work/fetch/pacman.conf"
{
    settings
    # Ours first: on equal names the first repository wins. From a directory they may
    # be unsigned, because they were built a moment ago. Published ones never are.
    printf '\n[shadowos]\n'
    if [[ $own == *://* ]]; then
        printf 'SigLevel = Required DatabaseOptional\nServer = %s\n' "$own"
    else
        printf 'SigLevel = PackageOptional DatabaseOptional\nServer = file://%s\n' "$own"
    fi
    arch_repositories
} > "$work/all.conf"

# ── What it is made of ───────────────────────────────────────────────────────
# What the image names, and all they need, down to the last library. shadowos-release
# is made below.
mapfile -t named < <(sed 's/#.*//;s/^[[:blank:]]*//;s/[[:blank:]]*$//;/^$/d' "$profile/packages.x86_64" |
    grep -vx shadowos-release)
(( ${#named[@]} )) || die "$profile/packages.x86_64 names no packages"
often with "$work/all.conf" -Syy >&2 || die "our own packages could not be listed"
mapfile -t late < <(behind "$work/db/sync/shadowos.db" "$work/arch/core.db" "$work/arch/extra.db")
if (( ${#late[@]} )); then
    say "Ours did not follow Arch's newer version, so the release has Arch's: ${late[*]}"
    [[ -z ${GITHUB_ACTIONS:-} ]] || echo "::warning title=Our own package is behind Arch's::${late[*]}" >&2
    without "$work/db/sync/shadowos.db" "${late[@]}" || die "they could not be left out"
    rm -f "$work/db/sync/shadowos.db.sig"
fi
# pacman's answer comes with lines about the lists, so only rows are taken.
rows() { grep -P '^(shadowos|core|extra)\t[^\t]+\t[^\t]+\t[^\t]+$'; }
format=$'%r\t%n\t%v\t%f'
with "$work/all.conf" -S --print --print-format "$format" "${named[@]}" > "$work/said" ||
    die "the image's packages do not fit together: $(tail -n 5 "$work/said")"
rows < "$work/said" > "$work/system.tsv" || die "pacman named no packages"
# Our own that the image does not have. They are for Arch systems, but one that is on
# a ShadowOS system has to get its updates too.
mapfile -t others < <(with "$work/all.conf" -Sl shadowos | cut -d' ' -f2 | grep -vxFf <(cut -f2 "$work/system.tsv"))
if (( ${#others[@]} )); then
    with "$work/all.conf" -Sdd --print --print-format "$format" "${others[@]/#/shadowos/}" | rows >> "$work/system.tsv"
fi
LC_ALL=C sort -t$'\t' -k2,2 -o "$work/system.tsv" "$work/system.tsv"
if (( list_only )); then
    cut -f1-3 "$work/system.tsv"
    exit 0
fi
say "$(wc -l < "$work/system.tsv") packages, $(grep -c '^shadowos' "$work/system.tsv") of them ShadowOS's own"

# ── The packages ─────────────────────────────────────────────────────────────
# Arch's go into pacman's cache, by the script that tries again when a mirror drops a
# connection. pacman checks every signature. Ours stay out of that cache: one built
# from another checkout can be in it, under the same name.
grep -v '^shadowos' "$work/system.tsv" | cut -f1,2 | tr '\t' / > "$work/fetch/packages.x86_64"
FETCH_NODEPS=1 bash "$root/shadowos/fetch-packages.sh" "$work/fetch" >&2
if [[ $own == *://* ]]; then
    mapfile -t mine < <(grep '^shadowos' "$work/system.tsv" | cut -f1,2 | tr '\t' /)
    often with "$work/all.conf" --cachedir "$work/own" -Swdd "${mine[@]}" >&2 || die "our own packages could not be fetched"
    own=$work/own
fi

cache=$(pacman-conf --config "$work/fetch/pacman.conf" CacheDir | head -n 1)
mkdir -p "$out"
out=$(cd "$out" && pwd)
while IFS=$'\t' read -r repo name version file; do
    asset=$(asset_name "$file")
    [[ ! -e $out/$asset ]] || die "two packages would both be $asset on the server"
    from=${cache%/}
    [[ $repo != shadowos ]] || from=$own
    cp --reflink=auto "$from/$file" "$out/$asset"
    if [[ -e $from/$file.sig ]]; then
        cp "$from/$file.sig" "$out/$asset.sig"
    elif [[ $repo != shadowos ]]; then
        die "$file has no signature"
    fi
    printf '%s\t%s\t%s\t%s\n' "$repo" "$name" "$version" "$asset" >> "$out/contents.tsv"
done < "$work/system.tsv"

say "Making shadowos-release $release"
cp "$here/shadowos-release/PKGBUILD" "$work/made/"
chown -R "$builder" "$work/made"
commit=${SHADOWOS_COMMIT:-${GITHUB_SHA:-$(git -c safe.directory='*' -C "$root" rev-parse HEAD 2> /dev/null || echo unknown)}}
runuser -u "$builder" -- env HOME="$(getent passwd "$builder" | cut -d: -f6)" \
    PACKAGER="ShadowCypher <admin@shadowcypher.site>" BUILDDIR="$work/made" PKGDEST="$work/made" \
    SHADOWOS_RELEASE="$release" SHADOWOS_ARCH_AS_OF="$as_of" SHADOWOS_COMMIT="$commit" \
    bash -c 'cd "$1" && makepkg --force --nodeps --noconfirm --nosign' _ "$work/made" >&2
made=shadowos-release-$release-1-any.pkg.tar.zst
cp "$work/made/$made" "$out/"
printf 'shadowos\tshadowos-release\t%s\t%s\n' "$release-1" "$made" >> "$out/contents.tsv"

# ── The lists ────────────────────────────────────────────────────────────────
say "Writing the list of $(wc -l < "$out/contents.tsv") packages"
# repo-add writes archives and leaves links to them, with the names pacman asks for.
# Nothing a release goes through keeps a link, so the archives take those names.
mkdir "$work/list"
(cd "$out" && cut -f4 contents.tsv | xargs repo-add --quiet "$work/list/$SYSTEM.db.tar.gz" >&2)
for kind in db files; do
    cp "$work/list/$SYSTEM.$kind.tar.gz" "$out/$SYSTEM.$kind"
    cp "$work/arch"/{core,extra,multilib}."$kind" "$out/"
done
cut -f4 "$out/contents.tsv" | placed "$release" > /dev/null

# ── Is it all there? ─────────────────────────────────────────────────────────
# From this release alone, with nothing of Arch's beside it, pacman has to come to the
# same packages. Then no machine needs another server for its system.
{ settings; printf '\n[%s]\nSigLevel = Optional\nServer = file://%s\n' "$SYSTEM" "$out"; } > "$work/alone.conf"
alone() {
    LC_ALL=C pacman --config "$work/alone.conf" --root "$work/root" --dbpath "$work/alone" --logfile /dev/null --noconfirm "$@"
}
alone -Syy >&2
alone -S --print --print-format $'%r\t%n\t%v' "${named[@]}" shadowos-release > "$work/said" ||
    die "the release does not stand on its own: $(tail -n 5 "$work/said")"
if ! diff <(cut -f2,3 "$out/contents.tsv" | grep -vP "^($(IFS='|'; echo "${others[*]:-/}"))\t" | LC_ALL=C sort) \
          <(grep -P "^$SYSTEM\t" "$work/said" | cut -f2,3 | LC_ALL=C sort) >&2; then
    die "by itself the release would install other packages than it holds (above)"
fi
say "Release $release is in $out: $(wc -l < "$out/contents.tsv") packages, $(du -sh "$out" | cut -f1)"
