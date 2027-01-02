# ShadowOS

An Arch-based live ISO built with archiso. It boots into Hyprland with the ShadowCypher desktop app installed, and it can be installed to disk with its own installer, without a network connection. The goal is a small, privacy-focused daily driver with a curated set of network-monitoring and hardening tools. Anything else can be installed from the Arch repositories.

**Status: in development.** ShadowOS isn't ready for daily use yet. Expect things here to change as it comes together.

## What's in the image

The full list is in `profile/packages.x86_64` (some 170 packages, which bring the rest with them).

| Area | What ships |
|---|---|
| Kernel | ShadowOS's own, `linux-hardened` (default boot entry, see [The kernel](#the-kernel)), and Arch's `linux` (fallback entry), sysctl hardening in `etc/sysctl.d/99-shadowos.conf` |
| Boot | GRUB for UEFI and syslinux for BIOS, both themed, with a Plymouth splash |
| Desktop | Hyprland, SDDM (shown in cage), Waybar, Wofi, Mako, Hyprlock, Hypridle, and a background that draws what the machine is connected to (see "The living background"), with Hyprpaper for a still picture instead |
| Terminal and shell | Ghostty and Foot, Zsh with Starship |
| Privacy and security | nftables (inbound dropped by default), AppArmor, Tor and torsocks, lyrebird (Tor's obfs4 transport, for bridges), dnscrypt-proxy, macchanger, firejail, USBGuard, rkhunter, Lynis, KeePassXC, VeraCrypt |
| Network tools | nmap, Wireshark, tcpdump, OpenBSD netcat, proxychains-ng, WireGuard (with `shadow-vpn`, below), OpenVPN, and what the app runs for its lookups: whois, dig, iw, arp |
| Files | ExifTool (the metadata in a file) and binwalk, which the app runs too |
| ShadowCypher | `/usr/bin/shadowcypher`, its daemon and `shadowcypher-runtime`, plus the Ghost mode root helper, from the `shadowcypher` package, which the ISO build makes from `shadowcypher-qt/` |
| Dev | git, neovim, tmux, ripgrep, fd, fzf, jq, base-devel |
| Browser and AI | LibreWolf, Tor Browser (`shadow-torbrowser`), Ollama (off, and without a model, until `shadowos-ai-setup`) |
| Other | PipeWire, Bluetooth, zram |
| Installer | ShadowOS's own, started with `shadowos-install`: it copies the live system to a disk, needs no network, and encrypts the disk unless you say no (see "Install to disk") |

LibreWolf is the browser. Local AI is optional: Ollama, which runs the models, is installed but off, and there is no model until you ask for one (see "Local AI").

ShadowOS's own parts are in the image as packages: its scripts and units, the desktop's settings, the branding, the living background, the Tor transport and ShadowCypher. They are the packages `shadowcypher.site/arch` serves, built from the recipes in `packaging/arch/`. An installed system is updated from ShadowOS's own server, one release at a time: every package it is made of, Arch's and ours, at versions that were tested together (see "Updates and undo"). The image's system settings under `/etc` (the firewall, the audit rules, SSH, Tor, the resolver) belong to no package, because some are files of Arch's packages. `shadowos-base` carries them, and an update puts the new ones in place where the old ones are still as ShadowOS left them. A file you edited stays as it is, and the update names it. The build stops at a setting that would not reach an installed system this way (`packaging/arch/shadowos-base/image-files`).

## Where the software comes from

ShadowOS is mostly other people's software: ShadowCypher does not write browsers or desktops, and its kernel is Linux with parts taken out and switched on. So what goes on the image is held to four questions. `validate.sh` checks the first two before a build, and the boot and install tests check them again on the running system.

- **Can its source be checked?** Every package comes from Arch's official repositories (`core` and `extra`) on the signature of an Arch packager, or is one of ShadowOS's own, built from this repository. One program is neither: Tor Browser, the Tor Project's own build, which goes onto the image only with a good signature by their key. There is no third repository and no app store: each would be another set of people able to put software on every ShadowOS machine. Nothing is installed around pacman's signature check either: no `pip install`, no `git clone`, no key trusted because a key server sent it. `shadow-torbrowser`, which installs Tor Browser in the image and on your machine, brings the Tor Project's signing key along. It asks a key server for newer subkeys of that key, and takes nothing but that key from it.
- **Does it keep quiet?** Nothing on the image fetches or installs software by itself, or looks for updates before you do, and nothing listens for other machines. The one exception is LibreWolf, which gets its ad blocker (uBlock Origin) from Mozilla the first time you open it. No account trusts anybody's SSH key.
- **Does it earn its place?** A program is on the image because it serves privacy, anonymity or security, or because the system or the ShadowCypher app needs it to run. That cuts both ways: what the app runs for its scans and lookups is on the image, and `validate.sh` fails when the app starts running something the boot test does not look for.
- **Is somebody looking after it?** Two tools on the image have had no upstream release in years, and are there because parts of ShadowOS use them: macchanger (the random hardware addresses) and rkhunter (one of the app's scans). Arch still packages both.

A local AI model is the one place where this is your call rather than the image's, because none is on the image. The ones `shadowos-ai-setup` picks from are published by the companies that made them, Google and Alibaba, under the Apache 2.0 licence. Any other you can name yourself. Many on Hugging Face are other people's changed copies, often several under one name, and nobody checks who made them; the setup says so when you ask for one.

## The kernel

ShadowOS starts its own kernel. It is Linux with the hardening patches of [linux-hardened](https://github.com/anthraxx/linux-hardened), like the kernel Arch offers under that name, and different from it in three ways:

- **Less in it.** Over 1400 of Arch's 6400 parts are gone: networks for cars, clusters, routers and telephone exchanges, server hardware, file systems of old computers, FireWire, television. Most of these load by themselves when a program asks for them or somebody plugs something in, so code nobody uses still is a way in. One of them, the kernel's encryption for ordinary programs, has given any user root more than once.
- **More protection.** Every jump through a pointer is checked before it is made (control-flow integrity), registers are cleared when a function ends, access past the end of an array stops, and devices reach only the memory they were given on Intel computers too. It loads the modules it was built with and no others, so that somebody who has become root cannot put code of their own into the kernel. 32-bit programs, which are a second way into most of it, are refused.
- **Patches of our own.** The first closes a leak: Linux begins every connection with a number made from the clock, and whoever can reach an open port can recognise a computer by how that clock drifts, whatever address it has. Ours begins with a random one. The second closes a hole in the hardening itself: the switch that keeps ordinary programs from making namespaces, where many attacks start, could be turned by a service that runs as root and has had its rights taken away.

The complete list, with a reason for every line, is [`packaging/arch/linux-hardened/config.shadowos`](../packaging/arch/linux-hardened/config.shadowos).

It is not a guarantee. Linux has holes nobody has found yet, in any version. New ones are fixed by its developers, and a kernel of our own is only good if it follows: every four hours it is looked up whether there is a new version, ours is then built from it, started and tested, and it comes with the next update. If ours has not followed after half a day, the update brings Arch's.

What does not work with it:

- **NVIDIA's own driver**, which holds code the checks cannot vouch for. The driver ShadowOS comes with, nouveau, is part of the kernel and not affected.
- Television and radio sticks as such (radio tools that talk to the stick themselves work, and better), infrared remote controls, FireWire, PC cards, floppy disks, and NFC readers through the kernel.
- Disks in the format of a Mac (HFS+), and video DVDs and Blu-rays that have only UDF on them.
- VPNs of the kinds L2TP and PPTP. WireGuard, OpenVPN and IKEv2 work.
- Drivers that are not part of Linux, like those VirtualBox needs to run its machines. Virtual machines under QEMU need none.
- 32-bit programs, such as Steam. Started with the setting `ia32_emulation=1` the kernel runs them: for one start, press `e` in the boot menu and add it to the end of the line that begins with `linux`. For good, add it to `GRUB_CMDLINE_LINUX_DEFAULT` in `/etc/default/grub` and run `sudo grub-mkconfig -o /boot/grub/grub.cfg`, or with Secure Boot on, to `/etc/kernel/cmdline`, and run `sudo shadowos-secureboot sign`.
- Bonding network cards, VXLAN and GRE tunnels, shaping traffic with `tc`, and tape drives.

For any of these there is Arch's kernel, called `linux` in the boot menu.

## Privacy defaults

- A live system sends nothing until you have said how it is to connect: through Tor, through Tor and hiding that, or without Tor (see "How a live system starts"). All it does before is ask the network for an address.
- Every package is checked against its packager's signature, and the build stops on one that is not signed (see "Where the software comes from").
- Nothing is downloaded until you ask for it: there is no first-boot setup, and AI stays off, without a model, until you run `shadowos-ai-setup`.
- Memory is zeroed the moment it is released (`init_on_free=1` on every boot entry, live and installed), in every mode. The one cache that would keep a page of swap, `zswap`, is off. What a closed program held does not stay in RAM, and at shutdown every program is closed. A live session is wiped altogether, also when the stick is pulled out (see "When a live session ends").
- No account trusts an SSH key, and the SSH server is off.
- In normal mode the machine sends two things to the internet by itself: it asks a time server what time it is (NTP, unencrypted, from Arch's pool), and dnscrypt-proxy fetches the certificates of Quad9's resolvers. That is all: NetworkManager does not run its connectivity check, and the number of updates in the bar is counted with the lists fetched the last time you looked, and says when that was. The boot test listens to what the machine looks up before anybody has done anything.
- NetworkManager does not send the machine's name to DHCP servers, and every connection that comes up gets a new IPv6 identity: the link-local address that goes out on every network joined is new each time, so is the ID the machine gives when it asks for IPv6 settings (DHCPv6), and connections out use temporary addresses.
- IPv6 works in normal mode where the network offers it. The firewall lets in only what IPv6 needs from the network itself (router advertisements and neighbour discovery from the local link, the multicast queries routers send, DHCPv6 replies) and nothing anyone else starts. Privacy and ghost mode still refuse all IPv6, as their firewall refuses everything that does not go through Tor.
- DNS goes through dnscrypt-proxy on `127.0.0.1` to Quad9's resolver without blocking, which validates DNSSEC and publishes a no-logging policy, over DNSCrypt and over HTTPS. `/etc/resolv.conf` names `127.0.0.1` only, and NetworkManager leaves it alone, so the resolver a network hands out is never asked. dnscrypt-proxy carries Quad9's addresses and keys in its own file: it downloads no list of resolvers, looks nothing up unencrypted to find one, and starts without a network. LibreWolf's own DNS over HTTPS is off, so the browser looks names up the same way. A VPN tunnel that names a resolver of its own has that one asked first, through the tunnel, for as long as it is up, with `127.0.0.1` behind it. (Mullvad's public resolver was the second one until Mullvad announced its end for 2 November 2026 and pointed its users to Quad9.)
- The browser keeps more to itself than LibreWolf does out of the box. WebRTC is off, because it can tell a website this machine's addresses even from behind a VPN; no website is told where you are; 3D graphics (WebGL) are off; pages are shown in a rounded size, with a margin, so that the size of your window does not single you out; and a website is not told which other one you came from. The settings are in `/etc/librewolf/defaults/pref/shadowos.js`, for every account, and an update brings new ones to accounts that are already there. They are defaults: what you change in the browser yourself stays. Video calls in the browser need WebRTC: set `media.peerconnection.enabled` to `true` in `about:config`. Maps and games in 3D need `webgl.disabled` set to `false`. Closing the browser clears cookies, its cache, the history and the list of downloads; bookmarks, passwords and the downloaded files stay. With that, the setting that reopens your last tabs has nothing to reopen. To keep the history and the tabs, set `privacy.clearOnShutdown_v2.browsingHistoryAndDownloads` to `false`. (Until the end of 2026 these settings were in a profile that LibreWolf never opened, so none of them was in force.)
- The live system's time zone is UTC, which says nothing about where you are, and nothing asks for one before the desktop.
- What runs is what the build switched on. systemd's own list of services to start on a first boot, which every start of a live system counts as, is turned off: it would add a second network manager and systemd-resolved, which answers name queries from the local network.
- Hardware (MAC) addresses are made up, a new one each time a connection comes up, on a cable and on Wi-Fi, including on adapters plugged in later. An adapter that is looking for Wi-Fi networks uses random ones as well, and its scans carry no ID that would tie them together: `wpa_supplicant`, which joins Wi-Fi networks for NetworkManager, would add one for pairing with phones and printers (Wi-Fi Direct), and one for joining by the button on the router (WPS), which NetworkManager starts by itself at every join. The first is switched off and the second refused, so a network is joined with its password, not with the button. Privacy and ghost mode make up new addresses when they switch on. The boot test checks this by listening to everything simulated Wi-Fi adapters send.
- A network that has to know the machine again (one that lets in only the addresses on its list, or a login page that should not come back with every connection) can be given one made-up address to keep, for that network alone: `nmcli connection modify <network> connection.stable-id '${CONNECTION}' wifi.cloned-mac-address stable`.
- Bluetooth is off until you turn it on. SSH is off.

## Layout

```
shadowos/
├── profile/                              archiso profile
│   ├── packages.x86_64                   package list: Arch's packages, and ShadowOS's own
│   ├── pacman.conf                       where the build takes packages from: core and extra, signatures required
│   ├── profiledef.sh                     ISO name, boot modes, file permissions
│   ├── airootfs/                         ShadowOS's files; the packages are made from them, the rest is copied into the image
│   │   ├── etc/librewolf/                the browser's settings, for every account
│   │   ├── etc/skel/.config/             default dotfiles (hypr, waybar, wofi, mako, foot, ghostty, ...)
│   │   ├── etc/shadowos/modes/           apply/revert scripts for each mode
│   │   ├── etc/sysctl.d/99-shadowos.conf kernel hardening
│   │   ├── etc/systemd/system/           MAC randomizer, VPN lock units
│   │   ├── usr/local/bin/                shadow-mode, shadow-connect, shadow-update, shadow-help-me, shadow-torbrowser, shadow-bridges, shadow-vpn, shadowos-* scripts
│   │   ├── usr/share/backgrounds/        12 wallpapers in 1080p and 4K, 3 login variants
│   │   ├── usr/share/plymouth/themes/    boot splash
│   │   ├── usr/share/sddm/themes/        login screen
│   │   ├── usr/share/grub/themes/        boot menu theme
│   │   └── root/customize_airootfs.sh    runs inside the image during the build
│   ├── grub/grub.cfg                     live GRUB menu
│   └── syslinux/                         BIOS boot
├── installer/                            the installer's window (Qt6); `shadowos-install-to-disk` does the work
├── sky/                                  the living background (Qt6); `shadowos-wallpaper` starts it
├── guide/                                the guide that opens at the first login (Qt6); `shadowos-welcome` starts it
├── wipe/                                 wipes memory and switches off when the stick is pulled out, and at shutdown (C++)
├── branding/                             wallpaper sources and desktop mock-ups
├── build.sh                              native build: builds the packages, stages the profile, runs mkarchiso
├── stage-profile.sh                      copies the profile without the files the packages install
├── fetch-packages.sh                     downloads Arch's packages for a release, and tries again when a download fails
├── build-docker.sh                       same build inside an Arch container
├── Dockerfile                            archlinux:latest with archiso
├── tests/                                what CI measures: the Tor firewall, the VPN lock, the DNS resolver, the package download, the profile staging, releases with undo and redo, what an update does to settings, a boot of the built ISO, what a live session leaves in memory, an installation from the ISO, and the update of an older one
├── qemu-test.sh                          boots the newest ISO in QEMU
└── flash-usb.sh                          writes the ISO to a USB stick
```

## Build

On an Arch host:

```bash
sudo pacman -S archiso base-devel curl jq git cmake ninja qt6-base qt6-websockets qt6-wayland wayland wayland-protocols
cd shadowos
sudo ./build.sh
```

`build.sh` must run as root, through `sudo` from a normal account: the packages are built with `makepkg`, which refuses to run as root, so that part runs as the account that called `sudo` (or the one named in `SHADOWOS_BUILD_USER`). The build has five steps.

1. It builds ShadowOS's own packages with `packaging/arch/build-repo.sh`, the script that publishes the `[shadowos]` repository, into `work/shadowos-repo`. That compiles the desktop app and the living background, and downloads the Tor Project's Tor Expert Bundle from archive.torproject.org for its pluggable transport (checked against a pinned checksum and the Tor Project's signing key). Each package is compared with the published one: the same contents are taken as published, and a package that differs is numbered just below the next release, so a system installed from the image is offered that release when it comes (`packaging/arch/README.md`, "Versions"); `SHADOWOS_PUBLISHED_URL=` builds without looking. The build stops if a package fails to build, a dependency does not resolve, or two packages hold the same file.
2. `packaging/release/assemble.sh` puts those and Arch's packages together into one release, in `work/system` (`packaging/release/README.md`). `SHADOWOS_SYSTEM=<directory>` uses a release that is there already, and skips step 1 too.
3. `stage-profile.sh` copies the profile to `work/staged-profile` without the files ShadowOS's packages install, and has the copy's `pacman.conf` name that release and nothing else. Every file it leaves out is first compared with the packaged one, and it stops on a difference, so the image cannot hold a file that is not the one in this checkout. The installer's window is compiled and put into the copy; it stays on the medium and is in no package. Nothing is written into the checkout outside `work/` and `out/`.
4. `fetch-tor-browser.sh` downloads the current Tor Browser from the Tor Project. It is installed inside the image by the image's own `shadow-torbrowser`, which checks the signature with the key the image ships; without a good one the build stops. It adds about 160 MB.
5. It runs `mkarchiso` on the staged profile.

A second build needs `work/` removed first, and `build.sh` says so: `mkarchiso` does not redo what it finds done there, and would hand back the earlier image.

The image is some 750 packages, and `mkarchiso` installs them in one go: one download that fails ends it. `assemble.sh` therefore has `fetch-packages.sh` download them first and, when a mirror drops a connection, try again, up to five times, keeping what it already has. `mkarchiso` then downloads nothing. Anything else that stops pacman, such as a package that does not exist or a signature that does not check, ends the build at once. The ISO lands in `out/` as `shadowos-<version>-<date>-x86_64.iso`.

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

```bash
sudo tests/boot-test.sh out/shadowos-*.iso
```

This boots the ISO with nobody at the keyboard and checks the running system from the inside. The ISO is not changed: QEMU hands the machine one extra service through systemd credentials, which runs `tests/boot-test-inside.sh` as root, reports over a serial port and switches the machine off. It checks that the system starts without asking anything and that nothing it starts fails; that the hardened kernel, AppArmor, the sysctl settings, the firewall, the audit rules and the locked root account are in force; that ShadowOS's own programs are there as packages, each file as its package installed it, with nothing copied in beside them; that every other package was installed on an Arch packager's signature, pacman reads no repository but Arch's two and ShadowOS's, no account trusts an SSH key, and what was taken off the image has not come back as a dependency; that the kernel zeroes memory as it is released; that nothing listens for other machines; that DNS is dnscrypt-proxy and nothing else; that the wired network comes up with a randomized MAC address, and with IPv6 addresses (a temporary one among them) that reach its router; that the desktop starts; that the living background is behind the windows, sees a connection the test makes and the program that holds it, and goes and comes back with `shadowos-wallpaper`; that the browser opens with its key, from the launcher and by a link, and in privacy mode opens in its sandbox each time; that the browser itself, asked in both modes, says that ShadowOS's settings are in force, that what somebody sets themselves stays, and that it has forgotten the history once it is closed; and that `shadow-vpn` and privacy mode, as installed, let nothing out around the tunnel or around Tor; that privacy and ghost mode, a bridge of one's own and `shadow-help-me` work through a Tor network of six relays, which the test sets up inside the machine with a page that says who asked it, and that all a listener on the line sees is connections to relays, or to the bridge; that a USB keyboard plugged into the machine works, is blocked when it is plugged in while privacy mode is on, and is still blocked when the mode is switched off and on again; that ghost mode, as installed, keeps a session off the disk and puts everything back when it ends (see "What ghost mode keeps off the disk"); and, on simulated Wi-Fi adapters and an access point, that adapters plugged in while it runs are taken up, one or two at a time, that a WPA2 network can be joined in normal and in ghost mode, that whoever runs the network sees a made-up hardware address and a new one the next time, that the request for an address does not carry the machine's name, that the IPv6 link-local address and the ID it asks for IPv6 settings with are new each time it joins, that nothing the adapters send in all of that carries an address they were made with or an ID, and that a network joined in ghost mode is forgotten when the mode ends while one joined before is kept. The test's machine has a USB controller for the USB part, and `boot-test.sh` plugs a keyboard in each time the script inside asks for one. `BOOT_TEST_FIRMWARE=bios` boots through syslinux instead of GRUB. With KVM a run takes a few minutes, without it about half an hour.

```bash
sudo BOOT_TEST=wire tests/boot-test.sh out/shadowos-*.iso
```

This starts the same machine on a network with a gateway and a name server, and records everything it sends from the moment it is switched on (`tests/wire-test-inside.sh`). The recording is made by QEMU, so nothing inside can keep a packet out of it. While nobody has said how to connect, the live user and root look names up, open connections, ping, send UDP, start the browser and ask for updates: the recording may hold nothing but ARP and requests for an address, which must not name the machine. Told to connect through Tor, it may hold only TCP connections, none of them to an address a program asked for. Told to hide that, only connections to the bridges. Told to do without Tor, what the programs send has to be in the recording, or the rest would prove nothing. Needs `tcpdump`.

```bash
sudo tests/install-test.sh out/shadowos-*.iso
```

This installs from the ISO and starts what it installed, again with nobody at the keyboard. A first machine boots the ISO from a USB stick, with a blank disk and a disk that is too small beside it. There the installer has to offer the blank drive and nothing else, refuse the stick it runs from, open its window from the desktop without asking for a password, and install with no network (`tests/install-test-medium.sh`). A second machine starts the disk alone and checks the installed system from the inside (`tests/install-test-installed.sh`): that it starts on the hardened kernel through the boot entry the installer added; that the disk is laid out and encrypted as chosen; that the live account, its password, the automatic login and the installer are gone; that the account, computer name, time zone, language and keyboard are the ones chosen; that the hardening came along, the wipe of freed memory included, for both kernels; that pacman has its keys, is updated from ShadowOS's releases and trusts the key they are signed with, and reads no repository beyond that one and Arch's; that no account trusts an SSH key and nothing is set to download software at the first start; that the chosen account gets in at the login screen, with its password typed at the machine's keyboard on the chosen layout; and that the browser starts in it with ShadowOS's settings in force. Then the disk is started three more times, switched off in privacy mode, in ghost mode and in normal mode (`tests/install-test-modes.sh`): the mode has to be back before anything that uses the network is started, a session in ghost mode must not have left a word on the disk, USBGuard has to be running with the keyboard still working, the account has to get into its in-memory home with its password typed on that keyboard, and normal mode has to be as it was before. From UEFI it goes on in a machine with Secure Boot firmware (`tests/install-test-secureboot.sh`): when `shadowos-secureboot enable` is stopped halfway, everything has to be as it was; when it is not, the disk has to start with Secure Boot on, with the passphrase typed at the keyboard, through its boot entry and without one, with a TPM and without one. An update of a kernel has to leave a new signed image. An image somebody changed must not start, and a service and a kernel setting left on the boot partition must have no effect. The blank disk is an NVMe drive. `INSTALL_TEST_FIRMWARE=bios` installs and starts through a BIOS, on a SATA disk, and `INSTALL_TEST_ENCRYPT=no` leaves the disk unencrypted. Until Secure Boot is on, the encrypted disk is unlocked with the passphrase handed to the machine as a systemd credential, which is how a virtual machine is unlocked without a keyboard. With KVM a run takes about fifteen minutes, and it needs 12 GB of free disk space.

```bash
sudo tests/stick-test.sh out/shadowos-*.iso
```

This starts the ISO from a USB stick and leaves something to find in every place where a session keeps things: the home directory, `/tmp`, a running program, the clipboard, swap, an encrypted drive that is open. The machine's memory is a file on the host, so all of it can be searched. While the session runs, everything has to be found in there. Then the stick is pulled out, and in a second run the power button is pressed: the machine has to switch itself off, and nothing may be found any more. Pulling out another stick must change nothing, and a drive of one's own has to keep its files.

CI runs all of them on every ISO it builds: the boot test from UEFI and from BIOS, the recording of the wire, the install test from UEFI with encryption and from BIOS without, the stick test both ways. An ISO that fails any of them is not uploaded. Beside it CI builds the first image that was made of packages, with the packages Arch had that day, installs it, and takes it through what such an installation has before it (`INSTALL_TEST_UPDATE` and `INSTALL_TEST_RELEASES`, `tests/install-test-update.sh`): `shadow-update` as it came with it, then over to ShadowOS's releases, on to the release under test, back with `shadow-update --undo`, a restart on the older kernel, and on again with `--redo`. After every step each package has to be the release's. The account has used its browser before that, and has to have ShadowOS's settings in it afterwards, and its own. The updated system then goes through all that the freshly installed one goes through. Before the build CI also runs `tests/release-test.sh`, which publishes small releases to a server of its own and moves a system through them, with lists and packages changed on the way. It runs `tests/dns-test.sh`, which starts the dnscrypt-proxy the ISO ships on the file the ISO ships, with no network and with one, and asks every resolver in the file for an answer. It also has openresolv, on the settings the ISO ships, take in a VPN tunnel's resolver and give it up again. It runs `tests/image-settings-test.sh`, in which an update meets settings that somebody edited, deleted or never had. It runs `tests/torbrowser-test.sh`, which has `shadow-torbrowser` download and install the current Tor Browser and then offers it the same release with a bit changed, signed by a stranger, with a second signature, and as an older one than is installed: none of those may be installed. And it runs `tests/fetch-packages-test.sh`, which has `fetch-packages.sh` fetch a small repository of the test's own through a mirror that drops connections: every package has to arrive, none twice, and with the mirror gone for good the script has to give up.

The living background and the guide have tests of their own, which need no screen and no root. One of them makes a real connection and has the kernel report it; another holds the keys the guide names against the ones the desktop has. CI runs them on every push.

```bash
cmake -S sky -B sky/_build -DBUILD_TESTING=ON
cmake --build sky/_build
ctest --test-dir sky/_build --output-on-failure
```

```bash
cmake -S guide -B guide/_build -DBUILD_TESTING=ON
cmake --build guide/_build
ctest --test-dir guide/_build --output-on-failure
```

## Write to USB

```bash
./flash-usb.sh out/shadowos-*.iso
```

The script lists removable drives, asks which one to use and refuses non-removable disks. It compares the ISO with the `.sha256` file or the `SHA256SUMS` next to it, and without either says what its checksum is. After writing it reads back the first 1 GB to verify.

## Install to disk

Start "Install ShadowOS" from the launcher, or run `shadowos-install` in a terminal. The live session's user gets in without a password.

The installer puts the system you just booted onto a disk, file for file. It needs no network, and what it installs is what the ISO was tested with. It asks for:

- **Keyboard, language and time zone.** The keyboard layout takes effect at once, so the passwords you type in the installer come out the same on the installed system. The time zone is UTC unless you choose one.
- **The disk. All of it is erased**: there is no dual boot and no keeping of partitions. The disk the live system runs from is not offered, and neither is one under 16 GB.
- **Encryption.** On unless you switch it off: LUKS2 with AES-256-XTS, the passphrase stretched with Argon2id. You type the passphrase at every start. There is no way back in without it.
- **Your account and the computer's name.** The account may use `sudo`. Root stays locked.

The live account, its password, the automatic login and the installer stay behind on the medium.

The disk gets a GPT partition table with a 1 MiB partition for GRUB on BIOS machines, a 1 GiB EFI system partition mounted at `/boot`, and the rest as ext4 for the system. It starts on BIOS and on UEFI machines. It also starts in another machine: its boot image holds every storage driver, not only the ones this machine needs. With encryption on, `/boot` is the one part left unencrypted, because the kernel has to be readable before the passphrase is typed. `shadowos-secureboot` (below) has the computer check it at every start.

With Secure Boot switched on, the firmware refuses the first start of the installed system, as it refuses the ISO. Leave it off until `shadowos-secureboot enable` has run.

After that, everything that runs before you are asked for the passphrase is checked. Each kernel is packed with its initramfs and its settings into one image, signed with your own keys, and the firmware starts these images itself. GRUB is gone, and nothing on `/boot` is used unless it is signed. Someone who has the computer in their hands cannot get at the passphrase by changing what is on `/boot`. What they can still do:

- **Switch Secure Boot off,** if the firmware's settings have no password. Set one.
- **Start another system that Microsoft has signed,** and let it show a question that looks like yours. This works because Microsoft's keys are given to the firmware along with yours. `--no-microsoft` leaves them out, but then some graphics cards stay dark until Linux has started, and some boards do not start at all.
- **Start an older image of yours,** if they made a copy of it: a signature does not run out.
- **Exchange the disk, the firmware or the keyboard.** If the system that comes up is not yours, do not type a password into it.

The kernel's settings are part of the images. To change them, edit `/etc/kernel/cmdline` and run `sudo shadowos-secureboot sign`. To start the other kernel, pick it in the firmware's own boot menu. A disk set up this way no longer starts on a computer with an old BIOS, and a virtual machine can no longer hand it a passphrase: somebody has to type it.

Without the window, as root on the live system:

```bash
shadowos-install-to-disk --list-disks
shadowos-install-to-disk --disk /dev/nvme0n1 --username you --encrypt
```

`shadowos-install-to-disk --help` lists the other options. The log of an installation is `/var/log/shadowos-install.log`, on the live system and on the installed one.

## Updates and undo

An update is one release of ShadowOS: every package the system is made of, at versions that were built into an image, started, installed and updated to before anybody gets them. If one of those tests fails, there is no update that day. Releases come from ShadowOS's own server and are signed with our key (`packaging/release/README.md`).

| Command | What it does |
|---|---|
| `shadow-update` | Installs the newest release of ShadowOS: the whole system at once. |
| `shadow-update --undo` | Goes back to the release before the last update. The system stays there until there is a newer one than the one it left. |
| `shadow-update --redo` | Takes the release that `--undo` left after all. |

Undo brings back programs. Settings and files that a newer program changed stay changed. Programs you add yourself come from Arch, at the versions that go with your release.

## Hardening on an installed system

| Command | What it does |
|---|---|
| `shadow-update --security` | Lists installed packages with open advisories from the Arch security tracker (through `arch-audit`) and which ones a pending update fixes. A normal `shadow-update` shows the same list before upgrading. |
| `shadowos-secureboot status` | Whether Secure Boot is on, whether each kernel has a signed image that the firmware starts, and whether anything else on `/boot` is signed with your keys. |
| `sudo shadowos-secureboot enable` | With the firmware in Setup Mode: makes your own keys (`sbctl`), builds and signs one image for each kernel, has the firmware start those, gives it the keys (with Microsoft's, unless `--no-microsoft`), and then removes GRUB. If something goes wrong before the firmware has the keys, everything is put back. Updates of the kernels build and sign their images by themselves. It needs no TPM. `--dry-run` prints the steps. |
| `sudo shadowos-secureboot sign` | Builds and signs the images again: after a change to `/etc/kernel/cmdline`, or for a kernel you installed yourself. |
| `sudo ausearch -k <key> -i` | Reads the audit trail. `auditd` loads `/etc/audit/rules.d/shadowos.rules`, which watches accounts, sudoers, SSH, systemd units, cron, the boot chain, kernel modules and clock changes. |

Disk encryption is chosen in the installer and is on by default (see "Install to disk").

## Modes

`shadow-mode <name>` undoes the mode the machine is in and runs `/etc/shadowos/modes/<name>/apply.sh`. `Windows + M` opens a Wofi picker, `Windows + Shift + M` goes back to `normal`, and `Windows + Shift + T` starts or stops the Tor service on its own. `Windows + Shift + B` starts Tor Browser.

| Mode | What it does |
|---|---|
| `normal` | Removes the Tor firewall, stops Tor if a mode started it, and reloads the base nftables rules (inbound dropped except rate-limited SSH) |
| `privacy` | Loads the Tor firewall (below), starts Tor, randomizes MAC addresses, opens LibreWolf, Firefox and Chromium in a sandbox (firejail), whichever way they are opened: of your home directory they see their own profile and `Downloads`, stops Avahi and CUPS, and has USBGuard block USB devices plugged in from then on (below) |
| `ghost` | Everything in `privacy`, plus: a home directory, a system log and an audit log that live in memory, with `/var/tmp`, the records of networks, and the Wi-Fi networks joined, which are forgotten when the mode ends (see "What ghost mode keeps off the disk"), USBGuard allowing only the devices in use at that moment, AppArmor in enforce mode, Bluetooth and the webcam driver off, and a random hostname |
| `dev` | `normal`, plus: the CPU at full speed, ports 3000, 8080, 8443 and 9000 open to the network, and Docker started if you installed it |
| `gaming` | The CPU at full speed, and the living background at rest. Networking is as in `normal` |

### How a live system starts

Closed. The Tor firewall of `privacy` mode is loaded before the network comes up, and Tor is not started. Connecting by itself would show whoever runs the network that this machine uses Tor, before its owner could say that nobody is to know. So the guide asks, and the bar says "not connected" until somebody has answered; a click on it asks again.

| Choice | In a terminal | What the network you are on can see |
|---|---|---|
| Through Tor | `shadow-connect --direct` | That you use Tor, and when. Not what for |
| Through Tor, and hide that | `shadow-connect --hidden` | A connection that does not look like Tor, to one of the bridges that ship with Tor Browser. Their addresses are public, so a network that looks for them can still tell. Bridges of your own are better at this (see "Bridges") |
| Without Tor | `shadow-mode normal` | Which websites you visit, as on any computer |

The first two ask for no password: all they can do is let Tor connect, in a mode where nothing leaves except through Tor. The third asks for it, because it opens the network. Until you choose, the machine asks the network for an address, without its name, and sends nothing else: no time request, no name lookup, nothing in IPv6. Switching between `privacy` and `ghost` mode does not count as an answer. USB stays open until you choose a mode yourself, so that files can be plugged in; `shadow-mode privacy` closes it.

**Before ShadowOS runs, the computer's own firmware may use the network.** Many look for a system to start from it ("network boot", "PXE"), and that request carries the card's real address. No system on a stick can prevent that. Switch network boot off in the firmware's settings, or plug the cable in once the desktop is there.

The boot menu has an entry that starts without Tor right away. An installed system starts in the mode it was switched off in, which is `normal` at first.

`tests/boot-test.sh` with `BOOT_TEST=wire` records everything the machine sends from the moment it is switched on. Meanwhile the live user and root try to get out in every way a program would.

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

The mode survives a reboot. `shadowos-mode-restore.service` loads the firewall again before the network comes up and before anything that uses it (NetworkManager, wpa_supplicant, dnscrypt-proxy) is started, and after `nftables.service`, whose rule file may flush every table.

These modes cannot ask a time server, and Tor does not connect when the clock is too far off. When Tor has not connected and names the clock as the reason, privacy mode and `shadow-mode status` say so, with the time the machine has and the commands that set it. A computer shared with Windows usually keeps its clock in local time, so there it is worth a look.

The mode on record is checked against the kernel, not trusted. Each time they run, `shadow-mode status` and the mode pill in the bar first ask whether the firewall is there, with a packet that only its rules answer and that never leaves the machine. If it is there, they try to send one past Tor. If the firewall is missing or the packet gets out, the pill turns red and reads "privacy is OFF". `shadow-mode check` gives scripts the same answer as an exit status.

`tests/tor-firewall-test.sh` measures all of the above instead of reading it off the rules: it builds a machine and a network out of two network namespaces, loads the rules, tries to get out in each of these ways, and counts what arrives on the other side. It needs root, `nft` and `socat`, and touches nothing outside its namespaces.

`tests/tor-first-stream-test.sh` does the same with the real Tor in place of stand-ins: the `tor` that is installed, the ISO's `torrc` and the same rules, in a namespace with no way out. It checks that the local network never reaches Tor, that a `.onion` name gets a stand-in address and Tor knows the site again when the connection arrives, and that the connections Tor turns away do not bring it down. That last one is not a given. Tor 0.4.9 crashes if the first connection it is handed after starting is one it refuses on its transparent port, and a port scan of the machine is such a connection. `tor.service` therefore runs `shadowos-tor-first-stream` each time Tor has started, which makes one request Tor accepts and withdraws it before anything can be sent. The test starts by saying whether the installed Tor still needs that.

```bash
sudo tests/tor-firewall-test.sh
sudo tests/tor-first-stream-test.sh
```

What these modes do not do: isolate applications from each other the way separate virtual machines do, or stop a program from telling a website who you are. A browser that is not Tor Browser is recognisable as itself even through Tor, so use Tor Browser for the web (below). The network you are on can see that you are using Tor unless you set up bridges (below). Signing in to a Wi-Fi network's login page has to be done in `normal` mode.

### What ghost mode keeps off the disk

Ghost mode is privacy mode with nothing kept. While it is on, six places that would record what you did are in memory instead of on the disk, and what was written to them is gone when the mode ends or the machine is switched off. What was on the disk before is not touched, and is there again afterwards.

| In memory while the mode lasts | What it would otherwise keep |
|---|---|
| Your home directory | Your files, the browser's profile and history, the shell's history, what programs remember |
| The system log | What every program and service reported |
| The audit log (`/var/log/audit`) | Every service started, every `sudo`, every login. It is still kept for the session (`ausearch` reads it) and ends with it. At a boot in ghost mode it is in memory before the audit service starts |
| `/var/tmp` | Temporary files that are meant to outlive a reboot |
| NetworkManager's records (`/var/lib/NetworkManager`) | Which networks gave this machine an address and when, and which Wi-Fi access points it has seen |
| The Wi-Fi networks joined and the connections saved (`/etc/NetworkManager/system-connections`) | Each network's name and password. The ones known before the mode still work during it; one joined during it is forgotten when it ends |

The in-memory home starts as a new account's does. Programs that were already running when the mode was switched on go on working in the real home until they are closed, so log out and in again to work in the new one. It is its owner's alone to read (mode 700), and nothing in it can be a device file or run as root.

What it does not do:

- **Leaving the mode disconnects from a Wi-Fi network joined during it**, because that network is forgotten. Join it again afterwards to keep it.
- **Tor keeps its state** (`/var/lib/tor`), on purpose: the relays it has chosen to enter the network through are meant to stay the same for months, and choosing new ones every session would make you easier to trace, not harder.
- **What you save outside your home directory is saved.** Another disk, a USB stick, `/opt`, `/etc`: those are written as usual.
- **It does not hide that it was used.** The disk of an installed system shows that ShadowOS is on it, and the mode's own record (which mode is on, the settings it changed and put back) is on the disk so that a reboot comes back up in ghost mode. A live USB with nothing installed leaves nothing on the computer in any mode.
- **Memory is not written out.** ShadowOS uses compressed memory (zram) for swap and no swap on the disk. If you add a swap partition or file, what is in memory can be written there.

The boot test holds the mode to this. While ghost mode is on it keeps a file, writes a temporary one, logs a line, starts a service and logs in, and then looks at the disk underneath through a second view of the filesystem: nothing may have been written there but Tor's state and the clock, and no file on it may hold a word of the session. After the mode ends it checks that the real home is back with what was in it, and that the audit log is written to the disk again.

### When a live session ends

A live session is in memory and nowhere else: ShadowOS writes nothing to the stick, and nothing to the computer's own drives unless you open one. When the session ends, that memory is wiped and the computer switches off. There are two ways to end it:

- **Pull the stick out.** It takes a few seconds and asks nothing. What you had not saved to another drive is gone.
- **Shut down or restart** as usual.

`shadowos-wipe` does it, a small program that is locked in memory from the start of the session, because once the stick is out nothing can be read from it any more. It ends every program, empties every file system that is in memory, with your home directory in it, clears the swap (which is in memory too), unmounts your own drives, closes encrypted ones so that the kernel drops their keys, and cuts the power. The kernel overwrites each piece of memory with zeros as it is given back.

What it does not do:

- **Nothing can run while the computer sleeps.** If the stick is pulled out of a sleeping computer, memory is wiped when it wakes up, not before. Shut down instead of closing the lid when it matters.
- **Pulling the plug, or holding the power button, wipes nothing.** Memory fades by itself within seconds to minutes, more slowly when it is cold.
- **A drive you have open is unmounted, with up to six seconds to finish writing.** A large file that is still being copied to it is cut short.
- **Memory outside the computer's own is not reached**: a graphics card's, or a drive's. It goes when the power does.
- **The first program, systemd, cannot be ended.** The names of services and of drives that were mounted stay in its memory until the power is off.

An installed system does not do this: its files are on its disk, which is what the encryption is for.

### USB devices

With no mode on, USB is not restricted: USBGuard is installed but not running, and is not started at boot. `privacy` and `ghost` start it, and stop it when they end.

- In `privacy` mode, what is connected when the mode is switched on carries on working. Anything plugged in after that is blocked, keyboards and mice included, since a stick that types announces itself as a keyboard. A hub is let in, and what is plugged into it is judged in its own right. A device that is unplugged and plugged in again counts as new.
- In `ghost` mode the devices in use at that moment are written down, and only those are allowed. One of them can be unplugged and plugged back in where it was; nothing else is let in, a hub included. The list holds until the mode ends, restarts included.
- After a restart in either mode, what is connected as the machine starts works, whether it is on the list or not: a machine that let in nothing new then could end up without a keyboard. Do not leave a stick in it that you do not know.
- To let one device in while a mode is on, `usbguard list-devices --blocked` shows what was blocked and `usbguard allow-device <number>` lets it in until it is unplugged. The live user and members of `wheel` can do this without `sudo`.
- A device that was blocked stays blocked when the mode ends, and `shadow-mode` says how many there are. It does not start working at a moment nobody chose: unplug it and plug it in again. For the same reason, switching a mode on does not let in a device that an earlier one blocked.
- Leaving the mode puts the USB controllers back as they were. USBGuard leaves them holding new devices back when it stops, so that a daemon that dies does not open the machine; the mode undoes that when it stops the daemon itself.

The policy is `/etc/usbguard/rules.conf`, and the daemon's settings are in `usbguard-daemon.conf` beside it. USBGuard refuses to start unless both are readable by root alone, so the image ships them that way. If you enable `usbguard.service` yourself, it is yours: the modes use it as they find it and leave it running.

### Tor Browser

`shadow-torbrowser` starts the Tor Project's own browser: `Windows + Shift + B`, "Tor Browser" in the launcher, or the entry in `Windows + I`. It is in the image, in the release that was current when the image was made, and comes along when ShadowOS is installed to a disk. A system that was installed without it is offered it at the first start (about 150 MB). Either way it is installed only with a good signature by the Tor Browser Developers' key, `EF6E 286D DA85 EA2A 4BA7 DE68 4E2C 6E87 9329 8290`, which ships in `/usr/share/shadowos/tor/`.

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
| `shadow-bridges menu` | The same three choices in a menu ("Tor bridges" in `Windows + I`); your own bridges are taken from the clipboard |

- **Where to get your own.** The built-in bridges are public, and a network that censors thoroughly blocks them too. Bridges from <https://bridges.torproject.org> (choose obfs4), or by mail to `bridges@torproject.org` from a Gmail or Riseup address, are handed out a few at a time for that reason. Get them before you need them: the site is itself blocked where Tor is.
- **Set them before you switch the mode on.** On a live system that is before you connect: it waits for you. Until bridges are set, the system's Tor connects to the public relays directly, and that first attempt is what shows a network that this machine uses Tor. Tor is not running in `normal` mode, and the setting holds in every mode, so on a network where Tor must not be seen: `sudo shadow-bridges use ...` first, `shadow-mode privacy` after.
- **Only obfs4 bridges and plain ones are taken.** snowflake, meek, webtunnel and conjure bridges first look up a name or talk UDP outside Tor, and the firewall of `privacy` and `ghost` mode lets Tor's user make TCP connections and nothing else. `shadow-bridges` refuses them and says why. obfs2, obfs3 and scramblesuit are refused because they no longer hide anything.
- **What it changes.** A block in `/etc/tor/torrc` between two marker lines, and nothing outside it. The file is replaced only by one that `tor --verify-config` accepts, and a running Tor is restarted; the firewall stays up meanwhile, so nothing leaves while Tor is down. The setting holds in every mode and after a reboot. If your `torrc` already has bridge settings of its own, the command leaves the file alone and says so.
- **The transport** is lyrebird, the Tor Project's own build, taken from their signed Tor Expert Bundle when the `shadowos-tor-transports` package is built, which the image build does too. Arch has no package of it. Tor starts it as a child, as the `tor` user, which is how its connections pass the firewall.
- **Tor Browser in `normal` mode** runs its own Tor and does not see these bridges. Set them in the browser there.
- **What a bridge does not do.** The bridge's operator sees your address, as the operator of any first relay does. obfs4 hides what the traffic is, not that there is traffic, how much, or when. Someone who gets the address of a bridge can check that it is one.

### VPN

`shadow-vpn` does two things. It keeps a record of which VPN providers have kept their promises, with a source for every line, and will not set up one that has not. And it connects a WireGuard tunnel so that nothing leaves the machine around it.

A VPN does not make you anonymous. It moves what your internet provider could see to the VPN company, and "we keep no logs" is that company's promise about itself. For anonymity use `privacy` or `ghost` mode, which send everything through Tor. A VPN is for the other modes.

| Command | What it does |
|---|---|
| `shadow-vpn list` | Every provider on record, by verdict |
| `shadow-vpn why <provider>` | What is on record about one, with dates and sources |
| `shadow-vpn criteria` | How the verdicts are reached |
| `shadow-vpn check <file>` | Whose configuration a file is, and the verdict on them |
| `sudo shadow-vpn import <file> [name]` | Checks a WireGuard file, then installs it |
| `sudo shadow-vpn up [name] [--lan]` | Connects, and locks the machine to the tunnel |
| `sudo shadow-vpn down` | Disconnects and opens up again |
| `shadow-vpn status` | What is installed, connected and locked |
| `sudo shadow-vpn lock on` / `lock off` | Stays closed while no tunnel is up, restarts included |
| `sudo shadow-vpn forget <name>` | Removes a tunnel that was installed |

- **The record** is `/usr/share/shadowos/vpn/providers.json`: 50 providers, each with who owns it, a verdict, and the evidence for it, one dated claim and one source at a time. It carries the day it was last reviewed.
  - `vetted`: who owns and runs it is public, an independent firm has examined it and anyone can read the report, its apps are open source, it gives you a plain WireGuard file, and where its promise met a real test (a search, a seizure, a court) nothing that identifies customers came out. Four at the last review: Mullvad, Proton VPN, IVPN and Windscribe.
  - `caution`: nothing below is on record against the service itself, but there is something you should know first, and the entry says what: no public audit, a serious security incident, an owner whose other products are on the avoid list, or no way to use it on Linux without its own app.
  - `avoid`: on record, with a source, for handing over or leaking logs it said it did not keep, for selling or sharing what its users did, for reading or altering their traffic or reselling their connections, for hiding who runs it, for enforcing state censorship where others refused, or for being malware or a service run for criminals. Most of this list is free VPN apps.
  - A provider that is not listed has not been looked at. That is not a verdict in either direction. Where a company disputes a finding, or settled charges without admitting them, the entry says so.
- **`import`** takes the WireGuard file a provider gives you. It tells whose it is from the name of the server the file connects to (or, as a hint only, from the tunnel's DNS address), refuses a provider marked `avoid`, leaves out any line that would run a command as root (`PreUp`, `PostUp`, `PreDown`, `PostDown`, `SaveConfig`), and installs the rest as `/etc/wireguard/<name>.conf`, readable by root only. A file whose owner cannot be told is installed on your word, and the command says so. `check` recognises OpenVPN files too; `import` installs WireGuard ones only.
- **What `up` guarantees.** From then on the only things that leave the machine are what goes into the tunnel and the tunnel's own packets to its server's address and port, plus DHCP and IPv6 neighbour discovery so that the link stays up. Everything else is refused, and the program that tried is told at once:
  - anything sent after the tunnel has dropped, been taken down by something else, or failed to come up while a lock was held;
  - IPv6 when the tunnel carries only IPv4, and the other way round;
  - name lookups sent anywhere but into the tunnel, the local network's resolver included;
  - what this machine passes on for virtual machines and containers, unless it goes into the tunnel;
  - a tunnel to a provider marked `avoid` that was put in `/etc/wireguard` by hand.
- **`--lan`** also lets you reach the network you are plugged into (printers, a NAS) and virtual machines on this machine. Name lookups stay refused there.
- **The server's name is looked up once**, before the lock closes, and its address is kept in `/var/lib/shadowos/vpn`. Reconnecting, and connecting after a restart with the lock on, need no lookup outside the tunnel.
- **Name lookups.** If the file names a DNS server, `up` has `resolvconf` set it, and names are then looked up through the tunnel at the provider's resolver. If `resolvconf` is not installed, or will not replace an `/etc/resolv.conf` it did not write, the tunnel comes up without that setting and the command says so: names are looked up the way they were before, by dnscrypt-proxy on this machine in ShadowOS's own setup, and its traffic goes through the tunnel like everything else. If the resolver the machine is left with can be reached neither through the tunnel nor on the machine itself, `up` warns that names cannot be looked up.
- **`lock on`** keeps the machine closed between tunnels too, and from boot: `shadowos-vpn-killswitch.service` loads the lock before the network comes up, and a drop-in for `nftables.service` loads it again whenever that service has run. With no tunnel installed, nothing at all can leave.
- **With `privacy` and `ghost` mode.** Those modes take the tunnel down, and their Tor-only firewall takes the lock's place. If a tunnel was connected or the lock was on when the mode began, the machine comes out of the mode closed, and stays closed until `shadow-vpn up` or `shadow-vpn down`.
- **It replaces the old kill switch**, which let name lookups go to any server and any UDP packet go to the usual VPN ports. `shadowos-vpn-killswitch enable` and `disable` still work, and now load and unload this lock.
- **It does not call `wg-quick`.** `shadow-vpn` sets the tunnel up itself, the way `wg-quick` does: the interface, its addresses, its routes and the rules that keep the tunnel's own packets out of the tunnel. ShadowOS runs AppArmor, whose profiles let `wg-quick` and `wg` open tunnel files in `/etc/wireguard` and nowhere else, so `shadow-vpn` hands `wg` the settings through a pipe, with each server's name already replaced by its address. No second file with the key in it is written, and nothing in a tunnel's file is ever run as a command.
- **What it does not do.** The VPN company still sees your address and where your traffic goes; choosing a company with a good record is all the record can do about that. It does not chain providers: a multi-hop tunnel is a file the provider gives you (Mullvad and Proton VPN do). It does not connect at boot by itself. And the record is only as current as its review date: an audit shows one moment, and a company can change owners the week after.

`tests/shadow-vpn-test.sh` measures the lock the way the Tor tests measure theirs. It checks the record's form, then sets up a machine, a router and three real WireGuard servers in two network namespaces (a vetted provider's, a nameless one, and one marked `avoid`), runs `shadow-vpn` on the machine as on a real one, tries to get out in each of the ways above, and counts what arrives on the other side, outside a tunnel or through which one. It needs root, `nft`, `wg-quick`, `jq` and `socat`, and WireGuard in the kernel (or a userspace one named in `WG_QUICK_USERSPACE_IMPLEMENTATION`).

```bash
sudo tests/shadow-vpn-test.sh
```

## The guide

At the first login a window opens that shows how to use ShadowOS: the keys, going online, the modes, and in the live session its password. Its buttons open the real thing. Once it has been closed it stays away; `Windows + F1`, the question mark in the bar or "Welcome guide" in the settings open it again. It is `shadowos-guide`, a window of its own that needs neither a terminal nor a graphics card. What it says when it cannot open is in the journal:

```bash
journalctl -t shadowos-welcome -t shadowos-guide
```

## The living background

The desktop's background is not a picture of something else. It is `shadowos-sky`, which draws what this machine is connected to while it happens, as a night over still water:

| In the picture | What it is |
|---|---|
| The light at the bottom, in the mode's colour | This machine |
| A lantern beside it, with a name under it | A program that holds a connection. What another account holds stands under that account's name |
| A star | A place on the internet that a program is connected to. White where the port is one that is normally encrypted, amber where it is not (port 80, for one), rose where the other side connected to this machine. It grows with what it has carried |
| A light on the far shore | A machine on the local network |
| A thread from a lantern to a star | One connection. In dashes while nothing has answered, dotted for UDP, where the kernel keeps no count of what is carried |
| A bead running along a thread | That connection is carrying something right now. The more it carries, the more beads |
| A ring marked "tor", in privacy and ghost mode | Tor. Every thread ends there, and one leaves it, to Tor's guard. In privacy mode the places behind it are rings, not stars, because they cannot see this machine. In ghost mode they are not drawn |

A connection that has ended leaves its star to fade for fifteen minutes. Then it is forgotten. Ghost mode forgets at once. One too short to be caught between two looks is seen all the same, because the kernel reports every connection that ends: it shows as a single bead from this machine towards its place.

Nothing in it is invented: a star is there because the kernel lists a connection to that place, and for no other reason.

### Turning it down, and off

```bash
shadowos-wallpaper live      # the living background
shadowos-wallpaper calm      # the same picture with nothing moving in it
shadowos-wallpaper still     # off: an ordinary still picture
shadowos-wallpaper status    # which is chosen, and what is drawing now
```

`Windows + W` turns it off, and on again as it was. The choice is kept in `~/.config/shadowos/wallpaper` and holds for every session after.

It also steps back without being asked:

- **In gaming mode** it stops asking the kernel and sends nothing to the screen.
- **On battery** and **in a virtual machine** it is calm. Without a graphics card every frame is the processor's work, which is why the rest of the desktop has its animations off in a virtual machine too.
- **Where the compositor has to work hard for the beads** (over 15% of a processor core for four seconds), the beads rest for 30 seconds, and twice as long each time it is no better after, up to 15 minutes.
- **Where the background is covered or the screen is off**, nothing is drawn.
- **Where it cannot run at all** (the compositor will not give it the background, or the kernel will not list connections), the still picture is shown in its place.

### What it costs

It asks the kernel once a second, and once every three seconds when nothing has changed for a while. The picture is drawn again only when the answer has changed, beads are drawn only while something is carried, and the compositor is handed only the pixels that changed. It needs no graphics card.

Measured at 1920×1080 on a machine without a graphics card, with a compositor that draws in software, as shares of one processor core:

| | The background | The compositor, for the background |
|---|---|---|
| Nothing connected | under 0.1% | nothing measurable |
| 15 connections, all carrying | about 1.1% | about 2.8% |
| The same, calm | about 0.35% | under 0.05% |
| Gaming mode | under 0.01% | nothing measurable |

It holds 45 to 55 MB of memory at that size, 8 to 16 MB of it the frames it shares with the compositor. A larger screen takes more: a frame is four bytes to the pixel.

These figures have not been taken on a machine with a graphics card yet, where the compositor's part is the card's. If the desktop feels slower with it than without, `shadowos-wallpaper calm` takes the moving part away and `shadowos-wallpaper still` all of it.

To measure it on your own machine:

```bash
shadowos-wallpaper still
SHADOWOS_SKY_COST=1 shadowos-wallpaper live
journalctl -t shadowos-sky -f
```

Every 30 seconds it then writes how often it looked, how many pictures and frames it drew, and the time each of the three took in all. `shadowos-sky --status` says in words what it sees, and `shadowos-sky --snapshot sky.png` draws one picture of it into a file.

### What it does not do

- It runs as the logged-in user, with no root helper. Which connections there are is something the kernel tells any account that asks.
- It opens no connection, looks no name up and sends nothing anywhere.
- No address and no host name is drawn or printed. Where in the sky a place lies comes from its address and a key of 16 random bytes that is made on the first start (`~/.local/state/shadowos/sky.key`), so the same place is in the same spot on this machine and somewhere else on every other.
- That key is all it writes to disk. What it has seen is in memory and nowhere else.

The names of programs are in the picture, so a screenshot of the desktop shows which programs were connected, though not to where.

Limits worth knowing:

- White and amber are judged by the port alone. Amber says "a port that is normally not encrypted", not "somebody is reading this".
- ShadowOS blocks no trackers, so none are drawn as blocked. What does show is a connection that was never answered: its thread stays in dashes.
- A VPN tunnel is not drawn as one.

## Local AI

AI is off until you want it. `shadowos-ai-setup` (or a yes to the last question of `shadowos-setup`) looks at the PC, names the model that suits it, and downloads that one after you agree. It is for an installed system: the live one keeps everything in memory, and there it only tells you which model it would be.

| Your PC | The model it picks | Download |
|---|---|---|
| Graphics card with 10 GB or more | `gemma4:12b` (Google) | 8.0 GB |
| Graphics card with 8 GB | `qwen3.5:9b` (Alibaba) | 6.6 GB |
| Graphics card with 6 GB, or no card and 8 GB of memory | `qwen3.5:4b` (Alibaba) | 3.4 GB |
| No card, and 6 GB of memory | `qwen3.5:2b` (Alibaba) | 2.7 GB |

- The setup asks Ollama itself which cards it can work with and how much memory they have, and leaves 1 GB of a card to the desktop. Cards from AMD, Intel and NVIDIA are used through the open Vulkan drivers on the image. Graphics that are part of the processor have no memory of their own, so there the processor does the work, with a smaller model.
- When the model is there, the setup asks it a question and tells you what it said, how fast, and whether it ran on the card.
- `Windows + Space` asks the model something, and the AI page in ShadowCypher uses it too. If you have several, the one you downloaded last answers.
- `shadowos-ai-setup --show` only looks. `shadowos-ai-setup NAME` downloads a model you name, from `ollama.com/library` or, as `hf.co/<who>/<model>`, from Hugging Face.
- `shadowos-ai-setup --off` switches AI off again, and `--remove` deletes the models as well.

What you ask stays on the machine: the model runs on it, and Ollama listens on `127.0.0.1` only. Ollama as it comes also asks `ollama.com` every four hours which models to recommend, in a request signed with a key that belongs to your machine alone. ShadowOS switches that off (`OLLAMA_NO_CLOUD`), together with every model that would run on Ollama's servers. The download of a model is the one time it goes online, over whatever connection you have at that moment, which is Tor in privacy and ghost mode.

## Personal setup

`shadowos-setup` asks four things and applies them: the mode the machine starts in, which of Quad9's encrypted DNS services to use (nothing blocked, which is the default, or sites known for malware and phishing blocked), which optional apps to install, and whether to set up local AI. Nothing is downloaded unless you pick apps or AI. The answers are saved to `~/.config/shadowos/setup.conf`; copy that file to another machine and run `shadowos-setup --apply FILE` to get the same setup there. It is also in the settings menu.

## Live session login

The live user is `shadow`, and the live session logs it in by itself, again after a logout. Its password is made up at every start, so nobody else with a copy of the same ISO knows it. The welcome guide shows it, and the settings (`Windows + I`) and `/etc/shadowos/live-password` again later; `sudo` and the screen lock ask for it. The root account is locked; use `sudo`. SSH is off by default and only accepts keys when you turn it on.

## Letting somebody help you

`shadow-help-me` lets somebody you trust log in to this machine for a while: 60 minutes, or the number you give it, up to 240. It starts an SSH server for that alone, which listens inside the machine and is reached through a Tor onion service, so no port is open to the network and your address is not given away. It prints three things to read out to them: the onion address, your user name and a one-time password. They need a machine with Tor.

They get your account, with everything in it, and with the one-time password they can use `sudo` as you can. Until the session ends, that password is also yours, for the screen lock and `sudo`. `shadow-help-me-stop` ends it at once, logs them out and gives you your own password back; so do the end of the time and a restart.

An installed system has no automatic login. Its login screen starts with the name of the account that logged in last, or of the only account there is, and the name can be typed over.

The login screen (SDDM) does not run as root. It is shown in cage, a program of a few thousand lines that shows one window, as the user `sddm`, without X and without the graphics card (`shadowos-greeter`). SDDM would otherwise start an X server for it that runs as root.

## Themes and wallpapers

The wallpapers and the Plymouth, GRUB and SDDM themes are committed as images under `branding/` and `profile/airootfs/usr/share/`. The scripts that used to generate them were removed with the rest of the project's Python, so edit the images directly.
