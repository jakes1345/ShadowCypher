#!/usr/bin/env bash
# The half of install-test.sh that runs on the installed system: as root, on
# the disk install-test-medium.sh left behind, started on its own. What it
# prints goes to the second serial port, where install-test.sh reads it. When
# it is done it switches the machine off.
#
# It holds the installed system to what the installer says it puts there:
#
#   - it starts from its own disk, on the hardened kernel, and nothing fails;
#   - the disk is laid out, and encrypted, as chosen;
#   - nothing of the live session is left: not its account, its password, its
#     automatic login, or the installer;
#   - the account, computer name, time zone, language and keyboard are the
#     ones chosen, and the system can be kept up to date.
set -uo pipefail
# Nothing here may wait for a key: no pagers, and no colours for a log. The
# system's own language is the one chosen at installation; what is read here
# is read in the language programs are written in.
export PAGER=cat SYSTEMD_PAGER=cat SYSTEMD_COLORS=0 NO_COLOR=1 TERM=dumb LC_ALL=C

echo "ShadowOS install test, on the installed system"
echo "$(. /etc/os-release && echo "$PRETTY_NAME"), kernel $(uname -r), $(systemctl --version | head -n 1 | cut -d' ' -f1,2)"

failed=0 total=0
ok()   { total=$((total + 1)); printf '  ok    %s\n' "$1"; }
bad()  { total=$((total + 1)); failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"; shift; (( $# )) && printf '          %s\n' "$@"; }
# expect <what> <got> <want>
expect() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "got [$2], and should have got [$3]"; fi; }
# there <path> / gone <path>: "yes" or "no".
there() { if [[ -e $1 ]]; then echo yes; else echo no; fi; }
finish() {
    echo
    if (( failed )); then
        echo "$failed of $total checks failed."
    else
        echo "All $total checks passed."
    fi
    systemctl poweroff
    exit 0
}

# What was chosen at installation, from install-test.sh.
settings="${CREDENTIALS_DIRECTORY:-/nonexistent}/shadowos.install-test.settings"
if [[ ! -r $settings ]]; then
    bad "the test's settings reached this machine" "$settings is not there"
    finish
fi
# shellcheck disable=SC1090
. "$settings"

# within <seconds> <command>: true as soon as the command is, for that long.
# An emulated machine is slow, and install-test.sh says how slow.
within() {
    local limit=$(( $1 * patience )) start=$SECONDS
    shift
    until "$@" > /dev/null 2>&1; do
        (( SECONDS - start >= limit )) && return 1
        sleep 1
    done
}

# ── It starts ────────────────────────────────────────────────────────────────
echo
echo "It starts from its own disk:"
# Starting is over when nothing is left to start. Nothing goes on in the
# background after that: the system downloads nothing it was not asked for.
waiting_for() { systemctl list-jobs --no-legend --no-pager 2> /dev/null; }
settled() { [[ $(systemctl is-system-running 2> /dev/null) != initializing && -z $(waiting_for) ]]; }
if within 300 settled; then
    ok "it finishes starting ($(cut -d. -f1 /proc/uptime) seconds after the kernel)"
else
    bad "it finishes starting" "still starting after $(cut -d. -f1 /proc/uptime) seconds, waiting for:" \
        "$(waiting_for | head -n 12)"
fi
broken=$(systemctl list-units --failed --plain --no-legend --no-pager 2> /dev/null | awk '{ print $1 }')
if [[ -z $broken ]]; then
    ok "nothing it started has failed"
else
    bad "nothing it started has failed" "failed: $(paste -sd' ' <<< "$broken")"
    for unit in $broken; do
        journalctl -b -u "$unit" --no-pager -o cat -n 8 2>&1 | cut -c1-200 | sed "s/^/          $unit: /"
    done
