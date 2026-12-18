-- tests/reader_spec.lua -- spec for addon/WoWify/Link/Reader.lua.
-- The real Probe runs against the font model in tests/wowstub.lua, so a test
-- "companion" answers by putting a slot body into a font file, as the real one
-- does.

local DIR = "Interface\\AddOns\\WoWify\\linkdata\\"
local NONCE = "0badcafe"

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

-- Returns Reader, Protocol, opened (every path given to Probe.Open, in order).
-- The first `pool` slots exist as empty placeholders.
local function Fresh(pool)
    WowStub.Reset()
    local ns = { Link = {} }
    for _, f in ipairs({ "Protocol", "Probe", "Reader" }) do
        assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Link/" .. f .. ".lua"))("WoWify", ns)
    end
    local opened = {}
    local realOpen = ns.Link.Probe.Open
    ns.Link.Probe.Open = function(path)
        opened[#opened + 1] = path
        return realOpen(path)
    end
    for slot = 1, pool or 40 do
        WowStub.SetFontFile(ns.Link.Reader.SlotPath(slot), true)
    end
    return ns.Link.Reader, ns.Link.Protocol, opened, ns
end

local function BuildFrame(P, payload, index, count)
    local bytes = { P.MAGIC0, P.MAGIC1, P.MSG_STATE, 1, index or 0, count or 1, #payload }
    for _, b in ipairs(payload) do bytes[#bytes + 1] = b end
    bytes[#bytes + 1] = P.CRC8(bytes)
    return bytes
end

-- A slot body: prefix, then the frame if there is one.
local function SlotBody(P, kind, slot, nonce, frame)
    local n = tonumber(nonce, 16)
    local body = { kind, math.floor(slot / 256), slot % 256,
        math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256 }
    body[8] = P.CRC8(body)
    for _, b in ipairs(frame or {}) do body[#body + 1] = b end
    return body
end

local function WriteFrame(Reader, P, slot, frame, nonce)
    WowStub.SetFontData(Reader.SlotPath(slot), SlotBody(P, P.SLOT_KIND_FRAME, slot, nonce or NONCE, frame))
end

local function WriteNoChange(Reader, P, slot, nonce)
    WowStub.SetFontData(Reader.SlotPath(slot), SlotBody(P, P.SLOT_KIND_NO_CHANGE, slot, nonce or NONCE))
end

-- Polls once per 10 ms "frame" for `seconds`.
local function Drain(Reader, seconds)
    local frames = {}
    for _ = 1, math.floor((seconds or 2) / 0.01 + 0.5) do
        local frame = Reader.PollOnce()
        if frame then frames[#frames + 1] = frame end
        WowStub.AdvanceTime(0.01)
    end
    return frames
end

local function CountOf(list, value)
    local n = 0
    for _, v in ipairs(list) do if v == value then n = n + 1 end end
    return n
end

test("paths live under the main addon link folder", function()
    local Reader = Fresh()
    assertEqual(Reader.SlotPath(1), DIR .. "s00001.ttf", "slot 1")
    assertEqual(Reader.SlotPath(42), DIR .. "s00042.ttf", "slot 42")
    assertEqual(Reader.SlotPath(16384), DIR .. "s16384.ttf", "last slot")
    assertEqual(Reader.SessionPath(), DIR .. "session.ttf", "sentinel")
end)

test("an expected slot decodes into a frame", function()
    local Reader, P = Fresh()
    Reader.Start(NONCE)
    WriteFrame(Reader, P, 1, BuildFrame(P, { 10, 20, 30 }))
    local answers = {}
    Reader.SetOnAnswer(function(slot, frame) answers[#answers + 1] = { slot, frame } end)
    Reader.Expect(1)
    local frames = Drain(Reader)
    assertEqual(#frames, 1, "one frame")
    assertEqual(frames[1].msgType, P.MSG_STATE, "type")
    assertEqual(#frames[1].payload, 3, "payload length")
    assertEqual(frames[1].payload[2], 20, "payload")
    assertEqual(#answers, 1, "one answer")
    assertEqual(answers[1][1], 1, "answer names the slot")
    assertEqual(answers[1][2], frames[1], "answer carries the frame")
    assertEqual(Reader.Stats().decoded, 1, "decoded")
    assertEqual(Reader.Stats().generations, 1, "one slot consumed")
end)

test("a slot is not opened before READ_DELAY, and is opened exactly once", function()
    local Reader, P, opened = Fresh()
    Reader.Start(NONCE)
    WriteFrame(Reader, P, 1, BuildFrame(P, { 1 }))
    Reader.Expect(1)
    Drain(Reader, Reader.READ_DELAY - 0.05)
    assertEqual(#opened, 0, "nothing opened inside the delay")
    Drain(Reader, 1)
    assertEqual(#opened, 1, "opened once")
    assertEqual(opened[1], Reader.SlotPath(1), "the slot")
end)

test("an answer that arrives inside READ_DELAY is seen", function()
    local Reader, P = Fresh()
    Reader.Start(NONCE)
    Reader.Expect(1)
    Drain(Reader, 0.3)
    WriteFrame(Reader, P, 1, BuildFrame(P, { 5 })) -- the companion, 0.3 s after the request
    assertEqual(#Drain(Reader, 1), 1, "frame delivered")
end)

test("nothing is opened until a slot is expected", function()
    local Reader, P, opened = Fresh()
    Reader.Start(NONCE)
    WriteFrame(Reader, P, 1, BuildFrame(P, { 1 }))
    Drain(Reader, 3)
    assertEqual(#opened, 0, "no opens")
    assertEqual(Reader.Stats().probes, 0, "no bytes measured")
end)

test("a slot nobody answered is abandoned after LOAD_TIMEOUT and never retried", function()
    local Reader, P, opened = Fresh()
    Reader.Start(NONCE)
    local answers = 0
    Reader.SetOnAnswer(function() answers = answers + 1 end)
    Reader.Expect(1)
    Drain(Reader, Reader.READ_DELAY + Reader.LOAD_TIMEOUT + 0.2)
    assertEqual(Reader.Stats().abandoned, 1, "abandoned")
    assertEqual(Reader.HasPending(), false, "nothing pending")
    WriteFrame(Reader, P, 1, BuildFrame(P, { 1 })) -- too late: the client fixed the content
    assertEqual(#Drain(Reader, 2), 0, "a late answer is never seen")
    assertEqual(CountOf(opened, Reader.SlotPath(1)), 1, "opened once only")
    assertEqual(answers, 0, "an abandoned slot is not an answer")
end)

test("an empty slot read after an answered one is not mistaken for it", function()
    local Reader, P = Fresh()
    Reader.Start(NONCE)
    WriteFrame(Reader, P, 1, BuildFrame(P, { 1, 2, 3 }))
    Reader.Expect(1)
    assertEqual(#Drain(Reader), 1, "slot 1 delivered")
    -- Slot 2 is still an empty placeholder: the meter keeps slot 1's font.
    Reader.Expect(2)
    assertEqual(#Drain(Reader), 0, "no frame from the stale font")
    assertEqual(Reader.Stats().abandoned, 1, "slot 2 abandoned")
    assertEqual(Reader.Stats().decoded, 1, "only slot 1 decoded")
end)

test("a slot written for another load's nonce is not an answer", function()
    local Reader, P = Fresh()
    Reader.Start(NONCE)
    WriteFrame(Reader, P, 1, BuildFrame(P, { 1 }), "11112222")
    Reader.Expect(1)
    assertEqual(#Drain(Reader), 0, "no frame")
    assertEqual(Reader.Stats().abandoned, 1, "abandoned")
end)

test("a slot body that names a different slot is not an answer", function()
    local Reader, P = Fresh()
    Reader.Start(NONCE)
    WowStub.SetFontData(Reader.SlotPath(1),
        SlotBody(P, P.SLOT_KIND_FRAME, 2, NONCE, BuildFrame(P, { 1 })))
    Reader.Expect(1)
    assertEqual(#Drain(Reader), 0, "no frame")
    assertEqual(Reader.Stats().abandoned, 1, "abandoned")
end)

test("a no-change slot answers with no payload", function()
    local Reader, P = Fresh()
    Reader.Start(NONCE)
    WriteNoChange(Reader, P, 7)
    local answers = {}
    Reader.SetOnAnswer(function(slot, frame) answers[#answers + 1] = { slot, frame } end)
    Reader.Expect(7)
    assertEqual(#Drain(Reader), 0, "no frame")
    assertEqual(#answers, 1, "but one answer")
    assertEqual(answers[1][1], 7, "for slot 7")
    assertEqual(answers[1][2], nil, "with no frame")
    assertEqual(Reader.Stats().noChange, 1, "counted")
    assertEqual(Reader.Stats().probes, P.SLOT_PREFIX_BYTES, "costs the prefix only")
end)

test("a font the client has not loaded yet is waited for, frame by frame", function()
    local Reader, P = Fresh()
    WowStub.SetFontLatency(0.05)
    Reader.Start(NONCE)
    WriteFrame(Reader, P, 1, BuildFrame(P, { 9 }))
    Reader.Expect(1)
    assertEqual(#Drain(Reader), 1, "delivered once the font is in")
end)

test("the UI scale does not change what is read", function()
    local Reader, P = Fresh()
    WowStub.SetFontScale(0.71)
    Reader.Start(NONCE)
    local payload = {}
    for i = 1, 200 do payload[i] = (i * 37) % 256 end
    WriteFrame(Reader, P, 1, BuildFrame(P, payload))
    Reader.Expect(1)
    local frames = Drain(Reader)
    assertEqual(#frames, 1, "delivered")
    for i = 1, 200 do assertEqual(frames[1].payload[i], payload[i], "payload byte " .. i) end
end)

test("a frame costs exactly prefix + frame bytes, at most 128 a poll after the prefix", function()
    local Reader, P = Fresh()
    Reader.Start(NONCE)
    local payload = {}
    for i = 1, 255 do payload[i] = i % 256 end
    WriteFrame(Reader, P, 1, BuildFrame(P, payload))
    Reader.Expect(1)
    WowStub.AdvanceTime(Reader.READ_DELAY)
    local before, worst, polls = 0, 0, 0
    for _ = 1, 20 do
        local frame = Reader.PollOnce()
        local now = Reader.Stats().probes
        worst = math.max(worst, now - before)
        before = now
        polls = polls + 1
        if frame then break end
        WowStub.AdvanceTime(0.01)
    end
    assertEqual(Reader.Stats().probes, P.SLOT_PREFIX_BYTES + P.HEADER_BYTES + 255 + 1, "total bytes measured")
    assertEqual(worst <= 128 + P.SLOT_PREFIX_BYTES, true, "per-poll cap respected (worst " .. worst .. ")")
    assertEqual(polls, 3, "a full frame takes three polls")
end)

test("a corrupt frame header is discarded without reading the body", function()
    local Reader, P = Fresh()
    Reader.Start(NONCE)
    local frame = BuildFrame(P, { 1, 2, 3, 4 })
    frame[1] = 0 -- not the magic
    WriteFrame(Reader, P, 1, frame)
    local answers = 0
    Reader.SetOnAnswer(function() answers = answers + 1 end)
    Reader.Expect(1)
    assertEqual(#Drain(Reader), 0, "no frame")
    assertEqual(Reader.Stats().discarded, 1, "discarded")
    assertEqual(Reader.Stats().probes, P.SLOT_PREFIX_BYTES + P.HEADER_BYTES, "stopped at the header")
    assertEqual(answers, 0, "an undecodable slot is not an answer")
end)

test("a frame whose CRC fails is discarded", function()
    local Reader, P = Fresh()
    Reader.Start(NONCE)
    local frame = BuildFrame(P, { 1, 2, 3, 4 })
    frame[#frame] = (frame[#frame] + 1) % 256
    WriteFrame(Reader, P, 1, frame)
    Reader.Expect(1)
    assertEqual(#Drain(Reader), 0, "no frame")
    assertEqual(Reader.Stats().discarded, 1, "discarded")
end)

test("a slot the client does not know reports missing and spends nothing more", function()
    local Reader, _, opened = Fresh(0)
    Reader.Start(NONCE)
    local missing = {}
    Reader.SetOnMissing(function(slot) missing[#missing + 1] = slot end)
    Reader.Expect(3)
    Drain(Reader)
    assertEqual(#missing, 1, "reported once")
    assertEqual(missing[1], 3, "the slot")
    assertEqual(Reader.Stats().missing, 1, "counted")
    assertEqual(#opened, 1, "one open attempt")
    assertEqual(Reader.HasPending(), false, "nothing pending")
end)

test("Expect accepts a slot once and refuses it ever after, across Start", function()
    local Reader = Fresh()
    Reader.Start(NONCE)
    assertEqual(Reader.Expect(1), true, "first time")
    assertEqual(Reader.Expect(1), false, "in flight")
    Drain(Reader)
    assertEqual(Reader.Expect(1), false, "after it was consumed")
    assertEqual(Reader.Stats().refused, 2, "refusals counted")
    Reader.Start("11112222")
    assertEqual(Reader.Expect(1), false, "a new nonce does not make a slot fresh: the client cached it")
    assertEqual(Reader.Expect(2), true, "the next one is free")
end)

test("HasPending reports a slot queued or in flight", function()
    local Reader, P = Fresh()
    Reader.Start(NONCE)
    assertEqual(Reader.HasPending(), false, "idle")
    WriteNoChange(Reader, P, 1)
    Reader.Expect(1)
    assertEqual(Reader.HasPending(), true, "queued")
    Reader.PollOnce()
    assertEqual(Reader.HasPending(), true, "in flight, waiting for READ_DELAY")
    Drain(Reader)
    assertEqual(Reader.HasPending(), false, "done")
end)

test("FlushQueue drops queued and in-flight slots but they stay spent", function()
    local Reader, P, opened = Fresh()
    Reader.Start(NONCE)
    WriteNoChange(Reader, P, 1)
    WriteNoChange(Reader, P, 2)
    Reader.Expect(1)
    Reader.Expect(2)
    Reader.PollOnce()
    Reader.FlushQueue()
    assertEqual(Reader.HasPending(), false, "nothing pending")
    Drain(Reader)
    assertEqual(#opened, 0, "neither was opened")
    assertEqual(Reader.Expect(1), false, "slot 1 stays spent")
    assertEqual(Reader.Expect(2), false, "slot 2 stays spent")
end)

test("Stop halts reading", function()
    local Reader, P, opened = Fresh()
    Reader.Start(NONCE)
    WriteNoChange(Reader, P, 1)
    Reader.Expect(1)
    Reader.Stop()
    Drain(Reader)
    assertEqual(#opened, 0, "nothing opened")
end)

-- Chunk k of a message lives in slot first+k, as the companion writer places it.
local function ChunkedRun(count, first)
    local Reader, P, opened = Fresh()
    Reader.Start(NONCE)
    for k = 0, count - 1 do
        WriteFrame(Reader, P, first + k, BuildFrame(P, { k, k + 1 }, k, count))
    end
    local answers = {}
    Reader.SetOnAnswer(function(slot) answers[#answers + 1] = slot end)
    Reader.Expect(first) -- the only Expect
    local frames = Drain(Reader, 3)
    return frames, opened, Reader, answers
end

test("a two-chunk message delivers both frames from a single Expect", function()
    local frames, _, _, answers = ChunkedRun(2, 5)
    assertEqual(#frames, 2, "both chunks delivered")
    assertEqual(frames[1].index, 0, "first is chunk 0")
    assertEqual(frames[2].index, 1, "second is chunk 1")
    assertEqual(answers[1], 5, "first answer slot")
    assertEqual(answers[2], 6, "second answer slot")
end)

test("a three-chunk message delivers all three frames in order", function()
    local frames = ChunkedRun(3, 9)
    assertEqual(#frames, 3, "all chunks delivered")
    for i = 1, 3 do assertEqual(frames[i].index, i - 1, "chunk order " .. i) end
end)

test("the slot a chunk advances to is claimed, not re-expectable", function()
    local _, _, Reader = ChunkedRun(2, 5)
    assertEqual(Reader.Expect(6), false, "chunk 1's slot was claimed by the reader")
    assertEqual(Reader.Expect(7), true, "the one past the message is free")
end)

test("the final chunk does not open another slot", function()
    local _, opened, Reader = ChunkedRun(2, 5)
    assertEqual(CountOf(opened, Reader.SlotPath(7)), 0, "slot 7 untouched")
    assertEqual(#opened, 2, "two opens for two chunks")
    local _, opened1, Reader1 = ChunkedRun(1, 5)
    assertEqual(CountOf(opened1, Reader1.SlotPath(6)), 0, "single chunk did not open slot 6")
end)

test("ReadSession returns the companion's token, ahead of any queued slot", function()
    local Reader, P, opened = Fresh()
    Reader.Start(NONCE)
    WowStub.SetFontData(Reader.SessionPath(), SlotBody(P, P.SLOT_KIND_SESSION, 0, "deadbeef"))
    WriteNoChange(Reader, P, 1)
    Reader.Expect(1)
    local token, called = nil, 0
    Reader.ReadSession(function(t) token, called = t, called + 1 end)
    Reader.PollOnce()
    assertEqual(called, 1, "resolved on the first poll")
    assertEqual(token, 0xdeadbeef, "the token")
    assertEqual(opened[1], Reader.SessionPath(), "the sentinel was opened first")
    assertEqual(Reader.Stats().generations, 0, "the sentinel is not a slot")
end)

test("ReadSession gives nil when there is no sentinel, at once", function()
    local Reader = Fresh()
    Reader.Start(NONCE)
    local token, called = "unset", 0
    Reader.ReadSession(function(t) token, called = t, called + 1 end)
    Reader.PollOnce()
    assertEqual(called, 1, "resolved on the first poll")
    assertEqual(token, nil, "no token")
end)

test("ReadSession gives nil for an empty sentinel after LOAD_TIMEOUT", function()
    local Reader = Fresh()
    Reader.Start(NONCE)
    WowStub.SetFontFile(Reader.SessionPath(), true)
    local token, called = "unset", 0
    Reader.ReadSession(function(t) token, called = t, called + 1 end)
    Drain(Reader, Reader.LOAD_TIMEOUT - 0.1)
    assertEqual(called, 0, "still waiting")
    Drain(Reader, 0.3)
    assertEqual(called, 1, "resolved")
    assertEqual(token, nil, "no token")
    assertEqual(Reader.HasPending(), false, "a sentinel read is not a pending slot")
end)

test("a sentinel read survives FlushQueue", function()
    local Reader, P = Fresh()
    Reader.Start(NONCE)
    WowStub.SetFontData(Reader.SessionPath(), SlotBody(P, P.SLOT_KIND_SESSION, 0, "00000007"))
    local token
    Reader.ReadSession(function(t) token = t end)
    Reader.FlushQueue()
    Reader.PollOnce()
    assertEqual(token, 7, "still delivered")
end)

test("nonces are fixed-width hex and two draws differ", function()
    local Reader = Fresh()
    local a, b = Reader.NewNonce(), Reader.NewNonce()
    assertEqual(#a, 8, "width")
    assertEqual(a:match("^[0-9a-f]+$") ~= nil, true, "lowercase hex")
    assertEqual(a ~= b, true, "two draws differ")
    assertEqual(Reader.FormatNonce(0), "00000000", "zero pads")
    assertEqual(Reader.FormatNonce(4294967295), "ffffffff", "max")
end)

test("a drawn nonce differs after the clock moves", function()
    local Reader = Fresh()
    local a = Reader.NewNonce()
    WowStub.AdvanceTime(1)
    assertEqual(a ~= Reader.NewNonce(), true, "differs")
end)

test("an answer carries the time its request was shown", function()
    local Reader, P = Fresh()
    Reader.Start(NONCE)
    WowStub.SetTime(50)
    local answers = {}
    Reader.SetOnAnswer(function(slot, frame, askedAt) answers[#answers + 1] = { slot, frame, askedAt } end)
    Reader.Expect(1) -- shown at 50
    WriteFrame(Reader, P, 1, BuildFrame(P, { 1 }))
    WowStub.SetTime(50.3)
    Reader.Expect(2) -- a second request, shown later
    WriteNoChange(Reader, P, 2)
    Drain(Reader, 2)
    assertEqual(#answers, 2, "two answers")
    assertEqual(answers[1][3], 50, "the frame answer says when its request was shown")
    assertEqual(answers[2][3], 50.3, "so does a no-change answer")
end)

test("every chunk of a message is answered with its own claim time", function()
    local Reader, P = Fresh()
    Reader.Start(NONCE)
    WowStub.SetTime(10)
    local answers = {}
    Reader.SetOnAnswer(function(slot, _, askedAt) answers[#answers + 1] = { slot, askedAt } end)
    Reader.Expect(1)
    WriteFrame(Reader, P, 1, BuildFrame(P, { 1 }, 0, 2))
    WriteFrame(Reader, P, 2, BuildFrame(P, { 2 }, 1, 2))
    Drain(Reader, 2)
    assertEqual(#answers, 2, "two chunks")
    assertEqual(answers[1][2], 10, "the first chunk: when its request was shown")
    assert(answers[2][2] > 10, "a follow-on chunk is claimed by the reader, later")
end)

-- ---- The time budget of a poll ----------------------------------------------------

-- Wraps the probe so every frame byte read (not the prefix) costs `perByte`
-- milliseconds on a fake clock, and counts the frame bytes read since `Mark`.
-- Returns the clock's control table.
local function Metered(ns, Reader, P, perByte)
    local state = { t = 1000, polled = 0 }
    local real = ns.Link.Probe.ReadByte
    ns.Link.Probe.ReadByte = function(i)
        if i >= P.SLOT_PREFIX_BYTES then
            state.t = state.t + perByte
            state.polled = state.polled + 1
        end
        return real(i)
    end
    Reader.SetClock(function() return state.t end)
    return state
end

-- Polls until a frame arrives (or `limit` polls); returns the frame bytes read by
-- each poll that read any.
local function PollCounts(Reader, state, limit)
    local counts = {}
    for _ = 1, limit or 60 do
        state.polled = 0
        local frame = Reader.PollOnce()
        if state.polled > 0 then counts[#counts + 1] = state.polled end
        if frame then return counts, frame end
        WowStub.AdvanceTime(0.01)
    end
    return counts
end

local function PayloadFrame(P, n)
    local payload = {}
    for i = 1, n do payload[i] = i % 256 end
    return BuildFrame(P, payload)
end

test("a poll reads bytes until the budget is spent", function()
    local Reader, P, _, ns = Fresh()
    Reader.Start(NONCE)
    local state = Metered(ns, Reader, P, 0.0625)
    WriteFrame(Reader, P, 1, PayloadFrame(P, 192)) -- 200 bytes
    Reader.Expect(1)
    WowStub.AdvanceTime(Reader.READ_DELAY)
    local counts, frame = PollCounts(Reader, state)
    assertEqual(frame ~= nil, true, "delivered")
    assertEqual(#counts, 13, "ceil(200 / 16) polls")
    for i = 1, 12 do assertEqual(counts[i], 16, "poll " .. i .. " reads 16") end
    assertEqual(counts[13], 8, "the last poll reads the rest")
end)

test("a poll never reads more than the hard cap", function()
    local Reader, P, _, ns = Fresh()
    Reader.Start(NONCE)
    local state = Metered(ns, Reader, P, 0) -- the clock stands still
    WriteFrame(Reader, P, 1, PayloadFrame(P, 255))
    Reader.Expect(1)
    WowStub.AdvanceTime(Reader.READ_DELAY)
    local counts, frame = PollCounts(Reader, state)
    assertEqual(frame ~= nil, true, "delivered")
    for _, n in ipairs(counts) do
        assertEqual(n <= Reader.MAX_BYTES_HARD, true, "at most the hard cap (read " .. n .. ")")
    end
    assertEqual(#counts, 1, "a frame fits in one poll when the clock never runs out")
end)

test("without a clock a poll reads at most 128 bytes", function()
    for _, install in ipairs({
        function(Reader) Reader.SetClock(function() return nil end) end,
        function(Reader) Reader.SetClock(nil) end, -- the stub has no debugprofilestop
    }) do
        local Reader, P, _, ns = Fresh()
        Reader.Start(NONCE)
        local state = Metered(ns, Reader, P, 0.0625)
        install(Reader)
        WriteFrame(Reader, P, 1, PayloadFrame(P, 255))
        Reader.Expect(1)
        WowStub.AdvanceTime(Reader.READ_DELAY)
        local counts, frame = PollCounts(Reader, state)
        assertEqual(frame ~= nil, true, "delivered")
        assertEqual(#counts, 3, "a 263-byte frame takes three polls")
        for _, n in ipairs(counts) do assertEqual(n <= 128, true, "at most 128 (read " .. n .. ")") end
    end
end)

test("a clock that goes backwards or answers with a non-number ends the poll instead of reading on", function()
    local Reader, P, _, ns = Fresh()
    Reader.Start(NONCE)
    local state = Metered(ns, Reader, P, -0.001)
    WriteFrame(Reader, P, 1, PayloadFrame(P, 255))
    Reader.Expect(1)
    WowStub.AdvanceTime(Reader.READ_DELAY)
    local counts, frame = PollCounts(Reader, state, 100)
    assertEqual(frame ~= nil, true, "still delivered")
    for _, n in ipairs(counts) do
        assertEqual(n >= 1 and n <= 8, true, "a backwards clock reads a stride (read " .. n .. ")")
    end

    Reader, P, _, ns = Fresh()
    Reader.Start(NONCE)
    state = Metered(ns, Reader, P, 0)
    Reader.SetClock(function() return state.polled == 0 and 1000 or "later" end)
    WriteFrame(Reader, P, 1, PayloadFrame(P, 255))
    Reader.Expect(1)
    WowStub.AdvanceTime(Reader.READ_DELAY)
    counts, frame = PollCounts(Reader, state, 100)
    assertEqual(frame ~= nil, true, "delivered with a clock that answers a string")
    for _, n in ipairs(counts) do
        assertEqual(n >= 1 and n <= 8, true, "a bad clock reads a stride (read " .. n .. ")")
    end
end)

test("a poll spent on the header and a short slot still reads at least one byte", function()
    local Reader, P, _, ns = Fresh()
    Reader.Start(NONCE)
    local state = Metered(ns, Reader, P, 0)
    local real = ns.Link.Probe.ReadByte
    ns.Link.Probe.ReadByte = function(i) -- the prefix alone costs far more than the budget
        if i < P.SLOT_PREFIX_BYTES then state.t = state.t + 10 end
        return real(i)
    end
    WriteFrame(Reader, P, 1, BuildFrame(P, { 1 }))
    Reader.Expect(1)
    WowStub.AdvanceTime(Reader.READ_DELAY)
    local counts, frame = PollCounts(Reader, state)
    assertEqual(frame ~= nil, true, "delivered, not stalled")
    for _, n in ipairs(counts) do assertEqual(n >= 1, true, "never a poll that reads nothing") end
end)

test("a multi-chunk answer is read in order whatever the budget", function()
    for _, perByte in ipairs({ 100, 0 }) do -- the slowest the stride allows, and never limited
        local Reader, P, _, ns = Fresh()
        Reader.Start(NONCE)
        local state = Metered(ns, Reader, P, perByte)
        for k = 0, 2 do
            WriteFrame(Reader, P, 5 + k, BuildFrame(P, { k, k + 1, 7, 8, 9, 10, 11, 12, 13 }, k, 3))
        end
        Reader.Expect(5)
        WowStub.AdvanceTime(Reader.READ_DELAY)
        local frames = {}
        for _ = 1, 200 do
            state.polled = 0
            local frame = Reader.PollOnce()
            if frame then frames[#frames + 1] = frame end
            WowStub.AdvanceTime(0.01)
        end
        assertEqual(#frames, 3, "all chunks (per byte " .. perByte .. ")")
        for i = 1, 3 do assertEqual(frames[i].index, i - 1, "in order") end
    end
end)

test("Stats reports the largest measured poll, 0 without a clock", function()
    local Reader, P, _, ns = Fresh()
    Reader.Start(NONCE)
    local state = Metered(ns, Reader, P, 0.0625)
    WriteFrame(Reader, P, 1, PayloadFrame(P, 192))
    Reader.Expect(1)
    WowStub.AdvanceTime(Reader.READ_DELAY)
    PollCounts(Reader, state)
    assertEqual(Reader.Stats().maxPollMs > 0, true, "a poll was measured")
    Reader.SetClock(function() return nil end)
    assertEqual(type(Reader.Stats().maxPollMs), "number", "a number")
end)

test("a slot asked for with the short delay is opened 0.2 s after it was shown", function()
    local Reader, P, opened = Fresh()
    Reader.Start(NONCE)
    assertEqual(Reader.SHORT_READ_DELAY, 0.2, "the short delay")
    WriteFrame(Reader, P, 1, BuildFrame(P, { 1 }))
    Reader.Expect(1, Reader.SHORT_READ_DELAY)
    Drain(Reader, 0.15)
    assertEqual(#opened, 0, "nothing opened inside the short delay")
    local frames = Drain(Reader, 0.15)
    assertEqual(#opened, 1, "opened after it")
    assertEqual(#frames, 1, "and read")
end)

test("Expect with one argument still waits READ_DELAY", function()
    local Reader, P, opened = Fresh()
    Reader.Start(NONCE)
    WriteFrame(Reader, P, 1, BuildFrame(P, { 1 }))
    Reader.Expect(1)
    Drain(Reader, 0.4)
    assertEqual(#opened, 0, "not opened at 0.4 s")
    Drain(Reader, 0.2)
    assertEqual(#opened, 1, "opened by 0.6 s")
end)

test("an abandoned short read calls the lost handler once, an abandoned long read never", function()
    local Reader = Fresh()
    Reader.Start(NONCE)
    local lost = {}
    Reader.SetOnLost(function(slot) lost[#lost + 1] = slot end)
    Reader.Expect(1)
    Drain(Reader, 2)
    assertEqual(Reader.Stats().abandoned, 1, "the long read was abandoned")
    assertEqual(#lost, 0, "and is not reported")
    Reader.Expect(2, Reader.SHORT_READ_DELAY)
    Drain(Reader, 2)
    assertEqual(Reader.Stats().abandoned, 2, "the short read was abandoned")
    assertEqual(#lost, 1, "reported once")
    assertEqual(lost[1], 2, "with its slot")
end)

test("a short read that is answered does not call the lost handler", function()
    local Reader, P = Fresh()
    Reader.Start(NONCE)
    local lost = 0
    Reader.SetOnLost(function() lost = lost + 1 end)
    WriteFrame(Reader, P, 1, BuildFrame(P, { 1 }))
    Reader.Expect(1, Reader.SHORT_READ_DELAY)
    Drain(Reader, 2)
    assertEqual(lost, 0, "no loss")
end)
