-- HTTP access for the Wikivoyage plugin (KOReader runtime). The functions block; call them
-- inside Trapper:dismissableRunInSubprocess so the user can cancel.

local Api = require("wvapi")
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
            headers = { referer = "https://en.wikivoyage.org/" },
        }
        code, headers, status = socket.skip(1, http.request(request))
        content = table.concat(sink)
        if (code == 429 or code == 503) and attempt < 3 then
            local retry_after = math.min(tonumber(headers and headers["retry-after"]) or (3 * attempt), 30)
            logger.warn("wikivoyage: HTTP 429, retrying after", retry_after, "s")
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

-- Returns the parsed page (see wvapi.parse_page) or nil, error message.
function Net.fetch_page(lang, title)
    local t, err = get_json(Api.page_url(lang, title))
    if not t then return nil, err end
    return Api.parse_page(t)
end

-- { title = parent region, members = titles of the articles filed under it } or nil.
function Net.fetch_region(lang, parent_id)
    local t = get_json(Api.parent_url(lang, parent_id))
    local title = t and Api.parse_parent_title(t)
    if not title then return nil end
    local m = get_json(Api.members_url(lang, title))
    if not m then return nil end
    local members = Api.parse_members(m)
    if #members == 0 then return nil end
    return { title = title, members = members }
end

-- Titles of the pages above this one in the guide hierarchy, nearest first (region, country), starting at its parent id;
-- the walk ends at the country (the super-regions above it, "Central Europe", and continents are too big to be background
-- for a trip).
function Net.fetch_ancestors(lang, parent_id)
    local list, seen = {}, {}
    local id = parent_id
    for _ = 1, 4 do
        if not id or seen[id] then break end
        seen[id] = true
        local t = get_json(Api.ancestor_url(lang, id))
        local a = t and Api.parse_ancestor(t)
        if not a or a.continent then break end
        list[#list + 1] = a.title
        if a.country then break end
        id = a.parent_id
    end
    return list
end

-- Bytes of a photo of the page for the cover, or nil: the page image if it is a photo (not a map), else the first photo
-- of the page (html is the page's own text).
function Net.fetch_lead_image(lang, title, html)
    local Html = require("wvhtml")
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

-- Titles (in the order of the page) of the linked articles that are filed under this page in the guide hierarchy.
function Net.fetch_children(lang, page)
    local Html = require("wvhtml")
    if not page.pageid then return nil end
    local linked = Html.linked_titles(page.html, page.articles, page.title)
    local children, redirects = {}, {}
    for first = 1, #linked, 50 do
        local batch = {}
        for i = first, math.min(first + 49, #linked) do batch[#batch + 1] = linked[i] end
        local t = get_json(Api.children_url(lang, batch))
        if t then
            for title in pairs(Api.parse_children(t, page.pageid)) do children[title] = true end
            for from, to in pairs(Api.parse_redirects(t)) do redirects[from] = to end
        end
    end
    local list = {}
    for _, title in ipairs(linked) do
        if children[title] or children[redirects[title] or title] then list[#list + 1] = title end
    end
    return list, redirects
end

-- Travel topics and itineraries among the linked articles, in the order of the page: practical advice ("tips") and
-- background to read ("reading", see Api.topic_kind).
function Net.fetch_topics(lang, page)
    local Html = require("wvhtml")
    local linked = Html.linked_titles(page.html, page.articles, page.title)
    local topics = {}
    for first = 1, #linked, 50 do
        local batch = {}
        for i = first, math.min(first + 49, #linked) do batch[#batch + 1] = linked[i] end
        local t = get_json(Api.topics_url(lang, batch))
        if t then
            for title in pairs(Api.parse_topics(t)) do topics[title] = true end
        end
    end
    local found = {}
    for _, title in ipairs(linked) do
        if topics[title] then found[#found + 1] = title end
    end
    local tips, reading = {}, {}
    local categories = {}
    for first = 1, #found, 50 do
        local batch = {}
        for i = first, math.min(first + 49, #found) do batch[#batch + 1] = found[i] end
        local t = get_json(Api.categories_url(lang, batch))
        if t then
            for title, list in pairs(Api.parse_categories(t)) do categories[title] = list end
        end
    end
    for _, title in ipairs(found) do
        if Api.topic_kind(categories[title]) == "reading" then reading[#reading + 1] = title else tips[#tips + 1] = title end
    end
    return tips, reading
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
