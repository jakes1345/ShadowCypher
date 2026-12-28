#!/bin/bash
# Checks a downloaded ShadowOS ISO against the signed SHA256SUMS published
# beside it.
#
# No ShadowOS ISO is published yet: you build it from source (INSTALL.md), and
# an ISO you built yourself has nothing to be checked against. This script is
# for when releases are published. SHADOWOS_RELEASE_BASE and
# SHADOWOS_RELEASE_KEY point it at where they will be.
set -e

RELEASE_BASE="${SHADOWOS_RELEASE_BASE:-https://shadowcypher.site/downloads}"
RELEASE_KEY="${SHADOWOS_RELEASE_KEY:-https://shadowcypher.site/shadowos_release.pub}"

no_release() {
    echo "✗ Couldn't download $1"
    echo "  No ShadowOS ISO has been published yet, so there is nothing to verify"
    echo "  against. Build the ISO from source instead: see INSTALL.md."
    exit 1
}

ISO_FILE="$1"

if [ -z "$ISO_FILE" ]; then
    echo "Usage: $0 <path-to-iso>"
    echo "Example: $0 shadowos-<version>-<date>-x86_64.iso"
    exit 1
fi

if [ ! -f "$ISO_FILE" ]; then
    echo "Error: File not found: $ISO_FILE"
    exit 1
fi

echo "🔐 ShadowOS Download Verification"
echo "=================================="
echo ""

# Download checksums and signatures
BASEDIR=$(dirname "$ISO_FILE")
FILENAME=$(basename "$ISO_FILE")

echo "Downloading checksums and signatures..."
curl -fsSL "$RELEASE_BASE/SHA256SUMS" -o "$BASEDIR/SHA256SUMS" || no_release "$RELEASE_BASE/SHA256SUMS"
curl -fsSL "$RELEASE_BASE/SHA256SUMS.sig" -o "$BASEDIR/SHA256SUMS.sig" || no_release "$RELEASE_BASE/SHA256SUMS.sig"

echo "Importing ShadowCypher release key..."
KEY="$(curl -fsSL "$RELEASE_KEY")" || no_release "$RELEASE_KEY"
echo "$KEY" | gpg --import --no-tty 2>/dev/null

echo ""
echo "Verifying GPG signature on checksums..."
if gpg --verify "$BASEDIR/SHA256SUMS.sig" "$BASEDIR/SHA256SUMS" 2>/dev/null; then
    echo "✓ GPG signature valid"
else
    echo "✗ GPG signature INVALID - download may be compromised"
    exit 1
fi

echo ""
echo "Verifying file integrity..."
cd "$BASEDIR"
if sha256sum -c SHA256SUMS --ignore-missing 2>/dev/null | grep "$FILENAME: OK"; then
    echo "✓ SHA256 checksum valid"
else
    echo "✗ SHA256 checksum INVALID - file is corrupted"
    exit 1
fi

echo ""
echo "✓ Download verified successfully!"
echo "Safe to write to USB and boot"
