#!/usr/bin/env bash
# Put BlackArch's package signing keys into pacman's keyring, so the build can
# require signatures on the two packages the image takes from that repository
# (Calamares and secure-delete).
#
# This does what BlackArch's own strap.sh does to trust its keyring, and no
# more: download the keyring package, check its signature against the
# fingerprints below, and only then hand the keys to pacman. It does not add
# the repository to the build machine or install anything else. Run it with
# --remove to take the keys out again.
set -euo pipefail

# Keep in sync with KEYRING_SIGNERS in https://blackarch.org/strap.sh
KEYRING_SIGNERS='
8F9A9793CB8591147C2EC70566E0CDBD1E01F333
A0917C4147A37007CB54C1CFD295AA940EFDDF62
4345771566D76038C7FEB43863EC0ADBEA87E4E3
F9A6E68A711354D84A9B91637533BAFE69A25079
'
REPO="https://blackarch.org/blackarch/blackarch/os/x86_64"
KEYRINGS=/usr/share/pacman/keyrings

# --remove: take the BlackArch keys back out of pacman's keyring. build.sh
# calls this after the build when the keys were not there before it started,
# so building an image does not leave the build machine trusting BlackArch.
if [[ "${1:-}" == "--remove" ]]; then
  if [[ -f "$KEYRINGS/blackarch.gpg" ]]; then
    gpg --show-keys --with-colons "$KEYRINGS/blackarch.gpg" 2>/dev/null \
      | awk -F: '$1 == "pub" { want = 1; next } want && $1 == "fpr" { print $10; want = 0 }' \
      | while read -r fpr; do pacman-key --delete "$fpr" >/dev/null 2>&1 || true; done
    rm -f "$KEYRINGS"/blackarch.gpg "$KEYRINGS"/blackarch-trusted "$KEYRINGS"/blackarch-revoked
    echo ">> BlackArch keys removed from the build machine"
  fi
  exit 0
fi

if pacman-key --list-keys 4345771566D76038C7FEB43863EC0ADBEA87E4E3 >/dev/null 2>&1; then
  echo ">> BlackArch keyring already present"
  exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"

curl -fsSL --retry 3 -O "$REPO/blackarch.db"
pkg="$(bsdtar -xOf blackarch.db 'blackarch-keyring-*/desc' | awk '/^%FILENAME%$/ { getline; print; exit }')"
[[ -n "$pkg" ]] || { echo "blackarch-keyring is not in the repository database" >&2; exit 1; }
curl -fsSL --retry 3 -O "$REPO/$pkg"
curl -fsSL --retry 3 -O "$REPO/$pkg.sig"

# A throwaway GnuPG home, so root's own keyring is left alone.
export GNUPGHOME="$tmp/gnupg"
mkdir -m 700 "$GNUPGHOME"
for fpr in $KEYRING_SIGNERS; do
  # HTTPS, because keyserver UDP hangs inside containers.
  curl -fsSL --max-time 30 \
    "https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x${fpr}&options=mr" \
    | gpg --import >/dev/null 2>&1 || true
done
status="$(gpg --status-fd 1 --verify "$pkg.sig" "$pkg" 2>/dev/null || true)"
signer="$(printf '%s\n' "$status" | awk '$2 == "VALIDSIG" { print $NF }')"
# A valid signature is not enough: the key must be current and unrevoked.
if ! printf '%s\n' "$status" | grep -q '^\[GNUPG:\] GOODSIG ' \
   || printf '%s\n' "$status" | grep -Eq '^\[GNUPG:\] (REVKEYSIG|EXPKEYSIG|EXPSIG|KEYREVOKED|BADSIG|ERRSIG) '; then
  signer=""
fi
gpgconf --kill all || true
unset GNUPGHOME

trusted=false
for fpr in $KEYRING_SIGNERS; do
  [[ -n "$signer" && "$fpr" == "$signer" ]] && trusted=true
done
if [[ "$trusted" != true ]]; then
  echo "BlackArch keyring is not signed by a trusted key (signer: ${signer:-none})" >&2
  exit 1
fi
echo ">> BlackArch keyring signed by $signer"

mkdir pkg
bsdtar -xf "$pkg" -C pkg usr/share/pacman/keyrings
cp pkg/usr/share/pacman/keyrings/* "$KEYRINGS"/
pacman-key --populate blackarch
