#!/usr/bin/env bash
# Build the [shadowos] pacman repository: every package in PACKAGES below, then
# the repository database, into <output-dir>.
#
#   packaging/arch/build-repo.sh <output-dir>
#
# Run it on Arch as a normal user who can `sudo pacman` (makepkg refuses to run
# as root). The checkout is only read; all build output goes to a scratch
# directory and, once everything has passed, to <output-dir>.
#
#   PUBLISHED_URL=<url>      where the repository is published now. Each package
#                            is compared with the published one: unchanged
#                            contents keep the published file, changed contents
#                            get the next release number (see "Versions" below).
#                            Unset builds every package at the PKGBUILD's own
#                            version, for a quick local test.
#   UNPUBLISHED=1            say that this build will not be published: the
#                            ISO build does, which installs the packages into
#                            an image. A package that is not the published
#                            one is then numbered below the next release
#                            (see "Versions" below).
#   SIGN_KEY=<fingerprint>   sign the packages and the database with this key.
#                            Unset builds an unsigned repository, which is what
#                            pull-request checks and local test builds want.
#   BUILD_TWICE=1            build what is compiled a second time, and stop if
#                            the contents differ. Pull requests do.
#   PREBUILT=<directory>     packages that are not built here but belong in the
#                            repository: the kernel, from build-kernel.sh.
#   SUMMARY=<file>           also write the version table there, as Markdown.
#
# One broken package does not stop the others, so a single run names every
# package that fails. <output-dir> is only written when all packages built and
# the repository passed the checks at the end of this script. Publishing
# replaces the previous repository, so a partial one must never get that far.
set -euo pipefail

