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
    if ! sed 's|^[[:space:]]*//.*||' "$wb" | jq empty > /dev/null 2>&1; then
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
    nftables apparmor macchanger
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
    "usr/local/bin/shadow-mode"
    "usr/local/bin/shadowos-session-start"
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

# ── 9c. The build puts its release together before mkarchiso installs it ─────
# mkarchiso installs some 750 packages in one pacman transaction, and one
# download a mirror drops ends it and the build. fetch-packages.sh downloads
# them first and tries again. assemble.sh runs it, and makes one release of what
# came. build.sh has to run that before mkarchiso: after it, it would protect nothing.
echo "==> Checking that the build puts its release together first..."
BUILD="$(dirname "$0")/build.sh"
# line_of <pattern>: the line of build.sh where the first command of that kind is.
line_of() { grep -nE "^[[:space:]]*$1" "$BUILD" | head -n 1 | cut -d: -f1 || true; }
ASSEMBLE="$(dirname "$0")/../packaging/release/assemble.sh"
release_line=$(line_of 'bash .*assemble\.sh')
mkarchiso_line=$(line_of 'mkarchiso ')
if [[ -z $mkarchiso_line ]]; then
    err "build.sh: no mkarchiso call found"
elif [[ -z $release_line ]] || (( release_line > mkarchiso_line )); then
    err "build.sh does not run assemble.sh before mkarchiso"
fi
grep -qE '^[^#]*bash .*fetch-packages\.sh"' "$ASSEMBLE" \
    || err "packaging/release/assemble.sh does not fetch Arch's packages with fetch-packages.sh"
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
# A system installed from the image updates ShadowOS's files through pacman, with
# everything else, from ShadowOS's releases. That only works for files pacman knows,
# so the image installs the packages in packaging/arch instead of copying their
# files in: build.sh builds them, stage-profile.sh leaves their files out of
# what mkarchiso copies, and customize_airootfs.sh tells the image's pacman
# where the releases are.
echo "==> Checking that the image is built from the ShadowOS packages..."
RECIPES="$(dirname "$0")/../packaging/arch"
# Packages that are not for the image, and why.
declare -A NOT_IN_IMAGE=(
    [shadowos-meta]="names what turns an Arch system into ShadowOS; the image has packages.x86_64"
    [shadowos-firefox-config]="the image's browser is LibreWolf, with its settings in airootfs/etc/librewolf"
)
for recipe in "$RECIPES"/*/PKGBUILD; do
    name=$(basename "$(dirname "$recipe")")
    # The kernel takes hours, and has a script of its own.
    grep -qE "^[[:space:]]+$name\$" "$RECIPES/build-repo.sh" \
        || grep -qE "^recipe=.*/$name\$" "$RECIPES/build-kernel.sh" \
        || err "packaging/arch/$name is not in build-repo.sh's PACKAGES, so it is never built"
    if grep -qx "$name" "$PKGS"; then
        [[ -z ${NOT_IN_IMAGE[$name]:-} ]] || err "$name is in packages.x86_64, and validate.sh says it is not for the image"
    elif [[ -z ${NOT_IN_IMAGE[$name]:-} ]]; then
        err "packaging/arch/$name is not in packages.x86_64: the image would copy its files in, and never update them"
    fi
done
# Without these an installed system has the packages and no way to update them, or
# does not know which release it is.
for name in shadowos-keyring shadowos-mirrorlist shadowos-tools shadowos-release; do
    grep -qx "$name" "$PKGS" || err "$name is not in packages.x86_64: installed systems could not update ShadowOS"
done
# shadowos-meta is the same choice of programs for an Arch system that is
# already installed. It names nothing the image does not have, so what was
# kept off the image cannot come back through it.
while read -r dep; do
    [[ -n $dep ]] || continue
    grep -qx -- "$dep" "$PKGS" \
        || err "shadowos-meta depends on $dep, which is not on the image (packages.x86_64)"
done < <(bash -c 'source "$1" && printf "%s\n" "${depends[@]}"' _ "$RECIPES/shadowos-meta/PKGBUILD")
repo_line=$(line_of 'bash .*build-repo\.sh')
stage_line=$(line_of 'bash .*stage-profile\.sh')
if [[ -z $repo_line || -z $release_line || -z $stage_line || -z $mkarchiso_line ]] ||
   (( repo_line > release_line || release_line > stage_line || stage_line > mkarchiso_line )); then
    err "build.sh has to build the packages, then put the release together, then stage the profile, then run mkarchiso"
fi
# The image's packages are not published. Numbered like a publication, one
# that differs from the published package would take the next release number,
# and a system installed from the image would never be offered the package the
# repository publishes under that number.
grep -qE '^[[:space:]]*PACKAGER=.* UNPUBLISHED=1 ' "$BUILD" \
    || err "build.sh does not tell build-repo.sh that the image's packages are unpublished (UNPUBLISHED=1)"
