# Installing ShadowOS

ShadowOS ships as a bootable ISO that doubles as a **live system** (try it without installing) and an **installer** for a permanent install.

## Quick install

### 1. Build the ISO

There's no ISO to download yet: you build it from source. On an Arch host:

```bash
sudo pacman -S archiso base-devel git cmake ninja qt6-base qt6-websockets qt6-wayland wayland wayland-protocols
git clone https://github.com/jakes1345/ShadowCypher
cd ShadowCypher/shadowos
sudo ./build.sh
```

On any other Linux host with Docker, run `./build-docker.sh` instead. The ISO lands in `out/` as `shadowos-<version>-<date>-x86_64.iso`. `bash qemu-test.sh` boots it in a virtual machine if you want to try it first. [README.md](README.md#build) has the details.

If somebody gives you an ISO instead, have them tell you its SHA-256 some other way than with the file, and compare it with what this says:

```bash
sha256sum shadowos-*.iso
```

### 2. Write to USB (8GB+ drive)

```bash
# Linux: the script lists removable drives and asks which one to use
./flash-usb.sh out/shadowos-*.iso

# or use dd directly
sudo dd if=out/shadowos-<version>-<date>-x86_64.iso of=/dev/sdX bs=4M status=progress oflag=sync
```

On Windows, use **Rufus** or **balenaEtcher**. Pick "DD mode" if asked.

### 3. Boot from the USB

- Reboot
- Hit your BIOS/UEFI boot menu key (F12 / F11 / Esc / F2 — varies)
- Pick the USB drive
- ShadowOS loads to its boot menu. The first entry, the hardened kernel, starts by itself after a few seconds

If the firmware refuses to start the USB drive, switch Secure Boot off in the firmware's settings.

Switch "network boot" (or "PXE") off there too. With it on, the computer itself asks the network for something to start, with its real address, before ShadowOS runs.

You're now in the **live system**, logged in as `shadow` without being asked.

Nothing has left the computer at this point. The guide that opens asks how you want to go online:

- **Through Tor.** Websites do not see where you are. The network you are on can see that you use Tor, but not what for.
- **Through Tor, and hide that.** Harder to tell that you use Tor, and it works on networks that block it. Slower.
- **Without Tor.** The ordinary internet. It asks for the password the guide shows.

Closed the guide? Click "not connected" in the bar, or press **Windows + F1**. To start without Tor right away, pick the boot menu's entry "without Tor".

### 4. Install to disk (optional)

Open the launcher (**Windows + D**) and pick **Install ShadowOS**, or run `shadowos-install` in a terminal. No network connection is needed: the installer puts the system you are running onto the disk.

It asks for four things:

1. **Keyboard, language and time zone.** The keyboard layout takes effect right away, so the passwords you type next come out the same on the installed system. The time zone stays UTC unless you choose another.
2. **The disk.** Everything on the disk you choose is erased. ShadowOS takes the whole disk: it does not install next to another system. Copy anything you need off it first.
3. **Encryption.** On unless you switch it off. You choose a passphrase and type it every time the computer starts. Nobody can recover it for you, so write it down somewhere safe.
4. **Your account** and a name for the computer. This account can use `sudo`.

Then it shows what it is about to do and waits for you to press **Erase the disk and install**. The installer shows each step as it goes. When it is done, restart and take the USB drive out.

The disk needs to be 16 GB or larger. The installed system starts on BIOS and on UEFI machines.

## Update later

```bash
shadow-update
```

An update is a whole release of ShadowOS: the kernel, the drivers, the desktop, our own programs and everything else that came with the image, at versions that were installed, started and updated together before you get them. It comes from ShadowOS's own server, signed with our key. There is one on most days, and sooner when it closes a hole. If you have not updated for a while, one update takes you to the newest.

It lists ShadowOS's own packages separately, shows which security advisories an update fixes, goes through Tor in `privacy` and `ghost` mode, and says when a new kernel needs a restart.

If something does not work afterwards, go back to the release you had:
```bash
shadow-update --undo
```

That brings back the programs. Settings and files that a newer program has changed stay changed. Your system then stays on that release until there is a newer one than the one you left; `shadow-update --redo` takes that one after all. If the system does not start any more, start the stick you installed it from and copy your files off it.

Programs you add yourself with `pacman -S` come from Arch, at the versions that go with the release you have. `shadow-update` updates them too.

An installation from an older image moves over by itself: the first `shadow-update` brings the new updater, and the next one switches to our server. If you have changed `/etc/pacman.conf` or the list of mirrors, it leaves them alone and says what to change.

## Add ShadowOS to an existing Arch install

You can also install ShadowOS *components* (branding, shell, modes, ShadowCypher app) on top of any existing Arch system — no reinstall needed:

```bash
curl -fsSL https://shadowcypher.site/arch/install.sh | sudo bash -s -- --meta
```

This adds the `[shadowos]` repo to pacman and installs `shadowos-meta` which pulls everything in.

## Default credentials

The live system's user is `shadow`. Its password is made up at every start, and the welcome guide shows it. You need it for `sudo`, and to unlock the screen if it locks: write it down, or look it up again with `Windows + I`, "Password of this live session". Root has no password and cannot log in.

None of this reaches an installed system. The installer leaves the live account behind and creates the account you choose, with the password you choose.

## Modes

Once installed, switch the OS's security posture instantly:

```bash
shadow-mode privacy    # everything through Tor or not at all, MAC randomized, browsers in firejail
shadow-mode ghost      # privacy, plus home, logs and network records in memory, USB locked
shadow-mode dev        # normal, with the CPU at full speed and ports 3000, 8080, 8443 and 9000 open
shadow-mode gaming     # the CPU at full speed, the living background at rest
shadow-mode normal     # daily driver (what an installed system starts in)
```

Or open the wofi picker: **Windows + M**

## Hardware

- 64-bit x86 CPU (KVM/AMD-V helpful but not required)
- 4 GB RAM minimum, 8 GB recommended
- A disk of 16 GB or more to install to
- UEFI or BIOS boot — both supported
- Most laptops and desktops work; bleeding-edge GPUs may need linux-firmware updates

## Troubleshooting

**The ISO does not start:** compare its SHA-256 again, try another USB stick, or pick "stock kernel (fallback)" in the boot menu.

**No Wi-Fi:** `Windows + I`, then "Wi-Fi & connections", or `nmtui` in a terminal. If no networks are listed, `nmcli device` says whether the adapter was found.

**The screen stays black after login:** `Ctrl + Alt + F3` opens a text console. Log in there and run `shadowos-diag`: it writes the logs that say why into one file.

**No network on the live system:** it waits for you to say how to connect. Click "not connected" in the bar, or run `shadow-connect --direct` in a terminal. If Tor does not connect, the network may block it: `shadow-connect --hidden`.

**No network in privacy mode:** nothing leaves the machine until Tor has connected, which can take a minute. `shadow-mode status` says whether the firewall holds and `journalctl -fu tor` shows Tor's progress. A network that blocks Tor, or one with a login page, will not work in this mode: `shadow-mode normal` opens the network again.

## Where to get help

- What ShadowOS does and how: [README.md](README.md)
- Issues: https://github.com/jakes1345/ShadowCypher/issues
- Chat: ShadowCypher's built-in Community Chat (login with your shadowcypher.site API key)
