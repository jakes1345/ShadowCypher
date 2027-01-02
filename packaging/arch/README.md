# ShadowOS pacman repository

A signed pacman repository for installing ShadowOS packages on an existing Arch system. The packages are built from the PKGBUILDs in this directory by the `publish-arch.yml` workflow. The ShadowOS ISO is built from the same packages (`shadowos/build.sh`). A system installed from it is not updated from this repository, but from releases that hold these packages and Arch's together (`packaging/release/README.md`).

## Setup

`install.sh` does the setup in one go. Read it first, then:

```bash
curl -fsSL https://shadowcypher.site/arch/install.sh | sudo bash
```

It imports the signing key, writes `/etc/pacman.d/shadowos-mirrorlist`, adds a `[shadowos]` section to `/etc/pacman.conf` and runs `pacman -Sy`. Pass `--meta` (`sudo bash -s -- --meta`) to install `shadowos-meta` as well.

By hand:

```bash
# 1. Import and locally sign the key
curl -fsSL https://shadowcypher.site/arch/shadowos.gpg | sudo pacman-key --add -
sudo pacman-key --lsign-key 3ACC49288AC4F3BCBE1CDE98D9F1D18F1313F083

# 2. Add the repo to /etc/pacman.conf
sudo tee -a /etc/pacman.conf <<'EOF'

[shadowos]
SigLevel = Required DatabaseOptional
Server = https://shadowcypher.site/arch/$repo/$arch
EOF

# 3. Sync
sudo pacman -Sy
```

## Packages

| Package | Contents |
|---|---|
| `shadowos-keyring` | The repo signing key |
| `shadowos-mirrorlist` | Server list for the repo, and the addresses of ShadowOS's releases for systems installed from the ISO |
| `shadowos-meta` | Depends on the packages below and on the programs from Arch's repositories they are set up around (the hardened kernel, Hyprland, Tor, LibreWolf and so on). Everything it names is also on the ISO |
| `linux-hardened`, `linux-hardened-headers` | ShadowOS's kernel. It has the name of Arch's, and on an Arch system pacman takes the one whose repository comes first in `/etc/pacman.conf`; for this one: `sudo pacman -S shadowos/linux-hardened` |
| `shadowos-base` | sysctl hardening, a kernel module blacklist, polkit rules, the mode scripts, the ShadowOS identity (`/etc/os-release`), `shadowos-harden`, and the image's own settings, for systems that were installed from it |
| `shadowos-branding` | Wallpapers and the Plymouth, GRUB and SDDM themes |
| `shadowos-tools` | The scripts from the ISO's `/usr/local/bin`, in `/usr/bin`: `shadow-mode`, `shadow-update`, `shadow-settings`, `shadow-term`, `shadow-leak-test`, `shadowos-diag`, `shadow-torbrowser`, `shadow-bridges`, `shadow-vpn` and the rest, with their systemd units and polkit actions, and the record of VPN providers `shadow-vpn` reads |
| `shadowos-tor-transports` | lyrebird, the program Tor needs for obfs4 bridges, and the Tor Project's list of built-in bridges, both from their signed Tor Expert Bundle. Used by `shadow-bridges`. |
| `shadowos-hyprland-config` | The desktop: the "Hyprland (ShadowOS)" login session and the Hyprland, Waybar, Mako, Wofi, terminal and Zsh configuration, with everything they start as dependencies |
| `shadowos-firefox-config` | Privacy settings for Firefox, for every account, in `/etc/firefox/defaults/pref/shadowos.js`. They are defaults: what you change in the browser yourself stays. Video calls in the browser need `media.peerconnection.enabled` set to `true`. The ISO and `shadowos-meta` use LibreWolf; its settings come with the ISO |
| `shadowos-fastfetch` | Fastfetch banner with the ShadowOS logo |
| `shadowcypher` | The Qt6 desktop app, its daemon and runtime |
| `rnp` | RNP, the OpenPGP library Thunderbird uses, which the desktop app needs for end-to-end encrypted chat, mail and Drive. Arch has no package of it, so it is built from RNP's release here, before `shadowcypher`, and installed on the build machine so `shadowcypher` can compile against it (`BUILD_DEPENDENCIES` in `build-repo.sh`) |
| `shadowos-sky` | The living desktop background: draws what the machine is connected to, as it happens. `shadowos-wallpaper` starts it, and `shadowos-wallpaper still` turns it off |
| `shadowos-guide` | The window that shows how to use ShadowOS. It opens by itself at the first login, and again with Windows + F1 or the question mark in the bar |
| `shadowos-wipe` | For the live system: when the stick is pulled out, and at every shutdown, it empties memory and cuts the power. On an installed system it does nothing |

