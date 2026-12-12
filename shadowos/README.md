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
| Privacy and security | nftables (inbound dropped by default), AppArmor, Tor and torsocks, lyrebird (Tor's obfs4 transport, for bridges), dnscrypt-proxy, macchanger, firejail, USBGuard, fail2ban, rkhunter, Lynis, KeePassXC, VeraCrypt |
| Network tools | nmap, Wireshark, tcpdump, OpenBSD netcat, proxychains-ng, WireGuard, OpenVPN |
| ShadowCypher | `/usr/bin/shadowcypher`, its daemon and `shadowcypher-runtime`, plus the Ghost mode root helper, built from `shadowcypher-qt/` during the ISO build |
| Dev | git, neovim, tmux, ripgrep, fd, fzf, jq, base-devel |
| Browser and AI | LibreWolf, Tor Browser on request (`shadow-torbrowser`), Ollama (no models until `shadowos-ai-setup`) |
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
│   │   ├── usr/local/bin/                shadow-mode, shadow-update, shadow-help-me, shadow-torbrowser, shadow-bridges, shadowos-* scripts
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
├── fetch-tor-transports.sh              downloads and verifies the Tor Project's lyrebird for the bridges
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

`build.sh` must run as root. It builds the desktop app and the installer with CMake, installs them into `airootfs`, downloads the Tor Project's Tor Expert Bundle from archive.torproject.org for its pluggable transport (checked against a pinned checksum and the Tor Project's signing key; the build stops if either is wrong), then runs `mkarchiso`. It stops if the desktop app fails to build, so you never get an image without it. The ISO lands in `out/` as `shadowos-<version>-<date>-x86_64.iso`.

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

`shadow-mode <name>` undoes the mode the machine is in and runs `/etc/shadowos/modes/<name>/apply.sh`. `Super+M` opens a Wofi picker, `Super+Shift+M` goes back to `normal`, and `Super+Shift+T` starts or stops the Tor service on its own. `Super+Shift+B` starts Tor Browser.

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

- TCP connections to the internet, from any program and any user including root, are handed to Tor. So is every DNS query, whichever resolver it was addressed to.
- `.onion` names work in any program that looks names up the ordinary way: Tor answers with a stand-in address from `127.192.0.0/10` (the `VirtualAddrNetworkIPv4` line in `torrc`, which the firewall reads) and knows the site again when the connection arrives.
- The local network is out of reach: connections to the router, a printer, a NAS or any other address that is not on the internet (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, link-local, carrier-grade NAT) are refused. Tor cannot reach them, and they do not go out beside it.
- Everything else is refused at once: other UDP (QUIC, WebRTC, NTP), ping, and all of IPv6. Programs get an error; nothing waits for a timeout.
- Only Tor itself, recognised by the user it runs as, connects to the network, and only over TCP. DHCP can still renew the lease.
- Connections that were open when the mode was switched on are cut, not left to finish outside Tor.
- Nothing on the network can open a connection to the machine, and it does not answer ping.

If the firewall cannot be loaded (Tor missing, or running as root), the mode loads rules that block everything instead and says so. It never falls back to an open network. The same goes for Tor not connecting: until it does, nothing leaves.

The mode survives a reboot. `shadowos-mode-restore.service` loads the firewall again before any network service starts, and after `nftables.service`, whose rule file may flush every table.

The mode on record is checked against the kernel, not trusted. `shadow-mode status` and the mode pill in the bar try to send a packet past Tor each time they run; if it gets out, the pill turns red and reads "privacy is OFF". `shadow-mode check` gives scripts the same answer as an exit status.

`tests/tor-firewall-test.sh` measures all of the above instead of reading it off the rules: it builds a machine and a network out of two network namespaces, loads the rules, tries to get out in each of these ways, and counts what arrives on the other side. It needs root, `nft` and `socat`, and touches nothing outside its namespaces.

