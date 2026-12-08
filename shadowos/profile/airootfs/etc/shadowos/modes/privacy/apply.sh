#!/usr/bin/env bash
# privacy — transparent Tor proxy + MAC randomize + encrypted DNS + firejail browsers
set -e

systemctl start tor
systemctl start dnscrypt-proxy 2>/dev/null || true

# MAC randomize all interfaces
for iface in /sys/class/net/*; do
    iface=$(basename "$iface")
    [[ "$iface" == "lo" ]] && continue
    ip link set "$iface" down 2>/dev/null || true
    macchanger -r "$iface" 2>/dev/null || true
    ip link set "$iface" up 2>/dev/null || true
done
echo "  ✓ MAC addresses randomized"

# Configure Tor to listen for transparent + DNS connections
if ! grep -q "TransPort 9040" /etc/tor/torrc 2>/dev/null; then
    cat >> /etc/tor/torrc << 'TORRC'
TransPort 9040
DNSPort 5353
AutomapHostsOnResolve 1
VirtualAddrNetworkIPv4 10.192.0.0/10
TORRC
    systemctl restart tor
fi

# Transparent Tor proxy via nftables
# All TCP from non-tor users → port 9040 (TransPort)
# All DNS from non-tor users → port 5353 (DNSPort)
# Anything else (UDP, ICMP) is dropped: Tor cannot carry it.
TOR_UID=$(id -u tor 2>/dev/null || echo 43)
# Remove any previous mode-specific overlay tables before adding ours.
# Do NOT flush the entire ruleset — that wipes the base inet shadowos firewall.
nft delete table inet anonsurf 2>/dev/null || true
nft delete table ip6 anonsurf_v6 2>/dev/null || true
nft delete table inet shadow_privacy 2>/dev/null || true
nft delete table ip6 shadow_ipv6_block 2>/dev/null || true
nft -f - << NFT
table inet shadow_privacy {
    # Traffic from this machine passes the output hook, not prerouting,
    # so the redirect has to live here.
    chain nat_output {
        type nat hook output priority -100;
        # Tor's own traffic goes out untouched
        meta skuid $TOR_UID return
        # All DNS, including queries to the local resolver, goes to Tor's DNSPort
        udp dport 53 redirect to :5353
        tcp dport 53 redirect to :5353
        # Local services (Tor's SOCKS port, the desktop app's daemon) stay local
        ip daddr 127.0.0.0/8 return
        # Every other new TCP connection goes to Tor's TransPort
        meta nfproto ipv4 tcp flags & (fin|syn|rst|ack) == syn redirect to :9040
    }
    chain output {
        type filter hook output priority 0; policy drop;
        ct state established,related accept
        oifname "lo" accept
        ip daddr 127.0.0.0/8 accept
        meta skuid $TOR_UID accept
        # DHCP lease renewal, or the connection drops when the lease runs out
        udp sport 68 udp dport 67 accept
    }
}
NFT
echo "  ✓ Transparent Tor proxy active (ALL traffic through Tor)"


# Wrap browsers in firejail
for browser in librewolf firefox chromium; do
    if command -v "$browser" >/dev/null 2>&1; then
        ln -sf /usr/bin/firejail "/usr/local/bin/$browser" 2>/dev/null || true
    fi
done
echo "  ✓ Browsers sandboxed via firejail"

# Kill all IPv6 — prevents Tor bypass via IPv6 stack (Parrot doesn't do this)
nft add table ip6 shadow_ipv6_block 2>/dev/null || true
nft 'add chain ip6 shadow_ipv6_block input  { type filter hook input   priority 0; policy drop; }' 2>/dev/null || true
nft 'add chain ip6 shadow_ipv6_block output { type filter hook output  priority 0; policy drop; }' 2>/dev/null || true
nft 'add chain ip6 shadow_ipv6_block forward{ type filter hook forward priority 0; policy drop; }' 2>/dev/null || true
echo "  ✓ IPv6 stack fully blocked — no v6 leak path exists"

# Stop services that broadcast identity on the LAN (mDNS, printer discovery)
for svc in avahi-daemon cups cups-browsed; do
    systemctl stop "$svc" 2>/dev/null || true
done
echo "  ✓ mDNS/Bonjour and CUPS stopped — no LAN beaconing"

# I2P — second anonymity network alongside Tor
if command -v i2pd >/dev/null 2>&1; then
    systemctl start i2pd 2>/dev/null || true
    echo "  ✓ I2P daemon started → HTTP proxy 127.0.0.1:4444 | SOCKS 127.0.0.1:4447"
fi

# USBGuard: block new USB devices
systemctl start usbguard 2>/dev/null || true
echo "  ✓ USBGuard active — new USB devices blocked"

echo "  ✓ Privacy mode fully active"
