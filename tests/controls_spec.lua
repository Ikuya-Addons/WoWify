-- tests/controls_spec.lua -- spec for addon/WoWify/Link/Controls.lua: each player
-- control sends its golden command payload through Session.Command, applies
-- its optimistic State change first, and leaves State untouched when refused.
-- The payloads are the "commands" section of the SAME golden.json the Go suite
-- reads (same loader as tests/protocol_spec.lua).

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

-- Minimal JSON reader, as in tests/protocol_spec.lua.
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
                pos = pos + 1
                t[k] = value()
                skip()
                local d = text:sub(pos, pos)
                pos = pos + 1
                if d == "}" then return t end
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
            end
        elseif c == '"' then
            return str()
        end
        local lit = text:match("^[%w%.%-+]+", pos)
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

local golden = ParseJSON(ReadFile(
    WOWIFY_REPO_ROOT .. "/companion/internal/protocol/testdata/golden.json"))

local function HexOf(bytes)
    local t = {}
    for i = 1, #bytes do t[i] = ("%02x"):format(bytes[i]) end
    return table.concat(t)
end

-- Golden hex by command name.
local HEX = {}
for _, c in ipairs(golden.commands) do HEX[c.name] = c.hex end
for _, c in ipairs(golden.listen.commands) do HEX[c.name] = c.hex end

