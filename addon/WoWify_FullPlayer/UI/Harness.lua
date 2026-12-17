-- UI/Harness.lua -- a throwaway demo aid for the Full Player window: it fills the window with
-- invented data, so it can be looked at in a UI simulator (or in game without a companion),
-- where no link answers. Same precedent as the main addon's UI/PanesHarness.lua: never listed
-- in either .toc, and it does nothing when loaded beyond defining itself and registering its
-- slash command, until Run (or the command) is used.
--
-- To use it, load this file as the last file of a scratch copy of the sub-addon (add
-- `UI\Harness.lua` after `Core.lua` in that copy's .toc; do not touch the committed ones).
-- The sub-addon is load-on-demand, so load it before the first call:
--   C_AddOns.LoadAddOn("WoWify_FullPlayer")
--   SlashCmdList["WOWIFYFULL"]("search azeroth 1000 640")
-- The slash command is the only global this file adds (besides the table the client owns):
--   /wowifyfull <scenario> [azeroth|parchment|minimal] [width height]
--   /wowifyfull stop            puts the real link and the real model back
--   /wowifyfull                 lists the scenarios
--
-- How it works. The window reaches the main addon only through `ns.api` (the published
-- `WoWify` table), so the harness swaps that table for one that answers from here and that
-- falls back to the real table for everything it does not fake (State, Themes, Widgets,
-- Panes, Player, Views, L, FullPlayer). The faked parts are the library and search models
-- (`Link.Library`, `Link.Search`), the controls (`Link.Controls`), the session pokes and the
-- slot count (`Link.Session`), the Listen Along state (`Link.TogetherWire`) and the cover
-- file count (`Browser.ArtFilesUsed`). Two reads in the main addon go to its own namespace and
-- not through `ns.api` (`Player.Control` reaches `Link.Controls`, and `Browser.PlayBlocked`
-- reaches `Link.TogetherWire`), and the published `Link` table is that same namespace table,
-- so while the harness is active those two fields of it are replaced too, and put back by
-- `Stop`. The models answer by setting the same State keys the real ones set
-- (`library`, `openList`, `search`, `searchRev`, `searchNotice`, `libraryFailed`) with rows
-- in the real row shapes, with text escaped the way Link/Ingest.lua escapes it.
--
-- The side panel's views read the same State: `queue` (eight rows, with the revision keys
-- `queueRev` / `queueHeldRev` and `canQueueEdit`, so the Queue view lists them) and `lyrics` (a
-- dozen synced lines for the playing song). The queue's right-click menu reaches the faked
-- `Controls.QueueEdit`, which changes the fixture queue and moves its revision on; Next plays
-- the head of the queue. The `idle` and `noqueue` scenarios show the empty states.
--
-- Everything here is invented: no real artist, song, album, person or brand.

local _, ns = ...

local Harness = {}
ns.Harness = Harness

local THEMES = { azeroth = true, parchment = true, minimal = true }
local QUERY = "ember"
local DEFAULT_DELAY = 2 -- seconds a slow answer takes
local SLOTS_SHARE, ART_SHARE = 0.8, 0.8 -- of the two budgets, in the budget scenario

local realApi -- the published table, kept while the harness is active
local fakeApi, fakeLink, fakeWire, fakeControls
local saved -- the two fields of the real Link table that were replaced
local linkWasRunning = false
local run -- what the scenario in force asks of the fakes; replaced by every Run

local function State() return realApi.State end
local function Proto() return (realApi or WoWify).Link.Protocol end

-- ============================================================================
-- Invented data
-- ============================================================================

-- Text goes into State escaped, as Link/Ingest.lua does it: "|" opens a client escape sequence.
local function Escape(text)
    return (tostring(text or ""):gsub("|", "||"))
end

local function Hash(text)
    local h = 0
    for i = 1, #text do h = (h * 31 + text:byte(i)) % 100003 end
    return h
end

local ARTISTS = {
    "Quillfeather Ensemble", "Brass Meridian", "Tallow and Thistle", "Nine Ember Road",
    "Velvet Cartographers", "Saltmarsh Static", "Drowsy Comet Club", "The Hollow Lanterns",
    "Marrowdust", "Orchard of Wrens", "Pale Harbour Choir", "Copper Kettle Parade",
}
local LONG_ARTIST = "The Extraordinarily Long Named Chamber Orchestra of the Seven Distant Valleys"
local OWNERS = {
    "Orrin Vale", "Pell Marrow", "Tamsin Ashby-Rook", "Juniper Holloway", "Dov Calderwick", "Ines Farthing",
}
local TITLE_A = {
    "Lantern", "Paper", "Hollow", "Copper", "Velvet", "Quiet", "Salt", "Amber",
    "Drifting", "Borrowed", "Winter", "Slow", "Glass", "Midnight", "Tin", "Wandering",
}
local TITLE_B = {
    "Season", "Harbour", "Orchard", "Signal", "Cartwheel", "Weather", "Ledger", "Kettle",
    "Meadow", "Almanac", "Lullaby", "Parade", "Compass", "Ribbon", "Thunder",
}
local PLAYLIST_A = {
    "Morning", "Rainy", "Late", "Gentle", "Sunday", "Restless", "Golden", "Distant",
    "Cosy", "Brisk", "Faded", "Open", "Tidy",
}
local PLAYLIST_B = { "Kettle", "Ledger", "Orchard", "Compass", "Meadow", "Almanac", "Lantern" }
local ALBUMS = {
    "Paper Harbour", "Slow Weather", "The Amber Almanac", "Glass Meadow", "Winter Compass",
    "Borrowed Thunder", "Tin Orchard", "Midnight Ledger", "Wandering Ribbon", "Salt and Lantern",
    "Velvet Season", "Hollow Parade", "Copper Lullaby", "Quiet Signal", "Drifting Kettle",
    "Amber Cartwheel", "Lantern Meadow", "Slow Almanac", "Tin Weather",
    "An Exceptionally Long Album Title That Will Never Fit On One Line",
}
local SINGLES = { "Porch Light", "Small Hours", "Tide Table" }

