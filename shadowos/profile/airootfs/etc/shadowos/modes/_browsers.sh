#!/usr/bin/env bash
# Browsers in a sandbox, for the modes that go through Tor. Sourced by
# privacy/apply.sh and privacy/revert.sh.
#
# The sandbox is firejail's, with the profile it has for each browser: of the
# home directory the browser sees its own profile and the Downloads folder,
# and nothing else. A browser is opened in two ways, and both have to lead
# there:
#
#  - By its name: a key, a terminal, a program that starts "librewolf".
#    /usr/local/bin comes before /usr/bin in PATH, and a link to firejail
#    there takes over the name (firejail goes by the name it is called with).
#  - By its desktop entry: the launcher, and a link opened in another program.
#    The entry names the program by its full path, in /usr/lib, which goes
#    past the link. So a copy of the entry goes into
#    /usr/local/share/applications, which is looked in before
#    /usr/share/applications, and that one names the link.

BROWSERS="librewolf firefox chromium"
BROWSER_ENTRIES=/usr/local/share/applications
BROWSER_NOTE="# Written by ShadowOS for as long as privacy or ghost mode is on."

browsers_sandboxed() {
    local browser entry copy pid open="" past=""
    if [[ ! -x /usr/bin/firejail ]]; then
        echo "  ! firejail is not installed: browsers run without a sandbox"
        return 0
    fi
    for browser in $BROWSERS; do
        [[ -x /usr/bin/$browser ]] || continue
        ln -sfn /usr/bin/firejail "/usr/local/bin/$browser" 2>/dev/null || past+=" $browser"
        entry=/usr/share/applications/$browser.desktop
        copy=$BROWSER_ENTRIES/$browser.desktop
        if [[ -r $entry ]]; then
            mkdir -p "$BROWSER_ENTRIES"
            {
                echo "$BROWSER_NOTE"
                sed -E "s#^(Exec|TryExec)=/[^ ]*/$browser( |\$)#\1=/usr/local/bin/$browser\2#" "$entry"
            } > "$copy" 2>/dev/null || true
            # An entry that is written some other way than the ones known here.
            if ! grep -q "^Exec=" "$copy" 2>/dev/null || grep "^Exec=" "$copy" | grep -qv "^Exec=/usr/local/bin/$browser"; then
                past+=" $browser"
            fi
        fi
        # One in a sandbox sees a filesystem of its own, not the machine's.
        for pid in $(pgrep -x "$browser" 2>/dev/null); do
            if [[ $(readlink "/proc/$pid/ns/mnt" 2>/dev/null) == "$(readlink /proc/1/ns/mnt)" ]]; then
                open+=" $browser"
                break
            fi
        done
    done
    if [[ -n $past ]]; then
        echo "  ! Not in the sandbox when it is opened from the launcher:$past"
    else
        echo "  ✓ Browsers run in a sandbox from now on (firejail)"
    fi
    if [[ -n $open ]]; then
        echo "  ! Open since before, and not in the sandbox:$open. Close it and open it again."
    fi
}

browsers_as_installed() {
    local browser link copy
    for browser in $BROWSERS; do
        link=/usr/local/bin/$browser
        if [[ -L $link && $(readlink "$link") == /usr/bin/firejail ]]; then
            rm -f "$link"
        fi
        copy=$BROWSER_ENTRIES/$browser.desktop
        if [[ -f $copy && $(head -n 1 "$copy") == "$BROWSER_NOTE" ]]; then
            rm -f "$copy"
        fi
    done
}
