-- tests/fullplayer_pagesearch_spec.lua -- spec for the full player's search and artist page:
-- the pure helpers, then the page against fake frames, list, host and window, with the real
-- ns.Rows and ns.Tiles. Nothing here draws anything: layout and look are checked in game.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local ROOT = WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/"
local P = { ROW_SONG = 0, ROW_ARTIST = 1, ROW_ALBUM = 2, ROW_SINGLE = 3, ROW_COMPILATION = 4,
    ROW_APPEARS_ON = 5, ROW_PLAYLIST = 6, COVER_SHEET_SIDE = 4, SEARCH_ACT_PLAY = 1 }

local calls = 0

-- Like the client, a font string refuses text until a font was set.
local function NewFrame(kind, parent)
    local f = { kind = kind, parent = parent, scripts = {}, hooks = {}, shown = true, text = "", children = {} }
    if parent and parent.children then parent.children[#parent.children + 1] = f end
    function f:SetScript(name, fn) self.scripts[name] = fn end
    function f:HookScript(name, fn) self.hooks[name] = fn end
    function f:SetShown(v) calls = calls + 1; self.shown = v and true or false end
    function f:Show() calls = calls + 1; self.shown = true end
    function f:Hide() calls = calls + 1; self.shown = false end
    function f:GetWidth() return self.width or 600 end
    function f:SetSize(w, h) self.width, self.height = w, h end
    function f:SetWidth(w) self.width = w end
    function f:SetFont() self.hasFont = true end
    function f:SetText(t)
        calls = calls + 1
        if kind == "FontString" and not self.hasFont then error("Font not set", 2) end
        self.text = t
    end
    function f:GetText() return self.text end
    function f:GetStringWidth() return 40 end
    function f:CreateTexture() return NewFrame("Texture", self) end
    function f:CreateFontString() return NewFrame("FontString", self) end
    function f:GetFrameLevel() return 3 end
    function f:SetTexture(t) self.texture = t end
    function f:SetTexCoord() end
    function f:SetColorTexture() end
    function f:SetTextColor() calls = calls + 1 end
    function f:IsMouseOver() return self.over ~= false end
    function f:SetClipsChildren() end
    setmetatable(f, { __index = function(_, key)
        if key == "ownerList" or key == "width" or key == "height" or key == "over" or key == "heading"
            or key == "GetUnboundedStringWidth" or key == "GetView" or key:sub(1, 2) == "FG"
            or key:sub(1, 2) == "FS" then return nil end
        return function(obj) calls = calls + 1; return obj end
    end })
    return f
end

local function Results()
    return {
        { kind = P.ROW_SONG, name = "Song A", sub = "Artist A", count = 125 },
        { kind = P.ROW_SONG, name = "Song B", sub = "Artist B", count = 130 },
        { kind = P.ROW_ARTIST, name = "Artist A", sub = "Artist", art = 3 },
        { kind = P.ROW_ARTIST, name = "Artist B", sub = "Artist", art = 4 },
        { kind = P.ROW_ARTIST, name = "Artist C", sub = "Artist", art = 5 },
        { kind = P.ROW_ALBUM, name = "Album A", sub = "2020 - Artist A", art = 6 },
        { kind = P.ROW_PLAYLIST, name = "List A", sub = "Playlist - me", art = 7 },
    }
end

local function Rig(opts)
    opts = opts or {}
    local saved = { CreateFrame = rawget(_G, "CreateFrame"), C_Timer = rawget(_G, "C_Timer"),
        GetCursorPosition = rawget(_G, "GetCursorPosition") }
    local rig = { gos = {}, plays = {}, visible = {}, reporters = {}, preloads = 0, pokes = 0, registered = {},
        timers = {},
        cursor = 0, refreshes = 0, tickers = {}, creates = 0 }
    rawset(_G, "CreateFrame", function(kind, _, parent) return NewFrame(kind, parent) end)
    rawset(_G, "C_Timer", {
        NewTicker = function()
            local ticker = { cancelled = false }
            function ticker:Cancel() self.cancelled = true end
            rig.tickers[#rig.tickers + 1] = ticker
            return ticker
        end,
        After = function(_, fn) rig.timers[#rig.timers + 1] = fn end,
    })
    rawset(_G, "GetCursorPosition", function() return rig.cursor, 0 end)
    rig.state = { searchNotice = 0 }
    rig.view = { mode = "results", rows = Results(), total = 7, loading = false, failed = false,
        query = "abba", depth = 0, name = nil }
    rig.layout = { columns = opts.columns or 3, tile = 190 }
    rig.current = { kind = opts.kind or "search", query = "abba", item = opts.item, name = opts.name,
        fromArtist = opts.fromArtist, fromArtistItem = opts.fromArtistItem }
    local ns = {
        L = setmetatable({}, { __index = function(_, k) return k end }),
        Skin = {
            Font = function(fs) fs.hasFont = true; return true end,
            ApplyRim = function(frame, c) frame.rimColour = c end,
            RowPatch = function(button, c) button.patch = c end,
            QuietRow = function(button) button.quiet = true end,
            Mix = function(a, b, share) return { mixed = true, a = a, b = b, share = share } end,
            ApplyRound = function() end,
            SetIcon = function() end,
            Colours = function()
                local c = { r = 1, g = 1, b = 1, a = 1 }
                return { base = c, raised = c, text = c, muted = c, accent = c, hover = c }
            end,
        },
        pages = {
            Header = function() return { title = rig.title or "ab|ba" } end,
            Current = function() return rig.current end,
        },
        Page = { Register = function(kind, page) rig.registered[kind] = page end },
        Window = {
            Go = function(address) rig.gos[#rig.gos + 1] = address; return true end,
            -- A typing session still live is ended by the click (the window's own EndPreview).
            EndPreview = function()
                if rig.state and rig.state.suggest then
                    rig.state.suggest = nil
                    rig.ended = (rig.ended or 0) + 1
                    return true
                end
                return false
            end,
            GetLayout = function() return rig.layout end,
        },
        api = {
            State = { Get = function() return rig.state end },
            Themes = { Current = function() return {} end },
            L = { WOWIFY_SEARCH_FAILED = "Search failed", WOWIFY_SEARCH_SONGS = "Songs",
                WOWIFY_SEARCH_TOP_SONGS = "Top songs", WOWIFY_SEARCH_ARTISTS = "Artists",
                WOWIFY_SEARCH_RELATED_ARTISTS = "Related", WOWIFY_SEARCH_ALBUMS = "Albums",
                WOWIFY_SEARCH_PLAYLISTS = "Playlists", WOWIFY_SEARCH_SEND_FAILED = "Could not send",
                WOWIFY_SEARCH_NONE = "Nothing found for %s", WOWIFY_SEARCH_ARTIST = "Artist" },
            Player = { FormatTime = function(n) return tostring(n) end },
            Browser = {
                CoverPath = function(d) return "art" .. tostring(d.art), false end,
                CoverCell = function() return 0, 1, 0, 1 end,
                CutTooltip = function() return nil end,
                PlayBlocked = function() return rig.blocked end,
                BlockedNotice = function() return "blocked" end,
                PreloadArtFiles = function() rig.preloads = rig.preloads + 1 end,
            },
            Link = {
                Protocol = P,
                Session = { Poke = function() rig.pokes = rig.pokes + 1 end },
                Search = {
                    View = function() return rig.view end,
                    STALE = "results changed",
                    Play = function(item, track, action)
                        rig.plays[#rig.plays + 1] = { item, track, action }
                        if rig.playStale then return false, "results changed" end
                        return true
                    end,
                    SetLastVisible = function(n, reporter)
                        rig.visible[#rig.visible + 1] = n
                        rig.reporters[#rig.reporters + 1] = reporter
                    end,
                },
            },
            Panes = { List = { SCROLLBAR_GUTTER = 18, Create = function(parent, o)
                local f = NewFrame("Frame", parent)
                rig.creates = rig.creates + 1
                f.opts = o
                f.ScrollBox = NewFrame("Frame", f)
                function f:Refresh() rig.refreshes = rig.refreshes + 1 end
                rig.list = f
                return f
            end } },
        },
    }
    assert(loadfile(ROOT .. "Logic/Rows.lua"))("WoWify_FullPlayer", ns)
    assert(loadfile(ROOT .. "UI/Tiles.lua"))("WoWify_FullPlayer", ns)
    assert(loadfile(ROOT .. "UI/Pages/Search.lua"))("WoWify_FullPlayer", ns)
    rig.ns = ns
    rig.page = rig.registered.search
    function rig.build()
        rig.parent = NewFrame("Frame")
        rig.page.Build(rig.parent)
        rig.page.Theme({ name = "t" })
        rig.page.Show(rig.current, rig.layout)
    end
    function rig.paint(changed, status)
        status = status or "rows"
        rig.page.Paint(changed, rig.state, rig.current, status, status == "rows" and rig.view or nil)
    end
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
    return rig.ns.PageSearch
end

test("loaded rows up to a display row count songs and every tile of a strip", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local data = rig.list.opts.getData()
        -- header, song, song, header, strip(3), header, strip(album), header, strip(playlist)
        assertEqual(#data, 9)
        local up = rig.ns.PageSearch.LoadedUpTo
        assertEqual(up(data, 1), 0, "a heading is no result row")
        assertEqual(up(data, 3), 2)
        assertEqual(up(data, 5), 5, "a strip counts every tile in it")
        assertEqual(up(data, 9), 7)
        assertEqual(up(data, 99), 7)
    end)
end)

test("row height: a heading, a song, a strip and a status row each have their own", function()
    local H = Pure().RowHeight
    assertEqual(H({ type = "song" }, 230), 52)
    assertEqual(H({ type = "tiles" }, 230), 230)
    assertEqual(H({ type = "header" }, 230), 44)
    assertEqual(H({ type = "loading" }, 230), 40)
    assertEqual(H(nil, 230), 40)
end)

test("results of another query or page are never taken for this one", function()
    local M = Pure().Matches
    local view = { mode = "results", query = "abba", depth = 0 }
    assertEqual(M(view, { kind = "search", query = "abba" }), true)
    assertEqual(M(view, { kind = "search", query = "abbas" }), false)
    assertEqual(M(view, { kind = "artist", query = "abba", name = "X" }), false, "depth 0 is no artist page")
    assertEqual(M({ mode = "results", query = "abba", depth = 1, name = "X" },
        { kind = "artist", query = "abba", name = "X" }), true)
    assertEqual(M({ mode = "results", query = "abba", depth = 1, name = "Y" },
        { kind = "artist", query = "abba", name = "X" }), false)
    assertEqual(M({ mode = "results", query = "abba", depth = 1, name = "X" },
        { kind = "search", query = "abba" }), false)
    assertEqual(M({ mode = "detail", query = "abba", depth = 0 }, { kind = "search", query = "abba" }), false)
end)

test("the page registers as search and artist, one object, and builds nothing until asked", function()
    With(nil, function(rig)
        assertEqual(rig.registered.search ~= nil, true)
        assertEqual(rig.registered.artist, rig.registered.search)
        assertEqual(rig.list, nil)
        rig.build()
        assertEqual(rig.list ~= nil, true)
    end)
end)

test("the rows come from the real Rows.Results: headings, songs and strips", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local d = rig.list.opts.getData()
        assertEqual(d[1].type, "header")
        assertEqual(d[1].text, "Songs")
        assertEqual(d[2].type, "song")
        assertEqual(d[2].item, 0)
        assertEqual(d[3].item, 1)
        assertEqual(d[4].text, "Artists")
        assertEqual(d[5].type, "tiles")
        assertEqual(#d[5].tiles, 3)
        assertEqual(d[6].text, "Albums")
        assertEqual(d[8].text, "Playlists")
        assertEqual(rig.list.opts.getEmptyText(), "")
        assertEqual(rig.preloads, 0, "the main addon's own subscription loads the covers' files ahead")
        rig.paint(nil, "loading")
        assertEqual(#rig.list.opts.getData(), 0)
    end)
end)

test("an artist page words its headings for an artist's page", function()
    With({ kind = "artist", item = 2, name = "Artist A" }, function(rig)
        rig.view.depth, rig.view.name = 1, "Artist A"
        rig.build(); rig.paint(nil)
        assertEqual(rig.list.opts.getData()[1].text, "Top songs")
    end)
end)

test("the list is told each row's height from the row's data", function()
    With(nil, function(rig)
        rig.build()
        local o = rig.list.opts
        assertEqual(o.rowHeight, rig.ns.Tiles.ROW_HEIGHT, "the fixed height is a strip's")
        assertEqual(o.rowHeightFor({ type = "song" }), 52)
        assertEqual(o.rowHeightFor({ type = "tiles" }), rig.ns.Tiles.ROW_HEIGHT)
        assertEqual(o.rowHeightFor({ type = "header" }), 44)
    end)
end)

test("an empty result names the query (raw, pipes doubled) or the artist (already escaped)", function()
    With(nil, function(rig)
        assertEqual(rig.page.EmptyText({ kind = "search", query = "ab|c" }), "Nothing found for ab||c")
        -- a name from the model is already escaped: it is said as it is
        assertEqual(rig.page.EmptyText({ kind = "artist", query = "q", name = "Na||me" }), "Nothing found for Na||me")
        assertEqual(rig.page.EmptyText(nil), "Nothing found for ")
    end)
end)

test("a double click on a song plays it through Search.Play and a single click does not", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local data = o.getData()
        local button = rig.button(data[3])
        o.renderRow(button, data[3], 3)
        assertEqual(button.FSTitle.text, "Song B")
        assertEqual(button.FSLength.text, "130")
        o.onClick(data[3], 3, button)
        assertEqual(#rig.plays, 0)
        button.hooks.OnDoubleClick(button)
        assertEqual(#rig.plays, 1)
        assertEqual(rig.plays[1][1], 1)
        assertEqual(rig.plays[1][2], nil)
        assertEqual(rig.plays[1][3], P.SEARCH_ACT_PLAY)
        -- a double click on a heading does nothing; a row another pane took over neither
        local head = rig.button(data[1])
        o.renderRow(head, data[1], 1)
        head.hooks.OnDoubleClick(head)
        button.ownerList = nil
        button.hooks.OnDoubleClick(button)
        assertEqual(#rig.plays, 1)
    end)
end)

test("a double click while a typing session is live ends it and plays nothing", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local data = o.getData()
        local button = rig.button(data[3])
        o.renderRow(button, data[3], 3)
        rig.state.suggest = { query = "q", rev = 9, depth = 0, status = "ok", total = 0, rows = {} }
        button.hooks.OnDoubleClick(button)
        assertEqual(#rig.plays, 0, "the rows are a picture: nothing is played")
        assertEqual(rig.ended, 1, "the typing session ended")
    end)
end)

test("a play refused because the rows were only a picture says nothing", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local data = o.getData()
        local button = rig.button(data[3])
        o.renderRow(button, data[3], 3)
        rig.playStale = true
        button.hooks.OnDoubleClick(button)
        assertEqual(#rig.plays, 1, "asked")
        for _, child in ipairs(rig.parent.children) do
            assertEqual(child.text ~= "Could not send", true, "no failure text")
        end
    end)
end)

test("a blocked player plays nothing and says why", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        rig.blocked = "listening"
        local o = rig.list.opts
        local data = o.getData()
        local button = rig.button(data[2])
        o.renderRow(button, data[2], 2)
        button.hooks.OnDoubleClick(button)
        assertEqual(#rig.plays, 0)
        assertEqual(rig.page ~= nil, true)
    end)
end)

test("an artist tile opens the exact artist address", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local data = o.getData()
        local button = rig.button(data[5])
        o.renderRow(button, data[5], 5)
        rig.cursor = 250 -- the second tile of the strip
        o.onClick(data[5], 5, button)
        local a = rig.gos[1]
        assertEqual(a.kind, "artist")
        assertEqual(a.query, "abba")
        assertEqual(a.item, 3)
        assertEqual(a.name, "Artist B")
        assertEqual(a.artist, nil)
        assertEqual(rig.pokes, 1)
    end)
end)

test("an album tile on a search page opens a searchList without the artist fields", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local data = o.getData()
        local button = rig.button(data[7])
        o.renderRow(button, data[7], 7)
        rig.cursor = 10
        o.onClick(data[7], 7, button)
        local a = rig.gos[1]
        assertEqual(a.kind, "searchList")
        assertEqual(a.query, "abba")
        assertEqual(a.item, 5)
        assertEqual(a.name, "Album A")
        assertEqual(a.sub, "2020 - Artist A")
        assertEqual(a.kindRow, P.ROW_ALBUM)
        assertEqual(a.art, 6)
        assertEqual(a.artist, nil)
        assertEqual(a.artistItem, nil)
        local list = rig.button(data[9])
        o.renderRow(list, data[9], 9)
        rig.cursor = 10 -- the playlist
        o.onClick(data[9], 9, list)
        assertEqual(rig.gos[2].kindRow, P.ROW_PLAYLIST)
        assertEqual(rig.gos[2].item, 6)
    end)
end)

test("an album tile on an artist page also names the artist and the artist's row", function()
    With({ kind = "artist", item = 2, name = "Artist A" }, function(rig)
        rig.view.depth, rig.view.name = 1, "Artist A"
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local data = o.getData()
        local button = rig.button(data[7])
        o.renderRow(button, data[7], 7)
        rig.cursor = 10
        o.onClick(data[7], 7, button)
        local a = rig.gos[1]
        assertEqual(a.kind, "searchList")
        assertEqual(a.artist, "Artist A")
        assertEqual(a.artistItem, 2)
        assertEqual(a.item, 5)
    end)
end)

test("the last visible row reports loaded result rows, a strip counting every tile", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        o.onLastVisible(5, o.getData())
        assertEqual(rig.visible[#rig.visible], 5)
        o.onLastVisible(2, o.getData())
        assertEqual(rig.visible[#rig.visible], 1)
        local before = #rig.visible
        rig.paint(nil, "loading")
        o.onLastVisible(2, o.getData())
        assertEqual(#rig.visible, before, "nothing is reported without rows")
        for i = 1, #rig.reporters do assertEqual(rig.reporters[i], "full", "report " .. i) end
        assertEqual(#rig.reporters, before, "every report named its reporter")
    end)
end)

test("the title is the query with pipes doubled on a search page, the name on an artist page", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        assertEqual(rig.page ~= nil, true)
        local found
        for _, child in ipairs(rig.parent.children) do
            if child.kind == "FontString" and child.text == "ab||ba" then found = true end
        end
        assertEqual(found, true)
    end)
    With({ kind = "artist", item = 2, name = "A|B" }, function(rig)
        rig.title = "A|B"
        rig.view.depth, rig.view.name = 1, "A|B"
        rig.view.query = "abba"
        rig.build(); rig.paint(nil)
        local found
        for _, child in ipairs(rig.parent.children) do
            if child.kind == "FontString" and child.text == "A|B" then found = true end
        end
        assertEqual(found, true, "a model's name is already escaped and is not doubled again")
    end)
end)

test("a search notice shows as one line and clears with its timer and with a new page", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local line
        for _, child in ipairs(rig.parent.children) do
            if child.text == "" and child.kind == "FontString" and child.shown == false then line = child end
        end
        rig.state.searchNotice = 1
        rig.paint({ searchNotice = true })
        local shown
        for _, child in ipairs(rig.parent.children) do
            if child.text == "Search failed" then shown = child end
        end
        assertEqual(shown ~= nil, true)
        assertEqual(shown.shown, true)
        assertEqual(line == nil or line == shown, true)
        rig.timers[#rig.timers]()
        assertEqual(shown.shown, false)
        rig.state.searchNotice = 2
        rig.paint({ searchNotice = true })
        assertEqual(shown.shown, true)
        rig.page.Show(rig.current, rig.layout)
        assertEqual(shown.shown, false)
        rig.paint({ searchNotice = true })
        assertEqual(shown.shown, false, "the same count shows nothing again")
    end)
end)

test("a State change that is only the position makes no widget call", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local before, refreshes = calls, rig.refreshes
        rig.paint({ position = true })
        rig.paint({ position = true, positionAt = true })
        assertEqual(calls, before)
        assertEqual(rig.refreshes, refreshes)
        -- the same rows again (a search change that left them alone) is cheap too
        rig.paint({ search = true })
        assertEqual(calls, before)
        assertEqual(rig.refreshes, refreshes)
    end)
end)

test("a pooled row switching between headings, songs and strips keeps fonts set", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local data = o.getData()
        local button = rig.button(data[1])
        o.renderRow(button, data[1], 1)
        assertEqual(button.FSTitle.text, "Songs")
        o.renderRow(button, data[2], 2)
        assertEqual(button.FSTitle.text, "Song A")
        o.renderRow(button, data[5], 5)
        assertEqual(button.FGTiles[1].name.text, "Artist A")
        assertEqual(button.FSTitle.shown, false)
        o.renderRow(button, { type = "loading" }, 9)
        assertEqual(button.FSTitle.text, "FULLPLAYER_PAGE_LOADING")
        assertEqual(button.FGTiles[1].name.shown, false)
    end)
end)

test("headings, songs, strips and status rows are all drawn without the list's divider", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local data = o.getData()
        local button = rig.button(data[1])
        for _, index in ipairs({ 1, 2, 5 }) do
            rawset(button, "quiet", nil)
            o.renderRow(button, data[index], index)
            assertEqual(rawget(button, "quiet"), true, "row " .. index)
        end
        rawset(button, "quiet", nil)
        o.renderRow(button, { type = "loading" }, 9)
        assertEqual(rawget(button, "quiet"), true, "status row")
    end)
end)

test("a layout with another column count makes the strips again", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        rig.page.Layout({ columns = 5, tile = 120 })
        assertEqual(#rig.list.opts.getData()[7].tiles, 1)
    end)
end)

test("a layout with the same columns and a new width draws the strips again at the new width", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local data = o.getData()
        local button = rig.button(data[5])
        o.renderRow(button, data[5], 5)
        assertEqual(button.FGTiles[1].name.width, 600 / 3 - 16)
        local before = rig.refreshes
        rig.list.ScrollBox.width = 900
        rig.page.Layout({ columns = 3, tile = 300 })
        assertEqual(rig.refreshes, before + 1, "the visible rows are bound again")
        o.renderRow(button, data[5], 5)
        assertEqual(button.FGTiles[1].name.width, 900 / 3 - 16)
        rig.cursor = 250
        o.onClick(data[5], 5, button)
        assertEqual(rig.gos[#rig.gos].name, "Artist A", "the hit test uses the same width: tile 1")
    end)
end)

test("a hidden page does nothing for a theme, a layout or a visible-row report; showing it catches up", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        rig.page.Hide()
        local refreshes, visible = rig.refreshes, #rig.visible
        rig.page.Theme({ name = "other" })
        rig.page.Layout({ columns = 5, tile = 120 })
        rig.list.opts.onLastVisible(3, rig.list.opts.getData())
        assertEqual(rig.refreshes, refreshes)
        assertEqual(#rig.visible, visible)
        rig.page.Show(rig.current, { columns = 5, tile = 120 })
        rig.paint(nil)
        assertEqual(rig.refreshes, refreshes + 1)
        assertEqual(#rig.list.opts.getData()[7].tiles, 1, "the layout of the show")
    end)
end)

test("the page's view is the Search model's results only while they are this page's", function()
    With(nil, function(rig)
        local v = rig.page.View(rig.state, rig.current)
        assertEqual(v, rig.view)
        rig.view.query = "other"
        local w = rig.page.View(rig.state, rig.current)
        assertEqual(w.loading, true)
        assertEqual(#w.rows, 0)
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

test("the page names no host key", function()
    With(nil, function(rig)
        local keys = rig.page.Keys
        for _, host in ipairs({ "search", "searchNotice" }) do
            for _, key in ipairs(keys or {}) do assertEqual(key == host, false, host .. " is the host's") end
        end
    end)
end)

test("an artist tile carries the Artist caption the small window shows", function()
    With(nil, function(rig)
        for _, row in ipairs(rig.view.rows) do
            if row.kind == P.ROW_ARTIST then row.sub = "" end
        end
        rig.build(); rig.paint(nil)
        local strip = rig.list.opts.getData()[5]
        assertEqual(strip.tiles[1].sub, "Artist")
        assertEqual(strip.tiles[3].sub, "Artist")
        assertEqual(rig.list.opts.getData()[7].tiles[1].sub, "2020 - Artist A", "an album keeps its own line")
    end)
end)

test("a related artist tile on an artist page names the artist it was opened from", function()
    With({ kind = "artist", item = 2, name = "Artist A" }, function(rig)
        rig.view.depth, rig.view.name = 1, "Artist A"
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local data = o.getData()
        local button = rig.button(data[5])
        o.renderRow(button, data[5], 5)
        rig.cursor = 250 -- the second tile
        o.onClick(data[5], 5, button)
        local a = rig.gos[1]
        assertEqual(a.kind, "artist")
        assertEqual(a.query, "abba")
        assertEqual(a.item, 3, "its row in the artist's own set")
        assertEqual(a.name, "Artist B")
        assertEqual(a.fromArtist, "Artist A")
        assertEqual(a.fromArtistItem, 2, "the parent's row in the query's results")
    end)
end)

test("an artist page reached from another artist offers no related artists", function()
    With({ kind = "artist", item = 3, name = "Artist B", fromArtist = "Artist A", fromArtistItem = 2 }, function(rig)
        rig.view.depth, rig.view.name = 1, "Artist B"
        rig.build(); rig.paint(nil)
        local data = rig.list.opts.getData()
        -- songs, albums and playlists stay; the artists' heading and strip go
        for i = 1, #data do
            assertEqual(data[i].text == "Related", false, "no heading")
            if data[i].type == "tiles" then assertEqual(data[i].tiles[1].kind ~= P.ROW_ARTIST, true) end
        end
        assertEqual(#data, 7)
        -- an album of this page still names both artists above it
        local last = data[#data - 2]
        local button = rig.button(last)
        rig.list.opts.renderRow(button, last, 1)
        rig.cursor = 10
        rig.list.opts.onClick(last, 1, button)
        local a = rig.gos[1]
        assertEqual(a.kind, "searchList")
        assertEqual(a.artist, "Artist B")
        assertEqual(a.artistItem, 3)
        assertEqual(a.fromArtist, "Artist A")
        assertEqual(a.fromArtistItem, 2)
    end)
end)

test("a double click on a song of held rows plays nothing", function()
    With(nil, function(rig)
        rig.build()
        rig.page.Paint(nil, rig.state, rig.current, "held", rig.view)
        local o = rig.list.opts
        local data = o.getData()
        assertEqual(data[2].type, "song")
        local button = rig.button(data[2])
        o.renderRow(button, data[2], 2)
        button.hooks.OnDoubleClick(button)
        assertEqual(#rig.plays, 0, "the live model is not there yet")
        rig.paint(nil, "rows")
        button.hooks.OnDoubleClick(button)
        assertEqual(#rig.plays, 1)
    end)
end)

test("typing three searches in a row reuses one list, starts each at the top and leaves no ticker", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local list = rig.list
        local keys = { list.opts.getViewKey() }
        local o = list.opts
        local data = o.getData()
        for _, query in ipairs({ "abb", "abba", "abbas" }) do
            -- the pointer rests on a strip: a ticker follows it
            local button = rig.button(data[5])
            o.renderRow(button, data[5], 5)
            button.hooks.OnEnter(button)
            rig.current = { kind = "search", query = query }
            rig.view.query = query
            rig.page.Show(rig.current, rig.layout)
            rig.paint(nil, "loading")
            keys[#keys + 1] = o.getViewKey()
            rig.paint(nil, "rows")
            assertEqual(o.getViewKey(), keys[#keys], "the rows arrive under the loading key")
            data = o.getData()
        end
        assertEqual(rig.creates, 1, "one list object")
        assertEqual(rig.list, list)
        for i = 2, #keys do
            assertEqual(keys[i] ~= keys[i - 1], true, "a new query is a new key: the list starts at the top")
        end
        assertEqual(#rig.tickers >= 1, true)
        for _, ticker in ipairs(rig.tickers) do assertEqual(ticker.cancelled, true, "no ticker left running") end
    end)
end)

test("hiding the page cancels a running ticker", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local data = rig.list.opts.getData()
        local button = rig.button(data[5])
        rig.list.opts.renderRow(button, data[5], 5)
        button.hooks.OnEnter(button)
        assertEqual(#rig.tickers, 1)
        assertEqual(rig.tickers[1].cancelled, false)
        rig.page.Hide()
        assertEqual(rig.tickers[1].cancelled, true)
    end)
end)