-- Fresh State + Protocol + Controls with a recording fake Session.
local sent, running, commandResult
local function Fresh(stateFields)
    WowStub.Reset()
    WowStub.SetTime(100)
    local ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "State.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    sent, running, commandResult = {}, true, true
    ns.Link.Session = {
        IsRunning = function() return running end,
        Command = function(payload, watchKeys)
            sent[#sent + 1] = { hex = HexOf(payload), watch = watchKeys }
            return commandResult
        end,
    }
    assert(loadfile(base .. "Link/Controls.lua"))("WoWify", ns)
    local fields = { connected = true, playing = true, position = 10, positionAt = 90,
        duration = 200, shuffle = false, repeatMode = "off" }
    for k, v in pairs(stateFields or {}) do fields[k] = v end
    ns.State.Set(fields)
    return ns, ns.Link.Controls
end

local function Snapshot(ns)
    local s = ns.State.Get()
    return table.concat({ tostring(s.playing), tostring(s.position), tostring(s.positionAt),
        tostring(s.shuffle), tostring(s.repeatMode), tostring(s.connected) }, "|")
end

local function AssertSentOne(hex)
    assertEqual(#sent, 1, "one command sent")
    assertEqual(sent[1].hex, hex, "payload")
    assertEqual(#sent[1].watch, 1, "one watch key")
    assertEqual(sent[1].watch[1], "positionAt", "watches positionAt")
end

test("Play sends the golden payload and sets playing", function()
    local ns, C = Fresh({ playing = false })
    assertEqual(C.Play(), true)
    AssertSentOne(HEX["play"])
    assertEqual(ns.State.Get().playing, true)
    assertEqual(ns.State.Get().positionAt, 100, "positionAt stamped")
end)

test("Pause sends the golden payload and freezes the position", function()
    local ns, C = Fresh()
    assertEqual(C.Pause(), true)
    AssertSentOne(HEX["pause"])
    local s = ns.State.Get()
    assertEqual(s.playing, false)
    assertEqual(s.position, 20, "10 + (100 - 90) extrapolated")
    assertEqual(s.positionAt, 100)
end)

test("Next and Prev send their payloads with no optimistic change", function()
    local ns, C = Fresh()
    local before = Snapshot(ns)
    assertEqual(C.Next(), true)
    AssertSentOne(HEX["next"])
    assertEqual(Snapshot(ns), before)
    sent = {}
    assertEqual(C.Prev(), true)
    AssertSentOne(HEX["prev"])
    assertEqual(Snapshot(ns), before)
end)

test("Seek(90) sends 0500015f90 and sets position", function()
    local ns, C = Fresh()
    assertEqual(C.Seek(90), true)
    AssertSentOne(HEX["seek 90000"])
    assertEqual(HEX["seek 90000"], "0500015f90")
    assertEqual(ns.State.Get().position, 90)
    assertEqual(ns.State.Get().positionAt, 100)
end)

test("Seek(0) sends the golden seek 0 payload", function()
    local _, C = Fresh()
    assertEqual(C.Seek(0), true)
    AssertSentOne(HEX["seek 0"])
end)

test("Seek clamps to 0..duration", function()
    local ns, C = Fresh({ duration = 200 })
    assertEqual(C.Seek(-5), true)
    assertEqual(sent[1].hex, HEX["seek 0"], "negative clamps to 0")
    assertEqual(ns.State.Get().position, 0)
    sent = {}
    assertEqual(C.Seek(999), true)
    assertEqual(sent[1].hex, "05" .. ("%08x"):format(200000), "above duration clamps to duration")
    assertEqual(ns.State.Get().position, 200)
end)

test("Seek with unknown duration clamps only at 0 below", function()
    local ns, C = Fresh()
    ns.State.Set({ duration = ns.State.CLEAR })
    assertEqual(C.Seek(90), true)
    assertEqual(sent[1].hex, "0500015f90")
    assertEqual(C.Seek(-1), true)
    assertEqual(sent[2].hex, "0500000000")
end)

test("Seek rounds seconds to whole milliseconds", function()
    local _, C = Fresh()
    assertEqual(C.Seek(1.2346), true)
    assertEqual(sent[1].hex, "05" .. ("%08x"):format(1235))
end)

test("Seek rejects a non-number and sends nothing", function()
    local ns, C = Fresh()
    local before = Snapshot(ns)
    local ok, reason = C.Seek("soon")
    assertEqual(ok, false)
    assert(type(reason) == "string")
    assertEqual(#sent, 0)
    assertEqual(Snapshot(ns), before)
end)

test("SetShuffle sends the golden payloads and flips the field", function()
    local ns, C = Fresh()
    assertEqual(C.SetShuffle(true), true)
    AssertSentOne(HEX["shuffle on"])
    assertEqual(ns.State.Get().shuffle, true)
    sent = {}
    assertEqual(C.SetShuffle(false), true)
    assertEqual(sent[1].hex, "0600")
    assertEqual(ns.State.Get().shuffle, false)
end)

test("SetRepeat sends the golden payloads and sets the mode", function()
    local ns, C = Fresh()
    assertEqual(C.SetRepeat("one"), true)
    AssertSentOne(HEX["repeat one"])
    assertEqual(ns.State.Get().repeatMode, "one")
    sent = {}
    assertEqual(C.SetRepeat("all"), true)
    assertEqual(sent[1].hex, "0701")
    sent = {}
    assertEqual(C.SetRepeat("off"), true)
    assertEqual(sent[1].hex, "0700")
    assertEqual(ns.State.Get().repeatMode, "off")
end)

test("SetRepeat('bogus') returns false, sends nothing, leaves State alone", function()
    local ns, C = Fresh()
    local before = Snapshot(ns)
    local ok, reason = C.SetRepeat("bogus")
    assertEqual(ok, false)
    assert(type(reason) == "string")
    assertEqual(#sent, 0)
    assertEqual(Snapshot(ns), before)
end)

test("a refusal by the pre-check leaves State untouched and sends nothing", function()
    local ns, C = Fresh()
    local before
    local calls = {
        function() return C.Play() end, function() return C.Pause() end,
        function() return C.Next() end, function() return C.Prev() end,
        function() return C.Seek(50) end, function() return C.SetShuffle(true) end,
        function() return C.SetRepeat("all") end,
    }
    before = Snapshot(ns)
    running = false
    for i, call in ipairs(calls) do
        local ok, reason = call()
        assertEqual(ok, false, "not running refuses #" .. i)
        assert(type(reason) == "string", "reason #" .. i)
    end
    assertEqual(Snapshot(ns), before, "State untouched when the link is not running")
    running = true
    ns.State.Set({ connected = false })
    before = Snapshot(ns)
    for i, call in ipairs(calls) do
        local ok = call()
        assertEqual(ok, false, "not connected refuses #" .. i)
    end
    assertEqual(Snapshot(ns), before)
    assertEqual(#sent, 0)
end)

test("a Command refusal rolls the optimistic change back", function()
    local ns, C = Fresh()
    local before = Snapshot(ns)
    commandResult = false
    local calls = {
        function() return C.Play() end, function() return C.Pause() end,
        function() return C.Seek(50) end, function() return C.SetShuffle(true) end,
        function() return C.SetRepeat("all") end, function() return C.Next() end,
    }
    for i, call in ipairs(calls) do
        local ok = call()
        assertEqual(ok, false, "refused #" .. i)
        assertEqual(Snapshot(ns), before, "State restored after #" .. i)
    end
end)

test("Seek with unknown duration clamps at 0xFFFFFFFF ms above", function()
    local ns, C = Fresh()
    ns.State.Set({ duration = ns.State.CLEAR })
    assertEqual(C.Seek(1e10), true)
    assertEqual(sent[1].hex, "05ffffffff")
    assertEqual(ns.State.Get().position, 0xFFFFFFFF / 1000)
end)

test("SetLike sends the golden payloads and flips the heart at once", function()
    local ns, C = Fresh({ liked = false })
    assertEqual(C.SetLike(true), true)
    AssertSentOne(HEX["like on"])
    assertEqual(ns.State.Get().liked, true, "optimistic")
    sent = {}
    assertEqual(C.SetLike(false), true)
    assertEqual(sent[1].hex, HEX["like off"])
    assertEqual(sent[1].hex, "0800", "arg 0")
    assertEqual(ns.State.Get().liked, false, "optimistic")
end)

test("SetLike undoes its flip when the send is refused", function()
    local ns, C = Fresh({ liked = false })
    commandResult = false
    local ok = C.SetLike(true)
    assertEqual(ok, false)
    assertEqual(ns.State.Get().liked, false, "heart back")
end)

test("SetLike refuses while disconnected or with a non-boolean", function()
    local ns, C = Fresh({ liked = false })
    local ok, reason = C.SetLike("yes")
    assertEqual(ok, false)
    assert(type(reason) == "string")
    ns.State.Set({ connected = false })
    assertEqual(C.SetLike(true), false, "disconnected")
    assertEqual(#sent, 0, "nothing sent")
    assertEqual(ns.State.Get().liked, false, "heart untouched")
end)

test("PlayList sends the golden payload, patches nothing and watches nothing", function()
    local ns, C = Fresh({ libraryRev = 7, library = { rev = 7, total = 400, rows = {} } })
    local before = Snapshot(ns)
    assertEqual(C.PlayList(300, 4), true)
    assertEqual(#sent, 1, "one command sent")
    assertEqual(sent[1].hex, "09" .. "07" .. "012c" .. "0004", "id, rev, item, track")
    assertEqual(#sent[1].watch, 0, "nothing to watch")
    assertEqual(Snapshot(ns), before, "no optimistic change")
end)

test("PlayList without a song starts from the top", function()
    local _, C = Fresh({ libraryRev = 7, library = { rev = 7, total = 400, rows = {} } })
    assertEqual(C.PlayList(2), true)
    assertEqual(sent[1].hex, "09" .. "07" .. "0002" .. "ffff", "from the top")
end)

test("PlayList sends the revision its rows came from, not a newer one", function()
    local ns, C = Fresh({ libraryRev = 7, library = { rev = 7, total = 400, rows = {} } })
    ns.State.Set({ libraryRev = 8 }) -- announced, but the rows on screen are still revision 7's
    assertEqual(C.PlayList(2, 0), true)
    assertEqual(sent[1].hex, "09" .. "07" .. "0002" .. "0000")
end)

test("PlayList refuses bad arguments, no library, no link, and a refused send", function()
    local ns, C = Fresh({ libraryRev = 7, library = { rev = 7, total = 400, rows = {} } })
    assertEqual(C.PlayList(-1), false, "negative item")
    assertEqual(C.PlayList(1.5), false, "fractional item")
    assertEqual(C.PlayList(1, -2), false, "negative song")
    local library = ns.State.Get().library
    ns.State.Set({ library = ns.State.CLEAR })
    assertEqual(C.PlayList(1), false, "no library")
    ns.State.Set({ library = library, connected = false })
    assertEqual(C.PlayList(1), false, "not connected")
    ns.State.Set({ connected = true })
    commandResult = false
    assertEqual(C.PlayList(1), false, "refused by the session")
    assertEqual(#sent, 1, "only the refused attempt reached the session")
end)

test("PlayTrack sends the golden payload with the position in milliseconds, patches nothing", function()
    local ns, C = Fresh()
    local before = Snapshot(ns)
    assertEqual(C.PlayTrack("4uLU6hMCjMI75M1A2tKUQC", 90), true)
    assertEqual(#sent, 1, "one command sent")
    assertEqual(sent[1].hex, HEX["play track from 90000"], "payload")
    assertEqual(#sent[1].watch, 0, "nothing to watch")
    assertEqual(Snapshot(ns), before, "no optimistic change")
    assertEqual(C.PlayTrack("4uLU6hMCjMI75M1A2tKUQC"), true)
    assertEqual(sent[2].hex, HEX["play track from 0"], "no position starts at the top")
    assertEqual(C.PlayTrack("4uLU6hMCjMI75M1A2tKUQC", 0.0004), true)
    assertEqual(sent[3].hex, HEX["play track from 0"], "rounded to the millisecond")
end)

test("QueueTrack sends the golden payload and patches nothing", function()
    local ns, C = Fresh()
    local before = Snapshot(ns)
    assertEqual(C.QueueTrack("4uLU6hMCjMI75M1A2tKUQC"), true)
    assertEqual(#sent, 1)
    assertEqual(sent[1].hex, HEX["queue track"], "payload")
    assertEqual(#sent[1].watch, 0, "nothing to watch")
    assertEqual(Snapshot(ns), before)
end)

test("PlayTrack and QueueTrack refuse bad ids, bad positions, no link and a refused send", function()
    local ns, C = Fresh()
    assertEqual(C.PlayTrack("short", 1), false, "bad id")
    assertEqual(C.PlayTrack(nil, 1), false, "no id")
    assertEqual(C.QueueTrack("spotify:track:4uLU6hMCjMI75M1A2t"), false, "an address is not an id")
    assertEqual(C.PlayTrack("4uLU6hMCjMI75M1A2tKUQC", -1), false, "negative position")
    assertEqual(C.PlayTrack("4uLU6hMCjMI75M1A2tKUQC", "x"), false, "text position")
    assertEqual(C.PlayTrack("4uLU6hMCjMI75M1A2tKUQC", 0 / 0), false, "NaN position")
    assertEqual(#sent, 0, "nothing reached the session")
    ns.State.Set({ connected = false })
    assertEqual(C.PlayTrack("4uLU6hMCjMI75M1A2tKUQC", 1), false, "not connected")
    assertEqual(C.QueueTrack("4uLU6hMCjMI75M1A2tKUQC"), false, "not connected")
    ns.State.Set({ connected = true })
    commandResult = false
    assertEqual(C.PlayTrack("4uLU6hMCjMI75M1A2tKUQC", 1), false, "refused by the session")
    assertEqual(C.QueueTrack("4uLU6hMCjMI75M1A2tKUQC"), false, "refused by the session")
    assertEqual(#sent, 2, "only the refused attempts reached the session")
end)
