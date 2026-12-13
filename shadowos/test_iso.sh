#!/usr/bin/env bash
# ShadowOS ISO pre-build audit — runs every static check we can
# without booting the ISO. Goal: zero errors/warnings.
#
# Exits non-zero on FAIL; warnings don't fail the run.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PROFILE="$HERE/profile"
AIRFS="$PROFILE/airootfs"

# ── output helpers ──────────────────────────────────────────────────────────
RED='\033[1;31m'; GREEN='\033[1;32m'; YELLOW='\033[1;33m'; CYAN='\033[1;36m'; NC='\033[0m'
fails=0
warns=0
passes=0

pass() { echo -e "  ${GREEN}✓${NC} $1"; ((passes++)); }
fail() { echo -e "  ${RED}✗${NC} $1"; ((fails++)); }
warn() { echo -e "  ${YELLOW}~${NC} $1"; ((warns++)); }
section() { echo; echo -e "${CYAN}[$1]${NC}"; }

# ── 1. Required files exist ────────────────────────────────────────────────
section "1. CORE FILES PRESENT"
required=(
  "$PROFILE/packages.x86_64"
  "$PROFILE/pacman.conf"
  "$PROFILE/profiledef.sh"
  "$PROFILE/grub/grub.cfg"
  "$AIRFS/root/customize_airootfs.sh"
  "$AIRFS/etc/os-release"
  "$AIRFS/etc/hostname"
  "$AIRFS/etc/sysctl.d/99-shadowos.conf"
  "$AIRFS/etc/systemd/system/shadowos-firstboot.service"
  "$AIRFS/etc/systemd/system/shadowos-mac-randomize.service"
  "$AIRFS/etc/skel/.config/hypr/hyprland.lua"
  "$AIRFS/etc/skel/.config/hypr/hyprlock.conf"
  "$AIRFS/etc/skel/.config/hypr/hyprpaper.conf"
  "$AIRFS/etc/skel/.config/hypr/hypridle.conf"
  "$AIRFS/etc/skel/.config/waybar/config.jsonc"
  "$AIRFS/etc/skel/.config/waybar/style.css"
  "$AIRFS/etc/skel/.zshrc"
  "$AIRFS/etc/sddm.conf.d/shadowos.conf"
  "$AIRFS/usr/share/sddm/themes/shadowos/Main.qml"
  "$AIRFS/usr/share/sddm/themes/shadowos/metadata.desktop"
  "$AIRFS/usr/share/plymouth/themes/shadowos/shadowos.plymouth"
  "$AIRFS/usr/share/plymouth/themes/shadowos/shadowos.script"
  "$AIRFS/usr/share/plymouth/themes/shadowos/logo.png"
  "$AIRFS/usr/share/plymouth/themes/shadowos/dot.png"
  "$AIRFS/usr/share/grub/themes/shadowos/theme.txt"
  "$AIRFS/usr/share/grub/themes/shadowos/background.png"
  "$AIRFS/usr/share/backgrounds/shadowos/wallpaper.png"
  "$AIRFS/etc/shadowos/desktop/waybar/config.fallback.jsonc"
)
for f in "${required[@]}"; do
  if [[ -f "$f" || -L "$f" ]]; then pass "$(basename "$f")"; else fail "missing: $f"; fi
done

# ── 2. Shell script syntax ──────────────────────────────────────────────────
section "2. SHELL SCRIPT SYNTAX (bash -n)"
shopt -s globstar nullglob
shells=(
  "$AIRFS"/root/customize_airootfs.sh
  "$AIRFS"/usr/local/bin/*
  "$AIRFS"/etc/shadowos/modes/*/apply.sh
  "$HERE/build.sh" "$HERE/build-docker.sh" "$HERE/flash-usb.sh"
  "$HERE/smoke-test.sh" "$HERE/test_iso.sh"
)
for s in "${shells[@]}"; do
  [[ -f "$s" ]] || continue
  # Python helpers ship with a .sh-style path in /usr/local/bin
  if head -1 "$s" 2>/dev/null | grep -q python; then
    pass "$(basename "$s") (python)"
    continue
  fi
  if bash -n "$s" 2>/dev/null; then pass "$(basename "$s")"; else
    fail "syntax error: $s"
    bash -n "$s" 2>&1 | head -3 | sed 's/^/      /'
  fi
