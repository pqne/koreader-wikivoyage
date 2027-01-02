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
dofile((arg[0]:gsub("[^/]*$", "")) .. "fixtures.lua") -- WV_FIXTURES / WV_RECORD: recorded answers instead of the network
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
check(math.abs(progress.done - progress.total) < 1e-6 and progress.total > 0, "progress bar ran to 100% (" .. progress.done .. "/" .. progress.total .. ")")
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
    -- one photo fails (in both sizes): the book is made without it, and a retry fetches only that photo
    local function photo_key(url) return (url:gsub("/%d+px%-", "/", 1)) end
    local failing
    Net.fetch_image = function(url)
        failing = failing or photo_key(url)
        if photo_key(url) == failing then return nil, "rate limit (HTTP 429)" end
        return real(url)
    end
    local one_cache = { pages = {}, images = {} }
    local _, one = Download.run(root, groups, { lang = lang, dir = outdir, images = true, cache = one_cache })
    Net.fetch_image = real
    local _, again = Download.run(root, groups, { lang = lang, dir = outdir, images = true, cache = one_cache })
    check(one and one.failed_images == 1 and again and again.failed_images == 0 and again.downloaded_images == 1,
        "'Retry now' after one failed photo downloads only that photo (" .. tostring(again and again.downloaded_images) .. ")")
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

-- the bar starts from the times the last download measured: with slow photos the pages get less of it; a download that
-- downloaded enough pages and photos reports its times for the next one
if images then
    local function photos_start(speeds)
        local bar = require("wvprogress"):new{ title = "Speeds" }
        local at
        local real_label = bar.setLabel
        bar.setLabel = function(self, text)
            if not at and text:find("^Photo 1 /") then at = self:fraction() end
            return real_label(self, text)
        end
        local _, stats = Download.run(root, groups, { lang = lang, dir = outdir, images = true, progress = bar, speeds = speeds,
            cache = { pages = {}, images = {} } })
        return at, stats
    end
    local fast_at, measured = photos_start({ page_seconds = 1, photo_seconds = 0.1, photo_width = 500 })
    local slow_at = photos_start({ page_seconds = 1, photo_seconds = 3, photo_width = 500 })
    check(fast_at and slow_at and slow_at < fast_at, string.format("the last download's times set the split: photos start at %d%% with fast photos, at %d%% with slow ones",
        math.floor(fast_at * 100), math.floor(slow_at * 100)))
    check(measured and type(measured.speeds) == "table" and measured.speeds.photo_width == 500 and measured.speeds.page_seconds >= 0
        and measured.speeds.photo_seconds >= 0, "a download reports the times it measured for the next one")
end