local FEATURED_NAME = "Kettle Hour Favourites"
local PIPE_PLAYLIST = "Night | Shift Radio"
local LONG_PLAYLIST = "A Remarkably Long Playlist Name Collected Over Many Quiet Evenings By Someone Very Thorough"
local PLAYING = { title = "Lantern Season", artist = ARTISTS[1], album = ALBUMS[1], duration = 214 }

-- A song row of an opened list: { title, artist, duration }.
local function Song(title, artist, duration)
    return { title = Escape(title), artist = Escape(artist), duration = duration }
end

-- `count` songs, the same ones every time for the same seed. `artist` names every song's
-- artist, or nil to let them vary.
local function Tracks(seed, count, artist)
    local h = Hash(seed)
    local out = {}
    for i = 1, count do
        local title = TITLE_A[(i * 7 + h) % #TITLE_A + 1] .. " " .. TITLE_B[(i * 4 + h) % #TITLE_B + 1]
        local by = artist or ARTISTS[(i + h) % #ARTISTS + 1]
        -- Only one song of a list is the playing one.
        if title == PLAYING.title and by == PLAYING.artist then by = ARTISTS[2] end
        out[i] = Song(title, by, 140 + (i * 37 + h) % 160)
    end
    if seed == FEATURED_NAME and count >= 6 then
        -- The playing song is in this list, and one title holds a pipe.
        out[4] = Song(PLAYING.title, PLAYING.artist, PLAYING.duration)
        out[6] = Song("Static | Silence", ARTISTS[6], 187)
    end
    return out
end

-- An index row, text escaped. `art` stays nil: no cover reaches the simulator.
local function Row(kind, name, sub, count)
    return { kind = kind, name = Escape(name), sub = Escape(sub or ""), count = count or 0 }
end

-- The library: Liked Songs, 39 playlists with their owners, 20 albums with their artists.
local function LibraryRows()
    local P = Proto()
    local rows = { Row(P.ROW_LIKED, "Liked Songs", "", 120) }
    for i = 1, 39 do
        local name = PLAYLIST_A[i % #PLAYLIST_A + 1] .. " " .. PLAYLIST_B[(i * 5) % #PLAYLIST_B + 1]
        local count = (i * 37) % 110 + 5
        if i == 1 then
            name, count = FEATURED_NAME, 120
        elseif i == 5 then
            name = LONG_PLAYLIST
        elseif i == 8 then
            name = PIPE_PLAYLIST
        end
        rows[#rows + 1] = Row(P.ROW_PLAYLIST, name, OWNERS[i % #OWNERS + 1], count)
    end
    for i = 1, #ALBUMS do
        local artist = ARTISTS[(i * 5) % #ARTISTS + 1]
        if i == #ALBUMS then artist = LONG_ARTIST end
        rows[#rows + 1] = Row(P.ROW_ALBUM, ALBUMS[i], artist, i == 1 and 12 or 8 + (i * 3) % 7)
    end
    return rows
end

-- The 0-based position of the n-th row of `kind` in `rows`, or nil.
local function FindRow(rows, kind, nth)
    local seen = 0
    for i = 1, #rows do
        if rows[i].kind == kind then
            seen = seen + 1
            if seen == (nth or 1) then return i - 1 end
        end
    end
    return nil
end

-- What a search finds, for any text: songs, artists, albums, playlists.
local function ResultRows()
    local P = Proto()
    local rows = {}
    for _, song in ipairs(Tracks("results", 5)) do
        rows[#rows + 1] = { kind = P.ROW_SONG, name = song.title, sub = song.artist, count = song.duration }
    end
    for _, i in ipairs({ 4, 1, 6, 9 }) do
        rows[#rows + 1] = Row(P.ROW_ARTIST, ARTISTS[i], "", 0)
    end
    for i = 1, 6 do
        rows[#rows + 1] = Row(P.ROW_ALBUM, ALBUMS[i], ARTISTS[(i * 5) % #ARTISTS + 1], i == 1 and 12 or 8 + i)
    end
    for i = 2, 5 do
        local name = PLAYLIST_A[i % #PLAYLIST_A + 1] .. " " .. PLAYLIST_B[(i * 5) % #PLAYLIST_B + 1]
        rows[#rows + 1] = Row(P.ROW_PLAYLIST, name, OWNERS[i % #OWNERS + 1], (i * 37) % 110 + 5)
    end
    return rows
end

-- The page of artist `name`: popular songs, albums, singles, a compilation, releases it appears
-- on, related artists. `name` is the text as the row holds it (escaped), used as the seed only.
local function ArtistRows(name)
    local P = Proto()
    local h = Hash(name)
    local rows = {}
    for _, song in ipairs(Tracks("top:" .. name, 5, name)) do
        rows[#rows + 1] = { kind = P.ROW_SONG, name = song.title, sub = name, count = song.duration }
    end
    for i = 1, 4 do
        rows[#rows + 1] = { kind = P.ROW_ALBUM, name = Escape(ALBUMS[(h + i * 3) % #ALBUMS + 1]), sub = name,
            count = 9 + i }
    end
    for i = 1, #SINGLES do
        rows[#rows + 1] = { kind = P.ROW_SINGLE, name = Escape(SINGLES[i]), sub = name, count = i }
    end
    rows[#rows + 1] = { kind = P.ROW_COMPILATION, name = "Collected Weather", sub = name, count = 14 }
    for i = 1, 2 do
        rows[#rows + 1] = { kind = P.ROW_APPEARS_ON, name = Escape(ALBUMS[(h + i * 5) % #ALBUMS + 1]),
            sub = Escape(ARTISTS[(h + i) % #ARTISTS + 1]), count = 10 }
    end
    local added = 0
    for step = 1, #ARTISTS do
        local other = ARTISTS[(h + step) % #ARTISTS + 1]
        if Escape(other) ~= name and added < 4 then
            added = added + 1
            rows[#rows + 1] = Row(P.ROW_ARTIST, other, "", 0)
        end
    end
    return rows
end

-- The songs up next of the side panel's Now playing and Queue views: eight rows in the link's
-- row shape (title, artist, duration), one title long and one holding a pipe.
local function UpNext()
    local rows = Tracks("Up next", 8)
    rows[3] = Song("The Unhurried Procession of Lanterns Along the Old Harbour Wall", ARTISTS[4], 233)
    rows[5] = Song("Static | Silence (Slow Version)", ARTISTS[6], 187)
    return rows
end

-- Synced lyrics of the playing song, { time = seconds, text }, ascending: a dozen invented
-- lines, one empty (a pause between verses). Display text, as State holds it.
local function LyricLines()
    return {
        { time = 8, text = "A lantern on the sill and the kettle going slow" },
        { time = 19, text = "Every window in the harbour wears a borrowed glow" },
        { time = 31, text = "Paper boats are sleeping where the quiet water goes" },
        { time = 43, text = "Nobody is counting what the morning might disclose" },
        { time = 55, text = "" },
        { time = 62, text = "So carry me, season, past the copper weather" },
        { time = 74, text = "Hold the ledger lightly, we were never here together" },
        { time = 86, text = "Hollow orchards humming in a key I used to know" },
        { time = 99, text = "A velvet kind of silence that was worth the long way home" },
        { time = 113, text = "Salt on every signal, amber on the stairs" },
        { time = 126, text = "Light the little lantern, nobody will care" },
        { time = 140, text = "Lantern season, lantern season, let the evening stay" },
    }
end

Harness.Fixture = {
    QUERY = QUERY,
    PLAYING = PLAYING,
    UpNext = UpNext,
    Lyrics = LyricLines,
    Escape = Escape,
    Library = LibraryRows,
    Tracks = Tracks,
    Results = ResultRows,
    Artist = ArtistRows,
    FindRow = FindRow,
}

-- ============================================================================
-- The fake models
-- ============================================================================

-- Runs `fn` as the model's answer: at once, after the scenario's delay, or never. An answer
-- that arrives after another Run began is dropped.
local function Answer(fn)
    local mine = run
    if mine.never then return end
    if mine.delay then
        C_Timer.After(mine.delay, function()
            if run == mine then fn() end
        end)
    else
        fn()
    end
end

local function Noop() end

local function CopyWith(old, changes)
    local new = {}
    for k, v in pairs(old) do new[k] = v end
    for k, v in pairs(changes) do new[k] = v end
    return new
end

-- ---- library --------------------------------------------------------------

local FixtureLibrary = {}

function FixtureLibrary.Open(item)
    local state = State().Get()
    local row = state.library and state.library.rows[(tonumber(item) or -1) + 1]
    if not row then return false, "no such row" end
    local open = state.openList
    if open and open.item == item then
        if open.status == "failed" then
            State().Set({ openList = CopyWith(open, { status = "loading" }) })
            Answer(function() FixtureLibrary.Fill(item) end)
        end
        return true
    end
    State().Set({ openList = { item = item, name = row.name, kind = row.kind, sub = row.sub,
        total = row.count or 0, rows = {}, status = "loading" } })
    Answer(function() FixtureLibrary.Fill(item) end)
    return true
end

-- The songs of the list at `item` arrive (only while that list is still the one open).
function FixtureLibrary.Fill(item)
    local open = State().Get().openList
    if not open or open.item ~= item then return end
    if run.failSets then
        State().Set({ openList = CopyWith(open, { rows = {}, status = "failed" }) })
        return
    end
    local P = Proto()
    local rows
    if open.kind == P.ROW_LIKED then
        rows = Tracks("liked", open.total)
    else
        rows = Tracks(open.name, open.total, P.IsAlbumRow(open.kind) and open.sub or nil)
    end
    State().Set({ openList = CopyWith(open, { rows = rows, status = "ok" }) })
end

function FixtureLibrary.Back()
    if State().Get().openList ~= nil then State().Set({ openList = State().CLEAR }) end
end

-- Puts a held openList table back, for the same revision and a row that is the same list.
function FixtureLibrary.Restore(open, rev)
    local state = State().Get()
    local library = state.library
    if type(open) ~= "table" or rev ~= state.libraryRev or not library or library.rev ~= rev then return false end
    local row = library.rows[(tonumber(open.item) or -1) + 1]
    if not row or row.kind ~= open.kind or row.name ~= open.name or row.sub ~= open.sub then return false end
    State().Set({ openList = open })
    return true
end

function FixtureLibrary.IndexView(state)
    if state.libraryRev == 0 then
        return { rows = {}, total = 0, loading = false, failed = false }
    end
    local library = state.library
    local rows = library and library.rows or {}
    local failed = run.indexStatus == "failed"
    return { rows = rows, total = library and library.total or 0, failed = failed,
        loading = not failed and (library == nil or #rows < library.total) }
end

function FixtureLibrary.View(state)
    if state.libraryRev == 0 then
        return { mode = "none", rows = {}, total = 0, loading = false, failed = false }
    end
    local open = state.openList
    if open then
        return { mode = "detail", rows = open.rows, total = open.total, name = open.name,
            failed = open.status == "failed",
            loading = open.status ~= "failed" and #open.rows < open.total or open.status == "loading" }
    end
    local view = FixtureLibrary.IndexView(state)
    return { mode = "index", rows = view.rows, total = view.total, failed = view.failed, loading = view.loading }
end

-- What the window reports about itself: nothing here asks for data, so these only count.
function FixtureLibrary.SetSplit(on) run.split = on == true end
function FixtureLibrary.SetLastVisible(index) run.lastVisible = tonumber(index) or 0 end
function FixtureLibrary.SetIndexLastVisible(index) run.indexLastVisible = tonumber(index) or 0 end
function FixtureLibrary.SetViewRows(count) run.viewRows = tonumber(count) or 0 end
function FixtureLibrary.WantIndexThrough(index) run.indexWanted = tonumber(index) or 0 end
FixtureLibrary.Hover = Noop

-- ---- search ---------------------------------------------------------------

local FixtureSearch = {}

-- The rows of the set a query, depth and title name.
local function SetRows(depth, title)
    if depth == 0 then return ResultRows() end
    return ArtistRows(title)
end

-- A new result set was asked for: the rows go and it shows as loading until it arrives.
-- `key` is where the set begins: "search" (what the page shows) or "suggest" (the list's).
local function BeginSet(query, depth, title, key)
    key = key or "search"
    local set = { query = query, title = title, rev = 0, status = "loading", total = 0, rows = {}, depth = depth }
    State().Set({ [key] = set })
    Answer(function()
        if State().Get()[key] ~= set then return end
        if run.failSets then
            State().Set({ [key] = CopyWith(set, { status = "failed" }) })
            return
        end
        run.rev = run.rev + 1
        local rows = SetRows(depth, title)
        State().Set({ [key] = CopyWith(set, { rev = run.rev, status = "ok", total = #rows, rows = rows }),
            searchRev = run.rev })
    end)
end

local function Patch(changes)
    local old = State().Get().search
    if old then State().Set({ search = CopyWith(old, changes) }) end
end

-- The set the list under the box reads: the typed search's while one is live.
function FixtureSearch.Live(state) return state.suggest or state.search end

-- A typed search's set becomes the page's.
function FixtureSearch.Promote()
    local s = State().Get().suggest
    if not s then return false end
    State().Set({ search = s, suggest = State().CLEAR })
    return true
end

-- A typing session that led nowhere ends: the page's set is asked for again.
function FixtureSearch.Restore()
    if not State().Get().suggest then return false end
    State().Set({ suggest = State().CLEAR })
    local s = State().Get().search
    if s then BeginSet(s.query, 0, nil) end
    return true
end

function FixtureSearch.Submit(text, _, typed)
    local P = Proto()
    text = P.ClipSearchText(tostring(text or ""))
    if text == "" then
        if typed and State().Get().suggest then return FixtureSearch.Restore() end
        if State().Get().search ~= nil then State().Set({ search = State().CLEAR }) end
        if State().Get().suggest ~= nil then State().Set({ suggest = State().CLEAR }) end
        return true
    end
    if State().Get().canSearch ~= true then return false, "search is not available" end
    if typed then
        BeginSet(text, 0, nil, "suggest")
        return true
    end
    local g = State().Get().suggest
    if g and g.query == text and (g.status == "ok" or g.status == "loading") then
        return FixtureSearch.Promote()
    end
    State().Set({ suggest = State().CLEAR })
    BeginSet(text, 0, nil)
    return true
end

function FixtureSearch.OpenArtist(item)
    local s = State().Get().search
    local row = s and s.rows[(tonumber(item) or -1) + 1]
    if not row or row.kind ~= Proto().ROW_ARTIST then return false, "no such artist" end
    BeginSet(s.query, 1, row.name)
    return true
end

-- The songs of an album or playlist of the current set arrive.
local function FillOpen(item)
    local s = State().Get().search
    local open = s and s.open
    if not open or open.item ~= item then return end
    if run.failSets then
        Patch({ open = CopyWith(open, { rows = {}, status = "failed" }) })
        return
    end
    local P = Proto()
    local rows = Tracks(open.name, open.total, P.IsAlbumRow(open.kind) and open.sub or nil)
    Patch({ open = CopyWith(open, { rows = rows, status = "ok" }) })
end

function FixtureSearch.Open(item)
    local P = Proto()
    local s = State().Get().search
    local row = s and s.rows[(tonumber(item) or -1) + 1]
    if not row or not (P.IsAlbumRow(row.kind) or row.kind == P.ROW_PLAYLIST) then return false, "no such list" end
    if s.open and s.open.item == item then return true end
    Patch({ open = { item = item, name = row.name, sub = row.sub, kind = row.kind,
        total = row.count or 0, rows = {}, status = "loading" } })
    Answer(function() FillOpen(item) end)
    return true
end

-- An opened list closes; an artist's page returns to the query's results.
function FixtureSearch.Back()
    local s = State().Get().search
    if not s then return false, "nothing to go back from" end
    if s.open then
        local new = {}
        for k, v in pairs(s) do
            if k ~= "open" then new[k] = v end
        end
        State().Set({ search = new })
        return true
    end
    if (s.depth or 0) > 0 then
        BeginSet(s.query, 0, nil)
        return true
    end
    return false, "nothing to go back from"
end

function FixtureSearch.RestoreOpen(open, rev)
    local s = State().Get().search
    if type(open) ~= "table" or not s or rev ~= s.rev then return false end
    local row = s.rows[(tonumber(open.item) or -1) + 1]
    if not row or row.kind ~= open.kind or row.name ~= open.name or row.sub ~= open.sub then return false end
    Patch({ open = open })
    return true
end

function FixtureSearch.SetLastVisible(index) run.searchLastVisible = tonumber(index) or 0 end
function FixtureSearch.SetViewRows(count) run.searchViewRows = tonumber(count) or 0 end

-- ---- controls -------------------------------------------------------------

local FixtureControls = {}

local function Unavailable()
    if State().Get().connected ~= true then return "not connected" end
    return nil
end

-- The song now playing changes, as it does when the companion reports one. Only the song the
-- fixture has lyrics for keeps them; any other has none.
local function PlaySong(song)
    local state = State()
    local patch = { title = song.title, artist = song.artist, album = state.CLEAR,
        coArtists = state.CLEAR, duration = song.duration, position = 0, positionAt = GetTime(),
        playing = true, liked = false }
    if song.title ~= Escape(PLAYING.title) or song.artist ~= Escape(PLAYING.artist) then
        patch.lyrics, patch.lyricsSynced, patch.lyricsStatus = state.CLEAR, state.CLEAR, "none"
    end
    state.Set(patch)
end

-- The queue changes: new rows under a new revision, which the held revision follows (the
-- rows were "read again"), as the main addon's menu and its staleness check expect.
local function SetQueue(rows)
    local rev = (State().Get().queueRev or 0) % 255 + 1
    State().Set({ queue = rows, queueRev = rev, queueHeldRev = rev })
end

local function Stepped(by)
    local queue = run.queue
    run.queuePos = ((run.queuePos - 1 + by) % #queue) + 1
    PlaySong(queue[run.queuePos])
    return true
end

function FixtureControls.Play()
    if Unavailable() then return false, Unavailable() end
    State().Set({ playing = true, positionAt = GetTime() })
    return true
end

function FixtureControls.Pause()
    if Unavailable() then return false, Unavailable() end
    State().Set({ playing = false, position = State().EffectivePosition() or 0, positionAt = GetTime() })
    return true
end

-- Next plays the head of the queue and takes it off; with an empty queue it steps through the
-- fixture's own list.
function FixtureControls.Next()
    if Unavailable() then return false, Unavailable() end
    local queue = State().Get().queue
    if type(queue) == "table" and #queue > 0 then
        local rows = {}
        for i = 2, #queue do rows[#rows + 1] = queue[i] end
        PlaySong(queue[1])
        SetQueue(rows)
        return true
    end
    return Stepped(1)
end

function FixtureControls.Prev()
    if Unavailable() then return false, Unavailable() end
    return Stepped(-1)
end

function FixtureControls.Seek(seconds)
    if Unavailable() then return false, Unavailable() end
    if type(seconds) ~= "number" then return false, "seek needs a number of seconds" end
    State().Set({ position = math.max(0, seconds), positionAt = GetTime() })
    return true
end

function FixtureControls.SetShuffle(on)
    if Unavailable() then return false, Unavailable() end
    State().Set({ shuffle = on == true })
    return true
end

function FixtureControls.SetLike(on)
    if Unavailable() then return false, Unavailable() end
    State().Set({ liked = on == true })
    return true
end

function FixtureControls.SetRepeat(mode)
    if Unavailable() then return false, Unavailable() end
    State().Set({ repeatMode = mode })
    return true
end

function FixtureControls.SetVolume(level)
    if type(level) ~= "number" then return false, "volume needs a number" end
    if State().Get().canVolume ~= true then return false, "volume is not available" end
    State().Set({ volume = math.max(0, math.min(level, 100)) / 100 })
    return true
end

-- Starts library row `item` (from song `track`, 0-based).
function FixtureControls.PlayList(item, track)
    local state = State().Get()
    local row = state.library and state.library.rows[(tonumber(item) or -1) + 1]
    if not row then return false, "no such row" end
    local open = state.openList
    local songs = open and open.item == item and open.rows or {}
    local song = songs[(track or 0) + 1] or Tracks(row.name, math.max(row.count or 1, 1))[(track or 0) + 1]
    if not song then return false, "no such song" end
    PlaySong(song)
    return true
end

-- Plays, or queues (queueing changes nothing visible here), result row `item`.
function FixtureControls.SearchPlay(_, item, track, action)
    local P = Proto()
    local s = State().Get().search
    local row = s and s.rows[(tonumber(item) or -1) + 1]
    if not row then return false, "no such row" end
    if action ~= P.SEARCH_ACT_PLAY then return true end
    local song
    if track ~= nil and s.open and s.open.item == item then
        song = s.open.rows[track + 1]
    elseif row.kind == P.ROW_SONG then
        song = { title = row.name, artist = row.sub, duration = row.count }
    else
        song = Tracks(row.name, math.max(row.count or 1, 1))[1]
    end
    if not song then return false, "no such song" end
    PlaySong(song)
    return true
end

-- The rows of `queue` after edit `op` on 0-based `index` (and `to`), as the companion does it;
-- a jump also returns the song now playing.
local function EditedQueue(op, index, to, queue)
    local P = Proto()
    local rows = {}
    for i = 1, #queue do rows[i] = queue[i] end
    if op == P.QUEUE_OP_CLEAR then return {} end
    if op == P.QUEUE_OP_REMOVE then
        table.remove(rows, index + 1)
    elseif op == P.QUEUE_OP_MOVE then
        table.insert(rows, to + 1, table.remove(rows, index + 1))
    elseif op == P.QUEUE_OP_JUMP then
        local song = rows[index + 1]
        for _ = 1, index + 1 do table.remove(rows, 1) end
        return rows, song
    end
    return rows
end

-- Edits the songs up next: the same refusals as the link's, then the change arrives like an
-- answer (at once, or after the scenario's delay) and moves the queue's revision on. An edit
-- made against rows that are no longer the held ones is sent and has no effect, as when the
-- companion refuses a stale revision.
function FixtureControls.QueueEdit(op, index, to, rev)
    local P = Proto()
    if Unavailable() then return false, Unavailable() end
    local state = State().Get()
    if state.canQueueEdit ~= true then return false, "queue editing is not available" end
    if run.together and run.together.listening == true then return false, "listening to a session" end
    local queue = type(state.queue) == "table" and state.queue or {}
    rev = rev or state.queueHeldRev
    if not rev or rev == 0 then return false, "no queue held" end
    index, to = index or 0, to or 0
    if op ~= P.QUEUE_OP_CLEAR then
        if index >= #queue then return false, "no such row" end
        if op == P.QUEUE_OP_MOVE and to >= #queue then return false, "no such row" end
    end
    if not P.EncodeQueueEdit(op, rev, index, to) then return false, "not a valid queue edit" end
    Answer(function()
        local now = State().Get()
        if now.queueHeldRev ~= rev then return end
        local rows, song = EditedQueue(op, index, to, now.queue or {})
        if song then PlaySong(song) end
        SetQueue(rows)
    end)
    return true
end

function FixtureSearch.Play(item, track, action)
    local s = State().Get().search
    if not s or (s.rev or 0) == 0 then return false, "no results" end
    return FixtureControls.SearchPlay(s.rev, item, track, action)
end

-- ============================================================================
-- The fake published table
-- ============================================================================

local function Inherit(own, base)
    return setmetatable(own, { __index = base })
end

local function Build()
    local link, browser = realApi.Link, realApi.Browser
    fakeControls = Inherit(FixtureControls, link.Controls)
    fakeWire = Inherit({ PlayerState = function() return run.together end }, link.TogetherWire)
    fakeLink = Inherit({
        Library = Inherit(FixtureLibrary, link.Library),
        Search = Inherit(FixtureSearch, link.Search),
        Controls = fakeControls,
        TogetherWire = fakeWire,
        Session = Inherit({ Poke = Noop, SlotsUsed = function() return run.slots end }, link.Session),
    }, link)
    fakeApi = Inherit({
        Link = fakeLink,
        Browser = Inherit({ ArtFilesUsed = function() return run.art end }, browser),
    }, realApi)
end

local function ResetLogic(api)
    ns.nav = ns.Nav.New(50)
    ns.cache = ns.PageCache.New(12, 4000)
    ns.pages = ns.Pages.New(api, ns.nav, ns.cache)
end

-- ============================================================================
-- Scenarios
-- ============================================================================

local function ResultsAddress()
    return { kind = "search", query = QUERY }
end

local function ArtistAddress()
    local rows = ResultRows()
    local item = FindRow(rows, Proto().ROW_ARTIST, 1)
    return { kind = "artist", query = QUERY, item = item, name = rows[item + 1].name }
end

local function RelatedAddress()
    local artist = ArtistAddress()
    local rows = ArtistRows(artist.name)
    local item = FindRow(rows, Proto().ROW_ARTIST, 1)
    return { kind = "artist", query = QUERY, item = item, name = rows[item + 1].name,
        fromArtist = artist.name, fromArtistItem = artist.item }
end

local function SearchListAddress()
    local rows = ResultRows()
    local item = FindRow(rows, Proto().ROW_ALBUM, 1)
    local row = rows[item + 1]
    return { kind = "searchList", query = QUERY, item = item, name = row.name, sub = row.sub, kindRow = row.kind }
end

local function ListAddress(item) return function() return { kind = "list", item = item } end end

-- name -> { steps = functions that make the addresses visited in order, what = what it shows,
-- flags merged into the run }.
local SCENARIOS = {
    { name = "library", what = "the library grid",
        steps = { function() return { kind = "library" } end } },
    { name = "list", what = "a 120-song playlist, the playing song marked", steps = { ListAddress(1) } },
    { name = "album", what = "a 12-song album", steps = { ListAddress(1 + 39) } },
    { name = "liked", what = "Liked Songs", steps = { ListAddress(0) } },
    { name = "search", what = "search results: songs, artists, albums, playlists",
        steps = { ResultsAddress } },
    { name = "artist", what = "an artist page, reached from the results",
        steps = { ResultsAddress, ArtistAddress } },
    { name = "related", what = "a related artist's page (the parent is named in the address)",
        steps = { ResultsAddress, ArtistAddress, RelatedAddress } },
    { name = "searchlist", what = "an album opened from the results",
        steps = { ResultsAddress, SearchListAddress } },
    { name = "empty", what = "an empty library", steps = { function() return { kind = "library" } end },
        flags = { emptyLibrary = true } },
    { name = "loading", what = "the index never arrives",
        steps = { function() return { kind = "library" } end }, flags = { indexStatus = "loading" } },
    { name = "failed", what = "the index and every set fail",
        steps = { function() return { kind = "library" } end },
        flags = { indexStatus = "failed", failSets = true } },
    { name = "slow", what = "lists and sets answer after two seconds (try back and forward)",
        steps = { ListAddress(1) }, flags = { delay = DEFAULT_DELAY } },
    { name = "locked", what = "Listen Along follower: controls greyed with the reason",
        steps = { ListAddress(1) },
        flags = { together = { listening = true, locked = true, canControl = false, host = "Orrin Vale" } } },
    { name = "nosearch", what = "a player that cannot search", steps = { function() return { kind = "library" } end },
        state = { canSearch = false } },
    { name = "novolume", what = "a player with no volume control",
        steps = { function() return { kind = "library" } end }, state = { canVolume = false } },
    { name = "budget", what = "the link slots and the cover files at 80%: the warning line",
        steps = { function() return { kind = "library" } end }, flags = { budget = true } },
    { name = "paused", what = "a paused song", steps = { function() return { kind = "library" } end },
        state = { playing = false } },
    { name = "idle", what = "connected and nothing playing: the side panel's idle states",
        steps = { function() return { kind = "library" } end }, flags = { nothing = true } },
    { name = "noqueue", what = "a song playing and nothing up next: an empty queue",
        steps = { function() return { kind = "library" } end }, flags = { noQueue = true } },
}

local BY_NAME = {}
for _, scenario in ipairs(SCENARIOS) do BY_NAME[scenario.name] = scenario end

function Harness.Scenarios()
    local names = {}
    for i, scenario in ipairs(SCENARIOS) do names[i] = scenario.name end
    return names
end

-- What each scenario shows, by name.
function Harness.Describe(name)
    return BY_NAME[name] and BY_NAME[name].what or nil
end

-- ============================================================================
-- Run and Stop
-- ============================================================================

local function NewRun(scenario)
    local P = Proto()
    local flags = scenario.flags or {}
    local songs = Tracks("Up next", 30)
    local budget = flags.budget
    return {
        scenario = scenario.name,
        delay = flags.delay, never = flags.never, failSets = flags.failSets,
        indexStatus = flags.indexStatus or "ok", emptyLibrary = flags.emptyLibrary,
        together = flags.together, rev = 0,
        slots = budget and math.floor(P.POOL_SIZE * SLOTS_SHARE) or 120,
        art = budget and math.floor(P.ART_FILES * ART_SHARE) or 8,
        queue = songs, queuePos = 1,
    }
end

-- The real model's keys go; the fixture library and the playing song come in.
local function Seed(scenario)
    local state = State()
    state.Set({ library = state.CLEAR, openList = state.CLEAR, search = state.CLEAR,
        libraryFailed = state.CLEAR, searchRev = state.CLEAR, searchNotice = 0 })
    local patch = {
        connected = true, source = "harness", playing = true,
        title = Escape(PLAYING.title), artist = Escape(PLAYING.artist), album = Escape(PLAYING.album),
        coArtists = state.CLEAR, duration = PLAYING.duration, position = 61, positionAt = GetTime(),
        shuffle = false, repeatMode = "off", liked = false, volume = 0.6,
        canSeek = true, canNext = true, canPrev = true, canLike = true, canShuffle = true,
        canRepeat = true, canVolume = true, canSearch = true, libraryRev = 1,
        -- The side panel: eight songs up next that can be edited (a source that holds a queue,
        -- so the Queue view lists rows and not "no source") and the playing song's lyrics. The
        -- lyrics revision is not set: the link's lyrics module would read that as a new song
        -- and drop the lines.
        queue = UpNext(), queueRev = 1, queueHeldRev = 1, canQueueEdit = true,
        lyrics = LyricLines(), lyricsSynced = true, lyricsStatus = "ok", lyricsHeldRev = 1,
    }
    if scenario.flags and scenario.flags.nothing then
        -- Connected, and nothing is playing: no song, no queue, no lyrics.
        patch.title, patch.artist, patch.album, patch.duration = state.CLEAR, state.CLEAR, state.CLEAR, state.CLEAR
        patch.position, patch.playing = 0, false
        patch.queue = {}
        patch.lyrics, patch.lyricsSynced, patch.lyricsStatus = state.CLEAR, state.CLEAR, state.CLEAR
        patch.lyricsHeldRev = state.CLEAR
    end
    if scenario.flags and scenario.flags.noQueue then
        patch.queue = {}
    end
    for key, value in pairs(scenario.state or {}) do patch[key] = value end
    if run.indexStatus == "failed" then patch.libraryFailed = true end
    if run.indexStatus == "ok" then
        local rows = run.emptyLibrary and {} or LibraryRows()
        patch.library = { rev = 1, total = #rows, rows = rows }
    end
    state.Set(patch)
end

local function StopRealLink()
    local session = realApi.Link.Session
    if session and session.IsRunning and session.IsRunning() == true then
        linkWasRunning = true
        session.Stop()
    end
end

local function Install()
    if not fakeApi then Build() end
    if saved == nil then
        saved = { Controls = realApi.Link.Controls, TogetherWire = realApi.Link.TogetherWire }
    end
    -- The two reads that bypass ns.api (see the header).
    realApi.Link.Controls = fakeControls
    realApi.Link.TogetherWire = fakeWire
    ns.api = fakeApi
end

-- Run(scenario, opts): opts = { theme = "azeroth"|"parchment"|"minimal", width, height }.
-- Opens the window on the scenario's page with the fake models in place. Returns true, or
-- false and a reason (also printed).
function Harness.Run(scenario, opts)
    opts = opts or {}
    local def = BY_NAME[scenario]
    if not def then
        print("WoWify full player harness: unknown scenario '" .. tostring(scenario) .. "'. "
            .. table.concat(Harness.Scenarios(), ", "))
        return false, "unknown scenario"
    end
    if not (ns.Window and ns.pages and ns.api) then
        print("WoWify full player harness: the Full Player did not start (see its version message).")
        return false, "not started"
    end
    realApi = realApi or ns.api
    if ns.Window.IsOpen() then ns.Window.Close(true) end
    StopRealLink()
    run = NewRun(def)
    Install()
    Seed(def)
    ResetLogic(ns.api)

    if opts.theme then
        if not realApi.Themes.Apply(opts.theme) then
            print("WoWify full player harness: unknown theme '" .. tostring(opts.theme) .. "'.")
        end
    end
    ns.Window.Open(true)
    if opts.width and opts.height then ns.Window.SetSize(opts.width, opts.height) end
    for i, step in ipairs(def.steps) do
        local address = step()
        -- The window opens on the library by itself.
        if not (i == 1 and address.kind == "library") then
            local ok, reason = ns.Window.Go(address)
            if not ok then
                print(("WoWify full player harness: step %d (%s) was refused: %s"):format(
                    i, address.kind, tostring(reason)))
                return false, reason
            end
        end
    end
    return true
end

-- Puts the real models, controls and link back and empties the store.
function Harness.Stop()
    if not realApi then return end
    if ns.Window.IsOpen() then ns.Window.Close(true) end
    run = nil -- answers still on their way are dropped
    ns.api = realApi
    if saved then
        realApi.Link.Controls = saved.Controls
        realApi.Link.TogetherWire = saved.TogetherWire
        saved = nil
    end
    ResetLogic(realApi)
    State().Reset()
    if linkWasRunning then
        linkWasRunning = false
        local session = realApi.Link.Session
        if session and session.Start then session.Start() end
    end
    realApi = nil
end

-- ============================================================================
-- Slash command
-- ============================================================================

-- The command the sub-addon's Core registered before this file ran, if any.
local realHandler = SlashCmdList["WOWIFYFULL"]

local function HandleSlashCommand(msg)
    local words = {}
    for word in tostring(msg or ""):gmatch("%S+") do words[#words + 1] = word:lower() end
    local name = words[1]
    if name == "timing" and realHandler then
        -- The readout belongs to the real command; it is handed on as typed.
        realHandler(msg)
        return
    end
    if name == "stop" then
        Harness.Stop()
        print("WoWify full player harness: stopped. Type /reload before using the real link again.")
        return
    end
    if not name then
        print("WoWify full player harness: /wowifyfull <scenario> [azeroth|parchment|minimal] [width height]")
        print("  scenarios: " .. table.concat(Harness.Scenarios(), ", "))
        return
    end
    local opts, numbers = {}, {}
    for i = 2, #words do
        if THEMES[words[i]] then
            opts.theme = words[i]
        elseif tonumber(words[i]) then
            numbers[#numbers + 1] = tonumber(words[i])
        end
    end
    if #numbers >= 2 then opts.width, opts.height = numbers[1], numbers[2] end
    local ok, err = pcall(Harness.Run, name, opts)
    if not ok then print("WoWify full player harness: " .. tostring(err)) end
end

SLASH_WOWIFYFULL1 = "/wowifyfull"
SlashCmdList["WOWIFYFULL"] = HandleSlashCommand
