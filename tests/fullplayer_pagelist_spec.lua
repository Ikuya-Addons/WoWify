-- tests/fullplayer_pagelist_spec.lua -- spec for the full player's list page: the pure
-- helpers, then the page against fake frames, list, host and window.
-- Nothing here draws anything: layout and look are checked in game.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local ROOT = WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/"
local P = { ROW_RECENT = 0, ROW_PLAYLIST = 1, ROW_LIKED = 2, ROW_ALBUM = 3, ROW_COMPILATION = 4, COVER_SHEET_SIDE = 4,
    SEARCH_ACT_PLAY = 7 }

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
    function f:GetHeight() return self.height or 0 end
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
    function f:SetTexture(t) self.texture = t end
    function f:SetTextColor(r) calls = calls + 1; self.textColour = r end
    function f:SetColorTexture(r) self.colour = r end
    function f:SetVertexColor(r) self.vertex = r end
    function f:SetTexCoord(l) self.left = l end
    function f:SetGradient(_, to, from) self.gradient = { to, from } end
    function f:IsMouseOver() return self.over == true end
    setmetatable(f, { __index = function(_, key)
        if key == "ownerList" or key == "width" or key == "height" or key == "over" or key == "blocked"
            or key == "GetUnboundedStringWidth" or key:sub(1, 2) == "FL" then return nil end
        return function(obj) calls = calls + 1; return obj end
    end })
    return f
end

local function Songs(n)
    local rows = {}
    for i = 1, n do rows[i] = { title = "Song " .. i, artist = "Artist", duration = 125 } end
    return rows
end

