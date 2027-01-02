#!/usr/bin/env bash
# Does shadow-term open the next terminal when one cannot open a window?
#
#   shadowos/tests/term-test.sh
#
# Ghostty needs more of the graphics card than some have. It then ends without a
# window and says all went well (status 0), and whoever pressed Windows + Enter
# saw nothing. The terminals here are small scripts with the real ones' names
# that take the arguments the real ones take; the boot test does it with the
# real ones. Nothing outside a temporary directory is touched.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
term=$here/../profile/airootfs/usr/local/bin/shadow-term
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work"/{bin,run}

failed=0 total=0
check() {
    total=$((total + 1))
    if [[ $2 == "$3" ]]; then printf '  ok    %s\n' "$1"; return; fi
    failed=$((failed + 1))
    printf '  FAIL  %s\n          got [%s], and should have got [%s]\n' "$1" "$2" "$3"
}

# there <name> works|fails|fails-with-3: this terminal is installed, and that is
# how it goes. What it was asked to do is in $work/log.
there() {
    cat > "$work/bin/$1" <<T
#!/usr/bin/env bash
title=-
while (( \$# )); do
    case \$1 in
        --title=*) title=\${1#*=}; shift ;;
        --title)   title=\$2; shift 2 ;;
        -e)        shift; break ;;
        *)         break ;;
    esac
done
echo "$1 title:\$title" >> "$work/log"
case $2 in
    fails)        exit 0 ;;
    fails-with-3) exit 3 ;;
esac
"\$@"
T
    chmod +x "$work/bin/$1"
}
for quiet in notify-send logger; do printf '#!/bin/sh\necho "%s $*" >> "%s/said"\n' "$quiet" "$work" > "$work/bin/$quiet"; done
chmod +x "$work"/bin/*
open() {
    rm -f "$work/log" "$work/said"
    got=$(PATH=$work/bin:/usr/bin:/bin XDG_RUNTIME_DIR=$work/run SHELL=$work/shell bash "$term" "$@" 2> "$work/err" < /dev/null)
    status=$?
    log=$(paste -sd' ' "$work/log" 2> /dev/null)
}
printf '#!/bin/sh\necho "a shell"\n' > "$work/shell"; chmod +x "$work/shell"

there ghostty works; there foot works
open -e printf '%s|' one 'two words' ''
check "the first one runs the command, word for word"  "$got" "one|two words||"
check "and only the first one is asked"                "$log" "ghostty title:-"
open --title "A title" -e echo hello
check "the window gets its title"                      "$log $got" "ghostty title:A title hello"
open
check "with nothing to run, it is a shell"             "$got" "a shell"
open -e bash -c 'exit 7'
check "how the command ended is how it ends"           "$status" 7
open -e no-such-program
check "a program that is not there is named"           "$status $(grep -c 'no program called no-such-program' <<< "$got")" "127 1"

for how in fails fails-with-3; do
    there ghostty "$how"
    open --title "A title" -e echo hello
    check "a first one that $how: the next one opens"  "$log $got $status" "ghostty title:A title foot title:A title hello 0"
    check "and the journal has it"                     "$(grep -c '^logger.*ghostty' "$work/said")" 1
done
there foot fails
open -e echo hello
check "when none can, it says so, and ends with 69"    "$got$status $(grep -c '^notify-send.*ghostty foot' "$work/said")" "69 1"
rm "$work/bin/ghostty" "$work/bin/foot"
if ! PATH=/usr/bin:/bin command -v ghostty kitty foot alacritty > /dev/null; then
    open -e echo hello
    check "with no terminal at all, too"               "$got$status $(grep -c '^notify-send.*There is no terminal' "$work/said")" "69 1"
fi
check "nothing is left behind"                         "$(ls "$work/run")" ""

echo
if (( failed )); then echo "$failed of $total checks failed."; exit 1; fi
echo "All $total checks passed."