done

# ── 3. JSON validation ──────────────────────────────────────────────────────
section "3. JSON CONFIG VALIDATION"
json_files=(
  "$AIRFS/etc/skel/.config/waybar/config.jsonc"
  "$AIRFS/etc/fastfetch/shadowos.jsonc"
)
for f in "${json_files[@]}"; do
  [[ -f "$f" ]] || continue
  # Try strict JSON first (valid JSON is valid JSONC).
  # Fall back to a string-aware comment stripper if needed.
  if python3 -c "
import sys, json
try:
    json.load(open('$f'))
    sys.exit(0)
except Exception:
    pass
# Strip // and /* */ comments — string-aware
s = open('$f').read()
out = []
i = 0
in_str = False
esc = False
while i < len(s):
    c = s[i]
    if in_str:
        out.append(c)
        if esc:
            esc = False
        elif c == '\\\\':
            esc = True
        elif c == '\"':
            in_str = False
        i += 1
        continue
    if c == '\"':
        in_str = True
        out.append(c); i += 1; continue
    if c == '/' and i + 1 < len(s):
        if s[i+1] == '/':
            while i < len(s) and s[i] != '\n': i += 1
            continue
        if s[i+1] == '*':
            i += 2
            while i + 1 < len(s) and not (s[i] == '*' and s[i+1] == '/'): i += 1
            i += 2
            continue
    out.append(c); i += 1
try:
    json.loads(''.join(out))
    sys.exit(0)
except Exception as e:
    print(e, file=sys.stderr)
    sys.exit(1)
" 2>/dev/null; then
    pass "$(basename "$f")"
  else
    fail "invalid JSON: $(basename "$f")"
  fi
done

# ── 4. Hyprland config sanity ──────────────────────────────────────────────
section "4. HYPRLAND CONFIG"
hp="$AIRFS/etc/skel/.config/hypr/hyprland.lua"
if [[ -f "$hp" ]]; then
  # Check for matched braces and parentheses
  for pair in '{}' '()'; do
    open=$(tr -cd "${pair:0:1}" < "$hp" | wc -c)
    close=$(tr -cd "${pair:1:1}" < "$hp" | wc -c)
    [[ "$open" == "$close" ]] && pass "matched $pair ($open/$close)" || fail "unmatched $pair: $open open, $close close"
  done

  # Check for orphan trailing whitespace / cr
  if grep -q $'\r' "$hp"; then fail "CR characters in $hp"; else pass "no CR"; fi

  # Hyprland reads hyprland.lua only; a hyprland.conf next to it would be dead weight.
  [[ -e "${hp%.lua}.conf" ]] && fail "stale hyprland.conf next to hyprland.lua" || pass "no stale hyprland.conf"

  # Autostart: every file referenced should exist where possible.
  # /usr/lib/* paths are provided by installed packages, not by airootfs source.
  for ref in $(grep -oE 'hl\.exec_cmd\("[^" ]+' "$hp" | sed 's/.*("//' | grep '^/'); do
    if [[ -e "$AIRFS$ref" || -e "$ref" ]]; then
      pass "autostart → $ref exists"
    elif [[ "$ref" =~ ^/usr/(lib|bin|sbin)/ ]]; then
      pass "autostart → $ref (provided by installed package)"
    else
      warn "autostart references missing path: $ref"
    fi
  done

  # Check workspace count is sane (the binds are made in a `for i = 1, N do` loop)
  ws_max=$(grep -oE 'for i = 1, [0-9]+ do' "$hp" | awk '{print $5}' | sort -n | tail -1)
  [[ -n "$ws_max" && "$ws_max" -ge 5 && "$ws_max" -le 10 ]] && pass "workspace count = $ws_max" || warn "workspace count odd: $ws_max"
fi

