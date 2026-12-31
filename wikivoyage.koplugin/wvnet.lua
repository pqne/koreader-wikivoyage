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

-- Bytes of the lead image of a page (for the cover) or nil.
function Net.fetch_lead_image(lang, title)
    local t = get_json(Api.lead_url(lang, title, 800))
    local url = t and Api.parse_lead(t)
    if not url then return nil end
    return Net.fetch_image(url)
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
