-- Unit tests for the pure modules (wvhtml, wvapi, wvbundle, wvepub). Plain LuaJIT, no KOReader needed:
--   luajit tests/unit.lua [path/to/wikivoyage.koplugin]
local plugin = arg[1] or (arg[0]:gsub("tests/[^/]*$", "") .. "wikivoyage.koplugin")
package.path = plugin .. "/?.lua;" .. package.path

local Html = require("wvhtml")
local Api = require("wvapi")
local Bundle = require("wvbundle")
local Epub = require("wvepub")
local Groups = require("wvgroups")

local failures, count = 0, 0
local function eq(actual, expected, name)
    count = count + 1
    if actual ~= expected then
        failures = failures + 1
        print(string.format("FAIL %s\n  expected: %s\n  actual:   %s", name, tostring(expected), tostring(actual)))
    end
end
local function has(s, needle, name)
    count = count + 1
    if not s:find(needle, 1, true) then
        failures = failures + 1
        print(string.format("FAIL %s: %q not found in\n%s", name, needle, s))
    end
end
local function lacks(s, needle, name)
    count = count + 1
    if s:find(needle, 1, true) then
        failures = failures + 1
        print(string.format("FAIL %s: %q must not be in\n%s", name, needle, s))
    end
end

-- entities and titles
eq(Html.decode_entities("a &amp; b &#95; &#x41; &nbsp;|&unknown;"), "a & b _ A \194\160|&unknown;", "decode_entities")
eq(Html.escape_attr('a<b>&"'), "a&lt;b&gt;&amp;&quot;", "escape_attr")
local t, f = Html.title_from_href("/wiki/Frankfurt/S%C3%BCd#Eat_%26_drink")
eq(t, "Frankfurt/Süd", "title_from_href title")
eq(f, "Eat_&_drink", "title_from_href fragment keeps the id form")
eq(Html.title_from_href("/w/index.php?title=X"), nil, "title_from_href other path")
eq(Html.title_from_href("https://example.org/wiki/X"), nil, "title_from_href absolute")
eq((Html.title_from_href("/wiki/Rail_travel_in_Germany?action=x")), "Rail travel in Germany", "title_from_href query")
eq(Html.wiki_url("de", "Frankfurt am Main/Süd"), "https://de.wikivoyage.org/wiki/Frankfurt_am_Main/S%C3%BCd", "wiki_url")
local lang, title = Html.parse_wiki_url("https://en.wikivoyage.org/wiki/Frankfurt/Altstadt#Eat")
eq(lang .. "|" .. title, "en|Frankfurt/Altstadt", "parse_wiki_url")
eq(Html.parse_wiki_url("https://en.wikipedia.org/wiki/Berlin"), nil, "parse_wiki_url wikipedia")

-- linked_titles
local articles = { ["Hesse"] = true, ["Berlin"] = true, ["Frankfurt/Altstadt"] = true, ["Frankfurt"] = true }
local list = Html.linked_titles(
    '<a href="/wiki/Hesse">h</a> <a href="/wiki/Frankfurt">self</a> <a href="/wiki/Hesse#x">dup</a>'
    .. '<a href="/wiki/Wikivoyage:Help">help</a><a href="/wiki/Frankfurt/Altstadt" title="x">a</a>'
    .. '<a href="/w/index.php?title=Gone&amp;redlink=1" class="new">gone</a><a href="#top">top</a>',
    articles, "Frankfurt")
eq(table.concat(list, "|"), "Hesse|Frankfurt/Altstadt", "linked_titles filters self, duplicates, non-articles")