`tests/tor-first-stream-test.sh` does the same with the real Tor in place of stand-ins: the `tor` that is installed, the ISO's `torrc` and the same rules, in a namespace with no way out. It checks that the local network never reaches Tor, that a `.onion` name gets a stand-in address and Tor knows the site again when the connection arrives, and that the connections Tor turns away do not bring it down. That last one is not a given. Tor 0.4.9 crashes if the first connection it is handed after starting is one it refuses on its transparent port, and a port scan of the machine is such a connection. `tor.service` therefore runs `shadowos-tor-first-stream` each time Tor has started, which makes one request Tor accepts and withdraws it before anything can be sent. The test starts by saying whether the installed Tor still needs that.

```bash
sudo tests/tor-firewall-test.sh
sudo tests/tor-first-stream-test.sh
```

What these modes do not do: isolate applications from each other the way separate virtual machines do, or stop a program from telling a website who you are. A browser that is not Tor Browser is recognisable as itself even through Tor, so use Tor Browser for the web (below). The network you are on can see that you are using Tor unless you set up bridges (below). Signing in to a Wi-Fi network's login page has to be done in `normal` mode.

### Tor Browser

`shadow-torbrowser` starts the Tor Project's own browser: `Super+Shift+B`, "Tor Browser" in the launcher, or the entry in `Super+I`. It is not in the image. The first start offers to download it (about 150 MB) and installs it only if the download carries a good signature by the Tor Browser Developers' key, `EF6E 286D DA85 EA2A 4BA7 DE68 4E2C 6E87 9329 8290`, which ships in `/usr/share/shadowos/tor/`.

| Command | What it does |
|---|---|
| `shadow-torbrowser [URL...]` | Starts the browser. Offers to install it first, and to update it when a newer release is out. |
| `shadow-torbrowser install` | Downloads the current release from torproject.org, checks the signature and installs it. An interrupted download carries on where it stopped. |
| `shadow-torbrowser install --from <file.tar.xz> [<file.tar.xz.asc>]` | The same from files you already have, for a network that blocks torproject.org. The signature file is needed too. |
| `shadow-torbrowser update` | Installs the current release if it is newer than the installed one. |
| `shadow-torbrowser status` | What is installed, what is current, and how the browser will connect in this mode. |
| `shadow-torbrowser remove` | Deletes the browser. Profiles in `~/.tor-browser` stay. |

- **It is the Tor Project's build, unchanged.** It lives in `/opt/shadowos/tor-browser`, which only root can write to, with one empty file added (`is-packaged-app`) that tells it to keep each user's profile in `~/.tor-browser` and to leave updating to the system. So the browser does not update itself: `shadow-torbrowser update` does. Each start asks through Tor whether a newer release is out and offers it at the next start. Take the offer; browser updates are security fixes.
- **In `privacy` and `ghost` mode it uses the system's Tor**, on a SOCKS port kept for it (`127.0.0.1:9152`), instead of starting a second Tor inside the first. Each site still gets circuits of its own, and they are shared with nothing else on the machine. The browser is not given Tor's control port, so a browser that has been broken into cannot question or reconfigure the Tor everything else depends on. The price: "New identity" and "New circuit for this site" still get new circuits, but the circuit display stays empty, and keys for onion sites that ask for one cannot be saved from the browser.
- **In the other modes it runs a Tor of its own**, as it does on any other system, with its own connection settings under Settings → Connection.
- **In `ghost` mode the profile is in memory** with the rest of the home directory: history, bookmarks and add-ons are gone at logout. The browser stays installed.
- **An older release is refused**: one older than what is installed, one that is not the version torproject.org announced, and one signed with a signing key that has since run out. The Tor Project replaces its signing subkey every year or two; when a release is signed with one this system does not know yet, the key is fetched again from keys.openpgp.org and accepted only if it is still the key with the fingerprint above.
- **What the download shows.** In `privacy` and `ghost` mode it goes through Tor like everything else, which takes a while. In `normal` mode it goes through the browser's own Tor while the browser is running, and straight to torproject.org when it is not: the network you are on then sees that this machine fetched something from the Tor Project. The command says which of the three it is before it starts, and it never falls back from Tor to a direct download. The question whether a newer release is out (`status`, and the check beside a running browser) is only ever asked through Tor; without one, `status` shows what was seen last.
- **It needs the libraries Firefox needs** (GTK and what it draws on). LibreWolf, which the image ships, brings them. `shadow-torbrowser status` names any that are missing.

