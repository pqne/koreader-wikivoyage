-- Downloads pages and builds the EPUB (KOReader runtime). Call from inside Trapper:wrap();
-- without it everything still works, but blocking and without a way to cancel.

local Bundle = require("wvbundle")
local Cover = require("wvcover")
local Epub = require("wvepub")
local Html = require("wvhtml")
local Net = require("wvnet")
local Trapper = require("ui/trapper")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template

local Download = {}

-- Heading ids of the section that lists nearby destinations ("Go next"); the template names are per language.
local GO_NEXT = {
    en = { Go_next = true },
    de = { ["Ausflüge"] = true },
    es = { Siguiente_destino = true },
}

-- Subpages ("Frankfurt/Altstadt"), the destinations of the "Go next" section, the other articles of the
-- parent region (page.region, only present if fetched with the region) and all remaining linked
-- articles, each in document order and without repeats. Also returns the region title.
function Download.candidates(page, lang)
    local prefix = page.title .. "/"
    local linked = Html.linked_titles(page.html, page.articles, page.title)
    local taken = { [page.title] = true }
    local sub, next_, region, other = {}, {}, {}, {}
    for _, title in ipairs(linked) do
        if title:sub(1, #prefix) == prefix then
            sub[#sub + 1] = title
            taken[title] = true
        end
    end
    for _, title in ipairs(Html.section_links(page.html, GO_NEXT[lang] or {}, page.articles, page.title)) do
        if not taken[title] then
            next_[#next_ + 1] = title
            taken[title] = true
        end
    end
    local region_title
    if page.region then
        region_title = page.region.title
        taken[region_title] = true
        for _, title in ipairs(page.region.members) do
            if not taken[title] and title:sub(1, #prefix) ~= prefix then
                region[#region + 1] = title
                taken[title] = true
            end
        end
    end
    for _, title in ipairs(linked) do
        if not taken[title] then other[#other + 1] = title end
    end
    return sub, next_, region, other, region_title
end

-- Fetches one page in a cancellable subprocess. Returns page | nil, error | nil (cancelled).
-- with_region: also look up the other articles of the parent region (page.region).
function Download.fetch_page(lang, title, with_region)
    local completed, ok, value = Trapper:dismissableRunInSubprocess(function()
        local page, err = Net.fetch_page(lang, title)
        if page then
            if with_region and page.parent_id then page.region = Net.fetch_region(lang, page.parent_id) end
            return true, page
        end
        return false, err
    end, Trapper.current_widget)
    if not completed then return nil, nil end
    if ok then return value end
    return nil, value or _("Unknown error")
end

function Download.search(lang, text)
    local completed, ok, value = Trapper:dismissableRunInSubprocess(function()
        local list, err = Net.search(lang, text)
        if list then return true, list end
        return false, err
    end, Trapper.current_widget)
    if not completed then return nil, nil end
    if ok then return value end
    return nil, value or _("Unknown error")
end

-- Lead photo of a page for the cover (bytes) or nil; never fails the download.
local function fetch_lead(lang, title)
    local completed, data = Trapper:dismissableRunInSubprocess(function()
        return Net.fetch_lead_image(lang, title)
    end, Trapper.current_widget, true)
    if completed and type(data) == "string" and data ~= "" then return data end
end

local function fetch_image(src)
    local completed, data = Trapper:dismissableRunInSubprocess(function()
        return Net.fetch_image(src)
    end, Trapper.current_widget, true)
    if not completed then return nil, true end
    if type(data) == "string" and data ~= "" then return data end
    return nil
end

-- Version from the plugin's own _meta.lua (nil if it cannot be read).
local function plugin_version()
    local src = debug.getinfo(1, "S").source
    local dir = src:sub(1, 1) == "@" and src:match("^@(.*)/[^/]*$")
    if not dir then return nil end
    local chunk = loadfile(dir .. "/_meta.lua")
    local ok, meta = pcall(chunk or error)
    if ok and type(meta) == "table" and meta.version then return "v" .. tostring(meta.version) end
end

-- root: page table already fetched, groups: further pages to include, as { { label = , titles = {...} }, ... } in
-- this order (the label becomes a heading level of the table of contents).
-- opts: lang, dir, images (bool). Returns epub path, stats | nil, error message | nil (cancelled).
function Download.run(root, groups, opts)
    local lang = opts.lang
    local bundle = Bundle.new(lang)
    bundle:add(root, root.title)

    local titles, group_of = {}, {}
    for _, g in ipairs(groups) do
        for _, t in ipairs(g.titles) do
            titles[#titles + 1] = t
            group_of[t] = g.label
        end
    end

    local failed_pages = {}
    local total = #titles
    for i, title in ipairs(titles) do
        if not Trapper:info(T(_("Downloading page %1 / %2:\n%3\n\nTap to cancel."), i, total, title)) then
            return nil
        end
        local page, err = Download.fetch_page(lang, title)
        if page then
            if bundle:add(page, title) then page.group = group_of[title] end
        elseif err == nil then
            return nil
        else
            logger.warn("wikivoyage: failed to fetch", title, err)
            failed_pages[#failed_pages + 1] = title
        end
    end

    if not Trapper:info(_("Processing pages…")) then return nil end
    bundle:finalize({ images = opts.images })

    local failed_images = {}
    local n_images = #bundle.images
    for i, img in ipairs(bundle.images) do
        if not Trapper:info(T(_("Downloading image %1 / %2…\n\nTap to cancel."), i, n_images)) then
            if Trapper:confirm(_("Download interrupted.\nCreate the book without the remaining images?"), _("Cancel"), _("Create")) then
                for j = i, n_images do failed_images[bundle.images[j].path] = true end
                break
            end
            return nil
        end
        local data, cancelled = fetch_image(img.src)
        if data then
            img.data = data
        elseif cancelled then
            if Trapper:confirm(_("Download interrupted.\nCreate the book without the remaining images?"), _("Cancel"), _("Create")) then
                for j = i, n_images do failed_images[bundle.images[j].path] = true end
                break
            end
            return nil
        else
            failed_images[img.path] = true
        end
    end
    bundle:drop_images(failed_images)

    Trapper:info(_("Creating cover…"))
    util.makePath(opts.dir)
    local book_title = string.format("%s (Wikivoyage %s)", root.title, lang:upper())
    local cover = Cover.render({
        title = root.title,
        subtitle = string.format("Wikivoyage %s · %s", lang:upper(),
            T(#bundle.pages == 1 and _("%1 page") or _("%1 pages"), #bundle.pages)),
        photo = fetch_lead(lang, root.title),
        tmp = opts.dir .. "/.wikivoyage-cover.tmp.jpg",
    })

    Trapper:info(_("Building EPUB…"))
    local files = Epub.build(bundle, {
        cover = cover,
        saved = os.date("%Y-%m-%d"),
        title = book_title,
        intro = _("Pages in this book (links between them work offline):"),
        license = _("Text from Wikivoyage, licensed CC BY-SA. The last page tells how this book was made and lists sources and licenses."),
        about = {
            title = _("About this book"),
            text = T(_("This book was generated on %1 from Wikivoyage (%2) with the Wikivoyage plugin for KOReader%3. It contains %4 page(s) as they were when saved. Wikivoyage changes constantly, so check the online pages for current opening hours, prices and safety information."),
                os.date("%Y-%m-%d"), lang:upper(), plugin_version() and (" " .. plugin_version()) or "", #bundle.pages),
        },
        credits = {
            title = _("Sources and licenses"),
            text = _("The text of this book comes from Wikivoyage and was written by its contributors. It is available under the Creative Commons Attribution-ShareAlike license (CC BY-SA 4.0; older contributions 3.0). The pages were only reformatted for e-readers (layout, links, photos); the wording was not changed. If you pass this book on, keep this notice and share it under the same license."),
            authors = _("Authors"),
            history = _("page history"),
            authors_text = _("The authors of each page are listed in its page history:"),
            photos = _("Photos"),
            photos_text = _("Each photo has its own license (mostly CC BY-SA, CC BY or public domain); author and license are on its file page:"),
            tool = _("Made with the Wikivoyage plugin for KOReader (AGPL-3.0)."),
        },
    })

    local filename = util.getSafeFilename(string.format("%s (Wikivoyage %s).epub", root.title, lang:upper()), opts.dir)
    local path = opts.dir .. "/" .. filename
    local ok, err = Epub.write(files, path, require("ffi/archiver"))
    if not ok then return nil, err end

    local n_failed_images = 0
    for _k in pairs(failed_images) do n_failed_images = n_failed_images + 1 end
    return path, {
        pages = #bundle.pages,
        failed_pages = failed_pages,
        images = n_images - n_failed_images,
        failed_images = n_failed_images,
    }
end

return Download
