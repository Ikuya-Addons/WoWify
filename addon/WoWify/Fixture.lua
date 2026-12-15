-- Fixture.lua -- a believable fake track source that feeds ns.State while
-- there is no real companion link (the gamepad downlink, and
-- with it the only planned inbound channel, was removed; the player must
-- work with no data source at all). A pure ns.State
-- client: it never creates a frame and never touches UI, so it is safe to
-- load and exercise in the headless Lua 5.1 harness.
--
-- Ticks on a single C_Timer.NewTicker (never OnUpdate, per CLAUDE.md's
-- performance rule) and advances a small playlist of fake tracks, each
-- running for its own near-45-second duration before the next one loads.
--
-- DEMO MODE AND THE LINK ARE MUTUALLY EXCLUSIVE. This file
-- writes `connected = true` and re-stamps `positionAt` every second, which
-- are exactly the two signals the link reads as "the companion is alive":
-- `connected` is what drives Strip's announce loop (so demo silenced the
-- uplink for the rest of the client session), and a moving `positionAt` used
-- to feed the staleness timeout (so a dead companion was never noticed).
-- Running both at once left `/wowify debug` reporting a connection with no
-- companion behind it, and a user who ran demo to look at the themes could
-- never connect again without /reload. So Start() stops the link, remembering
-- whether it was running, and Stop() starts it again if it was. The link, for
-- its part, no longer infers liveness from State at all.

local _, ns = ...

-- Each track's `lyrics` is now an array of { time = seconds, text = string }
-- (UI/Panes/Lyrics.lua's own real shape -- see that file's NormalizeLines
-- comment) rather than one flat descriptive string, and the lines are
-- spread across the track's own duration at roughly the same cadence as
-- the 1-second position tick below: a
-- single static string meant the Lyrics pane was mechanically correct
-- (the ticker ran, LineAt re-evaluated every tick) but never had more than
-- one line to select, so nothing ever visibly changed. These lines are
-- original to this fixture (never lyrics from a real song), written to
-- fit each fake track's own title/artist/album flavour.
local TRACKS = {
    {
        title = "Elwynn Morning",
        artist = "The Stormwind Session Players",
        coArtists = "Deep Anvil, Moonwell Static",
        album = "Fixture Sessions, Vol. 1",
        duration = 42,
        lyrics = {
            { time = 0, text = "Dawn finds the road to Goldshire again" },
            { time = 6, text = "Dew on the fences, mist on the wheat" },
            { time = 12, text = "A fiddle wakes before the rooster does" },
            { time = 18, text = "Boots on the porch, kettle on the fire" },
            { time = 24, text = "Every morning sounds a little the same" },
            { time = 30, text = "And none of them are ever quite enough" },
            { time = 36, text = "Elwynn keeps its mornings close" },
        },
    },
    {
        title = "Ironforge Drift",
        artist = "Deep Anvil",
        album = "Fixture Sessions, Vol. 1",
        duration = 48,
        lyrics = {
            { time = 0, text = "Steam in the deep halls, hammers keep the time" },
            { time = 7, text = "Anvil Row never sleeps, never slows" },
            { time = 14, text = "Sparks on the stone like falling stars" },
            { time = 21, text = "Drift with the furnace, drift with the song" },
            { time = 28, text = "Iron remembers what the hands forget" },
            { time = 35, text = "Keep the forge humming till the shift bell rings" },
            { time = 42, text = "Ironforge drifts on, deep and slow" },
        },
    },
    {
        title = "Darnassus at Dusk",
        artist = "Moonwell Static",
        album = "Fixture Sessions, Vol. 2",
        duration = 45,
        lyrics = {
            { time = 0, text = "Moonlight finds the water first" },
            { time = 7, text = "Petals close before the second bell" },
            { time = 14, text = "Teldrassil hums a quieter song at dusk" },
            { time = 21, text = "The moonwell holds the whole sky still" },
            { time = 28, text = "Every shadow here remembers being light" },
            { time = 35, text = "Dusk is just the day, dreaming" },
            { time = 42, text = "Darnassus keeps its secrets after dark" },
        },
    },
}

local PLAYLISTS = {
    { name = "Fixture Sessions, Vol. 1", trackCount = 2 },
    { name = "Fixture Sessions, Vol. 2", trackCount = 1 },
}

-- A rolling queue starting after the currently-loaded track, wrapping
-- around the fixed track list.
local function BuildQueue(currentIndex)
    local queue = {}
    for offset = 1, #TRACKS do
        local index = ((currentIndex - 1 + offset) % #TRACKS) + 1
        table.insert(queue, TRACKS[index])
    end
    return queue
end

local Fixture = {}
ns.Fixture = Fixture

local ticker = nil
local trackIndex = 0
local trackStartedAt = 0

-- Whether Start() was the thing that stopped the link, so Stop() knows
-- whether to bring it back. Never "was the link ever running": only this
-- file's own action is undone.
local linkWasRunning = false

local TICK_INTERVAL_SECONDS = 1

local function LoadTrack(index)
    trackIndex = index
    local track = TRACKS[trackIndex]
    trackStartedAt = GetTime()

    ns.State.Set({
        connected = true,
        source = "fixture",
        playing = true,
        title = track.title,
        artist = track.artist,
        coArtists = track.coArtists or ns.State.CLEAR,
        album = track.album,
        duration = track.duration,
        position = 0,
        positionAt = trackStartedAt,
        liked = false,
        canSeek = true,
        canNext = true,
        canPrev = true,
        canLike = true,
        playlists = PLAYLISTS,
        queue = BuildQueue(trackIndex),
        -- Any non-zero pair: the Queue tab shows rows only for a queue source
        -- (revision non-zero), and nothing should ask the companion for it.
        queueRev = 1,
        queueHeldRev = 1,
        lyrics = track.lyrics,
    })
end

local function Tick()
    local track = TRACKS[trackIndex]
    if not track then
        return
    end

    local elapsed = GetTime() - trackStartedAt

    if elapsed >= track.duration then
        local nextIndex = (trackIndex % #TRACKS) + 1
        LoadTrack(nextIndex)
        return
    end

    ns.State.Set({ position = elapsed, positionAt = GetTime() })
end

-- Starts (or no-ops if already running) the fixture ticker and loads the
-- first fake track immediately so there is no visible gap before data
-- appears.
-- The link's session, or nil in the headless harness and in UIForever, where
-- Fixture.lua is loaded without it.
local function LinkSession()
    return ns.Link and ns.Link.Session
end

function Fixture.Start()
    if ticker then
        return
    end

    local session = LinkSession()
    linkWasRunning = session ~= nil and session.IsRunning() == true
    if linkWasRunning then
        session.Stop()
    end

    ns.State.Set({
        shuffle = false,
        repeatMode = "off",
        volume = 0.7,
    })

    LoadTrack(1)
    ticker = C_Timer.NewTicker(TICK_INTERVAL_SECONDS, Tick)
end

-- Cancels the ticker and resets ns.State back to its fully-disconnected
-- default shape -- the same shape a real "no source at all" state has.
function Fixture.Stop()
    if ticker then
        ticker:Cancel()
        ticker = nil
    end

    trackIndex = 0
    ns.State.Reset()

    -- After Reset, so the link starts from a clean, disconnected store rather
    -- than inheriting demo's forged `connected = true`.
    if linkWasRunning then
        linkWasRunning = false
        local session = LinkSession()
        if session then
            session.Start()
        end
    end
end

function Fixture.IsRunning()
    return ticker ~= nil
end
