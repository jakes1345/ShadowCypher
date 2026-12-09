# ShadowOS

An Arch-based live ISO built with archiso. It boots into Hyprland with the ShadowCypher desktop app installed, and it can be installed to disk with Calamares. The goal is a small, privacy-focused daily driver with a curated set of network-monitoring and hardening tools. Anything else can be installed from the Arch repositories, and from Chaotic-AUR once the first-boot setup has added it.

**Status: in development.** ShadowOS isn't ready for daily use yet. Expect things here to change as it comes together.

## What's in the image

The full list is in `profile/packages.x86_64` (about 170 packages).

| Area | What ships |
|---|---|
| Kernel | `linux-hardened` (default boot entry) and `linux` (fallback entry), sysctl hardening in `etc/sysctl.d/99-shadowos.conf` |
| Boot | GRUB for UEFI and syslinux for BIOS, both themed, with a Plymouth splash |
| Desktop | Hyprland, SDDM, Waybar, Wofi, Mako, Hyprlock, Hypridle, Hyprpaper |
| Terminal and shell | Ghostty and Foot, Zsh with Starship |
| Privacy and security | nftables (inbound dropped by default), AppArmor, Tor and torsocks, dnscrypt-proxy, macchanger, firejail, USBGuard, fail2ban, rkhunter, Lynis, KeePassXC, VeraCrypt |
| Network tools | nmap, Wireshark, tcpdump, OpenBSD netcat, proxychains-ng, WireGuard, OpenVPN |
| ShadowCypher | `/usr/bin/shadowcypher`, its daemon and `shadowcypher-runtime`, plus the Ghost mode root helper, built from `shadowcypher-qt/` during the ISO build |
| Dev | git, neovim, tmux, ripgrep, fd, fzf, jq, base-devel |
| Browser and AI | LibreWolf, Ollama (no models until `shadowos-ai-setup`) |
| Other | Flatpak with Flathub added, PipeWire, Bluetooth, zram |
| Installer | Calamares, started with `shadowos-install`, and archinstall |

LibreWolf is the browser. Ollama is installed but holds no models until you run `shadowos-ai-setup`, which downloads three (deepseek-r1:8b, qwen2.5-coder:7b and mistral:7b, about 14 GB). archinstall is there for the Qt6 installer in `installer/` (`shadowos-installer`), but the installer's archinstall config has not been checked against a current archinstall release.

## Privacy defaults

- Every package repository must be signed, and the build stops on an unsigned package. Two packages come from BlackArch (Calamares and secure-delete); the installed system does not have that repository enabled.
- NetworkManager does not run its connectivity check, so joining a network contacts nothing on its own. It does not send the hostname to DHCP servers and uses temporary IPv6 addresses.
- DNS goes through dnscrypt-proxy to resolvers that publish a no-logging policy and do not filter (Quad9 unfiltered and Mullvad).
- MAC addresses are randomized at boot.
- Bluetooth is off until you turn it on. SSH is off.

## Layout

```
shadowos/
├── profile/                              archiso profile
│   ├── packages.x86_64                   package list
│   ├── pacman.conf                       core, extra, multilib, blackarch, chaotic-aur (signatures required)
│   ├── profiledef.sh                     ISO name, boot modes, file permissions
│   ├── airootfs/                         copied into the live root filesystem
│   │   ├── etc/skel/.config/             default dotfiles (hypr, waybar, wofi, mako, foot, ghostty, ...)
│   │   ├── etc/shadowos/modes/           apply/revert scripts for each mode
│   │   ├── etc/sysctl.d/99-shadowos.conf kernel hardening
│   │   ├── etc/systemd/system/           MAC randomizer, first boot, VPN kill-switch units
│   │   ├── usr/local/bin/                shadow-mode, shadow-update, shadow-help-me, shadowos-* scripts
│   │   ├── usr/share/backgrounds/        12 wallpapers in 1080p and 4K, 3 login variants
│   │   ├── usr/share/plymouth/themes/    boot splash
│   │   ├── usr/share/sddm/themes/        login screen
│   │   ├── usr/share/grub/themes/        boot menu theme
│   │   └── root/customize_airootfs.sh    runs inside the image during the build
│   ├── grub/grub.cfg                     live GRUB menu
│   └── syslinux/                         BIOS boot
├── installer/                            Qt6 installer (archinstall front end)
├── branding/                             wallpaper sources and desktop mock-ups
├── build.sh                              native build, wraps mkarchiso
├── import-blackarch-keyring.sh           verifies and imports the keys for the two BlackArch packages
├── build-docker.sh                       same build inside an Arch container
├── Dockerfile                            archlinux:latest with archiso
├── qemu-test.sh                          boots the newest ISO in QEMU
└── flash-usb.sh                          writes the ISO to a USB stick
```

## Build

On an Arch host:

```bash
sudo pacman -S archiso cmake qt6-base qt6-websockets
cd shadowos
sudo ./build.sh
```

`build.sh` must run as root. It builds the desktop app and the installer with CMake, installs them into `airootfs`, then runs `mkarchiso`. It stops if the desktop app fails to build, so you never get an image without it. The ISO lands in `out/` as `shadowos-<version>-<date>-x86_64.iso`.

On any other host with Docker:

```bash
cd shadowos
./build-docker.sh
```

## Test

