#!/usr/bin/env bash
# torbrowser-test.sh: does shadow-torbrowser install the Tor Project's browser,
# and nothing else?
#
#   sudo tests/torbrowser-test.sh
#
# It is tried on the real thing, the release that is current today, since only
# the Tor Project can sign one. That is downloaded (some 150 MB), installed the
# way a person would, and then offered again in ways an attacker might: with a
# byte changed, signed by somebody else, with a second signature beside the
# good one, and as an old release in place of a newer one.
#
# The command under test is the image's own, with its two directories moved
# into one that is this test's. Nothing on the machine is changed.
#
# Needs root, the network, and: curl, gpg, jq, tar, xz.
set -uo pipefail
export LC_ALL=C

here=$(cd "$(dirname "$0")" && pwd)
root=$here/../profile/airootfs
[[ $EUID -eq 0 ]] || { echo "Run it as root: the command installs for everybody." >&2; exit 2; }
for tool in curl gpg jq tar xz; do
    command -v "$tool" > /dev/null || { echo "Missing: $tool" >&2; exit 2; }
done

work=$(mktemp -d "${TMPDIR:-/tmp}/torbrowser-test.XXXXXX")
trap 'rm -rf "${work:?}"' EXIT
sed -e "s|^INSTALL=.*|INSTALL=$work/opt|" \
    -e "s|^STATE=.*|STATE=$work/state|" \
    -e "s|^SIGNING_KEY=.*|SIGNING_KEY=$root/usr/share/shadowos/tor/torbrowser-signing-key.asc|" \
    "$root/usr/local/bin/shadow-torbrowser" > "$work/shadow-torbrowser"
chmod 755 "$work" "$work/shadow-torbrowser"
grep -q "^INSTALL=$work/opt\$" "$work/shadow-torbrowser" && grep -q "^STATE=$work/state\$" "$work/shadow-torbrowser" \
    || { echo "shadow-torbrowser does not name its directories the way this test expects." >&2; exit 2; }

failed=0 total=0
ok()  { total=$((total + 1)); printf '  ok    %s\n' "$1"; }
bad() { total=$((total + 1)); failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"; shift; (( $# )) && printf '          %s\n' "$@"; }
expect() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "got [$2], and should have got [$3]"; fi; }
run() { said=$("$work/shadow-torbrowser" "$@" 2>&1 < /dev/null | sed 's/\x1b\[[0-9;]*m//g'); rc=${PIPESTATUS[0]}; }
# went <what>: the last run did what it was asked to.
went() { if (( rc == 0 )); then ok "$1"; else bad "$1" "it ended with $rc:" "$(tail -n 5 <<< "$said")"; fi; }
installed() { jq -r .version "$work/opt/current/tor-browser/Browser/tbb_version.json" 2> /dev/null || echo none; }
# refused <what> <what it should say>: the last run installed nothing.
refused() {
    if (( rc != 0 )) && grep -q "$2" <<< "$said" && [[ $(installed) == "$before" ]]; then
        ok "$1"
    else
        bad "$1" "it ended with $rc, and $(installed) is installed (before: $before):" "$(tail -n 4 <<< "$said")"
    fi
}

