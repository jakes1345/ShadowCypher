#!/usr/bin/env bash
# Give a release of ShadowOS to everybody.
#
#   SIGN_KEY=<fingerprint> packaging/release/publish.sh <release directory> github
#   SIGN_KEY=<fingerprint> packaging/release/publish.sh <release directory> <directory>
#
# <release directory> is what assemble.sh wrote, once it has been tested. With github
# the release goes to the GitHub releases that www/_redirects sends pacman to: GH_REPO
# names the repository, and gh needs a token that may write to its releases. The
# release-os workflow is the only thing meant to do that. With a directory it goes there
# in the same layout, for a server of your own and for release-test.sh.
#
# What is put where (place.sh):
#
#   os-packages-*   the packages, each once however many releases have it
#   os-releases     the lists: <release>.<repository>.db and .files, which never change
#                   again, and stable.<repository>.db and .files, which are a copy of the
#                   newest release's and what people update from
#
# In that order, so that no list names a package that is not there yet. A machine that
# goes back to the release it had before (shadow-update --undo) reads that release's own
# lists. A release stays for KEEP_DAYS (30), and the newest KEEP_LEAST (5) whatever their
# age; then its lists go, and the packages that no other release has.
#
# It can be stopped and started again at any point. A file that is there already is not
# sent again. GitHub lets a workflow do about a thousand things an hour, and the first
# release is some 1500 files, so this waits when it is told to.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=packaging/release/place.sh
. "$here/place.sh"

die() { echo "${GITHUB_ACTIONS:+::error::}publish: $*" >&2; exit 1; }
say() { echo ">> $*"; }

