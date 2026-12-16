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

local function NewFrame(kind, parent)
    local f = { kind = kind, parent = parent, scripts = {}, shown = true, text = "", children = {}, points = 0 }
    if parent and parent.children then parent.children[#parent.children + 1] = f end
    function f:SetScript(name, fn) self.scripts[name] = fn end
    function f:SetShown(v) self.shown = v and true or false end
    function f:Show() self.shown = true end
    function f:Hide() self.shown = false end
    function f:GetWidth() return self.width or 100 end
    function f:GetHeight() return self.height or 300 end
    function f:SetSize(w, h) self.width, self.height = w, h end
    function f:SetText(t) self.text = t end
    function f:GetText() return self.text end
    function f:GetStringWidth() return 40 end
    function f:CreateTexture() return NewFrame("Texture", self) end
    function f:CreateFontString() return NewFrame("FontString", self) end
    function f:SetPoint() self.points = self.points + 1 end
    function f:SetTextColor(r, g, b) self.textColour = { r, g, b } end
    function f:SetColorTexture(r, g, b) self.colour = { r, g, b } end
    function f:SetTexture(t) self.texture = t end
    function f:SetTexCoord(...) self.coords = { ... } end
    setmetatable(f, { __index = function(_, key)
        if key == "SetColorTexture" or key == "SetTextColor" or key:sub(1, 2) == "FP"
            or key == "ownerList" then return nil end
        return function(obj) return obj end
    end })
    return f
end

local function Rig(opts)
    opts = opts or {}
    local saved = { CreateFrame = rawget(_G, "CreateFrame"), C_Timer = rawget(_G, "C_Timer") }
    local rig = { gos = {}, hovers = {}, lastVisible = {}, refreshes = 0, pokes = 0, builders = {}, painters = {} }
    rawset(_G, "CreateFrame", function(kind, _, parent) return NewFrame(kind, parent) end)
    rawset(_G, "C_Timer", { After = function(_, fn) rig.pokes = rig.pokes + 1; rig.poke = fn end })
    rig.state = { libraryRev = 1, library = { rows = Index().rows, total = 3 } }
    rig.view = Index(opts.loading)
    rig.db = { preloadPlaylists = opts.preload }
    local rowsSeen = 0
    local ns = {
        L = setmetatable({}, { __index = function(_, k) return k end }),
        db = { sidebarFilter = opts.filter },
        Skin = {
            Icon = function() return "icons", 0, 1, 0, 1 end,
            SetIcon = function() return true end,
            ApplyRound = function() end,
            Font = function() return true end,
            Colours = function()
                local c = { r = 1, g = 1, b = 1, a = 1 }
                return { base = c, panelTop = c, raised = c, text = c, muted = c, accent = c, hover = c }
            end,
        },
        pages = { Current = function() return rig.current end },
        api = {
            L = { WOWIFY_SEARCH_PLAYLISTS = "Playlists", WOWIFY_SEARCH_ALBUMS = "Albums" },
            State = { Get = function() return rig.state end },
            GetDB = function() return rig.db end,
            Themes = { Current = function() return rig.theme end },
            Browser = {
                CoverPath = function(d) return "art" .. tostring(d.art), false end,
                CoverCell = function() return 0, 1, 0, 1 end,
                CutTooltip = function() return nil end,
            },
            Link = {
                Protocol = P,
                Session = { Poke = function() end },
                Library = {
                    IndexView = function() rowsSeen = rowsSeen + 1; return rig.view end,
                    SetIndexLastVisible = function(n) rig.lastVisible[#rig.lastVisible + 1] = n end,
                    Hover = function(item) rig.hovers[#rig.hovers + 1] = item == nil and "nil" or item end,
                },
            },
            Panes = { List = { Create = function(parent, o)
                local f = NewFrame("Frame", parent)
                f.opts = o
                f.ScrollBox = NewFrame("Frame", f)
                function f:Refresh() rig.refreshes = rig.refreshes + 1 end
                rig.list = f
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
    rig.theme = { name = "t" }
    assert(loadfile(ROOT .. "Logic/Rows.lua"))("WoWify_FullPlayer", ns)
    assert(loadfile(ROOT .. "UI/Sidebar.lua"))("WoWify_FullPlayer", ns)
    rig.ns = ns
    rig.sidebar = NewFrame("Frame")
    function rig.build(compact) rig.builders[1]({ sidebar = rig.sidebar }, { sidebarCompact = compact == true }) end
    function rig.paint(changed) rig.painters.state(changed, rig.state) end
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

test("repaint rule: library, libraryRev, openList or everything; nothing else", function()
    local S = Pure().ShouldRepaint
    assertEqual(S(nil), true)
    assertEqual(S({ library = true }), true)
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

test("nothing is created before the build, and the build runs once", function()
    With(nil, function(rig)
        assertEqual(#rig.builders, 1, "registered")
        assertEqual(rig.list, nil, "no list yet")
        rig.build()
        assertEqual(rig.list ~= nil, true, "list built")
        local list = rig.list
        rig.build()
        assertEqual(rig.list, list, "not built twice")
    end)
end)

test("the first paint fills the list; other keys do nothing", function()
    With(nil, function(rig)
        rig.build()
        rig.paint(nil)
        assertEqual(rig.refreshes, 1, "first paint")
        assertEqual(#rig.list.opts.getData(), 3, "rows")
        rig.paint({ position = true })
        rig.paint({ positionAt = true, title = true })
        assertEqual(rig.refreshes, 1, "no work for other keys")
        rig.paint({ library = true })
        assertEqual(rig.refreshes, 2, "library")
        rig.paint({ openList = true })
        assertEqual(rig.refreshes, 3, "open list")
    end)
end)

test("an open list change keeps the row tables; a library change builds new ones", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local before = rig.list.opts.getData()
        rig.current = { kind = "list", item = 1 }
        rig.paint({ openList = true })
        assertEqual(rig.list.opts.getData(), before, "same rows")
        rig.paint({ library = true })
        assertEqual(rig.list.opts.getData() ~= before, true, "new rows")
    end)
end)

test("an empty library gives the list no rows and the empty text", function()
    With(nil, function(rig)
        rig.view = { rows = {}, total = 0, loading = false, failed = false }
        rig.build(); rig.paint(nil)
        assertEqual(#rig.list.opts.getData(), 0)
        assertEqual(rig.list.opts.getEmptyText(), "FULLPLAYER_SIDEBAR_EMPTY")
    end)
end)

test("clicking a row opens its list; a status row does nothing", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        o.onClick({ type = "item", item = 2 })
        o.onClick({ type = "loading" })
        assertEqual(#rig.gos, 1)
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
        rig.state.libraryRev = 0
        o.onLastVisible(2, o.getData())
        assertEqual(#rig.lastVisible, 1, "no library")
    end)
end)

test("hover reaches the library only under the preload setting", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        o.onHover({ type = "item", item = 1 })
        assertEqual(rig.hovers[1], 1)
        assertEqual(rig.pokes, 1, "asks again once the pointer rested")
        o.onHover(nil)
        assertEqual(rig.hovers[2], "nil")
        rig.db.preloadPlaylists = false
        o.onHover({ type = "item", item = 2 })
        assertEqual(rig.hovers[3], "nil", "setting off: no row is named")
        assertEqual(rig.pokes, 1)
    end)
end)

test("rows: the open page's row is marked and a compact row hides its text", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local button = NewFrame("Button")
        local o = rig.list.opts
        local rows = o.getData()
        rig.current = { kind = "list", item = 1 }
        rig.paint({ openList = true })
        o.renderRow(button, rows[2], 2)
        assertEqual(button.FPOpen.shown, true, "marked")
        o.renderRow(button, rows[1], 1)
        assertEqual(button.FPOpen.shown, false, "not marked")
        assertEqual(button.FPName.shown, true, "wide shows the name")
        assertEqual(button.FPCover.texture, "artnil", "cover from the main addon")
        rig.painters.layout({ sidebarCompact = true })
        o.renderRow(button, rows[1], 1)
        assertEqual(button.FPName.shown, false, "compact hides the name")
        assertEqual(button.FPSub.shown, false, "and the sub")
        assertEqual(button.tooltipText, "Liked Songs\nPlaylist", "tooltip names both")
    end)
end)

test("rows: loading and failed rows show their text", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local button = NewFrame("Button")
        rig.list.opts.renderRow(button, { type = "loading" }, 1)
        assertEqual(button.FPName.text, "FULLPLAYER_SIDEBAR_LOADING")
        rig.list.opts.renderRow(button, { type = "failed" }, 1)
        assertEqual(button.FPName.text, "FULLPLAYER_FAILED")
        assertEqual(button.FPCover.shown, false)
    end)
end)
