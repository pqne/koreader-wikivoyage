-- The plugin's translatable strings and its translation files (wikivoyage.koplugin/l10n). Plain LuaJIT:
--   luajit scripts/l10n.lua check    what is missing, wrong (placeholders, line breaks, plural forms) or no longer used
--   luajit scripts/l10n.lua update   rewrite l10n/wikivoyage.pot from the code and bring every <lang>.po in line with it:
--                                    existing translations are kept, new strings are added untranslated (msgstr ""), strings
--                                    the code no longer has are dropped. Then translate the empty entries; `check` (and the
--                                    unit tests) fail until every string is translated.
-- tests/unit.lua uses the same functions (dofile) for its translation check.

local root = (debug.getinfo(1, "S").source:match("^@(.*)/scripts/[^/]*$") or ".")
local plugin = root .. "/wikivoyage.koplugin"
package.path = plugin .. "/?.lua;" .. package.path
local Gettext = require("wvgettext")

local M = { plugin = plugin } -- another plugin directory can be set (the unit tests check the copy they test)

-- The files with translatable strings (_meta.lua is translated by KOReader, wvgettext has none).
M.FILES = { "main.lua", "wvdownload.lua", "wvgroups.lua", "wvprogress.lua" }
-- Strings that stay as they are in every language.
M.NOT_TRANSLATED = { ["Wikivoyage"] = true, ["Wikivoyage %1"] = true, ["OK"] = true }
M.LANGUAGES = { "de", "es", "fr", "it", "pl", "pt", "nl" }

local function read(path)
    local f = assert(io.open(path, "rb"))
    local s = f:read("*a")
    f:close()
    return s
end

local function write(path, text)
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
end

-- The Lua string literal that starts with the quote at pos: its value and the position after it.
local function literal_at(src, pos)
    local i, buf = pos + 1, {}
    while true do
        local c = src:sub(i, i)
        if c == "" then error("unterminated string") end
        if c == "\\" then
            local n = src:sub(i + 1, i + 1)
            buf[#buf + 1] = n == "n" and "\n" or n == "t" and "\t" or n
            i = i + 2
        elseif c == '"' then
            return table.concat(buf), i + 1
        else
            buf[#buf + 1] = c
            i = i + 1
        end
    end
end

-- The strings of _("...") and N_("...", "...") in the code, in order: { { id =, plural = (or nil) }, ... } (each once).
function M.extract()
    local list, seen = {}, {}
    for _, name in ipairs(M.FILES) do
        local src = read(M.plugin .. "/" .. name)
        local init = 1
        while true do
            local s, e, n = src:find('[^%w_%.](N?)_%(%s*"', init)
            if not s then break end
            local id, after = literal_at(src, e)
            local plural
            if n == "N" then plural = literal_at(src, select(2, src:find('^%s*,%s*"', after))) end
            if not seen[id] and not M.NOT_TRANSLATED[id] then
                seen[id] = true
                list[#list + 1] = { id = id, plural = plural }
            end
            init = after
        end
    end
    return list
end

local function placeholders(s)
    local list = {}
    for p in s:gmatch("%%%d") do list[#list + 1] = p end
    table.sort(list)
    return table.concat(list, " ")
end

local function line_breaks(s) return select(2, s:gsub("\n", "")) end

local function nplurals(po_text)
    return tonumber(po_text:match("nplurals=(%d+)")) or 2
end

-- Problems of one language: { missing = { ids }, wrong = { ids }, stale = { ids } }.
function M.check_language(lang, strings)
    strings = strings or M.extract()
    local text = read(M.plugin .. "/l10n/" .. lang .. ".po")
    local cat, forms = Gettext.parse_po(text), nplurals(text)
    local result, known = { missing = {}, wrong = {}, stale = {} }, {}
    for _, s in ipairs(strings) do
        known[s.id] = true
        local tr = cat[s.id]
        if tr == nil then
            result.missing[#result.missing + 1] = s.id
        elseif s.plural then
            local ok = type(tr) == "table" and #tr == forms
            for _, form in ipairs(type(tr) == "table" and tr or {}) do
                if placeholders(form) ~= placeholders(s.id) and placeholders(form) ~= placeholders(s.plural) then ok = false end
            end
            if not ok then result.wrong[#result.wrong + 1] = s.id end
        elseif type(tr) ~= "string" or placeholders(tr) ~= placeholders(s.id) or line_breaks(tr) ~= line_breaks(s.id) then
            result.wrong[#result.wrong + 1] = s.id
        end
    end
    for id in pairs(cat) do
        if not known[id] then result.stale[#result.stale + 1] = id end
    end
    table.sort(result.stale)
    return result
end

local function quote(s)
    return '"' .. s:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n") .. '"'
end

-- The header of a .po (everything before the first real entry), or a fresh one for the .pot.
local function header_of(text)
    if text then
        local head = text:match('^(.-msgid ""\nmsgstr ""\n.-)\n\n')
        if head then return head end
    end
    return table.concat({
        "# Template of the translations of the Wikivoyage plugin for KOReader (scripts/l10n.lua update).",
        "# Same license as the plugin (AGPL-3.0).",
        'msgid ""', 'msgstr ""',
        '"Project-Id-Version: wikivoyage.koplugin\\n"',
        '"Content-Type: text/plain; charset=UTF-8\\n"',
        '"Content-Transfer-Encoding: 8bit\\n"',
    }, "\n")
end

-- The text of a .po (lang) or of the .pot (lang nil) for the strings, with the translations that exist.
local function render(strings, old_text)
    local cat = old_text and Gettext.parse_po(old_text) or {}
    local forms = old_text and nplurals(old_text) or 2
    local out = { header_of(old_text), "" }
    for _, s in ipairs(strings) do
        local tr = cat[s.id]
        out[#out + 1] = "msgid " .. quote(s.id)
        if s.plural then
            out[#out + 1] = "msgid_plural " .. quote(s.plural)
            for i = 1, forms do
                out[#out + 1] = string.format("msgstr[%d] %s", i - 1, quote(type(tr) == "table" and tr[i] or ""))
            end
        else
            out[#out + 1] = "msgstr " .. quote(type(tr) == "string" and tr or "")
        end
        out[#out + 1] = ""
    end
    return table.concat(out, "\n")
end

function M.update()
    local strings = M.extract()
    write(M.plugin .. "/l10n/wikivoyage.pot", render(strings, nil))
    for _, lang in ipairs(M.LANGUAGES) do
        local path = M.plugin .. "/l10n/" .. lang .. ".po"
        write(path, render(strings, read(path)))
    end
    return #strings
end

local function main(command)
    if command == "update" then
        print(string.format("%d strings; .pot and %d languages updated", M.update(), #M.LANGUAGES))
        command = "check"
    end
    if command ~= "check" then
        io.stderr:write("usage: luajit scripts/l10n.lua check|update\n")
        os.exit(2)
    end
    local strings, bad = M.extract(), 0
    for _, lang in ipairs(M.LANGUAGES) do
        local r = M.check_language(lang, strings)
        for _, kind in ipairs({ "missing", "wrong", "stale" }) do
            for _, id in ipairs(r[kind]) do
                bad = bad + 1
                print(string.format("%s %-7s %s", lang, kind, (id:gsub("\n", "\\n"))))
            end
        end
    end
    print(bad == 0 and string.format("all %d strings translated in %d languages", #strings, #M.LANGUAGES) or (bad .. " problems"))
    os.exit(bad == 0 and 0 or 1)
end

if arg and arg[0] and arg[0]:match("l10n%.lua$") then main(arg[1]) end
return M
