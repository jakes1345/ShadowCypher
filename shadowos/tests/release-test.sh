#!/usr/bin/env bash
# Does a machine follow ShadowOS's releases, and does it get back when one is bad?
#
#   sudo shadowos/tests/release-test.sh
#
# A release is a set of packages that belong together (packaging/release). This makes
# four small ones of its own, puts them on a server with publish.sh, and has a machine
# go from Arch's mirrors to the first, to the second, back, and on to the third:
#
#   - the server is a directory behind two web servers on 127.0.0.1. The first does what
#     shadowcypher.site does, by the lines of www/_redirects: it sends pacman on to the
#     second, which stands for GitHub;
#   - the machine is a copy of the system this runs on, in memory, with a list of
#     installed packages of its own. The packages shadowos-tools and shadowos-mirrorlist
#     on it are made of the files that the real ones have, and what it runs is the
#     shadow-update everybody has.
#
# It checks that
#
#   - a system from before there were releases stays with Arch until there is one, and
#     then moves over without losing anything; one that somebody has changed, and an Arch
#     system with some of our packages, is left alone;
#   - after an update the system has the release's version of everything, also where that
#     is an older one, and a program somebody added keeps working from Arch's archive;
#   - undo brings back exactly what was there: versions, packages that had been
#     replaced, and why each was installed. The system then stays there until there is
#     a newer release, or until redo;
#   - a list or a package that was changed on the server is refused;
#   - publish.sh changes nothing it has published, picks up where a run was stopped,
#     and clears away what no kept release has;
#   - look.sh knows when a release is due, and what it is called;
#   - a package of our own that did not follow a newer one of Arch's gives way to it.
#
# Nothing on the machine running the test is changed: all of it is in a temporary
# directory, in memory and on two ports of 127.0.0.1.
#
# Needs root and a kernel with overlayfs, and: pacman, pacman-key, repo-add, gpg, bsdtar,
# zstd, curl, cmp, jq, socat, darkhttpd, sudo and unshare.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
airootfs=$root/shadowos/profile/airootfs
SITE=${RELEASE_TEST_PORT:-8471}    # stands for shadowcypher.site
STORE=$((SITE + 1))                # stands for GitHub and for Arch

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo $0" >&2; exit 2; }
for tool in pacman pacman-key repo-add gpg bsdtar zstd curl cmp jq socat darkhttpd sudo unshare; do
    command -v "$tool" > /dev/null || { echo "Missing: $tool" >&2; exit 2; }
done
# The test talks to 127.0.0.1 only, and not through a proxy.
export no_proxy=localhost,127.0.0.1 NO_PROXY=localhost,127.0.0.1 LC_ALL=C
unset http_proxy HTTP_PROXY

# The machine's mounts are this script's alone, and go when it ends.
if [[ ${RELEASE_TEST_INSIDE:-} != yes ]]; then
    exec env RELEASE_TEST_INSIDE=yes unshare --mount --propagation private bash "$0" "$@"
fi

work="$(mktemp -d)"
pids=()
cleanup() {
    local pid
    for pid in "${pids[@]}"; do kill "$pid" 2> /dev/null; done
    gpgconf --homedir "$work/gnupg" --kill all 2> /dev/null
    umount -R "$work/machine" 2> /dev/null
    umount "$work/memory" 2> /dev/null
    rm -rf --one-file-system -- "${work:?}"
}
trap cleanup EXIT

failed=0 total=0
ok()    { total=$((total + 1)); printf '  ok    %s\n' "$1"; }
bad()   { total=$((total + 1)); failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"; shift; (( $# )) && printf '          %s\n' "$@"; }
check() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "got [$2], and should have got [$3]"; fi; }
stop()  { echo "The test could not be set up: $1" >&2; [[ -z ${2:-} ]] || tail -n 20 "$2" >&2; exit 2; }
# says <what> <words> <text>: the words are in the text.
says()  { if [[ $3 == *"$2"* ]]; then ok "$1"; else bad "$1" "no [$2] in:" "$(tail -n 12 <<< "$3" | cut -c1-220)"; fi; }

