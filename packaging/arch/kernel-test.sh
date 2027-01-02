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
#   - its protections are at work, and the kernel reports no trouble of its own;
#   - it loads its own modules and no other: not one somebody builds with the headers
#     package, and not with a signature of theirs either;
#   - 32-bit programs and their system calls are refused, a debugger cannot write where
#     the program itself cannot, and programs get no kinds of sockets but the ones meant;
#   - a service that runs as root without its rights cannot loosen any of them (patch 0002);
#   - the first numbers of connections do not follow the clock (patch 0001).
#
# This is the quick look before a kernel is published. The image with it is started,
# installed and used by the tests in shadowos/tests.
#
# Needs qemu-system-x86_64, bsdtar, cpio, kmod, iproute2, tcpdump, nc (openbsd), and
# make, clang, lld, llvm, pahole and openssl for the module. Uses KVM where it can. Takes a minute with it and some five without.
set -euo pipefail

[[ $# -eq 1 && -d $1 ]] || { echo "usage: ${0##*/} <directory with the packages>" >&2; exit 2; }
for tool in qemu-system-x86_64 bsdtar cpio kmod depmod ip tcpdump nc setpriv zstd make clang ld.lld llvm-ar pahole openssl; do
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
    rtl8xxxu rtl8821ae r8723bs brcmfmac brcmsmac b43 mac80211_hwsim
    r8169 r8152 e1000e igb igc atlantic tg3 sky2 alx cdc_ether cdc_ncm ax88179_178a asix rndis_host usbnet
    btusb hci_vhci bnep rfcomm hidp uhid uinput
    snd_hda_intel snd_usb_audio snd_sof_pci_intel_tgl snd_sof_amd_rembrandt snd_soc_dmic snd_aloop
    uvcvideo ipu3_imgu wireguard tun veth bridge macvlan dummy
    esp4 esp6 xfrm_user xfrm_interface pppoe 8021q sch_fq_codel sch_fq sch_cake sch_netem
    nf_tables nft_ct nft_chain_nat nft_masq nft_redir nft_reject_inet nft_fib_inet nft_compat nft_socket nft_tproxy
    virtio_net virtio_blk virtio_scsi virtiofs hv_netvsc vmxnet3 vboxguest
    kvm_intel kvm_amd vfio_pci tpm_tis tpm_crb coretemp k10temp battery ac intel_rapl_msr thinkpad_acpi
"
# One of every kind that was taken out.
GONE="
    af_alg algif_skcipher algif_aead rds tipc phonet can nfc batman_adv vsock l2tp_core tls openvswitch ip_vs mptcp_diag
    ib_core firewire_ohci pcmcia parport gameport floppy ksmbd nfsd target_core_mod ceph afs hfsplus udf ufs minix
    jffs2 erofs gfs2 ocfs2 cramfs ecryptfs dvb_core rc_core msr thunderbolt_net iscsi_tcp
    af_key llc2 crypto_user ah4 ah6 ipcomp ipcomp6 mip6 ip_vti ip6_vti ipip ip_gre ip6_gre ip6_tunnel sit fou vxlan
    geneve macsec ipvlan vrf bonding team eql ifb netdevsim nbd usbip_core 9pnet 9p cls_u32 cls_flower cls_bpf act_mirred
    act_ct sch_hfsc sch_htb sch_qfq sch_drr sch_taprio ntfs st ch snd_pcm_oss snd_mixer_oss ad9832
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
# The same module, signed by somebody else.
openssl req -new -x509 -newkey rsa:2048 -nodes -sha512 -subj "/CN=somebody else" -days 2 \
    -keyout "$work/own/key" -out "$work/own/cert" 2> /dev/null
cp "$work/own/own.ko" "$work/own/stranger.ko"
"$work/headers/usr/lib/modules/$release/build/scripts/sign-file" sha512 "$work/own/key" "$work/own/cert" "$work/own/stranger.ko"

# A 32-bit program that does nothing but end well, and a program that asks for what it
# should not get.
cat > "$work/own/old.S" << 'OLD'
.globl _start
_start: movl $1, %eax
        movl $0, %ebx
        int $0x80
OLD
clang --target=i386-linux-gnu -nostdlib -static -fuse-ld=lld -o "$work/own/old" "$work/own/old.S"
cat > "$work/own/ask.c" << 'ASK'
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <sys/mman.h>
#include <sys/ptrace.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

static const char *write_into(pid_t pid, char *page) {
    char path[32];
    snprintf(path, sizeof path, "/proc/%d/mem", (int)pid);
    int file = open(path, O_RDWR);
    ssize_t n = pwrite(file, "x", 1, (off_t)page);
    close(file);
    return n == 1 ? "written" : "refused";
}

static void refused(int sig) { (void)sig; _exit(2); }

int main(void) {
    /* The system call of 32-bit programs, getpid, from one that is not. Being refused is a
       signal. Caught, it is not in the log, which is looked through for trouble. */
    int status;
    pid_t child = fork();
    if (!child) {
        signal(SIGSEGV, refused);
        long n = 20;
        __asm__ volatile("int $0x80" : "+a"(n) : : "r8", "r9", "r10", "r11", "memory");
        _exit(n <= 0);
    }
    waitpid(child, &status, 0);
    printf("@@ old-call %s\n", WIFEXITED(status) && WEXITSTATUS(status) == 2 ? "refused" : "answered");

    /* As a debugger: into memory the program may write to, and into memory it may not. */
    char *may = mmap(0, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    char *may_not = mmap(0, 4096, PROT_READ, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    child = fork();
    if (!child) for (;;) pause();
    ptrace(PTRACE_ATTACH, child, 0, 0);
    waitpid(child, &status, 0);
    printf("@@ memory %s %s\n", write_into(child, may), write_into(child, may_not));
    kill(child, SIGKILL);

    /* Asking for a socket loads the module for it. */
    printf("@@ sockets");
    for (int family = 1; family < 64; family++) {
        int s = socket(family, SOCK_DGRAM, 0);
        if (s >= 0 || errno != EAFNOSUPPORT) printf(" %d", family);
        if (s >= 0) close(s);
    }
    printf("\n");
    return 0;
}
ASK
clang -O1 -o "$work/own/ask" "$work/own/ask.c"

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
cp "$work"/own/{own.ko,stranger.ko,old,ask} "$machine/"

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
    out=$(timeout 300 modprobe "$module" 2>&1) || case $out in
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
say stranger "$(insmod /stranger.ko 2>&1 && rmmod own 2>&1 && echo loaded)"
/old 2> /dev/null
say old-program "$?"
/ask
# Locking the running kernel must not keep it from its own modules.
echo integrity > /sys/kernel/security/lockdown
rmmod dummy
say signed "$(modprobe dummy 2>&1 && echo loaded)"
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
# refused <what>: what it said instead, if it did not refuse the module for its signature.
refused() { got "$1" | grep -v 'Key was rejected by service' || true; }
check "It refuses a module somebody built for it" "$(refused own)" ""
check "and one with a signature that is not its own" "$(refused stranger)" ""
check "Locked, it still takes its own" "$(got signed)" loaded
check "It does not start a 32-bit program" "$(got old-program)" 126
check "nor answer the system call of one" "$(got old-call)" refused
check "A debugger writes where the program can, and nowhere else" "$(got memory)" "written refused"
# Local, IPv4, IPv6, netlink, packet, PPPoE, Bluetooth, and QRTR, which Wi-Fi cards of
# Qualcomm are spoken to with.
check "Programs get no kinds of sockets but those meant" "$(got sockets)" "1 2 10 16 17 24 31 42"
check "The first numbers of $(got connections) connections do not follow the clock" "$(got connections) $(got clocked)" "8 0"
check "The kernel reports no trouble" "$(got trouble)" ""

echo
if (( failed )); then echo "$failed checks failed."; exit 1; fi
echo "Linux $release is fit to be published."