fi
# What the boot image and packages have loaded at every start has to be there to load.
expect "and no module it was told to load was missing"     "$(journalctl -b -t systemd-modules-load --no-pager -o cat 2> /dev/null | grep 'Failed to find module' | sort -u | paste -sd' ')" ""
expect "the default boot entry is the hardened kernel"     "$(uname -r | grep -c hardened)" 1
# ShadowOS has its own, unless Arch had a newer version when the release was made and ours
# had not followed. The version of the package tells.
kernel=""
[[ ! $(pacman -Q linux-hardened 2> /dev/null) =~ hardened[0-9]+\.[0-9]+- ]] || kernel=linux-hardened
[[ -z $kernel ]] || expect "and it is ShadowOS's own" "$(uname -r | grep -c shadowos)" 1
expect "the stock kernel is there to fall back on, with its boot image" \
    "$(there /boot/vmlinuz-linux) $(there /boot/initramfs-linux.img) $(grep -c 'vmlinuz-linux ' /boot/grub/grub.cfg 2> /dev/null | sed 's/^[1-9][0-9]*$/listed/')" "yes yes listed"
# A "recovery mode" entry asks for root's password, and root has none.
expect "the boot menu offers no recovery mode that could not be used" "$(grep -c 'recovery mode' /boot/grub/grub.cfg 2> /dev/null)" 0
expect "the kernel option added at installation is in use" "$(grep -cw -- "$kernel_param" /proc/cmdline)" 1
# A disk's passphrase is asked for on the start-up screen. So that screen has
# to be asked for and to come up, and the boot image has to hold its theme
# with the dot it marks each typed character with.
expect "the start-up screen is asked for"                  "$(grep -cw splash /proc/cmdline)" 1
expect "and came up"                                       "$(systemctl show -p ActiveState --value plymouth-start.service 2> /dev/null)" active
expect "with the ShadowOS theme, which the boot image holds" \
    "$(plymouth-set-default-theme 2> /dev/null) $(lsinitcpio /boot/initramfs-linux-hardened.img 2> /dev/null | grep -cE 'plymouth/themes/shadowos/(shadowos\.script|dot\.png)$')" "shadowos 2"
if [[ $firmware == uefi ]]; then
    expect "the firmware started it as a UEFI system"      "$(there /sys/firmware/efi)" yes
    # The entry the installer added to the firmware's own list, not only the
    # place firmware looks when it has no list.
    current=$(efibootmgr 2> /dev/null | awk '/^BootCurrent:/ { print $2 }')
    expect "through the boot entry the installer added"    "$(efibootmgr 2> /dev/null | grep -c "^Boot${current:-none}\\*\\? ShadowOS")" 1
    expect "the copy for a machine that has no such entry is there too" "$(there /boot/EFI/BOOT/BOOTX64.EFI)" yes
else
    expect "the firmware started it as a BIOS system"      "$(there /sys/firmware/efi)" no
fi
expect "it does not take itself for a live system"         "$(there /etc/shadowos/live-iso) $(there /run/archiso)" "no no"

# ── The disk ─────────────────────────────────────────────────────────────────
echo
echo "The disk:"
root_device=$(findmnt -no SOURCE /)
disk=$(lsblk -nrspo NAME,TYPE "$root_device" 2> /dev/null | awk '$2 == "disk" { print $1; exit }')
part() { lsblk -nrpo NAME,PARTN "$disk" | awk -v n="$1" '$2 == n { print $1 }'; }
expect "the system is on ext4"                             "$(findmnt -no FSTYPE /)" ext4
if [[ $encrypt == yes ]]; then
    expect "inside an encrypted volume"                    "$root_device $(lsblk -nro TYPE "$root_device" 2> /dev/null)" "/dev/mapper/root crypt"
    status=$(cryptsetup status root 2>&1)
    expect "which is LUKS2 with AES-XTS and a 512-bit key" \
        "$(awk '$1 == "type:" { t = $2 } $1 == "cipher:" { c = $2 } $1 == "keysize:" { k = $2 } END { print t, c, k }' <<< "$status")" "LUKS2 aes-xts-plain64 512"
    expect "its passphrase is stretched with Argon2id"     "$(cryptsetup luksDump "$(part 3)" 2> /dev/null | awk '$1 == "PBKDF:" { print $2; exit }')" argon2id
    expect "and it has one passphrase, the one chosen"     "$(cryptsetup luksDump "$(part 3)" 2> /dev/null | grep -cE '^ +[0-9]+: luks2$')" 1
    printf '%s' "$passphrase" | cryptsetup open --test-passphrase --key-file=- "$(part 3)" > /dev/null 2>&1
    expect "which opens it"                                "$?" 0
    expect "the kernel is told which volume to ask for"    "$(grep -c "rd.luks.name=$(cryptsetup luksUUID "$(part 3)" 2> /dev/null)=root" /proc/cmdline)" 1
    # systemd's own limit is 90 seconds, and then an emergency mode nobody can
    # use, because root is locked.
    expect "and to wait for the passphrase as long as it takes" "$(grep -c 'rootflags=x-systemd.device-timeout=0' /proc/cmdline)" 1