# ── The key ──────────────────────────────────────────────────────────────────
pacman-key --gpgdir "$work/gnupg" --init > "$work/gpg.log" 2>&1
gpg --homedir "$work/gnupg" --batch --quiet --passphrase '' \
    --quick-generate-key 'ShadowOS release test' ed25519 sign never 2>> "$work/gpg.log"
KEY=$(gpg --homedir "$work/gnupg" --batch --with-colons --list-keys 'ShadowOS release test' 2> /dev/null | awk -F: '$1 == "fpr" { print $10; exit }')
[[ -n $KEY ]] && pacman-key --gpgdir "$work/gnupg" --lsign-key "$KEY" >> "$work/gpg.log" 2>&1 || stop "no signing key" "$work/gpg.log"
sign() { gpg --homedir "$work/gnupg" --batch --yes --quiet --local-user "$KEY" --output "$1.sig" --detach-sign "$1" 2>> "$work/gpg.log"; }

# ── Packages ─────────────────────────────────────────────────────────────────
# pack <directory> <name> <version> [<line of .PKGINFO>...]: a signed package of what is
# in $work/tree/<name>, or of one file that says its version. One version of a package is
# one file, wherever it is.
pack() {
    local file=$2-$3-any.pkg.tar.zst
    [[ $2 != shadowos-release && -e $work/packed/$file ]] || make "$work/packed" "${@:2}"
    mkdir -p "$1"
    cp "$work/packed/$file" "$work/packed/$file.sig" "$1/"
}
make() {
    local to=$1 name=$2 version=$3 tree=$work/tree/$2 line made=1700000000
    shift 3
    if [[ ! -d $tree ]]; then
        tree=$work/tree.$name
        mkdir -p "$tree/usr/share/releasetest"
        echo "$version" > "$tree/usr/share/releasetest/$name"
    fi
    [[ $name != shadowos-release && -z ${MADE:-} ]] || made=${MADE:-$(date +%s)}
    {
        printf '%s\n' "pkgname = $name" "pkgbase = $name" "pkgver = $version" "pkgdesc = of the ShadowOS release test" \
            "url = https://shadowcypher.site" "builddate = $made" "packager = ShadowOS release test" "size = 16" "arch = any"
        for line; do echo "$line"; done
    } > "$tree/.PKGINFO"
    mkdir -p "$to"
    (cd "$tree" && bsdtar -cf - .PKGINFO *) | zstd -q -f -o "$to/$name-$version-any.pkg.tar.zst"
    sign "$to/$name-$version-any.pkg.tar.zst"
}
# list <directory> <repository>: its .db and .files, as files.
list() {
    (cd "$1" && repo-add -q "$work/list/$2.db.tar.gz" ./*.pkg.tar.zst) > "$work/repo-add.log" 2>&1 || stop "no repository $2" "$work/repo-add.log"
    cp "$work/list/$2.db.tar.gz" "$1/$2.db"
    cp "$work/list/$2.files.tar.gz" "$1/$2.files"
    rm -f -- "$work/list/$2".*
}
mkdir -p "$work/list"

# What the machine runs is what the real packages have: the scripts and pacman's hooks
# from shadowos-tools, and the two files of shadowos-mirrorlist. Only the addresses in
# those are other ones.
tools=$work/tree/shadowos-tools
install -Dm755 -t "$tools/usr/bin" "$airootfs"/usr/local/bin/{shadow-update,shadow-update-count,shadowos-releases}
install -Dm644 -t "$tools/usr/share/libalpm/hooks" "$airootfs"/usr/share/libalpm/hooks/shadowos-releases-{before,after}.hook
sed -i 's|/usr/local/bin/|/usr/bin/|g' "$tools"/usr/share/libalpm/hooks/*
sources=$work/tree/shadowos-mirrorlist/etc/pacman.d
install -Dm644 -t "$sources" "$root"/packaging/arch/shadowos-mirrorlist/shadowos-{mirrorlist,system,arch}
sed -i -e "s|https://shadowcypher.site/os/|http://127.0.0.1:$SITE/os/|" \
    -e "s|https://shadowcypher.site/arch/|http://127.0.0.1:$STORE/|" \
    -e "s|https://geo.mirror.pkgbuild.com/|http://127.0.0.1:$STORE/mirror/|" \
    -e "s|https://archive.archlinux.org/|http://127.0.0.1:$STORE/archive/|" "$sources"/*
grep -qE '^[^#]*https:' "$sources"/* && stop "shadowos-mirrorlist has an address this test does not know"
# Every release has these two as they are, so they are packed once.
pack "$work/ours" shadowos-tools 1.0-1
pack "$work/ours" shadowos-mirrorlist 1.0-1 "backup = etc/pacman.d/"shadowos-{mirrorlist,system,arch}

# release <name> <Arch's program, version> <package version [line of .PKGINFO...]>...: a
# release directory as assemble.sh leaves it. Not signed.
release() {
    local name=$1 dir=$work/release/$1 app=$2 file it
    shift 2
    mkdir -p "$dir" "$work/tree/shadowos-release/usr/share/shadowos"
    printf 'RELEASE=%s\nARCH_AS_OF=%sT00:00:00Z\nCOMMIT=test\n' "$name" "${name//./-}" > "$work/tree/shadowos-release/usr/share/shadowos/release"
    cp "$work/ours"/* "$dir/"
    for it in "shadowos-release $name-1" "$@"; do
        local -a words
        IFS=';' read -ra words <<< "$it"
        # shellcheck disable=SC2086  # a name and a version
        pack "$dir" ${words[0]} "${words[@]:1}"
    done
    rm -f -- "$dir/shadowos-release-$name-1-any.pkg.tar.zst.sig"
    list "$dir" shadowos-system
    # Arch, at that moment. The program is in the lists only: its files are on the
    # mirror and in the archive.
    for it in core extra multilib; do
        mkdir -p "$work/arch/$it.$app"
        pack "$work/arch/$it.$app" "arch-$it" "$app"
        list "$work/arch/$it.$app" "$it"
        cp "$work/arch/$it.$app/$it".{db,files} "$dir/"
        mkdir -p "$work/store/archive/packages/.all"
        cp "$work/arch/$it.$app"/*.pkg.tar.zst* "$work/store/archive/packages/.all/"
    done
    for file in "$dir"/*.pkg.tar.zst; do
        file=${file##*/}
        it=${file%-*-any.pkg.tar.zst}
        case ${it%-*} in shadowos-*) printf 'shadowos' ;; *) printf 'core' ;; esac
        printf '\t%s\t%s\t%s\n' "${it%-*}" "x${file#"${it%-*}"}" "$file" | sed 's/\tx-\([^\t]*\)-any.pkg.tar.zst\t/\t\1\t/'
    done > "$dir/contents.tsv"
}
old="lib 1.0-1" kernel="kernel 5.0-1"
release 2026.01.10 1.0-1 "$old" "$kernel" "going 1.0-1" "wanders 3.0-1"
# In the second, something new needs the new version of lib, one package stands in for
# another, and one goes back to an older version.
release 2026.01.11 2.0-1 "lib 2.0-1" "kernel 5.1-1;depend = added" "added 1.0-1;depend = lib>=2.0" \
    "coming 1.0-1;replaces = going;conflict = going;provides = going" "wanders 2.0-1"