echo "The release that is current today:"
release=$(curl -fsS --retry 5 --retry-delay 5 --max-time 60 https://aus1.torproject.org/torbrowser/update_3/release/download-linux-x86_64.json)
version=$(jq -r .version <<< "$release")
file=$work/tor-browser.tar.xz
if curl -fsS --retry 5 --retry-delay 5 -C - -o "$file" "$(jq -r .binary <<< "$release")" \
    && curl -fsS --retry 5 --retry-delay 5 -o "$file.asc" "$(jq -r .sig <<< "$release")"; then
    ok "Tor Browser $version is there to be downloaded ($(($(stat -c %s "$file") / 1000000)) MB)"
else
    bad "the Tor Project can be reached" "without its release there is nothing to test"
    exit 1
fi

echo "Installing it:"
# As if an earlier download had stopped half way.
mkdir -p "$work/state/download"
head -c $(($(stat -c %s "$file") / 2)) "$file" > "$work/state/download/tor-browser-linux-x86_64-$version.tar.xz"
run install
went "a download that stopped half way is carried on, checked and installed"
expect "what is installed is that release"                 "$(installed)" "$version"
expect "it says whose signature it found"                  "$(grep -c 'signed by the Tor Browser Developers' <<< "$said")" 1
expect "it belongs to root, and nobody else can write to it" \
    "$(find "$work/opt/$version" \( ! -user root -o ! -type l -perm /022 \) 2> /dev/null | wc -l)" 0
expect "the browser is told to leave updates to this command" "$([[ -e $work/opt/current/tor-browser/Browser/is-packaged-app ]] && echo yes)" yes
expect "the download is not kept"                          "$(find "$work/state/download" -type f 2> /dev/null | wc -l)" 0
run update
went "asked for an update, it asks the Tor Project"
expect "and says that this is the current release"         "$(grep -c "Tor Browser $version is the current release" <<< "$said")" 1
run remove
went "it can be removed"
expect "and is gone"                                       "$(installed) $([[ -e $work/opt ]] && echo there || echo gone)" "none gone"
# As if it had been stopped after the download and before the check.
mkdir -p "$work/state/download"
cp "$file" "$work/state/download/tor-browser-linux-x86_64-$version.tar.xz"
run install
went "a download that was complete already is used"

echo "What it must not install:"
before=$(installed)
copy=$work/offered.tar.xz
cp "$file" "$copy"
# One byte, in the middle of the archive.
middle=$(($(stat -c %s "$copy") / 2))
byte=$(od -An -tu1 -j "$middle" -N 1 "$copy")
printf '%b' "\\x$(printf '%02x' $((byte ^ 1)))" | dd of="$copy" bs=1 seek="$middle" conv=notrunc status=none
run install --from "$copy" "$file.asc"
refused "a file with one bit changed"                      'not a Tor Browser signed by the Tor Project'
run install --from "$file" "$work/not-there.asc"
refused "a file without a signature"                       'signature is needed'

# Somebody else, who gives their key the Tor Project's name.
mkdir -m 700 "$work/gpg"
stranger() { gpg --homedir "$work/gpg" --batch --quiet --pinentry-mode loopback --passphrase '' "$@" 2> /dev/null; }
stranger --quick-generate-key 'Tor Browser Developers (signing key) <torbrowser@torproject.org>' ed25519 sign never
stranger --armor --detach-sign --output "$work/stranger.asc" "$file"
gpgconf --homedir "$work/gpg" --kill all 2> /dev/null
expect "(a stranger's signature was made for this test)"   "$(grep -c 'BEGIN PGP SIGNATURE' "$work/stranger.asc" 2> /dev/null)" 1
run install --from "$file" "$work/stranger.asc"
refused "a file signed by somebody else under the same name" 'not a Tor Browser signed by the Tor Project'
# Both signatures in one file, so that one of them is good.
cat <(gpg --dearmor < "$file.asc") <(gpg --dearmor < "$work/stranger.asc") > "$work/both.sig" 2> /dev/null
run install --from "$file" "$work/both.sig"
refused "a file with the Tor Project's signature and another" 'not a Tor Browser signed by the Tor Project'

# An old release has a good signature. Here the installed one says it is newer.
sed -i "s/\"$version\"/\"999.0\"/" "$work/opt/current/tor-browser/Browser/tbb_version.json"
before=$(installed)
expect "(the installed one now calls itself 999.0)"        "$before" 999.0
run install --from "$file"
refused "an older release than the one installed"          'is installed and this is the older'

echo
if (( failed )); then
    echo "$failed of $total checks failed."
    exit 1
fi
echo "All $total checks passed."
