-- tests/fullplayer_notice_spec.lua -- spec for the full player's notice line
-- (UI/Notice.lua) against fake frames, window, skin and main addon. Nothing here
-- draws anything: the look and the position are checked in game.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local ROOT = WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/"

-- Like the client, a font string refuses text until a font was set. A frame's OnShow and
-- OnHide run when it, or the parent it follows, is shown or hidden.
local function NewFrame(kind, parent)
    local f = { kind = kind, parent = parent, scripts = {}, shown = true, text = "", children = {} }
    if parent and parent.children then parent.children[#parent.children + 1] = f end
    function f:SetScript(name, fn) self.scripts[name] = fn end
    function f:SetShown(v) if v then self:Show() else self:Hide() end end
    function f:Show()
        local was = self.shown
        self.shown = true
        if not was and self.scripts.OnShow then self.scripts.OnShow(self) end
        if not was then
            for _, c in ipairs(self.children) do
                if c.shown and c.scripts.OnShow then c.scripts.OnShow(c) end
            end
        end
    end
    function f:Hide()
        local was = self.shown
        self.shown = false
        if was and self.scripts.OnHide then self.scripts.OnHide(self) end
        if was then
            for _, c in ipairs(self.children) do
                if c.shown and c.scripts.OnHide then c.scripts.OnHide(c) end
            end
        end
    end
    function f:IsShown() return self.shown end
    function f:IsVisible()
        if not self.shown then return false end
        local up = rawget(self, "parent")
        return up == nil or up:IsVisible()
    end
    function f:GetParent() return self.parent end
    function f:GetFrameLevel() return 3 end
    function f:SetFont() self.hasFont = true end
    function f:SetText(t)
        if kind == "FontString" and not self.hasFont then error("Font not set", 2) end
        self.text = t
    end
    function f:GetText() return self.text end
    function f:CreateFontString() return NewFrame("FontString", self) end
    function f:CreateTexture() return NewFrame("Texture", self) end
    setmetatable(f, { __index = function(_, _) return function(obj) return obj end end })
    return f
end

local function Rig()
    local saved = { CreateFrame = rawget(_G, "CreateFrame"), C_Timer = rawget(_G, "C_Timer") }
    local rig = { tickers = {}, builders = {}, themes = {}, slots = 0, art = 0, asked = { slots = 0, art = 0 } }
    rawset(_G, "CreateFrame", function(kind, _, parent) return NewFrame(kind, parent) end)
    rig.timers = {}
    rawset(_G, "C_Timer", {
        NewTicker = function(seconds, fn)
            local t = { seconds = seconds, fn = fn, cancelled = false }
            function t:Cancel() self.cancelled = true end
            rig.tickers[#rig.tickers + 1] = t
            return t
        end,
        NewTimer = function(seconds, fn)
            local t = { seconds = seconds, fn = fn, cancelled = false }
            function t:Cancel() self.cancelled = true end
            rig.timers[#rig.timers + 1] = t
            return t
        end,
    })
    local ns = {
        L = setmetatable({
            FULLPLAYER_NOTICE_SLOTS = "slots low",
            FULLPLAYER_NOTICE_COVERS = "covers low",
        }, { __index = function(_, k) return k end }),
        Skin = {
            Icon = function(name) return "icons/" .. name end,
            SetIcon = function() return true end,
            ApplyRound = function() end,
            Font = function(fontString) fontString.hasFont = true; return true end,
            Colours = function()
                local c = { r = 1, g = 1, b = 1, a = 1 }
                return { raised = c, text = c }
            end,
        },
        Window = {
            OnBuild = function(fn) rig.builders[#rig.builders + 1] = fn end,
            OnTheme = function(fn) rig.themes[#rig.themes + 1] = fn end,
        },
        api = {
            Link = {
                Protocol = { POOL_SIZE = 100, ART_FILES = 20 },
                Session = { SlotsUsed = function() rig.asked.slots = rig.asked.slots + 1; return rig.slots end },
            },
            Browser = { ArtFilesUsed = function() rig.asked.art = rig.asked.art + 1; return rig.art end },
            Widgets = {
                CreateIconButton = function(parent, o)
                    local b = NewFrame("Button", parent)
                    b.Icon = NewFrame("Texture", b)
                    function b:Click() o.onClick(self) end
                    rig.dismiss = b
                    return b
                end,
            },
        },
    }
    assert(loadfile(ROOT .. "Logic/Budget.lua"))("WoWify_FullPlayer", ns)
    assert(loadfile(ROOT .. "UI/Notice.lua"))("WoWify_FullPlayer", ns)
    rig.ns = ns
    rig.window = NewFrame("Frame")
    rig.window.shown = false
    local top, page = NewFrame("Frame", rig.window), NewFrame("Frame", rig.window)
    function rig.build() rig.builders[#rig.builders](({ top = top, page = page })) end
    function rig.tick() local t = rig.tickers[#rig.tickers]; if not t.cancelled then t.fn() end end
    function rig.live()
        local n = 0
        for _, t in ipairs(rig.tickers) do if not t.cancelled then n = n + 1 end end
        return n
    end
    function rig.strip() return rig.dismiss.parent end
    -- Runs the newest timer that was not cancelled, as the client does when its time is up.
    function rig.elapse()
        local t = rig.timers[#rig.timers]
        if t and not t.cancelled then t.cancelled = true; t.fn() end
    end
    function rig.liveTimers()
        local n = 0
        for _, t in ipairs(rig.timers) do if not t.cancelled then n = n + 1 end end
        return n
    end
    rig.restore = function()
        rawset(_G, "CreateFrame", saved.CreateFrame)
        rawset(_G, "C_Timer", saved.C_Timer)
    end
    return rig
end

local function With(fn)
    local rig = Rig()
    local ok, err = pcall(fn, rig)
    rig.restore()
    if not ok then error(err, 0) end
end

test("the notice registers once at load and builds with fonts set before text", function()
    With(function(rig)
        assertEqual(#rig.builders, 1, "one build hook")
        assertEqual(#rig.themes, 1, "one theme hook")
        rig.build()
        rig.themes[1]({})
        assertEqual(rig.strip():IsShown(), false, "nothing to say, nothing shown")
    end)
end)

test("the slots warning shows once at three quarters and is not shown again after dismissal", function()
    With(function(rig)
        rig.build()
        rig.window:Show()
        rig.slots = 74
        rig.tick()
        assertEqual(rig.strip():IsShown(), false, "74 of 100 is quiet")
        rig.slots = 75
        rig.tick()
        assertEqual(rig.strip():IsShown(), true, "75 of 100")
        assertEqual(rig.ns.Notice.Current(), "slots", "which one")
        assertEqual(rig.strip().children[2].text, "slots low", "its text")
        rig.dismiss:Click()
        assertEqual(rig.strip():IsShown(), false, "dismissed")
        rig.slots = 90
        rig.tick()
        assertEqual(rig.strip():IsShown(), false, "not again at 90")
        assertEqual(rig.ns.Notice.Current(), nil, "nothing current")
    end)
end)

test("the cover warning says what frees it and shows once", function()
    With(function(rig)
        rig.build()
        rig.window:Show()
        rig.art = 15
        rig.tick()
        assertEqual(rig.ns.Notice.Current(), "art", "15 of 20")
        rig.dismiss:Click()
        rig.art = 20
        rig.tick()
        assertEqual(rig.ns.Notice.Current(), nil, "not again")
    end)
end)

test("two warnings due together are shown one after the other", function()
    With(function(rig)
        rig.build()
        rig.slots, rig.art = 80, 18
        rig.window:Show() -- the check on show
        assertEqual(rig.ns.Notice.Current(), "slots", "slots first")
        rig.tick()
        assertEqual(rig.ns.Notice.Current(), "slots", "still the first until dismissed")
        rig.dismiss:Click()
        assertEqual(rig.ns.Notice.Current(), "art", "then the covers")
        assertEqual(rig.strip():IsShown(), true, "shown")
        assertEqual(rig.strip().children[2].text, "covers low", "its text")
        rig.dismiss:Click()
        assertEqual(rig.ns.Notice.Current(), nil, "then nothing")
        assertEqual(rig.strip():IsShown(), false, "hidden")
    end)
end)

test("the ticker exists only while the window is shown and never doubles", function()
    With(function(rig)
        rig.build()
        assertEqual(rig.live(), 0, "none while hidden")
        rig.window:Show()
        assertEqual(rig.live(), 1, "one when shown")
        assertEqual(rig.tickers[1].seconds, 30, "every 30 seconds")
        rig.window:Hide()
        assertEqual(rig.live(), 0, "none after hiding")
        rig.window:Show()
        assertEqual(rig.live(), 1, "one again")
        rig.build() -- the shell builds again after a failure
        assertEqual(rig.live(), 1, "a build leaves one: the old ticker is cancelled, the new frame's runs")
        rig.window:Hide()
        rig.window:Show()
        assertEqual(rig.live(), 1, "still one after show, hide, show on the new frame")
        rig.build()
        rig.build()
        rig.window:Hide()
        rig.window:Show()
        assertEqual(rig.live(), 1, "and after building twice more")
    end)
end)

test("showing checks at once, and nothing is checked while the window is hidden", function()
    With(function(rig)
        rig.build()
        assertEqual(rig.asked.slots + rig.asked.art, 0, "nothing asked at build")
        rig.window:Show()
        assertEqual(rig.asked.slots, 1, "slots asked on show")
        assertEqual(rig.asked.art, 1, "covers asked on show")
        rig.window:Hide()
        rig.slots, rig.art = 100, 20
        assertEqual(rig.asked.slots, 1, "no ask while hidden")
        assertEqual(rig.ns.Notice.Current(), nil, "nothing due is shown while hidden")
        rig.window:Show()
        assertEqual(rig.ns.Notice.Current(), "slots", "the next show finds it")
    end)
end)

test("a rebuilt frame shows the message that was on show", function()
    With(function(rig)
        rig.build()
        rig.window:Show()
        rig.slots = 90
        rig.tick()
        rig.window:Hide()
        rig.build()
        assertEqual(rig.ns.Notice.Current(), "slots", "carried over")
        assertEqual(rig.strip():IsShown(), true, "on the new strip")
    end)
end)

test("a main addon without the budget calls says nothing and does not fail", function()
    With(function(rig)
        rig.ns.api.Browser = nil
        rig.ns.api.Link.Session = {}
        rig.build()
        rig.window:Show()
        assertEqual(rig.ns.Notice.Current(), nil, "nothing")
    end)
end)

test("a sentence shows for four seconds and then the strip is quiet", function()
    With(function(rig)
        rig.ns.Notice.Say("before the build") -- nothing built: no error
        rig.build()
        rig.window:Show()
        rig.ns.Notice.Say("Not changed")
        assertEqual(rig.strip():IsShown(), true, "shown")
        assertEqual(rig.strip().children[2].text, "Not changed", "its text")
        assertEqual(rig.timers[#rig.timers].seconds, 4, "four seconds")
        assertEqual(rig.ns.Notice.Current(), nil, "a sentence is not a warning")
        rig.elapse()
        assertEqual(rig.strip():IsShown(), false, "hidden when the time is up")
    end)
end)

test("a newer sentence replaces the one on show and restarts the time", function()
    With(function(rig)
        rig.build()
        rig.window:Show()
        rig.ns.Notice.Say("first")
        rig.ns.Notice.Say("second")
        assertEqual(rig.strip().children[2].text, "second", "the newest wins")
        assertEqual(rig.timers[1].cancelled, true, "the first timer is cancelled")
        assertEqual(rig.liveTimers(), 1, "one timer runs")
        rig.elapse()
        assertEqual(rig.strip():IsShown(), false, "gone after the second one's time")
    end)
end)

test("a warning waiting behind a sentence shows after it", function()
    With(function(rig)
        rig.build()
        rig.window:Show()
        rig.ns.Notice.Say("a sentence")
        rig.slots = 80
        rig.tick()
        assertEqual(rig.ns.Notice.Current(), nil, "the sentence holds the strip")
        assertEqual(rig.strip().children[2].text, "a sentence", "still the sentence")
        rig.elapse()
        assertEqual(rig.ns.Notice.Current(), "slots", "then the warning")
        assertEqual(rig.strip():IsShown(), true, "the strip stays")
        assertEqual(rig.strip().children[2].text, "slots low", "with its text")
    end)
end)

test("a warning on show is not lost when a sentence comes", function()
    With(function(rig)
        rig.build()
        rig.slots = 80
        rig.window:Show()
        assertEqual(rig.ns.Notice.Current(), "slots", "on show")
        rig.ns.Notice.Say("a sentence")
        assertEqual(rig.ns.Notice.Current(), nil, "the sentence is on show")
        rig.elapse()
        assertEqual(rig.ns.Notice.Current(), "slots", "the warning shows again")
        assertEqual(rig.strip().children[2].text, "slots low", "with its text")
        rig.dismiss:Click()
        assertEqual(rig.strip():IsShown(), false, "and can be dismissed")
    end)
end)

test("the dismiss click hides a sentence at once and stops its timer", function()
    With(function(rig)
        rig.build()
        rig.window:Show()
        rig.ns.Notice.Say("a sentence")
        rig.dismiss:Click()
        assertEqual(rig.strip():IsShown(), false, "hidden")
        assertEqual(rig.liveTimers(), 0, "no timer left")
    end)
end)

test("hiding the window ends a sentence and cancels its timer", function()
    With(function(rig)
        rig.build()
        rig.window:Show()
        rig.ns.Notice.Say("a sentence")
        rig.window:Hide()
        assertEqual(rig.liveTimers(), 0, "no timer while hidden")
        assertEqual(rig.strip():IsShown(), false, "strip hidden")
        rig.window:Show()
        assertEqual(rig.strip():IsShown(), false, "the sentence is not shown again")
    end)
end)
