-- The kind of real pages, and the groups of Kraków and Riga (KOReader's LuaJIT, needs network access; the grouping rules
-- themselves are unit tested):
--   ./luajit kinds.lua /path/to/wikivoyage.koplugin /out/dir
local plugin, outdir = arg[1], arg[2]
package.path = plugin .. "/?.lua;" .. package.path
require("setupkoenv")
G_defaults = require("luadefaults"):open()
G_reader_settings = require("luasettings"):open(outdir .. "/settings.reader.lua")
require("document/canvascontext"):init(require("device"))

local Download = require("wvdownload")
local Groups = require("wvgroups")
local expected = {
    ["Kraków"] = "city", ["New York City"] = "city", ["Małopolskie"] = "region", ["Poland"] = "country",
    ["Europe"] = "continent", ["Kraków/Old Town"] = "district", ["Tipping"] = "topic",
}
local failed = 0
for _, title in ipairs({ "Kraków", "New York City", "Małopolskie", "Poland", "Europe", "Kraków/Old Town", "Tipping" }) do
    local page = assert(Download.fetch_page("en", title))
    local kind = Groups.kind(page)
    local ok = kind == expected[title]
    if not ok then failed = failed + 1 end
    print(string.format("%s %-18s kind=%s (expected %s)", ok and "ok  " or "FAIL", title, tostring(kind), expected[title]))
end
-- the travel topics linked from Kraków
local krakow = assert(Download.fetch_page("en", "Kraków", true))
local c = Groups.candidates(krakow, "en")
local topics, parents, reading = c.topics, c.parents, c.reading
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
local rc = Groups.candidates(riga, "en")
local riga_next, riga_topics, riga_reading = rc.around, rc.topics, rc.reading
local riga_set = {}
for _, t in ipairs(riga_reading) do riga_set[t] = true end
local riga_ok = riga_set["Russian Empire"] and riga_set["Via Baltica"]
print(riga_ok and "ok   " or "FAIL", "Riga further reading: " .. table.concat(riga_reading, ", ") .. " | tips: " .. table.concat(riga_topics, ", ") .. " | go next: " .. table.concat(riga_next, ", "))
if not riga_ok then failed = failed + 1 end
-- other editions: the kind and the parent pages through the English articles, the travel topics through English titles
for _, case in ipairs({ { "de", "Krakau" }, { "fr", "Cracovie" }, { "es", "Cracovia" }, { "nl", "Krakau" } }) do
    local page = Download.fetch_page(case[1], case[2], true)
    local oc = page and Groups.candidates(page, case[1])
    local kind = page and Groups.kind(page)
    local ok = kind == "city" and oc and #oc.parents >= 1
    if not ok then failed = failed + 1 end
    print(string.format("%s %s %s: kind=%s, parents: %s | topics: %s | reading: %s", ok and "ok  " or "FAIL", case[1], case[2], tostring(kind),
        oc and table.concat(oc.parents, ", ") or "-", oc and table.concat(oc.topics, ", ") or "-", oc and table.concat(oc.reading, ", ") or "-"))
end
-- phrasebooks from the country of the page (the Talk section of the English country page)
for _, case in ipairs({ { "en", "Kraków", "Polish phrasebook" }, { "en", "Riga", "Latvian phrasebook" }, { "en", "Poland", "Polish phrasebook" }, { "de", "Krakau", nil } }) do
    local page = Download.fetch_page(case[1], case[2], true)
    local books = page and Groups.candidates(page, case[1]).phrasebook or {}
    local ok = #books >= 1 and (not case[3] or books[1] == case[3])
    if not ok then failed = failed + 1 end
    print(string.format("%s %s %s: phrasebooks %s", ok and "ok  " or "FAIL", case[1], case[2], table.concat(books, ", ")))
end
print(failed == 0 and "done" or "FAILED")
os.exit(failed == 0 and 0 or 1)
