-- tests/wowstub.lua -- the subset of the WoW client API that the addon's
-- pure-logic files touch, reimplemented well enough for a headless Lua 5.1
-- process to load them. Loaded once by tests/run.lua before any spec runs.
--
-- Scope is deliberately narrow: only what State.lua/Fixture.lua/Locales
-- need today (CreateFrame, C_Timer.After/NewTicker, GetTime, GetLocale,
-- issecretvalue). print and string.format are stock Lua 5.1 and need no
-- stub -- listed here only to document that the harness relies on them
-- behaving like real Lua, not like the WoW sandbox's versions.
--
-- Anything that touches a real Blizzard frame, template or secure call is
-- out of scope for this harness by design (see CLAUDE.md "Testing"): that
-- kind of code is checked in the UIForever simulator or in-game instead.

-- A single fake clock, advanced only by WowStub.SetTime/AdvanceTime -- never
-- real sleeping, so position-extrapolation tests are deterministic.
local fakeNow = 0

-- C_Timer.After callbacks waiting for their deadline.
local pendingTimers = {}

-- C_Timer.NewTicker tickers, fired (possibly more than once per call) when
-- AdvanceTime crosses one or more of their intervals.
local activeTickers = {}

-- Every frame CreateFrame has handed out, so AdvanceTime can run the OnUpdate
-- handlers of the ones that are effectively visible. OnUpdate is the client's
-- per-frame hook and is "blocked by hiding a frame or its parent"
-- (warcraft.wiki.gg/wiki/UIHANDLER_OnUpdate), which is why visibility is
-- checked rather than just the presence of a handler.
local allFrames = {}

