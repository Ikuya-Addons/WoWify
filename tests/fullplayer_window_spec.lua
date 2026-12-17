-- tests/fullplayer_window_spec.lua -- spec for addon/WoWify_FullPlayer/Core.lua and
-- UI/Window.lua: the registration with the main addon, the open and close state
-- handling, the suppression of the small player, the views and the split mode.
--
-- Frames come from the stub CreateFrame, wrapped here so that every frame has real
-- animation groups (the stub's catch-all would hand back the frame itself) and so that
-- the spec can reach the frames it needs. Nothing here draws anything: layout and look
-- are checked in game.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local ROOT = WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/"

-- Replaces the client globals the window touches and puts them back afterwards.
local function SetGlobals(values)
    local previous = {}
    for key, value in pairs(values) do
        previous[key] = { rawget(_G, key) }
        rawset(_G, key, value)
    end
    return function()
        for key, old in pairs(previous) do
            rawset(_G, key, old[1])
        end
    end
end

-- A fake animation group: records plays and stops, and lets the spec finish it.
local function FakeGroup()
    local group = { scripts = {}, plays = 0, stops = 0, playing = false, animations = {} }
    function group:SetScript(name, fn) self.scripts[name] = fn end
    function group:CreateAnimation(kind)
        local anim = { kind = kind, calls = {} }
        setmetatable(anim, { __index = function(t, key)
            return function(obj, ...)
                t.calls[#t.calls + 1] = { key, ... }
                return obj
            end
        end })
        self.animations[#self.animations + 1] = anim
        return anim
    end
    function group:Play() self.plays = self.plays + 1; self.playing = true end
    -- As the client does: stopping a playing group fires its OnFinished with requested = true.
    function group:Stop()
        self.stops = self.stops + 1
        local was = self.playing
        self.playing = false
        if was and self.scripts.OnFinished then self.scripts.OnFinished(self, true) end
    end
    function group:IsPlaying() return self.playing end
    function group:SetToFinalAlpha() end
    -- What the client does when the animation runs to its end.
    function group:Finish()
        self.playing = false
        if self.scripts.OnFinished then self.scripts.OnFinished(self, false) end
    end
    return group
end

local CurrentRig

local function NewRig(options)
    options = options or {}
    local rig = { frames = {}, named = {}, printed = {}, chat = {}, calls = {}, groups = {} }
    CurrentRig = rig
    local realCreateFrame = CreateFrame

    local function Call(name, ...)
        rig.calls[#rig.calls + 1] = { name, ... }
    end
    rig.Call = Call
    function rig.Count(name)
        local n = 0
        for _, c in ipairs(rig.calls) do
            if c[1] == name then n = n + 1 end
        end
        return n
    end
    function rig.Last(name)
        for i = #rig.calls, 1, -1 do
            if rig.calls[i][1] == name then return rig.calls[i] end
        end
    end

    local function WrapCreate(frameType, name, parent, template)
        local frame = realCreateFrame(frameType, name, parent, template)
        rig.frames[#rig.frames + 1] = frame
        if name then rig.named[name] = frame end
        function frame:GetLeft() return rig.rect and rig.rect[1] end
        function frame:GetBottom() return rig.rect and rig.rect[2] end
        function frame:GetRight() return rig.rect and rig.rect[3] end
        function frame:GetTop() return rig.rect and rig.rect[4] end
        function frame:SetResizeBounds(...) rig.bounds = { ... } end
        function frame:CreateAnimationGroup()
            local group = FakeGroup()
            rig.groups[#rig.groups + 1] = group
            return group
        end
        return frame
    end

    local uiParent = realCreateFrame("Frame", nil, nil)
    function uiParent:GetWidth() return options.screenW or 1920 end
    function uiParent:GetHeight() return options.screenH or 1080 end

    local api
    api = {
        apiVersion = options.apiVersion or 5,
        Player = {
            SetSuppressed = function(on, seconds) Call("SetSuppressed", on, seconds) end,
            GetRect = function() return nil end,
        },
        FullPlayer = {
            Register = function(impl) rig.impl = impl; Call("Register") end,
            NoteOpen = function(open) Call("NoteOpen", open) end,
        },
        Views = {
            Register = function(id, view)
                rig.views = rig.views or {}
                rig.views[id] = view
                Call("ViewRegister", id)
                return function()
                    if rig.views[id] == view then rig.views[id] = nil end
                    Call("ViewUnregister", id)
                end
            end,
        },
        Link = {
            Library = {
                SetSplit = function(on) rig.split = on; Call("SetSplit", on) end,
                Open = function() return true end,
                Back = function() end,
                Restore = function() return false end,
                IndexView = function() return { rows = {} } end,
                WantIndexThrough = function() end,
            },
            Search = {
                Submit = function() return true end, OpenArtist = function() return true end,
                Open = function() return true end, Back = function() return true end,
                RestoreOpen = function() end,
            },
            Protocol = {
                ROW_ARTIST = 3, ROW_PLAYLIST = 1,
                IsAlbumRow = function() return false end,
                ClipSearchText = function(text) return text end,
            },
        },
        State = {
            Get = function() return {} end,
            Subscribe = function(key, fn)
                rig.stateFn = fn
                Call("StateSubscribe", key)
                return function() rig.stateFn = nil; Call("StateUnsubscribe") end
            end,
        },
        Themes = {
            Current = function()
                return {
                    baseBg = { r = 0, g = 0, b = 0, a = 1 },
                    panelBorder = { r = 1, g = 1, b = 1, a = 1 },
                }
            end,
            Subscribe = function(fn)
                rig.themeFn = fn
                return function() rig.themeFn = nil end
            end,
        },
        Widgets = {
            SetHairline = function() end,
            RefreshHairlines = function() end,
            StackWindow = function() end,
            -- As the real one: owns OnShow and OnHide, subscribes to the theme while shown.
            AttachThemeAutoRestyle = function(frame, applyStyle, extraOnShow, extraOnHide)
                local unsubscribe
                frame:SetScript("OnShow", function(self)
                    applyStyle(api.Themes.Current())
                    unsubscribe = api.Themes.Subscribe(applyStyle)
                    if extraOnShow then extraOnShow(self) end
                end)
                frame:SetScript("OnHide", function(self)
                    if unsubscribe then unsubscribe(); unsubscribe = nil end
                    if extraOnHide then extraOnHide(self) end
                end)
            end,
        },
    }
    if options.noApi then api = nil end
    rig.api = api

    rig.restore = SetGlobals({
        CreateFrame = WrapCreate,
        UIParent = uiParent,
        UISpecialFrames = {},
        SlashCmdList = {},
        SLASH_WOWIFYFULL1 = false,
        WoWify = api,
        WoWifyFullPlayerDB = options.db or false,
        WoWifyFullPlayerFrame = false,
        print = function(text) rig.printed[#rig.printed + 1] = tostring(text) end,
        DEFAULT_CHAT_FRAME = { AddMessage = function(_, text) rig.chat[#rig.chat + 1] = tostring(text) end },
    })
    rawset(_G, "WoWifyFullPlayerFrame", nil)

    local ns = {}
    for _, path in ipairs({
        "Locales/enUS.lua", "Logic/Nav.lua", "Logic/PageCache.lua", "Logic/Layout.lua",
        "Logic/Panel.lua", "Logic/Transition.lua", "Logic/Rows.lua", "Logic/Pages.lua", "UI/Window.lua",
    }) do
        assert(loadfile(ROOT .. path))("WoWify_FullPlayer", ns)
    end
    rig.ns = ns

    -- The right panel and the views named in options.panelFiles, loaded for real after the
    -- shell. Every builder they register is wrapped to record the host it was called with.
    if options.panelFiles then
        ns.Skin = {
            ApplyRound = function() end, ApplyRim = function() end, Font = function() return true end,
            SetIcon = function() end,
            Colours = function()
                local c = { r = 1, g = 1, b = 1, a = 1 }
                return { base = c, panelTop = c, text = c, muted = c, accent = c, rim = c, raised = c, hover = c }
            end,
        }
        rig.builderCalls = {}
        for _, path in ipairs(options.panelFiles) do
            assert(loadfile(ROOT .. path))("WoWify_FullPlayer", ns)
            if path == "UI/RightPanel.lua" then
                local register = ns.RightPanel.Register
                ns.RightPanel.Register = function(view, builder)
                    register(view, function(host)
                        rig.builderCalls[#rig.builderCalls + 1] = { view = view, host = host }
                        return builder(host)
                    end)
                end
            end
        end
    end

    -- Core.lua last; it makes its own event frame, found as the first frame made.
    local before = #rig.frames
    assert(loadfile(ROOT .. "Core.lua"))("WoWify_FullPlayer", ns)
    rig.coreFrame = rig.frames[before + 1]

    function rig.Load()
        rig.coreFrame.scripts.OnEvent(rig.coreFrame, "ADDON_LOADED", "WoWify_FullPlayer")
    end
    function rig.Frame() return rig.named.WoWifyFullPlayerFrame end
    function rig.Done()
        rig.restore()
    end
    return rig
end

local function Loaded(options)
    local rig = NewRig(options)
    rig.Load()
    return rig
end

-- Runs a test and puts the client globals back whether it passed or not.
local function T(name, fn)
    test(name, function()
        local ok, err = pcall(fn)
        if CurrentRig then CurrentRig.restore(); CurrentRig = nil end
        if not ok then error(err, 0) end
    end)
end

-- The animation group that is playing now.
local function Playing(rig)
    for _, group in ipairs(rig.groups) do
        if group.playing then return group end
    end
end

T("core registers for ADDON_LOADED and ignores other addons", function()
    local rig = NewRig()
    assertEqual(rig.coreFrame.events.ADDON_LOADED, true, "registered")
    rig.coreFrame.scripts.OnEvent(rig.coreFrame, "ADDON_LOADED", "SomethingElse")
    assertEqual(rig.Count("Register"), 0, "nothing registered")
end)

T("a main addon of another api version registers nothing and says so once", function()
    local rig = NewRig({ apiVersion = 1 })
    rig.Load()
    rig.Load()
    assertEqual(rig.Count("Register"), 0, "registered")
    assertEqual(#rig.printed, 1, "printed once")
    assertEqual(rig.printed[1], "WoWify and WoWify - Full Player are different versions. Update both.", "text")
end)

T("the previous api version is refused too", function()
    local rig = NewRig({ apiVersion = 2 })
    rig.Load()
    assertEqual(rig.Count("Register"), 0, "registered")
    assertEqual(#rig.printed, 1, "printed once")
end)

T("a missing main addon registers nothing and says so", function()
    local rig = NewRig({ noApi = true })
    rig.Load()
    assertEqual(#rig.printed, 1, "printed once")
    assertEqual(rig.ns.api, nil, "api")
end)

T("a matching main addon registers the window and creates the saved table", function()
    local rig = Loaded()
    assertEqual(rig.Count("Register"), 1, "registered")
    assertEqual(rig.ns.api, rig.api, "api")
    assertEqual(type(WoWifyFullPlayerDB), "table", "db")
    assertEqual(rig.ns.db, WoWifyFullPlayerDB, "ns.db")
    assertEqual(type(rig.impl.Open), "function", "Open")
    assertEqual(type(rig.impl.Close), "function", "Close")
    assertEqual(type(rig.impl.IsOpen), "function", "IsOpen")
    assertEqual(rig.impl.IsOpen(), false, "closed at first")
    assertEqual(rig.Frame(), nil, "no frame is built at load")
end)

T("an existing saved table is kept", function()
    local saved = { width = 900 }
    local rig = Loaded({ db = saved })
    assertEqual(rig.ns.db, saved, "same table")
end)

T("Open(true) opens at once, tells the main addon and hides the small player", function()
    local rig = Loaded()
    rig.impl.Open(true)
    assertEqual(rig.impl.IsOpen(), true, "open")
    assertEqual(rig.Frame():IsShown(), true, "shown")
    assertEqual(rig.Last("NoteOpen")[2], true, "NoteOpen(true)")
    local suppress = rig.Last("SetSuppressed")
    assertEqual(suppress[2], true, "suppressed")
    assertEqual(suppress[3], 0, "without a fade")
end)

T("Open starts the animation and counts as open before it ends", function()
    local rig = Loaded()
    rig.impl.Open()
    assertEqual(rig.impl.IsOpen(), true, "opening counts as open")
    assertEqual(rig.Last("NoteOpen")[2], true, "NoteOpen(true)")
    assertEqual(rig.Last("SetSuppressed")[3], rig.ns.Transition.SECONDS, "fade")
    local group = Playing(rig)
    assert(group, "a group plays")
    group:Finish()
    assertEqual(rig.impl.IsOpen(), true, "open after finishing")
    assertEqual(rig.Frame():IsShown(), true, "still shown")
end)

T("Close(true) hides at once, tells the main addon and brings the small player back", function()
    local rig = Loaded()
    rig.impl.Open(true)
    rig.impl.Close(true)
    assertEqual(rig.impl.IsOpen(), false, "closed")
    assertEqual(rig.Frame():IsShown(), false, "hidden")
    assertEqual(rig.Last("NoteOpen")[2], false, "NoteOpen(false)")
    local suppress = rig.Last("SetSuppressed")
    assertEqual(suppress[2], false, "unsuppressed")
    assertEqual(suppress[3], rig.ns.Transition.SECONDS, "with the fade")
end)

T("Close plays out and hides when the animation finishes", function()
    local rig = Loaded()
    rig.impl.Open(true)
    rig.impl.Close()
    assertEqual(rig.Last("SetSuppressed")[2], false, "player back at the start of the close")
    assertEqual(rig.Frame():IsShown(), true, "shown while closing")
    assertEqual(rig.impl.IsOpen(), false, "no longer open")
    local group = Playing(rig)
    assert(group, "a group plays")
    group:Finish()
    assertEqual(rig.Frame():IsShown(), false, "hidden after")
    assertEqual(rig.Last("NoteOpen")[2], false, "NoteOpen(false)")
end)

T("Open then Close before the animation finishes ends closed", function()
    local rig = Loaded()
    rig.impl.Open()
    local opening = Playing(rig)
    rig.impl.Close()
    assertEqual(opening.playing, false, "the opening animation is stopped")
    local closing = Playing(rig)
    assert(closing and closing ~= opening, "the closing animation plays")
    -- A stray finish of the stopped group changes nothing.
    opening.scripts.OnFinished(opening, true)
    assertEqual(rig.Frame():IsShown(), true, "still closing")
    closing:Finish()
    assertEqual(rig.impl.IsOpen(), false, "closed")
    assertEqual(rig.Frame():IsShown(), false, "hidden")
    assertEqual(rig.Last("SetSuppressed")[2], false, "player back")
end)

T("Close then Open before the animation finishes reopens", function()
    local rig = Loaded()
    rig.impl.Open(true)
    rig.impl.Close()
    local closing = Playing(rig)
    rig.impl.Open()
    assertEqual(closing.playing, false, "the closing animation is stopped")
    assertEqual(rig.impl.IsOpen(), true, "open again")
    assertEqual(rig.Last("SetSuppressed")[2], true, "player away again")
    Playing(rig):Finish()
    assertEqual(rig.Frame():IsShown(), true, "shown")
end)

T("hiding the frame (Escape) closes the window and brings the small player back", function()
    local rig = Loaded()
    rig.impl.Open(true)
    rig.Frame():Hide()
    assertEqual(rig.impl.IsOpen(), false, "closed")
    assertEqual(rig.Last("NoteOpen")[2], false, "NoteOpen(false)")
    local suppress = rig.Last("SetSuppressed")
    assertEqual(suppress[2], false, "unsuppressed")
    assertEqual(suppress[3], rig.ns.Transition.SECONDS, "with the fade")
end)

T("hiding the frame while it opens closes it for good", function()
    local rig = Loaded()
    rig.impl.Open()
    local group = Playing(rig)
    rig.Frame():Hide()
    assertEqual(rig.impl.IsOpen(), false, "closed")
    assertEqual(group.playing, false, "animation stopped")
end)

T("the frame is named, in UISpecialFrames once, and strata HIGH", function()
    local rig = Loaded()
    rig.impl.Open(true)
    rig.impl.Close(true)
    rig.impl.Open(true)
    local found = 0
    for _, name in ipairs(UISpecialFrames) do
        if name == "WoWifyFullPlayerFrame" then found = found + 1 end
    end
    assertEqual(found, 1, "listed once")
    assertEqual(rig.Frame().parent, UIParent, "parent")
    local strata
    for _, c in ipairs(rig.Frame().calls) do
        if c == "SetFrameStrata" then strata = true end
    end
    assertEqual(strata, true, "strata set")
end)

T("the view is registered while shown and removed after hiding", function()
    local rig = Loaded()
    assertEqual(rig.views, nil, "none before opening")
    rig.impl.Open(true)
    local view = rig.views.fullplayer
    assert(view, "registered")
    assertEqual(view.IsVisible(), true, "visible")
    assertEqual(view.ShowsLibrary(), true, "library")
    assertEqual(view.ShowsSearch(), false, "library page does not show search")
    rig.impl.Close(true)
    assertEqual(rig.views.fullplayer, nil, "removed")
end)

T("split mode is set while shown and cleared after", function()
    local rig = Loaded()
    rig.impl.Open(true)
    assertEqual(rig.split, true, "set")
    rig.impl.Close(true)
    assertEqual(rig.split, false, "cleared")
end)

T("the first page is the library, once", function()
    local rig = Loaded()
    rig.impl.Open(true)
    assertEqual(rig.ns.nav:Current().kind, "library", "first page")
    rig.impl.Close(true)
    rig.ns.nav:Go({ kind = "search", query = "abc" })
    rig.impl.Open(true)
    assertEqual(rig.ns.nav:Current().kind, "search", "the page the user left stays")
end)

T("state changes advance the pages and call the registered painters only while shown", function()
    local rig = Loaded()
    local seen = {}
    rig.impl.Open(true)
    rig.ns.Window.OnState(function(changed, state) seen[#seen + 1] = { changed, state } end)
    assert(rig.stateFn, "subscribed while shown")
    local changed, snapshot = { library = true }, { marker = 1 }
    rig.stateFn(changed, snapshot)
    assertEqual(#seen, 1, "painter called")
    assertEqual(seen[1][1], changed, "changed keys")
    assertEqual(seen[1][2], snapshot, "state")
    rig.impl.Close(true)
    assertEqual(rig.stateFn, nil, "unsubscribed after hiding")
end)

T("the theme is followed only while shown", function()
    local rig = Loaded()
    assertEqual(rig.themeFn, nil, "none before opening")
    rig.impl.Open(true)
    assert(rig.themeFn, "subscribed")
    rig.impl.Close(true)
    assertEqual(rig.themeFn, nil, "unsubscribed")
end)

T("regions are five frames and the layout is known", function()
    local rig = Loaded()
    local top, sidebar, page, bottom, panel = rig.ns.Window.Regions()
    assert(top and sidebar and page and bottom and panel, "five regions")
    assertEqual(select("#", rig.ns.Window.Regions()), 5, "five values")
    assert(top ~= sidebar and sidebar ~= page and page ~= bottom and bottom ~= panel, "distinct")
    assertEqual(type(top.Relayout), "function", "Relayout field")
    local layout = rig.ns.Window.GetLayout()
    assertEqual(layout.sidebar, 250, "default sidebar")
    assertEqual(layout.panel, 270, "default panel")
    assertEqual(panel:IsShown(), true, "panel shown by default")
    local width
    for _, c in ipairs(panel.calls) do
        if c == "SetWidth" then width = true end
    end
    assertEqual(width, true, "panel width set")
end)

T("the panel region is hidden when the panel is closed", function()
    local rig = Loaded({ db = { panelOpen = false } })
    local _, _, _, _, panel = rig.ns.Window.Regions()
    assertEqual(panel:IsShown(), false, "hidden")
    assertEqual(rig.ns.Window.GetLayout().panel, 0, "no panel width")
end)

T("a hidden panel region gets no layout call", function()
    local rig = Loaded({ db = { panelOpen = false } })
    local _, _, _, _, panel = rig.ns.Window.Regions()
    local relaid = 0
    panel.Relayout = function() relaid = relaid + 1 end
    rig.impl.Open(true)
    rig.ns.Window.SetSize(900, 720)
    assertEqual(relaid, 0, "never while hidden")
    rig.ns.Window.PressPanel("queue")
    assertEqual(relaid, 0, "narrow: still no room")
    rig.ns.Window.SetSize(1180, 720)
    assertEqual(relaid > 0, true, "laid out once shown")
end)

T("pressing a panel button relayouts once and repaints", function()
    local rig = Loaded({ db = { panelOpen = false } })
    local seen, paints = {}, 0
    rig.ns.Window.OnLayout(function(layout) seen[#seen + 1] = layout end)
    rig.ns.Window.OnState(function(changed) if changed == nil then paints = paints + 1 end end)
    rig.impl.Open(true)
    local before, paintsBefore = #seen, paints
    assertEqual(rig.ns.Window.PressPanel("queue"), true, "changed")
    assertEqual(#seen, before + 1, "one layout callback")
    assertEqual(seen[#seen].panel, 270, "panel open")
    assertEqual(paints, paintsBefore + 1, "repainted")
    assertEqual(rig.ns.Window.PressPanel("queue"), true, "changed again")
    assertEqual(#seen, before + 2, "one more")
    assertEqual(seen[#seen].panel, 0, "panel closed")
    assertEqual(rig.ns.Window.PressPanel("nonsense"), false, "unknown view changes nothing")
    assertEqual(#seen, before + 2, "no layout for nothing")
end)

T("switching the view of an open panel repaints once and forces no layout callback", function()
    local rig = Loaded()
    local seen, paints, pokes = {}, 0, 0
    rig.api.Link.Session = { Poke = function() pokes = pokes + 1 end }
    rig.ns.Window.OnLayout(function(layout) seen[#seen + 1] = layout end)
    rig.ns.Window.OnState(function(changed) if changed == nil then paints = paints + 1 end end)
    rig.impl.Open(true)
    local before, paintsBefore = #seen, paints
    assertEqual(rig.ns.Window.PressPanel("queue"), true, "switched")
    assertEqual(#seen, before, "no layout callback for a switch")
    assertEqual(paints, paintsBefore + 1, "one full repaint")
    assertEqual(pokes, 1, "the link is poked")
    assertEqual(rig.ns.Window.PressPanel("lyrics"), true, "switched again")
    assertEqual(#seen, before, "still none")
    assertEqual(rig.ns.Window.PressPanel("lyrics"), true, "closed")
    assertEqual(#seen, before + 1, "closing fires one")
    assertEqual(rig.ns.Window.PressPanel("lyrics"), true, "opened")
    assertEqual(#seen, before + 2, "opening fires one")
    rig.api.Link.Session = nil
end)

T("a panel change pokes the link once", function()
    local rig = Loaded()
    local pokes = 0
    rig.api.Link.Session = { Poke = function() pokes = pokes + 1 end }
    rig.impl.Open(true)
    rig.ns.Window.PressPanel("lyrics")
    assertEqual(pokes, 1, "poked")
    rig.api.Link.Session = nil
    rig.ns.Window.PressPanel("queue")
end)

T("the view answers for the queue and the lyrics only while their view is on screen", function()
    local rig = Loaded()
    rig.impl.Open(true)
    local view = rig.views.fullplayer
    assertEqual(view.ShowsQueue(), true, "now shows the queue")
    assertEqual(view.ShowsLyrics(), false, "now has no lyrics")
    rig.ns.Window.PressPanel("queue")
    assertEqual(view.ShowsQueue(), true, "queue")
    rig.ns.Window.PressPanel("lyrics")
    assertEqual(view.ShowsQueue(), false, "lyrics view has no queue")
    assertEqual(view.ShowsLyrics(), true, "lyrics")
    rig.ns.Window.PressPanel("lyrics")
    assertEqual(view.ShowsQueue() or view.ShowsLyrics(), false, "closed")
    rig.ns.Window.PressPanel("queue")
    rig.ns.Window.SetSize(900, 720)
    assertEqual(view.ShowsQueue() or view.ShowsLyrics(), false, "no room")
    rig.impl.Close(true)
    assertEqual(rig.views.fullplayer, nil, "view unregistered once hidden")
end)

T("narrowing below 1100 hides the panel and widening brings it back on the same view", function()
    local db = {}
    local rig = Loaded({ db = db })
    rig.impl.Open(true)
    rig.ns.Window.PressPanel("lyrics")
    local _, _, _, _, panel = rig.ns.Window.Regions()
    rig.ns.Window.SetSize(1000, 720)
    assertEqual(panel:IsShown(), false, "hidden when narrow")
    assertEqual(rig.ns.panel:IsOpen(), true, "still wanted")
    assertEqual(db.panelOpen, true, "saved as open")
    rig.ns.Window.SetSize(1180, 720)
    assertEqual(panel:IsShown(), true, "back")
    assertEqual(rig.ns.panel:View(), "lyrics", "same view")
    assertEqual(db.panelOpen, true, "still saved as open")
end)

T("layout callbacks run when a breakpoint is crossed and not otherwise", function()
    local rig = Loaded({ db = { width = 1200, height = 720, panelOpen = false } })
    local seen = {}
    rig.ns.Window.OnLayout(function(layout) seen[#seen + 1] = layout end)
    rig.impl.Open(true)
    local before = #seen
    -- The same size again: nothing new.
    rig.ns.Window.SetSize(1200, 720)
    assertEqual(#seen, before, "no callback for the same breakpoint")
    rig.ns.Window.SetSize(900, 720)
    assertEqual(#seen, before + 1, "compact crossed")
    assertEqual(seen[#seen].sidebarCompact, true, "new layout")
    assertEqual(rig.ns.Window.GetLayout().sidebar, 80, "sidebar width")
end)

T("a saved size is kept inside the limits", function()
    local rig = Loaded({ db = { width = 100, height = 100 } })
    rig.impl.Open(true)
    local size
    for _, c in ipairs(rig.Frame().calls) do
        if c == "SetSize" then size = true end
    end
    assertEqual(size, true, "size applied")
    assertEqual(rig.ns.Window.GetLayout().sidebarCompact, true, "clamped to the minimum width, which is compact")
end)

T("a frame that cannot be built leaves the window closed", function()
    local rig = Loaded()
    rig.api.Widgets.StackWindow = function() error("boom") end
    local ok = pcall(rig.impl.Open, true)
    assertEqual(ok, false, "the error reaches the caller")
    assertEqual(rig.impl.IsOpen(), false, "closed")
    assertEqual(rig.Last("SetSuppressed")[2], false, "small player left alone")
end)

-- ---- Failure path, show, animation, navigation, hooks ---------------

T("a builder that throws once fails the open and the next open builds from nothing", function()
    local rig = Loaded()
    local calls = 0
    rig.ns.Window.OnBuild(function()
        calls = calls + 1
        if calls == 1 then error("boom") end
    end)
    assertEqual(pcall(rig.impl.Open, true), false, "the error reaches the caller")
    assertEqual(rig.impl.IsOpen(), false, "closed")
    assertEqual(rig.Last("SetSuppressed")[2], false, "small player back")
    assertEqual(rig.Last("NoteOpen")[2], false, "NoteOpen(false)")
    local failed = rig.Frame()
    assertEqual(failed:IsShown(), false, "the failed frame is hidden")
    rig.impl.Open(true)
    assert(rig.Frame() ~= failed, "a new frame")
    assertEqual(calls, 2, "the builder ran again")
    assertEqual(rig.impl.IsOpen(), true, "open")
    assertEqual(rig.Frame():IsShown(), true, "shown")
    assert(rig.views.fullplayer, "view registered")
    assertEqual(rig.split, true, "split on")
    local found = 0
    for _, name in ipairs(UISpecialFrames) do
        if name == "WoWifyFullPlayerFrame" then found = found + 1 end
    end
    assertEqual(found, 1, "listed once")
    rig.ns.Window.Regions()
end)

T("a failed build in the Stack step is also built again", function()
    local rig = Loaded()
    local fail = true
    rig.api.Widgets.StackWindow = function() if fail then error("boom") end end
    assertEqual(pcall(rig.impl.Open, true), false, "fails")
    fail = false
    rig.impl.Open(true)
    assertEqual(rig.impl.IsOpen(), true, "open")
    assert(rig.views.fullplayer, "view registered")
end)

T("builders get the regions and the layout once, before the first show, in order", function()
    local rig = Loaded()
    local order, shown = {}, nil
    rig.ns.Window.OnBuild(function(regions, layout)
        order[#order + 1] = "a"
        shown = rig.Frame():IsShown()
        assert(regions.top and regions.sidebar and regions.page and regions.bottom, "regions")
        assertEqual(layout.sidebar, 250, "layout")
    end)
    rig.ns.Window.OnBuild(function() order[#order + 1] = "b" end)
    assertEqual(#order, 0, "not before the build")
    rig.impl.Open(true)
    rig.impl.Close(true)
    rig.impl.Open(true)
    assertEqual(table.concat(order), "ab", "once, in order")
    assertEqual(shown, false, "not shown yet")
    rig.ns.Window.OnBuild(function() order[#order + 1] = "c" end)
    assertEqual(table.concat(order), "abc", "runs at once when the frame exists")
end)

T("the theme callbacks run on show and on a theme change, only while shown", function()
    local rig = Loaded()
    local seen = 0
    rig.ns.Window.OnTheme(function(theme)
        assert(theme.baseBg, "theme")
        seen = seen + 1
    end)
    rig.impl.Open(true)
    assertEqual(seen, 1, "on show")
    rig.themeFn(rig.api.Themes.Current())
    assertEqual(seen, 2, "on a change")
    rig.impl.Close(true)
    assertEqual(rig.themeFn, nil, "no subscription while hidden")
end)

T("hairlines are refreshed on every show", function()
    local rig = Loaded()
    rig.impl.Open(true)
    local first = rig.Count("Refresh")
    rig.api.Widgets.RefreshHairlines = function() rig.Call("Refresh") end
    rig.impl.Close(true)
    rig.impl.Open(true)
    assertEqual(rig.Count("Refresh") - first, 1, "refreshed on the second show")
end)

T("the frame is faded out before it is shown for an animated open", function()
    local rig = Loaded()
    local alpha, atShow = 1, nil
    rig.api.Widgets.StackWindow = function(f)
        function f:SetAlpha(a) alpha = a end
        local show = f.Show
        function f:Show() atShow = alpha; return show(self) end
    end
    rig.impl.Open()
    assertEqual(atShow, 0, "alpha at show")
    Playing(rig):Finish()
    assertEqual(alpha, 1, "whole after the opening")
end)

T("the animations are linear, like the progress that reverses them", function()
    local rig = Loaded()
    rig.impl.Open()
    for _, group in ipairs(rig.groups) do
        for _, anim in ipairs(group.animations) do
            for _, call in ipairs(anim.calls) do
                assert(call[1] ~= "SetSmoothing", "no smoothing")
            end
        end
    end
end)

T("a finish that arrives after the group was stopped changes nothing", function()
    local rig = Loaded()
    rig.impl.Open()
    local opening = Playing(rig)
    rig.impl.Close()
    local closing = Playing(rig)
    assert(opening.stops >= 1, "stopped")
    opening.scripts.OnFinished(opening, false)
    opening.scripts.OnFinished(opening, true)
    assertEqual(closing.playing, true, "the closing still runs")
    assertEqual(rig.Frame():IsShown(), true, "still shown")
    closing:Finish()
    assertEqual(rig.Frame():IsShown(), false, "hidden by its own finish")
    -- And a late finish of the closing group cannot hide a window opened since.
    rig.impl.Open(true)
    closing.scripts.OnFinished(closing, false)
    assertEqual(rig.impl.IsOpen(), true, "still open")
    assertEqual(rig.Frame():IsShown(), true, "still shown")
end)

T("a second show without a hide subscribes once", function()
    local rig = Loaded()
    rig.impl.Open(true)
    rig.Frame().scripts.OnShow(rig.Frame())
    assertEqual(rig.Count("StateSubscribe"), 1, "one subscription")
    assertEqual(rig.Count("ViewRegister"), 1, "one view")
end)

T("hiding the whole UI keeps the window open and the small player away", function()
    local rig = Loaded()
    rig.impl.Open(true)
    local notes, suppressed = rig.Count("NoteOpen"), rig.Count("SetSuppressed")
    UIParent:Hide()
    assertEqual(rig.Frame():IsShown(), true, "its own flag is still set")
    assertEqual(rig.impl.IsOpen(), true, "still open")
    assertEqual(rig.Count("NoteOpen"), notes, "no close announced")
    assertEqual(rig.Count("SetSuppressed"), suppressed, "the small player stays away")
    assertEqual(rig.stateFn, nil, "released while out of sight")
    local painted = 0
    rig.ns.Window.OnState(function() painted = painted + 1 end)
    UIParent:Show()
    assertEqual(rig.impl.IsOpen(), true, "open after the UI returns")
    assertEqual(type(rig.stateFn), "function", "subscribed again")
    assertEqual(painted, 1, "everything painted once")
    rig.impl.Close(true)
    assertEqual(rig.impl.IsOpen(), false, "a real close still closes")
    assertEqual(rig.Last("NoteOpen")[2], false, "announced")
    assertEqual(rig.Last("SetSuppressed")[2], false, "small player back")
end)

T("hiding the whole UI during the opening does not leave it half way", function()
    local rig = Loaded()
    rig.impl.Open()
    UIParent:Hide()
    assertEqual(rig.impl.IsOpen(), true, "open")
    assertEqual(Playing(rig), nil, "no animation left running")
    UIParent:Show()
    rig.impl.Close(true)
    assertEqual(rig.impl.IsOpen(), false, "closes afterwards")
end)

T("a display or scale change re-zones the layout callbacks", function()
    local rig = Loaded()
    local seen = 0
    rig.ns.Window.OnLayout(function() seen = seen + 1 end)
    rig.impl.Open(true)
    local before = seen
    rig.Frame().scripts.OnEvent(rig.Frame(), "UI_SCALE_CHANGED")
    assertEqual(seen, before + 1, "layout callbacks ran again")
end)

T("the resize maximum is never below the minimum", function()
    local rig = Loaded({ screenW = 500, screenH = 300 })
    rig.impl.Open(true)
    local layout = rig.ns.Layout
    assert(rig.bounds[3] >= layout.MIN_WIDTH, "max width")
    assert(rig.bounds[4] >= layout.MIN_HEIGHT, "max height")
end)

T("the place is not saved while the opening runs", function()
    local db = { width = 1200, height = 720 }
    local rig = Loaded({ db = db })
    rig.impl.Open()
    local drag
    for _, f in ipairs(rig.frames) do
        if f.scripts and f.scripts.OnDragStop then drag = f end
    end
    rig.rect = { 100, 100, 500, 400 }
    drag.scripts.OnDragStop(drag)
    assertEqual(db.width, 1200, "unchanged during the animation")
    Playing(rig):Finish()
    drag.scripts.OnDragStop(drag)
    assertEqual(db.width, 400, "saved once it ran")
end)

T("core stops listening for ADDON_LOADED after its own load", function()
    local rig = Loaded()
    assertEqual(not rig.coreFrame.events.ADDON_LOADED, true, "unregistered")
end)

T("core stops listening after a version mismatch too", function()
    local rig = NewRig({ apiVersion = 1 })
    rig.Load()
    assertEqual(not rig.coreFrame.events.ADDON_LOADED, true, "unregistered")
end)

T("a layout callback registered late hears the current layout at once", function()
    local rig = Loaded()
    local seen = {}
    rig.ns.Window.OnLayout(function(layout) seen[#seen + 1] = layout end)
    assertEqual(#seen, 0, "no frame yet, nothing to say")
    rig.impl.Open(true)
    local late = {}
    rig.ns.Window.OnLayout(function(layout) late[#late + 1] = layout end)
    assertEqual(#late, 1, "called once")
    assertEqual(late[1], rig.ns.Window.GetLayout(), "the current layout")
end)

T("an error in a painter stays out of the main addon's state change and is reported once", function()
    local rig = Loaded()
    local reports = 0
    local old = _G.geterrorhandler
    _G.geterrorhandler = function() return function() reports = reports + 1 end end
    rig.impl.Open(true)
    rig.ns.Window.OnState(function(changed) if changed ~= nil then error("painter") end end)
    local ok = pcall(rig.stateFn, { position = true }, {})
    local again = pcall(rig.stateFn, { position = true }, {})
    _G.geterrorhandler = old
    assertEqual(ok and again, true, "nothing reaches the caller")
    assertEqual(reports, 1, "said once")
end)

T("painters run once on every show with everything changed", function()
    local rig = Loaded()
    local seen = {}
    rig.ns.Window.OnState(function(changed, state) seen[#seen + 1] = { changed, state } end)
    rig.impl.Open(true)
    assertEqual(#seen >= 1, true, "painted on show")
    assertEqual(seen[#seen][1], nil, "nil means everything")
    assertEqual(type(seen[#seen][2]), "table", "a snapshot")
    local before = #seen
    rig.impl.Close(true)
    rig.impl.Open(true)
    assertEqual(#seen > before, true, "again on the second show")
end)

T("Go, Back and Forward paint after navigating and never while hidden", function()
    local rig = Loaded()
    local paints = 0
    rig.ns.Window.OnState(function(changed) if changed == nil then paints = paints + 1 end end)
    local ok = rig.ns.Window.Go({ kind = "search", query = "abc" })
    assertEqual(ok, true, "navigates while hidden")
    assertEqual(paints, 0, "no painting while hidden")
    assertEqual(rig.ns.nav:Current().kind, "search", "went")
    rig.impl.Open(true)
    paints = 0
    rig.ns.Window.Go({ kind = "library" })
    assertEqual(paints, 1, "Go paints")
    assertEqual(rig.ns.nav:Current().kind, "library", "at the library")
    assertEqual(rig.ns.Window.Back(), true, "back")
    assertEqual(paints, 2, "Back paints")
    assertEqual(rig.ns.nav:Current().kind, "search", "at the search")
    assertEqual(rig.ns.Window.Forward(), true, "forward")
    assertEqual(paints, 3, "Forward paints")
end)

T("a refused navigation paints, says so, and an empty query stays quiet", function()
    local rig = Loaded()
    rig.impl.Open(true)
    local paints = 0
    rig.ns.Window.OnState(function(changed) if changed == nil then paints = paints + 1 end end)
    local ok, reason = rig.ns.Window.Back()
    assertEqual(ok, false, "refused")
    assertEqual(paints, 1, "painted anyway")
    assertEqual(#rig.chat, 1, "said once")
    assert(reason ~= nil, "the caller still gets the reason")
    assertEqual(rig.chat[1], rig.ns.L.FULLPLAYER_REFUSED, "the localized line, not the internal reason")
    ok, reason = rig.ns.Window.Go({ kind = "search", query = "" })
    assertEqual(ok, false, "empty query refused")
    assertEqual(reason, "empty query", "reason")
    assertEqual(#rig.chat, 1, "nothing said")
    assertEqual(paints, 2, "still painted")
end)

-- ---- a typing session: the real Window.EndPreview and the leaving of it, with the main addon's
-- real State and Link.Search under the real page controller ----

local MAIN_ROOT = WOWIFY_REPO_ROOT .. "/addon/WoWify/"

-- Swaps the rig's stubs for the main addon's own State, Protocol and Search; the controls
-- record what is sent. Returns the main table and the list of commands sent.
local function RealSearch(rig)
    local main = { Link = {} }
    for _, f in ipairs({ "State.lua", "Link/Protocol.lua", "Link/SongCovers.lua", "Link/Search.lua" }) do
        assert(loadfile(MAIN_ROOT .. f))("WoWify", main)
    end
    local sent = {}
    main.Link.Controls = { Search = function(op, item, text)
        sent[#sent + 1] = { op = op, item = item, text = text }
        return true, 0
    end }
    main.State.Set({ connected = true, canSearch = true, searchRev = 0 })
    rig.api.State = main.State
    rig.api.Link.Search = main.Link.Search
    rig.api.Link.Protocol = main.Link.Protocol
    return main, sent
end

local function Forget(list)
    for i = #list, 1, -1 do list[i] = nil end
end

-- The companion announces `rev` and answers the set the last command began, with the rows given.
local function Answer(main, rev, rows)
    local S, P = main.Link.Search, main.Link.Protocol
    main.State.Set({ searchRev = rev })
    local req = S.NextRequest(GetTime(), main.State.Get(), true, false)
    assert(req, "a request was expected")
    S.MarkAsked(GetTime(), req)
    local ok, why = S.Apply({ kind = P.LIST_SEARCH, status = P.LIST_OK, rev = rev, item = req.item,
        offset = req.offset, total = #rows, rows = rows })
    assert(ok, tostring(why))
end

local function ResultRows(P)
    return {
        { kind = P.ROW_ARTIST, name = "Band", sub = "", count = 0 },
        { kind = P.ROW_ALBUM, name = "Record", sub = "Band", count = 8 },
    }
end

T("EndPreview puts a search page back: the query is asked for again and no page is lost", function()
    local rig = Loaded()
    local main, sent = RealSearch(rig)
    local W, S, P = rig.ns.Window, main.Link.Search, main.Link.Protocol
    assertEqual(W.Go({ kind = "search", query = "band" }), true, "the page opens")
    Answer(main, 5, ResultRows(P))
    rig.ns.pages:Advance()
    Forget(sent)
    assertEqual(S.Submit("queen", false, true), true, "typed")
    assertEqual(W.EndPreview(), true, "ended")
    assertEqual(main.State.Get().suggest, nil, "preview gone")
    assertEqual(sent[#sent].text, "band", "the page's query again")
    assertEqual(rig.ns.nav:Current().query, "band", "the address is untouched")
    assertEqual(W.EndPreview(), false, "a second call has nothing to end")
end)

T("EndPreview brings an artist page back by its own steps", function()
    local rig = Loaded()
    local main, sent = RealSearch(rig)
    local W, S, P = rig.ns.Window, main.Link.Search, main.Link.Protocol
    W.Go({ kind = "search", query = "band" })
    Answer(main, 5, ResultRows(P))
    rig.ns.pages:Advance()
    W.Go({ kind = "artist", query = "band", item = 0, name = "Band" })
    Answer(main, 6, { { kind = P.ROW_SONG, name = "Hit", sub = "Band", count = 1 } })
    rig.ns.pages:Advance()
    assertEqual(main.State.Get().search.depth, 1, "on the artist's page")
    S.Submit("queen", false, true)
    Forget(sent)
    assertEqual(W.EndPreview(), true, "ended")
    assertEqual(sent[1].op, P.SEARCH_OP_QUERY, "the query is asked for again")
    -- The companion acted on the typed search and on the query asked again; the results arrive
    -- and the page logic opens the artist again.
    main.State.Set({ searchRev = 7 })
    main.Link.Search.NextRequest(GetTime(), main.State.Get(), true, false) -- the link looks between the two
    Answer(main, 8, ResultRows(P))
    rig.ns.pages:Advance()
    local artist
    for _, c in ipairs(sent) do
        if c.op == P.SEARCH_OP_ARTIST then artist = c end
    end
    assertEqual(artist ~= nil, true, "the artist is opened again")
    assertEqual(artist.item, 0, "from its own row")
end)

T("an artist page picked from a mixed set comes back after a typing session, whatever row it was", function()
    local rig = Loaded()
    local main, sent = RealSearch(rig)
    local W, S, P = rig.ns.Window, main.Link.Search, main.Link.Protocol
    -- The dropdown's set, in Spotify's order: the artist is its second row.
    S.Submit("band", false, true)
    Answer(main, 5, { { kind = P.ROW_SONG, name = "Hit", sub = "Band", count = 1 },
        { kind = P.ROW_ARTIST, name = "Band", sub = "", count = 0 } })
    S.Promote()
    assertEqual(W.Go({ kind = "artist", query = "band", item = 1, name = "Band" }), true, "the pick")
    Answer(main, 6, { { kind = P.ROW_SONG, name = "Hit", sub = "Band", count = 1 } })
    rig.ns.pages:Advance()
    assertEqual(main.State.Get().search.depth, 1, "on the artist's page")
    S.Submit("queen", false, true)
    Forget(sent)
    assertEqual(W.EndPreview(), true, "ended")
    main.State.Set({ searchRev = 7 })
    S.NextRequest(GetTime(), main.State.Get(), true, false)
    -- The plain, grouped set of the same text: the artist is its first row now.
    Answer(main, 8, { { kind = P.ROW_ARTIST, name = "Band", sub = "", count = 0 },
        { kind = P.ROW_SONG, name = "Hit", sub = "Band", count = 1 } })
    rig.ns.pages:Advance()
    local artist
    for _, c in ipairs(sent) do
        if c.op == P.SEARCH_OP_ARTIST then artist = c end
    end
    assertEqual(artist ~= nil, true, "the artist is opened again")
    assertEqual(artist.item, 0, "from the row it is on now")
    assertEqual(rig.ns.nav:Current().item, 0, "and the history entry follows")
    assertEqual(rig.ns.pages:Problem(), nil, "no page gone")
end)

T("EndPreview brings an opened album of a search page back", function()
    local rig = Loaded()
    local main = RealSearch(rig)
    local W, S, P = rig.ns.Window, main.Link.Search, main.Link.Protocol
    W.Go({ kind = "search", query = "band" })
    Answer(main, 5, ResultRows(P))
    rig.ns.pages:Advance()
    W.Go({ kind = "searchList", query = "band", item = 1, name = "Record", sub = "Band", kindRow = P.ROW_ALBUM })
    assertEqual(main.State.Get().search.open ~= nil, true, "the album is open")
    S.Submit("queen", false, true)
    assertEqual(W.EndPreview(), true, "ended")
    assertEqual(main.State.Get().search.open, nil, "the picture is gone at once")
    main.State.Set({ searchRev = 7 })
    S.NextRequest(GetTime(), main.State.Get(), true, false) -- the link looks between the two
    Answer(main, 8, ResultRows(P))
    rig.ns.pages:Advance()
    local open = main.State.Get().search.open
    assertEqual(open ~= nil and open.name, "Record", "the album is opened again")
end)

T("going anywhere but to a query page ends a typing session first; a query page promotes it", function()
    local rig = Loaded()
    local main, sent = RealSearch(rig)
    local W, S, P = rig.ns.Window, main.Link.Search, main.Link.Protocol
    W.Go({ kind = "search", query = "band" })
    Answer(main, 5, ResultRows(P))
    rig.ns.pages:Advance()
    S.Submit("queen", false, true)
    Answer(main, 6, ResultRows(P))
    Forget(sent)
    -- Enter on the same text: the typed set is in the dropdown's order (mixed), so the
    -- page asks for its own full, grouped set with one plain query.
    assertEqual(W.Go({ kind = "search", query = "queen" }), true, "the page opens")
    assertEqual(#sent, 1, "one command")
    assertEqual(sent[1].op, P.SEARCH_OP_QUERY, "a plain query")
    assertEqual(main.State.Get().suggest, nil, "typed set dropped")
    assertEqual(main.State.Get().search.query, "queen", "the page shows it")
    assertEqual(main.State.Get().search.mixed, nil, "not mixed")
    -- Another preview, then home: the page's set is put back before leaving.
    S.Submit("stones", false, true)
    Forget(sent)
    W.Go({ kind = "library" })
    assertEqual(main.State.Get().suggest, nil, "ended by leaving")
    assertEqual(sent[1].text, "queen", "the page's query is asked for again")
    -- Enter on other text sends once.
    S.Submit("who", false, true)
    Forget(sent)
    W.Go({ kind = "search", query = "cream" })
    assertEqual(#sent, 1, "one command")
    assertEqual(sent[1].text, "cream", "the new text")
    assertEqual(main.State.Get().suggest, nil, "typed set dropped")
end)

-- ---- the panel open on the first open, with the real shell, panel and views ----

local PANEL_FILES = { "UI/RightPanel.lua", "UI/Panel/Now.lua" }

T("a fresh window opens with the panel open and builds the Now view once, on the host under the tabs", function()
    local rig = Loaded({ panelFiles = PANEL_FILES })
    rig.impl.Open(true)
    assertEqual(rig.impl.IsOpen(), true, "open")
    assertEqual(#rig.builderCalls, 1, "the Now builder ran once")
    assertEqual(rig.builderCalls[1].view, "now", "the Now view")
    local _, _, _, _, panel = rig.ns.Window.Regions()
    local card = panel.children[1]
    assertEqual(#card.children, 4, "three tabs and the host")
    local host = card.children[4]
    assertEqual(rig.builderCalls[1].host, host, "the host under the tabs, inside the panel region")
    assertEqual(host.parent, card, "in the card")
    assertEqual(host.children[1] ~= nil, true, "the view's frame is in the host")
    rig.impl.Close(true)
    rig.impl.Open(true)
    assertEqual(#rig.builderCalls, 1, "not built again on the next open")
end)

T("a fresh window with the Lyrics view saved makes its pane once, with a parent", function()
    local rig = NewRig({ panelFiles = { "UI/RightPanel.lua", "UI/Panel/Lyrics.lua" }, db = { panelView = "lyrics" } })
    local created = {}
    rig.api.Panes = { Lyrics = { Create = function(parent, opts)
        local pane = CreateFrame("Frame", nil, parent)
        created[#created + 1] = { parent = parent, opts = opts }
        return pane
    end } }
    rig.Load()
    rig.impl.Open(true)
    assertEqual(#created, 1, "one pane")
    assertEqual(created[1].parent ~= nil, true, "with a parent")
    local _, _, _, _, panel = rig.ns.Window.Regions()
    local host = panel.children[1].children[4]
    assertEqual(created[1].parent.parent, host, "the view's frame is in the host")
    assertEqual(created[1].opts.followAnchor, host, "the follow button is anchored to the host")
end)
