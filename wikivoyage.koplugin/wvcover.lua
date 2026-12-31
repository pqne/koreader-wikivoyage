-- Renders the cover image of a guide with KOReader's own widgets: the lead photo of the page (cover-cropped)
-- above a black rule, then the title and a small subtitle. Returns JPEG bytes. KOReader runtime only.

local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local RenderImage = require("ui/renderimage")
local TextBoxWidget = require("ui/widget/textboxwidget")
local logger = require("logger")

local Cover = {}

local W, H = 600, 900
local MARGIN = 40

local function paint_photo(bb, data, height)
    local photo = RenderImage:renderImageData(data, #data, false)
    if not photo then return false end
    local pw, ph = photo:getWidth(), photo:getHeight()
    local scale = math.max(W / pw, height / ph)
    local sw, sh = math.ceil(pw * scale), math.ceil(ph * scale)
    local scaled = RenderImage:scaleBlitBuffer(photo, sw, sh, true)
    bb:blitFrom(scaled, 0, 0, math.floor((sw - W) / 2), math.floor((sh - height) / 2), W, height)
    scaled:free()
    return true
end

local function text_block(text, size, bold, width)
    return TextBoxWidget:new{
        text = text,
        face = Font:getFace(bold and "tfont" or "cfont", size),
        width = width,
        alignment = "center",
        bold = false,
    }
end

-- opts: title, subtitle, photo (bytes or nil), tmp (path of a writable temp file). Returns JPEG bytes or nil.
function Cover.render(opts)
    local ok, result = pcall(function()
        local bb = Blitbuffer.new(W, H, Blitbuffer.TYPE_BBRGB32)
        bb:fill(Blitbuffer.COLOR_WHITE)

        local top
        if opts.photo and paint_photo(bb, opts.photo, 560) then
            top = 560
            bb:paintRect(0, top, W, 10, Blitbuffer.COLOR_BLACK)
            top = top + 10
        else
            bb:paintRect(MARGIN, 90, W - 2 * MARGIN, 6, Blitbuffer.COLOR_BLACK)
            top = 90 + 6
        end

        local area_h = H - top - 30
        local size = 56
        local title
        repeat
            if title then title:free() end
            title = text_block(opts.title, size, true, W - 2 * MARGIN)
            size = size - 4
        until title:getSize().h <= area_h * 0.6 or size < 28
        local sub = text_block(opts.subtitle, 26, false, W - 2 * MARGIN)
        local block_h = title:getSize().h + 16 + sub:getSize().h
        local y = top + math.max(20, math.floor((area_h - block_h) / 2))
        title:paintTo(bb, MARGIN, y)
        sub:paintTo(bb, MARGIN, y + title:getSize().h + 16)
        title:free()
        sub:free()
        if top < 560 then
            bb:paintRect(MARGIN, H - 90, W - 2 * MARGIN, 6, Blitbuffer.COLOR_BLACK)
        end

        local good, err = pcall(bb.writeToFile, bb, opts.tmp, "jpg", 85)
        bb:free()
        if not good then error(err) end
        local f = assert(io.open(opts.tmp, "rb"))
        local data = f:read("*a")
        f:close()
        os.remove(opts.tmp)
        return data
    end)
    if not ok then
        logger.warn("wikivoyage: cover rendering failed:", result)
        pcall(os.remove, opts.tmp)
        return nil
    end
    return result
end

return Cover
