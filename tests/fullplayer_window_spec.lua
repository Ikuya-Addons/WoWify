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
    function group:Stop() self.stops = self.stops + 1; self.playing = false end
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
    local rig = { frames = {}, named = {}, printed = {}, calls = {}, groups = {} }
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
        function frame:CreateAnimationGroup()
            local group = FakeGroup()
            rig.groups[#rig.groups + 1] = group
            return group
        end
        return frame
    end

    local uiParent = realCreateFrame("Frame", nil, nil)
    function uiParent:GetWidth() return 1920 end
    function uiParent:GetHeight() return 1080 end

    local api
    api = {
        apiVersion = options.apiVersion or 1,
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
                Submit = function() end, OpenArtist = function() end, Open = function() end,
                Back = function() end, RestoreOpen = function() end,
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
        WoWify = api,
        WoWifyFullPlayerDB = options.db,
        WoWifyFullPlayerFrame = false,
        print = function(text) rig.printed[#rig.printed + 1] = tostring(text) end,
    })
    rawset(_G, "WoWifyFullPlayerFrame", nil)

    local ns = {}
    for _, path in ipairs({
        "Locales/enUS.lua", "Logic/Nav.lua", "Logic/PageCache.lua", "Logic/Layout.lua",
        "Logic/Transition.lua", "Logic/Rows.lua", "Logic/Pages.lua", "UI/Window.lua",
    }) do
        assert(loadfile(ROOT .. path))("WoWify_FullPlayer", ns)
    end
    rig.ns = ns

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
    local rig = NewRig({ apiVersion = 2 })
    rig.Load()
    rig.Load()
    assertEqual(rig.Count("Register"), 0, "registered")
    assertEqual(#rig.printed, 1, "printed once")
    assertEqual(rig.printed[1], "WoWify and WoWify - Full Player are different versions. Update both.", "text")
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
    assertEqual(view.ShowsQueue, nil, "no queue")
    assertEqual(view.ShowsLyrics, nil, "no lyrics")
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

T("regions are four frames and the layout is known", function()
    local rig = Loaded()
    local top, sidebar, page, bottom = rig.ns.Window.Regions()
    assert(top and sidebar and page and bottom, "four regions")
    assert(top ~= sidebar and sidebar ~= page and page ~= bottom, "distinct")
    assertEqual(type(top.Relayout), "function", "Relayout field")
    local layout = rig.ns.Window.GetLayout()
    assertEqual(layout.sidebar, 250, "default sidebar")
end)

T("layout callbacks run when a breakpoint is crossed and not otherwise", function()
    local rig = Loaded({ db = { width = 1200, height = 720 } })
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
    assertEqual(rig.ns.Window.GetLayout().sidebar, 72, "sidebar width")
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
