--nosign "${only[@]}"#!/usr/bin/env bash
# ShadowOS's kernel (linux-hardened/), when a new one is due.
#
#   packaging/arch/build-kernel.sh --look
#   packaging/arch/build-kernel.sh --source <output directory>
#   packaging/arch/build-kernel.sh [--published] <output directory>
#
# Building it takes an hour or two, so it is not one of build-repo.sh's packages, which
# are all built every time. It is built when Arch has a new version of its hardened
# kernel, or when linux-hardened/ has changed; otherwise the published packages are
# fetched. What a kernel was made from is written in the package, and so in the list
# pacman reads. build-repo.sh takes the result in with PREBUILT=<output directory>.
#
# The version is always the one Arch has now. Its people decide when a Linux is fit for
# use, and their configuration, from the package they signed, is what ours starts from.
#
#   --look   only say what is due, as name=value lines: version, inputs, and due=1 when
#            it has to be built or 0 when it is published
#   --source  do not build it: put its source there, with the patches and the configuration
#            it is built with (kernel-fuzz/ makes another build of it)
#   --published  take the published one, whether a new one is due or not
#
#   PUBLISHED_URL=<url>  where the [shadowos] repository is now. Unset: build it.
#   UNPUBLISHED=1        this one will not be published. It gets a release number below
#                        the one it would be published with, as in build-repo.sh.
#
# Runs on Arch, as a user who can `sudo pacman`, with base-devel. Building needs some
# 25 GB.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
recipe=$here/linux-hardened
die() { echo "build-kernel: $*" >&2; exit 1; }
keep=0 source=0
if [[ ${1:-} == --published ]]; then keep=1; shift; fi
if [[ ${1:-} == --source ]]; then source=1 PUBLISHED_URL=""; shift; fi
[[ $# -eq 1 ]] || { echo "usage: ${0##*/} --look | [--published | --source] <output directory>" >&2; exit 2; }
[[ $EUID -ne 0 ]] || die "run as a normal user: makepkg refuses to run as root"

work="$(mktemp -d "${TMPDIR:-/tmp}/shadowos-kernel.XXXXXX")"
# pacman downloads as a user of its own, who has to get in.
chmod 755 "$work"
trap 'rm -rf -- "${work:?}"' EXIT

sudo pacman -Sy --noconfirm > /dev/null || die "Arch's lists could not be fetched"
version=$(LC_ALL=C pacman -Si extra/linux-hardened | sed -n 's/^Version *: \(.*\)-[^-]*$/\1/p')
[[ $version =~ ^[0-9]+\.[0-9.]+\.hardened[0-9]+$ ]] || die "Arch's linux-hardened has the version '$version', which is none this knows"

# Everything it is made from: what is in the directory, and the version.
inputs=$({ echo "$version"; cd "$recipe" && find . -type f | LC_ALL=C sort | xargs sha256sum; } | sha256sum | cut -c1-32)
revision=$(sed -n 's/^_revision=//p' "$recipe/PKGBUILD")
due=1 published=""
if [[ -n ${PUBLISHED_URL:-} ]]; then
    curl -fsSL --retry 5 --retry-delay 5 -o "$work/db" "$PUBLISHED_URL/shadowos.db" || die "could not read $PUBLISHED_URL/shadowos.db"
    # field <package> <field>: its values, one a line
    field() { bsdtar -xOf "$work/db" "$1-[0-9]*/desc" 2> /dev/null | awk -v f="%$2%" '$0 == f { on = 1; next } /^$/ { on = 0 } on'; }
    published=$(field linux-hardened VERSION || true)
    was=$(field linux-hardened PROVIDES | sed -n 's/^shadowos-kernel=//p' || true)
    if [[ -n $published ]]; then
        if (( keep )) || [[ $was == "$inputs" ]]; then
            due=0
        elif (( $(vercmp "$version.$revision-1" "$published") <= 0 )); then
            # A mirror that is behind offers an older version than ours is of already.
            if (( $(vercmp "$version" "${published%.*}") < 0 )); then
                version=${published%.*} due=0
            else
                die "linux-hardened/ is not what $published was made from. Raise _revision in its PKGBUILD"
            fi
        fi
    fi
fi
(( ! keep || ! due )) || die "none is published"
if [[ $1 == --look ]]; then
    printf 'version=%s\ninputs=%s\ndue=%s\n' "$version.$revision" "$inputs" "$due"
    exit 0
fi

mkdir -p "$1"
out="$(cd "$1" && pwd)"
[[ -z $(ls -A "$out") ]] || die "$out is not empty"

if (( ! due )); then
    echo "$published is published."
    for name in linux-hardened linux-hardened-headers; do
        file=$(field "$name" FILENAME)
        curl -fsSL --retry 5 --retry-delay 5 -o "$out/$file" "$PUBLISHED_URL/$file"
        curl -fsSL --retry 5 --retry-delay 5 -o "$out/$file.sig" "$PUBLISHED_URL/$file.sig"
        echo "$(field "$name" SHA256SUM)  $out/$file" | sha256sum --check --quiet || die "$file is not the file the list names"
    done
    exit 0
fi

(( source )) || echo "Building $version.$revision"
cp -R "$recipe" "$work/recipe"
sudo pacman -Swdd --noconfirm --cachedir "$work" extra/linux-hardened-headers > /dev/null
bsdtar -xOf "$work"/linux-hardened-headers-"$version"-*.pkg.tar.zst 'usr/lib/modules/*/build/.config' > "$work/recipe/config.arch"
[[ -s $work/recipe/config.arch ]] || die "Arch's headers hold no configuration"
mkdir -m 700 "$work/keys"
gpg --homedir "$work/keys" --batch --quiet --import "$recipe"/keys/pgp/*.asc
cd "$work/recipe"
only=()
(( ! source )) || only=(--nobuild)
GNUPGHOME="$work/keys" BUILDDIR="$work/build" PKGDEST="$out" SRCDEST="${SRCDEST:-$work}" \
    MAKEFLAGS="-j$(nproc)" SHADOWOS_KERNEL=$version SHADOWOS_KERNEL_INPUTS=$inputs \
    SHADOWOS_PKGREL=${UNPUBLISHED:+0.1} \
    makepkg --syncdeps --force --noconfirm --nosign $( (( ! source )) || echo --nobuild )
if (( source )); then
    rmdir "$out"
    mv "$work/build/linux-hardened/src/linux-${version%.hardened*}" "$out"
    echo "The source of $version.$revision is in $out"
    exit 0
fi
ls -l "$out"