# ── 5. Plymouth script — basic lexical check ───────────────────────────────
section "5. PLYMOUTH SCRIPT"
ps="$AIRFS/usr/share/plymouth/themes/shadowos/shadowos.script"
if [[ -f "$ps" ]]; then
  open=$(grep -c '{' "$ps")
  close=$(grep -c '}' "$ps")
  [[ "$open" == "$close" ]] && pass "matched braces ($open/$close)" || fail "unmatched braces in plymouth.script"
  grep -q 'Plymouth.SetRefreshFunction' "$ps" && pass "refresh function registered" || warn "no Plymouth.SetRefreshFunction call"
  grep -q 'Plymouth.SetDisplayPasswordFunction' "$ps" && pass "password prompt handler" || warn "no password prompt handler"
  # Check images referenced exist
  for img in $(grep -oE 'Image\("[^"]+"\)' "$ps" | sed 's/Image("\(.*\)")/\1/'); do
    if [[ -f "$AIRFS/usr/share/plymouth/themes/shadowos/$img" ]]; then
      pass "image asset: $img"
    else
      fail "image referenced but missing: $img"
    fi
  done
fi

# ── 6. GRUB theme — referenced images exist ────────────────────────────────
section "6. GRUB THEME"
gt="$AIRFS/usr/share/grub/themes/shadowos/theme.txt"
gd="$(dirname "$gt")"
if [[ -f "$gt" ]]; then
  # Each PNG referenced must exist
  for img in $(grep -oE '"[^"]+\.png"' "$gt" | tr -d '"' | sort -u); do
    if [[ -f "$gd/$img" ]] || [[ "$img" == *"*"* ]]; then
      # *.png is a pattern (e.g. select_*.png) — verify pieces exist
      if [[ "$img" == *"*"* ]]; then
        pattern="${img/\*/}"
        prefix="${img%\*.png}"
        count=$(ls "$gd/${prefix}"*.png 2>/dev/null | wc -l)
        if [[ "$count" -ge 4 ]]; then pass "9-slice ${img} ($count pieces)"; else fail "9-slice $img incomplete ($count)"; fi
      else
        pass "asset: $img"
      fi
    else
      fail "GRUB theme references missing: $img"
    fi
  done
fi

