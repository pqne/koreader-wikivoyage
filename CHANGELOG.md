# Changelog

## 0.14.1
- The progress bar shares its length by expected time: a photo by its size at the chosen photo size, and pages and photos taken from the guide itself (a refresh) or from an earlier try count as next to nothing. The photo part no longer crawls after the pages raced through.
- A download starts from the times the last one measured on this device, so the split between pages and photos fits from the start.
- 100% only when the book is written: "Building EPUB" shows 99% or less, and the bar moves while the photos go into the book.

## 0.14.0
- Fixed: large downloads (many photos at L or XL) could stop with "Download interrupted" without anyone tapping Cancel. Photos were kept in memory until the book was written, and when memory ran short the plugin took the failed start of a request for a cancel. Photos now go to disk as they arrive, and a request that cannot start is tried again or counted as a failed photo, while the download goes on.
- A stopped download offers "Resume download" besides creating the book without the remaining photos.
- The device stays awake while a download runs (no auto-suspend or sleep in the middle of it).
- "Retry now" after missing photos downloads only those photos.
- Shorter subtitles that fit the title bar in every language; the start screen has none (the save folder has its own entry).
- The log (crash.log) notes what stopped a download, sleep or network loss during one, and every 50 photos the memory in use.

## 0.13.0
- Photo size setting on the start screen: S (330 px), M (500 px, the size until now), L (960 px), XL (1280 px) or fit this screen (the default: the size that suits the device, e.g. 960 px on a 300 dpi Kindle). Larger photos make larger books (about 230 KB per photo at 960 px instead of 70 KB at 500 px).
- A refresh asks when the guide's photo size differs from the current one; with the current size the photos are downloaded again.
- A plugin update no longer rebuilds every saved guide on its next refresh: only updates that change how books are made do.

## 0.12.0
- A refresh leaves a guide that did not change as it is ("Kraków: up to date"): no rebuild, the file is not written again.
- A refresh uses the settings the guide was made with (photos, limits, cover shape). When they differ from the current ones it asks, listing only the differences, whether to keep the book's settings or use the current ones.
- Links to another name of a page in the book (a redirect, such as "Krakow" on the Kazimierz page) lead to that page instead of the internet.

## 0.11.0
- Refresh saved guides: "Refresh this guide" on the start screen while a guide is open, "Refresh saved guides…" otherwise. A refresh makes the same book a new download with the same choice would make (new districts come in), but downloads only pages and photos that are new or changed; after a plugin update it brings the new features. Books keep what they need for this inside the EPUB; guides saved with earlier versions must be saved once more.
- Phrasebooks: the phrasebooks of the page's country (from the Talk section of the country page, the main language first) form their own group, included in the recommended book.
- The About page shows when each page was last edited, and its page names lead to the pages in the book.
- The first page and the About page say how to update the guide.

## 0.10.1
- Links to a place that does not exist in a page (the wiki has some, e.g. "clip joints" in Common scams) no longer end in "Invalid or external link": within a page they are plain text, into another page of the book they go to the start of that page.

## 0.10.0
- Every edition now knows the kind of page (city, region, country, ...) through its English article: "Recommended for a city", "Districts" on the cover, the parent region and country pages and the travel topics also work in German, Spanish, French, Italian, Polish, Portuguese and Dutch.
- The cover names the kind of page first: City · Districts · Go next · More in Małopolskie.
- Book metadata: publication date, date of the newest page revision, keywords (travel guide, the place, its region and country), the page's address, the place it covers, license CC BY-SA 4.0.
- Browse by continent in all eight offered editions.
- An About page on the start screen (version, licenses, project page).
- The download's page counter counts the page itself, like the menu (Page 2 / 49 … 49 / 49).
- Fixes: closing a question during the download (tap outside, Back) no longer leaves it waiting forever; the photo-limit question names only the limits that are set (no more "inf"); districts of districts that are redirects are counted once; the cover is drawn in KOReader's cache folder and the unfinished EPUB is a hidden file that is removed on failure; opening a page needs one request less; "Open in Wikivoyage" from a link keeps the language.
- Internals: the grouping rules are a module of their own and unit tested in CI, the download runs in four steps, duplicated code removed, a script for the translation files (scripts/l10n.lua).

## 0.9.0
- Translations: the plugin's texts are available in German, Spanish, French, Italian, Polish, Portuguese and Dutch (KOReader's interface language; first drafts, corrections welcome).
- The "Go next" section is found in all eight offered editions (English, German, Spanish, French, Italian, Polish, Portuguese, Dutch).
- The cover is a photo, not a map: the page image is used only if it is a photo, else the first photo of the page.
- Cover groups: Districts (city), Places (region), Regions (country), Countries (continent) instead of "Parts of X"; "More in X" for the rest of the region.
- Two titles that lead to one page (a redirect and its target) are offered and counted once (Kraków: 49 pages, not 50).

## 0.8.1
- Every external link has a dashed underline on its text (also on the About page); the globe is gone. Internal links keep the solid underline, and "How to read this book" explains the two looks.
- The progress bar no longer waits when the total is corrected (the real number of photos, the timing of the first photos): it keeps its place and the rest of the bar stands for the remaining work.

