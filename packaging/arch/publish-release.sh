#!/usr/bin/env bash
# Publish a repository built by build-repo.sh as the assets of a GitHub release.
#
#   packaging/arch/publish-release.sh <repo-dir> <release-tag>
#
# Needs the gh CLI, with GH_REPO naming the repository and a token that may
# write to its releases. The publish-arch workflow is the only thing meant to
# run this.
#
# Only what changed is uploaded; a run that changed no package uploads nothing
# at all, the database included. A package file that the published database
# lists is never replaced: its name carries its version, pacman keeps
# downloaded packages by name, and build-repo.sh gives changed contents a new
# version. Being asked to replace one means something upstream went wrong, so
# the script stops instead.
set -euo pipefail

[[ $# -eq 2 ]] || { echo "usage: ${0##*/} <repo-dir> <release-tag>" >&2; exit 2; }
tag=$2
cd "$1"
REPO_NAME=shadowos
[[ -f $REPO_NAME.db ]] || { echo "$1 holds no $REPO_NAME.db" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

if ! gh release view "$tag" > /dev/null 2>&1; then
    # --latest=false: "latest" stays with the product releases.
    gh release create "$tag" --target "${GITHUB_SHA:-main}" --latest=false \
        --title "ShadowOS pacman repository" \
        --notes "The signed \`[$REPO_NAME]\` pacman repository. The \`publish-arch\` workflow adds each new package version here and removes the ones it replaces; the tag itself does not move. To use the repository, see [packaging/arch/README.md](https://github.com/$GH_REPO/blob/main/packaging/arch/README.md)."
fi

# What a release holds: asset name, asset id and sha256 (empty for assets
# uploaded before GitHub recorded one).
assets() {
    gh api "repos/$GH_REPO/releases/tags/$tag" \
        --jq '.assets[] | [.name, (.id | tostring), (.digest // "")] | @tsv'
}
assets > "$tmp/assets.tsv"

# The package files the published database lists. The files database carries
# the same entries, in case the other one is missing.
: > "$tmp/listed"
for db in "$REPO_NAME.db" "$REPO_NAME.files"; do
    if cut -f1 "$tmp/assets.tsv" | grep -qxF "$db"; then
        gh release download "$tag" --pattern "$db" --dir "$tmp/published"
        tar -xOf "$tmp/published/$db" --wildcards '*/desc' |
            awk '/^%FILENAME%$/ { getline; print }' > "$tmp/listed"
        break
    fi
done

published_sha() {
    local name=$1 digest
    digest=$(awk -F'\t' -v n="$name" '$1 == n { print $3 }' "$tmp/assets.tsv")
    if [[ -z $digest ]]; then
        gh release download "$tag" --pattern "$name" --dir "$tmp/have" --clobber
        digest="sha256:$(sha256sum "$tmp/have/$name" | cut -d' ' -f1)"
    fi
    echo "$digest"
}

new=() leftover=() kept=0
for f in *.pkg.tar.zst *.pkg.tar.zst.sig; do
    [[ -e $f ]] || continue
    if ! cut -f1 "$tmp/assets.tsv" | grep -qxF "$f"; then
        new+=("$f")
    elif [[ $(published_sha "$f") == "sha256:$(sha256sum "$f" | cut -d' ' -f1)" ]]; then
        kept=$((kept + 1))
    elif grep -qxF "${f%.sig}" "$tmp/listed"; then
        echo "::error title=Refusing to replace a published package::$f is listed by the published database and differs from the file to publish"
        exit 1
    else
        # On the release but not in its database: left by a run that stopped
        # before its database went up. Nobody can have installed it.
        leftover+=("$f")
    fi
done

echo "Already published and unchanged: $kept files."
if (( ${#new[@]} )); then
    echo "New: ${new[*]}"
    gh release upload "$tag" "${new[@]}"
fi
if (( ${#leftover[@]} )); then
    echo "Replacing files left by an unfinished run: ${leftover[*]}"
    gh release upload "$tag" --clobber "${leftover[@]}"
fi

# The databases last, so they never list a package that is not there yet.
#
# pacman fetches a database and then its signature, as two files, and a
# release cannot replace two assets at once. A database served with a
# signature that is not its own is rejected ("invalid or corrupted database"),
# while one served without a signature is accepted: the repository is set up
# with DatabaseOptional (www/arch/install.sh). So a database is replaced in an
# order that never pairs it with the wrong signature:
#
#   1. the new database and signature go up under other names, out of sight,
#      which is the slow part;
#   2. the old signature is moved aside;
#   3. the old database is moved aside and the new one moved into its place.
#      Between those two renames there is no database to fetch, and that is
#      the one moment in which a sync fails;
#   4. after a pause the new signature is moved into place. The pause is for a
#      pacman that fetched the old database just before step 3: by the time
#      the new signature is there, it has long since asked for its signature
#      and been told there is none.
#
# Moving aside and not deleting means every step can be undone, and a step
# that fails leaves the old database in place under its own name.
#
# If assets cannot be renamed at all, which the first rename, of the file just
# uploaded, shows before anything a user fetches has changed, the files are
# replaced in the same order by deleting and uploading. That is slower: there
# is no database for as long as its upload takes.
settle=${DATABASE_SETTLE_SECONDS:-5}   # the pause in step 4; the variable is for tests

id_of() { awk -F'\t' -v n="$2" '$1 == n { print $2 }' "$1"; }

# rename <asset id> <new name>. Three tries: a failure in the middle of a swap
# would leave the repository without its database.
rename() {
    local try
    for try in 1 2 3; do
        gh api -X PATCH "repos/$GH_REPO/releases/assets/$1" -f name="$2" > /dev/null && return 0
        sleep 2
    done
    return 1
}

# already_published <file>: the release has this file, byte for byte.
already_published() {
    cut -f1 "$tmp/assets.tsv" | grep -qxF "$1" &&
        [[ $(published_sha "$1") == "sha256:$(sha256sum "$1" | cut -d' ' -f1)" ]]
}

# swap_database <shadowos.db | shadowos.files>
swap_database() {
    local db=$1 sig=$1.sig now="$tmp/now.tsv" stale id files old_db old_sig new_db new_sig
    mkdir -p "$tmp/up"

    cp "$db" "$tmp/up/$db.new"
    files=("$tmp/up/$db.new")
    if [[ -e $sig ]]; then
        cp "$sig" "$tmp/up/$sig.new"
        files+=("$tmp/up/$sig.new")
    fi
    gh release upload "$tag" --clobber "${files[@]}"

    assets > "$now"
    # Left behind by a run that stopped in the middle of a swap.
    for stale in "$db.old" "$sig.old" "$db.next"; do
        id=$(id_of "$now" "$stale")
        [[ -z $id ]] || gh api -X DELETE "repos/$GH_REPO/releases/assets/$id"
    done
    old_db=$(id_of "$now" "$db") old_sig=$(id_of "$now" "$sig")
    new_db=$(id_of "$now" "$db.new") new_sig=$(id_of "$now" "$sig.new")
    if [[ -z $new_db || ( -e $sig && -z $new_sig ) ]]; then
        echo "::error title=Database not replaced::$db.new was uploaded but the release does not list it; $db is unchanged"
        exit 1
    fi

    if ! rename "$new_db" "$db.next"; then
        echo "::warning title=Database replaced without renames::could not rename an asset on the release, so $db was replaced by deleting and uploading; there was no $db for as long as its upload took"
        [[ -z $old_sig ]] || gh api -X DELETE "repos/$GH_REPO/releases/assets/$old_sig"
        gh release upload "$tag" --clobber "$db"
        if [[ -e $sig ]]; then
            sleep "$settle"
            gh release upload "$tag" --clobber "$sig"
        fi
        return 0
    fi

    if [[ -n $old_sig ]] && ! rename "$old_sig" "$sig.old"; then
        echo "::error title=Database not replaced::could not move $sig aside; $db and its signature are unchanged"
        exit 1
    fi
    if [[ -n $old_db ]] && ! rename "$old_db" "$db.old"; then
        if [[ -z $old_sig ]] || rename "$old_sig" "$sig"; then
            echo "::error title=Database not replaced::could not move $db aside; it and its signature are unchanged"
        else
            echo "::error title=Database not replaced::could not move $db aside; it is unchanged, but its signature could not be put back and is missing until this workflow runs again"
        fi
        exit 1
    fi
    if ! rename "$new_db" "$db"; then
        if [[ -z $old_db ]] || rename "$old_db" "$db"; then
            [[ -z $old_sig ]] || rename "$old_sig" "$sig" || true
            echo "::error title=Database not replaced::could not move the new $db into place; the old one was put back"
        else
            echo "::error title=Repository has no database::could not move the new $db into place, nor put the old one back: the release has no $db until this workflow runs again"
        fi
        exit 1
    fi
    if [[ -n $new_sig ]]; then
        sleep "$settle"
        if ! rename "$new_sig" "$sig"; then
            echo "::error title=Database published without its signature::the new $db is in place but $sig could not be; the next run publishes both again"
            exit 1
        fi
    fi
}

# A database that is on the release already, byte for byte, stays where it is:
# build-repo.sh hands back the published databases when no package changed.
databases=0
for db in "$REPO_NAME.files" "$REPO_NAME.db"; do
    [[ -e $db ]] || continue
    if already_published "$db" && { [[ ! -e $db.sig ]] || already_published "$db.sig"; }; then
        continue
    fi
    swap_database "$db"
    databases=$((databases + 1))
done
if (( databases )); then
    echo "Databases replaced: $databases."
else
    echo "The database is already published as it is: nothing uploaded for it."
fi

# Then drop whatever the new database no longer lists, and the databases that
# were moved aside.
gh release view "$tag" --json assets --jq '.assets[].name' |
    while read -r name; do
        if [[ ! -e $name ]]; then
            echo "Removing $name"
            gh release delete-asset "$tag" "$name" --yes
        fi
    done
