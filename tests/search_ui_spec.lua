-- tests/search_ui_spec.lua -- spec for the pure parts of addon/WoWify/UI/Search.lua
-- (the Search window): which rows and headings a result set makes, what the list
-- says while it has no rows, where the window opens, and how the Playlists
-- window's row drawing reads a search row. The window itself is frame assembly
-- and is checked in the UIForever simulator and in game.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local P

local function Fresh()
    local ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "Locales/enUS.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Search.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Suggest.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Player.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Browser.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Search.lua"))("WoWify", ns)
    P = ns.Link.Protocol
    return ns.Search, ns
end

local function Row(kind, name, sub, count)
    return { kind = kind, name = name, sub = sub or "", count = count or 0 }
end

local function Results(rows, extra)
    local view = { mode = "results", rows = rows, total = #rows, depth = 0, loading = false, failed = false,
        empty = false, query = "abba", canGoBack = false }
    for k, v in pairs(extra or {}) do view[k] = v end
    return view
end

test("results get a heading before each run of one kind, in the order they come", function()
    local S = Fresh()
    local out = S.BuildRows(Results({
        Row(P.ROW_SONG, "S1"), Row(P.ROW_SONG, "S2"), Row(P.ROW_ARTIST, "Ar"),
        Row(P.ROW_ALBUM, "Al1"), Row(P.ROW_ALBUM, "Al2"), Row(P.ROW_PLAYLIST, "Pl"),
    }))
    local kinds = {}
    for i, r in ipairs(out) do kinds[i] = r.type == "header" and ("# " .. r.text) or r.name end
    assertEqual(table.concat(kinds, ","), "# Songs,S1,S2,# Artists,Ar,# Albums,Al1,Al2,# Playlists,Pl")
end)

test("a result row keeps its position in the set, not its place among the display rows", function()
    local S = Fresh()
    local out = S.BuildRows(Results({ Row(P.ROW_SONG, "S1"), Row(P.ROW_ARTIST, "Ar") }))
    assertEqual(out[1].type, "header")
    assertEqual(out[2].item, 0, "first row of the set")
    assertEqual(out[4].item, 1, "second row of the set, after two headings")
    assertEqual(out[4].type, "index")
    assertEqual(out[4].search, true, "drawn as a search row")
    assertEqual(out[4].kind, P.ROW_ARTIST)
end)

test("a mixed set draws one Top results heading before the first row and none after", function()
    local S = Fresh()
    local out = S.BuildRows(Results({
        Row(P.ROW_ARTIST, "Ar"), Row(P.ROW_SONG, "S1"), Row(P.ROW_ALBUM, "Al"), Row(P.ROW_SONG, "S2"),
        Row(P.ROW_PLAYLIST, "Pl"),
    }, { mixed = true }))
    local seen = {}
    for i, r in ipairs(out) do seen[i] = r.type == "header" and ("# " .. r.text) or r.name end
    assertEqual(table.concat(seen, ","), "# Top results,Ar,S1,Al,S2,Pl")
    assertEqual(out[3].kind, P.ROW_SONG, "a row keeps its own kind")
    assertEqual(out[5].item, 3, "and its place in the set")
end)

