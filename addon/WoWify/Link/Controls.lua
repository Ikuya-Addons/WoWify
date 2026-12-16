-- Link/Controls.lua -- the player's controls as commands. Each function checks
-- its argument, refuses while the link is not up, applies an optimistic change
-- to ns.State so the UI reacts at once, then sends the command through
-- Session.Command. If the send is refused the optimistic change is undone.
--
-- Every command watches `positionAt`: Ingest stamps it on every full state it
-- applies, and the companion sends a full state exactly when something changed,
-- so positionAt moving after the command means the companion has answered.
-- (positionAt is the show time of the request answered, not the read time;
-- Session.Command additionally ignores answers to requests shown before the
-- command's frame, which the companion cannot have acted on.)
--
-- Each function returns true, or false and a reason.

local _, ns = ...

ns.Link = ns.Link or {}
local Controls = {}
ns.Link.Controls = Controls

local WATCH = { "positionAt" }
local MAX_MS = 0xFFFFFFFF
local REPEAT_ARG = { off = 0, all = 1, one = 2 }

-- Returns the reason the link cannot take a command right now, or nil.
local function Unavailable()
    local session = ns.Link.Session
    if not (session and session.IsRunning()) then return "link not running" end
    if ns.State.Get().connected ~= true then return "not connected" end
    return nil
end

-- Remembers `keys` of State as a patch that puts them back. A field that is
-- currently nil is restored with State.CLEAR.
local function Remember(keys)
    local state, patch = ns.State.Get(), {}
    for _, key in ipairs(keys) do
        local value = state[key]
        if value == nil then value = ns.State.CLEAR end
        patch[key] = value
    end
    return patch
end

-- The shared tail of every control: optimistic change (may be nil), send, undo
-- on refusal. `keys` are the State fields `optimistic` writes.
local function Send(payload, optimistic, keys, supersedes)
    local undo = keys and Remember(keys)
    if optimistic then ns.State.Set(optimistic) end
    local ok, reason = ns.Link.Session.Command(payload, WATCH, supersedes)
    if not ok then
        if undo then ns.State.Set(undo) end
        return false, reason or "command refused"
    end
    return true
end

local function Encode(id, arg)
    return ns.Link.Protocol.EncodeCommand(id, arg)
end

function Controls.Play()
    local reason = Unavailable()
    if reason then return false, reason end
    return Send(Encode(ns.Link.Protocol.CMD_PLAY),
        { playing = true, positionAt = GetTime() }, { "playing", "positionAt" })
end

function Controls.Pause()
    local reason = Unavailable()
    if reason then return false, reason end
    local patch = { playing = false, positionAt = GetTime() }
    local position = ns.State.EffectivePosition()
    if position ~= nil then patch.position = position end
    return Send(Encode(ns.Link.Protocol.CMD_PAUSE), patch, { "playing", "position", "positionAt" })
end

function Controls.Next()
    local reason = Unavailable()
    if reason then return false, reason end
    return Send(Encode(ns.Link.Protocol.CMD_NEXT))
end

function Controls.Prev()
    local reason = Unavailable()
    if reason then return false, reason end
    return Send(Encode(ns.Link.Protocol.CMD_PREV))
end

function Controls.Seek(seconds, kind)
    if type(seconds) ~= "number" or seconds ~= seconds then return false, "seek needs a number of seconds" end
    local reason = Unavailable()
    if reason then return false, reason end
    local duration = ns.State.Get().duration
    local maxMs = (duration and duration > 0) and math.floor(duration * 1000 + 0.5) or MAX_MS
    local ms = math.floor(seconds * 1000 + 0.5)
    if ms < 0 then ms = 0 elseif ms > maxMs then ms = maxMs end
    return Send(Encode(ns.Link.Protocol.CMD_SEEK, ms),
        { position = ms / 1000, positionAt = GetTime() }, { "position", "positionAt" }, kind or "seek")
end

function Controls.SetShuffle(on)
    if type(on) ~= "boolean" then return false, "shuffle needs true or false" end
    local reason = Unavailable()
    if reason then return false, reason end
    return Send(Encode(ns.Link.Protocol.CMD_SHUFFLE, on and 1 or 0), { shuffle = on }, { "shuffle" })
end

function Controls.SetLike(on)
    if type(on) ~= "boolean" then return false, "like needs true or false" end
    local reason = Unavailable()
    if reason then return false, reason end
    return Send(Encode(ns.Link.Protocol.CMD_LIKE, on and 1 or 0), { liked = on }, { "liked" })
end

function Controls.SetRepeat(mode)
    local arg = REPEAT_ARG[mode]
    if arg == nil then return false, "repeat mode must be off, all or one" end
    local reason = Unavailable()
    if reason then return false, reason end
    return Send(Encode(ns.Link.Protocol.CMD_REPEAT, arg), { repeatMode = mode }, { "repeatMode" })
end

-- A trailing-edge coalescer: Push(value) any number of times; `send` gets the
-- latest value, at most once per `interval` seconds. The first push after a
-- quiet spell goes out at once. Pure: the clock and the timer are parameters.
function Controls.NewCoalescer(interval, clock, after, send)
    local pending, lastAt, armed
    local coalescer = {}
    local function Flush()
        armed = false
        if pending == nil then return end
        local value = pending
        pending, lastAt = nil, clock()
        send(value)
    end
    function coalescer.Push(value)
        pending = value
        if armed then return end
        local wait = lastAt and (lastAt + interval - clock()) or 0
        if wait <= 0 then
            Flush()
        else
            armed = true
            after(wait, Flush)
        end
    end
    return coalescer
end

local VOLUME_INTERVAL = 0.15 -- seconds between volume commands

local function SendVolume(percent)
    local payload = ns.Link.Protocol.EncodeVolume(percent)
    if not payload then return end
    -- Not watched (the bar already moved): shown once more, and a newer level
    -- takes the place of one still waiting.
    ns.Link.Session.Command(payload, {}, "volume")
end

local volumeCoalescer

-- The commanded level is held for a while: a state answering a request shown
-- before the command still carries the old level, and Ingest leaves `volume`
-- alone while this returns a value. The level is a 0..1 fraction; nil once the
-- hold is over (the next state then wins).
local VOLUME_HOLD = 2.5 -- seconds, extended by each further command
local holdLevel, holdUntil

function Controls.HeldVolume()
    if holdUntil and GetTime() < holdUntil then return holdLevel / 100 end
    holdLevel, holdUntil = nil, nil
    return nil
end

-- Sets Spotify's volume to `level` percent (0..100, clamped). The bar moves at
-- once; the command goes out within VOLUME_INTERVAL carrying the latest level.
-- Nothing is touched when the session would refuse the command anyway.
function Controls.SetVolume(level)
    if type(level) ~= "number" or level ~= level then return false, "volume needs a number" end
    local reason = Unavailable()
    if reason then return false, reason end
    if ns.State.Get().canVolume ~= true then return false, "volume is not available" end
    local session = ns.Link.Session
    if session.CanCommand then
        local can, why = session.CanCommand()
        if not can then return false, why or "command refused" end
    end
    level = math.max(0, math.min(math.floor(level + 0.5), ns.Link.Protocol.MAX_VOLUME))
    holdLevel, holdUntil = level, GetTime() + VOLUME_HOLD
    ns.State.Set({ volume = level / 100 })
    volumeCoalescer = volumeCoalescer or Controls.NewCoalescer(VOLUME_INTERVAL, GetTime, C_Timer.After, SendVolume)
    volumeCoalescer.Push(level)
    return true
end

-- True while this player listens in someone's Listen Along session: the same
-- answer the player's lock reads.
local function IsListener()
    local wire = ns.Link.TogetherWire
    local together = wire and wire.PlayerState and wire.PlayerState() or nil
    return type(together) == "table" and together.listening == true
end

-- Edits the upcoming songs: `op` is a Protocol.QUEUE_OP_* value, `index` and
-- `to` 0-based positions among the rows held (the rows on screen). The command
-- names the revision those rows came from, so the companion can refuse an edit
-- made against a queue that has since changed; a caller that fixed the row
-- earlier passes the revision it read it at as `rev`. Not optimistic: the rows are
-- asked for again at once and refresh when they arrive.
function Controls.QueueEdit(op, index, to, rev)
    local P = ns.Link.Protocol
    local reason = Unavailable()
    if reason then return false, reason end
    local state = ns.State.Get()
    if state.canQueueEdit ~= true then return false, "queue editing is not available" end
    if IsListener() then return false, "listening to a session" end
    local rows = type(state.queue) == "table" and #state.queue or 0
    rev = rev or state.queueHeldRev
    if not rev or rev == 0 then return false, "no queue held" end
    index, to = index or 0, to or 0
    if op ~= P.QUEUE_OP_CLEAR then
        if index >= rows then return false, "no such row" end
        if op == P.QUEUE_OP_MOVE and to >= rows then return false, "no such row" end
    end
    local payload = P.EncodeQueueEdit(op, rev, index, to)
    if not payload then return false, "not a valid queue edit" end
    local ok, why = ns.Link.Session.Command(payload, {})
    if not ok then return false, why or "command refused" end
    if ns.Link.Session.HurryQueue then ns.Link.Session.HurryQueue() end
    return true
end

-- Starts library row `item` (0-based) from song `trackIndex` (0-based; nil =
-- from the top). Not optimistic: the player changes when the next state
-- arrives, so nothing is patched and no State field is watched. The command
-- is shown long enough to be captured and repeated once, not until a change
-- that may never come.
function Controls.PlayList(item, trackIndex)
    if type(item) ~= "number" or item < 0 or item % 1 ~= 0 then return false, "play needs a list number" end
    if trackIndex ~= nil and (type(trackIndex) ~= "number" or trackIndex < 0 or trackIndex % 1 ~= 0) then
        return false, "song number must be 0 or more"
    end
    local reason = Unavailable()
    if reason then return false, reason end
    -- The revision the shown rows came from, not the newest one announced:
    -- a row number only means something in the library it was read from.
    local library = ns.State.Get().library
    if not library then return false, "no library" end
    local rev = library.rev
    local ok, why = ns.Link.Session.Command(ns.Link.Protocol.EncodePlayList(rev, item, trackIndex), {})
    if not ok then return false, why or "command refused" end
    return true
end

-- Starts the song with Spotify id `trackId` at `positionSeconds` (nil = the
-- start). Built like PlayList: not optimistic, nothing watched, shown once more.
-- Listen Along uses it, and a song picked from a list by someone allowed to.
-- `kind` names the command so Session.Withdraw can take it back while unsent.
function Controls.PlayTrack(trackId, positionSeconds, kind)
    if positionSeconds ~= nil and (type(positionSeconds) ~= "number" or positionSeconds ~= positionSeconds
        or positionSeconds < 0) then
        return false, "position must be 0 seconds or more"
    end
    local P = ns.Link.Protocol
    local payload = P.EncodePlayTrack(trackId, positionSeconds and math.floor(positionSeconds * 1000 + 0.5) or 0)
    if not payload then return false, "not a track id" end
    local reason = Unavailable()
    if reason then return false, reason end
    local ok, why = ns.Link.Session.Command(payload, {}, kind)
    if not ok then return false, why or "command refused" end
    return true
end

-- Sends a search command (Protocol.SEARCH_OP_*): a query (`text`, empty clears
-- the results), the artist page of result row `item` (0-based) or back. The
-- companion bumps the result revision when it acts, which is what is watched,
-- so the command is repeated until that is seen. Refused when the player cannot
-- search. A search command still waiting for its turn on the strip is replaced
-- by a newer one; returns true and how many such commands were taken back, so
-- the caller knows how many result sets to expect.
function Controls.Search(op, item, text)
    local reason = Unavailable()
    if reason then return false, reason end
    if ns.State.Get().canSearch ~= true then return false, "search is not available" end
    local payload = ns.Link.Protocol.EncodeSearch(op, item or 0, text)
    if not payload then return false, "not a valid search" end
    local ok, second = ns.Link.Session.Command(payload, { "searchRev" }, "search")
    if not ok then return false, second or "command refused" end
    return true, tonumber(second) or 0
end

-- Plays (SEARCH_ACT_PLAY) or queues (SEARCH_ACT_QUEUE) a result: row `item`
-- (0-based) of the result set `rev` the rows were read from, or, when `track`
-- (0-based) is given, that song of the opened album or playlist. Not
-- optimistic and nothing watched, like PlayList. A listener in a Listen Along
-- session follows the host and may not start music from here.
function Controls.SearchPlay(rev, item, track, action)
    local reason = Unavailable()
    if reason then return false, reason end
    local state = ns.State.Get()
    if state.canSearch ~= true then return false, "search is not available" end
    -- Every listener is refused, with or without control of the session: a
    -- listener's own player follows the host, and a song request goes through the
    -- session's "+ Add". The Playlists and Search windows say the same sentence.
    if IsListener() then return false, "listening to a session" end
    if rev ~= state.searchRev then return false, "the results changed" end
    local payload = ns.Link.Protocol.EncodeSearchPlay(rev, item, track, action)
    if not payload then return false, "not a valid choice" end
    local ok, why = ns.Link.Session.Command(payload, {})
    if not ok then return false, why or "command refused" end
    return true
end

-- Adds the song with Spotify id `trackId` to the end of the queue.
function Controls.QueueTrack(trackId)
    local payload = ns.Link.Protocol.EncodeQueueTrack(trackId)
    if not payload then return false, "not a track id" end
    local reason = Unavailable()
    if reason then return false, reason end
    local ok, why = ns.Link.Session.Command(payload, {})
    if not ok then return false, why or "command refused" end
    -- The queue is about to change: have it read again as soon as it has.
    if ns.Link.Session.HurryQueue then ns.Link.Session.HurryQueue() end
    return true
end
