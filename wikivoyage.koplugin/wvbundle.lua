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

-- A shallow copy of a page table: finalizing a bundle frees page.html, so pages that are used again (the page view, the
-- cache of a retry) go into the bundle as copies.
function Bundle.copy_page(page)
    local c = {}
    for k, v in pairs(page) do c[k] = v end
    return c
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

-- Another title that leads to a page of the bundle (a redirect such as "Krakow" for "Kraków").
function Bundle:add_alias(from, to)
    if not self.by_title[from] then self.alias[from] = to end
end

-- The links of the pages that the wiki marks as redirects and that do not lead into the bundle yet (to be looked up).
function Bundle:unresolved_redirects()
    local seen, list = {}, {}
    for _, page in ipairs(self.pages) do
        for _i, title in ipairs(Html.redirect_links(page.html or "")) do
            if not seen[title] and not self:resolve(title) then
                seen[title] = true
                list[#list + 1] = title
            end
        end
    end
    table.sort(list)
    return list
end

function Bundle:resolve(title)
    local page = self.by_title[title]
    if not page and self.alias[title] then page = self.by_title[self.alias[title]] end
    return page and page.file or nil
end

-- Cleans every page and rewrites its links. opts.images: keep images (all of them are collected in self.images, in document
-- order, with their rank on the first page that shows them; see capped_images for what a limit would leave out);
-- opts.photo_width: the width of the photos to fetch (see Html.collect_images).
function Bundle:finalize(opts)
    opts = opts or {}
    for _, page in ipairs(self.pages) do
        local html = Html.clean(page.html, { images = opts.images })
        html = Html.rewrite_links(html, {
            lang = self.lang,
            articles = page.articles,
            resolve = function(title) return self:resolve(title) end,
        })
        if opts.images then
            local rank = 0
            html = Html.collect_images(html, self.lang, {
                add = function(src, ext, _, _, file, fallback)
                    local img = self.image_by_src[src]
                    if not img then
                        rank = rank + 1
                        local n = #self.images + 1
                        img = {
                            path = string.format("images/img%05d.%s", n, ext),
                            src = src,
                            file = file,
                            fallback = fallback,
                            mime = Html.IMAGE_EXT[ext],
                            order = n,
                            rank = rank,
                        }
                        self.images[n] = img
                        self.image_by_src[src] = img
                    end
                    return img.path
                end,
            }, opts.photo_width)
        end
        page.body = Html.mark_external(html)
        page.html = nil
    end
    -- jumps to places that do not exist (after cleaning, which removes some elements with ids)
    local ids = {}
    for _, page in ipairs(self.pages) do ids[page.file] = Html.ids(page.body) end
    for _, page in ipairs(self.pages) do
        page.body = Html.drop_missing_anchors(page.body, ids[page.file], function(file) return ids[file] end)
    end
end

-- The images beyond a limit: more than per_page distinct new photos on their page, or beyond the total (document order).
function Bundle:capped_images(per_page, total)
    local over = {}
    for _, img in ipairs(self.images) do
        if img.rank > per_page or img.order > total then over[#over + 1] = img end
    end
    return over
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
