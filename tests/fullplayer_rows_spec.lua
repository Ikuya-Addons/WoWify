-- tests/fullplayer_rows_spec.lua -- spec for the full player's row builders.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local P = {
    ROW_RECENT = 1, ROW_LIKED = 2, ROW_PLAYLIST = 3, ROW_ALBUM = 4, ROW_SONG = 5,
    ROW_ARTIST = 6, ROW_SINGLE = 7, ROW_COMPILATION = 8, ROW_APPEARS_ON = 9,
}
local S = {
    WOWIFY_SEARCH_SONGS = "Songs", WOWIFY_SEARCH_TOP_SONGS = "Top songs",
    WOWIFY_SEARCH_ARTISTS = "Artists", WOWIFY_SEARCH_RELATED_ARTISTS = "Fans also like",
    WOWIFY_SEARCH_ALBUMS = "Albums", WOWIFY_SEARCH_SINGLES = "Singles and EPs",
    WOWIFY_SEARCH_COMPILATIONS = "Compilations", WOWIFY_SEARCH_APPEARS_ON = "Appears on",
    WOWIFY_SEARCH_PLAYLISTS = "Playlists",
}

local function Fresh()
    local ns = {}
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/Locales/enUS.lua"))("WoWify_FullPlayer", ns)
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/Logic/Rows.lua"))("WoWify_FullPlayer", ns)
    return ns.Rows, ns.L
end

local function Index()
    return { rows = {
        { kind = P.ROW_RECENT, name = "R", sub = "s", art = "a0" },
        { kind = P.ROW_PLAYLIST, name = "P1", sub = "p", art = "a1" },
        { kind = P.ROW_ALBUM, name = "A1", sub = "b" },
        { kind = P.ROW_PLAYLIST, name = "P2", sub = "p" },
    }, total = 4, loading = false, failed = false }
end

