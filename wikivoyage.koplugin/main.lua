local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local Download = require("wvdownload")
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

-- Top-level region pages, where the wiki's own hierarchy starts (Continent -> country -> region -> city).
local REGIONS = {
    en = { "Africa", "Antarctica", "Asia", "Europe", "North America", "Oceania", "South America" },
    de = { "Afrika", "Antarktis", "Asien", "Europa", "Nordamerika", "Ozeanien", "Südamerika" },
}

-- 0 = no limit (the default: a limit only exists once the user sets one)
local MAX_PAGES_CHOICES = { 0, 20, 40, 60, 100 }
local PHOTOS_PAGE_CHOICES = { 0, 10, 20, 40, 80, 160 }
local PHOTOS_BOOK_CHOICES = { 0, 100, 200, 400, 800 }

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
                        self.lang = lang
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

local function limit_text(v)
    return v and tostring(v) or _("no limit")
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
    if self.settings:readSetting("cover_shape", "screen") ~= "screen" then return nil end
    local Screen = require("device").screen
    local w, h = Screen:getWidth(), Screen:getHeight()
    return math.min(w, h) / math.max(w, h)
end

function Wikivoyage:withImages()
    return self.settings:isTrue("images")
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

-- view = function(menu_api) that calls self:setItems(title, items, subtitle, select_number).
-- push = true remembers the current view for the return arrow.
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

function Wikivoyage:viewHome()
    local items = {
        {
            text = _("Search Wikivoyage…"),
            callback = function() self:promptSearch() end,
        },
    }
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
        text = T(_("Include photos: %1"), self:withImages() and _("yes") or _("no")),
        callback = function()
            self.settings:saveSetting("images", not self:withImages())
            self.settings:flush()
            self:viewHome()
        end,
    })
    if self:withImages() then
        table.insert(items, {
            text = T(_("Photos per page: %1"), limit_text(self:photosPerPage())),
            callback = function()
                self.settings:saveSetting("photos_per_page", next_choice(PHOTOS_PAGE_CHOICES, self:photosPerPage() or 0))
                self.settings:flush()
                self:viewHome()
            end,
        })
        table.insert(items, {
            text = T(_("Photos per book: %1"), limit_text(self:photosPerBook())),
            callback = function()
                self.settings:saveSetting("photos_per_book", next_choice(PHOTOS_BOOK_CHOICES, self:photosPerBook() or 0))
                self.settings:flush()
                self:viewHome()
            end,
        })
    end
    table.insert(items, {
        text = T(_("Pages per download: %1"), limit_text(self:maxPages())),
        callback = function()
            self.settings:saveSetting("max_pages", next_choice(MAX_PAGES_CHOICES, self:maxPages() or 0))
            self.settings:flush()
            self:viewHome()
        end,
    })
    table.insert(items, {
        text = T(_("Cover shape: %1"), self:coverRatio() and _("fits this screen") or _("classic (2:3)")),
        callback = function()
            self.settings:saveSetting("cover_shape", self:coverRatio() and "classic" or "screen")
            self.settings:flush()
            self:viewHome()
        end,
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
    self:setItems(_("Wikivoyage"), items, T(_("Guides are saved as EPUB in %1"), filemanagerutil.abbreviate(self:saveDir())))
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
                local input
                input = InputDialog:new{
                    title = _("Wikivoyage language code (e.g. sv, ru, zh)"),
                    input = self.lang,
                    buttons = {{
                        { text = _("Cancel"), id = "close", callback = function() UIManager:close(input) end },
                        {
                            text = _("OK"),
                            is_enter_default = true,
                            callback = function()
                                local code = input:getInputText()
                                UIManager:close(input)
                                self:setLang(code)
                                if self.current_view then self.current_view() end
                            end,
                        },
                    }},
                }
                UIManager:show(input)
                input:onShowKeyboard()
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
    local input
    input = InputDialog:new{
        title = T(_("Search Wikivoyage (%1)"), self.lang),
        input = "",
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(input) end },
            {
                text = _("Search"),
                is_enter_default = true,
                callback = function()
                    local text = input:getInputText()
                    UIManager:close(input)
                    if text and text:match("%S") then self:search(text) end
                end,
            },
        }},
    }
    UIManager:show(input)
    input:onShowKeyboard()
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
    self:setItems(T(_("Results: %1"), text), items, T(_("Hold an entry for a preview")))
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

