-- Integration test in KOReader's own LuaJIT (real json, ffi/archiver, crengine, Trapper unwrapped).
-- Usage (from the KOReader directory, with HOME pointing at a scratch dir):
--   ./luajit /path/to/integration.lua /path/to/wikivoyage.koplugin /scratch/out [Title ...]
-- Needs network access to wikivoyage.org.
local plugin, outdir = arg[1], arg[2]
local root_title = arg[3] or "Frankfurt"
package.path = plugin .. "/?.lua;" .. package.path
require("setupkoenv")
G_defaults = require("luadefaults"):open()
G_reader_settings = require("luasettings"):open(outdir .. "/settings.reader.lua")

require("document/canvascontext"):init(require("device")) -- same order as reader.lua
local Download = require("wvdownload")
local lfs = require("libs/libkoreader-lfs")

local function check(cond, msg)
    if not cond then error("FAIL: " .. msg, 2) end
    print("ok   " .. msg)
end

local lang = os.getenv("WV_LANG") or "en"
if os.getenv("WV_DPI") then require("device").screen:setDPI(tonumber(os.getenv("WV_DPI"))) end -- the cover must not depend on it
local root, err = Download.fetch_page(lang, root_title, true)
check(root, "fetch root page " .. root_title .. " " .. tostring(err))
local sub, go_next, region, other, region_title = Download.candidates(root, lang)
print(string.format("subpages: %d, go next: %d, region %s: %d, other links: %d", #sub, #go_next, tostring(region_title), #region, #other))
print("region: " .. table.concat(region, ", "))
print("go next: " .. table.concat(go_next, ", "))
check(#sub + #go_next + #region + #other > 0, "page has linked pages")

local groups = {
    { label = "Parts of " .. root.title, desc = "districts and parts", titles = sub },
    { label = "Around " .. root.title, desc = "nearby destinations", titles = go_next },
}
if os.getenv("WV_REGION") == "1" then groups[#groups + 1] = { label = "More from " .. tostring(region_title), desc = "more from " .. tostring(region_title), titles = region } end
local extra = {}
for i = 1, math.min(tonumber(os.getenv("WV_OTHER") or 0), #other) do extra[#extra + 1] = other[i] end
if #extra > 0 then groups[#groups + 1] = { label = "Other linked pages", titles = extra } end
local images = os.getenv("WV_IMAGES") == "1"
local progress = require("wvprogress"):new{ title = "Downloading " .. root.title }
local path, stats = Download.run(root, groups, { lang = lang, dir = outdir, images = images, progress = progress })
check(progress.done == progress.total and progress.total > 3, "progress bar ran to 100% (" .. progress.done .. "/" .. progress.total .. ")")
check(path, "download run " .. tostring(stats))
print(require("rapidjson") and "" or "", path, lfs.attributes(path, "size"))
for k, v in pairs(stats) do print("  stat", k, type(v) == "table" and table.concat(v, ",") or v) end

-- cover without a photo and with a long title
local Cover = require("wvcover")
local plain = Cover.render({ title = "Bosnia and Herzegovina: Sarajevo and the surrounding mountains", lines = { "Parts of Sarajevo", "Around Sarajevo", "More from Federation of Bosnia and Herzegovina" }, footer = "Wikivoyage", tmp = outdir .. "/cover.tmp.jpg" })
check(plain and #plain > 1000, "cover without photo")
local f = assert(io.open(outdir .. "/cover-nophoto.jpg", "wb")); f:write(plain); f:close()

local DocumentRegistry = require("document/documentregistry")
local doc = DocumentRegistry:openDocument(path)
check(doc, "crengine opens the EPUB")
doc:render()
local cover_bb = doc:getCoverPageImage()
check(cover_bb, "crengine finds the cover image")
cover_bb:writeToFile(outdir .. "/cover-check.jpg", "jpg", 85)
print("cover:", cover_bb:getWidth() .. "x" .. cover_bb:getHeight())
local props = doc:getProps()
print("props:", props.title, "|", props.series, "|", props.language, "|", props.description)
check(props.series == "Wikivoyage", "crengine reads the series")
check(#sub + #go_next == 0 or tostring(props.description):find("including", 1, true), "description names the groups")
print("pages:", doc:getPageCount())
local toc = doc:getToc()
print("toc entries:", #toc)
for i = 1, math.min(#toc, 12) do print("  toc", toc[i].depth, toc[i].title, toc[i].page) end
check(doc:getPageCount() > 5, "book has pages")

-- Render some pages as PNG for a visual check and count internal/external links.
local Blitbuffer = require("ffi/blitbuffer")
local Geom = require("ui/geometry")
local w, h = 758, 1024
doc:setViewDimen(Geom:new{ w = w, h = h })
doc:setFontSize(22)
doc:render()
local npages = doc:getPageCount()
local internal, external, shots = 0, 0, {}
for n in (os.getenv("WV_SHOT") or "1,2,3"):gmatch("%d+") do shots[tonumber(n)] = true end
for n = 1, npages do
    doc:gotoPage(n)
    for _, link in ipairs(doc:getPageLinks() or {}) do
        if link.section then internal = internal + 1 elseif link.uri then external = external + 1 end
    end
    if shots[n] then
        local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB32)
        bb:fill(Blitbuffer.COLOR_WHITE)
        doc:drawCurrentViewByPage(bb, 0, 0, Geom:new{ x = 0, y = 0, w = w, h = h }, n)
        bb:writePNG(string.format("%s/page%03d.png", outdir, n))
    end
end
print(string.format("rendered pages: %d, internal links: %d, external links: %d", npages, internal, external))
doc:close()
