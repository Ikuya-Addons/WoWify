-- tests/protocol_spec.lua -- spec for addon/WoWify/Link/Protocol.lua. Reads
-- the SAME companion/internal/protocol/testdata/golden.json the Go suite
-- reads, so the two sides cannot drift apart while both stay green.

-- Minimal JSON reader: objects, arrays, strings (no escapes beyond \" and
-- \), numbers, true/false/null. Enough for golden.json and nothing more.
local function ParseJSON(text)
    local pos = 1
    local function skip() pos = text:find("%S", pos) or #text + 1 end
    local value
    local function str()
        local out = {}
        pos = pos + 1
        while true do
            local c = text:sub(pos, pos)
            if c == '"' then pos = pos + 1 return table.concat(out) end
            if c == "\\" then pos = pos + 1 c = text:sub(pos, pos) end
            if c == "" then error("unterminated string") end
            out[#out + 1] = c
            pos = pos + 1
        end
    end
    function value()
        skip()
        local c = text:sub(pos, pos)
        if c == "{" then
            local t = {}
            pos = pos + 1
            skip()
            if text:sub(pos, pos) == "}" then pos = pos + 1 return t end
            while true do
                skip()
                local k = str()
                skip()
                assert(text:sub(pos, pos) == ":", "expected ':' at " .. pos)
                pos = pos + 1
                t[k] = value()
                skip()
                local d = text:sub(pos, pos)
                pos = pos + 1
                if d == "}" then return t end
                assert(d == ",", "expected ',' at " .. pos)
            end
        elseif c == "[" then
            local t = {}
            pos = pos + 1
            skip()
            if text:sub(pos, pos) == "]" then pos = pos + 1 return t end
            while true do
                t[#t + 1] = value()
                skip()
                local d = text:sub(pos, pos)
                pos = pos + 1
                if d == "]" then return t end
                assert(d == ",", "expected ',' at " .. pos)
            end
        elseif c == '"' then
            return str()
        end
        local lit = text:match("^[%w%.%-+]+", pos)
        assert(lit, "bad JSON at " .. pos)
        pos = pos + #lit
        if lit == "true" then return true elseif lit == "false" then return false
        elseif lit == "null" then return nil end
        return assert(tonumber(lit), "bad literal " .. lit)
    end
    return value()
end

local function ReadFile(path)
    local f = assert(io.open(path, "rb"))
    local s = f:read("*a")
    f:close()
    return s
end

local function HexToBytes(hex)
    local t = {}
    for i = 1, #hex, 2 do t[#t + 1] = tonumber(hex:sub(i, i + 1), 16) end
    return t
end

local function BytesToHex(bytes)
    local t = {}
    for i = 1, #bytes do t[i] = ("%02x"):format(bytes[i]) end
    return table.concat(t)
end

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local golden = ParseJSON(ReadFile(
    WOWIFY_REPO_ROOT .. "/../companion/internal/protocol/testdata/golden.json"))

local function FreshProtocol()
    local ns = {}
    local chunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Link/Protocol.lua"))
    chunk("WoWify", ns)
    return ns.Link.Protocol
end

test("golden: CRC8 check value and constants agree with the file", function()
    local P = FreshProtocol()
    local c = golden.constants
    assertEqual(P.CRC8({ 49, 50, 51, 52, 53, 54, 55, 56, 57 }), c.crc8_123456789, "crc8 check")
    assertEqual(c.crc8_123456789, 0xF4, "check value is the standard one")
    assertEqual(P.BITS_PER_GENERATION, c.bitsPerGeneration, "bits per generation")
    assertEqual(P.FRAME_BYTES, c.frameBytes, "frame bytes")
    assertEqual(P.MAX_CHUNK_PAYLOAD, c.chunkPayloadBytes, "chunk payload bytes")
    assertEqual(P.HEADER_BYTES, c.headerBytes, "header bytes")
    assertEqual(P.HEADER_BITS, c.headerBits, "header bits")
    assertEqual(P.HEADER_BITS, 56, "header bits literal")
    assertEqual(BytesToHex({ P.MAGIC0, P.MAGIC1 }), c.magic, "magic")
end)

test("golden: at least six frame cases", function()
    assert(#golden.frames >= 6, "too few frame cases")
end)

for _, case in ipairs(golden.frames) do
    test("golden frames: " .. case.name, function()
        local P = FreshProtocol()
        local payload = {}
        for i, hex in ipairs(case.frames) do
            local f, err = P.DecodeFrame(HexToBytes(hex))
            assert(f, "frame " .. i .. " rejected: " .. tostring(err))
            assertEqual(f.msgType, case.msgType, "msgType")
            assertEqual(f.seq, case.seq, "seq")
            assertEqual(f.index, i - 1, "chunk index")
            assertEqual(f.count, #case.frames, "chunk count")
            assertEqual(f.length, #f.payload, "length matches payload")
            local hb = HexToBytes(hex)
            local mt, seq, idx, cnt, len = P.DecodeHeader(hb)
            assertEqual(mt, case.msgType, "header msgType")
            assertEqual(seq, case.seq, "header seq")
            assertEqual(idx, i - 1, "header index")
            assertEqual(cnt, #case.frames, "header count")
            assertEqual(len, #f.payload, "header length")
            for _, b in ipairs(f.payload) do payload[#payload + 1] = b end
        end
        assertEqual(BytesToHex(payload), case.payload, "reassembled payload")
    end)
end

test("golden rejects: every listed frame fails to decode, for the stated reason", function()
    local P = FreshProtocol()
    assert(#golden.rejects >= 9, "too few reject cases")
    for _, case in ipairs(golden.rejects) do
        assert(case.reason and case.reason ~= "", case.name .. " has no reason")
        local rejected = false
        for _, hex in ipairs(case.frames) do
            local f, err = P.DecodeFrame(HexToBytes(hex))
            if not f then
                rejected = true
                assert(tostring(err):find(case.reason, 1, true),
                    case.name .. ": reason '" .. tostring(err) .. "' does not name '" .. case.reason .. "'")
            end
        end
        assert(rejected, case.name .. " was accepted")
    end
end)

test("DecodeHeader needs a full header and sane chunk numbers", function()
    local P = FreshProtocol()
    assert(not P.DecodeHeader({ 0x57, 0x46, 1, 0, 0, 1 }), "6 bytes is short")
    assert(not P.DecodeHeader({ 0, 0x46, 1, 0, 0, 1, 0 }), "bad magic")
    assert(not P.DecodeHeader({ 0x57, 0x46, 1, 0, 1, 1, 0 }), "index >= count")
    assert(not P.DecodeHeader({ 0x57, 0x46, 1, 0, 0, 0, 0 }), "count 0")
    local _, _, _, _, len = P.DecodeHeader({ 0x57, 0x46, 1, 0, 0, 1, 200 })
    assertEqual(len, 200, "length is reported unverified")
end)

test("DecodeFrame rejects bad magic, bad crc, bad length, bad index", function()
    local P = FreshProtocol()
    local good = HexToBytes(golden.frames[2].frames[1])
    assert(P.DecodeFrame(good), "control frame must decode")

    local function mutated(i, v)
        local t = {}
        for k, b in ipairs(good) do t[k] = b end
        t[i] = v
        return t
    end
    assert(not P.DecodeFrame(mutated(1, 0)), "bad magic")
    assert(not P.DecodeFrame(mutated(#good, (good[#good] + 1) % 256)), "bad crc")
    assert(not P.DecodeFrame({ 0x57, 0x46, 1, 0, 0, 1, 0 }), "too short")
    assert(not P.DecodeFrame(mutated(7, 2)), "length disagrees with frame size")
    assert(not P.DecodeFrame({}), "empty")
    local long = {}
    for k = 1, P.FRAME_BYTES + 1 do long[k] = good[1] end
    assert(not P.DecodeFrame(long), "too long")
    assert(not P.DecodeFrame(nil), "nil")
end)

test("golden strip section is self-consistent (consumed by later tasks)", function()
    assert(#golden.strip >= 4, "too few strip cases")
    for _, case in ipairs(golden.strip) do
        local bytes = HexToBytes(case.bytes)
        assertEqual(#bytes, 3 * #case.cells, case.name .. " length")
        for i, cell in ipairs(case.cells) do
            for ch = 1, 3 do
                assertEqual(bytes[3 * (i - 1) + ch], cell[ch], case.name .. " cell " .. i)
            end
        end
    end
end)

test("golden: nonce rendering agrees with the file", function()
    local ns = { Link = {} }
    local chunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Link/Reader.lua"))
    chunk("WoWify", ns)
    assert(#golden.nonces >= 4, "too few nonce cases")
    for _, c in ipairs(golden.nonces) do
        assertEqual(ns.Link.Reader.FormatNonce(c.value), c.hex, "nonce " .. c.value)
    end
end)

-- The production payload format was pinned by two independently
-- hand-copied byte literals, one in state_test.go and one in session_spec.lua,
-- so a coordinated edit to one language plus its own literal left the other
-- side green and silently drifted. This is the shared vector both sides read:
-- golden.json's "state" section, decoded here by the real Ingest.Apply.
--
-- The JSON reader above walks the text a BYTE at a time, so the vector's
-- multi-byte UTF-8 title survives it unchanged -- which is also exactly how
-- the addon handles it (Lua 5.1 strings are bytes; Ingest only validates the
-- UTF-8, it never decodes it).
local function FreshIngest()
    WowStub.Reset()
    WowStub.SetTime(4242.5)
    local ns = { Link = {} }
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/State.lua"))("WoWify", ns)
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Link/Ingest.lua"))("WoWify", ns)
    return ns
end

test("golden state: the shared MsgState body applies field for field", function()
    local ns = FreshIngest()
    local v = golden.state
    assert(v and v.bytes and v.fields, "golden.json has no usable 'state' section")
    local f = v.fields

    -- album is the empty string in the vector, which CLEARS the field: put
    -- something there first, so the assertion proves it was cleared rather
    -- than never set.
    ns.State.Set({ album = "Something Else" })

    local ok, reason = ns.Link.Ingest.Apply(v.bytes)
    assertEqual(ok, true, "applies: " .. tostring(reason))

    local s = ns.State.Get()
    assertEqual(s.playing, f.playing, "playing")
    assertEqual(s.title, f.title, "title (multi-byte UTF-8, byte for byte)")
    assertEqual(#s.title, 14, "title byte length, as the vector's u16 says")
    assertEqual(s.artist, f.artist, "artist")
    assertEqual(s.album, nil, "the empty string arrived as State.CLEAR and cleared the field")
    assertEqual(s.duration, f.durationMs / 1000, "duration, ms -> seconds")
    assertEqual(s.position, f.positionMs / 1000, "position, ms -> seconds")
    assertEqual(s.shuffle, f.shuffle, "shuffle")
    assertEqual(s.repeatMode, "all", "repeat 1 is 'all'")
    assertEqual(s.liked, f.liked, "liked")
    assertEqual(s.volume, f.volume / 100, "volume, percent -> 0..1")
    assertEqual(s.canSeek, f.canSeek, "canSeek")
    assertEqual(s.canNext, f.canNext, "canNext")
    assertEqual(s.canPrev, f.canPrev, "canPrev")
    assertEqual(s.canLike, f.canLike, "canLike")
    assertEqual(s.artSlot, f.artSlot, "artSlot")
    assertEqual(s.artSlot, 7, "artSlot is 7 in the vector")
    assertEqual(s.source, f.source, "source")
    assertEqual(s.canShuffle, f.canShuffle, "canShuffle")
    assertEqual(s.canRepeat, f.canRepeat, "canRepeat")
    assertEqual(s.canShuffle, true, "canShuffle is true in the vector")
    assertEqual(s.canRepeat, true, "canRepeat is true in the vector")
    assertEqual(s.queueRev, f.queueRev, "queueRev")
    assertEqual(s.queueRev, 5, "queueRev is 5 in the vector")
    assertEqual(s.connected, true, "a received message implies connected")
    -- Timing model: the stamp is ours, taken on
    -- receipt, never a timestamp from the payload -- WoW's clock runs ~15 s
    -- from the machine's.
    assertEqual(s.positionAt, GetTime(), "positionAt stamped from GetTime() on receipt")
end)

test("golden state: the title's bytes are the vector's own bytes", function()
    -- Independent of the JSON string reader: the title is read out of the
    -- byte array (tag 0x02, u16 length) rather than out of "fields".
    local ns = FreshIngest()
    local bytes = golden.state.bytes
    assertEqual(bytes[1], 1, "version 1")
    assertEqual(bytes[2], 0x01, "playing is the first tag")
    assertEqual(bytes[4], 0x02, "then title")
    local length = bytes[5] * 256 + bytes[6]
    assertEqual(length, 14, "title is 14 bytes")
    local chars = {}
    for i = 1, length do chars[i] = string.char(bytes[6 + i]) end
    local expected = table.concat(chars)
    assert(ns.Link.Ingest.Apply(bytes), "applies")
    assertEqual(ns.State.Get().title, expected, "title is those exact bytes")
    assertEqual(golden.state.fields.title, expected, "and the JSON field agrees with them")
end)

test("golden state: the vector exercises every tag exactly once, in tag order", function()
    local ns = FreshIngest()
    local bytes = golden.state.bytes
    -- Walking the body with Ingest's own grammar: version, then tag/value
    -- pairs. A tag out of order, missing or repeated would mean the vector no
    -- longer covers what its _doc claims.
    local seen, i, last = {}, 2, 0
    while i <= #bytes do
        local tag = bytes[i]
        assertEqual(seen[tag], nil, "tag " .. tag .. " appears twice")
        assertEqual(tag > last, true, "tags are in order, " .. tag .. " after " .. last)
        seen[tag], last = true, tag
        i = i + 1
        if tag == 0x02 or tag == 0x03 or tag == 0x04 or tag == 0x10 then
            i = i + 2 + bytes[i] * 256 + bytes[i + 1]
        elseif tag == 0x05 or tag == 0x06 then
            i = i + 4
        else
            i = i + 1
        end
    end
    assertEqual(i, #bytes + 1, "the body ends exactly on a value boundary")
    local n = 0
    for _ in pairs(seen) do n = n + 1 end
    assertEqual(n, 19, "every tag the companion writes")
    assertEqual(seen[0x0F], true, "artSlot present")
    assertEqual(seen[0x11], true, "canShuffle present")
    assertEqual(seen[0x12], true, "canRepeat present")
    assertEqual(seen[0x13], true, "queueRev present")
    assert(ns.Link.Ingest.Apply(bytes), "and the whole thing is accepted")
end)

test("golden commands: constants and EncodeCommand agree with the file", function()
    local P = FreshProtocol()
    assertEqual(P.CMD_PLAY, 1, "play")
    assertEqual(P.CMD_PAUSE, 2, "pause")
    assertEqual(P.CMD_NEXT, 3, "next")
    assertEqual(P.CMD_PREV, 4, "prev")
    assertEqual(P.CMD_SEEK, 5, "seek")
    assertEqual(P.CMD_SHUFFLE, 6, "shuffle")
    assertEqual(P.CMD_REPEAT, 7, "repeat")
    assertEqual(P.CMD_LIKE, 8, "like")
    assertEqual(P.MSG_QUEUE_REQUEST, 5, "queue request")
    assertEqual(P.MSG_QUEUE, 6, "queue")
    assertEqual(P.MSG_LIST_REQUEST, 7, "list request")
    assertEqual(P.MSG_LIST, 8, "list")
    assertEqual(P.CMD_PLAY_LIST, 9, "play list")
    assert(#golden.commands >= 8, "too few command cases")
    for _, c in ipairs(golden.commands) do
        assertEqual(BytesToHex(P.EncodeCommand(c.id, c.arg)), c.hex, c.name)
    end
    assert(#golden.commandRejects >= 7, "too few reject cases")
end)

-- The slot channel.
-- golden.json's "slots" section is read by slot_test.go on the other side.

test("golden slots: constants agree with the file", function()
    local P = FreshProtocol()
    local c = golden.slots.constants
    assertEqual(P.POOL_SIZE, c.poolSize, "pool size")
    assertEqual(P.SLOT_PREFIX_BYTES, c.prefixBytes, "prefix bytes")
    assertEqual(P.SLOT_KIND_FRAME, c.kindFrame, "kind frame")
    assertEqual(P.SLOT_KIND_NO_CHANGE, c.kindNoChange, "kind no-change")
    assertEqual(P.SLOT_KIND_SESSION, c.kindSession, "kind session")
end)

test("golden slots: file names agree with the file", function()
    local ns = { Link = {} }
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Link/Reader.lua"))("WoWify", ns)
    local R = ns.Link.Reader
    assert(#golden.slots.names >= 3, "too few name cases")
    for _, c in ipairs(golden.slots.names) do
        assertEqual(R.SlotPath(c.slot):match("[^\\]+$"), c.name, "slot " .. c.slot)
    end
    assertEqual(R.SessionPath():match("[^\\]+$"), golden.slots.constants.sessionFile, "sentinel name")
end)

test("golden slots: every body's prefix decodes to its kind, slot and nonce", function()
    local P = FreshProtocol()
    assert(#golden.slots.bodies >= 4, "too few body cases")
    for _, c in ipairs(golden.slots.bodies) do
        local body = HexToBytes(c.body)
        local kind, slot, nonce = P.DecodeSlotPrefix(body)
        assertEqual(kind, c.kind, c.name .. ": kind")
        assertEqual(slot, c.slot, c.name .. ": slot")
        assertEqual(nonce, tonumber(c.nonce, 16), c.name .. ": nonce")
        -- What follows the prefix is the frame, byte for byte.
        local rest = {}
        for i = P.SLOT_PREFIX_BYTES + 1, #body do rest[#rest + 1] = body[i] end
        assertEqual(BytesToHex(rest), c.frame, c.name .. ": frame")
        if c.frame ~= "" then
            assert(P.DecodeFrame(rest), c.name .. ": the frame decodes")
        end
    end
end)

test("DecodeSlotPrefix rejects a short prefix and any single corrupted byte", function()
    local P = FreshProtocol()
    local good = HexToBytes(golden.slots.bodies[1].body)
    local kind, reason = P.DecodeSlotPrefix({ 1, 2, 3 })
    assertEqual(kind, nil, "short")
    assertEqual(reason, "short prefix", "short reason")
    assertEqual(P.DecodeSlotPrefix(nil), nil, "not a table")
    for i = 1, P.SLOT_PREFIX_BYTES do
        local bad = {}
        for j = 1, #good do bad[j] = good[j] end
        bad[i] = (bad[i] + 1) % 256
        local k, why = P.DecodeSlotPrefix(bad)
        assertEqual(k, nil, "corrupt byte " .. i)
        assertEqual(why, "bad crc", "reason for byte " .. i)
    end
end)

-- The meter in Link/Probe.lua reads a byte as (width - low) * 255 / span at
-- the font size below; these are the numbers that make that an integer.
test("golden slots: advances put each byte a whole pixel apart at the read size", function()
    local c = golden.slots.constants
    local pxPerUnit = c.fontSize / c.unitsPerEm
    for _, a in ipairs(golden.slots.advances) do
        assertEqual(a.units, (c.advanceBase + a.byte) * c.advanceScale, "advance of byte " .. a.byte)
        local px = a.units * pxPerUnit
        assertEqual(px, math.floor(px), "byte " .. a.byte .. " is a whole pixel count")
        assertEqual(px - c.advanceBase * c.advanceScale * pxPerUnit, a.byte, "one pixel per value")
    end
end)

test("golden slots: the meter reads with the numbers the companion builds with", function()
    local ns = { Link = {} }
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Link/Probe.lua"))("WoWify", ns)
    local Probe, c = ns.Link.Probe, golden.slots.constants
    assertEqual(Probe.FONT_SIZE, c.fontSize, "font size")
    assertEqual(Probe.DATA_BASE, c.dataBase, "first data code point")
    assertEqual(Probe.CAL_LOW, c.calibrationLow, "low calibration glyph")
    assertEqual(Probe.CAL_HIGH, c.calibrationHigh, "high calibration glyph")
    assertEqual(Probe.TRAILER, c.trailer, "trailing glyph")
end)

test("golden queue: DecodeQueue reads the shared body", function()
    local P = FreshProtocol()
    local q = golden.queue
    local rev, tracks = P.DecodeQueue(q.bytes)
    assertEqual(rev, q.rev, "rev")
    assertEqual(#tracks, #q.tracks, "track count")
    assertEqual(tracks[1].title, q.clipped[1].title, "the clipped title, ellipsis included")
    assertEqual(#tracks[1].title, 47, "clipped on a rune boundary")
    assertEqual(tracks[1].artist, q.tracks[1].artist, "artist")
    assertEqual(tracks[1].durationMs, q.tracks[1].durationMs, "duration")
    assertEqual(tracks[2].title, q.tracks[2].title, "second title")
    assertEqual(tracks[2].artist, q.tracks[2].artist, "multi-byte artist")
    assertEqual(tracks[2].durationMs, 61000, "second duration")
end)

test("DecodeQueue accepts an empty queue", function()
    local P = FreshProtocol()
    local rev, tracks = P.DecodeQueue({ 7, 0 })
    assertEqual(rev, 7, "rev")
    assertEqual(#tracks, 0, "no tracks")
end)

test("DecodeQueue rejects every truncation of the golden body", function()
    local P = FreshProtocol()
    local bytes = golden.queue.bytes
    for n = 0, #bytes - 1 do
        local cut = {}
        for i = 1, n do cut[i] = bytes[i] end
        local rev, err = P.DecodeQueue(cut)
        assertEqual(rev, nil, "length " .. n .. " rejected")
        assertEqual(type(err), "string", "length " .. n .. " has a reason")
    end
end)

test("DecodeQueue rejects trailing bytes, too many tracks and bad UTF-8", function()
    local P = FreshProtocol()
    local trailing = {}
    for i, v in ipairs(golden.queue.bytes) do trailing[i] = v end
    trailing[#trailing + 1] = 0
    assertEqual(P.DecodeQueue(trailing), nil, "trailing byte")
    assertEqual(P.DecodeQueue({ 1, 11 }), nil, "eleven tracks")
    assertEqual(P.DecodeQueue({ 1, 1, 0, 1, 0xC3, 0, 0, 0, 0, 0, 0, 0 }), nil, "invalid UTF-8 title")
    assertEqual(P.DecodeQueue("no"), nil, "not a table")
    assertEqual(P.DecodeQueue({ 1, 1, 0, 1, 256, 0, 0, 0, 0, 0, 0, 0 }), nil, "byte out of range")
end)

-- Library lists: golden.list is read by list_test.go on the other side.

local function Slice(bytes, from, to)
    local out = {}
    for i = from, to do out[#out + 1] = bytes[i] end
    return out
end

test("golden list: constants agree with the Go side", function()
    local P = FreshProtocol()
    assertEqual(P.LIST_INDEX, 0, "index")
    assertEqual(P.LIST_TRACKS, 1, "tracks")
    assertEqual(P.LIST_OK, 0, "ok")
    assertEqual(P.LIST_LOADING, 1, "loading")
    assertEqual(P.LIST_STALE, 2, "stale")
    assertEqual(P.LIST_FAILED, 3, "failed")
    assertEqual(P.LIST_NONE, 4, "none")
    assertEqual(P.ROW_RECENT, 1, "recent")
    assertEqual(P.ROW_LIKED, 2, "liked")
    assertEqual(P.ROW_PLAYLIST, 3, "playlist")
    assertEqual(P.MAX_LIST_ROWS, 40, "rows per list answer")
    assertEqual(P.ROW_ALBUM, 4, "album")
    assertEqual(P.PLAY_FROM_TOP, 65535, "from the top")
end)

test("golden list: ListRequestTail is the request's bytes after the slot", function()
    local P = FreshProtocol()
    local r = golden.list.request
    local tail = P.ListRequestTail(r.kind, r.rev, r.item, r.offset)
    assertEqual(#tail, 6, "six bytes")
    assertEqual(BytesToHex(tail), r.hex:sub(9), "tail")
    assertEqual(BytesToHex(P.ListRequestTail(0, 0, 70000, -1)), "0000" .. "ffff" .. "0000", "clamped to 16 bits")
end)

test("golden list: EncodePlayList agrees with the file", function()
    local P = FreshProtocol()
    for _, c in ipairs(golden.list.playList) do
        assertEqual(BytesToHex(P.EncodePlayList(c.rev, c.item, c.track)), c.hex, c.name)
    end
    assertEqual(BytesToHex(P.EncodePlayList(3, 258, nil)), "09030102" .. "ffff", "nil track is from the top")
end)

test("golden list: DecodeList reads the index body", function()
    local P = FreshProtocol()
    local g = golden.list.index
    local l, err = P.DecodeList(g.bytes)
    assert(l, err)
    assertEqual(l.kind, 0, "kind")
    assertEqual(l.status, 0, "status")
    assertEqual(l.rev, g.rev, "rev")
    assertEqual(l.total, g.total, "total")
    assertEqual(#l.rows, #g.clipped, "row count")
    for i, want in ipairs(g.clipped) do
        assertEqual(l.rows[i].kind, want.kind, "row " .. i .. " kind")
        assertEqual(l.rows[i].name, want.name, "row " .. i .. " name")
        assertEqual(l.rows[i].sub, want.sub, "row " .. i .. " sub")
        assertEqual(l.rows[i].count, want.count, "row " .. i .. " count")
        assertEqual(l.rows[i].art, want.art, "row " .. i .. " art")
    end
    assertEqual(#l.rows[1].name, 39, "clipped on a rune boundary under 40 bytes")
end)

test("golden list: covers constants and request agree with the Go side", function()
    local P = FreshProtocol()
    assertEqual(P.LIST_COVERS, 2, "covers kind")
    assertEqual(P.MAX_COVER_ROWS, 30, "max cover rows")
    local r = golden.list.coversRequest
    assertEqual(BytesToHex(P.ListRequestTail(r.kind, r.rev, r.item, r.offset)), r.hex:sub(9), "tail")
end)

test("golden list: DecodeList reads the covers body as an array of numbers", function()
    local P = FreshProtocol()
    local g = golden.list.covers
    local l, err = P.DecodeList(g.bytes)
    assert(l, err)
    assertEqual(l.kind, 2, "kind")
    assertEqual(l.status, 0, "status")
    assertEqual(l.rev, g.rev, "rev")
    assertEqual(l.item, 0, "item")
    assertEqual(l.offset, g.offset, "offset")
    assertEqual(l.total, g.total, "total")
    assertEqual(#l.rows, #g.covers, "row count")
    for i, want in ipairs(g.covers) do assertEqual(l.rows[i], want, "cover " .. i) end
    local capped, err2 = P.DecodeList(g.cappedBytes)
    assert(capped, err2)
    assertEqual(#capped.rows, 30, "thirty covers")
    assertEqual(capped.rows[30], 30, "last cover")
end)

test("golden song covers: request tail and DecodeList agree with the file", function()
    local P = FreshProtocol()
    local g = golden.songCovers
    assertEqual(P.LIST_SONG_COVERS, 9, "song covers kind")
    assertEqual(P.LIST_SEARCH_SONG_COVERS, 10, "search song covers kind")
    assertEqual(P.MAX_SONG_COVER_ROWS, 30, "max song cover rows")
    assertEqual(P.CELL_WHOLE, 255, "whole file cell")
    for _, r in ipairs({ g.request, g.searchRequest }) do
        assertEqual(BytesToHex(P.ListRequestTail(r.kind, r.rev, r.item, r.offset)), r.hex:sub(9), "tail")
    end
    for _, name in ipairs({ "answer", "answerNone" }) do
        local a = g[name]
        local l, err = P.DecodeList(a.bytes)
        assert(l, err)
        assertEqual(l.kind, a.kind, name .. " kind")
        assertEqual(l.status, 0, name .. " status")
        assertEqual(l.rev, a.rev, name .. " rev")
        assertEqual(l.item, a.item, name .. " item")
        assertEqual(l.offset, a.offset, name .. " offset")
        assertEqual(l.total, a.total, name .. " total")
        assertEqual(#l.rows, #a.rows, name .. " row count")
        for i, want in ipairs(a.rows) do
            assertEqual(l.rows[i].file, want[1], name .. " file " .. i)
            assertEqual(l.rows[i].cell, want[2], name .. " cell " .. i)
        end
    end
    local stale, err = P.DecodeList(g.answerStale.bytes)
    assert(stale, err)
    assertEqual(stale.status, 2, "stale status")
    assertEqual(#stale.rows, 0, "stale has no rows")
    local search = {}
    for i, b in ipairs(g.answer.bytes) do search[i] = b end
    search[1] = 10
    local s, err2 = P.DecodeList(search)
    assert(s, err2)
    assertEqual(s.kind, 10, "search kind")
    assertEqual(s.rows[3].cell, 255, "whole file cell is kept")
end)

test("golden song covers: bad bodies return nil with the reason", function()
    local P = FreshProtocol()
    local g = golden.songCovers
    local l, err = P.DecodeList(g.tooMany.bytes)
    assertEqual(l, nil, "thirty-one rows")
    assertEqual(err, "too many rows", "thirty-one rows reason")
    for _, c in ipairs(g.rejects) do
        local r, why = P.DecodeList(c.bytes)
        assertEqual(r, nil, c.name)
        assertEqual(why, c.error, c.name .. " reason")
    end
    -- Every truncation of the good body is refused too.
    for n = 0, #g.answer.bytes - 1 do
        assertEqual(P.DecodeList(Slice(g.answer.bytes, 1, n)), nil, "length " .. n)
    end
end)

test("row places: the requests encode as the golden hex", function()
    local P = FreshProtocol()
    local g = golden.rowPlaces
    assert(g, "golden.json has no rowPlaces section")
    assertEqual(P.ROW_PLACES, 1, "row places flag")
    assertEqual(P.NO_ROW_ART, 2, "no row art flag")
    for _, name in ipairs({ "request", "searchRequest", "indexRequest", "searchRowsRequest" }) do
        local r = g[name]
        assertEqual(BytesToHex(P.ListRequestTail(r.kind, r.rev, r.item, r.offset)), r.hex:sub(9), name)
    end
    assertEqual(BytesToHex(P.ListRequestTail(P.LIST_COVERS, 7, P.ROW_PLACES, 40)), g.request.hex:sub(9), "covers")
    assertEqual(BytesToHex(P.ListRequestTail(P.LIST_SEARCH_COVERS, 7, P.ROW_PLACES, 40)),
        g.searchRequest.hex:sub(9), "search covers")
    assertEqual(BytesToHex(P.ListRequestTail(P.LIST_INDEX, 7, P.NO_ROW_ART, 0)), g.indexRequest.hex:sub(9), "index")
    assertEqual(BytesToHex(P.ListRequestTail(P.LIST_SEARCH, 7, P.NO_ROW_ART, 0)),
        g.searchRowsRequest.hex:sub(9), "search rows")
end)

test("row places: decodes file and cell rows", function()
    local P = FreshProtocol()
    local g = golden.rowPlaces
    for _, name in ipairs({ "answer", "answerNone" }) do
        local a = g[name]
        local l, err = P.DecodeList(a.bytes)
        assert(l, err)
        assertEqual(l.kind, a.kind, name .. " kind")
        assertEqual(l.rev, a.rev, name .. " rev")
        assertEqual(l.item, a.item, name .. " item")
        assertEqual(l.offset, a.offset, name .. " offset")
        assertEqual(l.total, a.total, name .. " total")
        assertEqual(l.places, true, name .. " places")
        assertEqual(#l.rows, #a.rows, name .. " row count")
        for i, want in ipairs(a.rows) do
            assertEqual(l.rows[i].file, want[1], name .. " file " .. i)
            assertEqual(l.rows[i].cell, want[2], name .. " cell " .. i)
        end
    end
    local stale, err = P.DecodeList(g.answerStale.bytes)
    assert(stale, err)
    assertEqual(stale.status, 2, "stale status")
    assertEqual(#stale.rows, 0, "stale has no rows")
end)

test("row places: a search covers answer decodes the same", function()
    local P = FreshProtocol()
    local a = golden.rowPlaces.searchAnswer
    local l, err = P.DecodeList(a.bytes)
    assert(l, err)
    assertEqual(l.kind, P.LIST_SEARCH_COVERS, "kind")
    assertEqual(l.places, true, "places")
    for i, want in ipairs(a.rows) do
        assertEqual(l.rows[i].file, want[1], "file " .. i)
        assertEqual(l.rows[i].cell, want[2], "cell " .. i)
    end
    assertEqual(l.rows[3].cell, 255, "whole file cell is kept")
end)

test("row places: item 0 stays one byte per row", function()
    local P = FreshProtocol()
    local a = golden.rowPlaces.oldForm
    local l, err = P.DecodeList(a.bytes)
    assert(l, err)
    assertEqual(l.item, 0, "item")
    assertEqual(l.places, nil, "not the places form")
    assertEqual(l.total, a.total, "total")
    assertEqual(#l.rows, #a.rows, "row count")
    for i, want in ipairs(a.rows) do
        assertEqual(l.rows[i], want, "plain number " .. i)
    end
end)

test("row places: refuses cell 16 and cell 3 with file 0", function()
    local P = FreshProtocol()
    assert(#golden.rowPlaces.rejects >= 2, "too few reject cases")
    for _, c in ipairs(golden.rowPlaces.rejects) do
        local r, why = P.DecodeList(c.bytes)
        assertEqual(r, nil, c.name)
        assertEqual(why, c.error, c.name .. " reason")
    end
end)

test("row places: refuses 31 rows and every truncation", function()
    local P = FreshProtocol()
    local g = golden.rowPlaces
    local l, err = P.DecodeList(g.tooMany.bytes)
    assertEqual(l, nil, "thirty-one rows")
    assertEqual(err, "too many rows", "reason")
    for n = 0, #g.answer.bytes - 1 do
        assertEqual(P.DecodeList(Slice(g.answer.bytes, 1, n)), nil, "length " .. n)
    end
end)

test("golden list: DecodeList reads the tracks body", function()
    local P = FreshProtocol()
    local g = golden.list.tracks
    local l, err = P.DecodeList(g.bytes)
    assert(l, err)
    assertEqual(l.kind, 1, "kind")
    assertEqual(l.rev, g.rev, "rev")
    assertEqual(l.item, g.item, "item")
    assertEqual(l.offset, g.offset, "offset")
    assertEqual(l.total, g.total, "total")
    assertEqual(#l.rows, #g.rows, "row count")
    for i, want in ipairs(g.rows) do
        assertEqual(l.rows[i].title, want.title, "title " .. i)
        assertEqual(l.rows[i].artist, want.artist, "artist " .. i)
        assertEqual(l.rows[i].durationMs, want.durationMs, "duration " .. i)
    end
end)

test("golden list: every status decodes with no rows", function()
    local P = FreshProtocol()
    assertEqual(#golden.list.statuses, 4, "four non-OK statuses")
    for _, c in ipairs(golden.list.statuses) do
        local l, err = P.DecodeList(c.bytes)
        assert(l, c.name .. ": " .. tostring(err))
        assertEqual(l.kind, c.kind, c.name .. " kind")
        assertEqual(l.status, c.status, c.name .. " status")
        assertEqual(l.rev, c.rev, c.name .. " rev")
        assertEqual(l.item, c.item, c.name .. " item")
        assertEqual(l.offset, c.offset, c.name .. " offset")
        assertEqual(l.total, c.total, c.name .. " total")
        assertEqual(#l.rows, 0, c.name .. " rows")
    end
end)

test("DecodeList rejects every truncation of the golden bodies", function()
    local P = FreshProtocol()
    for _, bytes in ipairs({ golden.list.index.bytes, golden.list.tracks.bytes, golden.list.covers.bytes }) do
        for n = 0, #bytes - 1 do
            local l, err = P.DecodeList(Slice(bytes, 1, n))
            assertEqual(l, nil, "length " .. n .. " rejected")
            assertEqual(type(err), "string", "length " .. n .. " has a reason")
        end
    end
end)

test("DecodeList rejects trailing bytes, bad fields and rows without an ok status", function()
    local P = FreshProtocol()
    local function with(bytes, edit)
        local b = Slice(bytes, 1, #bytes)
        edit(b)
        return b
    end
    local idx, trk = golden.list.index.bytes, golden.list.tracks.bytes
    assertEqual(P.DecodeList(with(idx, function(b) b[#b + 1] = 0 end)), nil, "trailing byte")
    assertEqual(P.DecodeList(with(idx, function(b) b[1] = 8 end)), nil, "bad kind")
    local cov = golden.list.covers.bytes
    assertEqual(P.DecodeList(with(cov, function(b) b[#b + 1] = 0 end)), nil, "covers trailing byte")
    assertEqual(P.DecodeList(with(cov, function(b) b[2] = 1 end)), nil, "covers with a loading status")
    assertEqual(P.DecodeList(with(cov, function(b) b[10] = 31 end)), nil, "thirty-one covers")
    assertEqual(P.DecodeList(with(idx, function(b) b[2] = 5 end)), nil, "bad status")
    assertEqual(P.DecodeList(with(idx, function(b) b[2] = 1 end)), nil, "rows with a loading status")
    assertEqual(P.DecodeList(with(idx, function(b) b[10] = 11 end)), nil, "eleven rows")
    assertEqual(P.DecodeList(with(idx, function(b) b[11] = 0 end)), nil, "row kind 0")
    assertEqual(P.DecodeList(with(idx, function(b) b[11] = 5 end)), nil, "row kind 5 in a library index")
    assertEqual(P.DecodeList(with(trk, function(b) b[13] = 0xC3 end)), nil, "invalid UTF-8")
    assertEqual(P.DecodeList("no"), nil, "not a table")
    assertEqual(P.DecodeList(with(trk, function(b) b[3] = 256 end)), nil, "byte out of range")
end)

test("golden list: the state vector with libraryRev applies", function()
    local ns = FreshIngest()
    local v = golden.list.stateLibrary
    assertEqual(#v.bytes, #golden.state.bytes + 2, "two bytes more than the plain state")
    assertEqual(v.bytes[#v.bytes - 1], 0x14, "tag 0x14")
    assertEqual(ns.State.Get().libraryRev, 0, "starts at 0")
    local ok, reason = ns.Link.Ingest.Apply(v.bytes)
    assertEqual(ok, true, "applies: " .. tostring(reason))
    assertEqual(ns.State.Get().libraryRev, v.libraryRev, "libraryRev")
    assertEqual(ns.State.Get().queueRev, 5, "queueRev is unaffected")
end)

-- Listen along: a track id on the link.
test("golden listen: constants and IsTrackID agree with the file", function()
    local P = FreshProtocol()
    local g = golden.listen
    assertEqual(P.CMD_PLAY_TRACK, 10, "play track")
    assertEqual(P.CMD_QUEUE_TRACK, 11, "queue track")
    assertEqual(P.LIST_TRACK_ID, 3, "track id list kind")
    assertEqual(P.IsTrackID(g.trackId), true, "valid id")
    assert(#g.invalidTrackIds >= 6, "too few invalid ids")
    for _, s in ipairs(g.invalidTrackIds) do
        assertEqual(P.IsTrackID(s), false, "invalid id '" .. s .. "'")
    end
    assertEqual(P.IsTrackID(nil), false, "nil")
    assertEqual(P.IsTrackID(22), false, "number")
end)

test("golden listen: EncodePlayTrack and EncodeQueueTrack agree with the file", function()
    local P = FreshProtocol()
    for _, c in ipairs(golden.listen.commands) do
        local bytes
        if c.id == P.CMD_PLAY_TRACK then
            bytes = P.EncodePlayTrack(c.trackId, c.positionMs)
        else
            bytes = P.EncodeQueueTrack(c.trackId)
        end
        assertEqual(BytesToHex(bytes), c.hex, c.name)
    end
    assertEqual(BytesToHex(P.EncodePlayTrack(golden.listen.trackId)), golden.listen.commands[2].hex,
        "nil position is 0")
    assertEqual(P.EncodePlayTrack("short", 0), nil, "bad id is not encoded")
    assertEqual(P.EncodeQueueTrack("4uLU6hMCjMI75M1A2tKUQ-"), nil, "bad character is not encoded")
end)

test("golden listen: the request tail and the answers", function()
    local P = FreshProtocol()
    local r = golden.listen.request
    assertEqual(BytesToHex(P.ListRequestTail(P.LIST_TRACK_ID, r.rev, r.item, r.offset)), r.hex:sub(9), "tail")
    local a = golden.listen.answer
    local l, err = P.DecodeList(a.bytes)
    assert(l, err)
    assertEqual(l.kind, 3, "kind")
    assertEqual(l.status, 0, "status")
    assertEqual(l.rev, a.rev, "rev")
    assertEqual(l.item, a.item, "item")
    assertEqual(l.offset, a.offset, "offset")
    assertEqual(l.total, a.total, "total")
    assertEqual(#l.rows, 1, "one row")
    assertEqual(l.rows[1], a.trackId, "the id")
    local none = golden.listen.answerNone
    l, err = P.DecodeList(none.bytes)
    assert(l, err)
    assertEqual(#l.rows, 0, "no rows")
    assertEqual(l.offset, none.offset, "offset")
    l, err = P.DecodeList(golden.listen.answerLoading.bytes)
    assert(l, err)
    assertEqual(l.status, 1, "loading")
    assertEqual(#l.rows, 0, "loading has no rows")
end)

test("golden listen: DecodeList rejects broken track id answers", function()
    local P = FreshProtocol()
    local bytes = golden.listen.answer.bytes
    for n = 0, #bytes - 1 do
        assertEqual(P.DecodeList(Slice(bytes, 1, n)), nil, "length " .. n .. " rejected")
    end
    local function with(b, f)
        local c = {}
        for i, v in ipairs(b) do c[i] = v end
        f(c)
        return c
    end
    assertEqual(P.DecodeList(with(bytes, function(b) b[#b + 1] = 0 end)), nil, "trailing byte")
    assertEqual(P.DecodeList(with(bytes, function(b) b[10] = 2 end)), nil, "two rows")
    assertEqual(P.DecodeList(with(bytes, function(b) b[#b] = 0x2d end)), nil, "bad character")
    assertEqual(P.DecodeList(with(bytes, function(b) b[12] = 21; b[#b] = nil end)), nil, "short id")
    assertEqual(P.DecodeList(with(bytes, function(b) b[1] = 9 end)), nil, "kind 9")
end)

test("golden listen: the search song id request and answers", function()
    local P = FreshProtocol()
    local g = golden.listen
    assertEqual(P.LIST_SEARCH_TRACK_ID, 8, "search track id list kind")
    local r = g.searchRequest
    assertEqual(r.kind, P.LIST_SEARCH_TRACK_ID, "request kind")
    assertEqual(BytesToHex(P.ListRequestTail(P.LIST_SEARCH_TRACK_ID, r.rev, r.item, r.offset)), r.hex:sub(9), "tail")
    local a = g.searchAnswer
    local l, err = P.DecodeList(a.bytes)
    assert(l, err)
    assertEqual(l.kind, P.LIST_SEARCH_TRACK_ID, "kind")
    assertEqual(l.status, 0, "status")
    assertEqual(l.rev, a.rev, "rev")
    assertEqual(l.item, a.item, "item")
    assertEqual(l.offset, a.offset, "offset")
    assertEqual(#l.rows, 1, "one row")
    assertEqual(l.rows[1], a.trackId, "the id")
    l, err = P.DecodeList(g.searchAnswerNone.bytes)
    assert(l, err)
    assertEqual(#l.rows, 0, "no rows")
    -- The same breakages are refused as for a library song id.
    for n = 0, #a.bytes - 1 do
        assertEqual(P.DecodeList(Slice(a.bytes, 1, n)), nil, "length " .. n .. " rejected")
    end
    local bad = {}
    for i, v in ipairs(a.bytes) do bad[i] = v end
    bad[#bad] = 0x2d
    assertEqual(P.DecodeList(bad), nil, "bad character")
    bad[#bad] = a.bytes[#a.bytes]
    bad[10] = 2
    assertEqual(P.DecodeList(bad), nil, "two rows")
end)

test("golden listen: the state vector with both tags applies", function()
    local ns = FreshIngest()
    local g = golden.listen
    assertEqual(g.stateBytes[#g.stateBytes - 1], 0x16, "tag 0x16 last")
    assertEqual(ns.State.Get().trackId, nil, "starts without one")
    local ok, reason = ns.Link.Ingest.Apply(g.stateBytes)
    assertEqual(ok, true, "applies: " .. tostring(reason))
    assertEqual(ns.State.Get().trackId, g.trackId, "trackId")
    assertEqual(ns.State.Get().canPlayTrack, true, "canPlayTrack")
    assertEqual(ns.State.Get().queueRev, 5, "queueRev is unaffected")
    -- A state without the tags says there is no track id: it does not keep the old one.
    ok, reason = ns.Link.Ingest.Apply(golden.state.bytes)
    assertEqual(ok, true, "plain applies: " .. tostring(reason))
    assertEqual(ns.State.Get().trackId, nil, "trackId cleared")
    assertEqual(ns.State.Get().canPlayTrack, false, "canPlayTrack cleared")
    -- A tag may not repeat, and the id is a string.
    local twice = {}
    for i, v in ipairs(g.stateBytes) do twice[i] = v end
    for _, v in ipairs({ 0x16, 1 }) do twice[#twice + 1] = v end
    assertEqual(ns.Link.Ingest.Apply(twice), false, "duplicate tag")
end)

-- Volume and queue edit.
test("golden queueVolume: constants and the encoders agree with the file", function()
    local P = FreshProtocol()
    local g = golden.queueVolume
    assertEqual(P.CMD_VOLUME, 12, "volume")
    assertEqual(P.CMD_QUEUE_EDIT, 13, "queue edit")
    assertEqual(P.QUEUE_OP_REMOVE, 1, "remove")
    assertEqual(P.QUEUE_OP_JUMP, 2, "jump")
    assertEqual(P.QUEUE_OP_MOVE, 3, "move")
    assertEqual(P.QUEUE_OP_CLEAR, 4, "clear")
    assert(#g.commands >= 9, "too few command cases")
    for _, c in ipairs(g.commands) do
        local bytes
        if c.id == P.CMD_VOLUME then
            bytes = P.EncodeVolume(c.level)
        else
            bytes = P.EncodeQueueEdit(c.op, c.queueRev, c.index, c.to)
        end
        assertEqual(BytesToHex(bytes), c.hex, c.name)
    end
end)

test("EncodeVolume rounds, clamps and refuses non-numbers", function()
    local P = FreshProtocol()
    assertEqual(BytesToHex(P.EncodeVolume(49.5)), "0c32", "rounds half up")
    assertEqual(BytesToHex(P.EncodeVolume(49.4)), "0c31", "rounds down")
    assertEqual(BytesToHex(P.EncodeVolume(-5)), "0c00", "clamps low")
    assertEqual(BytesToHex(P.EncodeVolume(250)), "0c64", "clamps high")
    assertEqual(P.EncodeVolume(nil), nil, "nil")
    assertEqual(P.EncodeVolume("50"), nil, "string")
    assertEqual(P.EncodeVolume(0 / 0), nil, "nan")
end)

test("EncodeQueueEdit refuses what the companion rejects", function()
    local P = FreshProtocol()
    local R, J, M, C = P.QUEUE_OP_REMOVE, P.QUEUE_OP_JUMP, P.QUEUE_OP_MOVE, P.QUEUE_OP_CLEAR
    assertEqual(P.EncodeQueueEdit(0, 5, 3, 0), nil, "op 0")
    assertEqual(P.EncodeQueueEdit(5, 5, 3, 0), nil, "op 5")
    assertEqual(P.EncodeQueueEdit(R, 5, 10, 0), nil, "index 10")
    assertEqual(P.EncodeQueueEdit(M, 5, 0, 10), nil, "to 10")
    assertEqual(P.EncodeQueueEdit(R, 5, 3, 1), nil, "remove with a destination")
    assertEqual(P.EncodeQueueEdit(J, 5, 3, 1), nil, "jump with a destination")
    assertEqual(P.EncodeQueueEdit(M, 5, 3, 3), nil, "move to the same place")
    assertEqual(P.EncodeQueueEdit(C, 5, 1, 0), nil, "clear with an index")
    assertEqual(P.EncodeQueueEdit(C, 5, 0, 1), nil, "clear with a destination")
    assertEqual(P.EncodeQueueEdit(R, 256, 3, 0), nil, "rev above a byte")
    assertEqual(P.EncodeQueueEdit(R, 5, 1.5, 0), nil, "fractional index")
    assertEqual(P.EncodeQueueEdit(R, nil, 3, 0), nil, "nil rev")
    assertEqual(P.EncodeQueueEdit(), nil, "no arguments")
    -- Every rejected body in the file is a Go-side rejection; the encoder can
    -- only be checked for the same rules on the fields it takes.
    assert(#golden.queueVolume.commandRejects >= 15, "too few reject cases")
end)

test("golden queueVolume: both flags apply, absent flags clear", function()
    local ns = FreshIngest()
    local g = golden.queueVolume
    assertEqual(ns.State.Get().canVolume, nil, "starts unset")
    local ok, reason = ns.Link.Ingest.Apply(g.stateBoth)
    assertEqual(ok, true, "applies: " .. tostring(reason))
    assertEqual(ns.State.Get().canVolume, true, "canVolume")
    assertEqual(ns.State.Get().canQueueEdit, true, "canQueueEdit")
    assertEqual(ns.State.Get().queueRev, 5, "queueRev is unaffected")
    ok, reason = ns.Link.Ingest.Apply(g.stateNeither)
    assertEqual(ok, true, "plain applies: " .. tostring(reason))
    assertEqual(ns.State.Get().canVolume, false, "canVolume cleared")
    assertEqual(ns.State.Get().canQueueEdit, false, "canQueueEdit cleared")
    local twice = {}
    for i, v in ipairs(g.stateBoth) do twice[i] = v end
    for _, v in ipairs({ 0x18, 1 }) do twice[#twice + 1] = v end
    assertEqual(ns.Link.Ingest.Apply(twice), false, "duplicate tag")
end)

-- Search.
test("golden search: constants agree with the file", function()
    local P = FreshProtocol()
    assertEqual(P.CMD_SEARCH, 14, "search")
    assertEqual(P.CMD_SEARCH_PLAY, 15, "search play")
    assertEqual(P.SEARCH_OP_QUERY, 1, "query")
    assertEqual(P.SEARCH_OP_ARTIST, 2, "artist")
    assertEqual(P.SEARCH_OP_BACK, 3, "back")
    assertEqual(P.SEARCH_ACT_PLAY, 1, "play")
    assertEqual(P.SEARCH_ACT_QUEUE, 2, "queue")
    assertEqual(P.MAX_SEARCH_BYTES, golden.search.maxSearchBytes, "max search bytes")
    assertEqual(P.LIST_SEARCH, 4, "search list")
    assertEqual(P.LIST_SEARCH_TRACKS, 5, "search tracks list")
    assertEqual(P.LIST_SEARCH_COVERS, 6, "search covers list")
    assertEqual(P.ROW_SONG, 5, "song row")
    assertEqual(P.ROW_ARTIST, 6, "artist row")
    assertEqual(P.ROW_SINGLE, 7, "single row")
    assertEqual(P.ROW_COMPILATION, 8, "compilation row")
    assertEqual(P.ROW_APPEARS_ON, 9, "appears-on row")
    for kind = P.ROW_RECENT, P.ROW_APPEARS_ON do
        assertEqual(P.IsAlbumRow(kind), kind == P.ROW_ALBUM or kind >= P.ROW_SINGLE, "album-like kind " .. kind)
    end
    -- 1 id, 1 op, 2 item, 2 length and the text fill the 64 payload bytes of one
    -- strip frame (72 bytes less the 7-byte header and the CRC).
    assertEqual(6 + P.MAX_SEARCH_BYTES, 72 - P.HEADER_BYTES - 1, "the longest command fills one strip frame")
end)

test("golden search: EncodeSearch and EncodeSearchPlay agree with the file", function()
    local P = FreshProtocol()
    assert(#golden.search.commands >= 9, "too few search commands")
    for _, c in ipairs(golden.search.commands) do
        assertEqual(BytesToHex(P.EncodeSearch(c.op, c.item, c.text)), c.hex, c.name)
    end
    for _, c in ipairs(golden.search.playCommands) do
        assertEqual(BytesToHex(P.EncodeSearchPlay(c.searchRev, c.item, c.track, c.action)), c.hex, c.name)
    end
    assertEqual(BytesToHex(P.EncodeSearchPlay(3, 5, nil, 2)), "0f030005ffff02", "nil track is from the top")
    assertEqual(BytesToHex(P.EncodeSearch(P.SEARCH_OP_QUERY, 0, nil)), "0e0100000000", "nil text is empty")
    assertEqual(BytesToHex(P.EncodeSearch(P.SEARCH_OP_BACK, 0)), "0e0300000000", "back")
end)

test("EncodeSearch and EncodeSearchPlay refuse what the companion rejects", function()
    local P = FreshProtocol()
    local Q, A, B = P.SEARCH_OP_QUERY, P.SEARCH_OP_ARTIST, P.SEARCH_OP_BACK
    assertEqual(P.EncodeSearch(0, 0, ""), nil, "op 0")
    assertEqual(P.EncodeSearch(5, 0, ""), nil, "op 5")
    assertEqual(P.EncodeSearch(nil, 0, ""), nil, "no op")
    assertEqual(P.EncodeSearch(Q, 1, "a"), nil, "query with an item")
    assertEqual(P.EncodeSearch(Q, 0, ("a"):rep(P.MAX_SEARCH_BYTES + 1)), nil, "text one byte over")
    assert(P.EncodeSearch(Q, 0, ("a"):rep(P.MAX_SEARCH_BYTES)), "text at the limit")
    assertEqual(P.EncodeSearch(Q, 0, "\195"), nil, "truncated UTF-8")
    assertEqual(P.EncodeSearch(Q, 0, "\192\128"), nil, "overlong UTF-8")
    assertEqual(P.EncodeSearch(Q, 0, "a\nb"), nil, "line feed")
    assertEqual(P.EncodeSearch(Q, 0, "a\0b"), nil, "NUL")
    assertEqual(P.EncodeSearch(Q, 0, "a\127b"), nil, "DEL")
    assertEqual(P.EncodeSearch(Q, 0, 42), nil, "number text")
    assertEqual(P.EncodeSearch(A, 3, "x"), nil, "artist with text")
    assertEqual(P.EncodeSearch(A, 65536, ""), nil, "item above 16 bits")
    assertEqual(P.EncodeSearch(A, -1, ""), nil, "negative item")
    assertEqual(P.EncodeSearch(A, 1.5, ""), nil, "fractional item")
    assertEqual(P.EncodeSearch(A, nil, ""), nil, "nil item")
    assertEqual(P.EncodeSearch(B, 1, ""), nil, "back with an item")
    assertEqual(P.EncodeSearch(B, 0, "a"), nil, "back with text")
    local S = P.SEARCH_ACT_PLAY
    assertEqual(P.EncodeSearchPlay(0, 1, 0, S), nil, "revision 0")
    assertEqual(P.EncodeSearchPlay(256, 1, 0, S), nil, "revision above a byte")
    assertEqual(P.EncodeSearchPlay(nil, 1, 0, S), nil, "nil revision")
    assertEqual(P.EncodeSearchPlay(1, 65536, 0, S), nil, "item above 16 bits")
    assertEqual(P.EncodeSearchPlay(1, 0, 65536, S), nil, "track above 16 bits")
    assertEqual(P.EncodeSearchPlay(1, 0, 0, 0), nil, "action 0")
    assertEqual(P.EncodeSearchPlay(1, 0, 0, 3), nil, "action 3")
    assertEqual(P.EncodeSearchPlay(1, 0, 0, nil), nil, "no action")
    assertEqual(P.EncodeSearchPlay(1, 0.5, 0, S), nil, "fractional item")
    assert(#golden.search.commandRejects >= 30, "too few reject cases")
end)

test("EncodeSearch builds the suggest operation with its text, as the Go rule says", function()
    local P = FreshProtocol()
    assertEqual(P.SEARCH_OP_SUGGEST, 4, "suggest")
    assertEqual(BytesToHex(P.EncodeSearch(P.SEARCH_OP_SUGGEST, 0, "dune")), "0e0400000004" .. "64756e65", "dune")
    local longest = P.EncodeSearch(P.SEARCH_OP_SUGGEST, 0, ("a"):rep(P.MAX_SEARCH_BYTES))
    assertEqual(#longest, 6 + P.MAX_SEARCH_BYTES, "the longest text fills one frame")
    assertEqual(longest[6], P.MAX_SEARCH_BYTES, "its length")
end)

test("EncodeSearch refuses the suggest operation with an item or without text", function()
    local P = FreshProtocol()
    local S = P.SEARCH_OP_SUGGEST
    assertEqual(P.EncodeSearch(S, 1, "dune"), nil, "with an item")
    assertEqual(P.EncodeSearch(S, 0, ""), nil, "empty text")
    assertEqual(P.EncodeSearch(S, 0, nil), nil, "no text")
    assertEqual(P.EncodeSearch(S, 0, ("a"):rep(P.MAX_SEARCH_BYTES + 1)), nil, "text one byte over")
    assertEqual(P.EncodeSearch(S, 0, "a\nb"), nil, "control character")
end)

test("ClipSearchText trims, strips control characters and clips on a character boundary", function()
    local P = FreshProtocol()
    assertEqual(P.ClipSearchText("  dune  "), "dune", "trims")
    assertEqual(P.ClipSearchText("\t dune \r\n"), "dune", "trims every kind of white space")
    assertEqual(P.ClipSearchText("du\nne\0\127"), "dune", "control characters go")
    assertEqual(P.ClipSearchText("a b"), "a b", "inner space stays")
    assertEqual(P.ClipSearchText(""), "", "empty")
    assertEqual(P.ClipSearchText(nil), "", "nil")
    assertEqual(P.ClipSearchText(7), "", "number")
    assertEqual(P.ClipSearchText({}), "", "table")
    local at = ("a"):rep(P.MAX_SEARCH_BYTES)
    assertEqual(P.ClipSearchText(at), at, "exactly at the limit")
    assertEqual(P.ClipSearchText(at .. "bcd"), at, "clipped to the limit")
    -- 57 ASCII bytes then a 3-byte character straddling the limit: dropped whole.
    local straddle = ("a"):rep(57) .. "\229\174\135"
    assertEqual(P.ClipSearchText(straddle), ("a"):rep(57), "a character past the limit is dropped whole")
    local wide = ("\229\174\135"):rep(30)
    local clipped = P.ClipSearchText(wide)
    assertEqual(#clipped, 57, "19 whole characters")
    assertEqual(P.ValidUtf8(clipped), true, "valid UTF-8")
    assert(P.EncodeSearch(P.SEARCH_OP_QUERY, 0, clipped), "what is clipped can be encoded")
    -- A clip that ends in white space is trimmed again.
    assertEqual(P.ClipSearchText(("a"):rep(57) .. "  b"), ("a"):rep(57), "trailing space after the clip")
end)

test("golden search: the request tails and the three answers", function()
    local P = FreshProtocol()
    assertEqual(#golden.search.requests, 3, "one request per kind")
    for i, r in ipairs(golden.search.requests) do
        assertEqual(r.kind, 3 + i, "kind " .. i)
        assertEqual(BytesToHex(P.ListRequestTail(r.kind, r.rev, r.item, r.offset)), r.hex:sub(9), "tail " .. i)
    end
    local g = golden.search.indexAnswer
    local l, err = P.DecodeList(g.bytes)
    assert(l, err)
    assertEqual(l.kind, P.LIST_SEARCH, "kind")
    assertEqual(l.status, 0, "status")
    assertEqual(l.rev, g.rev, "rev")
    assertEqual(l.item, g.item, "item")
    assertEqual(l.offset, g.offset, "offset")
    assertEqual(l.total, g.total, "total")
    assertEqual(#l.rows, #g.rows, "row count")
    for i, want in ipairs(g.rows) do
        assertEqual(l.rows[i].kind, want.kind, "row " .. i .. " kind")
        assertEqual(l.rows[i].name, want.name, "row " .. i .. " name")
        assertEqual(l.rows[i].sub, want.sub, "row " .. i .. " sub")
        assertEqual(l.rows[i].count, want.count, "row " .. i .. " count")
        assertEqual(l.rows[i].art, want.art, "row " .. i .. " art")
    end
    assertEqual(l.rows[1].kind, P.ROW_SONG, "a song row")
    assertEqual(l.rows[3].kind, P.ROW_ARTIST, "an artist row")
    local t = golden.search.tracksAnswer
    l, err = P.DecodeList(t.bytes)
    assert(l, err)
    assertEqual(l.kind, P.LIST_SEARCH_TRACKS, "tracks kind")
    assertEqual(l.item, t.item, "tracks item")
    assertEqual(#l.rows, #t.rows, "track count")
    for i, want in ipairs(t.rows) do
        assertEqual(l.rows[i].title, want.title, "title " .. i)
        assertEqual(l.rows[i].artist, want.artist, "artist " .. i)
        assertEqual(l.rows[i].durationMs, want.durationMs, "duration " .. i)
    end
    local c = golden.search.coversAnswer
    l, err = P.DecodeList(c.bytes)
    assert(l, err)
    assertEqual(l.kind, P.LIST_SEARCH_COVERS, "covers kind")
    assertEqual(l.offset, c.offset, "covers offset")
    assertEqual(l.total, c.total, "covers total")
    assertEqual(#l.rows, #c.covers, "cover count")
    for i, want in ipairs(c.covers) do assertEqual(l.rows[i], want, "cover " .. i) end
    l, err = P.DecodeList(golden.search.noneAnswer.bytes)
    assert(l, err)
    assertEqual(l.kind, P.LIST_SEARCH, "none kind")
    assertEqual(l.status, P.LIST_NONE, "none status")
    assertEqual(#l.rows, 0, "none has no rows")
    l, err = P.DecodeList(golden.search.loadingAnswer.bytes)
    assert(l, err)
    assertEqual(l.kind, P.LIST_SEARCH_TRACKS, "loading kind")
    assertEqual(l.status, P.LIST_LOADING, "loading status")
end)

test("DecodeList rejects broken search answers", function()
    local P = FreshProtocol()
    local function with(bytes, edit)
        local b = Slice(bytes, 1, #bytes)
        edit(b)
        return b
    end
    for _, bytes in ipairs({ golden.search.indexAnswer.bytes, golden.search.tracksAnswer.bytes,
        golden.search.coversAnswer.bytes }) do
        for n = 0, #bytes - 1 do
            assertEqual(P.DecodeList(Slice(bytes, 1, n)), nil, "length " .. n .. " rejected")
        end
        assertEqual(P.DecodeList(with(bytes, function(b) b[#b + 1] = 0 end)), nil, "trailing byte")
        assertEqual(P.DecodeList(with(bytes, function(b) b[2] = 1 end)), nil, "rows with a loading status")
        assertEqual(P.DecodeList(with(bytes, function(b) b[1] = 9 end)), nil, "kind 9")
    end
    local idx = golden.search.indexAnswer.bytes
    assertEqual(P.DecodeList(with(idx, function(b) b[11] = 10 end)), nil, "search row kind 10")
    assertEqual(P.DecodeList(with(idx, function(b) b[11] = 0 end)), nil, "search row kind 0")
    assertEqual(P.DecodeList(with(idx, function(b) b[10] = 41 end)), nil, "forty-one rows")
    local cov = golden.search.coversAnswer.bytes
    assertEqual(P.DecodeList(with(cov, function(b) b[10] = 31 end)), nil, "thirty-one covers")
end)

test("golden search: the state vectors apply, absent tags clear", function()
    local ns = FreshIngest()
    local g = golden.search
    assertEqual(ns.State.Get().canSearch, nil, "starts unset")
    local ok, reason = ns.Link.Ingest.Apply(g.stateBoth)
    assertEqual(ok, true, "applies: " .. tostring(reason))
    assertEqual(ns.State.Get().canSearch, true, "canSearch")
    assertEqual(ns.State.Get().searchRev, g.searchRev, "searchRev")
    assertEqual(ns.State.Get().queueRev, 5, "queueRev is unaffected")
    ok, reason = ns.Link.Ingest.Apply(golden.state.bytes)
    assertEqual(ok, true, "plain applies: " .. tostring(reason))
    assertEqual(ns.State.Get().canSearch, false, "canSearch cleared")
    assertEqual(ns.State.Get().searchRev, 0, "searchRev cleared to 0")
    ok, reason = ns.Link.Ingest.Apply(g.stateCanSearchOnly)
    assertEqual(ok, true, "canSearch alone applies: " .. tostring(reason))
    assertEqual(ns.State.Get().canSearch, true, "canSearch alone")
    assertEqual(ns.State.Get().searchRev, 0, "no revision")
    ok, reason = ns.Link.Ingest.Apply(g.stateRevOnly)
    assertEqual(ok, true, "searchRev alone applies: " .. tostring(reason))
    assertEqual(ns.State.Get().canSearch, false, "canSearch absent")
    assertEqual(ns.State.Get().searchRev, 255, "searchRev 255")
    local twice = {}
    for i, v in ipairs(g.stateBoth) do twice[i] = v end
    for _, v in ipairs({ 0x1A, 1 }) do twice[#twice + 1] = v end
    assertEqual(ns.Link.Ingest.Apply(twice), false, "duplicate tag")
end)

test("a search answer goes to the search module, never to the library", function()
    local ns = FreshIngest()
    local libraryGot, searchGot
    ns.Link.Library = { Apply = function() libraryGot = true return true end }
    local ok, reason = ns.Link.Ingest.ApplyList(golden.search.indexAnswer.bytes)
    assertEqual(ok, false, "dropped while there is no search module")
    assertEqual(type(reason), "string", "with a reason")
    ns.Link.Search = { Apply = function(list) searchGot = list return true end }
    for _, bytes in ipairs({ golden.search.indexAnswer.bytes, golden.search.tracksAnswer.bytes,
        golden.search.coversAnswer.bytes }) do
        searchGot = nil
        assertEqual(ns.Link.Ingest.ApplyList(bytes), true, "applied")
        assert(searchGot, "the search module got it")
    end
    assertEqual(searchGot.kind, ns.Link.Protocol.LIST_SEARCH_COVERS, "the last was the covers answer")
    assertEqual(searchGot.rows[3], 17, "cover numbers stay plain")
    ns.Link.Search.Apply = function(list) searchGot = list return true end
    ns.Link.Ingest.ApplyList(golden.search.indexAnswer.bytes)
    assertEqual(searchGot.rows[1].name, "Moonwell Static", "index rows are display-safe")
    assertEqual(searchGot.rows[1].kind, ns.Link.Protocol.ROW_SONG, "row kind kept")
    assertEqual(libraryGot, nil, "the library was never handed a search answer")
    ns.Link.Ingest.ApplyList(golden.list.index.bytes)
    assertEqual(libraryGot, true, "a library answer still reaches the library")
end)

-- Lyrics: golden.lyrics is read by lyrics_test.go on the other side.

test("golden lyrics: constants agree with the file", function()
    local P = FreshProtocol()
    local g = golden.lyrics
    assert(g, "golden.json has no lyrics section")
    assertEqual(P.LIST_LYRICS, 7, "the lyrics list kind")
    assertEqual(P.MAX_LYRIC_ROWS, g.maxRows, "rows per answer")
    assertEqual(P.LYRIC_LINE_BYTES, g.lineBytes, "line bytes")
    assertEqual(P.MAX_LYRIC_LINES, g.maxLines, "lines per song")
end)

test("golden lyrics: the request is the usual list request with the lyrics kind", function()
    local P = FreshProtocol()
    local r = golden.lyrics.request
    assertEqual(r.kind, P.LIST_LYRICS, "kind")
    assertEqual(BytesToHex(P.ListRequestTail(r.kind, r.rev, r.item, r.offset)), r.hex:sub(9), "tail")
end)

test("golden lyrics: the state vector carries the revision, a plain state reads 0", function()
    local ns = FreshIngest()
    local g = golden.lyrics
    assertEqual(g.stateRev[#g.stateRev - 1], 0x1B, "tag 0x1B last")
    assertEqual(g.stateRev[#g.stateRev], g.lyricsRev, "the revision byte")
    for i, v in ipairs(golden.state.bytes) do
        assertEqual(g.stateRev[i], v, "the plain state's byte " .. i)
    end
    local ok, reason = ns.Link.Ingest.Apply(g.stateRev)
    assertEqual(ok, true, "applies: " .. tostring(reason))
    assertEqual(ns.State.Get().lyricsRev, g.lyricsRev, "lyricsRev")
    assertEqual(ns.State.Get().queueRev, 5, "queueRev is unaffected")
    ok, reason = ns.Link.Ingest.Apply(golden.state.bytes)
    assertEqual(ok, true, "plain applies: " .. tostring(reason))
    assertEqual(ns.State.Get().lyricsRev, 0, "absent means 0")
    local twice = {}
    for i, v in ipairs(g.stateRev) do twice[i] = v end
    for _, v in ipairs({ 0x1B, 1 }) do twice[#twice + 1] = v end
    assertEqual(ns.Link.Ingest.Apply(twice), false, "duplicate tag")
end)

test("golden co-artists: the state vector carries them, a plain state clears them", function()
    local ns = FreshIngest()
    local g = golden.coArtists
    for i, v in ipairs(golden.state.bytes) do
        assertEqual(g.state[i], v, "the plain state's byte " .. i)
    end
    assertEqual(g.state[#golden.state.bytes + 1], 0x1C, "tag 0x1C after the plain state")
    local ok, reason = ns.Link.Ingest.Apply(g.state)
    assertEqual(ok, true, "applies: " .. tostring(reason))
    assertEqual(ns.State.Get().coArtists, g.text, "coArtists")
    assertEqual(ns.State.Get().artist, "Deep Anvil", "the artist is unaffected")
    ok, reason = ns.Link.Ingest.Apply(golden.state.bytes)
    assertEqual(ok, true, "plain applies: " .. tostring(reason))
    assertEqual(ns.State.Get().coArtists, nil, "absent means none")
end)

test("golden lyrics: DecodeList reads the answer", function()
    local P = FreshProtocol()
    local g = golden.lyrics.answer
    local l, err = P.DecodeList(g.bytes)
    assert(l, err)
    assertEqual(l.kind, P.LIST_LYRICS, "kind")
    assertEqual(l.status, P.LIST_OK, "status")
    assertEqual(l.rev, g.rev, "rev")
    assertEqual(l.item, g.item, "item")
    assertEqual(l.offset, g.offset, "offset")
    assertEqual(l.total, g.total, "total")
    assertEqual(#l.rows, #g.lines, "row count")
    for i, want in ipairs(g.lines) do
        assertEqual(l.rows[i].timeMs, want.timeMs, "line " .. i .. " time")
        assertEqual(l.rows[i].text, want.text, "line " .. i .. " text")
    end
    assertEqual(l.rows[2].timeMs, 65432, "a time past 16 bits")
end)

test("golden lyrics: the answers without lines decode to their status", function()
    local P = FreshProtocol()
    local g = golden.lyrics
    local function decode(bytes)
        local l, err = P.DecodeList(bytes)
        assert(l, err)
        assertEqual(l.kind, P.LIST_LYRICS, "kind")
        assertEqual(#l.rows, 0, "no rows")
        return l
    end
    local l = decode(g.noLyricsAnswer.bytes)
    assertEqual(l.status, P.LIST_OK, "no lyrics is ok")
    assertEqual(l.total, 0, "with a total of 0")
    assertEqual(l.rev, g.noLyricsAnswer.rev, "rev")
    l = decode(g.loadingAnswer.bytes)
    assertEqual(l.status, P.LIST_LOADING, "loading")
    assertEqual(l.rev, g.loadingAnswer.rev, "loading rev")
    l = decode(g.staleAnswer.bytes)
    assertEqual(l.status, P.LIST_STALE, "stale")
    assertEqual(l.rev, g.staleAnswer.rev, "the current revision")
    l = decode(g.noneAnswer.bytes)
    assertEqual(l.status, P.LIST_NONE, "none")
    assertEqual(l.rev, 0, "none carries revision 0")
    l = decode(g.failedAnswer.bytes)
    assertEqual(l.status, P.LIST_FAILED, "failed")
    assertEqual(l.offset, g.failedAnswer.offset, "the offset of the request is echoed")
end)

test("DecodeList rejects every truncation and the faults of a lyrics body", function()
    local P = FreshProtocol()
    local bytes = golden.lyrics.answer.bytes
    local function with(edit)
        local b = Slice(bytes, 1, #bytes)
        edit(b)
        return b
    end
    for n = 0, #bytes - 1 do
        assertEqual(P.DecodeList(Slice(bytes, 1, n)), nil, "length " .. n .. " rejected")
    end
    assertEqual(P.DecodeList(with(function(b) b[#b + 1] = 0 end)), nil, "trailing byte")
    assertEqual(P.DecodeList(with(function(b) b[2] = 1 end)), nil, "rows with a loading status")
    assertEqual(P.DecodeList(with(function(b) b[10] = 25 end)), nil, "twenty-five rows")
    assertEqual(P.DecodeList(with(function(b) b[#b] = 0x2d end)), nil, "bad character")
    assertEqual(P.DecodeList(with(function(b) b[1] = 9 end)), nil, "kind 9")
    local many = { 7, 0, 9, 0, 0, 0, 0, 0, 24, 24 }
    for _ = 1, 24 do
        for _, v in ipairs({ 0, 0, 0, 1, 0, 0 }) do many[#many + 1] = v end
    end
    local l, err = P.DecodeList(many)
    assert(l, err)
    assertEqual(#l.rows, 24, "twenty-four empty lines are the most a body carries")
end)

test("a lyrics answer goes to the lyrics module, display-safe, never to search or the library", function()
    local ns = FreshIngest()
    local lyricsGot, searchGot, libraryGot
    ns.Link.Library = { Apply = function() libraryGot = true return true end }
    ns.Link.Search = { Apply = function() searchGot = true return true end }
    local ok, reason = ns.Link.Ingest.ApplyList(golden.lyrics.answer.bytes)
    assertEqual(ok, false, "dropped while there is no lyrics module")
    assertEqual(type(reason), "string", "with a reason")
    ns.Link.Lyrics = { Apply = function(list) lyricsGot = list return true end }
    assertEqual(ns.Link.Ingest.ApplyList(golden.lyrics.answer.bytes), true, "applied")
    assertEqual(lyricsGot.kind, ns.Link.Protocol.LIST_LYRICS, "kind")
    assertEqual(lyricsGot.rows[1].time, 1.5, "seconds")
    assertEqual(lyricsGot.rows[1].text, "Hello, traveler", "text")
    assertEqual(lyricsGot.rows[2].time, 65.432, "seconds, past 16 bits")
    assertEqual(lyricsGot.rows[2].text, golden.lyrics.answer.lines[2].text, "multi-byte text intact")
    assertEqual(searchGot, nil, "not the search's")
    assertEqual(libraryGot, nil, "not the library's")
    -- Pipes are escaped and control characters go: a lyric must not open an escape sequence or break the line.
    local text = "|cffff0000Red\n\tline|r"
    local body = { 7, 0, 9, 0, 0, 0, 0, 0, 1, 1, 0, 0, 0, 1, 0, #text }
    for i = 1, #text do body[#body + 1] = text:byte(i) end
    assertEqual(ns.Link.Ingest.ApplyList(body), true, "applied")
    assertEqual(lyricsGot.rows[1].text, "||cffff0000Redline||r", "escaped, control characters removed")
    assertEqual(lyricsGot.rows[1].time, 0.001, "one millisecond")
end)

test("ART_FILES is the number of cover files the art folder holds", function()
    local P = FreshProtocol()
    assertEqual(P.ART_FILES, 255, "mirrors art.PoolSize in the companion (no golden vector lists it)")
end)

test("golden: a list request with the no-hold flag is the kind byte plus 0x80", function()
    local P = FreshProtocol()
    local g = golden.listRequestNoHold
    assert(g, "golden.json has no listRequestNoHold section")
    assertEqual(P.LIST_NO_HOLD, 0x80, "flag")
    assertEqual(BytesToHex(P.ListRequestTail(g.kind, g.rev, g.item, g.offset, true)), g.hex:sub(9), "flagged")
    assertEqual(BytesToHex(P.ListRequestTail(g.kind, g.rev, g.item, g.offset)), "0607" .. "0000" .. "001e",
        "unflagged is unchanged")
    assertEqual(BytesToHex(P.ListRequestTail(g.kind, g.rev, g.item, g.offset, false)),
        BytesToHex(P.ListRequestTail(g.kind, g.rev, g.item, g.offset)), "false is no flag")
end)

test("golden: the state request's flags byte constant", function()
    local P = FreshProtocol()
    assertEqual(P.REQUEST_NO_HOLD, golden.requestFlags.noHold:sub(9) == "01" and 1 or -1, "bit 0")
end)

test("golden tokens: TokenCaps and HasCap agree with the companion", function()
    local P = FreshProtocol()
    local g = golden.tokens
    assert(g, "golden.json has no tokens section")
    assertEqual(P.TOKEN_MARKER, g.marker, "marker")
    assertEqual(P.CAP_NO_HOLD, 1, "no hold bit")
    assertEqual(P.CAP_ROW_PLACES, 2, "row places bit")
    local seen = {}
    for i, c in ipairs(g.cases) do
        assertEqual(P.TokenCaps(c.token), c.caps, "caps of case " .. i)
        assertEqual(P.HasCap(P.TokenCaps(c.token), P.CAP_NO_HOLD), c.caps % 2 == 1, "no hold, case " .. i)
        assertEqual(P.HasCap(P.TokenCaps(c.token), P.CAP_ROW_PLACES), math.floor(c.caps / 2) % 2 == 1,
            "row places, case " .. i)
        seen[c.caps] = true
    end
    for caps = 0, 3 do assert(seen[caps], "no golden token with caps " .. caps) end
    for i, token in ipairs(g.noMarker) do
        assertEqual(P.TokenCaps(token), 0, "no marker, token " .. i)
    end
    assertEqual(P.HasCap(0, P.CAP_NO_HOLD), false, "no caps")
    assertEqual(P.HasCap(15, 8), true, "the fourth bit")
    assertEqual(P.HasCap(7, 8), false, "the fourth bit unset")
    assertEqual(P.TokenCaps(nil), 0, "no token")
end)
