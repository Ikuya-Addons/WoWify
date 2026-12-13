-- tests/ingest_spec.lua -- spec for addon/WoWify/Link/Ingest.lua.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local function Fresh()
    local ns = { Link = {} }
    for _, f in ipairs({ "State.lua", "Link/Protocol.lua", "Link/Ingest.lua" }) do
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

test("positionAt is set from GetTime and never from the payload", function()
    local ns = Fresh()
    -- A payload trying to smuggle a timestamp (unknown tag 0x14) is refused outright.
    local ok = ns.Link.Ingest.ApplyFrames(Frames(ns, Body({ 1, 1 }, ms(6, 5), ms(0x14, 999999)), 255))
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
