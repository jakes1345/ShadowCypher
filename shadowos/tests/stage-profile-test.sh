#!/usr/bin/env bash
# Does the image get each of ShadowOS's own files once, from the package?
#
#   shadowos/tests/stage-profile-test.sh
#
# ShadowOS's files are kept in profile/airootfs, the packages in
# packaging/arch are made from them, and the image installs those packages so
# that an installed system gets their updates. build.sh therefore does not hand
# mkarchiso the profile itself but a copy stage-profile.sh makes of it, without
# the files a package installs.
#
# This makes a small profile and a release with four packages built from it
# the way the real ones are (scripts moved to /usr/bin, units to
# /usr/lib/systemd, polkit rules to /usr/share), and runs stage-profile.sh on
# them:
#
#   - a file a package in packages.x86_64 installs is not in the copy, whether
#     the package has it at the same path or at the one it was moved to, and a
#     directory that held nothing else goes with it;
#   - a file no package installs stays, and so does one that only a package
#     the image does not install would bring;
#   - what stays names a packaged script in /usr/bin, and a script that is not
#     packaged where it still is, also when its name begins like a packaged
#     one's;
#   - a link to a unit that moved leads to where the package has it;
#   - the desktop configuration given to every account at login is a link to
#     the packaged file;
#   - a file that a package of Arch's installs as well stays: it is the image's
#     own setting;
#   - profiledef.sh sets no mode for a packaged file, pacman.conf has the release
#     for its only repository and its cache, a compiled program is put in, and
#     the profile itself is not changed;
#   - every file that stays is one that image-files (shadowos-base) says how a
#     new version of reaches installed machines;
#   - it stops, names the file, and leaves no half-made copy when the profile
#     and a package disagree about a file, when something would refer to a
#     script the image does not have, or when the two desktop copies differ;
#     and it never writes into a directory that already holds something.
#
# Nothing outside a temporary directory is touched.
#
# Needs: bsdtar, zstd, repo-add (pacman) and cmp (diffutils).
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STAGE=$here/../stage-profile.sh

for tool in bsdtar zstd repo-add cmp; do
    command -v "$tool" > /dev/null || { echo "Missing: $tool" >&2; exit 2; }
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failed=0 total=0
ok()    { total=$((total + 1)); printf '  ok    %s\n' "$1"; }
bad()   { total=$((total + 1)); failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"; shift; (( $# )) && printf '          %s\n' "$@"; }
check() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "got [$2], and should have got [$3]"; fi; }
# there <what> <path>, not_there <what> <path>: a file or a link, in the copy.
there()     { if [[ -e $2 || -L $2 ]]; then ok "$1"; else bad "$1" "${2#"$work"/} is not there"; fi; }
not_there() { if [[ -e $2 || -L $2 ]]; then bad "$1" "${2#"$work"/} is there"; else ok "$1"; fi; }
last()      { tail -n 6 "$1" | cut -c1-220; }

