#!/usr/bin/env bash
# privacy revert — take the Tor firewall away and put back what the mode changed.
set -e
# shellcheck source=/dev/null
source /etc/shadowos/modes/_torwall.sh

# Going from one Tor mode to the other, the firewall and Tor stay exactly as
# they are. Taking them down and putting them up again would open the machine
# for the moment in between.
case "${SHADOWOS_NEXT_MODE:-}" in
    privacy|ghost) keep_tor=1 ;;
    *)             keep_tor=0 ;;
esac

if (( ! keep_tor )); then
    torwall_down
    echo "  ✓ Tor firewall removed"
    stop_if_started_by_mode tor

    # Browsers back to their own binaries.
    for browser in librewolf firefox chromium; do
        if [[ -L "/usr/local/bin/$browser" && "$(readlink "/usr/local/bin/$browser")" == /usr/bin/firejail ]]; then
            rm -f "/usr/local/bin/$browser"
        fi
    done

    # The services that were stopped so as not to announce this machine: only
    # those the machine is set up to run.
    for svc in avahi-daemon cups; do
        systemctl is-enabled --quiet "$svc" 2>/dev/null && systemctl start "$svc" 2>/dev/null || true
    done

    # A resolver that was running kept answers it got through Tor.
    systemctl try-restart dnscrypt-proxy 2>/dev/null || true

    usb_guard_off
fi

echo "  ✓ privacy: reverted"
