#!/usr/bin/env bash
# _memory.sh: how ghost mode keeps a directory off the disk. Read by
# ghost/apply.sh, and by "shadow-mode memory", which does it for the audit log
# at a boot in ghost mode, before the audit service starts.
#
# Needs $MODE_STATE, from _torwall.sh.

# in_memory <directory> <size> <what it is> [copy]
in_memory() {
    local dir=$1 size=$2 what=$3 copy=${4:-} stage
    [[ -d $dir ]] || return 0
    if findmnt -n -t tmpfs "$dir" >/dev/null 2>&1; then
        # Ours from before (the mode is being applied again), or this system
        # keeps the place in memory by itself, and then it is not this mode's
        # to take away when it ends.
        grep -qxF "$dir" "$MODE_STATE/ghost-in-memory" 2>/dev/null \
            || echo "  ✓ $what: in memory on this system as it is"
        return 0
    fi
    # Made beside the place and then put over it in one step, so that nothing
    # looking there in between finds it empty.
    if stage=$(mktemp -d /run/shadowos-ghost.XXXXXX) \
        && mount -t tmpfs -o "nosuid,nodev,size=$size,mode=$(stat -c %a "$dir"),uid=$(stat -c %u "$dir"),gid=$(stat -c %g "$dir")" tmpfs "$stage" \
        && { [[ -z $copy ]] || cp -a "$dir/." "$stage/"; } \
        && mount --bind "$stage" "$dir"; then
        grep -qxF "$dir" "$MODE_STATE/ghost-in-memory" 2>/dev/null || echo "$dir" >> "$MODE_STATE/ghost-in-memory"
        umount "$stage" && rmdir "$stage"
        echo "  ✓ $what kept in memory"
        return 0
    fi
    [[ -z ${stage:-} ]] || { umount "$stage" 2>/dev/null; rmdir "$stage" 2>/dev/null; } || true
    echo "  ! $what could not be put in memory, and is still written to the disk"
}

audit_log_in_memory() { in_memory /var/log/audit 160M "Audit log"; }
