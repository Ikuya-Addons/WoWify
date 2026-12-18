-- tests/fullplayer_suggestions_spec.lua -- spec for the Full Player's suggestion glue:
-- the lines, the plan for a picked line and what running a plan calls. The main addon's
-- real State, Protocol, Search, Recents and Suggest modules and the search page's own
-- TileAddress are loaded; the window, the search and the browser are recorders.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local MAIN = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
local FP = WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/"

local function Rig(opts)
    opts = opts or {}
    WowStub.Reset()
    WowStub.SetTime(100)
    local main = { Link = {} }
    assert(loadfile(MAIN .. "Locales/enUS.lua"))("WoWify", main)
    assert(loadfile(MAIN .. "State.lua"))("WoWify", main)
    assert(loadfile(MAIN .. "Link/Protocol.lua"))("WoWify", main)
    assert(loadfile(MAIN .. "Link/Search.lua"))("WoWify", main)
    assert(loadfile(MAIN .. "Link/Recents.lua"))("WoWify", main)
    assert(loadfile(MAIN .. "Link/Suggest.lua"))("WoWify", main)
    main.db = { recentSearches = { "queen", "abba" } }
    main.State.Set({ connected = true, canSearch = opts.canSearch ~= false })
    local rig = { gos = {}, plays = {}, pokes = 0, said = {}, blocked = opts.blocked }
    local P = main.Link.Protocol
    main.Link.Search.Play = function(item, track, act)
        rig.plays[#rig.plays + 1] = { item = item, track = track, act = act }
        if opts.playOk == false then
            return false, opts.stale and main.Link.Search.STALE or nil
        end
        return true
    end
    main.Link.Session = { Poke = function() rig.pokes = rig.pokes + 1 end }
    rig.api = {
        State = main.State,
        Link = main.Link,
        GetDB = function() return main.db end,
        L = { WOWIFY_SEARCH_SEND_FAILED = "send failed" },
        Browser = {
            PlayBlocked = function() return rig.blocked end,
            BlockedNotice = function(b) return "blocked:" .. tostring(b) end,
        },
    }
    local ns = {
        Tiles = { New = function() return {} end },
        Page = { Register = function() end },
        Window = { Go = function(address, o)
            rig.gos[#rig.gos + 1] = { address = address, opts = o }
            return opts.goOk ~= false
        end },
        Notice = { Say = function(text) rig.said[#rig.said + 1] = text end },
    }
    assert(loadfile(FP .. "UI/Pages/Search.lua"))("WoWify_FullPlayer", ns)
    assert(loadfile(FP .. "UI/Suggestions.lua"))("WoWify_FullPlayer", ns)
    rig.ns, rig.main, rig.P = ns, main, P
    rig.S = ns.Suggestions
    return rig
end

local function Library(P)
    return { rows = {
        { kind = P.ROW_PLAYLIST, name = "Road Trip", sub = "me", count = 3 },
        { kind = P.ROW_LIKED, name = "Liked Songs", count = 9 },
    }, total = 2 }
end

local function ArrivedSearch(P, query)
    return { rev = 1, depth = 0, status = "ok", query = query, rows = {
        { kind = P.ROW_SONG, name = "Rocket Song", sub = "Some Band", count = 100 },
        { kind = P.ROW_ARTIST, name = "Rocket Band", sub = "Artist", art = 2 },
        { kind = P.ROW_ALBUM, name = "Rocket Album", sub = "Some Band", art = 3 },
    } }
end

test("no lines while Spotify search is not available", function()
    local rig = Rig({ canSearch = false })
    assertEqual(#rig.S.Lines(rig.api, "", false), 0, "empty box")
    assertEqual(#rig.S.Lines(rig.api, "road", false), 0, "typed")
end)

test("an empty box lists the recent searches then the clear line", function()
    local rig = Rig()
    local lines = rig.S.Lines(rig.api, "", false)
    assertEqual(#lines, 3, "two recents and the clear line")
    assertEqual(lines[1].type, "recent", "first")
    assertEqual(lines[1].text, "queen", "newest first")
    assertEqual(lines[3].type, "clear", "last")
end)

test("typed text lists local matches then the Spotify lines of the arrived results", function()
    local rig = Rig()
    rig.main.State.Set({ library = Library(rig.P), libraryRev = 1, search = ArrivedSearch(rig.P, "road") })
    local lines = rig.S.Lines(rig.api, "road", false)
    assertEqual(lines[1].type, "library", "playlist match first")
    assertEqual(lines[1].name, "Road Trip", "its name")
    assertEqual(lines[2].type, "spotify", "then Spotify")
    assertEqual(lines[2].kind, rig.P.ROW_SONG, "first Spotify line")
    assertEqual(#lines, 4, "one local and three Spotify lines")
end)

test("the Spotify lines are the typed search's set while one is live, not the page's", function()
    local rig = Rig()
    rig.main.State.Set({ search = ArrivedSearch(rig.P, "road"), suggest = ArrivedSearch(rig.P, "abba") })
    local lines = rig.S.Lines(rig.api, "abba", false)
    local spotify = 0
    for i = 1, #lines do
        if lines[i].type == "spotify" then spotify = spotify + 1 end
    end
    assertEqual(spotify, 3, "the typed set's lines")
    assertEqual(rig.S.Wants(rig.api, "abba"), false, "nothing more to wait for")
    rig.main.State.Set({ suggest = rig.main.State.CLEAR })
    assertEqual(rig.S.Wants(rig.api, "abba"), true, "the page's set is another text")
end)

test("results of an older text are not shown and the wait line takes their place", function()
    local rig = Rig()
    rig.main.State.Set({ search = ArrivedSearch(rig.P, "abb") })
    local lines = rig.S.Lines(rig.api, "abba", false)
    assertEqual(lines[#lines].type, "searching", "waiting")
    for i = 1, #lines do assertEqual(lines[i].type ~= "spotify", true, "no stale line " .. i) end
    local gaveUp = rig.S.Lines(rig.api, "abba", true)
    for i = 1, #gaveUp do assertEqual(gaveUp[i].type ~= "searching", true, "gave up " .. i) end
end)

test("with search as you type off no wait line shows", function()
    local rig = Rig()
    rig.main.db.searchAsYouType = false
    local lines = rig.S.Lines(rig.api, "abba", false)
    for i = 1, #lines do assertEqual(lines[i].type ~= "searching", true, "line " .. i) end
end)

test("the plan for a recent line is a search of its text", function()
    local rig = Rig()
    local plan = rig.S.Plan({ type = "recent", text = "queen" }, nil, rig.P)
    assertEqual(plan.run, "search", "run")
    assertEqual(plan.text, "queen", "text")
end)

test("the plan for a library line opens its list", function()
    local rig = Rig()
    local plan = rig.S.Plan({ type = "library", item = 4, kind = rig.P.ROW_PLAYLIST, name = "x" }, nil, rig.P)
    assertEqual(plan.run, "go", "run")
    assertEqual(plan.address.kind, "list", "kind")
    assertEqual(plan.address.item, 4, "item kept")
    assertEqual(plan.poke, nil, "no poke")
end)

test("the plan for a Spotify artist opens the artist page under the search's query", function()
    local rig = Rig()
    local plan = rig.S.Plan({ type = "spotify", item = 1, kind = rig.P.ROW_ARTIST, name = "Rocket Band" },
        { query = "rocket" }, rig.P)
    assertEqual(plan.run, "go", "run")
    assertEqual(plan.poke, true, "asks for the songs now")
    assertEqual(plan.address.kind, "artist", "kind")
    assertEqual(plan.address.query, "rocket", "query")
    assertEqual(plan.address.item, 1, "item")
end)

test("the plan for a Spotify album opens its songs", function()
    local rig = Rig()
    local plan = rig.S.Plan({ type = "spotify", item = 2, kind = rig.P.ROW_ALBUM, name = "Rocket Album",
        sub = "Some Band", art = 3 }, { query = "rocket" }, rig.P)
    assertEqual(plan.address.kind, "searchList", "kind")
    assertEqual(plan.address.kindRow, rig.P.ROW_ALBUM, "row kind")
    assertEqual(plan.address.query, "rocket", "query")
    assertEqual(plan.address.item, 2, "item")
end)

test("suggestions: a tile made from a line keeps the cell", function()
    local rig = Rig()
    local plan = rig.S.Plan({ type = "spotify", item = 2, kind = rig.P.ROW_ALBUM, name = "Rocket Album",
        sub = "Some Band", art = 3, cell = 12 }, { query = "rocket" }, rig.P)
    assertEqual(plan.address.art, 3, "file")
    assertEqual(plan.address.cell, 12, "cell")
    plan = rig.S.Plan({ type = "spotify", item = 2, kind = rig.P.ROW_ALBUM, name = "Rocket Album",
        sub = "Some Band", art = 3 }, { query = "rocket" }, rig.P)
    assertEqual(plan.address.cell, nil, "no cell")
end)

test("the plan for a Spotify song plays it", function()
    local rig = Rig()
    local plan = rig.S.Plan({ type = "spotify", item = 0, kind = rig.P.ROW_SONG, name = "Rocket Song" },
        { query = "rocket" }, rig.P)
    assertEqual(plan.run, "play", "run")
    assertEqual(plan.item, 0, "item")
end)

test("a wait line, a clear line and nothing have no plan", function()
    local rig = Rig()
    assertEqual(rig.S.Plan({ type = "searching" }, nil, rig.P), nil, "searching")
    assertEqual(rig.S.Plan({ type = "clear" }, nil, rig.P), nil, "clear")
    assertEqual(rig.S.Plan(nil, nil, rig.P), nil, "nil")
end)

test("running a go plan navigates once and pokes only when asked", function()
    local rig = Rig()
    rig.S.Run({ run = "go", address = { kind = "list", item = 1 } }, rig.api)
    assertEqual(#rig.gos, 1, "one navigation")
    assertEqual(rig.pokes, 0, "no poke")
    rig.S.Run({ run = "go", address = { kind = "artist", item = 1 }, poke = true }, rig.api)
    assertEqual(#rig.gos, 2, "second navigation")
    assertEqual(rig.pokes, 1, "poked")
end)

test("running a play plan plays the song with the play action", function()
    local rig = Rig()
    rig.S.Run({ run = "play", item = 3 }, rig.api)
    assertEqual(#rig.plays, 1, "played once")
    assertEqual(rig.plays[1].item, 3, "item")
    assertEqual(rig.plays[1].act, rig.P.SEARCH_ACT_PLAY, "action")
    assertEqual(#rig.gos, 0, "no navigation")
end)

test("a play plan does nothing but say why when playing is blocked", function()
    local rig = Rig({ blocked = "together" })
    rig.S.Run({ run = "play", item = 3 }, rig.api)
    assertEqual(#rig.plays, 0, "not played")
    assertEqual(#rig.gos, 0, "not navigated")
    assertEqual(rig.said[1], "blocked:together", "the reason is said")
end)

test("a song that could not be sent says so", function()
    local rig = Rig({ playOk = false })
    rig.S.Run({ run = "play", item = 3 }, rig.api)
    assertEqual(rig.said[1], "send failed", "notice")
end)

test("a song refused because the rows were only a picture says nothing", function()
    local rig = Rig({ playOk = false, stale = true })
    rig.S.Run({ run = "play", item = 3 }, rig.api)
    assertEqual(#rig.said, 0, "no notice")
end)

test("running a search plan opens the search untyped and records the text", function()
    local rig = Rig()
    rig.S.Run({ run = "search", text = "bowie" }, rig.api)
    assertEqual(#rig.gos, 1, "one navigation")
    assertEqual(rig.gos[1].address.kind, "search", "kind")
    assertEqual(rig.gos[1].address.query, "bowie", "query")
    assertEqual(rig.gos[1].opts.typed, false, "not typed")
    assertEqual(rig.main.Link.Recents.Get()[1], "bowie", "recorded newest")
end)

test("a search plan records nothing without a connection or when the search was refused", function()
    local rig = Rig({ canSearch = false })
    rig.S.Run({ run = "search", text = "bowie" }, rig.api)
    assertEqual(#rig.gos, 1, "still navigates")
    assertEqual(rig.main.Link.Recents.Get()[1], "queen", "nothing recorded")
    local refused = Rig({ goOk = false })
    refused.S.Run({ run = "search", text = "bowie" }, refused.api)
    assertEqual(refused.main.Link.Recents.Get()[1], "queen", "refused search not recorded")
end)

test("running nothing does nothing", function()
    local rig = Rig()
    rig.S.Run(nil, rig.api)
    assertEqual(#rig.gos + #rig.plays, 0, "no calls")
end)
