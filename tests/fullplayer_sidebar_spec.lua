-- tests/fullplayer_sidebar_spec.lua -- spec for the full player's sidebar: the pure
-- model and repaint rule, then the wiring against fake frames, list and window.
-- Nothing here draws anything: layout and look are checked in game.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local ROOT = WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/"

local P = { ROW_RECENT = 0, ROW_PLAYLIST = 1, ROW_LIKED = 2, ROW_ALBUM = 3, COVER_SHEET_SIDE = 4 }

local function Index(loading)
    return { rows = {
        { kind = P.ROW_LIKED, name = "Liked Songs", sub = "Playlist" },
        { kind = P.ROW_PLAYLIST, name = "Mix", sub = "Playlist - me", art = 2 },
        { kind = P.ROW_ALBUM, name = "Abbey Road", sub = "Album - Beatles", art = 3 },
    }, total = 3, loading = loading or false, failed = false }
end

local ROW_PAD, COVER = 8, 48 -- as in Sidebar.lua

-- A frame that remembers what the sidebar asks of it. Like the client, a font string
-- refuses text until a font was set. Unknown methods return the frame.
local function NewFrame(kind, parent)
    local f = { kind = kind, parent = parent, scripts = {}, shown = true, text = "", children = {},
        pointList = {}, refreshes = 0 }
    if parent and parent.children then parent.children[#parent.children + 1] = f end
    function f:SetScript(name, fn) self.scripts[name] = fn end
    function f:SetShown(v) self.shown = v and true or false end
    function f:Show() self.shown = true end
    function f:Hide() self.shown = false end
    function f:GetWidth() return self.width or 100 end
    function f:GetHeight() return self.height or 300 end
    function f:SetSize(w, h) self.width, self.height = w, h end
    function f:SetFont() self.hasFont = true end
    function f:SetText(t)
        if kind == "FontString" and not self.hasFont then error("Font not set", 2) end
        self.text = t
    end
    function f:GetText() return self.text end
    function f:GetStringWidth() return 40 end
    function f:CreateTexture() return NewFrame("Texture", self) end
    function f:CreateFontString() return NewFrame("FontString", self) end
    function f:SetPoint(...) self.pointList[#self.pointList + 1] = { ... } end
    function f:ClearAllPoints() self.pointList = {} end
    function f:SetTextColor(r, g, b) self.textColour = { r, g, b } end
    function f:SetColorTexture(r, g, b) self.colour = { r, g, b }; self.texture = nil end
    function f:SetTexture(t) self.texture = t; self.colour = nil end
    function f:SetTexCoord(...) self.coords = { ... } end
    function f:SetVertexColor(r, g, b, a) self.vertex = { r, g, b, a } end
    setmetatable(f, { __index = function(_, key)
        -- Fields are lower case (or FP...), widget methods are capitalised.
        if key:sub(1, 1):lower() == key:sub(1, 1) or key:sub(1, 2) == "FP" or key == "SetColorTexture"
            or key == "SetTextColor" then return nil end
        return function(obj) return obj end
    end })
    return f
end

local function Rig(opts)
    opts = opts or {}
    local saved = { CreateFrame = rawget(_G, "CreateFrame"), C_Timer = rawget(_G, "C_Timer") }
    local rig = { gos = {}, hovers = {}, lastVisible = {}, viewRows = {}, covers = {}, cells = {}, pokes = 0,
        timers = 0, builders = {}, painters = {}, lists = {} }
    rawset(_G, "CreateFrame", function(kind, _, parent) return NewFrame(kind, parent) end)
    rawset(_G, "C_Timer", { After = function(_, fn) rig.timers = rig.timers + 1; rig.timerFn = fn end })
    rig.state = { libraryRev = opts.rev == nil and 1 or opts.rev, library = { rows = Index().rows, total = 3 } }
    rig.view = Index(opts.loading)
    rig.db = { preloadPlaylists = opts.preload }
    local ns = {
        L = setmetatable({}, { __index = function(_, k) return k end }),
        db = { sidebarFilter = opts.filter },
        Skin = {
            Icon = function() return "icons", 0, 1, 0, 1 end,
            SetIcon = function() return true end,
            ApplyRim = function(frame, c) frame.rimColour = c end,
            RowPatch = function(button, c) button.patch = c end,
            QuietRow = function(button) button.quiet = true end,
            Mix = function(a, b, share) return { mixed = true, a = a, b = b, share = share } end,
            ApplyRound = function() end,
            Font = function(fontString) fontString.hasFont = true; return true end,
            Colours = function(theme)
                local t = theme and theme.tint or 1
                local c = { r = t, g = t, b = t, a = 1 }
                return { base = c, panelTop = c, raised = { r = 0.3, g = 0.3, b = 0.3, a = 1 }, text = c,
                    muted = { r = 0.5, g = 0.5, b = 0.5, a = 1 }, accent = c, hover = c }
            end,
        },
        pages = { Current = function() return rig.current end },
        api = {
            L = { WOWIFY_SEARCH_PLAYLISTS = "Playlists", WOWIFY_SEARCH_ALBUMS = "Albums" },
            State = { Get = function() return rig.state end },
            GetDB = function() return rig.db end,
            Themes = { Current = function() return rig.theme end },
            Browser = {
                -- What the row was given decides what comes back, so the tests see it.
                CoverPath = function(d)
                    rig.covers[#rig.covers + 1] = { kind = d.kind, art = d.art, type = d.type }
                    if d.kind == P.ROW_LIKED then return "heart", true end
                    if d.art == nil then return nil end
                    return "file" .. d.art, false
                end,
                CoverRect = function(item, cell)
                    rig.cells[#rig.cells + 1] = { item = item, cell = cell }
                    local n = cell or item
                    return n / 10, n / 10 + 0.1, 0, 0.5
                end,
                CutTooltip = function() return nil end,
            },
            Link = {
                Protocol = P,
                Session = { Poke = function() rig.pokes = rig.pokes + 1 end },
                Library = {
                    IndexView = function() return rig.view end,
                    SetIndexLastVisible = function(n) rig.lastVisible[#rig.lastVisible + 1] = n end,
                    SetViewRows = function(n) rig.viewRows[#rig.viewRows + 1] = n end,
                    Hover = function(item) rig.hovers[#rig.hovers + 1] = item == nil and "nil" or item end,
                },
            },
            Panes = { List = { Create = function(parent, o)
                local f = NewFrame("Frame", parent)
                f.opts = o
                f.ScrollBox = NewFrame("Frame", f)
                function f:Refresh() self.refreshes = self.refreshes + 1 end
                rig.list = f
                rig.lists[#rig.lists + 1] = f
                return f
            end } },
        },
        Window = {
            OnBuild = function(fn) rig.builders[#rig.builders + 1] = fn end,
            OnState = function(fn) rig.painters.state = fn end,
            OnTheme = function(fn) rig.painters.theme = fn end,
            OnLayout = function(fn) rig.painters.layout = fn end,
            Go = function(address) rig.gos[#rig.gos + 1] = address; return true end,
        },
    }
    rig.theme = { name = "t", tint = 1, buttonIcon = { r = 0.2, g = 0.4, b = 0.6, a = 1 } }
    assert(loadfile(ROOT .. "Logic/Rows.lua"))("WoWify_FullPlayer", ns)
    assert(loadfile(ROOT .. "UI/Sidebar.lua"))("WoWify_FullPlayer", ns)
    rig.ns = ns
    rig.sidebar = NewFrame("Frame")
    function rig.build(compact, region)
        rig.builders[1]({ sidebar = region or rig.sidebar }, { sidebarCompact = compact == true })
    end
    function rig.paint(changed) rig.painters.state(changed, rig.state) end
    function rig.refreshes() return rig.list.refreshes end
    function rig.restore()
        rawset(_G, "CreateFrame", saved.CreateFrame)
        rawset(_G, "C_Timer", saved.C_Timer)
    end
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
    return rig.ns.Sidebar
end

test("model: no filter shows every row, no open page", function()
    local m = Pure().Model(Index(), nil, nil, false, P)
    assertEqual(#m.rows, 3)
    assertEqual(m.filter, nil, "filter")
    assertEqual(m.openItem, nil, "open")
    assertEqual(m.compact, false)
    assertEqual(m.empty, false)
end)

test("model: a filter with a chip is kept, one without is none (and rows unfiltered)", function()
    local Model = Pure().Model
    local m = Model(Index(), "albums", nil, false, P)
    assertEqual(m.filter, "albums")
    assertEqual(#m.rows, 1)
    local playlistsOnly = { rows = { { kind = P.ROW_PLAYLIST, name = "A" } }, loading = false }
    m = Model(playlistsOnly, "albums", nil, false, P)
    assertEqual(m.filter, nil, "no album chip")
    assertEqual(#m.rows, 1, "all rows")
    assertEqual(Model(Index(), "nonsense", nil, false, P).filter, nil, "unknown filter")
end)

test("model: openItem comes from a list page only; compact is carried", function()
    local Model = Pure().Model
    assertEqual(Model(Index(), nil, { kind = "list", item = 2 }, true, P).openItem, 2)
    assertEqual(Model(Index(), nil, { kind = "list", item = 0 }, false, P).openItem, 0)
    assertEqual(Model(Index(), nil, { kind = "library" }, false, P).openItem, nil)
    assertEqual(Model(Index(), nil, { kind = "searchList", item = 2 }, false, P).openItem, nil)
    assertEqual(Model(Index(), nil, nil, true, P).compact, true)
end)

test("model: empty only when there is no row and no status row", function()
    local Model = Pure().Model
    assertEqual(Model({ rows = {}, loading = false, failed = false }, nil, nil, false, P).empty, true)
    assertEqual(Model({ rows = {}, loading = true, failed = false }, nil, nil, false, P).empty, false)
    assertEqual(Model({ rows = {}, loading = false, failed = true }, nil, nil, false, P).empty, false)
end)

test("model: a previous model of the same filter lends its rows", function()
    local Model = Pure().Model
    local first = Model(Index(), nil, nil, false, P)
    local again = Model(Index(), nil, { kind = "list", item = 1 }, false, P, first)
    assertEqual(again.rows, first.rows, "same table")
    assertEqual(again.openItem, 1)
    local other = Model(Index(), "albums", nil, false, P, first)
    assertEqual(#other.rows, 1, "filter changed, rows built again")
end)

test("repaint rule: library, libraryRev, libraryFailed, openList or everything; nothing else", function()
    local S = Pure().ShouldRepaint
    assertEqual(S(nil), true)
    assertEqual(S({ library = true }), true)
    assertEqual(S({ libraryFailed = true }), true)
    assertEqual(S({ libraryRev = true }), true)
    assertEqual(S({ openList = true }), true)
    assertEqual(S({ position = true, positionAt = true }), false)
    assertEqual(S({}), false)
end)

test("index row at: last item row, or the loaded count when a status row is in view", function()
    local At = Pure().IndexRowAt
    local rows = { { type = "item", item = 0 }, { type = "item", item = 4 }, { type = "item", item = 7 },
        { type = "loading" } }
    assertEqual(At(rows, 2, 20), 5, "second row is index row 4")
    assertEqual(At(rows, 3, 20), 8)
    assertEqual(At(rows, 4, 20), 20, "status row visible: all loaded rows")
    assertEqual(At(rows, 99, 20), 20, "past the end")
    assertEqual(At({}, 0, 5), 0, "nothing")
    assertEqual(At({ { type = "item", item = 1 } }, 1, 5), 2, "no status row")
end)

test("the callbacks are registered once at load, and a painter before the build does nothing", function()
    With(nil, function(rig)
        assertEqual(#rig.builders, 1, "builder registered by loading the file")
        assertEqual(rig.painters.state ~= nil and rig.painters.theme ~= nil and rig.painters.layout ~= nil, true)
        rig.paint(nil)
        rig.painters.theme(rig.theme)
        rig.painters.layout({ sidebarCompact = true })
        assertEqual(rig.list, nil, "no list yet")
        rig.build()
        assertEqual(rig.list ~= nil, true, "list built")
        assertEqual(#rig.builders, 1, "building registers nothing more")
    end)
end)

test("a second build makes a new widget set on the new region, and the painters act on it", function()
    With(nil, function(rig)
        local first = NewFrame("Frame")
        rig.build(false, first)
        local listA = rig.list
        rig.paint(nil)
        assertEqual(listA.refreshes, 1)
        local second = NewFrame("Frame")
        rig.build(false, second)
        local listB = rig.list
        assertEqual(listB ~= listA, true, "a new list")
        assertEqual(listB.parent.parent, second, "on the new region")
        assertEqual(#second.children, 1, "one panel")
        rig.paint(nil)
        assertEqual(listB.refreshes, 1, "the new list is painted (a full repaint after a build)")
        assertEqual(listA.refreshes, 1, "the old one is left alone")
        assertEqual(#listB.opts.getData(), 3)
        rig.painters.theme(rig.theme)
        assertEqual(listB.refreshes, 2, "theme reaches the new list")
        assertEqual(listA.refreshes, 1)
    end)
end)

test("every font string has its font before its text: heading, chips, rows, status rows", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local panel = rig.sidebar.children[1]
        local heading = panel.children[1]
        local headingText = heading.children[2]
        assertEqual(headingText.hasFont, true, "heading font")
        assertEqual(headingText.text, "FULLPLAYER_YOUR_LIBRARY", "heading text")
        assertEqual(panel.children[2].Label.hasFont, true, "chip font")
        assertEqual(panel.children[2].Label.text, "Playlists")
        -- A fresh row (as a recycled button the list has never bound) takes text at once.
        local o = rig.list.opts
        local rows = o.getData()
        o.renderRow(NewFrame("Button"), rows[2], 2)
        o.renderRow(NewFrame("Button"), { type = "loading" }, 4)
        o.renderRow(NewFrame("Button"), { type = "failed" }, 4)
    end)
end)

test("the first paint fills the list; other keys do nothing", function()
    With(nil, function(rig)
        rig.build()
        rig.paint(nil)
        assertEqual(rig.refreshes(), 1, "first paint")
        assertEqual(#rig.list.opts.getData(), 3, "rows")
        rig.paint({ position = true })
        rig.paint({ positionAt = true, title = true })
        assertEqual(rig.refreshes(), 1, "no work for other keys")
        rig.view = Index()
        rig.paint({ library = true })
        assertEqual(rig.refreshes(), 2, "a new index")
        rig.paint({ library = true })
        assertEqual(rig.refreshes(), 2, "the same index again costs nothing")
    end)
end)

test("an open list gaining songs does not repaint; another open row does, with the same rows", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local before = rig.list.opts.getData()
        rig.paint({ openList = true })
        rig.paint({ openList = true })
        assertEqual(rig.refreshes(), 1, "songs of an unchanged open row")
        rig.current = { kind = "list", item = 1 }
        rig.paint({ openList = true })
        assertEqual(rig.refreshes(), 2, "the open row moved")
        assertEqual(rig.list.opts.getData(), before, "same rows")
        rig.paint({ openList = true })
        assertEqual(rig.refreshes(), 2, "and again nothing")
        rig.view = Index()
        rig.paint({ library = true })
        assertEqual(rig.list.opts.getData() ~= before, true, "a new index builds new rows")
    end)
end)

test("a navigation repaints at most once and not at all when nothing it shows changed", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        rig.paint(nil)
        rig.paint(nil)
        assertEqual(rig.refreshes(), 1, "unchanged inputs")
        -- What Window.Go does: the models notify, then the shell repaints everything.
        rig.current = { kind = "list", item = 2 }
        rig.paint({ openList = true })
        rig.paint(nil)
        assertEqual(rig.refreshes(), 2, "once")
        rig.ns.db.sidebarFilter = "albums"
        rig.paint(nil)
        assertEqual(rig.refreshes(), 3, "the filter changed")
        rig.paint(nil)
        assertEqual(rig.refreshes(), 3)
    end)
end)

test("a failed index is repainted from libraryFailed alone, as a failed row", function()
    With({ loading = true }, function(rig)
        rig.build(); rig.paint(nil)
        local rows = rig.list.opts.getData()
        assertEqual(rows[#rows].type, "loading")
        local view = Index()
        view.rows = rig.view.rows
        view.failed = true
        rig.view = view
        rig.paint({ libraryFailed = true })
        rows = rig.list.opts.getData()
        assertEqual(rows[#rows].type, "failed")
        assertEqual(rig.refreshes(), 2)
    end)
end)

test("an empty library gives the list no rows and the empty text; an unannounced one says nothing", function()
    With(nil, function(rig)
        rig.view = { rows = {}, total = 0, loading = false, failed = false }
        rig.build(); rig.paint(nil)
        assertEqual(#rig.list.opts.getData(), 0)
        assertEqual(rig.list.opts.getEmptyText(), "FULLPLAYER_SIDEBAR_EMPTY")
    end)
    With({ rev = 0 }, function(rig)
        rig.view = { rows = {}, total = 0, loading = false, failed = false }
        rig.build(); rig.paint(nil)
        assertEqual(rig.list.opts.getEmptyText(), "", "no library announced yet")
        rig.state.libraryRev = nil
        rig.paint(nil)
        assertEqual(rig.list.opts.getEmptyText(), "", "nil revision too")
        rig.state.libraryRev = 2
        rig.paint({ libraryRev = true })
        assertEqual(rig.list.opts.getEmptyText(), "FULLPLAYER_SIDEBAR_EMPTY", "announced and empty")
    end)
end)

test("clicking a row opens its list and asks for its songs at once; a status row does nothing", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        o.onClick({ type = "item", item = 2 })
        assertEqual(rig.pokes, 1, "poked after the click")
        o.onClick({ type = "loading" })
        assertEqual(#rig.gos, 1)
        assertEqual(rig.pokes, 1, "a status row asks for nothing")
        assertEqual(rig.gos[1].kind, "list")
        assertEqual(rig.gos[1].item, 2)
        assertEqual(o.isClickable({ type = "item" }), true)
        assertEqual(o.isClickable({ type = "failed" }), false)
    end)
end)

test("the heading opens the library page", function()
    With(nil, function(rig)
        rig.build()
        local heading = rig.sidebar.children[1].children[1]
        heading.scripts.OnClick(heading)
        assertEqual(rig.gos[1].kind, "library")
    end)
end)

test("a chip sets the filter, the active chip clears it, the saved value is kept for a missing chip", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local panel = rig.sidebar.children[1]
        local playlists = panel.children[2]
        assertEqual(playlists.filter, "playlists")
        playlists.scripts.OnClick(playlists)
        assertEqual(rig.ns.db.sidebarFilter, "playlists")
        assertEqual(#rig.list.opts.getData(), 2, "filtered rows")
        assertEqual(rig.list.opts.getViewKey(), "playlists")
        playlists.scripts.OnClick(playlists)
        assertEqual(rig.ns.db.sidebarFilter, nil, "cleared")
        assertEqual(#rig.list.opts.getData(), 3)
    end)
    With({ filter = "albums" }, function(rig)
        rig.view = { rows = { { kind = P.ROW_PLAYLIST, name = "A" } }, loading = false }
        rig.build(); rig.paint(nil)
        assertEqual(rig.ns.db.sidebarFilter, "albums", "not erased")
        assertEqual(rig.list.opts.getViewKey(), "all", "treated as none")
    end)
end)

test("the last visible row feeds the index; empty and unlinked libraries do not", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        o.onLastVisible(2, o.getData())
        assertEqual(rig.lastVisible[1], 2, "second row is index row 1")
        assertEqual(rig.viewRows[1], 5, "rows the list shows at once")
        rig.state.libraryRev = 0
        o.onLastVisible(2, o.getData())
        assertEqual(#rig.lastVisible, 1, "no library")
    end)
end)

test("the sidebar reports its rows again each time the window shows it", function()
    With(nil, function(rig)
        rig.build()
        local panel = rig.sidebar.children[1]
        assertEqual(type(panel.scripts.OnShow), "function")
        panel.scripts.OnShow(panel)
        assertEqual(rig.refreshes(), 0, "nothing painted yet: the first paint reports")
        rig.paint(nil)
        local before = rig.refreshes()
        panel.scripts.OnShow(panel)
        assertEqual(rig.refreshes(), before + 1, "the list is refreshed, which reports its visible rows")
    end)
end)

test("two empty index lists are no change: the sidebar does not rebuild on every navigation", function()
    With({ rev = 0 }, function(rig)
        rig.view = { rows = {}, total = 0, loading = false, failed = false }
        rig.build(); rig.paint(nil)
        local before = rig.refreshes()
        rig.view = { rows = {}, total = 0, loading = false, failed = false } -- as IndexView hands out
        rig.paint(nil)
        rig.paint({ library = true })
        assertEqual(rig.refreshes(), before)
    end)
    With(nil, function(rig)
        rig.view = { rows = {}, total = 3, loading = true, failed = false }
        rig.build(); rig.paint(nil)
        local before = rig.refreshes()
        rig.view = { rows = Index().rows, total = 3, loading = true, failed = false }
        rig.paint({ library = true })
        assertEqual(rig.refreshes(), before + 1, "rows that arrived are a change")
    end)
end)

test("under a filter the last visible display row maps to its own index row", function()
    With({ filter = "albums" }, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local data = o.getData()
        assertEqual(#data, 1, "only the album")
        o.onLastVisible(1, data)
        assertEqual(rig.lastVisible[1], 3, "the album is index row 2 (0-based), so 3 rows are wanted")
    end)
    With({ filter = "albums", loading = true }, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local data = o.getData()
        assertEqual(data[#data].type, "loading")
        o.onLastVisible(#data, data)
        assertEqual(rig.lastVisible[1], 3, "the status row in view: everything loaded counts")
    end)
end)

test("hover reaches the library only under the preload setting", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        o.onHover({ type = "item", item = 1 })
        assertEqual(rig.hovers[1], 1)
        assertEqual(rig.timers, 1, "asks again once the pointer rested")
        o.onHover(nil)
        assertEqual(rig.hovers[2], "nil")
        rig.db.preloadPlaylists = false
        o.onHover({ type = "item", item = 2 })
        assertEqual(rig.hovers[3], "nil", "setting off: no row is named")
        assertEqual(rig.timers, 1)
    end)
end)

test("rows: the open page's row is marked; a row is given its own kind and art and cover cell", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local button = NewFrame("Button")
        local o = rig.list.opts
        local rows = o.getData()
        rig.current = { kind = "list", item = 1 }
        rig.paint({ openList = true })
        o.renderRow(button, rows[2], 2)
        assertEqual(button.patch ~= nil, true, "marked with the rounded patch")
        assertEqual(button.quiet, true, "no divider or flat hover")
        assertEqual(button.FPCover.texture, "file2", "cover of the row's own art")
        local given = rig.covers[#rig.covers]
        assertEqual(given.kind, P.ROW_PLAYLIST, "kind handed over")
        assertEqual(given.art, 2, "art handed over")
        assertEqual(given.type, "index", "as an index row")
        assertEqual(rig.cells[#rig.cells].item, 1, "the row's index picks the sheet cell")
        assertEqual(rig.cells[#rig.cells].cell, nil, "no cell of its own")
        assertEqual(button.FPCover.coords[1], 0.1, "cell of item 1")
        o.renderRow(button, rows[1], 1)
        assertEqual(button.patch, nil, "not marked")
        assertEqual(button.FPName.shown, true, "wide shows the name")
    end)
end)

test("sidebar: a library row with a cell draws that cell", function()
    With(nil, function(rig)
        rig.view.rows[2].cell = 7
        rig.build(); rig.paint(nil)
        local button = NewFrame("Button")
        local rows = rig.list.opts.getData()
        rig.list.opts.renderRow(button, rows[2], 2)
        assertEqual(rig.cells[#rig.cells].item, 1, "row asked with its index")
        assertEqual(rig.cells[#rig.cells].cell, 7, "and its cell")
        assertEqual(button.FPCover.coords[1], 0.7, "the placed cell")
        -- recycled onto a row without one: no stale cell
        rig.list.opts.renderRow(button, rows[3], 3)
        assertEqual(rig.cells[#rig.cells].cell, nil, "a row without a cell")
    end)
end)

test("rows: no divider; a hovered row and the open row have the rounded patch, a status row has none", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local rows = o.getData()
        local button = NewFrame("Button")
        o.renderRow(button, rows[1], 1)
        assertEqual(button.quiet, true, "quiet")
        assertEqual(button.patch, nil, "not hovered, not open")
        local over = NewFrame("Button")
        over.IsMouseOver = function() return true end
        o.renderRow(over, rows[1], 1)
        assertEqual(over.patch ~= nil, true, "hovered")
        o.renderRow(button, { type = "loading" }, 9)
        assertEqual(button.quiet, true, "status row is quiet too")
        assertEqual(button.patch, nil, "no patch on a status row")
    end)
end)

test("rows: the heart and a cover sit in the same centred square, so names line up", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o, rows = rig.list.opts, rig.list.opts.getData()
        local liked, mix = NewFrame("Button"), NewFrame("Button")
        o.renderRow(liked, rows[1], 1)
        o.renderRow(mix, rows[2], 2)
        local a, b = liked.FPCover.pointList[1], mix.FPCover.pointList[1]
        assertEqual(a[1], "CENTER")
        assertEqual(a[3], "LEFT")
        assertEqual(a[4], ROW_PAD + COVER / 2, "centre of the cover square")
        assertEqual(b[1] .. b[3] .. b[4], a[1] .. a[3] .. a[4], "the same anchor")
        assertEqual(liked.FPName.pointList[1][4], mix.FPName.pointList[1][4], "names line up")
        assertEqual(liked.FPCover.width < mix.FPCover.width, true, "the heart is smaller inside the square")
        assertEqual(mix.FPCover.width, COVER)
    end)
end)

test("rows: a recycled row switches between a heart, a sheet cell and no art cleanly", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o, rows = rig.list.opts, rig.list.opts.getData()
        local button = NewFrame("Button")
        o.renderRow(button, rows[2], 2)
        assertEqual(button.FPCover.coords[1], 0.1, "a sheet cell")
        assertEqual(button.FPCover.width, COVER)
        o.renderRow(button, rows[1], 1)
        assertEqual(button.FPCover.texture, "heart")
        assertEqual(button.FPCover.coords[1] .. button.FPCover.coords[2], "01", "whole texture again")
        assertEqual(button.FPCover.vertex[1], 0.2, "tinted with the theme's icon colour")
        assertEqual(button.FPCover.width < COVER, true)
        o.renderRow(button, { type = "item", item = 5, kind = P.ROW_PLAYLIST, name = "No art", sub = "" }, 3)
        assertEqual(button.FPCover.shown, true, "a placeholder tile, not an empty gap")
        assertEqual(button.FPCover.texture, nil)
        assertEqual(button.FPCover.colour ~= nil, true)
        assertEqual(button.FPCover.width, COVER)
        o.renderRow(button, rows[3], 3)
        assertEqual(button.FPCover.texture, "file3", "a cover after a placeholder")
        assertEqual(button.FPCover.colour, nil)
        assertEqual(button.FPCover.vertex[1], 1, "tint reset")
        assertEqual(button.FPCover.coords[1], 0.2, "cell of item 2")
    end)
end)

test("rows: compact hides the text, centres the cover, and a status row shows no words", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o, rows = rig.list.opts, rig.list.opts.getData()
        local button = NewFrame("Button")
        local before = rig.refreshes()
        rig.painters.layout({ sidebarCompact = true })
        assertEqual(rig.refreshes(), before + 1, "the rows are drawn again")
        o.renderRow(button, rows[1], 1)
        assertEqual(button.FPName.shown, false, "compact hides the name")
        assertEqual(button.FPSub.shown, false, "and the sub")
        assertEqual(button.tooltipText, "Liked Songs\nPlaylist", "tooltip names both")
        local p = button.FPCover.pointList[1]
        assertEqual(p[1] .. p[3] .. p[4], "CENTERCENTER0", "centred in the row")
        o.renderRow(button, { type = "loading" }, 4)
        assertEqual(button.FPName.shown, false, "no truncated words")
        assertEqual(button.tooltipText, "FULLPLAYER_SIDEBAR_LOADING", "the tooltip says it")
        assertEqual(button.FPCover.shown, false)
        o.renderRow(button, { type = "item", item = 5, kind = P.ROW_PLAYLIST, name = "No art", sub = "" }, 3)
        assertEqual(button.FPCover.shown, true, "a row without art has the same tile")
        assertEqual(button.FPCover.colour ~= nil, true)
        assertEqual(rig.list.opts.getEmptyText(), "", "no words in an empty compact list")
    end)
end)

test("compact to wide and back moves the anchors and repaints once each way", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o, rows = rig.list.opts, rig.list.opts.getData()
        local button = NewFrame("Button")
        o.renderRow(button, rows[2], 2)
        assertEqual(button.FPCover.pointList[1][3], "LEFT", "wide")
        assertEqual(button.FPName.shown, true)
        rig.painters.layout({ sidebarCompact = true })
        rig.painters.layout({ sidebarCompact = true })
        assertEqual(rig.refreshes(), 2, "one repaint for the change")
        o.renderRow(button, rows[2], 2)
        assertEqual(button.FPCover.pointList[1][3], "CENTER", "compact")
        assertEqual(#button.FPName.pointList, 0, "text anchors cleared")
        rig.painters.layout({ sidebarCompact = false })
        assertEqual(rig.refreshes(), 3)
        o.renderRow(button, rows[2], 2)
        assertEqual(button.FPCover.pointList[1][3], "LEFT", "wide again")
        assertEqual(#button.FPName.pointList, 2)
        assertEqual(button.FPName.shown, true)
    end)
end)

test("a theme change re-colours rows drawn afterwards and repaints the list", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o, rows = rig.list.opts, rig.list.opts.getData()
        local button = NewFrame("Button")
        o.renderRow(button, rows[2], 2)
        assertEqual(button.FPName.textColour[1], 1)
        rig.theme = { name = "dark", tint = 0.25 }
        local before = rig.refreshes()
        rig.painters.theme(rig.theme)
        assertEqual(rig.refreshes(), before + 1, "the visible rows are bound again")
        o.renderRow(button, rows[2], 2)
        assertEqual(button.FPName.textColour[1], 0.25, "new theme colour")
        o.renderRow(button, { type = "failed" }, 4)
        assertEqual(button.FPName.textColour[1], 0.5, "status rows use the muted colour")
    end)
end)

test("rows: loading and failed rows show their text", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local button = NewFrame("Button")
        rig.list.opts.renderRow(button, { type = "loading" }, 1)
        assertEqual(button.FPName.text, "FULLPLAYER_SIDEBAR_LOADING")
        assertEqual(button.FPName.shown, true)
        rig.list.opts.renderRow(button, { type = "failed" }, 1)
        assertEqual(button.FPName.text, "FULLPLAYER_FAILED")
        assertEqual(button.FPCover.shown, false)
    end)
end)
