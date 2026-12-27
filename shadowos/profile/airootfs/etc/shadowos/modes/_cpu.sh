#!/usr/bin/env bash
# The CPU's speed, for dev and gaming mode. Sourced by them.
#
# power-profiles-daemon is what sets it on ShadowOS, and what the settings menu
# (Super + I) switches; it knows more of a machine than the bare setting of the
# processor. A machine without it, or whose hardware it cannot steer, has its
# processor told directly.
CPU_BEFORE=/run/shadowos/cpu-before

cpu_governors() { compgen -G '/sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor'; }

cpu_at_full_speed() {
    local before file
    mkdir -p "${CPU_BEFORE%/*}"
    if [[ $(powerprofilesctl list 2>/dev/null) == *performance:* ]]; then
        before=$(powerprofilesctl get 2>/dev/null)
        [[ -e $CPU_BEFORE ]] || echo "profile $before" > "$CPU_BEFORE"
        if powerprofilesctl set performance 2>/dev/null; then
            echo "  ✓ CPU at full speed"
            return 0
        fi
    fi
    file=$(cpu_governors | head -n 1) || true
    if [[ -n $file ]]; then
        [[ -e $CPU_BEFORE ]] || echo "governor $(< "$file")" > "$CPU_BEFORE"
        for file in $(cpu_governors); do
            echo performance > "$file" 2>/dev/null || true
        done
        if [[ $(cpu_governors | xargs cat 2>/dev/null | sort -u) == performance ]]; then
            echo "  ✓ CPU at full speed"
            return 0
        fi
    fi
    echo "  - This machine does not let its CPU speed be set (a virtual machine, for one)"
}

cpu_as_before() {
    local how what file
    [[ -r $CPU_BEFORE ]] || return 0
    read -r how what < "$CPU_BEFORE" || true
    case $how in
        profile) powerprofilesctl set "${what:-balanced}" 2>/dev/null || true ;;
        governor)
            for file in $(cpu_governors); do
                echo "$what" > "$file" 2>/dev/null || true
            done
            ;;
    esac
    rm -f "$CPU_BEFORE"
    echo "  ✓ CPU as it was before"
}
