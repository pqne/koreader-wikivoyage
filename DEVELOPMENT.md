# Development

- `luajit tests/unit.lua`: unit tests of the pure modules (`wvhtml`, `wvapi`, `wvbundle`, `wvepub`), no KOReader needed.
- `scripts/koreader-tests.sh [WORKDIR]`: the same plus the tests that run in KOReader's own LuaJIT (live Wikivoyage requests, EPUB opened by crengine, menus painted to PNG). `tests/2-flow-test.lua` is a user patch that drives a real reader session in the emulator (see its header).
- `luacheck wikivoyage.koplugin tests` (config in `.luacheckrc`); `scripts/build-zip.sh` builds the release zip into `dist/`.
- Layout: `wvhtml` (clean / rewrite article HTML), `wvapi` (API URLs and responses), `wvbundle` (page set, links, images), `wvepub` (EPUB files), `wvcover` (cover image), `wvnet` (HTTP), `wvdownload` (Trapper-based orchestration), `main.lua` (menus).
- Releases: bump `version` in `wikivoyage.koplugin/_meta.lua`, add a `## X.Y.Z` section to `CHANGELOG.md`, tag `vX.Y.Z`; the release workflow builds the zip and attaches it to a release. The tag must match the version in `_meta.lua`.
