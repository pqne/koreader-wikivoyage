local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local Download = require("wvdownload")
local Groups = require("wvgroups")
local Html = require("wvhtml")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local LuaSettings = require("luasettings")
local Menu = require("ui/widget/menu")
local Progress = require("wvprogress")
local NetworkMgr = require("ui/network/manager")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local logger = require("logger")
local _ = require("wvgettext")
local T = require("ffi/util").template
local N_ = _.ngettext

local LANGUAGES = {
    { "en", "English" }, { "de", "Deutsch" }, { "es", "Español" }, { "fr", "Français" },
    { "it", "Italiano" }, { "pl", "Polski" }, { "pt", "Português" }, { "nl", "Nederlands" },
}

-- The continents of each edition (their page titles), where the wiki's own hierarchy starts (continent -> country -> region
-- -> city). Other editions: no "Browse by continent".
local REGIONS = {
    en = { "Africa", "Antarctica", "Asia", "Europe", "North America", "Oceania", "South America" },
    de = { "Afrika", "Antarktis", "Asien", "Europa", "Nordamerika", "Ozeanien und Australien", "Südamerika" },
    es = { "África", "Antártida", "Asia", "Europa", "Norteamérica", "Oceanía", "Sudamérica" },
    fr = { "Afrique", "Antarctique", "Asie", "Europe", "Amérique du Nord", "Océanie", "Amérique du Sud" },
    it = { "Africa", "Antartide", "Asia", "Europa", "America del Nord", "Oceania", "America del Sud" },
    pl = { "Afryka", "Antarktyda", "Azja", "Europa", "Ameryka Północna", "Australia i Oceania", "Ameryka Południowa" },
    pt = { "África", "Antártida", "Ásia", "Europa", "América do Norte", "Oceania", "América do Sul" },
    nl = { "Afrika", "Antarctica", "Azië", "Europa", "Noord-Amerika", "Oceanië", "Zuid-Amerika" },
}

-- 0 = no limit (the default: a limit only exists once the user sets one)
local MAX_PAGES_CHOICES = { 0, 20, 40, 60, 100 }
local PHOTOS_PAGE_CHOICES = { 0, 10, 20, 40, 80, 160 }
local PHOTOS_BOOK_CHOICES = { 0, 100, 200, 400, 800 }
local PHOTO_SIZE_CHOICES = { "s", "m", "l", "xl", "screen" }

local WVMenu = Menu:extend{
    is_borderless = true,
    is_popout = false,
    covers_fullscreen = true,
    title_bar_fm_style = true,
}

-- An error in one of our callbacks must not take KOReader down: log it and tell the user.
local function guarded(callback)
    if not callback then return end
    local ok, err = xpcall(callback, debug.traceback)
    if not ok then
        logger.warn("wikivoyage: error in a menu action:", err)
        UIManager:show(InfoMessage:new{ text = T(_("Wikivoyage: something went wrong.\n%1"), tostring(err):match("^[^\n]*")) })
    end
end

function WVMenu:onMenuSelect(item)
    guarded(item.callback)
    return true
end

function WVMenu:onMenuHold(item)
    guarded(item.hold_callback)
    return true
end

function WVMenu:onReturn()
    local view = table.remove(self.paths)
    if view and self.wv_show_view then guarded(function() self.wv_show_view(view, true) end) end
    return true
end

local Wikivoyage = WidgetContainer:extend{
    name = "wikivoyage",
    settings_file = DataStorage:getSettingsDir() .. "/wikivoyage.lua",
}

