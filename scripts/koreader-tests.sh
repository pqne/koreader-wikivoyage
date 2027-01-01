#!/usr/bin/env bash
# Run the unit tests plus the KOReader-based tests (real json, ffi/archiver, crengine, menus painted offscreen, a scripted reader session)
# in a throwaway directory. Uses the unpacked KOReader in $KOREADER_DIR when set (the ci-koreader CI image has one in /opt/koreader),
# otherwise downloads the KOReader Linux x86_64 release once (~30 MB). Needs network access to wikivoyage.org. Exits 1 on any FAIL line.
#   scripts/koreader-tests.sh [WORKDIR] [KOREADER_VERSION]        e.g. scripts/koreader-tests.sh /tmp/wv-test v2026.07.1
# The page snapshots (PNG) end up in WORKDIR/out for a look with your own eyes. Delete WORKDIR afterwards.
set -euo pipefail
cd "$(dirname "$0")/.."
work=${1:-/tmp/wv-test}
ver=${2:-v2026.07.1}
mkdir -p "$work/out" "$work/home"
kr=${KOREADER_DIR:-$work/lib/koreader}
if [ ! -x "$kr/luajit" ]; then
  kr=$work/lib/koreader
  curl -fsSL -o "$work/kr.tar.xz" "https://github.com/koreader/koreader/releases/download/$ver/koreader-linux-x86_64-$ver.tar.xz"
  tar -C "$work" -xf "$work/kr.tar.xz" && rm -f "$work/kr.tar.xz"
fi
luajit tests/unit.lua
plugin=$(pwd)/wikivoyage.koplugin
tests=$(pwd)/tests
cd "$kr"
export HOME="$work/home" SDL_VIDEODRIVER=dummy
log=$(mktemp)
trap 'rm -f "$log"' EXIT
./luajit "$tests/integration.lua" "$plugin" "$work/out" "Kraków" 2>&1 | grep -E '^(ok|FAIL|pages:|rendered)|error|attempt' | tee -a "$log" || true
./luajit "$tests/ui-smoke.lua" "$plugin" "$work/out" "Kraków" 2>&1 | grep -E '^(ok|done)|error|attempt' | tee -a "$log" || true
./luajit "$tests/nested.lua" "$plugin" "$work/out" 2>&1 | grep -E '^(ok|FAIL|done)|error|attempt' | tee -a "$log" || true
./luajit "$tests/kinds.lua" "$plugin" "$work/out" 2>&1 | grep -E '^(ok|FAIL|done)|error|attempt' | tee -a "$log" || true
./luajit "$tests/gonext.lua" "$plugin" "$work/out" 2>&1 | grep -E '^(ok|FAIL|done)|error|attempt' | tee -a "$log" || true
if grep -qE '^FAIL|attempt to|stack traceback' "$log" || ! grep -q '^done' "$log"; then echo "KOReader tests FAILED" >&2; exit 1; fi