test("the sidebar keeps the 0-based index of every row", function()
    local Rows = Fresh()
    local rows = Rows.Sidebar(Index(), nil, P)
    assertEqual(#rows, 4)
    assertEqual(rows[1].type, "item")
    assertEqual(rows[2].item, 1)
    assertEqual(rows[2].name, "P1")
    assertEqual(rows[2].art, "a1")
    assertEqual(rows[4].item, 3)
end)

test("a filter keeps only its kinds and the original indexes", function()
    local Rows = Fresh()
    local rows = Rows.Sidebar(Index(), "albums", P)
    assertEqual(#rows, 1)
    assertEqual(rows[1].item, 2)
    rows = Rows.Sidebar(Index(), "playlists", P)
    assertEqual(#rows, 2)
    assertEqual(rows[2].item, 3)
end)

test("a filter that matches nothing yields all rows and no chip", function()
    local Rows = Fresh()
    local view = { rows = { { kind = P.ROW_PLAYLIST, name = "P" } }, loading = false }
    assertEqual(#Rows.Sidebar(view, "albums", P), 1)
    local chips = Rows.Chips(view, P, S)
    assertEqual(#chips, 1)
    assertEqual(chips[1].filter, "playlists")
    assertEqual(chips[1].label, "Playlists", "the main addon's word")
    assertEqual(#Rows.Chips({ rows = {} }, P, S), 0)
    local all = Rows.Chips(Index(), P, S)
    assertEqual(#all, 2)
    assertEqual(all[2].label, "Albums")
end)

test("the sidebar ends with a loading or failed row", function()
    local Rows = Fresh()
    local view = Index()
    view.loading = true
    local rows = Rows.Sidebar(view, nil, P)
    assertEqual(rows[#rows].type, "loading")
    view.failed, view.loading = true, false
    rows = Rows.Sidebar(view, nil, P)
    assertEqual(rows[#rows].type, "failed")
    assertEqual(#rows, 5)
end)

test("five tiles in three columns make two strips", function()
    local Rows = Fresh()
    local list = {}
    for i = 1, 5 do list[i] = { kind = P.ROW_ALBUM, name = "N" .. i, sub = "s", art = "x" } end
    local strips = Rows.Tiles(list, 3)
    assertEqual(#strips, 2)
    assertEqual(#strips[1], 3)
    assertEqual(#strips[2], 2)
    assertEqual(strips[2][1].item, 3)
    assertEqual(strips[2][2].name, "N5")
    assertEqual(#Rows.Tiles({}, 3), 0)
    assertEqual(#Rows.Tiles(list, 0), 5, "columns clamp to one")
end)

test("rows: item rows, strips and runs carry cell", function()
    local Rows = Fresh()
    local view = Index()
    view.rows[2].cell = 6
    view.rows[4].cell = 255
    local items = Rows.Sidebar(view, nil, P)
    assertEqual(items[2].cell, 6, "sidebar row")
    assertEqual(items[1].cell, nil, "a row without one")
    assertEqual(items[4].cell, 255, "a whole file")
    local strips = Rows.Tiles({ { kind = P.ROW_ALBUM, name = "N", art = 2, cell = 9 },
        { kind = P.ROW_ALBUM, name = "M", art = 2 } }, 2)
    assertEqual(strips[1][1].cell, 9, "tile")
    assertEqual(strips[1][2].cell, nil, "tile without one")
    local results = Rows.Results({ rows = {
        { kind = P.ROW_ALBUM, name = "Al1", art = 3, cell = 14 }, { kind = P.ROW_ALBUM, name = "Al2", art = 3 },
    }, loading = false }, 2, false, P, S)
    assertEqual(results[2].tiles[1].cell, 14, "result run")
    assertEqual(results[2].tiles[2].cell, nil, "result run without one")
end)

test("a song is playing when title and artist both match", function()
    local Rows = Fresh()
    local view = { rows = { { title = "T", artist = "A", duration = 60 }, { title = "T", artist = "B" } } }
    local rows = Rows.Songs(view, { title = "T", artist = "A" })
    assertEqual(rows[1].type, "track")
    assertEqual(rows[1].track, 0)
    assertEqual(rows[1].isPlaying, true)
    assertEqual(rows[2].isPlaying, false)
    assertEqual(rows[2].track, 1)
    assertEqual(Rows.Songs(view, nil)[1].isPlaying, false)
    assertEqual(Rows.Songs(view, {})[1].isPlaying, false)
end)

test("song rows carry the picture and the room for it, and nothing else changes without pictures", function()
    local Rows = Fresh()
    local view = { songArt = true, rows = {
        { title = "T", artist = "A", duration = 60, art = 3, cell = 7 },
        { title = "U", artist = "B", art = 0 },
        { title = "V", artist = "C" } } }
    local rows = Rows.Songs(view, nil)
    assertEqual(rows[1].art, 3); assertEqual(rows[1].cell, 7); assertEqual(rows[1].room, true)
    assertEqual(rows[2].art, 0); assertEqual(rows[2].room, true)
    assertEqual(rows[3].art, nil); assertEqual(rows[3].room, true, "unanswered rows keep the square")
    local plain = Rows.Songs({ rows = { { title = "T", artist = "A", duration = 60 } } }, nil)[1]
    assertEqual(plain.room, false)
    assertEqual(plain.art, nil); assertEqual(plain.cell, nil)
    assertEqual(plain.title, "T"); assertEqual(plain.duration, 60); assertEqual(plain.track, 0)
    assertEqual(Rows.Songs({ songArt = "yes", rows = { { title = "T" } } }, nil)[1].room, false, "only true counts")
end)

test("songs end with loading or failed as the view says", function()
    local Rows = Fresh()
    local rows = Rows.Songs({ rows = { { title = "T", artist = "A" } }, loading = true }, nil)
    assertEqual(rows[2].type, "loading")
    rows = Rows.Songs({ rows = {}, failed = true, loading = true }, nil)
    assertEqual(rows[1].type, "failed")
end)

test("results get a heading per run of one kind, songs as rows and the rest as tiles", function()
    local Rows = Fresh()
    local view = { rows = {
        { kind = P.ROW_SONG, name = "S1", sub = "a1", count = 100 },
        { kind = P.ROW_SONG, name = "S2", sub = "a2", count = 90 },
        { kind = P.ROW_ARTIST, name = "Ar", sub = "", count = 0, art = "x" },
        { kind = P.ROW_ALBUM, name = "Al1" }, { kind = P.ROW_ALBUM, name = "Al2" },
        { kind = P.ROW_ALBUM, name = "Al3" },
    }, loading = false }
    local rows = Rows.Results(view, 2, false, P, S)
    assertEqual(rows[1].type, "header")
    assertEqual(rows[1].text, "Songs")
    assertEqual(rows[2].type, "song")
    assertEqual(rows[2].item, 0)
    assertEqual(rows[2].title, "S1")
    assertEqual(rows[2].artist, "a1")
    assertEqual(rows[2].duration, 100)
    assertEqual(rows[3].item, 1)
    assertEqual(rows[4].text, "Artists")
    assertEqual(rows[5].type, "tiles")
    assertEqual(rows[5].tiles[1].item, 2)
    assertEqual(rows[6].text, "Albums")
    assertEqual(#rows[7].tiles, 2)
    assertEqual(rows[7].tiles[2].item, 4)
    assertEqual(#rows[8].tiles, 1)
    assertEqual(rows[8].tiles[1].item, 5)
    assertEqual(#rows, 8)
end)

test("a mixed set shows every row once, grouped by kind, each keeping its position in the set", function()
    local Rows = Fresh()
    local view = { mixed = true, rows = {
        { kind = P.ROW_SONG, name = "S1", sub = "a1", count = 100 },
        { kind = P.ROW_ARTIST, name = "Ar1" },
        { kind = P.ROW_SONG, name = "S2", sub = "a2", count = 90 },
        { kind = P.ROW_ALBUM, name = "Al1" },
        { kind = P.ROW_ARTIST, name = "Ar2" },
        { kind = P.ROW_SONG, name = "S3", sub = "a3", count = 80 },
    } }
    local rows = Rows.Results(view, 4, false, P, S)
    local out = {}
    for i = 1, #rows do
        local r = rows[i]
        if r.type == "header" then
            out[#out + 1] = "#" .. r.text
        elseif r.type == "song" then
            out[#out + 1] = r.title .. "@" .. r.item
        elseif r.type == "tiles" then
            for t = 1, #r.tiles do out[#out + 1] = r.tiles[t].name .. "@" .. r.tiles[t].item end
        end
    end
    assertEqual(table.concat(out, ","), "#Songs,S1@0,S2@2,S3@5,#Artists,Ar1@1,Ar2@4,#Albums,Al1@3")
end)

test("a set that is not mixed keeps a heading per run", function()
    local Rows = Fresh()
    local view = { mixed = false, rows = {
        { kind = P.ROW_SONG, name = "S1" }, { kind = P.ROW_ARTIST, name = "Ar" }, { kind = P.ROW_SONG, name = "S2" },
    } }
    local rows = Rows.Results(view, 4, false, P, S)
    local headings = 0
    for i = 1, #rows do if rows[i].type == "header" then headings = headings + 1 end end
    assertEqual(headings, 3, "three runs")
end)

test("an artist page labels its artists Fans also like and its songs Top songs", function()
    local Rows = Fresh()
    local view = { rows = {
        { kind = P.ROW_SONG, name = "S" }, { kind = P.ROW_ARTIST, name = "Ar" },
        { kind = P.ROW_SINGLE, name = "E" }, { kind = P.ROW_COMPILATION, name = "C" },
        { kind = P.ROW_APPEARS_ON, name = "X" }, { kind = P.ROW_PLAYLIST, name = "Pl" },
    } }
    local rows = Rows.Results(view, 4, true, P, S)
    local headings = {}
    for i = 1, #rows do
        if rows[i].type == "header" then headings[#headings + 1] = rows[i].text end
    end
    assertEqual(table.concat(headings, "|"),
        "Top songs|Fans also like|Singles and EPs|Compilations|Appears on|Playlists")
    assertEqual(Rows.Results({ rows = { { kind = P.ROW_ARTIST, name = "Ar" } } }, 4, false, P, S)[1].text, "Artists")
end)

test("results end with loading or failed", function()
    local Rows = Fresh()
    local view = { rows = { { kind = P.ROW_SONG, name = "S" } }, loading = true }
    local rows = Rows.Results(view, 3, false, P, S)
    assertEqual(rows[#rows].type, "loading")
    view.failed = true
    rows = Rows.Results(view, 3, false, P, S)
    assertEqual(rows[#rows].type, "failed")
    assertEqual(#Rows.Results({ rows = {} }, 3, false, P, S), 0)
end)

test("the locale falls back to the key", function()
    local _, L = Fresh()
    assertEqual(L.FULLPLAYER_NOT_A_KEY, "FULLPLAYER_NOT_A_KEY")
    assert(L.FULLPLAYER_YOUR_LIBRARY ~= "FULLPLAYER_YOUR_LIBRARY", "defined")
end)
