-- One progress dialog for a whole download: a title, the current step as text, a single bar (its total is corrected while the
-- download runs, see wvdownload and fraction below) and a Cancel button. KOReader runtime only.
--
-- The dialog also works as the "trap widget" of Trapper:dismissableRunInSubprocess: while a request runs in the background,
-- tapping Cancel calls `dismiss_callback`, which stops that request. Between requests the cancellation is a flag.
--
-- While a download runs the device stays awake: the dialog counts as the user's activity (like a tap) every 30 seconds, so
-- auto-suspend, the Kindle's own sleep timer and auto-dim wait, and standby (Kobo) is prevented while the dialog is shown.

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local InputContainer = require("ui/widget/container/inputcontainer")
local ProgressWidget = require("ui/widget/progresswidget")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local logger = require("logger")
local time = require("ui/time")
local _ = require("wvgettext")
local Screen = Device.screen

local Progress = InputContainer:extend{
    title = "",
    total = 1,
    done = 0,
    -- a bar that changes several times a second is unpleasant on e-ink and every redraw costs time
    redraw_interval = 0.7,
}

function Progress:init()
    self.align = "center"
    self.dimen = Screen:getSize()
    self._cancelled = false
    self._last_redraw = 0

    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
        if Device:hasFewKeys() then self.key_events.Close = { { "Left" } } end
    end

    local width = math.floor(Screen:getWidth() * 0.85)
    local inner = width - 2 * Size.padding.large
    self.title_bar = TitleBar:new{
        width = width,
        align = "left",
        title = self.title,
        title_shrink_font_to_fit = true,
        with_bottom_line = true,
        show_parent = self,
    }
    self.label = TextWidget:new{
        text = "",
        face = Font:getFace("cfont", 22),
        max_width = inner,
    }
    self.cancel_button = Button:new{
        text = _("Cancel"),
        callback = function() self:cancel("the Cancel button") end,
        width = math.floor(inner * 0.5),
        padding_v = Screen:scaleBySize(6),
        show_parent = self,
    }
    self.bar = ProgressWidget:new{
        width = inner,
        height = Screen:scaleBySize(18),
        percentage = 0,
        fillcolor = Blitbuffer.COLOR_BLACK,
    }
    self.inner = inner
    self.group = VerticalGroup:new{
            align = "center",
            self.title_bar,
            VerticalSpan:new{ width = Size.padding.large },
            self.label,
            VerticalSpan:new{ width = Size.padding.default },
            self.bar,
            VerticalSpan:new{ width = Size.padding.large },
            self.cancel_button,
    }
    self.frame = FrameContainer:new{
        radius = Size.radius.window,
        bordersize = Size.border.window,
        padding = Size.padding.large,
        background = Blitbuffer.COLOR_WHITE,
        self.group,
    }
    self[1] = CenterContainer:new{ dimen = Screen:getSize(), self.frame }
end

function Progress:show()
    UIManager:show(self, "ui")
    UIManager:forceRePaint()
    if not self._standby_prevented then
        self._standby_prevented = true
        UIManager:preventStandby()
    end
end

function Progress:close()
    UIManager:close(self)
    if self._standby_prevented then
        self._standby_prevented = false
        UIManager:allowStandby()
    end
end

local KEEP_AWAKE_SECONDS = 30

-- The download counts as activity (see the top): called with every step of the bar.
local function keep_awake(self)
    local now = time.to_s(time.now())
    if self._last_awake and now - self._last_awake < KEEP_AWAKE_SECONDS then return end
    self._last_awake = now
    UIManager.event_hook:execute("InputEvent")
end

-- The bar shows the work done so far, then the rest of the bar stands for the remaining work: when the total changes (the
-- real number of photos, a photo that takes longer than guessed) the bar keeps its place and what is left of it is
-- rescaled to what is left to do. It never moves back and never waits for the work to catch up.
local function fraction(self)
    local base_fraction, base_done = self._f0 or 0, self._d0 or 0
    local left = math.max(self.total - base_done, 1e-9)
    local f = base_fraction + (1 - base_fraction) * (self.done - base_done) / left
    return math.max(0, math.min(1, f))
end

local function rebase(self)
    self._f0 = fraction(self)
    self._d0 = self.done
end

-- What the bar shows (0..1).
function Progress:fraction()
    return fraction(self)
end

function Progress:redraw()
    keep_awake(self)
    self.bar:setPercentage(fraction(self))
    local now = time.to_s(time.now())
    if now - self._last_redraw < self.redraw_interval then return end
    self._last_redraw = now
    UIManager:setDirty(self, "fast", self.frame.dimen)
end

function Progress:setTotal(n)
    rebase(self)
    self.total = n
    self:redraw()
end

function Progress:addTotal(n)
    rebase(self)
    self.total = self.total + n
    self:redraw()
end

-- Shows the current step; returns false once the user has cancelled.
function Progress:setLabel(text)
    keep_awake(self)
    -- a new widget each time: TextWidget cuts a too long text with an ellipsis only when it is built
    self.label:free()
    self.label = TextWidget:new{
        -- rounded down: 100% only once everything is done
        text = string.format("%d%%  ·  %s", math.floor(fraction(self) * 100 + 1e-9), text),
        face = Font:getFace("cfont", 22),
        max_width = self.inner,
    }
    self.group[3] = self.label
    self.group:resetLayout()
    self:redraw()
    return not self._cancelled
end

function Progress:advance(n)
    self.done = math.min(self.total, self.done + (n or 1))
    self:redraw()
end

-- After "create without the remaining photos": carry on.
function Progress:resume()
    self._cancelled = false
    self.cancel_button:setText(_("Cancel"), self.cancel_button.width)
    self.cancel_button:enable()
    UIManager:setDirty(self, "ui", self.frame.dimen)
end

function Progress:isCancelled()
    return self._cancelled
end

-- source: what stopped the download, for the log (so that a stop nobody remembers can be explained)
function Progress:cancel(source)
    if self._cancelled then return end
    logger.info("wikivoyage: download stopped by", source or "the plugin")
    self._cancelled = true
    self.cancel_button:setText(_("Stopping…"), self.cancel_button.width)
    self.cancel_button:disable()
    UIManager:setDirty(self, "ui", self.frame.dimen)
    -- ends a request that runs in a Trapper subprocess right now
    local cb = self.dismiss_callback
    self.dismiss_callback = nil
    if cb then cb() end
end

Progress.onClose = function(self)
    self:cancel("a Close event (Back key, power off or reboot)")
    return true
end

-- What happens to the device while the dialog is open goes into the log too (a download that fails after a sleep).
function Progress:onSuspend() logger.info("wikivoyage: the device goes to sleep during the download") end
function Progress:onResume() logger.info("wikivoyage: the device woke up during the download") end
function Progress:onNetworkDisconnected() logger.info("wikivoyage: the network went away during the download") end

return Progress
