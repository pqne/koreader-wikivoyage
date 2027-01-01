-- The "Go next" section is found on a city page of every language the plugin offers (needs network access):
--   ./luajit gonext.lua /path/to/wikivoyage.koplugin /out/dir
local plugin, outdir = arg[1], arg[2]
package.path = plugin .. "/?.lua;" .. package.path
require("setupkoenv")
G_defaults = require("luadefaults"):open()
G_reader_settings = require("luasettings"):open(outdir .. "/settings.reader.lua")
require("document/canvascontext"):init(require("device"))

local Download = require("wvdownload")
local cities = {
    en = "Riga", de = "Hamburg", es = "Sevilla", fr = "Lyon", it = "Firenze", pl = "Poznań", pt = "Rio de Janeiro", nl = "Rotterdam",
}
local failed = 0
for _, lang in ipairs({ "en", "de", "es", "fr", "it", "pl", "pt", "nl" }) do
    local page, err = Download.fetch_page(lang, cities[lang], false)
    local go_next
    if page then go_next = require("wvgroups").candidates(page, lang).around end
    local ok = go_next and #go_next >= 2
    if not ok then failed = failed + 1 end
    print(string.format("%s %s %-9s go next: %s", ok and "ok  " or "FAIL", lang, cities[lang],
        page and table.concat(go_next, ", ", 1, math.min(#go_next, 5)) or tostring(err)))
end
print(failed == 0 and "done" or "FAILED")
os.exit(failed == 0 and 0 or 1)
