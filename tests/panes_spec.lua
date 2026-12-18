-- tests/panes_spec.lua -- spec for the two pure helpers
-- pinned down here: ns.Panes.List.RowCount (addon/WoWify/UI/Panes/List.lua) and
-- ns.Panes.Lyrics.LineAt (addon/WoWify/UI/Panes/Lyrics.lua). Run by
-- tests/run.lua under tools/test.ps1.
--
-- Frame assembly (ns.Tabs.Create, ns.Panes.List.Create, ns.Panes.Lyrics.Create
-- and everything they build -- ScrollBox, DataProvider, FontStrings, the tab
-- strip's own buttons) needs a real client and is checked in the UIForever
-- simulator instead, the same split every other UI file
-- already uses (see UI/Panes/List.lua's own header comment for the
-- precedent list). Neither RowCount nor LineAt touches a single WoW API --
-- both are plain table/number logic -- so loading either file under the
-- headless Lua 5.1 stub and calling only these two functions is safe even
-- though the SAME files' Create() functions use CreateFrame, ScrollBox,
-- NineSliceUtil-adjacent APIs this harness never stubs.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

-- Loads a brand-new copy of UI/Panes/List.lua into a brand-new namespace
-- table. List.lua's module body only ever defines functions (every WoW API
-- call lives inside List.Create's body, never invoked here), so dofile'ing
-- it under the headless stub is safe -- same FreshWidgets()/FreshThemes()
-- pattern every earlier UI spec already uses.
local function FreshList()
    local ns = {}
    local chunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Panes/List.lua"))
    chunk("WoWify", ns)
    return ns.Panes.List
end

local function FreshLyrics()
    local ns = {}
    local chunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Panes/Lyrics.lua"))
    chunk("WoWify", ns)
    return ns.Panes.Lyrics
end

-- ============================================================================
-- ns.Panes.List.RowCount
-- ============================================================================

test("the list reports the right row count for a data array", function()
    local List = FreshList()

    local data = {}
    for i = 1, 37 do
        data[i] = { name = "Row " .. i }
    end

    local count, isEmpty = List.RowCount(data)

    assertEqual(count, 37, "RowCount should report the array's own length")
    assertEqual(isEmpty, false, "a non-empty array must not be reported as the empty state")
end)

-- A 200-row array specifically, matching the simulator-check
-- scale (a 200-row playlist for scrolling) -- proves the pure counting
-- logic itself scales to that size even though the actual scrolling
-- mechanics can only be checked in the simulator.
test("the list reports the right row count for a 200-row data array", function()
    local List = FreshList()

    local data = {}
    for i = 1, 200 do
        data[i] = { name = "Row " .. i }
    end

    local count, isEmpty = List.RowCount(data)

    assertEqual(count, 200, "RowCount should report 200 for a 200-element array")
    assertEqual(isEmpty, false, "a 200-row array must not be reported as the empty state")
end)

-- Pinned: an empty data array yields the empty
-- state, not zero rows silently -- isEmpty must come back explicitly
-- true, not just inferable from count == 0.
test("an empty data array yields the empty state, not zero rows silently", function()
    local List = FreshList()

    local count, isEmpty = List.RowCount({})

    assertEqual(count, 0, "an empty array has zero rows")
    assertEqual(isEmpty, true, "an empty array must explicitly report the empty state")
end)

-- The same principle, extended to this pane: "no data source at
-- all" (nil, not even an empty table) must behave exactly like an empty
-- array, never error.
test("a nil data value yields the empty state without erroring", function()
    local List = FreshList()

    local ok, count, isEmpty = pcall(List.RowCount, nil)

    assertEqual(ok, true, "RowCount must not error on nil")
    assertEqual(count, 0, "nil has zero rows")
    assertEqual(isEmpty, true, "nil must report the empty state")
end)

-- ============================================================================
-- ns.Panes.List.ShouldRebuild
--
-- Review fix: Refresh() used to rebuild the whole DataProvider (up to one
-- Insert() per row) on EVERY ns.State change, including a once-a-second
-- position/positionAt tick during playback that touches neither `queue`
-- nor `playlists` at all. These pin the pure decision ShouldRebuild makes
-- so List.lua's own Create()/Refresh() (frame assembly, not testable here
-- -- see this file's own header comment) just has to call it correctly.
-- ============================================================================

test("ShouldRebuild always rebuilds the very first time (lastData is nil)", function()
    local List = FreshList()
    local data = {}

    assertEqual(List.ShouldRebuild(nil, data, false), true,
        "a never-yet-built list must rebuild on its first Refresh()")
end)

test("ShouldRebuild rebuilds when the data is a genuinely different table reference", function()
    local List = FreshList()
    local dataA, dataB = {}, {}

    assertEqual(List.ShouldRebuild(dataA, dataB, false), true,
        "a new queue/playlists table (e.g. the fixture loading a new track) must rebuild")
end)

-- The review's own pinned case, restated exactly: an unrelated state change
-- (ns.Fixture's once-a-second position tick, which never replaces the
-- queue/playlists table) must not trigger a rebuild.
test("ShouldRebuild skips the rebuild when getData() returns the same reference, unless forced", function()
    local List = FreshList()
    local sameData = {}

    assertEqual(List.ShouldRebuild(sameData, sameData, false), false,
        "an unrelated state change reporting the identical data reference must not rebuild")
    assertEqual(List.ShouldRebuild(sameData, sameData, true), true,
        "force=true (a theme change) must rebuild even when the data reference is unchanged")
end)

-- ============================================================================
-- ns.Panes.List.BindButtonToList
--
-- Review fix: the first pass's fix for the live simulator crash (a button
-- handed between two ScrollBox instances) stopped the crash but not the
-- cause -- it only gated the Hover texture/OnClick rebuild, leaving each
-- renderRow responsible for hiding fields it did not create, which it
-- cannot do (it does not know they exist). These pin BindButtonToList's
-- OWN, renderer-agnostic fix: hide every region but Hover the instant
-- ownership changes, so a caller never has to guess what a stranger left
-- behind. A fake button (GetRegions/Hide/Show duck-typed, same philosophy
-- as tests/widgets_spec.lua's FakeFontString) keeps this headless -- no
-- real CreateFrame/ScrollBox needed, since BindButtonToList itself never
-- touches anything else.
-- ============================================================================

local function FakeRegion()
    local region = { shown = true }
    function region:Hide() self.shown = false end
    function region:Show() self.shown = true end
    return region
end

-- `foreignField` stands in for whatever a renderRow built (NameText,
-- TitleText, ...) -- BindButtonToList must not need to know its name to
-- hide it; GetRegions() finds it regardless.
local function FakeButton()
    local button = { Hover = FakeRegion(), foreignField = FakeRegion() }
    function button:GetRegions()
        return self.Hover, self.foreignField
    end
    return button
end

test("BindButtonToList makes Hover and Pressed opaque again on a first bind", function()
    local button = FakeButton()
    button.Pressed = FakeRegion()
    for _, region in ipairs({ button.Hover, button.Pressed }) do
        region.alpha = 0 -- left so by another list that draws its own hover
        function region:SetAlpha(a) self.alpha = a end
    end
    local List = FreshList()
    local listFrame = {}
    List.BindButtonToList(button, listFrame)
    assertEqual(button.Hover.alpha, 1, "hover")
    assertEqual(button.Pressed.alpha, 1, "pressed")
    button.Hover.alpha = 0
    List.BindButtonToList(button, listFrame)
    assertEqual(button.Hover.alpha, 0, "a rebind by the same list leaves it alone")
end)

test("BindButtonToList reports a first bind and hides every region but Hover on a brand-new button", function()
    local List = FreshList()
    local button = FakeButton()
    local pane = {} -- stands in for one ns.Panes.List.Create instance's own `frame`

    local isFirstBind = List.BindButtonToList(button, pane)

    assertEqual(isFirstBind, true, "a button nothing has ever claimed must report a first bind")
    assertEqual(button.ownerList, pane, "ownership must be recorded as the calling pane")
    assertEqual(button.Hover.shown, true, "Hover must never be hidden by the wipe")
    assertEqual(button.foreignField.shown, false, "every other region must be hidden on a first bind")
end)

test("BindButtonToList is not a first bind the second time the SAME pane claims the button", function()
    local List = FreshList()
    local button = FakeButton()
    local pane = {}

    List.BindButtonToList(button, pane)
    button.foreignField:Show() -- simulate that pane's own renderRow re-showing its field

    local isFirstBind = List.BindButtonToList(button, pane)

    assertEqual(isFirstBind, false, "the same pane re-claiming the same button is not a first bind")
    assertEqual(button.foreignField.shown, true,
        "a field the SAME pane's own renderRow re-showed must survive a repeat, non-first bind")
end)

-- The exact bug: a button handed between two
-- DIFFERENT ns.Panes.List.Create instances (Playlists and Queue, in
-- Player.lua) must never show one pane's stale field underneath the
-- other's -- with no Lua error, since nothing here crashes.
test("BindButtonToList hides a different pane's leftover field when a button is handed between two panes", function()
    local List = FreshList()
    local button = FakeButton()
    local paneA, paneB = {}, {}

    -- Pane A (e.g. Queue) claims the button and "renders" onto it --
    -- simulating RenderQueueRow building TitleText/ArtistText and showing them.
    List.BindButtonToList(button, paneA)
    button.foreignField:Show()

    -- Pane B (e.g. Playlists) claims the SAME physical button next.
    local isFirstBind = List.BindButtonToList(button, paneB)

    assertEqual(isFirstBind, true, "a hand-off to a different pane is always a first bind for that pane")
    assertEqual(button.ownerList, paneB, "ownership must move to the new pane")
    assertEqual(button.foreignField.shown, false,
        "pane A's leftover field must be hidden before pane B's renderRow ever runs -- without " ..
        "this, a stale field from a different renderer stays visible underneath the new one, " ..
        "garbled, with no Lua error to catch it")
    assertEqual(button.Hover.shown, true, "Hover is shared/reused across every pane and must never be hidden")
end)

-- ============================================================================
-- ns.Panes.List.ConfigureExtent: the optional per-row height
-- ============================================================================

local function FakeView(withCalculator)
    local view = { extent = nil }
    function view:SetElementExtent(h) self.extent = h end
    if withCalculator then
        function view:SetElementExtentCalculator(fn) self.calculator = fn end
    end
    return view
end

test("ConfigureExtent without rowHeightFor keeps the one fixed height", function()
    local List = FreshList()
    local view = FakeView(true)
    assertEqual(List.ConfigureExtent(view, 20, nil), false, "no calculator in use")
    assertEqual(view.extent, 20)
    assertEqual(view.calculator, nil, "the view's calculator is left alone")
end)

test("ConfigureExtent with rowHeightFor hands each row's data to it and uses its height", function()
    local List = FreshList()
    local view = FakeView(true)
    local seen
    assertEqual(List.ConfigureExtent(view, 20, function(data) seen = data; return data and data.h end), true)
    assertEqual(view.extent, nil, "the calculator is the only source: no fixed extent beside it")
    assertEqual(view.calculator(7, { data = { h = 44 }, index = 7 }), 44)
    assertEqual(seen.h, 44, "the calculator received the row data, not the element")
    assertEqual(view.calculator(1, { data = { h = "x" }, index = 1 }), 20, "an unusable height falls back")
    assertEqual(view.calculator(1, nil), 20, "no element falls back")
end)

test("ConfigureExtent on a view without a calculator keeps the fixed height", function()
    local List = FreshList()
    local view = FakeView(false)
    assertEqual(List.ConfigureExtent(view, 230, function() return 44 end), false)
    assertEqual(view.extent, 230)
end)

test("ConfigureExtent sets the fixed height when the view refuses the calculator", function()
    local List = FreshList()
    local view = FakeView(true)
    function view:SetElementExtentCalculator() error("not accepted") end
    assertEqual(List.ConfigureExtent(view, 230, function() return 44 end), false)
    assertEqual(view.extent, 230)
end)

-- ============================================================================
-- ns.Panes.List.HeaderHeight: the strip's height, fixed or asked for
-- ============================================================================

test("HeaderHeight is the strip's height, or what heightFor answers", function()
    local List = FreshList()
    assertEqual(List.HeaderHeight({ height = 76 }), 76, "fixed")
    assertEqual(List.HeaderHeight({ height = 76, heightFor = function() return 28 end }), 28, "asked for")
    assertEqual(List.HeaderHeight({ height = 76, heightFor = function() return 0 end }), 0, "zero is a height")
end)

test("HeaderHeight falls back to the strip's height for an unusable answer", function()
    local List = FreshList()
    assertEqual(List.HeaderHeight({ height = 76, heightFor = function() return "x" end }), 76, "not a number")
    assertEqual(List.HeaderHeight({ height = 76, heightFor = function() return -4 end }), 76, "below zero")
    assertEqual(List.HeaderHeight({ height = 76, heightFor = function() return nil end }), 76, "nothing")
end)

-- ============================================================================
-- ns.Panes.List.Create: what Refresh does with the scroll position
-- ============================================================================

-- Fakes just enough of the client for Create: frames that accept any call, a ScrollBox that
-- records its data provider and whether it was asked to keep the scroll offset.
local function ListRig(getData, getViewKey)
    local saved = {}
    local names = { "CreateFrame", "CreateScrollBoxListLinearView", "ScrollUtil", "CreateDataProvider" }
    for _, name in ipairs(names) do saved[name] = rawget(_G, name) end
    local rig = { sets = {} }
    local function Frame()
        local f = { shown = true }
        function f:SetShown(v) self.shown = v and true or false end
        function f:IsVisible() return false end
        return setmetatable(f, { __index = function(_, key)
            if key == "Empty" or key == "Header" then return nil end
            return function(self) return self end
        end })
    end
    rawset(_G, "CreateFrame", function()
        local f = Frame()
        function f:SetDataProvider(provider, retain)
            rig.sets[#rig.sets + 1] = { provider = provider, retain = retain }
        end
        return f
    end)
    rawset(_G, "CreateScrollBoxListLinearView", function()
        return setmetatable({}, { __index = function() return function() end end })
    end)
    rawset(_G, "ScrollUtil", { InitScrollBoxListWithScrollBar = function() end })
    rawset(_G, "CreateDataProvider", function()
        local provider = { n = 0 }
        function provider:Insert() self.n = self.n + 1 end
        return provider
    end)
    local ns = { L = { WOWIFY_PANE_LIST_EMPTY_DEFAULT = "" } }
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Panes/List.lua"))("WoWify", ns)
    ns.Widgets = { CreateLabel = Frame, AttachThemeAutoRestyle = function() end, SetHairline = function() end }
    ns.State = { Subscribe = function() return function() end end }
    rig.frame = ns.Panes.List.Create(Frame(), { getData = getData, getViewKey = getViewKey })
    function rig.restore()
        for _, name in ipairs(names) do rawset(_G, name, saved[name]) end
    end
    return rig
end

test("a list that starts a new page empty does not keep the old page's scroll offset", function()
    local key, rows = "A", { { id = 1 }, { id = 2 } }
    local rig = ListRig(function() return rows end, function() return key end)
    local ok, err = pcall(function()
        rig.frame:Refresh(true)
        assertEqual(#rig.sets, 1)
        assertEqual(rig.sets[1].retain, false, "the first paint starts at the top")
        rig.frame:Refresh(true)
        assertEqual(rig.sets[2].retain, true, "the same page keeps its offset")
        key, rows = "B", {}
        rig.frame:Refresh(true)
        local reset = rig.sets[#rig.sets]
        assertEqual(#rig.sets, 3, "the empty first paint of a new page resets the scroll box")
        assertEqual(reset.retain, false)
        assertEqual(reset.provider.n, 0, "to an empty list: the old offset is gone")
        rows = { { id = 3 } }
        rig.frame:Refresh(true)
        assertEqual(rig.sets[#rig.sets].retain, true, "the rows then arrive on the reset list")
        assertEqual(rig.sets[#rig.sets].provider.n, 1)
    end)
    rig.restore()
    if not ok then error(err, 0) end
end)

test("a list that goes empty on the same page and returns keeps its scroll offset", function()
    local rows = { { id = 1 } }
    local rig = ListRig(function() return rows end, function() return "A" end)
    local ok, err = pcall(function()
        rig.frame:Refresh(true)
        rows = {}
        rig.frame:Refresh(true)
        rows = { { id = 1 } }
        rig.frame:Refresh(true)
        assertEqual(rig.sets[#rig.sets].retain, true)
    end)
    rig.restore()
    if not ok then error(err, 0) end
end)

-- ============================================================================
-- ns.Panes.Lyrics.LineAt
-- ============================================================================

local function SampleLines()
    return {
        { time = 0, text = "Beneath the frozen sky" },
        { time = 10, text = "Where the light has turned to ash" },
        { time = 22.5, text = "And the fallen king still dreams" },
        { time = 30, text = "Of a throne that time forgot" },
    }
end

test("lyric line selection picks the last line whose time <= position", function()
    local Lyrics = FreshLyrics()
    local lines = SampleLines()

    assertEqual(Lyrics.LineAt(lines, 0), 1, "position exactly at line 1's time selects line 1")
    assertEqual(Lyrics.LineAt(lines, 9.9), 1, "position just before line 2's time still selects line 1")
    assertEqual(Lyrics.LineAt(lines, 10), 2, "position exactly at line 2's time selects line 2")
    assertEqual(Lyrics.LineAt(lines, 25), 3, "position between line 3 and line 4 selects line 3")
    assertEqual(Lyrics.LineAt(lines, 999), 4, "position past the last line still selects the last line")
end)

-- Pinned: before the first line selects nothing, not line 1.
test("lyric selection before the first line selects nothing, not line 1", function()
    local Lyrics = FreshLyrics()
    -- A sync track whose first line doesn't start at time 0 (an intro).
    local lines = {
        { time = 5, text = "First line, five seconds in" },
        { time = 15, text = "Second line" },
    }

    assertEqual(Lyrics.LineAt(lines, 0), nil, "position 0, before the first line's time, selects nothing")
    assertEqual(Lyrics.LineAt(lines, 4.9), nil, "position just before the first line's time still selects nothing")
    assertEqual(Lyrics.LineAt(lines, 5), 1, "position exactly at the first line's time selects it")
end)

-- Pinned: with no lyrics returns nil without erroring.
test("lyric selection with no lyrics returns nil without erroring", function()
    local Lyrics = FreshLyrics()

    local okEmpty, resultEmpty = pcall(Lyrics.LineAt, {}, 10)
    assertEqual(okEmpty, true, "an empty lines array must not error")
    assertEqual(resultEmpty, nil, "an empty lines array selects nothing")

    local okNil, resultNil = pcall(Lyrics.LineAt, nil, 10)
    assertEqual(okNil, true, "a nil lines value must not error")
    assertEqual(resultNil, nil, "a nil lines value selects nothing")
end)

-- A nil position (e.g. a disconnected store, which reports no position at
-- all via ns.State.EffectivePosition()) must also select nothing, not
-- error and not default to some line.
test("lyric selection with a nil position returns nil without erroring", function()
    local Lyrics = FreshLyrics()

    local ok, result = pcall(Lyrics.LineAt, SampleLines(), nil)

    assertEqual(ok, true, "a nil position must not error")
    assertEqual(result, nil, "a nil position selects nothing")
end)

-- ============================================================================
-- ns.Panes.Lyrics.EmptyMessageKey
--
-- The "Enable lyrics" checkbox's real
-- consumer. Disabled must win over "no lyrics for this track" -- a
-- disabled pane says so even when the current track genuinely has lines.
-- ============================================================================

test("EmptyMessageKey reports the disabled message when lyrics are off, regardless of hasLines", function()
    local Lyrics = FreshLyrics()

    assertEqual(Lyrics.EmptyMessageKey(false, true), "WOWIFY_PANE_LYRICS_DISABLED",
        "disabled must win even when the track has real lines")
    assertEqual(Lyrics.EmptyMessageKey(false, false), "WOWIFY_PANE_LYRICS_DISABLED",
        "disabled must win when the track also has no lines")
end)

test("EmptyMessageKey reports the no-lyrics message when enabled but the track has no lines", function()
    local Lyrics = FreshLyrics()

    assertEqual(Lyrics.EmptyMessageKey(true, false), "WOWIFY_PANE_LYRICS_EMPTY",
        "enabled with no lines should report the plain empty-track message")
end)

test("EmptyMessageKey reports no message (render the real lines) when enabled with lines present", function()
    local Lyrics = FreshLyrics()

    assertEqual(Lyrics.EmptyMessageKey(true, true), nil,
        "enabled with lines present should render the real lines, not an empty-state message")
end)

-- ============================================================================
-- ns.Panes.Lyrics.ShouldTick
--
-- The ticker lifecycle's four gating conditions (lyricsEnabled is
-- one of them), each pinned independently so a future change
-- to one can't silently loosen the others.
-- ============================================================================

test("ShouldTick is true only when every one of the four conditions is true", function()
    local Lyrics = FreshLyrics()

    assertEqual(Lyrics.ShouldTick(true, true, true, true), true,
        "all four true should allow the ticker to run")
end)

test("ShouldTick is false when lyrics are disabled, even if everything else is true", function()
    local Lyrics = FreshLyrics()

    assertEqual(Lyrics.ShouldTick(false, true, true, true), false,
        "lyricsEnabled=false must block the ticker on its own")
end)

test("ShouldTick is false when the pane is not visible, even if everything else is true", function()
    local Lyrics = FreshLyrics()

    assertEqual(Lyrics.ShouldTick(true, false, true, true), false,
        "isVisible=false must block the ticker on its own")
end)

test("ShouldTick is false when disconnected, even if everything else is true", function()
    local Lyrics = FreshLyrics()

    assertEqual(Lyrics.ShouldTick(true, true, false, true), false,
        "connected=false must block the ticker on its own")
end)

test("ShouldTick is false when paused, even if everything else is true", function()
    local Lyrics = FreshLyrics()

    assertEqual(Lyrics.ShouldTick(true, true, true, false), false,
        "playing=false must block the ticker on its own")
end)

-- ============================================================================
-- ns.Panes.List.QueuePaneState
-- ============================================================================

test("the queue pane shows rows whenever there are any", function()
    local List = FreshList()
    assertEqual(List.QueuePaneState({ queueRev = 3, queue = { {} } }, false), "rows")
    assertEqual(List.QueuePaneState({ queueRev = 0, queue = { {} } }, true), "rows", "fixture rows")
end)

test("a known empty queue says nothing is queued", function()
    local List = FreshList()
    assertEqual(List.QueuePaneState({ queueRev = 3, queue = {} }, false), "empty")
end)

test("no queue source gives the connect reason, unless the demo is running", function()
    local List = FreshList()
    assertEqual(List.QueuePaneState({ queueRev = 0, queue = {} }, false), "noSource")
    assertEqual(List.QueuePaneState({ queue = {} }, false), "noSource", "revision absent")
    assertEqual(List.QueuePaneState({ queueRev = 0, queue = {} }, true), "empty", "demo with an empty queue")
end)

test("a queue the companion announced but has not sent yet shows as loading", function()
    local List = FreshList()
    assertEqual(List.QueuePaneState({ connected = true, queueRev = 3, queueHeldRev = 0, queue = {} }, false), "loading")
    assertEqual(List.QueuePaneState({ connected = true, queueRev = 4, queueHeldRev = 3, queue = {} }, false), "loading",
        "a newer queue than the one held")
    assertEqual(List.QueuePaneState({ connected = true, queueRev = 3, queueHeldRev = 3, queue = {} }, false), "empty",
        "held and empty")
    assertEqual(List.QueuePaneState({ connected = false, queueRev = 3, queueHeldRev = 0, queue = {} }, false), "empty",
        "nothing will come while the link is down")
    assertEqual(List.QueuePaneState({ connected = true, queueRev = 4, queueHeldRev = 3, queue = { {} } }, false),
        "rows", "the rows held stay up while newer ones load")
end)

test("the queue pane state tolerates a missing snapshot", function()
    local List = FreshList()
    assertEqual(List.QueuePaneState(nil, false), "noSource")
end)

-- ============================================================================
-- Playlists tab: pane state and display rows
-- ============================================================================

local P = { ROW_RECENT = 1, ROW_LIKED = 2, ROW_PLAYLIST = 3, ROW_ALBUM = 4 }

test("the playlists pane shows the library, the demo or the greyed reason", function()
    local List = FreshList()
    assertEqual(List.PlaylistsPaneState({ libraryRev = 2 }, false), "library")
    assertEqual(List.PlaylistsPaneState({ libraryRev = 2 }, true), "library", "library wins over the demo")
    assertEqual(List.PlaylistsPaneState({ libraryRev = 0 }, true), "demo")
    assertEqual(List.PlaylistsPaneState({ libraryRev = 0 }, false), "noSource")
    assertEqual(List.PlaylistsPaneState(nil, false), "noSource")
end)

test("index rows get a header before the first recent, playlist and album row", function()
    local List = FreshList()
    local view = { mode = "index", total = 6, loading = false, failed = false, rows = {
        { kind = P.ROW_RECENT, name = "A", sub = "", count = 3 },
        { kind = P.ROW_RECENT, name = "B", sub = "", count = 4 },
        { kind = P.ROW_LIKED, name = "Liked Songs", sub = "", count = 90 },
        { kind = P.ROW_PLAYLIST, name = "C", sub = "", count = 5 },
        { kind = P.ROW_PLAYLIST, name = "D", sub = "", count = 6 },
        { kind = P.ROW_ALBUM, name = "E", sub = "Artist", count = 0 },
    } }
    local out = List.BuildLibraryRows(view, P)
    local types = {}
    for i, r in ipairs(out) do types[i] = r.type == "header" and ("h" .. r.kind) or tostring(r.item) end
    assertEqual(table.concat(types, ","), "h1,0,1,2,h3,3,4,h4,5", "headers never shift the item numbers")
    assertEqual(out[9].sub, "Artist")
end)

test("panes: an index row keeps its cell through the list model", function()
    local List = FreshList()
    local view = { mode = "index", total = 2, loading = false, failed = false, rows = {
        { kind = P.ROW_PLAYLIST, name = "A", sub = "", count = 3, art = 4, cell = 7 },
        { kind = P.ROW_PLAYLIST, name = "B", sub = "", count = 3, art = 4 },
    } }
    local out = List.BuildLibraryRows(view, P)
    local rows = {}
    for _, r in ipairs(out) do if r.type == "index" then rows[#rows + 1] = r end end
    assertEqual(rows[1].cell, 7, "the cell")
    assertEqual(rows[2].cell, nil, "no cell stays none")
end)

test("a loading or failed index ends with a status row", function()
    local List = FreshList()
    local rows = { { kind = P.ROW_LIKED, name = "Liked Songs", sub = "", count = 1 } }
    local out = List.BuildLibraryRows({ mode = "index", rows = rows, total = 4, loading = true, failed = false }, P)
    assertEqual(out[#out].type, "loading")
    out = List.BuildLibraryRows({ mode = "index", rows = rows, total = 1, loading = false, failed = false }, P)
    assertEqual(out[#out].type, "index", "complete index has no status row")
    out = List.BuildLibraryRows({ mode = "index", rows = rows, total = 4, loading = false, failed = true }, P)
    assertEqual(out[#out].type, "failed")
    out = List.BuildLibraryRows({ mode = "index", rows = {}, total = 0, loading = true, failed = false }, P)
    assertEqual(#out, 1)
    assertEqual(out[1].type, "loading", "nothing loaded yet")
end)

test("detail rows carry their 0-based track number and a trailing loading row", function()
    local List = FreshList()
    local view = { mode = "detail", total = 3, loading = true, failed = false, name = "X", rows = {
        { title = "T1", artist = "A1", duration = 100 },
        { title = "T2", artist = "A2", duration = 200 },
    } }
    local out = List.BuildLibraryRows(view, P)
    assertEqual(#out, 3)
    assertEqual(out[1].type, "track")
    assertEqual(out[1].track, 0)
    assertEqual(out[2].track, 1)
    assertEqual(out[2].title, "T2")
    assertEqual(out[3].type, "loading")
end)

test("no library view gives no rows", function()
    local List = FreshList()
    assertEqual(#List.BuildLibraryRows({ mode = "none", rows = {} }, P), 0)
    assertEqual(#List.BuildLibraryRows(nil, P), 0)
end)

test("LoadedRowsUpTo counts library rows, not headers or status rows", function()
    local List = FreshList()
    local display = { { type = "header" }, { type = "index" }, { type = "index" },
        { type = "header" }, { type = "index" }, { type = "loading" } }
    assertEqual(List.LoadedRowsUpTo(display, 1), 0)
    assertEqual(List.LoadedRowsUpTo(display, 3), 2)
    assertEqual(List.LoadedRowsUpTo(display, 5), 3)
    assertEqual(List.LoadedRowsUpTo(display, 99), 3)
    assertEqual(List.LoadedRowsUpTo(display, 0), 0)
end)


-- ---------------------------------------------------------------------------
-- The row look: what a row's pressed state is made from, and which regions the
-- ownership wipe leaves alone.
-- ---------------------------------------------------------------------------

test("the pressed look is the hover colour at twice its alpha, capped at 1", function()
    local List = FreshList()
    local pressed = List.PressedColor({ r = 0.1, g = 0.2, b = 0.3, a = 0.09 })
    assertEqual(pressed.r, 0.1)
    assertEqual(pressed.g, 0.2)
    assertEqual(pressed.b, 0.3)
    assertEqual(math.abs(pressed.a - 0.18) < 1e-9, true, "alpha doubled")
    assertEqual(List.PressedColor({ r = 0, g = 0, b = 0, a = 0.8 }).a, 1, "capped at 1")
end)

test("BindButtonToList leaves the pressed look and the divider alone when a pane claims the button", function()
    local List = FreshList()
    local button = FakeButton()
    button.Pressed, button.Divider = FakeRegion(), FakeRegion()
    function button:GetRegions()
        return self.Hover, self.Pressed, self.Divider, self.foreignField
    end
    List.BindButtonToList(button, {})
    assertEqual(button.Pressed.shown, true, "Pressed is managed by the list, not wiped")
    assertEqual(button.Divider.shown, true, "Divider is managed by the list, not wiped")
    assertEqual(button.foreignField.shown, false, "a renderer's own region is still hidden")
end)

test("an index display row carries its cover file number", function()
    local List = FreshList()
    local rows = { { kind = P.ROW_PLAYLIST, name = "Mix", sub = "", count = 1, art = 12 },
        { kind = P.ROW_LIKED, name = "Liked Songs", sub = "", count = 1 } }
    local out = List.BuildLibraryRows({ mode = "index", rows = rows, total = 2, loading = false, failed = false }, P)
    local found = {}
    for _, row in ipairs(out) do
        if row.type == "index" then found[row.name] = row.art end
    end
    assertEqual(found["Mix"], 12, "cover kept")
    assertEqual(found["Liked Songs"], nil, "none stays none")
end)

-- ============================================================================
-- Lyrics pane: following the song, scrolling, messages
-- ============================================================================

test("NextWake is the time until the first line that starts after the position", function()
    local Lyrics = FreshLyrics()
    local lines = SampleLines()
    assertEqual(Lyrics.NextWake(lines, 0), 10, "from line 1 to line 2")
    assertEqual(Lyrics.NextWake(lines, 4), 6, "mid line 1")
    assertEqual(Lyrics.NextWake(lines, 10), 12.5, "exactly on a line start: the one after")
    assertEqual(Lyrics.NextWake(lines, 25), 5, "mid line 3")
end)

test("NextWake before the first line is the time to the first line", function()
    local Lyrics = FreshLyrics()
    assertEqual(Lyrics.NextWake({ { time = 5, text = "a" }, { time = 9, text = "b" } }, 2), 3)
end)

test("NextWake is nil with no next line, no lines or no position", function()
    local Lyrics = FreshLyrics()
    assertEqual(Lyrics.NextWake(SampleLines(), 30), nil, "the last line is current")
    assertEqual(Lyrics.NextWake(SampleLines(), 99), nil, "past the end")
    assertEqual(Lyrics.NextWake({}, 3), nil, "no lines")
    assertEqual(Lyrics.NextWake(nil, 3), nil, "nil lines")
    assertEqual(Lyrics.NextWake(SampleLines(), nil), nil, "no position")
    local unsynced = { { time = 0, text = "a" }, { time = 0, text = "b" } }
    assertEqual(Lyrics.NextWake(unsynced, 0), nil, "unsynced lyrics have no next start")
end)

test("NextWake skips lines that start together", function()
    local Lyrics = FreshLyrics()
    local lines = { { time = 1, text = "a" }, { time = 1, text = "b" }, { time = 4, text = "c" } }
    assertEqual(Lyrics.NextWake(lines, 1), 3)
end)

test("WakeDelay holds the delay between 0.05 s and 5 s", function()
    local Lyrics = FreshLyrics()
    assertEqual(Lyrics.WakeDelay(0.001), 0.05, "never closer than 0.05")
    assertEqual(Lyrics.WakeDelay(0), 0.05, "zero")
    assertEqual(Lyrics.WakeDelay(2.5), 2.5, "as it is")
    assertEqual(Lyrics.WakeDelay(5), 5, "the limit")
    assertEqual(Lyrics.WakeDelay(42), 5, "never later than 5")
    assertEqual(Lyrics.WakeDelay(nil), nil, "nothing to aim at")
end)

test("EmptyMessageKey says loading while lines are fetched, otherwise empty", function()
    local Lyrics = FreshLyrics()
    assertEqual(Lyrics.EmptyMessageKey(true, false, "loading"), "WOWIFY_PANE_LYRICS_LOADING")
    assertEqual(Lyrics.EmptyMessageKey(true, false, "none"), "WOWIFY_PANE_LYRICS_EMPTY")
    assertEqual(Lyrics.EmptyMessageKey(true, false, nil), "WOWIFY_PANE_LYRICS_EMPTY")
    assertEqual(Lyrics.EmptyMessageKey(true, false, "ok"), "WOWIFY_PANE_LYRICS_EMPTY")
    assertEqual(Lyrics.EmptyMessageKey(false, false, "loading"), "WOWIFY_PANE_LYRICS_DISABLED", "off wins")
    assertEqual(Lyrics.EmptyMessageKey(true, true, "loading"), nil, "lines held are shown while more come")
end)

test("ShouldTick is false for unsynced lyrics and true for synced or unknown", function()
    local Lyrics = FreshLyrics()
    assertEqual(Lyrics.ShouldTick(true, true, true, true, false), false, "unsynced")
    assertEqual(Lyrics.ShouldTick(true, true, true, true, true), true, "synced")
    assertEqual(Lyrics.ShouldTick(true, true, true, true, nil), true, "the demo's lyrics")
end)

test("a pause is blank except as the current line", function()
    local Lyrics = FreshLyrics()
    assertEqual(Lyrics.SlotText("", true, "..."), "...", "current pause")
    assertEqual(Lyrics.SlotText("", false, "..."), "", "other pause")
    assertEqual(Lyrics.SlotText(nil, false, "..."), "", "missing text")
    assertEqual(Lyrics.SlotText("words", true, "..."), "words")
    assertEqual(Lyrics.SlotText("words", false, "..."), "words")
end)

test("a pause line is selected like any other", function()
    local Lyrics = FreshLyrics()
    local lines = { { time = 1, text = "a" }, { time = 5, text = "" }, { time = 9, text = "b" } }
    assertEqual(Lyrics.LineAt(lines, 6), 2, "inside the pause")
    assertEqual(Lyrics.NextWake(lines, 6), 3, "and the next start")
end)

test("synced lyrics centre the current line and start at the top", function()
    local Lyrics = FreshLyrics()
    assertEqual(Lyrics.FirstVisible(20, nil, 5, 0, true), 1, "before the first line: from the top")
    assertEqual(Lyrics.FirstVisible(20, 1, 5, 0, true), 1, "line 1 current: nothing above it")
    assertEqual(Lyrics.FirstVisible(20, 2, 5, 0, true), 1, "line 2")
    assertEqual(Lyrics.FirstVisible(20, 3, 5, 0, true), 1, "line 3 is the middle slot already")
    assertEqual(Lyrics.FirstVisible(20, 4, 5, 0, true), 2, "line 4 in the middle slot")
    assertEqual(Lyrics.FirstVisible(20, 20, 5, 0, true), 18, "the last line in the middle slot")
    assertEqual(Lyrics.FirstVisible(20, 9, 5, 0, nil), 7, "the demo's lyrics follow too")
end)

test("unsynced lyrics start at the scroll offset, clamped", function()
    local Lyrics = FreshLyrics()
    assertEqual(Lyrics.FirstVisible(20, nil, 5, 0, false), 1, "the top")
    assertEqual(Lyrics.FirstVisible(20, nil, 5, 4, false), 5, "scrolled")
    assertEqual(Lyrics.FirstVisible(20, nil, 5, 99, false), 16, "the last slots stay full")
    assertEqual(Lyrics.FirstVisible(3, nil, 5, 2, false), 1, "fewer lines than slots")
    assertEqual(Lyrics.FirstVisible(20, 7, 5, 0, false), 1, "no current line when unsynced")
end)

test("ClampScroll stays between 0 and what leaves the last line in the last slot", function()
    local Lyrics = FreshLyrics()
    assertEqual(Lyrics.ClampScroll(-3, 20, 5), 0)
    assertEqual(Lyrics.ClampScroll(3, 20, 5), 3)
    assertEqual(Lyrics.ClampScroll(15, 20, 5), 15, "the last position")
    assertEqual(Lyrics.ClampScroll(16, 20, 5), 15)
    assertEqual(Lyrics.ClampScroll(4, 3, 5), 0, "short lyrics do not scroll")
    assertEqual(Lyrics.ClampScroll(nil, 20, 5), 0)
end)

test("Browse scrolls from the current line and follows again when it lands on it", function()
    local Lyrics = FreshLyrics()
    assertEqual(Lyrics.Browse(nil, 7, 1, 20), 6, "the first notch up starts at the current line")
    assertEqual(Lyrics.Browse(nil, 7, -1, 20), 8, "down")
    assertEqual(Lyrics.Browse(6, 7, 1, 20), 5, "further up")
    assertEqual(Lyrics.Browse(6, 7, -1, 20), nil, "back onto the current line follows the song")
    assertEqual(Lyrics.Browse(1, 7, 1, 20), 1, "never above the first line")
    assertEqual(Lyrics.Browse(20, 7, -1, 20), 20, "never below the last")
    assertEqual(Lyrics.Browse(nil, nil, -1, 20), 2, "before the first line starts: from the top")
    assertEqual(Lyrics.Browse(2, nil, 1, 20), nil, "and back to the top follows")
    assertEqual(Lyrics.Browse(4, 7, 0, 20), 4, "no notch changes nothing")
    assertEqual(Lyrics.Browse(nil, nil, 1, 0), nil, "no lines")
end)

test("Fit shows every line when all of them fit", function()
    local Lyrics = FreshLyrics()
    local from, to, total = Lyrics.Fit({ 18, 18, 18, 18, 18 }, 3, 90)
    assertEqual(from, 1)
    assertEqual(to, 5)
    assertEqual(total, 90)
end)

test("Fit drops lines from the far ends when a wrapped line takes their room", function()
    local Lyrics = FreshLyrics()
    local from, to, total = Lyrics.Fit({ 18, 18, 36, 18, 18 }, 3, 90)
    assertEqual(from, 2, "one line above the current one")
    assertEqual(to, 5, "the room left goes below")
    assertEqual(total, 90)
    from, to = Lyrics.Fit({ 18, 36, 54, 36, 18 }, 3, 90)
    assertEqual(from, 3, "the line above no longer fits beside the one below")
    assertEqual(to, 4)
end)

test("Fit always shows the anchor, even alone and taller than the pane", function()
    local Lyrics = FreshLyrics()
    local from, to, total = Lyrics.Fit({ 18, 120, 18 }, 2, 90)
    assertEqual(from, 2)
    assertEqual(to, 2)
    assertEqual(total, 120)
    assertEqual(Lyrics.Fit({}, 1, 90), nil, "no lines")
end)

test("Fit stops a side at the first line that does not fit, and never skips one", function()
    local Lyrics = FreshLyrics()
    local from, to = Lyrics.Fit({ 18, 18, 18, 54, 18 }, 3, 60)
    assertEqual(from, 1, "the room goes to the lines above")
    assertEqual(to, 3, "the line after the tall one is not shown without it")
end)

test("Fit for a list grows downwards first, and upwards only with room left", function()
    local Lyrics = FreshLyrics()
    local from, to = Lyrics.Fit({ 18, 18, 18, 18, 18 }, 2, 54, true)
    assertEqual(from, 2, "a list starts at the line scrolled to")
    assertEqual(to, 4)
    from, to = Lyrics.Fit({ 18, 18, 18, 18, 18 }, 5, 54, true)
    assertEqual(from, 3, "at the end the lines above fill the pane")
    assertEqual(to, 5)
    from, to = Lyrics.Fit({ 18, 18, 18 }, 9, 90, true)
    assertEqual(from, 1, "an anchor past the end is the last line")
    assertEqual(to, 3)
end)

-- ============================================================================
-- ns.Tabs.FitPadding
-- ============================================================================

local function FreshTabs()
    local ns = {}
    local chunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Tabs.lua"))
    chunk("WoWify", ns)
    return ns.Tabs
end

test("tabs keep their full padding when the row has room or its width is not known", function()
    local Tabs = FreshTabs()
    assertEqual(Tabs.FitPadding(400, 190, 5), 10, "room to spare")
    assertEqual(Tabs.FitPadding(0, 190, 5), 10, "not laid out yet")
    assertEqual(Tabs.FitPadding(nil, 190, 5), 10, "no width")
end)

test("tabs share a narrow row, and never go below the least padding", function()
    local Tabs = FreshTabs()
    local pad = Tabs.FitPadding(272, 190, 5)
    assertEqual(pad, 7, "squeezed")
    assertEqual(190 + 5 * 2 * pad + 4 * 2 <= 272, true, "the tabs fit the row")
    assertEqual(Tabs.FitPadding(150, 190, 5), 2, "the least padding")
end)

test("a lyrics pane takes its right click and Follow place from its options", function()
    local Lyrics = FreshLyrics()
    local default = function() end
    local custom = function() end
    assertEqual(Lyrics.RightClickAction(nil, default), default, "no options: the default")
    assertEqual(Lyrics.RightClickAction({}, default), default, "empty options: the default")
    assertEqual(Lyrics.RightClickAction({ onRightClick = custom }, default), custom, "a function replaces it")
    assertEqual(Lyrics.RightClickAction({ onRightClick = false }, default), nil, "false does nothing")
    local anchor = {}
    assertEqual(Lyrics.FollowAnchor(nil), nil, "no options: under the window")
    assertEqual(Lyrics.FollowAnchor({}), nil, "empty options: under the window")
    assertEqual(Lyrics.FollowAnchor({ followAnchor = anchor }), anchor, "inside the given frame")
end)

test("a large lyrics pane shows more lines in bigger text from the same theme sizes", function()
    local Lyrics = FreshLyrics()
    local theme = { fontSizeTitle = 15, fontSizeBody = 12, fontSizeSmall = 10 }
    assertEqual(Lyrics.SlotCount(nil), 5, "the player window's pane")
    assertEqual(Lyrics.SlotCount({}), 5)
    assertEqual(Lyrics.SlotCount({ large = true }), 11)
    assertEqual(Lyrics.SlotCount({ large = true }) % 2, 1, "odd: as many lines above the current one as below")
    local current, other, height, padding = Lyrics.Sizes(nil, theme)
    assertEqual(current, 12); assertEqual(other, 10); assertEqual(height, 18); assertEqual(padding, 6)
    current, other, height, padding = Lyrics.Sizes({ large = true }, theme)
    assertEqual(current, 18); assertEqual(other, 14); assertEqual(height, 26); assertEqual(padding, 12)
    current = Lyrics.Sizes({ large = true }, { fontSizeTitle = 20, fontSizeBody = 14, fontSizeSmall = 11 })
    assertEqual(current, 23, "it follows the theme's sizes")
end)

test("detail rows carry their song's picture file, cell and the room for it", function()
    local List = FreshList()
    local view = { mode = "detail", total = 3, loading = false, failed = false, name = "X", songArt = true, rows = {
        { title = "T1", artist = "A1", duration = 100, art = 4, cell = 7 },
        { title = "T2", artist = "A2", duration = 200, art = 0, cell = 0 },
        { title = "T3", artist = "A3", duration = 300 },
    } }
    local out = List.BuildLibraryRows(view, P)
    assertEqual(out[1].art, 4)
    assertEqual(out[1].cell, 7)
    assertEqual(out[1].room, true)
    assertEqual(out[2].art, 0, "answered with no picture")
    assertEqual(out[2].room, true, "the room is kept")
    assertEqual(out[3].art, nil, "not answered yet")
    assertEqual(out[3].room, true, "the room is kept while waiting")
end)

test("a list without pictures gives plain song rows", function()
    local List = FreshList()
    local rows = { { title = "T1", artist = "A1", duration = 100 }, { title = "T2", artist = "A2", duration = 200 } }
    for _, songArt in ipairs({ false, "nil" }) do
        local view = { mode = "detail", total = 2, loading = false, failed = false, name = "X", rows = rows }
        if songArt ~= "nil" then view.songArt = songArt end
        local out = List.BuildLibraryRows(view, P)
        assertEqual(#out, 2)
        for i = 1, 2 do
            assertEqual(out[i].room, false, "no room")
            assertEqual(out[i].art, nil)
            assertEqual(out[i].cell, nil)
            assertEqual(out[i].title, rows[i].title)
            assertEqual(out[i].track, i - 1)
            assertEqual(out[i].duration, rows[i].duration)
        end
    end
end)

local function SongsOf(count)
    local rows = {}
    for i = 1, count do rows[i] = { title = "T" .. i, artist = "A", duration = 60 } end
    return rows
end

local function FoldOf(rows, from, to, file)
    local out = {}
    for i = 1, #rows do out[i] = rows[i] end
    for i = from, to do
        local copy = {}
        for k, v in pairs(rows[i]) do copy[k] = v end
        copy.art, copy.cell = file, i % 16
        out[i] = copy
    end
    return out
end

local function Detail(rows, songArt)
    return { mode = "detail", rows = rows, total = #rows, loading = false, failed = false, songArt = songArt }
end

test("UpdateDisplay builds once and patches a fold of pictures in place", function()
    local List = FreshList()
    local built = 0
    local function build(view) built = built + 1 return List.BuildLibraryRows(view, P) end
    local c = {}
    local rows = SongsOf(5000)
    local first = List.UpdateDisplay(c, Detail(rows, true), true, "k", build)
    assertEqual(built, 1)
    local row = first[250]
    local second, changed = List.UpdateDisplay(c, Detail(FoldOf(rows, 250, 279, 4), true), true, "k", build)
    assertEqual(built, 1, "nothing built again")
    assertEqual(rawequal(first, second), true, "the same display table")
    assertEqual(List.ShouldRebuild(first, second, false), false, "so the pane keeps its provider")
    assertEqual(rawequal(second[250], row), true, "the same display row")
    assertEqual(row.art, 4)
    assertEqual(row.cell, 250 % 16)
    local n = 0
    for index in pairs(changed) do
        n = n + 1
        assertEqual(index >= 250 and index <= 279, true)
    end
    assertEqual(n, 30)
end)

test("UpdateDisplay visits only the rows a fold names, when it knows them", function()
    local ns = { Link = { SongCovers = {} } }
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Panes/List.lua"))("WoWify", ns)
    local List = ns.Panes.List
    local rows = SongsOf(100)
    local folded = FoldOf(rows, 40, 41, 4)
    -- row 7 is another song in the new rows but is not named: a walk of every row
    -- would find it and give up (the rows are built again), a walk of the named
    -- rows would not
    folded[7] = { title = "other", artist = "A", duration = 60 }
    local c = {}
    local function build(view) return List.BuildLibraryRows(view, P) end
    local first = List.UpdateDisplay(c, Detail(rows, true), true, "k", build)
    ns.Link.SongCovers.ChangedRows = function(now, from)
        if now == folded and from == rows then return { 40, 41 } end
        return nil
    end
    local second, changed = List.UpdateDisplay(c, Detail(folded, true), true, "k", build)
    assertEqual(rawequal(first, second), true, "patched in place")
    assertEqual(changed[40] and changed[41] and true, true, "the named rows")
    assertEqual(first[40].art, 4)
end)

test("UpdateDisplay rebuilds when the room flips, the length, the mode, the key or a song changes", function()
    local List = FreshList()
    local built = 0
    local function build(view) built = built + 1 return List.BuildLibraryRows(view, P) end
    local c = {}
    local rows = SongsOf(10)
    List.UpdateDisplay(c, Detail(rows, false), true, "k", build)
    List.UpdateDisplay(c, Detail(rows, true), true, "k", build)
    assertEqual(built, 2, "songArt flipped with the same rows")
    List.UpdateDisplay(c, Detail(FoldOf(rows, 1, 3, 2), true), true, "k", build)
    assertEqual(built, 2, "a fold is patched")
    List.UpdateDisplay(c, Detail(SongsOf(11), true), true, "k", build)
    assertEqual(built, 3, "another length")
    List.UpdateDisplay(c, Detail(SongsOf(11), true), false, "k", build)
    assertEqual(built, 4, "something else of the view changed")
    List.UpdateDisplay(c, Detail(SongsOf(11), true), true, "other", build)
    assertEqual(built, 5, "another list of the same length")
    local changedSong = SongsOf(11)
    changedSong[3] = { title = "Else", artist = "A", duration = 60 }
    local out = List.UpdateDisplay(c, Detail(changedSong, true), true, "other", build)
    assertEqual(built, 6, "a song that is not the same song")
    assertEqual(out[3].title, "Else")
end)

test("RebindChanged re-binds exactly the visible rows that changed", function()
    local List = FreshList()
    local frames = {}
    for i = 95, 104 do
        local index = i
        frames[#frames + 1] = { GetElementData = function() return { data = { n = index }, index = index } end }
    end
    local scrollBox = {}
    function scrollBox:ForEachFrame(fn) for _, f in ipairs(frames) do fn(f) end end
    local bound = {}
    local ok = List.RebindChanged(scrollBox, { [100] = true, [101] = true, [300] = true },
        function(_, data, index) bound[#bound + 1] = index .. ":" .. data.n end)
    assertEqual(ok, true)
    assertEqual(table.concat(bound, ","), "100:100,101:101", "the visible changed rows, not the one off screen")
    assertEqual(List.RebindChanged({}, { [1] = true }, function() end), false, "no way to walk the rows")
end)

test("RebindChanged asks for a rebuild instead of erroring when a frame cannot give its element", function()
    local List = FreshList()
    local scrollBox = {}
    function scrollBox:ForEachFrame(fn) fn({}) end
    local ok, result = pcall(List.RebindChanged, scrollBox, { [1] = true }, function() end)
    assertEqual(ok, true, "no error")
    assertEqual(result, false, "the caller rebuilds")
end)

test("LoadedRowsUpTo reads no rows for a list it has counted before", function()
    local List = FreshList()
    local reads = 0
    local display = {}
    for i = 1, 3000 do
        display[i] = setmetatable({}, { __index = function(_, key)
            reads = reads + 1
            if key == "type" then return "track" end
        end })
    end
    display[3001] = { type = "loading" }
    assertEqual(List.LoadedRowsUpTo(display, 2000), 2000)
    reads = 0
    assertEqual(List.LoadedRowsUpTo(display, 2500), 2500)
    assertEqual(List.LoadedRowsUpTo(display, 99999), 3000, "the status row is not a song")
    assertEqual(List.LoadedRowsUpTo(display, 0), 0)
    assertEqual(reads <= 2, true, "no scan the second time")
end)
