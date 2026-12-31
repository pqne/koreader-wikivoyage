#!/usr/bin/env bash
# Build dist/wikivoyage.koplugin-<version>.zip (the folder wikivoyage.koplugin/ inside, ready to extract into koreader/plugins/).
# The version is read from wikivoyage.koplugin/_meta.lua. Reproducible: sorted names, fixed timestamps, no extra attributes.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(sed -n 's/^ *version = "\([^"]*\)".*/\1/p' wikivoyage.koplugin/_meta.lua)
[ -n "$version" ] || { echo "no version in _meta.lua" >&2; exit 1; }
out="dist/wikivoyage.koplugin-$version.zip"
mkdir -p dist
rm -f "$out"
find wikivoyage.koplugin -type f -print | LC_ALL=C sort | while read -r f; do touch -d '2000-01-01 00:00:00' "$f"; done
find wikivoyage.koplugin -print | LC_ALL=C sort | zip -q -X "$out" -@
echo "$out"
sha256sum "$out"