```bash
bash qemu-test.sh
```

This boots the newest ISO in `out/` with KVM, 4 GB of RAM, 4 CPUs and UEFI (OVMF), and creates a 32 GB `test-disk.qcow2` the first time so you can try an install.

## Write to USB

```bash
./flash-usb.sh out/shadowos-*.iso
```

The script lists removable drives, asks which one to use and refuses non-removable disks. If there's a `.sha256` file next to the ISO it checks it first, and after writing it reads back the first 1 GB to verify.

## Hardening on an installed system

| Command | What it does |
|---|---|
| `shadow-update --security` | Lists installed packages with open advisories from the Arch security tracker (through `arch-audit`) and which ones a pending update fixes. A normal `shadow-update` shows the same list before upgrading. |
| `shadowos-secureboot status` | Secure Boot state and which boot files are signed (`sbctl`). |
| `sudo shadowos-secureboot enable` | With the firmware in Setup Mode: creates your own keys, enrolls them (with Microsoft's, unless `--no-microsoft`), reinstalls GRUB to run without shim, signs GRUB and the kernels. sbctl's pacman hook re-signs kernels on updates. `--dry-run` prints the steps. |
| `sudo ausearch -k <key> -i` | Reads the audit trail. `auditd` loads `/etc/audit/rules.d/shadowos.rules`, which watches accounts, sudoers, SSH, systemd units, cron, the boot chain, kernel modules and clock changes. |

Disk encryption: tick "Encrypt system" on the installer's partition page. The installed system gets the `encrypt` initramfs hook when its root is on LUKS.

## Modes

`shadow-mode <name>` undoes the mode the machine is in and runs `/etc/shadowos/modes/<name>/apply.sh`. `Super+M` opens a Wofi picker, `Super+Shift+M` goes back to `normal`, and `Super+Shift+T` starts or stops the Tor service on its own.

| Mode | What it does |
|---|---|
| `normal` | Removes the Tor firewall, stops Tor if a mode started it, and reloads the base nftables rules (inbound dropped except rate-limited SSH) |
| `privacy` | Loads the Tor firewall (below), starts Tor, randomizes MAC addresses, runs LibreWolf, Firefox and Chromium inside firejail, stops Avahi and CUPS, and has USBGuard block USB devices plugged in from then on |
| `ghost` | Everything in `privacy`, plus: a home directory and a system log that live in memory, USBGuard allowing only the devices connected at that moment, AppArmor in enforce mode, Bluetooth and the webcam driver off, a random hostname, and a RAM wipe at shutdown |
| `dev` | `normal` networking, performance CPU governor, starts Docker and the Podman socket if installed, opens ports 3000, 8080, 8443 and 9000, and 5432 and 6379 on loopback only |
| `gaming` | Performance CPU governor and Feral GameMode if installed |

There is also a `pentest` script in `etc/shadowos/modes/`, but `shadow-mode` doesn't accept it as a mode yet.

### What privacy and ghost mode guarantee

The firewall is `etc/shadowos/modes/privacy/tor.nft`. While it is loaded:

- TCP connections, from any program and any user including root, are handed to Tor. So is every DNS query, whichever resolver it was addressed to.
- Everything else is refused at once: other UDP (QUIC, WebRTC, NTP), ping, and all of IPv6. Programs get an error; nothing waits for a timeout.
- Only Tor itself, recognised by the user it runs as, connects to the network, and only over TCP. DHCP can still renew the lease.
- Connections that were open when the mode was switched on are cut, not left to finish outside Tor.
- Nothing on the network can open a connection to the machine, and it does not answer ping.

If the firewall cannot be loaded (Tor missing, or running as root), the mode loads rules that block everything instead and says so. It never falls back to an open network. The same goes for Tor not connecting: until it does, nothing leaves.

The mode survives a reboot. `shadowos-mode-restore.service` loads the firewall again before any network service starts, and after `nftables.service`, whose rule file may flush every table.

The mode on record is checked against the kernel, not trusted. `shadow-mode status` and the mode pill in the bar try to send a packet past Tor each time they run; if it gets out, the pill turns red and reads "privacy is OFF". `shadow-mode check` gives scripts the same answer as an exit status.

`tests/tor-firewall-test.sh` measures all of the above instead of reading it off the rules: it builds a machine and a network out of two network namespaces, loads the rules, tries to get out in each of these ways, and counts what arrives on the other side. It needs root, `nft` and `socat`, and touches nothing outside its namespaces.

```bash
sudo tests/tor-firewall-test.sh
```

What these modes do not do: hide that you are using Tor from the network you are on (there are no bridges set up), isolate applications from each other the way separate virtual machines do, or stop a program from telling a website who you are. A browser that is not Tor Browser is recognisable as itself even through Tor. Signing in to a Wi-Fi network's login page has to be done in `normal` mode.

## Live session login

The live user is `shadow`. Its password is generated randomly when the image is built, saved in `/etc/shadowos/live-password` and shown in the login message. The root account is locked; use `sudo`. SSH is off by default and only accepts keys when you turn it on.

## Themes and wallpapers

The wallpapers and the Plymouth, GRUB and SDDM themes are committed as images under `branding/` and `profile/airootfs/usr/share/`. The scripts that used to generate them were removed with the rest of the project's Python, so edit the images directly.