[[ $# -eq 2 ]] || { echo "usage: SIGN_KEY=<fingerprint> ${0##*/} <release directory> github|<directory>" >&2; exit 2; }
for tool in cmp curl gpg sha256sum tar; do
    command -v "$tool" > /dev/null || die "$tool is needed and is not installed"
done
[[ -r $1/contents.tsv ]] || die "$1 holds no release"
dir=$(cd "$1" && pwd)
to=$2
: "${SIGN_KEY:?names the key to sign with}"
KEEP_DAYS=${KEEP_DAYS:-30} KEEP_LEAST=${KEEP_LEAST:-5}
# Give up when nothing has got through for this long. GitHub counts by the hour.
PATIENCE=${PATIENCE:-4500}
REPOSITORIES=(core extra multilib shadowos-system)     # the system's own last
LISTS=os-releases

release=$(awk -F'\t' '$2 == "shadowos-release" { sub(/-[^-]*$/, "", $3); print $3 }' "$dir/contents.tsv")
[[ -n $release ]] || die "$dir has no shadowos-release"

tmp="$(mktemp -d)"
trap 'rm -rf -- "${tmp:?}"' EXIT
export tmp GH_REPO to

# ── The two places it can go to ──────────────────────────────────────────────
# has <tag>                  prints what is there: name, sha256, whether it is whole, id
# put <tag> <name> <file> <id or ->   puts a file there, in place of the one with that id
# drop <tag> <name> <id>
# get <tag> <name> <file>
if [[ $to == github ]]; then
    : "${GH_REPO:?names the GitHub repository}"
    SENDERS=4
    # The number GitHub has for a release. One that is not there yet is made: it is
    # only a place to keep files in, so "latest" stays with the product's releases.
    number() {
        local tag=$1 said
        [[ -s $tmp/number.$tag ]] && { cat "$tmp/number.$tag"; return; }
        if ! said=$(gh api "repos/$GH_REPO/releases/tags/$tag" --jq .id 2>&1); then
            [[ $said == *"HTTP 404"* ]] || { echo "$said" >&2; return 1; }
            said=$(gh api -X POST "repos/$GH_REPO/releases" -f tag_name="$tag" \
                -f target_commitish="${GITHUB_SHA:-main}" -f make_latest=false \
                -f name="ShadowOS update server: ${tag#os-}" \
                -f body="Files that ShadowOS systems are updated from. The release-os workflow looks after them; there is nothing here to download by hand. See packaging/release/README.md." \
                --jq .id) || return 1
        fi
        echo "$said" | tee "$tmp/number.$tag"
    }
    has() {
        local id
        id=$(number "$1") || return 1
        gh api --paginate "repos/$GH_REPO/releases/$id/assets?per_page=100" \
            --jq '.[] | [.name, ((.digest // "") | ltrimstr("sha256:")), .state, .id] | @tsv'
    }
    drop() { gh api -X DELETE "repos/$GH_REPO/releases/assets/$3" > /dev/null; }
    put() {
        [[ $4 == - ]] || drop "$1" "$2" "$4" || return 1
        gh api -X POST -H "Content-Type: application/octet-stream" --input "$3" \
            "https://uploads.github.com/repos/$GH_REPO/releases/$(cat "$tmp/number.$1")/assets?name=$2" > /dev/null
    }
    get() {
        curl -fsSL --max-time 120 --retry 5 --retry-delay 10 --retry-all-errors -o "$3" \
            "https://github.com/$GH_REPO/releases/download/$1/$2"
    }
    export -f number
    # Did GitHub say no because it has been asked too often? Then it says until when.
    hold_on() {
        local left reset now
        read -r left reset < <(gh api rate_limit --jq '.resources.core | "\(.remaining) \(.reset)"' 2> /dev/null || echo "1000 0")
        now=$(date +%s)
        if (( left < 50 && reset > now )); then
            say "GitHub takes no more this hour: waiting $(( (reset - now) / 60 + 1 )) min"
            sleep $(( reset - now + 10 ))
        else
            say "Something did not get through. Once more in $1 s."
            sleep "$1"
        fi
    }
else
    mkdir -p "$to"
    to=$(cd "$to" && pwd)
    SENDERS=1
    has() {
        local file
        mkdir -p "$to/$1"
        for file in "$to/$1"/*; do
            [[ -e $file ]] || continue
            printf '%s\t%s\tuploaded\t%s\n' "${file##*/}" "$(sha256sum < "$file" | cut -d' ' -f1)" "${file##*/}"
        done
    }
    drop() { rm -f -- "${to:?}/$1/$2"; }
    put() { cp "$3" "$to/$1/.$2.new" && mv -f "$to/$1/.$2.new" "$to/$1/$2"; }
    get() { cp "$to/$1/$2" "$3"; }
    hold_on() { sleep 1; }
fi
export -f put drop

# files_in <list>: the package files a .db names.
files_in() { tar -xOf "$1" --wildcards '*/desc' | awk '/^%FILENAME%$/ { getline; print }'; }
# release_in <list>: the release a shadowos-system.db is of.
release_in() { tar -xOf "$1" --wildcards 'shadowos-release-*/desc' | awk '/^%VERSION%$/ { getline v; sub(/-[^-]*$/, "", v); print v }'; }

# ── What is there now ────────────────────────────────────────────────────────
mapfile -t tags < <({ echo "$LISTS"; awk '$1 ~ /^\/os\// { split($2, part, "/releases/download/"); sub(/\/.*/, "", part[2]); print part[2] }' "$REDIRECTS"; } | sort -u)
# look: writes $tmp/have, a row for each file on the server: tag, name, sha256, state, id
look() {
    local tag
    : > "$tmp/have.new"
    for tag in "${tags[@]}"; do
        has "$tag" > "$tmp/has" || return 1
        awk -v tag="$tag" '{ print tag "\t" $0 }' "$tmp/has" >> "$tmp/have.new"
    done
    mv "$tmp/have.new" "$tmp/have"
}
look || die "could not find out what is on the server"

mkdir "$tmp/lists"
published=()
while IFS= read -r name; do
    get "$LISTS" "$name.shadowos-system.db" "$tmp/lists/$name"
    published+=("$name")
done < <(awk -F'\t' -v tag="$LISTS" '$1 == tag && $4 == "uploaded" && sub(/\.shadowos-system\.db$/, "", $2) && $2 ~ /^[0-9.]+$/ { print $2 }' "$tmp/have" | sort -V)
newest=""
if grep -q "^$LISTS"$'\t'"stable\.shadowos-system\.db"$'\t' "$tmp/have"; then
    get "$LISTS" stable.shadowos-system.db "$tmp/lists/stable"
    newest=$(release_in "$tmp/lists/stable")
fi
say "On the server: ${#published[@]} releases, the newest ${newest:-none}"
[[ $newest != "$release" ]] || die "$release is published already; a release does not change"
if [[ -n $newest && $(printf '%s\n' "$newest" "$release" | sort -V | tail -n 1) != "$release" ]]; then
    die "$release is older than $newest, which is published"
fi
# Lists under this release's name are from a run that did not get to its end. Nobody
# was sent to them.
mapfile -t published < <(printf '%s\n' "${published[@]}" | grep -vxF "$release" | grep . || true)
for name in "${published[@]}"; do files_in "$tmp/lists/$name"; done | sort -u > "$tmp/listed"

# ── Signatures ───────────────────────────────────────────────────────────────
# Arch's packages have their packagers', and ours theirs from when they were built.
# What was made for this release gets one now, and so does every list: it is what
# says which packages belong together.
sign() { gpg --batch --yes --no-armor --local-user "$SIGN_KEY" --output "$1.sig" --detach-sign "$1"; }
while IFS=$'\t' read -r from _ _ file; do
    [[ ! -e $dir/$file.sig ]] || continue
    [[ $from == shadowos ]] || die "$file is Arch's and has no signature"
    say "Signing $file"
    sign "$dir/$file"
done < "$dir/contents.tsv"
for name in "${REPOSITORIES[@]}"; do
    for kind in files db; do sign "$dir/$name.$kind"; done
done

# ── Sending ──────────────────────────────────────────────────────────────────
# plan: reads file names, one a line, as pacman asks for them, and writes what has to be
# on the server: tag, name there, file here, sha256.
plan() {
    local file tag asset
    placed "$1" | while IFS=$'\t' read -r file tag asset; do
        printf '%s\t%s\t%s\t%s\n' "$tag" "$asset" "$dir/$file" "$(sha256sum "$dir/$file" | cut -d' ' -f1)"
    done
}
# missing <plan>: the rows of it that are not on the server as they should be, with the
# id of what is there in their place. (The server can be empty, so awk goes by the name of
# the file it reads, and not by FNR == NR.)
missing() {
    awk -F'\t' -v OFS='\t' '
        FILENAME == ARGV[1] { sha[$1, $2] = $4 == "uploaded" ? $3 : "broken"; id[$1, $2] = $5; next }
        sha[$1, $2] != $4 { print $1, $2, $3, (($1, $2) in id) ? id[$1, $2] : "-" }
    ' "$tmp/have" "$1"
}
# send <plan> <how many at once>
send() {
    local todo=$tmp/todo left before="" since=$SECONDS pause=30
    while true; do
        missing "$1" > "$todo"
        left=$(wc -l < "$todo")
        (( left )) || return 0
        if [[ -n $before ]]; then
            if (( left < before )); then since=$SECONDS pause=30; fi
            (( SECONDS - since < PATIENCE )) || die "$left files did not get through, for $(( PATIENCE / 60 )) minutes"
            hold_on "$pause"
            pause=$(( pause < 480 ? pause * 2 : 600 ))
        fi
        before=$left
        # 255 makes xargs start no more: after one refusal the next would be one too.
        xargs -d '\n' -n 1 -P "$2" bash -c '
            IFS=$'"'\t'"' read -r tag name file id <<< "$1"
            put "$tag" "$name" "$file" "$id" 2> "$tmp/refused.$$" || { head -c 300 "$tmp/refused.$$" >&2; echo " ($name)" >&2; exit 255; }
        ' _ < "$todo" || true
        look || { hold_on "$pause"; look; } || die "could not find out what is on the server"
    done
}

cut -f4 "$dir/contents.tsv" | sed 'p;s/$/.sig/' | plan "$release" > "$tmp/packages"
changed=$(missing "$tmp/packages" | awk -F'\t' '$4 != "-" { sub(/\.sig$/, "", $2); print $2 }' | sort -u | grep -xFf "$tmp/listed" || true)
[[ -z $changed ]] || die "a published release has these under the same names, and not the same files: ${changed//$'\n'/ }"
say "$(missing "$tmp/packages" | wc -l) of $(wc -l < "$tmp/packages") package files are new"
send "$tmp/packages" "$SENDERS"

say "The lists of $release"
for name in "${REPOSITORIES[@]}"; do
    printf '%s\n' "$name".{files,files.sig,db,db.sig}
done > "$tmp/lists.txt"
plan "$release" < "$tmp/lists.txt" > "$tmp/own"
send "$tmp/own" 1

# From here on people get it. One after the other, a list and right after it its
# signature. Not uploaded under another name and then renamed into place: GitHub went on
# serving the old file for most of a minute after that.
say "Making it the newest"
plan stable < "$tmp/lists.txt" > "$tmp/stable"
send "$tmp/stable" 1

# GitHub can go on handing out an old list for some seconds, and that one may name
# packages that go below.
started=$SECONDS
while IFS=$'\t' read -r tag asset file _; do
    until get "$tag" "$asset" "$tmp/served" && cmp -s "$file" "$tmp/served"; do
        (( SECONDS - started < 300 )) || die "$asset is still not served as it was sent, after 5 minutes. Nothing was removed."
        sleep 5
    done
done < "$tmp/stable"
say "$release is what people get now, after $(( SECONDS - started )) s"

# ── What nobody needs any more ───────────────────────────────────────────────
oldest=$(date -u -d "$KEEP_DAYS days ago" +%Y.%m.%d)
kept=() gone=()
for (( i = 0; i < ${#published[@]}; i++ )); do
    name=${published[i]}
    if (( ${#published[@]} - i < KEEP_LEAST )) || [[ ! $name < $oldest ]]; then kept+=("$name"); else gone+=("$name"); fi
done
{
    cut -f4 "$dir/contents.tsv"
    for name in "${kept[@]}"; do files_in "$tmp/lists/$name"; done
} | sort -u > "$tmp/needed"
{
    for name in "${gone[@]}"; do
        awk -F'\t' -v OFS='\t' -v tag="$LISTS" -v start="$name." \
            '$1 == tag && index($2, start) == 1 && $2 ~ /\.(core|extra|multilib|shadowos-system)\.(db|files)(\.sig)?$/ && substr($2, length(start) + 1) !~ /^[0-9]/ { print $1, $2, $5 }' "$tmp/have"
    done
    awk -F'\t' -v OFS='\t' -v tag="$LISTS" '
        FNR == NR { needed[$1]; next }
        $1 != tag { file = $2; sub(/\.sig$/, "", file); if (!(file in needed)) print $1, $2, $5 }
    ' "$tmp/needed" "$tmp/have"
} > "$tmp/drop"
say "Kept: ${kept[*]:-no older release}. Going: ${gone[*]:-none}, and with them $(wc -l < "$tmp/drop") files"
while IFS=$'\t' read -r tag asset id; do
    if ! drop "$tag" "$asset" "$id"; then
        # Nothing depends on this, and the next release tries again.
        echo "${GITHUB_ACTIONS:+::warning::}$asset could not be removed; the rest is left for the next time"
        break
    fi
done < "$tmp/drop"
say "Done: ShadowOS $release"
