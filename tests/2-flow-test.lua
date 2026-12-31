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
    items[1].callback() -- Save this page as EPUB (single page, no confirm)
end)

step(50, "download result", function()
    UIManager:forceRePaint()
    shot("3-saved-dialog")
end)
