# shellcheck shell=bash
# To be sourced. behind <our list> <Arch's list>...: the packages of our own that Arch
# has under the same name in a newer version, for longer than GRACE. The lists are
# pacman's, as in core.db.
#
# Ours come before Arch's in a release, and that is only good while they keep up. A new
# kernel of Arch's mostly closes a hole, and ours is built from the same source within
# hours. If that fails, people get Arch's kernel and not one with the hole in it.
GRACE=$(( 12 * 3600 ))

behind() {
    local ours=$1 now name version arch_version made
    now=$(date +%s)
    shift
    listed() {
        local list
        for list; do
            bsdtar -xOf "$list" '*/desc' | awk -v OFS='\t' '
                /^%NAME%$/ { getline name } /^%VERSION%$/ { getline version } /^%BUILDDATE%$/ { getline made }
                /^%FILENAME%$/ { if (name != "") print name, version, made; name = "" }
                END { print name, version, made }'
        done | LC_ALL=C sort -t$'\t' -k1,1
    }
    LC_ALL=C join -t$'\t' -o 0,1.2,2.2,2.3 <(listed "$ours") <(listed "$@") |
        while IFS=$'\t' read -r name version arch_version made; do
            (( $(vercmp "$arch_version" "$version") <= 0 || now - made < GRACE )) || echo "$name"
        done
}

# without <list> <package>...: takes the packages out of the list.
without() {
    local list=$1 dir desc name
    shift
    dir=$(mktemp -d) && bsdtar -xf "$list" -C "$dir" || return 1
    for desc in "$dir"/*/desc; do
        for name; do
            [[ $(sed -n '/^%NAME%$/{n;p}' "$desc") != "$name" ]] || { rm -r -- "${desc%/desc}" || return 1; break; }
        done
    done
    bsdtar -czf "$list" -C "$dir" . && rm -rf -- "${dir:?}"
}