else
    expect "directly on the third partition, as chosen"    "$root_device" "$(part 3)"
    expect "the kernel is told of no volume to unlock"     "$(grep -c 'rd.luks' /proc/cmdline)" 0
fi
expect "/boot is the EFI system partition"                 "$(findmnt -no SOURCE,FSTYPE /boot | xargs)" "$(part 2) vfat"
expect "readable by root only"                             "$(stat -c '%a %U' /boot)" "700 root"
# Every filesystem by its ID, so the disk starts in another slot or machine.
expect "/etc/fstab names both by ID"                       "$(grep -cE '^UUID=[^ ]+[[:space:]]+/(boot)?[[:space:]]' /etc/fstab)" 2
size=$(( $(findmnt -bno SIZE /) / 1024 / 1024 / 1024 ))
if (( size >= 20 )); then ok "the system has the rest of the disk ($size GB)"; else bad "the system has the rest of the disk" "/ is $size GB"; fi

# ── Nothing of the live session ──────────────────────────────────────────────
echo
echo "Nothing of the live session is left:"
expect "the live account does not exist"                   "$(getent passwd shadow | wc -l) $(there /home/shadow)" "0 no"
left=""
for path in /etc/shadowos/live-iso /etc/shadowos/live-password \
            /etc/systemd/system/shadowos-live-password.service /usr/local/bin/shadowos-live-password \
            /etc/systemd/system/sysinit.target.wants/shadowos-wipe.service \
            /etc/sddm.conf.d/live-autologin.conf /etc/polkit-1/rules.d/48-shadowos-live.rules \
            /usr/local/bin/shadowos-install /usr/local/bin/shadowos-installer /usr/local/bin/shadowos-install-to-disk \
            /usr/share/applications/install-shadowos.desktop /usr/share/polkit-1/actions/org.shadowcypher.installer.policy; do
    [[ ! -e $path ]] || left+=" $path"
done
expect "its password file, its automatic login and the installer are not there" "${left# }" ""
expect "no setting logs anyone in automatically"           "$(grep -rlis '^\[Autologin\]' /etc/sddm.conf /etc/sddm.conf.d /usr/lib/sddm/sddm.conf.d 2> /dev/null | xargs -r grep -liE '^User=.+' | paste -sd' ')" ""
expect "the greeting at login does not speak of a live session" "$(grep -ciE 'live session|shadowos-install|Password:' /etc/motd 2> /dev/null)" 0
display_manager() { [[ $(systemctl is-active sddm.service 2> /dev/null) == active ]] && pgrep -u sddm -x sddm-greeter-qt; }
if within 180 display_manager; then
    ok "the login screen is up"
else
    bad "the login screen is up" "sddm is $(systemctl is-active sddm.service 2>&1); what it said last:" \
        "$(journalctl -b -u sddm --no-pager -o cat -n 6 2>&1 | cut -c1-200)"
fi
# What it is shown in runs as the same user. An X server would run as root, and read a
# password before anybody is logged in.
expect "nothing of it runs as root but SDDM itself"        \
    "$(pgrep -u root -l 'Xorg|^X$|cage|sddm-greeter' | awk '{ print $2 }' | paste -sd' ') $(ps -o user= -C cage | sort -u | paste -sd' ')" " sddm"
expect "and nobody is logged in"                           "$(loginctl list-sessions --no-legend 2> /dev/null | awk '$3 != "sddm"' | wc -l)" 0

# ── The account ──────────────────────────────────────────────────────────────
echo
echo "The account chosen at installation:"
expect "it exists, with zsh as its shell"                  "$(getent passwd "$username" | cut -d: -f1,6,7)" "$username:/home/$username:/usr/bin/zsh"
expect "its home is its own, with the desktop's settings in it" \
    "$(stat -c '%U' "/home/$username" 2> /dev/null) $(there "/home/$username/.config/hypr/hyprland.lua")" "$username yes"
