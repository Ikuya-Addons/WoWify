-- tests/fullplayer_pagelibrary_spec.lua -- spec for the full player's library page: the
-- pure grid arithmetic, then the page against fake frames, list, host and window.
-- Nothing here draws anything: layout and look are checked in game.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local ROOT = WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/"
local P = { ROW_RECENT = 0, ROW_PLAYLIST = 1, ROW_LIKED = 2, ROW_ALBUM = 3, COVER_SHEET_SIDE = 4 }

local function IndexRows(n)
    local rows = {}
    for i = 1, n do
        rows[i] = { kind = P.ROW_PLAYLIST, name = "List " .. i, sub = "Playlist - me", art = i }
    end
    return rows
end

-- Like the client, a font string refuses text until a font was set.
local function NewFrame(kind, parent)
    local f = { kind = kind, parent = parent, scripts = {}, shown = true, text = "", children = {}, hooks = {} }
    if parent and parent.children then parent.children[#parent.children + 1] = f end
    function f:SetScript(name, fn) self.scripts[name] = fn end
    function f:HookScript(name, fn) self.hooks[name] = fn end
    function f:SetShown(v) self.shown = v and true or false end
    function f:Show() self.shown = true end
    function f:Hide() self.shown = false end
    function f:GetWidth() return self.width or 600 end
    function f:SetSize(w, h) self.width, self.height = w, h end
    function f:SetWidth(w) self.width = w end
    function f:SetFont() self.hasFont = true end
    function f:SetText(t)
        if kind == "FontString" and not self.hasFont then error("Font not set", 2) end
        self.text = t
    end
    function f:GetText() return self.text end
    function f:GetStringWidth() return 40 end
    function f:CreateTexture() return NewFrame("Texture", self) end
    function f:CreateFontString() return NewFrame("FontString", self) end
    function f:GetFrameLevel() return 3 end
    function f:IsMouseOver() return self.over ~= false end
    function f:SetClipsChildren(v) self.clips = v end
    function f:SetTexture(t) self.texture = t end
    function f:SetTexCoord(...) self.coords = { ... } end
    function f:SetColorTexture() end
    function f:SetTextColor() end
    setmetatable(f, { __index = function(_, key)
        if key == "ownerList" or key == "over" or key == "clips" or key == "width" or key == "height"
            or key == "FGHooked" or key == "FGTiles"
            or key == "FGStatus" or key == "tooltipText" or key == "fontEpoch"
            or key == "GetUnboundedStringWidth" then return nil end
        return function(obj) return obj end
    end })
    return f
end

local function Rig(opts)
    opts = opts or {}
    local saved = { CreateFrame = rawget(_G, "CreateFrame"), C_Timer = rawget(_G, "C_Timer"),
        GetCursorPosition = rawget(_G, "GetCursorPosition") }
    local rig = { gos = {}, reports = {}, pokes = 0, registered = {}, tickers = 0, cursor = 0 }
    rawset(_G, "CreateFrame", function(kind, _, parent) return NewFrame(kind, parent) end)
    rawset(_G, "C_Timer", { NewTicker = function(_, fn)
        rig.tickers = rig.tickers + 1
        rig.tickFn = fn
        return { Cancel = function() rig.tickers = rig.tickers - 1 end }
    end })
    rawset(_G, "GetCursorPosition", function() return rig.cursor, 0 end)
    rig.state = { libraryRev = 1 }
    rig.index = { rows = IndexRows(opts.rows or 7), total = opts.rows or 7, loading = false, failed = false }
    rig.layout = { columns = opts.columns or 3, tile = 190 }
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
        pages = { Header = function() return { title = "Your Library" } end },
        Page = {
            Register = function(kind, page) rig.registered[kind] = page end,
            ReportIndexVisible = function(source, n) rig.reports[#rig.reports + 1] = { source, n } end,
        },
        Window = {
            Go = function(address) rig.gos[#rig.gos + 1] = address; return true end,
            GetLayout = function() return rig.layout end,
        },
        api = {
            State = { Get = function() return rig.state end },
            Themes = { Current = function() return {} end },
            Browser = {
                CoverPath = function(d) return "art" .. tostring(d.art), false end,
                CoverRect = function() return 0, 1, 0, 1 end,
                CutTooltip = function() return nil end,
            },
            Link = {
                Protocol = P,
                Session = { Poke = function() rig.pokes = rig.pokes + 1 end },
                Library = { IndexView = function() return rig.index end },
            },
            Panes = { List = { SCROLLBAR_GUTTER = 18, Create = function(parent, o)
                if rig.failCreate then error("no list") end
                local f = NewFrame("Frame", parent)
                f.opts = o
                f.ScrollBox = NewFrame("Frame", f)
                function f:Refresh() rig.refreshes = (rig.refreshes or 0) + 1 end
                rig.list = f
                return f
            end } },
        },
    }
    assert(loadfile(ROOT .. "Logic/Rows.lua"))("WoWify_FullPlayer", ns)
    assert(loadfile(ROOT .. "UI/Tiles.lua"))("WoWify_FullPlayer", ns)
    assert(loadfile(ROOT .. "UI/Pages/Library.lua"))("WoWify_FullPlayer", ns)
    rig.ns = ns
    rig.page = rig.registered.library
    function rig.build()
        rig.parent = NewFrame("Frame")
        rig.page.Build(rig.parent)
        rig.page.Theme({ name = "t" })
        rig.page.Show({ kind = "library" }, rig.layout)
    end
    function rig.paint(changed, status)
        status = status or "rows"
        rig.page.Paint(changed, rig.state, { kind = "library" }, status, status == "rows" and rig.index or nil)
    end
    -- A row button the list would hand to renderRow, at x = 0 and 600 wide.
    function rig.button(data)
        local b = NewFrame("Button")
        b.ownerList = rig.list
        function b:GetLeft() return 0 end
        function b:GetEffectiveScale() return 1 end
        function b:GetElementData() return { data = data, index = 1 } end
        return b
    end
    function rig.restore()
        rawset(_G, "CreateFrame", saved.CreateFrame)
        rawset(_G, "C_Timer", saved.C_Timer)
        rawset(_G, "GetCursorPosition", saved.GetCursorPosition)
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
    return rig.ns.PageLibrary
end

test("model: one row per strip, a status row while more is expected or after a failure", function()
    local M = Pure().Model
    local rows = M({ rows = IndexRows(7), loading = false, failed = false }, 3)
    assertEqual(#rows, 3)
    assertEqual(#rows[1].tiles, 3)
    assertEqual(#rows[3].tiles, 1)
    assertEqual(rows[2].tiles[1].item, 3, "item is the 0-based index row")
    assertEqual(#M({ rows = IndexRows(7), loading = true }, 5), 3, "two strips and a loading row")
    assertEqual(M({ rows = IndexRows(7), loading = true }, 5)[3].type, "loading")
    assertEqual(M({ rows = IndexRows(2), failed = true, loading = true }, 5)[2].type, "failed")
    assertEqual(#M({ rows = {}, loading = false }, 3), 0)
end)

test("index row at: the last tile of the strip in view; a status row in view is the loaded count", function()
    local lib = Pure()
    local rows = lib.Model({ rows = IndexRows(7), loading = true }, 3)
    assertEqual(lib.IndexRowAt(rows, 1, 7), 3, "first strip ends at index row 3")
    assertEqual(lib.IndexRowAt(rows, 2, 7), 6)
    assertEqual(lib.IndexRowAt(rows, 3, 7), 7, "last strip holds one tile")
    assertEqual(lib.IndexRowAt(rows, 4, 7), 7, "the loading row: all that is loaded")
    assertEqual(lib.IndexRowAt(rows, 99, 7), 7)
    assertEqual(lib.IndexRowAt({}, 0, 5), 0)
end)

test("tile column: three and five columns map an x to a tile, nothing outside the tiles", function()
    local C = Pure().TileColumn
    assertEqual(C(10, 600, 3, 3), 1)
    assertEqual(C(250, 600, 3, 3), 2)
    assertEqual(C(599, 600, 3, 3), 3)
    assertEqual(C(10, 600, 5, 5), 1)
    assertEqual(C(250, 600, 5, 5), 3)
    assertEqual(C(590, 600, 5, 5), 5)
    assertEqual(C(590, 600, 5, 2), nil, "a short last strip has no tile there")
    assertEqual(C(-5, 600, 3, 3), nil)
    assertEqual(C(10, 0, 3, 3), nil)
    assertEqual(C(nil, 600, 3, 3), nil)
end)

test("cover side follows the tile and is capped", function()
    local S = Pure().CoverSide
    assertEqual(S(150), 134)
    assertEqual(S(400), 168)
end)

test("the page registers as 'library' and builds nothing until asked", function()
    With(nil, function(rig)
        assertEqual(rig.page ~= nil, true)
        assertEqual(rig.list, nil)
        rig.build()
        assertEqual(rig.list ~= nil, true)
    end)
end)

test("rows: the strips come from the index, and an unlinked status gives the list none", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        assertEqual(#rig.list.opts.getData(), 3)
        assertEqual(rig.list.opts.getEmptyText(), "")
        rig.paint(nil, "loading")
        assertEqual(#rig.list.opts.getData(), 0, "the host draws the loading state")
    end)
end)

test("a click on a tile opens that list and asks for its songs at three and five columns", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local strips = o.getData()
        local button = rig.button(strips[2])
        rig.cursor = 250 -- the second tile of the second strip
        o.onClick(strips[2], 2, button)
        assertEqual(rig.gos[1].kind, "list")
        assertEqual(rig.gos[1].item, 4)
        assertEqual(rig.pokes, 1)
        rig.cursor = 599
        o.onClick(strips[2], 2, button)
        assertEqual(rig.gos[2].item, 5)
    end)
    With({ columns = 5 }, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local strips = o.getData()
        assertEqual(#strips[1].tiles, 5)
        rig.cursor = 250
        o.onClick(strips[1], 1, rig.button(strips[1]))
        assertEqual(rig.gos[1].item, 2, "third tile at five columns")
        rig.cursor = 590
        o.onClick(strips[2], 2, rig.button(strips[2])) -- two tiles in the last strip: nothing there
        assertEqual(#rig.gos, 1)
        o.onClick({ type = "loading" }, 3, rig.button({ type = "loading" }))
        assertEqual(#rig.gos, 1, "a status row does nothing")
    end)
end)

test("the grid reports the last index row it shows, and nothing while the library is not announced", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        o.onLastVisible(2, o.getData())
        local last = rig.reports[#rig.reports]
        assertEqual(last[1], "grid")
        assertEqual(last[2], 6)
        rig.state.libraryRev = 0
        local before = #rig.reports
        o.onLastVisible(2, o.getData())
        assertEqual(#rig.reports, before)
        rig.page.Hide()
        assertEqual(rig.reports[#rig.reports][2], 0, "a hidden grid reports nothing")
    end)
end)

test("a row is drawn with fonts set before text, in both strips and status rows", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local strips = o.getData()
        local button = rig.button(strips[3])
        o.renderRow(button, strips[3], 3)
        assertEqual(button.FGTiles[1].name.text, "List 7")
        assertEqual(button.FGTiles[1].cover.texture, "art7")
        o.renderRow(button, strips[1], 1)
        assertEqual(#button.FGTiles, 3)
        assertEqual(button.FGTiles[3].name.shown, true)
        o.renderRow(button, strips[3], 3)
        assertEqual(button.FGTiles[2].name.shown, false, "tiles a short strip does not use are hidden")
        o.renderRow(button, { type = "loading" }, 4)
        assertEqual(button.FGStatus.text, "FULLPLAYER_PAGE_LOADING")
        assertEqual(button.FGTiles[1].name.shown, false)
        o.renderRow(button, { type = "failed" }, 4)
        assertEqual(button.FGStatus.text, "FULLPLAYER_FAILED")
    end)
end)

test("strips and status rows are drawn without the list's divider", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local strips = o.getData()
        local button = rig.button(strips[1])
        o.renderRow(button, strips[1], 1)
        assertEqual(rawget(button, "quiet"), true, "strip")
        rawset(button, "quiet", nil)
        o.renderRow(button, { type = "loading" }, 4)
        assertEqual(rawget(button, "quiet"), true, "status row")
    end)
end)

test("the pointer over a strip runs one ticker, released when it leaves or the page hides", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local strips = o.getData()
        local button = rig.button(strips[1])
        o.renderRow(button, strips[1], 1)
        rig.cursor = 100
        button.hooks.OnEnter(button)
        assertEqual(rig.tickers, 1)
        button.hooks.OnLeave(button)
        assertEqual(rig.tickers, 0)
        button.hooks.OnEnter(button)
        assertEqual(rig.tickers, 1)
        rig.page.Hide()
        assertEqual(rig.tickers, 0)
        -- A row another pane took over does not start one.
        button.ownerList = nil
        button.hooks.OnEnter(button)
        assertEqual(rig.tickers, 0)
    end)
end)

test("a layout with another column count makes the strips again", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        rig.page.Layout({ columns = 5, tile = 120 })
        assertEqual(#rig.list.opts.getData(), 2)
        assertEqual(#rig.list.opts.getData()[1].tiles, 5)
    end)
end)

test("a layout with the same columns and a new width draws tiles at that width, in step with the hit test", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local strips = o.getData()
        local button = rig.button(strips[1])
        o.renderRow(button, strips[1], 1)
        assertEqual(button.FGTiles[1].name.width, 600 / 3 - 16, "drawn at the first width")
        local before = rig.refreshes
        rig.list.ScrollBox.width = 900
        rig.page.Layout({ columns = 3, tile = 300 })
        assertEqual(rig.refreshes, before + 1, "the visible strips are bound again")
        o.renderRow(button, strips[1], 1)
        assertEqual(button.FGTiles[1].name.width, 900 / 3 - 16, "drawn at the new width")
        rig.cursor = 250 -- inside the first tile at 300 wide, inside the second at 200
        o.onClick(strips[1], 1, button)
        assertEqual(rig.gos[#rig.gos].item, 0, "the hit test uses the same width")
    end)
end)

test("a recycled button's own width does not decide the tile width: the list's does", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local strips = o.getData()
        local button = rig.button(strips[1])
        button.width = 250 -- left over from a sidebar row
        o.renderRow(button, strips[1], 1)
        assertEqual(button.FGTiles[1].name.width, 600 / 3 - 16)
    end)
end)

test("a hidden page does nothing for a theme, a layout or a visible-row report; showing it catches up", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        rig.page.Hide()
        local refreshes, reports = rig.refreshes, #rig.reports
        rig.page.Theme({ name = "other" })
        rig.page.Layout({ columns = 5, tile = 120 })
        rig.list.opts.onLastVisible(2, rig.list.opts.getData())
        assertEqual(rig.refreshes, refreshes, "no list refresh")
        assertEqual(#rig.reports, reports, "no report")
        assertEqual(#rig.list.opts.getData()[1].tiles, 3, "the model is left as it was")
        rig.page.Show({ kind = "library" }, { columns = 5, tile = 120 })
        rig.paint(nil)
        assertEqual(#rig.list.opts.getData()[1].tiles, 5, "the layout of the show")
        assertEqual(rig.refreshes, refreshes + 1)
    end)
end)

test("the pointer leaving while the strip is rebound stops the ticker", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local strips = rig.list.opts.getData()
        local button = rig.button(strips[1])
        rig.list.opts.renderRow(button, strips[1], 1)
        rig.cursor = 100
        button.hooks.OnEnter(button)
        assertEqual(rig.tickers, 1)
        button.over = false -- the pointer left; the row was rebound in place and no leave came
        rig.tickFn()
        assertEqual(rig.tickers, 0)
    end)
end)

test("no ticker starts while the page is hidden", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local strips = rig.list.opts.getData()
        local button = rig.button(strips[1])
        rig.list.opts.renderRow(button, strips[1], 1)
        rig.page.Hide()
        button.hooks.OnEnter(button)
        assertEqual(rig.tickers, 0)
    end)
end)

test("the lit tile is clipped to the list", function()
    With(nil, function(rig)
        rig.build()
        assertEqual(rig.list.clips, true)
    end)
end)

test("a library not announced yet is loading, not empty", function()
    With(nil, function(rig)
        rig.build()
        rig.index = { rows = {}, total = 0, loading = false, failed = false }
        local view = rig.page.View({ libraryRev = 0 })
        assertEqual(view.loading, true)
        assertEqual(#view.rows, 0)
        rig.state.libraryRev = 1
        assertEqual(rig.page.View({ libraryRev = 1 }), rig.index, "announced: what the model says")
        assertEqual(rig.page.View({}).loading, true, "no revision at all")
    end)
end)

test("a failed build leaves the page unbuilt: handlers do nothing", function()
    With(nil, function(rig)
        rig.build()
        rig.failCreate = true
        local ok = pcall(rig.page.Build, NewFrame("Frame"))
        assertEqual(ok, false)
        local refreshes = rig.refreshes
        rig.page.Theme({ name = "t" })
        rig.page.Show({ kind = "library" }, rig.layout)
        rig.page.Layout(rig.layout)
        rig.paint(nil)
        rig.page.Hide()
        assertEqual(rig.refreshes, refreshes, "nothing painted")
    end)
end)

test("the page names no host key of its own", function()
    With(nil, function(rig)
        assertEqual(rig.page.Keys, nil)
    end)
end)

test("a repaint for a key the page does not show builds nothing", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local rows = rig.list.opts.getData()
        local before = rig.refreshes
        rig.paint({ openList = true })
        assertEqual(rig.refreshes, before)
        assertEqual(rig.list.opts.getData(), rows)
        rig.paint({ library = true })
        assertEqual(rig.list.opts.getData() ~= rows, true, "a library change builds new strips")
    end)
end)

test("building twice parents the page to the new region", function()
    With(nil, function(rig)
        rig.build()
        local first = rig.list.parent
        rig.build()
        assertEqual(rig.list.parent, rig.parent)
        assertEqual(rig.list.parent ~= first, true)
    end)
end)