The packages take their files from `shadowos/profile/airootfs`, `shadowos/sky/`, `shadowos/guide/`, `shadowos/wipe/` and `shadowcypher-qt/`, so they carry what the ISO carries. `shadowos-tools` packages every script in the ISO's `/usr/local/bin`, so a script added there reaches installed systems without a packaging change. They are installed in `/usr/bin`, and the build rewrites the paths in the configuration, the units and the scripts to match (`airootfs.sh`). The ISO installs the packages instead of copying those files in. Two it leaves out: `shadowos-meta`, because the image names its own packages, and `shadowos-firefox-config`, because its browser is LibreWolf.

No package enables a service. The units are there to turn on:

- `shadowos-mac-randomize`: random MAC addresses at boot.
- `shadowos-vpn-killswitch`: let nothing leave the machine except through a VPN tunnel, from boot. `sudo shadow-vpn lock on` turns it on and `lock off` turns it off.
- `shadowcypher-daemon` (a user unit): run the app's daemon from login. The app starts it by itself otherwise.

## What installing changes

Almost nothing takes effect by being installed: the configuration is for accounts created afterwards, the desktop is a session you pick, and the units are off, with the exceptions listed here.

- **The system calls itself ShadowOS.** `shadowos-base` points `/etc/os-release` at `/usr/share/shadowos/os-release`. It only does that when the link is still the one Arch made; a file or link of your own stays. To go back, run `sudo ln -sfn ../usr/lib/os-release /etc/os-release`. Later upgrades leave your choice alone, and removing the package restores Arch's link. The hostname is never touched.
- **On a system that was installed from the ShadowOS image, the image's settings are kept up to date.** The image has settings in `/etc` that no package can own, such as the firewall's rules and the DNS resolver's file. `shadowos-base` has the current ones in `/usr/share/shadowos/image`, and at every upgrade `/usr/lib/shadowos/image-settings` puts them in place and names what it changed. What you changed is yours: a file you edited stays, and is named when ShadowOS has something new for it; a file you deleted stays deleted; the DNS service chosen in `shadowos-setup` and the bridges set with `shadow-bridges` are kept. When Arch has a new version of a file that ShadowOS has its own of, the `.pacnew` that pacman leaves for you to merge is removed, and named; next to a file you edited it stays. On every other system this does nothing.
- **`shadowos-firefox-config` changes Firefox for every account**, also ones that are already there, from its next start. The file is yours to edit; pacman keeps your version on upgrades.
- **The sysctl settings** in `/etc/sysctl.d/99-shadowos.conf` apply from the next boot. The file is yours to edit; pacman keeps your version on upgrades.
- **Two units run at every boot, two run after `nftables.service` and one after `tor.service`.** They do nothing until you use the feature they belong to.
  - `shadowos-mode-restore.service` loads the Tor-only firewall again before the network comes up, if the machine was switched off in `privacy` or `ghost` mode. Without it a reboot would leave the machine saying "privacy" with nothing behind it.
  - A drop-in for `nftables.service` loads that firewall again whenever the service has run, because a rule file that starts with `flush ruleset` removes it. In any other mode it does nothing, and your rule file is not touched.
  - A second drop-in for `nftables.service` does the same for the VPN lock (`shadow-vpn lock restore`). It does nothing unless a tunnel is connected through `shadow-vpn` or `shadow-vpn lock on` is in force.
  - `shadow-help-me-boot.service` ends a `shadow-help-me` session that a restart interrupted.
  - A drop-in for `tor.service` runs `shadowos-tor-first-stream` each time Tor has started, if you run Tor. Tor 0.4.9 crashes when the first connection it is handed is one it refuses on its transparent port (anything that connects to the port directly, such as a port scan of the machine). The script makes one SOCKS request that Tor accepts and closes it at once; nothing is sent anywhere. To switch it off, mask the drop-in: `sudo ln -s /dev/null /etc/systemd/system/tor.service.d/shadowos-first-stream.conf`.

  To switch one off: `sudo systemctl mask <unit>`.
