-- Downloads pages and builds the EPUB (KOReader runtime). Call from inside Trapper:wrap();
-- without it everything still works, but blocking and without a way to cancel.
--
-- Every request runs in a Trapper subprocess, so that the Cancel button of the progress dialog (the "trap widget") can stop
-- it. A download (Download.run) goes through four steps: the pages, the parts of the parts, the photos, the book.

local Bundle = require("wvbundle")
local Cover = require("wvcover")
local Epub = require("wvepub")
local Groups = require("wvgroups")
local Html = require("wvhtml")
local Net = require("wvnet")
local ButtonDialog = require("ui/widget/buttondialog")
local Trapper = require("ui/trapper")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")
local util = require("util")
local rapidjson = require("rapidjson")
local _ = require("wvgettext")
local T = _.template
local N_ = _.ngettext

local Download = {}

-- Requests in a subprocess --------------------------------------------------------------------------------------------------

-- Runs task in a Trapper subprocess. Trapper says "not completed" both when the user cancelled (the Cancel button ends the
-- request) and when the subprocess could not be started at all (fork failed, e.g. no memory left; Trapper does not log it).
-- Only the first one is a cancel: the second is tried once more after a garbage collection, then reported as an error.
-- Returns true, results... | false (cancelled) | nil (could not start).
local function pack(...) return { n = select("#", ...), ... } end

local function subprocess(task, trap, simple_string)
    trap = trap or Trapper.current_widget
    for attempt = 1, 2 do
        local result = pack(Trapper:dismissableRunInSubprocess(task, trap, simple_string))
        if result[1] then return unpack(result, 1, result.n) end
        if type(trap) ~= "table" or not trap.isCancelled or trap:isCancelled() then return false end
        logger.warn("wikivoyage: a request could not start in the background (try", attempt, "of 2, Lua memory",
            math.floor(collectgarbage("count")), "KB)")
        collectgarbage("collect")
    end
    return nil
end

local NOT_STARTED = "could not start a request (memory full?)"

-- task() returns true, results... or false, error. Returns the results | nil, error | nil, nil when cancelled.
local function run_task(task, trap)
    local completed, ok, a, b = subprocess(task, trap)
    if completed == nil then return nil, NOT_STARTED end
    if not completed then return nil, nil end
    if ok then return a, b end
    return nil, a or _("Unknown error")
end

local ERR_PREFIX = "\0ERR:"

