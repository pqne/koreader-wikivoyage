-- HTTP access for the Wikivoyage plugin (KOReader runtime). The functions block; call them
-- inside Trapper:dismissableRunInSubprocess so the user can cancel.

local Api = require("wvapi")
local Html = require("wvhtml")
local ffiutil = require("ffi/util")
local logger = require("logger")

local Net = {}

function Net.get(url, timeout, maxtime)
    local http = require("socket.http")
    local socket = require("socket")
    local socketutil = require("socketutil")

    socketutil:set_timeout(timeout or 15, maxtime or 60)
    local code, headers, status, content
    for attempt = 1, 3 do
        local sink = {}
        local request = {
            url = url,
            method = "GET",
            sink = socketutil.table_sink(sink),
            headers = { referer = "https://www.wikivoyage.org/" },
        }
        code, headers, status = socket.skip(1, http.request(request))
        content = table.concat(sink)
        if (code == 429 or code == 503) and attempt < 3 then
            local retry_after = math.min(tonumber(headers and headers["retry-after"]) or (3 * attempt), 30)
            logger.warn("wikivoyage: HTTP", code, "retrying after", retry_after, "s")
            ffiutil.sleep(retry_after)
        else
            break
        end
    end
    socketutil:reset_timeout()

    if code == socketutil.TIMEOUT_CODE or code == socketutil.SSL_HANDSHAKE_CODE or code == socketutil.SINK_TIMEOUT_CODE then
        return false, "timeout"
    end
    if headers == nil then
        logger.warn("wikivoyage: no HTTP headers:", status or code or "network unreachable")
        return false, "network or server unavailable"
    end
    if not code or code < 200 or code > 299 then
        logger.warn("wikivoyage: HTTP status", status or code, url)
        if code == 429 then return false, "rate limit (HTTP 429)" end
        return false, "server error " .. tostring(code)
    end
    if headers["content-length"] and #content ~= tonumber(headers["content-length"]) then
        return false, "incomplete download"
    end
    return true, content
end

local function get_json(url)
    local ok, body = Net.get(url, 15, 60)
    if not ok then return nil, body end
    local JSON = require("json")
    local decoded_ok, t = pcall(JSON.decode, body)
    if not decoded_ok or type(t) ~= "table" then return nil, "Response is not valid JSON" end
    return t
end