-- the user stops the download at a photo: "resume" goes on with that photo, "create" makes the book without the rest
if images then
    -- and while it runs the device counts as in use (what keeps auto-suspend and the Kindle's sleep timer waiting)
    local UIManager = require("ui/uimanager")
    local activity = 0
    local function count_activity() activity = activity + 1 end
    UIManager.event_hook:register("InputEvent", count_activity)
    progress._last_awake = nil
    local real_choose, real_label = Download.choose, progress.setLabel
    local function stop_at(n, answer)
        local stopped_once, asked = false, nil
        progress.setLabel = function(self, text)
            if not stopped_once and text:match("^Photo (%d+) /") == tostring(n) then
                stopped_once = true
                self:cancel() -- as the Cancel button does
            end
            return real_label(self, text)
        end
        Download.choose = function(text, options)
            if text:find("interrupted", 1, true) then
                asked = text
                for _i, o in ipairs(options) do
                    if o[2] == answer then return answer end
                end
            end
            return options[1][2]
        end
        local _, stats = Download.run(root, groups, { lang = lang, dir = outdir, images = true, progress = progress })
        progress.setLabel, Download.choose = real_label, real_choose
        return stats, asked
    end
    local resumed, asked = stop_at(5, "resume")
    check(asked and resumed and resumed.failed_images == 0 and resumed.images > 5,
        "after a stop 'resume download' fetches every photo (" .. tostring(resumed and resumed.images) .. ")")
    local created = stop_at(5, "create")
    check(created and created.images == 4 and created.failed_images == resumed.images - 4,
        "'create without them' makes the book with the photos fetched so far (" .. tostring(created and created.images) .. ")")
    local gone = stop_at(5, "cancel")
    progress:resume()
    check(gone == nil, "'cancel' ends the download without a book")
    -- a request that cannot start (fork failed, e.g. memory full) is not a cancel: it is tried again, else the photo fails
    do
        local Trapper = require("ui/trapper")
        local real_run = Trapper.dismissableRunInSubprocess
        local fails, fail_left, at_photo, interrupted = 0, 0, nil, false
        progress.setLabel = function(self, text)
            if at_photo and text:match("^Photo (%d+) /") == tostring(at_photo) then at_photo, fail_left = nil, fails end
            return real_label(self, text)
        end
        Trapper.dismissableRunInSubprocess = function(self, ...)
            if fail_left > 0 then fail_left = fail_left - 1; return false end
            return real_run(self, ...)
        end
        Download.choose = function(text, options)
            if text:find("interrupted", 1, true) then interrupted = true end
            return options[1][2]
        end
        fails, at_photo = 1, 3
        local _, once = Download.run(root, groups, { lang = lang, dir = outdir, images = true, progress = progress })
        check(once and once.failed_images == 0 and not interrupted, "a request that could not start is tried again, not taken for a cancel")
        -- the photos are kept on disk while the book is made, and removed once the book is complete
        local left = 0
        for name in lfs.dir(outdir .. "/wikivoyage-photos") do
            if name ~= "." and name ~= ".." then left = left + 1 end
        end
        check(left == 0, "no photos are left on disk after a complete book")
        fails, at_photo = 2, 3
        local _, twice = Download.run(root, groups, { lang = lang, dir = outdir, images = true, progress = progress })
        check(twice and twice.failed_images == 1 and not interrupted and table.concat(twice.reasons, ","):find("could not start", 1, true),
            "twice not started: that photo fails with its reason, the download goes on (" .. table.concat(twice and twice.reasons or {}, ",") .. ")")
        Trapper.dismissableRunInSubprocess, progress.setLabel, Download.choose = real_run, real_label, real_choose
    end
    UIManager.event_hook:unregister("InputEvent", count_activity)
    check(activity > 0, "a running download counts as activity, so the device does not fall asleep (" .. activity .. " times)")
    progress:show()
    local prevented = UIManager._prevent_standby_count
    progress:close()
    check(UIManager._prevent_standby_count == prevented - 1, "the progress dialog prevents standby while it is shown")
end

-- refresh: the book keeps how its pages were chosen, its pages and its photos; a refresh makes the same book as a new download
-- with that choice, downloading only what is new or changed
do
    local Net = require("wvnet")
    local _, base = Download.run(root, groups, { lang = lang, dir = outdir, images = images, selection = { kinds = kinds } })
    local data = Download.read_book_data(path)
    check(type(data) == "table" and data.root_title == root.title and data.selection.kinds and data.selection.kinds.parts,
        "the book keeps its choice of pages for a refresh")
    -- nothing changed: the book is left as it is (not even written again)
    local inode = lfs.attributes(path, "ino")
    local refreshed, rs = Download.refresh(path, { tmp_dir = outdir })
    check(refreshed == path and rs.up_to_date and rs.pages == base.pages and rs.downloaded_pages == 0,
        "a refresh of an unchanged guide finds it up to date (" .. tostring(rs and rs.pages) .. " pages)")
    check(lfs.attributes(path, "ino") == inode, "an up-to-date guide is not written again")
    -- other settings now: the question lists the differences; the book's settings change nothing, the current ones rebuild
    local real_choose = Download.choose
    local question
    local current = { images = images, cover_shape = "classic" }
    Download.choose = function(text, options) question = text; return options[1][2] end
    local _, kept = Download.refresh(path, { tmp_dir = outdir, current = current })
    check(question and question:find("Cover shape: fits this screen → classic (2:3)", 1, true) and not question:find("Include photos", 1, true) and kept.up_to_date,
        "different settings are asked about (only the ones that differ); keeping the book's changes nothing")
    question = nil
    local _, same = Download.refresh(path, { tmp_dir = outdir, current = { images = images, cover_shape = "screen" } })
    check(question == nil and same.up_to_date, "no question when the settings are the same")
    Download.choose = function(_, options) return options[#options][2] end
    local _, rebuilt = Download.refresh(path, { tmp_dir = outdir, current = current })
    Download.choose = real_choose
    check(rebuilt and not rebuilt.up_to_date and rebuilt.downloaded_pages == 0 and rebuilt.downloaded_images == 0 and rebuilt.images == base.images,
        "the current settings rebuild the book from its own pages and photos (" .. tostring(rebuilt and rebuilt.images) .. " photos)")
    if images then
        -- photos switched off now, and the current settings chosen: the rebuilt book has none
        question = nil
        Download.choose = function(text, options) question = text; return options[#options][2] end
        local _, text_only = Download.refresh(path, { tmp_dir = outdir, current = { images = false, photo_width = 960, cover_shape = "classic" } })
        Download.choose = real_choose
        check(text_only and text_only.images == 0 and text_only.downloaded_pages == 0 and question and not question:find("Photo size", 1, true),
            "the current settings without photos make a book without photos (the photo size is not asked about)")
        local _, back = Download.run(root, groups, { lang = lang, dir = outdir, images = images, selection = { kinds = kinds } })
        check(back, "the book with photos again")
        -- another photo size now, and the current settings chosen: the photos are downloaded again in that size
        -- (the photo bytes are stubbed in the offline tests: the addresses show the size)
        local function photo_widths()
            local widths, seen = {}, {}
            for src in pairs(Download.read_book_data(path).images or {}) do
                local px = src:match("/thumb/.-/(%d+)px%-")
                if px and not seen[px] then seen[px] = true; widths[#widths + 1] = px end
            end
            table.sort(widths)
            return table.concat(widths, ",")
        end
        check(photo_widths() == "500", "a new download fetches 500 px photos by default")
        question = nil
        Download.choose = function(text, options)
            -- the settings question: the current ones; anything else (with a dialog, the parts of the parts are asked about): no
            if not text:find("differ", 1, true) then return options[1][2] end
            question = text
            return options[#options][2]
        end
        -- and the bar: the pages come from the book (next to no time), so the photos to download get most of it; the EPUB
        -- is written below 100%
        local at_photos, at_epub, at_done
        local bar = require("wvprogress"):new{ title = "Refreshing" } -- a new dialog, as for every download in the plugin
        local real_label = bar.setLabel
        bar.setLabel = function(self, text)
            if text:find("^Photo 1 /") and not at_photos then at_photos = self:fraction() end
            if text == "Building EPUB…" then at_epub = self:fraction() end
            if text == "Done" then at_done = self:fraction() end
            return real_label(self, text)
        end
        local _, smaller = Download.refresh(path, { tmp_dir = outdir, progress = bar,
            current = { images = true, photo_width = 330, cover_shape = "screen" } })
        Download.choose = real_choose
        check(at_photos and at_photos < 0.5 and at_epub and at_epub < 0.995 and at_done and at_done > 0.999,
            string.format("progress of a refresh: photos start at %d%%, the EPUB at %d%%, done at 100%%",
                math.floor((at_photos or 0) * 100), math.floor((at_epub or 0) * 100)))
        check(question and question:find("Photo size: 500 px → 330 px", 1, true) and smaller and smaller.downloaded_pages == 0
            and smaller.downloaded_images > 0 and photo_widths() == "330",
            "another photo size downloads the photos again in that size (" .. tostring(smaller and smaller.downloaded_images) .. " photos, "
            .. photo_widths() .. " px)")
        question = nil
        Download.choose = function(text, options) question = text; return options[1][2] end
        local _, same_size = Download.refresh(path, { tmp_dir = outdir, current = { images = true, photo_width = 330, cover_shape = "screen" } })
        Download.choose = real_choose
        check(question == nil and same_size and same_size.up_to_date, "and with that size a refresh is up to date")
    end
    -- guides built with other versions: the book's data is changed as if an older plugin had made it
    local function rewrite_book_data(change)
        local Archiver = require("ffi/archiver")
        local rapidjson = require("rapidjson")
        local reader, files = Archiver.Reader:new(), {}
        assert(reader:open(path))
        for entry in reader:iterate() do
            if entry.mode == "file" and entry.path ~= "mimetype" then
                files[#files + 1] = { path = entry.path, data = reader:extractToMemory(entry.path), store = entry.path:find("^OEBPS/images/") ~= nil }
            end
        end
        reader:close()
        for _i, file in ipairs(files) do
            if file.path == Download.BOOK_DATA then
                local data = rapidjson.decode(file.data)
                change(data)
                file.data = rapidjson.encode(data)
            end
        end
        assert(require("wvepub").write(files, path, Archiver))
    end
    check(Download.older("v0.9.0", "0.12.0") and not Download.older("0.12.0", "0.12.0") and not Download.older("v0.12.1", "0.12.0")
        and not Download.older("0.11.10", "0.11.9"), "versions compare by their numbers")
    -- a guide saved with 0.11.0 (no record of what it was made from): rebuilt once from its own pages
    rewrite_book_data(function(data) data.built = nil end)
    local _, from_011 = Download.refresh(path, { tmp_dir = outdir })
    check(from_011 and not from_011.up_to_date and from_011.downloaded_pages == 0 and from_011.pages == base.pages,
        "a guide saved with 0.11.0 is rebuilt from its own pages")
    local _, after = Download.refresh(path, { tmp_dir = outdir })
    check(after and after.up_to_date, "and is up to date after that")
    -- built with a version that makes books differently (before REBUILD_BEFORE): rebuilt, nothing downloaded
    rewrite_book_data(function(data) data.built.plugin = "v0.11.9" end)
    local _, rebuilt_old = Download.refresh(path, { tmp_dir = outdir })
    check(rebuilt_old and not rebuilt_old.up_to_date and rebuilt_old.downloaded_pages == 0 and rebuilt_old.downloaded_images == 0,
        "a guide from before " .. Download.REBUILD_BEFORE .. " is rebuilt without downloading anything")
    -- built with a newer version that still makes books the same way: up to date
    rewrite_book_data(function(data) data.built.plugin = "v" .. Download.REBUILD_BEFORE end)
    local _, same_way = Download.refresh(path, { tmp_dir = outdir })
    check(same_way and same_way.up_to_date, "a guide from " .. Download.REBUILD_BEFORE .. " on is up to date")
    -- built before the page data or the photos changed: those are downloaded again
    rewrite_book_data(function(data) data.built.plugin = "v0.10.0" end)
    local _, refetched = Download.refresh(path, { tmp_dir = outdir })
    check(refetched and refetched.downloaded_pages == refetched.pages - 1 and refetched.downloaded_images == refetched.images,
        "a guide from before " .. Download.REFETCH_PAGES_BEFORE .. " gets its pages and photos again (" .. tostring(refetched and refetched.downloaded_pages) .. " pages, "
        .. tostring(refetched and refetched.downloaded_images) .. " photos)")
    -- one page changed on the wiki since: only that one is downloaded again
    local changed_title = groups[1].titles[1]
    local real_current = Net.fetch_current_revisions
    Net.fetch_current_revisions = function(...)
        local current, leads_to = real_current(...)
        local target = leads_to[changed_title] or changed_title
        current[target] = (current[target] or 0) + 1
        return current, leads_to
    end
    local _, rs2 = Download.refresh(path, { tmp_dir = outdir })
    Net.fetch_current_revisions = real_current
    check(rs2 and rs2.downloaded_pages == 1 and rs2.pages == base.pages, "a page that changed on the wiki is downloaded again (" .. changed_title .. ")")
    check(Download.read_book_data(path), "the refreshed book can be refreshed again")
    -- the other choices: the recommended book and hand-picked pages are made again the same way
    local all_groups_now = Groups.build(root, lang)
    local recommended = Groups.recommended(Groups.kind(root), all_groups_now)
    local _, rec = Download.run(root, recommended, { lang = lang, dir = outdir, images = false, selection = { recommended = true } })
    local _, rec2 = Download.refresh(path, { tmp_dir = outdir })
    check(rec2 and rec2.pages == rec.pages and rec2.downloaded_pages == 0, "a recommended book is refreshed with the same " .. tostring(rec.pages) .. " pages")
    local picked = Groups.cut(all_groups_now, 3)
    local _, pick = Download.run(root, picked, { lang = lang, dir = outdir, images = false, selection = { titles = Groups.titles(picked) } })
    local _, pick2 = Download.refresh(path, { tmp_dir = outdir })
    check(pick2 and pick2.pages == pick.pages and pick.pages == 4, "hand-picked pages stay the hand-picked ones")
    -- the answer to the photo limit is given again, without asking
    if images then
        Download.choose = function(text, options)
            if text:find("photo", 1, true) then return false end -- "only"
            return options[1][2]
        end
        local _, limited = Download.run(root, groups, { lang = lang, dir = outdir, images = true, max_photos_page = 2, selection = { kinds = kinds }, progress = progress })
        local asked = 0
        Download.choose = function(_, options) asked = asked + 1; return options[#options][2] end
        -- a changed page makes it a rebuild, in which the stored answers are used
        real_current = Net.fetch_current_revisions
        Net.fetch_current_revisions = function(...)
            local cur, leads_to = real_current(...)
            local t = groups[1].titles[1]
            cur[leads_to[t] or t] = (cur[leads_to[t] or t] or 0) + 1
            return cur, leads_to
        end
        local _, again = Download.refresh(path, { tmp_dir = outdir, progress = progress })
        Net.fetch_current_revisions = real_current
        Download.choose = real_choose
        check(asked == 0 and again and again.left_out_images == limited.left_out_images and again.left_out_images > 0,
            "a refresh gives the stored answers (photo limit: " .. tostring(again and again.left_out_images) .. " left out, asked " .. asked .. " times)")
    end
    -- parts added on the wiki after the book was made (simulated: a book with only the first part of its choice) come in
    local parts = Groups.of_kinds(groups, { parts = true })
    if parts[1] and #parts[1].titles >= 2 then
        local older = { Groups.with_titles(parts[1], { parts[1].titles[1] }) }
        local _, old = Download.run(root, older, { lang = lang, dir = outdir, images = false, selection = { kinds = { parts = true } } })
        local _, rs3 = Download.refresh(path, { tmp_dir = outdir })
        check(rs3 and rs3.pages == 1 + #parts[1].titles and rs3.downloaded_pages == #parts[1].titles - 1,
            "a refresh brings in the parts that are new since (" .. tostring(old and old.pages) .. " -> " .. tostring(rs3 and rs3.pages) .. " pages)")
    end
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
