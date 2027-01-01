-- Recorded Wikivoyage answers for the KOReader tests, so that they can run without the network (and the same every time).
-- Loaded by a test script right after KOReader is set up (see the top of integration.lua / ui-smoke.lua / nested.lua). The
-- offline run (scripts/koreader-tests.sh --offline) has fixtures for ui-smoke (Kraków) and integration (Hesse, photos) only;
-- nested.lua and the retries of wvnet on 429/503 are covered by the live run.
--   WV_RECORD=tests/fixtures   run the test against Wikivoyage and save every API answer (re-record when a test changes)
--   WV_FIXTURES=tests/fixtures answer every API request from the saved files; a request that was not recorded fails
-- Photos are not recorded: in both modes every photo request gets the same small generated JPEG (the photo logic is tested
-- with its own replaced fetches; the plugin only needs decodable bytes).
-- It replaces Net.get, the one function all requests go through; the plugin's requests run in Trapper subprocesses, which
-- are forks and keep the replacement. Files: <md5 of the URL>.zst (zstd) plus index.txt (md5 and URL per line, for people).

local ffi = require("ffi")
local Net = require("wvnet")
local md5 = require("ffi/sha2").md5
local zstd = require("ffi/zstd")

local record_dir, replay_dir = os.getenv("WV_RECORD"), os.getenv("WV_FIXTURES")
local dir = record_dir or replay_dir
if not dir then return end

local function path_of(url) return dir .. "/" .. md5(url) .. ".zst" end

local function is_api(url) return url:find("/w/api.php?", 1, true) ~= nil end

-- the stand-in for every photo: a small grey JPEG made with KOReader's own image code
local stub_photo
local function photo()
    if not stub_photo then
        local Blitbuffer = require("ffi/blitbuffer")
        local bb = Blitbuffer.new(96, 64, Blitbuffer.TYPE_BBRGB32)
        bb:fill(Blitbuffer.gray(0.5))
        local tmp = os.tmpname()
        bb:writeToFile(tmp, "jpg", 80)
        bb:free()
        local f = assert(io.open(tmp, "rb"))
        stub_photo = f:read("*a")
        f:close()
        os.remove(tmp)
    end
    return stub_photo
end

local function compress(s)
    local buf, len = zstd.zstd_compress(ffi.cast("const char *", s), #s, 19)
    local out = ffi.string(buf, len)
    ffi.C.free(buf)
    return out
end

local function uncompress(s)
    local buf, len = zstd.zstd_uncompress(ffi.cast("const char *", s), #s)
    local out = ffi.string(buf, len)
    ffi.C.free(buf)
    return out
end

if record_dir then
    os.execute("mkdir -p '" .. record_dir .. "'")
    local real_get = Net.get
    Net.get = function(url, ...)
        if not is_api(url) then return true, photo() end
        local ok, body = real_get(url, ...)
        if ok then
            local path = path_of(url)
            local known = io.open(path, "rb")
            if known then known:close() end
            local f = assert(io.open(path, "wb"))
            f:write(compress(body))
            f:close()
            if not known then -- each answer once in the index
                local index = assert(io.open(record_dir .. "/index.txt", "ab"))
                index:write(md5(url), " ", url, "\n")
                index:close()
            end
        end
        return ok, body
    end
    print("fixtures: recording into " .. record_dir)
else
    Net.get = function(url)
        if not is_api(url) then return true, photo() end
        local f = io.open(path_of(url), "rb")
        if f then
            local data = f:read("*a")
            f:close()
            return true, uncompress(data)
        end
        io.stderr:write("fixtures: not recorded: " .. url .. "\n")
        return false, "not recorded (re-record the fixtures with WV_RECORD)"
    end
    print("fixtures: answering from " .. replay_dir)
end