local function Rig(opts)
    opts = opts or {}
    local saved = { CreateFrame = rawget(_G, "CreateFrame"), GameTooltip = rawget(_G, "GameTooltip"),
        GetTime = rawget(_G, "GetTime") }
    local rig = { rects = {}, plays = {}, lastVisible = {}, viewRows = {}, registered = {}, tips = {},
        blocked = opts.blocked, libraryCalls = 0, searchPlays = {}, searchVisible = {}, now = 100, reporters = {},
        searchViewRows = {}, specs = {}, rebuilds = 0, rebinds = {} }
    -- The main addon's own list pane helpers (the pure ones), with a stand-in Create that
    -- follows Refresh the way the real pane does: a rebuild for a force or a new data
    -- table, else only the rows on screen that the second result of getData names.
    local main = {}
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Panes/List.lua"))("WoWify", main)
    rig.paneList = main.Panes.List
    rig.paneList.LoadedRowsUpTo = function(display, index)
        local n = 0
        for i = 1, math.min(index or 0, #display) do
            if display[i].type == "track" then n = n + 1 end
        end
        return n
    end
    rig.paneList.Create = function(parent, o)
        if rig.failCreate then error("no list") end
        local f = NewFrame("Frame", parent)
        local lastData
        f.opts = o
        f.ScrollBox = NewFrame("Frame", f)
        f.ScrollBox.height = 400
        f.ScrollBox.frames = {}
        function f.ScrollBox:ForEachFrame(fn)
            for _, b in ipairs(self.frames) do fn(b) end
        end
        function f:Refresh(force)
            rig.refreshes = (rig.refreshes or 0) + 1
            local data, changed = o.getData()
            if force or data ~= lastData then
                lastData = data
                rig.rebuilds = rig.rebuilds + 1
                return
            end
            if changed then
                rig.paneList.RebindChanged(f.ScrollBox, changed, function(button, d, index)
                    rig.rebinds[#rig.rebinds + 1] = index
                    o.renderRow(button, d, index, false)
                end)
            end
        end
        rig.list = f
        return f
    end
    rawset(_G, "GetTime", function() return rig.now end)
    rawset(_G, "CreateFrame", function(kind, _, parent) return NewFrame(kind, parent) end)
    rawset(_G, "GameTooltip", {
        SetOwner = function(_, owner) rig.tipOwner = owner end,
        SetText = function(_, text) rig.tips[#rig.tips + 1] = text end,
        Show = function() end, Hide = function() rig.tipOwner = nil end,
        GetOwner = function() return rig.tipOwner end,
    })
    rig.state = { libraryRev = 1, title = "Song 2", artist = "Artist" }
    rig.view = { rows = Songs(4), loading = false, failed = false }
    rig.header = { title = "Mix", sub = "me", kind = P.ROW_PLAYLIST, art = 2, artItem = 5, meta = 4 }
    local ns = {
        L = setmetatable({}, { __index = function(_, k) return k end }),
        Skin = {
            Font = function(fs) fs.hasFont = true; return true end,
            ApplyRim = function(frame, c) frame.rimColour = c end,
            RowPatch = function(button, c) button.patch = c end,
            QuietRow = function(button) button.quiet = true end,
            Mix = function(a, b, share) return { mixed = true, a = a, b = b, share = share } end,
            ApplyRound = function(frame, c) frame.roundColour = c end,
            ApplyCircle = function(frame, c) frame.roundColour = c end,
            SetIcon = function() return true end,
            Colours = function()
                local function C(r) return { r = r, g = 0, b = 0, a = 1 } end
                return { base = C(1), panelTop = C(2), raised = C(3), text = C(4), muted = C(5), accent = C(6),
                    hover = C(7), divider = C(8), rim = C(8), band = C(9) }
            end,
        },
        pages = { Header = function() return rig.header end },
        Page = {
            Register = function(kind, page) rig.registered[kind] = page end,
            ReportViewRows = function(source, n) rig.viewRows[#rig.viewRows + 1] = n; rig.viewSource = source end,
        },
        Window = {
            Go = function() end,
            -- A typing session still live is ended by the click (the window's own EndPreview).
            EndPreview = function()
                if rig.state and rig.state.suggest then
                    rig.state.suggest = nil
                    rig.ended = (rig.ended or 0) + 1
                    return true
                end
                return false
            end,
        },
        api = {
            L = setmetatable({}, { __index = function(_, k) return k end }),
            State = { Get = function() return rig.state end },
            Themes = { Current = function() return {} end },
            Widgets = { SetHairline = function() end,
                PaintGradient = opts.publishedGradient and function() rig.gradientPainted = true end or nil },
            Player = { FormatTime = function(s) return ("%d:%02d"):format(s / 60, s % 60) end },
            Browser = {
                CoverPath = function(d) return "art" .. tostring(d.art), false end,
                CoverRect = function(item, cell)
                    rig.rects[#rig.rects + 1] = { item = item, cell = cell }
                    local n = cell or item
                    return n, n + 1, 0, 1
                end,
                -- One table per (file, cell), as the main addon hands them out.
                CoverSpec = function(file, cell)
                    if type(file) ~= "number" or file < 1 then return nil end
                    local key = file * 256 + (cell or 255)
                    rig.specs[key] = rig.specs[key]
                        or { path = "art" .. file, left = cell or 0, right = 1, top = 0, bottom = 1 }
                    return rig.specs[key]
                end,
                FormatTrackCount = function(n) return n .. " songs" end,
                PlayBlocked = function() return rig.blocked end,
                BlockedNotice = function() return "locked by host" end,
            },
            Link = {
                Protocol = P,
                Controls = { PlayList = function(item, track)
                    rig.libraryCalls = rig.libraryCalls + 1
                    rig.plays[#rig.plays + 1] = { item, track }
                    return true
                end },
                Library = {
                    View = function() rig.libraryCalls = rig.libraryCalls + 1; return rig.view end,
                    SetLastVisible = function(n, reporter)
                        rig.libraryCalls = rig.libraryCalls + 1
                        rig.lastVisible[#rig.lastVisible + 1] = n
                        rig.reporters[#rig.reporters + 1] = reporter
                    end,
                },
                Search = {
                    View = function() return rig.searchView end,
                    Play = function(item, track, action)
                        rig.searchPlays[#rig.searchPlays + 1] = { item, track, action }
                        return true
                    end,
                    SetLastVisible = function(n, reporter)
                        rig.searchVisible[#rig.searchVisible + 1] = n
                        rig.reporters[#rig.reporters + 1] = reporter
                    end,
                    SetViewRows = function(n) rig.searchViewRows[#rig.searchViewRows + 1] = n end,
                },
            },
            Panes = { List = rig.paneList },
        },
    }
    assert(loadfile(ROOT .. "Logic/Rows.lua"))("WoWify_FullPlayer", ns)
    assert(loadfile(ROOT .. "UI/Pages/List.lua"))("WoWify_FullPlayer", ns)
    rig.ns = ns
    rig.page = rig.registered.list
    assert(rig.registered.searchList == rig.page, "one page object serves both kinds")
    rig.address = { kind = "list", item = 3 }
    function rig.build()
        rig.parent = NewFrame("Frame")
        rig.page.Build(rig.parent)
        rig.page.Theme({ name = "t", headerBg = { from = { r = 1 }, to = { r = 2 } } })
        rig.page.Show(rig.address, { columns = 3 })
    end
    function rig.paint(changed, status)
        status = status or "rows"
        rig.page.Paint(changed, rig.state, rig.address, status, rig.view)
    end
    function rig.button(data, over)
        local b = NewFrame("Button")
        b.ownerList = rig.list
        b.over = over
        function b:GetElementData() return { data = data, index = 1 } end
        return b
    end
    function rig.restore()
        rawset(_G, "CreateFrame", saved.CreateFrame)
        rawset(_G, "GameTooltip", saved.GameTooltip)
        rawset(_G, "GetTime", saved.GetTime)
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
    return rig.ns.PageList
end

test("repaint rule: the open list, the library, the playing song; never a position tick", function()
    local S = Pure().ShouldRepaint
    assertEqual(S(nil), true)
    assertEqual(S({ openList = true }), true)
    assertEqual(S({ library = true }), true)
    assertEqual(S({ libraryRev = true }), true)
    assertEqual(S({ libraryFailed = true }), true)
    assertEqual(S({ title = true }), true)
    assertEqual(S({ artist = true }), true)
    assertEqual(S({ position = true, positionAt = true }), false)
    assertEqual(S({}), false)
end)

test("kind label and meta line follow the list's kind", function()
    local lib = Pure()
    local strings = { WOWIFY_PANE_PLAYLISTS_KIND_ALBUM = "Album", WOWIFY_PANE_PLAYLISTS_KIND_PLAYLIST = "Playlist",
        WOWIFY_PANE_PLAYLISTS_KIND_COMPILATION = "Compilation" }
    assertEqual(lib.KindLabel(P.ROW_ALBUM, P, strings), "Album")
    assertEqual(lib.KindLabel(P.ROW_COMPILATION, P, strings), "Compilation")
    assertEqual(lib.KindLabel(P.ROW_PLAYLIST, P, strings), "Playlist")
    assertEqual(lib.KindLabel(P.ROW_LIKED, P, strings), "Playlist")
    local count = function(n) return n .. " songs" end
    assertEqual(lib.MetaLine({ kind = P.ROW_PLAYLIST, sub = "me", meta = 4 }, P, count), "me - 4 songs")
    assertEqual(lib.MetaLine({ kind = P.ROW_LIKED, sub = "me", meta = 4 }, P, count), "4 songs", "no owner")
    assertEqual(lib.MetaLine({ kind = P.ROW_ALBUM, sub = "Beatles" }, P, count), "Beatles", "no count yet")
    assertEqual(lib.MetaLine({ kind = P.ROW_ALBUM }, P, count), "")
end)

test("view key: a list found again keeps its key, another list starts a new one", function()
    local K = Pure().ViewKey
    assertEqual(K({ item = 3, viewKey = 1 }, { item = 3 }), 1)
    assertEqual(K({ item = 3, viewKey = false }, { item = 3 }), 3)
    assertEqual(K({ item = 2 }, { item = 3 }), 3, "the open list is another one")
    assertEqual(K(nil, { item = 3 }), 3)
end)

test("the header is drawn at once, before any song exists", function()
    With(nil, function(rig)
        rig.view = { rows = {}, loading = true, failed = false }
        rig.build(); rig.paint(nil, "loading")
        local band = rig.parent.children[1]
        local texts = {}
        for _, child in ipairs(band.children) do
            if child.kind == "FontString" then texts[#texts + 1] = child.text end
        end
        local joined = table.concat(texts, "|")
        assertEqual(joined:find("Mix", 1, true) ~= nil, true, "name")
        assertEqual(joined:find("me - 4 songs", 1, true) ~= nil, true, "owner and count")
        assertEqual(joined:find("WOWIFY_PANE_PLAYLISTS_KIND_PLAYLIST", 1, true) ~= nil, true, "kind")
        assertEqual(#rig.list.opts.getData(), 0, "no rows yet")
    end)
end)

test("page list: the header draws the opened row's cell and redraws when only the cell changes", function()
    With(nil, function(rig)
        rig.header.artCell = 6
        rig.build(); rig.paint(nil)
        local cover
        for _, child in ipairs(rig.parent.children[1].children) do
            if child.kind == "Texture" and rawget(child, "texture") == "art2" then cover = child end
        end
        assertEqual(cover ~= nil, true, "the cover texture")
        assertEqual(rig.rects[#rig.rects].item, 5, "the row")
        assertEqual(rig.rects[#rig.rects].cell, 6, "its cell")
        assertEqual(cover.left, 6, "drawn from the cell")
        local drawn = #rig.rects
        rig.paint(nil)
        assertEqual(#rig.rects, drawn, "nothing changed, nothing redrawn")
        rig.header = { title = "Mix", sub = "me", kind = P.ROW_PLAYLIST, art = 2, artItem = 5, meta = 4,
            artCell = 9 }
        rig.paint(nil)
        assertEqual(#rig.rects, drawn + 1, "only the cell changed: redrawn")
        assertEqual(cover.left, 9, "the new cell")
        rig.header = { title = "Mix", sub = "me", kind = P.ROW_PLAYLIST, art = 2, artItem = 5, meta = 4 }
        rig.paint(nil)
        assertEqual(rig.rects[#rig.rects].cell, nil, "a header without a cell")
        assertEqual(cover.left, 5, "back to the row's own cell")
    end)
end)

test("rows come from the model with the playing song marked; held rows stand in for live ones", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local rows = rig.list.opts.getData()
        assertEqual(#rows, 4)
        assertEqual(rows[2].isPlaying, true)
        assertEqual(rows[1].isPlaying, false)
        rig.view = { rows = {}, loading = true, failed = false }
        rig.page.Paint({ openList = true }, rig.state, rig.address, "held", { rows = Songs(2), loading = true })
        rows = rig.list.opts.getData()
        assertEqual(#rows, 3, "two held rows and the loading line")
        assertEqual(rows[3].type, "loading")
        rig.page.Paint({ openList = true }, rig.state, rig.address, "loading", rig.view)
        assertEqual(#rig.list.opts.getData(), 0, "the host draws the state")
    end)
end)

test("a position tick makes no widget call and no new rows", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local rows, before, refreshes = rig.list.opts.getData(), calls, rig.refreshes
        rig.paint({ position = true, positionAt = true })
        assertEqual(calls, before)
        assertEqual(rig.refreshes, refreshes)
        assertEqual(rig.list.opts.getData(), rows)
        rig.paint({ title = true })
        assertEqual(rig.refreshes, refreshes + 1, "another song playing")
    end)
end)

test("the play button plays the list from the top", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        rig.now = rig.now + 1
        local play = rig.parent.children[2]
        play.scripts.OnClick(play)
        assertEqual(#rig.plays, 1)
        assertEqual(rig.plays[1][1], 3)
        assertEqual(rig.plays[1][2], 0)
        play.scripts.OnEnter(play)
        assertEqual(rig.tips[#rig.tips], "WOWIFY_PANE_PLAYLISTS_PLAY_TIP")
    end)
end)

test("the play button is greyed and inert with a reason while this player follows a host", function()
    With({ blocked = { host = "x" } }, function(rig)
        rig.build(); rig.paint(nil)
        rig.now = rig.now + 1
        local play = rig.parent.children[2]
        assertEqual(play.roundColour.r, 3, "the raised grey, not the accent")
        play.scripts.OnClick(play)
        assertEqual(#rig.plays, 0)
        play.scripts.OnEnter(play)
        assertEqual(rig.tips[#rig.tips], "locked by host")
        rig.blocked = nil
        play.scripts.OnEnter(play)
        assertEqual(play.roundColour.r, 6, "back to the accent once allowed")
        play.scripts.OnClick(play)
        assertEqual(#rig.plays, 1)
    end)
end)

test("a double click on song row n plays that song; a single click does nothing", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local rows = o.getData()
        local button = rig.button(rows[3])
        o.renderRow(button, rows[3], 3)
        button.scripts.OnDoubleClick(button)
        assertEqual(#rig.plays, 1)
        assertEqual(rig.plays[1][1], 3, "the list")
        assertEqual(rig.plays[1][2], 2, "song 3 is track 2")
        o.onClick(rows[3], 3, button)
        assertEqual(#rig.plays, 1)
        local stranger = rig.button(rows[3])
        stranger.ownerList = nil
        stranger.scripts.OnDoubleClick = button.scripts.OnDoubleClick
        stranger.scripts.OnDoubleClick(stranger)
        assertEqual(#rig.plays, 1, "a row another pane took over plays nothing")
        rig.blocked = { host = "x" }
        button.scripts.OnDoubleClick(button)
        assertEqual(#rig.plays, 1, "nor while following a host")
    end)
end)

test("a row sets its fonts before its text and shows number, title, artist and length", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local rows = o.getData()
        local button = rig.button(rows[1])
        o.renderRow(button, rows[1], 1)
        assertEqual(button.FLNum.text, "1")
        assertEqual(button.FLTitle.text, "Song 1")
        assertEqual(button.FLArtist.text, "Artist")
        assertEqual(button.FLLength.text, "2:05")
        assertEqual(button.FLTitle.textColour, 4, "plain title")
        o.renderRow(button, rows[2], 2)
        assertEqual(button.FLTitle.textColour, 6, "the playing song in the accent")
        assertEqual(button.FLNum.textColour, 6)
        o.renderRow(button, { type = "failed" }, 5)
        assertEqual(button.FLTitle.text, "FULLPLAYER_FAILED")
        assertEqual(button.FLNum.shown, false)
        o.renderRow(button, { type = "loading" }, 5)
        assertEqual(button.FLTitle.text, "FULLPLAYER_PAGE_LOADING")
    end)
end)

test("every kind of row is drawn without the list's divider, and only a hovered song gets the patch", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local rows = o.getData()
        local button = rig.button(rows[1])
        o.renderRow(button, rows[1], 1)
        assertEqual(rawget(button, "quiet"), true, "song row")
        assertEqual(rawget(button, "patch"), nil, "no patch at rest")
        local over = rig.button(rows[1], true)
        o.renderRow(over, rows[1], 1)
        assertEqual(type(rawget(over, "patch")), "table", "a hovered song has the rounded patch")
        rawset(button, "quiet", nil)
        o.renderRow(button, { type = "loading" }, 5)
        assertEqual(rawget(button, "quiet"), true, "status row")
        assertEqual(rawget(button, "patch"), nil, "a status row has no patch")
    end)
end)

test("the number gives way to the play icon while the pointer is over a song row", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local rows = o.getData()
        local button = rig.button(rows[1])
        o.renderRow(button, rows[1], 1)
        assertEqual(button.FLNum.shown, true)
        assertEqual(button.FLIcon.shown, false)
        button.hooks.OnEnter(button)
        assertEqual(button.FLNum.shown, false)
        assertEqual(button.FLIcon.shown, true)
        button.hooks.OnLeave(button)
        assertEqual(button.FLNum.shown, true)
        local over = rig.button(rows[1], true)
        o.renderRow(over, rows[1], 1)
        assertEqual(over.FLIcon.shown, true, "a row bound under the pointer starts lit")
    end)
end)

test("the last visible song feeds the library; held and loading states do not", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        o.onLastVisible(3, o.getData())
        assertEqual(rig.lastVisible[#rig.lastVisible], 3)
        assertEqual(rig.viewRows[#rig.viewRows], 8, "400 units of 52")
        local before = #rig.lastVisible
        rig.page.Paint({ openList = true }, rig.state, rig.address, "held", { rows = Songs(2) })
        o.onLastVisible(2, o.getData())
        assertEqual(#rig.lastVisible, before)
        rig.paint({ openList = true })
        rig.state.libraryRev = 0
        o.onLastVisible(2, o.getData())
        assertEqual(#rig.lastVisible, before, "no library")
    end)
end)

test("showing the page again reports the visible rows again", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local before = rig.refreshes
        rig.page.Show({ kind = "list", item = 5 }, { columns = 3 })
        rig.paint(nil)
        assertEqual(rig.refreshes, before + 1, "the list is refreshed, which reports the last visible row")
        rig.paint({ position = true })
        assertEqual(rig.refreshes, before + 1)
        assertEqual(rig.list.opts.getViewKey(), 5, "the new list starts at the top")
    end)
end)

test("the view is the open list when it is this one, else a wait", function()
    With(nil, function(rig)
        rig.build()
        rig.state.openList = { item = 3 }
        assertEqual(rig.page.View(rig.state, rig.address), rig.view)
        rig.state.openList = { item = 9 }
        local v = rig.page.View(rig.state, rig.address)
        assertEqual(#v.rows, 0)
        assertEqual(v.loading, true)
        rig.state.openList = nil
        assertEqual(rig.page.View(rig.state, rig.address).loading, true)
    end)
end)

test("building twice parents the page to the new holder", function()
    With(nil, function(rig)
        rig.build()
        local first = rig.list.parent
        rig.build()
        assertEqual(rig.list.parent, rig.parent)
        assertEqual(rig.list.parent ~= first, true)
    end)
end)

-- ---- a list opened from search ------------------------------------------------------

local function SearchRig(rig)
    rig.address = { kind = "searchList", query = "abba", item = 5, name = "Album A", sub = "2020",
        kindRow = P.ROW_ALBUM, art = 2 }
    rig.state.search = { query = "abba", rev = 4, open = { item = 5, name = "Album A", kind = P.ROW_ALBUM } }
    rig.searchView = { mode = "detail", rows = Songs(3), loading = false, failed = false, query = "abba" }
    rig.header = { title = "Album A", sub = "2020", kind = P.ROW_ALBUM, art = 2, artItem = 5, meta = 3 }
end

test("repaint rule for a search list: the Search model and the playing song, not the library", function()
    local S = Pure().ShouldRepaint
    assertEqual(S({ search = true }, "searchList"), true)
    assertEqual(S({ title = true }, "searchList"), true)
    assertEqual(S({ library = true, openList = true }, "searchList"), false)
    assertEqual(S({ search = true }, "list"), false)
    assertEqual(S({ openList = true }, "list"), true)
end)

test("a search list reads the Search model and never calls a Library function", function()
    With(nil, function(rig)
        SearchRig(rig)
        local view = rig.page.View(rig.state, rig.address)
        assertEqual(view, rig.searchView)
        rig.build()
        rig.now = rig.now + 1
        rig.page.Paint(nil, rig.state, rig.address, "rows", view)
        local o = rig.list.opts
        local data = o.getData()
        assertEqual(#data, 3)
        assertEqual(data[1].title, "Song 1")
        -- the play button starts the first song, a double click that song, both through Search.Play
        local play
        for _, child in ipairs(rig.parent.children) do
            if child.scripts.OnClick then play = child end
        end
        play.scripts.OnClick(play)
        assertEqual(#rig.searchPlays, 1)
        assertEqual(rig.searchPlays[1][1], 5)
        assertEqual(rig.searchPlays[1][2], 0)
        assertEqual(rig.searchPlays[1][3], P.SEARCH_ACT_PLAY)
        local button = rig.button(data[2])
        o.renderRow(button, data[2], 2)
        button.scripts.OnDoubleClick(button)
        assertEqual(rig.searchPlays[2][2], 1)
        o.onLastVisible(2, data)
        assertEqual(rig.searchVisible[#rig.searchVisible], 2)
        assertEqual(rig.libraryCalls, 0)
        assertEqual(#rig.lastVisible, 0)
        assertEqual(#rig.viewRows, 0)
    end)
end)

test("a search list waits for the songs of its own row and query", function()
    With(nil, function(rig)
        SearchRig(rig)
        rig.state.search.open.item = 6
        local wait = rig.page.View(rig.state, rig.address)
        assertEqual(wait.loading, true)
        assertEqual(#wait.rows, 0)
        rig.state.search.open.item = 5
        rig.state.search.query = "other"
        assertEqual(rig.page.View(rig.state, rig.address).loading, true)
        rig.state.search = nil
        assertEqual(rig.page.View(rig.state, rig.address).loading, true)
        assertEqual(rig.libraryCalls, 0)
    end)
end)

test("a search list waits for a list of its own name and kind, not just its row number", function()
    With(nil, function(rig)
        SearchRig(rig)
        assertEqual(rig.page.View(rig.state, rig.address), rig.searchView)
        rig.state.search.open.name = "Another album"
        assertEqual(rig.page.View(rig.state, rig.address).loading, true, "another list at the same row")
        rig.state.search.open.name = "Album A"
        rig.state.search.open.kind = P.ROW_PLAYLIST
        assertEqual(rig.page.View(rig.state, rig.address).loading, true, "another kind")
        rig.state.search.open.kind = P.ROW_ALBUM
        assertEqual(rig.page.View(rig.state, rig.address), rig.searchView)
        rig.address.kindRow = nil
        rig.state.search.open.kind = P.ROW_PLAYLIST
        assertEqual(rig.page.View(rig.state, rig.address), rig.searchView, "no kind named: the name decides")
    end)
end)

test("held rows are not playable: neither the play button nor a song, in either source", function()
    With(nil, function(rig)
        rig.build()
        rig.now = rig.now + 1
        rig.paint(nil, "held")
        local o = rig.list.opts
        local rows = o.getData()
        assertEqual(#rows, 4, "the held songs are drawn")
        local button = rig.button(rows[2])
        o.renderRow(button, rows[2], 2)
        button.scripts.OnDoubleClick(button)
        local play = rig.parent.children[2]
        play.scripts.OnClick(play)
        assertEqual(#rig.plays, 0)
        rig.paint(nil, "rows")
        button.scripts.OnDoubleClick(button)
        assertEqual(#rig.plays, 1, "playable once the live rows are there")
    end)
    With(nil, function(rig)
        SearchRig(rig)
        rig.build()
        rig.now = rig.now + 1
        rig.page.Paint(nil, rig.state, rig.address, "held", rig.searchView)
        local o = rig.list.opts
        local rows = o.getData()
        local button = rig.button(rows[2])
        o.renderRow(button, rows[2], 2)
        button.scripts.OnDoubleClick(button)
        for _, child in ipairs(rig.parent.children) do
            if child.scripts.OnClick then child.scripts.OnClick(child) end
        end
        assertEqual(#rig.searchPlays, 0)
    end)
end)

test("a search list's scroll key follows the result set and the row, and a blocked play is refused", function()
    With({ blocked = "host" }, function(rig)
        SearchRig(rig)
        rig.build()
        local key = rig.list.opts.getViewKey()
        rig.state.search.rev = 5
        assertEqual(rig.list.opts.getViewKey() ~= key, true)
        rig.page.Paint(nil, rig.state, rig.address, "rows", rig.searchView)
        local data = rig.list.opts.getData()
        local button = rig.button(data[1])
        rig.list.opts.renderRow(button, data[1], 1)
        button.scripts.OnDoubleClick(button)
        assertEqual(#rig.searchPlays, 0)
    end)
end)

test("going from a library list to a search list and back switches the source", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local libraryKey = rig.list.opts.getViewKey()
        SearchRig(rig)
        rig.page.Show(rig.address, { columns = 3 })
        rig.page.Paint(nil, rig.state, rig.address, "rows", rig.searchView)
        assertEqual(rig.list.opts.getViewKey(), "4:5")
        local before = rig.libraryCalls
        rig.list.opts.onLastVisible(1, rig.list.opts.getData())
        assertEqual(rig.libraryCalls, before)
        rig.address = { kind = "list", item = 3 }
        rig.page.Show(rig.address, { columns = 3 })
        assertEqual(rig.list.opts.getViewKey(), libraryKey)
    end)
end)

-- ---- hidden, blocked, double click ---------------------------------------------------

test("a hidden page does nothing for a theme, a layout or a visible-row report", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        rig.page.Hide()
        local refreshes, visible, viewRows = rig.refreshes, #rig.lastVisible, #rig.viewRows
        rig.page.Theme({ name = "other", headerBg = { from = { r = 1 }, to = { r = 2 } } })
        rig.page.Layout({ columns = 5 })
        rig.list.opts.onLastVisible(3, rig.list.opts.getData())
        assertEqual(rig.refreshes, refreshes, "no list refresh")
        assertEqual(#rig.lastVisible, visible, "no visible-row report")
        assertEqual(#rig.viewRows, viewRows)
        rig.page.Show(rig.address, { columns = 3 })
        rig.paint(nil)
        assertEqual(rig.refreshes, refreshes + 1, "painted when shown again")
    end)
end)

test("hiding the page reports no view rows, so the sidebar's count stands", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        rig.page.Hide()
        assertEqual(rig.viewRows[#rig.viewRows], 0)
        assertEqual(rig.viewSource, "list")
    end)
end)

test("the play button follows the Listen Along role on a full repaint, tooltip included", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local play = rig.parent.children[2]
        play.scripts.OnEnter(play)
        assertEqual(play.roundColour.r, 6)
        assertEqual(rig.tips[#rig.tips], "WOWIFY_PANE_PLAYLISTS_PLAY_TIP")
        rig.blocked = { host = "x" } -- the role changed; the shell repaints everything
        rig.paint(nil)
        assertEqual(play.roundColour.r, 3, "greyed without a hover or a click")
        assertEqual(rig.tips[#rig.tips], "locked by host", "the open tooltip says why")
        rig.blocked = nil
        rig.paint(nil)
        assertEqual(play.roundColour.r, 6)
        assertEqual(rig.tips[#rig.tips], "WOWIFY_PANE_PLAYLISTS_PLAY_TIP")
    end)
end)

test("a click on the play button right after the page was shown is the second click of a double click", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local play = rig.parent.children[2]
        rig.now = rig.now + 0.2
        play.scripts.OnClick(play)
        assertEqual(#rig.plays, 0, "ignored")
        rig.now = rig.now + 0.2
        play.scripts.OnClick(play)
        assertEqual(#rig.plays, 1)
        rig.page.Show({ kind = "list", item = 4 }, { columns = 3 })
        rig.now = rig.now + 0.1
        play.scripts.OnClick(play)
        assertEqual(#rig.plays, 1, "also after a new list was shown in the page")
    end)
end)

test("a theme painted gradient goes through the published painter when there is one", function()
    With({ publishedGradient = true }, function(rig)
        rig.build()
        assertEqual(rig.gradientPainted, true)
    end)
end)

test("a failed build leaves the page unbuilt: handlers do nothing", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        rig.failCreate = true
        assertEqual(pcall(rig.page.Build, NewFrame("Frame")), false)
        local refreshes = rig.refreshes
        rig.page.Theme({ name = "t" })
        rig.page.Show(rig.address, { columns = 3 })
        rig.paint(nil)
        rig.page.Hide()
        assertEqual(rig.refreshes, refreshes)
    end)
end)

-- ---- song pictures ---------------------------------------------------------------------

-- Rows of a list that has pictures: `art` is a file number, 0 for "answered, none", nil for "not
-- answered"; a whole new rows table each call, like a fold of pictures makes.
local function PictureView(n, pictures)
    local rows = {}
    for i = 1, n do
        local r = { title = "Song " .. i, artist = "Artist", duration = 125 }
        if pictures[i] then r.art, r.cell = pictures[i][1], pictures[i][2] end
        rows[i] = r
    end
    return { mode = "detail", rows = rows, loading = false, failed = false, total = n, songArt = true }
end

-- A fold: the same list, `pictures` of its rows replaced by rows that carry a picture.
local function Fold(view, pictures)
    local rows = {}
    for i = 1, #view.rows do rows[i] = view.rows[i] end
    for i, p in pairs(pictures) do
        local old = view.rows[i]
        rows[i] = { title = old.title, artist = old.artist, duration = old.duration, art = p[1], cell = p[2] }
    end
    return { mode = "detail", rows = rows, loading = view.loading, failed = view.failed, total = view.total,
        songArt = view.songArt }
end

-- Counts the texture calls of a button's picture square.
local function CountCalls(cover)
    local counts = { texture = 0, coords = 0 }
    local setTexture, setCoords = cover.SetTexture, cover.SetTexCoord
    cover.SetTexture = function(self, t) counts.texture = counts.texture + 1; return setTexture(self, t) end
    cover.SetTexCoord = function(self, ...) counts.coords = counts.coords + 1; return setCoords(self, ...) end
    return counts
end

test("the text starts further right only when the list has pictures, by the square and its gap", function()
    local PageList = Pure()
    assertEqual(PageList.TextLeft(false), 56, "as before")
    assertEqual(PageList.TextLeft(nil), 56, "no room is no room")
    assertEqual(PageList.TextLeft(true), 56 + PageList.COVER_ROW + PageList.COVER_GAP)
    assertEqual(PageList.COVER_ROW, 52 - 2 * PageList.COVER_PAD, "the row height less the padding")
end)

test("rows carry the picture and whether the list has room for it", function()
    With(nil, function(rig)
        rig.view = PictureView(3, { { 2, 5 }, { 0, 0 } })
        rig.build(); rig.paint(nil)
        local rows = rig.list.opts.getData()
        assertEqual(rows[1].art, 2); assertEqual(rows[1].cell, 5); assertEqual(rows[1].room, true)
        assertEqual(rows[2].art, 0)
        assertEqual(rows[3].art, nil); assertEqual(rows[3].room, true, "a row not answered keeps its square")
        rig.view = { rows = Songs(2), loading = false, failed = false }
        rig.paint({ openList = true })
        assertEqual(rig.list.opts.getData()[1].room, false)
    end)
end)

test("a song row draws its picture once and sets nothing while the same picture is bound again", function()
    With(nil, function(rig)
        rig.view = PictureView(4, { { 2, 5 }, { 2, 6 }, { 0, 0 } })
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local rows = o.getData()
        local button = rig.button(rows[1])
        o.renderRow(button, rows[1], 1)
        assertEqual(button.FLAnchorKey, "trackRoom")
        assertEqual(button.FLCover.shown, true)
        assertEqual(button.FLCover.texture, "art2")
        local counts = CountCalls(button.FLCover)
        o.renderRow(button, rows[1], 1)
        o.renderRow(button, rows[1], 1)
        assertEqual(counts.texture, 0, "no SetTexture for an unchanged picture")
        assertEqual(counts.coords, 0, "no SetTexCoord for an unchanged picture")
        o.renderRow(button, rows[2], 2)
        assertEqual(counts.texture, 0, "another cell of the same file keeps the texture")
        assertEqual(counts.coords, 1, "and moves the coordinates")
    end)
end)

test("a recycled row never keeps the previous song's picture", function()
    With(nil, function(rig)
        rig.view = PictureView(5, { { 2, 5 }, { 0, 0 } })
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local rows = o.getData()
        local button = rig.button(rows[1])
        o.renderRow(button, rows[1], 1)
        assertEqual(button.FLCover.shown, true)
        o.renderRow(button, rows[2], 2)
        assertEqual(button.FLCover.shown, false, "answered, no picture: the square stays empty")
        assertEqual(rawget(button.FLCover, "texture"), nil)
        o.renderRow(button, rows[1], 1)
        assertEqual(button.FLCover.shown, true)
        o.renderRow(button, rows[3], 3)
        assertEqual(button.FLCover.shown, false, "not answered yet")
        assertEqual(rawget(button.FLCover, "texture"), nil)
        o.renderRow(button, rows[1], 1)
        o.renderRow(button, { type = "loading" }, 6)
        assertEqual(button.FLCover.shown, false, "a status row has no picture")
        assertEqual(button.FLAnchorKey, "status")
        o.renderRow(button, rows[1], 1)
        assertEqual(button.FLCover.texture, "art2", "and the picture is drawn again when it returns")
    end)
end)

test("a list with no pictures draws rows as before: no square, text at the old place", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local rows = o.getData()
        local button = rig.button(rows[1])
        o.renderRow(button, rows[1], 1)
        assertEqual(button.FLAnchorKey, "track")
        assertEqual(button.FLCover.shown, false)
        assertEqual(rawget(button.FLCover, "texture"), nil)
    end)
end)

test("a fold of pictures patches the rows and draws again only the visible rows that changed", function()
    With(nil, function(rig)
        rig.view = PictureView(6, { { 2, 1 } })
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local data = o.getData()
        local rebuilds = rig.rebuilds
        local on = {}
        for _, index in ipairs({ 1, 2, 3 }) do
            local b = rig.button(data[index])
            function b:GetElementData() return { data = data[index], index = index } end
            o.renderRow(b, data[index], index)
            rig.list.ScrollBox.frames[#rig.list.ScrollBox.frames + 1] = b
            on[index] = b
        end
        rig.view = Fold(rig.view, { [2] = { 3, 4 }, [5] = { 3, 4 } })
        rig.paint({ openList = true })
        assertEqual(o.getData(), data, "the very same rows")
        assertEqual(rig.rebuilds, rebuilds, "the data provider is not built again")
        assertEqual(#rig.rebinds, 1, "row 5 is off screen, rows 1 and 3 did not change")
        assertEqual(rig.rebinds[1], 2)
        assertEqual(on[2].FLCover.texture, "art3")
        assertEqual(data[5].art, 3, "the row off screen holds the picture for when it scrolls in")
        assertEqual(on[1].FLCover.texture, "art2")
    end)
end)

test("the page is rebuilt when the pictures start, the length, the mode or the list changes", function()
    With(nil, function(rig)
        rig.view = { mode = "detail", rows = Songs(6), loading = false, failed = false, total = 6 }
        rig.build(); rig.paint(nil)
        local data = rig.list.opts.getData()
        local rebuilds = rig.rebuilds
        rig.view = PictureView(6, { { 2, 1 } })
        rig.paint({ openList = true })
        assertEqual(rig.list.opts.getData() ~= data, true, "songArt flipped: new rows")
        assertEqual(rig.rebuilds, rebuilds + 1)
        rebuilds = rig.rebuilds
        rig.view = PictureView(7, { { 2, 1 } })
        rig.paint({ openList = true })
        assertEqual(rig.rebuilds, rebuilds + 1, "another length")
        rebuilds = rig.rebuilds
        rig.state.title = "Song 5"
        rig.paint({ title = true })
        assertEqual(rig.rebuilds, rebuilds, "the playing mark moves in place, nothing is rebuilt")
        rebuilds = rig.rebuilds
        rig.address = { kind = "list", item = 4 }
        rig.page.Show(rig.address, { columns = 3 })
        rig.state.openList = { item = 4 }
        rig.view = Fold(rig.view, { [3] = { 4, 4 } })
        rig.paint({ openList = true })
        assertEqual(rig.rebuilds, rebuilds + 1, "another list shown")
        rebuilds = rig.rebuilds
        rig.view = Fold(rig.view, { [1] = { 4, 5 } })
        rig.view.total = 9
        rig.paint({ openList = true })
        assertEqual(rig.rebuilds, rebuilds + 1, "another total")
    end)
end)

test("a row of another song in a fold builds the rows again", function()
    With(nil, function(rig)
        rig.view = PictureView(4, { { 2, 1 } })
        rig.build(); rig.paint(nil)
        local data, rebuilds = rig.list.opts.getData(), rig.rebuilds
        local next = Fold(rig.view, { [2] = { 3, 3 } })
        next.rows[2].title = "Another"
        rig.view = next
        rig.paint({ openList = true })
        assertEqual(rig.list.opts.getData() ~= data, true)
        assertEqual(rig.rebuilds, rebuilds + 1)
        assertEqual(rig.list.opts.getData()[2].title, "Another")
    end)
end)

test("the Full Player reports every last visible row under its own name", function()
    With(nil, function(rig)
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        o.onLastVisible(3, o.getData())
        o.onLastVisible(4, o.getData())
        assertEqual(#rig.reporters, 2)
        for i = 1, #rig.reporters do assertEqual(rig.reporters[i], "full", "report " .. i) end
    end)
    With(nil, function(rig)
        SearchRig(rig)
        rig.build()
        rig.page.Paint(nil, rig.state, rig.address, "rows", rig.page.View(rig.state, rig.address))
        local o = rig.list.opts
        o.onLastVisible(2, o.getData())
        assertEqual(#rig.reporters, 1)
        assertEqual(rig.reporters[1], "full", "a list opened from search")
    end)
end)

test("a list opened from search tells the Search model how many rows the page shows", function()
    With(nil, function(rig)
        SearchRig(rig)
        rig.build()
        rig.page.Paint(nil, rig.state, rig.address, "rows", rig.page.View(rig.state, rig.address))
        local o = rig.list.opts
        o.onLastVisible(2, o.getData())
        assertEqual(rig.searchViewRows[#rig.searchViewRows], 8, "400 units of 52")
        assertEqual(#rig.viewRows, 0, "not the library's count")
    end)
end)

test("a button that changed owner and came back shows the song picture again", function()
    With(nil, function(rig)
        rig.view = PictureView(4, { { 2, 5 } })
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local rows = o.getData()
        -- A button the way the pane meets it: no owner yet, and the pane hides its regions
        -- when the owner changes.
        local button = rig.button(rows[1])
        button.ownerList = nil
        rawset(button, "Hover", false); rawset(button, "Pressed", false); rawset(button, "Divider", false)
        function button:GetRegions() return self.FLCover, self.FLTitle end
        local bind = rig.paneList.BindButtonToList
        o.renderRow(button, rows[1], 1, bind(button, rig.list))
        assertEqual(button.FLCover.shown, true)
        bind(button, { another = true }) -- the sidebar takes it: every region is hidden
        assertEqual(button.FLCover.shown, false)
        o.renderRow(button, rows[1], 1, bind(button, rig.list))
        assertEqual(button.FLCover.shown, true, "the picture is back")
        assertEqual(button.FLCover.texture, "art2")
    end)
end)

test("the Title heading follows the text start when the list gains pictures, once", function()
    With(nil, function(rig)
        rig.view = { mode = "detail", rows = Songs(6), loading = false, failed = false, total = 6 }
        rig.build()
        local heading
        for _, child in ipairs(rig.parent.children) do
            for _, region in ipairs(child.children or {}) do
                if region.text == "FULLPLAYER_COL_TITLE" then heading = region end
            end
        end
        local points = {}
        function heading:ClearAllPoints() points[#points + 1] = "clear" end
        function heading:SetPoint(_, _, _, x) points[#points + 1] = x end
        rig.paint(nil)
        assertEqual(#points, 0, "a list without pictures leaves it where it was")
        rig.view = PictureView(6, { { 2, 1 } })
        rig.paint({ openList = true })
        assertEqual(points[1], "clear")
        assertEqual(points[2], rig.ns.PageList.TextLeft(true))
        rig.view = Fold(rig.view, { [2] = { 3, 4 } })
        rig.paint({ openList = true })
        assertEqual(#points, 2, "not again while the room stays")
        rig.view = { mode = "detail", rows = Songs(6), loading = false, failed = false, total = 6 }
        rig.paint({ openList = true })
        assertEqual(points[4], rig.ns.PageList.TextLeft(false), "back where it was")
    end)
end)

test("another song playing moves the playing marker in two rows of a long list and builds nothing", function()
    With(nil, function(rig)
        rig.view = PictureView(5000, {})
        rig.state.title, rig.state.artist = "Song 2", "Artist"
        rig.build(); rig.paint(nil)
        local o = rig.list.opts
        local data = o.getData()
        local tables = {}
        for i = 1, #data do tables[i] = data[i] end
        local on = {}
        for _, index in ipairs({ 1, 2, 3, 4 }) do
            local b = rig.button(data[index])
            function b:GetElementData() return { data = data[index], index = index } end
            o.renderRow(b, data[index], index)
            rig.list.ScrollBox.frames[#rig.list.ScrollBox.frames + 1] = b
            on[index] = b
        end
        assertEqual(on[2].FLTitle.textColour, 6, "song 2 is playing")
        local rebuilds, songs = rig.rebuilds, 0
        local build = rig.ns.Rows.Songs
        rig.ns.Rows.Songs = function(...) songs = songs + 1; return build(...) end
        rig.state.title = "Song 4"
        rig.paint({ title = true })
        assertEqual(songs, 0, "no row is built")
        assertEqual(rig.rebuilds, rebuilds, "the provider is kept")
        assertEqual(o.getData(), data, "the same rows")
        for i = 1, #data do
            if data[i] ~= tables[i] then error("row " .. i .. " is a new table") end
        end
        assertEqual(data[2].isPlaying, false)
        assertEqual(data[4].isPlaying, true)
        assertEqual(#rig.rebinds, 2, "two visible rows drawn again")
        assertEqual(on[2].FLTitle.textColour, 4, "the old one lost its accent")
        assertEqual(on[4].FLTitle.textColour, 6, "the new one has it")
        rig.rebinds = {}
        rig.state.title = "Not in the list"
        rig.paint({ title = true })
        assertEqual(data[4].isPlaying, false)
        assertEqual(#rig.rebinds, 1)
        rig.paint({ title = true })
        assertEqual(#rig.rebinds, 1, "nothing moves when nothing changed")
    end)
end)