release 2026.01.12 3.0-1 "lib 3.0-1" "kernel 5.2-1" "coming 1.0-1;replaces = going;conflict = going;provides = going" "wanders 2.0-1"
release 2026.01.13 4.0-1 "lib 4.0-1" "kernel 5.2-1" "coming 1.0-1;replaces = going;conflict = going;provides = going" "wanders 2.0-1"

# ── The servers ──────────────────────────────────────────────────────────────
mkdir -p "$work/store"/mirror/{core,extra}/os/x86_64 "$work/store/shadowos/x86_64"
darkhttpd "$work/store" --addr 127.0.0.1 --port "$STORE" --no-listing --log "$work/store.log" > "$work/darkhttpd.log" 2>&1 &
pids+=("$!")
cat > "$work/site.sh" << SITE
#!/usr/bin/env bash
. "$root/packaging/release/place.sh"
IFS=' ' read -r _ path _
while IFS= read -r line && [[ \$line != \$'\r' && -n \$line ]]; do :; done
echo "\$path" >> "$work/site.log"
if [[ \$path =~ ^/os/([^/]+)/x86_64/([^/]+)\$ ]]; then
    IFS=\$'\t' read -r _ tag asset < <(placed "\${BASH_REMATCH[1]}" <<< "\${BASH_REMATCH[2]}")
    printf 'HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:$STORE/%s/%s\r\nContent-Length: 0\r\nConnection: close\r\n\r\n' "\$tag" "\$asset"
