# shellcheck shell=bash
# Sourced by the scripts beside it. Where a file of a ShadowOS release is kept.
#
# pacman asks shadowcypher.site for it, and www/_redirects sends that request to
# the asset of a GitHub release. Those lines are the only place that says which
# one, and this reads it from them, so what is uploaded is where people are sent.
REDIRECTS=${SHADOWOS_REDIRECTS:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/www/_redirects}

# placed <release>: reads file names, one a line, and prints for each
#   <file> TAB <GitHub release> TAB <asset name>
# It fails at a name no rule has a place for.
placed() {
    awk -v release="$1" -v OFS='\t' '
        FNR == NR {
            if (index($1, "/os/:release/x86_64/") != 1) next
            prefix = substr($1, length("/os/:release/x86_64/") + 1)
            if (sub(/\*$/, "", prefix) != 1 || prefix ~ /[*:]/) {
                print "_redirects: not a rule place.sh can read: " $0 > "/dev/stderr"; bad = 1; exit 1
            }
            starts[++rules] = prefix
            target[rules] = $2
            next
        }
        {
            for (i = 1; i <= rules; i++)
                if (index($0, starts[i]) == 1) break
            if (i > rules) { print "_redirects has no place for " $0 > "/dev/stderr"; bad = 1; exit 1 }
            to = target[i]
            sub(/^.*\/releases\/download\//, "", to)
            slash = index(to, "/")
            tag = substr(to, 1, slash - 1)
            asset = substr(to, slash + 1)
            gsub(/:release/, release, asset)
            sub(/:splat$/, substr($0, length(starts[i]) + 1), asset)
            print $0, tag, asset
        }
        END { exit bad }
    ' "$REDIRECTS" -
}

# asset_name <package file>: its name on the server. pacman takes it from the list,
# whatever it is. GitHub changes the names of files with anything in them but
# letters, digits, dots, dashes and underscores, so those characters go first:
# avahi-1:0.9 becomes avahi-1_0.9, libsigc++ becomes libsigc__.
asset_name() { printf '%s\n' "${1//[^A-Za-z0-9._-]/_}"; }
