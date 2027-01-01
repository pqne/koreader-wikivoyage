-- MediaWiki API URLs and response parsing for Wikivoyage. Pure, no KOReader dependencies.
-- Parsed results contain only plain strings/numbers/booleans/tables, so they survive
-- Trapper's subprocess serialization (decoded JSON "null" values may be functions).

local Html = require("wvhtml")

local Api = {}

local function urlencode(s)
    return (tostring(s):gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

-- The pages of a query response (a table keyed by page id), or nil.
local function query_pages(t)
    local pages = type(t) == "table" and type(t.query) == "table" and t.query.pages
    if type(pages) == "table" then return pages end
end

-- The message of an API error response ("missingtitle: The page you specified doesn't exist."), or nil.
local function api_error(t)
    if type(t) ~= "table" then return "Unexpected response" end
    if type(t.error) == "table" then return tostring(t.error.info or t.error.code or "API error") end
end

function Api.build_url(lang, params)
    local parts = {}
    for _, kv in ipairs(params) do
        parts[#parts + 1] = urlencode(kv[1]) .. "=" .. urlencode(kv[2])
    end
    return string.format("https://%s.wikivoyage.org/w/api.php?%s", lang, table.concat(parts, "&"))
end

function Api.page_url(lang, title)
    return Api.build_url(lang, {
        { "action", "parse" },
        { "format", "json" },
        { "redirects", "1" },
        { "prop", "text|revid|links|properties|categories|langlinks" },
        { "disablelimitreport", "1" },
        { "disableeditsection", "1" },
        { "page", title },
    })
end

-- The sections of a page (to find one by its heading).
function Api.sections_url(lang, title)
    return Api.build_url(lang, {
        { "action", "parse" },
        { "format", "json" },
        { "redirects", "1" },
        { "prop", "sections" },
        { "page", title },
    })
end

-- The number of the first top-level section whose heading id is in the set (for Api.section_url), or nil.
function Api.parse_section_index(t, anchors)
    local sections = type(t) == "table" and type(t.parse) == "table" and t.parse.sections
    for _, sec in ipairs(type(sections) == "table" and sections or {}) do
        if type(sec) == "table" and anchors[sec.anchor] and tonumber(sec.toclevel) == 1 then return tonumber(sec.index) end
    end
end

-- One section of a page, with its links (parsed like a page by Api.parse_page).
function Api.section_url(lang, title, index)
    return Api.build_url(lang, {
        { "action", "parse" },
        { "format", "json" },
        { "redirects", "1" },
        { "prop", "text|links" },
        { "disablelimitreport", "1" },
        { "disableeditsection", "1" },
        { "section", tostring(index) },
        { "page", title },
    })
end

-- The titles of these articles in another edition (language links to `to`).
function Api.langlinks_url(lang, titles, to)
    return Api.build_url(lang, {
        { "action", "query" },
        { "format", "json" },
        { "prop", "langlinks" },
        { "lllang", to },
        { "lllimit", "500" },
        { "titles", table.concat(titles, "|") },
    })
end

-- Title, parent id and whether it is a continent or a country, for the page with this id (to walk up the guide hierarchy).
function Api.ancestor_url(lang, pageid)
    return Api.build_url(lang, {
        { "action", "query" },
        { "format", "json" },
        { "pageids", tostring(pageid) },
        { "prop", "pageprops|categories|langlinks" },
        { "ppprop", "geocrumb-is-in" },
        { "clcategories", "Category:Continent articles|Category:Country articles" },
        { "lllang", "en" },
    })
end

function Api.parse_ancestor(t)
    local pages = query_pages(t)
    if not pages then return nil end
    for _, p in pairs(pages) do
        if type(p) == "table" and type(p.title) == "string" then
            local up = type(p.pageprops) == "table" and tonumber(p.pageprops["geocrumb-is-in"]) or nil
            local a = { title = Html.normalize_title(p.title), parent_id = up, continent = false, country = false }
            for _i, l in ipairs(type(p.langlinks) == "table" and p.langlinks or {}) do
                if type(l) == "table" and l.lang == "en" and type(l["*"]) == "string" then a.en_title = Html.normalize_title(l["*"]) end
            end
            for _i, c in ipairs(type(p.categories) == "table" and p.categories or {}) do
                local name = type(c) == "table" and type(c.title) == "string" and c.title:lower() or ""
                if name:find("continent articles", 1, true) then a.continent = true end
                if name:find("country articles", 1, true) then a.country = true end
            end
            return a
        end
    end
end

-- Articles filed directly under the category named like the parent region.
function Api.members_url(lang, category_title)
    return Api.build_url(lang, {
        { "action", "query" },
        { "format", "json" },
        { "list", "categorymembers" },
        { "cmtitle", "Category:" .. category_title },
        { "cmnamespace", "0" },
        { "cmtype", "page" },
        { "cmlimit", "200" },
    })
end

function Api.parse_members(t)
    local list = {}
    local members = type(t) == "table" and type(t.query) == "table" and t.query.categorymembers
    if type(members) == "table" then
        for _, m in ipairs(members) do
            if type(m) == "table" and type(m.title) == "string" then list[#list + 1] = Html.normalize_title(m.title) end
        end
    end
    return list
end

-- Thumbnail of the page's lead image (the "page image"), as used for the cover.
function Api.lead_url(lang, title, width)
    return Api.build_url(lang, {
        { "action", "query" },
        { "format", "json" },
        { "redirects", "1" },
        { "prop", "pageimages" },
        { "piprop", "thumbnail" },
        { "pithumbsize", tostring(width or 800) },
        { "titles", title },
    })
end

function Api.parse_lead(t)
    local pages = query_pages(t)
    if not pages then return nil end
    for _, p in pairs(pages) do
        if type(p) == "table" and type(p.thumbnail) == "table" and type(p.thumbnail.source) == "string" then
            return p.thumbnail.source
        end
    end
end

-- Which of these articles are filed directly under another page (their "geocrumb-is-in" property is that page's id)?
-- Districts are not always subpages: Riga's are "Vecrīga", "Riga Centrs", ...
function Api.children_url(lang, titles)
    return Api.build_url(lang, {
        { "action", "query" },
        { "format", "json" },
        { "prop", "pageprops" },
        { "ppprop", "geocrumb-is-in" },
        { "redirects", "1" },
        { "titles", table.concat(titles, "|") },
    })
end

-- Where these titles lead (the answer has "normalized" and "redirects", see Api.parse_redirects).
function Api.redirects_url(lang, titles)
    return Api.build_url(lang, {
        { "action", "query" },
        { "format", "json" },
        { "redirects", "1" },
        { "titles", table.concat(titles, "|") },
    })
end

-- { [title as asked] = title it leads to } for the titles of the response that are redirects (the page "Auschwitz" is
-- "Auschwitz-Birkenau"): two titles of one book that lead to the same page would be one page.
function Api.parse_redirects(t)
    local map = {}
    local q = type(t) == "table" and type(t.query) == "table" and t.query or {}
    local step = {}
    for _, list in ipairs({ type(q.normalized) == "table" and q.normalized or {}, type(q.redirects) == "table" and q.redirects or {} }) do
        for _i, r in ipairs(list) do
            if type(r) == "table" and type(r.from) == "string" and type(r.to) == "string" then
                step[#step + 1] = { Html.normalize_title(r.from), Html.normalize_title(r.to) }
            end
        end
    end
    for _, e in ipairs(step) do map[e[1]] = e[2] end
    -- follow a title through normalisation and redirect
    local resolved = {}
    for from in pairs(map) do
        local to, guard = map[from], 0
        while map[to] and guard < 5 do to, guard = map[to], guard + 1 end
        if to ~= from then resolved[from] = to end
    end
    return resolved
end

-- Titles from the response whose parent is parent_id, as a set.
function Api.parse_children(t, parent_id)
    local set = {}
    local pages = query_pages(t)
    if not pages then return set end
    for _, p in pairs(pages) do
        if type(p) == "table" and type(p.title) == "string" and type(p.pageprops) == "table" then
            if tonumber(p.pageprops["geocrumb-is-in"]) == tonumber(parent_id) then
                set[Html.normalize_title(p.title)] = true
            end
        end
    end
    return set
end

-- Which of these articles are travel topics or itineraries (English Wikivoyage categories: ask the English edition, with
-- the English titles, see Net.fetch_topics)?
function Api.topics_url(lang, titles)
    return Api.build_url(lang, {
        { "action", "query" },
        { "format", "json" },
        { "prop", "categories" },
        { "clcategories", "Category:Topic articles|Category:Itinerary articles" },
        { "cllimit", "500" },
        { "titles", table.concat(titles, "|") },
    })
end

-- Titles from the response that have at least one of the requested categories, as a set.
function Api.parse_topics(t)
    local set = {}
    local pages = query_pages(t)
    if not pages then return set end
    for _, p in pairs(pages) do
        if type(p) == "table" and type(p.title) == "string" and type(p.categories) == "table" and #p.categories > 0 then
            set[Html.normalize_title(p.title)] = true
        end
    end
    return set
end

-- The time of these revisions (the revision ids of the pages of a book).
function Api.revisions_url(lang, revids)
    local ids = {}
    for i, id in ipairs(revids) do ids[i] = tostring(id) end
    return Api.build_url(lang, {
        { "action", "query" },
        { "format", "json" },
        { "prop", "revisions" },
        { "rvprop", "ids|timestamp" },
        { "revids", table.concat(ids, "|") },
    })
end

-- The current revision of these pages (for a refresh: which pages of a book changed).
function Api.current_revisions_url(lang, titles)
    return Api.build_url(lang, {
        { "action", "query" },
        { "format", "json" },
        { "redirects", "1" },
        { "prop", "revisions" },
        { "rvprop", "ids" },
        { "titles", table.concat(titles, "|") },
    })
end

-- { page title = current revision id } of the response.
function Api.parse_current_revisions(t)
    local current = {}
    for _, p in pairs(query_pages(t) or {}) do
        local r = type(p) == "table" and type(p.title) == "string" and type(p.revisions) == "table" and p.revisions[1]
        if type(r) == "table" and tonumber(r.revid) then current[Html.normalize_title(p.title)] = tonumber(r.revid) end
    end
    return current
end

-- { revision id = time ("2026-12-30T14:02:11Z") } of the response.
function Api.parse_revision_times(t)
    local times = {}
    for _, p in pairs(query_pages(t) or {}) do
        for _i, r in ipairs(type(p) == "table" and type(p.revisions) == "table" and p.revisions or {}) do
            if type(r) == "table" and tonumber(r.revid) and type(r.timestamp) == "string" then times[tonumber(r.revid)] = r.timestamp end
        end
    end
    return times
end

-- The titles of these articles on the English Wikivoyage (language links).
function Api.en_titles_url(lang, titles)
    return Api.build_url(lang, {
        { "action", "query" },
        { "format", "json" },
        { "prop", "langlinks" },
        { "lllang", "en" },
        { "lllimit", "500" },
        { "titles", table.concat(titles, "|") },
    })
end

-- { title = title in the other edition } for the articles of the response that have one (the response of en_titles_url
-- or langlinks_url: one target language).
function Api.parse_en_titles(t)
    local map = {}
    local pages = query_pages(t)
    if not pages then return map end
    for _, p in pairs(pages) do
        if type(p) == "table" and type(p.title) == "string" and type(p.langlinks) == "table" then
            for _i, l in ipairs(p.langlinks) do
                if type(l) == "table" and type(l.lang) == "string" and type(l["*"]) == "string" then
                    map[Html.normalize_title(p.title)] = Html.normalize_title(l["*"])
                end
            end
        end
    end
    return map
end

-- All categories of these articles (to tell the kinds of travel topic apart).
function Api.categories_url(lang, titles)
    return Api.build_url(lang, {
        { "action", "query" },
        { "format", "json" },
        { "prop", "categories" },
        { "cllimit", "500" },
        { "titles", table.concat(titles, "|") },
    })
end

-- { title = { category names (without the namespace) } }
function Api.parse_categories(t)
    local by_title = {}
    local pages = query_pages(t)
    if not pages then return by_title end
    for _, p in pairs(pages) do
        if type(p) == "table" and type(p.title) == "string" then
            local list = {}
            for _i, c in ipairs(type(p.categories) == "table" and p.categories or {}) do
                if type(c) == "table" and type(c.title) == "string" then list[#list + 1] = (c.title:gsub("^[^:]*:", "")) end
            end
            by_title[Html.normalize_title(p.title)] = list
        end
    end
    return by_title
end

-- A travel topic is either practical advice (Pickpockets, Common scams, Tipping) or background to read about the place
-- (history, itineraries such as Via Baltica, themes with map markers): "tips" or "reading". The background articles are
-- recognised by their categories (itineraries, history, wars, heritage, pages with map markers).
local READING_HINTS = { "itinerar", "histor", "map markers", "mapframe", "united nations", "heritage" }

function Api.topic_kind(categories)
    for _, category in ipairs(categories or {}) do
        local name = category:lower()
        for _i, hint in ipairs(READING_HINTS) do
            if name:find(hint, 1, true) then return "reading" end
        end
        if name:find("%f[%a]war%f[%A]") then return "reading" end
    end
    return "tips"
end

function Api.search_url(lang, text)
    return Api.build_url(lang, {
        { "action", "query" },
        { "format", "json" },
        { "list", "search" },
        { "srnamespace", "0" },
        { "srlimit", "30" },
        { "srprop", "snippet" },
        { "srsearch", text },
    })
end

local function plain(s)
    return Html.decode_entities(Html.strip_tags(tostring(s or "")))
end

function Api.parse_page(t)
    local err = api_error(t)
    if err then return nil, err end
    local p = t.parse
    if type(p) ~= "table" then return nil, "Unexpected response" end
    local text = p.text
    if type(text) == "table" then text = text["*"] end
    if type(text) ~= "string" or type(p.title) ~= "string" then return nil, "Page has no content" end

    local page = {
        title = Html.normalize_title(p.title),
        pageid = tonumber(p.pageid),
        revid = tonumber(p.revid),
        html = text,
        articles = {},
        redirects = {},
    }
    page.categories = {}
    if type(p.categories) == "table" then
        for _, c in ipairs(p.categories) do
            if type(c) == "table" and type(c["*"]) == "string" then
                page.categories[#page.categories + 1] = Html.normalize_title(c["*"])
            end
        end
    end
    -- the same article on the English Wikivoyage: its categories tell the kind of page for every edition
    if type(p.langlinks) == "table" then
        for _, l in ipairs(p.langlinks) do
            if type(l) == "table" and l.lang == "en" and type(l["*"]) == "string" then page.en_title = Html.normalize_title(l["*"]) end
        end
    end
    if type(p.properties) == "table" then
        for _, prop in ipairs(p.properties) do
            if type(prop) == "table" and prop.name == "geocrumb-is-in" then
                page.parent_id = tonumber(prop["*"])
            end
        end
    end
    if type(p.links) == "table" then
        for _, l in ipairs(p.links) do
            if type(l) == "table" and l.ns == 0 and l.exists ~= nil and type(l["*"]) == "string" then
                page.articles[Html.normalize_title(l["*"])] = true
            end
        end
    end
    if type(p.redirects) == "table" then
        for _, r in ipairs(p.redirects) do
            if type(r) == "table" and type(r.from) == "string" and type(r.to) == "string" then
                page.redirects[#page.redirects + 1] = { from = Html.normalize_title(r.from), to = Html.normalize_title(r.to) }
            end
        end
    end
    return page
end

function Api.parse_search(t)
    local err = api_error(t)
    if err then return nil, err end
    local list = {}
    local q = type(t.query) == "table" and t.query.search
    if type(q) == "table" then
        for _, r in ipairs(q) do
            if type(r) == "table" and type(r.title) == "string" then
                list[#list + 1] = { title = r.title, snippet = plain(r.snippet) }
            end
        end
    end
    return list
end

return Api
