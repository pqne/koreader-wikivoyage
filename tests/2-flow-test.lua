-- KOReader user patch for the emulator (copy to <koreader>/patches/): drives the plugin through a real reader session.
-- Opens an external wikivoyage link dialog, loads a page, downloads a bundle, opens it, and takes screenshots into WV_OUT.
-- Run: WV_OUT=/scratch/out SDL_VIDEODRIVER=dummy ./luajit reader.lua some.epub   (kill after ~90 s)
local UIManager = require("ui/uimanager")
local logger = require("logger")
local out = os.getenv("WV_OUT") or "/tmp"

local function shot(name)
    local Screen = require("device").screen
    Screen:shot(out .. "/flow-" .. name .. ".png")
    logger.info("FLOWTEST shot", name)
end

local function step(delay, name, fn)
    UIManager:scheduleIn(delay, function()
        logger.info("FLOWTEST step", name)
        local ok, err = xpcall(fn, debug.traceback)
        if not ok then logger.warn("FLOWTEST error in " .. name .. ": " .. tostring(err)) end
    end)
end

local ReaderUI = require("apps/reader/readerui")
local url = "https://en.wikivoyage.org/wiki/Frankfurt/Altstadt#Eat"
local plugin

step(6, "external link dialog", function()
    local ui = ReaderUI.instance
    plugin = ui.wikivoyage
    assert(plugin, "plugin instance on ReaderUI")
    ui.link:onGoToExternalLink(url)
    UIManager:forceRePaint()
    shot("1-external-dialog")
end)

step(9, "press Open in Wikivoyage", function()
    local link = ReaderUI.instance.link
    local button = link._external_link_buttons["46_wikivoyage"](link, url)
    local show, title = button.show_in_dialog_func()
    logger.info("FLOWTEST button shown:", show, title)
    button.callback()
end)

step(25, "page view", function()
    UIManager:forceRePaint()
    shot("2-page-view")
    assert(plugin.menu, "menu open")
    local items = plugin.menu.item_table
    logger.info("FLOWTEST page view items", #items, items[1].text)
    -- the page alone ("Save this page only" / "Save this page as EPUB"): a single page, no confirmation
    for _, item in ipairs(items) do
        if item.text:find("Save this page", 1, true) then item.callback() break end
    end
end)

step(26.5, "progress while downloading", function()
    UIManager:forceRePaint()
    shot("3a-progress")
    logger.info("FLOWTEST progress present:", plugin.current_progress ~= nil)
end)

step(50, "download result", function()
    UIManager:forceRePaint()
    shot("3-saved-dialog")
end)

-- a second download of several pages, cancelled with the Cancel button after a few seconds
step(52, "close the saved dialog and start a bigger download", function()
    local Trapper = require("ui/trapper")
    local Download = require("wvdownload")
    -- the saved dialog is the topmost widget: close it like a tap on "Later"
    local top = UIManager._window_stack[#UIManager._window_stack].widget
    if top and top.cancel_callback or top and top.ok_callback then UIManager:close(top) end
    Trapper:wrap(function()
        local page = Download.fetch_page("en", "Frankfurt")
        local other = require("wvgroups").candidates(page, "en").related
        local titles = {}
        for i = 1, math.min(25, #other) do titles[i] = other[i] end
        plugin:runDownload(page, { { label = "Other", titles = titles } })
    end)
end)

step(56, "progress of the bigger download", function()
    shot("4a-progress-running")
end)

step(58, "cancel with the Cancel button", function()
    logger.info("FLOWTEST cancelling:", plugin.current_progress ~= nil)
    if plugin.current_progress then plugin.current_progress.cancel_button.callback() end
end)

step(64, "after the cancel", function()
    shot("4b-after-cancel")
    logger.info("FLOWTEST progress gone:", plugin.current_progress == nil)
end)