function Wikivoyage:init()
    self.settings = LuaSettings:open(self.settings_file)
    self.lang = self.settings:readSetting("lang", "en")
    self.current_view = nil
    self.ui.menu:registerToMainMenu(self)
    Dispatcher:registerAction("wikivoyage_open",
        { category = "none", event = "ShowWikivoyage", title = _("Wikivoyage"), general = true })

    if self.ui.link and self.ui.link.addToExternalLinkDialog then
        self.ui.link:addToExternalLinkDialog("46_wikivoyage", function(this, link_url)
            return {
                text = _("Open in Wikivoyage"),
                callback = function()
                    UIManager:close(this.external_link_dialog)
                    local lang, title = Html.parse_wiki_url(link_url)
                    if lang then
                        self:setLang(lang)
                        UIManager:nextTick(function() self:openPage(title) end)
                    end
                end,
                show_in_dialog_func = function()
                    local lang, title = Html.parse_wiki_url(link_url)
                    if lang then
                        return true, T(_("Wikivoyage %1 page:\n%2"), lang:upper(), title)
                    end
                end,
            }
        end)
    end
end

function Wikivoyage:addToMainMenu(menu_items)
    menu_items.wikivoyage = {
        text = _("Wikivoyage"),
        sorting_hint = "search",
        callback = function() self:showHome() end,
    }
end

function Wikivoyage:onShowWikivoyage()
    self:showHome()
    return true
end

-- Settings --------------------------------------------------------------------------------------

function Wikivoyage:saveDir()
    return self.settings:readSetting("dir") or (filemanagerutil.getHomeFolder() .. "/Wikivoyage")
end

-- A limit as a number, or nil for "no limit".
local function limit_value(v)
    if type(v) == "number" and v > 0 then return v end
    return nil
end

function Wikivoyage:maxPages()
    return limit_value(self.settings:readSetting("max_pages"))
end

function Wikivoyage:photosPerPage()
    return limit_value(self.settings:readSetting("photos_per_page"))
end

function Wikivoyage:photosPerBook()
    return limit_value(self.settings:readSetting("photos_per_book"))
end

local function next_choice(choices, current)
    local nextv = choices[1]
    for i, v in ipairs(choices) do
        if v == current then nextv = choices[i % #choices + 1] end
    end
    return nextv
end

-- Width / height of this device's screen in portrait (nil when the user wants the classic 2:3 cover).
function Wikivoyage:coverRatio()
    if self:coverShape() ~= "screen" then return nil end
    return self:screenRatio()
end

function Wikivoyage:coverShape()
    return self.settings:readSetting("cover_shape", "screen")
end

function Wikivoyage:screenRatio()
    local Screen = require("device").screen
    local w, h = Screen:getWidth(), Screen:getHeight()
    return math.min(w, h) / math.max(w, h)
end

-- "s" | "m" | "l" | "xl" | "screen" (the size that fits this device, see Html.screen_photo_width)
function Wikivoyage:photoSize()
    local size = self.settings:readSetting("photo_size", "screen")
    if size ~= "screen" and not Html.PHOTO_WIDTHS[size] then size = "screen" end
    return size
end

-- The width of the photos to fetch, in pixels.
function Wikivoyage:photoWidth()
    local size = self:photoSize()
    if size ~= "screen" then return Html.PHOTO_WIDTHS[size] end
    local Screen = require("device").screen
    return Html.screen_photo_width(math.min(Screen:getWidth(), Screen:getHeight()))
end

-- The start screen's settings that shape a book (kept in the book; a refresh compares them).
function Wikivoyage:bookSettings()
    return {
        images = self:withImages(), photo_width = self:photoWidth(), max_pages = self:maxPages(), max_photos_page = self:photosPerPage(),
        max_photos_total = self:photosPerBook(), cover_shape = self:coverShape(),
    }
end

function Wikivoyage:withImages()
    return self.settings:isTrue("images")
end

-- Saves a setting and shows the start screen again with it.
function Wikivoyage:changeSetting(key, value)
    self.settings:saveSetting(key, value)
    self.settings:flush()
    self:viewHome()
end

function Wikivoyage:setLang(lang)
    lang = lang:lower():gsub("%s", "")
    if not lang:match("^[%a%-]+$") then return end
    self.lang = lang
    self.settings:saveSetting("lang", lang)
    self.settings:flush()
end

-- Menu plumbing ---------------------------------------------------------------------------------

function Wikivoyage:closeMenu()
    if self.menu then
        UIManager:close(self.menu)
        self.menu = nil
    end
    self.current_view = nil
end

-- view = function() that calls self:setItems(title, items, subtitle, select_number). The view shown before is remembered for
-- the return arrow, unless this is the return itself (is_return).
function Wikivoyage:showView(view, is_return)
    if not self.menu then
        self.menu = WVMenu:new{
            title = _("Wikivoyage"),
            item_table = {},
            close_callback = function()
                self.menu = nil
                self.current_view = nil
            end,
        }
        self.menu.wv_show_view = function(v, ret) self:showView(v, ret) end
        UIManager:show(self.menu)
    elseif not is_return and self.current_view and self.current_view ~= view then
        table.insert(self.menu.paths, self.current_view)
    end
    self.current_view = view
    view()
end

function Wikivoyage:setItems(title, items, subtitle, select_number)
    if not self.menu then return end
    self.menu:switchItemTable(title, items, select_number, nil, subtitle or "")
end

-- A text input with Cancel and an OK button (ok_text); on_ok(text) after it is closed.
function Wikivoyage:askText(title, text, ok_text, on_ok)
    local input
    input = InputDialog:new{
        title = title,
        input = text,
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(input) end },
            {
                text = ok_text,
                is_enter_default = true,
                callback = function()
                    local value = input:getInputText()
                    UIManager:close(input)
                    on_ok(value)
                end,
            },
        }},
    }
    UIManager:show(input)
    input:onShowKeyboard()
