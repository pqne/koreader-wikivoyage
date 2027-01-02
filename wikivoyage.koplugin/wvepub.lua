-- Builds the files of an EPUB 2 for a finalized wvbundle. Pure, no KOReader dependencies
-- except Epub.write(), which gets KOReader's ffi/archiver passed in.

local Html = require("wvhtml")

local Epub = {}

local esc = Html.escape_attr

local STYLESHEET = [[
body { text-align: left; text-indent: 0; }
p, li, dd, blockquote { text-align: justify; }
figcaption, td, th { text-align: left; }
h1, h2, h3, h4, h5, h6 { margin-top: 0.9em; margin-bottom: 0.4em; hyphens: none; text-align: start; page-break-after: avoid; page-break-inside: avoid; }
h1 { font-size: 150%; }
h2 { font-size: 135%; margin-top: 1.9em; margin-bottom: 0.5em; }
h3 { font-size: 120%; margin-top: 1.4em; }
h4 { font-size: 110%; margin-top: 1.1em; }
/* a sub-heading right under a heading (Do / Theaters) needs no extra air */
div.mw-heading + div.mw-heading h3, div.mw-heading + div.mw-heading h4 { margin-top: 0.3em; }
h1.wvtitle { page-break-before: always; margin-top: 0; }
p { margin-top: 0; margin-bottom: 0.4em; text-indent: 1.2em; }
h1 + p, h2 + p, h3 + p, h4 + p, div + p, figure + p, table + p, ul + p, ol + p, dl + p, blockquote + p, .mw-parser-output > p:first-child { text-indent: 0; }
li p, dd p, td p, th p, figcaption p { text-indent: 0; }
ul, ol { margin: 0.3em 0; }
li ul { margin: 0.1em 0 0 1.3em; }
li { margin-bottom: 0.25em; }
dl { margin-left: 0; }
dd { margin-left: 1.3em; }
table { font-size: 90%; margin: 0.5em 0; border-spacing: 1px; }
th, td { padding: 3px; }
th { background-color: #DDD; text-align: center; }
table.wvclimate { font-size: 80%; margin: 0.8em 0; width: 100%; }
table.wvclimate td { text-align: center; padding: 2px 1px; }
table.wvclimate td:first-child { text-align: left; }
caption { font-weight: bold; text-align: left; }
sup, sub { font-size: 70%; }
a { display: inline; text-decoration: underline; color: inherit; font-weight: inherit; font-size: inherit; vertical-align: baseline; }
a.nolink { text-decoration: none; }
a.wvext { text-decoration: none; border-bottom: 1px dashed; }
p.wvsource { font-size: 80%; font-style: italic; margin-bottom: 1em; }
.listing-name { font-weight: bold; }
.regionlistitem-colorcell { width: 0.6em; }
.hatnote { font-style: italic; margin-bottom: 0.5em; }
img { max-width: 100%; }
img.wvimg { width: 100%; height: auto; page-break-after: avoid; }
div.cover { text-align: center; page-break-after: always; }
div.cover img { max-width: 100%; max-height: 100%; }
figure { width: 80%; margin: 0.5em auto; padding: 0; text-align: center; text-indent: 0; page-break-inside: avoid; }
figcaption { font-size: 85%; font-style: italic; page-break-before: avoid; }
]]

local function xhtml(lang, title, body)
    return string.format([[<html xmlns="http://www.w3.org/1999/xhtml" lang="%s">
<head>
  <meta http-equiv="Content-Type" content="text/html; charset=utf-8"/>
  <title>%s</title>
  <link type="text/css" rel="stylesheet" href="stylesheet.css"/>
</head>
<body>
%s
</body>
</html>
]], esc(lang), Html.escape(title), body)
end

local function build_ncx(entries, uid, title)
    local parts, cur, depth = {}, 0, 1
    for i, e in ipairs(entries) do
        local level = math.min(e.level, cur + 1)
        while cur >= level do
            parts[#parts + 1] = "</navPoint>"
            cur = cur - 1
        end
        cur = level
        if level > depth then depth = level end
        parts[#parts + 1] = string.format(
            '<navPoint id="n%d" playOrder="%d"><navLabel><text>%s</text></navLabel><content src="%s"/>',
            i, i, Html.escape(e.label), esc(e.src))
    end
    while cur > 0 do
        parts[#parts + 1] = "</navPoint>"
        cur = cur - 1
    end
    return string.format([[<?xml version='1.0' encoding='utf-8'?>
<!DOCTYPE ncx PUBLIC "-//NISO//DTD ncx 2005-1//EN" "http://www.daisy.org/z3986/2005/ncx-2005-1.dtd">
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head>
    <meta name="dtb:uid" content="%s"/>
    <meta name="dtb:depth" content="%d"/>
    <meta name="dtb:totalPageCount" content="0"/>
    <meta name="dtb:maxPageNumber" content="0"/>
  </head>
  <docTitle><text>%s</text></docTitle>
  <navMap>
%s
  </navMap>
</ncx>
]], esc(uid), depth, Html.escape(title), table.concat(parts, "\n"))
end

-- The entries of the pages in the table of contents and in the index page, the same structure for both:
-- the parts of the page are sub-entries of the page (no heading of their own), the parts of those parts follow under a
-- heading one level down; the other groups (go next, region, topics, ...) have a heading of their own.
-- Returns { { level =, label =, src = }, ... }.
local function page_entries(bundle)
    local entries, current_group = {}, nil
    for _, page in ipairs(bundle.pages) do
        local base = 1
        if page.group_role == "parts" then
            base = 2
            current_group = page.group
        elseif page.group_role == "nested" then
            if page.group ~= current_group then
                entries[#entries + 1] = { level = 2, label = page.group, src = page.file }
                current_group = page.group
            end
            base = 3
        elseif page.group then
            if page.group ~= current_group then
                entries[#entries + 1] = { level = 1, label = page.group, src = page.file }
                current_group = page.group
            end
            base = 2
        else
            current_group = nil
        end
        entries[#entries + 1] = { level = base, label = page.title, src = page.file }
    end
    return entries
end

-- The index page: the title and the entries as nested lists, like the table of contents (nothing else).
local function index_page(bundle, opts, entries)
    local root = bundle.pages[1]
    local lines = {
        string.format('<h1 class="wvtitle">%s</h1>', Html.escape(root.title)),
    }
    local cur = 0
    for _, e in ipairs(entries) do
        local level = math.min(e.level, cur + 1)
        if level > cur then
            lines[#lines + 1] = "<ul>"
        else
            lines[#lines + 1] = "</li>"
            while cur > level do
                lines[#lines + 1] = "</ul></li>"
                cur = cur - 1
            end
        end
        cur = level
        lines[#lines + 1] = string.format('<li><a href="%s">%s</a>', esc(e.src), Html.escape(e.label))
    end
    if cur > 0 then
        lines[#lines + 1] = "</li>"
        while cur > 1 do
            lines[#lines + 1] = "</ul></li>"
            cur = cur - 1
        end
        lines[#lines + 1] = "</ul>"
    end
    return xhtml(bundle.lang, root.title, table.concat(lines, "\n"))
end

-- The first page: the very basics of reading the book (opts.basics = { title =, intro =, items = { text, ... }, update = how
-- to update the guide }).
local function basics_page(bundle, b)
    local lines = { string.format('<h1 class="wvtitle">%s</h1>', Html.escape(b.title or "How to read this book")) }
    if b.intro then lines[#lines + 1] = string.format("<p>%s</p>", Html.escape(b.intro)) end
    lines[#lines + 1] = "<ul>"
    for _, text in ipairs(b.items or {}) do lines[#lines + 1] = string.format("<li>%s</li>", Html.escape(text)) end
    lines[#lines + 1] = "</ul>"
    if b.update then lines[#lines + 1] = string.format("<p>%s</p>", Html.escape(b.update)) end
    return xhtml(bundle.lang, b.title or "How to read this book", table.concat(lines, "\n"))
end

local function history_url(lang, title)
    return string.format("https://%s.wikivoyage.org/w/index.php?title=%s&action=history", lang, Html.url_path_escape((title:gsub(" ", "_"))))
end

local function commons_url(file)
    return "https://commons.wikimedia.org/wiki/File:" .. Html.url_path_escape((file:gsub("^[^:]*:", ""):gsub(" ", "_")))
end

-- The last page: where the text and the photos come from and under which licenses. The texts come from the caller
-- (translated, see wvdownload); without them only the headings and the lists are there (the unit tests).
local function credits_page(bundle, opts)
    local s = opts.credits or {}
    local about = opts.about or {}
    local function paragraph(text)
        return text and string.format("<p>%s</p>", Html.escape(text)) or nil
    end
    local lines = {}
    local function add(line) if line then lines[#lines + 1] = line end end
    add(string.format('<h1 class="wvtitle">%s</h1>', Html.escape(about.title or "About this book")))
    add(paragraph(about.text))
    add(string.format("<h2>%s</h2>", Html.escape(s.title or "Sources and licenses")))
    add(paragraph(s.text))
    add('<p><a class="wvext" href="https://creativecommons.org/licenses/by-sa/4.0/">creativecommons.org/licenses/by-sa/4.0</a></p>')
    add(string.format("<h3>%s</h3>", Html.escape(s.authors or "Authors")))
    add(paragraph(s.authors_text))
    add("<ul>")
    for _, page in ipairs(bundle.pages) do
        local edited = opts.edited and opts.edited[page.file]
        -- the page name leads to the page in the book, the history to the wiki
        add(string.format('<li><a href="%s">%s</a> (<a class="wvext" href="%s">%s</a>%s)</li>', esc(page.file), Html.escape(page.title), esc(history_url(bundle.lang, page.title)),
            Html.escape(s.history or "page history"), edited and (", " .. Html.escape(edited)) or ""))
    end
    add("</ul>")
    -- below the dates of the pages: how to bring them up to date (the same sentence as on the first page)
    add(paragraph(about.update))
    local photos = {}
    for _, img in ipairs(bundle.images) do
        if img.stored and img.file then photos[#photos + 1] = img.file end
    end
    if #photos > 0 then
        add(string.format("<h3>%s</h3>", Html.escape(s.photos or "Photos")))
        add(paragraph(s.photos_text))
        add("<ul>")
        for _, file in ipairs(photos) do
            add(string.format('<li><a class="wvext" href="%s">%s</a></li>', esc(commons_url(file)), Html.escape((file:gsub("^[^:]*:", "")))))
        end
        add("</ul>")
    end
    if s.tool then add(string.format('<p class="wvsource">%s</p>', Html.escape(s.tool))) end
    return xhtml(bundle.lang, about.title or "About this book", table.concat(lines, "\n"))
end

-- Returns an array of { path = , data = , store = true|false } (without the "mimetype" entry).
function Epub.build(bundle, opts)
    opts = opts or {}
    local root = bundle.pages[1]
    local book_title = opts.title or root.title
    local uid = string.format("wikivoyage_%s_%s_%s", bundle.lang, tostring(root.pageid or 0), tostring(root.revid or 0))
    local files = {}
    local function add(path, data, store)
        files[#files + 1] = { path = path, data = data, store = store or false }
    end
    -- a file on disk (a photo, img.stored): read only while the book is written, one at a time
    local function add_file(path, source, store)
        files[#files + 1] = { path = path, source = source, store = store or false }
    end

    add("META-INF/container.xml", [[<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>]])
    -- files outside the book's content (not in the manifest, readers ignore them): opts.extra_files = { { path =, data = } };
    -- near the start of the zip, so that they can be read without going through the photos
    for _, extra in ipairs(opts.extra_files or {}) do add(extra.path, extra.data) end

    local manifest = {
        '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',
        '<item id="css" href="stylesheet.css" media-type="text/css"/>',
        '<item id="index" href="index.html" media-type="application/xhtml+xml"/>',
    }
    local spine = { '<itemref idref="index"/>' }
    local nav = { { level = 1, label = "Pages in this book", src = "index.html" } }
    if opts.basics then
        table.insert(manifest, '<item id="basics" href="basics.html" media-type="application/xhtml+xml"/>')
        table.insert(spine, 1, '<itemref idref="basics"/>')
        table.insert(nav, 1, { level = 1, label = opts.basics.title or "How to read this book", src = "basics.html" })
    end
    local meta_cover, guide = "", ""
    if opts.series then
        meta_cover = string.format('<meta name="calibre:series" content="%s"/>', esc(opts.series))
    end
    if opts.cover then
        add("OEBPS/images/cover.jpg", opts.cover, true)
        add("OEBPS/cover.html", xhtml(bundle.lang, book_title,
            '<div class="cover"><img src="images/cover.jpg" alt="Cover"/></div>'))
        table.insert(manifest, '<item id="cover-image" href="images/cover.jpg" media-type="image/jpeg"/>')
        table.insert(manifest, '<item id="cover" href="cover.html" media-type="application/xhtml+xml"/>')
        table.insert(spine, 1, '<itemref idref="cover"/>')
        meta_cover = meta_cover .. '<meta name="cover" content="cover-image"/>'
        guide = '<guide><reference type="cover" title="Cover" href="cover.html"/></guide>'
    end

    local entries = page_entries(bundle)
    add("OEBPS/index.html", index_page(bundle, opts, entries))
    if opts.basics then add("OEBPS/basics.html", basics_page(bundle, opts.basics)) end

    for i, page in ipairs(bundle.pages) do
        local id = string.format("page%03d", i)
        manifest[#manifest + 1] = string.format('<item id="%s" href="%s" media-type="application/xhtml+xml"/>', id, page.file)
        spine[#spine + 1] = string.format('<itemref idref="%s"/>', id)
        local body = string.format('<h1 class="wvtitle">%s</h1>\n%s', Html.escape(page.title), page.body)
        add("OEBPS/" .. page.file, xhtml(bundle.lang, page.title, body))
    end

    for _, e in ipairs(entries) do nav[#nav + 1] = e end
    manifest[#manifest + 1] = '<item id="credits" href="credits.html" media-type="application/xhtml+xml"/>'
    spine[#spine + 1] = '<itemref idref="credits"/>'
    nav[#nav + 1] = { level = 1, label = (opts.about and opts.about.title) or "About this book", src = "credits.html" }
    add("OEBPS/credits.html", credits_page(bundle, opts))

    for i, img in ipairs(bundle.images) do
        if img.stored then
            manifest[#manifest + 1] = string.format('<item id="img%d" href="%s" media-type="%s"/>', i, img.path, img.mime)
            add_file("OEBPS/" .. img.path, img.stored, img.mime ~= "image/svg+xml")
        end
    end

    add("OEBPS/stylesheet.css", STYLESHEET)
    add("OEBPS/toc.ncx", build_ncx(nav, uid, book_title))
    -- metadata beyond title and description (opts.date, opts.modified: "2027-01-01"; opts.subjects: keywords; opts.source:
    -- the page's address; opts.coverage: the place and the regions it is in; opts.edited: { [file] = "last edited …" } for
    -- the About page)
    local meta = {}
    local function dc(element, value, attrs)
        if value and value ~= "" then
            meta[#meta + 1] = string.format("<dc:%s%s>%s</dc:%s>", element, attrs or "", Html.escape(value), element)
        end
    end
    dc("date", opts.date, ' opf:event="publication"')
    dc("date", opts.modified, ' opf:event="modification"')
    for _, subject in ipairs(opts.subjects or { "Travel" }) do dc("subject", subject) end
    dc("source", opts.source)
    dc("coverage", opts.coverage)
    add("OEBPS/content.opf", string.format([[<?xml version='1.0' encoding='utf-8'?>
<package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/" unique-identifier="bookid" version="2.0">
  <metadata xmlns:opf="http://www.idpf.org/2007/opf">
    <dc:title>%s</dc:title>
    <dc:creator opf:role="aut">Wikivoyage contributors</dc:creator>
    <dc:identifier id="bookid">%s</dc:identifier>
    <dc:language>%s</dc:language>
    <dc:publisher>Wikivoyage (saved with the KOReader Wikivoyage plugin)</dc:publisher>
    <dc:description>%s</dc:description>
    <dc:rights>CC BY-SA 4.0</dc:rights>
    %s
    %s
  </metadata>
  <manifest>
    %s
  </manifest>
  <spine toc="ncx">
    %s
  </spine>
  %s
</package>
]], Html.escape(book_title), esc(uid), esc(bundle.lang), Html.escape(opts.description or string.format("Wikivoyage travel guide, %d pages.", #bundle.pages)),
        table.concat(meta, "\n    "), meta_cover, table.concat(manifest, "\n    "), table.concat(spine, "\n    "), guide))

    return files
end

-- Writes files ({ path, data | source = a file on disk, store }) to path through KOReader's ffi/archiver (passed in so
-- tests can substitute it). on_file(file), optional: called after each file is in (for a progress bar).
function Epub.write(files, path, Archiver, on_file)
    local writer = Archiver.Writer:new{}
    -- a hidden name next to the book (a rename within the folder cannot fail halfway); removed again if anything goes wrong
    local tmp = path:gsub("([^/]*)$", ".%1.tmp")
    if not writer:open(tmp, "epub") then
        os.remove(tmp)
        return false, "Cannot create " .. tmp
    end
    local mtime = os.time()
    writer:setZipCompression("store")
    writer:addFileFromMemory("mimetype", "application/epub+zip", mtime)
    for _, f in ipairs(files) do
        local data = f.data
        if f.source then
            local fh = io.open(f.source, "rb")
            data = fh and fh:read("*a")
            if fh then fh:close() end
        end
        if not data then
            writer:close()
            os.remove(tmp)
            return false, "Cannot read " .. tostring(f.source)
        end
        writer:setZipCompression(f.store and "store" or "deflate")
        writer:addFileFromMemory(f.path, data, mtime)
        if on_file then on_file(f) end
    end
    writer:close()
    local ok, err = os.rename(tmp, path)
    if not ok then
        os.remove(tmp)
        return false, err
    end
    return true
end

return Epub