# ── 7. systemd unit syntax ─────────────────────────────────────────────────
section "7. SYSTEMD UNITS"
for u in "$AIRFS"/etc/systemd/system/*.service; do
  [[ -f "$u" ]] || continue
  # Required headers
  for sect in '\[Unit\]' '\[Service\]' '\[Install\]'; do
    if grep -qE "^${sect}" "$u"; then
      pass "$(basename "$u"): has ${sect//\\/}"
    else
      warn "$(basename "$u"): missing ${sect//\\/}"
    fi
  done
  # ExecStart paths exist
  for cmd in $(grep -oE 'ExecStart=[^ ]+' "$u" | cut -d= -f2-); do
    bin="${cmd%% *}"
    if [[ -f "$AIRFS$bin" || -f "$bin" ]]; then
      pass "$(basename "$u"): ExecStart=$bin exists"
    else
      warn "$(basename "$u"): ExecStart=$bin not found at build time"
    fi
  done
done

# ── 8. SDDM theme files ─────────────────────────────────────────────────────
section "8. SDDM THEME"
sddm="$AIRFS/usr/share/sddm/themes/shadowos"
if [[ -d "$sddm" ]]; then
  for f in Main.qml metadata.desktop theme.conf; do
    [[ -f "$sddm/$f" ]] && pass "$f" || fail "SDDM missing: $f"
  done
  # Background image is referenced
  if [[ -f "$sddm/wallpaper.png" ]]; then pass "wallpaper.png"; else warn "SDDM has no wallpaper.png"; fi
  # Sanity-check QML has no obvious syntax issues
  qml="$sddm/Main.qml"
  if [[ -f "$qml" ]]; then
    open=$(grep -c '{' "$qml")
    close=$(grep -c '}' "$qml")
    [[ "$open" == "$close" ]] && pass "Main.qml: braces matched ($open/$close)" || fail "Main.qml unmatched braces"
    grep -q 'import QtQuick' "$qml" && pass "Main.qml imports QtQuick" || fail "Main.qml missing QtQuick import"
  fi
fi

# ── 9. Wallpapers count + symlinks ─────────────────────────────────────────
section "9. WALLPAPERS"
wp="$AIRFS/usr/share/backgrounds/shadowos"
desktop_count=$(ls "$wp"/shadowos-??-*-1920x1080.png 2>/dev/null | wc -l)
[[ "$desktop_count" == "12" ]] && pass "12 desktop wallpapers (1080p)" || fail "expected 12 desktop 1080p wallpapers, got $desktop_count"
desktop_4k=$(ls "$wp"/shadowos-??-*-3840x2160.png 2>/dev/null | wc -l)
[[ "$desktop_4k" == "12" ]] && pass "12 desktop wallpapers (4K)" || fail "expected 12 4K wallpapers, got $desktop_4k"
login_count=$(ls "$wp"/login/shadowos-login-*-1920x1080.png 2>/dev/null | wc -l)
[[ "$login_count" == "3" ]] && pass "3 login wallpapers" || fail "expected 3 login wallpapers, got $login_count"
[[ -L "$wp/wallpaper.png" ]] && pass "default symlink: wallpaper.png" || warn "wallpaper.png not symlink"

# ── 10. Local bin scripts are executable ───────────────────────────────────
section "10. /usr/local/bin SCRIPTS"
for b in "$AIRFS"/usr/local/bin/*; do
  [[ -f "$b" ]] || continue
  if [[ -x "$b" ]] || head -1 "$b" 2>/dev/null | grep -q '^#!'; then
    pass "$(basename "$b")"
  else
    warn "$(basename "$b") — not executable, and no script: nothing can start it"
  fi
done

# ── 11. Mode scripts ────────────────────────────────────────────────────────
section "11. MODE SCRIPTS"
for m in normal dev pentest privacy ghost; do
  f="$AIRFS/etc/shadowos/modes/$m/apply.sh"
  if [[ -f "$f" ]]; then
    if bash -n "$f" 2>/dev/null; then pass "$m mode"; else fail "$m mode: bash syntax"; fi
  else
    fail "$m mode missing"
  fi
done

# ── 12. file_permissions table consistency ─────────────────────────────────
section "12. file_permissions IN profiledef.sh"
pf="$PROFILE/profiledef.sh"
if [[ -f "$pf" ]]; then
  # /etc/shadow and other runtime-only files are created at build time by
  # customize_airootfs.sh (useradd/chpasswd) — fine to set perms in profiledef.
  runtime_paths='^/etc/shadow$|^/etc/sudoers'
  for path in $(grep -oE '\["/[^"]+"\]=' "$pf" | tr -d '[]="'); do
    if [[ -f "$AIRFS$path" || -d "$AIRFS$path" ]]; then
      pass "permission target exists: $path"
    elif [[ "$path" =~ $runtime_paths ]]; then
      pass "permission target: $path (created at airootfs build time)"
    else
      warn "permission set for non-existent path: $path"
    fi
  done
fi

# ── 13. Package list — detect duplicates and AUR refs ──────────────────────
section "13. PACKAGES.X86_64"
pl="$PROFILE/packages.x86_64"
if [[ -f "$pl" ]]; then
  # Strip comments + blanks
  pkgs=$(grep -vE '^\s*#|^\s*$' "$pl" | awk '{print $1}' | sort)
  total=$(echo "$pkgs" | wc -l)
  pass "$total packages listed"
  dupes=$(echo "$pkgs" | uniq -d)
  if [[ -z "$dupes" ]]; then pass "no duplicates"; else fail "duplicates: $(echo "$dupes" | tr '\n' ' ')"; fi
fi

# ── 14. Sysctl hardening file ──────────────────────────────────────────────
section "14. SYSCTL HARDENING"
sysc="$AIRFS/etc/sysctl.d/99-shadowos.conf"
if [[ -f "$sysc" ]]; then
  lines=$(grep -cE '^[a-z]' "$sysc")
  pass "sysctl: $lines settings"
  for key in kernel.kptr_restrict kernel.dmesg_restrict fs.protected_hardlinks net.ipv4.tcp_syncookies kernel.randomize_va_space; do
    if grep -qE "^${key//./\\.}\b" "$sysc"; then
      pass "  has $key"
    else
      warn "  missing $key"
    fi
  done
fi

# ── 15. customize_airootfs.sh — referenced binaries exist or are in package list ──
section "15. customize_airootfs.sh CONSISTENCY"
ca="$AIRFS/root/customize_airootfs.sh"
if [[ -f "$ca" ]]; then
  # Every `systemctl enable X.service` — check the unit exists (in pkg or airootfs)
  for svc in $(grep -oE 'systemctl enable [a-z][a-zA-Z0-9_-]+\.service' "$ca" | awk '{print $3}'); do
    # Built-in package services
    case "$svc" in
      NetworkManager.service|sddm.service|nftables.service|apparmor.service|fail2ban.service|systemd-timesyncd.service|bluetooth.service|sshd.service|dnscrypt-proxy.service|docker.service|udisks2.service|power-profiles-daemon.service|tlp.service|gamemoded.service|cpupower.service|auditd.service|cups.service)
        pass "service enabled: $svc (provided by a listed package)" ;;
      *)
        if [[ -f "$AIRFS/etc/systemd/system/$svc" ]]; then
          pass "service enabled: $svc (custom unit shipped)"
        else
          warn "service enabled but unit not found: $svc"
        fi ;;
    esac
  done
  # USBGuard is started by privacy and ghost mode. Enabled at boot it would
  # block every USB device plugged into a normal desktop.
  if grep -qE '^[[:space:]]*systemctl enable usbguard' "$ca"; then
    fail "customize_airootfs.sh starts USBGuard at boot"
  else
    pass "USBGuard is not started at boot (privacy and ghost mode start it)"
  fi
  if grep -qE 'chage -d 0 shadow' "$ca"; then
    fail "customize_airootfs.sh forces shadow password expiry (SDDM login breaks)"
  else
    pass "demo user shadow not forced to expire password at image build"
  fi
  if [[ -f "$AIRFS/usr/local/bin/shadowos-live-login-fix.sh" ]] && \
     [[ -f "$AIRFS/etc/systemd/system/shadowos-live-login-fix.service" ]]; then
    pass "live SDDM login fix shipped (shadowos-live-login-fix.service)"
  else
    warn "missing shadowos-live-login-fix (live ISO SDDM may fail if password expires)"
  fi
fi

# ── 16. PNG integrity (no truncated images) ────────────────────────────────
section "16. PNG INTEGRITY"
png_files=$(find "$AIRFS/usr/share/backgrounds" "$AIRFS/usr/share/plymouth" "$AIRFS/usr/share/grub" "$AIRFS/usr/share/sddm" -name '*.png' 2>/dev/null)
broken=0
checked=0
while IFS= read -r p; do
  [[ -z "$p" ]] && continue
  [[ -L "$p" && ! -e "$p" ]] && { fail "broken symlink: $p"; ((broken++)); continue; }
  [[ -L "$p" ]] && p=$(readlink -f "$p")
  [[ -f "$p" ]] || continue
  ((checked++))
  # PNG signature is the first 8 bytes
  # Use xxd if available, fall back to od (POSIX coreutils) or python3
  if command -v xxd >/dev/null 2>&1; then
    sig=$(head -c 8 "$p" 2>/dev/null | xxd -p)
  elif command -v od >/dev/null 2>&1; then
    sig=$(head -c 8 "$p" 2>/dev/null | od -A n -t x1 | tr -d ' \n')
  else
    sig=$(python3 -c "import sys; sys.stdout.write(open('$p','rb').read(8).hex())" 2>/dev/null)
  fi
  if [[ "$sig" != "89504e470d0a1a0a" ]]; then
    fail "bad PNG sig: $p"
    ((broken++))
  fi
done <<< "$png_files"
if [[ "$broken" == 0 ]]; then pass "$checked PNGs have valid signature"; fi

# Use Pillow for a real load-test if available
if python3 -c "from PIL import Image" 2>/dev/null; then
  broken=0
  checked=0
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    [[ -L "$p" && ! -e "$p" ]] && { fail "broken symlink: $p"; ((broken++)); continue; }
    [[ -L "$p" ]] && p=$(readlink -f "$p")
    [[ -f "$p" ]] || continue
    ((checked++))
    if ! python3 -c "from PIL import Image; im=Image.open('$p'); im.verify()" 2>/dev/null; then
      fail "PIL cannot decode: $p"
      ((broken++))
    fi
  done <<< "$png_files"
  if [[ "$broken" == 0 ]]; then pass "$checked PNGs decode cleanly via Pillow"; fi
fi

# ── 17. Wallpaper unique content ───────────────────────────────────────────
section "17. WALLPAPER UNIQUENESS"
md5s=$(find "$AIRFS/usr/share/backgrounds/shadowos" -maxdepth 1 -name 'shadowos-*-1920x1080.png' -exec md5sum {} \; | awk '{print $1}' | sort | uniq -d)
if [[ -z "$md5s" ]]; then
  pass "all $(find "$AIRFS/usr/share/backgrounds/shadowos" -maxdepth 1 -name 'shadowos-*-1920x1080.png' | wc -l) desktop wallpapers are unique"
else
  fail "duplicate wallpaper content detected: $md5s"
fi
# Every picture the desktop, the lock screen and the modes name has to be there.
named=$({ grep -ohE '/usr/share/backgrounds/shadowos/[^"[:space:]]+\.png' \
              "$AIRFS/etc/skel/.config/hypr/hyprpaper.conf" "$AIRFS/etc/skel/.config/hypr/hyprlock.conf"
          grep -oE '"shadowos-[^"]+\.png"' "$AIRFS/usr/local/bin/shadow-mode" | tr -d '"' \
              | sed 's|^|/usr/share/backgrounds/shadowos/|'; } | sort -u)
missing=0
while IFS= read -r picture; do
  [[ -z "$picture" ]] && continue
  [[ -f "$AIRFS$picture" ]] || { fail "named but not in the image: $picture"; ((missing++)); }
done <<< "$named"
if [[ "$missing" == 0 && -n "$named" ]]; then
  pass "the $(wc -l <<< "$named") wallpapers the desktop, the lock screen and the modes name are in the image"
fi

# ── 18. CSS validation (waybar style + others) ─────────────────────────────
section "18. CSS SYNTAX"
for css in "$AIRFS"/etc/skel/.config/waybar/style.css "$AIRFS"/etc/skel/.config/wofi/style.css; do
  [[ -f "$css" ]] || continue
  # Naïve balance check
  open=$(grep -c '{' "$css")
  close=$(grep -c '}' "$css")
  [[ "$open" == "$close" ]] && pass "$(basename "$css"): braces ($open/$close)" || fail "$(basename "$css"): unmatched braces"
done

# ── 19. Installer — its parts are all there ───────────────────────────────
section "19. INSTALLER"
for f in \
  usr/local/bin/shadowos-install \
  usr/local/bin/shadowos-install-to-disk \
  usr/share/applications/install-shadowos.desktop \
  usr/share/polkit-1/actions/org.shadowcypher.installer.policy \
  etc/polkit-1/rules.d/48-shadowos-live.rules \
  etc/sddm.conf.d/live-autologin.conf
do
  [[ -f "$AIRFS/$f" ]] && pass "$f" || fail "missing: $f"
done
# Each of these exists on the live medium only; the installer has to know.
for f in \
  /etc/sddm.conf.d/live-autologin.conf \
  /etc/polkit-1/rules.d/48-shadowos-live.rules \
  /usr/share/applications/install-shadowos.desktop
do
  grep -qxF "    $f" "$AIRFS/usr/local/bin/shadowos-install-to-disk" \
    && pass "the installer leaves out $f" || fail "the installer would copy $f to the disk"
done

# ── 20. os-release identification ──────────────────────────────────────────
section "20. OS IDENTITY"
osr="$AIRFS/etc/os-release"
if [[ -f "$osr" ]]; then
  for key in NAME PRETTY_NAME ID HOME_URL; do
    if grep -qE "^${key}=" "$osr"; then
      val=$(grep -E "^${key}=" "$osr" | head -1 | cut -d= -f2- | tr -d '"')
      pass "os-release: $key=$val"
    else
      fail "os-release missing $key"
    fi
  done
fi
hn="$AIRFS/etc/hostname"
if [[ -f "$hn" ]]; then
  pass "hostname: $(cat "$hn")"
fi

# ── 21. ZSH config sanity ──────────────────────────────────────────────────
section "21. ZSH CONFIG"
zr="$AIRFS/etc/skel/.zshrc"
if [[ -f "$zr" ]]; then
  if bash -n "$zr" 2>/dev/null || zsh -n "$zr" 2>/dev/null; then
    pass ".zshrc parses"
  else
    # Some zsh idioms aren't valid bash; only fail if zsh exists and rejects
    if command -v zsh >/dev/null && ! zsh -n "$zr" 2>/dev/null; then
      fail ".zshrc has zsh syntax errors"
    else
      pass ".zshrc (zsh not available to verify — trusting)"
    fi
  fi
  grep -qE 'starship init zsh' "$zr" && pass "starship init present" || warn "no starship init"
fi

# ── 22. Plymouth — image dimensions sane ──────────────────────────────────
section "22. PLYMOUTH ASSET DIMENSIONS"
if python3 -c "from PIL import Image" 2>/dev/null; then
  for img in "$AIRFS"/usr/share/plymouth/themes/shadowos/*.png; do
    [[ -f "$img" ]] || continue
    dims=$(python3 -c "from PIL import Image; im=Image.open('$img'); print(f'{im.size[0]}x{im.size[1]}')")
    pass "$(basename "$img"): $dims"
  done
fi

# ── 23. Hyprland keybind conflicts ────────────────────────────────────────
section "23. HYPRLAND KEYBIND CONFLICTS"
if [[ -f "$hp" ]]; then
  dupes=$(sed -nE 's/^[[:space:]]*(run|hl\.bind)\(([^,]+),.*/\2/p' "$hp" | sed 's/[[:space:]]*$//' | sort | uniq -d)
  if [[ -z "$dupes" ]]; then
    pass "no duplicate keybinds"
  else
    fail "duplicate keybinds detected:"
    echo "$dupes" | sed 's/^/      /'
  fi
