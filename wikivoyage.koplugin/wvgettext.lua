-- The plugin's own translations: KOReader's gettext only reads the catalogs that ship with KOReader, so the plugin carries
-- its own (l10n/<language>.po, standard PO files) and falls back to KOReader's gettext (and to the English text) for
-- whatever they do not contain. Used like KOReader's:
--   local _ = require("wvgettext"); local N_ = _.ngettext
-- The language is KOReader's interface language, looked up on every call (it can change while KOReader runs).

local ok_core, Core = pcall(require, "gettext")
if not ok_core then
    -- plain LuaJIT (the unit tests): English only
    Core = { current_lang = "C" }
    setmetatable(Core, { __call = function(_, msgid) return msgid end })
    Core.ngettext = function(singular, plural, n) return n == 1 and singular or plural end
end

local M = {}

-- KOReader's template function ("%1 and %2"); a plain one for the unit tests.
local ok_util, ffiutil = pcall(require, "ffi/util")
if ok_util and type(ffiutil) == "table" and ffiutil.template then
    M.template = ffiutil.template
else
    M.template = function(text, ...)
        local args = { ... }
        return (text:gsub("%%(%d)", function(i) return tostring(args[tonumber(i)]) end))
    end
end

local function unescape(s)
    return (s:gsub("\\(.)", function(c)
        if c == "n" then return "\n" end
        if c == "t" then return "\t" end
        return c -- \" and \\
    end))
end

-- Parses the text of a PO file into { [msgid] = "translation" | { form1, form2, ... } }. Untranslated (empty) and fuzzy
-- entries are left out. Contexts (msgctxt) are not used by the plugin.
function M.parse_po(text)
    local catalog = {}
    local entry, field, fuzzy = nil, nil, false
    local function finish()
        if entry and entry.id and entry.id ~= "" and not fuzzy then
            if entry.plural then
                local forms, complete = {}, true
                for i = 0, #entry.forms + 1 do
                    if entry.forms[i] then forms[#forms + 1] = entry.forms[i] end
                end
                for _, f in ipairs(forms) do
                    if f == "" then complete = false end
                end
                if complete and #forms > 0 then catalog[entry.id] = forms end
            elseif entry.str and entry.str ~= "" then
                catalog[entry.id] = entry.str
            end
        end
        entry, field, fuzzy = nil, nil, false
    end
    for line in (text .. "\n"):gmatch("(.-)\r?\n") do
        if line:match("^%s*$") then
            finish()
        elseif line:match("^#,.*fuzzy") then
            fuzzy = true
        elseif line:sub(1, 1) ~= "#" then -- (other lines starting with # are comments)
            entry = entry or { forms = {} }
            local key, value = line:match('^(msgid_plural)%s+"(.*)"%s*$')
            if not key then key, value = line:match('^(msgid)%s+"(.*)"%s*$') end
            if not key then
                local idx, v = line:match('^msgstr%[(%d+)%]%s+"(.*)"%s*$')
                if idx then key, value = "msgstr[" .. idx .. "]", v end
            end
            if not key then key, value = line:match('^(msgstr)%s+"(.*)"%s*$') end
            if key then
                if key == "msgid" and entry.id then
                    finish()
                    entry = { forms = {} }
                end
                field = key
                value = unescape(value)
                if key == "msgid" then
                    entry.id = value
                elseif key == "msgid_plural" then
                    entry.plural = value
                elseif key == "msgstr" then
                    entry.str = value
                else
                    entry.forms[tonumber(key:match("%[(%d+)%]"))] = value
                end
            else
                local more = line:match('^%s*"(.*)"%s*$') -- a continuation line
                if more and field then
                    more = unescape(more)
                    if field == "msgid" then
                        entry.id = entry.id .. more
                    elseif field == "msgid_plural" then
                        entry.plural = entry.plural .. more
                    elseif field == "msgstr" then
                        entry.str = (entry.str or "") .. more
                    else
                        local i = tonumber(field:match("%[(%d+)%]"))
                        entry.forms[i] = (entry.forms[i] or "") .. more
                    end
                end
            end
        end
    end
    finish()
    return catalog
end

-- Index of the plural form (1-based) for n in the language.
local function plural_form(lang, n)
    if lang == "pl" then
        if n == 1 then return 1 end
        local last, last2 = n % 10, n % 100
        if last >= 2 and last <= 4 and (last2 < 12 or last2 > 14) then return 2 end
        return 3
    end
    if lang == "fr" or lang == "pt" then return n > 1 and 2 or 1 end
    return n ~= 1 and 2 or 1
end
M.plural_form = plural_form

local source = debug.getinfo(1, "S").source
local dir = source:sub(1, 1) == "@" and source:match("^@(.*)/[^/]*$") or nil
local catalog, state = {}, { loaded = false, lang = false }

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    return text
end

-- Language code of KOReader's interface language ("de_DE" -> "de"); false for English/C.
local function current_language()
    local lang = M.forced or Core.current_lang
    lang = type(lang) == "string" and lang:match("^(%a+)") or nil
    if not lang or lang == "C" or lang == "en" or lang == "POSIX" then return false end
    return lang
end

local function load()
    local lang = current_language()
    if state.loaded and state.lang == lang then return end
    state.loaded, state.lang, catalog = true, lang, {}
    local where = M.dir or dir
    if lang and where then
        local text = read_file(where .. "/l10n/" .. lang .. ".po")
        if text then catalog = M.parse_po(text) end
    end
end

-- Test hook: use this language and plugin directory instead of KOReader's (nil, nil to go back).
function M.use(lang, plugin_dir)
    M.forced, M.dir = lang, plugin_dir
    state.loaded = false
end

local function gettext(msgid)
    load()
    local t = catalog[msgid]
    if type(t) == "string" then return t end
    return Core(msgid)
end

function M.ngettext(singular, plural, n)
    load()
    local t = catalog[singular]
    if type(t) == "table" then
        return t[plural_form(state.lang, n)] or t[#t]
    end
    return Core.ngettext(singular, plural, n)
end

setmetatable(M, { __call = function(_, msgid) return gettext(msgid) end })
return M