-- Calls each(response) for every batch of up to 50 titles (the most the API takes per request); failed batches are skipped.
local function batched(titles, url_for, each)
    for first = 1, #titles, 50 do
        local batch = {}
        for i = first, math.min(first + 49, #titles) do batch[#batch + 1] = titles[i] end
        local t = get_json(url_for(batch))
        if t then each(t) end
    end
end

-- Returns the parsed page (see wvapi.parse_page) or nil, error message.
function Net.fetch_page(lang, title)
    local t, err = get_json(Api.page_url(lang, title))
    if not t then return nil, err end
    return Api.parse_page(t)
end

-- { title = region, members = titles of the articles filed under it } or nil.
function Net.fetch_region(lang, title)
    local m = get_json(Api.members_url(lang, title))
    if not m then return nil end
    local members = Api.parse_members(m)
    if #members == 0 then return nil end
    return { title = title, members = members }
end

-- { English title = its categories } (on the English Wikivoyage).
function Net.fetch_english_categories(en_titles)
    local categories = {}
    batched(en_titles, function(batch) return Api.categories_url("en", batch) end, function(t)
        for title, list in pairs(Api.parse_categories(t)) do categories[title] = list end
    end)
    return categories
end

local function has_category(list, name)
    for _, c in ipairs(list or {}) do
        if c:lower():find(name, 1, true) then return true end
    end
    return false
end

-- The pages above this one in the guide hierarchy, starting at its parent id. Returns the titles nearest first (region,
-- country; the walk ends at the country: the super-regions above it, "Central Europe", and continents are too big to be
-- background for a trip) and the title of the parent itself (also when it is a continent: the region of "More in").
-- Countries and continents are recognised by the English Wikivoyage's categories (for other editions through the English
-- titles of the pages).
function Net.fetch_ancestors(lang, parent_id)
    local chain, seen = {}, {}
    local id = parent_id
    for _ = 1, 4 do
        if not id or seen[id] then break end
        seen[id] = true
        local t = get_json(Api.ancestor_url(lang, id))
        local a = t and Api.parse_ancestor(t)
        if not a then break end
        chain[#chain + 1] = a
        if a.continent or a.country then break end
        id = a.parent_id
    end
    if lang ~= "en" then
        local en = {}
        for _, a in ipairs(chain) do
            if a.en_title then en[#en + 1] = a.en_title end
        end
        local categories = Net.fetch_english_categories(en)
        for _, a in ipairs(chain) do
            local list = a.en_title and categories[a.en_title]
            a.continent = has_category(list, "continent articles")
            a.country = has_category(list, "country articles")
        end
    end
    local list = {}
    for _, a in ipairs(chain) do
        if a.continent then break end
        list[#list + 1] = a.title
        if a.country then break end
    end
    local country
    for _, a in ipairs(chain) do
        if a.country then country = { title = a.title, en_title = lang == "en" and a.title or a.en_title } end
    end
    return list, chain[1] and chain[1].title, country
end

-- The phrasebooks of a country, in the order its "Talk" section names them (the main language first), at most three,
-- as titles of this edition. Read from the English country page (the other editions name the section and the phrasebooks
-- differently); en_title: the country on the English Wikivoyage.
function Net.fetch_phrasebooks(lang, en_title)
    if not en_title then return {} end
    local s = get_json(Api.sections_url("en", en_title))
    local index = s and Api.parse_section_index(s, { Talk = true })
    if not index then return {} end
    local t = get_json(Api.section_url("en", en_title, index))
    local section = t and Api.parse_page(t)
    if not section then return {} end
    local books = {}
    for _, title in ipairs(Html.linked_titles(section.html, section.articles)) do
        if title:find(" phrasebook$") then books[#books + 1] = title end
        if #books == 3 then break end
    end
    if lang == "en" or #books == 0 then return books end
    local in_lang = {}
    local m = get_json(Api.langlinks_url("en", books, lang))
    if m then in_lang = Api.parse_en_titles(m) end
    local list = {}
    for _, title in ipairs(books) do
        if in_lang[title] then list[#list + 1] = in_lang[title] end
    end
    return list
end

-- Bytes of a photo of the page for the cover, or nil: the page image if it is a photo (not a map), else the first photo
-- of the page (html is the page's own text).
function Net.fetch_lead_image(lang, title, html)
    local t = get_json(Api.lead_url(lang, title, 800))
    local url = t and Api.parse_lead(t)
    if url and Html.is_photo_name(url) then
        local data = Net.fetch_image(url)
        if data then return data end
    end
    local candidates = html and Html.photo_candidates(html, lang) or {}
    for i = 1, math.min(3, #candidates) do
        local data = Net.fetch_image(Html.thumb_url(candidates[i].url, 960))
        if data then return data end
    end
    return nil
end

-- Titles (in the order of the page) of the linked articles that are filed under this page in the guide hierarchy, and
-- { [linked title] = page it redirects to }. linked: the page's linked articles (computed when not given).
function Net.fetch_children(lang, page, linked)
    if not page.pageid then return nil end
    linked = linked or Html.linked_titles(page.html, page.articles, page.title)
    local children, redirects = {}, {}
    batched(linked, function(batch) return Api.children_url(lang, batch) end, function(t)
        for title in pairs(Api.parse_children(t, page.pageid)) do children[title] = true end
        for from, to in pairs(Api.parse_redirects(t)) do redirects[from] = to end
    end)
    local list = {}
    for _, title in ipairs(linked) do
        if children[title] or children[redirects[title] or title] then list[#list + 1] = title end
    end
    return list, redirects
end

-- Travel topics and itineraries among the linked articles, in the order of the page: practical advice ("tips") and
-- background to read ("reading", see Api.topic_kind). The English Wikivoyage's categories decide; other editions ask for
-- the English titles of their links first.
function Net.fetch_topics(lang, page, linked)
    linked = linked or Html.linked_titles(page.html, page.articles, page.title)
    local en_of = {}
    if lang == "en" then
        for _, title in ipairs(linked) do en_of[title] = title end
    else
        batched(linked, function(batch) return Api.en_titles_url(lang, batch) end, function(t)
            for title, en in pairs(Api.parse_en_titles(t)) do en_of[title] = en end
        end)
    end
    local en_titles = {}
    for _, title in ipairs(linked) do
        if en_of[title] then en_titles[#en_titles + 1] = en_of[title] end
    end
    local topics = {}
    batched(en_titles, function(batch) return Api.topics_url("en", batch) end, function(t)
        for title in pairs(Api.parse_topics(t)) do topics[title] = true end
    end)
    local found = {}
    for _, title in ipairs(en_titles) do
        if topics[title] then found[#found + 1] = title end
    end
    local categories = Net.fetch_english_categories(found)
    local kind_of = {}
    for _, en in ipairs(found) do kind_of[en] = Api.topic_kind(categories[en]) end
    local tips, reading = {}, {}
    for _, title in ipairs(linked) do
        local kind = en_of[title] and kind_of[en_of[title]]
        if kind == "reading" then reading[#reading + 1] = title elseif kind == "tips" then tips[#tips + 1] = title end
    end
    return tips, reading
end

-- { revision id = time ("2026-12-30T14:02:11Z") } of these revisions.
function Net.fetch_revision_times(lang, revids)
    local times = {}
    batched(revids, function(batch) return Api.revisions_url(lang, batch) end, function(t)
        for id, time in pairs(Api.parse_revision_times(t)) do times[id] = time end
    end)
    return times
end

-- The current revision of these pages: { page title = revision id } and { asked title = page it redirects to }.
function Net.fetch_current_revisions(lang, titles)
    local current, leads_to = {}, {}
    batched(titles, function(batch) return Api.current_revisions_url(lang, batch) end, function(t)
        for title, revid in pairs(Api.parse_current_revisions(t)) do current[title] = revid end
        for from, to in pairs(Api.parse_redirects(t)) do leads_to[from] = to end
    end)
    return current, leads_to
end

-- { [title] = page it redirects to } for these titles.
function Net.fetch_redirects(lang, titles)
    local map = {}
    batched(titles, function(batch) return Api.redirects_url(lang, batch) end, function(t)
        for from, to in pairs(Api.parse_redirects(t)) do map[from] = to end
    end)
    return map
end

function Net.search(lang, text)
    local t, err = get_json(Api.search_url(lang, text))
    if not t then return nil, err end
    return Api.parse_search(t)
end

-- Returns the image bytes, or nil and the reason.
function Net.fetch_image(url)
    local ok, body = Net.get(url, 15, 60)
    if ok then return body end
    return nil, body
end

return Net
