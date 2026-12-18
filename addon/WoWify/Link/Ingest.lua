local _, ns = ...

-- Turns decoded link frames into ns.State updates.
--
-- PAYLOAD WIRE FORMAT (the spec the companion's Go writer is built from)
-- ---------------------------------------------------------------
-- A STATE message (frame msgType MSG_STATE) may span several frames. All
-- frames of one message share `seq` and `count` and carry chunk indices
-- 0..count-1 in order; the frame payloads concatenated, in order, are the
-- message body. A gap is "missing chunk", a repeat or backward index is
-- "chunks out of order". A frame with index 0 always starts a new message,
-- discarding any partial one. The format is binary and length-prefixed so a Go
-- writer needs no Lua and no string escaping, and the decoder never executes
-- anything (no loadstring on companion bytes).
--
-- Body = version(1) then zero or more fields, each: tag(1) value(...).
--   version  u8, must be 1.
-- All integers are big-endian. Value types:
--   bool   u8, 0 or 1 (anything else rejects the message)
--   str    u16 byte length, then that many bytes of valid UTF-8; the empty
--          string means "no value" (clears the field). Strings are opaque
--          bytes and may be split across chunks anywhere, including mid-rune.
--   ms     u32 milliseconds (the addon divides by 1000 to get seconds)
--   u8     one byte
-- Tags:
--   0x01 playing  bool        0x0B canSeek  bool
--   0x02 title    str         0x0C canNext  bool
--   0x03 artist   str         0x0D canPrev  bool
--   0x04 album    str         0x0E canLike  bool
--   0x05 duration ms          0x0F artSlot  u8
--   0x06 position ms  REQUIRED, exactly once, in EVERY message
--   0x07 shuffle  bool        0x10 source   str
--   0x08 repeat   u8: 0 off, 1 all, 2 one
--   0x09 liked    bool
--   0x0A volume   u8, 0..100 (percent)
--   0x11 canShuffle bool      0x12 canRepeat bool
--   0x13 queueRev u8: changes whenever the upcoming-track list may have changed
--   0x14 libraryRev u8: revision of the browsable library, 0 = none (sent only when non-zero)
--   0x15 trackId str: the playing track's 22-character id (sent only when there is one)
--   0x16 canPlayTrack bool: the player can start a track by id (sent only when true)
--   0x17 canVolume bool: the volume can be set (sent only when true)
--   0x18 canQueueEdit bool: the upcoming list can be edited (sent only when true)
--   0x19 canSearch bool: the player can search (sent only when true)
--   0x1A searchRev u8: revision of the current search result set, 0 = none (sent only when non-zero)
--   0x1B lyricsRev u8: names the lyrics of the playing track, 0 = no lyrics source (sent only when non-zero)
--   0x1C coArtists str: the track's other artists, joined with ", " (sent only when there are any)
-- A tag appearing twice, an unknown tag, a truncated value, an out-of-range
-- value, invalid UTF-8 or trailing bytes rejects the WHOLE message; State is
-- then untouched. A received message implies connected = true.
--
-- TIMING INVARIANTS
--  1. Every message carries position, and the addon stamps positionAt itself.
--     No timestamp ever comes from the payload: WoW's clock is not the
--     companion's clock. The stamp is the moment the REQUEST this message
--     answers was shown on the strip (`askedAt`, from Reader via Session), not
--     the moment the answer was read. The companion samples the position just
--     after it sees the request; the addon reads the answer Reader.READ_DELAY
--     (0.5 s) or more later, so a read-time stamp would treat a position that
--     is already 0.5 s+ old as current and the bar would run behind the audio.
--     Position itself is never altered; EffectivePosition extrapolates from the
--     earlier stamp.
--       * A message of several chunks is dated by its FIRST chunk's request:
--         the companion encodes the state once and writes every chunk together
--         (companion/internal/link/sender.go Answer, writer.go Send).
--       * No askedAt (fixture, tests, any other caller): the read time, as ever.
--       * askedAt is clamped to [now - 5 s, now], a sanity bound so a bug
--         elsewhere cannot fling the bar: the future becomes now, older than
--         5 s becomes 5 s ago.
--       * Two full states come from different requests shown at least a strip
--         dwell apart, so their stamps differ; Controls relies on positionAt
--         changing as its "the companion answered" signal (see Session.Command,
--         which also refuses answers to requests shown before the command).
--  2. A message that carries `playing` without `position` is rejected with a
--     specific reason (without position the bar would resume extrapolating
--     from a stale positionAt and leap by the length of the pause). Since
--     position is required always, a message without it is rejected either way.
--
-- A QUEUE message (frame msgType MSG_QUEUE) is chunked and reassembled the same
-- way; its body is decoded by Protocol.DecodeQueue. Its answer is applied only
-- when its revision is the one the last state announced (state.queueRev): the
-- queue may have changed since it was asked for, and a stale list must not
-- replace a newer one. Rows are stored as { title, artist, duration } with the
-- duration in seconds, the one shape the Queue pane (and the demo) uses.
--
-- A LIST message (frame msgType MSG_LIST) is reassembled the same way; its body
-- is decoded by Protocol.DecodeList and applied by Link/Library.lua, which
-- ignores an answer that is not the one it asked for.
--
-- Rejection reasons are developer diagnostics, not user-visible text, so they
-- do not go through ns.L.

ns.Link = ns.Link or {}
local Ingest = {}
ns.Link.Ingest = Ingest

local VERSION = 1
local MAX_BODY_BYTES = 255 * 255 -- count and chunk length are each one byte
local MAX_ASKED_AGE = 5 -- seconds: the oldest request time a stamp may claim
local NO_LIBRARY_GRACE = 8 -- seconds a held library outlives states that bring none

local noLibrarySince -- when states first stopped bringing a library, nil while they do

local BOOL, STR, MS, U8, REPEAT, VOLUME = "bool", "str", "ms", "u8", "repeat", "volume"
local FIELDS = {
    [0x01] = { "playing", BOOL },
    [0x02] = { "title", STR },
    [0x03] = { "artist", STR },
    [0x04] = { "album", STR },
    [0x05] = { "duration", MS },
    [0x06] = { "position", MS },
    [0x07] = { "shuffle", BOOL },
    [0x08] = { "repeatMode", REPEAT },
    [0x09] = { "liked", BOOL },
    [0x0A] = { "volume", VOLUME },
    [0x0B] = { "canSeek", BOOL },
    [0x0C] = { "canNext", BOOL },
    [0x0D] = { "canPrev", BOOL },
    [0x0E] = { "canLike", BOOL },
    [0x0F] = { "artSlot", U8 },
    [0x10] = { "source", STR },
    [0x11] = { "canShuffle", BOOL },
    [0x12] = { "canRepeat", BOOL },
    [0x13] = { "queueRev", U8 },
    [0x14] = { "libraryRev", U8 },
    [0x15] = { "trackId", STR },
    [0x16] = { "canPlayTrack", BOOL },
    [0x17] = { "canVolume", BOOL },
    [0x18] = { "canQueueEdit", BOOL },
    [0x19] = { "canSearch", BOOL },
    [0x1A] = { "searchRev", U8 },
    [0x1B] = { "lyricsRev", U8 },
    [0x1C] = { "coArtists", STR },
}
local REPEAT_MODES = { [0] = "off", "all", "one" }

-- TRUST BOUNDARY: "|" opens a WoW escape sequence, so a companion-supplied
-- title like "|cffff0000Red" or "|Hitem:1|hfake|h" would render as markup or a
-- fake hyperlink. Commit() escapes the WHOLE decoded patch ("|" -> "||"),
-- recursively, immediately before State.Set, so every string in every field
-- is covered by construction rather than by a list of field names. Numbers,
-- booleans and State.CLEAR pass through untouched.
local function EscapeDisplay(v)
    if type(v) == "string" then
        return (v:gsub("|", "||"))
    elseif type(v) == "table" and v ~= ns.State.CLEAR then
        local out = {}
        for k, x in pairs(v) do out[k] = EscapeDisplay(x) end
        return out
    end
    return v
end
Ingest.EscapeDisplay = EscapeDisplay

-- Parses a body into a patch table (without positionAt/connected). Returns
-- patch, or nil and a reason. Touches no state.
local function Parse(bytes)
    local n = #bytes
    if n < 1 then return nil, "empty payload" end
    if bytes[1] ~= VERSION then return nil, "unsupported version" end
    local patch, seen = {}, {}
    local i = 2
    while i <= n do
        local tag = bytes[i]
        local def = FIELDS[tag]
        if not def then return nil, "unknown tag" end
        if seen[tag] then return nil, "duplicate tag" end
        seen[tag] = true
        local name, kind = def[1], def[2]
        i = i + 1
        if kind == STR then
            if i + 1 > n then return nil, "truncated value" end
            local len = bytes[i] * 256 + bytes[i + 1]
            i = i + 2
            if i + len - 1 > n then return nil, "truncated value" end
            local chars = {}
            for k = 0, len - 1 do chars[#chars + 1] = string.char(bytes[i + k]) end
            local s = table.concat(chars)
            i = i + len
            if not ns.Link.Protocol.ValidUtf8(s) then return nil, "invalid utf-8" end
            patch[name] = s == "" and ns.State.CLEAR or s
        elseif kind == MS then
            if i + 3 > n then return nil, "truncated value" end
            patch[name] = (((bytes[i] * 256 + bytes[i + 1]) * 256 + bytes[i + 2]) * 256 + bytes[i + 3]) / 1000
            i = i + 4
        else
            if i > n then return nil, "truncated value" end
            local v = bytes[i]
            i = i + 1
            if kind == BOOL then
                if v > 1 then return nil, "bad bool" end
                patch[name] = v == 1
            elseif kind == REPEAT then
                if not REPEAT_MODES[v] then return nil, "bad repeat mode" end
                patch[name] = REPEAT_MODES[v]
            elseif kind == VOLUME then
                if v > 100 then return nil, "bad volume" end
                patch[name] = v / 100
            else
                patch[name] = v
            end
        end
    end
    return patch
end

-- The single exit from the trust boundary into State: escapes every string in
-- the patch, then applies it.
function Ingest.Commit(patch)
    ns.State.Set(EscapeDisplay(patch))
end

-- Validates a reassembled body and, only if it is entirely well-formed,
-- applies it. `askedAt` is when the request it answers was shown (GetTime
-- clock), or nil for "now". Returns true, or false and a reason.
function Ingest.Apply(bytes, askedAt)
    if type(bytes) ~= "table" then return false, "not a table" end
    for i = 1, #bytes do
        local v = bytes[i]
        if type(v) ~= "number" or v < 0 or v > 255 or v % 1 ~= 0 then
            return false, "bad byte"
        end
    end
    local patch, reason = Parse(bytes)
    if not patch then return false, reason end
    if patch.position == nil then
        if patch.playing ~= nil then return false, "playing without position" end
        return false, "missing position"
    end
    patch.connected = true
    -- A volume just commanded stands over states that answer older requests.
    local controls = ns.Link.Controls
    if patch.volume ~= nil and controls and controls.HeldVolume and controls.HeldVolume() then
        patch.volume = nil
    end
    -- A state that says there is no queue source (revision 0) also drops rows
    -- held from an earlier one, so a closed Spotify does not leave a stale
    -- list. Only when something is held: the queue table is always replaced
    -- on Set, and a pane repaint per state would be wasted.
    if patch.queueRev == 0 then
        local held = ns.State.Get()
        if #held.queue > 0 or held.queueHeldRev ~= 0 then
            patch.queue, patch.queueHeldRev = {}, 0
        end
    end
    -- Likewise no library source: rows held from an earlier one go. The
    -- companion leaves the library revision out of a state when there is no
    -- library, so its absence means 0, not "unchanged".
    -- A library that is missing only for a moment (the Spotify extension
    -- reconnecting) must not close the list on screen: the held revision and
    -- rows stay for NO_LIBRARY_GRACE seconds of states without one.
    if patch.libraryRev == nil then patch.libraryRev = 0 end
    if patch.libraryRev == 0 then
        local held = ns.State.Get()
        if (held.libraryRev or 0) ~= 0 then
            local t = GetTime()
            noLibrarySince = noLibrarySince or t
            if t - noLibrarySince < NO_LIBRARY_GRACE then
                patch.libraryRev = nil
            else
                noLibrarySince = nil
                ns.Link.Library.Reset()
            end
        elseif held.library ~= nil or held.openList ~= nil then
            ns.Link.Library.Reset()
        end
    else
        noLibrarySince = nil
    end
    -- Both tags are left out when there is nothing to say, so their absence
    -- clears them rather than keeping an earlier track's.
    if patch.trackId == nil or not ns.Link.Protocol.IsTrackID(patch.trackId) then
        patch.trackId = ns.State.CLEAR
    end
    if patch.canPlayTrack == nil then patch.canPlayTrack = false end
    if patch.canVolume == nil then patch.canVolume = false end
    if patch.canQueueEdit == nil then patch.canQueueEdit = false end
    if patch.canSearch == nil then patch.canSearch = false end
    if patch.searchRev == nil then patch.searchRev = 0 end
    if patch.lyricsRev == nil then patch.lyricsRev = 0 end
    if patch.coArtists == nil or patch.coArtists == "" then patch.coArtists = ns.State.CLEAR end
    -- ours, never the payload's: when the request was shown, bounded to the
    -- last 5 s and never in the future.
    local now = GetTime()
    local stamp = now
    if type(askedAt) == "number" and askedAt == askedAt then
        stamp = math.min(now, math.max(askedAt, now - MAX_ASKED_AGE))
    end
    patch.positionAt = stamp
    if ns.TimingOn then ns.Timing.StateApplied(patch, ns.State.Get()) end
    Ingest.Commit(patch)
    return true
end

-- Applies a reassembled MSG_QUEUE body. Returns true, or false and a reason.
function Ingest.ApplyQueue(bytes)
    local rev, tracks = ns.Link.Protocol.DecodeQueue(bytes)
    if not rev then return false, tracks end -- on failure the second return is the reason
    if rev ~= ns.State.Get().queueRev then return false, "stale queue" end
    local rows = {}
    for i, t in ipairs(tracks) do
        rows[i] = { title = t.title, artist = t.artist, duration = t.durationMs / 1000 }
    end
    Ingest.Commit({ queue = rows, queueHeldRev = rev })
    return true
end

-- Whether the companion has answered a covers request with places (item ROW_PLACES,
-- status ok), or its session token said it places rows, since the link was last up:
-- only then is it asked for pictures by place.
local rowPlacesKnown = false

function Ingest.RowPlacesKnown()
    return rowPlacesKnown
end

-- The session token says the companion places rows: the same memory an echoed
-- ROW_PLACES sets, known before any pictures were asked for.
function Ingest.NoteRowPlaces()
    rowPlacesKnown = true
end

function Ingest.ForgetRowPlaces()
    rowPlacesKnown = false
end

-- Applies a reassembled MSG_LIST body: decodes it, makes every string safe to
-- display and hands it to the library, which decides whether it is the answer
-- that was asked for. Track rows get the queue's row shape (duration in
-- seconds). Returns true, or false and a reason.
function Ingest.ApplyList(bytes)
    local list, reason = ns.Link.Protocol.DecodeList(bytes)
    if not list then return false, reason end
    local P = ns.Link.Protocol
    -- A covers answer that echoes ROW_PLACES with status ok says the companion places
    -- rows. Any other status proves nothing: a companion that has no player yet echoes
    -- the item too, and answers "none" in the old form.
    if list.places and (list.kind == P.LIST_COVERS or list.kind == P.LIST_SEARCH_COVERS)
        and list.item == P.ROW_PLACES and list.status == P.LIST_OK then
        rowPlacesKnown = true
    end
    -- A covers answer is plain file numbers and a song id answer a validated id:
    -- nothing to make display-safe in either.
    local plain = list.kind == P.LIST_COVERS or list.kind == P.LIST_TRACK_ID or list.kind == P.LIST_SEARCH_TRACK_ID
        or list.kind == P.LIST_SEARCH_COVERS or list.kind == P.LIST_SONG_COVERS
        or list.kind == P.LIST_SEARCH_SONG_COVERS
    for i, row in ipairs(plain and {} or list.rows) do
        if list.kind == P.LIST_INDEX or list.kind == P.LIST_SEARCH then
            list.rows[i] = { kind = row.kind, name = EscapeDisplay(row.name),
                sub = EscapeDisplay(row.sub), count = row.count, art = row.art }
        elseif list.kind == P.LIST_LYRICS then
            -- One line per slot: control characters (a stray newline or tab) go.
            local text = row.text:gsub("[%z\1-\31\127]", "")
            list.rows[i] = { time = row.timeMs / 1000, text = EscapeDisplay(text) }
        else
            list.rows[i] = { title = EscapeDisplay(row.title), artist = EscapeDisplay(row.artist),
                duration = row.durationMs / 1000 }
        end
    end
    if ns.TimingOn then ns.Timing.Applying(list) end
    -- Lyrics answers go to the lyrics module, dropped while there is none.
    if list.kind == P.LIST_LYRICS then
        if not ns.Link.Lyrics then return false, "no lyrics module" end
        return ns.Link.Lyrics.Apply(list)
    end
    -- Search answers are not the library's: they go to the search module, and
    -- are dropped while there is none. The set is explicit: the song covers
    -- kind of the library (9) is numerically above LIST_SEARCH.
    if list.kind == P.LIST_SEARCH or list.kind == P.LIST_SEARCH_TRACKS or list.kind == P.LIST_SEARCH_COVERS
        or list.kind == P.LIST_SEARCH_TRACK_ID or list.kind == P.LIST_SEARCH_SONG_COVERS then
        if not ns.Link.Search then return false, "no search module" end
        return ns.Link.Search.Apply(list)
    end
    return ns.Link.Library.Apply(list)
end

-- Chunk reassembly. `assembling` = { seq, count, nextIndex, bytes }.
local assembling

function Ingest.Reset()
    assembling = nil
end

-- Feeds one decoded frame (from Protocol.DecodeFrame). Returns true when a
-- message completed and was applied; false and a reason on rejection (the
-- partial message is dropped); nil, "pending" while more chunks are expected.
-- `askedAt` is when the request this frame answers was shown; only the first
-- chunk's is used (see TIMING INVARIANTS).
function Ingest.OnFrame(frame, askedAt)
    local P = ns.Link.Protocol
    if type(frame) ~= "table" or (frame.msgType ~= P.MSG_STATE and frame.msgType ~= P.MSG_QUEUE
            and frame.msgType ~= P.MSG_LIST) then
        return false, "not a state, queue or list frame"
    end
    local a = assembling
    if frame.index == 0 then
        a = { seq = frame.seq, count = frame.count, nextIndex = 0, bytes = {}, askedAt = askedAt,
            msgType = frame.msgType }
    elseif not a or a.seq ~= frame.seq or a.count ~= frame.count or a.msgType ~= frame.msgType then
        assembling = nil
        return false, "chunk without start"
    end
    if frame.index > a.nextIndex then
        assembling = nil
        return false, "missing chunk"
    elseif frame.index < a.nextIndex then
        assembling = nil
        return false, "chunks out of order"
    end
    local out = a.bytes
    for k = 1, #frame.payload do out[#out + 1] = frame.payload[k] end
    if #out > MAX_BODY_BYTES then
        assembling = nil
        return false, "payload too large"
    end
    a.nextIndex = a.nextIndex + 1
    if a.nextIndex < a.count then
        assembling = a
        return nil, "pending"
    end
    assembling = nil
    if a.msgType == P.MSG_QUEUE then return Ingest.ApplyQueue(out) end
    if a.msgType == P.MSG_LIST then
        local ok, why = Ingest.ApplyList(out)
        if ns.TimingOn then ns.Timing.Applied(ok) end
        return ok, why
    end
    return Ingest.Apply(out, a.askedAt)
end

-- Decodes raw frame byte arrays (CRC included) and feeds them in order.
-- Returns true, or false and a reason; a message left unfinished is rejected.
function Ingest.ApplyFrames(frames)
    Ingest.Reset()
    local ok, reason = false, "no frames"
    for i = 1, #frames do
        local frame, why = ns.Link.Protocol.DecodeFrame(frames[i])
        if not frame then
            Ingest.Reset()
            return false, why
        end
        ok, reason = Ingest.OnFrame(frame)
        if ok == false then return false, reason end
    end
    if ok == nil then
        Ingest.Reset()
        return false, "incomplete message"
    end
    return ok, reason
end

-- NOT WIRED HERE. Ingest used to install itself as the reader's one frame
-- callback (Ingest.Attach, deleted). That single slot was the whole problem:
-- holding it meant nobody else could see a frame's generation or its chunk
-- count, which is what produced the multi-chunk generation collision and let
-- the fixture forge the link's liveness signals. The reader now reports an
-- ANSWER to Session (Reader.SetOnAnswer), which owns that one slot and fans
-- out to Ingest.OnFrame; Session.Start calls Ingest.Reset().
