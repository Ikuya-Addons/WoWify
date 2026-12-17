-- tests/strip_spec.lua -- spec for addon/WoWify/Link/Strip.lua. Reads
-- the SAME golden.json the Go suite reads (strip, frames, nonces sections), so
-- the Lua encoder and the Go decoder cannot disagree while both stay green.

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

local function Fresh()
    WowStub.Reset()
    local ns = {}
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/State.lua"))("WoWify", ns)
    for _, f in ipairs({ "Protocol", "Reader", "Strip", "Ingest" }) do
        local chunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Link/" .. f .. ".lua"))
        chunk("WoWify", ns)
    end
    return ns
end

local function Flatten(cells)
    local t = {}
    for _, c in ipairs(cells) do t[#t + 1] = c[1] t[#t + 1] = c[2] t[#t + 1] = c[3] end
    return t
end

local function Decoded(ns)
    -- A decoder trims the zero padding using the header's length field.
    local bytes = Flatten(ns.Link.Strip.CellColors())
    local _, _, _, _, len = ns.Link.Protocol.DecodeHeader(bytes)
    if not len then return nil, "no header" end
    local trimmed = {}
    for i = 1, 8 + len do trimmed[i] = bytes[i] end
    return ns.Link.Protocol.DecodeFrame(trimmed)
end

local STRIP_CELLS = golden.constants.stripCells

for _, case in ipairs(golden.strip) do
    test("golden strip: " .. case.name, function()
        local ns = Fresh()
        local S = ns.Link.Strip
        assert(S.SendBytes(HexToBytes(case.bytes)))
        local cells = S.CellColors()
        assertEqual(#cells, STRIP_CELLS, "always the whole strip")
        for i, cell in ipairs(case.cells) do
            for ch = 1, 3 do
                assertEqual(cells[i][ch], cell[ch], case.name .. " cell " .. i .. " ch " .. ch)
            end
        end
        for i = #case.cells + 1, STRIP_CELLS do
            for ch = 1, 3 do assertEqual(cells[i][ch], 0, "padding cell " .. i) end
        end
    end)
end

test("a message over 72 bytes is refused, not truncated", function()
    local ns = Fresh()
    local S = ns.Link.Strip
    local full = {}
    for i = 1, STRIP_CELLS * 3 do full[i] = 7 end
    assert(S.SendBytes(full), "72 bytes fits")
    local before = Flatten(S.CellColors())
    local long = {}
    for i = 1, STRIP_CELLS * 3 + 1 do long[i] = 9 end
    local ok, err = S.SendBytes(long)
    assertEqual(ok, false, "refused")
    assert(err and err ~= "", "reason given")
    local after = Flatten(S.CellColors())
    for i = 1, #before do assertEqual(after[i], before[i], "strip untouched at " .. i) end
    assertEqual(S.SendBytes({ 256 }), false, "non-byte refused")
    assertEqual(S.SendBytes({ 1.5 }), false, "fraction refused")
end)

test("idle frame is all zero and cannot decode as a protocol frame", function()
    local ns = Fresh()
    local S = ns.Link.Strip
    local idle = Flatten(S.CellColors())
    assertEqual(#idle, 72, "idle size")
    for i = 1, #idle do assertEqual(idle[i], 0, "idle byte " .. i) end
    assert(not Decoded(ns), "idle must not decode")
    S.Announce(0xdeadbeef)
    assert(Decoded(ns), "hello decodes")
    S.StopAnnounce()
    S.Idle()
    for i, v in ipairs(Flatten(S.CellColors())) do assertEqual(v, 0, "idle again " .. i) end
    -- No data frame starts with a zero byte: magic is 0x57.
    assertEqual(ns.Link.Protocol.MAGIC0 ~= 0, true)
end)

test("EncodeFrame reproduces the golden single-frame vectors", function()
    local ns = Fresh()
    for _, case in ipairs(golden.frames) do
        if #case.frames == 1 and #case.payload <= 128 then
            local got = ns.Link.Strip.EncodeFrame(case.msgType, case.seq, HexToBytes(case.payload))
            assertEqual(BytesToHex(got), case.frames[1], case.name)
        end
    end
    local ok, err = ns.Link.Strip.EncodeFrame(2, 0, { 1 }), nil
    assert(ok)
    assertEqual(ns.Link.Strip.EncodeFrame(2, 0, (function()
        local t = {} for i = 1, 65 do t[i] = 1 end return t end)()), nil, "payload over 64 refused")
    assert(err == nil)
end)

test("Announce puts the numeric nonce big-endian in a MsgHello frame", function()
    local ns = Fresh()
    local S = ns.Link.Strip
    for _, n in ipairs(golden.nonces) do
        -- both the uint32 and Reader's 8-hex rendering of it are accepted
        for _, arg in ipairs({ n.value, n.hex }) do
            assert(S.Announce(arg))
            local f = assert(Decoded(ns))
            assertEqual(f.msgType, ns.Link.Protocol.MSG_HELLO, "type")
            assertEqual(f.count, 1)
            assertEqual(BytesToHex(f.payload), n.hex .. "00000000",
                "payload is the nonce bytes then a zero token, " .. tostring(arg))
            S.StopAnnounce()
        end
    end
    -- the Reader's own nonce survives the round trip
    local nonce = ns.Link.Reader.NewNonce()
    S.Announce(nonce)
    assertEqual(BytesToHex(assert(Decoded(ns)).payload), nonce .. "00000000", "Reader nonce")
    S.StopAnnounce()
    assertEqual(S.Announce("nothex"), false, "garbage refused")
    assertEqual(S.Announce(4294967296), false, "out of range refused")
    assertEqual(S.Announce(-1), false, "negative refused")
end)

test("Announce keeps re-emitting until StopAnnounce", function()
    local ns = Fresh()
    local S = ns.Link.Strip
    assert(S.Announce(0x01020304))
    local base = S.GetEmitCount()
    WowStub.AdvanceTime(10)
    assert(S.GetEmitCount() >= base + 2, "re-emitted on a timer")
    assertEqual(S.IsAnnouncing(), true)
    -- something else on the strip (e.g. a command) is put back to hello
    S.SendBytes({ 1, 2, 3 })
    WowStub.AdvanceTime(10)
    assertEqual(BytesToHex(assert(Decoded(ns)).payload), "0102030400000000", "hello restored")
    S.StopAnnounce()
    assertEqual(S.IsAnnouncing(), false)
    local stopped = S.GetEmitCount()
    WowStub.AdvanceTime(30)
    assertEqual(S.GetEmitCount(), stopped, "no more emits after stop")
end)

-- Session returns nil from `extra` while the player is hidden (naming a
-- generation costs paths for the rest of the client session). That must mean
-- "leave the strip alone", not "put the hello back".
test("an announce tick whose extra returns nil leaves the strip untouched", function()
    local ns = Fresh()
    local S = ns.Link.Strip
    local consulted, answer = 0, nil
    assert(S.Announce(0x01020304, function() consulted = consulted + 1 return answer end))
    local emits = S.GetEmitCount()
    local before = Flatten(S.CellColors())
    WowStub.AdvanceTime(1) -- tick 1, odd: extra is consulted
    assertEqual(consulted, 1, "extra was consulted")
    assertEqual(S.GetEmitCount(), emits, "nothing was put on the strip")
    local after = Flatten(S.CellColors())
    for i = 1, #before do assertEqual(after[i], before[i], "strip untouched at " .. i) end

    WowStub.AdvanceTime(1) -- tick 2, even: the hello goes out as always
    assertEqual(S.GetEmitCount(), emits + 1, "the hello still goes out")
    assertEqual(BytesToHex(assert(Decoded(ns)).payload), "0102030400000000", "and it is the hello")

    answer = S.EncodeFrame(ns.Link.Protocol.MSG_REQUEST, 1, { 0, 0, 0, 9 })
    WowStub.AdvanceTime(1) -- tick 3, odd: this time extra has something to say
    assertEqual(Decoded(ns).msgType, ns.Link.Protocol.MSG_REQUEST, "the extra frame is shown")
    S.StopAnnounce()
end)

test("SendCommand wraps a MsgCommand frame with an advancing seq", function()
    local ns = Fresh()
    local S = ns.Link.Strip
    assert(S.SendCommand({ 5, 6 }))
    local a = assert(Decoded(ns))
    assertEqual(a.msgType, ns.Link.Protocol.MSG_COMMAND)
    assertEqual(BytesToHex(a.payload), "0506")
    assert(S.SendCommand({ 5, 6 }))
    local b = assert(Decoded(ns))
    assertEqual(b.seq, (a.seq + 1) % 256, "seq advances")
    local big = {}
    for i = 1, 65 do big[i] = 0 end
    assertEqual(S.SendCommand(big), false, "over-long payload refused")
end)

test("Show/Hide build one frame and are safe without screen globals", function()
    local ns = Fresh()
    local S = ns.Link.Strip
    -- The two globals Strip's layout math reads are deliberately absent from
    -- the harness, so PixelSize() has to fall back instead of throwing.
    assertEqual(UIParent, nil, "the harness has no UIParent")
    assertEqual(GetPhysicalScreenSize, nil, "nor a physical screen size")

    local created = 0
    local realCreateFrame = _G.CreateFrame
    _G.CreateFrame = function(...) created = created + 1 return realCreateFrame(...) end
    -- pcall so a throw cannot leak the counting wrapper into later specs.
    local ok, err = pcall(function()
        S.Hide() -- before anything has been built at all
        S.Show()
        S.Show()
        S.Hide()
        S.Hide()
        S.Show()
    end)
    _G.CreateFrame = realCreateFrame
    assert(ok, "Show/Hide threw: " .. tostring(err))

    -- A WoW frame can never be destroyed and is never garbage-collected, so
    -- one frame per Show() is a leak that grows for the whole client session
    -- (Link/Probe.lua's header warns about exactly this).
    assertEqual(created, 1, "exactly one frame, however often it is shown")
    assertEqual(S.IsShown(), true, "and shown state follows the last call")
    S.Hide()
    assertEqual(S.IsShown(), false, "hidden again")
end)

local function HelloPayloadHex(ns)
    local f = Decoded(ns)
    -- The nonce half only; the token half is pinned by the SetSessionToken test.
    return f and f.msgType == ns.Link.Protocol.MSG_HELLO and BytesToHex(f.payload):sub(1, 8) or nil
end

test("Start announces while disconnected and stops once connected", function()
    local ns = Fresh()
    local S = ns.Link.Strip
    S.Start(0x0a0b0c0d)
    assertEqual(S.IsAnnouncing(), true, "announcing at start (disconnected)")
    assertEqual(HelloPayloadHex(ns), "0a0b0c0d")
    ns.State.Set({ connected = true })
    assertEqual(S.IsAnnouncing(), false, "stopped on connect")
    local n = S.GetEmitCount()
    WowStub.AdvanceTime(30)
    assertEqual(S.GetEmitCount(), n, "silent while connected")
end)

test("a command sent while connected is not overwritten by a hello tick", function()
    local ns = Fresh()
    local S = ns.Link.Strip
    S.Start(0x0a0b0c0d)
    ns.State.Set({ connected = true })
    assert(S.SendCommand({ 9, 8 }))
    WowStub.AdvanceTime(30)
    local f = assert(Decoded(ns))
    assertEqual(f.msgType, ns.Link.Protocol.MSG_COMMAND, "still the command")
    assertEqual(BytesToHex(f.payload), "0908")
end)

test("losing the connection resumes announcing (companion restart)", function()
    local ns = Fresh()
    local S = ns.Link.Strip
    S.Start(0x0a0b0c0d)
    ns.State.Set({ connected = true })
    ns.State.Set({ connected = false })
    assertEqual(S.IsAnnouncing(), true, "announcing again")
    assertEqual(HelloPayloadHex(ns), "0a0b0c0d")
end)

test("Start while already connected does not announce; Stop unsubscribes", function()
    local ns = Fresh()
    local S = ns.Link.Strip
    ns.State.Set({ connected = true })
    S.Start(1)
    assertEqual(S.IsAnnouncing(), false)
    S.Stop()
    ns.State.Set({ connected = false })
    assertEqual(S.IsAnnouncing(), false, "no longer subscribed")
    S.Start(1)
    S.Start(2) -- restart replaces, never double-subscribes
    assertEqual(HelloPayloadHex(ns), "00000002")
    S.Stop()
    assertEqual(S.IsAnnouncing(), false)
end)

test("an applied Ingest payload sets connected and the announce stops", function()
    local ns = Fresh()
    local S = ns.Link.Strip
    S.Start(0x0a0b0c0d)
    assertEqual(S.IsAnnouncing(), true)
    -- version 1, position (tag 6) = 0 ms
    assert(ns.Link.Ingest.Apply({ 1, 6, 0, 0, 0, 0 }))
    assertEqual(ns.State.Get().connected, true)
    assertEqual(S.IsAnnouncing(), false)
end)

test("64-byte uplink cap refuses rather than truncates", function()
    local ns = Fresh()
    local S = ns.Link.Strip
    local p64, p65 = {}, {}
    for i = 1, 65 do p65[i] = i p64[i] = i end
    p64[65] = nil
    assert(S.SendCommand(p64), "64 bytes fits")
    local before = Flatten(S.CellColors())
    local ok, err = S.SendCommand(p65)
    assertEqual(ok, false)
    assert(err and err:find("65", 1, true), "reason names the size")
    local after = Flatten(S.CellColors())
    for i = 1, #before do assertEqual(after[i], before[i], "unchanged " .. i) end
    -- and the 64-byte frame is whole: it decodes with every payload byte
    local f = assert(Decoded(ns))
    assertEqual(#f.payload, 64, "full payload intact, CRC valid")
    assertEqual(S.EncodeFrame(2, 0, p65), nil, "EncodeFrame refuses too")
end)

-- The hello is nonce(4) + session token(4): the companion compares the token
-- with its own to learn whether this client has already cached its slots.
test("SetSessionToken puts the token in the hello, at once and on later ticks", function()
    local ns = Fresh()
    local S = ns.Link.Strip
    assert(S.Announce(0x01020304))
    assertEqual(BytesToHex(assert(Decoded(ns)).payload), "0102030400000000", "no token yet")
    S.SetSessionToken(0xa1b2c3d4)
    WowStub.AdvanceTime(2)
    assertEqual(BytesToHex(assert(Decoded(ns)).payload), "01020304a1b2c3d4", "token follows the nonce")
    S.SetSessionToken(0)
    WowStub.AdvanceTime(2)
    assertEqual(BytesToHex(assert(Decoded(ns)).payload), "0102030400000000", "and can be cleared")
    S.StopAnnounce()
end)
