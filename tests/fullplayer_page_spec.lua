-- tests/fullplayer_page_spec.lua -- spec for the full player's page host: the pure state
-- rule, then the host against fake frames, window, page logic and registered pages.
-- Nothing here draws anything: layout and look are checked in game.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local PATH = WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/UI/Page.lua"

-- Every widget call the host makes is counted, to show that an unchanged state costs none.
local calls = 0

-- Like the client, a font string refuses text until a font was set.
local function NewFrame(kind, parent)
    local f = { kind = kind, parent = parent, scripts = {}, shown = true, text = "", children = {}, points = 0 }
    if parent and parent.children then parent.children[#parent.children + 1] = f end
    function f:SetScript(name, fn) self.scripts[name] = fn end
    function f:SetShown(v) calls = calls + 1; self.shown = v and true or false end
    function f:Show() calls = calls + 1; self.shown = true end
    function f:Hide()
        calls = calls + 1
        self.shown = false
        if self.scripts.OnHide then self.scripts.OnHide(self) end
    end
    function f:IsShown() return self.shown end
    function f:SetFont() self.hasFont = true end
    function f:SetText(t)
        calls = calls + 1
        if kind == "FontString" and not self.hasFont then error("Font not set", 2) end
        self.text = t
    end
    function f:GetStringWidth() return 50 end
    function f:CreateFontString() return NewFrame("FontString", self) end
    function f:GetFrameLevel() return 1 end
    function f:SetPoint() calls = calls + 1 end
    function f:ClearAllPoints() calls = calls + 1 end
    setmetatable(f, { __index = function()
        return function(obj) calls = calls + 1; return obj end
    end })
    return f
end

local function Rig()
    local saved = { CreateFrame = rawget(_G, "CreateFrame") }
    local rig = { gos = {}, builders = {}, painters = {}, log = {}, indexLast = {}, viewRows = {},
        current = { kind = "library" } }
    rawset(_G, "CreateFrame", function(kind, _, parent) return NewFrame(kind, parent) end)
    rig.state = { libraryRev = 1 }
    rig.view = { rows = { { name = "a" } }, loading = false, failed = false }
    local ns = {
        L = setmetatable({}, { __index = function(_, k) return k end }),
        Skin = {
            Font = function(fs) fs.hasFont = true; return true end,
            ApplyRim = function(frame, c) frame.rimColour = c end,
            RowPatch = function(button, c) button.patch = c end,
            QuietRow = function(button) button.quiet = true end,
            Mix = function(a, b, share) return { mixed = true, a = a, b = b, share = share } end,
            ApplyRound = function() end,
            Colours = function()
                local c = { r = 1, g = 1, b = 1, a = 1 }
                return { base = c, panelTop = c, raised = c, text = c, muted = c, accent = c, hover = c }
            end,
        },
        pages = {
            Current = function() return rig.current end,
            Problem = function() return rig.problem end,
            Held = function() return rig.held end,
        },
        api = {
            State = { Get = function() return rig.state end },
            Link = { Library = {
                SetIndexLastVisible = function(n) rig.indexLast[#rig.indexLast + 1] = n end,
                SetViewRows = function(n) rig.viewRows[#rig.viewRows + 1] = n end,
            } },
        },
        Window = {
            GAP = 8,
            OnBuild = function(fn) rig.builders[#rig.builders + 1] = fn end,
            OnState = function(fn) rig.painters.state = fn end,
            OnTheme = function(fn) rig.painters.theme = fn end,
            OnLayout = function(fn) rig.painters.layout = fn end,
            Go = function(address, o) rig.gos[#rig.gos + 1] = address; rig.goOpts = o; return true end,
        },
    }
    assert(loadfile(PATH))("WoWify_FullPlayer", ns)
    rig.ns = ns
    rig.Page = ns.Page

    -- A page that records what the host asks of it.
    function rig.register(kind, keys)
        local page = { name = kind, built = 0, shows = 0, hides = 0, paints = 0, keys = keys }
        page.Keys = keys
        function page.Build(parent) page.built = page.built + 1; page.parent = parent end
        function page.Show(address, layout)
            page.shows = page.shows + 1; page.address = address; page.layout = layout
        end
        function page.Hide() page.hides = page.hides + 1 end
        function page.View() return rig.view end
        function page.Paint(changed, _, _, status, source)
            page.paints = page.paints + 1
            page.status, page.source, page.changed = status, source, changed
        end
        function page.Theme() page.themed = true; page.themes = (page.themes or 0) + 1 end
        function page.Layout() page.laid = true; page.lays = (page.lays or 0) + 1 end
        function page.Body() return 40 end
        ns.Page.Register(kind, page)
        return page
    end

    function rig.build()
        local region = NewFrame("Frame")
        rig.region = region
        rig.builders[1]({ page = region }, { columns = 3 })
        rig.panel = region.children[1]
        rig.overlay = rig.panel.children[1]
        rig.stateText = rig.overlay.children[1]
        rig.retry = rig.overlay.children[2]
        return region
    end
    function rig.paint(changed) rig.painters.state(changed, rig.state) end
    function rig.restore() rawset(_G, "CreateFrame", saved.CreateFrame) end
    return rig
end

local function With(opts, fn)
    local rig = Rig()
    local ok, err = pcall(fn, rig)
    rig.restore()
    if not ok then error(err, 0) end
end

local function Pure()
    local rig = Rig()
    rig.restore()
    return rig.Page
end

local ROWS = { { 1 } }

test("status: a problem wins over everything", function()
    local S = Pure().Status
    assertEqual(S("gone", { rows = ROWS }, {}), "problem")
    assertEqual(S("gone", { rows = {}, loading = true }, nil), "problem")
end)

test("status: live rows, then held rows, then loading, then empty", function()
    local S = Pure().Status
    assertEqual(S(nil, { rows = ROWS, loading = true }, {}), "rows", "live rows beat held rows")
    assertEqual(S(nil, { rows = {}, loading = true }, {}), "held", "held stands in for no rows")
    assertEqual(S(nil, { rows = {}, loading = true }, nil), "loading")
    assertEqual(S(nil, { rows = {}, loading = false }, nil), "empty")
    assertEqual(S(nil, { rows = ROWS, loading = false }, nil), "rows")
end)

test("status: a failed model with nothing to show is a problem, one with rows still shows them", function()
    local S = Pure().Status
    assertEqual(S(nil, { rows = {}, failed = true }, nil), "problem")
    assertEqual(S(nil, { rows = ROWS, failed = true }, nil), "rows")
    assertEqual(S(nil, nil, nil), "empty", "no view at all")
end)

test("same address: kind, row and query decide; descriptive fields do not", function()
    local Same = Pure().SameAddress
    assertEqual(Same({ kind = "list", item = 1, name = "a" }, { kind = "list", item = 1, name = "b" }), true)
    assertEqual(Same({ kind = "list", item = 1 }, { kind = "list", item = 2 }), false)
    assertEqual(Same({ kind = "search", query = "x" }, { kind = "search", query = "y" }), false)
    assertEqual(Same({ kind = "library" }, { kind = "list", item = 0 }), false)
    assertEqual(Same(nil, { kind = "library" }), false)
end)

test("the index report passes on the largest row any source shows", function()
    With(nil, function(rig)
        local R = rig.Page.ReportIndexVisible
        assertEqual(R("sidebar", 8), 8)
        assertEqual(R("grid", 5), 8, "the grid does not lower the sidebar's")
        assertEqual(R("grid", 12), 12)
        assertEqual(R("sidebar", 0), 12, "a hidden sidebar reports nothing")
        assertEqual(R("grid", 0), 0)
        assertEqual(rig.indexLast[#rig.indexLast], 0)
        assertEqual(R("grid", nil), 0, "no number counts as nothing")
    end)
end)

test("nothing is built before the build; the build registers once, at load", function()
    With(nil, function(rig)
        assertEqual(#rig.builders, 1)
        local page = rig.register("library")
        rig.paint(nil) -- before the build: nothing happens
        assertEqual(page.built, 0)
        rig.build()
        assertEqual(page.built, 0, "a page is built when first shown")
    end)
end)

test("the first paint shows the page of the address, built inside the host's panel", function()
    With(nil, function(rig)
        local library = rig.register("library")
        rig.build(); rig.paint(nil)
        assertEqual(library.built, 1)
        assertEqual(library.shows, 1)
        assertEqual(library.parent.parent, rig.panel, "built in the panel")
        assertEqual(library.paints, 1)
        assertEqual(library.status, "rows")
        assertEqual(library.address.kind, "library")
        assertEqual(rig.overlay.shown, false, "rows: no state drawn")
    end)
end)

test("a kind change hides the old page and shows the new one; coming back does not build again", function()
    With(nil, function(rig)
        local library, list = rig.register("library"), rig.register("list")
        rig.build(); rig.paint(nil)
        rig.current = { kind = "list", item = 2 }
        rig.paint(nil)
        assertEqual(library.hides, 1)
        assertEqual(list.built, 1)
        assertEqual(list.shows, 1)
        rig.current = { kind = "library" }
        rig.paint(nil)
        assertEqual(list.hides, 1)
        assertEqual(library.built, 1, "kept")
        assertEqual(library.shows, 2)
    end)
end)

test("another address of the same kind is told to the page, not rebuilt or hidden", function()
    With(nil, function(rig)
        local list = rig.register("list")
        rig.current = { kind = "list", item = 1 }
        rig.build(); rig.paint(nil)
        rig.current = { kind = "list", item = 4 }
        rig.paint(nil)
        assertEqual(list.built, 1)
        assertEqual(list.hides, 0)
        assertEqual(list.shows, 2)
        assertEqual(list.address.item, 4)
        rig.current = { kind = "list", item = 4, name = "same row, new table" }
        rig.paint(nil)
        assertEqual(list.shows, 2, "the same page is not shown again")
        assertEqual(list.paints, 3)
    end)
end)

test("a kind with no page shows the loading state, never an error", function()
    With(nil, function(rig)
        local library = rig.register("library")
        rig.build(); rig.paint(nil)
        rig.current = { kind = "search", query = "x" }
        rig.paint(nil)
        assertEqual(library.hides, 1)
        assertEqual(rig.overlay.shown, true)
        assertEqual(rig.stateText.text, "FULLPLAYER_PAGE_LOADING")
        assertEqual(rig.retry.shown, false, "no retry on a plain wait")
        rig.current = { kind = "library" }
        rig.paint(nil)
        assertEqual(rig.overlay.shown, false)
    end)
end)

test("loading, empty and held states", function()
    With(nil, function(rig)
        local list = rig.register("list")
        rig.current = { kind = "list", item = 0 }
        rig.view = { rows = {}, loading = true, failed = false }
        rig.build(); rig.paint(nil)
        assertEqual(list.status, "loading")
        assertEqual(rig.stateText.text, "FULLPLAYER_PAGE_LOADING")
        assertEqual(rig.overlay.shown, true)
        rig.held = { rows = { { title = "held" } } }
        rig.paint({ openList = true })
        assertEqual(list.status, "held")
        assertEqual(list.source.rows, rig.held.rows, "the held rows are drawn")
        assertEqual(list.source.loading, true, "with the quiet loading line")
        assertEqual(rig.overlay.shown, false)
        rig.held = nil
        rig.view = { rows = {}, loading = false, failed = false }
        rig.paint({ openList = true })
        assertEqual(list.status, "empty")
        assertEqual(rig.stateText.text, "FULLPLAYER_PAGE_EMPTY_LIST")
        rig.current = { kind = "library" }
        rig.register("library")
        rig.paint(nil)
        assertEqual(rig.stateText.text, "FULLPLAYER_PAGE_EMPTY_LIBRARY")
    end)
end)

test("a problem shows its text and a Try again that opens the current address again", function()
    With(nil, function(rig)
        local list = rig.register("list")
        rig.current = { kind = "list", item = 3 }
        rig.problem = "This page is no longer there"
        rig.build(); rig.paint(nil)
        assertEqual(list.status, "problem")
        assertEqual(rig.stateText.text, "This page is no longer there")
        assertEqual(rig.retry.shown, true)
        rig.retry.scripts.OnClick(rig.retry)
        assertEqual(#rig.gos, 1)
        assertEqual(rig.gos[1], rig.current, "the current address")
        assertEqual(rig.goOpts and rig.goOpts.retry, true, "as a retry")
        -- A failed model without a stated problem still says so and offers the retry.
        rig.problem = nil
        rig.view = { rows = {}, loading = false, failed = true }
        rig.paint({ openList = true })
        assertEqual(rig.stateText.text, "FULLPLAYER_FAILED")
        assertEqual(rig.retry.shown, true)
    end)
end)

test("a position tick costs the host nothing; a library or open list change repaints", function()
    With(nil, function(rig)
        local list = rig.register("list", { "title", "artist" })
        rig.current = { kind = "list", item = 0 }
        rig.build(); rig.paint(nil)
        local before, paints = calls, list.paints
        rig.paint({ position = true, positionAt = true })
        assertEqual(calls, before, "no widget call")
        assertEqual(list.paints, paints, "page not painted")
        rig.paint({ title = true })
        assertEqual(list.paints, paints + 1, "a key the page named")
        rig.paint({ openList = true })
        assertEqual(list.paints, paints + 2)
        rig.paint({ library = true })
        assertEqual(list.paints, paints + 3)
    end)
end)

test("hiding the window lets the page go; showing it again shows the page again", function()
    With(nil, function(rig)
        local library = rig.register("library")
        rig.build(); rig.paint(nil)
        rig.panel.scripts.OnHide(rig.panel)
        assertEqual(library.hides, 1)
        rig.paint(nil)
        assertEqual(library.shows, 2)
        assertEqual(library.built, 1)
    end)
end)

test("hiding the window clears every report and tells the library once, 0 for both", function()
    With(nil, function(rig)
        local library = rig.register("library")
        rig.build(); rig.paint(nil)
        rig.Page.ReportIndexVisible("sidebar", 8)
        rig.Page.ReportIndexVisible("grid", 5)
        rig.Page.ReportViewRows("sidebar", 12)
        rig.Page.ReportViewRows("list", 9)
        local indexCalls, rowCalls = #rig.indexLast, #rig.viewRows
        rig.panel.scripts.OnHide(rig.panel)
        assertEqual(library.hides, 1)
        assertEqual(#rig.indexLast, indexCalls + 1, "one call")
        assertEqual(rig.indexLast[#rig.indexLast], 0)
        assertEqual(#rig.viewRows, rowCalls + 1, "one call")
        assertEqual(rig.viewRows[#rig.viewRows], 0)
        -- Nothing of the closed window is remembered: the next report stands alone.
        assertEqual(rig.Page.ReportIndexVisible("grid", 3), 3)
        assertEqual(rig.Page.ReportViewRows("list", 4), 4)
    end)
end)

test("a build forgets what was reported and tells the library 0", function()
    With(nil, function(rig)
        rig.register("library")
        rig.build()
        rig.Page.ReportIndexVisible("sidebar", 8)
        rig.Page.ReportViewRows("sidebar", 12)
        rig.build()
        assertEqual(rig.indexLast[#rig.indexLast], 0)
        assertEqual(rig.viewRows[#rig.viewRows], 0)
        assertEqual(rig.Page.ReportIndexVisible("grid", 2), 2, "the old sidebar report is gone")
    end)
end)

test("two addresses that differ in the artist they sit under are different pages", function()
    local Same = Pure().SameAddress
    local base = { kind = "searchList", query = "q", item = 2, artist = "A" }
    assertEqual(Same(base, { kind = "searchList", query = "q", item = 2, artist = "B" }), false)
    assertEqual(Same({ kind = "artist", query = "q", item = 1, name = "R" },
        { kind = "artist", query = "q", item = 1, name = "R", fromArtist = "A" }), false)
    assertEqual(Same(base, { kind = "searchList", query = "q", item = 2, artist = "A", name = "x" }), true)
end)

test("theme and layout reach only the page on show; a page shown later is styled then", function()
    With(nil, function(rig)
        local library, list = rig.register("library"), rig.register("list")
        rig.build(); rig.paint(nil)
        rig.painters.theme({ name = "t" })
        rig.painters.layout({ columns = 4 })
        assertEqual(library.themes, 1, "styled on the theme change")
        assertEqual(library.lays, 1)
        assertEqual(list.themed, nil, "not built yet")
        rig.current = { kind = "list", item = 1 }
        rig.paint(nil)
        assertEqual(list.themes, 1, "styled when first built")
        assertEqual(list.layout.columns, 4, "shown with the layout of now")
        -- Both change while the library page is hidden: it is left alone, then catches up on show.
        rig.painters.theme({ name = "u" })
        rig.painters.layout({ columns = 5 })
        assertEqual(library.themes, 1)
        assertEqual(library.lays, 1)
        assertEqual(list.themes, 2)
        assertEqual(list.lays, 1)
        rig.current = { kind = "library" }
        rig.paint(nil)
        assertEqual(library.themes, 2, "the stale page is styled before it shows")
        assertEqual(library.layout.columns, 5)
        rig.current = { kind = "list", item = 1 }
        rig.paint(nil)
        rig.current = { kind = "library" }
        rig.paint(nil)
        assertEqual(library.themes, 2, "not styled again when nothing changed")
    end)
end)

test("a page whose build fails leaves nothing behind: the next show builds again", function()
    With(nil, function(rig)
        local library = rig.register("library")
        local builds = 0
        function library.Build(parent)
            builds = builds + 1; library.parent = parent
            if builds == 1 then error("boom") end
        end
        rig.build()
        local ok = pcall(rig.paint, nil)
        assertEqual(ok, false, "the failure is not swallowed")
        rig.paint(nil)
        assertEqual(builds, 2, "built again")
        assertEqual(library.shows, 1)
    end)
end)

test("the view rows report passes on the largest any source shows, and a hidden source reports 0", function()
    With(nil, function(rig)
        local R = rig.Page.ReportViewRows
        assertEqual(R("sidebar", 12), 12)
        assertEqual(R("list", 9), 12, "the open list does not lower the sidebar's")
        assertEqual(R("list", 16), 16)
        assertEqual(R("list", 0), 12)
        assertEqual(rig.viewRows[#rig.viewRows], 12)
        assertEqual(R("sidebar", 0), 0)
        assertEqual(rig.viewRows[#rig.viewRows], 0, "0 lets the library use its default")
    end)
end)

test("a page may give its own empty text", function()
    With(nil, function(rig)
        local list = rig.register("list")
        list.EmptyText = function(address) return "none for " .. tostring(address.item) end
        rig.current = { kind = "list", item = 7 }
        rig.view = { rows = {}, loading = false, failed = false }
        rig.build(); rig.paint(nil)
        assertEqual(rig.stateText.text, "none for 7")
        list.EmptyText = function() return nil end
        rig.paint(nil)
        assertEqual(rig.stateText.text, "FULLPLAYER_PAGE_EMPTY_LIST", "no text of its own: the generic one")
    end)
end)

test("building twice parents everything to the new region and forgets the old pages' widgets", function()
    With(nil, function(rig)
        local library = rig.register("library")
        local first = rig.build(); rig.paint(nil)
        local firstPanel = library.parent.parent
        assertEqual(firstPanel.parent, first)
        local second = rig.build()
        assertEqual(second ~= first, true)
        assertEqual(rig.panel.parent, second, "the panel is in the new region")
        rig.paint(nil)
        assertEqual(library.built, 2, "built again for the new window")
        assertEqual(library.parent.parent, rig.panel)
        assertEqual(library.parent.parent ~= firstPanel, true)
    end)
end)

test("one page registered under two kinds is built once and told each address", function()
    With(nil, function(rig)
        local search = rig.register("search")
        rig.Page.Register("artist", search)
        rig.build()
        rig.current = { kind = "search", query = "a" }
        rig.paint(nil)
        rig.current = { kind = "artist", query = "a", item = 1, name = "X" }
        rig.paint(nil)
        assertEqual(search.built, 1, "one set of widgets for both kinds")
        assertEqual(search.shows, 2)
        assertEqual(search.hides, 0, "the page stays shown while the kind changes")
        assertEqual(search.address.kind, "artist")
        rig.painters.theme({ name = "t" })
        assertEqual(search.themed, true)
    end)
end)

local function WithTiming(fn)
    With(nil, function(rig)
        assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/Logic/Timing.lua"))("WoWify_FullPlayer", rig.ns)
        rig.ns.L.FULLPLAYER_TIMING_MS = "%.0f ms"
        rig.ns.db = {}
        rig.ns.Timing.SetOn(true)
        local now = 0
        rig.ns.Timing.SetClock(function() return now end)
        fn(rig, rig.ns.Timing, function(ms) now = ms end)
    end)
end

test("timing: the host marks the answer and names the page kind, and ends the record once a cover shows", function()
    WithTiming(function(rig, Timing, setNow)
        local page = rig.register("list")
        rig.build()
        rig.current = { kind = "list", item = 0 }
        rig.view = { rows = {}, loading = true, failed = false }
        Timing.Begin("page", nil)
        rig.paint(nil)
        assertEqual(Timing.Records()[1].label, "list", "named by the page shown")
        assertEqual(Timing.Records()[1].steps.answer, nil, "no rows yet, no answer")
        setNow(30)
        rig.view = { rows = { { name = "a" } }, loading = false, failed = false }
        local paint = page.Paint
        page.Paint = function(...)
            paint(...)
            Timing.Mark("art")
        end
        rig.paint(nil)
        assertEqual(Timing.Records()[1].steps.answer, 30, "the first paint that could draw rows")
        assertEqual(Timing.Records()[1].steps.art, 30, "the page's mark")
        setNow(50)
        Timing.Mark("rows")
        assertEqual(Timing.Records()[1].steps.rows, nil, "ended with the art: nothing more is stamped")
    end)
end)

test("timing: rows held from the cache say so", function()
    WithTiming(function(rig, Timing)
        rig.register("list")
        rig.build()
        rig.current = { kind = "list", item = 0 }
        rig.view = { rows = {}, loading = true, failed = false }
        rig.held = { rows = { { name = "a" } } }
        Timing.Begin("page", "list")
        rig.paint(nil)
        assertEqual(Timing.Records()[1].cached, true, "cached")
        assertEqual(Timing.Records()[1].steps.answer, 0, "answered at once")
    end)
end)

test("timing: off, the host records nothing", function()
    WithTiming(function(rig, Timing)
        Timing.SetOn(false)
        rig.register("library")
        rig.build()
        rig.paint(nil)
        assertEqual(#Timing.Records(), 0, "no records")
    end)
end)