end

function Wikivoyage:showError(text)
    UIManager:show(InfoMessage:new{ text = text })
end

-- Runs func inside Trapper:wrap once the network is up.
function Wikivoyage:withNetwork(func)
    NetworkMgr:runWhenOnline(function()
        Trapper:wrap(func)
    end)
end

-- Views -----------------------------------------------------------------------------------------

function Wikivoyage:showHome()
    self:showView(function() self:viewHome() end)
end

-- Saved guides are EPUB files named "<place> (Wikivoyage <LANG>).epub".
local GUIDE_NAME = "^(.*) %(Wikivoyage [%a%-]+%)%.epub$"

-- The guide open in the reader (its path), or nil.
function Wikivoyage:openGuide()
    local file = self.ui.document and self.ui.document.file
    if file and (file:match(GUIDE_NAME) or (self.ui.doc_props and self.ui.doc_props.series == "Wikivoyage")) then return file end
end

-- The guides in the save folder: { { path =, name = }, ... } by name.
function Wikivoyage:savedGuides()
    local lfs = require("libs/libkoreader-lfs")
    local dir, guides = self:saveDir(), {}
    if lfs.attributes(dir, "mode") ~= "directory" then return guides end
    for file in lfs.dir(dir) do
        local name = file:match(GUIDE_NAME)
        if name and file:sub(1, 1) ~= "." then guides[#guides + 1] = { path = dir .. "/" .. file, name = name } end
    end
    table.sort(guides, function(a, b) return a.name < b.name end)
    return guides
end

function Wikivoyage:viewHome()
    local items = {}
    -- a guide is open: refresh it; else the list of saved guides
    local open = self:openGuide()
    if open then
        table.insert(items, {
            text = T(_("Refresh this guide (%1)"), (open:match("[^/]*$"):match(GUIDE_NAME) or open:match("[^/]*$"))),
            callback = function() self:refreshGuides({ open }) end,
        })
    else
        table.insert(items, {
            text = _("Refresh saved guides…"),
            mandatory = "›",
            callback = function() self:showView(function() self:viewGuides() end) end,
        })
    end
    table.insert(items, {
        text = _("Search Wikivoyage…"),
        callback = function() self:promptSearch() end,
    })
    local regions = REGIONS[self.lang]
    if regions then
        table.insert(items, {
            text = _("Browse by continent"),
            mandatory = "›",
            callback = function()
                self:showView(function() self:viewRegions(regions) end)
            end,
        })
    end
    table.insert(items, {
        text = T(_("Language: %1"), self.lang),
        callback = function() self:languageDialog() end,
    })
    table.insert(items, {
        text = Download.setting_line("images", self:withImages()),
        callback = function() self:changeSetting("images", not self:withImages()) end,
    })
    if self:withImages() then
        local size_names = {
            s = _("S (%1 px)"), m = _("M (%1 px)"), l = _("L (%1 px)"), xl = _("XL (%1 px)"), screen = _("fit this screen (%1 px)"),
        }
        table.insert(items, {
            text = Download.setting_line("photo_width", nil, T(size_names[self:photoSize()], self:photoWidth())),
            callback = function() self:changeSetting("photo_size", next_choice(PHOTO_SIZE_CHOICES, self:photoSize())) end,
        })
        table.insert(items, {
            text = Download.setting_line("max_photos_page", self:photosPerPage() or false),
            callback = function() self:changeSetting("photos_per_page", next_choice(PHOTOS_PAGE_CHOICES, self:photosPerPage() or 0)) end,
        })
        table.insert(items, {
            text = Download.setting_line("max_photos_total", self:photosPerBook() or false),
            callback = function() self:changeSetting("photos_per_book", next_choice(PHOTOS_BOOK_CHOICES, self:photosPerBook() or 0)) end,
        })
    end
    table.insert(items, {
        text = Download.setting_line("max_pages", self:maxPages() or false),
        callback = function() self:changeSetting("max_pages", next_choice(MAX_PAGES_CHOICES, self:maxPages() or 0)) end,
    })
    table.insert(items, {
        text = Download.setting_line("cover_shape", self:coverShape()),
        callback = function() self:changeSetting("cover_shape", self:coverRatio() and "classic" or "screen") end,
    })
    table.insert(items, {
        text = T(_("Save folder: %1"), filemanagerutil.abbreviate(self:saveDir())),
        callback = function() self:chooseSaveDir() end,
    })
    if self.ui.file_chooser then
        table.insert(items, {
            text = _("Show saved guides"),
            callback = function()
                self:closeMenu()
                self.ui.file_chooser:changeToPath(self:saveDir())
            end,
        })
    end
    table.insert(items, {
        text = _("About"),
        callback = function() self:showAbout() end,
    })
    -- no subtitle: the save folder has its own entry, which has the whole width (the subtitle is one short line)
    self:setItems(_("Wikivoyage"), items)
end

-- What the plugin is, its version, where the content comes from, the licenses and the project page.
function Wikivoyage:showAbout()
    local TextViewer = require("ui/widget/textviewer")
    local languages = {}
    for _i, l in ipairs(LANGUAGES) do languages[#languages + 1] = l[2] end
    local text = table.concat({
        T(_("Wikivoyage for KOReader %1"), Download.plugin_version() or ""),
        _("Browse Wikivoyage and save travel guides as EPUB books that work without internet."),
        _("Content: Wikivoyage, written by its contributors, under the Creative Commons license CC BY-SA 4.0. Every book lists its sources and licenses on its last page."),
        T(_("Plugin: free software under the GNU AGPL-3.0. Source code, releases and bug reports: %1"), "https://github.com/pqne/koreader-wikivoyage"),
        T(_("The plugin's texts follow KOReader's language: %1. The translations are first drafts; corrections are welcome."), table.concat(languages, ", ")),
        T(_("Guides are saved as EPUB in %1"), filemanagerutil.abbreviate(self:saveDir())),
    }, "\n\n")
    UIManager:show(TextViewer:new{ title = _("About"), text = text, justified = false })
end

-- The saved guides, to refresh one or all of them.
function Wikivoyage:viewGuides()
    local guides = self:savedGuides()
    local items = {}
    if #guides > 1 then
        table.insert(items, {
            text = T(_("Refresh all %1 guides"), #guides),
            callback = function()
                local paths = {}
                for _i, g in ipairs(guides) do paths[#paths + 1] = g.path end
                self:refreshGuides(paths)
            end,
        })
    end
    for _i, g in ipairs(guides) do
        table.insert(items, { text = g.name, callback = function() self:refreshGuides({ g.path }) end })
    end
    local subtitle = #guides > 0
        and _("Downloads only what changed.")
        or T(_("No saved guides in %1"), filemanagerutil.abbreviate(self:saveDir()))
    self:setItems(_("Refresh saved guides"), items, subtitle)
end

-- Refreshes the guides one after another, then tells what changed (and reopens the guide being read).
function Wikivoyage:refreshGuides(paths)
    self:withNetwork(function()
        local lines, open = {}, self:openGuide()
        local reload = false
        for _i, path in ipairs(paths) do
            local name = path:match("[^/]*$"):match(GUIDE_NAME) or path:match("[^/]*$")
            local progress = Progress:new{ title = T(_("Refreshing %1"), name) }
            progress:show()
            local ok, result, stats = pcall(Download.refresh, path, {
                progress = progress, tmp_dir = DataStorage:getDataDir() .. "/cache", current = self:bookSettings(),
                screen_ratio = self:screenRatio(), speeds = self.settings:readSetting("speeds"),
            })
            progress:close()
            if ok and result then self:rememberSpeeds(stats) end
            Trapper:reset()
            if not ok then
                logger.warn("wikivoyage: refresh failed:", result)
                lines[#lines + 1] = T(_("%1: not refreshed (%2)"), name, tostring(result):match("^[^\n]*"))
            elseif not result then
                if not stats then
                    lines[#lines + 1] = T(_("%1: refresh canceled"), name)
                    break
                end
                lines[#lines + 1] = T(_("%1: not refreshed (%2)"), name, tostring(stats))
            elseif stats.up_to_date then
                lines[#lines + 1] = T(_("%1: up to date"), name)
            else
                lines[#lines + 1] = T(_("%1: %2 of %3 pages new or changed, %4 new photos."), name, stats.downloaded_pages, stats.pages, stats.downloaded_images)
                if path == open then reload = true end
            end
        end
        if self.ui.file_chooser then pcall(function() self.ui.file_chooser:refreshPath() end) end
        UIManager:show(InfoMessage:new{ text = table.concat(lines, "\n") })
        if reload and self.ui.reloadDocument then
            self:closeMenu()
            UIManager:nextTick(function() self.ui:reloadDocument() end)
        end
    end)
end

function Wikivoyage:viewRegions(regions)
    local items = {}
    for _, title in ipairs(regions) do
        table.insert(items, { text = title, mandatory = "›", callback = function() self:openPage(title) end })
    end
    self:setItems(_("Browse by continent"), items)
end

function Wikivoyage:languageDialog()
    local dialog
    local buttons = {}
    for _, l in ipairs(LANGUAGES) do
        table.insert(buttons, {
            {
                text = string.format("%s%s (%s)", self.lang == l[1] and "✓ " or "", l[2], l[1]),
                callback = function()
                    UIManager:close(dialog)
                    self:setLang(l[1])
                    if self.current_view then self.current_view() end
                end,
            },
        })
    end
    table.insert(buttons, {
        {
            text = _("Other language code…"),
            callback = function()
                UIManager:close(dialog)
                self:askText(_("Wikivoyage language code (e.g. sv, ru, zh)"), self.lang, _("OK"), function(code)
                    self:setLang(code)
                    if self.current_view then self.current_view() end
                end)
            end,
        },
    })
    dialog = ButtonDialog:new{ title = _("Wikivoyage language"), buttons = buttons }
    UIManager:show(dialog)
end

function Wikivoyage:chooseSaveDir()
    local PathChooser = require("ui/widget/pathchooser")
    UIManager:show(PathChooser:new{
        select_directory = true,
        select_file = false,
        show_files = false,
        path = filemanagerutil.getHomeFolder(),
        onConfirm = function(path)
            self.settings:saveSetting("dir", path)
            self.settings:flush()
            if self.current_view then self.current_view() end
        end,
    })
end

function Wikivoyage:promptSearch()
    self:askText(T(_("Search Wikivoyage (%1)"), self.lang), "", _("Search"), function(text)
        if text and text:match("%S") then self:search(text) end
    end)
end

function Wikivoyage:search(text)
    self:withNetwork(function()
        Trapper:info(T(_("Searching for “%1”…"), text))
        local list, err = Download.search(self.lang, text)
        Trapper:reset()
        if not list then
            if err then self:showError(T(_("Search failed:\n%1"), err)) end
            return
        end
        if #list == 0 then
            self:showError(T(_("No results for “%1”."), text))
            return
        end
        self:showView(function() self:viewResults(text, list) end)
    end)
end

function Wikivoyage:viewResults(text, list)
    local items = {}
    for _, r in ipairs(list) do
        table.insert(items, {
            text = r.title,
            mandatory = "›",
            callback = function() self:openPage(r.title) end,
            hold_callback = function()
                UIManager:show(InfoMessage:new{ text = r.title .. "\n\n" .. r.snippet })
            end,
        })
    end
    self:setItems(T(_("Results: %1"), text), items, _("Hold an entry for a preview"))
end

function Wikivoyage:openPage(title)
    self:withNetwork(function()
        Trapper:info(T(_("Loading %1…"), title))
        local page, err = Download.fetch_page(self.lang, title, true)
        Trapper:reset()
        if not page then
            if err then self:showError(T(_("Could not load “%1”:\n%2"), title, err)) end
            return
        end
        self:showView(function() self:viewPage(page) end)
    end)
end

function Wikivoyage:viewPage(page)
    local groups, info = Groups.build(page, self.lang)
    local count = {}
    for _i, g in ipairs(groups) do count[g.kind] = #g.titles end
    local n_parts = count.parts or 0
    local all = Groups.titles(groups)

    local items = {}
    -- The recommended book for this kind of page: the most complete useful one, one tap.
    local recommended = Groups.recommended(info.kind, groups)
    if #recommended > 0 then
        local n = 1 + #Groups.titles(recommended)
        local label = ({
            city = _("Recommended for a city"),
            region = _("Recommended for a region"),
            country = _("Recommended for a country"),
        })[info.kind] or _("Recommended: everything around this place")
        table.insert(items, {
            text = label,
            mandatory = T(N_("%1 page", "%1 pages", n), n),
            callback = function() self:download(page, recommended, { recommended = true }) end,
        })
    end
    local function save(kinds) return function() self:download(page, Groups.of_kinds(groups, kinds), { kinds = kinds }) end end
    if n_parts > 0 then
        table.insert(items, {
            text = T(_("Save page + its %1 parts (%2 pages)"), n_parts, n_parts + 1),
            callback = save({ parts = true }),
        })
        table.insert(items, { text = _("Save this page only"), callback = save({}) })
    else
        table.insert(items, { text = _("Save this page as EPUB"), callback = save({}) })
    end
    -- each entry adds one more group to the one above
    if count.around then
        table.insert(items, {
            text = T(_("… + %1 “Go next” destinations (%2 pages)"), count.around, n_parts + count.around + 1),
            callback = save({ parts = true, around = true }),
        })
    end
    if count.region then
        table.insert(items, {
            text = T(_("… + %1 more in “%2” (%3 pages)"), count.region, info.region_title, n_parts + (count.around or 0) + count.region + 1),
            callback = save({ parts = true, around = true, region = true }),
        })
    end
    if #all > 0 then
        table.insert(items, {
            text = _("Choose which linked pages to save…"),
            mandatory = "›",
            callback = function()
                local state = { selected = {} }
                for _i, t in ipairs(Groups.titles(Groups.of_kinds(groups, { parts = true }))) do state.selected[t] = true end
                self:showView(function() self:viewChoose(page, groups, state) end)
            end,
        })
    end
    for _, t in ipairs(all) do
        table.insert(items, { text = t, mandatory = "›", callback = function() self:openPage(t) end })
    end
    local subtitle = #all > 0 and T(_("%1 related pages"), #all) or _("No linked pages")
    self:setItems(page.title, items, subtitle)
end

function Wikivoyage:viewChoose(page, groups, state, select_number)
    local all = Groups.titles(groups)
    local count = 0
    for _, t in ipairs(all) do
        if state.selected[t] then count = count + 1 end
    end
    local items = {
        {
            text = T(_("Save page + %1 selected pages"), count),
            callback = function()
                local chosen = Groups.restrict(groups, state.selected)
                self:download(page, chosen, { titles = Groups.titles(chosen) })
            end,
        },
        {
            text = count == #all and _("Select none") or _("Select all"),
            callback = function()
                local value = count ~= #all
                for _, t in ipairs(all) do state.selected[t] = value or nil end
                self:viewChoose(page, groups, state)
            end,
        },
    }
    for i, t in ipairs(all) do
        table.insert(items, {
            text = (state.selected[t] and "☑ " or "☐ ") .. t,
            callback = function()
                state.selected[t] = not state.selected[t] or nil
                self:viewChoose(page, groups, state, i + 2)
            end,
        })
    end
    self:setItems(T(_("Linked pages of %1"), page.title), items, _("Tap a page to select or deselect it"), select_number)
end

-- Download ----------------------------------------------------------------------------------------

-- selection: how the pages were chosen (kept in the book for a refresh, see wvdownload): { recommended = true },
-- { kinds = set of group kinds } or { titles = list }.
function Wikivoyage:download(page, groups, selection)
    local function start(chosen, chosen_selection)
        self:withNetwork(function() self:runDownload(page, chosen, nil, chosen_selection or selection) end)
    end
    local count = #Groups.titles(groups)
    local max_pages = self:maxPages()
    if max_pages and count + 1 > max_pages then
        -- over the user's limit: ask once, like for photos
        local dialog
        local function choose(chosen, chosen_selection)
            return function()
                UIManager:close(dialog)
                start(chosen, chosen_selection)
            end
        end
        local within = Groups.cut(groups, max_pages - 1)
        dialog = ButtonDialog:new{
            title = T(_("This selection has %1 pages, but your limit is %2 pages per download.\n\nDownload all %1 pages? The limit can be changed on the Wikivoyage start screen."),
                count + 1, max_pages),
            buttons = {
                {
                    { text = T(_("Only %1"), max_pages), callback = choose(within, { titles = Groups.titles(within) }) },
                    { text = T(_("All %1"), count + 1), callback = choose(groups) },
                },
                { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } },
            },
        }
        UIManager:show(dialog)
    elseif count >= 5 then
        UIManager:show(ConfirmBox:new{
            text = T(_("Download “%1” and %2 more pages into one EPUB?"), page.title, count),
            ok_text = _("Download"),
            ok_callback = function() start(groups) end,
        })
    else
        start(groups)
    end
end

-- What a download measured (time per page and per photo), so that the next one's progress bar starts from it.
function Wikivoyage:rememberSpeeds(stats)
    if type(stats) == "table" and type(stats.speeds) == "table" then
        self.settings:saveSetting("speeds", stats.speeds)
        self.settings:flush()
    end
end

-- cache: what an earlier try already fetched (a retry only fetches what is missing).
function Wikivoyage:runDownload(page, groups, cache, selection)
    local progress = Progress:new{ title = T(_("Downloading %1"), page.title) }
    self.current_progress = progress -- (tests/2-flow-test.lua looks at it)
    progress:show()
    cache = cache or { pages = {}, images = {} }
    local ok, path, stats = pcall(Download.run, page, groups, {
        lang = self.lang,
        dir = self:saveDir(),
        tmp_dir = DataStorage:getDataDir() .. "/cache",
        images = self:withImages(),
        photo_width = self:photoWidth(),
        cover_ratio = self:coverRatio(),
        cover_shape = self:coverShape(),
        max_pages = self:maxPages(),
        max_photos_page = self:photosPerPage(),
        max_photos_total = self:photosPerBook(),
        progress = progress,
        cache = cache,
        selection = selection,
        speeds = self.settings:readSetting("speeds"),
    })
    progress:close()
    if ok and path then self:rememberSpeeds(stats) end
    self.current_progress = nil
    Trapper:reset()
    local retry = function()
        self:withNetwork(function() self:runDownload(page, groups, cache, selection) end)
    end
    if not ok then
        logger.warn("wikivoyage: download failed:", path)
        self:showFailure(T(_("Could not create the EPUB:\n%1"), tostring(path)), { retry = retry })
        return
    end
    if not path then
        if stats then
            self:showFailure(T(_("Could not create the EPUB:\n%1"), tostring(stats)), { retry = retry })
        else
            UIManager:show(InfoMessage:new{ text = _("Download canceled."), timeout = 2 })
        end
        return
    end
    if self.ui.file_chooser then pcall(function() self.ui.file_chooser:refreshPath() end) end

    local text = T(_("Saved “%1” with %2."), page.title, T(N_("%1 page", "%1 pages", stats.pages), stats.pages))
    if stats.nested_pages > 0 then
        text = text .. "\n" .. T(N_("%1 page of the parts' own parts included.", "%1 pages of the parts' own parts included.", stats.nested_pages), stats.nested_pages)
    end
    local failed = #stats.failed_pages > 0 or stats.failed_images > 0
    if #stats.failed_pages > 0 then
        text = text .. "\n" .. T(_("Not downloaded (%1): %2"), #stats.failed_pages, table.concat(stats.failed_pages, ", "))
    end
    if stats.failed_images > 0 then
        text = text .. "\n" .. T(N_("%1 photo could not be downloaded.", "%1 photos could not be downloaded.", stats.failed_images), stats.failed_images)
    end
    if stats.left_out_images > 0 then
        text = text .. "\n" .. T(N_("%1 photo left out because of your photo limit.", "%1 photos left out because of your photo limit.", stats.left_out_images), stats.left_out_images)
    end
    if failed and #stats.reasons > 0 then
        text = text .. "\n" .. T(_("Reason: %1"), table.concat(stats.reasons, ", "))
    end
    if not failed then
        UIManager:show(ConfirmBox:new{
            text = text .. "\n\n" .. _("Open it now?"),
            ok_text = _("Open"),
            cancel_text = _("Later"),
            ok_callback = function() self:openBook(path) end,
        })
        return
    end
    self:showFailure(text, {
        retry = retry,
        open = function() self:openBook(path) end,
        delete = function()
            os.remove(path)
            if self.ui.file_chooser then pcall(function() self.ui.file_chooser:refreshPath() end) end
        end,
    })
end

-- Dialog after a problem: Retry now (fetches only what is missing), Open anyway, Keep (close) and Delete (the book, if any).
function Wikivoyage:showFailure(text, actions)
    local dialog
    local function act(fn)
        return function()
            UIManager:close(dialog)
            if fn then fn() end
        end
    end
    local buttons = {
        { { text = _("Retry now"), callback = act(actions.retry) } },
    }
    local row = {}
    if actions.open then table.insert(row, { text = _("Open anyway"), callback = act(actions.open) }) end
    table.insert(row, { text = actions.delete and _("Keep") or _("Close"), callback = act() })
    if actions.delete then table.insert(row, { text = _("Delete"), callback = act(actions.delete) }) end
    table.insert(buttons, row)
    dialog = ButtonDialog:new{ title = text, buttons = buttons }
    UIManager:show(dialog)
end

function Wikivoyage:openBook(path)
    self:closeMenu()
    UIManager:scheduleIn(0.1, function()
        if self.ui.document then
            self.ui:switchDocument(path)
        else
            require("apps/reader/readerui"):showReader(path)
        end
    end)
end

logger.dbg("wikivoyage plugin loaded")

return Wikivoyage
