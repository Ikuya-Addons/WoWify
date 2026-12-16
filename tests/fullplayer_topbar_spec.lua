-- tests/fullplayer_topbar_spec.lua -- spec for the full player's top bar: the pure
-- model, then the behaviour of the widgets against fake frames, window and skin.
-- Nothing here draws anything: layout and look are checked in game.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local PATH = WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/UI/TopBar.lua"

local function FakeNav(back, forward)
    return { CanBack = function() return back end, CanForward = function() return forward end,
        Current = function() return nil end }
end

-- A frame that remembers what the bar asks of it. Unknown methods return the frame.
local function NewFrame(kind, parent)
    local f = { kind = kind, parent = parent, scripts = {}, shown = true, text = "", focus = false, children = {} }
    if parent and parent.children then parent.children[#parent.children + 1] = f end
    function f:SetScript(name, fn) self.scripts[name] = fn end
    function f:SetShown(v) self.shown = v and true or false end
    function f:Show() self.shown = true end
    function f:Hide()
        self.shown = false
        if self.scripts.OnHide then self.scripts.OnHide(self) end
    end
    function f:IsShown() return self.shown end
    function f:IsVisible() return self.shown end
    function f:GetWidth() return self.width or 1180 end
    function f:SetSize(w) self.width = w end
    function f:GetText() return self.text end
    function f:SetText(t)
        self.text = t
        if self.scripts.OnTextChanged then self.scripts.OnTextChanged(self, false) end
    end
    function f:HasFocus() return self.focus end
    function f:ClearFocus() self.focus = false end
    function f:CreateTexture() return NewFrame("Texture", self) end
    function f:CreateFontString() return NewFrame("FontString", self) end
    -- What the player does.
    function f:Type(t)
        self.focus = true
        self.text = t
        self.scripts.OnTextChanged(self, true)
    end
    setmetatable(f, { __index = function(t, key)
        return function(obj) return obj end
    end })
    return f
end

local function Rig(opts)
    opts = opts or {}
    local saved = { CreateFrame = rawget(_G, "CreateFrame"), C_Timer = rawget(_G, "C_Timer") }
    local rig = { timers = {}, gos = {}, calls = {}, buttons = {}, builders = {}, painters = {} }
    local function Restore()
        rawset(_G, "CreateFrame", saved.CreateFrame)
        rawset(_G, "C_Timer", saved.C_Timer)
    end
    rawset(_G, "CreateFrame", function(kind, _, parent)
        local f = NewFrame(kind, parent)
        if kind == "EditBox" then rig.box = f elseif kind == "Frame" then rig.frames = (rig.frames or 0) + 1 end
        return f
    end)
    rawset(_G, "C_Timer", { NewTimer = function(seconds, fn)
        local t = { seconds = seconds, fn = fn, cancelled = false }
        function t:Cancel() self.cancelled = true end
        rig.timers[#rig.timers + 1] = t
        return t
    end })
    rig.db = { searchAsYouType = opts.asYouType ~= false }
    rig.state = { canSearch = opts.canSearch ~= false }
    local ns = {
        L = setmetatable({}, { __index = function(_, k) return k end }),
        Layout = { DEFAULT_WIDTH = 1180 },
        nav = FakeNav(opts.back, opts.forward),
        Skin = {
            Icon = function(name) return "icons/" .. name, 0, 1, 0, 1 end,
            SetIcon = function() return true end,
            ApplyRound = function() end,
            Font = function() return true end,
            Colours = function()
                local c = { r = 1, g = 1, b = 1, a = 1 }
                return { raised = c, text = c, muted = c }
            end,
        },
        api = {
            State = { Get = function() return rig.state end },
            GetDB = function() return rig.db end,
            Link = {
                Protocol = { MAX_SEARCH_BYTES = 60 },
                Search = {
                    AUTO_DELAY_SECONDS = 0.5,
                    Unescape = function(text, escaped)
                        if escaped then text = text:gsub("||", "|") end
                        return text
                    end,
                    AutoAction = function(enabled, text, current)
                        if enabled == true and #text >= 2 and text ~= current then return "submit" end
                        return nil
                    end,
                },
            },
            Widgets = {
                CreateIconButton = function(parent, o)
                    local b = NewFrame("Button", parent)
                    b.enabled = true
                    b.Icon = NewFrame("Texture", b)
                    function b:SetButtonEnabled(on, reason) self.enabled = on; self.reason = reason end
                    function b:Click() if self.enabled then o.onClick(self) end end
                    rig.buttons[#rig.buttons + 1] = b
                    b.opts = o
                    return b
                end,
            },
        },
        Window = {
            OnBuild = function(fn) rig.builders[#rig.builders + 1] = fn end,
            OnState = function(fn) rig.painters.state = fn end,
            OnTheme = function(fn) rig.painters.theme = fn end,
            OnLayout = function(fn) rig.painters.layout = fn end,
            Go = function(address, o) rig.gos[#rig.gos + 1] = { address = address, opts = o }; return true end,
            Back = function() rig.calls[#rig.calls + 1] = "back" end,
            Forward = function() rig.calls[#rig.calls + 1] = "forward" end,
            Close = function() rig.calls[#rig.calls + 1] = "close" end,
        },
    }
    assert(loadfile(PATH))("WoWify_FullPlayer", ns)
    rig.ns = ns
    rig.top = NewFrame("Frame")
    function rig.build() rig.builders[1]({ top = rig.top }, {}) end
    function rig.paint() rig.painters.state(nil, rig.state) end
    rig.restore = Restore
    return rig
end

local function With(opts, fn)
    local rig = Rig(opts)
    local ok, err = pcall(fn, rig)
    rig.restore()
    if not ok then error(err, 0) end
end

local function Pure()
    local rig = Rig()
    rig.restore()
    return rig.ns.TopBar
end

test("model: no history shows neither arrow and no query", function()
    local m = Pure().Model({ canSearch = true }, FakeNav(false, false), nil)
    assertEqual(m.back, false, "back")
    assertEqual(m.forward, false, "forward")
    assertEqual(m.searchShown, true, "search")
    assertEqual(m.query, "", "query")
end)

test("model: back only", function()
    local m = Pure().Model({ canSearch = true }, FakeNav(true, false), { kind = "library" })
    assertEqual(m.back, true, "back")
    assertEqual(m.forward, false, "forward")
end)

test("model: a search page and an artist page show their query, a list does not", function()
    local Model = Pure().Model
    local nav, st = FakeNav(true, true), { canSearch = true }
    assertEqual(Model(st, nav, { kind = "search", query = "abba" }).query, "abba", "search")
    assertEqual(Model(st, nav, { kind = "artist", query = "abba", item = 0 }).query, "abba", "artist")
    assertEqual(Model(st, nav, { kind = "searchList", query = "abba", item = 1 }).query, "abba", "searchList")
    assertEqual(Model(st, nav, { kind = "list", item = 1, query = "x" }).query, "", "list")
end)

test("model: canSearch false hides the box; the table passed in is reused", function()
    local Model = Pure().Model
    local into = {}
    local m = Model({ canSearch = false }, FakeNav(false, false), nil, into)
    assertEqual(m, into, "reused")
    assertEqual(m.searchShown, false, "hidden")
    assertEqual(Model({}, FakeNav(false, false), nil).searchShown, false, "missing flag")
end)

test("search width stays between 180 and 420", function()
    local W = Pure().SearchWidth
    assertEqual(W(1180), 420, "wide")
    assertEqual(W(820) <= 420 and W(820) >= 180, true, "narrow within bounds")
    assertEqual(W(100), 180, "tiny")
end)

test("nothing is created before the build, and the build runs once", function()
    With(nil, function(rig)
        assertEqual(#rig.builders, 1, "registered")
        assertEqual(#rig.buttons, 0, "no widgets yet")
        rig.build()
        assertEqual(#rig.buttons, 4, "back, forward, close, clear")
        local n = #rig.buttons
        rig.build()
        assertEqual(#rig.buttons, n, "second build does nothing")
    end)
end)

test("a typed change with as-you-type on schedules one timer, a second cancels the first", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("ab")
        assertEqual(#rig.timers, 1, "one timer")
        assertEqual(rig.timers[1].seconds, 0.5, "delay")
        rig.box:Type("abc")
        assertEqual(#rig.timers, 2, "second timer")
        assertEqual(rig.timers[1].cancelled, true, "first cancelled")
        assertEqual(rig.timers[2].cancelled, false, "second live")
        rig.timers[2].fn()
        assertEqual(#rig.gos, 1, "searched once")
        assertEqual(rig.gos[1].address.query, "abc", "text")
        assertEqual(rig.gos[1].opts.typed, true, "typed")
        assertEqual(rig.gos[1].opts.replace, true, "replace")
    end)
end)

test("typing with as-you-type off starts no timer", function()
    With({ asYouType = false }, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        assertEqual(#rig.timers, 0, "no timer")
    end)
end)

test("Enter searches with the text, cancels the timer and clears focus", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("a||b")
        rig.box.scripts.OnEnterPressed(rig.box)
        assertEqual(rig.timers[1].cancelled, true, "timer cancelled")
        assertEqual(#rig.gos, 1, "one search")
        assertEqual(rig.gos[1].address.kind, "search", "kind")
        assertEqual(rig.gos[1].address.query, "a|b", "pipe collapsed")
        assertEqual(rig.gos[1].opts.typed, false, "not typed")
        assertEqual(rig.gos[1].opts.replace, nil, "no replace")
        assertEqual(rig.box.focus, false, "focus gone")
        assertEqual(rig.box.text, "a||b", "text kept")
    end)
end)

test("Escape only clears focus", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        rig.box.scripts.OnEscapePressed(rig.box)
        assertEqual(rig.box.focus, false, "focus")
        assertEqual(#rig.gos, 0, "no search")
        assertEqual(rig.box.text, "abc", "text kept")
    end)
end)

test("text set by code starts nothing and shows the page's query", function()
    With(nil, function(rig)
        rig.ns.nav = FakeNav(true, false)
        rig.ns.nav.Current = function() return { kind = "search", query = "queen" } end
        rig.build(); rig.paint()
        assertEqual(rig.box.text, "queen", "query shown")
        assertEqual(#rig.timers, 0, "no timer")
        assertEqual(#rig.gos, 0, "no search")
    end)
end)

test("the painter does not overwrite what is being typed", function()
    With(nil, function(rig)
        local current = { kind = "search", query = "queen" }
        rig.ns.nav = FakeNav(true, false)
        rig.ns.nav.Current = function() return current end
        rig.build(); rig.paint()
        rig.box:Type("quee")
        current = { kind = "search", query = "other" }
        rig.paint()
        assertEqual(rig.box.text, "quee", "kept while focused")
    end)
end)

test("back and forward call the window only when enabled", function()
    With({ back = true, forward = false }, function(rig)
        rig.build(); rig.paint()
        local back, forward, close = rig.buttons[1], rig.buttons[2], rig.buttons[3]
        assertEqual(back.enabled, true, "back enabled")
        assertEqual(forward.enabled, false, "forward disabled")
        assertEqual(forward.reason, "FULLPLAYER_NO_FORWARD", "reason")
        back:Click(); forward:Click(); close:Click()
        assertEqual(table.concat(rig.calls, ","), "back,close", "calls")
    end)
end)

test("canSearch false hides the box and cancels the pending timer", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        assertEqual(rig.timers[1].cancelled, false, "pending")
        rig.state.canSearch = false
        rig.paint()
        assertEqual(rig.timers[1].cancelled, true, "cancelled")
        assertEqual(rig.box.parent.shown, false, "box background hidden")
    end)
end)

test("hiding the box cancels the pending timer", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        rig.box:Hide()
        assertEqual(rig.timers[1].cancelled, true, "cancelled")
    end)
end)
