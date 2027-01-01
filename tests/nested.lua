-- The parts of the parts (New York City -> Manhattan -> its districts): the user is asked once; "Add" includes them, "Skip" does not.
--   ./luajit nested.lua /path/to/wikivoyage.koplugin /out/dir        (KOReader's LuaJIT, needs network access)
local plugin, outdir = arg[1], arg[2]
package.path = plugin .. "/?.lua;" .. package.path
require("setupkoenv")
G_defaults = require("luadefaults"):open()
G_reader_settings = require("luasettings"):open(outdir .. "/settings.reader.lua")
require("document/canvascontext"):init(require("device"))
dofile((arg[0]:gsub("[^/]*$", "")) .. "fixtures.lua") -- WV_FIXTURES / WV_RECORD: recorded answers instead of the network

local Download = require("wvdownload")

local function check(cond, msg)
    if not cond then error("FAIL: " .. msg, 2) end
    print("ok   " .. msg)
end

local root = assert(Download.fetch_page("en", "New York City", true))
local Groups = require("wvgroups")
local groups = Groups.of_kinds(Groups.build(root, "en"), { parts = true })
local sub = groups[1].titles
check(#sub >= 3, "New York City has parts: " .. table.concat(sub, ", "))
local progress = require("wvprogress"):new{ title = "Nested" }
local cache = { pages = {}, images = {} }

local real = Download.choose
local seen_options
local function answer(value)
    Download.choose = function(_, options)
        seen_options = {}
        for _i, o in ipairs(options) do seen_options[#seen_options + 1] = o[2] end
        return value
    end
end

answer("skip")
local _, skipped = Download.run(root, groups, { lang = "en", dir = outdir, images = false, progress = progress, cache = cache, max_pages = 100 })
check(skipped.nested_pages == 0, "Skip leaves the nested parts out")
check(table.concat(seen_options, ",") == "skip,all", "within the limit the choice is Skip / Add all")

answer("all")
local _, added = Download.run(root, groups, { lang = "en", dir = outdir, images = false, progress = progress, cache = cache, max_pages = 100 })
check(added.nested_pages >= 10, "Add includes the parts of Manhattan (" .. added.nested_pages .. " pages)")
check(added.pages == 1 + #sub + added.nested_pages, "the book has the page, its parts and the nested parts (" .. added.pages .. " pages)")

local small = 1 + #sub + 4
answer("limit")
local _, limited = Download.run(root, groups, { lang = "en", dir = outdir, images = false, progress = progress, cache = cache, max_pages = small })
check(limited.nested_pages == 4, "'within the limit' caps the nested parts (" .. limited.nested_pages .. ")")
check(table.concat(seen_options, ",") == "skip,limit,all", "over the limit the choice is Skip / within the limit / Add all")

answer("all")
local _, over = Download.run(root, groups, { lang = "en", dir = outdir, images = false, progress = progress, cache = cache, max_pages = small })
check(over.nested_pages == added.nested_pages, "'Add all' overrides the page limit (" .. over.nested_pages .. " pages although the limit was " .. small .. ")")

answer("limit")
local _, full = Download.run(root, groups, { lang = "en", dir = outdir, images = false, progress = progress, cache = cache, max_pages = 1 + #sub })
check(table.concat(seen_options, ",") == "skip,all", "with the limit already reached there is no 'within the limit' button")
check(full.nested_pages == 0, "choosing 'within the limit' with no room adds nothing")
Download.choose = real
print("done")
