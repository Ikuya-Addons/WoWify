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

-- Every widget call the bar makes is counted, to show that an unchanged state costs none.
local calls = 0

-- A frame that remembers what the bar asks of it. Unknown methods return the frame.
-- Like the client, a font string and an edit box refuse text until a font was set.
local function NewFrame(kind, parent)
    local f = { kind = kind, parent = parent, scripts = {}, shown = true, text = "", focus = false, children = {} }
    if parent and parent.children then parent.children[#parent.children + 1] = f end
    function f:SetScript(name, fn) self.scripts[name] = fn end
    function f:SetShown(v) calls = calls + 1; self.shown = v and true or false end
    function f:Show() calls = calls + 1; self.shown = true end
    function f:Hide()
        calls = calls + 1
        self.shown = false
        if self.scripts.OnHide then self.scripts.OnHide(self) end
    end
    function f:GetParent() return self.parent end
    function f:IsShown() return self.shown end
    function f:IsVisible() return self.shown end
    function f:GetWidth() return self.width or 1180 end
    function f:SetSize(w) self.width = w end
    function f:GetText() calls = calls + 1; return self.text end
    function f:SetFont() self.hasFont = true end
    function f:SetText(t)
        calls = calls + 1
        if (kind == "FontString" or kind == "EditBox") and not self.hasFont then
            error("Font not set", 2)
        end
        self.text = t
        if self.scripts.OnTextChanged then self.scripts.OnTextChanged(self, false) end
    end
    function f:HasFocus() calls = calls + 1; return self.focus end
    function f:ClearFocus()
        calls = calls + 1
        local had = self.focus
        self.focus = false
        if had and self.scripts.OnEditFocusLost then self.scripts.OnEditFocusLost(self) end
    end
    function f:SetFocus()
        calls = calls + 1
        local had = self.focus
        self.focus = true
        if not had and self.scripts.OnEditFocusGained then self.scripts.OnEditFocusGained(self) end
    end
    function f:CreateTexture() return NewFrame("Texture", self) end
    function f:CreateFontString() return NewFrame("FontString", self) end
    -- What the player does.
    function f:Type(t)
        self.focus = true
        self.text = t
        self.scripts.OnTextChanged(self, true)
    end
    setmetatable(f, { __index = function(_, _)
        return function(obj) calls = calls + 1; return obj end
    end })
    return f
end

local function Rig(opts)
    opts = opts or {}
    local saved = { CreateFrame = rawget(_G, "CreateFrame"), C_Timer = rawget(_G, "C_Timer") }
    local rig = { timers = {}, gos = {}, calls = {}, buttons = {}, builders = {},
        painters = { state = {}, theme = {}, layout = {} } }
    local function Restore()
        rawset(_G, "CreateFrame", saved.CreateFrame)
        rawset(_G, "C_Timer", saved.C_Timer)
    end
    rawset(_G, "CreateFrame", function(kind, _, parent)
        local f = NewFrame(kind, parent)
        if kind == "EditBox" then rig.box = f end
        return f
    end)
    rawset(_G, "C_Timer", { NewTimer = function(seconds, fn)
        local t = { seconds = seconds, fn = fn, cancelled = false }
        function t:Cancel() self.cancelled = true end
        rig.timers[#rig.timers + 1] = t
        return t
    end })
    rig.db = {}
    if not opts.asYouTypeUnset then rig.db.searchAsYouType = opts.asYouType ~= false end
    -- The main addon's own search logic, not a copy of it.
    local main = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "State.lua"))("WoWify", main)
    main.State.Set({ canSearch = opts.canSearch ~= false })
    rig.state = main.State.Get()
    -- The commands the bar's own typing timer sends through the main addon's search.
    rig.sent = {}
    rig.played = {}
    main.Link.Controls = { Search = function(op, item, text)
        rig.sent[#rig.sent + 1] = { op = op, item = item, text = text }
        return true, 0
    end, SearchPlay = function(rev, item, track, action)
        rig.played[#rig.played + 1] = { rev = rev, item = item, track = track, action = action }
        return true
    end }
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", main)
    assert(loadfile(base .. "Link/Search.lua"))("WoWify", main)
    assert(loadfile(base .. "Link/Recents.lua"))("WoWify", main)
    assert(loadfile(base .. "Link/Suggest.lua"))("WoWify", main)
    main.db = rig.db
    rig.dropdowns = {}
    local ns = {
        L = setmetatable({}, { __index = function(_, k) return k end }),
        Layout = { DEFAULT_WIDTH = 1180 },
        nav = FakeNav(opts.back, opts.forward),
        Skin = {
            Icon = function(name) return "icons/" .. name, 0, 1, 0, 1 end,
            SetIcon = function() return true end,
            ApplyRound = function() end,
            Font = function(fontString) fontString.hasFont = true; return true end,
            GlyphButton = function(parent, o)
                local b = NewFrame("Button", parent)
                b.enabled = true
                b.Icon = NewFrame("Texture", b)
                function b:SetButtonEnabled(on, reason) self.enabled = on; self.reason = reason end
                function b:Restyle() self.restyled = (rawget(self, "restyled") or 0) + 1 end
                function b:Click() if self.enabled then o.onClick(self) end end
                rig.buttons[#rig.buttons + 1] = b
                b.opts = o
                return b
            end,
            Colours = function()
                local c = { r = 1, g = 1, b = 1, a = 1 }
                return { raised = c, text = c, muted = c }
            end,
        },
        api = {
            State = main.State,
            Browser = { PlayBlocked = function() return nil end },
            GetDB = function() return rig.db end,
            Link = main.Link,
            -- A dropdown that records what the bar forwards to it.
            Suggest = { Create = function(parent, o)
                local dd = { parent = parent, opts = o, log = {},
                    handleEnter = opts.ddEnter, consumeEscape = opts.ddEscape }
                local function Log(what) dd.log[#dd.log + 1] = what end
                function dd:OnTextChanged(userInput) Log("text:" .. tostring(userInput)) end
                function dd:OnFocusGained() Log("focus") end
                function dd:OnFocusLost() Log("blur") end
                function dd:OnKey(key) Log("key:" .. tostring(key)); return false end
                function dd:OnEscape() Log("escape"); return self.consumeEscape == true end
                function dd:OnEnter() Log("enter"); return self.handleEnter == true end
                function dd:Close() Log("close") end
                function dd:Refresh() Log("refresh") end
                rig.dropdowns[#rig.dropdowns + 1] = dd
                return dd
            end },
        },
        Window = {
            OnBuild = function(fn) rig.builders[#rig.builders + 1] = fn end,
            OnState = function(fn) rig.painters.state[#rig.painters.state + 1] = fn end,
            OnTheme = function(fn) rig.painters.theme[#rig.painters.theme + 1] = fn end,
            OnLayout = function(fn) rig.painters.layout[#rig.painters.layout + 1] = fn end,
            Go = function(address, o) rig.gos[#rig.gos + 1] = { address = address, opts = o }; return true end,
            -- The window's own: ends a typing session that led nowhere.
            EndPreview = function()
                rig.ended = (rig.ended or 0) + 1
                if main.State.Get().suggest then return main.Link.Search.Restore() end
                return false
            end,
            Back = function() rig.calls[#rig.calls + 1] = "back" end,
            Forward = function() rig.calls[#rig.calls + 1] = "forward" end,
            Close = function() rig.calls[#rig.calls + 1] = "close" end,
        },
    }
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/UI/Suggestions.lua"))("WoWify_FullPlayer", ns)
    assert(loadfile(PATH))("WoWify_FullPlayer", ns)
    rig.ns = ns
    rig.main = main
    rig.top = NewFrame("Frame")
    -- Builds into `top` (the shell may call the builder again on a new region).
    function rig.build(top)
        rig.top = top or rig.top
        rig.builders[1]({ top = rig.top }, {})
    end
    function rig.paint() rig.painters.state[1](nil, rig.state) end
    function rig.resetCalls() calls = 0 end
    function rig.callCount() return calls end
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

test("back, forward and close sit on a circle of 32; clear is a plain glyph; a theme change restyles all", function()
    With(nil, function(rig)
        rig.build()
        local back, forward, close, clear = rig.buttons[1], rig.buttons[2], rig.buttons[3], rig.buttons[4]
        for i, b in ipairs({ back, forward, close }) do
            assertEqual(b.opts.circle, true, "circle " .. i)
            assertEqual(b.opts.size, 32, "size " .. i)
        end
        assertEqual(clear.opts.circle, nil, "clear has no circle")
        rig.painters.theme[1]({})
        for i, b in ipairs({ back, forward, close, clear }) do
            assertEqual(rawget(b, "restyled"), 1, "restyled " .. i)
        end
    end)
end)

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

test("callbacks are registered once at load; nothing exists before the build", function()
    With(nil, function(rig)
        assertEqual(#rig.builders, 1, "builder")
        assertEqual(#rig.painters.state, 1, "state painter")
        assertEqual(#rig.painters.theme, 1, "theme painter")
        assertEqual(#rig.painters.layout, 1, "layout painter")
        assertEqual(#rig.buttons, 0, "no widgets yet")
        rig.painters.state[1](nil, rig.state)
        rig.painters.theme[1]({})
        rig.painters.layout[1]()
        rig.build()
        assertEqual(#rig.buttons, 5, "back, forward, close, clear, home")
        assertEqual(#rig.painters.state, 1, "still one state painter")
    end)
end)

test("a second build makes a fresh set on the new region and the painters act on it", function()
    With({ back = true }, function(rig)
        rig.build(); rig.paint()
        local firstBox, firstBack = rig.box, rig.buttons[1]
        local second = NewFrame("Frame")
        rig.build(second)
        assertEqual(#rig.buttons, 10, "five more widgets")
        assertEqual(rig.buttons[6].parent, second, "new back button is on the new region")
        assertEqual(#rig.painters.state, 1, "no callbacks added")
        assertEqual(rig.box ~= firstBox, true, "new box")
        rig.paint()
        assertEqual(rig.buttons[6].enabled, true, "new back painted")
        rig.ns.nav.Current = function() return { kind = "search", query = "queen" } end
        rig.paint()
        assertEqual(rig.box.text, "queen", "new box shows the query")
        assertEqual(firstBox.text, "", "old box untouched")
        rig.box:Type("abc")
        assertEqual(#rig.timers, 1, "typing on the new box")
        assertEqual(firstBack.parent ~= second, true, "old back stays on the old region")
    end)
end)

test("a failed build leaves no stale timer and the next build works", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        local stale = rig.timers[1]
        rig.build(NewFrame("Frame"))
        assertEqual(stale.cancelled, true, "old timer cancelled")
        stale.fn()
        assertEqual(#rig.gos, 0, "old timer does nothing")
    end)
end)

test("the box and the hint have a font before any text is set", function()
    With(nil, function(rig)
        rig.build()
        assertEqual(rig.box.hasFont, true, "box font")
        assertEqual(rig.box.children[1].hasFont, true, "hint font")
        rig.paint()
    end)
end)

test("the theme painter sets the font again", function()
    With(nil, function(rig)
        rig.build()
        rig.box.hasFont = false
        rig.painters.theme[1]({})
        assertEqual(rig.box.hasFont, true, "box")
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
        assertEqual(#rig.gos, 0, "the typing timer does not navigate")
        assertEqual(#rig.sent, 1, "searched once")
        assertEqual(rig.sent[1].text, "abc", "text")
        assertEqual(rig.state.suggest.query, "abc", "held for the list")
        assertEqual(rig.state.search, nil, "the page's set is untouched")
    end)
end)

test("the typing timer sends a typed pipe collapsed and leaves the page where it is", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("a||b")
        rig.timers[1].fn()
        assertEqual(rig.sent[1].text, "a|b", "collapsed")
        assertEqual(#rig.gos, 0, "no navigation")
    end)
end)

test("losing focus drops the pending search and puts the page's set back", function()
    With(nil, function(rig)
        rig.state.search = { query = "abba", rev = 3, depth = 0, status = "ok", total = 1,
            rows = { { kind = 5, name = "N", sub = "", count = 1 } } }
        rig.build(); rig.paint()
        rig.box:Type("queen")
        rig.timers[1].fn()
        rig.sent = {}
        rig.box:ClearFocus()
        assertEqual(rig.ended ~= nil, true, "the window was told")
        assertEqual(rig.state.suggest, nil, "preview ended")
        assertEqual(#rig.sent, 1, "the shown query is asked for again")
        assertEqual(rig.sent[1].text, "abba", "the page's query")
        rig.box:Type("queen")
        rig.box:ClearFocus()
        assertEqual(rig.timers[#rig.timers].cancelled, true, "a pending timer is dropped by the focus loss")
    end)
end)

test("picking a Spotify line promotes the typed set before the plan acts", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("queen")
        rig.timers[1].fn()
        -- The companion answered the typed search: one artist.
        rig.state.suggest = { query = "queen", rev = 5, depth = 0, status = "ok", total = 1,
            rows = { { kind = 5, name = "Song", sub = "", count = 1 } } }
        local dd = rig.dropdowns[1]
        rig.sent = {}
        dd.opts.onPick({ type = "spotify", kind = 5, item = 0, name = "Song", sub = "" })
        assertEqual(rig.state.suggest, nil, "promoted")
        assertEqual(rig.state.search.query, "queen", "the page's set is the list's")
        assertEqual(#rig.played, 1, "the song plays")
        assertEqual(rig.played[1].rev, 5, "from the set the line came from")
        assertEqual(#rig.sent, 0, "no command for the promotion or the focus loss that follows")
    end)
end)

test("typing with the as-you-type key never saved starts one timer", function()
    With({ asYouTypeUnset = true }, function(rig)
        assertEqual(rig.db.searchAsYouType, nil, "key absent")
        rig.build(); rig.paint()
        rig.box:Type("abc")
        assertEqual(#rig.timers, 1, "one timer")
        assertEqual(rig.timers[1].seconds, 0.5, "delay")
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

test("hiding the box clears its focus", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        rig.box:Hide()
        assertEqual(rig.box.focus, false, "focus")
    end)
end)

test("canSearch turning false clears focus and a fired old timer does nothing", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        rig.state.canSearch = false
        rig.paint()
        assertEqual(rig.box.focus, false, "focus")
        rig.timers[1].fn()
        assertEqual(#rig.gos, 0, "nothing searched")
    end)
end)

test("a timer cancelled by Enter does nothing when its callback runs anyway", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        rig.box.scripts.OnEnterPressed(rig.box)
        assertEqual(#rig.gos, 1, "the Enter search")
        rig.timers[1].fn()
        assertEqual(#rig.gos, 1, "still one")
    end)
end)

test("a timer cancelled by hiding does nothing when its callback runs anyway", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        rig.box:Hide()
        rig.timers[1].fn()
        assertEqual(#rig.gos, 0, "nothing searched")
    end)
end)

test("going back within the delay cancels the pending search", function()
    With({ back = true }, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        rig.buttons[1]:Click()
        assertEqual(rig.timers[1].cancelled, true, "cancelled")
        rig.timers[1].fn()
        assertEqual(#rig.gos, 0, "no search")
    end)
end)

test("home opens the library and cancels the pending search", function()
    With({}, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        rig.buttons[5]:Click()
        assertEqual(rig.timers[1].cancelled, true, "cancelled")
        assertEqual(#rig.gos, 1, "one navigation")
        assertEqual(rig.gos[1].address.kind, "library", "to the library")
    end)
end)

test("forward and close cancel the pending search too", function()
    With({ forward = true }, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        rig.buttons[2]:Click()
        assertEqual(rig.timers[1].cancelled, true, "forward")
        rig.box:Type("abcd")
        rig.buttons[3]:Click()
        assertEqual(rig.timers[2].cancelled, true, "close")
    end)
end)

test("navigating to another page within the delay cancels the pending search", function()
    With(nil, function(rig)
        rig.ns.nav.Current = function() return { kind = "library" } end
        rig.build(); rig.paint()
        rig.box:Type("abc")
        rig.ns.nav.Current = function() return { kind = "list", item = 2 } end
        rig.paint()
        assertEqual(rig.timers[1].cancelled, true, "cancelled")
        rig.timers[1].fn()
        assertEqual(#rig.gos, 0, "no search")
    end)
end)

test("the page the typing timer opened leaves the box and its focus alone", function()
    With(nil, function(rig)
        rig.ns.nav.Current = function() return { kind = "library" } end
        rig.build(); rig.paint()
        rig.box:Type("abc")
        rig.timers[1].fn()
        assertEqual(#rig.sent, 1, "searched")
        rig.ns.nav.Current = function() return { kind = "search", query = "abc" } end
        rig.paint()
        assertEqual(rig.box.text, "abc", "text kept")
        assertEqual(rig.box.focus, true, "focus kept")
        assertEqual(#rig.sent, 1, "no second search")
    end)
end)

test("typing below the minimum while a search is shown cancels the timer and does nothing else", function()
    With(nil, function(rig)
        rig.ns.nav.Current = function() return { kind = "search", query = "abc" } end
        rig.build(); rig.paint()
        rig.box:Type("abcd")
        assertEqual(rig.timers[1].cancelled, false, "pending")
        rig.box:Type("a")
        assertEqual(rig.timers[1].cancelled, true, "cancelled")
        assertEqual(#rig.timers, 1, "no new timer")
        assertEqual(#rig.gos, 0, "no search")
    end)
end)

test("the clear button empties the box, cancels the timer and keeps focus", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        local clear = rig.buttons[4]
        assertEqual(clear.shown, true, "visible while there is text")
        clear:Click()
        assertEqual(rig.box.text, "", "empty")
        assertEqual(rig.box.focus, true, "focus kept")
        assertEqual(rig.timers[1].cancelled, true, "timer cancelled")
        assertEqual(clear.shown, false, "hidden at once")
        rig.timers[1].fn()
        assertEqual(#rig.gos, 0, "no search")
    end)
end)

test("a state change that alters nothing makes no widget call", function()
    With({ back = true }, function(rig)
        rig.build(); rig.paint()
        rig.resetCalls()
        rig.paint()
        rig.painters.state[1]("position", { canSearch = true })
        assertEqual(rig.callCount(), 0, "widget calls")
    end)
end)

test("a typed pipe in the page's query goes back into the box doubled", function()
    With(nil, function(rig)
        rig.ns.nav.Current = function() return { kind = "search", query = "a|b" } end
        rig.build(); rig.paint()
        assertEqual(rig.box.text, "a||b", "doubled")
    end)
end)

test("a disabled button gives its reason", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        assertEqual(rig.buttons[1].reason, "FULLPLAYER_NO_BACK", "back reason")
    end)
end)

test("the search box at 820 wide is within bounds and clears the buttons", function()
    local W = Pure().SearchWidth
    assertEqual(W(820), 420, "820")
    assertEqual(W(400) < 420, true, "shrinks when narrow")
end)

local function Log(dd) return table.concat(dd.log, ",") end

test("the dropdown is made once per build, under the bar's parent and anchored on the search background", function()
    With(nil, function(rig)
        local window = NewFrame("Frame")
        local top = NewFrame("Frame", window)
        rig.build(top)
        assertEqual(#rig.dropdowns, 1, "one dropdown")
        local dd = rig.dropdowns[1]
        assertEqual(dd.parent, window, "parent is the bar's parent")
        assertEqual(dd.opts.anchor, rig.box.parent, "anchored on the search background")
        assertEqual(dd.opts.box, rig.box, "the box")
        rig.paint(); rig.painters.theme[1]({}); rig.painters.layout[1]()
        assertEqual(#rig.dropdowns, 1, "painting makes no more")
        rig.build(NewFrame("Frame", window))
        assertEqual(#rig.dropdowns, 2, "a new build makes a new one")
    end)
end)

test("Enter that the dropdown handles opens nothing and records nothing", function()
    With({ ddEnter = true }, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        rig.box.scripts.OnEnterPressed(rig.box)
        assertEqual(#rig.gos, 0, "no search")
        assertEqual(rig.db.recentSearches, nil, "nothing recorded")
        assertEqual(rig.timers[1].cancelled, false, "the typing timer is left alone")
    end)
end)

test("Enter that the dropdown leaves searches once and records the text", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("a||b")
        rig.box.scripts.OnEnterPressed(rig.box)
        assertEqual(#rig.gos, 1, "one search")
        assertEqual(rig.timers[1].cancelled, true, "typing timer cancelled")
        assertEqual(rig.db.recentSearches[1], "a|b", "recorded as typed")
    end)
end)

test("Enter without a connection that can search records nothing", function()
    With({ canSearch = false }, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        rig.box.scripts.OnEnterPressed(rig.box)
        assertEqual(rig.db.recentSearches, nil, "nothing recorded")
    end)
end)

test("a search the typing timer runs is not recorded", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        rig.timers[1].fn()
        assertEqual(#rig.sent, 1, "searched")
        assertEqual(rig.db.recentSearches, nil, "not recorded")
    end)
end)

test("Escape the dropdown consumed keeps the focus", function()
    With({ ddEscape = true }, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        rig.box.scripts.OnEscapePressed(rig.box)
        assertEqual(rig.box.focus, true, "focus kept")
    end)
end)

test("Escape the dropdown did not consume clears the focus", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("abc")
        rig.box.scripts.OnEscapePressed(rig.box)
        assertEqual(rig.box.focus, false, "focus cleared")
    end)
end)

test("typing, text set by code and focus changes are forwarded to the dropdown", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        local dd = rig.dropdowns[1]
        dd.log = {}
        rig.box:SetFocus()
        rig.box:Type("ab")
        rig.box:SetText("abc")
        rig.box:ClearFocus()
        assertEqual(Log(dd), "focus,text:true,text:false,blur", "forwarded in order")
    end)
end)

test("the arrow scripts and the key script forward their key", function()
    With(nil, function(rig)
        rig.build()
        local dd = rig.dropdowns[1]
        rig.box.scripts.OnKeyDown(rig.box, "DOWN")
        rig.box.scripts.OnArrowPressed(rig.box, "UP")
        assertEqual(Log(dd), "key:DOWN,key:UP", "forwarded")
    end)
end)

test("hiding the box, the clear button and the navigation buttons close the dropdown", function()
    With({ back = true }, function(rig)
        rig.build(); rig.paint()
        local dd = rig.dropdowns[1]
        rig.box:Type("abc")
        dd.log = {}
        rig.buttons[1]:Click()
        assertEqual(Log(dd), "close", "back")
        dd.log = {}
        rig.buttons[4]:Click()
        assertEqual(Log(dd):find("focus", 1, true) ~= nil, true, "clear gives the list the focus again")
        dd.log = {}
        rig.box:Hide()
        assertEqual(Log(dd):find("close", 1, true) ~= nil, true, "hide")
    end)
end)

test("the clear button reopens the recent searches while the box keeps its focus", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        local dd = rig.dropdowns[1]
        rig.box:SetFocus()
        rig.box:Type("ab")
        dd.log = {}
        rig.buttons[4]:Click()
        assertEqual(rig.box.text, "", "emptied")
        assertEqual(rig.box.focus, true, "focus kept")
        assertEqual(Log(dd):find("focus", 1, true) ~= nil, true, "the dropdown is told the box has focus")
        assertEqual(Log(dd):sub(-5), "focus", "and nothing closes it afterwards")
    end)
end)

test("the dropdown is enabled only while the search box is shown and a search is possible", function()
    With(nil, function(rig)
        rig.build()
        local o = rig.dropdowns[1].opts
        assertEqual(o.isEnabled(), false, "before the first paint")
        rig.paint()
        assertEqual(o.isEnabled(), true, "shown")
        rig.state.canSearch = false
        assertEqual(o.isEnabled(), false, "no search possible")
    end)
end)

test("the box going away for lack of a connection closes the dropdown", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        local dd = rig.dropdowns[1]
        dd.log = {}
        rig.state.canSearch = false
        rig.paint()
        assertEqual(Log(dd):find("close", 1, true) ~= nil, true, "closed")
    end)
end)

test("text the painter puts in the box closes the dropdown", function()
    With(nil, function(rig)
        rig.ns.nav.Current = function() return { kind = "search", query = "queen" } end
        rig.build(); rig.paint()
        assertEqual(Log(rig.dropdowns[1]):find("close", 1, true) ~= nil, true, "closed")
    end)
end)

test("the dropdown's lines are the recent searches for an empty box", function()
    With(nil, function(rig)
        rig.db.recentSearches = { "queen", "abba" }
        rig.build(); rig.paint()
        local lines = rig.dropdowns[1].opts.getLines("", false)
        assertEqual(lines[1].text, "queen", "newest first")
        assertEqual(lines[#lines].type, "clear", "clear line last")
    end)
end)

test("the dropdown keeps the searching line while the search for the typed text is loading", function()
    With(nil, function(rig)
        rig.ns.nav.Current = function() return { kind = "search", query = "abba" } end
        rig.state.search = { query = "abba", rev = 0, depth = 0, status = "loading", total = 0, rows = {} }
        rig.build(); rig.paint()
        local o = rig.dropdowns[1].opts
        assertEqual(o.wantsSpotify("abba"), true, "wanted while loading")
        local lines = o.getLines("abba", false)
        assertEqual(lines[#lines].type, "searching", "the wait line stays")
        rig.state.search.status = "ok"
        assertEqual(o.wantsSpotify("abba"), false, "not once it has finished")
    end)
end)

test("the dropdown wants Spotify lines for new typed text but not for the text already shown", function()
    With(nil, function(rig)
        rig.ns.nav.Current = function() return { kind = "search", query = "abba" } end
        rig.state.search = { query = "abba", rev = 1, depth = 0, status = "ok", total = 0, rows = {} }
        rig.build(); rig.paint()
        local o = rig.dropdowns[1].opts
        assertEqual(o.wantsSpotify("abbas"), true, "new text")
        assertEqual(o.wantsSpotify("abba"), false, "already shown")
        assertEqual(o.wantsSpotify("a"), false, "too short")
        rig.db.searchAsYouType = false
        assertEqual(o.wantsSpotify("abbas"), false, "setting off")
    end)
end)

test("removing one recent line and clearing them edit the saved list", function()
    With(nil, function(rig)
        rig.db.recentSearches = { "queen", "abba", "bowie" }
        rig.build(); rig.paint()
        local o = rig.dropdowns[1].opts
        o.onRemove({ type = "recent", text = "abba" })
        assertEqual(#rig.db.recentSearches, 2, "one removed")
        o.onClear()
        assertEqual(rig.db.recentSearches, nil, "cleared")
    end)
end)

test("picking a recent line shows its text, drops a pending typed search and searches it", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("ab")
        rig.dropdowns[1].opts.onPick({ type = "recent", text = "bowie" })
        assertEqual(rig.timers[1].cancelled, true, "typing timer cancelled")
        assertEqual(rig.box.text, "bowie", "text shown")
        assertEqual(#rig.gos, 1, "one search")
        assertEqual(rig.gos[1].address.query, "bowie", "query")
        assertEqual(rig.db.recentSearches[1], "bowie", "recorded")
        assertEqual(rig.box.focus, false, "focus released")
    end)
end)

test("picking a library line opens its list and drops a pending typed search", function()
    With(nil, function(rig)
        rig.build(); rig.paint()
        rig.box:Type("road")
        rig.dropdowns[1].opts.onPick({ type = "library", item = 2, kind = 1, name = "Road Trip" })
        assertEqual(rig.timers[1].cancelled, true, "typing timer cancelled")
        assertEqual(#rig.gos, 1, "one navigation")
        assertEqual(rig.gos[1].address.kind, "list", "list")
        assertEqual(rig.gos[1].address.item, 2, "item")
        assertEqual(rig.db.recentSearches, nil, "no recent recorded")
    end)
end)