grep -qE '^[[:space:]]*mkarchiso .*"\$STAGED"[[:space:]]*$' "$BUILD" \
    || err "build.sh does not give mkarchiso the staged profile"
grep -qE '^[[:space:]]*bash .*stage-profile\.sh" "\$PROFILE" "\$SYSTEM" "\$STAGED"' "$BUILD" \
    || err "build.sh does not make the image of the release it put together"
[[ -f "$(dirname "$0")/stage-profile.sh" ]] || err "Missing: stage-profile.sh"
grep -qx '/usr/local/bin/shadowos-releases adopt --new' "$PROFILE/root/customize_airootfs.sh" \
    || err "customize_airootfs.sh does not have the image take its updates from ShadowOS's releases"
grep -qE '^[[:space:]]*arch-chroot .* pacman-key --populate[[:space:]]*$' "$PROFILE/usr/local/bin/shadowos-install-to-disk" \
    || err "shadowos-install-to-disk does not populate pacman's keyring, so the installed system would not trust ShadowOS's key"
ok "ShadowOS packages checked"

# ── 9e. What is on the image is accounted for ────────────────────────────────
# ShadowOS is for people who cannot afford to be watched. It is mostly other
# people's software, so where that comes from is the first thing to get right:
#  - Packages come from Arch's official repositories, signed by Arch's
#    packagers, or they are ShadowOS's own. A third repository is a third set
#    of people who can put software on every ShadowOS machine.
#  - Nothing reaches the image, or a machine running it, around pacman's
#    signature check: no pip, no git clone, no key taken from a keyserver, no
#    package installed from a URL, no app store added. (Tor Browser is the one
#    exception. shadow-torbrowser installs it, in the image and on a machine,
#    and checks the Tor Project's signature on it itself.)
#  - No account on the image trusts anybody's SSH key.
echo "==> Checking where the image's software comes from..."
SOURCES="$(dirname "$0")/profile/pacman.conf"
repos=$(sed -n 's/^\[\(.*\)\][[:space:]]*$/\1/p' "$SOURCES" | grep -vx options | xargs)
[[ $repos == "core extra" ]] \
    || err "profile/pacman.conf takes packages from [$repos]: the image is built from core and extra, and from ShadowOS's own packages"
grep -qE '^SigLevel[[:space:]]*=[[:space:]]*Required([[:space:]]|$)' "$SOURCES" \
    || err "profile/pacman.conf does not require signed packages (SigLevel = Required)"
if grep -qwE 'Never|Optional|TrustAll|PackageNever|PackageOptional|PackageTrustAll' <<< "$(grep -E '^[[:space:]]*SigLevel[[:space:]]*=' "$SOURCES")"; then
    err "profile/pacman.conf lets a repository's packages in without a trusted signature"
fi
around_pacman='pip3?[[:space:]]+install|git[[:space:]]+clone|--recv-keys?|keyserver|pacman[[:space:]]+-U[^|;]*https?://|flatpak[[:space:]]+remote-add|(curl|wget)[^|;]*\|[[:space:]]*(sudo[[:space:]]+)?(ba)?sh'
while IFS= read -r hit; do
    err "fetched around pacman's signature check: ${hit#"$(dirname "$0")/"}"
done < <(grep -rnE --binary-files=without-match -- "$around_pacman" \
            "$PROFILE" "$(dirname "$0")/build.sh" "$(dirname "$0")/build-docker.sh" \
            "$(dirname "$0")/fetch-packages.sh" "$(dirname "$0")/stage-profile.sh" \
            "$(dirname "$0")/Dockerfile" 2>/dev/null \
         | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)
while IFS= read -r -d '' keys; do
    if grep -qE '^[[:space:]]*[^#[:space:]]' "$keys"; then
        err "${keys#"$PROFILE"/} authorises an SSH key on every ShadowOS machine"
    fi
done < <(find "$PROFILE" -name 'authorized_keys*' -print0)
ok "Sources checked"

# ── 9f. Freed memory is wiped ────────────────────────────────────────────────
# init_on_free=1 has the kernel zero memory the moment it is released, so what
# a closed program held does not sit in RAM for whoever takes the machine. The
# hardened kernel does it by default and the stock one does not, so every
# entry asks for it: the image's two boot menus, and /etc/default/grub, which
# is what an installed system boots with.
echo "==> Checking that every boot entry wipes freed memory..."
while IFS= read -r entry; do
    [[ $entry == *" init_on_free=1"* ]] \
        || err "a boot entry does not set init_on_free=1: ${entry:0:90}..."
