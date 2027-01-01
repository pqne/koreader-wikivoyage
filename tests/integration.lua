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
local Groups = require("wvgroups")
local c = Groups.candidates(root, lang)
local sub, go_next, region, other, region_title = c.parts, c.around, c.region, c.related, c.region_title
print(string.format("subpages: %d, go next: %d, region %s: %d, other links: %d", #sub, #go_next, tostring(region_title), #region, #other))
print("region: " .. table.concat(region, ", "))
print("go next: " .. table.concat(go_next, ", "))
check(#sub + #go_next + #region + #other > 0, "page has linked pages")
if root_title == "Riga" then
    local set = {}
    for _, t in ipairs(sub) do set[t] = true end
    check(set["Vecrīga"] and set["Riga Centrs"], "the districts of Riga (no subpages) are found through the guide hierarchy: " .. table.concat(sub, ", "))
end

-- the groups as the page view makes them: the parts and the Go next destinations, the region and some related pages on request
local all_groups = Groups.build(root, lang)
local kinds = { parts = true, around = true, region = os.getenv("WV_REGION") == "1" }
local groups = Groups.of_kinds(all_groups, kinds)
local n_other = tonumber(os.getenv("WV_OTHER") or 0)
if n_other > 0 then
    local related = Groups.of_kinds(all_groups, { related = true })[1]
    if related then groups[#groups + 1] = Groups.cut({ related }, n_other)[1] end
end
local images = os.getenv("WV_IMAGES") == "1"
local progress = require("wvprogress"):new{ title = "Downloading " .. root.title }
local last_fraction, monotonic = 0, true
local set_label = progress.setLabel
progress.setLabel = function(self, text) -- the bar must never move backwards (the photo count is only known late)
    local f = self:fraction()
    if f < last_fraction - 1e-9 then monotonic = false end
    last_fraction = f
    return set_label(self, text)
end
local path, stats = Download.run(root, groups, { lang = lang, dir = outdir, images = images, progress = progress })
check(monotonic, "the bar never moved backwards")
check(math.abs(progress.done - progress.total) < 1e-6 and progress.total > 3, "progress bar ran to 100% (" .. progress.done .. "/" .. progress.total .. ")")
check(path, "download run " .. tostring(stats))
print(require("rapidjson") and "" or "", path, lfs.attributes(path, "size"))
for k, v in pairs(stats) do print("  stat", k, type(v) == "table" and table.concat(v, ",") or v) end

-- cover without a photo and with a long title
local Cover = require("wvcover")
local plain = Cover.render({ title = "Bosnia and Herzegovina: Sarajevo and the surrounding mountains", lines = { "Parts of Sarajevo", "Around Sarajevo", "More in Federation of Bosnia and Herzegovina" }, footer = "Wikivoyage", tmp = outdir .. "/cover.tmp.jpg" })
check(plain and #plain > 1000, "cover without photo")
local f = assert(io.open(outdir .. "/cover-nophoto.jpg", "wb")); f:write(plain); f:close()

-- a second download from the same page view must work (the first one used to free the page's html), and the page view
-- (candidates) must still work afterwards
do
    local again = Download.run(root, groups, { lang = lang, dir = outdir, images = false })
    check(again, "a second download from the same page works")
    local s2 = Groups.candidates(root, lang)
    check(type(s2.parts) == "table", "the page view still works after downloads")
end

-- photos: the 500 px thumbnail fails, the size the page shows is the fallback; all sizes failing leaves failures that a retry
-- (with the cache) fetches again
if images then
    local Net = require("wvnet")
    local real = Net.fetch_image
    Net.fetch_image = function(url)
        if url:find("/500px%-") then return nil, "rate limit (HTTP 429)" end
        return real(url)
    end
    local _, fb = Download.run(root, groups, { lang = lang, dir = outdir, images = true })
    check(type(fb) == "table" and fb.images > fb.failed_images, "the fallback size is used when the 500 px thumbnail fails; photos the page already shows at 500 px have no fallback (" .. (type(fb) == "table" and (fb.failed_images .. " failed, " .. fb.images .. " ok") or tostring(fb)) .. ")")
    Net.fetch_image = function() return nil, "rate limit (HTTP 429)" end
    local cache = { pages = {}, images = {} }
    local _, failed = Download.run(root, groups, { lang = lang, dir = outdir, images = true, cache = cache })
    check(failed and failed.failed_images > 0 and failed.reasons[1] == "rate limit (HTTP 429)", "failed photos are counted with their reason")
    Net.fetch_image = real
    local _, retried = Download.run(root, groups, { lang = lang, dir = outdir, images = true, cache = cache })
    check(retried and retried.failed_images == 0, "a retry with the cache fetches the missing photos")
end

-- the photo limits: over the limit the user is asked; "only N" leaves the rest out, "all" downloads everything
if images then
    local real_choose = Download.choose
    local asked, question = 0, nil
    -- only the photo question is counted (the parts of the parts are skipped here)
    local function photo_question(text) return text:find("photo", 1, true) ~= nil end
    Download.choose = function(text, options)
        if photo_question(text) then asked = asked + 1; question = text end
        return options[1][2]
    end
    local _, limited = Download.run(root, groups, { lang = lang, dir = outdir, images = true, max_photos_page = 2, progress = progress })
    check(asked == 1 and limited.left_out_images > 0 and limited.failed_images == 0, "over the photo limit the user is asked once; 'only N' leaves the rest out (" .. tostring(limited.left_out_images) .. " left out)")
    check(question:find("2 per page", 1, true) and not question:find("inf", 1, true), "the question names only the limit that is set: " .. question:match("^[^\n]*"))
    Download.choose = function(text, options) return photo_question(text) and options[#options][2] or options[1][2] end
    local _, all = Download.run(root, groups, { lang = lang, dir = outdir, images = true, max_photos_page = 2, progress = progress })
    check(all.left_out_images == 0 and all.images > limited.images, "'all' downloads every photo")
    Download.choose = real_choose
end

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
print("keywords:", tostring(props.keywords))
check(tostring(props.keywords):find(root.title, 1, true), "crengine reads the keywords (subjects)")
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