### Bridges

A bridge is a way into the Tor network that is not on the public list of relays, so a network that blocks that list does not block it. obfs4 bridges also disguise the traffic, so that it does not look like Tor to someone watching the line. `shadow-bridges` sets them up for the system's Tor, the one `privacy` and `ghost` mode send everything through:

| Command | What it does |
|---|---|
| `shadow-bridges status` | Whether bridges are in use, which, and how far Tor has got in connecting |
| `sudo shadow-bridges builtin` | Uses the obfs4 bridges that ship with Tor Browser |
| `sudo shadow-bridges use '<bridge line>' ...` | Uses bridges of your own. `use -` reads them from standard input, one per line. |
| `sudo shadow-bridges off` | Connects to the Tor network directly again |
| `shadow-bridges menu` | The same three choices in a menu ("Tor bridges" in `Super+I`); your own bridges are taken from the clipboard |

- **Where to get your own.** The built-in bridges are public, and a network that censors thoroughly blocks them too. Bridges from <https://bridges.torproject.org> (choose obfs4), or by mail to `bridges@torproject.org` from a Gmail or Riseup address, are handed out a few at a time for that reason. Get them before you need them: the site is itself blocked where Tor is.
- **Set them before you switch the mode on.** Until bridges are set, the system's Tor connects to the public relays directly, and that first attempt is what shows a network that this machine uses Tor. Tor is not running in `normal` mode, and the setting holds in every mode, so on a network where Tor must not be seen: `sudo shadow-bridges use ...` first, `shadow-mode privacy` after.
- **Only obfs4 bridges and plain ones are taken.** snowflake, meek, webtunnel and conjure bridges first look up a name or talk UDP outside Tor, and the firewall of `privacy` and `ghost` mode lets Tor's user make TCP connections and nothing else. `shadow-bridges` refuses them and says why. obfs2, obfs3 and scramblesuit are refused because they no longer hide anything.
- **What it changes.** A block in `/etc/tor/torrc` between two marker lines, and nothing outside it. The file is replaced only by one that `tor --verify-config` accepts, and a running Tor is restarted; the firewall stays up meanwhile, so nothing leaves while Tor is down. The setting holds in every mode and after a reboot. If your `torrc` already has bridge settings of its own, the command leaves the file alone and says so.
- **The transport** is lyrebird, the Tor Project's own build, taken from their signed Tor Expert Bundle when the image or the `shadowos-tor-transports` package is built. Arch has no package of it. Tor starts it as a child, as the `tor` user, which is how its connections pass the firewall.
- **Tor Browser in `normal` mode** runs its own Tor and does not see these bridges. Set them in the browser there.
- **What a bridge does not do.** The bridge's operator sees your address, as the operator of any first relay does. obfs4 hides what the traffic is, not that there is traffic, how much, or when. Someone who gets the address of a bridge can check that it is one.

## Personal setup

`shadowos-setup` asks four things and applies them: the mode the machine starts in, which encrypted DNS resolvers to use (unfiltered, ad-blocking or malware-blocking), which optional apps to install, and whether to set up local AI. Nothing is downloaded unless you pick apps or AI. The answers are saved to `~/.config/shadowos/setup.conf`; copy that file to another machine and run `shadowos-setup --apply FILE` to get the same setup there. It is also in the settings menu.

## Live session login

The live user is `shadow`. Its password is generated randomly when the image is built, saved in `/etc/shadowos/live-password` and shown in the login message. The root account is locked; use `sudo`. SSH is off by default and only accepts keys when you turn it on.

## Themes and wallpapers

The wallpapers and the Plymouth, GRUB and SDDM themes are committed as images under `branding/` and `profile/airootfs/usr/share/`. The scripts that used to generate them were removed with the rest of the project's Python, so edit the images directly.
