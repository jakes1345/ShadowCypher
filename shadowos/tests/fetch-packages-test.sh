#!/usr/bin/env bash
# Does the ISO build get its packages when a mirror drops a connection?
#
#   sudo shadowos/tests/fetch-packages-test.sh
#
# The image is some 780 packages, and mkarchiso installs them in one pacman
# transaction. A mirror that closed one connection among the 1500 that takes
# ended the build: pacman asks for a package's signature once, and gives the
# transaction up when that request fails. build.sh therefore runs
# fetch-packages.sh first, which fetches the packages into pacman's cache and
# tries again when a download fails.
#
# This makes a small signed repository of its own and serves it on 127.0.0.1
# through a door that closes the connections it is told to. pacman reads it
# with the downloader settings of profile/pacman.conf, as the build does:
#
#   - with nothing dropped pacman fetches the packages, and with one signature
#     dropped it gives up, which is what ended the build;
#   - fetch-packages.sh gets every package and signature through a dropped
#     signature and a dropped package, and no later try fetches again what an
#     earlier one got;
#   - an install from the same repository then downloads no package, which is
#     what mkarchiso does next;
#   - with the mirror gone for good it stops after the tries it was given, and
#     says it failed;
#   - a mistake that is not a failed download, here a package that does not
#     exist, ends it at once and is not tried again.
#
# Nothing on the machine running the test is touched outside a temporary
# directory and two ports on 127.0.0.1: the test has its own package cache,
# its own keyring and its own root to install into.
#
# Needs root, and: pacman, pacman-key, repo-add, gpg, bsdtar, zstd, curl, socat,
# darkhttpd, flock.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FETCH=$here/../fetch-packages.sh
REAL_CONF=$here/../profile/pacman.conf
BACK=${FETCH_TEST_PORT:-8461}      # the repository itself
FRONT=$((BACK + 1))                # the door pacman is sent to

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo $0" >&2; exit 2; }
for tool in pacman pacman-key repo-add gpg bsdtar zstd curl socat darkhttpd flock; do
    command -v "$tool" > /dev/null || { echo "Missing: $tool" >&2; exit 2; }
done

# The test talks to 127.0.0.1 only, and not through a proxy.
export no_proxy=localhost,127.0.0.1 NO_PROXY=localhost,127.0.0.1

work="$(mktemp -d)"
pids=()

cleanup() {
    local pid
    for pid in "${pids[@]}"; do kill "$pid" 2> /dev/null; done
    gpgconf --homedir "$work/gnupg" --kill all 2> /dev/null
    rm -rf "$work"
}
trap cleanup EXIT

failed=0 total=0
ok()    { total=$((total + 1)); printf '  ok    %s\n' "$1"; }
bad()   { total=$((total + 1)); failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"; shift; (( $# )) && printf '          %s\n' "$@"; }
check() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "got [$2], and should have got [$3]"; fi; }
# last <file>: the end of what a command said, for a check that failed.
last()  { tail -n 6 "$1" | cut -c1-200; }

# ── A signed repository of three packages ───────────────────────────────────
mkdir -p "$work/repo" "$work/pkg" "$work/profile"
# A keyring of the test's own, set up the way pacman's is, with one key in it
# that pacman is told to trust: the one the test signs its packages with.
pacman-key --gpgdir "$work/gnupg" --init > "$work/gpg.log" 2>&1
gpg --homedir "$work/gnupg" --batch --quiet --passphrase '' \
    --quick-generate-key 'ShadowOS download test' ed25519 sign never 2>> "$work/gpg.log"
KEY=$(gpg --homedir "$work/gnupg" --batch --with-colons --list-keys 'ShadowOS download test' 2> /dev/null | awk -F: '$1 == "fpr" { print $10; exit }')
[[ -n $KEY ]] && pacman-key --gpgdir "$work/gnupg" --lsign-key "$KEY" >> "$work/gpg.log" 2>&1 \
    || { echo "The test could not make a keyring with a signing key in it:" >&2; cat "$work/gpg.log" >&2; exit 2; }

# make_package <name> [<a package it needs>]
make_package() {
    local name=$1 tree=$work/pkg/$1 file=$work/repo/$1-1-1-any.pkg.tar.zst
    mkdir -p "$tree/usr/share/fetchtest"
    echo "$name" > "$tree/usr/share/fetchtest/$name"
    {
        echo "pkgname = $name"
        echo "pkgbase = $name"
        echo "pkgver = 1-1"
        echo "pkgdesc = A package of the ShadowOS download test"
        echo "url = https://shadowcypher.site"
        echo "builddate = 1700000000"
        echo "packager = ShadowOS download test"
        echo "size = 16"
        echo "arch = any"
        [[ -n ${2:-} ]] && echo "depend = $2"
    } > "$tree/.PKGINFO"
    bsdtar -C "$tree" -cf - .PKGINFO usr | zstd -q > "$file"
    gpg --homedir "$work/gnupg" --batch --quiet --local-user "$KEY" --detach-sign "$file" 2>> "$work/gpg.log"
}
A=fetchtest-a B=fetchtest-b C=fetchtest-c
make_package "$A"
make_package "$B"
make_package "$C" "$B"
repo-add -q "$work/repo/fetchtest.db.tar.gz" "$work/repo/"*.pkg.tar.zst > "$work/repo-add.log" 2>&1 \
    || { echo "The test could not make its repository:" >&2; cat "$work/repo-add.log" >&2; exit 2; }
