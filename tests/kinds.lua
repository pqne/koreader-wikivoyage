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
-- the recommended groups per kind
local groups = { { kind = "parts" }, { kind = "around" }, { kind = "region" }, { kind = "related" } }
local function kinds_of(kind)
    local names = {}
    for _, g in ipairs(Download.recommended_groups(kind, groups)) do names[#names + 1] = g.kind end
    return table.concat(names, ",")
end
assert(kinds_of("city") == "parts,around,region", "city")
assert(kinds_of(nil) == "parts,around,region", "unknown is treated like a city")
assert(kinds_of("region") == "parts" and kinds_of("country") == "parts", "region and country")
assert(kinds_of("continent") == "" and kinds_of("topic") == "" and kinds_of("district") == "", "page alone")
print(failed == 0 and "done" or "FAILED")
os.exit(failed == 0 and 0 or 1)