-- section_links
local sect = '<h2 id="See">See</h2><a href="/wiki/Hesse">h</a><h2 id="Go_next">Go next</h2><a href="/wiki/Berlin">b</a> <a href="/wiki/Frankfurt/Altstadt">a</a><h2 id="Cope">Cope</h2><a href="/wiki/Hesse">h2</a>'
eq(table.concat(Html.section_links(sect, { Go_next = true }, articles, "Frankfurt"), "|"), "Berlin|Frankfurt/Altstadt", "section_links takes only the named section")
eq(#Html.section_links(sect, { Missing = true }, articles, "Frankfurt"), 0, "section_links unknown section")

-- remove_elements with nesting
local nested = '<p>a</p><div class="x"><div>inner</div><span>s</span></div><div class="keep">k</div>'
eq(Html._remove_elements(nested, "div", function(a) return a:find('class="x"', 1, true) ~= nil end),
    '<p>a</p><div class="keep">k</div>', "remove_elements nested")

-- clean
local page = table.concat({
    '<style>.x{color:red}</style><meta property="mw:PageProp/toc" /><link rel="x" href="y" />',
    '<div class="mw-heading mw-heading2"><h2 id="Eat">Eat</h2></div>',
    '<bdi class="vcard"><span class="noprint listing-coordinates"><span class="geo"><abbr>1</abbr></span></span>',
    '<span title="See this element on the map"><a class="mw-kartographer-maplink" data-lat="1" href="/wiki/Special:Map/1">3</a></span>',
    '<span class="fn org listing-name" style="x:y"><b>Cafe</b></span>',
    '<abbr title="phone" class="listing-phone-symbol">\226\152\143</abbr> 123',
    '<span class="noprint listing-sister-icons"><a href="https://w"><img src="//x/y.png" width="15" height="15"/></a></span>',
    '<span class="listing-metadata"><span class="listing-metadata-items"></span></span></bdi>',
    '<figure class="mw-kartographer-container"><img src="https://maps.wikimedia.org/img/a.png" width="400" height="300"/></figure>',
    '<figure typeof="mw:File/Thumb"><a href="/wiki/File:A.jpg"><img src="//thumb/a.jpg" width="250" height="100" srcset="x 2x" loading="lazy"/></a><figcaption>Cap</figcaption></figure>',
    '<a class="mw-kartographer-maplink" data-x="1"></a><pre></pre>',
}, "\n")
local cleaned = Html.clean(page, { images = false })
lacks(cleaned, "<style", "clean removes style")
lacks(cleaned, "<meta", "clean removes meta")
lacks(cleaned, "listing-coordinates", "clean removes coordinates")
lacks(cleaned, "listing-sister-icons", "clean removes sister icons")
lacks(cleaned, "listing-metadata", "clean removes metadata")
lacks(cleaned, "See this element", "clean removes map markers")
lacks(cleaned, "<figure", "clean without images removes figures")
lacks(cleaned, "<img", "clean without images removes img")
lacks(cleaned, "style=", "clean removes style attributes")
lacks(cleaned, "kartographer", "clean removes empty map anchors")
lacks(cleaned, "<pre>", "clean removes empty pre")
lacks(Html.clean("<p>\n</p><p>text</p>", {}), "<p>\n</p>", "clean removes empty paragraphs")
lacks(cleaned, "\226\152\143", "clean replaces phone sign")
has(cleaned, "Tel. 123", "clean phone text")
has(cleaned, '<h2 id="Eat">', "clean keeps headings")
has(cleaned, "<b>Cafe</b>", "clean keeps listing name")
local with_images = Html.clean(page, { images = true })
has(with_images, "<figure typeof=", "clean with images keeps photo figures")
lacks(with_images, "maps.wikimedia.org", "clean with images drops map figures")
lacks(with_images, "<a href=\"/wiki/File", "clean unwraps image links")
has(with_images, '<img data-file="File:A.jpg"', "clean keeps the file name on the image")

-- rewrite_links
local resolve = function(tt) if tt == "Hesse" then return "p002.html" end end
local rw = Html.rewrite_links(table.concat({
    '<a href="/wiki/Hesse#Get_in" title="Hesse">H</a>',
    '<a href="/wiki/Berlin">B</a>',
    '<a href="/wiki/Wikivoyage:Help">W</a>',
    '<a href="/wiki/Special:Map/1/2/en">M</a>',
    '<a href="/w/index.php?title=X&amp;action=edit&amp;redlink=1" class="new">R</a>',
    '<a href="#Eat">E</a>',
    '<a rel="nofollow" class="external text" href="https://example.org/?a=1&amp;b=2">X</a>',
    '<a href="//en.wikipedia.org/wiki/Y">Y</a>',
    '<a href="tel:+49123">T</a>',
    '<a id="anchor-only">N</a>',
}, "\n"), { lang = "en", resolve = resolve, articles = articles })
has(rw, '<a href="p002.html#Get_in">H</a>', "rewrite internal with fragment")
has(rw, '<a href="https://en.wikivoyage.org/wiki/Berlin">B</a>', "rewrite article outside bundle")
has(rw, '<a class="nolink">W</a>', "rewrite non-article namespace")
has(rw, '<a class="nolink">M</a>', "rewrite special page")
has(rw, '<a class="nolink">R</a>', "rewrite red link")
has(rw, '<a href="#Eat">E</a>', "rewrite same-page anchor untouched")
has(rw, 'href="https://example.org/?a=1&amp;b=2"', "rewrite external untouched")
has(rw, '<a href="https://en.wikipedia.org/wiki/Y">Y</a>', "rewrite protocol-relative")
has(rw, '<a href="tel:+49123">T</a>', "rewrite tel untouched")
has(rw, '<a id="anchor-only">N</a>', "rewrite anchor without href untouched")

-- images
local reg_calls = {}
local img_html = Html.collect_images(table.concat({
    '<img src="//thumb.x/a.jpg?utm=1&amp;b=2" width="250" height="100" class="c"/>',
    '<img src="//thumb.x/icon.png" width="15" height="15"/>',
    '<img src="data:image/png;base64,xx" width="100" height="100"/>',
    '<img src="/media/x.webp" width="100" height="100"/>',
    '<img src="/img/b.png" width="300" height="200"/>',
    '<img src="//upload.wikimedia.org/wikipedia/commons/thumb/4/47/A.jpg/250px-A.jpg?utm=1" width="250" height="189"/>',
    '<img src="//upload.wikimedia.org/wikipedia/commons/thumb/4/47/B.jpg/960px-B.jpg" width="960" height="700"/>',
}, ""), "en", {
    add = function(src, ext, w, h)
        reg_calls[#reg_calls + 1] = src .. "|" .. ext .. "|" .. w .. "x" .. h
        return "images/img" .. #reg_calls .. "." .. ext
    end,
})
eq(table.concat(reg_calls, " "), "https://thumb.x/a.jpg?utm=1&b=2|jpg|250x100 https://en.wikivoyage.org/img/b.png|png|300x200 https://upload.wikimedia.org/wikipedia/commons/thumb/4/47/A.jpg/500px-A.jpg?utm=1|jpg|250x189 https://upload.wikimedia.org/wikipedia/commons/thumb/4/47/B.jpg/500px-B.jpg|jpg|960x700", "collect_images registry calls")
has(img_html, '<img class="wvimg" src="images/img1.jpg" alt=""/>', "collect_images rewrites src, size comes from the CSS")
do
    local asked = {}
    Html.collect_images('<img src="//upload.wikimedia.org/wikipedia/commons/thumb/4/47/B.jpg/500px-B.jpg" width="500" height="300"/>', "en", {
        add = function(src, _, _, _, _, fallback) asked[#asked + 1] = src .. " " .. tostring(fallback); return "images/b.jpg" end,
    }, 960)
    eq(asked[1], "https://upload.wikimedia.org/wikipedia/commons/thumb/4/47/B.jpg/960px-B.jpg https://upload.wikimedia.org/wikipedia/commons/thumb/4/47/B.jpg/500px-B.jpg",
        "collect_images fetches the chosen width, the page's own size is the fallback")
end
-- the photo size that fits a screen: 600 px (Kindle) 500, 758 px (Paperwhite 1-3) 500, 1236 px (Paperwhite 5) 960, 1860 px (Scribe) 1280
eq(table.concat({ Html.screen_photo_width(600), Html.screen_photo_width(758), Html.screen_photo_width(1236), Html.screen_photo_width(1860) }, " "),
    "500 500 960 1280", "screen_photo_width")
eq(Html.PHOTO_WIDTHS.m, Html.PHOTO_WIDTH, "M is the width of books made before there was a choice")
eq(table.concat({ Html.photo_kb(330), Html.photo_kb(500), Html.photo_kb(960), Html.photo_kb(1280), Html.photo_kb() }, " "), "35 72 233 384 72",
    "photo sizes by width (measured)")
eq(Html.photo_kb(1000), 288, "other widths by area from the 500 px size")
local tall = Html.collect_images('<img src="//x/t.jpg" width="250" height="500"/>', "en", { add = function() return "images/t.jpg" end })
has(tall, 'style="width: 68%"', "very tall photos are narrowed so their caption stays on the page")
local medium = Html.collect_images('<img src="//x/t.jpg" width="333" height="500"/>', "en", { add = function() return "images/t.jpg" end })
has(medium, 'style="width: 91%"', "a tall photo is narrowed only a few percent")
lacks(Html.collect_images('<img src="//x/t.jpg" width="400" height="500"/>', "en", { add = function() return "images/t.jpg" end }), "style=", "an ordinary portrait photo keeps the full figure width")
lacks(img_html, "icon.png", "collect_images drops small images")
lacks(img_html, "data:", "collect_images drops data URIs")
lacks(img_html, "webp", "collect_images drops unsupported types")

local seen_file
Html.collect_images('<img data-file="File:Old Town &amp; Rynek.jpg" src="//thumb/p.jpg" width="250" height="100"/>', "en", {
    add = function(_, _, _, _, file) seen_file = file; return "images/x.jpg" end,
})
eq(seen_file, "File:Old Town & Rynek.jpg", "collect_images passes the file name")

-- API parsing
local fake_null = function() end -- what JSON.decode gives for null
local parsed = assert(Api.parse_page({
    parse = {
        title = "Frankfurt", pageid = 11981, revid = 5,
        text = { ["*"] = "<p>x</p>" },
        links = { { ns = 0, exists = "", ["*"] = "Hesse" }, { ns = 0, ["*"] = "Missing" }, { ns = 4, exists = "", ["*"] = "Wikivoyage:X" } },
        redirects = { { from = "Frankfurt am Main", to = "Frankfurt" } },
        properties = { { name = "wikibase_item", ["*"] = "Q1" }, { name = "geocrumb-is-in", ["*"] = 19516 } },
        langlinks = { { lang = "de", ["*"] = "Frankfurt am Main" }, { lang = "en", ["*"] = "Frankfurt" } },
    },
}))
eq(parsed.title, "Frankfurt", "parse_page title")
eq(parsed.revid, 5, "parse_page revision")
eq(parsed.en_title, "Frankfurt", "parse_page: the English article")
eq(Api.parse_en_titles({ query = { pages = { ["1"] = { title = "Krakau", langlinks = { { lang = "en", ["*"] = "Kraków" } } }, ["2"] = { title = "Nirgendwo" } } } })["Krakau"], "Kraków", "parse_en_titles")
has(Api.en_titles_url("de", { "Krakau" }), "lllang=en", "en_titles_url asks for the English links")
eq(Api.parse_section_index({ parse = { sections = { { anchor = "Understand", toclevel = 1, index = "1" }, { anchor = "Talk", toclevel = 2, index = "2" }, { anchor = "Talk", toclevel = 1, index = "5" } } } }, { Talk = true }), 5, "the top-level Talk section")
has(Api.section_url("en", "Latvia", 5), "section=5", "section_url asks for one section")
eq(Api.parse_en_titles({ query = { pages = { ["1"] = { title = "Polish phrasebook", langlinks = { { lang = "de", ["*"] = "Polnisch" } } } } } })["Polish phrasebook"], "Polnisch", "language links to another edition")
eq(parsed.parent_id, 19516, "parse_page parent id")
eq(tostring(parsed.articles["Hesse"]), "true", "parse_page article exists")
eq(tostring(parsed.articles["Missing"]), "nil", "parse_page red link")
eq(tostring(parsed.articles["Wikivoyage:X"]), "nil", "parse_page other namespace")
eq(parsed.redirects[1].from, "Frankfurt am Main", "parse_page redirect")
local nulls = assert(Api.parse_page({ parse = { title = "T", text = "<p/>", categories = fake_null, links = fake_null, redirects = fake_null } }))
eq(#nulls.categories + #nulls.redirects, 0, "parse_page tolerates null fields")
eq(select(2, Api.parse_page({ error = { info = "The page you specified doesn't exist." } })), "The page you specified doesn't exist.", "parse_page error")
local found = assert(Api.parse_search({ query = { search = { { title = "A", snippet = '<span class="searchmatch">A</span> city' } } } }))
eq(found[1].snippet, "A city", "parse_search snippet")
eq(table.concat(Api.parse_members({ query = { categorymembers = { { title = "Kraków" }, { title = "Zakopane" } } } }), "|"), "Kraków|Zakopane", "parse_members")
has(Api.members_url("en", "Małopolskie"), "cmtitle=Category%3AMa", "members_url")
has(Api.page_url("de", "Frankfurt am Main"), "https://de.wikivoyage.org/w/api.php?", "page_url host")
has(Api.page_url("de", "Frankfurt am Main"), "page=Frankfurt%20am%20Main", "page_url title encoding")

-- children by hierarchy (districts that are no subpages)
local kids = Api.parse_children({ query = { pages = {
    ["1"] = { title = "Vecrīga", pageprops = { ["geocrumb-is-in"] = "999" } },
    ["2"] = { title = "Riga Centrs", pageprops = { ["geocrumb-is-in"] = 999 } },
    ["3"] = { title = "Jūrmala", pageprops = { ["geocrumb-is-in"] = "5" } },
    ["4"] = { title = "Latvia" },
} } }, 999)
eq(tostring(kids["Vecrīga"]) .. tostring(kids["Riga Centrs"]) .. tostring(kids["Jūrmala"]) .. tostring(kids["Latvia"]), "truetruenilnil", "parse_children keeps only the articles filed under the page")
has(Api.children_url("en", { "A b", "C" }), "titles=A%20b%7CC", "children_url joins the titles")

-- travel topics among the linked articles
local topics = Api.parse_topics({ query = { pages = {
    ["1"] = { title = "Pickpockets", categories = { { title = "Category:Topic articles" } } },
    ["2"] = { title = "Berlin" },
    ["3"] = { title = "Cold War Europe", categories = { { title = "Category:Topic articles" } } },
} } })
eq(tostring(topics["Pickpockets"]) .. tostring(topics["Cold War Europe"]) .. tostring(topics["Berlin"]), "truetruenil", "parse_topics keeps the topic articles")
has(Api.topics_url("en", { "A" }), "clcategories=Category%3ATopic%20articles%7CCategory%3AItinerary%20articles", "topics_url filters by category")

-- ancestors (region, country) and the end of the walk at a continent
local anc = Api.parse_ancestor({ query = { pages = { ["7"] = { title = "Lesser Poland", pageprops = { ["geocrumb-is-in"] = "99" } } } } })
eq(anc.title .. anc.parent_id .. tostring(anc.continent), "Lesser Poland99false", "parse_ancestor reads title and parent")
eq(tostring(Api.parse_ancestor({ query = { pages = { ["8"] = { title = "Poland", categories = { { title = "Category:Country articles" } } } } } }).country), "true", "a country is recognised")
eq(Api.parse_ancestor({ query = { pages = { ["9"] = { title = "Europe", categories = { { title = "Category:Continent articles" } } } } } }).continent, true, "a continent is recognised")
has(Api.ancestor_url("en", 7), "pageids=7", "ancestor_url asks for the page id")

-- climate charts: drawn with positioned boxes, kept as a plain table
local function climate_chart(unit_note)
    local cols = {}
    for i = 1, 12 do
        cols[#cols + 1] = ('<td>\n<div style="width:1.6em;height:17em;position:relative;padding:0;margin:0">\n'
            .. '<div style="height:0em;bottom:2em;width:1.6em;position:absolute;left:0;border-bottom:dotted 1px #abc">&#160;</div>\n'
            .. '<div style="color: var( --climate-table-snow, #abc);position:absolute;bottom:0.0em;left:0;width:1.6em"><span style="font-size:70%">' .. (i * 10) .. '</span></div>\n'
            .. '<div style="color: var( --climate-table-precipitation, blue);position:absolute;bottom:0.8em;left:0;width:1.6em"><span style="font-size:70%">' .. (40 + i) .. '</span></div>\n'
            .. '<div class="climate-red" style="color:red;position:absolute;bottom:7.98em; left:0;width:1.6em"><span style="font-size:80%">' .. (i - 3) .. '</span></div>\n'
            .. '<div class="climate-red" style="color:red;position:absolute;bottom:5.6em; left:0;width:1.6em"><span style="font-size:80%">&#8722;' .. i .. '</span></div>\n'
            .. '</div></td>')
    end
    local months = {}
    for _, m in ipairs({ "J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D" }) do months[#months + 1] = "<td>" .. m .. "</td>" end
    local chart = '<table class="infobox" style="width: 100%"><tbody><tr>' .. table.concat(months) .. '</tr>\n<tr>' .. table.concat(cols) .. '</tr>\n'
        .. '<tr><td class="climate-red" colspan="12" style="color: red">Average max. and min. temperatures in °C</td></tr>\n'
        .. '<tr><td colspan="12" style="padding: 2px"><span style="color: var( --climate-table-precipitation, blue)">Precipitation</span>+<span style="color: var( --climate-table-snow, #abc)">Snow</span> totals in ' .. unit_note .. '</td></tr></tbody></table>'
    return '<h2>Understand</h2><table class="infobox" style="float: right"><tbody><tr><th>Riga </th></tr>'
        .. '<tr><th style="font-size: 90%">Climate chart (<a href="/wiki/Template:Climate_chart/How_to_read" title="x">explanation</a>)</th></tr>'
        .. '<tr><td>' .. chart .. '</td></tr><tr><td>'
        .. chart:gsub('<table class="infobox" style="width: 100%">', '<table class="infobox mw-collapsible mw-collapsed" style="width: 100%"><tbody><tr><th colspan="12">Imperial conversion</th></tr>', 1):gsub("<tbody><tr><td>J</td>", "<tr><td>J</td>", 1)
        .. '</td></tr></tbody></table><p>After the chart.</p>'
end
local climate = Html.clean(climate_chart("mm"), {})
has(climate, '<table class="wvclimate">', "the climate chart becomes a plain table")
has(climate, "<caption>Riga: Climate chart</caption>", "the table is captioned with the place")
has(climate, "<tr><th></th><th>J</th><th>F</th><th>M</th>", "months in the header row")
has(climate, "<tr><td>max °C</td><td>-2</td><td>-1</td><td>0</td>", "highest temperatures")
has(climate, "<tr><td>min °C</td><td>−1</td><td>−2</td>", "lowest temperatures (minus signs kept)")
has(climate, "<tr><td>Precipitation (mm)</td><td>41</td><td>42</td>", "precipitation row")
has(climate, "<tr><td>Snow (mm)</td><td>10</td><td>20</td>", "snow row")
lacks(climate, "position:absolute", "no positioned boxes are left")
lacks(climate, "Imperial", "the folded chart in the other units is left out")
has(climate, "<p>After the chart.</p>", "the text after the chart stays")
eq(select(2, climate:gsub('class="wvclimate"', "")), 1, "only one chart table")
eq(Html.clean("<p>x</p><table><tr><td>a</td></tr></table>", {}), "<p>x</p><table><tr><td>a</td></tr></table>", "other tables are untouched")

-- travel topics: tips and background
local cats = Api.parse_categories({ query = { pages = {
    ["1"] = { title = "Pickpockets", categories = { { title = "Category:Crime" }, { title = "Category:Topic articles" } } },
    ["2"] = { title = "Russian Empire", categories = { { title = "Category:Historical travel" }, { title = "Category:Topic articles" } } },
    ["3"] = { title = "Via Baltica", categories = { { title = "Category:Europe itineraries" } } },
    ["4"] = { title = "Cold War Europe", categories = { { title = "Category:Cold War" }, { title = "Category:European history" } } },
    ["5"] = { title = "Tipping", categories = { { title = "Category:Financial issues" } } },
    ["6"] = { title = "UNESCO World Heritage List", categories = { { title = "Category:United Nations" } } },
    ["7"] = { title = "Warning signs", categories = { { title = "Category:Stay safe" } } },
} } })
eq(Api.topic_kind(cats["Pickpockets"]), "tips", "Pickpockets are tips")
eq(Api.topic_kind(cats["Tipping"]), "tips", "Tipping is a tip")
eq(Api.topic_kind(cats["Warning signs"]), "tips", "a category that only contains 'war' inside a word is no war topic")
eq(Api.topic_kind(cats["Russian Empire"]), "reading", "history is further reading")
eq(Api.topic_kind(cats["Via Baltica"]), "reading", "an itinerary is further reading")
eq(Api.topic_kind(cats["Cold War Europe"]), "reading", "a war is further reading")
eq(Api.topic_kind(cats["UNESCO World Heritage List"]), "reading", "the World Heritage list is further reading")
eq(Api.topic_kind(nil), "tips", "unknown is a tip")

-- cover photo: photos, not maps
eq(Html.is_photo_name("https://upload.wikimedia.org/wikipedia/commons/thumb/a/ab/Riga_skyline.jpg/800px-Riga_skyline.jpg"), true, "a JPEG named like a photo is a photo")
eq(Html.is_photo_name("//upload.wikimedia.org/wikipedia/commons/thumb/a/ab/Riga_districts_map.png/250px-Riga_districts_map.png"), false, "a PNG map is not a photo")
eq(Html.is_photo_name("https://upload.wikimedia.org/wikipedia/commons/thumb/a/ab/Karte_Riga.jpg/800px-Karte_Riga.jpg"), false, "a JPEG named Karte is not a photo")
eq(Html.is_photo_name("https://upload.wikimedia.org/wikipedia/commons/a/ab/Airplane_view.JPG"), true, "an original (no thumb) JPG")
eq(Html.is_photo_name("https://upload.wikimedia.org/wikipedia/commons/a/ab/Flag_of_Latvia.jpg"), false, "a flag is not a photo")
local cands = Html.photo_candidates(table.concat({
    '<img src="//u/thumb/1/11/Banner_Riga.jpg/960px-Banner_Riga.jpg" width="960" height="120"/>',
    '<img src="//u/thumb/2/22/Riga_map.jpg/250px-Riga_map.jpg" width="250" height="200"/>',
    '<img src="//u/thumb/3/33/Icon.jpg/20px-Icon.jpg" width="20" height="20"/>',
    '<img src="//u/thumb/4/44/House_of_the_Blackheads.jpg/250px-House_of_the_Blackheads.jpg" width="250" height="188"/>',
    '<img src="//u/thumb/5/55/Old_town.jpg/250px-Old_town.jpg" width="250" height="167"/>',
}), "en")
eq(#cands, 2, "photo candidates skip the banner, the map and the icon")
eq(cands[1].url, "https://u/thumb/4/44/House_of_the_Blackheads.jpg/250px-House_of_the_Blackheads.jpg", "the first photo comes first")
eq(Html.thumb_url(cands[1].url, 960), "https://u/thumb/4/44/House_of_the_Blackheads.jpg/960px-House_of_the_Blackheads.jpg", "thumb_url asks for another width")

-- redirects among the linked titles
local reds = Api.parse_redirects({ query = {
    normalized = { { from = "krakow", to = "Krakow" } },
    redirects = { { from = "Auschwitz", to = "Auschwitz-Birkenau" }, { from = "Krakow", to = "Kraków" } },
    pages = {},
} })
eq(reds["Auschwitz"], "Auschwitz-Birkenau", "a redirect leads to its target")
eq(reds["krakow"], "Kraków", "a normalised title that is a redirect leads to the final target")
eq(reds["Kraków"], nil, "a title that is not a redirect is not in the map")
eq(next(Api.parse_redirects({ query = { pages = {} } })), nil, "no redirects, empty map")
has(Api.children_url("en", { "A" }), "redirects=1", "children_url resolves redirects")

-- which page goes into which group
local cand_page = { title = "Kraków", html = "", articles = {}, ancestors = { "Lesser Poland", "Poland" },
    region = { title = "Lesser Poland", members = { "Kraków", "Tarnów" } } }
local cand = Groups.candidates(cand_page, "en")
local cand_region, cand_parents = cand.region, cand.parents
eq(table.concat(cand_region, ","), "Tarnów", "the region's members do not include the page or the region itself")
eq(table.concat(cand_parents, ","), "Lesser Poland,Poland", "the parent pages come nearest first")

-- two titles that lead to one page are offered once (Kraków links "Auschwitz", the region lists "Auschwitz-Birkenau")
do
    local fake = {
        title = "Kraków",
        html = '<h2 id="Go_next">Go next</h2><p><a href="/wiki/Auschwitz">Auschwitz</a>, <a href="/wiki/Wieliczka">Wieliczka</a></p>'
            .. '<h2 id="Eat">Eat</h2><p><a href="/wiki/Krakow">again</a></p>',
        articles = { Auschwitz = true, Wieliczka = true, Krakow = true },
        redirects_to = { Auschwitz = "Auschwitz-Birkenau", Krakow = "Kraków" },
        region = { title = "Lesser Poland", members = { "Auschwitz-Birkenau", "Tarnów", "Wieliczka" } },
    }
    local fc = Groups.candidates(fake, "en")
    local fake_next, fake_region, fake_other = fc.around, fc.region, fc.related
    eq(table.concat(fake_next, ","), "Auschwitz,Wieliczka", "go next keeps the redirect title that the page links")
    eq(table.concat(fake_region, ","), "Tarnów", "the region does not offer the same pages again")
    eq(#fake_other, 0, "a link that leads back to the page itself is not offered")
end
-- the name of the group of the parts, by kind
local function label_is(kind, title, parts, expected)
    local label = Groups.parts_label(kind, title, parts)
    eq(label, expected, "parts of a " .. tostring(kind) .. " are called " .. expected)
end
label_is("city", "Kraków", {}, "Districts")
label_is("region", "Małopolskie", {}, "Places")
label_is("country", "Poland", {}, "Regions")
label_is("continent", "Europe", {}, "Countries")
label_is(nil, "Berlin", { "Berlin/Mitte" }, "Districts")
label_is(nil, "Hessen", { "Frankfurt" }, "Parts of Hessen")
label_is("district", "Kraków/Old Town", {}, "Parts of Kraków/Old Town")
-- the recommended groups per kind
local groups = { { kind = "parts" }, { kind = "around" }, { kind = "region" }, { kind = "parents" }, { kind = "topics" }, { kind = "reading" }, { kind = "related" } }
local function kinds_of(kind)
    local names = {}
    for _i, g in ipairs(Groups.recommended(kind, groups)) do names[#names + 1] = g.kind end
    return table.concat(names, ",")
end
eq(kinds_of("city"), "parts,around,region,parents,topics,reading", "recommended for a city")
eq(kinds_of(nil), "parts,around,region,parents,topics,reading", "unknown is treated like a city")
eq(kinds_of("region"), "parts,parents,topics,reading", "recommended for a region")
eq(kinds_of("country"), "parts,topics,reading", "recommended for a country")
eq(kinds_of("continent"), "topics,reading", "recommended for a continent")
eq(kinds_of("district"), "parents,topics,reading", "recommended for a district")
eq(kinds_of("topic"), "", "a topic alone")
-- the kind of page from its categories
eq(Groups.kind({ categories = { "All destination articles", "City articles", "Huge city articles" } }), "city", "kind: city")
eq(Groups.kind({ categories = { "Huge cities with multi-tier district hierarchy", "Region articles" } }), "city", "kind: the multi-tier city wins")
eq(Groups.kind({ categories = { "Outline topics", "Topic articles" } }), "topic", "kind: topic")
eq(Groups.kind({ categories = { "Brauchbare Artikel" } }), nil, "kind: unknown without English categories")
eq(Groups.kind({ categories = { "Brauchbare Artikel" }, en_categories = { "City articles" } }), "city", "kind: other editions through the English article")

-- the groups of a page: labels, order, what is on the cover
do
    local kp = {
        title = "Kraków", categories = { "City articles" },
        html = '<p><a href="/wiki/Krak%C3%B3w/Old_Town">Old Town</a> <a href="/wiki/Pickpockets">P</a> <a href="/wiki/Berlin">B</a></p>'
            .. '<h2 id="Go_next">Go next</h2><p><a href="/wiki/Wieliczka">Wieliczka</a></p>',
        articles = { ["Kraków/Old Town"] = true, Pickpockets = true, Berlin = true, Wieliczka = true },
        topics = { "Pickpockets" }, ancestors = { "Małopolskie", "Poland" },
        region = { title = "Małopolskie", members = { "Tarnów" } },
    }
    local built, info = Groups.build(kp, "en")
    local shape = {}
    for _i, g in ipairs(built) do shape[#shape + 1] = g.kind .. "=" .. g.label .. (g.on_cover and "*" or "") end
    eq(table.concat(shape, " | "), "parts=Districts* | around=Go next* | region=More in Małopolskie* | parents=Parent regions | topics=Travel topics | related=Related pages", "build: groups in order, labels, cover (*)")
    eq(info.kind .. "/" .. info.region_title, "city/Małopolskie", "build: kind and region")
    eq(#Groups.titles(Groups.recommended(info.kind, built)), 6, "the recommended city book leaves out the related pages")
    eq(Groups.nested("Manhattan").label, "Parts of Manhattan", "the parts of a part")
eq(Groups.kind_label("city"), "City", "the kind of page as a word (first on the cover)")
-- phrasebooks: their own group, in the recommended book, not on the cover
do
    local pb = { title = "Riga", html = '<p><a href="/wiki/Latvian_phrasebook">L</a></p>', articles = { ["Latvian phrasebook"] = true },
        categories = { "City articles" }, phrasebooks = { "Latvian phrasebook", "Russian phrasebook" } }
    local pg = Groups.build(pb, "en")
    eq(#pg .. ":" .. pg[1].kind .. ":" .. pg[1].label .. ":" .. table.concat(pg[1].titles, ","), "1:phrasebook:Phrasebooks:Latvian phrasebook,Russian phrasebook",
        "the country's phrasebooks are a group of their own, also when the page links one")
    eq(pg[1].on_cover, false, "phrasebooks are not on the cover")
    eq(#Groups.recommended("city", pg), 1, "the recommended book has the phrasebooks")
    eq(#Groups.recommended("continent", pg), 0, "a continent has no phrasebook")
end
eq(Groups.kind_label(nil), nil, "no word for an unknown kind")
    eq(Groups.nested("Manhattan").on_cover, false, "the parts of a part are not on the cover")
    local cut = Groups.cut(built, 2)
    eq(#cut .. ":" .. table.concat(Groups.titles(cut), ","), "2:Kraków/Old Town,Wieliczka", "cut keeps the first titles in order")
    local only = Groups.restrict(built, { ["Tarnów"] = true })
    eq(#only .. ":" .. only[1].label, "1:More in Małopolskie", "restrict keeps the groups of the chosen titles")
end

-- links to redirects lead into the book once their target is known
eq(table.concat(Html.redirect_links('<a href="/wiki/Krakow" class="mw-redirect" title="Krakow">K</a> <a href="/wiki/Tarn%C3%B3w">T</a> <a class="x mw-redirect" href="/wiki/Krakow">again</a>'), ","), "Krakow", "redirect_links: the links the wiki marks as redirects, once")
has(Api.redirects_url("en", { "Krakow" }), "redirects=1", "redirects_url")
do
    local rb = Bundle.new("en")
    rb:add({ title = "Kraków", pageid = 1, revid = 1, html = "<p>x</p>", articles = {}, redirects = {} }, "Kraków")
    rb:add({ title = "Kraków/Kazimierz", pageid = 2, revid = 2, html = '<p><a href="/wiki/Krakow" class="mw-redirect" title="Krakow">Kraków</a></p>', articles = { Krakow = true }, redirects = {} }, "Kraków/Kazimierz")
    eq(table.concat(rb:unresolved_redirects(), ","), "Krakow", "the bundle lists the redirect links it cannot resolve")
    rb:add_alias("Krakow", "Kraków")
    eq(#rb:unresolved_redirects(), 0, "after the lookup nothing is left")
    rb:finalize({})
    has(rb.pages[2].body, '<a href="p001.html">Kraków</a>', "a link to a redirect leads to the page in the book")
end

-- bundle + epub
local function mkpage(ttl, html, extra)
    local p = { title = ttl, pageid = 1, revid = 2, html = html, sections = {}, articles = { Hesse = true, Frankfurt = true, ["Frankfurt/Altstadt"] = true }, redirects = {} }
    for k, v in pairs(extra or {}) do p[k] = v end
    return p
end
local b = Bundle.new("en")
assert(b:add(mkpage("Frankfurt",
    '<p><a href="/wiki/Frankfurt/Altstadt#Eat">Alt</a> <a href="/wiki/Frankfurt_am_Main">fam</a> <a href="/wiki/Hesse">H</a> <a href="https://example.org/x">Site</a></p>'
    .. '<figure typeof="mw:File/Thumb"><img src="//thumb/p.jpg" width="250" height="100"/></figure>',
    { sections = { { level = 1, number = "1", line = "Understand", anchor = "Understand" }, { level = 2, number = "1.1", line = "Districts", anchor = "Districts" }, { level = 3, number = "1.1.1", line = "Deep", anchor = "Deep" } } }),
    "Frankfurt"))
assert(b:add(mkpage("Frankfurt/Altstadt", "<p><a href=\"/wiki/Frankfurt\">up</a> <a href=\"/wiki/Frankfurt#Nowhere\">gone</a> <a href=\"#Eat\">eat</a> <a href=\"#Clip_joint\">clip joints</a></p><h2 id=\"Eat\">Eat</h2>"), "Frankfurt/Altstadt"))
eq(b:add(mkpage("Frankfurt", "<p>dup</p>"), "Frankfurt am Main"), false, "bundle rejects duplicate (redirect)")
eq(b:resolve("Frankfurt am Main"), "p001.html", "bundle alias resolves")
eq(b:resolve("Hesse"), nil, "bundle unknown title")
b:finalize({ images = true })
eq(#b.images, 1, "bundle collected one image")
has(b.pages[1].body, '<a href="p002.html#Eat">Alt</a>', "bundle links to subpage")
has(b.pages[1].body, '<a href="p001.html">fam</a>', "bundle redirect link points to its page")
has(b.pages[1].body, '<a class="wvext" href="https://en.wikivoyage.org/wiki/Hesse">H</a>', "a Wikivoyage page outside the book is a dashed link on its text")
has(b.pages[1].body, '<a class="wvext" href="https://example.org/x">Site</a>', "another website is a dashed link on its text, too")
lacks(b.pages[1].body, "<img class=\"wvext\"", "external links have no icon")
has(b.pages[1].body, '<a href="p002.html#Eat">Alt</a>', "an internal link stays an underlined text link")
for _, shown in ipairs({ "https://example.org/a", "www.example.org", "Official website", "<b>bold</b>" }) do
    eq(Html.mark_external('<a href="https://example.org/a" class="external text" rel="nofollow">' .. shown .. '</a>'),
        '<a class="wvext" href="https://example.org/a">' .. shown .. '</a>', "every external link gets the dashed look: " .. shown)
end
has(Html.mark_external('<p><a href="mailto:x@y.z">mail</a> <a class="nolink">n</a></p>'), '<a href="mailto:x@y.z">mail</a> <a class="nolink">n</a>', "only http(s) links are marked")
has(b.pages[2].body, '<a href="p001.html">up</a>', "bundle subpage links back")
has(b.pages[2].body, '<a href="p001.html">gone</a>', "a jump to a missing place in another page goes to the start of that page")
has(b.pages[2].body, '<a href="#Eat">eat</a>', "a jump within the page to a place that exists stays")
has(b.pages[2].body, '<a class="nolink">clip joints</a>', "a jump within the page to a missing place becomes plain text")
has(b.pages[1].body, '<a href="p002.html#Eat">Alt</a>', "a jump to a place that exists in another page stays")
local photo_file = os.tmpname()
do local fh = io.open(photo_file, "wb"); fh:write("PNGDATA"); fh:close() end
b.images[1].stored = photo_file
local files = Epub.build(b, { saved = "2026-12-30", title = "Frankfurt (Wikivoyage EN)" })
local by_path = {}
for _, fl in ipairs(files) do by_path[fl.path] = fl.data or fl.source end
eq(by_path["OEBPS/images/img00001.jpg"], photo_file, "a photo goes into the book from its file on disk")
do
    local written = {}
    local Fake = { Writer = { new = function()
        return { open = function() return true end, setZipCompression = function() end, close = function() end,
            addFileFromMemory = function(_, path, data) written[path] = data end }
    end } }
    local book = os.tmpname()
    local tmp = book:gsub("([^/]*)$", ".%1.tmp") -- what the writer would have made
    do local fh = io.open(tmp, "wb"); fh:close() end
    local reported = {}
    local ok = Epub.write(files, book, Fake, function(f) reported[#reported + 1] = f end)
    os.remove(book)
    eq(ok and written["OEBPS/images/img00001.jpg"], "PNGDATA", "Epub.write reads a photo from its file")
    local same_order = #reported == #files
    for i, fl in ipairs(files) do same_order = same_order and reported[i] == fl end
    eq(same_order, true, "Epub.write reports every file once, in order, with its table (for the progress bar)")
    do local fh = io.open(tmp, "wb"); fh:close() end
    eq(Epub.write(files, book, Fake), true, "Epub.write works without a callback")
    os.remove(book)
end
os.remove(photo_file)
for _, name in ipairs({ "META-INF/container.xml", "OEBPS/content.opf", "OEBPS/toc.ncx", "OEBPS/index.html", "OEBPS/p001.html", "OEBPS/p002.html", "OEBPS/stylesheet.css", "OEBPS/images/img00001.jpg" }) do
    eq(by_path[name] ~= nil, true, "epub has " .. name)
end
has(by_path["OEBPS/content.opf"], '<itemref idref="page002"/>', "opf spine")
has(by_path["OEBPS/content.opf"], 'href="images/img00001.jpg" media-type="image/jpeg"', "opf image")
lacks(by_path["OEBPS/content.opf"], "web.png", "no globe icon in the book")
has(by_path["OEBPS/stylesheet.css"], "a.wvext { text-decoration: none; border-bottom: 1px dashed; }", "stylesheet dashes the external links")
has(by_path["OEBPS/credits.html"], '<a class="wvext" href="https://creativecommons.org/licenses/by-sa/4.0/">', "the links of the About page are dashed, too")
lacks(by_path["OEBPS/toc.ncx"], "#Understand", "ncx has no section entries (the page is the lowest level)")
lacks(by_path["OEBPS/toc.ncx"], "Understand", "ncx does not list the sections' names")
-- flat TOC: the index and every page are top-level entries
local depth, top = 0, 0
for tag in by_path["OEBPS/toc.ncx"]:gmatch("</?navPoint") do
    if tag == "<navPoint" then
        depth = depth + 1
        if depth == 1 then top = top + 1 end
    else
        depth = depth - 1
    end
end
eq(top, 4, "ncx top level = index + 2 pages + credits")
has(by_path["OEBPS/toc.ncx"], 'name="dtb:depth" content="1"', "ncx depth: pages only")
has(by_path["OEBPS/toc.ncx"], "<text>Pages in this book</text>", "ncx index entry")
lacks(by_path["OEBPS/content.opf"], 'name="cover"', "no cover without cover bytes")
lacks(by_path["OEBPS/content.opf"], "calibre:series", "no series unless given")
local opens = select(2, by_path["OEBPS/toc.ncx"]:gsub("<navPoint ", ""))
local closes = select(2, by_path["OEBPS/toc.ncx"]:gsub("</navPoint>", ""))
eq(opens, closes, "ncx navPoints balanced")
lacks(by_path["OEBPS/p001.html"], "wikivoyage.org/wiki/Frankfurt\"", "no source link above the page")
has(by_path["OEBPS/stylesheet.css"], "div + p", "first paragraphs are not indented")
has(by_path["OEBPS/index.html"], '<a href="p002.html">Frankfurt/Altstadt</a>', "index lists pages")

local with_series = {}
for _, fl in ipairs(Epub.build(b, { saved = "2026-12-30", series = "Wikivoyage", cover = "J", description = "A sentence." })) do with_series[fl.path] = fl.data end
has(with_series["OEBPS/content.opf"], '<meta name="calibre:series" content="Wikivoyage"/>', "series meta")
has(with_series["OEBPS/content.opf"], '<meta name="cover" content="cover-image"/>', "cover meta stays next to the series")
has(with_series["OEBPS/content.opf"], "<dc:description>A sentence.</dc:description>", "description from the options")
local with_meta = {}
for _, fl in ipairs(Epub.build(b, { saved = "1 Jan 2027", date = "2027-01-01", modified = "2026-12-30", edited = { ["p001.html"] = "last edited 30 Dec 2026" }, subjects = { "Travel guide", "Kraków", "Poland" },
    source = "https://en.wikivoyage.org/wiki/Krak%C3%B3w", coverage = "Kraków, Małopolskie, Poland" })) do with_meta[fl.path] = fl.data end
local opf = with_meta["OEBPS/content.opf"]
has(opf, '<dc:date opf:event="publication">2027-01-01</dc:date>', "publication date")
has(opf, '<dc:date opf:event="modification">2026-12-30</dc:date>', "date of the newest page revision")
has(opf, "<dc:subject>Travel guide</dc:subject>\n    <dc:subject>Kraków</dc:subject>\n    <dc:subject>Poland</dc:subject>", "keywords")
has(opf, "<dc:source>https://en.wikivoyage.org/wiki/Krak%C3%B3w</dc:source>", "source address")
has(opf, "<dc:coverage>Kraków, Małopolskie, Poland</dc:coverage>", "the place the book covers")
has(opf, "<dc:rights>CC BY-SA 4.0</dc:rights>", "license")
has(with_meta["OEBPS/credits.html"], ">page history</a>, last edited 30 Dec 2026)</li>", "the About page shows when a page was last edited")
has(with_meta["OEBPS/credits.html"], '<li><a href="p001.html">Frankfurt</a> (<a class="wvext" href=', "the page name on the About page leads to the page in the book")
has(opf, '<metadata xmlns:opf="http://www.idpf.org/2007/opf">', "the opf prefix is declared for the attributes")
lacks(by_path["OEBPS/content.opf"], "<dc:date", "no dates unless given")
local times = Api.parse_revision_times({ query = { pages = { ["1"] = { revisions = { { revid = 5, timestamp = "2026-12-30T14:02:11Z" } } }, ["2"] = { revisions = { { revid = 7, timestamp = "2025-01-01T00:00:00Z" } } } } } })
eq(times[5] .. " " .. times[7], "2026-12-30T14:02:11Z 2025-01-01T00:00:00Z", "the time of each revision")
has(Api.revisions_url("en", { 5, 7 }), "revids=5%7C7", "revisions_url asks for the revision ids")
has(Api.current_revisions_url("en", { "Riga", "Vecrīga" }), "rvprop=ids", "current_revisions_url asks for the current revision")
local current = Api.parse_current_revisions({ query = { pages = { ["1"] = { title = "Riga", revisions = { { revid = 42 } } }, ["2"] = { title = "Missing", missing = "" } } } })
eq(tostring(current["Riga"]) .. " " .. tostring(current["Missing"]), "42 nil", "the current revision of each page")
local with_extra = {}
for _, fl in ipairs(Epub.build(b, { saved = "1 Jan 2027", extra_files = { { path = "wikivoyage/book.json", data = "{}" } } })) do with_extra[fl.path] = fl.data end
eq(with_extra["wikivoyage/book.json"], "{}", "extra files go into the EPUB")
lacks(with_extra["OEBPS/content.opf"], "book.json", "extra files are not part of the book's manifest")

-- grouped TOC: a group label is a top-level entry, its pages one level below
b.pages[2].group = "Parts of Frankfurt"
local grouped = {}
for _, fl in ipairs(Epub.build(b, { saved = "2026-12-30" })) do grouped[fl.path] = fl.data end
local gdepth, gtop, labels = 0, 0, {}
for tag, label in grouped["OEBPS/toc.ncx"]:gmatch("(</?navPoint)[^>]*>?<?n?a?v?L?a?b?e?l?>?<?t?e?x?t?>?([^<]*)") do
    if tag == "<navPoint" then
        gdepth = gdepth + 1
        if gdepth == 1 then gtop = gtop + 1; labels[#labels + 1] = label end
    else
        gdepth = gdepth - 1
    end
end
eq(table.concat(labels, "|"), "Pages in this book|Frankfurt|Parts of Frankfurt|About this book", "grouped ncx top level")
has(grouped["OEBPS/toc.ncx"], 'name="dtb:depth" content="2"', "grouped ncx depth")
has(grouped["OEBPS/index.html"], '<li><a href="p002.html">Parts of Frankfurt</a>', "the index shows the group like the table of contents")
b.pages[2].group = nil

-- the parts of the page are sub-entries of the page; their parts follow under a heading; the basics page comes first
b.pages[2].group, b.pages[2].group_role = "Parts of Frankfurt", "parts"
local nested_page = { title = "Frankfurt/Altstadt/Dom", file = "p003.html", body = "<p>x</p>", sections = {}, group = "Parts of Frankfurt/Altstadt", group_role = "nested" }
table.insert(b.pages, nested_page)
local tree = {}
for _, fl in ipairs(Epub.build(b, { saved = "2026-12-30", basics = { title = "How to read this book", intro = "Intro.", items = { "One", "Two" }, outro = "Outro." } })) do tree[fl.path] = fl.data end
local entries, level = {}, 0
for tag, rest in tree["OEBPS/toc.ncx"]:gmatch("(</?navPoint)([^\n]*)") do
    if tag == "<navPoint" then
        level = level + 1
        entries[#entries + 1] = string.rep(">", level) .. (rest:match("<text>(.-)</text>") or "")
    else
        level = level - 1
    end
end
eq(table.concat(entries, "|"), ">How to read this book|>Pages in this book|>Frankfurt|>>Frankfurt/Altstadt|>>Parts of Frankfurt/Altstadt|>>>Frankfurt/Altstadt/Dom|>About this book", "the parts are sub-entries of the page")
has(tree["OEBPS/content.opf"], '<itemref idref="basics"/>\n    <itemref idref="index"/>', "the basics page comes before the index")
has(tree["OEBPS/basics.html"], "<h1 class=\"wvtitle\">How to read this book</h1>", "basics title")
has(tree["OEBPS/basics.html"], "<li>Two</li>", "basics items")
lacks(tree["OEBPS/index.html"], "Pages in this book:", "the index has no introductory text")
lacks(tree["OEBPS/index.html"], "2026-12-30", "the index has no date line")
has(tree["OEBPS/index.html"], '<li><a href="p001.html">Frankfurt</a>\n<ul>\n<li><a href="p002.html">Frankfurt/Altstadt</a>', "the index nests the parts under the page")
has(tree["OEBPS/index.html"], '<li><a href="p003.html">Frankfurt/Altstadt/Dom</a>', "the index nests the parts of the parts")
eq(select(2, tree["OEBPS/index.html"]:gsub("<ul>", "")), select(2, tree["OEBPS/index.html"]:gsub("</ul>", "")), "the index lists are balanced")
lacks(tree["OEBPS/basics.html"], "table of contents", "the basics page does not mention the table of contents")
table.remove(b.pages)
b.pages[2].group, b.pages[2].group_role = nil, nil

-- hatnotes
local hat = Html.clean('<div role="note" class="hatnote navigation-not-searchable">Polska redirects here. For other uses, see <a href="/wiki/X">X</a>.</div><div role="note" class="hatnote">See also: <a href="/wiki/Y">Y</a></div><div role="note" class="hatnote">This article is about the city.</div>', {})
lacks(hat, "redirects here", "hatnote redirect removed")
lacks(hat, "This article is about", "hatnote about removed")
has(hat, "See also", "hatnote see also stays")

-- cover
local with_cover = {}
for _, fl in ipairs(Epub.build(b, { saved = "2026-12-30", cover = "JPEGDATA" })) do with_cover[fl.path] = fl.data end
eq(with_cover["OEBPS/images/cover.jpg"], "JPEGDATA", "cover file")
has(with_cover["OEBPS/content.opf"], '<meta name="cover" content="cover-image"/>', "opf cover meta")
has(with_cover["OEBPS/content.opf"], 'id="cover-image" href="images/cover.jpg" media-type="image/jpeg"', "opf cover item")
has(with_cover["OEBPS/content.opf"], '<spine toc="ncx">\n    <itemref idref="cover"/>', "cover is the first spine item")
has(with_cover["OEBPS/cover.html"], '<img src="images/cover.jpg"', "cover page")

-- credits page (last page): page histories and photo file pages
local credits = by_path["OEBPS/credits.html"]
has(credits, "<h1 class=\"wvtitle\">About this book</h1>", "about title")
has(credits, "<h2>Sources and licenses</h2>", "credits heading")
local about_book = Epub.build(b, { saved = "2026-12-30", about = { title = "Über dieses Buch", text = "Erzeugt am 2026-12-30 mit dem Plugin v0.2.0." } })
local about_text
for _, fl in ipairs(about_book) do if fl.path == "OEBPS/credits.html" then about_text = fl.data end end
has(about_text, "Erzeugt am 2026-12-30 mit dem Plugin v0.2.0.", "about text from the plugin")
local update_book = {}
for _, fl in ipairs(Epub.build(b, { saved = "2026-12-30", basics = { title = "How", items = { "One" }, update = "To update this guide: tap Refresh." },
    about = { update = "To update this guide: tap Refresh." } })) do update_book[fl.path] = fl.data end
has(update_book["OEBPS/basics.html"], "</ul>\n<p>To update this guide: tap Refresh.</p>", "the first page says how to update the guide")
has(update_book["OEBPS/credits.html"], "page history</a>)</li>\n</ul>\n<p>To update this guide: tap Refresh.</p>", "the About page says it again, below the pages and their dates")
has(credits, "https://en.wikivoyage.org/w/index.php?title=Frankfurt/Altstadt&amp;action=history", "credits history link")
has(credits, "https://creativecommons.org/licenses/by-sa/4.0/", "credits license link")
has(by_path["OEBPS/content.opf"], '<itemref idref="credits"/>', "credits in the spine")
b.images[1].file = "Datei:Alte Oper & UBS.jpg"
local with_photo = {}
for _, fl in ipairs(Epub.build(b, { saved = "2026-12-30" })) do with_photo[fl.path] = fl.data end
has(with_photo["OEBPS/credits.html"], 'href="https://commons.wikimedia.org/wiki/File:Alte_Oper_%26_UBS.jpg"', "credits photo link uses File: on Commons")
has(with_photo["OEBPS/credits.html"], ">Alte Oper &amp; UBS.jpg<", "credits photo name without namespace")

-- every photo of a big page is collected; the limits only tell which ones would be left out
local many = Bundle.new("en")
local imgs = {}
for i = 1, 25 do imgs[#imgs + 1] = string.format('<img src="//x/p%d.jpg" width="250" height="100"/>', i) end
imgs[#imgs + 1] = '<img src="//x/p1.jpg" width="250" height="100"/>'
many:add(mkpage("Big", table.concat(imgs, "")), "Big")
many:finalize({ images = true })
eq(#many.images, 25, "all 25 distinct photos of a big page are collected")
eq(#many:capped_images(40, 400), 0, "nothing is over a generous limit")
eq(#many:capped_images(10, 400), 15, "a per-page limit of 10 leaves 15 out")
eq(#many:capped_images(40, 20), 5, "a total limit of 20 leaves 5 out")
eq(many:capped_images(10, 400)[1].order, 11, "the photos after the first ten are the ones left out")

-- failed image is removed again
b:drop_images({ ["images/img00001.jpg"] = true })
lacks(b.pages[1].body, "images/img00001", "drop_images")

-- translations (wvgettext + l10n/*.po)
local Gettext = require("wvgettext")
local po = Gettext.parse_po('# c\nmsgid ""\nmsgstr ""\n"Language: xx\\n"\n\nmsgid "A \\"quoted\\"\\nline"\nmsgstr "Eine "\n"Zeile\\n"\n\n#, fuzzy\nmsgid "Fuzzy"\nmsgstr "Unscharf"\n\nmsgid "Open"\nmsgstr ""\n\nmsgid "%1 page"\nmsgid_plural "%1 pages"\nmsgstr[0] "%1 Seite"\nmsgstr[1] "%1 Seiten"\n')
eq(po['A "quoted"\nline'], "Eine Zeile\n", "po: escapes and continuation lines")
eq(po["Fuzzy"], nil, "po: fuzzy entries are left out")
eq(po["Open"], nil, "po: untranslated entries are left out")
eq(po["%1 page"][2], "%1 Seiten", "po: plural forms")
for _, c in ipairs({ { "pl", 1, 1 }, { "pl", 2, 2 }, { "pl", 4, 2 }, { "pl", 5, 3 }, { "pl", 12, 3 }, { "pl", 22, 2 }, { "pl", 112, 3 },
    { "fr", 0, 1 }, { "fr", 1, 1 }, { "fr", 2, 2 }, { "pt", 0, 1 }, { "de", 0, 2 }, { "de", 1, 1 }, { "nl", 2, 2 } }) do
    eq(Gettext.plural_form(c[1], c[2]), c[3], string.format("plural form of %d in %s", c[2], c[1]))
end
Gettext.use("de", plugin)
eq(Gettext("Cancel"), "Abbrechen", "a German string")
eq(Gettext("A string nobody translated"), "A string nobody translated", "an unknown string stays English")
eq(Gettext.ngettext("%1 page", "%1 pages", 1), "%1 Seite", "German singular")
eq(Gettext.ngettext("%1 page", "%1 pages", 3), "%1 Seiten", "German plural")
Gettext.use("pl", plugin)
eq(Gettext.ngettext("%1 page", "%1 pages", 3), "%1 strony", "Polish few")
eq(Gettext.ngettext("%1 page", "%1 pages", 7), "%1 stron", "Polish many")
Gettext.use("pt_BR", plugin)
eq(Gettext("Cancel"), "Cancelar", "pt_BR uses the Portuguese catalog")
Gettext.use("en", plugin)
eq(Gettext("Cancel"), "Cancel", "English is untouched")
eq(Gettext.ngettext("%1 page", "%1 pages", 2), "%1 pages", "English plural")
Gettext.use("ja", plugin)
eq(Gettext("Cancel"), "Cancel", "a language without catalog stays English")

-- every string of the plugin is in every catalog, and no catalog has strings the plugin no longer has (scripts/l10n.lua)
local L10n = dofile((arg[0]:gsub("tests/[^/]*$", "")) .. "scripts/l10n.lua")
L10n.plugin = plugin
local strings = L10n.extract()
eq(#strings > 100, true, "the plugin has translatable strings (" .. #strings .. ")")
for _, code in ipairs(L10n.LANGUAGES) do
    local r = L10n.check_language(code, strings)
    eq(table.concat(r.missing, " | "), "", code .. ": no untranslated string")
    eq(table.concat(r.wrong, " | "), "", code .. ": placeholders, lines and plural forms match the English text")
    eq(table.concat(r.stale, " | "), "", code .. ": no string the plugin does not have")
end
Gettext.use(nil, nil)

-- rule 1 of docs/architecture.md: the pure modules require only each other (KOReader modules only through pcall)
do
    local pure = { wvhtml = true, wvapi = true, wvgroups = true, wvbundle = true, wvepub = true, wvgettext = true }
    for name in pairs(pure) do
        local fh = assert(io.open(plugin .. "/" .. name .. ".lua", "rb"))
        local src = fh:read("*a")
        fh:close()
        local foreign = {}
        for before, module in src:gmatch('([%w_%.%(]*)require%("([^"]+)"%)') do
            if not pure[module] and not before:find("pcall", 1, true) then foreign[#foreign + 1] = module end
        end
        for module in src:gmatch('pcall%(require,%s*"([^"]+)"%)') do
            if module ~= "ffi/util" and module ~= "gettext" and module ~= "datetime" then foreign[#foreign + 1] = module end
        end
        eq(table.concat(foreign, ", "), "", name .. " requires only pure modules")
    end
end

print(string.format("%d checks, %d failures", count, failures))
os.exit(failures == 0 and 0 or 1)