done < <(
    grep -hE '^[[:space:]]*linux[[:space:]]' "$(dirname "$0")/profile/grub/grub.cfg"
    grep -hE '^APPEND[[:space:]]' "$(dirname "$0")/profile/syslinux/archiso_sys-linux.cfg"
    grep -hE '^GRUB_CMDLINE_LINUX_DEFAULT=' "$PROFILE/etc/default/grub"
)
[[ $(grep -cE '^GRUB_CMDLINE_LINUX_DEFAULT=' "$PROFILE/etc/default/grub") == 1 ]] \
    || err "etc/default/grub does not set GRUB_CMDLINE_LINUX_DEFAULT once"
ok "Memory wipe checked"

# ── 9g. What ShadowOS runs is on the image ───────────────────────────────────
# Taking a package off the image takes its dependencies along, and something
# that stays may have lived on one of them without saying so. These are the
# ones that did; the boot test uses each of them on the running system.
echo "==> Checking that what ShadowOS runs is on the image..."
# SDDM shows a theme with its Qt5 greeter unless the theme says QtVersion=6.
# The image has no Qt5, so without the line the login screen of an installed
# system never appears. (The live session logs in by itself and never shows it.)
grep -qx 'QtVersion=6' "$PROFILE/usr/share/sddm/themes/shadowos/metadata.desktop" \
    || err "the SDDM theme's metadata.desktop does not say QtVersion=6: SDDM would show it with its Qt5 greeter, and the image has no Qt5"
# firejail filters a sandboxed browser's D-Bus through xdg-dbus-proxy and lets
# everything through without it; powerprofilesctl, which shadow-settings runs,
# is written with python-gobject.
for needed in "firejail:xdg-dbus-proxy" "power-profiles-daemon:python-gobject"; do
    if grep -qx "${needed%%:*}" "$PKGS" && ! grep -qx "${needed##*:}" "$PKGS"; then
        err "${needed%%:*} is on the image without ${needed##*:}, which the way ShadowOS uses it needs"
    fi
done
# The programs the app runs for its scans and lookups. The boot test looks for
# each on the running image, from a list this holds to the app's source.
APP_TOOLS="$(dirname "$0")/../shadowcypher-qt/core/NativeTools.cpp"
BOOT_TEST="$(dirname "$0")/tests/boot-test-inside.sh"
looked_for=" $(sed -n -E 's/^app_runs(_unpackaged)?="(.*)"$/\2/p' "$BOOT_TEST" | xargs) "
[[ $looked_for != "  " ]] || err "tests/boot-test-inside.sh has no app_runs list"
while read -r program; do
    [[ $looked_for == *" $program "* ]] \
        || err "the app runs $program (NativeTools.cpp), and the boot test does not look for it: put its package on the image and its name in app_runs, or in app_runs_unpackaged if no Arch repository has it"
done < <(grep -oE 'commandOutput\("[A-Za-z0-9_.+-]+"' "$APP_TOOLS" | sed -E 's/.*\("//; s/"$//' | sort -u)
ok "What ShadowOS runs is checked"

# ── 9h. What the machine says on a network it joins ──────────────────────────
# NetworkManager reads its [connection] defaults as numbers where the setting
# takes one of -1, 0 and 1, and takes a word it cannot read as not set. Written
# "false", dhcp-send-hostname left every request for an address carrying the
# machine's name. The boot test looks at what goes out; this keeps the value
# readable.
echo "==> Checking what the machine says on networks it joins..."
NM_CONF="$PROFILE/etc/NetworkManager/conf.d"
while IFS= read -r line; do
    err "NetworkManager reads this as not set, and sends the machine's name: ${line#"$PROFILE"/}"
done < <(grep -HnE '^[[:space:]]*ipv[46]\.dhcp-send-hostname[[:space:]]*=' "$NM_CONF"/*.conf 2>/dev/null \
            | grep -vE '=[[:space:]]*(-1|0|1)[[:space:]]*$' || true)
for setting in 'ipv4.dhcp-send-hostname=0' 'ipv6.dhcp-send-hostname=0' 'connection.stable-id=${RANDOM}' \
    'ipv6.dhcp-duid=stable-uuid' 'ethernet.cloned-mac-address=random' 'wifi.cloned-mac-address=random' \
    'wifi.scan-rand-mac-address=yes'; do
    grep -qxF "$setting" <<< "$(cat "$NM_CONF"/*.conf 2> /dev/null)" \
        || err "NetworkManager is not told $setting (etc/NetworkManager/conf.d)"
done
ok "Network identity checked"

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
for pair in "shadowos arch" "shadowos-open archopen" "shadowos-stock archstock"; do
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