expect "it is in the groups the desktop needs"             "$(id -nG "$username" 2> /dev/null | tr ' ' '\n' | grep -cxE 'wheel|audio|video|storage|network')" 5
# su asks for the password of the account it switches to, also when that is
# the account that runs it.
runuser -u "$username" -- su "$username" -c true <<< "$password" > /dev/null 2>&1
expect "the password chosen for it logs in"                "$?" 0
runuser -u "$username" -- su "$username" -c true <<< "not the password" > /dev/null 2>&1
expect "and another one does not"                          "$?" 1
expect "it may use sudo"                                   "$(sudo -l -U "$username" 2> /dev/null | grep -cE '\(ALL( : ALL)?\) ALL')" 1
expect "root cannot log in with a password"                "$(passwd -S root 2> /dev/null | awk '{ print $2 }')" L

# ── The settings ─────────────────────────────────────────────────────────────
echo
echo "The settings chosen at installation:"
layout=${keyboard%%:*} variant=""
[[ $keyboard == *:* ]] && variant=${keyboard#*:}
setting() { sed -n "s/^$2=\"\\?\\([^\"]*\\)\"\\?\$/\\1/p" "$1" 2> /dev/null | tail -n 1; }
expect "the computer's name"                               "$(hostnamectl hostname 2> /dev/null)" "$hostname"
expect "the time zone"                                     "$(readlink -f /etc/localtime)" "/usr/share/zoneinfo/$timezone"
expect "the language"                                      "$(setting /etc/locale.conf LANG)" "$locale"
expect "which the system has the texts and formats for"    "$(locale -a 2> /dev/null | grep -cix "${locale%.*}.utf8")" 1
expect "the keyboard layout, where the desktop reads it"   "$(setting /etc/vconsole.conf XKBLAYOUT):$(setting /etc/vconsole.conf XKBVARIANT)" "$layout:$variant"
keymap=$(setting /etc/vconsole.conf KEYMAP)
if [[ -n $keymap ]] && grep -qx -- "$keymap" <<< "$(localectl list-keymaps 2> /dev/null)"; then
    ok "and for the passphrase prompt and the console ($keymap)"
else
    bad "and for the passphrase prompt and the console" "KEYMAP in /etc/vconsole.conf is [$keymap], which is not a keymap this system has"
fi
expect "the login screen is told the same layout"          "$(grep -c "\"XkbLayout\" \"$layout\"" /etc/X11/xorg.conf.d/00-keyboard.conf 2> /dev/null)" 1
id=$(cat /etc/machine-id 2> /dev/null)
if [[ $id =~ ^[0-9a-f]{32}$ ]]; then ok "the machine has an ID of its own"; else bad "the machine has an ID of its own" "/etc/machine-id holds [$id]"; fi

# ── Its hardening ────────────────────────────────────────────────────────────
# boot-test.sh goes through the hardening on the live system. This is the same
# image on a disk, with a boot loader of its own: what could differ is what
# the boot loader tells the kernel.
echo
echo "Its hardening came along:"
active=",$(cat /sys/kernel/security/lsm 2> /dev/null),"
missing=""
for module in landlock lockdown yama apparmor bpf; do
    [[ $active == *",$module,"* ]] || missing+=" $module"