-- One rendered frame of fake time. AdvanceTime walks the clock in steps this
-- size so that per-frame code (an OnUpdate handler) and time-based code (a
-- ticker, or Link/Reader's marker-attempt pacing) see a clock that MOVES
-- between calls, as they do in the client. Firing N callbacks at one frozen
-- timestamp is what a naive stub does, and it hides exactly the bugs that a
-- per-frame poll loop has.
local FRAME_SECONDS = 1 / 60

local WowStub = {}
WowStub.FRAME_SECONDS = FRAME_SECONDS

-- Sets the fake clock to an absolute time. Does NOT fire any pending timer
-- or ticker -- use AdvanceTime for that, so tests are explicit about which
-- callbacks are expected to run.
function WowStub.SetTime(t)
    fakeNow = t
end

function WowStub.GetTime()
    return fakeNow
end

-- Forward declaration: EffectiveVisible is defined with the frame stub below.
local EffectiveVisible

-- Everything due at the current fake time: After callbacks, ticker ticks, and
-- then one OnUpdate pass over the visible frames.
local function FireDue(elapsed)
    for _, timer in ipairs(pendingTimers) do
        if not timer.fired and not timer.cancelled and timer.at <= fakeNow then
            timer.fired = true
            timer.fn()
        end
    end

    for _, ticker in ipairs(activeTickers) do
        while not ticker.cancelled
            and ticker.nextAt <= fakeNow
            and (ticker.iterations == nil or ticker.ticks < ticker.iterations)
        do
            ticker.nextAt = ticker.nextAt + ticker.interval
            ticker.ticks = ticker.ticks + 1
            ticker.fn(ticker.handle)
            if ticker.iterations ~= nil and ticker.ticks >= ticker.iterations then
                ticker.cancelled = true
            end
        end
    end

    for _, frame in ipairs(allFrames) do
        local handler = frame.scripts.OnUpdate
        if handler and EffectiveVisible(frame) then
            handler(frame, elapsed)
        end
    end
end

-- Advances the fake clock by `dt` seconds in FRAME_SECONDS steps, firing
-- every C_Timer.After callback, C_Timer.NewTicker tick and OnUpdate handler
-- due at each step. A ticker can fire more than once in a single call if the
-- advance skips multiple intervals. The last step lands exactly on
-- `fakeNow + dt`, so a ticker whose interval divides `dt` still fires at a
-- whole-numbered time and no floating-point dust accumulates in the clock.
function WowStub.AdvanceTime(dt)
    local target = fakeNow + dt
    local steps = math.max(1, math.ceil(dt / FRAME_SECONDS))
    for i = 1, steps do
        local previous = fakeNow
        fakeNow = (i == steps) and target or math.min(fakeNow + FRAME_SECONDS, target)
        FireDue(fakeNow - previous)
    end
end

-- Clears the fake clock and every pending timer/ticker. Specs should call
-- this between tests that use timers so state doesn't leak across tests
-- that reload a fresh addon namespace but share this one stub.
function WowStub.Reset()
    fakeNow = 0
    pendingTimers = {}
    activeTickers = {}
    allFrames = {}
    WowStub.fontFiles = {}
    WowStub.fontLoaded = {}
    WowStub.fontLatency = 0
    WowStub.fontScale = 1
end

-- The fake client's font files, modelled on what build 71346 was measured to
-- do (spike/WoWifyProbe/README.md):
--   * fontFiles is the set of paths the client knows. Unregistered = SetFont
--     throws "file not found". A value of `true` is an empty placeholder; a
--     table is a data font, one byte per glyph from U+E000.
--   * A path's content is read at its FIRST SetFont and fixed from then on
--     (fontLoaded), whatever is written to it afterwards.
--   * SetFont returns false. A data font becomes the widget's font
--     fontLatency seconds later; an empty file never does, so the widget goes
--     on measuring with the font it had.
--   * Widths follow the slot font: advance (16 + byte) px for a data glyph,
--     16 px for '!', 271 px for '"', 32 px for other ASCII, all times
--     fontScale (the UI scale, which the reader must cancel out).
WowStub.fontFiles = {}
WowStub.fontLoaded = {}
WowStub.fontLatency = 0
WowStub.fontScale = 1

function WowStub.SetFontFile(path, present)
    WowStub.fontFiles[path] = present and true or nil
end

function WowStub.SetFontLatency(seconds) WowStub.fontLatency = seconds end
function WowStub.SetFontScale(scale) WowStub.fontScale = scale end

-- Makes `path` a data font carrying `bytes` (an array of 0..255).
function WowStub.SetFontData(path, bytes)
    local copy = {}
    for i = 1, #bytes do copy[i] = bytes[i] end
    WowStub.fontFiles[path] = copy
end

local function StubTextWidth(font, text)
    if not font then return 10 * #text end -- a stock font: no calibration span
    local width, i = 0, 1
    while i <= #text do
        local b = text:byte(i)
        if b >= 0xE0 and i + 2 <= #text then
            local code = (b - 0xE0) * 4096 + (text:byte(i + 1) - 0x80) * 64 + (text:byte(i + 2) - 0x80)
            local value = font[code - 0xE000 + 1]
            width = width + (value and (16 + value) or 32) -- no such glyph: .notdef
            i = i + 3
        else
            width = width + (b == 0x21 and 16 or b == 0x22 and 271 or 32)
            i = i + 1
        end
    end
    return width * WowStub.fontScale
end

_G.WowStub = WowStub
_G.GetTime = WowStub.GetTime

_G.C_Timer = {}

function _G.C_Timer.After(seconds, callback)
    table.insert(pendingTimers, { at = fakeNow + seconds, fn = callback })
end

function _G.C_Timer.NewTicker(seconds, callback, iterations)
    local ticker = {
        interval = seconds,
        fn = callback,
        iterations = iterations,
        ticks = 0,
        nextAt = fakeNow + seconds,
        cancelled = false,
    }
    -- Real Blizzard tickers are TickerCallback objects with :Cancel(); the
    -- callback itself is invoked with that object as its sole argument.
    ticker.handle = {
        Cancel = function() ticker.cancelled = true end,
        IsCancelled = function() return ticker.cancelled end,
    }
    table.insert(activeTickers, ticker)
    return ticker.handle
end

_G.GetLocale = function()
    return "enUS"
end

-- Forever can return opaque "secret" values from combat-adjacent APIs; the
-- addon's pure-logic files never see real secrets, so the stub always
-- reports "not secret" rather than modeling the real secret-value system.
_G.issecretvalue = function(_)
    return false
end

-- Effective (ancestor-aware) visibility: self and every ancestor up to a
-- parentless root must all have their own `shown` flag true. This is the
-- stub's model of the real client's IsVisible(), which is NOT the same as
-- IsShown() (the frame's own flag only) -- a frame can be IsShown() == true
-- its whole life while never once being effectively visible, if a parent
-- somewhere above it is hidden. UI/Widgets.lua's AttachThemeAutoRestyle
-- relies on exactly this distinction (see its own comment).
--
-- rawget, not plain `f.parent`: a root frame's `parent` is nil, and a Lua
-- table CONSTRUCTOR field set to nil never actually creates that key (`{ x
-- = nil }` is exactly `{}`) -- so a plain `.parent` read on a key that was
-- never really there falls through to NewStubFrame's catch-all __index,
-- which returns a FUNCTION (meant for `obj:someMethod(...)` calls), not
-- nil. rawget bypasses __index entirely and reports what is actually
-- stored (nothing, i.e. nil), which is what a parentless frame's parent
-- must read as.
function EffectiveVisible(frame) -- forward-declared above, for FireDue
    local f = frame
    while f do
        if not f.shown then
            return false
        end
        f = rawget(f, "parent")
    end
    return true
end

-- Every stub frame descended from `frame`, `frame` itself included,
-- collected depth-first. Used only to find which descendants' effective
-- visibility a Show()/Hide() on `frame` actually flips.
local function CollectSubtree(frame, into)
    into = into or {}
    table.insert(into, frame)
    for _, child in ipairs(frame.children) do
        CollectSubtree(child, into)
    end
    return into
end

-- CreateFrame stub: returns a table with a handful of real no-op methods
-- (the ones production code is likely to call before any assertion cares
-- about their effect) plus a catch-all that records every other method
-- call by name, so later specs can assert on frame.calls without this file
-- knowing every Blizzard widget method in advance.
local function NewStubFrame(frameType, name, parent, template)
    local frame = {
        frameType = frameType,
        name = name,
        parent = parent,
        template = template,
        scripts = {},
        events = {},
        shown = true,
        calls = {},
        children = {},
    }

    if type(parent) == "table" and parent.children then
        table.insert(parent.children, frame)
    end

    -- So AdvanceTime can run this frame's OnUpdate, if it ever gets one.
    table.insert(allFrames, frame)

    function frame:SetScript(scriptName, handler)
        self.scripts[scriptName] = handler
    end

    function frame:GetScript(scriptName)
        return self.scripts[scriptName]
    end

    function frame:RegisterEvent(event)
        self.events[event] = true
    end

    function frame:UnregisterEvent(event)
        self.events[event] = nil
    end

    function frame:IsEventRegistered(event)
        return self.events[event] == true
    end

    -- Show()/Hide() set this frame's own flag, then fire OnShow/OnHide on
    -- every descendant (this frame included) whose EFFECTIVE visibility
    -- actually flips as a result -- matching the real client, where showing
    -- a parent fires OnShow on every already-"shown" descendant that only
    -- just became effectively visible, not merely on the frame Show() was
    -- called on. A descendant whose own `shown` flag is false stays
    -- effectively hidden regardless, exactly as in the real client.
    local function SetShownCascading(self, newShown)
        if self.shown == newShown then
            return
        end

        local subtree = CollectSubtree(self)
        local before = {}
        for _, f in ipairs(subtree) do
            before[f] = EffectiveVisible(f)
        end

        self.shown = newShown

        for _, f in ipairs(subtree) do
            local after = EffectiveVisible(f)
            if after ~= before[f] then
                local handler = f.scripts[after and "OnShow" or "OnHide"]
                if handler then
                    handler(f)
                end
            end
        end
    end

    function frame:Show()
        SetShownCascading(self, true)
    end

    function frame:Hide()
        SetShownCascading(self, false)
    end

    -- See the font model above WowStub.SetFontFile.
    function frame:CreateFontString()
        local fs = { setFontCalls = 0, calls = {}, text = "", font = false, pendingFont = false, pendingAt = 0 }
        function fs:SetFont(path)
            self.setFontCalls = self.setFontCalls + 1
            -- Stock client fonts (Fonts\FRIZQT__.TTF etc.) always exist; only
            -- other paths are governed by SetFontFile.
            local stock = type(path) == "string" and path:find("^Fonts[\\/]")
            if stock then return true end
            local file = WowStub.fontFiles[path]
            if not file then
                error("Invalid font asset (" .. tostring(path) .. "): file not found", 2)
            end
            local loaded = WowStub.fontLoaded[path]
            if loaded == nil then
                loaded = type(file) == "table" and file or false
                WowStub.fontLoaded[path] = loaded
            end
            if loaded then
                self.pendingFont, self.pendingAt = loaded, fakeNow + WowStub.fontLatency
            end
            return false
        end
        function fs:SetText(text)
            table.insert(self.calls, "SetText")
            self.text = tostring(text or "")
            return self
        end
        function fs:GetStringWidth()
            if self.pendingFont and fakeNow >= self.pendingAt then
                self.font, self.pendingFont = self.pendingFont, false
            end
            return StubTextWidth(self.font, self.text)
        end
        -- Every other FontString method is a recorded no-op, like frames' catch-all.
        setmetatable(fs, {
            __index = function(t, key)
                if rawget(t, "calls") == nil then
                    rawset(t, "calls", {})
                end
                return function(obj, ...)
                    table.insert(obj.calls, key)
                    return obj
                end
            end,
        })
        return fs
    end

    function frame:IsShown()
        return self.shown
    end

    function frame:IsVisible()
        return EffectiveVisible(self)
    end

    setmetatable(frame, {
        __index = function(_, key)
            return function(self, ...)
                table.insert(self.calls, key)
                return self
            end
        end,
    })

    if name then
        _G[name] = frame
    end

    return frame
end

_G.CreateFrame = function(frameType, name, parent, template)
    return NewStubFrame(frameType, name, parent, template)
end
