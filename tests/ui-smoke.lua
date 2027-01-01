-- Builds the plugin's real menus (no event loop), paints them offscreen and writes PNGs.
-- Usage (from the KOReader directory, HOME pointing at a scratch dir):
--   ./luajit ui-smoke.lua /path/to/wikivoyage.koplugin /scratch/out [Title]
-- Needs network access to wikivoyage.org for the page views.
local plugin, outdir = arg[1], arg[2]
local title = arg[3] or "Frankfurt"
package.path = plugin .. "/?.lua;" .. package.path
require("setupkoenv")
G_defaults = require("luadefaults"):open()
G_reader_settings = require("luasettings"):open(outdir .. "/settings.reader.lua")
require("document/canvascontext"):init(require("device"))
dofile((arg[0]:gsub("[^/]*$", "")) .. "fixtures.lua") -- WV_FIXTURES / WV_RECORD: recorded answers instead of the network
if os.getenv("WV_LANG") then require("gettext").changeLang(os.getenv("WV_LANG")) end -- e.g. de_DE: look at a translation

local Blitbuffer = require("ffi/blitbuffer")
local Screen = require("device").screen
local UIManager = require("ui/uimanager")

local shown = {}
UIManager.show = function(_, widget) shown[#shown + 1] = widget end
UIManager.close = function() end

local Wikivoyage = dofile(plugin .. "/main.lua")
local registered
local ui = { menu = { registerToMainMenu = function(_, w) registered = w end } }
local wv = Wikivoyage:new{ ui = ui, settings_file = outdir .. "/wikivoyage-test.lua" }
local items = {}
wv:addToMainMenu(items)
assert(items.wikivoyage and items.wikivoyage.callback, "main menu entry")
print("ok   main menu entry registered:", registered == wv)

local function shot(name)
    local bb = Blitbuffer.new(Screen:getWidth(), Screen:getHeight(), Blitbuffer.TYPE_BBRGB32)
    bb:fill(Blitbuffer.COLOR_WHITE)
    wv.menu:paintTo(bb, 0, 0)
    bb:writePNG(string.format("%s/ui-%s.png", outdir, name))
    print("ok   painted", name, "items:", #wv.menu.item_table, "paths:", #wv.menu.paths)
end

wv:showHome()
assert(wv.menu, "menu created")
shot("1-home")
-- without an open guide the first entry leads to the saved guides (to refresh them)
do
    local first = wv.menu.item_table[1]
    assert(first.text == "Refresh saved guides…", "the first entry of the start screen refreshes saved guides: " .. tostring(first.text))
    first.callback()
    assert(wv.menu.title == "Refresh saved guides" or #wv.menu.item_table == 0, "the list of saved guides opens")
    print("ok   refresh entry:", first.text, "->", #wv.menu.item_table, "guides")
    wv.menu:onReturn()
end
-- the About entry (last on the start screen): version, licenses, project page
do
    local about = wv.menu.item_table[#wv.menu.item_table]
    assert(about.text == "About", "About is the last entry of the start screen")
    about.callback()
    local viewer = shown[#shown]
    assert(viewer.text:find("Wikivoyage for KOReader v%d") and viewer.text:find("AGPL", 1, true) and viewer.text:find("CC BY-SA", 1, true),
        "About shows the version and the licenses")
    local bb = Blitbuffer.new(Screen:getWidth(), Screen:getHeight(), Blitbuffer.TYPE_BBRGB32)
    bb:fill(Blitbuffer.COLOR_WHITE)
    viewer:paintTo(bb, 0, 0)
    bb:writePNG(outdir .. "/ui-about.png")
    print("ok   about:", viewer.text:match("^[^\n]*"))
end
-- the subtitles are one line between the title bar's icons: the fixed ones fit in every language (with a tenth to spare
-- for other screens and fonts)
do
    local TextWidget = require("ui/widget/textwidget")
    local sub = wv.menu.title_bar.subtitle_widget
    local room = math.floor(sub.max_width * 0.9)
    local subtitles = { "Downloads only what changed.", "%1 related pages", "No linked pages" }
    local texts = { en = subtitles }
    for path in io.popen('ls "' .. plugin .. '/l10n"'):lines() do
        local lang = path:match("^(%a+)%.po$")
        if lang then
            local po = io.open(plugin .. "/l10n/" .. path):read("*a")
            texts[lang] = {}
            for _i, id in ipairs(subtitles) do
                local str = po:match('\nmsgid "' .. id:gsub("%p", "%%%0") .. '"\nmsgstr "([^"]*)"')
                texts[lang][#texts[lang] + 1] = str ~= "" and str or id
            end
        end
    end
    local too_long = {}
    for lang, list in pairs(texts) do
        for _i, text in ipairs(list) do
            local w = TextWidget:new{ text = text:gsub("%%1", "999"), face = sub.face }
            if w:getSize().w > room then too_long[#too_long + 1] = lang .. ": " .. text end
            w:free()
        end
    end
    assert(#too_long == 0, "subtitles too long for the title bar (" .. room .. " px): " .. table.concat(too_long, " | "))
    print("ok   the subtitles fit in the title bar in every language (" .. room .. " px)")
end
-- the photo size (shown with photos on): fit this screen by default, tapping cycles through the sizes
do
    local function item(prefix)
        for _i, it in ipairs(wv.menu.item_table) do
            if it.text:sub(1, #prefix) == prefix then return it end
        end
    end
    local photos_were_on = wv:withImages()
    if not photos_were_on then item("Include photos").callback() end
    local seen = { item("Photo size").text }
    for _i = 1, 5 do
        item("Photo size").callback()
        seen[#seen + 1] = item("Photo size").text
    end
    local fit = "Photo size: fit this screen (" .. wv:photoWidth() .. " px)"
    assert(seen[1] == fit and seen[2] == "Photo size: S (330 px)" and seen[3] == "Photo size: M (500 px)"
        and seen[4] == "Photo size: L (960 px)" and seen[5] == "Photo size: XL (1280 px)" and seen[6] == fit,
        "photo size cycles: " .. table.concat(seen, " | "))
    wv.settings:saveSetting("photo_size", "huge")
    assert(wv:photoSize() == "screen", "an unknown stored size counts as fit this screen")
    wv.settings:delSetting("photo_size")
    if not photos_were_on then item("Include photos").callback() end
    print("ok   photo size:", table.concat(seen, " -> "))
end

local Download = require("wvdownload")
local page = assert(Download.fetch_page("en", title, true))
wv:showView(function() wv:viewPage(page) end)
assert(os.getenv("WV_LANG") or wv.menu.item_table[1].text:find("Recommended", 1, true), "the recommended book is the first entry of a city page")
print("ok   recommended entry:", wv.menu.item_table[1].text, wv.menu.item_table[1].mandatory)
shot("2-page")

local Groups = require("wvgroups")
local groups = Groups.build(page, "en")
local sub = Groups.titles(Groups.of_kinds(groups, { parts = true }))
local state = { selected = {} }
for _, t in ipairs(sub) do state.selected[t] = true end
wv:showView(function() wv:viewChoose(page, groups, state) end)
shot("3-choose")
-- toggle the first unselected entry (item index 2 + position)
wv.menu.item_table[#sub + 3].callback()
shot("4-choose-toggled")
assert(wv.menu.item_table[#sub + 3].text:find("☑"), "toggle selects entry")

-- return arrow goes back to the page view
wv.menu:onReturn()
assert(wv.current_view, "view restored")
shot("5-back-on-page")
wv.menu:onReturn()
shot("6-back-on-home")
assert(#wv.menu.paths == 0, "history empty at home")

wv:viewResults("frankfurt", { { title = "Frankfurt", snippet = "A city." }, { title = "Frankfurt Airport", snippet = "An airport." } })
shot("7-results")
-- the progress dialog at three stages
local Progress = require("wvprogress")
local pg = Progress:new{ title = "Downloading Kraków" }
local function pshot(name)
    local bb = Blitbuffer.new(Screen:getWidth(), Screen:getHeight(), Blitbuffer.TYPE_BBRGB32)
    bb:fill(Blitbuffer.COLOR_WHITE)
    pg:paintTo(bb, 0, 0)
    bb:writePNG(string.format("%s/ui-progress-%s.png", outdir, name))
    print("ok   painted progress", name)
end
pg:setTotal(28)
pg:setLabel("Page 1 / 25: Kraków/Old Town")
pshot("1-start")
pg:advance(12)
pg:setLabel("Page 13 / 25: Wieliczka")
pshot("2-pages")
local before_correction = pg:fraction()
pg:addTotal(120)
assert(math.abs(pg:fraction() - before_correction) < 1e-9, "a correction of the total does not move the bar")
pg:advance(30)
assert(pg:fraction() > before_correction + 0.05, "after the correction the bar keeps running (it does not wait for the work to catch up)")
print("ok   bar after the correction:", pg:fraction())
pg:setLabel("Photo 18 / 120")
pshot("3-photos")
pg:cancel()
assert(pg:isCancelled(), "cancel sets the flag")
pg:resume()
assert(not pg:isCancelled(), "resume clears the flag")
-- a question during the download: closing it without a button (a tap outside) is the first option, and counts once
do
    local result
    local co = coroutine.create(function() result = Download.choose("Question?", { { "Skip", "skip" }, { "Add", "add" } }) end)
    coroutine.resume(co)
    local dialog = shown[#shown]
    assert(dialog.tap_close_callback, "the question can be closed without a button")
    dialog.tap_close_callback()
    assert(result == "skip", "closing the question means the first option (" .. tostring(result) .. ")")
    dialog.tap_close_callback() -- a second close must not resume the (finished) download again
    assert(coroutine.status(co) == "dead", "the download went on once")
    print("ok   a closed question continues the download with the first option")
end
-- the prompt when a selection is over the page limit, and the start screen with the limits together
do
    wv.settings:saveSetting("max_pages", 20)
    wv:download(page, groups)
    local dialog = shown[#shown]
    assert(dialog.title:find("your limit is 20 pages", 1, true), "page limit prompt")
    local bb = Blitbuffer.new(Screen:getWidth(), Screen:getHeight(), Blitbuffer.TYPE_BBRGB32)
    bb:fill(Blitbuffer.COLOR_WHITE)
    dialog:paintTo(bb, 0, 0)
    bb:writePNG(outdir .. "/ui-page-limit.png")
    wv.settings:saveSetting("images", true)
    wv:showHome()
    shot("8-home-with-photo-limits")
    print("ok   painted page limit prompt and the start screen")
end

-- the dialog after a download with failures
wv:showFailure('Saved "Kraków" with 41 pages.\nNot downloaded (2): Wieliczka, Tarnów\n5 photos could not be downloaded.\nReason: rate limit (HTTP 429)', {
    retry = function() end, open = function() end, delete = function() end,
})
do
    local dialog = shown[#shown]
    local bb = Blitbuffer.new(Screen:getWidth(), Screen:getHeight(), Blitbuffer.TYPE_BBRGB32)
    bb:fill(Blitbuffer.COLOR_WHITE)
    dialog:paintTo(bb, 0, 0)
    bb:writePNG(outdir .. "/ui-failure.png")
    print("ok   painted failure dialog")
end
print("done")
