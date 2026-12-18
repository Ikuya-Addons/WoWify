-- tests/ingest_spec.lua -- spec for addon/WoWify/Link/Ingest.lua.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local function Fresh()
    local ns = { Link = {} }
    for _, f in ipairs({ "State.lua", "Link/Protocol.lua", "Link/Library.lua", "Link/Ingest.lua" }) do
        assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/" .. f))("WoWify", ns)
    end
    WowStub.SetTime(100)
    return ns
end

-- Body builders (mirror the format comment in Ingest.lua).
local function u32(v)
    return { math.floor(v / 16777216) % 256, math.floor(v / 65536) % 256, math.floor(v / 256) % 256, v % 256 }
end
local function str(tag, s)
    local b = { tag, math.floor(#s / 256), #s % 256 }
    for i = 1, #s do b[#b + 1] = s:byte(i) end
    return b
end
local function ms(tag, secs)
    local b = u32(secs * 1000)
    table.insert(b, 1, tag)
    return b
end
local function Body(...)
    local out = { 1 }
    for _, part in ipairs({ ... }) do
        for _, v in ipairs(part) do out[#out + 1] = v end
    end
    return out
end

local function Frames(ns, body, size, seq)
    local P = ns.Link.Protocol
    local frames, count = {}, math.max(1, math.ceil(#body / size))
    for c = 0, count - 1 do
        local chunk = {}
        for i = c * size + 1, math.min(#body, (c + 1) * size) do chunk[#chunk + 1] = body[i] end
        local bytes = { P.MAGIC0, P.MAGIC1, P.MSG_STATE, seq or 1, c, count, #chunk }
        for _, v in ipairs(chunk) do bytes[#bytes + 1] = v end
        bytes[#bytes + 1] = P.CRC8(bytes)
        frames[#frames + 1] = bytes
    end
    return frames
end

test("a valid payload reaches State with every field", function()
    local ns = Fresh()
    local body = Body({ 1, 1 }, str(2, "Song"), str(3, "Artist"), str(4, "Album"), ms(5, 200), ms(6, 12.5),
        { 7, 1 }, { 8, 2 }, { 9, 1 }, { 10, 70 }, { 11, 1 }, { 12, 1 }, { 13, 1 }, { 14, 1 }, { 15, 3 },
        str(16, "spotify"), { 17, 1 }, { 18, 1 })
    local ok, why = ns.Link.Ingest.ApplyFrames(Frames(ns, body, 255))
    assertEqual(ok, true, why)
    local s = ns.State.Get()
    assertEqual(s.connected, true, "connected")
    assertEqual(s.playing, true, "playing")
    assertEqual(s.title, "Song", "title")
    assertEqual(s.artist, "Artist", "artist")
    assertEqual(s.album, "Album", "album")
    assertEqual(s.duration, 200, "duration")
    assertEqual(s.position, 12.5, "position")
    assertEqual(s.shuffle, true, "shuffle")
    assertEqual(s.repeatMode, "one", "repeat")
    assertEqual(s.liked, true, "liked")
    assertEqual(s.volume, 0.7, "volume")
    assertEqual(s.canSeek and s.canNext and s.canPrev and s.canLike, true, "can*")
    assertEqual(s.artSlot, 3, "artSlot")
    assertEqual(s.source, "spotify", "source")
    assertEqual(s.canShuffle and s.canRepeat, true, "canShuffle, canRepeat")
end)

test("tag 0x13 sets queueRev", function()
    local ns = Fresh()
    local ok, why = ns.Link.Ingest.ApplyFrames(Frames(ns, Body({ 1, 1 }, ms(6, 5), { 0x13, 200 }), 255))
    assertEqual(ok, true, why)
    assertEqual(ns.State.Get().queueRev, 200, "queueRev")
    ok = ns.Link.Ingest.ApplyFrames(Frames(ns, Body({ 1, 1 }, ms(6, 5), { 0x13, 1 }, { 0x13, 2 }), 255))
    assertEqual(ok, false, "a repeated tag is still rejected")
    assertEqual(ns.State.Get().queueRev, 200, "and queueRev is untouched")
    ok = ns.Link.Ingest.ApplyFrames(Frames(ns, Body({ 1, 1 }, ms(6, 5), { 0x13 }), 255))
    assertEqual(ok, false, "a truncated value is rejected")
end)

test("tag 0x14 sets libraryRev", function()
    local ns = Fresh()
    assertEqual(ns.State.Get().libraryRev, 0, "defaults to 0")
    local ok, why = ns.Link.Ingest.ApplyFrames(Frames(ns, Body({ 1, 1 }, ms(6, 5), { 0x14, 200 }), 255))
    assertEqual(ok, true, why)
    assertEqual(ns.State.Get().libraryRev, 200, "libraryRev")
    ok = ns.Link.Ingest.ApplyFrames(Frames(ns, Body({ 1, 1 }, ms(6, 5), { 0x14, 1 }, { 0x14, 2 }), 255))
    assertEqual(ok, false, "a repeated tag is rejected")
    assertEqual(ns.State.Get().libraryRev, 200, "and libraryRev is untouched")
    ok = ns.Link.Ingest.ApplyFrames(Frames(ns, Body({ 1, 1 }, ms(6, 5), { 0x14 }), 255))
    assertEqual(ok, false, "a truncated value is rejected")
end)

test("positionAt is set from GetTime and never from the payload", function()
    local ns = Fresh()
    -- A payload trying to smuggle a timestamp (unknown tag 0x15) is refused outright.
    local ok = ns.Link.Ingest.ApplyFrames(Frames(ns, Body({ 1, 1 }, ms(6, 5), ms(0x15, 999999)), 255))
    assertEqual(ok, false, "unknown timestamp tag rejected")
    WowStub.SetTime(4242.5)
    ok = ns.Link.Ingest.ApplyFrames(Frames(ns, Body({ 1, 1 }, ms(6, 5)), 255))
    assertEqual(ok, true, "valid")
    assertEqual(ns.State.Get().positionAt, 4242.5, "positionAt from GetTime")
end)

test("playing change without position is rejected and State untouched", function()
    local ns = Fresh()
    ns.State.Set({ playing = false, title = "Old", position = 10, positionAt = 50 })
    local ok, why = ns.Link.Ingest.ApplyFrames(Frames(ns, Body({ 1, 1 }, str(2, "New")), 255))
    assertEqual(ok, false, "rejected")
    assertEqual(why, "playing without position", "reason")
    local s = ns.State.Get()
    assertEqual(s.playing, false, "playing untouched")
    assertEqual(s.title, "Old", "title untouched")
    assertEqual(s.positionAt, 50, "positionAt untouched")
    assertEqual(s.connected, false, "connected untouched")
end)

test("a payload that fails late leaves State untouched", function()
    local ns = Fresh()
    local body = Body({ 1, 1 }, ms(6, 1), str(2, "Title"), { 10, 101 })
    local ok = ns.Link.Ingest.ApplyFrames(Frames(ns, body, 255))
    assertEqual(ok, false, "bad volume rejected")
    assertEqual(ns.State.Get().title, nil, "no partial apply")
end)

test("a payload with a missing chunk is rejected", function()
    local ns = Fresh()
    local f = Frames(ns, Body({ 1, 1 }, ms(6, 1), str(2, string.rep("x", 40))), 16)
    assertEqual(#f >= 3, true, "need 3 chunks")
    local ok, why = ns.Link.Ingest.ApplyFrames({ f[1], f[3] })
    assertEqual(ok, false, "rejected")
    assertEqual(why, "missing chunk", "reason")
    ok = ns.Link.Ingest.ApplyFrames({ f[1], f[2] })
    assertEqual(ok, false, "truncated message rejected")
    assertEqual(ns.State.Get().connected, false, "untouched")
end)

test("a payload with chunks out of order is rejected", function()
    local ns = Fresh()
    local f = Frames(ns, Body({ 1, 1 }, ms(6, 1), str(2, string.rep("x", 40))), 16)
    local ok, why = ns.Link.Ingest.ApplyFrames({ f[1], f[2], f[2], f[3] })
    assertEqual(ok, false, "rejected")
    assertEqual(why, "chunks out of order", "reason")
    ok = ns.Link.Ingest.ApplyFrames({ f[2], f[1], f[3] })
    assertEqual(ok, false, "starting mid-message rejected")
    assertEqual(ns.State.Get().connected, false, "untouched")
end)

test("a title whose UTF-8 spans a chunk boundary survives byte-exactly", function()
    local ns = Fresh()
    local title = "Za\197\188\195\179\197\130\196\135 g\196\153\197\155l\196\133 \226\153\170 \240\159\142\181"
    local body = Body({ 1, 1 }, ms(6, 1), str(2, title))
    -- Try every chunk size so some boundary lands inside a multi-byte rune.
    for size = 4, 12 do
        ns.State.Reset()
        local ok, why = ns.Link.Ingest.ApplyFrames(Frames(ns, body, size))
        assertEqual(ok, true, "size " .. size .. ": " .. tostring(why))
        assertEqual(ns.State.Get().title, title, "title at chunk size " .. size)
    end
end)

test("invalid UTF-8 is rejected", function()
    local ns = Fresh()
    local ok = ns.Link.Ingest.ApplyFrames(Frames(ns, Body({ 1, 1 }, ms(6, 1), str(2, "\192\128")), 255))
    assertEqual(ok, false, "overlong rejected")
end)

test("a payload with a wrong CRC is rejected", function()
    local ns = Fresh()
    local f = Frames(ns, Body({ 1, 1 }, ms(6, 1)), 255)
    f[1][#f[1]] = (f[1][#f[1]] + 1) % 256
    local ok, why = ns.Link.Ingest.ApplyFrames(f)
    assertEqual(ok, false, "rejected")
    assertEqual(why, "bad crc", "reason")
    assertEqual(ns.State.Get().connected, false, "untouched")
end)

test("a resume after a long pause re-stamps positionAt", function()
    local ns = Fresh()
    ns.Link.Ingest.ApplyFrames(Frames(ns, Body({ 1, 0 }, ms(5, 300), ms(6, 60)), 255))
    WowStub.SetTime(100 + 300)
    ns.Link.Ingest.ApplyFrames(Frames(ns, Body({ 1, 1 }, ms(6, 60)), 255))
    assertEqual(ns.State.EffectivePosition(), 60, "no leap across the pause")
end)

test("pipes in title, artist and album are escaped so they render as literal text", function()
    local ns = Fresh()
    local body = Body({ 1, 1 }, ms(6, 1), str(2, "|cffff0000Red|r"), str(3, "|"), str(4, "|Hitem:12345|hfake|h"))
    local ok, why = ns.Link.Ingest.ApplyFrames(Frames(ns, body, 255))
    assertEqual(ok, true, why)
    local s = ns.State.Get()
    assertEqual(s.title, "||cffff0000Red||r", "title doubled")
    assertEqual(s.artist, "||", "bare pipe")
    assertEqual(s.album, "||Hitem:12345||hfake||h", "album doubled")
end)

test("EscapeDisplay reaches strings nested in queue-shaped tables and spares non-strings", function()
    local ns = Fresh()
    local out = ns.Link.Ingest.EscapeDisplay({ { title = "a|b", id = 7, ok = true, tags = { "|x" } } })
    assertEqual(out[1].title, "a||b", "nested title")
    assertEqual(out[1].tags[1], "||x", "doubly nested")
    assertEqual(out[1].id, 7, "number untouched")
    assertEqual(out[1].ok, true, "boolean untouched")
    assertEqual(ns.Link.Ingest.EscapeDisplay(ns.State.CLEAR), ns.State.CLEAR, "CLEAR untouched")
end)

test("the escape step is structural: a field the decoder has never heard of is still escaped", function()
    local ns = Fresh()
    ns.Link.Ingest.Commit({ position = 1, futureField = "a|cffff0000b", futureList = { { name = "|Hx|h" } } })
    local s = ns.State.Get()
    assertEqual(s.futureField, "a||cffff0000b", "unknown top-level field escaped")
    assertEqual(s.futureList[1].name, "||Hx||h", "unknown nested field escaped")
    assertEqual(s.position, 1, "numbers untouched")
end)

-- ---------------------------------------------------------------------------
-- positionAt is as of when the answer's REQUEST was shown (askedAt), not when
-- the answer was read. The companion samples the position just after it sees
-- the request; the addon reads the answer READ_DELAY (0.5 s) or more later.
-- ---------------------------------------------------------------------------

local function NearlyEqual(a, b)
    return math.abs(a - b) < 1e-9
end

local PLAYING_BODY = function() return Body({ 1, 1 }, ms(6, 10), ms(5, 300)) end
local PAUSED_BODY = function() return Body({ 1, 0 }, ms(6, 10), ms(5, 300)) end

test("a state read 0.5 s after its request was shown is dated to the request", function()
    local ns = Fresh()
    WowStub.SetTime(100.5) -- read time
    assert(ns.Link.Ingest.Apply(PLAYING_BODY(), 100)) -- shown at 100
    assertEqual(ns.State.Get().positionAt, 100, "positionAt is the show time")
    assertEqual(NearlyEqual(ns.State.EffectivePosition(), 10.5), true,
        "the bar is payload position + 0.5, not the payload position")
end)

test("paused: no extrapolation, the position is the payload position", function()
    local ns = Fresh()
    WowStub.SetTime(100.5)
    assert(ns.Link.Ingest.Apply(PAUSED_BODY(), 100))
    assertEqual(ns.State.EffectivePosition(), 10, "paused position is the payload position")
end)

test("a slow read (1.2 s) is credited with the whole 1.2 s", function()
    local ns = Fresh()
    WowStub.SetTime(101.2)
    assert(ns.Link.Ingest.Apply(PLAYING_BODY(), 100))
    assertEqual(NearlyEqual(ns.State.EffectivePosition(), 11.2), true, "10 + 1.2")
end)

test("no askedAt: positionAt is the read time, as before", function()
    local ns = Fresh()
    WowStub.SetTime(100.5)
    assert(ns.Link.Ingest.Apply(PLAYING_BODY()))
    assertEqual(ns.State.Get().positionAt, 100.5, "stamp = now")
    assertEqual(ns.State.EffectivePosition(), 10, "no extrapolation at read time")
    assert(ns.Link.Ingest.Apply(PLAYING_BODY(), nil))
    assertEqual(ns.State.Get().positionAt, 100.5, "explicit nil too")
end)

test("askedAt more than 5 s old is treated as 5 s old", function()
    local ns = Fresh()
    WowStub.SetTime(100)
    assert(ns.Link.Ingest.Apply(PLAYING_BODY(), 70))
    assertEqual(ns.State.Get().positionAt, 95, "clamped to now - 5")
    assert(ns.Link.Ingest.Apply(PLAYING_BODY(), 95))
    assertEqual(ns.State.Get().positionAt, 95, "exactly 5 s old is kept")
    assert(ns.Link.Ingest.Apply(PLAYING_BODY(), 96))
    assertEqual(ns.State.Get().positionAt, 96, "inside the bound is kept")
end)

test("askedAt in the future is treated as now", function()
    local ns = Fresh()
    WowStub.SetTime(100)
    assert(ns.Link.Ingest.Apply(PLAYING_BODY(), 130))
    assertEqual(ns.State.Get().positionAt, 100, "clamped to now")
end)

test("a non-number askedAt is ignored", function()
    local ns = Fresh()
    WowStub.SetTime(100)
    assert(ns.Link.Ingest.Apply(PLAYING_BODY(), "soon"))
    assertEqual(ns.State.Get().positionAt, 100, "stamp = now")
end)

test("a multi-chunk state is dated to the FIRST chunk's request", function()
    -- The companion encodes the state once and writes every chunk at once
    -- (sender.go Answer -> writer.go Send), so the position is as of the first
    -- chunk's request. Later chunks are read later, and say nothing about it.
    local ns = Fresh()
    local P = ns.Link.Protocol
    local frames = Frames(ns, Body({ 1, 1 }, ms(6, 10), ms(5, 300), str(2, "A long enough title")), 6)
    assert(#frames >= 3, "needs several chunks")
    local asked = { 100, 100.2, 100.3 }
    WowStub.SetTime(100.9)
    for i, bytes in ipairs(frames) do
        local frame = assert(P.DecodeFrame(bytes))
        local ok = ns.Link.Ingest.OnFrame(frame, asked[math.min(i, 3)])
        if i < #frames then assertEqual(ok, nil, "pending") else assertEqual(ok, true, "applied") end
    end
    assertEqual(ns.State.Get().positionAt, 100, "the first chunk's show time, not the last's")
    assertEqual(NearlyEqual(ns.State.EffectivePosition(), 10.9), true, "10 + 0.9")
end)

test("successive full states never share a positionAt", function()
    local ns = Fresh()
    WowStub.SetTime(100.5)
    assert(ns.Link.Ingest.Apply(PLAYING_BODY(), 100))
    local first = ns.State.Get().positionAt
    WowStub.SetTime(104.5) -- requests are shown at least a dwell (1 s) apart
    assert(ns.Link.Ingest.Apply(PLAYING_BODY(), 104))
    assertEqual(ns.State.Get().positionAt ~= first, true, "a different request, a different stamp")
end)

-- ---------------------------------------------------------------------------
-- Queue answers (MSG_QUEUE)
-- ---------------------------------------------------------------------------

-- A MSG_QUEUE body: rev, count, then per track title, artist, durationMs.
local function QueueBody(rev, tracks)
    local b = { rev, #tracks }
    for _, t in ipairs(tracks) do
        for _, part in ipairs({ str(0, t.title), str(0, t.artist) }) do
            for i = 2, #part do b[#b + 1] = part[i] end -- drop the tag byte: queue strings carry none
        end
        for _, v in ipairs(u32(t.durationMs)) do b[#b + 1] = v end
    end
    return b
end

local function QueueFrames(ns, body, size, seq)
    local P = ns.Link.Protocol
    local frames, count = {}, math.max(1, math.ceil(#body / size))
    for c = 0, count - 1 do
        local chunk = {}
        for i = c * size + 1, math.min(#body, (c + 1) * size) do chunk[#chunk + 1] = body[i] end
        local bytes = { P.MAGIC0, P.MAGIC1, P.MSG_QUEUE, seq or 1, c, count, #chunk }
        for _, v in ipairs(chunk) do bytes[#bytes + 1] = v end
        bytes[#bytes + 1] = P.CRC8(bytes)
        frames[#frames + 1] = bytes
    end
    return frames
end

local TRACKS = {
    { title = "Moonwell Static", artist = "Deep Anvil", durationMs = 215000 },
    { title = "Second", artist = "Someone", durationMs = 61500 },
}

test("a queue answer for the current revision replaces the queue in the pane's row shape", function()
    local ns = Fresh()
    ns.State.Set({ queueRev = 3 })
    local ok, why = ns.Link.Ingest.ApplyFrames(QueueFrames(ns, QueueBody(3, TRACKS), 255))
    assertEqual(ok, true, why)
    local s = ns.State.Get()
    assertEqual(s.queueHeldRev, 3, "held revision")
    assertEqual(#s.queue, 2, "two rows")
    assertEqual(s.queue[1].title, "Moonwell Static", "title")
    assertEqual(s.queue[1].artist, "Deep Anvil", "artist")
    assertEqual(s.queue[1].duration, 215, "duration in seconds, like every other row source")
    assertEqual(s.queue[2].duration, 61.5, "milliseconds kept")
    assertEqual(s.queue[1].durationMs, nil, "one row format only")
end)

test("a queue answer for a revision that has moved on is dropped", function()
    local ns = Fresh()
    ns.State.Set({ queueRev = 4, queueHeldRev = 2 })
    local before = ns.State.Get().queue
    local ok, why = ns.Link.Ingest.ApplyFrames(QueueFrames(ns, QueueBody(3, TRACKS), 255))
    assertEqual(ok, false, "stale answer is not applied")
    assertEqual(why, "stale queue", "reason")
    assertEqual(ns.State.Get().queue, before, "queue untouched")
    assertEqual(ns.State.Get().queueHeldRev, 2, "held revision untouched")
end)

test("queue strings are display-escaped like state text", function()
    local ns = Fresh()
    ns.State.Set({ queueRev = 1 })
    local tracks = { { title = "|cffff0000Red|r", artist = "|Hitem:1|hfake|h", durationMs = 1000 } }
    assert(ns.Link.Ingest.ApplyFrames(QueueFrames(ns, QueueBody(1, tracks), 255)))
    local row = ns.State.Get().queue[1]
    assertEqual(row.title, "||cffff0000Red||r", "title escaped")
    assertEqual(row.artist, "||Hitem:1||hfake||h", "artist escaped")
end)

test("an empty queue answer sets an empty queue and the held revision", function()
    local ns = Fresh()
    ns.State.Set({ queueRev = 5, queue = { { title = "old" } } })
    assert(ns.Link.Ingest.ApplyFrames(QueueFrames(ns, QueueBody(5, {}), 255)))
    assertEqual(#ns.State.Get().queue, 0, "emptied")
    assertEqual(ns.State.Get().queueHeldRev, 5, "held")
end)

test("a multi-chunk queue answer is reassembled", function()
    local ns = Fresh()
    ns.State.Set({ queueRev = 3 })
    local frames = QueueFrames(ns, QueueBody(3, TRACKS), 12)
    assert(#frames >= 3, "needs several chunks")
    local ok, why = ns.Link.Ingest.ApplyFrames(frames)
    assertEqual(ok, true, why)
    assertEqual(#ns.State.Get().queue, 2, "both rows")
end)

test("a malformed queue body is rejected and leaves State alone", function()
    local ns = Fresh()
    ns.State.Set({ queueRev = 3 })
    local body = QueueBody(3, TRACKS)
    body[#body + 1] = 0 -- trailing byte
    local ok = ns.Link.Ingest.ApplyFrames(QueueFrames(ns, body, 255))
    assertEqual(ok, false, "rejected")
    assertEqual(ns.State.Get().queueHeldRev, 0, "held revision untouched")
    assertEqual(#ns.State.Get().queue, 0, "queue untouched")
end)

test("chunks of different message types never join", function()
    local ns = Fresh()
    local P = ns.Link.Protocol
    ns.State.Set({ queueRev = 3 })
    local state = Frames(ns, Body({ 1, 1 }, ms(6, 1), str(2, "A long enough title here")), 6)
    local queue = QueueFrames(ns, QueueBody(3, TRACKS), 12)
    assert(#state >= 2 and #queue >= 2, "needs several chunks")
    assertEqual(ns.Link.Ingest.OnFrame(assert(P.DecodeFrame(state[1]))), nil, "state chunk 0 pends")
    local ok = ns.Link.Ingest.OnFrame(assert(P.DecodeFrame(queue[2])))
    assertEqual(ok, false, "a queue chunk cannot continue a state message")
end)

test("a frame of any other type is still rejected", function()
    local ns = Fresh()
    local P = ns.Link.Protocol
    local bytes = { P.MAGIC0, P.MAGIC1, P.MSG_REQUEST, 1, 0, 1, 4, 0, 0, 0, 1 }
    bytes[#bytes + 1] = P.CRC8(bytes)
    local ok, why = ns.Link.Ingest.OnFrame(assert(P.DecodeFrame(bytes)))
    assertEqual(ok, false, "rejected")
    assertEqual(why, "not a state, queue or list frame", "reason")
end)

test("a state without a queue clears the rows the game still holds", function()
    local ns = Fresh()
    ns.State.Set({ queueRev = 2, queueHeldRev = 2, queue = { { title = "old" } } })
    assert(ns.Link.Ingest.Apply(Body({ 1, 1 }, ms(6, 1), { 0x13, 0 })))
    local s = ns.State.Get()
    assertEqual(s.queueRev, 0, "no queue source any more")
    assertEqual(#s.queue, 0, "rows dropped")
    assertEqual(s.queueHeldRev, 0, "held revision reset")
end)

test("a state that leaves the queue revision alone does not rebuild the queue", function()
    local ns = Fresh()
    local rows = { { title = "keep" } }
    ns.State.Set({ queueRev = 2, queueHeldRev = 2, queue = rows })
    assert(ns.Link.Ingest.Apply(Body({ 1, 1 }, ms(6, 1), { 0x13, 2 })))
    assertEqual(ns.State.Get().queue, rows, "same table: the pane does not repaint")
    assert(ns.Link.Ingest.Apply(Body({ 1, 1 }, ms(6, 2), { 0x13, 0 })))
    local cleared = ns.State.Get().queue
    assertEqual(cleared ~= rows, true, "replaced once, on the way down")
    assert(ns.Link.Ingest.Apply(Body({ 1, 1 }, ms(6, 3), { 0x13, 0 })))
    assertEqual(ns.State.Get().queue, cleared, "and not again while it stays down")
end)

-- ---------------------------------------------------------------------------
-- List answers
-- ---------------------------------------------------------------------------

local function ListFrames(ns, body, seq)
    local P = ns.Link.Protocol
    local bytes = { P.MAGIC0, P.MAGIC1, P.MSG_LIST, seq or 1, 0, 1, #body }
    for _, v in ipairs(body) do bytes[#bytes + 1] = v end
    bytes[#bytes + 1] = P.CRC8(bytes)
    return { bytes }
end

-- A one-row index body at `rev`, the row named `name`.
local function IndexBody(rev, name, art)
    local b = { 0, 0, rev, 0, 0, 0, 0, 0, 1, 1, 3, math.floor(#name / 256), #name % 256 }
    for i = 1, #name do b[#b + 1] = name:byte(i) end
    for _, v in ipairs({ 0, 0, 0, 5, art or 0 }) do b[#b + 1] = v end
    return b
end

test("a list answer reaches the library with its strings made display-safe", function()
    local ns = Fresh()
    ns.State.Set({ libraryRev = 2 })
    local request = { kind = 0, rev = 2, item = 0, offset = 0 }
    ns.Link.Library.MarkAsked(100, request)
    assert(ns.Link.Ingest.ApplyFrames(ListFrames(ns, IndexBody(2, "|cffff0000Red"))))
    local row = ns.State.Get().library.rows[1]
    assertEqual(row.name, "||cffff0000Red", "pipes doubled")
    assertEqual(row.count, 5, "count")
end)

test("an index row's cover number above 0 is kept, 0 leaves it unknown", function()
    local ns = Fresh()
    ns.State.Set({ libraryRev = 2 })
    ns.Link.Library.MarkAsked(100, { kind = 0, rev = 2, item = 0, offset = 0 })
    assert(ns.Link.Ingest.ApplyFrames(ListFrames(ns, IndexBody(2, "A", 9))))
    assertEqual(ns.State.Get().library.rows[1].art, 9, "kept")
    ns = Fresh()
    ns.State.Set({ libraryRev = 2 })
    ns.Link.Library.MarkAsked(100, { kind = 0, rev = 2, item = 0, offset = 0 })
    assert(ns.Link.Ingest.ApplyFrames(ListFrames(ns, IndexBody(2, "A", 0))))
    assertEqual(ns.State.Get().library.rows[1].art, nil, "unknown")
end)

test("a covers answer reaches the library as plain numbers", function()
    local ns = Fresh()
    local P = ns.Link.Protocol
    ns.State.Set({ libraryRev = 2, library = { rev = 2, total = 2, rows = {
        { kind = P.ROW_PLAYLIST, name = "A", sub = "", count = 1 },
        { kind = P.ROW_PLAYLIST, name = "B", sub = "", count = 1 } } } })
    ns.Link.Library.MarkAsked(100, { kind = P.LIST_COVERS, rev = 2, item = 0, offset = 0 })
    local body = { P.LIST_COVERS, 0, 2, 0, 0, 0, 0, 0, 0, 2, 5, 0 }
    assert(ns.Link.Ingest.ApplyFrames(ListFrames(ns, body)))
    local rows = ns.State.Get().library.rows
    assertEqual(rows[1].art, 5, "a cover")
    assertEqual(rows[2].art, 0, "none")
    assertEqual(rows[1].name, "A", "the rest of the row is kept")
end)

-- A song id answer body: kind 3, status, rev, item, offset, total, then one row
-- (the id as a string) or none.
local function TrackIdBody(status, rev, item, offset, id)
    local b = { 3, status, rev, math.floor(item / 256), item % 256, math.floor(offset / 256), offset % 256,
        0, id and 1 or 0, id and 1 or 0 }
    if id then
        b[#b + 1] = 0
        b[#b + 1] = #id
        for i = 1, #id do b[#b + 1] = id:byte(i) end
    end
    return b
end

test("a song id answer reaches the library's waiting callback", function()
    local ns = Fresh()
    local P = ns.Link.Protocol
    ns.State.Set({ libraryRev = 2, library = { rev = 2, total = 3, rows = {
        { kind = P.ROW_PLAYLIST, name = "A", sub = "", count = 1 },
        { kind = P.ROW_PLAYLIST, name = "B", sub = "", count = 1 },
        { kind = P.ROW_PLAYLIST, name = "C", sub = "", count = 1 } } } })
    local got, calls = "unset", 0
    ns.Link.Library.TrackID(1, 4, function(id) got, calls = id, calls + 1 end)
    ns.Link.Library.MarkAsked(100, { kind = P.LIST_TRACK_ID, rev = 2, item = 1, offset = 4 })
    assert(ns.Link.Ingest.ApplyFrames(ListFrames(ns, TrackIdBody(0, 2, 1, 4, "4uLU6hMCjMI75M1A2tKUQC"))))
    assertEqual(got, "4uLU6hMCjMI75M1A2tKUQC", "the id")
    assertEqual(calls, 1, "once")
end)

test("a song id answer with no row, or a malformed id, gives nil or is refused", function()
    local ns = Fresh()
    local P = ns.Link.Protocol
    ns.State.Set({ libraryRev = 2, library = { rev = 2, total = 1, rows = {
        { kind = P.ROW_PLAYLIST, name = "A", sub = "", count = 1 } } } })
    local got, calls = "unset", 0
    ns.Link.Library.TrackID(0, 0, function(id) got, calls = id, calls + 1 end)
    ns.Link.Library.MarkAsked(100, { kind = P.LIST_TRACK_ID, rev = 2, item = 0, offset = 0 })
    assert(ns.Link.Ingest.ApplyFrames(ListFrames(ns, TrackIdBody(0, 2, 0, 0, nil))))
    assertEqual(got, nil, "no row: nil")
    assertEqual(calls, 1)
    ns.Link.Library.TrackID(0, 0, function() calls = calls + 1 end)
    ns.Link.Library.MarkAsked(100, { kind = P.LIST_TRACK_ID, rev = 2, item = 0, offset = 0 })
    local ok = ns.Link.Ingest.ApplyFrames(ListFrames(ns, TrackIdBody(0, 2, 0, 0, "not a track id!!")))
    assertEqual(ok, false, "a body the protocol refuses is not applied")
    assertEqual(calls, 1, "and nobody was told yet")
end)

test("a list answer nobody asked for changes nothing", function()
    local ns = Fresh()
    ns.State.Set({ libraryRev = 2 })
    local ok = ns.Link.Ingest.ApplyFrames(ListFrames(ns, IndexBody(2, "A")))
    assertEqual(ok, false, "ignored")
    assertEqual(ns.State.Get().library, nil, "nothing loaded")
end)

test("a state with libraryRev 0 drops the library and the open list", function()
    local ns = Fresh()
    ns.State.Set({ libraryRev = 2, library = { rev = 2, total = 1, rows = { { name = "A", kind = 3, count = 1 } } },
        openList = { item = 0, name = "A", kind = 3, total = 1, rows = {}, status = "ok" } })
    assert(ns.Link.Ingest.Apply(Body({ 1, 1 }, ms(6, 1), { 0x14, 0 })))
    assertEqual(ns.State.Get().libraryRev, 2, "kept for a moment")
    assert(ns.State.Get().openList ~= nil, "open list kept for a moment")
    WowStub.SetTime(109)
    assert(ns.Link.Ingest.Apply(Body({ 1, 1 }, ms(6, 1), { 0x14, 0 })))
    assertEqual(ns.State.Get().library, nil, "library gone")
    assertEqual(ns.State.Get().openList, nil, "open list gone")
    assertEqual(ns.State.Get().libraryRev, 0, "revision 0")
end)

test("a state without the library tag means no library, as the companion sends it", function()
    local ns = Fresh()
    ns.State.Set({ libraryRev = 2, library = { rev = 2, total = 1, rows = { { name = "A", kind = 3, count = 1 } } },
        openList = { item = 0, name = "A", kind = 3, total = 1, rows = {}, status = "ok" } })
    assert(ns.Link.Ingest.Apply(Body({ 1, 1 }, ms(6, 1))))
    assertEqual(ns.State.Get().libraryRev, 2, "kept for a moment")
    WowStub.SetTime(104)
    assert(ns.Link.Ingest.Apply(Body({ 1, 1 }, ms(6, 1), { 0x14, 2 })))
    WowStub.SetTime(111)
    assert(ns.Link.Ingest.Apply(Body({ 1, 1 }, ms(6, 1))))
    assertEqual(ns.State.Get().libraryRev, 2, "the wait starts again after a state with a library")
    assert(ns.State.Get().library ~= nil, "library still held")
    WowStub.SetTime(120)
    assert(ns.Link.Ingest.Apply(Body({ 1, 1 }, ms(6, 1))))
    assertEqual(ns.State.Get().libraryRev, 0, "revision back to 0")
    assertEqual(ns.State.Get().library, nil, "library gone")
    assertEqual(ns.State.Get().openList, nil, "open list gone")
end)

-- A song covers body of kind `kind`: ok, rev 2, item 3, offset 4, total 0, two rows.
local function SongCoversBody(kind)
    return { kind, 0, 2, 0, 3, 0, 4, 0, 0, 2, 7, 5, 0, 0 }
end

test("a song covers answer reaches the library untouched and a search one reaches the search", function()
    local ns = Fresh()
    local P = ns.Link.Protocol
    local got = {}
    ns.Link.Library.Apply = function(list) got.library = list return true end
    ns.Link.Search = { Apply = function(list) got.search = list return true end }
    assert(ns.Link.Ingest.ApplyList(SongCoversBody(P.LIST_SONG_COVERS)))
    assertEqual(got.search, nil, "not the search")
    assertEqual(got.library.kind, P.LIST_SONG_COVERS, "kind")
    assertEqual(got.library.item, 3, "item echoed")
    assertEqual(got.library.offset, 4, "offset echoed")
    assertEqual(got.library.rows[1].file, 7, "file")
    assertEqual(got.library.rows[1].cell, 5, "cell")
    assertEqual(got.library.rows[2].file, 0, "no picture")
    got = {}
    assert(ns.Link.Ingest.ApplyList(SongCoversBody(P.LIST_SEARCH_SONG_COVERS)))
    assertEqual(got.library, nil, "not the library")
    assertEqual(got.search.kind, P.LIST_SEARCH_SONG_COVERS, "kind")
    assertEqual(got.search.rows[1].file, 7, "file")
end)

-- A covers answer body: kind, status, rev, item(2), offset(2), total(2), count, rows.
local function CoversBody(kind, item, rows)
    local per = (item == 0 and kind ~= 9 and kind ~= 10) and 1 or 2
    local b = { kind, 0, 2, 0, item, 0, 0, 0, 0, #rows / per }
    for _, v in ipairs(rows) do b[#b + 1] = v end
    return b
end

test("ingest: a covers answer echoing ROW_PLACES marks the companion as placing rows", function()
    local ns = Fresh()
    local P = ns.Link.Protocol
    ns.Link.Library.Apply = function() return true end
    ns.Link.Search = { Apply = function() return true end }
    assertEqual(ns.Link.Ingest.RowPlacesKnown(), false, "not known at first")
    assert(ns.Link.Ingest.ApplyList(CoversBody(P.LIST_COVERS, P.ROW_PLACES, { 7, 3 })))
    assertEqual(ns.Link.Ingest.RowPlacesKnown(), true, "known after the library's")
    ns.Link.Ingest.ForgetRowPlaces()
    assert(ns.Link.Ingest.ApplyList(CoversBody(P.LIST_SEARCH_COVERS, P.ROW_PLACES, { 7, 3 })))
    assertEqual(ns.Link.Ingest.RowPlacesKnown(), true, "known after the search's")
end)

test("ingest: an answer with item 0 does not", function()
    local ns = Fresh()
    local P = ns.Link.Protocol
    ns.Link.Library.Apply = function() return true end
    ns.Link.Search = { Apply = function() return true end }
    assert(ns.Link.Ingest.ApplyList(CoversBody(P.LIST_COVERS, 0, { 7 })))
    assert(ns.Link.Ingest.ApplyList(CoversBody(P.LIST_SEARCH_COVERS, 0, { 7 })))
    assert(ns.Link.Ingest.ApplyList(CoversBody(P.LIST_SONG_COVERS, 1, { 7, 3 })))
    assertEqual(ns.Link.Ingest.RowPlacesKnown(), false, "old form, and song covers, say nothing")
end)

test("ingest: link loss forgets it", function()
    local ns = Fresh()
    local P = ns.Link.Protocol
    ns.Link.Library.Apply = function() return true end
    assert(ns.Link.Ingest.ApplyList(CoversBody(P.LIST_COVERS, P.ROW_PLACES, { 0, 0 })))
    assertEqual(ns.Link.Ingest.RowPlacesKnown(), true)
    ns.Link.Ingest.ForgetRowPlaces()
    assertEqual(ns.Link.Ingest.RowPlacesKnown(), false, "forgotten")
end)

test("the other search kinds still reach the search and the plain library kinds the library", function()
    local ns = Fresh()
    local P = ns.Link.Protocol
    local got = {}
    ns.Link.Library.Apply = function(list) got.library = list.kind return true end
    ns.Link.Search = { Apply = function(list) got.search = list.kind return true end }
    assert(ns.Link.Ingest.ApplyList({ P.LIST_SEARCH_TRACKS, 0, 2, 0, 1, 0, 0, 0, 0, 0 }))
    assertEqual(got.search, P.LIST_SEARCH_TRACKS, "search tracks")
    assert(ns.Link.Ingest.ApplyList({ P.LIST_SEARCH_COVERS, 0, 2, 0, 0, 0, 0, 0, 0, 0 }))
    assertEqual(got.search, P.LIST_SEARCH_COVERS, "search covers")
    assert(ns.Link.Ingest.ApplyList({ P.LIST_SEARCH_TRACK_ID, 0, 2, 0, 0, 0, 0, 0, 0, 0 }))
    assertEqual(got.search, P.LIST_SEARCH_TRACK_ID, "search track id")
    assert(ns.Link.Ingest.ApplyList({ P.LIST_SEARCH, 0, 2, 0, 0, 0, 0, 0, 0, 0 }))
    assertEqual(got.search, P.LIST_SEARCH, "search")
    assert(ns.Link.Ingest.ApplyList({ P.LIST_TRACKS, 0, 2, 0, 1, 0, 0, 0, 0, 0 }))
    assertEqual(got.library, P.LIST_TRACKS, "library tracks")
end)

-- A covers answer's body: kind, status, rev, item, offset, total, row count, rows.
local function PlacesBody(kind, status, item, rows)
    local b = { kind, status, 1, math.floor(item / 256), item % 256, 0, 0, 0, #rows, #rows }
    for _, row in ipairs(rows) do
        b[#b + 1] = row[1]
        b[#b + 1] = row[2]
    end
    return b
end

test("row places are known from an OK covers answer that echoes the places item, and from no other", function()
    local cases = {
        { status = 0, known = true, rows = { { 7, 0 }, { 7, 1 } } },
        { status = 0, known = true, rows = {} },
        { status = 4, known = false, rows = {} },
        { status = 1, known = false, rows = {} },
        { status = 3, known = false, rows = {} },
    }
    for _, kind in ipairs({ 2, 6 }) do
        for _, c in ipairs(cases) do
            local ns = Fresh()
            local P = ns.Link.Protocol
            assertEqual(ns.Link.Ingest.RowPlacesKnown(), false, "unknown at first")
            ns.Link.Ingest.ApplyList(PlacesBody(kind, c.status, P.ROW_PLACES, c.rows))
            assertEqual(ns.Link.Ingest.RowPlacesKnown(), c.known,
                "kind " .. kind .. " status " .. c.status .. " rows " .. #c.rows)
        end
    end
end)