else
    printf 'HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'
fi
SITE
: > "$work/site.log"
socat "TCP-LISTEN:$SITE,bind=127.0.0.1,reuseaddr,fork" EXEC:"bash $work/site.sh" 2> "$work/socat.log" &
pids+=("$!")
for _ in {1..50}; do
    curl -s -o /dev/null "http://127.0.0.1:$STORE/" && curl -s -o /dev/null "http://127.0.0.1:$SITE/" && break
    sleep 0.1
done

publish() { env GNUPGHOME="$work/gnupg" SIGN_KEY="$KEY" KEEP_DAYS="${KEEP_DAYS:-36500}" KEEP_LEAST="${KEEP_LEAST:-5}" bash "$root/packaging/release/publish.sh" "$work/release/$1" "$work/store" 2>&1; }

# ── The machine ──────────────────────────────────────────────────────────────
# The system this runs on, with a layer in memory over it that takes every change.
m=$work/machine
mkdir -p "$work/memory" "$m"
mount -t tmpfs -o size=1g tmpfs "$work/memory" && mkdir "$work/memory"/{up,work} && chmod 755 "$work/memory/up" &&
    mount -t overlay -o "lowerdir=/,upperdir=$work/memory/up,workdir=$work/memory/work" overlay "$m" || stop "no overlay"
mount -t proc proc "$m/proc" && mount --rbind /dev "$m/dev" && mount -t tmpfs tmpfs "$m/run" && mount -t tmpfs tmpfs "$m/tmp" || stop "no machine"
on() { chroot "$m" /usr/bin/env -i HOME=/root PATH=/usr/bin TERM=dumb LC_ALL=C no_proxy=127.0.0.1 "$@"; }
# update [<argument>...]: shadow-update, with Enter at every question.
update() { on shadow-update --quiet "$@" 2>&1 < <(yes '' 2> /dev/null); }
# What is installed, and why.
installed() { on bash -c "pacman -Qe | sed 's/^/explicit /'; pacman -Qd | sed 's/^/dependency /'"; }
has() { on pacman -Q 2> /dev/null | grep -E "^($(IFS='|'; echo "$*")) " | paste -sd' '; }

rm -rf -- "$m"/var/lib/pacman/{local,sync} "$m/var/cache/pacman/pkg" "$m/etc/pacman.d/gnupg" "$m"/etc/pacman.d/hooks "$m/usr/share/libalpm/hooks" "$m/var/lib/shadowos" "$m/etc/shadowos"
mkdir -p "$m"/var/lib/pacman/{local,sync} "$m/var/cache/pacman/pkg" "$m/etc/shadowos/desktop" "$m/usr/share/libalpm/hooks"
rm -f -- "$m/var/log/pacman.log" "$m/usr/bin/arch-audit" "$m"/etc/pacman.d/shadowos-*
cp -a "$work/gnupg" "$m/etc/pacman.d/gnupg"
chmod 755 "$m/etc/pacman.d/gnupg"
chmod 700 "$work/gnupg"
rm -f -- "$m"/etc/pacman.d/gnupg/S.*
touch "$m/etc/shadowos/desktop/hyprland.lua"
# As Arch ships it, and as our image added to it before there were releases.
cat > "$m/etc/pacman.conf" << 'CONF'
# /etc/pacman.conf
[options]
HoldPkg     = pacman glibc
Architecture = auto
CheckSpace
ParallelDownloads = 5
SigLevel    = Required DatabaseOptional
LocalFileSigLevel = Optional

#[core-testing]
#Include = /etc/pacman.d/mirrorlist

