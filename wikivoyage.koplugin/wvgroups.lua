-- Which linked pages go into which group of a book, and what the groups are called. Pure, no KOReader dependencies (the
-- texts go through wvgettext, which falls back to English without KOReader).
--
-- A group is { kind =, label =, desc =, on_cover =, titles = { ... } }. The kinds, in the order of the book:
--   parts    the districts / places / regions / countries filed under the page
--   around   the destinations of its "Go next" section
--   region   the other articles of its parent region ("More in X")
--   parents  the pages above it (region, country)
--   topics   travel topics linked from it (practical advice: Pickpockets, Tipping)
--   reading  background linked from it (itineraries, themes: Via Baltica, UNESCO World Heritage List)
--   phrasebook  the phrasebooks of its country (Polish phrasebook for Kraków)
--   related  every other linked article
--   nested   the parts of a part (added during the download, see Groups.nested)

local Html = require("wvhtml")
local _ = require("wvgettext")
local T = _.template
local N_ = _.ngettext

local Groups = {}

-- What kind of page is this? From the categories of the English Wikivoyage ("City articles", "Region articles", ...): the
-- page's own on the English edition, the English article's (page.en_categories) on the others; nil for pages without such
-- a category (or without an English article).
local KIND_CATEGORIES = { -- in priority order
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

function Groups.kind(page)
    local names = {}
    for _i, category in ipairs(page.en_categories or page.categories or {}) do names[#names + 1] = category:lower() end
    for _i, entry in ipairs(KIND_CATEGORIES) do
        for _j, name in ipairs(names) do
            if name:find(entry[1], 1, true) then return entry[2] end
        end
    end
end

-- The kind of page as a word (the first line of groups on the cover: "City · Districts · Go next"), or nil.
function Groups.kind_label(kind)
    local labels = {
        city = _("City"), region = _("Region"), country = _("Country"), continent = _("Continent"),
        district = _("District"), topic = _("Travel topic"),
    }
    return labels[kind or ""]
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

-- The titles of each kind of group (see the top of the file), each in document order and in only one group. A title that
-- is a redirect to a page already taken is not taken again (Kraków links "Auschwitz", the region lists
-- "Auschwitz-Birkenau"), and a link back to the page itself is left out.
-- Uses what Download.fetch_page added to the page: linked, children, redirects_to, region, ancestors, topics, reading,
-- phrasebooks. Returns { parts =, around =, region =, parents =, topics =, reading =, phrasebook =, related = (lists of
-- titles), region_title = }.
function Groups.candidates(page, lang)
    local prefix = page.title .. "/"
    local linked = page.linked or Html.linked_titles(page.html, page.articles, page.title)
    local leads_to = page.redirects_to or {}
    local taken = { [page.title] = true }
    local function free(title) return not taken[title] and not taken[leads_to[title] or title] end
    local c = { parts = {}, around = {}, region = {}, parents = {}, topics = {}, reading = {}, phrasebook = {}, related = {} }
    local function take(kind, title)
        taken[title] = true
        taken[leads_to[title] or title] = true
        local list = c[kind]
        list[#list + 1] = title
    end
    local child = {}
    for _i, title in ipairs(page.children or {}) do child[title] = true end
    for _i, title in ipairs(linked) do
        -- the parts: its subpages ("Frankfurt/Altstadt") and the articles filed under it in the guide hierarchy (the
        -- districts of Riga are "Vecrīga", "Riga Centrs", ...)
        if (title:sub(1, #prefix) == prefix or child[title]) and free(title) then take("parts", title) end
    end
    for _i, title in ipairs(Html.section_links(page.html, GO_NEXT[lang] or {}, page.articles, page.title)) do
        if free(title) then take("around", title) end
    end
    if page.region then
        c.region_title = page.region.title
        for _i, title in ipairs(page.region.members) do
            if free(title) and title ~= page.region.title and title:sub(1, #prefix) ~= prefix then take("region", title) end
        end
    end
    local topic_set, reading_set = {}, {}
    for _i, title in ipairs(page.topics or {}) do topic_set[title] = true end
    for _i, title in ipairs(page.reading or {}) do reading_set[title] = true end
    for _i, title in ipairs(linked) do
        if free(title) then
            if topic_set[title] then
                take("topics", title)
            elseif reading_set[title] then
                take("reading", title)
            end
        end
    end
    for _i, title in ipairs(page.ancestors or {}) do
        if free(title) then take("parents", title) end
    end
    for _i, title in ipairs(page.phrasebooks or {}) do
        if free(title) then take("phrasebook", title) end
    end
    for _i, title in ipairs(linked) do
        if free(title) then take("related", title) end
    end
    return c
end

-- The name of the group of the parts (on the cover) and its short description, by kind of page: a city has districts, a
-- region places, a country regions, a continent countries. Without a kind: subpages ("Berlin/Mitte") are districts,
-- anything else is just "parts".
function Groups.parts_label(kind, title, parts)
    if kind == nil then
        local prefix = title .. "/"
        for _i, part in ipairs(parts) do
            if part:sub(1, #prefix) == prefix then
                kind = "city"
                break
            end
        end
    end
    if kind == "city" then return _("Districts"), _("districts") end
    if kind == "region" then return _("Places"), _("places") end
    if kind == "country" then return _("Regions"), _("regions") end
    if kind == "continent" then return _("Countries"), _("countries") end
    return T(_("Parts of %1"), title), _("districts and parts")
end

-- Label, description and place on the cover of each kind of group (the destinations are on the cover, the background not).
local DEFS = {
    { kind = "parts", on_cover = true },
    { kind = "around", on_cover = true, label = function() return _("Go next") end, desc = function() return _("places to go next") end },
    {
        kind = "region", on_cover = true,
        label = function(c) return T(_("More in %1"), c.region_title or "") end,
        desc = function(c) return T(_("other places in %1"), c.region_title or "") end,
    },
    { kind = "parents", on_cover = false, label = function() return _("Parent regions") end, desc = function() return _("parent regions") end },
    { kind = "topics", on_cover = false, label = function() return _("Travel topics") end, desc = function() return _("travel topics") end },
    { kind = "reading", on_cover = false, label = function() return _("Further reading") end, desc = function() return _("further reading") end },
    {
        kind = "phrasebook", on_cover = false,
        label = function(c) return N_("Phrasebook", "Phrasebooks", #c.phrasebook) end,
        desc = function(c) return N_("phrasebook", "phrasebooks", #c.phrasebook) end,
    },
    { kind = "related", on_cover = false, label = function() return _("Related pages") end, desc = function() return _("related pages") end },
}

-- The groups of a page (only the ones with titles, in book order) and { kind = kind of page, region_title = }.
function Groups.build(page, lang)
    local c = Groups.candidates(page, lang)
    local kind = Groups.kind(page)
    local groups = {}
    for _i, def in ipairs(DEFS) do
        local titles = c[def.kind]
        if #titles > 0 then
            local label, desc
            if def.kind == "parts" then
                label, desc = Groups.parts_label(kind, page.title, titles)
            else
                label, desc = def.label(c), def.desc(c)
            end
            groups[#groups + 1] = { kind = def.kind, label = label, desc = desc, on_cover = def.on_cover, titles = titles }
        end
    end
    return groups, { kind = kind, region_title = c.region_title }
end

-- The group of the parts of one part (Manhattan under New York City): in the book and its contents, not on the cover.
function Groups.nested(parent_title, titles)
    return { kind = "nested", label = T(_("Parts of %1"), parent_title), on_cover = false, titles = titles or {} }
end

-- Which groups make the "recommended" (most complete useful) book for a kind of page: a city with everything around it,
-- a region with its cities, a country with its regions; the parent regions (not continents) of a city, region or district;
-- the travel topics linked from any page; the phrasebooks of the country; a topic on its own.
local RECOMMENDED = {
    city = { parts = true, around = true, region = true, parents = true, topics = true, reading = true, phrasebook = true },
    region = { parts = true, parents = true, topics = true, reading = true, phrasebook = true },
    country = { parts = true, topics = true, reading = true, phrasebook = true },
    continent = { topics = true, reading = true },
    district = { parents = true, topics = true, reading = true, phrasebook = true },
    topic = {},
}

-- kind may be nil (unknown): treated like a city, the safe choice when nothing is known.
function Groups.recommended(kind, groups)
    return Groups.of_kinds(groups, RECOMMENDED[kind or "city"] or RECOMMENDED.city)
end

-- The groups whose kind is in the set, in order.
function Groups.of_kinds(groups, kinds)
    local out = {}
    for _i, g in ipairs(groups) do
        if kinds[g.kind] then out[#out + 1] = g end
    end
    return out
end

-- A copy of a group with other titles.
function Groups.with_titles(g, titles)
    return { kind = g.kind, label = g.label, desc = g.desc, on_cover = g.on_cover, titles = titles }
end

-- All titles of the groups, in order.
function Groups.titles(groups)
    local list = {}
    for _i, g in ipairs(groups) do
        for _j, t in ipairs(g.titles) do list[#list + 1] = t end
    end
    return list
end

-- The groups restricted to the titles in the set `keep` (empty groups dropped).
function Groups.restrict(groups, keep)
    local out = {}
    for _i, g in ipairs(groups) do
        local titles = {}
        for _j, t in ipairs(g.titles) do
            if keep[t] then titles[#titles + 1] = t end
        end
        if #titles > 0 then out[#out + 1] = Groups.with_titles(g, titles) end
    end
    return out
end

-- The first `limit` titles of the groups, in order.
function Groups.cut(groups, limit)
    local out, left = {}, limit
    for _i, g in ipairs(groups) do
        if left <= 0 then break end
        local titles = {}
        for i = 1, math.min(left, #g.titles) do titles[i] = g.titles[i] end
        left = left - #titles
        out[#out + 1] = Groups.with_titles(g, titles)
    end
    return out
end

return Groups
