#!/usr/bin/env bash
# Restore normal outbound networking after ghost/privacy lockdown modes.
# Sourced by normal/apply.sh — do not execute directly.
# shellcheck source=/dev/null
source /etc/shadowos/modes/_torwall.sh

shadowos_network_open() {
    # Only the Tor firewall's own table goes. Whatever else the machine has
    # loaded (its own nftables.conf, Docker's or libvirt's rules) was never
    # touched and stays.
    torwall_down
    stop_if_started_by_mode tor
    conntrack -F 2>/dev/null || true

    # Where nftables.service is in use, as on the ISO, make sure its rules are
    # loaded. Where it is not, nobody asked for them: loading the file would
    # switch a firewall on behind the owner's back.
    if systemctl is-enabled --quiet nftables 2>/dev/null; then
        nft -f /etc/nftables.conf
    fi

    # Fresh addresses and resolver state. try-restart leaves alone what is not
    # running: a machine on systemd-networkd must not get a second network
    # manager started under it.
    systemctl try-restart NetworkManager 2>/dev/null || true
    systemctl try-restart dnscrypt-proxy 2>/dev/null || true
}
