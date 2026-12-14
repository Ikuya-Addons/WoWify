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

-- Adds the song with Spotify id `trackId` to the end of the queue.
function Controls.QueueTrack(trackId)
    local payload = ns.Link.Protocol.EncodeQueueTrack(trackId)
    if not payload then return false, "not a track id" end
    local reason = Unavailable()
    if reason then return false, reason end
    local ok, why = ns.Link.Session.Command(payload, {})
    if not ok then return false, why or "command refused" end
    return true
end
