# shellcheck shell=bash
# Sourced. make_keyring <directory>: a keyring for pacman that trusts Arch's
# packagers and the key ShadowOS's packages are signed with, and nobody else. The
# keyring of the machine this runs on is neither used nor changed.
make_keyring() {
    local dir=$1 keys fpr
    keys=$(cd "$(dirname "${BASH_SOURCE[0]}")/../arch/shadowos-keyring" && pwd)
    fpr=$(head -n 1 "$keys/shadowos-trusted" | cut -d: -f1)
    install -d -m 755 "$dir"
    {
        pacman-key --gpgdir "$dir" --init &&
        pacman-key --gpgdir "$dir" --populate archlinux &&
        pacman-key --gpgdir "$dir" --add "$keys/shadowos.gpg" &&
        pacman-key --gpgdir "$dir" --lsign-key "$fpr"
    } > "$dir.log" 2>&1 || { tail -n 5 "$dir.log" >&2; return 1; }
}
