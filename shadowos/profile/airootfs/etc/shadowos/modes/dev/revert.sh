#!/usr/bin/env bash
# dev revert — the ports are closed again and the CPU runs as it did.
set -e
# shellcheck source=/dev/null
source /etc/shadowos/modes/_cpu.sh

nft flush set inet shadowos dev_ports 2>/dev/null || true
# What an earlier ShadowOS put there. It never opened anything.
nft delete table inet shadowos_dev 2>/dev/null || true
cpu_as_before
echo "  ✓ Ports closed"