## 0.8.0
- Climate charts are plain tables (months, highest and lowest temperature, precipitation, snow) instead of a jumble of numbers; the imperial copy is left out.
- Travel topics are split: practical advice (Pickpockets, Common scams, Tipping) stays "Travel topics"; history, itineraries and themes (Via Baltica, Russian Empire, Cold War Europe) form "Further reading". Both are in the recommended book, but not on the cover.
- The group of the "Go next" destinations is called "Go next"; the parent regions are not listed on the cover.
- The parts of a page are sub-entries of the page in the table of contents (no "Parts of X" heading); the index page lists the same structure and has no explanatory text.
- A first page, "How to read this book", names the Wikivoyage edition and the save date and explains the three link looks.
- The progress bar counts units of work, times the first photos against the pages to fit the device, never moves back and leaves 1% for the cover and the EPUB.

## 0.7.1
- Links that leave the book are easy to tell from internal ones: another website is plain text followed by a small globe that is the link; another Wikivoyage page that is not in the book keeps its text as the link, with a dashed underline; internal links stay underlined. A link whose text is an address (https://..., www....) stays as it was.

## 0.7.0
- Travel topics linked from a page (Pickpockets, Common scams, UNESCO World Heritage List, ...) form their own group, kept off the cover.
- The recommended book now includes the topics for every kind of page except a topic, and the parent pages (region, then country; not super-regions or continents) for a city, region or district. Kraków: 50 pages.
- The table of contents lists pages only (under their group), not the sections of each page.

## 0.6.0
- Districts that are not subpages are found through the guide hierarchy (Riga: Vecrīga, Riga Centrs, ...).
- The parts of the parts (Manhattan's districts under New York City) are offered once, with Skip / Add within the limit / Add all.
- All limits (pages per download, photos per page, photos per book) are off until you set them; with a limit you can still choose "all" at the prompt.
- The page with its parts is the first save option, and a "Recommended" entry knows the kind of page (city, region, country) from the English Wikivoyage's categories: a city with everything around it, a region or country with its parts, a continent, district or topic on its own.

## 0.5.1
- A selection with more pages than the page limit is no longer cut silently: a dialog offers only the first N, all of them, or cancel. The setting is called "Pages per download" and sits next to the photo limits on the start screen.

## 0.5.0
- Photo limits are settings (photos per page and per book, on the start screen when photos are on). When they would leave photos out, the download asks once: only the first N or all of them. Photos left out are reported.
- The cover follows the screen's shape (3:4 screens get a 600x800 cover); the setting "Cover shape" switches back to the classic 2:3.

## 0.4.1
- Fix: photos of the later sections of a big page (Do, Eat, ...) were missing because a page was limited to its first 10 photos; the limit is now 40 distinct photos per page and 400 per book.

## 0.4.0
- Fix: a second download from the same page view, or going back to a page after a download, failed with "attempt to index local 'html'" and could take KOReader down. Errors in menu actions are now caught and shown instead of crashing KOReader.
- After a download with failures you get a dialog: Retry now (fetches only what is missing, nothing is downloaded twice), Open anyway, Keep or Delete; the reason (for example rate limit, HTTP 429) is shown. A build error can be retried the same way.
- Photos fall back to the size the page itself shows when the 500 px thumbnail is refused, and the plugin waits longer when Wikimedia says "too many requests".
- The progress bar never moves backwards (with photos the pages are the first half) and has a Cancel button.
- Bigger cover title; the "Related pages" group is no longer listed on the cover (it keeps its place in the table of contents).

## 0.3.0
- A progress dialog with one bar for the whole download (pages, photos, cover and build) and a cancel cross.
- New cover: the lead photo as square as possible, a big title, the groups of the book as lines and "Wikivoyage"; drawn independent of the screen density.
- Book title "Wikivoyage <page>", series "Wikivoyage", a sentence as description (what is included, download date in KOReader's language), real plurals.
- A last page "About this book" with how the book was made, the licenses, page histories (authors) and photo credits.
- Grouped table of contents (the page, parts, around, region, other) listing only the main sections of each page.
- Layout: more space above headings, photos at 80% of the text width and narrowed just enough for their caption to stay on the page, justified text, unindented first paragraphs, no "X redirects here" hints.
- The "Go next" destinations and the rest of the parent region can be added to a download.

## 0.2.0
- Search Wikivoyage or browse by continent, open a page and save it as an EPUB.
- Save a page alone, with its subpages (districts), with the destinations of its "Go next" section, with the rest of its parent region, or with a hand-picked set; everything goes into one book so the links between the pages work offline.
- Links to pages that are not in the book get an "Open in Wikivoyage" button.
- Books get a generated cover (lead photo, title, page count) and a grouped table of contents (page, parts, around, region, other); only the main sections of each page are listed.
- Optional photos at 80% of the text width; justified text; first paragraphs unindented; disambiguation hatnotes ("X redirects here") removed.
- Languages: any Wikivoyage language; "Go next" destinations for English, German and Spanish.
