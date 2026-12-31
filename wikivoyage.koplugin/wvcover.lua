-- The cover is 600 px wide; the height follows opts.ratio (width / height of the screen it is made for, limited to the range of
-- the usual book and e-reader shapes) or is 900 px (the classic 2:3 book cover).
-- Renders the cover image of a guide with KOReader's own widgets: the lead photo of the page (cover-cropped, as square as the
-- text below allows) above a black rule, then the big title, the groups of the book packed into as few small lines as possible
-- (separated by a dot) and the word Wikivoyage. Returns JPEG bytes. KOReader runtime only.

local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local RenderImage = require("ui/renderimage")
local Screen = require("device").screen
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local logger = require("logger")

local Cover = {}

local W = 600
local MARGIN = 44
local PHOTO_HEIGHTS = { 600, 570, 540, 500, 470, 440, 400 } -- square first
local TITLE_START = 88
local TITLE_MIN = 72 -- the photo gives way (down the list above) before the title gets smaller than this
local BOTTOM = 56 -- whitespace under the last line

-- Font:getFace() multiplies the size by the screen's scale factor (a 300 dpi Kindle draws everything about twice as big
-- as the 160 dpi emulator), but the cover is a fixed 600x900 pixel image: ask for sizes in real pixels.
local function face(name, pixels)
    return Font:getFace(name, pixels / (Screen:scaleBySize(100) / 100))
end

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

local function text_block(text, font, size)
    return TextBoxWidget:new{
        text = text,
        face = face(font, size),
        width = W - 2 * MARGIN,
        alignment = "center",
        bold = false,
    }
end

local function text_width(text, size)
    local w = TextWidget:new{ text = text, face = face("cfont", size) }
    local width = w:getSize().w
    w:free()
    return width
end

-- Puts the labels into lines separated by a dot, as many per line as fit the cover width; a label is never split.
local SEPARATOR = "  ·  "
local function pack_lines(labels, size)
    local lines, current = {}, nil
    for _, label in ipairs(labels) do
        local candidate = current and (current .. SEPARATOR .. label) or label
        if current and text_width(candidate, size) > W - 2 * MARGIN then
            lines[#lines + 1] = current
            current = label
        else
            current = candidate
        end
    end
    if current then lines[#lines + 1] = current end
    return lines
end

-- The widgets of the text part for a given title size, and their total height.
local function layout(opts, title_size)
    local items = {}
    local function add(widget, gap_before)
        items[#items + 1] = { widget = widget, gap = gap_before or 0 }
    end
    add(text_block(opts.title, "tfont", title_size))
    for i, line in ipairs(pack_lines(opts.lines or {}, 24)) do
        add(text_block(line, "cfont", 24), i == 1 and 18 or 4)
    end
    local footer_gap = 22
    local total = 0
    for _, it in ipairs(items) do total = total + it.gap + it.widget:getSize().h end
    local footer = text_block(opts.footer or "Wikivoyage", "tfont", 26)
    total = total + footer_gap + footer:getSize().h
    return items, footer, footer_gap, total
end

local function free_all(items, footer)
    for _, it in ipairs(items) do it.widget:free() end
    footer:free()
end

-- Title size and widgets for a text area of area_h pixels: the title shrinks until everything fits.
local function fit(opts, area_h, min_size)
    local size = TITLE_START
    local items, footer, gap, total = layout(opts, size)
    while total > area_h - 30 and size > min_size do
        free_all(items, footer)
        size = size - 4
        items, footer, gap, total = layout(opts, size)
    end
    return items, footer, gap, total, size
end

local function cover_height(ratio)
    if not ratio then return 900 end
    return math.floor(W / math.max(0.62, math.min(0.78, ratio)) + 0.5)
end

-- opts: title, lines (array of strings), footer, photo (bytes or nil), tmp (writable temp file path).
-- Returns JPEG bytes or nil.
function Cover.render(opts)
    local ok, result = pcall(function()
        local H = cover_height(opts.ratio)
        local bb = Blitbuffer.new(W, H, Blitbuffer.TYPE_BBRGB32)
        bb:fill(Blitbuffer.COLOR_WHITE)

        local top, area_h, items, footer, gap, total
        if opts.photo then
            -- the tallest photo that still leaves room for a title of at least TITLE_MIN (the shortest one takes what is left)
            for i, photo_h in ipairs(PHOTO_HEIGHTS) do
                local last = i == #PHOTO_HEIGHTS
                local t_top, t_area = photo_h + 10, H - photo_h - 10 - BOTTOM
                local t_items, t_footer, t_gap, t_total, t_size = fit(opts, t_area, last and 30 or TITLE_MIN)
                if last or (t_size >= TITLE_MIN and t_total <= t_area - 30) then
                    if paint_photo(bb, opts.photo, photo_h) then
                        bb:paintRect(0, photo_h, W, 10, Blitbuffer.COLOR_BLACK)
                        top, area_h, items, footer, gap, total = t_top, t_area, t_items, t_footer, t_gap, t_total
                    else
                        free_all(t_items, t_footer)
                    end
                    break
                end
                free_all(t_items, t_footer)
            end
        end
        if not top then
            top = 90
            area_h = H - 2 * top
            items, footer, gap, total = fit(opts, area_h, 30)
            bb:paintRect(MARGIN, 60, W - 2 * MARGIN, 6, Blitbuffer.COLOR_BLACK)
            bb:paintRect(MARGIN, H - 66, W - 2 * MARGIN, 6, Blitbuffer.COLOR_BLACK)
        end

        local y = top + math.max(24, math.floor((area_h - total) / 2))
        for _, it in ipairs(items) do
            y = y + it.gap
            it.widget:paintTo(bb, MARGIN, y)
            y = y + it.widget:getSize().h
        end
        y = y + gap
        footer:paintTo(bb, MARGIN, y)
        free_all(items, footer)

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
