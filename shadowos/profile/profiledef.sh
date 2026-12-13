#!/usr/bin/env bash
# shellcheck disable=SC2034

iso_name="shadowos"
iso_label="SHADOWOS_$(date +%Y%m)"
iso_publisher="ShadowCypher <https://shadowcypher.site>"
iso_application="ShadowOS Live/Install Medium"
iso_version="3.0.0-$(date +%Y.%m.%d)"
install_dir="shadowos"
buildmodes=('iso')
bootmodes=('bios.syslinux' 'uefi.grub')
arch="x86_64"
pacman_conf="pacman.conf"
airootfs_image_type="squashfs"
airootfs_image_tool_options=('-comp' 'zstd' '-Xcompression-level' '3' '-b' '1M')
# mkarchiso copies airootfs without file modes: every file arrives as 644 unless
# it is named here. A script that is missing from this list is on the ISO as a
# text file, and whatever starts it fails. validate.sh checks the list.
# The files ShadowOS's packages install (shadowos-tools has the scripts) do not
# come this way: build.sh leaves them out of what mkarchiso copies, with
# their entries here, and the package sets their mode. See stage-profile.sh.
file_permissions=(
  ["/etc/shadow"]="0:0:0400"
  ["/root"]="0:0:0700"
  ["/root/customize_airootfs.sh"]="0:0:0755"
  ["/etc/skel/.ssh"]="0:0:0700"
  # USBGuard does not start while anyone but root can read these two.
  ["/etc/usbguard/usbguard-daemon.conf"]="0:0:0600"
  ["/etc/usbguard/rules.conf"]="0:0:0600"
  # Core scripts
  ["/usr/local/bin/shadow-stream"]="0:0:0755"
  ["/usr/local/bin/shadow-wipe"]="0:0:0755"
  ["/usr/local/bin/shadow-mode"]="0:0:0755"
  ["/usr/local/bin/shadow-mode-bar"]="0:0:0755"
  ["/usr/local/bin/shadow-term"]="0:0:0755"
  ["/usr/local/bin/shadow-power-menu"]="0:0:0755"
  ["/usr/local/bin/shadow-bios"]="0:0:0755"
  ["/usr/local/bin/shadow-score"]="0:0:0755"
  ["/usr/local/bin/shadow-ai-overlay"]="0:0:0755"
  ["/usr/local/bin/shadow-help-me"]="0:0:0755"
  ["/usr/local/bin/shadow-help-me-stop"]="0:0:0755"
  ["/usr/local/bin/shadow-leak-test"]="0:0:0755"
  ["/usr/local/bin/shadow-play"]="0:0:0755"
  ["/usr/local/bin/shadow-settings"]="0:0:0755"
  ["/usr/local/bin/shadow-update"]="0:0:0755"
  ["/usr/local/bin/shadow-update-count"]="0:0:0755"
  ["/usr/local/bin/shadow-torbrowser"]="0:0:0755"
  ["/usr/local/bin/shadow-bridges"]="0:0:0755"
  ["/usr/local/bin/shadow-vpn"]="0:0:0755"
  # ShadowOS system scripts
  ["/usr/local/bin/shadowos-firstboot"]="0:0:0755"
  ["/usr/local/bin/shadowos-session-start"]="0:0:0755"
  ["/usr/local/bin/shadowos-install"]="0:0:0755"
  ["/usr/local/bin/shadowos-install-to-disk"]="0:0:0755"
  ["/usr/local/bin/shadowos-welcome"]="0:0:0755"
  ["/usr/local/bin/shadowos-tour"]="0:0:0755"
  ["/usr/local/bin/shadowos-secureboot"]="0:0:0755"
  ["/usr/local/bin/shadowos-ai-setup"]="0:0:0755"
  ["/usr/local/bin/shadowos-diag"]="0:0:0755"
  ["/usr/local/bin/shadowos-update-gui"]="0:0:0755"
  ["/usr/local/bin/shadowos-vpn-killswitch"]="0:0:0755"
  ["/usr/local/bin/shadowos-tor-first-stream"]="0:0:0755"
  ["/usr/local/bin/shadowos-mac-randomize"]="0:0:0755"
  ["/usr/local/bin/shadowos-theme-apply"]="0:0:0755"
  ["/usr/local/bin/shadowcypher-autostart"]="0:0:0755"
  ["/usr/local/bin/shadowos-ramwipe"]="0:0:0755"
  ["/usr/local/bin/shadowos-bar"]="0:0:0755"
  ["/usr/local/bin/shadowos-wallpaper"]="0:0:0755"
  ["/usr/local/bin/shadowos-installer"]="0:0:0755"
  # Modes — normal, privacy, ghost, dev, gaming
  ["/etc/shadowos/modes/normal/apply.sh"]="0:0:0755"
  ["/etc/shadowos/modes/normal/revert.sh"]="0:0:0755"
  ["/etc/shadowos/modes/privacy/apply.sh"]="0:0:0755"
  ["/etc/shadowos/modes/privacy/revert.sh"]="0:0:0755"
  ["/etc/shadowos/modes/ghost/apply.sh"]="0:0:0755"
  ["/etc/shadowos/modes/ghost/revert.sh"]="0:0:0755"
  ["/etc/shadowos/modes/dev/apply.sh"]="0:0:0755"
  ["/etc/shadowos/modes/dev/revert.sh"]="0:0:0755"
  ["/etc/shadowos/modes/gaming/apply.sh"]="0:0:0755"
  ["/etc/shadowos/modes/gaming/revert.sh"]="0:0:0755"
  ["/etc/shadowos/modes/_network_open.sh"]="0:0:0755"
)