PACKAGES=(
    shadowos-keyring
    shadowos-mirrorlist
    shadowos-base
    shadowos-branding
    shadowos-tor-transports
    shadowos-tools
    shadowos-hyprland-config
    shadowos-firefox-config
    shadowos-fastfetch
    shadowos-meta
    rnp
    shadowcypher
    shadowos-sky
    shadowos-guide
    shadowos-wipe
)
# Packages that a later package in PACKAGES needs to build. pacman cannot
# fetch them from any repository yet (they are not in Arch's, and this run's
# [shadowos] is not written until the end), so each is installed on the build
# machine as soon as it is built. shadowcypher compiles against rnp.
BUILD_DEPENDENCIES=(rnp)
REPO_NAME=shadowos

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ $# -eq 1 ]] || { echo "usage: ${0##*/} <output-dir>" >&2; exit 2; }
[[ $EUID -ne 0 ]] || { echo "Run as a normal user: makepkg refuses to run as root." >&2; exit 2; }
prebuilt=()
if [[ -n ${PREBUILT:-} ]]; then
    prebuilt=("$PREBUILT"/*.pkg.tar.zst)
    [[ -e ${prebuilt[0]} ]] || { echo "$PREBUILT holds no packages" >&2; exit 2; }
elif [[ -n ${SIGN_KEY:-} ]]; then
    # What is published replaces the repository that is there, kernel and all.
    echo "To publish a repository, name the directory with the kernel: PREBUILT=<directory>" >&2
    exit 2
fi

mkdir -p "$1"
out="$(cd "$1" && pwd)"
# The output directory is emptied before the repository is written, so only
# accept an empty one or one that already holds this repository.
if [[ -n $(ls -A "$out") && ! -e $out/$REPO_NAME.db ]]; then
    echo "$out is not empty and is not a $REPO_NAME repository; refusing to overwrite it." >&2
    exit 2
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/shadowos-repo.XXXXXX")"
trap 'rm -rf "$work"' EXIT
repo="$work/repo"
published="$work/published"
mkdir -p "$work"/{build,pkgs,src,logs} "$repo" "$published"

# GitHub Actions folds each step's log and shows failures as annotations;
# anywhere else these print plain headings.
if [[ -n ${GITHUB_ACTIONS:-} ]]; then
    group()    { echo "::group::$*"; }
    endgroup() { echo "::endgroup::"; }
    fail()     { echo "::error title=$1::$2"; }
else
    group()    { printf '\n==> %s\n' "$*"; }
    endgroup() { :; }
    fail()     { printf 'ERROR: %s: %s\n' "$1" "$2" >&2; }
fi

# Run one named step, folded in the log. A step that fails stops the script.
# The step runs in a subshell, so steps hand their results on in files.
check() {
    local title=$1 problem=$2 fn=$3
    group "$title"
    if "$fn" 2>&1 | tee "$work/logs/check.log"; then
        endgroup
    else
        endgroup
        fail "$problem" "$(tail -n 5 "$work/logs/check.log" | paste -sd' ')"
        printf '\n%s. No repository was written.\n' "$problem" >&2
        exit 1
    fi
}

# ── Packages ─────────────────────────────────────────────────────────────────
# makepkg writes into the PKGBUILD's directory unless told otherwise.
export BUILDDIR="$work/build" PKGDEST="$work/pkgs" SRCDEST="$work/src" \
       SRCPKGDEST="$work/src" LOGDEST="$work/logs"

# The file makepkg produces for a package (at release $2, if given), without
# the -debug split.
package_file() {
    (
        [[ -z ${2:-} ]] || export SHADOWOS_PKGREL=$2
        cd "$here/$1" && makepkg --packagelist
    ) | grep -v -- '-debug-' || true
}

build_package() {
    local pkg=$1 args=(--force --noconfirm --nosign) files
    # A package that compiles gets its dependencies installed by makepkg. The
    # others only copy files, and installing hyprland or linux-hardened to
    # package a config file would add gigabytes to every run, so their
    # dependencies are resolved against the real repositories below instead.
    if grep -qE '^(build|check)\(\)' "$here/$pkg/PKGBUILD"; then
        args+=(--syncdeps)
    else
        args+=(--nodeps)
    fi
    # A package that downloads its source names the key that signs it
    # (validpgpkeys) and keeps that key beside its PKGBUILD. makepkg gets a
    # keyring holding those keys and nothing else, so the check does not
    # depend on a key server or on what the builder's own keyring trusts.
    local keys=("$here/$pkg"/keys/pgp/*.asc) keyring="$work/source-keys/$pkg"
    if [[ -e ${keys[0]} ]]; then
        mkdir -p "$keyring" && chmod 700 "$keyring"
        gpg --homedir "$keyring" --batch --quiet --import "${keys[@]}" || return 1
        (cd "$here/$pkg" && GNUPGHOME="$keyring" makepkg "${args[@]}") || return 1
    else
        (cd "$here/$pkg" && makepkg "${args[@]}") || return 1
    fi

    mapfile -t files < <(package_file "$pkg")
    if [[ ${#files[@]} -ne 1 ]]; then
        echo "$pkg: expected one package from this PKGBUILD, makepkg lists ${#files[@]}"
        return 1
    fi
    [[ -f ${files[0]} ]] || { echo "makepkg succeeded but did not produce ${files[0]}"; return 1; }
    if [[ " ${BUILD_DEPENDENCIES[*]} " == *" $pkg "* ]]; then
        sudo pacman -U --noconfirm --needed --asdeps "${files[0]}" || return 1
    fi
}

failed=()
for pkg in "${PACKAGES[@]}"; do
    group "Build $pkg"
    build_package "$pkg" 2>&1 | tee "$work/logs/$pkg.log" || failed+=("$pkg")
    endgroup
done

if (( ${#failed[@]} )); then
    for pkg in "${failed[@]}"; do
        printf '\n==> %s failed to build. Last lines of its log:\n' "$pkg"
        tail -n 40 "$work/logs/$pkg.log" | sed 's/^/    /'
        fail "Package failed to build" "$pkg (packaging/arch/$pkg/PKGBUILD)"
    done
    printf '\n%d of %d packages failed to build: %s\nNo repository was written.\n' \
        "${#failed[@]}" "${#PACKAGES[@]}" "${failed[*]}" >&2
    exit 1
fi

# ── Versions ─────────────────────────────────────────────────────────────────
# pacman upgrades a package only when its version goes up, and it expects a
# file it has already downloaded to still be the file the repository lists.
# So against what is published at PUBLISHED_URL:
#   - contents unchanged: the published file (and its signature) is kept, not
#     the rebuild, which differs in timestamps only;
#   - contents changed: the package is repackaged one release higher;
#   - pkgver raised in the PKGBUILD: that version is used as it is.
# The release number therefore lives in the published repository, not in git.
#
# A build that is not published (UNPUBLISHED=1) must not use a release number
# the repository may yet give to other contents: a system that holds the
# number would never be offered them. So there a package that is not the
# published one takes a release in between, which the next published one is
# always newer than: 1.0-8.1 where 1.0-8 is published, and 1.1-0.1 for a
# version or a package that is not published at all.

# What a package installs and declares, one line each, leaving out everything
# that only records when or where it was built.
payload() {
    bsdtar -cf - --format=mtree --options='!all,type,uid,gid,mode,link,sha256' \
        --exclude=.BUILDINFO --exclude=.MTREE --exclude=.PKGINFO "@$1" |
        grep -v '^#' | LC_ALL=C sort
    bsdtar -xOqf "$1" .PKGINFO | grep -Ev '^(#|pkgver = |builddate = |packager = |size = )'
}

payload_digest() { payload "$1" | sha256sum | cut -d' ' -f1; }

# The files (and the fields of .PKGINFO) in which two packages differ.
payload_changes() {
    { diff <(payload "$1") <(payload "$2") || true; } |
        awk '/^[<>]/ { print $2 }' | LC_ALL=C sort -u | paste -sd' '
}

package_version() { bsdtar -xOqf "$1" .PKGINFO | sed -n 's/^pkgver = //p'; }

# fetch <url> <file>: 0 = saved, 4 = the server says it is not there, 1 = failed.
fetch() {
    local code
    code=$(curl -sSL --retry 3 --retry-delay 5 -o "$2" -w '%{http_code}' "$1") || { rm -f "$2"; return 1; }
    case $code in
        200) return 0 ;;
        404) rm -f "$2"; return 4 ;;
        *)   rm -f "$2"; echo "HTTP $code from $1"; return 1 ;;
    esac
}

# Built again from the same files, a package has to have the same contents.
# Otherwise every publish finds it changed, and hands users a new version of it
# in which nothing is new.
build_twice() {
    local pkg first second
    for pkg in "${PACKAGES[@]}"; do
        grep -qE '^build\(\)' "$here/$pkg/PKGBUILD" || continue
        first=$(package_file "$pkg")
        second=$(
            export BUILDDIR="$work/again/build" PKGDEST="$work/again/pkgs"
            mkdir -p "$BUILDDIR" "$PKGDEST"
            build_package "$pkg" >&2 && package_file "$pkg"
        ) || return 1
        if [[ $(payload_digest "$first") != "$(payload_digest "$second")" ]]; then
            echo "$pkg: built twice from the same files, it differs in $(payload_changes "$first" "$second")"
            return 1
        fi
        echo "$pkg: built twice, with the same contents"
    done
}
if [[ -n ${BUILD_TWICE:-} ]]; then
    check "Build twice" "A package is not the same when it is built again" build_twice
fi

# repackage <name> <release>: the package as built, at that release. Sets cand.
repackage() {
    (
        export SHADOWOS_PKGREL=$2
        cd "$here/$1" && makepkg --repackage --force --noconfirm --nodeps --nosign
    ) || return 1
    cand=$(package_file "$1" "$2")
    [[ -f $cand ]] || { echo "makepkg did not produce $cand"; return 1; }
}

LISTED_BUT_GONE=75

# A published package, checked against what the database says of it, and its signature
# where it has one. Both end up in $published.
fetch_published() { # <file> <checksum>
    local rc=0
    fetch "$PUBLISHED_URL/$1" "$published/$1" || rc=$?
    if [[ $rc -ne 0 ]]; then
        echo "Could not download the published $1"
        [[ $rc -eq 4 ]] && return "$LISTED_BUT_GONE"
        return 1
    fi
    echo "$2  $published/$1" | sha256sum --check --quiet || {
        echo "$1 at $PUBLISHED_URL is not the file its database lists"; return 1; }
}
fetch_published_signature() { # <file>
    local rc=0
    fetch "$PUBLISHED_URL/$1.sig" "$published/$1.sig" > /dev/null || rc=$?
    [[ $rc -eq 0 || $rc -eq 4 ]] || { echo "Could not download the published $1.sig"; return 1; }
}

settle_against_published() {
    local index="$published/index.tsv" name cand cver pver pfile psum rel rc db
    : > "$index"; : > "$work/final.list"; : > "$work/versions.tsv"

    if [[ -n ${PUBLISHED_URL:-} ]]; then
        # The files database carries the same package entries. Publishing
        # replaces the two one after the other, so if a run died in between,
        # one of them is still there to read.
        rc=4
        for db in "$REPO_NAME.db" "$REPO_NAME.files"; do
            rc=0; fetch "$PUBLISHED_URL/$db" "$published/$db" || rc=$?
            [[ $rc -eq 4 ]] || break
            echo "$PUBLISHED_URL/$db is not there"
        done
        if [[ $rc -eq 4 ]]; then
            # Without it nothing says which versions users already have, and
            # starting again from the PKGBUILD versions would hand them
            # packages older than the ones they installed.
            echo "No database at $PUBLISHED_URL. To build a repository from nothing, run without PUBLISHED_URL."
            return 1
        elif [[ $rc -ne 0 ]]; then
            echo "Could not read $PUBLISHED_URL/$db"
            return 1
        fi
        # name, version, file name and checksum of every published package
        bsdtar -xOf "$published/$db" --include='*/desc' | awk '
            /^%FILENAME%$/  { getline file }
            /^%NAME%$/      { getline name }
            /^%VERSION%$/   { getline version }
            /^%SHA256SUM%$/ { getline sum; print name "\t" version "\t" file "\t" sum }
        ' > "$index" || return 1
        [[ -s $index ]] || { echo "$PUBLISHED_URL/$db lists no packages"; return 1; }
    else
        echo "PUBLISHED_URL is not set: building every package at its PKGBUILD version."
    fi

    for name in "${PACKAGES[@]}"; do
        cand=$(package_file "$name")
        cver=$(package_version "$cand") || return 1
        pver=""; pfile=""; psum=""
        IFS=$'\t' read -r pver pfile psum < <(awk -F'\t' -v n="$name" '$1 == n {print $2 "\t" $3 "\t" $4}' "$index") || true

        if [[ -z $pver ]]; then
            if [[ -n ${UNPUBLISHED:-} ]]; then
                repackage "$name" 0.1 || return 1
                cver=${cver%-*}-0.1
            fi
            printf '%s\t%s\t%s\t%s\n' "$name" "-" "$cver" "new package" >> "$work/versions.tsv"
            echo "$cand" >> "$work/final.list"
            continue
        fi
        if (( $(vercmp "$cver" "$pver") > 0 )); then
            if [[ -n ${UNPUBLISHED:-} ]]; then
                repackage "$name" 0.1 || return 1
                cver=${cver%-*}-0.1
            fi
            printf '%s\t%s\t%s\t%s\n' "$name" "$pver" "$cver" "new version" >> "$work/versions.tsv"
            echo "$cand" >> "$work/final.list"
            continue
        fi
        if [[ ${cver%-*} != "${pver%-*}" ]]; then
            echo "$name: the PKGBUILD says ${cver%-*} but $pver is published. A version cannot go down; raise pkgver."
            return 1
        fi
        if [[ ! ${pver##*-} =~ ^[0-9]+$ ]]; then
            echo "$name: cannot count on from the published release in $pver"
            return 1
        fi

        fetch_published "$pfile" "$psum" || return $?

        if [[ $(payload_digest "$cand") == "$(payload_digest "$published/$pfile")" ]]; then
            fetch_published_signature "$pfile" || return 1
            printf '%s\t%s\t%s\t%s\n' "$name" "$pver" "$pver" "unchanged" >> "$work/versions.tsv"
            echo "$published/$pfile" >> "$work/final.list"
        else
            if [[ -n ${UNPUBLISHED:-} ]]; then
                rel=${pver##*-}.1
            else
                rel=$(( ${pver##*-} + 1 ))
            fi
            echo "$name: contents differ from the published $pver, repackaging as ${pver%-*}-$rel"
            echo "    in $(payload_changes "$published/$pfile" "$cand")"
            repackage "$name" "$rel" || return 1
            printf '%s\t%s\t%s\t%s\n' "$name" "$pver" "${pver%-*}-$rel" "changed" >> "$work/versions.tsv"
            echo "$cand" >> "$work/final.list"
        fi
    done

    # Those come with the version they are to have. The kernel takes an hour or two to build,
    # and the same one may have been published in the meantime, under the number it was to
    # get there. Then that one is taken, with its headers, as it would have been had this
    # build begun later. What a kernel was made from is among what it provides
    # (build-kernel.sh); one that was made from something else is refused.
    local made_from="" published_from=""
    for cand in ${prebuilt[@]+"${prebuilt[@]}"}; do
        made_from+=$(bsdtar -xOqf "$cand" .PKGINFO | sed -n 's/^provides = shadowos-kernel=//p') || return 1
    done
    if [[ -n $made_from && -n ${PUBLISHED_URL:-} ]]; then
        published_from=$(bsdtar -xOf "$published/$db" --include='linux-hardened-[0-9]*/desc' 2> /dev/null | sed -n 's/^shadowos-kernel=//p') || true
    fi
    for cand in ${prebuilt[@]+"${prebuilt[@]}"}; do
        name=$(bsdtar -xOqf "$cand" .PKGINFO | sed -n 's/^pkgname = //p') && cver=$(package_version "$cand") || return 1
        pver=""; pfile=""; psum=""
        IFS=$'\t' read -r pver pfile psum < <(awk -F'\t' -v n="$name" '$1 == n {print $2 "\t" $3 "\t" $4}' "$index") || true
        if [[ -n $pver ]] && (( $(vercmp "$cver" "$pver") < 0 )); then
            if [[ -n $made_from && $made_from == "$published_from" ]]; then
                echo "$name: $pver, made from the same, was published while this one was being built"
                fetch_published "$pfile" "$psum" || return $?
                fetch_published_signature "$pfile" || return 1
                printf '%s\t%s\t%s\t%s\n' "$name" "$pver" "$pver" "published meanwhile" >> "$work/versions.tsv"
                echo "$published/$pfile" >> "$work/final.list"
                continue
            fi
            echo "$name: $pver is published, and this one is $cver. A version cannot go down."
            return 1
        fi
        printf '%s\t%s\t%s\t%s\n' "$name" "${pver:--}" "$cver" \
            "$(if [[ -z $pver ]]; then echo "new package"; elif [[ $pver == "$cver" ]]; then echo unchanged; else echo "new version"; fi)" >> "$work/versions.tsv"
        echo "$cand" >> "$work/final.list"
    done

    printf '\n'
    column -t -s $'\t' -N 'PACKAGE,PUBLISHED,THIS BUILD,CHANGE' "$work/versions.tsv"
}

# Publishing takes a package's old file away once the database lists the new
# one. A build that read the database just before then asks for a file that is
# gone. It starts over with the database that is there now. One that goes on
# listing a file that is not there is broken, and that fails.
settle_versions() {
    local try rc
    for try in 1 2 3 4 5; do
        rc=0; settle_against_published || rc=$?
        [[ $rc -eq $LISTED_BUT_GONE ]] || return "$rc"
        (( try == 5 )) && break
        echo "Another version may have been published just now: reading the database again in 15 seconds."
        sleep 15
    done
    echo "The database at $PUBLISHED_URL still lists a file that is not there."
    return 1
}
check "Settle versions" "Could not settle the package versions" settle_versions

# ── Repository database ──────────────────────────────────────────────────────
# signed_by <fingerprint> <file>: <file>.sig is a good signature on <file>,
# made by that key.
signed_by() {
    gpg --batch --status-fd 1 --verify "$2.sig" "$2" 2> /dev/null |
        awk -v fpr="$1" '$2 == "VALIDSIG" && toupper($NF) == toupper(fpr) { ok = 1 } END { exit !ok }'
}

# A database rebuilt from unchanged packages says what the published one says,
# but it is not the same file: it has its own timestamps and a new signature.
# Publishing it would replace the database and its signature on the release,
# two files a user's pacman fetches one after the other, and gain nothing. So
# when the published databases list exactly what the ones just built list, and
# their signatures hold, the published files take the place of the built ones
# and publish-release.sh finds nothing to upload.
#
# Anything short of that keeps the built ones. That is the usual case, a
# package changed, and it is also what repairs a published database that is
# incomplete or whose signature does not verify.
keep_published_database() {
    local kind f fpr rc dir="$published/database"
    : > "$work/database.txt"
    # An unsigned build is never published, and lists no signatures, so it
    # cannot match a signed repository.
    [[ -n ${PUBLISHED_URL:-} && -n ${SIGN_KEY:-} ]] || return 0
    mkdir -p "$dir" || return 1

    for kind in db files; do
        f=$REPO_NAME.$kind
        rc=0; fetch "$PUBLISHED_URL/$f" "$dir/$f" > /dev/null || rc=$?
        if [[ $rc -ne 0 ]]; then
            echo "The published $f is missing or could not be read: the one built here will be published."
            return 0
        fi
        rm -rf "$dir/$kind.published" "$dir/$kind.built"
        mkdir -p "$dir/$kind.published" "$dir/$kind.built" || return 1
        if ! bsdtar -xf "$dir/$f" -C "$dir/$kind.published"; then
            echo "The published $f cannot be read as a database: the one built here will be published."
            return 0
        fi
        bsdtar -xf "$repo/$f" -C "$dir/$kind.built" || return 1
        # One directory per package, holding what the database says about it.
        diff -r -q "$dir/$kind.published" "$dir/$kind.built" > /dev/null || return 0
    done

    fpr=$(gpg --batch --with-colons --list-keys "$SIGN_KEY" 2> /dev/null | awk -F: '$1 == "fpr" { print $10; exit }')
    for kind in db files; do
        f=$REPO_NAME.$kind
        rc=0; fetch "$PUBLISHED_URL/$f.sig" "$dir/$f.sig" > /dev/null || rc=$?
        if [[ $rc -ne 0 ]] || ! signed_by "$fpr" "$dir/$f"; then
            echo "No package changed, but the published $f has no good signature from ${fpr:-$SIGN_KEY}: the database built here will be published to repair it."
            return 0
        fi
    done

    for kind in db files; do
        cp "$dir/$REPO_NAME.$kind" "$dir/$REPO_NAME.$kind.sig" "$repo/" || return 1
    done
    echo unchanged > "$work/database.txt"
    echo "No package changed: the published database and its signature are kept as they are, and there is nothing to publish."
}

build_database() {
    local f kind ext
    while read -r f; do
        cp "$f" "$repo/" || return 1
        [[ -n ${SIGN_KEY:-} ]] || continue
        # A kept package keeps the signature it was published with. A new one goes straight
        # into the repository: the directory the kernel comes in belongs to somebody else.
        if [[ -f $f.sig ]]; then
            cp "$f.sig" "$repo/" || return 1
        else
            gpg --batch --use-agent --local-user "$SIGN_KEY" --no-armor --output "$repo/${f##*/}.sig" --detach-sign "$f" || return 1
        fi
    done < "$work/final.list"

    cd "$repo" || return 1
    repo-add ${SIGN_KEY:+--sign --key "$SIGN_KEY"} "$REPO_NAME.db.tar.gz" ./*.pkg.tar.zst || return 1
    # repo-add leaves shadowos.db and shadowos.files as symlinks to the
    # archives. Static hosts and release assets do not keep symlinks, and
    # pacman only ever asks for the short names, so publish those as files.
    for kind in db files; do
        for ext in "" .sig; do
            [[ -e $REPO_NAME.$kind.tar.gz$ext ]] || continue
            rm -f "$REPO_NAME.$kind$ext"
            mv "$REPO_NAME.$kind.tar.gz$ext" "$REPO_NAME.$kind$ext" || return 1
        done
    done
    rm -f ./*.old ./*.old.sig
    keep_published_database || return 1
}
check "Build the $REPO_NAME database" "Could not build the repository database" build_database

# ── Checks against what a user's pacman will do ──────────────────────────────
# A private pacman root: this machine's official repositories plus the
# repository just built, an empty local database (so dependencies are resolved
# as on a system with nothing installed) and its own keyring. Nothing here
# touches the machine's own pacman state, hence fakeroot rather than sudo.
pm_root="$work/pacman"
mkdir -p "$pm_root"/{db,cache,gnupg}
{
    cat /etc/pacman.conf
    printf '\n[%s]\nSigLevel = %s\nServer = file://%s\n' "$REPO_NAME" \
        "$([[ -n ${SIGN_KEY:-} ]] && echo 'Required DatabaseOptional' || echo 'Never')" "$repo"
} > "$pm_root/pacman.conf"
pm() {
    fakeroot -- pacman --config "$pm_root/pacman.conf" --dbpath "$pm_root/db" \
        --cachedir "$pm_root/cache" --gpgdir "$pm_root/gnupg" --logfile /dev/null \
        --noconfirm "$@"
}

sync_repositories() {
    if [[ -n ${SIGN_KEY:-} ]]; then
        # Trust only the key shadowos-keyring ships, as a user's pacman does.
        # A signing key that no longer matches the published one fails here.
        local fpr
        fpr=$(awk -F: 'NR==1 {print $1}' "$here/shadowos-keyring/shadowos-trusted")
        fakeroot -- pacman-key --gpgdir "$pm_root/gnupg" --init || return 1
        fakeroot -- pacman-key --gpgdir "$pm_root/gnupg" --add "$here/shadowos-keyring/shadowos.gpg" || return 1
        fakeroot -- pacman-key --gpgdir "$pm_root/gnupg" --lsign-key "$fpr" || return 1
    fi
    pm -Sy || return 1
    pm -Fy || return 1
}

check_dependencies() {
    # --print prepares the whole transaction (every dependency, down to the
    # official repositories) and stops before downloading anything.
    pm -S --print --print-format '%r/%n %v' "${PACKAGES[@]}" > "$work/logs/resolved.txt" || return 1
    printf '%d packages resolve, pulling in %d from the official repositories.\n' \
        "${#PACKAGES[@]}" "$(grep -vc "^$REPO_NAME/" "$work/logs/resolved.txt")"
}

check_file_conflicts() {
    # pacman aborts a transaction when a package brings a file that another
    # package owns, unless the two are declared to conflict. Resolving
    # dependencies does not notice that, so look every packaged path up in the
    # official repositories' file lists, and check that no two of our own
    # packages ship the same path.
    local list="$work/logs/files.tsv" declared="$work/logs/conflicts.tsv" pkgfile name
    : > "$list"; : > "$declared"
    for pkgfile in "$repo"/*.pkg.tar.zst; do
        name=$(bsdtar -xOqf "$pkgfile" .PKGINFO | sed -n 's/^pkgname = //p') || return 1
        bsdtar -tf "$pkgfile" | grep -v -e '/$' -e '^\.' | sed "s|^|$name\t|" >> "$list" || return 1
        bsdtar -xOqf "$pkgfile" .PKGINFO |
            sed -n "s/^\(conflict\|replaces\) = \([^<>=]*\).*/$name\t\2/p" >> "$declared"
    done

    local clashes="$work/logs/clashes.txt" paths path
    cut -f2- "$list" | sort | uniq -d | while read -r path; do
        printf '/%s is in more than one package: %s\n' "$path" \
            "$(awk -F'\t' -v p="$path" '$2 == p {print $1}' "$list" | paste -sd' ')"
    done > "$clashes"

    mapfile -t paths < <(cut -f2- "$list")
    # One line per owner: repo NUL package NUL version NUL path. pacman exits
    # non-zero for paths nobody owns, which is the good case here.
    # A package of ours under Arch's own name takes that one's place.
    { pm -F --machinereadable "${paths[@]}" || true; } | tr '\0' '\t' |
        awk -F'\t' -v ours="$REPO_NAME" -v list="$list" -v declared="$declared" '
            BEGIN {
                while ((getline line < list) > 0) { split(line, f, "\t"); mine[f[2]] = f[1] }
                while ((getline line < declared) > 0) { split(line, f, "\t"); ok[f[1], f[2]] = 1 }
            }
            $1 != ours && mine[$4] != $2 && !((mine[$4], $2) in ok) {
                printf "%s: /%s is owned by %s (%s)\n", mine[$4], $4, $2, $1
            }
        ' >> "$clashes"

    if [[ -s $clashes ]]; then
        cat "$clashes"
        return 1
    fi
    printf '%d packaged files, none owned by another package without a declared conflict.\n' "${#paths[@]}"
}

check_script_references() {
    # The desktop configuration, the units and the scripts name ShadowOS's own
    # scripts by path. A key binding that names a script no package installs
    # fails silently, in somebody else's session, so every such path has to be
    # a file in this repository. And none may still point into /usr/local/bin,
    # where the ISO keeps them and a package must not install (airootfs.sh).
    local shipped="$work/logs/shipped.txt" dangling="$work/logs/dangling.txt" pkgfile name ref count=0
    : > "$dangling"
    for pkgfile in "$repo"/*.pkg.tar.zst; do
        bsdtar -tf "$pkgfile" | sed 's|^|/|'
    done > "$shipped" || return 1

    for pkgfile in "$repo"/*.pkg.tar.zst; do
        name=$(bsdtar -xOqf "$pkgfile" .PKGINFO | sed -n 's/^pkgname = //p') || return 1
        while read -r ref; do
            count=$((count + 1))
            if [[ $ref == /usr/local/* ]]; then
                echo "$name refers to $ref: packages install to /usr/bin, see airootfs.sh" >> "$dangling"
            elif ! grep -qxF "$ref" "$shipped"; then
                echo "$name refers to $ref, which no package installs" >> "$dangling"
            fi
        done < <(bsdtar -xOf "$pkgfile" |
                 grep -aoE '/usr/(local/)?bin/shadow[a-z0-9-]+' | sort -u)
    done

    if [[ -s $dangling ]]; then
        cat "$dangling"
        return 1
    fi
    printf '%d references to ShadowOS scripts, each to a file a package installs.\n' "$count"
}

check_desktop_config() {
    # Hyprland reads its configuration at login. A file it rejects leaves the
    # user with an error banner in place of the desktop, and a new Hyprland
    # release can make a file that used to be fine into one of those. So ask
    # Hyprland itself, about the files as packaged: hyprland.lua together with
    # every hardware profile and every mode colour that shadowos-session-start
    # and shadowos-theme-apply can put beside it. --verify-config only parses,
    # so it needs no display.
    if ! command -v Hyprland > /dev/null; then
        if ! sudo pacman -S --needed --noconfirm hyprland > "$work/logs/hyprland-install.log" 2>&1; then
            tail -n 20 "$work/logs/hyprland-install.log"
            echo "This check needs Hyprland, and installing it failed (pacman -S hyprland)."
            return 1
        fi
    fi

    local root="$work/desktop" config hypr modes profile mode output version
    version=$(Hyprland --version | sed -n '1s/ built from.*//p')
    mkdir -p "$root/runtime" && chmod 700 "$root/runtime"
    bsdtar -xf "$repo"/shadowos-hyprland-config-[0-9]*.pkg.tar.zst -C "$root" \
        etc/skel/.config/hypr etc/shadowos/desktop || return 1
    bsdtar -xf "$repo"/shadowos-tools-[0-9]*.pkg.tar.zst -C "$root" \
        usr/bin/shadowos-theme-apply || return 1
    mapfile -t modes < <(bsdtar -tf "$repo"/shadowos-base-[0-9]*.pkg.tar.zst |
        sed -n 's|^etc/shadowos/modes/\([^/]*\)/$|\1|p')
    (( ${#modes[@]} )) || { echo "shadowos-base ships no modes in /etc/shadowos/modes"; return 1; }
    config="$root/etc/skel/.config"
    hypr="$config/hypr"

    for profile in "$root"/etc/shadowos/desktop/hardware/*.lua; do
        for mode in "${modes[@]}"; do
            # The two files a login writes next to hyprland.lua.
            cp "$profile" "$hypr/hardware-adjustments.lua" || return 1
            XDG_CONFIG_HOME="$config" bash "$root/usr/bin/shadowos-theme-apply" "$mode" --no-reload || return 1
            output=$(XDG_CONFIG_HOME="$config" XDG_RUNTIME_DIR="$root/runtime" \
                Hyprland --verify-config -c "$hypr/hyprland.lua" 2>&1) || true
            if [[ $(tail -n 1 <<< "$output") != "config ok" ]]; then
                printf '%s rejects hyprland.lua with hardware/%s as hardware-adjustments.lua, in %s mode:\n' \
                    "$version" "${profile##*/}" "$mode"
                sed -n '/Config parsing result/,$p' <<< "$output" | tail -n +2 | grep -v '^$' | sed "s|$root||g"
                return 1
            fi
        done
    done
    printf '%s accepts hyprland.lua with each of %d hardware profiles in each of %d modes (%s).\n' \
        "$version" "$(ls "$root"/etc/shadowos/desktop/hardware/*.lua | wc -l)" \
        "${#modes[@]}" "${modes[*]}"
}

check_signatures() {
    # Have pacman fetch every package from the repository and verify it.
    pm -Sw --nodeps --nodeps "${PACKAGES[@]}" || return 1
}

check "Read the repository with pacman" \
    "pacman could not read the repository${SIGN_KEY:+ (signed with a key other than the one in shadowos-keyring?)}" \
    sync_repositories
check "Resolve dependencies" "Dependencies do not resolve" check_dependencies
check "Check for file conflicts" "A package ships a file another package owns" check_file_conflicts
check "Check references to ShadowOS scripts" "A package refers to a script that is not installed" check_script_references
check "Check the desktop configuration with Hyprland" "Hyprland rejects the packaged desktop configuration" check_desktop_config
if [[ -n ${SIGN_KEY:-} ]]; then
    check "Verify package signatures" "pacman rejected a package signature" check_signatures
fi

# ── Output ───────────────────────────────────────────────────────────────────
find "$out" -mindepth 1 -delete
cp "$repo"/* "$out/"
if [[ -n ${SUMMARY:-} ]]; then
    {
        printf '### [%s] repository\n\n' "$REPO_NAME"
        if [[ -n ${PUBLISHED_URL:-} ]]; then
            printf '| Package | Published | This build | |\n|---|---|---|---|\n'
            awk -F'\t' '{ printf "| `%s` | %s | %s | %s |\n", $1, $2, ($4 == "unchanged" ? $3 : "**" $3 "**"), $4 }' "$work/versions.tsv"
        else
            printf '| Package | Version |\n|---|---|\n'
            awk -F'\t' '{ printf "| `%s` | %s |\n", $1, $3 }' "$work/versions.tsv"
        fi
        if [[ $(< "$work/database.txt") == unchanged ]]; then
            printf '\nNo package changed. The published database is kept as it is, and nothing is uploaded.\n'
        fi
    } > "$SUMMARY"
fi
printf '\nRepository written to %s:\n' "$out"
ls -l "$out"