-- The same for bytes (photos): they come back from the subprocess as a plain string, without serialization.
-- task() returns bytes or nil, reason. Returns bytes | nil, reason | nil, nil, true when cancelled.
local function run_bytes(task, trap)
    local completed, data = subprocess(function()
        local body, err = task()
        return body or (ERR_PREFIX .. tostring(err))
    end, trap, true)
    if completed == nil then return nil, NOT_STARTED end
    if not completed then return nil, nil, true end
    if type(data) == "string" and data ~= "" then
        if data:sub(1, #ERR_PREFIX) == ERR_PREFIX then return nil, data:sub(#ERR_PREFIX + 1) end
        return data
    end
    return nil, "no data"
end

-- Trapper leaves its callback on the dialog after a request: drop it so a late tap cannot resume the wrong place.
local function release(trap)
    if trap then trap.dismiss_callback = nil end
end

-- Fetches one page. Returns page | nil, error | nil (cancelled).
-- with_context: also what the page view needs to sort its links into groups (see wvgroups): its parts, redirects, travel
-- topics, parent region and the pages above it.
function Download.fetch_page(lang, title, with_context, trap)
    return run_task(function()
        local page, err = Net.fetch_page(lang, title)
        if not page then return false, err end
        if with_context then
            page.linked = Html.linked_titles(page.html, page.articles, page.title)
            page.children, page.redirects_to = Net.fetch_children(lang, page, page.linked)
            page.topics, page.reading = Net.fetch_topics(lang, page, page.linked)
            -- the kind of page comes from the English article's categories (see wvgroups)
            if lang ~= "en" and page.en_title then
                page.en_categories = Net.fetch_english_categories({ page.en_title })[page.en_title]
            end
            local country
            if page.parent_id then
                local parent_title
                page.ancestors, parent_title, country = Net.fetch_ancestors(lang, page.parent_id)
                if parent_title then page.region = Net.fetch_region(lang, parent_title) end
            end
            -- the phrasebooks of the page's country (the page itself, if it is one)
            if Groups.kind(page) == "country" then country = { en_title = lang == "en" and page.title or page.en_title } end
            page.phrasebooks = Net.fetch_phrasebooks(lang, country and country.en_title)
        end
        return true, page
    end, trap)
end

function Download.search(lang, text)
    return run_task(function()
        local list, err = Net.search(lang, text)
        if list then return true, list end
        return false, err
    end)
end

-- The parts of a page (titles) and { [title] = page it redirects to } | nil when the lookup failed or was cancelled.
local function fetch_children(lang, page, trap)
    local list, leads_to = run_task(function()
        local children, redirects = Net.fetch_children(lang, page)
        return children ~= nil, children, redirects
    end, trap)
    if type(list) ~= "table" then return nil end
    return list, leads_to or {}
end

-- Photo bytes | nil, reason | nil, nil, true when cancelled. Tries the thumbnail in the chosen width first and, if that
-- fails, the size the page itself shows (fallback).
local function fetch_image(src, fallback, trap)
    return run_bytes(function()
        local body, err = Net.fetch_image(src)
        if not body and fallback then body = Net.fetch_image(fallback) end
        return body, err
    end, trap)
end

-- A photo of the page for the cover (bytes) or nil; never fails the download.
local function fetch_cover_photo(lang, title, html, trap)
    return (run_bytes(function() return Net.fetch_lead_image(lang, title, html) end, trap))
end

-- Questions and texts ---------------------------------------------------------------------------------------------------

-- A choice between several buttons, from inside the download's coroutine (like Trapper:confirm, which only has two).
-- options = { { label, value }, ... }; returns the value of the pressed button (the first one when there is no UI or the
-- dialog is closed without a button).
-- A function of the module so that tests can replace it.
function Download.choose(text, options)
    local co = coroutine.running()
    if not co then return options[1][2] end
    local dialog, answered = nil, false
    local function answer(value)
        if answered then return end -- a button and a tap outside must not resume the download twice
        answered = true
        UIManager:close(dialog)
        coroutine.resume(co, value)
    end
    local row = {}
    for _i, option in ipairs(options) do
        row[#row + 1] = { text = option[1], callback = function() answer(option[2]) end }
    end
    -- two buttons side by side, more of them one per row
    local buttons = {}
    if #row <= 2 then buttons[1] = row else for _i, b in ipairs(row) do buttons[#buttons + 1] = { b } end end
    -- closing the dialog without a button (a tap outside it, Back) is the first option, else the download would wait forever
    dialog = ButtonDialog:new{ title = text, buttons = buttons, tap_close_callback = function() answer(options[1][2]) end }
    UIManager:show(dialog)
    return coroutine.yield()
end

-- "31 Dec 2026", with the month name in KOReader's language (it has no separate date format setting)
local function format_date(seconds)
    local ok, datetime = pcall(require, "datetime")
    local month = os.date("%b", seconds)
    if ok and datetime.shortMonthTranslation and datetime.shortMonthTranslation[month] then
        month = datetime.shortMonthTranslation[month]
    end
    return string.format("%s %s %s", os.date("%d", seconds):gsub("^0", ""), month, os.date("%Y", seconds))
end

-- "a", "a and b", "a, b and c"
local function join_list(list)
    if #list == 1 then return list[1] end
    local front = {}
    for i = 1, #list - 1 do front[i] = list[i] end
    return T(_("%1 and %2"), table.concat(front, ", "), list[#list])
end

-- The name of a Wikivoyage edition in KOReader's language ("English"); the code for the others.
local function language_name(lang)
    local names = {
        en = _("English"), de = _("German"), es = _("Spanish"), fr = _("French"), it = _("Italian"),
        pl = _("Polish"), pt = _("Portuguese"), nl = _("Dutch"), sv = _("Swedish"), ru = _("Russian"),
    }
    return names[lang] or lang:upper()
end

-- Version from the plugin's own _meta.lua ("v0.10.0"; nil if it cannot be read).
local function plugin_version()
    local src = debug.getinfo(1, "S").source
    local dir = src:sub(1, 1) == "@" and src:match("^@(.*)/[^/]*$")
    if not dir then return nil end
    local chunk = loadfile(dir .. "/_meta.lua")
    local ok, meta = pcall(chunk or error)
    if ok and type(meta) == "table" and meta.version then return "v" .. tostring(meta.version) end
end

Download.plugin_version = plugin_version

-- The translated texts of the book (first page, About page, description).
local function book_texts(job, date_text)
    local root, lang, n = job.root, job.lang, #job.bundle.pages
    local description
    if #job.descs > 0 then
        description = T(_("Wikivoyage Travel Guide for %1, including %2. Downloaded %3."), root.title, join_list(job.descs), date_text)
    else
        description = T(_("Wikivoyage Travel Guide for %1. Downloaded %2."), root.title, date_text)
    end
    local version = plugin_version()
    local update = T(_("To update this guide: while reading it, open Wikivoyage in KOReader's search menu and tap “%1”."),
        T(_("Refresh this guide (%1)"), root.title))
    return {
        description = description,
        basics = {
            title = _("How to read this book"),
            intro = T(N_("This book is a copy of the %1 Wikivoyage page for %2 as it was on %3. It works without internet. Links:",
                "This book is a copy of the %1 Wikivoyage pages for %2 as they were on %3. It works without internet. Links:", n),
                language_name(lang), root.title, date_text),
            items = {
                _("Underlined text: a page in this book. Tap it to jump there."),
                _("Dashed underline: a page on the internet. Needs an internet connection."),
            },
            update = update,
        },
        about = {
            title = _("About this book"),
            update = update,
            text = T(_("This book was downloaded on %1 from the %2 Wikivoyage and assembled by the Wikivoyage plugin for KOReader%3. It contains %4 as they were when saved. Wikivoyage changes constantly, so check the online pages for current opening hours, prices and safety information."),
                date_text, language_name(lang), version and (" " .. version) or "", T(N_("%1 page", "%1 pages", n), n)),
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
    }
end

-- Progress -----------------------------------------------------------------------------------------------------------------

-- Progress reporting when the caller brings no progress dialog (used by the tests): text only, through Trapper:info.
local TextProgress = {}
TextProgress.__index = TextProgress
function TextProgress.new() return setmetatable({}, TextProgress) end
function TextProgress:setTotal() end
function TextProgress:addTotal() end
function TextProgress:advance() end
function TextProgress:resume() end
function TextProgress:isCancelled() return false end
function TextProgress:setLabel(text) return Trapper:info(text) end

-- The bar is measured in expected time, a unit is about a tenth of a second: a page downloads in about a second (10), a
-- photo in 0.3 s plus its size at 400 KB/s (Html.photo_kb), and what comes
-- from the cache or from the old book (a refresh) costs next to nothing (CACHED_UNITS). A page has 5.5 photos on average
-- (Kraków: 5.7); the number of photos and which of them are at hand is only known once the pages are in, the bar then
-- takes the real numbers. How long a photo takes compared with a page differs between devices and networks: the first
-- photos downloaded are timed against the pages downloaded and the rest of the bar is scaled to that (wvprogress keeps the
-- bar moving forward). As that comes late (the pages have had their part of the bar by then), a download starts from the
-- times the last one measured on this device (opts.speeds, stats.speeds). The cover and the EPUB come last; writing the EPUB
-- grows with its photos.
local PAGE_UNITS, PHOTOS_PER_PAGE, NESTED_UNITS, CACHED_UNITS = 10, 5.5, 14, 0.2
local COVER_UNITS, BUILD_UNITS, BUILD_PHOTO_UNITS = 5, 5, 0.5
local function photo_seconds_guess(width)
    return 0.3 + Html.photo_kb(width) / 400
end

-- A photo in units (a page is PAGE_UNITS). speeds: { page_seconds, photo_seconds, photo_width } measured by the last
-- download (the photo time is carried over to another width by the guess); without them a page takes a second.
local function photo_units(width, speeds)
    local page_s, photo_s = 1, photo_seconds_guess(width)
    if type(speeds) == "table" and tonumber(speeds.page_seconds) and tonumber(speeds.photo_seconds) then
        page_s = math.max(0.05, speeds.page_seconds)
        photo_s = math.max(0.02, speeds.photo_seconds) * photo_s / photo_seconds_guess(tonumber(speeds.photo_width))
    end
    return PAGE_UNITS * photo_s / page_s
end

-- advance by units, remembering what has been used of the current step's share
local function spend(job, units)
    job.spent = job.spent + units
    job.progress:advance(units)
end

-- the rest of the current step's share (a rounding rest, or what was skipped) and a fresh count for the next step
local function finish_share(job, share)
    spend(job, math.max(0, share - job.spent))
    job.spent = 0
end

-- The steps --------------------------------------------------------------------------------------------------------------

-- One page: from the cache of an earlier try, else from the network (timed, for the photo estimate).
-- Returns page | nil, error | nil (cancelled).
local function get_page(job, title)
    if job.cache.pages[title] then return Bundle.copy_page(job.cache.pages[title]) end
    local started = time.to_s(time.now())
    local page, err = Download.fetch_page(job.lang, title, nil, job.trap)
    release(job.trap)
    if page then
        job.page_seconds = job.page_seconds + (time.to_s(time.now()) - started)
        job.pages_timed = job.pages_timed + 1
        job.cache.pages[title] = Bundle.copy_page(page)
    end
    return page, err
end

-- Fetches a page into the book under the group label. Returns false when cancelled; a failure is recorded and the
-- download goes on. The second value tells whether the page is new in the book.
local function add_page(job, title, label, role)
    local page, err = get_page(job, title)
    if page then
        if job.bundle:add(page, title) then
            page.group, page.group_role = label, role
            return true, true
        end
        return true, false
    end
    if err == nil then return false end
    logger.warn("wikivoyage: failed to fetch", title, err)
    job.failed_pages[#job.failed_pages + 1] = title
    job.reasons[err] = true
    return true, false
end

-- Step 1: the pages of the groups. Returns false when cancelled.
local function fetch_pages(job)
    local total = #job.titles
    for i, title in ipairs(job.titles) do
        -- the page itself is page 1 (it is already loaded): the count is the one of the menu ("49 pages")
        if not job.progress:setLabel(T(_("Page %1 / %2: %3"), i + 1, total + 1, title)) then return false end
        local g = job.group_of[title]
        local units = job.cache.pages[title] and CACHED_UNITS or PAGE_UNITS
        if not add_page(job, title, g.label, g.kind == "parts" and "parts" or nil) then return false end
        if job.progress:isCancelled() then return false end
        spend(job, units)
    end
    finish_share(job, job.shares.pages)
    return true
end

-- Step 2: the parts of the parts (Manhattan's districts under New York City). The part pages are in, so one request per
-- part tells whether they have parts of their own; if so, ask once. Returns false when cancelled.
local function add_nested_parts(job)
    if job.shares.nested == 0 then return true end
    local bundle, progress, opts = job.bundle, job.progress, job.opts
    local found, n_found, seen = {}, 0, {}
    local part_pages = {}
    for _i, p in ipairs(bundle.pages) do
        if p.group_role == "parts" then part_pages[#part_pages + 1] = p end
    end
    for _i, p in ipairs(part_pages) do
        if not progress:setLabel(T(_("Looking for parts of %1…"), p.title)) then return false end
        local kids, leads_to = fetch_children(job.lang, p, job.trap)
        release(job.trap)
        if progress:isCancelled() then return false end
        local fresh = {}
        for _j, t in ipairs(kids or {}) do
            -- a redirect and its target are one page: count (and later fetch) it once
            local target = leads_to[t] or t
            if target ~= job.root.title and not bundle:resolve(t) and not bundle:resolve(target)
                and not job.group_of[t] and not job.group_of[target] and not seen[target] then
                seen[target] = true
                fresh[#fresh + 1] = t
            end
        end
        if #fresh > 0 then
            found[#found + 1] = { parent = p.title, label = Groups.nested(p.title).label, titles = fresh }
            n_found = n_found + #fresh
        end
        spend(job, job.shares.nested * 0.4 / #part_pages)
    end
    local stored = opts.answers and opts.answers.nested -- a refresh gives the answer of the first download
    if n_found > 0 and (opts.progress or stored) then
        local example = found[1]
        local names = {}
        for i = 1, math.min(3, #example.titles) do names[i] = example.titles[i] end
        local capacity = math.max(0, (opts.max_pages or math.huge) - #bundle.pages)
        local text = T(_("The parts have %1 parts of their own (for example %2: %3, …).\n\nAdd them to the book?"),
            n_found, example.parent, table.concat(names, ", "))
        local options = { { _("Skip"), "skip" } }
        if n_found > capacity then
            text = text .. "\n" .. T(_("Your limit of %1 pages leaves room for %2 of them."), opts.max_pages, capacity)
            if capacity > 0 then options[#options + 1] = { T(_("Add %1 (within the limit)"), capacity), "limit" } end
            options[#options + 1] = { T(_("Add all %1"), n_found), "all" }
        else
            options[#options + 1] = { T(_("Add %1"), n_found), "all" }
        end
        local choice = stored or Download.choose(text, options)
        job.answers.nested = choice
        if choice ~= "skip" then
            progress:resume()
            local budget = choice == "limit" and capacity or n_found
            local numbered = #job.titles + 1 -- the numbering goes on where the pages left off
            local done = 0
            local added_labels = {}
            for _i, group in ipairs(found) do
                local added_any = false
                for _j, title in ipairs(group.titles) do
                    if done >= budget then break end
                    if not progress:setLabel(T(_("Page %1 / %2: %3"), numbered + done + 1, numbered + budget, title)) then return false end
                    local going, added = add_page(job, title, group.label, "nested")
                    if not going then return false end
                    if added then
                        job.nested_added = job.nested_added + 1
                        added_any = true
                    end
                    done = done + 1
                    if progress:isCancelled() then return false end
                    spend(job, job.shares.nested * 0.6 / budget)
                end
                if added_any then
                    job.off_cover[group.label] = true
                    added_labels[#added_labels + 1] = group.label
                end
            end
            -- the nested groups follow right after the group of the parts, and the pages follow the order of the groups
            -- (files keep their names)
            local order = {}
            for _i, label in ipairs(job.group_order) do
                order[#order + 1] = label
                if label == job.parts_label then
                    for _j, l in ipairs(added_labels) do order[#order + 1] = l end
                end
            end
            job.group_order = order
            local by_group, pages = {}, {}
            for _i, p in ipairs(bundle.pages) do
                if p.group then
                    by_group[p.group] = by_group[p.group] or {}
                    table.insert(by_group[p.group], p)
                else
                    pages[#pages + 1] = p
                end
            end
            for _i, label in ipairs(job.group_order) do
                for _j, p in ipairs(by_group[label] or {}) do pages[#pages + 1] = p end
            end
            bundle.pages = pages
        end
    end
    finish_share(job, job.shares.nested)
    return true
end

-- Photos are kept on disk while a book is made: in memory they would add up (about 115 MB for Kraków at 960 px) until
-- KOReader can no longer start the subprocess of a request. The cache of a download (kept for a retry) has its own folder
-- under the scratch folder; a new download removes the folders of earlier ones. cache.images = { [address] = file }.
local PHOTO_FOLDER = "wikivoyage-photos"

local function photo_dir(job)
    local cache = job.cache
    if not cache.dir then
        local parent = (job.opts.tmp_dir or job.opts.dir) .. "/" .. PHOTO_FOLDER
        if lfs.attributes(parent, "mode") == "directory" then ffiutil.purgeDir(parent) end
        lfs.mkdir(parent)
        cache.dir = string.format("%s/%d-%d", parent, os.time(), math.random(1e6))
        lfs.mkdir(cache.dir)
        cache.photo_count = 0
    end
    return cache.dir
end

-- Keeps one photo on disk; returns its file (nil when it cannot be written).
local function store_photo(job, data)
    local dir = photo_dir(job)
    job.cache.photo_count = job.cache.photo_count + 1
    local file = string.format("%s/%d", dir, job.cache.photo_count)
    local f = io.open(file, "wb")
    if not f then return nil end
    local ok = f:write(data)
    f:close()
    if not ok then os.remove(file) return nil end
    return file
end

-- The photo of this address in the cache, if its file is still there.
local function stored_photo(job, src)
    local file = job.cache.images[src]
    if file and lfs.attributes(file, "mode") == "file" then return file end
    return nil
end

-- Removes the photos of a download once its book is complete (an incomplete one keeps them for a retry).
local function drop_photo_dir(job)
    if job.cache.dir then
        ffiutil.purgeDir(job.cache.dir)
        job.cache.dir, job.cache.images = nil, {}
    end
end

-- A refresh takes the photos of the old book (cache.from_book = { path =, images = { [address] = path in the book } }):
-- the ones this book needs are copied out of it in one pass, when it is clear that the book is made again.
local function take_book_photos(job)
    local from = job.cache.from_book
    if not from then return end
    job.cache.from_book = nil
    local wanted = {}
    for _i, img in ipairs(job.bundle.images) do
        local in_book = from.images[img.src]
        if in_book and not job.left_out[img.path] and not stored_photo(job, img.src) then wanted["OEBPS/" .. in_book] = img.src end
    end
    if next(wanted) == nil then return end
    local Archiver = require("ffi/archiver")
    local reader = Archiver.Reader:new()
    if not reader:open(from.path) then return end
    for entry in reader:iterate() do
        local src = wanted[entry.path]
        if src then
            local data = reader:extractToMemory(entry.path)
            job.cache.images[src] = data and store_photo(job, data) or nil
        end
    end
    reader:close()
end

-- Step 3: the photos (after the pages are processed, which collects them). Returns false when cancelled.
local function fetch_photos(job)
    local bundle, progress, opts = job.bundle, job.progress, job.opts
    local images = bundle.images
    -- photos beyond the user's limits: ask once whether to download them all (the limits can be changed on the start screen)
    local over = bundle:capped_images(opts.max_photos_page or math.huge, opts.max_photos_total or math.huge)
    if #over > 0 then
        local keep_n = #images - #over
        local all = opts.answers and opts.answers.photos -- a refresh gives the answer of the first download
        if all == nil and opts.progress then
            local limits = {}
            if opts.max_photos_page then limits[#limits + 1] = T(_("%1 per page"), opts.max_photos_page) end
            if opts.max_photos_total then limits[#limits + 1] = T(_("%1 per book"), opts.max_photos_total) end
            all = Download.choose(
                T(_("This book has %1 photos, but your photo limit (%2) allows %3.\n\nDownload all %1 photos? The limits can be changed on the Wikivoyage start screen."),
                    #images, table.concat(limits, ", "), keep_n),
                { { T(_("Only %1"), keep_n), false }, { T(_("All %1"), #images), true } })
            progress:resume()
        end
        job.answers.photos = all and true or false
        if not all then
            for _i, img in ipairs(over) do job.left_out[img.path] = true end
        end
    end
    local n_left_out = 0
    for _k in pairs(job.left_out) do n_left_out = n_left_out + 1 end
    local n_fetch = #images - n_left_out
    take_book_photos(job)
    -- the real numbers replace the guess: the photos to download, the ones at hand, and the EPUB that holds them
    local unit, n_net = photo_units(opts.photo_width, opts.speeds), 0
    for _i, img in ipairs(images) do
        if not job.left_out[img.path] and not stored_photo(job, img.src) then n_net = n_net + 1 end
    end
    local photos_total = n_net * unit + (n_fetch - n_net) * CACHED_UNITS
    local build = BUILD_UNITS + n_fetch * BUILD_PHOTO_UNITS
    progress:addTotal(photos_total - job.shares.photos + build - job.shares.build)
    job.shares.photos, job.shares.build = photos_total, build
    local fetched, calibrated = 0, false
    -- The user stopped the download at photo number `from`: resume it (that photo again), create the book without the
    -- photos not fetched yet, or cancel. Returns "resume" | "create" | "cancel"; closing the question resumes.
    local function stopped(from)
        local answer = Download.choose(_("Download interrupted.\nResume it, or create the book without the remaining photos?"),
            { { _("Resume download"), "resume" }, { _("Create without them"), "create" }, { _("Cancel"), "cancel" } })
        if answer == "create" then
            for j = from, #images do
                if not job.left_out[images[j].path] then job.failed_images[images[j].path] = true end
            end
        end
        if answer ~= "cancel" then progress:resume() end
        return answer
    end
    -- one photo from the cache or the network: its file | nil, reason, cancelled
    local function fetch_one(img)
        local file = stored_photo(job, img.src)
        if file then return file end
        local started = time.to_s(time.now())
        local data, reason, cancelled = fetch_image(img.src, img.fallback, job.trap)
        release(job.trap)
        if not data then return nil, reason, cancelled end
        job.photo_seconds = job.photo_seconds + (time.to_s(time.now()) - started)
        job.photos_timed = job.photos_timed + 1
        job.downloaded_images = job.downloaded_images + 1
        file = store_photo(job, data)
        if not file then return nil, "cannot write the photo" end
        job.cache.images[img.src] = file
        return file
    end
    -- answer: "go" (not stopped) or the answer to the question after a stop; again: fetch the same photo once more
    local i = 1
    while i <= #images do
        local img, again = images[i], false
        if not job.left_out[img.path] then
            local answer = progress:setLabel(T(_("Photo %1 / %2"), fetched + 1, n_fetch)) and "go" or stopped(i)
            local file, reason, cancelled
            local at_hand = stored_photo(job, img.src) ~= nil
            if answer == "go" or answer == "resume" then
                file, reason, cancelled = fetch_one(img)
                if not file and (cancelled or progress:isCancelled()) then
                    answer = stopped(i)
                    again = answer == "resume" -- the same photo once more
                end
            end
            if answer == "cancel" then return false end
            if answer == "create" then break end
            if not again then
                if file then
                    img.stored = file
                else
                    job.failed_images[img.path] = true
                    job.reasons[reason or "unknown"] = true
                end
                fetched = fetched + 1
                if not at_hand then n_net = n_net - 1 end
                spend(job, at_hand and CACHED_UNITS or unit)
                if fetched % 50 == 0 then
                    logger.info("wikivoyage: photo", fetched, "of", n_fetch, "- Lua memory", math.floor(collectgarbage("count") / 1024), "MB")
                end
                if not calibrated and job.photos_timed >= 4 and job.pages_timed >= 1 and job.page_seconds > 0 then
                    calibrated = true
                    local ratio = (job.photo_seconds / job.photos_timed) / (job.page_seconds / job.pages_timed)
                    local new_unit = PAGE_UNITS * math.max(0.05, math.min(10, ratio))
                    logger.info("wikivoyage: a photo takes", string.format("%.2f", ratio), "times as long as a page; unit", new_unit)
                    local delta = n_net * (new_unit - unit)
                    progress:addTotal(delta)
                    job.shares.photos = job.shares.photos + delta
                    unit = new_unit
                end
            end
        end
        if not again then i = i + 1 end
    end
    finish_share(job, job.shares.photos)
    local dropped = {}
    for path in pairs(job.failed_images) do dropped[path] = true end
    for path in pairs(job.left_out) do dropped[path] = true end
    bundle:drop_images(dropped)
    return true
end

-- What a book carries about itself (wikivoyage/book.json in the EPUB), so that a refresh can make the same book as a new
-- download would, without downloading what did not change: the choice of pages (opts.selection: recommended, a set of group
-- kinds or hand-picked titles), the answers to the questions and the limits, the pages as the wiki gave them (with their
-- revision) and which photo came from which address.
local BOOK_DATA = "wikivoyage/book.json"
local BOOK_FORMAT = 1 -- can this version read the data at all (new fields do not change it)

-- What a refresh redoes for a guide built with an older version of the plugin (the guide records its version). Raise one in
-- the release whose changes need it (AGENTS.md, releases); a guide built with this version or later is left alone by it.
local REBUILD_BEFORE = "0.12.0"        -- how books are made from their pages: cleaning, links, layout, book texts, contents, cover
local REFETCH_PAGES_BEFORE = "0.11.0"  -- what a book stores from Wikivoyage: its pages are downloaded again
local REFETCH_PHOTOS_BEFORE = "0.11.0" -- how photos are fetched (size, format): they are downloaded again
Download.REBUILD_BEFORE, Download.REFETCH_PAGES_BEFORE, Download.REFETCH_PHOTOS_BEFORE = REBUILD_BEFORE, REFETCH_PAGES_BEFORE, REFETCH_PHOTOS_BEFORE

-- Is version a ("v0.11.2" or "0.11.2") older than b?
local function older(a, b)
    local function parts(v)
        local list = {}
        for n in tostring(v):gmatch("%d+") do list[#list + 1] = tonumber(n) end
        return list
    end
    local x, y = parts(a), parts(b)
    for i = 1, math.max(#x, #y) do
        local m, n = x[i] or 0, y[i] or 0
        if m ~= n then return m < n end
    end
    return false
end
Download.older = older

-- The version a guide was built with (guides of 0.11.0 did not record it).
local function built_with(data)
    return type(data.built) == "table" and data.built.plugin or "0.11.0"
end
Download.BOOK_DATA = BOOK_DATA

-- The settings that shape a book (the start screen's): photos on/off, the photo size, the limits, the cover shape.
local SETTING_KEYS = { "images", "photo_width", "max_photos_page", "max_photos_total", "max_pages", "cover_shape" } -- start screen order

-- The settings that shape a book, from download options or from the settings a book stored (also those of older books:
-- their photos were Html.PHOTO_WIDTH wide). photo_width is false in a book without photos.
local function settings_of(opts)
    return {
        images = opts.images and true or false, photo_width = opts.images and (opts.photo_width or Html.PHOTO_WIDTH) or false,
        max_pages = opts.max_pages or false, max_photos_page = opts.max_photos_page or false,
        max_photos_total = opts.max_photos_total or false, cover_shape = opts.cover_shape or "screen",
    }
end

local function same_settings(a, b)
    for _i, key in ipairs(SETTING_KEYS) do
        if a[key] ~= b[key] then return false end
    end
    return true
end

-- The titles of the pages in a book, sorted.
local function page_titles(bundle)
    local titles = {}
    for _i, p in ipairs(bundle.pages) do titles[#titles + 1] = p.title end
    table.sort(titles)
    return titles
end

-- Would building this book give the same book as the one that is there (opts.built, from its book data)? Nothing was
-- downloaded, the page itself has the same revision, the pages are the same, the book was built with a version that makes
-- books the same way (REBUILD_BEFORE), and the settings that shape the book are the same. The photos come from the pages,
-- so they cannot have changed either. (The cover is drawn for the screen of the device: the same shape on another device
-- is not detected as a change.)
local function book_unchanged(job)
    local built = job.opts.built
    if type(built) ~= "table" or job.pages_timed > 0 then return false end
    if older(built.plugin, REBUILD_BEFORE) or built.root_revid ~= job.root.revid then return false end
    if type(built.settings) ~= "table" or not same_settings(settings_of(built.settings), settings_of(job.opts)) then return false end
    local now = page_titles(job.bundle)
    if #now ~= #(built.pages or {}) then return false end
    for i, title in ipairs(now) do
        if built.pages[i] ~= title then return false end
    end
    return true
end

local function book_data(job)
    local opts = job.opts
    local pages = {}
    for title, page in pairs(job.cache.pages) do
        if page.html and job.bundle:resolve(title) then
            pages[title] = {
                title = page.title, pageid = page.pageid, revid = page.revid, html = page.html, articles = page.articles,
                redirects = page.redirects, categories = page.categories, en_title = page.en_title,
            }
        end
    end
    local images = {}
    for _i, img in ipairs(job.bundle.images) do
        if img.stored then images[img.src] = img.path end
    end
    return rapidjson.encode({
        format = BOOK_FORMAT, lang = job.lang, root_title = job.root.title, images_on = opts.images and true or false,
        -- what the book was made from: a refresh with the same can leave the file as it is (see book_unchanged)
        built = { plugin = plugin_version(), root_revid = job.root.revid, pages = page_titles(job.bundle), settings = settings_of(opts) },
        selection = opts.selection or { titles = job.titles }, answers = job.answers,
        limits = { max_pages = opts.max_pages, max_photos_page = opts.max_photos_page, max_photos_total = opts.max_photos_total },
        pages = pages, images = images,
    })
end

-- Step 4: cover and EPUB. Returns path | nil, error | nil, nil (cancelled).
local function build_book(job)
    local root, lang, opts, progress = job.root, job.lang, job.opts, job.progress
    if not progress:setLabel(_("Creating cover…")) then return nil end
    util.makePath(opts.dir)
    -- the kind of page first ("City · Districts · Go next · More in Małopolskie"), then the groups
    local cover_lines, seen = { Groups.kind_label(Groups.kind(root)) }, {}
    for _i, p in ipairs(job.bundle.pages) do
        if p.group and not seen[p.group] and not job.off_cover[p.group] then
            seen[p.group] = true
            cover_lines[#cover_lines + 1] = p.group
        end
    end
    if job.cache.lead == nil then
        job.cache.lead = fetch_cover_photo(lang, root.title, root.html, job.trap) or false
        release(job.trap)
    end
    local cover = Cover.render({
        title = root.title,
        lines = cover_lines,
        footer = lang == "en" and "Wikivoyage" or ("Wikivoyage · " .. lang:upper()),
        photo = job.cache.lead or nil,
        ratio = opts.cover_ratio,
        tmp = (opts.tmp_dir or opts.dir) .. "/.wikivoyage-cover.tmp.jpg",
    })
    if progress:isCancelled() then return nil end
    progress:advance(job.shares.cover)

    if not progress:setLabel(_("Building EPUB…")) then return nil end
    local now = os.time()
    local date_text = format_date(now)
    local texts = book_texts(job, date_text)
    -- how current the content is: when each page was last edited (About page) and the newest of them (metadata); never
    -- fails the book
    if job.cache.revision_times == nil then
        local revids = {}
        for _i, p in ipairs(job.bundle.pages) do
            if p.revid then revids[#revids + 1] = p.revid end
        end
        job.cache.revision_times = run_task(function() return true, Net.fetch_revision_times(lang, revids) end, job.trap) or {}
        release(job.trap)
    end
    local edited, newest = {}, nil
    for _i, p in ipairs(job.bundle.pages) do
        local stamp = p.revid and job.cache.revision_times[p.revid]
        if stamp then
            local y, m, d = stamp:match("^(%d+)-(%d+)-(%d+)")
            if y then
                edited[p.file] = T(_("last edited %1"), format_date(os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 })))
            end
            if not newest or stamp > newest then newest = stamp end
        end
    end
    local place = { root.title }
    for _i, title in ipairs(root.ancestors or {}) do place[#place + 1] = title end
    local subjects = { _("Travel guide") }
    for _i, title in ipairs(place) do subjects[#subjects + 1] = title end
    local files = Epub.build(job.bundle, {
        cover = cover,
        saved = date_text,
        series = "Wikivoyage",
        title = T(_("Wikivoyage %1"), root.title),
        basics = texts.basics,
        description = texts.description,
        about = texts.about,
        credits = texts.credits,
        extra_files = { { path = BOOK_DATA, data = book_data(job) } },
        date = os.date("%Y-%m-%d", now),
        modified = newest and newest:sub(1, 10) or nil,
        edited = edited,
        subjects = subjects,
        source = Html.wiki_url(lang, root.title),
        coverage = table.concat(place, ", "),
    })
    local path = opts.path -- a refresh replaces its book
    if not path then
        path = opts.dir .. "/" .. util.getSafeFilename(string.format("%s (Wikivoyage %s).epub", root.title, lang:upper()), opts.dir)
    end
    -- the bar moves while the photos go into the EPUB (they are all files on disk, see store_photo; the screen is repainted
    -- now and then: nothing else runs meanwhile)
    local written, last_paint = 0, time.now()
    local ok, err = Epub.write(files, path, require("ffi/archiver"), function(f)
        if not f.source then return end
        written = written + BUILD_PHOTO_UNITS
        progress:advance(BUILD_PHOTO_UNITS)
        if time.to_s(time.now() - last_paint) >= 1 then
            last_paint = time.now()
            UIManager:forceRePaint()
        end
    end)
    if not ok then return nil, err end
    progress:advance(math.max(0, job.shares.build - written))
    progress:setLabel(_("Done"))
    return path
end

-- Download.run ------------------------------------------------------------------------------------------------------------

-- root: page table already fetched; groups: the further pages, as made by wvgroups ({ kind, label, desc, on_cover, titles },
-- in book order; the label becomes a heading of the table of contents).
-- opts: lang, dir, tmp_dir (scratch files; default dir), images (bool), photo_width (of the photos; default
-- Html.PHOTO_WIDTH), cover_shape ("screen" | "classic", kept in the book),
-- cover_ratio, max_pages, max_photos_page, speeds (what the last download measured, for the progress bar),
-- max_photos_total, cache (what an earlier try fetched), progress (optional dialog, see wvprogress.lua), selection (how the
-- pages were chosen: { recommended = true } | { kinds = set } | { titles = list }, stored for a refresh); for a refresh (see
-- Download.refresh): path (the book to replace), answers (to the questions of the first download), built (what the book was
-- made from: when nothing differs, the book is left as it is and the stats say up_to_date).
-- Returns epub path, stats | nil, error message | nil (cancelled).
function Download.run(root, groups, opts)
    local job = {
        root = root,
        lang = opts.lang,
        opts = opts,
        bundle = Bundle.new(opts.lang),
        cache = opts.cache or { pages = {}, images = {} }, -- survives a retry: what was fetched is not fetched again
        progress = opts.progress or TextProgress.new(),
        trap = opts.progress, -- the dialog doubles as the trap widget of the requests
        titles = {}, group_of = {}, group_order = {}, descs = {}, off_cover = {},
        failed_pages = {}, reasons = {}, failed_images = {}, left_out = {},
        nested_added = 0, spent = 0, page_seconds = 0, pages_timed = 0, photo_seconds = 0, photos_timed = 0,
        answers = {}, downloaded_images = 0,
    }
    -- a copy: finalizing frees page.html, but the page view (and a retry) still needs it
    job.bundle:add(Bundle.copy_page(root), root.title)
    local n_parts = 0
    for _i, g in ipairs(groups) do
        if #g.titles > 0 then
            job.group_order[#job.group_order + 1] = g.label
            if g.desc then job.descs[#job.descs + 1] = g.desc end
            if g.kind == "parts" then
                job.parts_label = g.label
                n_parts = #g.titles
            end
        end
        if g.on_cover == false then job.off_cover[g.label] = true end
        for _j, t in ipairs(g.titles) do
            job.titles[#job.titles + 1] = t
            job.group_of[t] = g
        end
    end

    local total, cached = #job.titles, 0
    for _i, title in ipairs(job.titles) do
        if job.cache.pages[title] then cached = cached + 1 end
    end
    -- a refresh with the same photo size takes its photos from the old book
    local built = type(opts.built) == "table" and type(opts.built.settings) == "table" and opts.built.settings or nil
    local same_photos = job.cache.from_book and built and (built.photo_width or Html.PHOTO_WIDTH) == (opts.photo_width or Html.PHOTO_WIDTH)
    local n_photos = opts.images and (total + 1) * PHOTOS_PER_PAGE or 0
    local shares = {
        pages = (total - cached) * PAGE_UNITS + cached * CACHED_UNITS,
        nested = n_parts * NESTED_UNITS, -- looked for and, if the user agrees, fetched
        process = (total + 1) * 0.3,
        photos = n_photos * (same_photos and CACHED_UNITS or photo_units(opts.photo_width, opts.speeds)),
        cover = COVER_UNITS,
        build = BUILD_UNITS + n_photos * BUILD_PHOTO_UNITS,
    }
    job.shares = shares
    job.progress:setTotal(shares.pages + shares.nested + shares.process + shares.photos + shares.cover + shares.build)

    if not fetch_pages(job) then return nil end
    if not add_nested_parts(job) then return nil end
    if book_unchanged(job) then
        -- a refresh that changes nothing: the book stays as it is (no rebuild, no writing)
        job.progress:setLabel(_("Done"))
        return opts.path, { up_to_date = true, pages = #job.bundle.pages, downloaded_pages = 0, downloaded_images = 0,
            failed_pages = {}, failed_images = 0, left_out_images = 0, nested_pages = 0, reasons = {} }
    end
    if not job.progress:setLabel(_("Processing pages…")) then return nil end
    -- links to redirects ("Krakow" on the Kazimierz page) lead to the page in the book: look up where they go (kept for a retry)
    if job.cache.redirects == nil then
        local titles = job.bundle:unresolved_redirects()
        job.cache.redirects = #titles > 0 and run_task(function() return true, Net.fetch_redirects(opts.lang, titles) end, job.trap) or {}
        release(job.trap)
    end
    for from, to in pairs(job.cache.redirects or {}) do job.bundle:add_alias(from, to) end
    job.bundle:finalize({ images = opts.images, photo_width = opts.photo_width })
    finish_share(job, shares.process)
    if not fetch_photos(job) then return nil end
    local path, err = build_book(job)
    if not path then return nil, err end

    local n_failed_images, n_left_out = 0, 0
    for _k in pairs(job.failed_images) do n_failed_images = n_failed_images + 1 end
    -- a book with missing photos or pages keeps the photos on disk for "Retry now" (the next download removes them)
    if n_failed_images == 0 and #job.failed_pages == 0 then drop_photo_dir(job) end
    for _k in pairs(job.left_out) do n_left_out = n_left_out + 1 end
    local reasons = {}
    for r in pairs(job.reasons) do reasons[#reasons + 1] = r end
    table.sort(reasons)
    return path, {
        pages = #job.bundle.pages,
        failed_pages = job.failed_pages,
        images = #job.bundle.images - n_failed_images - n_left_out,
        failed_images = n_failed_images,
        left_out_images = n_left_out,
        nested_pages = job.nested_added,
        downloaded_images = job.downloaded_images,
        downloaded_pages = job.pages_timed,
        reasons = reasons,
        -- for the next download's bar: only when enough pages and photos were downloaded to say something
        speeds = job.pages_timed >= 3 and job.photos_timed >= 5 and {
            page_seconds = job.page_seconds / job.pages_timed, photo_seconds = job.photo_seconds / job.photos_timed,
            photo_width = opts.photo_width or Html.PHOTO_WIDTH,
        } or nil,
    }
end

-- Refresh ----------------------------------------------------------------------------------------------------------------

-- The data a book carries about itself (see book_data) | nil, error. Old books (before 0.11) have none.
function Download.read_book_data(path)
    local Archiver = require("ffi/archiver")
    local reader = Archiver.Reader:new()
    if not reader:open(path) then return nil, _("The guide could not be read.") end
    local raw
    for entry in reader:iterate() do
        if entry.path == BOOK_DATA then
            raw = reader:extractToMemory(entry.path)
            break
        end
        if entry.path:find("^OEBPS/p%d") then break end -- the data comes before the pages: it is not there
    end
    reader:close()
    local ok, data = pcall(rapidjson.decode, raw or "")
    if not raw or not ok or type(data) ~= "table" or data.format ~= BOOK_FORMAT then
        return nil, _("This guide was saved with an older version of the plugin and cannot be refreshed. Save it again from Wikivoyage.")
    end
    return data
end

-- The settings that shape a book as menu lines ("Photos per page: 40"), the same texts on the start screen and in the
-- question of a refresh. key: one of SETTING_KEYS; value as in settings_of (false = no limit); text: the value as shown
-- (Download.setting_value), for lines that show more than one value.
function Download.setting_value(key, value)
    if key == "images" then return value and _("yes") or _("no") end
    if key == "cover_shape" then return value == "classic" and _("classic (2:3)") or _("fits this screen") end
    if key == "photo_width" then return T(_("%1 px"), value) end
    return value and tostring(value) or _("no limit")
end

function Download.setting_line(key, value, text)
    local labels = {
        images = _("Include photos: %1"), max_photos_page = _("Photos per page: %1"), max_photos_total = _("Photos per book: %1"),
        max_pages = _("Pages per download: %1"), cover_shape = _("Cover shape: %1"), photo_width = _("Photo size: %1"),
    }
    return T(labels[key], text or Download.setting_value(key, value))
end

-- The question when a book's settings differ from the current ones: only the settings that differ, book -> now.
local function settings_question(name, book, now)
    local lines = { T(_("Settings of “%1” differ from current settings (book → now):"), name) }
    for _i, key in ipairs(SETTING_KEYS) do
        -- the photo size only matters when both have photos ("Include photos: yes → no" says the rest)
        if book[key] ~= now[key] and (key ~= "photo_width" or (book[key] and now[key])) then
            lines[#lines + 1] = Download.setting_line(key, nil,
                Download.setting_value(key, book[key]) .. " → " .. Download.setting_value(key, now[key]))
        end
    end
    return table.concat(lines, "\n")
end

-- Refreshes a saved guide: makes the book a new download with the same choice would make (the page's groups are sorted
-- again, so a new district comes in), with the same answers and limits and without questions; pages whose revision did
-- not change and photos the old book has are taken from it, the rest is downloaded. Replaces the old file.
-- opts: progress, tmp_dir, speeds (see Download.run), current (the start screen's settings: images, photo_width, max_pages, max_photos_page,
-- max_photos_total, cover_shape), screen_ratio (for a cover that fits the screen). When the book's settings differ from the current ones the
-- user chooses (Download.choose). Returns path, stats (with downloaded_pages, up_to_date) | nil, error | nil (cancelled).
function Download.refresh(path, opts)
    local progress = opts.progress or TextProgress.new()
    if not progress:setLabel(_("Reading the guide…")) then return nil end
    local data, err = Download.read_book_data(path)
    if not data then return nil, err end
    local lang = data.lang
    -- the page itself, with what the page view needs to sort its links into groups
    if not progress:setLabel(T(_("Loading %1…"), data.root_title)) then return nil end
    local root
    root, err = Download.fetch_page(lang, data.root_title, true, opts.progress)
    release(opts.progress)
    if not root then return nil, err end
    local groups, info = Groups.build(root, lang)
    local selection = data.selection or {}
    if selection.recommended then
        groups = Groups.recommended(info.kind, groups)
    elseif selection.kinds then
        groups = Groups.of_kinds(groups, selection.kinds)
    else
        local keep = {}
        for _i, t in ipairs(selection.titles or {}) do keep[t] = true end
        groups = Groups.restrict(groups, keep)
    end
    -- the pages of the old book that did not change since
    if not progress:setLabel(_("Looking for changed pages…")) then return nil end
    local stored_titles = {}
    for title in pairs(data.pages or {}) do stored_titles[#stored_titles + 1] = title end
    table.sort(stored_titles) -- the same requests every time
    local current, leads_to = run_task(function() return true, Net.fetch_current_revisions(lang, stored_titles) end, opts.progress)
    release(opts.progress)
    if not current then return nil, leads_to end
    local cache = { pages = {}, images = {} }
    local version = built_with(data)
    local refetch_pages = older(version, REFETCH_PAGES_BEFORE)
    for title, stored in pairs(data.pages or {}) do
        local now = current[(leads_to or {})[title] or title] or current[stored.title]
        if stored.revid and now == stored.revid and not refetch_pages then cache.pages[title] = stored end
    end
    -- the book's settings or the current ones: asked only when they differ
    local book = data.built and data.built.settings
    if type(book) == "table" then
        book = settings_of(book) -- books of 0.12.0 did not store the photo size
    else -- books of 0.11.0 kept only some of them
        local limits = data.limits or {}
        book = settings_of({ images = data.images_on, max_pages = limits.max_pages, max_photos_page = limits.max_photos_page,
            max_photos_total = limits.max_photos_total })
    end
    local used, answers = book, data.answers or {}
    local now = opts.current and settings_of(opts.current)
    if now and not same_settings(book, now) then
        if Download.choose(settings_question(data.root_title, book, now),
            { { _("Keep book settings"), "book" }, { _("Use current settings"), "current" } }) == "current" then
            -- like a new download with these settings: the photo question may come again; "within the limit" meant the old limit
            used = now
            answers = { nested = answers.nested ~= "limit" and answers.nested or nil }
        end
        progress:resume()
    end
    if not progress:setLabel(_("Reading the photos of the guide…")) then return nil end
    if not older(version, REFETCH_PHOTOS_BEFORE) then cache.from_book = { path = path, images = data.images or {} } end
    return Download.run(root, groups, {
        lang = lang, dir = path:match("^(.*)/[^/]*$") or ".", path = path, tmp_dir = opts.tmp_dir, images = used.images,
        photo_width = used.photo_width or nil,
        cover_shape = used.cover_shape, cover_ratio = used.cover_shape == "screen" and opts.screen_ratio or nil,
        cache = cache, selection = selection, answers = answers,
        max_pages = used.max_pages or nil, max_photos_page = used.max_photos_page or nil, max_photos_total = used.max_photos_total or nil,
        progress = opts.progress, built = data.built, speeds = opts.speeds,
    })
end

return Download