test("a mixed set that is empty draws no heading, and a set that is not mixed keeps its headings", function()
    local S = Fresh()
    assertEqual(#S.BuildRows(Results({}, { mixed = true })), 0, "nothing")
    local out = S.BuildRows(Results({ Row(P.ROW_ARTIST, "Ar"), Row(P.ROW_SONG, "S1") }, { mixed = false }))
    assertEqual(out[1].text, "Artists", "grouped by run as before")
end)

test("an artist's page heads its songs as top songs", function()
    local S = Fresh()
    local out = S.BuildRows(Results({ Row(P.ROW_SONG, "S1"), Row(P.ROW_ALBUM, "Al") }, { depth = 1 }))
    assertEqual(out[1].text, "Top songs")
    assertEqual(out[3].text, "Albums")
end)

test("an artist's page heads each kind of release, and the artists as the ones fans also like", function()
    local S = Fresh()
    local out = S.BuildRows(Results({
        Row(P.ROW_SONG, "S1"), Row(P.ROW_ALBUM, "Al"), Row(P.ROW_SINGLE, "Si1"), Row(P.ROW_SINGLE, "Si2"),
        Row(P.ROW_COMPILATION, "Co"), Row(P.ROW_APPEARS_ON, "Ap"), Row(P.ROW_ARTIST, "Ar"),
    }, { depth = 1 }))
    local kinds = {}
    for i, r in ipairs(out) do kinds[i] = r.type == "header" and ("# " .. r.text) or r.name end
    assertEqual(table.concat(kinds, ","),
        "# Top songs,S1,# Albums,Al,# Singles and EPs,Si1,Si2,# Compilations,Co,# Appears on,Ap,# Fans also like,Ar")
    assertEqual(out[6].kind, P.ROW_SINGLE, "a single keeps its kind")
    assertEqual(out[6].item, 2, "and its place in the set")
end)

test("an opened list is its songs, numbered from 0", function()
    local S = Fresh()
    local out = S.BuildRows({ mode = "detail", rows = { { title = "T1", artist = "A", duration = 60 },
        { title = "T2", artist = "B", duration = 70 } }, loading = false })
    assertEqual(#out, 2)
    assertEqual(out[1].type, "track")
    assertEqual(out[2].track, 1)
    assertEqual(out[2].title, "T2")
end)

test("the header is the tall one for an opened list, the one line for an artist's page, and none otherwise", function()
    local S = Fresh()
    assertEqual(S.HeaderKind({ mode = "detail", canGoBack = true }), "detail", "an opened list")
    assertEqual(S.HeaderKind({ mode = "results", canGoBack = true }), "line", "an artist's page")
    assertEqual(S.HeaderKind({ mode = "results", canGoBack = false }), nil, "plain results")
    assertEqual(S.HeaderKind({ mode = "idle", canGoBack = false }), nil, "idle")
    assertEqual(S.HeaderKind({ mode = "none", canGoBack = false }), nil, "no search")
    assertEqual(S.HeaderKind(nil), nil, "no view")
end)

test("a status row follows rows still loading or that failed, and nothing is drawn without rows", function()
    local S = Fresh()
    local rows = { Row(P.ROW_SONG, "S1") }
    local out = S.BuildRows(Results(rows, { loading = true }))
    assertEqual(out[#out].type, "loading")
    out = S.BuildRows(Results(rows, { failed = true }))
    assertEqual(out[#out].type, "failed")
    assertEqual(#S.BuildRows(Results({}, { loading = true })), 0, "the empty text says it")
    assertEqual(#S.BuildRows({ mode = "idle", rows = {} }), 0)
    assertEqual(#S.BuildRows({ mode = "none", rows = {} }), 0)
    assertEqual(#S.BuildRows(nil), 0)
end)

test("the list's empty text says why there is nothing", function()
    local S, ns = Fresh()
    local L = ns.L
    assertEqual(S.EmptyText({ mode = "none" }), L.WOWIFY_SEARCH_NO_EXTENSION)
    assertEqual(S.EmptyText({ mode = "idle" }), "Type something and press Enter")
    assertEqual(S.EmptyText(Results({}, { loading = true })), L.WOWIFY_SEARCH_LOADING)
    assertEqual(S.EmptyText(Results({}, { failed = true })), "Search did not answer, try again")
    assertEqual(S.EmptyText(Results({}, { empty = true })), "Nothing found for abba")
    assertEqual(S.EmptyText(Results({}, { empty = true, query = "a|cff" })), "Nothing found for a||cff",
        "pipes the user typed print as typed")
    assertEqual(S.EmptyText({ mode = "detail", rows = {}, loading = false, failed = false }),
        L.WOWIFY_PANE_PLAYLISTS_LIST_EMPTY)
end)

test("the window opens beside the player as the Playlists window does when it is alone", function()
    local S = Fresh()
    local side, edge = S.ChoosePlacement(100, 420, 900, 1920, 380, 460, 8, nil)
    assertEqual(side, "RIGHT")
    assertEqual(edge, "TOP")
    side, edge = S.ChoosePlacement(1500, 1820, 300, 1920, 380, 460, 8, nil)
    assertEqual(side, "LEFT", "no room on the right")
    assertEqual(edge, "BOTTOM", "a low player: grow upward")
end)

test("with the Playlists window beside the player it takes the other side, or else the other edge", function()
    local S = Fresh()
    local side, edge = S.ChoosePlacement(500, 820, 900, 1920, 380, 460, 8, { side = "RIGHT", edge = "TOP" })
    assertEqual(side, "LEFT", "the other side fits")
    assertEqual(edge, "TOP")
    side = S.ChoosePlacement(100, 420, 900, 1920, 380, 460, 8, { side = "LEFT", edge = "TOP" })
    assertEqual(side, "RIGHT")
    side, edge = S.ChoosePlacement(100, 420, 900, 1920, 380, 460, 8, { side = "RIGHT", edge = "TOP" })
    assertEqual(side, "RIGHT", "no room on the left: same side")
    assertEqual(edge, "BOTTOM", "below it")
    local _, above = S.ChoosePlacement(100, 420, 900, 1920, 380, 460, 8, { side = "RIGHT", edge = "BOTTOM" })
    assertEqual(above, "TOP", "above it when it hangs from the bottom")
end)

test("the Playlists window's row drawing reads a search row", function()
    local _, ns = Fresh()
    local Browser = ns.Browser
    local song = Browser.RowTexts({ type = "index", search = true, kind = P.ROW_SONG, name = "Waterloo",
        sub = "ABBA", count = 165 })
    assertEqual(song.layout, "two")
    assertEqual(song.top, "Waterloo")
    assertEqual(song.bottom, "ABBA", "the artist")
    assertEqual(song.right, "2:45", "its length")
    local artist = Browser.RowTexts({ type = "index", search = true, kind = P.ROW_ARTIST, name = "ABBA", sub = "" })
    assertEqual(artist.bottom, "Artist")
    assertEqual(artist.right, "")
    local playlist = Browser.RowTexts({ type = "index", search = true, kind = P.ROW_PLAYLIST, name = "Hits",
        sub = "someone", count = 50 })
    assertEqual(playlist.bottom, "someone", "the owner, not a song count")
    assertEqual(playlist.right, "")
    local album = Browser.RowTexts({ type = "index", search = true, kind = P.ROW_ALBUM, name = "Arrival",
        sub = "ABBA", count = 12 })
    assertEqual(album.bottom, "ABBA")
    local heading = Browser.RowTexts({ type = "header", text = "Top songs" })
    assertEqual(heading.top, "Top songs")
    assertEqual(heading.role, "heading")
    assertEqual(Browser.RowTexts({ type = "header", kind = P.ROW_ALBUM }).top, "Albums",
        "library headings are as before")
    assertEqual(Browser.RowTexts({ type = "index", kind = P.ROW_PLAYLIST, name = "P", sub = "", count = 3 }).bottom,
        "3 songs", "library rows are as before")
end)

test("search ui: a result row keeps its cell", function()
    local S = Fresh()
    local withCell = Row(P.ROW_ALBUM, "Al")
    withCell.art, withCell.cell = 4, 9
    local out = S.BuildRows(Results({ withCell, Row(P.ROW_ALBUM, "Bl") }))
    assertEqual(out[2].cell, 9, "the cell")
    assertEqual(out[3].cell, nil, "no cell stays none")
end)

test("a search row's cover is the cell of its place in the set, on the sheet it names", function()
    local _, ns = Fresh()
    local Browser = ns.Browser
    local l, r, t, b = Browser.CoverRect(17, nil)
    assertEqual(l, 0.25, "row 17 is cell 1 of the second sheet")
    assertEqual(r, 0.5)
    assertEqual(t, 0)
    assertEqual(b, 0.25)
end)

test("a queue click is judged by the queue's revision within 3 seconds", function()
    local S = Fresh()
    local before = { queueRev = 4, track = "a" }
    assertEqual(S.ActionOutcome(P.SEARCH_ACT_QUEUE, true, before, { queueRev = 5, track = "a" }, 0.5), "added")
    assertEqual(S.ActionOutcome(P.SEARCH_ACT_QUEUE, true, before, { queueRev = 4, track = "a" }, 2.9), "wait")
    assertEqual(S.ActionOutcome(P.SEARCH_ACT_QUEUE, true, before, { queueRev = 4, track = "a" }, 3), "not_added")
    local none = { queueRev = 0, track = "a" }
    assertEqual(S.ActionOutcome(P.SEARCH_ACT_QUEUE, true, none, none, 9), "unknown", "no queue source to judge by")
end)

test("playing a song is judged by the playing track within 4 seconds; a list is not judged", function()
    local S = Fresh()
    local before = { queueRev = 4, track = "a" }
    assertEqual(S.ActionOutcome(P.SEARCH_ACT_PLAY, true, before, { queueRev = 4, track = "b" }, 1), "started")
    assertEqual(S.ActionOutcome(P.SEARCH_ACT_PLAY, true, before, { queueRev = 4, track = "a" }, 3.9), "wait")
    assertEqual(S.ActionOutcome(P.SEARCH_ACT_PLAY, true, before, { queueRev = 4, track = "a" }, 4), "not_started")
    assertEqual(S.ActionOutcome(P.SEARCH_ACT_PLAY, false, before, { queueRev = 4, track = "a" }, 9), "unknown")
end)

test("the no results text escapes a typed pipe once", function()
    local S = Fresh()
    local text = S.EmptyText({ mode = "results", rows = {}, empty = true, query = "a|cff0000b" })
    assertEqual(text, "Nothing found for a||cff0000b")
end)

test("a click on a row: songs play, or are chosen while picking; lists and artists open as ever", function()
    local S = Fresh()
    local song = { type = "index", search = true, kind = P.ROW_SONG, item = 0 }
    local inList = { type = "track", track = 3, title = "T", artist = "A" }
    assertEqual(S.RowAction(song, false), "play", "a song row plays")
    assertEqual(S.RowAction(song, true), "choose", "a song row is chosen while picking")
    assertEqual(S.RowAction(inList, false), "play", "a song of an opened list plays")
    assertEqual(S.RowAction(inList, true), "choose", "a song of an opened list is chosen while picking")
    for _, picking in ipairs({ false, true }) do
        assertEqual(S.RowAction({ type = "index", kind = P.ROW_ALBUM }, picking), "open", "album")
        assertEqual(S.RowAction({ type = "index", kind = P.ROW_PLAYLIST }, picking), "open", "playlist")
        assertEqual(S.RowAction({ type = "index", kind = P.ROW_ARTIST }, picking), "artist", "artist")
        assertEqual(S.RowAction({ type = "header", text = "Songs" }, picking), nil, "heading")
        assertEqual(S.RowAction({ type = "loading" }, picking), nil, "loading row")
        assertEqual(S.RowAction(nil, picking), nil, "no row")
    end
end)

test("a right click on a song offers the menu, but never while picking", function()
    local S = Fresh()
    local song = { type = "index", search = true, kind = P.ROW_SONG, item = 0 }
    assertEqual(S.MenuOffered(song, false), true, "a song row")
    assertEqual(S.MenuOffered({ type = "track", track = 0 }, false), true, "a song of a list")
    assertEqual(S.MenuOffered(song, true), false, "not while picking")
    assertEqual(S.MenuOffered({ type = "track", track = 0 }, true), false, "not while picking")
    assertEqual(S.MenuOffered({ type = "index", kind = P.ROW_ALBUM }, false), false, "an album")
    assertEqual(S.MenuOffered({ type = "header" }, false), false, "a heading")
end)

test("the pick buttons go on every song row of the Playlists window and the Search window", function()
    local _, ns = Fresh()
    local B = ns.Browser
    assertEqual(B.IsPickSong({ type = "track" }), true, "song of an opened list")
    assertEqual(B.IsPickSong({ type = "index", search = true, kind = P.ROW_SONG }), true, "search result song")
    assertEqual(B.IsPickSong({ type = "index", search = true, kind = P.ROW_ALBUM }), false, "search album")
    assertEqual(B.IsPickSong({ type = "index", kind = P.ROW_SONG }), false, "a library row")
    assertEqual(B.IsPickSong({ type = "header" }), false, "heading")
    assertEqual(B.IsPickSong(nil), false, "nothing")
end)

test("choosing a song with no id says it cannot be shared; outside pick mode nothing happens", function()
    local _, ns = Fresh()
    local B = ns.Browser
    assertEqual(B.Choose(nil, "T", "A", "now"), ns.L.WOWIFY_PICK_CANT_SHARE, "no id")
    assertEqual(B.Choose("4uLU6hMCjMI75M1A2tKUQC", "T", "A", "queue"), nil, "pick mode is off")
end)

test("an opened list of the search carries each song's picture, file, cell and room", function()
    local S = Fresh()
    local rows = {
        { title = "T1", artist = "A1", duration = 100, art = 4, cell = 7 },
        { title = "T2", artist = "A2", duration = 200, art = 0, cell = 0 },
        { title = "T3", artist = "A3", duration = 300 },
    }
    local out = S.BuildRows({ mode = "detail", rows = rows, total = 3, loading = false, failed = false,
        songArt = true })
    assertEqual(out[1].art, 4)
    assertEqual(out[1].cell, 7)
    assertEqual(out[1].room, true)
    assertEqual(out[2].art, 0)
    assertEqual(out[2].room, true, "the room is kept for a song with no picture")
    assertEqual(out[3].art, nil)
    assertEqual(out[3].room, true, "and for one still waiting")
end)

test("an opened list of the search without pictures gives plain song rows", function()
    local S = Fresh()
    local rows = { { title = "T1", artist = "A1", duration = 100 } }
    local out = S.BuildRows({ mode = "detail", rows = rows, total = 1, loading = false, failed = false,
        songArt = false })
    assertEqual(out[1].room, false)
    assertEqual(out[1].art, nil)
    assertEqual(out[1].cell, nil)
    assertEqual(out[1].track, 0)
    assertEqual(out[1].title, "T1")
    assertEqual(out[1].duration, 100)
end)

test("the Search window reports the last visible row and how many rows show, under its own name", function()
    local S, ns = Fresh()
    local calls = {}
    ns.Panes = { List = { LoadedRowsUpTo = function(_, index) return index - 2 end } }
    ns.Link.Search = {
        SetLastVisible = function(index, reporter) calls[#calls + 1] = { index, reporter } end,
        SetViewRows = function(count) calls[#calls + 1] = { "rows", count } end,
    }
    S.OnLastVisible(10, {}, 0)
    assertEqual(#calls, 1, "no view rows while the list has no height")
    assertEqual(calls[1][1], 8)
    assertEqual(calls[1][2], "search")
    calls = {}
    S.OnLastVisible(10, {}, 100)
    assertEqual(calls[1][1], "rows")
    assertEqual(calls[1][2], math.ceil(100 / ns.Browser.Metrics().rowHeight))
    assertEqual(calls[2][2], "search")
end)

test("the Search window's rows are patched in place by a fold and rebuilt when the room flips", function()
    local S, ns = Fresh()
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Panes/List.lua"))("WoWify", ns)
    local view
    ns.State = { Get = function() return { search = { rev = 1, open = { item = 0 } } } end }
    ns.Link.Search = { View = function() return view end }
    local function detail(rows, songArt)
        return { mode = "detail", rows = rows, total = #rows, loading = false, failed = false, depth = 0,
            songArt = songArt }
    end
    local rows = {}
    for i = 1, 40 do rows[i] = { title = "T" .. i, artist = "A", duration = 60 } end
    view = detail(rows, false)
    local before = S.DisplayRows()
    assertEqual(before[1].room, false)
    view = detail(rows, true)
    local flipped = S.DisplayRows()
    assertEqual(flipped[1].room, true)
    assertEqual(rawequal(before, flipped), false)
    local folded = {}
    for i = 1, 40 do folded[i] = rows[i] end
    folded[7] = { title = "T7", artist = "A", duration = 60, art = 5, cell = 2 }
    view = detail(folded, true)
    local patched, changed = S.DisplayRows()
    assertEqual(rawequal(patched, flipped), true, "the same display table")
    assertEqual(patched[7].art, 5)
    assertEqual(patched[7].cell, 2)
    assertEqual(changed[7], true)
    assertEqual(changed[8], nil)
end)

-- ---- The suggestions under the box ----------------------------------------------

local function Library()
    return { rows = {
        Row(P.ROW_LIKED, "Liked Songs"),
        Row(P.ROW_PLAYLIST, "Road trip"),
        Row(P.ROW_ALBUM, "Abba Gold"),
    } }
end

local function Typed(state, query, status, rows)
    state.search = { rev = 1, depth = 0, status = status or "ok", query = query, rows = rows or {} }
    return state
end

local function Types(lines)
    local out = {}
    for i = 1, #lines do out[i] = lines[i].type end
    return table.concat(out, ",")
end

test("suggestions list the library matches before Spotify's results", function()
    local S = Fresh()
    local state = Typed({ canSearch = true, library = Library() }, "ab", "ok",
        { Row(P.ROW_SONG, "Waterloo"), Row(P.ROW_ARTIST, "Abba") })
    local lines = S.SuggestLines(state, "ab", { asYouType = true, recents = { "abba live" } })
    assertEqual(Types(lines), "recent,library,spotify,spotify")
    assertEqual(lines[2].item, 2, "the library line keeps its 0-based row")
    assertEqual(lines[4].item, 1, "a Spotify line is the result row minus one")
end)

test("suggestions read the typed search's set while one is live, and the window's own otherwise", function()
    local S = Fresh()
    local state = Typed({ canSearch = true }, "ab", "ok", { Row(P.ROW_SONG, "Shown") })
    state.suggest = { query = "abba", rev = 2, depth = 0, status = "ok", total = 1,
        rows = { Row(P.ROW_ARTIST, "Abba") } }
    local lines = S.SuggestLines(state, "abba", { asYouType = true })
    assertEqual(Types(lines), "spotify", "the typed set's line")
    assertEqual(lines[1].name, "Abba")
    assertEqual(S.WantsSpotify(state, "abba", true), false, "nothing to wait for")
    state.suggest = nil
    assertEqual(S.WantsSpotify(state, "abba", true), true, "the window's set is another text")
end)

test("suggestions are empty while the player cannot search", function()
    local S = Fresh()
    local state = { canSearch = false, library = Library() }
    assertEqual(#S.SuggestLines(state, "ab", { asYouType = true, recents = { "abba" } }), 0)
    assertEqual(#S.SuggestLines({ library = Library() }, "", { asYouType = true, recents = { "abba" } }), 0)
end)

test("a quiet searching line appears only when typing runs the search and two characters are typed", function()
    local S = Fresh()
    local state = { canSearch = true }
    assertEqual(Types(S.SuggestLines(state, "ab", { asYouType = false })), "", "setting off, nothing arrives")
    assertEqual(Types(S.SuggestLines(state, "a", { asYouType = true })), "", "one character is not searched")
    assertEqual(Types(S.SuggestLines(state, "ab", { asYouType = true })), "searching")
    assertEqual(Types(S.SuggestLines(state, "ab", { asYouType = true, gaveUp = true })), "", "given up")
end)

test("no searching line shows when the text typed is the query of an opened page or of a failed search", function()
    local S = Fresh()
    local page = Typed({ canSearch = true }, "abba", "ok", { Row(P.ROW_ALBUM, "Gold") })
    page.search.depth = 1
    assertEqual(Types(S.SuggestLines(page, "abba", { asYouType = true })), "", "an opened page")
    local failed = Typed({ canSearch = true }, "abba", "failed")
    assertEqual(Types(S.SuggestLines(failed, "abba", { asYouType = true })), "", "a failed search")
    local loading = Typed({ canSearch = true }, "abba", "loading")
    assertEqual(Types(S.SuggestLines(loading, "abba", { asYouType = true })), "searching", "still on its way")
end)

test("results of an older text are not shown for the text now typed", function()
    local S = Fresh()
    local state = Typed({ canSearch = true }, "abb", "ok", { Row(P.ROW_SONG, "Abbey Road") })
    assertEqual(Types(S.SuggestLines(state, "abba", { asYouType = true })), "searching")
    local now = Typed({ canSearch = true }, "abba", "ok", { Row(P.ROW_SONG, "Waterloo") })
    assertEqual(Types(S.SuggestLines(now, "abba", { asYouType = true })), "spotify")
end)

test("a typed text is clipped like the search before its characters are counted", function()
    local S = Fresh()
    local long = string.rep("a", 400)
    local state = Typed({ canSearch = true }, P.ClipSearchText(long), "ok", { Row(P.ROW_ALBUM, "A") })
    assertEqual(Types(S.SuggestLines(state, long, { asYouType = true })), "spotify")
end)

test("picking leaves out song lines and keeps the others' places", function()
    local S = Fresh()
    local state = Typed({ canSearch = true }, "abba", "ok",
        { Row(P.ROW_SONG, "Waterloo"), Row(P.ROW_ARTIST, "Abba"), Row(P.ROW_ALBUM, "Gold") })
    local lines = S.SuggestLines(state, "abba", { asYouType = true, picking = true })
    assertEqual(#lines, 2)
    assertEqual(lines[1].item, 1)
    assertEqual(lines[2].item, 2)
end)

test("a suggestion line becomes the action its click or Enter runs", function()
    local S = Fresh()
    local recent = S.SuggestAction({ type = "recent", text = "abba" }, false)
    assertEqual(recent.run, "term")
    assertEqual(recent.text, "abba")
    local lib = S.SuggestAction({ type = "library", item = 4 }, false)
    assertEqual(lib.run, "library")
    assertEqual(lib.item, 4)
    assertEqual(S.SuggestAction({ type = "spotify", kind = P.ROW_SONG, item = 2 }, false).run, "play")
    assertEqual(S.SuggestAction({ type = "spotify", kind = P.ROW_SONG, item = 2 }, true).run, "choose")
    local artist = S.SuggestAction({ type = "spotify", kind = P.ROW_ARTIST, item = 3 }, false)
    assertEqual(artist.run, "artist")
    assertEqual(artist.item, 3)
    assertEqual(S.SuggestAction({ type = "spotify", kind = P.ROW_ALBUM, item = 1 }, false).run, "open")
    assertEqual(S.SuggestAction({ type = "spotify", kind = P.ROW_PLAYLIST, item = 1 }, false).run, "open")
    assertEqual(S.SuggestAction({ type = "searching" }, false), nil)
    assertEqual(S.SuggestAction({ type = "clear" }, false), nil)
end)