- **Tor Browser and bridges change something only when you ask.** `shadow-torbrowser` installs the Tor Project's browser into `/opt/shadowos/tor-browser` and keeps its downloads and a refreshed copy of their signing key in `/var/lib/shadowos/torbrowser`; `shadow-torbrowser remove` deletes both. `shadow-bridges` writes a marked block into `/etc/tor/torrc`, and `shadow-bridges off` takes it out again. `shadow-mode privacy` adds a SOCKS port for the browser to `torrc` (`127.0.0.1:9152`) next to the settings it already added. The packages themselves put nothing there.
- **The same goes for `shadow-vpn`.** `import` writes `/etc/wireguard/<name>.conf` and `forget` deletes it; `up` keeps the address it found for the tunnel's server in `/var/lib/shadowos/vpn`. Its firewall table (`inet shadow_vpn`) exists only while a tunnel is connected or `lock on` is in force, and it is a table of its own: your rule file is not touched. `up` needs `wireguard-tools`, and `openresolv` for a tunnel that sets its own DNS server; both are optional dependencies. `shadowos-vpn-killswitch enable` used to load a table that let name lookups and the usual VPN ports out to anywhere. It now loads this lock, which lets out nothing but the tunnel.

## The desktop on an existing system

Pick **Hyprland (ShadowOS)** on the login screen. The stock Hyprland session stays as it was.

The session never replaces a config you wrote.

- **An account with no Hyprland config** gets the ShadowOS one from `/etc/skel`, and with it the lock screen, wallpaper, bar, notifications, terminals and launcher, each only where the account has no config for that program. An untouched `hyprland.lua` that Hyprland generated by itself counts as no config.
- **An account with its own `~/.config/hypr/hyprland.lua`** keeps all of it, and the session starts Hyprland with that. To switch to the ShadowOS desktop, move yours aside and log in again, or copy the files yourself: `cp -r /etc/skel/.config/hypr ~/.config/`.
- With the ShadowOS config, the session writes `hardware-adjustments.lua` and `mode.lua` next to `hyprland.lua` at every login. Personal changes go in `~/.config/hypr/user.lua`, which is loaded last.
- A package update changes `/etc/skel`, not the copy in a home directory. Compare the two when you want the newer defaults.
- The shell setup is not applied to an existing account. To use it: `cp /etc/skel/.zshrc ~/` and `chsh -s /usr/bin/zsh`.

Accounts created after the packages are installed get all of it from `/etc/skel`.

On a system installed from the ISO the same session script deploys the config from `/etc/shadowos/desktop` at every login. The packages do not ship those copies, which is what keeps it from doing that here. On the ISO those copies are links to the packaged files in `/etc/skel`, so an update of `shadowos-hyprland-config` reaches every account there at its next login.

## Hardening logins

The ISO's SSH and lockout settings are not active on an installed system until you ask:

```bash
shadowos-harden                  # what is applied, and what would change
sudo shadowos-harden apply       # both, or name one: ssh, faillock
sudo shadowos-harden undo
```

- **ssh** writes `/etc/ssh/sshd_config.d/50-shadowos.conf` from `/usr/share/shadowos/hardening/sshd.conf`: keys only, no root login, fewer and shorter attempts, no forwarding of X11. It leaves password logins on unless the admin running it has an SSH key installed, leaves root logins alone unless you came in through `sudo`, and writes nothing if `sshd` does not accept the result. sshd uses the first value it reads, so a file of yours that sorts before `50-` still wins; the status output says where that happens. Keep the session you are in open until a second login has worked.
- **faillock** sets the ISO's values in `/etc/security/faillock.conf`: lock an account for 10 minutes after 5 failures in 15 minutes. root is never locked. Arch's own default is stricter in one respect, 3 failures. `undo` puts the file back as it was before the first `apply`.

## What is left out

Some of what the ISO does would break a system that was not installed from it. There these are not put in place:

- **The installer.** `shadowos-install`, `shadowos-install-to-disk`, the polkit action and the "Install ShadowOS" menu entry belong to the live medium.
- **`/etc/security/faillock.conf`** belongs to `pam`, and pacman refuses a package that brings a file another package owns. **The ISO's SSH drop-in** takes keys only, which would lock out an admin who logs in with a password. `shadowos-harden` is how a system that was not installed from the ISO gets both; it checks for a key first.
- **The process limit.** The ISO caps every user at 1024 processes, which a browser and an IDE together can exceed.
- **`/etc/hostname`.** The ISO's names the live system.
- **`/usr/local/bin`.** It belongs to the admin of an installed system, so the scripts the ISO keeps there are installed in `/usr/bin`.

## Building

On Arch, as a normal user who can `sudo pacman`:

```bash
packaging/arch/build-repo.sh /tmp/shadowos-repo
```

That builds all thirteen packages and the repository database, unsigned, into the directory you name. The script names every package that fails and writes nothing if one does. Before it writes the repository it:

- has pacman resolve every package against `[shadowos]` plus the official repositories;
- checks that no package ships a file another package owns;
- checks that every ShadowOS script the packaged configuration, units and scripts name by path is a file one of the packages installs;
- has Hyprland check the packaged `hyprland.lua` (`Hyprland --verify-config`) with each hardware profile and each mode colour. It installs `hyprland` for this if it is missing.

