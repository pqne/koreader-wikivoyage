#!/usr/bin/env bash
# Publish the release tags to a public remote as a clean, linear history: ONE commit per release, authored by the project owner,
# containing the tree of the tag (without the dev-only paths below) and the CHANGELOG.md section of the release as its message.
# The development history (branches, pull requests, agent commits) never leaves this repository. Never force-pushes.
#   PUBLIC_NAME="Name" PUBLIC_EMAIL="mail" scripts/publish-public.sh REMOTE_URL
#   PUBLIC_NAME=... PUBLIC_EMAIL=... scripts/publish-public.sh --preview [REF]   (look at the result as branch `public-preview` of this repo, nothing leaves it)
# Tags vX.Y.Z that the remote already has are skipped, so running it again is harmless (a tag that was deleted on the remote
# gets re-created on the existing release commit; prerelease tags are never published). A release needs
# `version = "X.Y.Z"` in wikivoyage.koplugin/_meta.lua and a "## X.Y.Z" section in CHANGELOG.md.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
mode=publish
[ "${1:-}" = "--preview" ] && mode=preview
remote=${1:-}
[ "$mode" = preview ] || : "${remote:?usage: publish-public.sh REMOTE_URL | --preview [REF]}"
: "${PUBLIC_NAME:?set PUBLIC_NAME}" "${PUBLIC_EMAIL:?set PUBLIC_EMAIL}"
excludes=(':!.forgejo')

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
pub="$work/pub"

# make_commit REF TAG: replace the tree of $pub by the tree of REF (minus the dev-only paths) and commit it as one release commit
make_commit() {
  local ref=$1 tag=$2 version=${2#v} meta notes
  meta=$(git show "$ref:wikivoyage.koplugin/_meta.lua" | sed -n 's/^ *version = "\([^"]*\)".*/\1/p')
  [ "$meta" = "$version" ] || { echo "$tag: _meta.lua says version $meta" >&2; exit 1; }
  notes=$(git show "$ref:CHANGELOG.md" | awk -v v="$version" '$0 ~ "^## " v "( |$)" {on=1; next} /^## / {on=0} on')
  [ -n "$(printf '%s' "$notes" | tr -d '[:space:]')" ] || { echo "$tag: no '## $version' section in CHANGELOG.md" >&2; exit 1; }
  find "$pub" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
  git archive --format=tar "$ref" -- . "${excludes[@]}" | tar -x -C "$pub"
  git -C "$pub" add -A
  git -C "$pub" -c user.name="$PUBLIC_NAME" -c user.email="$PUBLIC_EMAIL" commit -q --allow-empty -m "Release $tag" -m "$notes"
  git -C "$pub" -c user.name="$PUBLIC_NAME" -c user.email="$PUBLIC_EMAIL" tag -a "$tag" -m "$tag"
}

if [ "$mode" = preview ]; then
  # what the public repo would get for REF (default origin/main) as its next release, pushed as the branch `public-preview`
  # of THIS repository (force-updated, for looking at it in the web UI); the public remote is not touched
  ref=${2:-origin/main}
  version=$(git show "$ref:wikivoyage.koplugin/_meta.lua" | sed -n 's/^ *version = "\([^"]*\)".*/\1/p')
  git init -q -b public-preview "$pub"
  make_commit "$ref" "v$version"
  git -C "$pub" log --stat --format='%an <%ae>%n%s%n%n%b' | head -60
  git -C "$pub" push -q -f "$(git remote get-url origin)" public-preview
  echo "preview branch public-preview updated (view it next to main)"
  exit 0
fi

git init -q -b main "$pub"
git -C "$pub" remote add origin "$remote"
git -C "$pub" fetch -q origin main --tags 2>/dev/null || true
if git -C "$pub" rev-parse -q --verify origin/main >/dev/null; then
  git -C "$pub" checkout -q -B main origin/main
fi

published=0
for tag in $(git tag --list 'v*' --sort=version:refname); do
  [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue   # stable versions only
  if git -C "$pub" rev-parse -q --verify "refs/tags/$tag" >/dev/null; then continue; fi
  # the release commit may already be there (tag deleted on the remote by hand): tag that commit instead of committing again
  existing=$(git -C "$pub" log --format=%H --fixed-strings --grep="Release $tag" -n 1 2>/dev/null || true)
  if [ -n "$existing" ] && [ "$(git -C "$pub" log -1 --format=%s "$existing")" = "Release $tag" ]; then
    git -C "$pub" -c user.name="$PUBLIC_NAME" -c user.email="$PUBLIC_EMAIL" tag -a "$tag" -m "$tag" "$existing"
    echo "re-tagged existing release commit for $tag"
  else
    make_commit "$tag" "$tag"
  fi
  published=$((published + 1))
  echo "prepared $tag"
done

if [ "$published" -eq 0 ]; then echo "nothing to publish"; exit 0; fi
git -C "$pub" push origin main --tags
echo "published $published release(s) to $remote"
