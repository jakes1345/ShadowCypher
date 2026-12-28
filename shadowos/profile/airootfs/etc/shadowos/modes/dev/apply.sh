#!/usr/bin/env bash
# dev — normal mode, plus: the CPU at full speed, a few ports open for what you
# are building, and Docker started if you have installed it.
set -e
# shellcheck source=/dev/null
source /etc/shadowos/modes/_network_open.sh
# shellcheck source=/dev/null
source /etc/shadowos/modes/_cpu.sh
shadowos_network_open

cpu_at_full_speed

# ── Ports ────────────────────────────────────────────────────────────────────
# So that a phone or another computer on the network can open what runs here.
# The machine's own firewall has a place for them (dev_ports in
# /etc/nftables.conf), which is empty in every other mode. A database needs
# none: programs on this machine always reach each other.
ports="3000, 8080, 8443, 9000"
if nft add element inet shadowos dev_ports "{ $ports }" 2>/dev/null; then
    echo "  ✓ Open to the local network: ports $ports"
elif nft list table inet shadowos &>/dev/null; then
    echo "  ! The ports could not be opened: /etc/nftables.conf is from an older ShadowOS and"
    echo "    has no place for them. It needs, at the top of table inet shadowos:"
    echo "      set dev_ports { type inet_service; }"
    echo "    and in its input chain, before the reject: tcp dport @dev_ports accept"
else
    echo "  - No ports to open: this machine does not use the firewall of ShadowOS"
fi

if systemctl cat docker.service &>/dev/null; then
    if systemctl start docker.service 2>/dev/null; then
        echo "  ✓ Docker started"
    else
        echo "  ! Docker does not start: systemctl status docker"
    fi
fi
