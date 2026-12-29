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

# What the release holds now: asset name and sha256 (empty for assets uploaded
# before GitHub recorded one).
gh api "repos/$GH_REPO/releases/tags/$tag" \
    --jq '.assets[] | [.name, (.digest // "")] | @tsv' > "$tmp/assets.tsv"

# The package files the published database lists. The files database carries
# the same entries, in case the other one is missing.
: > "$tmp/listed"
for db in "$REPO_NAME.db" "$REPO_NAME.files"; do
    if grep -qxF "$db" <<< "$(cut -f1 "$tmp/assets.tsv")"; then
        gh release download "$tag" --pattern "$db" --dir "$tmp/published"
        tar -xOf "$tmp/published/$db" --wildcards '*/desc' |
            awk '/^%FILENAME%$/ { getline; print }' > "$tmp/listed"
        break
    fi
done

published_sha() {
    local name=$1 digest
    digest=$(awk -F'\t' -v n="$name" '$1 == n { print $2 }' "$tmp/assets.tsv")
    if [[ -z $digest ]]; then
        gh release download "$tag" --pattern "$name" --dir "$tmp/have" --clobber
        digest="sha256:$(sha256sum "$tmp/have/$name" | cut -d' ' -f1)"
    fi
    echo "$digest"
}

new=() leftover=() kept=0
for f in *.pkg.tar.zst *.pkg.tar.zst.sig; do
    [[ -e $f ]] || continue
    if ! grep -qxF "$f" <<< "$(cut -f1 "$tmp/assets.tsv")"; then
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
# One that is on the release already, byte for byte, stays where it is:
# build-repo.sh hands back the published databases when no package changed,
# and replacing them would only give users a moment in which the database and
# its signature do not belong together.
#
# A changed one is uploaded over the old one, and its signature right after.
# Do not make that a rename (upload under another name, then rename into
# place): GitHub serves a file uploaded under a name within seconds, but after
# a rename it went on serving the old file under that name for most of a
# minute. The check after publishing then fails, and users are handed a
# database that lists packages this script has already removed.
databases=0
for f in "$REPO_NAME.files" "$REPO_NAME.files.sig" "$REPO_NAME.db" "$REPO_NAME.db.sig"; do
    [[ -e $f ]] || continue
    if grep -qxF "$f" <<< "$(cut -f1 "$tmp/assets.tsv")" &&
        [[ $(published_sha "$f") == "sha256:$(sha256sum "$f" | cut -d' ' -f1)" ]]; then
        continue
    fi
    gh release upload "$tag" --clobber "$f"
    databases=$((databases + 1))
done
if (( databases )); then
    echo "Database files uploaded: $databases."
else
    echo "The database is already published as it is: nothing uploaded for it."
fi

# For some seconds GitHub can go on handing out the old database, and that one
# lists the packages that are dropped below. So they stay until the new one, with
# its signature, is what users get. If that takes too long this stops, and the
# next run drops them.
url=https://github.com/$GH_REPO/releases/download/$tag
served() {
    local f
    for f in "$REPO_NAME.db" "$REPO_NAME.db.sig"; do
        [[ -e $f ]] || continue
        curl -fsSL --max-time 30 -o "$tmp/served" "$url/$f" && cmp -s "$f" "$tmp/served" || return 1
    done
}
started=$SECONDS
until served; do
    if (( SECONDS - started > 180 )); then
        echo "::error title=The new database is not served::$url still hands out another $REPO_NAME.db than the one uploaded; the replaced packages were left in place"
        exit 1
    fi
    sleep 5
done
echo "The database is served as uploaded, after $(( SECONDS - started )) s."

# Then drop whatever the new database no longer lists.
gh release view "$tag" --json assets --jq '.assets[].name' |
    while read -r name; do
        if [[ ! -e $name ]]; then
            echo "Removing $name"
            gh release delete-asset "$tag" "$name" --yes
        fi
    done
