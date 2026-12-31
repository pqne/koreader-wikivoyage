-- Renders sample covers for a visual check (KOReader's LuaJIT, like the other KOReader tests):
--   ./luajit cover-preview.lua /path/to/wikivoyage.koplugin /out/dir /path/to/photo.jpg
local plugin, outdir, photo_path = arg[1], arg[2], arg[3]
package.path = plugin .. "/?.lua;" .. package.path
require("setupkoenv")
G_defaults = require("luadefaults"):open()
G_reader_settings = require("luasettings"):open(outdir .. "/settings.reader.lua")
require("document/canvascontext"):init(require("device"))
if os.getenv("WV_DPI") then require("device").screen:setDPI(tonumber(os.getenv("WV_DPI"))) end

local Cover = require("wvcover")
local f = photo_path and io.open(photo_path, "rb")
local photo = f and f:read("*a")
if f then f:close() end

local samples = {
    { name = "krakow", title = "Kraków", lines = { "Parts of Kraków", "Around Kraków", "More from Małopolskie" }, footer = "Wikivoyage" },
    { name = "three", title = "Kraków", lines = { "Parts of Kraków", "Around Kraków", "More from Małopolskie" }, footer = "Wikivoyage" },
    { name = "single", title = "Kraków/Old Town", lines = {}, footer = "Wikivoyage" },
    { name = "long", title = "Bosnia and Herzegovina: Sarajevo and the surrounding mountains", lines = { "Parts of Sarajevo", "Around Sarajevo", "More from Federation of Bosnia and Herzegovina" }, footer = "Wikivoyage · DE" },
}
-- classic 2:3 (no ratio) and the shapes of real e-ink screens: 3:4 (0.75), 0.74 (1072x1448) and 9:16 clamped to 0.62..0.78
local shapes = { { "classic", nil }, { "r075", 0.75 }, { "r062", 0.5625 } }
for _, shape in ipairs(shapes) do
 for _, sample in ipairs(samples) do
    for _, with_photo in ipairs({ true, false }) do
        if photo or not with_photo then
            local data = Cover.render({ title = sample.title, lines = sample.lines, footer = sample.footer, photo = with_photo and photo or nil, ratio = shape[2], tmp = outdir .. "/cover.tmp.jpg" })
            assert(data and #data > 1000, "cover " .. sample.name)
            local out = assert(io.open(string.format("%s/cover-%s-%s-%s.jpg", outdir, sample.name, with_photo and "photo" or "plain", shape[1]), "wb"))
            out:write(data)
            out:close()
        end
    end
 end
end
print("done")