done
expect "the kernel's security modules are active (landlock, lockdown, yama, apparmor, bpf)" "${missing# }" ""
enforced=$(grep -c '(enforce)' /sys/kernel/security/apparmor/profiles 2> /dev/null || true)
if (( enforced > 0 )); then ok "AppArmor enforces its profiles ($enforced of them)"; else bad "AppArmor enforces its profiles" "no profile is in enforce mode"; fi
expect "the firewall refuses what comes in unasked"        "$(nft list chain inet shadowos input 2> /dev/null | grep -c 'policy drop')" 1
expect "the audit daemon is running"                       "$(systemctl is-active auditd.service 2>&1)" active
listening=$(ss -H -ltn 2> /dev/null | awk '{ print $4 }' | grep -vE '^(127\.[0-9.]+|\[::1\]|\[::ffff:127\.[0-9.]+\]):' | paste -sd' ')
expect "nothing listens for connections from other machines" "$listening" ""
# The kernel zeroes memory as it is released, so what a closed program held
# does not stay in RAM. The hardened kernel does it unasked, the stock one
# only when told, so the boot loader tells both.
expect "freed memory is wiped: the boot loader asks for it" "$(grep -cw 'init_on_free=1' /proc/cmdline)" 1
expect "and the kernel says it does"                       "$({ journalctl -k -b -o cat; dmesg; } 2> /dev/null | grep -m 1 -oE 'heap free:(on|off)')" "heap free:on"
# It unpacks pages of swap in a buffer that is never given back.
expect "and zswap keeps none of it"                        "$(cat /sys/module/zswap/parameters/enabled 2>&1)" N
expect "for the stock kernel too"                          "$(grep -E '^[[:space:]]*linux[[:space:]].*vmlinuz-linux ' /boot/grub/grub.cfg 2> /dev/null | grep -vcw 'init_on_free=1')" 0

# ── Updates ──────────────────────────────────────────────────────────────────
echo
echo "It can be kept up to date:"
keys=$(pacman-key --list-keys 2> /dev/null | grep -c '^pub')
if (( keys >= 5 )); then ok "pacman has the keys packages are signed with ($keys of them)"; else bad "pacman has the keys packages are signed with" "its keyring holds $keys keys"; fi
expect "pacman knows the packages that were installed"     "$(pacman -Qq linux-hardened grub mkinitcpio 2> /dev/null | wc -l)" 3
# The system is updated from one release of ShadowOS to the next. A release has all of
# it: Arch's packages and ShadowOS's own. Without its address, or without its key
# trusted, there would be no updates at all.
expect "ShadowOS's own programs among them"                "$(pacman -Qqo /usr/bin/shadow-mode /usr/bin/shadow-update /usr/bin/shadowcypher 2> /dev/null | paste -sd' ')" "shadowos-tools shadowos-tools shadowcypher"
expect "it says which release of ShadowOS it is" "$(shadowos-releases 2>&1 | grep -cE '^ShadowOS 20[0-9]{2}\.[0-9]{2}\.[0-9]{2}(\.[0-9]+)?, with Arch')" 1
expect "it is updated from ShadowOS's releases, where packages and lists have to be signed" \
    "$(pacman-conf --repo=shadowos-system 2> /dev/null | grep -E '^(SigLevel = .*Required|Server)' | sort | paste -sd' ')" \
    "Server = https://shadowcypher.site/os/stable/x86_64 SigLevel = DatabaseRequired SigLevel = PackageRequired"
expect "what somebody adds from Arch is what goes with the release, and comes from Arch's servers" \
    "$(pacman-conf --repo=extra 2> /dev/null | grep -E '^(CacheServer|Server)' | cut -d/ -f3 | paste -sd' ')" \
    "geo.mirror.pkgbuild.com archive.archlinux.org shadowcypher.site"
signer=$(cut -d: -f1 /usr/share/pacman/keyrings/shadowos-trusted 2> /dev/null | head -n 1)
expect "the key they are signed with is in pacman's keyring, and trusted" \
    "$(gpg --homedir /etc/pacman.d/gnupg --batch --list-keys --with-colons "${signer:-none}" 2> /dev/null | awk -F: '$1 == "pub" { print $2; exit }')" f
# Most of what is installed is other people's software. Where it may come
# from is settled on the medium and has to arrive here unchanged: ShadowOS's
# releases and Arch's repositories, every package on a signature, nobody's SSH key
# let in, and nothing that fetches software by itself.
expect "pacman takes packages from ShadowOS's releases and Arch's repositories, and no other" \
    "$(pacman-conf --repo-list 2> /dev/null | paste -sd' ')" "shadowos-system core extra"
# The kernel is one of ShadowOS's own, unless this release has Arch's (above).
unsigned=$(pacman -Qi 2> /dev/null | awk -F' *: ' '$1 == "Name" { name = $2 } $1 == "Validated By" && $2 !~ /(^| )Signature$/ { print name }' | grep -vxE "shadowos-.+|shadowcypher|rnp${kernel:+|$kernel}" | paste -sd' ')
expect "every package of Arch's was installed on a packager's signature" "$unsigned" ""
expect "no account lets anybody in with an SSH key" \
    "$(find /root /home /etc/skel -maxdepth 3 -name 'authorized_keys*' -exec grep -lE '^[[:space:]]*[^#[:space:]]' {} + 2> /dev/null | paste -sd' ')" ""