local function flatten(groups)
    local titles = {}
    for _, g in ipairs(groups) do
        for _, t in ipairs(g.titles) do titles[#titles + 1] = t end
    end
    return titles
end

-- The groups (in order) restricted to the titles of the set `keep`.
local function restrict(groups, keep)
    local out = {}
    for _, g in ipairs(groups) do
        local titles = {}
        for _, t in ipairs(g.titles) do
            if keep[t] then titles[#titles + 1] = t end
        end
        if #titles > 0 then out[#out + 1] = { label = g.label, desc = g.desc, on_cover = g.on_cover, kind = g.kind, titles = titles } end
    end
    return out
end

local function first_groups(groups, n)
    local out = {}
    for i = 1, n do out[i] = groups[i] end
    return out
end

function Wikivoyage:viewPage(page)
    local sub, go_next, region, other, region_title, topics, parents, reading = Download.candidates(page, self.lang)
    local groups = {}
    local function add_group(label, desc, titles, on_cover, kind)
        if #titles > 0 then groups[#groups + 1] = { label = label, desc = desc, on_cover = on_cover, kind = kind, titles = titles } end
    end
    local kind = Download.kind(page)
    local parts_label, parts_desc = Download.parts_group(kind, page.title, sub)
    add_group(parts_label, parts_desc, sub, nil, "parts")
    add_group(_("Go next"), _("places to go next"), go_next, nil, "around")
    add_group(T(_("More in %1"), region_title or ""), T(_("other places in %1"), region_title or ""), region, nil, "region")
    add_group(_("Parent regions"), _("parent regions"), parents, false, "parents")
    add_group(_("Travel topics"), _("travel topics"), topics, false, "topics")
    add_group(_("Further reading"), _("further reading"), reading, false, "reading")
    add_group(_("Related pages"), _("related pages"), other, false, "related")
    local all = flatten(groups)

    local items = {}
    -- The recommended book for this kind of page: the most complete useful one, one tap.
    local recommended = Download.recommended_groups(kind, groups)
    if #recommended > 0 then
        local n = 1
        for _i, g in ipairs(recommended) do n = n + #g.titles end
        local label = ({
            city = _("Recommended for a city"),
            region = _("Recommended for a region"),
            country = _("Recommended for a country"),
        })[kind] or _("Recommended: everything around this place")
        table.insert(items, {
            text = label,
            mandatory = T(N_("%1 page", "%1 pages", n), n),
            callback = function() self:download(page, recommended) end,
        })
    end
    if #sub > 0 then
        table.insert(items, {
            text = T(_("Save page + its %1 parts (%2 pages)"), #sub, #sub + 1),
            callback = function() self:download(page, first_groups(groups, 1)) end,
        })
        table.insert(items, {
            text = _("Save this page only"),
            callback = function() self:download(page, {}) end,
        })
    else
        table.insert(items, {
            text = _("Save this page as EPUB"),
            callback = function() self:download(page, {}) end,
        })
    end
    local n_groups = #sub > 0 and 1 or 0
    if #go_next > 0 then
        n_groups = n_groups + 1
        local upto = n_groups
        local count = #sub + #go_next
        table.insert(items, {
            text = T(_("… + %1 “Go next” destinations (%2 pages)"), #go_next, count + 1),
            callback = function() self:download(page, first_groups(groups, upto)) end,
        })
    end
    if #region > 0 then
        n_groups = n_groups + 1
        local upto = n_groups
        local count = #sub + #go_next + #region
        table.insert(items, {
            text = T(_("… + %1 more in “%2” (%3 pages)"), #region, region_title, count + 1),
            callback = function() self:download(page, first_groups(groups, upto)) end,
        })
    end
    if #all > 0 then
        table.insert(items, {
            text = _("Choose which linked pages to save…"),
            mandatory = "›",
            callback = function()
                local state = { selected = {} }
                for _, t in ipairs(sub) do state.selected[t] = true end
                self:showView(function() self:viewChoose(page, groups, state) end)
            end,
        })
    end
    for _, t in ipairs(all) do
        table.insert(items, { text = t, mandatory = "›", callback = function() self:openPage(t) end })
    end
    local subtitle = #all > 0 and T(_("%1 related pages below. Tap one to open it."), #all) or _("No linked pages")
    self:setItems(page.title, items, subtitle)
end

function Wikivoyage:viewChoose(page, groups, state, select_number)
    local all = flatten(groups)
    local count = 0
    for _, t in ipairs(all) do
        if state.selected[t] then count = count + 1 end
    end
    local items = {
        {
            text = T(_("Save page + %1 selected pages"), count),
            callback = function() self:download(page, restrict(groups, state.selected)) end,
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

-- The first `limit` titles of the groups, in order.
local function cut_groups(groups, limit)
    local cut, left = {}, limit
    for _, g in ipairs(groups) do
        if left <= 0 then break end
        local titles = {}
        for i = 1, math.min(left, #g.titles) do titles[i] = g.titles[i] end
        left = left - #titles
        cut[#cut + 1] = { label = g.label, desc = g.desc, on_cover = g.on_cover, kind = g.kind, titles = titles }
    end
    return cut
end

function Wikivoyage:download(page, groups)
    local function start(chosen)
        self:withNetwork(function() self:runDownload(page, chosen) end)
    end
    local count = #flatten(groups)
    local max_pages = self:maxPages()
    if max_pages and count + 1 > max_pages then
        -- over the user's limit: ask once, like for photos
        local dialog
        local function choose(chosen)
            return function()
                UIManager:close(dialog)
                start(chosen)
            end
        end
        dialog = ButtonDialog:new{
            title = T(_("This selection has %1 pages, but your limit is %2 pages per download.\n\nDownload all %1 pages? The limit can be changed on the Wikivoyage start screen."),
                count + 1, max_pages),
            buttons = {
                {
                    { text = T(_("Only %1"), max_pages), callback = choose(cut_groups(groups, max_pages - 1)) },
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

-- cache: what an earlier try already fetched (a retry only fetches what is missing).
function Wikivoyage:runDownload(page, groups, cache)
    local progress = Progress:new{ title = T(_("Downloading %1"), page.title) }
    self.current_progress = progress -- also lets the flow test cancel it
    progress:show()
    cache = cache or { pages = {}, images = {} }
    local ok, path, stats = pcall(Download.run, page, groups, {
        lang = self.lang,
        dir = self:saveDir(),
        images = self:withImages(),
        cover_ratio = self:coverRatio(),
        max_pages = self:maxPages(),
        max_photos_page = self:photosPerPage(),
        max_photos_total = self:photosPerBook(),
        progress = progress,
        cache = cache,
    })
    progress:close()
    self.current_progress = nil
    Trapper:reset()
    local retry = function()
        self:withNetwork(function() self:runDownload(page, groups, cache) end)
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
