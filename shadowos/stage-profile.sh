#!/usr/bin/env bash
# Make the profile mkarchiso is given: a copy of profile/ in which the files
# that the ShadowOS packages install are left to those packages.
#
#   stage-profile.sh <profile> <repository> <staged> [<file>=<path in the image> ...]
#
#   <profile>     shadowos/profile, which is only read
#   <repository>  a release of ShadowOS, as packaging/release/assemble.sh wrote it: Arch's
#                 packages and ShadowOS's own
#   <staged>      where the copy goes; it must not hold anything yet
#   <file>=<path> a program the build compiled, to put into the copy's airootfs
#
# profile/airootfs is where ShadowOS's own files are written and kept, and the
# packages in packaging/arch are made from it. The image installs those
# packages, so pacman knows each of the files, and a system installed from
# the image gets a new version of them with its other updates. Copied into the
# image as well, such a file would be there twice: pacman refuses to install
# over a file it does not know, and a script left in /usr/local/bin is found
# before the packaged one in /usr/bin, for good.
#
# So in the copy:
#   - A file that a package named in packages.x86_64 installs is left out: at
#     the path the package has it, and at the path profile/airootfs has it
#     where the packages move it (/usr/local/bin, /etc/systemd,
#     /etc/polkit-1/rules.d). It has to be the file the package holds. If the
#     two differ, nothing says which one the image should get, and this stops.
#   - What stays names the scripts where the packages put them, and is named in
#     packaging/arch/shadowos-base/image-files, which says how a new version of
#     it reaches machines that are already installed.
#   - profiledef.sh no longer sets the mode of a file a package installs.
#   - pacman.conf has that release for its only repository, and as its cache. Every
#     package of the image comes out of it, and mkarchiso downloads nothing.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
recipes="${SHADOWOS_RECIPES:-$here/../packaging/arch}"

die() { echo "stage-profile: $*" >&2; exit 1; }