`SIGN_KEY=<fingerprint>` signs the result and has pacman verify it against the key in `shadowos-keyring/`.

Two packages download what they ship. `shadowos-tor-transports` takes the Tor Project's Tor Expert Bundle from `archive.torproject.org`. Its PKGBUILD pins the file's checksum and names the key that must have signed it; that key is in the package's `keys/pgp/`, and the build gives makepkg a keyring holding it and nothing else. To move to a newer bundle, raise `pkgver` and replace the checksum with the one in the Tor Project's signed `sha256sums-signed-build.txt` for that release.

`rnp` downloads RNP's release tarball from GitHub, pinned by its checksum. Upstream signs it with a v6 OpenPGP signature, which the GnuPG that makepkg uses cannot read, so makepkg does not check the signature. To move to a newer release, raise `pkgver` and replace the checksum after checking the new tarball's signature with a v6-capable tool (for example `sq verify` or `rnp --verify`).

Run like that, every package comes out at release 1. To build what the workflow would publish, with the versions users would see, point the script at the published repository:

```bash
PUBLISHED_URL=https://shadowcypher.site/arch/shadowos/x86_64 packaging/arch/build-repo.sh /tmp/shadowos-repo
```

A single package also builds on its own with `makepkg` in its directory.

## Versions

pacman upgrades a package only when its version goes up, so the build sets the release number (`pkgrel`) itself. It compares each package it has just built with the published one:

- **Same contents:** the published file is kept. A rebuild differs only in its timestamps, and pacman expects a file it has already downloaded not to change.
- **Different contents:** the package is published one release higher (`1.0-2` becomes `1.0-3`), and `pacman -Syu` picks it up.

"Contents" is every installed file with its mode and owner, the install script, and the package's metadata, such as its dependencies. Build dates and the packager do not count. A program must not carry its build time either, or every build of it is a new release. Pull requests build the compiled packages twice (`BUILD_TWICE=1`) and fail if the two differ.

So there is nothing to bump by hand. Change a file under `shadowos/profile/airootfs` or in `shadowcypher-qt/`, and the packages it ends up in get a new release when the change reaches `main`. The summary of a pull request's `Build packages` run shows which packages it changes.

- Leave `pkgrel` in the PKGBUILDs alone.
- Raise `pkgver` when a package deserves a new version number; its release starts again at 1. `pkgver` must never go down, and the build refuses if it does.

The release numbers live in the published repository, not in git. If the published database cannot be read, the build stops. Starting again at release 1 would hand users packages older than the ones they have.

The ISO build runs the same script, but what it builds goes into an image and is not published (`UNPUBLISHED=1`). There a package that is the published one is taken as published, and one that differs is numbered just below the next release: `1.0-8.1` where `1.0-8` is published, `1.1-0.1` for a version that is not published yet. The next release the repository publishes is then always newer than what a system installed from that image holds, so it is offered that release whatever the image was built from. Had the image taken `1.0-9` itself, a system installed from it would never be offered the published `1.0-9`.

## Publishing

`publish-arch.yml` runs the same script.

- On a pull request that touches the packages it builds them unsigned and publishes nothing.
- On `main` it signs them and publishes to the [`arch-repo`](https://github.com/jakes1345/ShadowCypher/releases/tag/arch-repo) release with `publish-release.sh`: the new package versions go up first, then the database, and then the versions they replace are removed. Packages that did not change are not touched.
- When no package changed, nothing is uploaded, the database included. The build keeps the published database and its signature in place of the ones it has just made, which would say the same thing in different bytes. It only does so when the published database lists exactly what the build lists and its signatures verify; otherwise the new one is published, which also repairs a published database that is incomplete or wrongly signed.

pacman fetches the database and its signature as two files, and a release replaces them one after the other. Someone who syncs in the second or so between can get "invalid or corrupted database (PGP signature)"; running `pacman -Sy` again clears it. That window only opens while a run is publishing a changed database.

The repository is not kept in git: `main` is protected, and `shadowos-branding` is larger than GitHub's 100 MB file limit. `https://shadowcypher.site/arch/shadowos/x86_64/` is a redirect to the release assets (`www/_redirects`), and `install.sh` and `shadowos.gpg` are served from `www/arch/`.

## Signing key

- Fingerprint: `3ACC49288AC4F3BCBE1CDE98D9F1D18F1313F083`
- UID: `ShadowCypher Packages <admin@shadowcypher.site>`

Packages and the repo database are signed in GitHub Actions with a key stored in the `APT_SIGNING_KEY` repository secret.
