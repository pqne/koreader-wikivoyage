-- The kind of a page from its categories, and the recommended groups, for real pages (KOReader's LuaJIT, needs network access):
--   ./luajit kinds.lua /path/to/wikivoyage.koplugin /out/dir
local plugin, outdir = arg[1], arg[2]
package.path = plugin .. "/?.lua;" .. package.path
require("setupkoenv")
G_defaults = require("luadefaults"):open()
G_reader_settings = require("luasettings"):open(outdir .. "/settings.reader.lua")
require("document/canvascontext"):init(require("device"))

local Download = require("wvdownload")
local expected = {
    ["Kraków"] = "city", ["New York City"] = "city", ["Małopolskie"] = "region", ["Poland"] = "country",
    ["Europe"] = "continent", ["Kraków/Old Town"] = "district", ["Tipping"] = "topic",
}
local failed = 0
for _, title in ipairs({ "Kraków", "New York City", "Małopolskie", "Poland", "Europe", "Kraków/Old Town", "Tipping" }) do
    local page = assert(Download.fetch_page("en", title))
    local kind = Download.kind(page)
    local ok = kind == expected[title]
    if not ok then failed = failed + 1 end
    print(string.format("%s %-18s kind=%s (expected %s)", ok and "ok  " or "FAIL", title, tostring(kind), expected[title]))
end
local function eq(actual, expected, name)
    local ok = actual == expected
    if not ok then failed = failed + 1 end
    print(string.format("%s %s%s", ok and "ok  " or "FAIL", name, ok and "" or (": got " .. tostring(actual))))
end
local cand_page = { title = "Kraków", html = "", articles = {}, ancestors = { "Lesser Poland", "Poland" },
    region = { title = "Lesser Poland", members = { "Kraków", "Tarnów" } } }
local _, _, cand_region, _, _, _, cand_parents = Download.candidates(cand_page, "en")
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
    local _, fake_next, fake_region, fake_other = Download.candidates(fake, "en")
    eq(table.concat(fake_next, ","), "Auschwitz,Wieliczka", "go next keeps the redirect title that the page links")
    eq(table.concat(fake_region, ","), "Tarnów", "the region does not offer the same pages again")
    eq(#fake_other, 0, "a link that leads back to the page itself is not offered")
end
-- the name of the group of the parts, by kind
local function label_is(kind, title, parts, expected)
    local label = Download.parts_group(kind, title, parts)
    eq(label, expected, "parts of a " .. tostring(kind) .. " are called " .. expected)
end
label_is("city", "Kraków", {}, "Districts")
label_is("region", "Małopolskie", {}, "Places")
label_is("country", "Poland", {}, "Regions")
label_is("continent", "Europe", {}, "Countries")
label_is(nil, "Berlin", { "Berlin/Mitte" }, "Districts")
label_is(nil, "Hessen", { "Frankfurt" }, "Parts of Hessen")
label_is("district", "Kraków/Old Town", {}, "Parts of Kraków/Old Town")
-- the travel topics linked from Kraków
local krakow = assert(Download.fetch_page("en", "Kraków", true))
local _, _, _, _, _, topics, parents, reading = Download.candidates(krakow, "en")
local parents_ok = parents[1] and table.concat(parents, ","):find("Poland", 1, true) and not table.concat(parents, ","):find("Europe", 1, true)
print(parents_ok and "ok   " or "FAIL", "Kraków parents: " .. table.concat(parents, ", "))
if not parents_ok then failed = failed + 1 end
local topic_set = {}
for _, t in ipairs(topics) do topic_set[t] = true end
local topics_ok = topic_set["Pickpockets"] and topic_set["Common scams"] and not topic_set["Berlin"] and not topic_set["Cold War Europe"]
print(topics_ok and "ok   " or "FAIL", "Kraków travel topics (tips): " .. table.concat(topics, ", "))
if not topics_ok then failed = failed + 1 end
local reading_set = {}
for _, t in ipairs(reading) do reading_set[t] = true end
local reading_ok = reading_set["Cold War Europe"] and reading_set["UNESCO World Heritage List"] and not reading_set["Pickpockets"]
print(reading_ok and "ok   " or "FAIL", "Kraków further reading: " .. table.concat(reading, ", "))
if not reading_ok then failed = failed + 1 end
local riga = assert(Download.fetch_page("en", "Riga", true))
local _, riga_next, _, _, _, riga_topics, _, riga_reading = Download.candidates(riga, "en")
local riga_set = {}
for _, t in ipairs(riga_reading) do riga_set[t] = true end
local riga_ok = riga_set["Russian Empire"] and riga_set["Via Baltica"]
print(riga_ok and "ok   " or "FAIL", "Riga further reading: " .. table.concat(riga_reading, ", ") .. " | tips: " .. table.concat(riga_topics, ", ") .. " | go next: " .. table.concat(riga_next, ", "))
if not riga_ok then failed = failed + 1 end
-- the recommended groups per kind
local groups = { { kind = "parts" }, { kind = "around" }, { kind = "region" }, { kind = "parents" }, { kind = "topics" }, { kind = "reading" }, { kind = "related" } }
local function kinds_of(kind)
    local names = {}
    for _, g in ipairs(Download.recommended_groups(kind, groups)) do names[#names + 1] = g.kind end
    return table.concat(names, ",")
end
assert(kinds_of("city") == "parts,around,region,parents,topics,reading", "city")
assert(kinds_of(nil) == "parts,around,region,parents,topics,reading", "unknown is treated like a city")
assert(kinds_of("region") == "parts,parents,topics,reading" and kinds_of("country") == "parts,topics,reading", "region and country")
assert(kinds_of("continent") == "topics,reading" and kinds_of("district") == "parents,topics,reading" and kinds_of("topic") == "", "continent, district, topic")
print(failed == 0 and "done" or "FAILED")
os.exit(failed == 0 and 0 or 1)