[[ $# -ge 3 ]] || {
    echo "usage: ${0##*/} <profile> <repository> <staged> [<file>=<path in the image> ...]" >&2
    exit 2
}
[[ -d $1/airootfs && -r $1/packages.x86_64 && -r $1/pacman.conf && -r $1/profiledef.sh ]] \
    || die "$1 is not an archiso profile"
[[ -d $2 ]] || die "no such directory: $2"
profile="$(cd "$1" && pwd)"
repo="$(cd "$2" && pwd)"
staged=$3
shift 3
# Nothing is ever deleted to make room: whoever calls this knows what is there.
if [[ -e $staged ]] && { [[ ! -d $staged ]] || [[ -n $(ls -A "$staged") ]]; }; then
    die "$staged is there already and is not empty"
fi
[[ -r $recipes/airootfs.sh ]] || die "no airootfs.sh in $recipes"
for tool in bsdtar cmp; do
    command -v "$tool" > /dev/null || die "$tool is not installed (libarchive, diffutils)"
done

work="$(mktemp -d)"
# A copy this run started and could not finish is taken away again, so the
# next run does not find a half-made one in its way.
made=0
finish() {
    local status=$?
    rm -rf -- "$work"
    if (( status != 0 && made )); then rm -rf -- "$staged"; fi
}
trap finish EXIT

# use_packaged_script_paths: the rewrite the packages gave their files. It
# works on $pkgdir. airootfs.sh also finds the profile from a PKGBUILD's
# directory, which nothing here uses.
startdir="$recipes/shadowos-tools"
# shellcheck source=../packaging/arch/airootfs.sh
. "$recipes/airootfs.sh"

# ── The repository, and which of its packages the image installs ─────────────
# A release has Arch's lists beside its own. The image is made from its own, which names
# every package it installs.
repo_name=shadowos-system
[[ -e $repo/$repo_name.db ]] || die "$repo is not a release: it has no $repo_name.db"

# contents.tsv says which packages are ShadowOS's own. Only those are made from the
# profile. A file that one of Arch's installs and the profile has as well is the
# image's own setting, and stays.
[[ -r $repo/contents.tsv ]] || die "$repo is not a release: it has no contents.tsv"
declare -A file_of=()
while IFS=$'\t' read -r from name _ file; do
    [[ $from == shadowos ]] || continue
    [[ $(bsdtar -xOqf "$repo/$file" .PKGINFO | sed -n 's/^pkgname = //p') == "$name" ]] \
        || die "$repo/$file is not the package $name"
    file_of[$name]=$repo/$file
done < "$repo/contents.tsv"
(( ${#file_of[@]} )) || die "$repo holds none of ShadowOS's own packages"

mapfile -t wanted < <(sed 's/#.*//;s/^[[:blank:]]*//;s/[[:blank:]]*$//;/^$/d' "$profile/packages.x86_64")
ours=()
for name in "${wanted[@]}"; do
    if [[ -n ${file_of[$name]:-} ]]; then ours+=("$name"); fi
done
(( ${#ours[@]} )) || die "packages.x86_64 names none of the packages in $repo"

# ── The copy ─────────────────────────────────────────────────────────────────
mkdir -p "$staged"
made=1
cp -a "$profile/." "$staged/"
root=$staged/airootfs

gone="$work/gone"          # paths left out of the copy
moved="$work/moved"        # those the package has elsewhere: <profile path> TAB <packaged path>
packaged="$work/packaged"  # every path a packaged file has, in the package or in a profile
: > "$gone"; : > "$moved"; : > "$packaged"

# same <file in the copy> <file in the package>: the package's file is the
# copy's, as it is or with the script paths the packages rewrite.
same() {
    if [[ -L $1 || -L $2 ]]; then
        [[ -L $1 && -L $2 && $(readlink "$1") == "$(readlink "$2")" ]]
        return
    fi
    cmp -s "$1" "$2" && return 0
    rm -rf -- "$work/cmp"
    mkdir -p "$work/cmp"
    cp "$1" "$work/cmp/file"
    pkgdir="$work/cmp" use_packaged_script_paths || true
    cmp -s "$work/cmp/file" "$2"
}

for name in "${ours[@]}"; do
    pkg="$work/pkg/$name"
    mkdir -p "$pkg"
    bsdtar -xf "${file_of[$name]}" -C "$pkg" \
        --exclude=.PKGINFO --exclude=.BUILDINFO --exclude=.MTREE --exclude=.INSTALL
    while IFS= read -r -d '' path; do
        candidates=("$path")
        case $path in
            usr/bin/*)                    candidates+=("usr/local/bin/${path#usr/bin/}") ;;
            usr/lib/systemd/system/*)     candidates+=("etc/systemd/system/${path#usr/lib/systemd/system/}") ;;
            usr/lib/systemd/user/*)       candidates+=("etc/systemd/user/${path#usr/lib/systemd/user/}") ;;
            usr/share/polkit-1/rules.d/*) candidates+=("etc/polkit-1/rules.d/${path#usr/share/polkit-1/rules.d/}") ;;
        esac
        printf '%s\n' "${candidates[@]}" >> "$packaged"
        for cand in "${candidates[@]}"; do
            [[ -e $root/$cand || -L $root/$cand ]] || continue
            if [[ -d $root/$cand && ! -L $root/$cand ]]; then
                die "/$cand is a directory in the profile and a file in $name"
            fi
            if ! same "$root/$cand" "$pkg/$path"; then
                die "/$cand in the profile is not the /$path that $name installs." \
                    "The package is made from the profile, so the two only differ when" \
                    "something else put that file there, such as an earlier build. Delete" \
                    "$profile/airootfs/$cand if it is not in git."
            fi
            rm -f -- "$root/$cand"
            (cd "$root" && rmdir -p --ignore-fail-on-non-empty "$(dirname "$cand")")
            printf '%s\n' "$cand" >> "$gone"
            if [[ $cand != "$path" ]]; then printf '%s\t%s\n' "$cand" "$path" >> "$moved"; fi
        done
    done < <(cd "$pkg" && find . \( -type f -o -type l \) -printf '%P\0')
done
[[ -s $gone ]] || die "no file of ${ours[*]} is in the profile: is $repo built from this checkout?"

# ── Links to a unit that is now the package's ────────────────────────────────
# etc/systemd/user/graphical-session.target.wants/x.service -> ../x.service
# pointed at the profile's copy of the unit. The package has the unit in
# /usr/lib/systemd, so that is where the link has to lead.
while IFS= read -r -d '' link; do
    target=$(readlink "$link")
    if [[ $target == /* ]]; then
        resolved=${target#/}
    else
        resolved=$(realpath -m -s --relative-to="$root" "$(dirname "$link")/$target")
    fi
    to=$(awk -F'\t' -v from="$resolved" '$1 == from { print $2; exit }' "$moved")
    if [[ -n $to ]]; then ln -sfn "/$to" "$link"; fi
done < <(find "$root" -type l -print0)

# ── The desktop configuration every account is given at login ────────────────
# On a system from the image, shadowos-session-start puts the files in
# /etc/shadowos/desktop over each account's own at every login. The profile
# keeps them as copies of the ones in /etc/skel, and shadowos-hyprland-config
# refuses to build when they differ. In the image they are links to the
# packaged ones in /etc/skel: a frozen copy would undo, at each login, every
# update the package brings.
for pair in hyprland.lua=hypr/hyprland.lua waybar/config.jsonc=waybar/config.jsonc waybar/style.css=waybar/style.css; do
    canon=etc/shadowos/desktop/${pair%%=*}
    skel=etc/skel/.config/${pair#*=}
    [[ -f $root/$canon && ! -L $root/$canon ]] || continue
    grep -qxF "$skel" "$gone" || continue
    cmp -s "$profile/airootfs/$canon" "$profile/airootfs/$skel" \
        || die "/$canon and /$skel differ in the profile; the first is a copy of the second"
    ln -sfn "/$skel" "$root/$canon"
done

# ── Programs the build compiled ──────────────────────────────────────────────
for extra in "$@"; do
    [[ $extra == ?*=/?* ]] || die "expected <file>=<path in the image>, got: $extra"
    [[ -f ${extra%%=*} ]] || die "no such file: ${extra%%=*}"
    install -D -m 0755 "${extra%%=*}" "$root${extra#*=}"
done

# ── What stays names the scripts where the packages put them ─────────────────
mapfile -t scripts < <(awk -F'\t' '$1 ~ /^usr\/local\/bin\// && $2 ~ /^usr\/bin\// { sub(/^usr\/local\/bin\//, "", $1); print $1 }' "$moved")
if (( ${#scripts[@]} )); then
    names=$(printf '%s\n' "${scripts[@]}" | sed 's/[][\.*^$()+?{}|]/\\&/g' | paste -sd'|')
    { grep -rlIZ '/usr/local/bin/' "$staged" || true; } |
        xargs -0r sed -i -E "s#/usr/local/bin/($names)([^a-z0-9-]|\$)#/usr/bin/\\1\\2#g"
fi
# Whatever still names a ShadowOS script in /usr/local/bin has to find it there.
dangling=$(
    { grep -rhoIE '/usr/local/bin/shadow[a-z0-9-]+(\.sh)?' "$root" || true; } | sort -u |
        while IFS= read -r ref; do
            [[ -e $root$ref ]] || echo "$ref"
        done
)
[[ -z $dangling ]] || die "the image would refer to scripts it does not have:" $dangling

# ── What stays has to reach machines that are already installed as well ──────
# No package owns these files, so an update would never bring a new version of
# one, nor a new one. shadowos-base carries them for that. A file that nobody
# decided about stops the build here: it would change the image, and leave
# every machine installed from an earlier one as it was.
decided="$recipes/shadowos-base/image-files"
[[ -r $decided ]] || die "no shadowos-base/image-files in $recipes"
undecided=$(
    find "$root" \( -type f -o -type l \) -printf '%P\n' | sort |
        comm -23 - <(sed -nE 's/^(carry|image)[[:blank:]]+//p' "$decided" | sort)
)
[[ -z $undecided ]] || die "an update would not bring these to installed machines:" $undecided \
    "Name them in packaging/arch/shadowos-base/image-files, which says how."
while read -r verdict path; do
    [[ $verdict == carry ]] || continue
    [[ -e $root/$path || -L $root/$path ]] \
        || die "image-files has shadowos-base carry /$path, which the image does not have"
    same "$root/$path" "$work/pkg/shadowos-base/usr/share/shadowos/image/$path" \
        || die "/$path in the image is not the one shadowos-base carries for installed machines"
done < "$decided"

# ── profiledef.sh: modes of files that are no longer copied ──────────────────
# mkarchiso sets them right after copying airootfs, before any package is
# installed. A packaged file is not there yet, and gets its mode from the
# package.
sort -u "$gone" "$packaged" | sed 's|.*|["/&"]=|' > "$work/entries"
grep -vFf "$work/entries" "$profile/profiledef.sh" > "$staged/profiledef.sh" \
    || die "nothing is left of profiledef.sh"

# ── pacman.conf: the release, and nothing else ───────────────────────────────
# Every package of Arch's in it has its packager's signature, and pacman checks it.
# ShadowOS's own may have been built a moment ago, from this checkout: a signature
# would be this build vouching for itself. So a package without one is let in here,
# and the boot test holds the finished image to it that only ShadowOS's own are.
{
    awk '/^\[/ && $0 != "[options]" { exit } /^SigLevel/ { next } { print }' "$profile/pacman.conf"
    printf '# The release this image is made of. Added by stage-profile.sh.\n'
    printf 'SigLevel = PackageOptional DatabaseOptional\nCacheDir = %s\n\n' "$repo"
    printf '[%s]\nServer = file://%s\n' "$repo_name" "$repo"
} > "$staged/pacman.conf"

printf '>> Profile staged in %s\n' "$staged"
printf '   %d packages of [%s] go into the image: %s\n' "${#ours[@]}" "$repo_name" "${ours[*]}"
printf '   %d files of the profile are theirs and were left out, %d of them at another path in the package\n' \
    "$(wc -l < "$gone")" "$(wc -l < "$moved")"
printf '   %d files are still copied into the image as they are\n' \
    "$(find "$root" \( -type f -o -type l \) | wc -l)"