[core]
Include = /etc/pacman.d/mirrorlist

#[extra-testing]
#Include = /etc/pacman.d/mirrorlist

[extra]
Include = /etc/pacman.d/mirrorlist

#[multilib]
#Include = /etc/pacman.d/mirrorlist

[shadowos]
SigLevel = Required DatabaseOptional
Include = /etc/pacman.d/shadowos-mirrorlist
CONF
echo "Server = http://127.0.0.1:$STORE/mirror/\$repo/os/\$arch" > "$m/etc/pacman.d/mirrorlist"
# Arch's mirror, and our own few packages beside it, as an older system updates from.
live=$work/store/mirror
pack "$live/core/os/x86_64" lib 1.5-1
pack "$live/core/os/x86_64" kernel 5.0-1
pack "$live/core/os/x86_64" going 1.0-1
pack "$live/core/os/x86_64" wanders 3.0-1
pack "$live/extra/os/x86_64" arch-extra 1.0-1
list "$live/core/os/x86_64" core
list "$live/extra/os/x86_64" extra
cp "$work/ours"/* "$work/store/shadowos/x86_64/"
list "$work/store/shadowos/x86_64" shadowos
cp "$sources"/* "$m/etc/pacman.d/"
on pacman -Sy --noconfirm --overwrite '*' lib kernel wanders shadowos-tools shadowos-mirrorlist > "$work/setup.log" 2>&1 &&
    on pacman -S --noconfirm --asdeps going >> "$work/setup.log" 2>&1 || stop "the machine has no packages" "$work/setup.log"
first_conf=$(cat "$m/etc/pacman.conf")

# ── Before there are releases ────────────────────────────────────────────────
echo "A system from before there were releases"
said=$(update); status=$?
check "is still updated from Arch while there is none" "$status $(on pacman-conf --repo-list | paste -sd' ')" "0 core extra shadowos"
check "and its settings are as they were" "$(cat "$m/etc/pacman.conf")" "$first_conf"
says "and undo says that there is nothing to go back to" "no release yet to go back from" "$(update --undo)"

said=$(publish 2026.01.10); status=$?
check "The first release is published" "$status" 0
(( status == 0 )) || printf '%s\n' "$said" | tail -n 20
said=$(update --check)
says "is told, when it only looks" "ShadowOS has releases of its own now" "$said"
check "and nothing is changed by that" "$(cat "$m/etc/pacman.conf")" "$first_conf"
mv "$m/etc/shadowos/desktop" "$m/etc/shadowos/elsewhere"
update > /dev/null
check "An Arch system with some of our packages stays with Arch" "$(on pacman-conf --repo-list | paste -sd' ')" "core extra shadowos"
mv "$m/etc/shadowos/elsewhere" "$m/etc/shadowos/desktop"
sed -i "/^\[core\]/a Server = http://127.0.0.1:$STORE/mirror/core/os/x86_64" "$m/etc/pacman.conf"
said=$(update)
says "One with mirrors of its owner's choosing is told what to change" "goes on updating from Arch" "$said"
check "and stays as it is" "$(on pacman-conf --repo-list | paste -sd' ')" "core extra shadowos"
printf '%s\n' "$first_conf" > "$m/etc/pacman.conf"

echo "Moving to the first release"
said=$(update); status=$?
check "goes through" "$status" 0
(( status == 0 )) || printf '%s\n' "$said" | tail -n 30
says "and says that it does" "From now on this system is updated from ShadowOS's own releases" "$said"
check "every package is the release's, also where Arch had a newer one" \
    "$(has lib kernel going wanders shadowos-release)" "going 1.0-1 kernel 5.0-1 lib 1.0-1 shadowos-release 2026.01.10-1 wanders 3.0-1"
check "the release comes before Arch's repositories, and ours is not there twice" "$(on pacman-conf --repo-list | paste -sd' ')" "shadowos-system core extra"
check "Arch's lists come from our server" "$(on pacman-conf --repo extra Server)" "http://127.0.0.1:$SITE/os/stable/x86_64"
check "only signed lists are taken" "$(for r in shadowos-system core extra; do on pacman-conf --repo "$r" SigLevel | grep -c '^DatabaseRequired$'; done | paste -sd' ')" "1 1 1"
check "multilib, for who switches it on, comes from there too" "$(sed -n '/^#\[multilib\]/{n;p}' "$m/etc/pacman.conf")" "#Include = /etc/pacman.d/shadowos-arch"
check "Arch's testing repositories, which are in no release, do not" "$(grep -A1 -- '-testing\]' "$m/etc/pacman.conf" | grep -c 'pacman.d/mirrorlist')" 2
check "what the settings were is kept" "$(cat "$m/etc/pacman.conf.before-releases")" "$first_conf"
says "and there is nothing left to update" "this system has every package of this release" "$(update)"
says "The first has none before it to go back to" "is the first release this system has had" "$(update --undo)"

echo "A program that somebody adds"
# Arch's mirror has moved on, and no longer has the version of that day.
rm -f -- "$live"/extra/os/x86_64/arch-extra-*
pack "$live/extra/os/x86_64" arch-extra 9.0-1
list "$live/extra/os/x86_64" extra
on pacman -S --noconfirm arch-extra > "$work/add.log" 2>&1
check "is the version that goes with the release, from the archive" "$(has arch-extra)" "arch-extra 1.0-1"
had=$(installed)

# ── On, and back ─────────────────────────────────────────────────────────────
echo "The second release"
publish 2026.01.11 > "$work/publish.log" || stop "the second release was not published" "$work/publish.log"
said=$(update --check)
says "is shown" "ShadowOS 2026.01.11" "$said"
says "beside the one this system has" "this system has 2026.01.10" "$said"
says "with what goes back to an older version" "Back to the version in this release" "$said"
check "and only shown" "$(installed)" "$had"
on shadow-update-count > "$work/count"
says "The bar counts what is waiting" '"class":["updates"]' "$(cat "$work/count")"
said=$(update); status=$?
check "is installed" "$status" 0
(( status == 0 )) || printf '%s\n' "$said" | tail -n 30
check "as a whole" "$(has lib kernel coming added wanders shadowos-release)" \
    "added 1.0-1 coming 1.0-1 kernel 5.1-1 lib 2.0-1 shadowos-release 2026.01.11-1 wanders 2.0-1"
check "what it replaced is gone" "$(has going)" ""
check "and the program somebody added goes with it" "$(has arch-extra)" "arch-extra 2.0-1"
says "It says how to get back" "shadow-update --undo goes back to 2026.01.10" "$said"
says "and so does shadowos-releases" "Before the last update it was 2026.01.10" "$(on shadowos-releases)"
newer=$(installed)

echo "Undo"
said=$(update --undo); status=$?
check "goes through" "$status" 0
(( status == 0 )) || printf '%s\n' "$said" | tail -n 30
check "and everything is as it was: versions, what had been replaced or added, and why each is there" "$(installed)" "$had"
says "It says what it does not bring back" "files, settings" "$said"
says "The system stays there" "This system stays at 2026.01.10" "$(update)"
check "with all it had" "$(installed)" "$had"
says "the bar says so" "You went back from ShadowOS 2026.01.11" "$(on shadow-update-count)"
says "A second undo has nothing on record" "What it had before that is not on record" "$(update --undo)"
check "and changes nothing" "$(installed)" "$had"
said=$(update --redo); status=$?
check "Redo takes the release after all" "$status $(installed)" "0 $newer"
update --undo > /dev/null
check "and undo works again" "$(installed)" "$had"

echo "The third release"
publish 2026.01.12 > "$work/publish.log" || stop "the third release was not published" "$work/publish.log"
says "A system that went back is told of it" "There is a newer release now, 2026.01.12" "$(update --check)"
check "and has not moved by looking" "$(installed)" "$had"
said=$(update)
check "It takes that one, without the one it left" "$(has lib kernel shadowos-release)" "kernel 5.2-1 lib 3.0-1 shadowos-release 2026.01.12-1"
check "from the newest on again" "$(grep -c '/os/stable/' "$m/etc/pacman.d/shadowos-system")" 1

# ── What is not to be believed ───────────────────────────────────────────────
echo "A server that somebody else got into"
now=$(installed)
cp -a "$work/store/os-releases" "$work/kept"
cp "$work/release/2026.01.10/shadowos-system.db" "$work/store/os-releases/stable.shadowos-system.db"
# It waits before it asks again. Not for so long here.
sed -i 's/sleep 45/sleep 1/' "$m/usr/bin/shadowos-releases"
said=$(update); status=$?
check "A list that our key did not sign is refused" "$(( status != 0 )) $(installed)" "1 $now"
for list in "$work"/store/os-releases/2026.01.11.*; do cp "$list" "${list/2026.01.11./stable.}"; done
said=$(update); status=$?
check "So is an older release that it did sign" "$(( status != 0 )) $(installed)" "1 $now"
says "and somebody is told why" "The server offers ShadowOS 2026.01.11, and this system has 2026.01.12" "$said"
rm -rf -- "$work/store/os-releases"
cp -a "$work/kept" "$work/store/os-releases"
publish 2026.01.13 > "$work/publish.log" || stop "the fourth release was not published" "$work/publish.log"
lib=$(find "$work/store" -name 'lib-4.0-1-any.pkg.tar.zst')
cp "$lib" "$work/lib"
printf 'x' >> "$lib"
said=$(update); status=$?
check "So is a package that was changed" "$(( status != 0 )) $(installed)" "1 $now"
cp "$work/lib" "$lib"
rm -f -- "$m"/var/cache/pacman/pkg/lib-4.0-1*
said=$(update)
check "With the right one there again the update goes through" "$(has lib shadowos-release)" "lib 4.0-1 shadowos-release 2026.01.13-1"

# ── The server's side ────────────────────────────────────────────────────────
echo "Publishing"
before=$(cd "$work/store" && find . -type f -exec sha256sum {} + | sort)
said=$(publish 2026.01.13)
says "A release that is out is not published again" "is published already" "$said"
said=$(publish 2026.01.11)
says "nor an older one" "is older than 2026.01.13" "$said"
release 2026.01.14 4.0-1 "lib 5.0-1" "kernel 5.2-1"
echo 'other contents' > "$work/tree.kernel/usr/share/releasetest/kernel"
rm -f -- "$work/packed"/kernel-5.2-1-*
pack "$work/release/2026.01.14" kernel 5.2-1
said=$(publish 2026.01.14)
says "nor other contents under the name of a published package" "not the same files: kernel-5.2-1-any.pkg.tar.zst" "$said"
check "and none of that changed anything" "$(cd "$work/store" && find . -type f -exec sha256sum {} + | sort)" "$before"
# A run that was stopped: some packages are there, one only in part, and no list.
release 2026.01.15 5.0-1 "lib 6.0-1" "extra-one 1.0-1"
half=$(. "$root/packaging/release/place.sh"; placed x <<< lib-6.0-1-any.pkg.tar.zst | cut -f2)
head -c 100 "$work/release/2026.01.15/lib-6.0-1-any.pkg.tar.zst" > "$work/store/$half/lib-6.0-1-any.pkg.tar.zst"
said=$(publish 2026.01.15); status=$?
check "One that was stopped halfway is finished by the next run" \
    "$status $(sha256sum < "$work/store/$half/lib-6.0-1-any.pkg.tar.zst")" "0 $(sha256sum < "$work/release/2026.01.15/lib-6.0-1-any.pkg.tar.zst")"
release 2026.01.16 5.0-1 "lib 6.0-1" "extra-one 1.1-1"
said=$(KEEP_DAYS=0 KEEP_LEAST=2 publish 2026.01.16); status=$?
check "Old releases are cleared away" "$status $(cd "$work/store/os-releases" && printf '%s ' *.shadowos-system.db)" \
    "0 2026.01.15.shadowos-system.db 2026.01.16.shadowos-system.db stable.shadowos-system.db "
check "with the packages that no other has" "$(find "$work/store" -path '*os-packages*' -name 'lib-*.zst' -printf '%f ')" "lib-6.0-1-any.pkg.tar.zst "
check "and not one that another needs" "$(find "$work/store" -path '*os-packages*' -name 'extra-one-*.zst' -printf '%f\n' | sort | paste -sd' ')" \
    "extra-one-1.0-1-any.pkg.tar.zst extra-one-1.1-1-any.pkg.tar.zst"
now=$(installed) lists=$(cat "$m/etc/pacman.d/shadowos-system")
said=$(update --undo); status=$?
says "A system that wants back to a release that is gone is told so" "could not be fetched" "$said"
check "and stays as it is" "$(( status != 0 )) $(installed) $(cat "$m/etc/pacman.d/shadowos-system")" "1 $now $lists"

# ── When a release is due ────────────────────────────────────────────────────
echo "When the next one is due"
mkdir -p "$work/look" "$work/out"
cp "$root/packaging/release/look.sh" "$root/packaging/release/urgent" "$work/look/"
# In place of assemble.sh --list: what a release made now would hold.
printf '#!/usr/bin/env bash\ncat "%s"\n' "$work/would" > "$work/look/assemble.sh"
today=$(date -u +%Y.%m.%d)
# last <name> <hours ago>: the newest release, with lib 1 and tor 1 in it.
last() {
    rm -rf -- "${work:?}/out" "${work:?}/tree/shadowos-release"
    mkdir -p "$work/out"
    MADE=$(( $(date +%s) - $2 * 3600 )) pack "$work/out" shadowos-release "$1-1"
    pack "$work/out" lib 1-1
    pack "$work/out" tor 1-1
    list "$work/out" stable.shadowos-system
}
would() { printf 'core\t%s\t%s\n' lib "$1" tor "$2" > "$work/would"; }
due() { bash "$work/look/look.sh" own "$work/out" 2> "$work/look.log" | grep ^release=; }
would 1-1 1-1
check "The first is, when there is none"                      "$(due)" "release=$today"
last 2026.01.10 30
check "None is, while nothing has changed"                    "$(due)" "release="
would 2-1 1-1
check "One is, a day after the last, when something has"      "$(due)" "release=$today"
last 2026.01.10 3
check "and not sooner"                                        "$(due)" "release="
check "unless it is asked for"                                "$(FORCE=1 due)" "release=$today"
would 1-1 2-1
check "What cannot wait makes one due at once"                "$(due)" "release=$today"
last "$today" 3
check "The second of a day is called that"                    "$(due)" "release=$today.2"
last "$today.2" 3
check "and the third"                                         "$(due)" "release=$today.3"
would 1-1 1-1
last 2026.01.10 80
check "After three days one is, for Arch's lists"             "$(due)" "release=$today"

# ── A package of our own that fell behind ────────────────────────────────────
echo
echo "The kernel is ours, and Arch has one of the same name:"
# shellcheck source=packaging/release/behind.sh
. "$root/packaging/release/behind.sh"
# archs <version> [<hours ago>]: what Arch has now, and since when.
archs() {
    rm -rf -- "${work:?}/archs"
    mkdir -p "$work/archs"
    MADE=$(( $(date +%s) - ${2:-24} * 3600 )) pack "$work/archs" kernel "$1"
    pack "$work/archs" lib 9-1
    list "$work/archs" extra
    behind "$work/of-ours/shadowos.db" "$work/archs/extra.db" | paste -sd' '
}
mkdir -p "$work/of-ours"
pack "$work/of-ours" kernel 7.3.11.hardened1.1-1
pack "$work/of-ours" ours-alone 1-1
list "$work/of-ours" shadowos
check "Ours is taken when it is made from the version Arch has" "$(archs 7.3.11.hardened1-2)" ""
check "and for half a day when Arch has a newer one"            "$(archs 7.3.12.hardened1-1 3)" ""
check "After that Arch's is"                                    "$(archs 7.3.13.hardened1-1 13)" "kernel"
without "$work/of-ours/shadowos.db" kernel
check "and ours is no longer in the list, with the rest as it was" \
    "$(bsdtar -xOf "$work/of-ours/shadowos.db" '*/desc' | sed -n '/^%NAME%$/{n;p}')" "ours-alone"

echo
if (( failed )); then
    echo "$failed of $total checks failed."
    exit 1
fi
echo "All $total checks passed."
