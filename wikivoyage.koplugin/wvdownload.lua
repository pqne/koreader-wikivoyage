-- Downloads pages and builds the EPUB (KOReader runtime). Call from inside Trapper:wrap();
-- without it everything still works, but blocking and without a way to cancel.

local Bundle = require("wvbundle")
local Cover = require("wvcover")
local Epub = require("wvepub")
local Html = require("wvhtml")
local Net = require("wvnet")
local ButtonDialog = require("ui/widget/buttondialog")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")
local util = require("util")
local _ = require("wvgettext")
local T = require("ffi/util").template
local N_ = _.ngettext

local Download = {}

-- What kind of page is this? From the categories of the English Wikivoyage ("City articles", "Region articles", ...);
-- nil for other languages (their categories are named differently) and for pages without such a category.
local KIND_CATEGORIES = {
    { "multi-tier district hierarchy", "city" },
    { "city articles", "city" },
    { "region articles", "region" },
    { "country articles", "country" },
    { "continent articles", "continent" },
    { "district articles", "district" },
    { "topic articles", "topic" },
    { "itinerary articles", "topic" },
    { "phrasebook", "topic" },
    { "park articles", "district" },
    { "airport articles", "district" },
}

function Download.kind(page)
    local names = {}
    for _, category in ipairs(page.categories or {}) do names[#names + 1] = category:lower() end
    for _, entry in ipairs(KIND_CATEGORIES) do -- the table is in priority order
        for _i, name in ipairs(names) do
            if name:find(entry[1], 1, true) then return entry[2] end
        end
    end
end

-- Which groups make the "recommended" (most complete useful) book for a kind of page: a city with everything around it,
-- a region with its cities, a country with its regions; the parent regions (not continents) of a city, region or district;
-- the travel topics linked from any page; a topic on its own.
local RECOMMENDED = {
    city = { parts = true, around = true, region = true, parents = true, topics = true, reading = true },
    region = { parts = true, parents = true, topics = true, reading = true },
    country = { parts = true, topics = true, reading = true },
    continent = { topics = true, reading = true },
    district = { parents = true, topics = true, reading = true },
    topic = {},
}

-- kind may be nil (unknown): treated like a city, the safe choice when nothing is known.
function Download.recommended_groups(kind, groups)
    local wanted = RECOMMENDED[kind or "city"] or RECOMMENDED.city
    local out = {}
    for _, g in ipairs(groups) do
        if wanted[g.kind] then out[#out + 1] = g end
    end
    return out
end

-- The name of the group of the parts of a page (on the cover) and its short description, by kind of page: a city has
-- districts, a region places, a country regions, a continent countries. Other languages have no kind: subpages
-- ("Berlin/Mitte") are districts, anything else is just "parts".
function Download.parts_group(kind, title, parts)
    if kind == nil then
        local prefix = title .. "/"
        for _i, part in ipairs(parts) do
            if part:sub(1, #prefix) == prefix then kind = "city" break end
        end
    end
    if kind == "city" then return _("Districts"), _("districts") end
    if kind == "region" then return _("Places"), _("places") end
    if kind == "country" then return _("Regions"), _("regions") end
    if kind == "continent" then return _("Countries"), _("countries") end
    return T(_("Parts of %1"), title), _("districts and parts")
end

-- Heading ids of the section that lists the next destinations ("Go next"); the heading is named differently per edition
-- (checked on city pages of each edition; an edition may use more than one name).
local GO_NEXT = {
    en = { Go_next = true },
    de = { ["Ausflüge"] = true },
    es = { Siguiente_destino = true, ["Próximo_destino"] = true, ["¿A_dónde_ir_luego?"] = true },
    fr = { Aux_environs = true },
    it = { Nei_dintorni = true },
    pl = { W_okolicy = true, Gdzie_dalej = true, ["Najbliższe_okolice"] = true },
    pt = { Partir = true },
    nl = { Rondom = true },
}

-- Subpages ("Frankfurt/Altstadt"), the destinations of the "Go next" section, the other articles of the
-- parent region (page.region, only present if fetched with the region) and all remaining linked
-- articles, each in document order and without repeats. Also returns the region title.
function Download.candidates(page, lang)
    local prefix = page.title .. "/"
    local linked = Html.linked_titles(page.html, page.articles, page.title)
    -- a title that is a redirect to a page already in the book is not offered again (Kraków links "Auschwitz", the region
    -- lists "Auschwitz-Birkenau"): a title is taken together with the page it leads to
    local leads_to = page.redirects_to or {}
    local taken = { [page.title] = true }
    local function free(title) return not taken[title] and not taken[leads_to[title] or title] end
    local function take(title)
        taken[title] = true
        taken[leads_to[title] or title] = true
    end
    local sub, next_, region, other = {}, {}, {}, {}
    local child = {}
    for _, title in ipairs(page.children or {}) do child[title] = true end
    for _, title in ipairs(linked) do
        -- the parts of the page: its subpages ("Frankfurt/Altstadt") and the articles filed under it in the guide
        -- hierarchy (the districts of Riga are "Vecrīga", "Riga Centrs", ...)
        if (title:sub(1, #prefix) == prefix or child[title]) and free(title) then
            sub[#sub + 1] = title
            take(title)
        end
    end
    for _, title in ipairs(Html.section_links(page.html, GO_NEXT[lang] or {}, page.articles, page.title)) do
        if free(title) then
            next_[#next_ + 1] = title
            take(title)
        end
    end
    local region_title
    if page.region then
        region_title = page.region.title
        for _, title in ipairs(page.region.members) do
            if free(title) and title ~= region_title and title:sub(1, #prefix) ~= prefix then
                region[#region + 1] = title
                take(title)
            end
        end
    end
    -- travel topics linked from the page (Pickpockets, Common scams, ...): background the editors chose for this place
    local topic_set, reading_set, topics, reading = {}, {}, {}, {}
    for _, title in ipairs(page.topics or {}) do topic_set[title] = true end
    for _, title in ipairs(page.reading or {}) do reading_set[title] = true end
    for _, title in ipairs(linked) do
        if free(title) then
            if topic_set[title] then
                topics[#topics + 1] = title
                take(title)
            elseif reading_set[title] then
                reading[#reading + 1] = title
                take(title)
            end
        end
    end
    -- the pages above this one (region, country): their overview is background for the whole trip
    local parents = {}
    for _, title in ipairs(page.ancestors or {}) do
        if free(title) then
            parents[#parents + 1] = title
            take(title)
        end
    end
    for _, title in ipairs(linked) do
        if free(title) then
            other[#other + 1] = title
            take(title)
        end
    end
    return sub, next_, region, other, region_title, topics, parents, reading
end

-- Fetches one page in a cancellable subprocess. Returns page | nil, error | nil (cancelled).
-- with_region: also look up the other articles of the parent region (page.region).
function Download.fetch_page(lang, title, with_region, trap)
    local completed, ok, value = Trapper:dismissableRunInSubprocess(function()
        local page, err = Net.fetch_page(lang, title)
        if page then
            if with_region then
                page.children, page.redirects_to = Net.fetch_children(lang, page)
                page.topics, page.reading = Net.fetch_topics(lang, page)
                if page.parent_id then
                    page.region = Net.fetch_region(lang, page.parent_id)
                    page.ancestors = Net.fetch_ancestors(lang, page.parent_id)
                end
            end
            return true, page
        end
        return false, err
    end, trap or Trapper.current_widget)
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
local function fetch_lead(lang, title, html, trap)
    local completed, data = Trapper:dismissableRunInSubprocess(function()
        return Net.fetch_lead_image(lang, title, html)
    end, trap or Trapper.current_widget, true)
    if completed and type(data) == "string" and data ~= "" then return data end
end

local ERR_PREFIX = "\0ERR:"

-- Returns the image bytes | nil, reason | nil, nil, true when cancelled. Tries the 500 px thumbnail first and, if that fails,
-- the size the page itself shows (fallback).
local function fetch_image(src, fallback, trap)
    local completed, data = Trapper:dismissableRunInSubprocess(function()
        local body, err = Net.fetch_image(src)
        if not body and fallback then
            body = Net.fetch_image(fallback)
        end
        return body or (ERR_PREFIX .. tostring(err))
    end, trap or Trapper.current_widget, true)
    if not completed then return nil, nil, true end
    if type(data) == "string" and data ~= "" then
        if data:sub(1, #ERR_PREFIX) == ERR_PREFIX then return nil, data:sub(#ERR_PREFIX + 1) end
        return data
    end
    return nil, "no data"
end

local LANGUAGE_NAMES = {
    en = _("English"), de = _("German"), es = _("Spanish"), fr = _("French"), it = _("Italian"),
    pl = _("Polish"), pt = _("Portuguese"), nl = _("Dutch"), sv = _("Swedish"), ru = _("Russian"),
}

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

local function language_name(lang)
    return LANGUAGE_NAMES[lang] or lang:upper()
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

-- A choice between several buttons, from inside the download's coroutine (like Trapper:confirm, which only has two).
-- options = { { label, value }, ... }; returns the value of the pressed button (the first one when there is no UI).
-- A function of the module so that tests can replace it.
function Download.choose(text, options)
    local co = coroutine.running()
    if not co then return options[1][2] end
    local dialog
    local row = {}
    for _i, option in ipairs(options) do
        row[#row + 1] = {
            text = option[1],
            callback = function()
                UIManager:close(dialog)
                coroutine.resume(co, option[2])
            end,
        }
    end
    -- two buttons side by side, more of them one per row
    local buttons = {}
    if #row <= 2 then buttons[1] = row else for _i, b in ipairs(row) do buttons[#buttons + 1] = { b } end end
    dialog = ButtonDialog:new{ title = text, buttons = buttons }
    UIManager:show(dialog)
    return coroutine.yield()
end

-- Titles (in the order of the page) of the articles filed under this page in the guide hierarchy; nil when the lookup failed
-- or was cancelled.
local function fetch_children_of(lang, page, trap)
    local completed, ok, value = Trapper:dismissableRunInSubprocess(function()
        local list = Net.fetch_children(lang, page)
        return list ~= nil, list
    end, trap or Trapper.current_widget)
    if completed and ok then return value end
end

local function shallow_copy(t)
    local c = {}
    for k, v in pairs(t) do c[k] = v end
    return c
end

-- Progress reporting used when the caller brings no progress dialog (the tests): text only, through Trapper:info.
local TextProgress = {}
TextProgress.__index = TextProgress
function TextProgress.new() return setmetatable({}, TextProgress) end
function TextProgress:setTotal() end
function TextProgress:addTotal() end
function TextProgress:advance() end
function TextProgress:resume() end
function TextProgress:isCancelled() return false end
function TextProgress:setLabel(text) return Trapper:info(text) end

-- Trapper leaves its callback on the dialog after a request: drop it so a late tap cannot resume the wrong place.
local function release(trap)
    if trap then trap.dismiss_callback = nil end
end

-- root: page table already fetched, groups: further pages to include, as { { label = , titles = {...} }, ... } in
-- this order (the label becomes a heading level of the table of contents).
-- opts: lang, dir, images (bool), progress (optional dialog, see wvprogress.lua). Returns epub path, stats | nil, error message | nil (cancelled).
function Download.run(root, groups, opts)
    local lang = opts.lang
    local bundle = Bundle.new(lang)
    bundle:add(shallow_copy(root), root.title) -- a copy: finalizing frees page.html, but the page view (and a retry) still needs it

    local cache = opts.cache or { pages = {}, images = {} } -- survives a retry: what was fetched is not fetched again
    local titles, group_of, descs, off_cover = {}, {}, {}, {}
    local group_order, parts_label = {}, nil
    for _, g in ipairs(groups) do
        if #g.titles > 0 then group_order[#group_order + 1] = g.label end
        if g.kind == "parts" and #g.titles > 0 then parts_label = g.label end
        if g.desc and #g.titles > 0 then descs[#descs + 1] = g.desc end
        if g.on_cover == false then off_cover[g.label] = true end
        for _, t in ipairs(g.titles) do
            titles[#titles + 1] = t
            group_of[t] = g.label
        end
    end

    local progress = opts.progress or TextProgress.new()
    local trap = opts.progress -- the dialog doubles as the trap widget of the requests
    local failed_pages, reasons = {}, {}
    local total = #titles
    -- The bar is measured in units of work: a page is 10, a photo 5 at first (half a page), and a page has 5.5 photos
    -- on average (Kraków: 5.7). The number of photos is only known once the pages are in; the bar then takes the real
    -- number. How long a photo takes compared with a page differs between devices and networks: the first photos are
    -- timed against the pages and the rest of the bar is scaled to that. The bar never moves backwards.
    -- Processing, cover and EPUB take 1% together: the cover starts at 99%.
    local PAGE_U, PHOTO_U, PHOTOS_PER_PAGE = 10, 5, 5.5
    local PAGES = total * PAGE_U
    -- a share for the parts of the parts (looked for and, if the user agrees, fetched), only when there are parts
    local n_parts = 0
    for _, g in ipairs(groups) do
        if g.kind == "parts" then n_parts = #g.titles end
    end
    local NESTED = parts_label and n_parts * 14 or 0
    local PROCESS = (total + 1) * 0.3
    local PHOTOS = opts.images and (total + 1) * PHOTOS_PER_PAGE * PHOTO_U or 0
    local COVER = (PAGES + NESTED + PROCESS + PHOTOS) * 0.005
    local BUILD = COVER
    progress:setTotal(PAGES + NESTED + PROCESS + PHOTOS + COVER + BUILD)
    local spent = 0
    local function spend(units) -- advance by units, remembering what has been used of the current share
        spent = spent + units
        progress:advance(units)
    end
    -- one page: from the cache of an earlier try, else from the network. Returns page | nil, error | nil (cancelled).
    local page_seconds, pages_timed = 0, 0
    local function get_page(title)
        if cache.pages[title] then return shallow_copy(cache.pages[title]) end
        local started = time.to_s(time.now())
        local page, err = Download.fetch_page(lang, title, nil, trap)
        release(trap)
        if page then
            page_seconds = page_seconds + (time.to_s(time.now()) - started)
            pages_timed = pages_timed + 1
        end
        if page then cache.pages[title] = shallow_copy(page) end
        return page, err
    end
    for i, title in ipairs(titles) do
        if not progress:setLabel(T(_("Page %1 / %2: %3"), i, total, title)) then return nil end
        local page, err = get_page(title)
        if page then
            if bundle:add(page, title) then
                page.group = group_of[title]
                if page.group == parts_label then page.group_role = "parts" end
            end
        elseif err == nil then
            return nil
        else
            logger.warn("wikivoyage: failed to fetch", title, err)
            failed_pages[#failed_pages + 1] = title
            reasons[err] = true
        end
        if progress:isCancelled() then return nil end
        spend(PAGES / total)
    end
    spend(PAGES - spent) -- nothing to fetch, or a rounding rest: the pages' share is complete now

    -- Parts of the parts (Manhattan's districts under New York City): the part pages are in, so only one request per part
    -- tells whether they have parts of their own. If so, ask once.
    local nested_added = 0
    if NESTED > 0 then
        spent = 0
        local found, n_found = {}, 0
        local part_pages = {}
        for _, p in ipairs(bundle.pages) do
            if p.group == parts_label then part_pages[#part_pages + 1] = p end
        end
        for i, p in ipairs(part_pages) do
            if not progress:setLabel(T(_("Looking for parts of %1…"), p.title)) then return nil end
            local kids = fetch_children_of(lang, p, trap)
            release(trap)
            if progress:isCancelled() then return nil end
            local fresh = {}
            for _, t in ipairs(kids or {}) do
                if t ~= root.title and not bundle:resolve(t) and not group_of[t] then fresh[#fresh + 1] = t end
            end
            if #fresh > 0 then
                found[#found + 1] = { parent = p.title, titles = fresh }
                n_found = n_found + #fresh
            end
            spend(NESTED * 0.4 / #part_pages)
        end
        local capacity = math.max(0, (opts.max_pages or math.huge) - #bundle.pages)
        if n_found > 0 and opts.progress then
            local example = found[1]
            local names = {}
            for i = 1, math.min(3, #example.titles) do names[i] = example.titles[i] end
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
            local choice = Download.choose(text, options)
            if choice ~= "skip" then
                progress:resume()
                local budget = choice == "limit" and capacity or n_found
                local done_nested = 0
                local nested_labels = {}
                for _e, entry in ipairs(found) do
                    local label = T(_("Parts of %1"), entry.parent)
                    local added_any = false
                    for _t, title in ipairs(entry.titles) do
                        if done_nested >= budget then break end
                        if not progress:setLabel(T(_("Page %1 / %2: %3"), done_nested + 1, budget, title)) then return nil end
                        local page, err = get_page(title)
                        if page then
                            if bundle:add(page, title) then
                                page.group = label
                                page.group_role = "nested"
                                nested_added = nested_added + 1
                                added_any = true
                            end
                        elseif err == nil then
                            return nil
                        else
                            failed_pages[#failed_pages + 1] = title
                            reasons[err] = true
                        end
                        done_nested = done_nested + 1
                        if progress:isCancelled() then return nil end
                        spend(NESTED * 0.6 / budget)
                    end
                    if added_any then
                        off_cover[label] = true -- the cover lists only the main groups
                        nested_labels[#nested_labels + 1] = label
                    end
                end
                -- the nested groups follow right after the group of the parts
                local ordered = {}
                for _, l in ipairs(group_order) do
                    ordered[#ordered + 1] = l
                    if l == parts_label then
                        for _, nl in ipairs(nested_labels) do ordered[#ordered + 1] = nl end
                    end
                end
                group_order = ordered
                -- the pages follow the order of the groups (files keep their names)
                local by_group, first = {}, {}
                for _, p in ipairs(bundle.pages) do
                    if p.group then
                        by_group[p.group] = by_group[p.group] or {}
                        table.insert(by_group[p.group], p)
                    else
                        first[#first + 1] = p
                    end
                end
                for _, l in ipairs(group_order) do
                    for _, p in ipairs(by_group[l] or {}) do first[#first + 1] = p end
                end
                bundle.pages = first
            end
        end
        spend(NESTED - spent)
    end

    if not progress:setLabel(_("Processing pages…")) then return nil end
    bundle:finalize({ images = opts.images })
    spend(PROCESS)
    spent = 0

    local failed_images = {}
    local n_images = #bundle.images
    local per_page, per_book = opts.max_photos_page or math.huge, opts.max_photos_total or math.huge
    -- Photos beyond the user's limits: ask once whether to download them all (the limits can be changed on the start screen).
    local left_out = {}
    local over = bundle:capped_images(per_page, per_book)
    if #over > 0 then
        local keep_n = n_images - #over
        local all = false
        if opts.progress then
            all = Trapper:confirm(
                T(_("This book has %1 photos, but your limits (%2 per page, %3 per book) allow %4.\n\nDownload all %1 photos? The limits can be changed on the Wikivoyage start screen."),
                    n_images, per_page, per_book, keep_n),
                T(_("Only %1"), keep_n), T(_("All %1"), n_images))
            progress:resume()
        end
        if not all then
            for _, img in ipairs(over) do left_out[img.path] = true end
        end
    end
    local n_fetch = n_images - (next(left_out) and #over or 0)
    -- the real number of photos replaces the guess
    local real_photos = n_fetch * PHOTO_U
    progress:addTotal(real_photos - PHOTOS)
    PHOTOS = real_photos
    local fetched = 0
    local photo_seconds, photos_timed, calibrated = 0, 0, false
    local function skip_rest(from)
        if Trapper:confirm(_("Download interrupted.\nCreate the book without the remaining photos?"), _("Cancel"), _("Create")) then
            for j = from, n_images do failed_images[bundle.images[j].path] = true end
            progress:resume()
            return true
        end
        return false
    end
    for i, img in ipairs(bundle.images) do
        if not left_out[img.path] then
            fetched = fetched + 1
            if not progress:setLabel(T(_("Photo %1 / %2"), fetched, n_fetch)) then
                if skip_rest(i) then break end
                return nil
            end
            local data, reason, cancelled = cache.images[img.src], nil, nil
            if not data then
                local started = time.to_s(time.now())
                data, reason, cancelled = fetch_image(img.src, img.fallback, trap)
                release(trap)
                if data then
                    cache.images[img.src] = data
                    photo_seconds = photo_seconds + (time.to_s(time.now()) - started)
                    photos_timed = photos_timed + 1
                end
            end
            if data then
                img.data = data
            elseif cancelled or progress:isCancelled() then
                if skip_rest(i) then break end
                return nil
            else
                failed_images[img.path] = true
                reasons[reason or "unknown"] = true
            end
            spend(PHOTO_U)
            if not calibrated and photos_timed >= 4 and pages_timed >= 1 and page_seconds > 0 then
                calibrated = true
                local ratio = (photo_seconds / photos_timed) / (page_seconds / pages_timed)
                local unit = PAGE_U * math.max(0.15, math.min(2, ratio))
                logger.info("wikivoyage: a photo takes", string.format("%.2f", ratio), "times as long as a page; unit", unit)
                local delta = (n_fetch - fetched) * (unit - PHOTO_U)
                progress:addTotal(delta)
                PHOTOS = PHOTOS + delta
                PHOTO_U = unit
            end
        end
    end
    spend(math.max(0, PHOTOS - spent)) -- no photos found, skipped ones, a rounding rest
    local n_left_out = 0
    for path in pairs(left_out) do
        n_left_out = n_left_out + 1
        failed_images[path] = true -- dropped from the pages like a failed one, but not counted as a failure below
    end
    bundle:drop_images(failed_images)

    if not progress:setLabel(_("Creating cover…")) then return nil end
    util.makePath(opts.dir)
    local book_title = T(_("Wikivoyage %1"), root.title)
    local group_labels, seen_group = {}, {}
    for _, p in ipairs(bundle.pages) do
        if p.group and not seen_group[p.group] and not off_cover[p.group] then
            seen_group[p.group] = true
            group_labels[#group_labels + 1] = p.group
        end
    end
    if cache.lead == nil then
        cache.lead = fetch_lead(lang, root.title, root.html, trap) or false
        release(trap)
    end
    local lead = cache.lead or nil
    local cover = Cover.render({
        title = root.title,
        lines = group_labels,
        footer = lang == "en" and "Wikivoyage" or ("Wikivoyage · " .. lang:upper()),
        photo = lead,
        ratio = opts.cover_ratio,
        tmp = opts.dir .. "/.wikivoyage-cover.tmp.jpg",
    })
    if progress:isCancelled() then return nil end
    progress:advance(COVER)

    if not progress:setLabel(_("Building EPUB…")) then return nil end
    local pages_text = T(N_("%1 page", "%1 pages", #bundle.pages), #bundle.pages)
    local date_text = format_date(os.time())
    local subject = root.title
    local description
    if #descs > 0 then
        description = T(_("Wikivoyage Travel Guide for %1, including %2. Downloaded %3."), subject, join_list(descs), date_text)
    else
        description = T(_("Wikivoyage Travel Guide for %1. Downloaded %2."), subject, date_text)
    end
    local files = Epub.build(bundle, {
        cover = cover,
        saved = date_text,
        series = "Wikivoyage",
        title = book_title,
        basics = {
            title = _("How to read this book"),
            intro = T(N_("This book is a copy of the %1 Wikivoyage page for %2 as it was on %3. It works without internet. Links:",
                "This book is a copy of the %1 Wikivoyage pages for %2 as they were on %3. It works without internet. Links:", #bundle.pages),
                language_name(lang), root.title, date_text),
            items = {
                _("Underlined text: a page in this book. Tap it to jump there."),
                _("Dashed underline: a page on the internet. Needs an internet connection."),
            },
        },
        description = description,
        about = {
            title = _("About this book"),
            text = T(_("This book was downloaded on %1 from the %2 Wikivoyage and assembled by the Wikivoyage plugin for KOReader%3. It contains %4 as they were when saved. Wikivoyage changes constantly, so check the online pages for current opening hours, prices and safety information."),
                date_text, language_name(lang), plugin_version() and (" " .. plugin_version()) or "", pages_text),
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
    progress:advance(BUILD)
    progress:setLabel(_("Done"))

    local n_failed_images = 0
    for _k in pairs(failed_images) do n_failed_images = n_failed_images + 1 end
    n_failed_images = n_failed_images - n_left_out
    local reason_list = {}
    for r in pairs(reasons) do reason_list[#reason_list + 1] = r end
    table.sort(reason_list)
    return path, {
        pages = #bundle.pages,
        failed_pages = failed_pages,
        images = n_images - n_failed_images - n_left_out,
        failed_images = n_failed_images,
        left_out_images = n_left_out,
        nested_pages = nested_added,
        reasons = reason_list,
        cache = cache,
    }
end

return Download
