-- tests/search_window_spec.lua -- the small Search window's own wiring around the typing
-- preview (UI/Search.lua): what a picked line, the box losing focus, the window hiding and
-- the clear button do with the main addon's real State, Protocol and Link.Search. The
-- frames are fakes that remember what the window asks of them; the dropdown is a stub that
-- keeps the options the window gave it. Nothing here draws anything.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local BASE = WOWIFY_REPO_ROOT .. "/addon/WoWify/"

local function NewFrame(kind, parent)
    local f = { kind = kind, parent = parent, scripts = {}, hooks = {}, shown = true, text = "", focus = false,
        children = {}, point = false, everShown = false }
    function f:SetScript(name, fn) self.scripts[name] = fn end
    function f:HookScript(name, fn)
        self.hooks[name] = self.hooks[name] or {}
        table.insert(self.hooks[name], fn)
    end
    function f:SetShown(v) if v then self:Show() else self:Hide() end end
    function f:Show()
        local was = self.shown
        self.shown = true
        if not was or not self.everShown then
            self.everShown = true
            for _, fn in ipairs(self.hooks.OnShow or {}) do fn(self) end
        end
    end
    function f:Hide()
        local was = self.shown
        self.shown = false
        if was then
            for _, fn in ipairs(self.hooks.OnHide or {}) do fn(self) end
        end
    end
    function f:IsShown() return self.shown end
    function f:IsVisible() return self.shown end
    function f:GetText() return self.text end
    function f:SetText(t)
        self.text = t
        if self.scripts.OnTextChanged then self.scripts.OnTextChanged(self, false) end
    end
    function f:HasFocus() return self.focus end
    function f:SetFocus()
        local had = self.focus
        self.focus = true
        if not had and self.scripts.OnEditFocusGained then self.scripts.OnEditFocusGained(self) end
    end
    function f:ClearFocus()
        local had = self.focus
        self.focus = false
        if had and self.scripts.OnEditFocusLost then self.scripts.OnEditFocusLost(self) end
    end
    function f:SetPoint(...) self.point = { ... } end
    function f:GetPoint() return self.point and unpack(self.point) end
    function f:ClearAllPoints() self.point = false end
    function f:GetEffectiveScale() return 1 end
    function f:GetFrameLevel() return 1 end
    function f:GetWidth() return 100 end
    function f:GetHeight() return 100 end
    function f:CreateTexture() return NewFrame("Texture", self) end
    function f:CreateFontString() return NewFrame("FontString", self) end
    -- What the player does.
    function f:Type(t)
        self.focus = true
        self.text = t
        self.scripts.OnTextChanged(self, true)
    end
    setmetatable(f, { __index = function(_, _)
        return function(obj) return obj end
    end })
    return f
end