# ── A profile ────────────────────────────────────────────────────────────────
make_profile() {
    local p=$1 a=$1/airootfs
    mkdir -p "$a"/usr/local/bin "$a"/etc/systemd/system/multi-user.target.wants \
        "$a"/etc/systemd/user/default.target.wants "$a"/etc/polkit-1/rules.d \
        "$a"/etc/skel/.config/hypr "$a"/etc/shadowos/desktop "$a"/usr/share/pics "$a"/usr/share/keep
    # Two scripts the package takes, and three that stay on the medium. One of
    # those has a name that begins like a packaged script's.
    printf '#!/bin/sh\nexec /usr/local/bin/shadow-two "$@"\n' > "$a/usr/local/bin/shadow-one"
    printf '#!/bin/sh\necho two\n' > "$a/usr/local/bin/shadow-two"
    printf '#!/bin/sh\n/usr/local/bin/shadow-one\nexec /usr/local/bin/shadowos-installer /usr/local/bin/shadow-one-live\n' \
        > "$a/usr/local/bin/shadowos-install"
    printf '#!/bin/sh\necho live\n' > "$a/usr/local/bin/shadow-one-live"
    chmod 755 "$a"/usr/local/bin/*
    printf '[Service]\nExecStart=/usr/local/bin/shadow-one\n' > "$a/etc/systemd/system/shadow-one.service"
    ln -s ../shadow-one.service "$a/etc/systemd/system/multi-user.target.wants/shadow-one.service"
    printf '[Service]\nExecStart=/usr/local/bin/shadow-two\n' > "$a/etc/systemd/user/shadow-two.service"
    ln -s ../shadow-two.service "$a/etc/systemd/user/default.target.wants/shadow-two.service"
    ln -s /usr/lib/systemd/system/other.service "$a/etc/systemd/system/multi-user.target.wants/other.service"
    printf '[Service]\nExecStart=/usr/local/bin/shadowos-install\n' > "$a/etc/systemd/system/live-only.service"
    echo '// packaged rule' > "$a/etc/polkit-1/rules.d/49-mini.rules"
    echo '// live rule' > "$a/etc/polkit-1/rules.d/48-live.rules"
    printf 'bind("SUPER+M", "/usr/local/bin/shadow-one")\n' > "$a/etc/skel/.config/hypr/hyprland.lua"
    cp "$a/etc/skel/.config/hypr/hyprland.lua" "$a/etc/shadowos/desktop/hyprland.lua"
    printf 'start=/usr/local/bin/shadow-two\nalso=/usr/local/bin/shadow-two,/usr/local/bin/shadow-one;\n' > "$a/etc/keep.conf"
    printf '\x89PNG\x00\x01\x02 /usr/local/bin/shadow-one' > "$a/usr/share/pics/a.png"
    echo kept > "$a/usr/share/keep/file"
    echo 'the image keeps its own' > "$a/etc/extra.conf"
    echo 'as Arch has it, for now' > "$a/etc/arch.conf"

    printf '# what the image installs\nbase\nmini-tools   # the scripts\n\nmini-desktop\nshadowos-base\n' > "$p/packages.x86_64"
    cat > "$p/pacman.conf" <<'EOF'
[options]
Architecture = auto
SigLevel = Required DatabaseOptional

[core]
Include = /etc/pacman.d/mirrorlist

[extra]
Include = /etc/pacman.d/mirrorlist
EOF
    cat > "$p/profiledef.sh" <<'EOF'
iso_name="mini"
file_permissions=(
  ["/etc/shadow"]="0:0:0400"
  ["/usr/local/bin/shadow-one"]="0:0:0755"
  ["/usr/local/bin/shadow-two"]="0:0:0755"
  ["/usr/local/bin/shadow-three"]="0:0:0755"
  ["/usr/bin/shadow-three"]="0:0:0755"
  ["/usr/local/bin/shadowos-install"]="0:0:0755"
  ["/usr/local/bin/shadow-one-live"]="0:0:0755"
  ["/usr/local/bin/shadowos-installer"]="0:0:0755"
)
EOF
}

# make_recipes: what stage-profile.sh reads of packaging/arch, for this profile.
make_recipes() {
    mkdir -p "$work/recipes/shadowos-base"
    cp "$here/../../packaging/arch/airootfs.sh" "$work/recipes/"
    cat > "$work/recipes/shadowos-base/image-files" <<'EOF'
# A file that reaches installed machines, a link that does, and what does not.
carry etc/keep.conf
carry etc/extra.conf
carry etc/arch.conf
carry etc/systemd/system/multi-user.target.wants/other.service
image etc/polkit-1/rules.d/48-live.rules
image etc/shadowos/desktop/hyprland.lua
image etc/systemd/system/live-only.service
image etc/systemd/user/default.target.wants/shadow-two.service
image usr/local/bin/shadow-one-live
image usr/local/bin/shadowos-install
image usr/local/bin/shadowos-installer
image usr/share/keep/file
EOF
}
export SHADOWOS_RECIPES=$work/recipes

# pack <name> <directory>: a package of what the directory holds.
pack() {
    printf 'pkgname = %s\npkgbase = %s\npkgver = 1.0-1\npkgdesc = stage test\nurl = https://shadowcypher.site\nbuilddate = 1\npackager = test\nsize = 1\narch = any\n' \
        "$1" "$1" > "$2/.PKGINFO"
    (cd "$2" && bsdtar -cf - .PKGINFO ./*) | zstd -q > "$work/repo/$1-1.0-1-any.pkg.tar.zst"
}

# What packaging/arch/airootfs.sh does to a file a package takes.
packaged_paths() { sed -E 's|/usr/local/bin/(shadow[a-z0-9-]+)|/usr/bin/\1|g' "$1"; }

make_repository() {
    local a=$1/airootfs t=$work/pkg/mini-tools d=$work/pkg/mini-desktop x=$work/pkg/mini-extra
    local b=$work/pkg/shadowos-base/usr/share/shadowos/image/etc
    rm -rf "$work/repo" "$work/pkg"
    mkdir -p "$work/repo" "$t"/usr/bin "$t"/usr/lib/systemd/system/multi-user.target.wants \
        "$t"/usr/lib/systemd/user "$t"/usr/share/polkit-1/rules.d "$t"/usr/share/pics \
        "$d"/etc/skel/.config/hypr "$x"/etc
    packaged_paths "$a/usr/local/bin/shadow-one" > "$t/usr/bin/shadow-one"
    packaged_paths "$a/usr/local/bin/shadow-two" > "$t/usr/bin/shadow-two"
    # Compiled by the package's own build: the profile has no copy of it.
    printf '\x7fELF three' > "$t/usr/bin/shadow-three"
    chmod 755 "$t"/usr/bin/*
    packaged_paths "$a/etc/systemd/system/shadow-one.service" > "$t/usr/lib/systemd/system/shadow-one.service"
    ln -s ../shadow-one.service "$t/usr/lib/systemd/system/multi-user.target.wants/shadow-one.service"
    packaged_paths "$a/etc/systemd/user/shadow-two.service" > "$t/usr/lib/systemd/user/shadow-two.service"
    cp "$a/etc/polkit-1/rules.d/49-mini.rules" "$t/usr/share/polkit-1/rules.d/49-mini.rules"
    cp "$a/usr/share/pics/a.png" "$t/usr/share/pics/a.png"
    packaged_paths "$a/etc/skel/.config/hypr/hyprland.lua" > "$d/etc/skel/.config/hypr/hyprland.lua"
    # In the repository, but not in packages.x86_64.
    echo 'what the package would bring' > "$x/etc/extra.conf"
    # What it carries for machines that are installed already.
    mkdir -p "$b/systemd/system/multi-user.target.wants"
    packaged_paths "$a/etc/keep.conf" > "$b/keep.conf"
    cp "$a/etc/extra.conf" "$b/extra.conf"
    cp "$a/etc/arch.conf" "$b/arch.conf"
    # One of Arch's, with a file the profile has too.
    mkdir -p "$work/pkg/base/etc"
    cp "$a/etc/arch.conf" "$work/pkg/base/etc/arch.conf"
    pack base "$work/pkg/base"
    cp -P "$a/etc/systemd/system/multi-user.target.wants/other.service" "$b/systemd/system/multi-user.target.wants/"
    pack shadowos-base "$work/pkg/shadowos-base"
    pack mini-tools "$t"
    pack mini-desktop "$d"
    pack mini-extra "$x"
    printf '%s\t%s\t1.0-1\t%s-1.0-1-any.pkg.tar.zst\n' core base base shadowos shadowos-base shadowos-base \
        shadowos mini-tools mini-tools shadowos mini-desktop mini-desktop shadowos mini-extra mini-extra > "$work/repo/contents.tsv"
    # Arch's lists are in a release too, and are not what the image is made from.
    local name
    for name in shadowos-system core; do
        (cd "$work/repo" && repo-add -q "$name.db.tar.gz" ./*.pkg.tar.zst > "$work/repo-add.log" 2>&1 &&
            rm -f "$name.db" "$name.files" && mv "$name.db.tar.gz" "$name.db" && mv "$name.files.tar.gz" "$name.files")
    done
}

# What a tree holds: every file and link, with what is in it.
state() {
    (cd "$1" && find . \( -type f -o -type l \) -print0 | sort -z |
        while IFS= read -r -d '' f; do
            if [[ -L $f ]]; then printf '%s -> %s\n' "$f" "$(readlink "$f")"; else printf '%s %s\n' "$f" "$(sha256sum < "$f")"; fi
        done) | sha256sum
}

make_profile "$work/profile"
make_recipes
make_repository "$work/profile"
[[ -e $work/repo/shadowos-system.db && -e $work/repo/core.db ]] || { echo "Could not make the test's repository:" >&2; cat "$work/repo-add.log" >&2; exit 2; }
printf 'built' > "$work/installer-window"
before=$(state "$work/profile")

# ── Staged ───────────────────────────────────────────────────────────────────
echo "A profile whose packages were built from it"
copy=$work/staged
root=$copy/airootfs
bash "$STAGE" "$work/profile" "$work/repo" "$copy" \
    "$work/installer-window=/usr/local/bin/shadowos-installer" > "$work/stage.log" 2>&1
status=$?
if (( status == 0 )); then ok "is staged"; else bad "is staged" "It ended with $status and said:" "$(last "$work/stage.log")"; fi

echo "A file a package installs is left to the package"
not_there "a script the package has in /usr/bin"           "$root/usr/local/bin/shadow-one"
not_there "and the other one"                              "$root/usr/local/bin/shadow-two"
not_there "a unit the package has in /usr/lib/systemd"     "$root/etc/systemd/system/shadow-one.service"
not_there "the link that starts it, which the package has too" "$root/etc/systemd/system/multi-user.target.wants/shadow-one.service"
not_there "a user unit"                                    "$root/etc/systemd/user/shadow-two.service"
not_there "a polkit rule the package has in /usr/share"    "$root/etc/polkit-1/rules.d/49-mini.rules"
not_there "a file at the same path in both"                "$root/etc/skel/.config/hypr/hyprland.lua"
not_there "a file that is not text"                        "$root/usr/share/pics/a.png"
not_there "and the directory that held only that"          "$root/usr/share/pics"

echo "Everything else is still copied in"
there "a script that only the medium has"                  "$root/usr/local/bin/shadowos-install"
there "one whose name begins like a packaged script's"     "$root/usr/local/bin/shadow-one-live"
there "a unit of the medium's"                             "$root/etc/systemd/system/live-only.service"
there "a polkit rule of the medium's"                      "$root/etc/polkit-1/rules.d/48-live.rules"
there "a file in a directory nothing was taken from"       "$root/usr/share/keep/file"
check "a file only a package the image does not install would bring" \
    "$(cat "$root/etc/extra.conf" 2> /dev/null)" "the image keeps its own"
there "a file that a package of Arch's installs too"        "$root/etc/arch.conf"
check "a link to a unit of somebody else's, as it was" \
    "$(readlink "$root/etc/systemd/system/multi-user.target.wants/other.service" 2> /dev/null)" /usr/lib/systemd/system/other.service
if [[ -x $root/usr/local/bin/shadowos-installer && $(cat "$root/usr/local/bin/shadowos-installer") == built ]]; then
    ok "and the program the build compiled is put in"
else
    bad "and the program the build compiled is put in"
fi

echo "What stays finds the scripts where they are now"
check "a packaged script, in /usr/bin" \
    "$(cat "$root/etc/keep.conf" 2> /dev/null)" \
    "$(printf 'start=/usr/bin/shadow-two\nalso=/usr/bin/shadow-two,/usr/bin/shadow-one;')"
check "scripts of the medium's where they still are, next to a packaged one" \
    "$(sed -n '2,3p' "$root/usr/local/bin/shadowos-install" 2> /dev/null)" \
    "$(printf '/usr/bin/shadow-one\nexec /usr/local/bin/shadowos-installer /usr/local/bin/shadow-one-live')"
check "a unit of the medium's still starts the medium's script" \
    "$(grep ExecStart "$root/etc/systemd/system/live-only.service" 2> /dev/null)" "ExecStart=/usr/local/bin/shadowos-install"
check "a link to a unit that moved leads to the package's" \
    "$(readlink "$root/etc/systemd/user/default.target.wants/shadow-two.service" 2> /dev/null)" /usr/lib/systemd/user/shadow-two.service
check "the desktop configuration given at login is the packaged file" \
    "$(readlink "$root/etc/shadowos/desktop/hyprland.lua" 2> /dev/null)" /etc/skel/.config/hypr/hyprland.lua

echo "The rest of the profile"
check "profiledef.sh sets modes only for what is still copied" \
    "$(grep -o '\["[^"]*"\]' "$copy/profiledef.sh" 2> /dev/null | paste -sd' ')" \
    '["/etc/shadow"] ["/usr/local/bin/shadowos-install"] ["/usr/local/bin/shadow-one-live"] ["/usr/local/bin/shadowos-installer"]'
check "and says everything else it said" "$(grep -c 'iso_name="mini"' "$copy/profiledef.sh" 2> /dev/null)" 1
check "pacman.conf has the release, and no other repository" \
    "$(grep '^\[' "$copy/pacman.conf" 2> /dev/null | paste -sd' ')" "[options] [shadowos-system]"
check "read from where it was put together" \
    "$(sed -n '/^\[shadowos-system\]/,$p' "$copy/pacman.conf" 2> /dev/null | paste -sd'|')" "[shadowos-system]|Server = file://$work/repo"
check "which is where its packages are kept already" \
    "$(sed -n 's/^CacheDir = //p' "$copy/pacman.conf" 2> /dev/null)" "$work/repo"
check "a signature is checked where there is one" \
    "$(sed -n 's/^SigLevel = //p' "$copy/pacman.conf" 2> /dev/null)" "PackageOptional DatabaseOptional"
check "and the options the profile set" "$(grep -c '^Architecture = auto$' "$copy/pacman.conf" 2> /dev/null)" 1
check "the list of packages is the profile's" \
    "$(cmp -s "$work/profile/packages.x86_64" "$copy/packages.x86_64" && echo same)" same
check "the profile itself is as it was" "$(state "$work/profile")" "$before"

# ── What it refuses ──────────────────────────────────────────────────────────
# refuses <what> <words it has to say> <profile> <copy> [more arguments]
refuses() {
    local what=$1 words=$2 profile=$3 to=$4 status
    shift 4
    bash "$STAGE" "$profile" "$work/repo" "$to" "$@" > "$work/refuse.log" 2>&1
    status=$?
    if (( status != 0 )) && grep -qF -- "$words" "$work/refuse.log"; then
        ok "$what"
    else
        bad "$what" "It ended with $status and said:" "$(last "$work/refuse.log")"
    fi
}
extra="$work/installer-window=/usr/local/bin/shadowos-installer"

echo "A profile and a package that disagree about a file"
cp -a "$work/profile" "$work/differs"
echo '# changed after the package was built' >> "$work/differs/airootfs/usr/local/bin/shadow-two"
refuses "are not staged, and the file is named" \
    "/usr/local/bin/shadow-two in the profile is not the /usr/bin/shadow-two that mini-tools installs" \
    "$work/differs" "$work/staged-differs" "$extra"
not_there "and no half-made copy is left" "$work/staged-differs"

echo "Something that would start a script the image does not have"
cp -a "$work/profile" "$work/dangling"
echo 'run=/usr/local/bin/shadow-nowhere' >> "$work/dangling/airootfs/etc/keep.conf"
refuses "is not staged, and the script is named" "/usr/local/bin/shadow-nowhere" \
    "$work/dangling" "$work/staged-dangling" "$extra"
not_there "and no half-made copy is left" "$work/staged-dangling"
refuses "the same without the program the build compiles" "/usr/local/bin/shadowos-installer" \
    "$work/profile" "$work/staged-no-window"

echo "A desktop copy that is not the packaged file"
cp -a "$work/profile" "$work/drift"
echo '-- edited here only' >> "$work/drift/airootfs/etc/shadowos/desktop/hyprland.lua"
refuses "is not staged" "/etc/shadowos/desktop/hyprland.lua and /etc/skel/.config/hypr/hyprland.lua differ" \
    "$work/drift" "$work/staged-drift" "$extra"

echo "A file that an update would not bring to installed machines"
cp -a "$work/profile" "$work/forgotten"
echo 'new in this release' > "$work/forgotten/airootfs/etc/new.conf"
refuses "is not staged, and the file is named" "would not bring these to installed machines: etc/new.conf" \
    "$work/forgotten" "$work/staged-forgotten" "$extra"
not_there "and no half-made copy is left" "$work/staged-forgotten"
cp -a "$work/profile" "$work/newer"
echo 'changed after shadowos-base was built' >> "$work/newer/airootfs/etc/extra.conf"
refuses "nor one whose version for installed machines is another" \
    "/etc/extra.conf in the image is not the one shadowos-base carries" "$work/newer" "$work/staged-newer" "$extra"
cp -a "$work/profile" "$work/fewer"
rm "$work/fewer/airootfs/etc/extra.conf"
refuses "nor when they would get a file the image does not have" \
    "shadowos-base carry /etc/extra.conf, which the image does not have" "$work/fewer" "$work/staged-fewer" "$extra"

echo "A place that already holds something"
mkdir -p "$work/taken"
echo "somebody's" > "$work/taken/file"
refuses "is not written into" "is there already and is not empty" "$work/profile" "$work/taken" "$extra"
check "and what it held is still there" "$(cat "$work/taken/file" 2> /dev/null)" "somebody's"

echo "A list of packages with none of the repository's in it"
cp -a "$work/profile" "$work/none"
printf 'base\nlinux\n' > "$work/none/packages.x86_64"
refuses "is not staged" "names none of the packages" "$work/none" "$work/staged-none" "$extra"

echo
if (( failed )); then
    echo "$failed of $total checks failed."
    exit 1
fi
echo "All $total checks passed."
