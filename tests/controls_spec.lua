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
    WOWIFY_REPO_ROOT .. "/../companion/internal/protocol/testdata/golden.json"))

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
local sent, running, commandResult, withdrawnResult
local function Fresh(stateFields)
    WowStub.Reset()
    WowStub.SetTime(100)
    local ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "State.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    sent, running, commandResult, withdrawnResult = {}, true, true, nil
    ns.Link.Session = {
        IsRunning = function() return running end,
        Command = function(payload, watchKeys, kind)
            sent[#sent + 1] = { hex = HexOf(payload), watch = watchKeys, kind = kind }
            return commandResult, commandResult and (withdrawnResult or 0) or "refused"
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

test("QueueTrack hurries the queue, so the new song shows without the usual wait", function()
    local ns, C = Fresh()
    local hurried = 0
    ns.Link.Session.HurryQueue = function() hurried = hurried + 1 end
    assertEqual(C.QueueTrack("4uLU6hMCjMI75M1A2tKUQC"), true)
    assertEqual(hurried, 1)
    assertEqual(C.QueueTrack("not an id"), false)
    assertEqual(hurried, 1, "nothing sent, nothing hurried")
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

test("the coalescer sends the first push at once and the latest of a burst on the trailing edge", function()
    local now, timers, got = 0, {}, {}
    local C = Fresh().Link.Controls
    local c = C.NewCoalescer(0.15, function() return now end,
        function(wait, fn) timers[#timers + 1] = { at = now + wait, fn = fn } end,
        function(v) got[#got + 1] = v end)
    c.Push(10)
    assertEqual(#got, 1, "the first push goes out at once")
    now = 0.05
    c.Push(20)
    now = 0.07
    c.Push(30)
    assertEqual(#got, 1, "the rest wait")
    assertEqual(#timers, 1, "one timer for the burst")
    assertEqual(math.floor(timers[1].at * 100 + 0.5), 15, "due when the interval is over")
    now = timers[1].at
    timers[1].fn()
    assertEqual(#got, 2)
    assertEqual(got[2], 30, "the latest level")
    now = 1
    c.Push(40)
    assertEqual(got[3], 40, "after a quiet spell it is immediate again")
    assertEqual(#timers, 1, "and arms nothing")
end)

test("SetVolume clamps, moves the bar at once and sends one command per interval", function()
    local ns, C = Fresh({ canVolume = true, volume = 0.5 })
    assertEqual(C.SetVolume(130), true)
    assertEqual(ns.State.Get().volume, 1, "clamped, optimistic")
    assertEqual(#sent, 1)
    assertEqual(sent[1].hex, "0c64", "level 100")
    assertEqual(#sent[1].watch, 0, "nothing watched")
    C.SetVolume(-5)
    C.SetVolume(40)
    assertEqual(ns.State.Get().volume, 0.4, "the bar follows every call")
    assertEqual(#sent, 1, "coalesced")
    WowStub.AdvanceTime(0.2)
    assertEqual(#sent, 2, "one trailing command")
    assertEqual(sent[2].hex, "0c28", "carrying the latest level")
end)

test("SetVolume refuses without the capability, a link or a number", function()
    local ns, C = Fresh({ canVolume = false, volume = 0.5 })
    assertEqual(C.SetVolume(10), false, "no canVolume")
    ns.State.Set({ canVolume = true })
    assertEqual(C.SetVolume("loud"), false)
    ns.State.Set({ connected = false })
    assertEqual(C.SetVolume(10), false, "not connected")
    assertEqual(#sent, 0)
    assertEqual(ns.State.Get().volume, 0.5, "untouched")
end)

test("SetVolume refuses before touching State when the session cannot take a command", function()
    local ns, C = Fresh({ canVolume = true, volume = 0.5 })
    ns.Link.Session.CanCommand = function() return false, "player hidden" end
    local ok, why = C.SetVolume(80)
    assertEqual(ok, false)
    assertEqual(why, "player hidden")
    assertEqual(ns.State.Get().volume, 0.5, "the bar did not move")
    assertEqual(C.HeldVolume(), nil, "nothing held")
    ns.Link.Session.CanCommand = function() return true end
    assertEqual(C.SetVolume(80), true)
    assertEqual(ns.State.Get().volume, 0.8)
end)

test("a commanded volume is held for 2.5 s and answers to older requests do not undo it", function()
    local ns, C = Fresh({ canVolume = true, volume = 0.5 })
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "Link/Library.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Ingest.lua"))("WoWify", ns)
    local function Answer(percent)
        assert(ns.Link.Ingest.Apply({ 1, 1, 1, 6, 0, 0, 0, 5, 0x0A, percent, 0x17, 1 }))
    end
    assertEqual(C.HeldVolume(), nil, "nothing held yet")
    C.SetVolume(60)
    WowStub.AdvanceTime(0.1)
    C.SetVolume(80)
    assertEqual(C.HeldVolume(), 0.8)
    Answer(50) -- an answer to a request shown before the burst
    Answer(60)
    assertEqual(ns.State.Get().volume, 0.8, "stale answers do not move the bar")
    WowStub.AdvanceTime(2.0)
    Answer(60)
    assertEqual(ns.State.Get().volume, 0.8, "still held 2.1 s after the last command")
    C.SetVolume(90) -- extends the hold
    WowStub.AdvanceTime(2.0)
    Answer(10)
    assertEqual(ns.State.Get().volume, 0.9, "held 2.0 s after the newest command")
    WowStub.AdvanceTime(0.6)
    assertEqual(C.HeldVolume(), nil, "released")
    Answer(10)
    assertEqual(ns.State.Get().volume, 0.1, "the next state wins")
end)

local function QueueState(extra)
    local fields = { canQueueEdit = true, queueRev = 9, queueHeldRev = 7,
        queue = { { title = "a" }, { title = "b" }, { title = "c" } } }
    for k, v in pairs(extra or {}) do fields[k] = v end
    return fields
end

test("QueueEdit names the revision of the rows held and hurries the queue", function()
    local ns, C = Fresh(QueueState())
    local hurried = 0
    ns.Link.Session.HurryQueue = function() hurried = hurried + 1 end
    local P = ns.Link.Protocol
    assertEqual(C.QueueEdit(P.QUEUE_OP_MOVE, 2, 0), true)
    assertEqual(sent[1].hex, "0d" .. "03" .. "07" .. "02" .. "00", "move, held rev 7 not 9")
    assertEqual(C.QueueEdit(P.QUEUE_OP_REMOVE, 1), true)
    assertEqual(sent[2].hex, "0d0107" .. "0100")
    assertEqual(C.QueueEdit(P.QUEUE_OP_JUMP, 0), true)
    assertEqual(sent[3].hex, "0d0207" .. "0000")
    assertEqual(C.QueueEdit(P.QUEUE_OP_CLEAR), true)
    assertEqual(sent[4].hex, "0d0407" .. "0000")
    assertEqual(hurried, 4)
end)

test("QueueEdit sends the revision it is given, not the one held now", function()
    local ns, C = Fresh(QueueState())
    local P = ns.Link.Protocol
    ns.State.Set({ queueHeldRev = 8 })
    assertEqual(C.QueueEdit(P.QUEUE_OP_REMOVE, 1, 0, 7), true)
    assertEqual(sent[1].hex, "0d0107" .. "0100", "rev 7 as the menu opened, not 8")
end)

test("QueueEdit refuses what does not fit, and what the player may not do", function()
    local ns, C = Fresh(QueueState())
    local P = ns.Link.Protocol
    assertEqual(C.QueueEdit(P.QUEUE_OP_REMOVE, 3), false, "past the rows")
    assertEqual(C.QueueEdit(P.QUEUE_OP_MOVE, 0, 3), false, "target past the rows")
    assertEqual(C.QueueEdit(P.QUEUE_OP_MOVE, 1, 1), false, "move to itself")
    assertEqual(C.QueueEdit(99, 0), false, "unknown op")
    ns.State.Set({ queueHeldRev = 0 })
    assertEqual(C.QueueEdit(P.QUEUE_OP_CLEAR), false, "no queue held")
    ns.State.Set({ queueHeldRev = 7, canQueueEdit = false })
    assertEqual(C.QueueEdit(P.QUEUE_OP_REMOVE, 0), false, "no capability")
    ns.State.Set({ canQueueEdit = true })
    ns.Link.TogetherWire = { PlayerState = function() return { listening = true, host = "H" } end }
    assertEqual(C.QueueEdit(P.QUEUE_OP_REMOVE, 0), false, "a listener")
    ns.Link.TogetherWire = { PlayerState = function() return nil end }
    assertEqual(C.QueueEdit(P.QUEUE_OP_REMOVE, 0), true, "a host or a solo player")
    ns.State.Set({ connected = false })
    assertEqual(C.QueueEdit(P.QUEUE_OP_REMOVE, 0), false, "not connected")
    assertEqual(#sent, 1)
end)

test("Search sends the command and watches the result revision", function()
    local ns, C = Fresh({ canSearch = true, searchRev = 3 })
    local P = ns.Link.Protocol
    local before = Snapshot(ns)
    assertEqual(C.Search(P.SEARCH_OP_QUERY, 0, "abba"), true)
    assertEqual(#sent, 1, "one command sent")
    assertEqual(sent[1].hex, "0e" .. "01" .. "0000" .. "0004" .. "61626261", "id, op, item, text")
    assertEqual(#sent[1].watch, 1, "one watch key")
    assertEqual(sent[1].watch[1], "searchRev", "the revision of the result set")
    assertEqual(Snapshot(ns), before, "no optimistic change")
    sent = {}
    assertEqual(C.Search(P.SEARCH_OP_ARTIST, 7), true)
    assertEqual(sent[1].hex, "0e" .. "02" .. "0007" .. "0000", "an artist page")
    sent = {}
    assertEqual(C.Search(P.SEARCH_OP_BACK, 0, ""), true)
    assertEqual(sent[1].hex, "0e" .. "03" .. "0000" .. "0000", "back")
end)

test("Search sends the suggest operation with its text", function()
    local ns, C = Fresh({ canSearch = true, searchRev = 3 })
    local P = ns.Link.Protocol
    assertEqual(C.Search(P.SEARCH_OP_SUGGEST, 0, "abba"), true)
    assertEqual(sent[1].hex, "0e" .. "04" .. "0000" .. "0004" .. "61626261", "id, op 4, item, text")
    assertEqual(sent[1].watch[1], "searchRev", "the revision is watched")
    assertEqual(sent[1].kind, "search", "replaces other search commands")
end)

test("Search refuses the suggest operation with an item or with empty text", function()
    local ns, C = Fresh({ canSearch = true })
    local P = ns.Link.Protocol
    assertEqual(C.Search(P.SEARCH_OP_SUGGEST, 2, "abba"), false, "with an item")
    assertEqual(C.Search(P.SEARCH_OP_SUGGEST, 0, ""), false, "empty text")
    assertEqual(#sent, 0, "nothing sent")
end)

test("Search refuses without the capability, without a link, with a bad argument and when refused", function()
    local ns, C = Fresh({ canSearch = false })
    local P = ns.Link.Protocol
    assertEqual(C.Search(P.SEARCH_OP_QUERY, 0, "abba"), false, "cannot search")
    ns.State.Set({ canSearch = true })
    assertEqual(C.Search(P.SEARCH_OP_QUERY, 0, string.rep("a", 59)), false, "too long")
    assertEqual(C.Search(P.SEARCH_OP_QUERY, 3, "a"), false, "query with an item")
    assertEqual(C.Search(9, 0, ""), false, "unknown op")
    commandResult = false
    assertEqual(C.Search(P.SEARCH_OP_QUERY, 0, "abba"), false, "refused by the session")
    commandResult = true
    ns.State.Set({ connected = false })
    assertEqual(C.Search(P.SEARCH_OP_QUERY, 0, "abba"), false, "not connected")
    running = false
    ns.State.Set({ connected = true })
    assertEqual(C.Search(P.SEARCH_OP_QUERY, 0, "abba"), false, "link not running")
    assertEqual(#sent, 1, "only the refused one reached the session")
end)

test("Search commands replace each other while waiting, and say how many were replaced", function()
    local ns, C = Fresh({ canSearch = true })
    local P = ns.Link.Protocol
    withdrawnResult = 2
    local ok, withdrawn = C.Search(P.SEARCH_OP_QUERY, 0, "abba")
    assertEqual(ok, true)
    assertEqual(withdrawn, 2)
    assertEqual(sent[1].kind, "search", "one kind for every search command")
end)

test("SearchPlay sends the golden shape, watches nothing and names the set's revision", function()
    local ns, C = Fresh({ canSearch = true, searchRev = 9 })
    local P = ns.Link.Protocol
    local before = Snapshot(ns)
    assertEqual(C.SearchPlay(9, 4, nil, P.SEARCH_ACT_PLAY), true)
    assertEqual(sent[1].hex, "0f" .. "09" .. "0004" .. "ffff" .. "01", "id, rev, item, from the top, play")
    assertEqual(#sent[1].watch, 0, "nothing to watch")
    assertEqual(Snapshot(ns), before, "no optimistic change")
    sent = {}
    assertEqual(C.SearchPlay(9, 300, 12, P.SEARCH_ACT_QUEUE), true)
    assertEqual(sent[1].hex, "0f" .. "09" .. "012c" .. "000c" .. "02", "a song of an opened list, queued")
end)

test("SearchPlay refuses a changed set, a listener, no capability, bad arguments and no link", function()
    local ns, C = Fresh({ canSearch = true, searchRev = 9 })
    local P = ns.Link.Protocol
    assertEqual(C.SearchPlay(8, 0, nil, P.SEARCH_ACT_PLAY), false, "an older set")
    assertEqual(C.SearchPlay(9, -1, nil, P.SEARCH_ACT_PLAY), false, "negative row")
    assertEqual(C.SearchPlay(9, 0, nil, 7), false, "unknown action")
    ns.Link.TogetherWire = { PlayerState = function() return { listening = true, host = "H" } end }
    assertEqual(C.SearchPlay(9, 0, nil, P.SEARCH_ACT_PLAY), false, "a listener")
    ns.Link.TogetherWire = { PlayerState = function() return nil end }
    ns.State.Set({ canSearch = false })
    assertEqual(C.SearchPlay(9, 0, nil, P.SEARCH_ACT_PLAY), false, "no capability")
    ns.State.Set({ canSearch = true, connected = false })
    assertEqual(C.SearchPlay(9, 0, nil, P.SEARCH_ACT_PLAY), false, "not connected")
    ns.State.Set({ connected = true })
    assertEqual(C.SearchPlay(9, 0, nil, P.SEARCH_ACT_PLAY), true, "a host or a solo player")
    assertEqual(#sent, 1)
end)
