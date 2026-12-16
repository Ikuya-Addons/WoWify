-- tests/fullplayer_harness_spec.lua -- spec for addon/WoWify_FullPlayer/UI/Harness.lua, the
-- demo harness that fills the Full Player window with invented data. The rig loads the main
-- addon's real State, Protocol, Search, Player, Browser, Themes and Views, and the sub-addon's
-- real logic files and window shell, so the scenarios run against the real page controller
-- and the real row builders. Frames come from the stub CreateFrame: nothing here draws
-- anything, and the content modules (top bar, sidebar, pages, bottom bar) are not loaded.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local ROOT = WOWIFY_REPO_ROOT .. "/addon/"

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

local function FakeGroup()
    local group = { scripts = {} }
    function group:SetScript(name, fn) self.scripts[name] = fn end
    function group:CreateAnimation()
        return setmetatable({}, { __index = function(t) return function() return t end end })
    end
    function group:Play() end
    function group:Stop() end
    function group:SetToFinalAlpha() end
    return group
end

local CurrentRig

-- A main addon with its real pure modules, a window shell, and the harness. `options.apiVersion`
-- makes the sub-addon refuse to start.
local function NewRig(options)
    options = options or {}
    local rig = { printed = {}, frames = {}, named = {} }
    CurrentRig = rig
    local realCreateFrame = CreateFrame

    local function WrapCreate(frameType, name, parent, template)
        local frame = realCreateFrame(frameType, name, parent, template)
        rig.frames[#rig.frames + 1] = frame
        if name then rig.named[name] = frame end
        function frame:GetLeft() return nil end
        function frame:GetBottom() return nil end
        function frame:GetRight() return nil end
        function frame:GetTop() return nil end
        function frame:SetResizeBounds() end
        function frame:CreateAnimationGroup() return FakeGroup() end
        return frame
    end
    local uiParent = realCreateFrame("Frame", nil, nil)
    function uiParent:GetWidth() return 1920 end
    function uiParent:GetHeight() return 1080 end

    rig.restore = SetGlobals({
        CreateFrame = WrapCreate,
        UIParent = uiParent,
        UISpecialFrames = {},
        SlashCmdList = {},
        SLASH_WOWIFYFULL1 = false,
        WoWifyFullPlayerDB = nil,
        WoWifyFullPlayerFrame = false,
        WoWify = false,
        print = function(text) rig.printed[#rig.printed + 1] = tostring(text) end,
        DEFAULT_CHAT_FRAME = { AddMessage = function() end },
    })
    rawset(_G, "WoWifyFullPlayerFrame", nil)
    rawset(_G, "WoWify", nil)

    -- The main addon.
    local main = { Link = {} }
    for _, path in ipairs({
        "WoWify/Locales/enUS.lua", "WoWify/Link/Protocol.lua", "WoWify/State.lua", "WoWify/Link/Search.lua",
        "WoWify/Views.lua", "WoWify/UI/Themes.lua", "WoWify/UI/Player.lua", "WoWify/UI/Browser.lua",
    }) do
        assert(loadfile(ROOT .. path))("WoWify", main)
    end
    local api
    api = {
        apiVersion = options.apiVersion or 2,
        State = main.State, Link = main.Link, Themes = main.Themes, Player = main.Player,
        Browser = main.Browser, Views = main.Views, L = main.L, Panes = {},
        GetDB = function() return {} end,
        FullPlayer = {
            Register = function(impl) rig.impl = impl end,
            NoteOpen = function() end,
        },
        Widgets = {
            SetHairline = function() end, RefreshHairlines = function() end, StackWindow = function() end,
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
    rawset(_G, "WoWify", api)
    rig.api, rig.main = api, main

    -- The sub-addon.
    local ns = {}
    for _, path in ipairs({
        "WoWify_FullPlayer/Locales/enUS.lua", "WoWify_FullPlayer/Logic/Nav.lua",
        "WoWify_FullPlayer/Logic/PageCache.lua", "WoWify_FullPlayer/Logic/Layout.lua",
        "WoWify_FullPlayer/Logic/Panel.lua", "WoWify_FullPlayer/Logic/Transition.lua",
        "WoWify_FullPlayer/Logic/Rows.lua",
        "WoWify_FullPlayer/Logic/Pages.lua", "WoWify_FullPlayer/Logic/Budget.lua",
        "WoWify_FullPlayer/Logic/Timing.lua", "WoWify_FullPlayer/UI/Window.lua",
    }) do
        assert(loadfile(ROOT .. path))("WoWify_FullPlayer", ns)
    end
    assert(loadfile(ROOT .. "WoWify_FullPlayer/Core.lua"))("WoWify_FullPlayer", ns)
    rig.ns = ns
    -- Core.lua's event frame is the last frame made while loading the sub-addon.
    rig.coreFrame = rig.frames[#rig.frames]
    -- The harness is the last file of its scratch copy and takes the command over from Core.
    assert(loadfile(ROOT .. "WoWify_FullPlayer/UI/Harness.lua"))("WoWify_FullPlayer", ns)
    return rig
end

-- A rig whose sub-addon has been started the way the client does: its own ADDON_LOADED.
local function Loaded(options)
    local rig = NewRig(options)
    rig.coreFrame.scripts.OnEvent(rig.coreFrame, "ADDON_LOADED", "WoWify_FullPlayer")
    return rig
end

local function T(name, fn)
    test(name, function()
        local ok, err = pcall(fn)
        if CurrentRig then CurrentRig.restore(); CurrentRig = nil end
        if not ok then error(err, 0) end
    end)
end

local NAMES = {
    "library", "list", "album", "liked", "search", "artist", "related", "searchlist", "empty", "loading",
    "failed", "slow", "locked", "nosearch", "novolume", "budget", "paused",
}
local KIND = {
    library = "library", list = "list", album = "list", liked = "list", search = "search", artist = "artist",
    related = "artist", searchlist = "searchList", empty = "library", loading = "library", failed = "library",
    slow = "list", locked = "list", nosearch = "library", novolume = "library", budget = "library",
    paused = "library",
}

-- A "|" is only ever there as a pair.
local function Escaped(text)
    return (tostring(text):gsub("||", "")):find("|", 1, true) == nil
end

local function Strings(rows, out)
    for _, row in ipairs(rows) do
        for _, key in ipairs({ "name", "sub", "title", "artist" }) do
            if row[key] ~= nil then out[#out + 1] = row[key] end
        end
    end
    return out
end

-- ============================================================================

T("the scenarios are listed in order", function()
    local rig = Loaded()
    local names = rig.ns.Harness.Scenarios()
    assertEqual(#names, #NAMES, "count")
    for i, name in ipairs(NAMES) do assertEqual(names[i], name, "name " .. i) end
end)

T("loading the file does nothing and registers the slash command", function()
    local rig = Loaded()
    assertEqual(rig.ns.api, rig.api, "api untouched")
    assertEqual(rig.ns.Window.IsOpen(), false, "closed")
    assertEqual(type(SlashCmdList.WOWIFYFULL), "function", "handler")
    assertEqual(SLASH_WOWIFYFULL1, "/wowifyfull", "command")
end)

for _, name in ipairs(NAMES) do
    T("scenario " .. name .. " runs and leaves the window open on a " .. KIND[name] .. " page", function()
        local rig = Loaded()
        local ok, reason = rig.ns.Harness.Run(name)
        assertEqual(ok, true, "ran: " .. tostring(reason) .. " " .. table.concat(rig.printed, " / "))
        assertEqual(rig.ns.Window.IsOpen(), true, "open")
        assertEqual(rig.ns.pages:Current().kind, KIND[name], "page kind")
        assertEqual(rig.named.WoWifyFullPlayerFrame:IsShown(), true, "shown")
        assertEqual(#rig.printed, 0, "nothing printed")
    end)
end

T("the fixture library has 60 rows and every row has what the sidebar needs", function()
    local rig = Loaded()
    local H = rig.ns.Harness
    assertEqual(H.Run("library"), true, "ran")
    local P = rig.api.Link.Protocol
    local rows = rig.api.State.Get().library.rows
    assertEqual(#rows, 60, "rows")
    assertEqual(rows[1].kind, P.ROW_LIKED, "Liked Songs first")
    local playlists, albums, long, piped = 0, 0, false, false
    for i, row in ipairs(rows) do
        assert(type(row.name) == "string" and row.name ~= "", "name " .. i)
        assert(type(row.sub) == "string", "sub " .. i)
        assert(type(row.count) == "number", "count " .. i)
        assertEqual(row.art, nil, "no cover " .. i)
        if row.kind == P.ROW_PLAYLIST then playlists = playlists + 1 end
        if row.kind == P.ROW_ALBUM then albums = albums + 1 end
        if #row.name > 70 then long = true end
        if row.name:find("||", 1, true) then piped = true end
    end
    assertEqual(playlists, 39, "playlists")
    assertEqual(albums, 20, "albums")
    assertEqual(long, true, "a long name")
    assertEqual(piped, true, "a name with a pipe")
    local view = rig.ns.api.Link.Library.IndexView(rig.api.State.Get())
    local side = rig.ns.Rows.Sidebar(view, nil, P)
    assertEqual(#side, 60, "sidebar rows")
    for i, entry in ipairs(side) do
        assertEqual(entry.type, "item", "type " .. i)
        assertEqual(entry.item, i - 1, "item " .. i)
        assertEqual(entry.name, rows[i].name, "name " .. i)
        assertEqual(entry.kind, rows[i].kind, "kind " .. i)
        assertEqual(entry.sub, rows[i].sub, "sub " .. i)
    end
    local chips = rig.ns.Rows.Chips(view, P, rig.api.L)
    assertEqual(#chips, 2, "both chips")
end)

T("list shows 120 songs through Rows.Songs, the playing one marked", function()
    local rig = Loaded()
    assertEqual(rig.ns.Harness.Run("list"), true, "ran")
    local state = rig.api.State.Get()
    assertEqual(state.openList.status, "ok", "answered")
    local view = rig.ns.api.Link.Library.View(state)
    assertEqual(view.mode, "detail", "mode")
    assertEqual(view.loading, false, "complete")
    local rows = rig.ns.Rows.Songs(view, { title = state.title, artist = state.artist })
    assertEqual(#rows, 120, "songs")
    local marked = 0
    for _, row in ipairs(rows) do
        assertEqual(row.type, "track", "type")
        if row.isPlaying then marked = marked + 1 end
    end
    assertEqual(marked, 1, "one playing")
    assertEqual(rig.ns.pages:Header().meta, 120, "header count")
end)

T("album and liked open lists of the stated sizes", function()
    local rig = Loaded()
    assertEqual(rig.ns.Harness.Run("album"), true, "album")
    assertEqual(#rig.api.State.Get().openList.rows, 12, "album songs")
    assertEqual(rig.api.State.Get().openList.kind, rig.api.Link.Protocol.ROW_ALBUM, "album kind")
    assertEqual(rig.ns.Harness.Run("liked"), true, "liked")
    assertEqual(#rig.api.State.Get().openList.rows, 120, "liked songs")
end)

T("search produces songs, artists, albums and playlists through Rows.Results", function()
    local rig = Loaded()
    assertEqual(rig.ns.Harness.Run("search"), true, "ran")
    local P = rig.api.Link.Protocol
    local view = rig.ns.api.Link.Search.View(rig.api.State.Get())
    assertEqual(view.mode, "results", "mode")
    local rows = rig.ns.Rows.Results(view, 4, false, P, rig.api.L)
    local headers, songs, tiles = {}, 0, 0
    for _, row in ipairs(rows) do
        if row.type == "header" then headers[#headers + 1] = row.text end
        if row.type == "song" then songs = songs + 1 end
        if row.type == "tiles" then tiles = tiles + #row.tiles end
    end
    assertEqual(#headers, 4, "four sections")
    assertEqual(headers[1], rig.api.L.WOWIFY_SEARCH_SONGS, "songs heading")
    assertEqual(songs, 5, "songs")
    assertEqual(tiles, 4 + 6 + 4, "artist, album and playlist tiles")
    assertEqual(rig.ns.pages:Header().title, rig.ns.Harness.Fixture.QUERY, "the query is the title")
end)

T("artist shows an artist page with related artists", function()
    local rig = Loaded()
    assertEqual(rig.ns.Harness.Run("artist"), true, "ran")
    local P = rig.api.Link.Protocol
    local view = rig.ns.api.Link.Search.View(rig.api.State.Get())
    assertEqual(view.depth, 1, "depth")
    local rows = rig.ns.Rows.Results(view, 4, true, P, rig.api.L)
    local seen = {}
    for _, row in ipairs(rows) do
        if row.type == "header" then seen[row.text] = true end
    end
    assertEqual(seen[rig.api.L.WOWIFY_SEARCH_TOP_SONGS], true, "top songs")
    assertEqual(seen[rig.api.L.WOWIFY_SEARCH_RELATED_ARTISTS], true, "related artists")
    assertEqual(seen[rig.api.L.WOWIFY_SEARCH_SINGLES], true, "singles")
end)

T("related builds an address with its parent that the page controller accepts again", function()
    local rig = Loaded()
    assertEqual(rig.ns.Harness.Run("related"), true, "ran")
    local current = rig.ns.pages:Current()
    assertEqual(current.kind, "artist", "kind")
    assert(current.fromArtist and current.fromArtistItem ~= nil, "a parent")
    assertEqual(rig.api.State.Get().search.title, current.name, "the related artist's page")
    local copy = {}
    for k, v in pairs(current) do copy[k] = v end
    assertEqual(rig.ns.Window.Go({ kind = "library" }), true, "away")
    assertEqual(rig.ns.pages:Open(copy), true, "opens from the library again")
    assertEqual(rig.api.State.Get().search.title, current.name, "the same page")
    assertEqual(rig.ns.pages:Problem(), nil, "no problem")
end)

T("searchlist opens an album of the results", function()
    local rig = Loaded()
    assertEqual(rig.ns.Harness.Run("searchlist"), true, "ran")
    local s = rig.api.State.Get().search
    assertEqual(s.open ~= nil, true, "an open list")
    assertEqual(s.open.status, "ok", "answered")
    assertEqual(#s.open.rows, s.open.total, "all songs")
    assertEqual(rig.ns.pages:Problem(), nil, "no problem")
end)

T("back and forward walk list, search, artist and an album of the artist", function()
    local rig = Loaded()
    local H = rig.ns.Harness
    assertEqual(H.Run("library"), true, "ran")
    local P = rig.api.Link.Protocol
    local Go = rig.ns.Window.Go
    assertEqual(Go({ kind = "list", item = 1 }), true, "list")
    assertEqual(Go({ kind = "search", query = H.Fixture.QUERY }), true, "search")
    local results = H.Fixture.Results()
    local artistItem = H.Fixture.FindRow(results, P.ROW_ARTIST, 1)
    local artist = results[artistItem + 1].name
    assertEqual(Go({ kind = "artist", query = H.Fixture.QUERY, item = artistItem, name = artist }), true, "artist")
    local page = H.Fixture.Artist(artist)
    local albumItem = H.Fixture.FindRow(page, P.ROW_ALBUM, 2)
    local album = page[albumItem + 1]
    assertEqual(Go({ kind = "searchList", query = H.Fixture.QUERY, item = albumItem, name = album.name,
        sub = album.sub, kindRow = album.kind, artist = artist, artistItem = artistItem }), true, "album")
    assertEqual(rig.api.State.Get().search.open.name, album.name, "album open")

    local kinds = { "searchList" }
    local function Step(fn, expected)
        assertEqual(fn(), true, "step to " .. expected)
        assertEqual(rig.ns.pages:Current().kind, expected, "page")
        assertEqual(rig.ns.pages:Problem(), nil, "no problem at " .. expected)
    end
    Step(rig.ns.Window.Back, "artist")
    assertEqual(rig.api.State.Get().search.title, artist, "artist page again")
    Step(rig.ns.Window.Back, "search")
    assertEqual(rig.api.State.Get().search.depth, 0, "results again")
    Step(rig.ns.Window.Back, "list")
    assertEqual(rig.api.State.Get().openList.item, 1, "list open")
    Step(rig.ns.Window.Back, "library")
    Step(rig.ns.Window.Forward, "list")
    Step(rig.ns.Window.Forward, "search")
    Step(rig.ns.Window.Forward, "artist")
    Step(rig.ns.Window.Forward, "searchList")
    assertEqual(rig.api.State.Get().search.open.name, album.name, "album open again")
    assertEqual(kinds[1], "searchList", "walked")
end)

T("slow answers after two seconds", function()
    local rig = Loaded()
    assertEqual(rig.ns.Harness.Run("slow"), true, "ran")
    local open = rig.api.State.Get().openList
    assertEqual(open.status, "loading", "loading at first")
    assertEqual(#open.rows, 0, "no rows yet")
    WowStub.AdvanceTime(1)
    assertEqual(rig.api.State.Get().openList.status, "loading", "still loading")
    WowStub.AdvanceTime(1.5)
    assertEqual(rig.api.State.Get().openList.status, "ok", "answered")
    assertEqual(#rig.api.State.Get().openList.rows, 120, "songs")
end)

T("a slow answer for a list that was left is dropped", function()
    local rig = Loaded()
    assertEqual(rig.ns.Harness.Run("slow"), true, "ran")
    assertEqual(rig.ns.Window.Back(), true, "back")
    WowStub.AdvanceTime(3)
    assertEqual(rig.api.State.Get().openList, nil, "nothing reopened")
end)

T("a second Run starts clean from the first", function()
    local rig = Loaded()
    assertEqual(rig.ns.Harness.Run("artist"), true, "first")
    assertEqual(rig.ns.Harness.Run("library"), true, "second")
    assertEqual(rig.api.State.Get().search, nil, "search gone")
    assertEqual(rig.ns.nav:Current().kind, "library", "history restarted")
    assertEqual(rig.ns.nav:CanBack(), false, "no back")
end)

T("loading never receives the index and failed fails it", function()
    local rig = Loaded()
    assertEqual(rig.ns.Harness.Run("loading"), true, "loading")
    local view = rig.ns.api.Link.Library.IndexView(rig.api.State.Get())
    assertEqual(view.loading, true, "loading")
    assertEqual(#view.rows, 0, "no rows")
    assertEqual(rig.ns.Harness.Run("failed"), true, "failed")
    view = rig.ns.api.Link.Library.IndexView(rig.api.State.Get())
    assertEqual(view.failed, true, "failed")
    assertEqual(rig.api.State.Get().libraryFailed, true, "State knows")
    assertEqual(rig.ns.Harness.Run("empty"), true, "empty")
    view = rig.ns.api.Link.Library.IndexView(rig.api.State.Get())
    assertEqual(view.loading or view.failed, false, "settled")
    assertEqual(#view.rows, 0, "empty")
end)

T("locked greys the controls with the host's name and blocks playing a list", function()
    local rig = Loaded()
    assertEqual(rig.ns.Harness.Run("locked"), true, "ran")
    local together = rig.api.Link.TogetherWire.PlayerState()
    assertEqual(together.listening, true, "listening")
    local controls = rig.api.Player.ComputeControlState(rig.api.State.Get(), together)
    assertEqual(controls.play.enabled, false, "play greyed")
    assertEqual(controls.next.enabled, false, "next greyed")
    assertEqual(controls.like.enabled, true, "like stays")
    assertEqual(controls.volume.enabled, true, "volume stays")
    assert(controls.play.disabledReason:find(together.host, 1, true), "the reason names the host")
    assert(rig.api.Browser.PlayBlocked(), "the list's play button is blocked")
    assertEqual(rig.ns.api.Link.TogetherWire.PlayerState().host, together.host, "the window sees the same")
end)

T("a normal run enables the controls; nosearch and novolume switch one off", function()
    local rig = Loaded()
    assertEqual(rig.ns.Harness.Run("library"), true, "ran")
    local controls = rig.api.Player.ComputeControlState(rig.api.State.Get(), nil)
    for _, name in ipairs({ "play", "next", "prev", "seek", "like", "shuffle", "repeatMode", "volume" }) do
        assertEqual(controls[name].enabled, true, name)
    end
    assertEqual(rig.ns.Harness.Run("novolume"), true, "novolume")
    assertEqual(rig.api.Player.ComputeControlState(rig.api.State.Get(), nil).volume.enabled, false, "no volume")
    assertEqual(rig.ns.Harness.Run("nosearch"), true, "nosearch")
    assertEqual(rig.api.State.Get().canSearch, false, "canSearch")
    assertEqual(rig.ns.api.Link.Search.View(rig.api.State.Get()).mode, "none", "search mode")
    local ok = rig.ns.api.Link.Search.Submit("anything", false, false)
    assertEqual(ok, false, "a search is refused")
    assertEqual(rig.ns.Window.Go({ kind = "search", query = "anything" }), false, "the page is refused")
end)

T("paused leaves the song paused", function()
    local rig = Loaded()
    assertEqual(rig.ns.Harness.Run("paused"), true, "ran")
    assertEqual(rig.api.State.Get().playing, false, "paused")
    assertEqual(rig.api.State.Get().title, rig.ns.Harness.Fixture.PLAYING.title, "a song")
end)

T("budget puts both budgets over the warning share", function()
    local rig = Loaded()
    assertEqual(rig.ns.Harness.Run("budget"), true, "ran")
    local P = rig.api.Link.Protocol
    local used = rig.ns.api.Link.Session.SlotsUsed()
    assertEqual(rig.ns.Budget.Check(used, P.POOL_SIZE, false), true, "slots warn")
    assertEqual(rig.ns.Budget.Check(rig.ns.api.Browser.ArtFilesUsed(), P.ART_FILES, false), true, "covers warn")
    assertEqual(rig.ns.Harness.Run("library"), true, "again")
    assertEqual(rig.ns.Budget.Check(rig.ns.api.Link.Session.SlotsUsed(), P.POOL_SIZE, false), false, "calm")
end)

T("the controls change the song and the volume through the fixture", function()
    local rig = Loaded()
    assertEqual(rig.ns.Harness.Run("list"), true, "ran")
    local controls = rig.ns.api.Link.Controls
    local before = rig.api.State.Get().title
    assertEqual(controls.PlayList(1, 2), true, "play from the third song")
    assert(rig.api.State.Get().title ~= before, "another song")
    assertEqual(rig.api.State.Get().playing, true, "playing")
    assertEqual(controls.Pause(), true, "pause")
    assertEqual(rig.api.State.Get().playing, false, "paused")
    assertEqual(controls.SetVolume(25), true, "volume")
    assertEqual(rig.api.State.Get().volume, 0.25, "level")
    assertEqual(controls.SetShuffle(true), true, "shuffle")
    assertEqual(rig.api.State.Get().shuffle, true, "on")
    -- The small player's own dispatcher reaches the fixture too.
    assertEqual(rig.api.Link.Controls, controls, "one table for both reads")
end)

T("no fixture string holds an unescaped pipe", function()
    local rig = Loaded()
    local H = rig.ns.Harness
    local strings = {}
    Strings(H.Fixture.Library(), strings)
    Strings(H.Fixture.Results(), strings)
    local results = H.Fixture.Results()
    for _, row in ipairs(results) do
        if row.kind == rig.api.Link.Protocol.ROW_ARTIST then Strings(H.Fixture.Artist(row.name), strings) end
    end
    for _, row in ipairs(H.Fixture.Library()) do Strings(H.Fixture.Tracks(row.name, row.count), strings) end
    Strings(H.Fixture.Tracks("Kettle Hour Favourites", 120), strings)
    assert(#strings > 1000, "enough strings were checked")
    local pairsSeen = 0
    for _, text in ipairs(strings) do
        assertEqual(Escaped(text), true, "escaped: " .. text)
        if text:find("||", 1, true) then pairsSeen = pairsSeen + 1 end
    end
    assert(pairsSeen >= 2, "pipes were exercised")
    assertEqual(H.Fixture.Escape("a|b"), "a||b", "the escape")
    assertEqual(Escaped("a|b"), false, "the check itself notices")
end)

T("a Full Player that never started makes Run print one line and stop", function()
    local rig = Loaded({ apiVersion = 1 })
    assertEqual(rig.ns.Window.IsOpen(), false, "closed")
    local before = #rig.printed
    local ok = rig.ns.Harness.Run("library")
    assertEqual(ok, false, "refused")
    assertEqual(#rig.printed - before, 1, "one line")
    assertEqual(rig.ns.api, nil, "nothing swapped")
end)

T("an unknown scenario prints the list and stops", function()
    local rig = Loaded()
    assertEqual(rig.ns.Harness.Run("nope"), false, "refused")
    assertEqual(#rig.printed, 1, "one line")
    assertEqual(rig.ns.Window.IsOpen(), false, "closed")
    assertEqual(rig.ns.api, rig.api, "nothing swapped")
end)

T("the harness hands timing commands on to the real command and keeps its scenarios", function()
    local rig = Loaded()
    SlashCmdList.WOWIFYFULL("timing on")
    assertEqual(rig.ns.Timing.IsOn(), true, "switched on")
    assertEqual(rig.printed[#rig.printed], rig.ns.L.FULLPLAYER_TIMING_ON, "said so")
    SlashCmdList.WOWIFYFULL("timing off")
    assertEqual(rig.ns.Timing.IsOn(), false, "switched off")
    SlashCmdList.WOWIFYFULL("library")
    assertEqual(rig.ns.Window.IsOpen(), true, "a scenario still runs")
end)

T("the slash command takes a scenario, a theme and a size", function()
    local rig = Loaded()
    SlashCmdList.WOWIFYFULL("Artist parchment 1000 640")
    assertEqual(rig.ns.Window.IsOpen(), true, "open")
    assertEqual(rig.ns.pages:Current().kind, "artist", "page")
    assertEqual(rig.ns.db.width, 1000, "width")
    assertEqual(rig.ns.db.height, 640, "height")
    assertEqual(rig.api.Themes.Current().baseBg.r, rig.api.Themes.presets.parchment.baseBg.r, "theme")
    SlashCmdList.WOWIFYFULL("")
    assert(#rig.printed >= 2, "lists the scenarios")
    SlashCmdList.WOWIFYFULL("nope")
    assertEqual(rig.ns.Window.IsOpen(), true, "an unknown name changes nothing")
end)

T("every theme can be asked for", function()
    local rig = Loaded()
    for _, id in ipairs({ "azeroth", "minimal", "parchment" }) do
        assertEqual(rig.ns.Harness.Run("library", { theme = id }), true, id)
        assertEqual(rig.api.Themes.Current().baseBg.r, rig.api.Themes.presets[id].baseBg.r, id)
    end
end)

T("Stop puts the real table, the real controls and an empty store back", function()
    local rig = Loaded()
    local link = rig.api.Link
    local controls, wire = link.Controls, link.TogetherWire
    assertEqual(rig.ns.Harness.Run("locked"), true, "ran")
    assert(link.Controls ~= controls, "controls replaced while running")
    assert(link.TogetherWire ~= wire, "wire replaced while running")
    assertEqual(rig.ns.Window.IsOpen(), true, "open")
    rig.ns.Harness.Stop()
    assertEqual(rig.ns.Window.IsOpen(), false, "closed")
    assertEqual(rig.ns.api, rig.api, "the real table")
    assertEqual(link.Controls, controls, "controls back")
    assertEqual(link.TogetherWire, wire, "wire back")
    assertEqual(rig.api.State.Get().title, nil, "store emptied")
    assertEqual(rig.ns.pages.api, rig.api, "the page controller reads the real table")
    assertEqual(rig.ns.Harness.Run("library"), true, "runs again after a stop")
end)