expect "the SSH server is off"                             "$(systemctl is-enabled sshd.service 2>&1) $(systemctl is-active sshd.service 2>&1)" "disabled inactive"
# shadow-help-me gives a helper the account of whoever asked, and that account
# has the name chosen at the installation. The login goes to where the onion
# service would hand it.
own_password=$(getent shadow "$username" | cut -d: -f2)
told=$(SUDO_USER=$username shadow-help-me 60 2>&1 | sed 's/\x1b\[[0-9;]*m//g')
one_time=$(grep -oE '\b[A-Z2-7]{4}(-[A-Z2-7]{4}){3}\b' <<< "$told" | head -n 1)
help_port=$(sed -n 's/^HiddenServicePort 22 127\.0\.0\.1://p' /etc/tor/torrc.d/shadowos-help-me.conf 2> /dev/null)
askpass=$(mktemp /root/askpass.XXXXXX)
printf '#!/bin/sh\necho %s\n' "$one_time" > "$askpass"
chmod 700 "$askpass"
expect "somebody asked for help gets in, with the one-time password" \
    "$(SSH_ASKPASS=$askpass SSH_ASKPASS_REQUIRE=force timeout 120 ssh -p "${help_port:-1}" -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o NumberOfPasswordPrompts=1 "$username@127.0.0.1" id -un < /dev/null 2>&1)" "$username"
shadow-help-me-stop > /dev/null 2>&1
expect "and afterwards the account has its own password again" \
    "$([[ $(getent shadow "$username" | cut -d: -f2) == "$own_password" ]] && echo its own || echo another)" "its own"
expect "nothing is set to download software at the first start" \
    "$(systemctl list-unit-files --no-legend 'shadowos-firstboot*' 2> /dev/null | wc -l) $(command -v flatpak pip pip3 2> /dev/null | wc -l)" "0 0"