# The package list as a real file, not the link repo-add leaves.
cp --remove-destination "$work/repo/fetchtest.db.tar.gz" "$work/repo/fetchtest.db"
pkg() { echo "/$1-1-1-any.pkg.tar.zst"; }      # a package's path on the mirror
sig() { echo "/$1-1-1-any.pkg.tar.zst.sig"; }  # and its signature's

# The image's list names two of the three; the third comes in because one of
# them needs it, as most of the real image's packages do.
printf '%s\n' '# What the test image is made of' "$A" '' "$C" > "$work/profile/packages.x86_64"

# pacman.conf downloads the way the profile's does: its downloader settings
# are taken from it as they are.
{
    echo "[options]"
    echo "Architecture = auto"
    echo "SigLevel = Required DatabaseOptional"
    grep -E '^[[:blank:]]*(XferCommand|ParallelDownloads|DisableDownloadTimeout|DownloadUser)[[:blank:]]*(=|$)' "$REAL_CONF"
    echo "CacheDir = $work/cache/"
    echo "GPGDir = $work/gnupg/"
    echo
    echo "[fetchtest]"
    echo "Server = http://127.0.0.1:$FRONT"
} > "$work/profile/pacman.conf"

# ── The mirror, and the door in front of it ────────────────────────────────
darkhttpd "$work/repo" --addr 127.0.0.1 --port "$BACK" --no-listing --log "$work/served.log" > "$work/darkhttpd.log" 2>&1 &
pids+=("$!")

