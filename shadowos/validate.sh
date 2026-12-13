#!/usr/bin/env bash
# Pre-build ISO validator — run before every build to catch errors without wasting build time.
set -euo pipefail

PROFILE="$(dirname "$0")/profile/airootfs"
PKGS="$(dirname "$0")/profile/packages.x86_64"
ERRORS=0
WARNINGS=0

err()  { echo "  [ERROR] $*"; ERRORS=$((ERRORS+1)); }
warn() { echo "  [WARN]  $*"; WARNINGS=$((WARNINGS+1)); }
ok()   { echo "  [OK]    $*"; }

# ── 1. Shell script syntax ────────────────────────────────────────────────────
echo "==> Checking shell script syntax..."
while IFS= read -r -d '' f; do
    head=$(head -1 "$f")
    # Files in /etc/profile.d are read by the login shell, never run, so they
    # carry no shebang.
    if [[ "$f" != */etc/profile.d/* && "$head" != *bash* && "$head" != *sh* ]]; then
        warn "No shebang: $f"
    fi
    if ! bash -n "$f" 2>/tmp/sh_err; then
        err "Syntax error in $f: $(cat /tmp/sh_err)"
    fi
done < <(find "$PROFILE" -name "*.sh" -print0)
ok "Shell scripts checked"

# ── 2. Hyprland config ────────────────────────────────────────────────────────
# Hyprland's own check (Hyprland --verify-config) runs in the package build,
# packaging/arch/build-repo.sh, which has Hyprland installed.
echo "==> Checking Hyprland configs..."
skel_conf="$PROFILE/etc/skel/.config/hypr/hyprland.lua"
canon_conf="$PROFILE/etc/shadowos/desktop/hyprland.lua"
for conf in "$skel_conf" "$canon_conf"; do
    [[ -f "$conf" ]] || { err "Missing: $conf"; continue; }
    # Hyprland reads hyprland.lua only. A hyprland.conf beside it is never read.
    [[ -e "${conf%.lua}.conf" ]] && err "${conf%.lua}.conf: Hyprland no longer reads this format — move its settings to hyprland.lua"
done
# shadowos-session-start copies the canonical file over the user's at every login.
if [[ -f "$skel_conf" && -f "$canon_conf" ]] && ! cmp -s "$skel_conf" "$canon_conf"; then
    err "hyprland.lua differs between etc/skel/.config/hypr and etc/shadowos/desktop"
fi
ok "Hyprland configs checked"

# ── 3. Waybar JSON ────────────────────────────────────────────────────────────
echo "==> Checking Waybar config..."
wb="$PROFILE/etc/skel/.config/waybar/config.jsonc"
if [[ -f "$wb" ]]; then
    if ! sed 's|//.*||g' "$wb" | python3 -m json.tool > /dev/null 2>&1; then
        err "Invalid JSON in $wb"
    fi
fi
ok "Waybar config checked"

# ── 4. Systemd units ─────────────────────────────────────────────────────────
echo "==> Checking systemd units..."
while IFS= read -r -d '' f; do
    while IFS= read -r line; do
        bin=$(echo "$line" | sed 's/ExecStart=//;s/ .*//')
        if [[ "$bin" == /opt/* || "$bin" == /usr/local/* ]]; then
            rel="${PROFILE}${bin}"
            [[ -f "$rel" ]] || warn "Unit $f: ExecStart path missing in profile: $bin"
        fi
    done < <(grep "^ExecStart=" "$f" 2>/dev/null || true)
done < <(find "$PROFILE" -name "*.service" -print0)
# Drop-ins add commands to units that belong to other packages (nftables,
# tor). A command that is missing fails quietly there: the "-" in front of it
# says its failure is not the unit's.
while IFS= read -r -d '' f; do
    while IFS= read -r bin; do
        [[ -f "${PROFILE}${bin}" ]] || err "Drop-in ${f#"$PROFILE"}: runs $bin, which is not in the profile"
    done < <(sed -nE 's/^Exec[A-Za-z]+=[-+!@:]*(\/usr\/local\/[^ ]+).*/\1/p' "$f")
done < <(find "$PROFILE" -path "*.service.d/*.conf" -print0)
ok "Systemd units checked"

# ── 4b. pacman hooks ─────────────────────────────────────────────────────────
# pacman runs a hook's Exec after every transaction it matches. If the file is
# not there, every one of those transactions ends with an error.
echo "==> Checking pacman hooks..."
while IFS= read -r -d '' f; do
    while IFS= read -r bin; do
        if [[ "$bin" == /opt/* || "$bin" == /usr/local/* ]]; then
            [[ -f "${PROFILE}${bin}" ]] || err "Hook ${f#"$PROFILE"/}: Exec path missing in profile: $bin"
        fi
    done < <(sed -n 's/^Exec[[:space:]]*=[[:space:]]*\([^[:space:]]*\).*/\1/p' "$f")
done < <(find "$PROFILE" -name "*.hook" -print0)
ok "pacman hooks checked"

# ── 5. Critical packages ──────────────────────────────────────────────────────
echo "==> Checking package list..."
required=(
    hyprland waybar foot mako hypridle hyprlock hyprpaper wofi
    nftables apparmor fail2ban macchanger
    networkmanager bluez pipewire wireplumber
    grim slurp swappy wl-clipboard cliphist
    polkit-kde-agent
    qt6-base qt6-wayland qt6-websockets tor iptables polkit
    git curl wget jq
    # What shadowos-install-to-disk runs
    arch-install-scripts squashfs-tools util-linux parted dosfstools e2fsprogs
    cryptsetup grub efibootmgr mkinitcpio
)
for pkg in "${required[@]}"; do
    if ! grep -qx "$pkg" "$PKGS" 2>/dev/null; then
        err "Package missing from packages.x86_64: $pkg"
    fi
done
ok "Package list checked"

# ── 6. Mode scripts all exist ─────────────────────────────────────────────────
echo "==> Checking mode scripts..."
for mode in normal privacy ghost dev gaming; do
    dir="$PROFILE/etc/shadowos/modes/$mode"
    [[ -f "$dir/apply.sh" ]]  || err "Missing: modes/$mode/apply.sh"
    if [[ "$mode" != "normal" ]]; then
        [[ -f "$dir/revert.sh" ]] || err "Missing: modes/$mode/revert.sh"
    fi
done
ok "Mode scripts checked"

# ── 7. Critical files exist ───────────────────────────────────────────────────
echo "==> Checking critical profile files..."
critical=(
    "etc/skel/.config/hypr/hyprland.lua"
    "etc/skel/.config/waybar/config.jsonc"
    "etc/skel/.config/waybar/style.css"
    "etc/skel/.config/wofi/style.css"
    "etc/shadowos/desktop/hyprland.lua"
    "etc/systemd/system/shadowos-firstboot.service"
    "usr/local/bin/shadow-mode"
    "usr/local/bin/shadowos-session-start"
    "usr/local/bin/shadowos-firstboot"
    "usr/local/bin/shadowos-ramwipe"
)
for f in "${critical[@]}"; do
    [[ -f "$PROFILE/$f" ]] || err "Critical file missing: $f"
done
ok "Critical files checked"

# ── 8. Keybind script targets exist ──────────────────────────────────────────
echo "==> Checking hyprland keybind targets..."
while IFS= read -r script; do
    [[ -f "$PROFILE/$script" ]] || warn "Keybind target missing in profile: $script"
done < <(grep -ohE '/usr/local/bin/[a-z0-9_-]+' "$PROFILE/etc/shadowos/desktop/hyprland.lua" 2>/dev/null | sed 's|^/||' | sort -u)
ok "Keybind targets checked"

# ── 9. Executables stay executable on the ISO ────────────────────────────────
# mkarchiso copies airootfs without file modes (cp --no-preserve=mode), so a
# file arrives as 644 unless profiledef.sh's file_permissions names it. A
# script that is executable here and missing there is a text file on the ISO,
# and whatever starts it fails without a word.
echo "==> Checking that executables are listed in profiledef.sh..."
PROFILEDEF="$(dirname "$0")/profile/profiledef.sh"
while IFS= read -r -d '' f; do
    rel="/${f#"$PROFILE"/}"
    grep -qF "[\"$rel\"]=" "$PROFILEDEF" \
        || err "Executable here, but not in profiledef.sh file_permissions, so 644 on the ISO: $rel"
done < <(find "$PROFILE" -type f -perm -u+x -print0)
# What starts at login or from a key has to be among them.
while IFS= read -r script; do
    [[ -f "$PROFILE$script" ]] || continue
    grep -qF "[\"$script\"]=" "$PROFILEDEF" \
        || err "hyprland.lua starts $script, which profiledef.sh does not make executable"
done < <(grep -ohE '/usr/local/bin/[a-z0-9_-]+' "$PROFILE/etc/shadowos/desktop/hyprland.lua" 2>/dev/null | sort -u)
ok "Executables checked"

# ── 9b. USBGuard can start, and only a mode starts it ────────────────────────
# USBGuard refuses to start while anyone but root can read its settings or its
# policy, and every file profiledef.sh does not name is 644 on the ISO. That
# went unnoticed for as long as it did because the service was enabled at
# boot, where it failed, and the modes took an enabled service for the
# owner's own. Enabled and working it would block every stick plugged into a
# normal desktop: privacy and ghost mode are what start it.
echo "==> Checking USBGuard..."
for file in /etc/usbguard/usbguard-daemon.conf /etc/usbguard/rules.conf; do
    [[ -f $PROFILE$file ]] || { err "Missing: $file"; continue; }
    grep -qF "[\"$file\"]=\"0:0:0600\"" "$PROFILEDEF" \
        || err "USBGuard will not start: profiledef.sh does not make $file 0600"
done
if grep -qE '^[[:space:]]*systemctl enable usbguard' "$PROFILE/root/customize_airootfs.sh"; then
    err "customize_airootfs.sh starts USBGuard at boot; privacy and ghost mode are to start it"
fi
# "allow" here lets in, each time a mode is switched on, what an earlier one
# blocked and is still plugged in.
grep -qx 'PresentDevicePolicy=keep' "$PROFILE/etc/usbguard/usbguard-daemon.conf" \
    || err "usbguard-daemon.conf: PresentDevicePolicy has to be keep"
ok "USBGuard checked"

# ── 9c. The build fetches its packages before mkarchiso installs them ────────
# mkarchiso installs some 780 packages in one pacman transaction, and one
# download a mirror drops ends it and the build. fetch-packages.sh downloads
# them first and tries again. build.sh has to run it, and before mkarchiso:
# after it, it would protect nothing.
echo "==> Checking that the build fetches its packages first..."
BUILD="$(dirname "$0")/build.sh"
# line_of <pattern>: the line of build.sh where the first command of that kind is.
line_of() { grep -nE "^[[:space:]]*$1" "$BUILD" | head -n 1 | cut -d: -f1 || true; }
fetch_line=$(line_of 'bash .*fetch-packages\.sh')
mkarchiso_line=$(line_of 'mkarchiso ')
if [[ -z $mkarchiso_line ]]; then
    err "build.sh: no mkarchiso call found"
elif [[ -z $fetch_line ]] || (( fetch_line > mkarchiso_line )); then
    err "build.sh does not run fetch-packages.sh before mkarchiso"
fi
[[ -f "$(dirname "$0")/fetch-packages.sh" ]] || err "Missing: fetch-packages.sh"
# build-docker.sh is build.sh in a container. With a mkarchiso call of its own
# it would be a second build, which fetches nothing first and installs none of
# ShadowOS's packages.
DOCKER_BUILD="$(dirname "$0")/build-docker.sh"
grep -qE '^[[:space:]]*(SHADOWOS_BUILD_USER=[^[:space:]]+ )?bash build\.sh' "$DOCKER_BUILD" \
    || err "build-docker.sh does not run build.sh"
if grep -qE '^[[:space:]]*mkarchiso ' "$DOCKER_BUILD"; then
    err "build-docker.sh runs mkarchiso itself; the image is put together in build.sh alone"
fi
ok "Package fetch checked"

# ── 9d. The image is built from ShadowOS's own packages ──────────────────────
# A system installed from the image updates ShadowOS's files through pacman,
# from the [shadowos] repository. That only works for files pacman knows, so
# the image installs the packages in packaging/arch instead of copying their
# files in: build.sh builds them, stage-profile.sh leaves their files out of
# what mkarchiso copies, and customize_airootfs.sh tells the image's pacman
# where the repository is.
echo "==> Checking that the image is built from the ShadowOS packages..."
RECIPES="$(dirname "$0")/../packaging/arch"
# Packages that are not for the image, and why.
declare -A NOT_IN_IMAGE=(
    [shadowos-meta]="names what turns an Arch system into ShadowOS; the image has packages.x86_64"
    [shadowos-firefox-config]="the image's browser is LibreWolf, with its profile in airootfs/etc/skel"
)
for recipe in "$RECIPES"/*/PKGBUILD; do
    name=$(basename "$(dirname "$recipe")")
    grep -qE "^[[:space:]]+$name\$" "$RECIPES/build-repo.sh" \
        || err "packaging/arch/$name is not in build-repo.sh's PACKAGES, so it is never built"
    if grep -qx "$name" "$PKGS"; then
        [[ -z ${NOT_IN_IMAGE[$name]:-} ]] || err "$name is in packages.x86_64, and validate.sh says it is not for the image"
    elif [[ -z ${NOT_IN_IMAGE[$name]:-} ]]; then
        err "packaging/arch/$name is not in packages.x86_64: the image would copy its files in, and never update them"
    fi
done
# Without these two an installed system has the packages and no way to
# update them.
for name in shadowos-keyring shadowos-mirrorlist; do
    grep -qx "$name" "$PKGS" || err "$name is not in packages.x86_64: installed systems could not update ShadowOS"
done
repo_line=$(line_of 'bash .*build-repo\.sh')
stage_line=$(line_of 'bash .*stage-profile\.sh')
if [[ -z $repo_line || -z $stage_line || -z $mkarchiso_line ]] ||
   (( repo_line > stage_line || stage_line > mkarchiso_line )); then
    err "build.sh has to build the packages, then stage the profile, then run mkarchiso"
fi
# The image's packages are not published. Numbered like a publication, one
# that differs from the published package would take the next release number,
# and a system installed from the image would never be offered the package the
# repository publishes under that number.
grep -qE '^[[:space:]]*PACKAGER=.* UNPUBLISHED=1 ' "$BUILD" \
    || err "build.sh does not tell build-repo.sh that the image's packages are unpublished (UNPUBLISHED=1)"
grep -qE '^[[:space:]]*mkarchiso .*"\$STAGED"[[:space:]]*$' "$BUILD" \
    || err "build.sh does not give mkarchiso the staged profile"
grep -qE '^[[:space:]]*bash .*fetch-packages\.sh" "\$STAGED"' "$BUILD" \
    || err "build.sh does not fetch the packages of the staged profile"
[[ -f "$(dirname "$0")/stage-profile.sh" ]] || err "Missing: stage-profile.sh"
grep -qx '\[shadowos\]' "$PROFILE/root/customize_airootfs.sh" \
    || err "customize_airootfs.sh does not add the [shadowos] repository to the image's pacman.conf"
grep -qE '^[[:space:]]*arch-chroot .* pacman-key --populate[[:space:]]*$' "$PROFILE/usr/local/bin/shadowos-install-to-disk" \
    || err "shadowos-install-to-disk does not populate pacman's keyring, so the installed system would not trust the [shadowos] key"
ok "ShadowOS packages checked"

# ── 10. Both boot menus start the same system ────────────────────────────────
# A UEFI machine boots through grub.cfg and a BIOS machine through syslinux,
# so every entry is written twice, kernel options included. They drifted once:
# the BIOS entries had no loglevel=3, and there the console's log level ended
# up other than /etc/sysctl.d says (when the boot screen goes, Plymouth puts
# back what the boot entry set). Without syslinux.cfg a BIOS machine shows no
# menu at all.
echo "==> Checking that the BIOS and UEFI boot menus agree..."
BOOT="$(dirname "$0")/profile"
[[ -f "$BOOT/syslinux/syslinux.cfg" ]] \
    || err "profile/syslinux/syslinux.cfg is missing: a BIOS machine stops at syslinux's boot: prompt"
grub_options() {
    awk -v id="--id '$1'" '$1 == "menuentry" { found = index($0, id) }
        found && $1 == "linux" { $1 = $2 = ""; sub(/^ +/, ""); print; exit }' "$BOOT/grub/grub.cfg"
}
syslinux_options() {
    awk -v label="$1" '$1 == "LABEL" { found = ($2 == label) }
        found && $1 == "APPEND" { $1 = ""; sub(/^ +/, ""); print; exit }' "$BOOT/syslinux/archiso_sys-linux.cfg"
}
for pair in "shadowos arch" "shadowos-stock archstock"; do
    read -r grub_id label <<< "$pair"
    uefi=$(grub_options "$grub_id")
    bios=$(syslinux_options "$label")
    if [[ -z "$uefi" || -z "$bios" ]]; then
        err "Boot entry not found: '$grub_id' in grub.cfg or '$label' in archiso_sys-linux.cfg"
    elif [[ "$uefi" != "$bios" ]]; then
        err "Kernel options differ between '$grub_id' in grub.cfg and '$label' in archiso_sys-linux.cfg"
    fi
done
ok "Boot menus checked"

# ── Result ────────────────────────────────────────────────────────────────────
echo ""
echo "────────────────────────────────────────"
echo "  Errors:   $ERRORS"
echo "  Warnings: $WARNINGS"
echo "────────────────────────────────────────"
if (( ERRORS > 0 )); then
    echo "  BUILD BLOCKED — fix errors above first"
    exit 1
else
    echo "  All checks passed — safe to build"
    exit 0
fi
