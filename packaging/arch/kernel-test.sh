#!/usr/bin/env bash
# Does ShadowOS's kernel start, and is it what it is meant to be?
#
#   packaging/arch/kernel-test.sh <directory with the packages>
#
# Starts the packaged kernel in a virtual machine that consists of the kernel, its
# modules and a handful of programs from this system, and looks from inside:
#
#   - the drivers and file systems a ShadowOS computer needs are there and load, and
#     what was taken out is not;
#   - its protections are at work: a module without this kernel's signature is refused
#     once the kernel is locked, and the kernel reports no trouble of its own;
#   - a module somebody builds with the headers package, with nothing but `make`, loads;
#   - a service that runs as root without its rights cannot loosen any of them (patch 0002);
#   - the first numbers of connections do not follow the clock (patch 0001).
#
# This is the quick look before a kernel is published. The image with it is started,
# installed and used by the tests in shadowos/tests.
#
# Needs qemu-system-x86_64, bsdtar, cpio, kmod, iproute2, tcpdump, nc (openbsd), and
# make, clang, lld, llvm and pahole for the module. Uses KVM where it can. Takes a minute with it and some five without.
set -euo pipefail

[[ $# -eq 1 && -d $1 ]] || { echo "usage: ${0##*/} <directory with the packages>" >&2; exit 2; }
for tool in qemu-system-x86_64 bsdtar cpio kmod depmod ip tcpdump nc setpriv zstd make clang ld.lld llvm-ar pahole; do
    command -v "$tool" > /dev/null || { echo "Missing: $tool" >&2; exit 2; }
done
package=("$1"/linux-hardened-[0-9]*.pkg.tar.zst)
[[ ${#package[@]} -eq 1 && -e ${package[0]} ]] || { echo "$1 has to hold one linux-hardened package" >&2; exit 2; }
headers=("$1"/linux-hardened-headers-[0-9]*.pkg.tar.zst)
[[ ${#headers[@]} -eq 1 && -e ${headers[0]} ]] || { echo "$1 has to hold one linux-hardened-headers package" >&2; exit 2; }

work="$(mktemp -d)"
trap 'rm -rf -- "${work:?}"' EXIT
failed=0
ok()    { printf '  ok    %s\n' "$1"; }
bad()   { failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"; shift; (( $# == 0 )) || printf '          %s\n' "$@"; }
check() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1" "got [$2], and should have got [$3]"; fi; }

# What computers have, and what the image, the installer, the firewall, the VPN, privacy
# and ghost mode, and the tests use.
NEEDED="
    ext4 btrfs xfs f2fs vfat exfat ntfs3 squashfs overlay isofs loop fuse cifs nfsv4
    dm_crypt dm_mod dm_verity zram xts aesni_intel
    nvme ahci ata_piix sd_mod sr_mod usb_storage uas mmc_block sdhci_pci rtsx_pci_sdmmc vmd megaraid_sas mpt3sas
    xhci_pci ehci_pci usbhid hid_generic hid_multitouch i2c_hid_acpi i8042 atkbd psmouse thunderbolt typec_ucsi
    i915 xe amdgpu radeon nouveau virtio_gpu vmwgfx bochs simpledrm
    iwlwifi iwlmvm iwldvm iwlmld ath9k ath10k_pci ath11k_pci ath12k mt7921e mt7925e mt76x2u rtw88_8822ce rtw89_8852be
    rtl8xxxu rtl8821ae brcmfmac brcmsmac b43 mac80211_hwsim
    r8169 r8152 e1000e igb igc atlantic tg3 sky2 alx cdc_ether cdc_ncm ax88179_178a asix rndis_host usbnet
    btusb hci_vhci bnep rfcomm hidp uhid uinput
    snd_hda_intel snd_usb_audio snd_sof_pci_intel_tgl snd_sof_amd_rembrandt snd_soc_dmic snd_aloop
    uvcvideo wireguard tun veth bridge macvlan dummy
    nf_tables nft_ct nft_chain_nat nft_masq nft_redir nft_reject_inet nft_fib_inet nft_compat nft_socket nft_tproxy
    virtio_net virtio_blk virtio_scsi virtiofs hv_netvsc vmxnet3 vboxguest
    kvm_intel kvm_amd vfio_pci tpm_tis tpm_crb coretemp k10temp battery ac intel_rapl_msr thinkpad_acpi
"
# One of every kind that was taken out.
GONE="
    af_alg algif_skcipher algif_aead rds tipc phonet can nfc batman_adv vsock l2tp_core tls openvswitch ip_vs mptcp_diag
    ib_core firewire_ohci pcmcia parport gameport floppy ksmbd nfsd target_core_mod ceph afs hfsplus udf ufs minix
    jffs2 erofs gfs2 ocfs2 cramfs ecryptfs dvb_core rc_core msr thunderbolt_net iscsi_tcp
"

echo "== The package"
bsdtar -xf "${package[0]}" -C "$work" usr
release=$(ls "$work/usr/lib/modules")
modules=$work/usr/lib/modules/$release
echo "        Linux $release, $(find "$modules" -name '*.ko.zst' | wc -l) modules, $(du -sm "$work/usr" | cut -f1) MB"
check "It is named after ShadowOS" "$(grep -cE '^[0-9.]+-hardened[0-9]+-shadowos[0-9]+$' <<< "$release")" 1
# Module names have underscores, files may have dashes.
{ find "$modules" -name '*.ko.zst' -printf '%f\n' | sed 's/\.ko\.zst$//'; sed 's|.*/||; s/\.ko$//' "$modules/modules.builtin"; } |
    tr - _ | sort -u > "$work/there"
sort -u <(tr -s ' \n' '\n' <<< "$NEEDED" | sed '/^$/d') > "$work/needed"
sort -u <(tr -s ' \n' '\n' <<< "$GONE" | sed '/^$/d') > "$work/gone"
check "What a ShadowOS computer needs is there" "$(comm -23 "$work/needed" "$work/there" | paste -sd' ')" ""
check "What was taken out is not" "$(comm -12 "$work/gone" "$work/there" | paste -sd' ')" ""

# Built as a person would, who does not know that this kernel is made with Clang.
mkdir "$work/headers" "$work/own"
bsdtar -xf "${headers[0]}" -C "$work/headers" usr
echo 'obj-m := own.o' > "$work/own/Makefile"
cat > "$work/own/own.c" << 'OWN'
#include <linux/module.h>
static int __init own_init(void) { return 0; }
static void __exit own_exit(void) { }
module_init(own_init);
module_exit(own_exit);
MODULE_DESCRIPTION("a module of one's own");
MODULE_LICENSE("GPL");
OWN
if make -C "$work/headers/usr/lib/modules/$release/build" M="$work/own" modules > "$work/own/log" 2>&1; then
    ok "A module can be built for it"
else
    bad "A module can be built for it" "$(grep -E 'error|Error' "$work/own/log" | head -n 3)"
fi

# ── The machine ──────────────────────────────────────────────────────────────
machine=$work/machine
mkdir -p "$machine"/{proc,sys,dev,tmp,etc,run,usr/{bin,lib/modules}} "$machine/dev"
for link in bin sbin; do ln -s usr/bin "$machine/$link"; done
ln -s bin "$machine/usr/sbin"
for link in lib lib64 usr/lib64; do ln -s "$([[ $link == usr/* ]] && echo lib || echo usr/lib)" "$machine/$link"; done
for tool in bash mount cat ls dmesg grep sed awk sleep uname kmod ip tcpdump nc setpriv zstd head tail sort wc timeout mkdir tr stty; do
    path=$(readlink -f "$(command -v "$tool")")
    cp "$path" "$machine/usr/bin/$tool"
    ldd "$path" 2> /dev/null | grep -oE '/[^ ]+' | while read -r lib; do
        cp -Ln "$lib" "$machine/usr/lib/" 2> /dev/null || true
    done
done
ln -s bash "$machine/usr/bin/sh"
for link in modprobe insmod rmmod lsmod; do ln -s kmod "$machine/usr/bin/$link"; done
echo 'root:x:0:0::/:/bin/bash' > "$machine/etc/passwd"
cp -a "$modules" "$machine/usr/lib/modules/"
rm -f "$machine/usr/lib/modules/$release/vmlinuz"
depmod -b "$machine/usr" "$release" 2> /dev/null || depmod -b "$machine" "$release"
cp "$work/needed" "$machine/needed"
[[ ! -e $work/own/own.ko ]] || cp "$work/own/own.ko" "$machine/own.ko"

cat > "$machine/init" << 'INSIDE'
#!/usr/bin/bash
export PATH=/usr/bin
mount -t proc proc /proc; mount -t sysfs sysfs /sys; mount -t devtmpfs dev /dev; mount -t tmpfs tmpfs /tmp
mount -t securityfs securityfs /sys/kernel/security
exec > /dev/ttyS0 2>&1
say() { echo "@@ $1 $2"; }
say release "$(uname -r)"
# Loading a driver without its device is fine, or refused for just that reason.
while read -r module; do
    out=$(timeout 60 modprobe "$module" 2>&1) || case $out in
        *'No such device'* | *'Operation not supported'*) ;;
        *) say unloadable "$module: ${out##*: }" ;;
    esac
done < /needed
say loaded "$(wc -l < /proc/modules)"

# The first number of eight connections between the same two ports, and when each was made.
ip link set lo up
tcpdump -i lo -n -S -tt -l 'tcp[tcpflags] == tcp-syn and dst port 9' > /tmp/syn 2> /dev/null &
sleep 2
for _ in 1 2 3 4 5 6 7 8; do nc -z -p 40000 127.0.0.1 9; sleep 0.25; done
sleep 1
say connections "$(wc -l < /tmp/syn)"
# The clock counts one up every 64 ns. Two numbers that are as far apart as it moved in
# the time between them were made from it.
say clocked "$(awk '{
    for (i = 1; i <= NF; i++) if ($i == "seq") seq = $(i + 1) + 0
    if (NR > 1) {
        moved = ($1 - at) * 1e9 / 64; apart = seq - was
        while (apart < 0) apart += 4294967296
        if (apart > moved * 0.9 && apart < moved * 1.1) n++
    }
    at = $1; was = seq
} END { print n + 0 }' /tmp/syn)"

# A service that runs as root and has had its rights taken away must not get any of the
# locks open.
held=""
for lock in kernel/unprivileged_userns_clone:1 kernel/tiocsti_restrict:0 kernel/deny_new_usb:1 \
        kernel/device_sidechannel_restrict:0 kernel/kptr_restrict:0 kernel/dmesg_restrict:0; do
    file=/proc/sys/${lock%:*}
    was=$(cat "$file")
    setpriv --bounding-set -sys_admin --inh-caps -sys_admin bash -c "echo ${lock#*:} > $file" 2> /dev/null
    [[ $(cat "$file") == "$was" ]] || held+="${lock%:*} "
done
say opened "$held"
say lsm "$(cat /sys/kernel/security/lsm)"
say guard "$(dmesg | grep -oE 'Using (kCFI|FineIBT)[^ ]*|CFI: Using .*CFI' | head -n 1)"
say own "$(insmod /own.ko 2>&1 && rmmod own 2>&1 && echo loaded)"
echo integrity > /sys/kernel/security/lockdown
# dummy needs no other module, so there is only one reason to refuse it. The signature is
# at the end of the file, and the last thing in it is the word for that.
rmmod dummy
file=$(modprobe --show-depends dummy | sed -n 's/^insmod \([^ ]*\).*/\1/p')
zstd -dqc "$file" > /tmp/signed.ko
head -c -1 /tmp/signed.ko > /tmp/unsigned.ko
say unsigned "$(insmod /tmp/unsigned.ko 2>&1 && echo loaded)"
say signed "$(insmod /tmp/signed.ko 2>&1 && echo loaded)"
# On a processor with a known flaw and no newer microcode, as in many virtual machines, the
# kernel says where to read about it. That line begins with WARNING too.
say trouble "$(dmesg | grep -v 'WARNING: See https://kernel.org/doc/html/latest/admin-guide/hw-vuln/' | grep -E 'WARNING: |BUG: |Oops|CFI failure|UBSAN|general protection|Call Trace' | head -n 5 | tr '\n' '|')"
say taint "$(cat /proc/sys/kernel/tainted)"
say end reached
# A change to the line waits until everything is out. Without it the reset can come before
# the last word.
stty -F /dev/ttyS0 -echo
echo b > /proc/sysrq-trigger
sleep 5
INSIDE
chmod +x "$machine/init"
(cd "$machine" && find . -mindepth 1 | cpio --quiet -o -H newc -R 0:0) > "$work/initrd"

echo "== Started"
accel=(-accel tcg -cpu max) limit=1500
if [[ -w /dev/kvm ]]; then accel=(-accel kvm -cpu host) limit=400; fi
timeout "$limit" qemu-system-x86_64 -machine q35 "${accel[@]}" -smp 2 -m 4G -nodefaults -no-reboot -display none \
    -kernel "$modules/vmlinuz" -initrd "$work/initrd" -serial "file:$work/console" \
    -append "console=ttyS0 quiet loglevel=3 lsm=landlock,lockdown,yama,integrity,apparmor,bpf sysctl.kernel.sysrq=128 panic=1 oops=panic" < /dev/null || true
tr -d '\r' < "$work/console" > "$work/said"
# got <what>: what the machine said about it.
got() { sed -n "s/^@@ $1 //p" "$work/said"; }
if [[ $(got end) != reached ]]; then
    bad "It starts and comes to the end" "Its last words:"
    tail -n 40 "$work/said" | cut -c1-200
    exit 1
fi
check "It starts, and is the one in the package" "$(got release)" "$release"
check "Every driver of those loads ($(got loaded) modules in all)" "$(got unloadable | paste -sd';')" ""
check "Every jump through a pointer is checked" "$(got guard | grep -cE 'kCFI|FineIBT')" 1
check "AppArmor, Landlock, Yama and lockdown are at work" \
    "$(for m in landlock lockdown yama apparmor; do [[ ,$(got lsm), == *",$m,"* ]] || echo "no $m"; done)" ""
check "Root without its rights opens none of the locks" "$(got opened)" ""
check "A module built for it runs" "$(got own)" loaded
check "Locked, it refuses a module without its signature" "$(got unsigned | grep -cE 'not permitted|Key was rejected')" 1
check "and takes one with it" "$(got signed)" loaded
check "The first numbers of $(got connections) connections do not follow the clock" "$(got connections) $(got clocked)" "8 0"
check "The kernel reports no trouble" "$(got trouble)" ""

echo
if (( failed )); then echo "$failed checks failed."; exit 1; fi
echo "Linux $release is fit to be published."