# One connection through the door carries one request. A request whose path
# is in the file "drop" has its connection closed with no answer, once: its
# line is taken off the list. While the file "down" is there, every
# connection is closed. Whatever was closed is written to "dropped".
cat > "$work/door.sh" << DOOR
#!/usr/bin/env bash
IFS= read -r request || exit 0
request=\${request%\$'\r'}
path=\${request#* }
path=\${path%% *}
exec 9> "$work/door.lock"
flock 9
if [[ -e "$work/down" ]] || grep -qxF -- "\$path" "$work/drop" 2> /dev/null; then
    grep -vxF -- "\$path" "$work/drop" > "$work/drop.new" 2> /dev/null
    mv "$work/drop.new" "$work/drop"
    echo "\$path" >> "$work/dropped"
    exit 0
fi
flock -u 9
exec 3<> /dev/tcp/127.0.0.1/$BACK || exit 0
{ printf '%s\r\nConnection: close\r\n' "\$request"; cat; } <&0 >&3 &
rest=\$!
cat <&3
kill "\$rest" 2> /dev/null
DOOR
socat "TCP4-LISTEN:$FRONT,bind=127.0.0.1,reuseaddr,fork" "EXEC:bash $work/door.sh" > "$work/socat.log" 2>&1 &
pids+=("$!")

up=no
for _ in $(seq 50); do
    if [[ $(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$FRONT/fetchtest.db") == 200 ]]; then up=yes; break; fi
    sleep 0.2
done
[[ $up == yes ]] || { echo "The test's mirror did not come up on 127.0.0.1:$BACK and :$FRONT:" >&2; cat "$work/darkhttpd.log" "$work/socat.log" >&2; exit 2; }

# fresh: an empty cache, nothing to drop, and nothing counted yet.
fresh() {
    rm -rf "$work/cache" "$work/drop" "$work/dropped" "$work/down"
    mkdir -p "$work/cache"
    : > "$work/drop"; : > "$work/dropped"; : > "$work/served.log"
}
# in_cache: how many of the three packages and their three signatures are there.
in_cache() {
    local name count=0
    for name in "$A" "$B" "$C"; do
        [[ -s $work/cache/$name-1-1-any.pkg.tar.zst ]] && count=$((count + 1))
        [[ -s $work/cache/$name-1-1-any.pkg.tar.zst.sig ]] && count=$((count + 1))
    done
    echo "$count"
}
# served <path>: how many times the mirror handed that file out in full.
served() { awk -v path="$1" '$6 == "\"GET" && $7 == path && $9 == 200 { n++ } END { print n + 0 }' "$work/served.log"; }
# plain_pacman <root> <operation>: pacman on the test's repository, from an
# empty root, the way mkarchiso runs it.
plain_pacman() {
    mkdir -p "$1/var/lib/pacman" "$1/var/log"
    pacman --root "$1" --dbpath "$1/var/lib/pacman" --config "$work/profile/pacman.conf" --noconfirm "$2" "$A" "$C"
}

echo "pacman on its own, as mkarchiso runs it:"
fresh
plain_pacman "$work/root1" -Syw > "$work/plain.log" 2>&1
status=$?
if [[ $status == 0 && $(in_cache) == 6 ]]; then
    ok "with nothing dropped it fetches the three packages and their signatures"
else
    bad "with nothing dropped it fetches the three packages and their signatures" \
        "pacman ended with $status and $(in_cache) of 6 files are in the cache. It said:" "$(last "$work/plain.log")"
fi

fresh
sig "$A" > "$work/drop"
plain_pacman "$work/root2" -Syw > "$work/plain-dropped.log" 2>&1
status=$?
if [[ $status != 0 && $(< "$work/dropped") == "$(sig "$A")" ]]; then
    ok "with one signature dropped it gives up: what ended the build"
else
    bad "with one signature dropped it gives up: what ended the build" \
        "pacman ended with $status, and the door closed [$(paste -sd' ' "$work/dropped")]. It said:" "$(last "$work/plain-dropped.log")"
fi

echo
echo "fetch-packages.sh, with a signature and a package dropped:"
fresh
{ sig "$A"; pkg "$B"; } > "$work/drop"
FETCH_TRIES=5 FETCH_WAIT=1 bash "$FETCH" "$work/profile" > "$work/fetch.log" 2>&1
status=$?
check "it ends well" "$status" 0
(( status )) && printf '          %s\n' "It said:" "$(last "$work/fetch.log")"
check "the door did close both connections" "$(sort "$work/dropped" | paste -sd' ')" "$( { sig "$A"; pkg "$B"; } | sort | paste -sd' ')"
if grep -q 'try 2 of 5' "$work/fetch.log"; then
    ok "it took more than one try"
else
    bad "it took more than one try" "It said:" "$(last "$work/fetch.log")"
fi
check "every package and every signature is in the cache" "$(in_cache)" 6
# The package whose signature was dropped is fetched again with its
# signature; that is pacman's own rule. Nothing else is fetched twice.
check "no later try fetched again what an earlier one got" \
      "$(served "$(pkg "$A")") $(served "$(pkg "$B")") $(served "$(pkg "$C")")" "2 1 1"

echo
echo "the install that follows, as mkarchiso does it:"
: > "$work/served.log"
plain_pacman "$work/image" -Sy > "$work/install.log" 2>&1
status=$?
if [[ $status == 0 && -s $work/image/usr/share/fetchtest/$A && -s $work/image/usr/share/fetchtest/$B && -s $work/image/usr/share/fetchtest/$C ]]; then
    ok "the three packages are installed into an empty root"
else
    bad "the three packages are installed into an empty root" "pacman ended with $status. It said:" "$(last "$work/install.log")"
fi
check "and no package or signature was downloaded for it" "$(grep -c 'pkg\.tar' "$work/served.log")" 0
if grep -q '/fetchtest\.db ' "$work/served.log"; then
    ok "only the package list was"
else
    bad "only the package list was" "The mirror was asked for:" "$(awk '{ print $7 }' "$work/served.log" | paste -sd' ')"
fi

echo
echo "fetch-packages.sh, with the mirror gone for good:"
fresh
touch "$work/down"
FETCH_TRIES=3 FETCH_WAIT=1 bash "$FETCH" "$work/profile" > "$work/fetch-down.log" 2>&1
status=$?
check "it ends with a failure" "$status" 1
if grep -q 'try 3 of 3' "$work/fetch-down.log" && ! grep -q 'try 4' "$work/fetch-down.log" \
   && grep -q 'could not be fetched in 3 tries' "$work/fetch-down.log"; then
    ok "after the three tries it was given, and says so"
else
    bad "after the three tries it was given, and says so" "It said:" "$(last "$work/fetch-down.log")"
fi
check "and nothing is left half fetched in the cache" "$(in_cache)" 0

echo
echo "fetch-packages.sh, with a package in the list that does not exist:"
fresh
mkdir -p "$work/mistake"
cp "$work/profile/pacman.conf" "$work/mistake/pacman.conf"
printf '%s\n' "$A" fetchtest-nothing > "$work/mistake/packages.x86_64"
FETCH_TRIES=3 FETCH_WAIT=1 bash "$FETCH" "$work/mistake" > "$work/fetch-mistake.log" 2>&1
status=$?
check "it ends with a failure" "$status" 1
if grep -q 'target not found: fetchtest-nothing' "$work/fetch-mistake.log" && ! grep -q 'try 2 of' "$work/fetch-mistake.log"; then
    ok "at once, with what pacman said: only a failed download is tried again"
else
    bad "at once, with what pacman said: only a failed download is tried again" "It said:" "$(last "$work/fetch-mistake.log")"
fi

echo
if (( failed )); then
    echo "$failed of $total checks failed."
    exit 1
fi
echo "All $total checks passed."
