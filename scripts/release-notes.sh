#!/usr/bin/env bash
# The release notes of version X.Y.Z: its "## X.Y.Z" section of CHANGELOG.md (from FILE, or from stdin with -). Used for the
# Forgejo release (.forgejo/workflows/release.yml) and the public release commit (scripts/publish-public.sh).
#   scripts/release-notes.sh X.Y.Z [FILE|-]
set -euo pipefail
version=${1:?usage: release-notes.sh X.Y.Z [FILE|-]}
file=${2:-CHANGELOG.md}
[ "$file" = - ] && file=/dev/stdin
notes=$(awk -v v="$version" '$0 ~ "^## " v "( |$)" {on=1; next} /^## / {on=0} on' "$file")
[ -n "$(printf '%s' "$notes" | tr -d '[:space:]')" ] || { echo "no '## $version' section in CHANGELOG.md" >&2; exit 1; }
printf '%s\n' "$notes"
