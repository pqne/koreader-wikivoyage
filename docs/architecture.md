# Architecture

A KOReader plugin in Lua (LuaJIT 2.1, Lua 5.1 syntax: no UTF-8 letters in identifiers). It reads Wikivoyage through the
MediaWiki API and builds one EPUB per download. The code is split into **pure modules**, which have no KOReader dependency and
are unit tested with a plain LuaJIT in the gating CI, and **runtime modules**, which need KOReader and are tested in its
emulator (`tests/*.lua` except `unit.lua`).

## Modules

| Module | Kind | Responsibility |
|---|---|---|
| `wvhtml` | pure | String handling of article HTML: cleaning, link rewriting, image collection, climate tables, anchors, URL helpers (`absolute_url`, `url_path_escape`, `wiki_url`). |
| `wvapi` | pure | API URLs and the parsing of API responses into plain tables (they cross Trapper's subprocess boundary). |
| `wvgroups` | pure | Which linked page goes into which group, the group table (labels, descriptions, cover), the kind of a page, the recommended books, group helpers (`titles`, `of_kinds`, `cut`, `restrict`, `with_titles`). |
| `wvbundle` | pure | The pages of one book: adding, aliases of redirects, finalizing (clean, links, images, anchors), image limits. |
| `wvepub` | pure | The files of the EPUB (contents, index, first page, About page, OPF metadata); writing through an archiver passed in. |
| `wvgettext` | pure | The plugin's own translations (`l10n/*.po`), falls back to KOReader's gettext and English; `template`. |
| `wvnet` | runtime | HTTP (retries on 429/503) and the multi-request lookups (children, topics, ancestors, phrasebooks, revisions). |
| `wvcover` | runtime | The cover image, drawn with KOReader's widgets. |
| `wvprogress` | runtime | The progress dialog; it is also the "trap widget" that cancels a running request. |
| `wvdownload` | runtime | Requests in Trapper subprocesses (`run_task`, `run_bytes`), page context (`fetch_page`), questions during a download (`choose`), the four steps of `Download.run` (pages, parts of the parts, photos, book), the book's translated texts and the menu lines of the book settings (`setting_line`, also used by the start screen), the data a book carries about itself (`wikivoyage/book.json` in the EPUB: the choice of pages, the answers, the limits, the pages as the wiki gave them, the photo addresses) and `Download.refresh`. |
| `main.lua` | runtime | Menus, settings, the start screen, the page view, download dialogs and results. |

## Rules

1. **Pure stays pure.** `wvhtml`, `wvapi`, `wvgroups`, `wvbundle`, `wvepub` and `wvgettext` require only each other (and
   `ffi/util` / `gettext` optionally through `pcall`). `tests/unit.lua` checks this.
2. **One place per concern.** Network access only in `wvnet`; Trapper subprocesses only in `wvdownload`; widgets only in
   `main.lua`, `wvprogress`, `wvcover` and `wvdownload.choose`; the rules of which page goes into which group, and the labels of
   the groups, only in `wvgroups`; HTML string handling only in `wvhtml`; API URLs and response shapes only in `wvapi`.
3. **No second copy of a helper.** Before writing a loop or a small function, look for it in the module that owns the
   concern (the table above names the shared helpers). Batches of titles go through `wvnet`'s `batched`, page copies through
   `Bundle.copy_page`, group copies through `Groups.with_titles`.
4. **Data crossing the subprocess boundary** is made of strings, numbers, booleans and tables only (decoded JSON `null` can be
   a function: the `wvapi` parsers check every type).
5. **Texts.** No user-visible text outside `_()` / `N_()`; no English defaults for long texts in pure modules (the caller
   passes translated texts, as `wvdownload` does for the book).
6. **Per edition data** (section names of "Go next", the continents) lives in one table each (`GO_NEXT` in `wvgroups`,
   `REGIONS` in `main.lua`); the kind of a page, the travel topics and the phrasebooks come from the English Wikivoyage's
   categories, for other editions through the English titles of their articles.
7. **A refresh is a download.** `Download.refresh` sorts the page's links into groups again and applies the stored choice and
   answers, then runs `Download.run` with a cache made of the old book's unchanged pages and its photos: the result must be
   the book a new download with the same choice makes. No second code path for building a refreshed book. The book keeps the
   settings it was made with (photos, photo size, limits, cover shape); when they differ from the current ones the user chooses, and a
   refresh that would change nothing (no page downloaded, same pages and settings, built with a version from `REBUILD_BEFORE`
   on) leaves the file as it is. What a newer plugin redoes for an older guide is decided by three versions in
   `wvdownload.lua` (`REBUILD_BEFORE`, `REFETCH_PAGES_BEFORE`, `REFETCH_PHOTOS_BEFORE`, raised in release PRs, see
   `AGENTS.md`), not by the plugin version itself: a release that changes only menus leaves saved guides alone.
8. **A download never fails because of an extra.** The cover photo, the revision dates and the phrasebooks are optional: a
   failed request leaves them out.
