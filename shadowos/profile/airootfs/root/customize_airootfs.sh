#!/usr/bin/env bash
set -e -u

# ── Locale ────────────────────────────────────────────────────────────────────
sed -i 's/#\(en_US\.UTF-8\)/\1/' /etc/locale.gen
locale-gen
echo "LANG=en_US.UTF-8" > /etc/locale.conf

# ── Default shell ─────────────────────────────────────────────────────────────
chsh -s /usr/bin/zsh

# ── Core services ─────────────────────────────────────────────────────────────
systemctl enable NetworkManager.service
systemctl enable sddm.service
systemctl enable nftables.service
systemctl enable apparmor.service
systemctl enable systemd-timesyncd.service
systemctl enable bluetooth.service
systemctl enable shadowos-mac-randomize.service
systemctl disable sshd.service 2>/dev/null || true   # opt-in only — security OS
systemctl enable dnscrypt-proxy.service 2>/dev/null || true
systemctl disable tor.service 2>/dev/null || true
systemctl enable udisks2.service 2>/dev/null || true
systemctl enable power-profiles-daemon.service 2>/dev/null || true
systemctl enable auditd.service 2>/dev/null || true
# USBGuard is not started at boot: privacy and ghost mode start it and stop it.
# Running all the time it would block every stick plugged into a normal desktop.
systemctl disable usbguard.service 2>/dev/null || true
systemctl enable systemd-zram-setup@zram0.service 2>/dev/null || true
systemctl set-default graphical.target

# ── OS identity ───────────────────────────────────────────────────────────────
# /etc/os-release and /etc/lsb-release are files of the profile; mkarchiso adds
# the name and version of the image to the first.
echo "shadowos" > /etc/hostname

# ── The list of fonts ────────────────────────────────────────────────────────
# Made from nothing. pacman made one while it installed the packages, and a
# program that one of them runs can have asked for fonts when only the first was
# there. From fontconfig 2.19 that first list stays: the build gives every
# directory the same date (SOURCE_DATE_EPOCH), so to fontconfig none has changed
# since. The image then had 24 fonts of 742, and a box for every icon in the bar.
fc-cache -rs
if [[ $(fc-match --format "%{family}" "JetBrainsMono Nerd Font") != *"JetBrainsMono Nerd Font"* ]]; then
    echo "customize_airootfs: the font with the icons of the bar is not found" >&2
    exit 1
fi

# ── Plymouth theme ────────────────────────────────────────────────────────────
plymouth-set-default-theme -R shadowos 2>/dev/null \
    || plymouth-set-default-theme shadowos 2>/dev/null \
    || plymouth-set-default-theme bgrt 2>/dev/null \
    || true

# ── GRUB theme ────────────────────────────────────────────────────────────────
mkdir -p /etc/default
if [ -f /etc/default/grub ] && [ -f /boot/grub/themes/shadowos/theme.txt ]; then
    sed -i 's|^#\?GRUB_THEME=.*|GRUB_THEME="/boot/grub/themes/shadowos/theme.txt"|' /etc/default/grub
    grep -q '^GRUB_THEME=' /etc/default/grub \
        || echo 'GRUB_THEME="/boot/grub/themes/shadowos/theme.txt"' >> /etc/default/grub
fi

# ── Live user ─────────────────────────────────────────────────────────────────
useradd -m -G wheel,audio,video,storage,network -s /usr/bin/zsh shadow || true

# It has no password in the image, and nobody can use one to log in, until the
# live system starts and makes one up (shadowos-live-password.service).
passwd -l root
mkdir -p /etc/shadowos
chage -M 99999 -E -1 -I -1 shadow 2>/dev/null || true
echo "%wheel ALL=(ALL:ALL) ALL" > /etc/sudoers.d/wheel

# ── Populate home from skel ───────────────────────────────────────────────────
cp -rT /etc/skel /home/shadow/ || true
mkdir -p /home/shadow/.ssh
chmod 700 /home/shadow/.ssh
chmod 600 /home/shadow/.ssh/authorized_keys 2>/dev/null || true
chown -R shadow:shadow /home/shadow

# ── Hyprland session → shadowos-session-start ─────────────────────────────────
if [[ -f /usr/share/wayland-sessions/hyprland.desktop ]]; then
    sed -i 's|^Exec=.*|Exec=/usr/local/bin/shadowos-session-start|' \
        /usr/share/wayland-sessions/hyprland.desktop
fi

# ── Plymouth in mkinitcpio ────────────────────────────────────────────────────
if [ -f /etc/mkinitcpio.conf ] && ! grep -E '^HOOKS=.*plymouth' /etc/mkinitcpio.conf >/dev/null 2>&1; then
    sed -i 's/^HOOKS=(\(.*\)udev\(.*\))/HOOKS=(\1udev plymouth\2)/' /etc/mkinitcpio.conf
fi
mkinitcpio -P || true

# ── Where the system's packages come from ─────────────────────────────────────
# The image was made of one release: every package from the copy of it that the build
# made or was given. The system updates to the next release from ShadowOS's server, and
# programs people add come from Arch at the versions that release goes with. See
# shadowos-releases. Its lists are signed with the key in shadowos-keyring, which pacman
# trusts once the installer has made pacman's keyring (pacman-key --populate). An image
# that cannot update itself is not built.
/usr/local/bin/shadowos-releases adopt --new

# ── Tor Browser ──────────────────────────────────────────────────────────────
# build.sh has put the download here. It is installed the way a person would, by
# the command that checks the Tor Project's signature, and an image without it is
# not built.
shadow-torbrowser install --from /root/tor-browser/tor-browser.tar.xz
rm -rf /root/tor-browser /var/lib/shadowos/torbrowser

# ── The mode it starts in ─────────────────────────────────────────────────────
# None is on record. An installed system reads that as normal. A live one starts
# closed (live_start in shadow-mode): nothing leaves before somebody has said how.
/etc/shadowos/modes/normal/apply.sh 2>/dev/null || true
mkdir -p /var/lib/shadowos
rm -f /var/lib/shadowos/current-mode

# ── Live ISO marker ───────────────────────────────────────────────────────────
mkdir -p /etc/shadowos
date -Iseconds > /etc/shadowos/live-iso

# ── Branding ─────────────────────────────────────────────────────────────────
sed -i 's/Arch Linux/ShadowOS/g' /etc/issue || true
echo "ShadowOS \\r (\\l)" > /etc/issue

# ── MOTD ─────────────────────────────────────────────────────────────────────
cat > /etc/motd <<MOTD

  ShadowOS 3.0.0 — LIVE SESSION
  ─────────────────────────────────────────────
   User: shadow   Password: new at every start, in /etc/shadowos/live-password
   SSH: key-only (add pubkey → ~/.ssh/authorized_keys)

  Quick reference:
   shadow-mode <name>    switch mode: normal | privacy | ghost | dev | gaming
   shadow-help-me [min]  SSH over Tor .onion for remote access
   shadow-leak-test      what this machine gives away about you, measured now
   shadow-update         update packages (respects current mode)
   shadowos-diag         bundle system logs for debugging
   shadowos-install      install ShadowOS to disk

MOTD