local function MakeRig()
    WowStub.Reset()
    WowStub.SetTime(100)
    local rig = { sent = {}, played = {}, labels = {} }
    local saved = { CreateFrame = rawget(_G, "CreateFrame"), UIParent = rawget(_G, "UIParent") }
    rawset(_G, "CreateFrame", function(kind, _, parent)
        local f = NewFrame(kind, parent)
        if kind == "EditBox" then rig.box = f end
        return f
    end)
    rawset(_G, "UIParent", NewFrame("Frame"))
    function rig.restore()
        rawset(_G, "CreateFrame", saved.CreateFrame)
        rawset(_G, "UIParent", saved.UIParent)
    end

    local ns = { Link = {} }
    for _, f in ipairs({ "State.lua", "Locales/enUS.lua", "Link/Protocol.lua", "Link/SongCovers.lua",
        "Link/Search.lua", "Link/Recents.lua", "Link/Suggest.lua", "UI/Player.lua", "UI/Browser.lua",
        "UI/Search.lua" }) do
        assert(loadfile(BASE .. f))("WoWify", ns)
    end
    ns.db = {}
    local P = ns.Link.Protocol
    ns.Link.Session = { Poke = function() end }
    ns.Link.Library = { Open = function() return true end }
    ns.Link.Controls = {
        Search = function(op, item, text)
            rig.sent[#rig.sent + 1] = { op = op, item = item, text = text }
            return true, 0
        end,
        SearchPlay = function(rev, item, track, action)
            rig.played[#rig.played + 1] = { rev = rev, item = item, track = track, action = action }
            return true
        end,
    }
    local host = NewFrame("Frame")
    ns.Player.GetFrame = function() return host end
    ns.Player.GetProfile = function() return {} end
    ns.Player.RefreshTabs = function() end
    local theme = setmetatable({ spacing = 4, fontSizeBody = 12 }, { __index = function()
        return { r = 1, g = 1, b = 1, a = 1 }
    end })
    ns.Themes = { Current = function() return theme end, SetFont = function() end }
    ns.Widgets = {
        CreatePanel = function(parent) local w = NewFrame("Frame", parent); w.Content = w; return w end,
        StackWindow = function() end,
        CreateHeader = function(parent) return NewFrame("Frame", parent) end,
        HeaderHeight = function() return 20 end,
        SetHairline = function() end,
        AttachThemeAutoRestyle = function() end,
        CreateIconButton = function(parent, o)
            local b = NewFrame("Button", parent)
            b.opts = o
            function b:Click() o.onClick(self) end
            if o.tooltip == ns.L.WOWIFY_SEARCH_CLEAR_TIP then rig.clearButton = b end
            return b
        end,
        CreateLabel = function(parent)
            local label = NewFrame("FontString", parent)
            rig.labels[#rig.labels + 1] = label
            return label
        end,
    }
    ns.Panes = { List = {
        Create = function(parent, o) local l = NewFrame("Frame", parent); l.opts = o; rig.list = l; return l end,
        UpdateDisplay = function() return {}, false end,
        LoadedRowsUpTo = function() return 0 end,
    } }
    ns.Suggest = {
        Escaped = function(text) return text end,
        Create = function(_, o)
            local dd = { opts = o, log = {} }
            function dd:Close() end
            function dd:OnTextChanged() end
            function dd:OnFocusGained() end
            function dd:OnFocusLost() end
            function dd:OnKey() end
            function dd:OnEnter() return false end
            function dd:OnEscape() return false end
            function dd:IsOpen() return false end
            function dd:IsMouseOver() return self.over == true end
            rig.dd = dd
            return dd
        end,
    }
    ns.State.Set({ connected = true, canSearch = true, searchRev = 0 })
    rig.ns, rig.P, rig.S, rig.L = ns, P, ns.Link.Search, ns.Search
    return rig
end

local function With(fn)
    local rig = MakeRig()
    local ok, err = pcall(fn, rig)
    rig.restore()
    if not ok then error(err, 0) end
end

local function Rows(P, n)
    local rows = {}
    for i = 1, n do rows[i] = { kind = P.ROW_SONG, name = "N" .. i, sub = "S", count = 10 + i } end
    return rows
end

-- The companion announces `rev` and answers the set the last command began.
local function Arrive(rig, rev, n)
    local ns, S, P = rig.ns, rig.S, rig.P
    ns.State.Set({ searchRev = rev })
    local req = S.NextRequest(GetTime(), ns.State.Get(), true, false)
    assert(req, "a request was expected")
    S.MarkAsked(GetTime(), req)
    local ok, why = S.Apply({ kind = P.LIST_SEARCH, status = P.LIST_OK, rev = rev, item = req.item,
        offset = req.offset, total = n, rows = Rows(P, n) })
    assert(ok, tostring(why))
end

-- The window open with "abba" shown (rev 5, three songs), then "queen" typed and answered (rev 6).
local function Typing(rig)
    assert(rig.L.Show(), "the window opens")
    local box = rig.box
    box:Type("abba")
    box.scripts.OnEnterPressed(box)
    Arrive(rig, 5, 3)
    rig.sent = {}
    box:Type("queen")
    WowStub.AdvanceTime(rig.S.AUTO_DELAY_SECONDS + 0.01)
    assertEqual(#rig.sent, 1, "one search while typing")
    assertEqual(rig.sent[1].text, "queen", "the typed text")
    Arrive(rig, 6, 2)
    assertEqual(rig.ns.State.Get().suggest.status, "ok", "the dropdown's set arrived")
    rig.sent = {}
end

test("typing leaves what the window shows alone and asks one search", function()
    With(function(rig)
        local before
        assert(rig.L.Show())
        rig.box:Type("abba")
        rig.box.scripts.OnEnterPressed(rig.box)
        Arrive(rig, 5, 3)
        before = rig.ns.State.Get().search
        rig.box:Type("queen")
        WowStub.AdvanceTime(rig.S.AUTO_DELAY_SECONDS + 0.01)
        assertEqual(rig.ns.State.Get().search, before, "the window's set")
        assertEqual(rig.ns.State.Get().suggest.query, "queen", "the dropdown's set")
    end)
end)

test("text of one character changes nothing, neither the window nor the companion", function()
    With(function(rig)
        Typing(rig)
        local before = rig.ns.State.Get().search
        rig.box:Type("q")
        WowStub.AdvanceTime(rig.S.AUTO_DELAY_SECONDS + 0.01)
        assertEqual(#rig.sent, 0, "nothing sent")
        assertEqual(rig.ns.State.Get().search, before, "nothing cleared")
    end)
end)

test("a picked Spotify line promotes the typed set before the row acts", function()
    With(function(rig)
        Typing(rig)
        local g = rig.ns.State.Get().suggest
        rig.dd.opts.onPick({ type = "spotify", kind = rig.P.ROW_SONG, item = 1, name = "N2", sub = "S" })
        assertEqual(rig.ns.State.Get().suggest, nil, "promoted")
        assertEqual(rig.ns.State.Get().search, g, "the window shows the typed set")
        assertEqual(#rig.played, 1, "the song plays")
        assertEqual(rig.played[1].rev, 6, "from the set the line came from")
        assertEqual(rig.played[1].item, 1, "that row")
        assertEqual(#rig.sent, 0, "no command for the promotion nor for the focus loss that follows")
    end)
end)

test("a library line or a recent line is not a promotion", function()
    With(function(rig)
        Typing(rig)
        rig.dd.opts.onPick({ type = "library", item = 0 })
        assertEqual(rig.ns.State.Get().suggest, nil, "the focus loss ended the session")
        assertEqual(#rig.sent, 1, "the shown query is asked for again, once")
        assertEqual(rig.sent[1].text, "abba", "the window's query")
    end)
end)

test("losing focus puts the window's set back with one command", function()
    With(function(rig)
        Typing(rig)
        rig.box:ClearFocus()
        assertEqual(rig.ns.State.Get().suggest, nil, "ended")
        assertEqual(#rig.sent, 1, "one command")
        assertEqual(rig.sent[1].text, "abba", "the window's query")
        rig.box:SetFocus()
        rig.box:ClearFocus()
        assertEqual(#rig.sent, 1, "a second focus loss sends nothing")
    end)
end)

test("a mouse press on a dropdown line that takes the focus first still opens that line", function()
    With(function(rig)
        Typing(rig)
        local g = rig.ns.State.Get().suggest
        rig.dd.over = true
        rig.box:ClearFocus() -- the press takes the focus before the line hears it
        assertEqual(rig.ns.State.Get().suggest, g, "the typed set is kept for the line")
        assertEqual(#rig.sent, 0, "nothing sent yet")
        rig.dd.opts.onPick({ type = "spotify", kind = rig.P.ROW_SONG, item = 1, name = "N2", sub = "S" })
        assertEqual(rig.ns.State.Get().search, g, "the window shows the typed set")
        assertEqual(#rig.played, 1, "the song plays")
        WowStub.AdvanceTime(0.05)
        assertEqual(#rig.sent, 0, "the set is not asked for again afterwards")
    end)
end)

test("a mouse press on the dropdown that picks nothing puts the window's set back", function()
    With(function(rig)
        Typing(rig)
        rig.dd.over = true
        rig.box:ClearFocus()
        assertEqual(#rig.sent, 0, "nothing sent at the press")
        WowStub.AdvanceTime(0.05)
        assertEqual(rig.ns.State.Get().suggest, nil, "ended")
        assertEqual(#rig.sent, 1, "one command")
        assertEqual(rig.sent[1].text, "abba", "the window's query")
    end)
end)

test("a search waiting for its pause is dropped by the focus loss", function()
    With(function(rig)
        assert(rig.L.Show())
        rig.box:Type("abba")
        rig.box.scripts.OnEnterPressed(rig.box)
        Arrive(rig, 5, 3)
        rig.sent = {}
        rig.box:Type("queen")
        rig.box:ClearFocus()
        WowStub.AdvanceTime(rig.S.AUTO_DELAY_SECONDS + 0.01)
        assertEqual(#rig.sent, 0, "nothing is searched after the box lost focus")
        assertEqual(rig.ns.State.Get().suggest, nil, "no session left behind")
    end)
end)

test("hiding the window ends a typing session", function()
    With(function(rig)
        Typing(rig)
        rig.L.Hide()
        assertEqual(rig.ns.State.Get().suggest, nil, "ended")
        assertEqual(#rig.sent, 1, "the shown query is asked for again, once")
    end)
end)

test("the clear button ends the session with one drop, not a resend first", function()
    With(function(rig)
        Typing(rig)
        assertEqual(rig.clearButton ~= nil, true, "the clear button exists")
        rig.clearButton:Click()
        assertEqual(rig.ns.State.Get().suggest, nil, "ended")
        assertEqual(rig.ns.State.Get().search, nil, "the results are cleared")
        assertEqual(#rig.sent, 1, "one command")
        assertEqual(rig.sent[1].text, "", "the drop, not the old query again")
        assertEqual(rig.box.text, "", "the box is empty")
    end)
end)

test("a click on a result row during a preview is silent and the list reloads", function()
    With(function(rig)
        Typing(rig)
        local row = NewFrame("Button")
        rig.list.opts.onClick({ type = "index", item = 0, kind = rig.P.ROW_SONG, name = "N1" }, 1, row)
        assertEqual(rig.ns.State.Get().suggest, nil, "the session ended")
        assertEqual(#rig.played, 0, "nothing played")
        assertEqual(#rig.sent, 1, "the window's query is asked for again")
        local notice = rig.labels[#rig.labels]
        assertEqual(notice.text, "", "no failure notice")
    end)
end)

test("a pick of a song to share during a preview hands no id to the chooser", function()
    With(function(rig)
        Typing(rig)
        local chosen = 0
        rig.ns.Browser.IsPicking = function() return true end
        rig.ns.Browser.PickZoneFor = function() return "play" end
        rig.ns.Browser.Choose = function() chosen = chosen + 1; return "sentence" end
        local row = NewFrame("Button")
        rig.list.opts.onClick({ type = "index", item = 0, kind = rig.P.ROW_SONG, name = "N1", sub = "S" }, 1, row)
        assertEqual(chosen, 0, "the chooser is not called")
        assertEqual(rig.ns.State.Get().suggest, nil, "the session ended")
    end)
end)

test("a search sent while typing that the link refuses shows no notice, an asked-for one does", function()
    With(function(rig)
        assert(rig.L.Show(), "the window opens")
        rig.ns.Link.Controls.Search = function() return false, "link" end
        local box = rig.box
        box:Type("queen")
        WowStub.AdvanceTime(rig.S.AUTO_DELAY_SECONDS + 0.01)
        local shown = rig.labels[#rig.labels]
        assertEqual(shown.text == rig.ns.L.WOWIFY_SEARCH_SEND_FAILED, false, "typing says nothing")
        box.scripts.OnEnterPressed(box)
        assertEqual(shown.text, rig.ns.L.WOWIFY_SEARCH_SEND_FAILED, "Enter says it")
    end)
end)
