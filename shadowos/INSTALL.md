# Installing ShadowOS

ShadowOS ships as a bootable ISO that doubles as a **live system** (try it without installing) and an **installer** for a permanent install.

## Quick install

### 1. Download the ISO

```bash
curl -fLO https://shadowcypher.site/downloads/shadowos-latest.iso
curl -fLO https://shadowcypher.site/downloads/shadowos-latest.iso.sha256
sha256sum -c shadowos-latest.iso.sha256
```

Expected: `shadowos-latest.iso: OK`

### 2. Write to USB (8GB+ drive)

```bash
# Linux / macOS — use the bundled helper
git clone https://github.com/jakes1345/ShadowCypher
cd ShadowCypher/shadowos
./flash-usb.sh ~/Downloads/shadowos-latest.iso

# or use dd directly
sudo dd if=shadowos-latest.iso of=/dev/sdX bs=4M status=progress oflag=sync
```

On Windows, use **Rufus** or **balenaEtcher**. Pick "DD mode" if asked.

### 3. Boot from the USB

- Reboot
- Hit your BIOS/UEFI boot menu key (F12 / F11 / Esc / F2 — varies)
- Pick the USB drive
- ShadowOS loads to its boot menu. The first entry, the hardened kernel, starts by itself after a few seconds

If the firmware refuses to start the USB drive, switch Secure Boot off in the firmware's settings.

You're now in the **live system**, logged in as `shadow` without being asked.

### 4. Install to disk (optional)

Open the launcher (**Super + D**) and pick **Install ShadowOS**, or run `shadowos-install` in a terminal. No network connection is needed: the installer puts the system you are running onto the disk.

It asks for four things:

1. **Keyboard, language and time zone.** The keyboard layout takes effect right away, so the passwords you type next come out the same on the installed system. The time zone stays UTC unless you choose another.
2. **The disk.** Everything on the disk you choose is erased. ShadowOS takes the whole disk: it does not install next to another system. Copy anything you need off it first.
3. **Encryption.** On unless you switch it off. You choose a passphrase and type it every time the computer starts. Nobody can recover it for you, so write it down somewhere safe.
4. **Your account** and a name for the computer. This account can use `sudo`.

Then it shows what it is about to do and waits for you to press **Erase the disk and install**. The installer shows each step as it goes. When it is done, restart and take the USB drive out.

The disk needs to be 16 GB or larger. The installed system starts on BIOS and on UEFI machines.

## Update later

Once installed, `pacman -Syu` pulls updates from:
- **Arch core/extra** — kernel, drivers, base packages
- **ShadowOS** — our branding, scripts, configs, ShadowCypher app

The second is new with images built from ShadowOS's own packages: older images had those files copied in, and get Arch's updates only. The system settings the image puts under `/etc` (the firewall, AppArmor, the audit rules, SSH, Tor, the resolver) are files of that installation, and updates leave them as they are.

Or use the friendly wrapper:
```bash
shadow-update
```

It lists ShadowOS's own packages separately, shows which security advisories an update fixes, goes through Tor in `privacy` and `ghost` mode, and says when a new kernel needs a restart.

## Add ShadowOS to an existing Arch install

You can also install ShadowOS *components* (branding, shell, modes, ShadowCypher app) on top of any existing Arch system — no reinstall needed:

```bash
curl -fsSL https://shadowcypher.site/arch/install.sh | sudo bash -s -- --meta
```

This adds the `[shadowos]` repo to pacman and installs `shadowos-meta` which pulls everything in.

## Default credentials

The live system's user is `shadow`. Its password is made up at random when the ISO is built, so no two builds share one. `cat /etc/motd` shows it: you need it for `sudo`, and to unlock the screen if it locks. Root has no password and cannot log in.

None of this reaches an installed system. The installer leaves the live account behind and creates the account you choose, with the password you choose.

## Modes

Once installed, switch the OS's security posture instantly:

```bash
shadow-mode privacy    # everything through Tor or not at all, MAC randomized, browsers in firejail
shadow-mode ghost      # privacy, plus home, logs and network records in memory, USB locked
shadow-mode dev        # normal, with the CPU at full speed and ports 3000, 8080, 8443 and 9000 open
shadow-mode gaming     # the CPU at full speed, the living background at rest
shadow-mode normal     # daily driver (default)
```

Or open the wofi picker: **Super + M**

## Hardware

- 64-bit x86 CPU (KVM/AMD-V helpful but not required)
- 4 GB RAM minimum, 8 GB recommended
- A disk of 16 GB or more to install to
- UEFI or BIOS boot — both supported
- Most laptops and desktops work; bleeding-edge GPUs may need linux-firmware updates

## Troubleshooting

**ISO won't boot:** verify SHA256 again, try a different USB stick, try the "stock kernel" GRUB entry.

**No Wi-Fi after install:** run `nmtui` to connect. We ship `network-manager-applet` for tray-based connection management.

**Hyprland is black after login:** older Intel GPUs need `WLR_RENDERER=pixman`. Add `hl.env("WLR_RENDERER", "pixman")` to `~/.config/hypr/user.lua`.

**No network in privacy mode:** nothing leaves the machine until Tor has connected, which can take a minute. `shadow-mode status` says whether the firewall holds and `journalctl -fu tor` shows Tor's progress. A network that blocks Tor, or one with a login page, will not work in this mode: `shadow-mode normal` opens the network again.

## Where to get help

- Docs: https://shadowcypher.site/docs.html
- Issues: https://github.com/jakes1345/ShadowCypher/issues
- Chat: ShadowCypher's built-in Community Chat (login with your shadowcypher.site API key)