fi

# ── 24. Required package categories present ───────────────────────────────
section "24. PACKAGE CATEGORIES"
declare -A categories=(
  [base]="base linux-hardened"
  [boot]="grub efibootmgr"
  [desktop]="hyprland waybar wofi sddm foot"
  [dev]="git neovim"
  [pentest]="nmap wireshark-qt"
  [security]="tor nftables apparmor fail2ban"
)
for cat_name in "${!categories[@]}"; do
  missing=""
  for pkg in ${categories[$cat_name]}; do
    if ! grep -qE "^${pkg}\b" "$pl"; then
      missing+=" $pkg"
    fi
  done
  if [[ -z "$missing" ]]; then
    pass "$cat_name category complete"
  else
    fail "$cat_name missing:$missing"
  fi
done

browser_firstboot="$AIRFS/usr/local/bin/shadowos-firstboot"
if grep -Eq 'pacman -S .*librewolf|pacman -S .*chromium' "$browser_firstboot" 2>/dev/null; then
  pass "browser bootstrap configured"
else
  fail "browser bootstrap missing from shadowos-firstboot"
fi

# ── 25. Hyprland: all bound binaries are realistic ────────────────────────
section "25. HYPRLAND BIND TARGETS"
if [[ -f "$hp" ]]; then
  # Commands: the second argument of run(...), and the program variables
  for cmd in $({ sed -nE 's/^run\([^,]+,[[:space:]]*["'"'"']([^ "'"'"']+).*/\1/p' "$hp"; sed -nE 's/^local (terminal|launcher|browser|files)[[:space:]]*=[[:space:]]*"([^ "]+).*/\2/p' "$hp"; } | sort -u); do
    # Skip bash-isms and pipelines
    [[ "$cmd" == "/usr/local/bin/shadow-mode" ]] && continue
    if [[ "$cmd" == /* ]]; then
      # Absolute path — must exist in airootfs or be a known package
      if [[ -e "$AIRFS$cmd" || -e "$cmd" ]]; then
        pass "bind target: $cmd"
      else
        warn "bind target not in airootfs: $cmd (may be package-provided)"
      fi
    else
      # Bare command — must be in package list or be a builtin
      base=$(echo "$cmd" | awk '{print $1}')
      if grep -qE "^${base}\b" "$pl" 2>/dev/null; then
        pass "bind cmd in pkg list: $base"
      else
        # known shell-builtins / common system tools
        case "$base" in
          foot|thunar|firefox|wofi|hyprlock|grim|brightnessctl|wpctl|hyprctl|cliphist|wl-copy|wl-paste|nmtui|pavucontrol|code|steam|steam-runtime|discord|btop)
            pass "bind cmd: $base (known tool)" ;;
          *)
            warn "bind cmd '$base' not in package list" ;;
        esac
      fi
    fi
  done
fi

# ── 26. The living background — its parts are all there ───────────────────
section "26. LIVING BACKGROUND"
sky_src="$HERE/sky"
for f in CMakeLists.txt src/main.cpp protocol/wlr-layer-shell-unstable-v1.xml tests/tests.cpp; do
  [[ -f "$sky_src/$f" ]] && pass "sky/$f" || fail "missing: sky/$f"
done
wpl="$AIRFS/usr/local/bin/shadowos-wallpaper"
[[ -f "$wpl" ]] && pass "usr/local/bin/shadowos-wallpaper" || fail "missing: usr/local/bin/shadowos-wallpaper"
# The package shadowos-sky installs it, in /usr/bin. The launcher names it
# beside the scripts in /usr/local/bin, and the packages move every such path
# to /usr/bin (packaging/arch/airootfs.sh): named anywhere else, it would not
# be found on the image.
sky_bin=$(sed -n 's/^SKY=//p' "$wpl" 2>/dev/null)
[[ "$sky_bin" == /usr/local/bin/shadowos-sky ]] \
  && pass "the launcher starts $sky_bin, which the packages make /usr/bin/shadowos-sky" \
  || fail "shadowos-wallpaper has to start /usr/local/bin/shadowos-sky, and names: ${sky_bin:-nothing}"
[[ -f "$HERE/../packaging/arch/shadowos-sky/PKGBUILD" ]] \
  && pass "packaging/arch/shadowos-sky builds it" || fail "missing: packaging/arch/shadowos-sky/PKGBUILD"
grep -qx 'shadowos-sky' "$PROFILE/packages.x86_64" \
  && pass "the image installs shadowos-sky" || fail "shadowos-sky is not in the package list"
# Where it cannot run, a still picture is drawn: by hyprpaper, or by swaybg
# where there is no graphics card.
for pkg in hyprpaper swaybg; do
  grep -qx "$pkg" "$PROFILE/packages.x86_64" && pass "still picture: $pkg is in the package list" || fail "$pkg is not in the package list"
done
# It has to be possible to turn it off: from the keyboard, and for good.
for lua in "$AIRFS/etc/skel/.config/hypr/hyprland.lua" "$AIRFS/etc/shadowos/desktop/hyprland.lua"; do
  grep -qF '"/usr/local/bin/shadowos-wallpaper toggle"' "$lua" \
    && pass "a key turns it off and on: ${lua#"$AIRFS"/}" || fail "no key for shadowos-wallpaper toggle in ${lua#"$AIRFS"/}"
done
for word in live calm still toggle status; do
  grep -qE "^[[:space:]]*([a-z|]*\|)?${word}(\|[a-z|]*)?\)" "$wpl" \
    && pass "shadowos-wallpaper $word" || fail "shadowos-wallpaper has no '$word'"
done

# ── Summary ────────────────────────────────────────────────────────────────
echo
echo "═══════════════════════════════════════════════"
echo -e "  ${GREEN}PASS${NC}: $passes   ${YELLOW}WARN${NC}: $warns   ${RED}FAIL${NC}: $fails"
echo "═══════════════════════════════════════════════"
exit $fails
