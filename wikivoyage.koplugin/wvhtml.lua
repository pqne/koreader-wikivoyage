-- Pure string handling for Wikivoyage article HTML (MediaWiki action=parse output).
-- No KOReader dependencies, so it can be tested with a plain LuaJIT.

local Html = {}

local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = "\194\160" }

local function utf8char(cp)
    if cp < 0x80 then
        return string.char(cp)
    elseif cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
    elseif cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
    end
    return string.char(0xF0 + math.floor(cp / 0x40000), 0x80 + math.floor(cp / 0x1000) % 0x40,
        0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
end

function Html.decode_entities(s)
    return (s:gsub("&(#?%w+);", function(e)
        if e:sub(1, 1) == "#" then
            local n
            if e:sub(2, 2) == "x" or e:sub(2, 2) == "X" then
                n = tonumber(e:sub(3), 16)
            else
                n = tonumber(e:sub(2))
            end
            if n and n > 0 and n < 0x110000 then return utf8char(n) end
            return nil
        end
        return ENTITIES[e]
    end))
end

function Html.escape(s)
    s = s:gsub("&", "&amp;")
    s = s:gsub("<", "&lt;")
    s = s:gsub(">", "&gt;")
    return s
end

function Html.escape_attr(s)
    return (Html.escape(s):gsub('"', "&quot;"))
end

function Html.strip_tags(s)
    return (s:gsub("<[^>]*>", ""))
end

local function unescape_percent(s)
    return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

function Html.normalize_title(t)
    t = t:gsub("_", " ")
    t = t:gsub("^%s+", "")
    t = t:gsub("%s+$", "")
    return t
end

-- Percent-escapes what may not stand in the path of a URL (titles with spaces already turned into "_").
local function url_path_escape(s)
    return (s:gsub("[^%w%-_%.~/:%(%),!*;@=+$']", function(c)
        return string.format("%%%02X", c:byte())
    end))
end
Html.url_path_escape = url_path_escape

-- An address from the page ("//upload.wikimedia.org/...", "/wiki/...") as an absolute https URL.
function Html.absolute_url(src, lang)
    src = Html.decode_entities(src)
    if src:sub(1, 2) == "//" then return "https:" .. src end
    if src:sub(1, 1) == "/" then return string.format("https://%s.wikivoyage.org", lang) .. src end
    return src
end

-- Width and height attributes of an <img> tag (numbers, nil if missing).
local function img_size(tag)
    return tonumber(tag:match('%swidth="(%d+)"')), tonumber(tag:match('%sheight="(%d+)"'))
end

-- "/wiki/Frankfurt/Altstadt#Eat" -> "Frankfurt/Altstadt", "Eat". Returns nil for any other kind of href.
function Html.title_from_href(href)
    local path, frag = href:match("^/wiki/([^#]*)#?(.*)$")
    if not path or path == "" then return nil end
    path = path:gsub("%?.*$", "")
    local title = Html.normalize_title(unescape_percent(Html.decode_entities(path)))
    local fragment = unescape_percent(Html.decode_entities(frag))
    return title, fragment
end

function Html.wiki_url(lang, title)
    return string.format("https://%s.wikivoyage.org/wiki/%s", lang, url_path_escape((title:gsub(" ", "_"))))
end

-- "https://en.wikivoyage.org/wiki/Frankfurt/Altstadt#Eat" -> "en", "Frankfurt/Altstadt"
function Html.parse_wiki_url(url)
    local lang, rest = url:match("^https?://([%w%-]+)%.wikivoyage%.org/wiki/([^#?]+)")
    if not lang then return nil end
    local title = Html.normalize_title(unescape_percent(rest))
    if title == "" then return nil end
    return lang, title
end

-- Ordered, de-duplicated titles of the existing articles linked from html.
-- articles = set of titles of existing main-namespace pages (from the API "links" list), or nil if unknown.
function Html.linked_titles(html, articles, self_title)
    local seen, list = {}, {}
    if self_title then seen[self_title] = true end
    for attrs in html:gmatch("<a(%s[^>]*)>") do
        local href = attrs:match('%shref="([^"]*)"')
        if href then
            local title = Html.title_from_href(href)
            if title and not seen[title] then
                local ok
                if articles then ok = articles[title] else ok = not title:find(":", 1, true) end
                if ok then
                    seen[title] = true
                    list[#list + 1] = title
                end
            end
        end
    end
    return list
end

-- The titles of the links that the wiki marks as redirects ("Krakow" for "Kraków": class mw-redirect), in order, each once.
function Html.redirect_links(html)
    local seen, list = {}, {}
    for attrs in html:gmatch("<a(%s[^>]*)>") do
        local class = attrs:match('%sclass="([^"]*)"')
        if class and (" " .. class .. " "):find(" mw-redirect ", 1, true) then
            local href = attrs:match('%shref="([^"]*)"')
            local title = href and Html.title_from_href(href)
            if title and not seen[title] then
                seen[title] = true
                list[#list + 1] = title
            end
        end
    end
    return list
end

-- Linked titles inside the level-2 section whose heading id is in anchors (set), e.g. "Go_next".
function Html.section_links(html, anchors, articles, self_title)
    local best
    for anchor in pairs(anchors) do
        local s = html:find('<h2 id="' .. anchor .. '"', 1, true)
        if s and (not best or s < best) then best = s end
    end
    if not best then return {} end
    local stop = html:find('<h2[%s>]', best + 1)
    return Html.linked_titles(html:sub(best, stop and stop - 1 or #html), articles, self_title)
end

-- Removes every <tag ...>...</tag> element whose attribute string satisfies pred(attrs); handles nesting of the same tag.
local function remove_elements(html, tag, pred)
    local open_pat = "<" .. tag .. "(%s[^>]*)>"
    local tag_pat = "<(/?)" .. tag .. "([%s>/])"
    local out, pos = {}, 1
    while true do
        local s, e, attrs = html:find(open_pat, pos)
        if not s then break end
        if not pred(attrs) then
            out[#out + 1] = html:sub(pos, e)
            pos = e + 1
        else
            out[#out + 1] = html:sub(pos, s - 1)
            local depth, p = 1, e + 1
            if attrs:sub(-1) == "/" then depth = 0 end
            while depth > 0 do
                local ts, te, closing = html:find(tag_pat, p)
                if not ts then
                    p = #html + 1
                    break
                end
                if closing == "/" then depth = depth - 1 else depth = depth + 1 end
                local gt = html:find(">", te, true)
                if not gt then
                    p = #html + 1
                    break
                end
                if html:sub(gt - 1, gt - 1) == "/" and closing ~= "/" then depth = depth - 1 end
                p = gt + 1
            end
            pos = p
        end
    end
    out[#out + 1] = html:sub(pos)
    return table.concat(out)
end
Html._remove_elements = remove_elements

local function has_class(attrs, set)
    local cls = attrs:match('%sclass="([^"]*)"')
    if not cls then return false end
    for tok in cls:gmatch("%S+") do
        if set[tok] then return true end
    end
    return false
end

Html.DISAMBIGUATION = {
    "redirects here", "redirect here", "this article is about", "for other places", "same name", "disambiguation",
    "weitergeleitet", "dieser artikel", "für andere", "begriffsklärung",
    "redirige aquí", "este artículo", "para otros", "desambiguación",
    "redirige ici", "cet article", "pour les autres", "homonymie",
    "przekierowuje", "ten artykuł", "inne znaczenia",
    "rinvia qui", "questo articolo", "per altri", "disambigua",
}

local DROP_CLASSES = {
    ["listing-coordinates"] = true,
    ["listing-sister-icons"] = true,
    ["listing-metadata"] = true,
    ["countryData"] = true,
    ["mw-editsection"] = true,
}

local MAP_CLASSES = { ["mw-kartographer-container"] = true }

local DROP_ATTRS = { "style", "srcset", "loading", "decoding", "role", "itemprop", "itemscope", "itemtype" }

-- The position just after the </table> that closes the <table> starting at s (nil if it is not closed).
local function table_end(html, s)
    local depth, p = 0, s
    while true do
        local ts, te, closing = html:find("<(/?)table[%s>]", p)
        if not ts then return nil end
        if closing == "/" then depth = depth - 1 else depth = depth + 1 end
        local gt = html:find(">", te, true)
        if not gt then return nil end
        p = gt + 1
        if depth == 0 then return p end
    end
end

local function cell_text(s)
    return (Html.decode_entities(s:gsub("<[^>]*>", "")):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- A climate chart (Template:Climate chart) draws its bars with absolutely positioned boxes, which an e-reader lays out as a
-- jumble of numbers. Replaced by a plain table: the months in a row, then the highest and lowest temperature and the
-- precipitation and snow, in the units of the chart (the chart in the other units, folded away on the page, is left out).
local function climate_table(chunk)
    local nested = chunk:find("<table", 2, true)
    if not nested then return "" end
    local heads = {}
    for th in chunk:sub(1, nested):gmatch("<th[^>]*>(.-)</th>") do heads[#heads + 1] = cell_text(th) end
    local chart_end = table_end(chunk, nested)
    local chart = chunk:sub(nested, (chart_end or #chunk + 1) - 1)
    local months = {}
    local month_row = chart:match("<tr>(.-)</tr>") or ""
    for td in month_row:gmatch("<td[^>]*>(.-)</td>") do months[#months + 1] = cell_text(td) end
    local rows = { max = {}, min = {}, rain = {}, snow = {} }
    local n_cols = 0
    for col in chart:gmatch('<td[^>]*>%s*(<div style="width:[^"]*position:relative[^"]*">.-)</div>%s*</td>') do
        n_cols = n_cols + 1
        local reds = {}
        for v in col:gmatch('class="climate%-red"[^>]*>%s*<span[^>]*>([^<]*)</span>') do reds[#reds + 1] = cell_text(v) end
        rows.max[n_cols] = reds[1] or ""
        rows.min[n_cols] = reds[2] or ""
        rows.rain[n_cols] = cell_text(col:match("%-%-climate%-table%-precipitation[^>]*>%s*<span[^>]*>([^<]*)</span>") or "")
        rows.snow[n_cols] = cell_text(col:match("%-%-climate%-table%-snow[^>]*>%s*<span[^>]*>([^<]*)</span>") or "")
    end
    if n_cols == 0 or n_cols ~= #months then return "" end
    local legend = chunk:sub(chart_end and chart_end - 1 or 1)
    local temp_unit = (chart:match('class="climate%-red"[^>]*colspan="12"[^>]*>(.-)</td>') or legend:match('class="climate%-red"[^>]*colspan="12"[^>]*>(.-)</td>') or ""):match("(°%a)") or "°C"
    local precip_legend = chart:match('(<td colspan="12"[^>]*>.-</td>)') or ""
    local precip_unit = cell_text(precip_legend):match("(%S+)$") or "mm"
    local rain_label = cell_text(precip_legend:match("%-%-climate%-table%-precipitation[^>]*>([^<]*)</span>") or "")
    local snow_label = cell_text(precip_legend:match("%-%-climate%-table%-snow[^>]*>([^<]*)</span>") or "")
    if rain_label == "" then rain_label = "mm" end
    local function row(label, values)
        local cells = { "<td>" .. Html.escape(label) .. "</td>" }
        for _, v in ipairs(values) do cells[#cells + 1] = "<td>" .. Html.escape(v) .. "</td>" end
        return "<tr>" .. table.concat(cells) .. "</tr>"
    end
    local head = { "<th></th>" }
    for _, m in ipairs(months) do head[#head + 1] = "<th>" .. Html.escape(m) .. "</th>" end
    local caption = heads[1] or ""
    local title = (heads[2] or ""):gsub("%s*%b()", "")
    if title ~= "" then caption = caption ~= "" and (caption .. ": " .. title) or title end
    local out = { '<table class="wvclimate">' }
    if caption ~= "" then out[#out + 1] = "<caption>" .. Html.escape(caption) .. "</caption>" end
    out[#out + 1] = "<tr>" .. table.concat(head) .. "</tr>"
    out[#out + 1] = row("max " .. temp_unit, rows.max)
    out[#out + 1] = row("min " .. temp_unit, rows.min)
    out[#out + 1] = row(rain_label .. " (" .. precip_unit .. ")", rows.rain)
    if snow_label ~= "" then out[#out + 1] = row(snow_label .. " (" .. precip_unit .. ")", rows.snow) end
    out[#out + 1] = "</table>"
    return table.concat(out, "\n")
end

function Html.convert_climate(html)
    if not html:find("climate-red", 1, true) then return html end
    local out, pos = {}, 1
    while true do
        local s, e = html:find("<table[%s>]", pos)
        if not s then break end
        local close = table_end(html, s)
        local chunk = close and html:sub(s, close - 1)
        if chunk and chunk:find("climate-red", 1, true) and chunk:find("position:absolute", 1, true) and not chunk:find("<h[1-6][%s>]") then
            out[#out + 1] = html:sub(pos, s - 1)
            out[#out + 1] = climate_table(chunk)
            pos = close
        else
            local gt = html:find(">", e, true) or e
            out[#out + 1] = html:sub(pos, gt)
            pos = gt + 1
        end
    end
    out[#out + 1] = html:sub(pos)
    return table.concat(out)
end

-- Strip what a travel guide on e-ink does not need. opts.images: keep figures and <img> (handled later).
function Html.clean(html, opts)
    opts = opts or {}
    html = html:gsub("<style.-</style>", "")
    html = html:gsub("<meta [^>]*>", "")
    html = html:gsub("<link [^>]*>", "")
    html = html:gsub("<script.-</script>", "")
    html = Html.convert_climate(html) -- before the styles are stripped: the chart is drawn with them
    -- "X redirects here. For ... see ..." and similar disambiguation hints are web-wiki navigation, not guide content
    -- (other hatnotes such as "See also" / "Main article" stay).
    html = html:gsub('<div[^>]*class="hatnote[^"]*"[^>]*>(.-)</div>', function(inner)
        local text = Html.strip_tags(inner):lower()
        for _, phrase in ipairs(Html.DISAMBIGUATION) do
            if text:find(phrase, 1, true) then return "" end
        end
        return nil
    end)
    for _, tag in ipairs({ "span", "div", "bdi" }) do
        html = remove_elements(html, tag, function(attrs) return has_class(attrs, DROP_CLASSES) end)
    end
    -- Interactive maps only exist as snapshots without their markers, and the numbered listing
    -- markers refer to them: drop both.
    html = remove_elements(html, "figure", function(attrs) return has_class(attrs, MAP_CLASSES) end)
    html = remove_elements(html, "span", function(attrs)
        return attrs:find('title="See this element on the map"', 1, true) ~= nil
    end)
    if not opts.images then
        html = remove_elements(html, "figure", function() return true end)
        html = html:gsub("<img [^>]*>", "")
    end
    html = html:gsub("<([%a][%w]*)(%s[^>]*)>", function(tag, attrs)
        if tag == "img" then return nil end
        local n = 0
        for _, a in ipairs(DROP_ATTRS) do
            local c
            attrs, c = attrs:gsub('%s' .. a .. '="[^"]*"', "")
            n = n + c
        end
        local c
        attrs, c = attrs:gsub('%sdata%-[%w%-]+="[^"]*"', "")
        n = n + c
        if n == 0 then return nil end
        return "<" .. tag .. attrs .. ">"
    end)
    -- Images are wrapped in a link to the file page, which is of no use here.
    -- (the file name is kept on the image, for the credits page)
    html = html:gsub("<a(%s[^>]*)>%s*(<img [^>]*>)%s*</a>", function(attrs, img)
        local href = attrs:match('%shref="([^"]*)"')
        local file = href and Html.title_from_href(href)
        if file then return (img:gsub("^<img", '<img data-file="' .. Html.escape_attr(file) .. '"', 1)) end
        return img
    end)
    -- Empty anchors left over by interactive maps.
    html = html:gsub("<a%s[^>]*>%s*</a>", "")
    html = html:gsub("<pre>%s*</pre>", "")
    -- Empty paragraphs (left behind by hidden helper elements) would make the real first paragraph look like a second one.
    html = html:gsub("<p>%s*</p>", "")
    -- The telephone sign is missing from most e-reader fonts.
    html = html:gsub('<abbr[^>]*listing%-phone%-symbol[^>]*>.-</abbr>', "Tel.")
    return html
end

-- ctx.lang, ctx.resolve(title) -> file name inside the book or nil, ctx.articles (set or nil)
function Html.rewrite_links(html, ctx)
    local function href_attr(h) return '<a href="' .. Html.escape_attr(h) .. '">' end
    return (html:gsub("<a(%s[^>]*)>", function(attrs)
        local href = attrs:match('%shref="([^"]*)"')
        if not href or href:sub(1, 1) == "#" then return nil end
        if href:find("redlink=1", 1, true) then return '<a class="nolink">' end
        local title, frag = Html.title_from_href(href)
        if title then
            local file = ctx.resolve(title)
            if file then
                return href_attr(file .. (frag ~= "" and ("#" .. frag) or ""))
            end
            local is_article
            if ctx.articles then is_article = ctx.articles[title] else is_article = not title:find(":", 1, true) end
            if is_article then
                return href_attr(Html.wiki_url(ctx.lang, title) .. (frag ~= "" and ("#" .. url_path_escape(frag)) or ""))
            end
            return '<a class="nolink">'
        end
        if href:sub(1, 1) == "/" then return href_attr(Html.absolute_url(href, ctx.lang)) end
        return nil
    end))
end

-- The ids of the elements of a page (the targets of "#..." links), decoded, as a set.
function Html.ids(html)
    local set = {}
    for id in html:gmatch('%sid="([^"]+)"') do set[Html.decode_entities(id)] = true end
    return set
end

-- Links to a place inside a page that does not exist there (the wiki has some: "Common scams" links "#Clip_joint", its
-- heading is "Clip_joints"): an e-reader answers them with an error. A jump within the page becomes plain text, a jump
-- into another page of the book goes to the start of that page. ids_of(file) returns the id set of a file of the book
-- (own = the ids of this page).
function Html.drop_missing_anchors(html, own, ids_of)
    return (html:gsub("<a(%s[^>]*)>", function(attrs)
        local href = attrs:match('%shref="([^"]*)"')
        if not href then return nil end
        local file, frag = href:match("^([^#:/]*)#(.+)$")
        if not frag then return nil end
        frag = Html.decode_entities(frag)
        if file == "" then
            if own[frag] then return nil end
            return '<a class="nolink">'
        end
        local ids = ids_of(file)
        if not ids or ids[frag] then return nil end
        return (("<a" .. attrs .. ">"):gsub('(%shref=")[^"]*(")', "%1" .. file .. "%2", 1))
    end))
end

-- Links that leave the book (any http(s) address) get a dashed underline, the text of an internal link (a page in the book)
-- keeps the solid underline: what is internal and what needs the internet is visible at a glance.
function Html.mark_external(html)
    return (html:gsub("<a(%s[^>]*)>", function(attrs)
        local href = attrs:match('%shref="(https?://[^"]*)"')
        if not href then return nil end
        return '<a class="wvext" href="' .. href .. '">'
    end))
end

-- Words in a file name that mark a map, a plan, a flag, a logo or a banner: not a photo for the cover.
local NOT_PHOTO_WORDS = {}
for word in ([[map maps karte kaart mapa carte mappa plan plano plattegrond locator location district districts diagram
    route routes network scheme schema flag coat arms logo icon banner]]):gmatch("%a+") do NOT_PHOTO_WORDS[word] = true end

-- Is this file name (or an image URL) a photo (JPEG, and not named like a map)?
function Html.is_photo_name(name_or_url)
    local name = name_or_url:gsub("%?.*$", "")
    name = name:match("/thumb/%x/%x%x/([^/]+)/") or name:match("([^/]+)$") or name
    name = Html.decode_entities(name)
    local ext = name:match("%.(%a+)$")
    if not ext or (ext:lower() ~= "jpg" and ext:lower() ~= "jpeg") then return false end
    for word in name:lower():gmatch("%a+") do
        if NOT_PHOTO_WORDS[word] then return false end
    end
    return true
end

-- The photos of a page in document order, as { { url =, width =, height = }, ... } (width/height of the thumbnail as the
-- page shows it): JPEG images not named like maps, not tiny and not banner shaped. For the cover.
function Html.photo_candidates(html, lang)
    local list = {}
    for tag in html:gmatch("<img%s[^>]*>") do
        local src = tag:match('%ssrc="([^"]*)"')
        local width, height = img_size(tag)
        if src and width and height and width >= 150 and height >= 100 and width / height < 2.5 and Html.is_photo_name(src) then
            list[#list + 1] = { url = Html.absolute_url(src, lang), width = width, height = height }
        end
    end
    return list
end

-- The same thumbnail in another width (Wikimedia only serves its standard widths: 250, 330, 500, 960, 1280, ...).
function Html.thumb_url(url, width)
    if not url:find("/thumb/", 1, true) then return url end
    return (url:gsub("/%d+px%-", "/" .. width .. "px-", 1))
end

Html.PHOTO_WIDTH = 500 -- M, and the size of the photos in books made before there was a choice
Html.PHOTO_WIDTHS = { s = 330, m = 500, l = 960, xl = 1280 } -- Wikimedia's standard widths that suit a book

-- The usual size of a photo at these widths in KB (the average of Kraków's photos; other widths: by area from the 500 px one).
local PHOTO_KB = { [330] = 35, [500] = 72, [960] = 233, [1280] = 384 }
function Html.photo_kb(width)
    width = width or Html.PHOTO_WIDTH
    return PHOTO_KB[width] or PHOTO_KB[500] * (width / 500) ^ 2
end

-- The photo width that fits a screen this wide (in portrait, pixels): photos are shown at 80% of the text width, the text
-- about 90% of the screen; the smallest standard width that is not enlarged by more than about a tenth, at most 1280.
function Html.screen_photo_width(screen_width)
    local shown = screen_width * 0.9 * 0.8
    for _i, width in ipairs({ 330, 500, 960 }) do
        if width >= shown * 0.9 then return width end
    end
    return 1280
end
Html.MAX_PHOTO_HEIGHT = 1.1 -- of the text width (a page of text is about 1.3 to 1.4 times as high as wide): leaves room for the caption

local IMAGE_EXT = { png = "image/png", jpg = "image/jpeg", jpeg = "image/jpeg", gif = "image/gif", svg = "image/svg+xml" }
Html.IMAGE_EXT = IMAGE_EXT

-- Replaces <img> tags: registry.add(src, ext, width, height, file, fallback) returns the in-book path or nil to drop the image.
-- photo_width: the width of the Wikimedia thumbnails to fetch (default Html.PHOTO_WIDTH).
function Html.collect_images(html, lang, registry, photo_width)
    photo_width = photo_width or Html.PHOTO_WIDTH
    return (html:gsub("<img%s[^>]*>", function(tag)
        local src = tag:match('%ssrc="([^"]*)"')
        if not src or src == "" or src:sub(1, 5) == "data:" then return "" end
        src = Html.absolute_url(src, lang)
        local width, height = img_size(tag)
        if not width or not height or width < 50 or height < 50 then return "" end
        local ext = (src:gsub("%?.*$", "")):match("%.(%a%a%a?%a?)$")
        ext = ext and ext:lower()
        if not ext or not IMAGE_EXT[ext] then return "" end
        -- Wikimedia thumbnails come in fixed widths; fetch the chosen one, the CSS shows it at the full text width.
        -- The size the page itself uses stays as the fallback (it is usually cached on the server and not rate limited).
        local original = src
        if src:find("/thumb/", 1, true) then
            src = src:gsub("/(%d+)px%-", "/" .. photo_width .. "px-", 1)
        end
        local file = tag:match('%sdata%-file="([^"]*)"')
        file = file and Html.decode_entities(file)
        local path = registry.add(src, ext, width, height, file, original ~= src and original or nil)
        if not path then return "" end
        -- A very tall photo would fill the page and push its caption onto the next one: narrow it just enough
        -- (the figure is 80% of the text width, the photo is shown at 100% of the figure unless it is narrowed here).
        local style = ""
        local ratio = height / width
        local percent = math.floor(math.min(100, 100 * (Html.MAX_PHOTO_HEIGHT / ratio) / 0.8))
        if percent < 100 then style = string.format(' style="width: %d%%"', percent) end
        return string.format('<img class="wvimg"%s src="%s" alt=""/>', style, path)
    end))
end

return Html
