-- A set of Wikivoyage pages that becomes one EPUB. Links between the pages are rewritten to
-- point into the book, everything else keeps (or gets) an absolute wikivoyage.org URL.
-- Pure, no KOReader dependencies.

local Html = require("wvhtml")

local Bundle = {}
Bundle.__index = Bundle

function Bundle.new(lang)
    return setmetatable({
        lang = lang,
        pages = {},
        by_title = {},
        alias = {},
        images = {},
        image_by_src = {},
    }, Bundle)
end

-- Returns false if a page with this (canonical) title is already in the bundle.
function Bundle:add(page, requested_title)
    if self.by_title[page.title] then
        if requested_title and requested_title ~= page.title then self.alias[requested_title] = page.title end
        return false
    end
    page.file = string.format("p%03d.html", #self.pages + 1)
    self.pages[#self.pages + 1] = page
    self.by_title[page.title] = page
    for _, r in ipairs(page.redirects or {}) do self.alias[r.from] = r.to end
    if requested_title and requested_title ~= page.title then self.alias[requested_title] = page.title end
    return true
end

function Bundle:resolve(title)
    local page = self.by_title[title]
    if not page and self.alias[title] then page = self.by_title[self.alias[title]] end
    return page and page.file or nil
end

-- Cleans every page and rewrites its links. opts.images: keep images (collected in self.images),
-- opts.max_images_per_page (default 40, distinct images), opts.max_images_total (default 400).
function Bundle:finalize(opts)
    opts = opts or {}
    local max_images = opts.max_images_per_page or 40
    local max_total = opts.max_images_total or 400
    for _, page in ipairs(self.pages) do
        local html = Html.clean(page.html, { images = opts.images })
        html = Html.rewrite_links(html, {
            lang = self.lang,
            articles = page.articles,
            resolve = function(title) return self:resolve(title) end,
        })
        if opts.images then
            local count, seen = 0, {}
            html = Html.collect_images(html, self.lang, {
                add = function(src, ext, _, _, file, fallback)
                    local img = self.image_by_src[src]
                    if not img then
                        if count >= max_images or #self.images >= max_total then return nil end
                        local n = #self.images + 1
                        img = {
                            path = string.format("images/img%05d.%s", n, ext),
                            src = src,
                            file = file,
                            fallback = fallback,
                            mime = Html.IMAGE_EXT[ext],
                        }
                        self.images[n] = img
                        self.image_by_src[src] = img
                    end
                    if not seen[img.path] then -- the same photo twice on a page counts once
                        seen[img.path] = true
                        count = count + 1
                    end
                    return img.path
                end,
            })
        end
        page.body = html
        page.html = nil
    end
end

-- failed: set of image paths that could not be downloaded.
function Bundle:drop_images(failed)
    if next(failed) == nil then return end
    for _, page in ipairs(self.pages) do
        page.body = page.body:gsub('<img [^>]*src="(images/[^"]*)"[^>]*/>', function(path)
            if failed[path] then return "" end
            return nil
        end)
    end
end

return Bundle