# The image has settings that belong to no package. shadowos-base has them too, and
# an update puts them in place where the old ones are still what ShadowOS put there.
# What that was is on record. So on a machine nobody has changed anything on, all of
# them are as shadowos-base has them, whether the machine was installed just now or
# has been updated since, and the record has every one: without it an update would
# take them for somebody's own.
image=/usr/share/shadowos/image differ="" unrecorded="" carried=0
while IFS= read -r -d '' file; do
    path=${file#"$image"}
    carried=$((carried + 1))
    if [[ $path == /etc/os-release ]]; then
        # The machine's own also says which image it was installed from.
        cmp -s "$file" <(grep -vE '^IMAGE_(ID|VERSION)=' "$path") || differ+=" $path"
    elif [[ $path == /etc/tor/torrc ]]; then
        # And shadow-help-me, which was used just now, had Tor read torrc.d too.
        cmp -s "$path" <(cat "$file"; printf '\n## Added by shadow-help-me.\n%%include /etc/tor/torrc.d/*.conf\n') || differ+=" $path"
    elif [[ -L $file ]]; then
        [[ $(readlink "$path") == "$(readlink "$file")" ]] || differ+=" $path"
    else
        cmp -s "$file" "$path" || differ+=" $path"
    fi
    grep -qE "^(file|link):[^ ]+ ${path#/}\$" /var/lib/shadowos/image-settings 2> /dev/null || unrecorded+=" $path"
done < <(find "$image" \( -type f -o -type l \) -print0 2> /dev/null)
if (( carried > 0 )); then ok "shadowos-base has the image's own settings ($carried of them)"; else bad "shadowos-base has the image's own settings" "there are none in $image"; fi
expect "and they are the ones in use"                      "${differ# }" ""
expect "and on record, so that an update can tell them from somebody's own" "${unrecorded# }" ""
dropped=""
while read -r version path; do
    [[ $version == always || -e $image/$path || -L $image/$path ]] && continue
    [[ -e /$path || -L /$path ]] && ! pacman -Qqo "/$path" > /dev/null 2>&1 && dropped+="/$path "
done < <(grep -v '^#' /usr/share/shadowos/image.before 2> /dev/null)
expect "none that ShadowOS has dropped is left"            "$(tr ' ' '\n' <<< "$dropped" | sort -u | paste -sd' ' | sed 's/^ //')" ""
# A kernel update builds its boot image with this file; one that still asks
# for the live medium's parts would build an image that cannot find the disk.
expect "a kernel update will build a boot image for this disk, not for the medium" \
    "$(grep -c archiso /etc/mkinitcpio.conf /etc/mkinitcpio.conf.d/* /etc/mkinitcpio.d/* 2> /dev/null | awk -F: '{ n += $NF } END { print n + 0 }')" 0
expect "the installation's log is kept, for root"          "$(stat -c '%a %U' /var/log/shadowos-install.log 2> /dev/null)" "600 root"
leaked=$(grep -cF -e "$password" -e "$passphrase" /var/log/shadowos-install.log 2> /dev/null)
expect "without either password in it"                     "${leaked:-missing}" 0

# ── Logging in ───────────────────────────────────────────────────────────────
# The one thing nothing above shows: that the person who chose this account
# gets in with it. install-test.sh types the password at the machine's
# keyboard each time it reads "::login" here: the keys that spell it on the
# chosen layout, then Enter. It works if the login screen starts with the
# account's name filled in, reads the keyboard with the chosen layout, and
# starts the desktop.
echo
echo "Logging in at the login screen:"
session() { [[ -n $(loginctl list-sessions --no-legend 2> /dev/null | awk -v user="$username" '$3 == user && $6 == "user"') ]]; }
logged_in=no
for attempt in 1 2 3; do
    # Not before the login screen has drawn itself and taken the keyboard.
    sleep $(( 10 * patience ))
    echo "::login"
    if within 30 session; then
        logged_in=yes
        break
    fi
done
if [[ $logged_in == yes ]]; then
    ok "the chosen account gets in with its password, typed on the chosen keyboard layout"
    # Not by its name alone: start-hyprland runs "Hyprland --version-json" three
    # times before it starts the desktop. Only the desktop makes this directory.
    desktop() { pgrep -u "$username" -x Hyprland && [[ -n $(ls "/run/user/$(id -u "$username")/hypr" 2> /dev/null) ]]; }
    if within 60 desktop; then
        ok "and its desktop starts"
    else
        bad "and its desktop starts" "what the session said last:" \
            "$(journalctl -b _UID="$(id -u "$username")" --no-pager -o cat -n 8 2>&1 | cut -c1-200)"
    fi
else
    bad "the chosen account gets in with its password, typed on the chosen keyboard layout" \
        "no session for $username after three tries; what the login screen said last:" \
        "$(journalctl -b -u sddm --no-pager -o cat -n 10 2>&1 | cut -c1-200)"
fi

# ── The browser ──────────────────────────────────────────────────────────────
# Asked itself, in the chosen account: one that has never opened it, or on an
# updated machine one that had used it before the update.
echo
echo "The browser:"
# shellcheck source=shadowos/tests/ask-browser.sh
. "${CREDENTIALS_DIRECTORY:-/nonexistent}/shadowos.install-test.browser"
# shellcheck disable=SC2086
expect "it starts by its name, with ShadowOS's settings in force"  "$(browser_settings "$username" $browser_ours)" "$browser_ours_are"
# shellcheck disable=SC2086
expect "and with LibreWolf's own that ShadowOS counts on"  "$(browser_settings "$username" $browser_theirs)" "$browser_theirs_are"

# ── The next start ───────────────────────────────────────────────────────────
# install-test-modes.sh looks at whether a mode outlives being switched off.
# This is where the machine is put in the first one, as the person whose
# account it is would do it.
echo
echo "Switched off in privacy mode:"
said=$(SUDO_USER=$username shadow-mode privacy 2>&1)
rc=$?
if (( rc == 0 )); then
    ok "privacy mode switches on"
else
    bad "privacy mode switches on" "it ended with $rc:" "$(sed 's/\x1b\[[0-9;]*m//g' <<< "$said" | tail -n 8)"
fi

finish
