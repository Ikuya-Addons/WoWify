-- tests/session_spec.lua -- spec for addon/WoWify/Link/Session.lua: the wiring
-- of Reader + Ingest + Strip, the slot counter and its persistence, restart
-- detection, the staleness timeout, requests and command repeats. A Lua
-- "companion" answers by putting slot bodies into the stub's font files
-- (tests/wowstub.lua), so the whole addon side of the downlink -- the real
-- Probe included -- runs end to end.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local POOL = 400 -- slots that exist in the fake client unless a test says otherwise

local STRINGS = {
    WOWIFY_LINK_NONCE = "nonce %s",
    WOWIFY_LINK_POOL_MISSING = "pool missing",
    WOWIFY_LINK_EXHAUSTED = "exhausted",
}

-- Loads the link stack into a new namespace WITHOUT touching the fake client:
-- this is a /reload. `db` is the SavedVariables table that survives it.
local function Load(db)
    local ns = { Link = {}, L = STRINGS, db = db }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "State.lua"))("WoWify", ns)
    assert(loadfile(base .. "Views.lua"))("WoWify", ns)
    local files = { "Protocol", "Probe", "Reader", "Library", "Search", "Lyrics", "Ingest", "Strip", "Session" }
    for _, f in ipairs(files) do
        assert(loadfile(base .. "Link/" .. f .. ".lua"))("WoWify", ns)
    end
    return ns
end

-- A new client session: fresh fake client, `pool` empty slot files, new
-- SavedVariables. Returns ns, db (the second value was the old fake disk; the
-- helpers below ignore it), nil, print.
local printed
local function Fresh(pool)
    WowStub.Reset()
    WowStub.SetTime(100)
    local db = {}
    local ns = Load(db)
    for slot = 1, pool or POOL do
        WowStub.SetFontFile(ns.Link.Reader.SlotPath(slot), true)
    end
    return ns, db, nil, print
end

local function Done() end -- print is no longer captured globally; kept so call sites stay simple

local function Flatten(cells)
    local t = {}
    for _, c in ipairs(cells) do t[#t + 1] = c[1] t[#t + 1] = c[2] t[#t + 1] = c[3] end
    return t
end

-- The protocol frame currently on the strip, or nil when idle/undecodable.
local function OnStrip(ns)
    local bytes = Flatten(ns.Link.Strip.CellColors())
    local _, _, _, _, len = ns.Link.Protocol.DecodeHeader(bytes)
    if not len then return nil end
    local trimmed = {}
    for i = 1, 8 + len do trimmed[i] = bytes[i] end
    return ns.Link.Protocol.DecodeFrame(trimmed)
end

local function GenOf(frame)
    local p = frame.payload
    return ((p[1] * 256 + p[2]) * 256 + p[3]) * 256 + p[4]
end

local function Str(tag, s)
    local b = { tag, math.floor(#s / 256), #s % 256 }
    for i = 1, #s do b[#b + 1] = s:byte(i) end
    return b
end
local function Ms(tag, secs)
    local v = secs * 1000
    return { tag, math.floor(v / 16777216) % 256, math.floor(v / 65536) % 256,
             math.floor(v / 256) % 256, v % 256 }
end
local function Body(title, playing, position, duration)
    local b = { 1, 0x01, playing and 1 or 0 }
    for _, part in ipairs({ Str(0x02, title), Ms(0x06, position), Ms(0x05, duration) }) do
        for _, v in ipairs(part) do b[#b + 1] = v end
    end
    return b
end

-- A slot body: the 8-byte prefix, then `frame` if there is one.
local function SlotBody(ns, kind, slot, nonce, frame)
    local P = ns.Link.Protocol
    local n = tonumber(nonce, 16)
    local body = { kind, math.floor(slot / 256), slot % 256,
        math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256 }
    body[8] = P.CRC8(body)
    for _, b in ipairs(frame or {}) do body[#body + 1] = b end
    return body
end

local function StateFrame(ns, body, seq, index, count)
    local P = ns.Link.Protocol
    local bytes = { P.MAGIC0, P.MAGIC1, P.MSG_STATE, seq or 1, index or 0, count or 1, #body }
    for _, b in ipairs(body) do bytes[#bytes + 1] = b end
    bytes[#bytes + 1] = P.CRC8(bytes)
    return bytes
end

-- The companion's side: one STATE frame into slot `gen`.
local function Answer(ns, _, nonce, gen, body)
    WowStub.SetFontData(ns.Link.Reader.SlotPath(gen),
        SlotBody(ns, ns.Link.Protocol.SLOT_KIND_FRAME, gen, nonce, StateFrame(ns, body)))
end

-- The companion's "nothing changed" answer (companion link.Writer.SendNoChange).
local function AnswerNoChange(ns, _, nonce, gen)
    WowStub.SetFontData(ns.Link.Reader.SlotPath(gen),
        SlotBody(ns, ns.Link.Protocol.SLOT_KIND_NO_CHANGE, gen, nonce))
end

-- A multi-chunk STATE message: chunk k lands in slot gen+k, exactly as the
-- companion writer places it.
local function AnswerChunked(ns, _, nonce, gen, bodies)
    for k = 1, #bodies do
        WowStub.SetFontData(ns.Link.Reader.SlotPath(gen + k - 1),
            SlotBody(ns, ns.Link.Protocol.SLOT_KIND_FRAME, gen + k - 1, nonce,
                StateFrame(ns, bodies[k], 9, k - 1, #bodies)))
    end
end

-- The companion's session sentinel.
local function WriteSession(ns, token)
    WowStub.SetFontData(ns.Link.Reader.SessionPath(),
        SlotBody(ns, ns.Link.Protocol.SLOT_KIND_SESSION, 0, token))
end

local function Step(seconds, dt)
    for _ = 1, seconds / (dt or 0.25) do WowStub.AdvanceTime(dt or 0.25) end
end

-- Runs `seconds` with a companion that watches the strip 20 times a second and
-- calls answer(slot) for each request it has not seen before -- inside the
-- reader's READ_DELAY, as the real one must be. Stops early when `stop()` is
-- true. Returns the slots it saw, in order.
local function Run(ns, seconds, answer, stop)
    local seen, order = {}, {}
    for _ = 1, seconds * 20 do
        WowStub.AdvanceTime(0.05)
        local f = OnStrip(ns)
        if f and f.msgType == ns.Link.Protocol.MSG_REQUEST and not seen[GenOf(f)] then
            seen[GenOf(f)] = true
            order[#order + 1] = GenOf(f)
            answer(GenOf(f))
        end
        if stop and stop() then break end
    end
    return order
end

-- Runs fn with print captured; returns the lines. The capture cannot leak: the
-- runner prints through _G.print, so a leaked one would silence the suite.
local function Capture(fn)
    local lines, realPrint = {}, _G.print
    _G.print = function(...) lines[#lines + 1] = table.concat({ ... }, " ") end
    local ok, err = pcall(fn)
    _G.print = realPrint
    assert(ok, tostring(err))
    return lines
end

local function Count(list, value)
    local n = 0
    for _, v in ipairs(list) do if v == value then n = n + 1 end end
    return n
end

test("Start wires reader, ingest, strip and announces the nonce", function()
    local ns, _, _, realPrint = Fresh()
    local S = ns.Link.Session
    printed = {}
    _G.print = function(...) printed[#printed + 1] = table.concat({ ... }, " ") end
    -- pcall so that a throw inside Start cannot leave the capture installed:
    -- the runner prints through _G.print, so a leaked capture silences the
    -- whole rest of the suite instead of reporting this one failure.
    local ok, nonce = pcall(S.Start, "0badcafe")
    _G.print = realPrint
    assert(ok, tostring(nonce))
    assertEqual(nonce, "0badcafe", "nonce returned")
    assertEqual(S.GetNonce(), "0badcafe", "nonce kept")
    assertEqual(ns.Link.Strip.IsShown(), true, "strip shown")
    assertEqual(ns.Link.Strip.IsAnnouncing(), true, "announcing while disconnected")
    assertEqual(OnStrip(ns).msgType, ns.Link.Protocol.MSG_HELLO, "hello on the strip first")
    assertEqual(printed[1], "nonce 0badcafe", "nonce printed for the user")
    S.Stop()
end)

test("a drawn nonce is 8 hex digits", function()
    local ns, _, _, realPrint = Fresh()
    local nonce = ns.Link.Session.Start()
    Done(realPrint)
    assert(nonce:match("^%x%x%x%x%x%x%x%x$"), nonce)
    ns.Link.Session.Stop()
end)

test("disconnected: the strip says hello and asks for slot 1, then backs off", function()
    local ns, _, _, realPrint = Fresh()
    ns.Link.Session.Start("0badcafe")
    Done(realPrint)
    local P = ns.Link.Protocol
    assertEqual(OnStrip(ns).msgType, P.MSG_HELLO, "t0 hello")
    WowStub.AdvanceTime(1)
    local f = OnStrip(ns)
    assertEqual(f.msgType, P.MSG_REQUEST, "t1 request")
    assertEqual(GenOf(f), 1, "the first slot of a client session is 1")
    WowStub.AdvanceTime(1)
    assertEqual(OnStrip(ns).msgType, P.MSG_HELLO, "t2 hello again")
    -- Every request spends a slot, so they thin out: 3, 6, 12, 24 ... s apart.
    local at, last = {}, nil
    for _ = 1, 400 do -- 100 s
        WowStub.AdvanceTime(0.25)
        local g = OnStrip(ns)
        if g and g.msgType == P.MSG_REQUEST and GenOf(g) ~= last then
            last = GenOf(g)
            at[#at + 1] = GetTime()
            assertEqual(last, #at + 1, "a counter, not a clock")
        end
    end
    assertEqual(#at >= 4 and #at <= 6, true, "a handful of requests in 100 s, got " .. #at)
    for i = 2, #at do
        assertEqual(at[i] - at[i - 1] >= (at[i - 1] - (at[i - 2] or (at[1] - 3))), true,
            "the gaps never shrink")
    end
    assertEqual(at[#at] - at[#at - 1] >= 24, true, "and are long by the end")
    ns.Link.Session.Stop()
end)

test("a request names a generation the reader then reads: end to end", function()
    local ns, disk, _, realPrint = Fresh()
    ns.Link.Session.Start("0badcafe")
    Done(realPrint)
    WowStub.AdvanceTime(1)
    local gen = GenOf(OnStrip(ns))
    Answer(ns, disk, "0badcafe", gen, Body("Elwynn Morning", true, 3, 40))
    Step(3)
    local state = ns.State.Get()
    assertEqual(state.connected, true, "connected")
    assertEqual(state.title, "Elwynn Morning", "title")
    assertEqual(state.position, 3, "position")
    assertEqual(ns.Link.Strip.IsAnnouncing(), false, "announce stopped by connected")
    ns.Link.Session.Stop()
end)

local function Connected(ns, disk)
    ns.Link.Session.Start("0badcafe")
    WowStub.AdvanceTime(1)
    Answer(ns, disk, "0badcafe", GenOf(OnStrip(ns)), Body("A", true, 0, 100))
    Step(3)
    assertEqual(ns.State.Get().connected, true, "precondition: connected")
end

test("connecting triggers a request", function()
    local ns, disk, _, realPrint = Fresh()
    Connected(ns, disk)
    Done(realPrint)
    assert(ns.Link.Session.Stats().requests >= 2, "hello-phase request plus the on-connect one")
    ns.Link.Session.Stop()
end)

test("heartbeat: a request every 3 s while connected", function()
    local ns, disk, _, realPrint = Fresh()
    Connected(ns, disk)
    Done(realPrint)
    assertEqual(ns.Link.Session.HEARTBEAT_SECONDS, 3, "the slot budget's rate")
    local before = ns.Link.Session.Stats().requests
    -- Answer each one so the reader never holds a request and back-pressure
    -- never suppresses a heartbeat.
    Run(ns, 12, function(slot) AnswerNoChange(ns, disk, "0badcafe", slot) end)
    local sent = ns.Link.Session.Stats().requests - before
    assertEqual(sent >= 3 and sent <= 5, true, "about one heartbeat every 3 s, got " .. sent)
    ns.Link.Session.Stop()
end)

-- The Critical from the final review. 24 probes at 0.1 s is 240 probes/s,
-- and a ~109-byte state body is 936 bit probes: 3.9 s per frame against a
-- heartbeat measured in seconds, so the reader could never keep up.
test("the reader is polled once per rendered frame", function()
    local ns, _, _, realPrint = Fresh()
    ns.Link.Session.Start("0badcafe")
    Done(realPrint)
    local polls = 0
    local orig = ns.Link.Reader.PollOnce
    ns.Link.Reader.PollOnce = function() polls = polls + 1 return orig() end
    WowStub.AdvanceTime(0.1) -- six frames at 60 fps
    assertEqual(polls >= 5, true, "polled every frame, got " .. polls .. " in 0.1 s")
    ns.Link.Session.Stop()
    local after = polls
    WowStub.AdvanceTime(1)
    assertEqual(polls, after, "and not at all once the session is stopped")
    -- Polling must come BACK on a restart. Stop() hides the driver frame (that
    -- is what stops OnUpdate in the client), so Start() has to show it again;
    -- a missing Show() is invisible here unless this is asserted, because a
    -- freshly created stub frame is already shown. Stop -> Start
    -- is a routine user path: every /wowify demo toggle goes through it, and
    -- without this the link would never poll again after the first toggle.
    ns.Link.Session.Start("0badcaff")
    WowStub.AdvanceTime(0.1)
    assert(polls > after + 4, "polling resumes after a restart, got " .. (polls - after))
    ns.Link.Session.Stop()
end)

-- Every Claim caller discards the refusal, so if a generation is
-- ever asked for twice the request still goes out on the strip and nothing
-- watches for its answer. Unreachable in production (every real Start draws a
-- fresh nonce) but a live trap for a fixed one, so it needs a diagnostic.
test("a generation asked for twice is refused, counted, and not watched", function()
    local ns, _, _, realPrint = Fresh()
    ns.Link.Session.Start("0badcafe")
    Done(realPrint)
    assertEqual(ns.Link.Reader.Expect(7), true, "first claim accepted")
    assertEqual(ns.Link.Reader.Stats().refused, 0, "nothing refused yet")
    local ok, reason = ns.Link.Reader.Expect(7)
    assertEqual(ok, false, "the same generation is refused")
    assertEqual(reason, "slot already used", "with a reason")
    assertEqual(ns.Link.Reader.Stats().refused, 1, "and counted, so /wowify debug shows it")
    assertEqual(ns.Link.Session.Stats().refused, 1, "surfaced through Session.Stats")
    ns.Link.Session.Stop()
end)

-- The request queue had no bound and no relation to read time, so
-- requests outran reads, the companion swept generations the reader had not
-- reached, and the queue head became permanently unanswerable: connected went
-- false and never came back for the rest of the client session.
test("one request in flight: a request is refused while the reader has one", function()
    local ns, disk, _, realPrint = Fresh()
    ns.Link.Session.Start("0badcafe")
    Done(realPrint)
    WowStub.AdvanceTime(1)
    AnswerNoChange(ns, disk, "0badcafe", GenOf(OnStrip(ns)))
    Step(1)
    assertEqual(ns.State.Get().connected, true, "connected")
    assertEqual(ns.Link.Reader.HasPending(), true, "the on-connect request is in flight")
    local before = ns.Link.Session.Stats().requests
    assertEqual(ns.Link.Session.Request(), false, "refused")
    assertEqual(ns.Link.Session.Stats().requests, before, "a refusal allocates no generation")
    Step(0.25)
    assertEqual(ns.Link.Reader.HasPending(), true, "still unanswered")
    assertEqual(ns.Link.Session.Stats().requests, before, "and no heartbeat slipped past")
    ns.Link.Session.Stop()
end)

test("a suppressed heartbeat retries as soon as the reader is free", function()
    local ns, disk, _, realPrint = Fresh()
    ns.Link.Session.Start("0badcafe")
    Done(realPrint)
    WowStub.AdvanceTime(1)
    AnswerNoChange(ns, disk, "0badcafe", GenOf(OnStrip(ns)))
    Step(1)
    local before = ns.Link.Session.Stats().requests
    -- Hold the reader busy well past the moment the heartbeat falls due.
    local busyUntil = GetTime() + 6
    local orig = ns.Link.Reader.HasPending
    ns.Link.Reader.HasPending = function() return GetTime() < busyUntil or orig() end
    local asked
    for _ = 1, 100 do
        WowStub.AdvanceTime(0.1)
        if ns.Link.Session.Stats().requests > before then asked = GetTime() break end
    end
    assert(asked, "the suppressed heartbeat did go out in the end")
    assertEqual(asked >= busyUntil, true, "and not while the reader was busy")
    -- Tick retries every 0.5 s and a refusal must NOT push nextHeartbeatAt
    -- forward, or each refusal would delay the retry by a whole heartbeat.
    assertEqual(asked - busyUntil <= 1, true, "asked within a tick of the reader freeing up")
    ns.Link.Session.Stop()
end)

test("a track predicted to have ended triggers a request", function()
    local ns, disk, _, realPrint = Fresh()
    ns.Link.Session.Start("0badcafe")
    WowStub.AdvanceTime(1)
    Answer(ns, disk, "0badcafe", GenOf(OnStrip(ns)), Body("A", true, 0, 12))
    Step(3)
    Done(realPrint)
    local before = ns.Link.Session.Stats().requests
    ns.State.Set({ positionAt = GetTime() - 11, position = 0 }) -- 11 s into a 12 s track... then 1 s more
    Step(1.5)
    assert(ns.Link.Session.Stats().requests > before, "asked as the track ended")
    ns.Link.Session.Stop()
end)

test("staleness: the companion's placing of row pictures is forgotten with the link", function()
    local ns, disk, _, realPrint = Fresh()
    Connected(ns, disk)
    Done(realPrint)
    ns.Link.Library.Apply = function() return true end
    local P = ns.Link.Protocol
    assert(ns.Link.Ingest.ApplyList({ P.LIST_COVERS, 0, 2, 0, P.ROW_PLACES, 0, 0, 0, 0, 1, 0, 0 }))
    assertEqual(ns.Link.Ingest.RowPlacesKnown(), true, "known while linked")
    Step(17)
    assertEqual(ns.State.Get().connected, false, "stale")
    assertEqual(ns.Link.Ingest.RowPlacesKnown(), false, "forgotten")
    ns.Link.Session.Stop()
end)

test("staleness: connected drops after 15 s of silence, announcing resumes", function()
    local ns, disk, _, realPrint = Fresh()
    Connected(ns, disk)
    Done(realPrint)
    Step(12) -- silence, but inside the window
    assertEqual(ns.State.Get().connected, true, "still connected at 12 s")
    Step(5)
    assertEqual(ns.State.Get().connected, false, "stale after 15 s")
    assertEqual(ns.Link.Strip.IsAnnouncing(), true, "announcing again")
    assertEqual(ns.Link.Session.Stats().stale, 1, "counted")
    ns.Link.Session.Stop()
end)

-- A link that was up and went quiet (the game was covered, or the companion
-- restarted) is likely to come back soon, so it is asked for every few seconds
-- for a while; only after that do the requests thin out to save slots.
test("after a lost link the requests stay close together for two minutes, then thin out", function()
    local ns, disk, _, realPrint = Fresh()
    Connected(ns, disk)
    Done(realPrint)
    Step(17)
    assertEqual(ns.State.Get().connected, false, "precondition: stale")
    local P = ns.Link.Protocol
    local function Gaps(seconds)
        local last, lastAt, widest, count = nil, nil, 0, 0
        for _ = 1, seconds * 4 do
            WowStub.AdvanceTime(0.25)
            local f = OnStrip(ns)
            if f and f.msgType == P.MSG_REQUEST and GenOf(f) ~= last then
                last = GenOf(f)
                if lastAt then widest = math.max(widest, GetTime() - lastAt) end
                lastAt, count = GetTime(), count + 1
            end
        end
        return widest, count
    end
    local widest, count = Gaps(100)
    assert(widest <= 7, "a request at least every 6 s while the link may come back, widest gap " .. widest)
    assert(count >= 14 and count <= 40, "about one request every 6 s, got " .. count)
    Step(30) -- past the two minutes
    widest = Gaps(200)
    assert(widest >= 20, "the requests thin out afterwards, widest gap " .. widest)
    ns.Link.Session.Stop()
end)

-- A loading screen can stop the client's timers for longer than the staleness
-- window. Nothing could have been read meanwhile, so the silence is not held
-- against the companion.
test("a clock that jumped while no tick ran does not make the link stale", function()
    local ns, disk, _, realPrint = Fresh()
    Connected(ns, disk)
    Done(realPrint)
    WowStub.SetTime(GetTime() + 30) -- no timer ran for 30 s
    ns.Link.Session.Tick()
    assertEqual(ns.State.Get().connected, true, "still connected after the jump")
    assertEqual(ns.Link.Session.Stats().stale, 0, "not counted as stale")
    Step(12)
    assertEqual(ns.State.Get().connected, true, "the window starts again at the jump")
    Step(5)
    assertEqual(ns.State.Get().connected, false, "real silence afterwards is still noticed")
    ns.Link.Session.Stop()
end)

-- The disconnect path cleared the strip queue but not the reader's, so
-- generations named before the companion died stayed queued and the first
-- thing a returning companion had to answer was a generation it had never
-- been asked for.
test("losing the companion flushes the reader's queue", function()
    local ns, disk, _, realPrint = Fresh()
    Connected(ns, disk)
    Done(realPrint)
    Run(ns, 6, function() end, function() return ns.Link.Reader.HasPending() end)
    assertEqual(ns.Link.Reader.HasPending(), true, "precondition: a slot is being watched")
    ns.State.Set({ connected = false }) -- what the staleness timeout does
    assertEqual(ns.Link.Reader.HasPending(), false, "the queue went with the connection")
    ns.Link.Session.Stop()
end)

-- Opening the player: what it last knew may be old, so it says it is loading
-- until the companion has answered once, or until the wait has run out.
test("a player opened while linked is loading until the first answer", function()
    local ns, disk, _, realPrint = Fresh()
    local shown = true
    ns.Player = { IsShown = function() return shown end }
    Connected(ns, disk)
    Done(realPrint)
    Run(ns, 4, function(slot) Answer(ns, disk, "0badcafe", slot, Body("A", true, 0, 1000)) end)
    assertEqual(ns.State.Get().syncing, false, "not loading while it is open and answered")
    shown = false
    Step(5)
    shown = true
    Step(0.5)
    assertEqual(ns.State.Get().syncing, true, "loading as soon as it is open again")
    Run(ns, 4, function(slot) AnswerNoChange(ns, disk, "0badcafe", slot) end,
        function() return ns.State.Get().syncing == false end)
    assertEqual(ns.State.Get().syncing, false, "an answer ends it, even one that says nothing changed")
    assertEqual(ns.State.Get().connected, true, "and the link is still up")
    ns.Link.Session.Stop()
end)

test("a player opened with no companion stops loading by itself and says not connected", function()
    local ns, _, _, realPrint = Fresh()
    local shown = false
    ns.Player = { IsShown = function() return shown end }
    ns.Link.Session.Start("0badcafe")
    Done(realPrint)
    Step(3)
    assertEqual(ns.State.Get().syncing, false, "a closed player is not loading")
    shown = true
    Step(1)
    assertEqual(ns.State.Get().syncing, true, "loading once it is open")
    Step(6)
    assertEqual(ns.State.Get().syncing, false, "the wait ran out")
    assertEqual(ns.State.Get().connected, false, "and nothing answered")
    ns.Link.Session.Stop()
end)

test("a player that is closed again stops loading", function()
    local ns, _, _, realPrint = Fresh()
    local shown = false
    ns.Player = { IsShown = function() return shown end }
    ns.Link.Session.Start("0badcafe")
    Done(realPrint)
    shown = true
    Step(1)
    shown = false
    Step(1)
    assertEqual(ns.State.Get().syncing, false, "nothing is loading for a closed player")
    ns.Link.Session.Stop()
end)

-- Tick returns early while the player is hidden, but Strip's own announce
-- ticker kept calling DisconnectedFrame, which named a fresh generation every
-- ~4 s and Expected it. The player is not auto-shown at login, so a user who
-- never opened it burned paths forever.
test("a hidden player names no generations while disconnected, but still says hello", function()
    local ns, _, _, realPrint = Fresh()
    local shown = false
    ns.Player = { IsShown = function() return shown end }
    ns.Link.Session.Start("0badcafe")
    Done(realPrint)
    Step(20)
    assertEqual(ns.Link.Session.Stats().requests, 0, "nothing was asked for")
    assertEqual(ns.Link.Reader.Stats().probes, 0, "so no path was burned")
    assertEqual(ns.Link.Strip.IsAnnouncing(), true, "still announcing")
    assertEqual(OnStrip(ns).msgType, ns.Link.Protocol.MSG_HELLO,
        "the hello still goes out: a companion must be able to learn the nonce")
    shown = true
    Step(3)
    assert(ns.Link.Session.Stats().requests >= 1, "and asks once the player is open")
    ns.Link.Session.Stop()
end)

test("a payload inside the window keeps the link up; a restarted companion reconnects", function()
    local ns, disk, _, realPrint = Fresh()
    Connected(ns, disk)
    Done(realPrint)
    -- Answer every heartbeat for 40 s: never stale.
    Run(ns, 40, function(slot) Answer(ns, disk, "0badcafe", slot, Body("A", true, 0, 1000)) end)
    assertEqual(ns.State.Get().connected, true, "alive while answered")
    -- Companion dies: silence until stale, then comes back and hears the hello.
    Step(20)
    assertEqual(ns.State.Get().connected, false, "dead companion noticed")
    Run(ns, 14, function(slot) Answer(ns, disk, "0badcafe", slot, Body("Back", true, 0, 1000)) end)
    Step(3)
    assertEqual(ns.State.Get().connected, true, "reconnected")
    assertEqual(ns.State.Get().title, "Back", "fresh data")
    ns.Link.Session.Stop()
end)

-- The doorbell. A no-change answer carries no payload at all, so
-- nothing sets positionAt and nothing touches State: the answer itself is the
-- proof the companion is alive, and only Session sees it.
test("a no-change answer connects the link and feeds the staleness clock", function()
    local ns, disk, _, realPrint = Fresh()
    ns.Link.Session.Start("0badcafe")
    Done(realPrint)
    WowStub.AdvanceTime(1)
    AnswerNoChange(ns, disk, "0badcafe", GenOf(OnStrip(ns)))
    Step(3)
    assertEqual(ns.State.Get().connected, true, "connected on a no-change answer")
    assertEqual(ns.State.Get().title, nil, "and no data was invented")
    local age = ns.Link.Session.Stats().lastPayloadAge
    assert(age ~= nil and age < 3, "the staleness clock was fed, age " .. tostring(age))
    ns.Link.Session.Stop()
end)

test("no-change answers alone keep the link from going stale", function()
    local ns, disk, _, realPrint = Fresh()
    Connected(ns, disk)
    Done(realPrint)
    Run(ns, 40, function(slot) AnswerNoChange(ns, disk, "0badcafe", slot) end)
    assertEqual(ns.State.Get().connected, true, "40 s of no-change answers, never stale")
    assert(ns.Link.Reader.Stats().noChange >= 5, "they really were no-change answers")
    -- The FINAL connected value is not enough to pin this: a Session that only
    -- stamped lastPayloadAt for a frame-carrying answer also ends connected,
    -- because the next answer reconnects it. It flaps -- measured, 5 transitions
    -- and stale = 2 across these 40 s -- re-announcing and naming fresh
    -- generations on every cycle. The staleness count is what distinguishes
    -- "never went stale" from "went stale twice and recovered".
    assertEqual(ns.Link.Session.Stats().stale, 0, "never went stale at all, not even briefly")
    ns.Link.Session.Stop()
end)

-- The companion puts chunk k in gen+k and refuses a reused
-- generation, so the span of a multi-chunk answer must be reserved before the
-- next request names one.
test("a multi-chunk answer reserves every generation it spans", function()
    local ns, disk, _, realPrint = Fresh()
    ns.Link.Session.Start("0badcafe")
    Done(realPrint)
    WowStub.AdvanceTime(1)
    local gen = GenOf(OnStrip(ns))
    local body = Body("Chunked", true, 4, 60)
    local head, tail = {}, {}
    for i = 1, 6 do head[i] = body[i] end
    for i = 7, #body do tail[#tail + 1] = body[i] end
    AnswerChunked(ns, disk, "0badcafe", gen, { head, tail })
    local named = {}
    local orig = ns.Link.Reader.Expect
    ns.Link.Reader.Expect = function(g) named[#named + 1] = g return orig(g) end
    Step(8)
    assertEqual(ns.State.Get().title, "Chunked", "both chunks arrived and applied")
    for _, g in ipairs(named) do
        assertEqual(g > gen + 1, true, "named " .. g .. ", inside the answer's span " ..
            gen .. ".." .. (gen + 1))
    end
    assert(#named >= 1, "and it did ask again")
    -- Exactly the span, not more. `gen` in OnAnswer is the
    -- generation the CHUNK arrived in, so the span ends at
    -- gen + (count - 1 - index); using gen + count - 1 reserves an extra
    -- (count - 1 - index) and skips generations the companion may already have
    -- answered. Asserting only "past the span" above passes either way, which
    -- is how this got through the first time.
    assertEqual(named[1], gen + 2, "resumes at the generation right after the span")
    ns.Link.Session.Stop()
end)

test("a command repeats with the same seq until the state changes", function()
    local ns, disk, _, realPrint = Fresh()
    Connected(ns, disk)
    Done(realPrint)
    Step(2)
    assertEqual(ns.Link.Session.Command({ 0x02 }, { "title" }), true, "accepted")
    local seqs, requests = {}, 0
    for _ = 1, 4 do
        local f = OnStrip(ns)
        if f and f.msgType == ns.Link.Protocol.MSG_COMMAND then seqs[#seqs + 1] = f.seq end
        if f and f.msgType == ns.Link.Protocol.MSG_REQUEST then requests = requests + 1 end
        WowStub.AdvanceTime(1)
    end
    assert(#seqs >= 2, "repeated, saw " .. #seqs)
    for i = 2, #seqs do assertEqual(seqs[i], seqs[1], "same seq on every repeat") end
    assert(requests >= 1, "a request follows the command")
    ns.State.Set({ title = "B" }) -- the effect arrives
    local n = 0
    for _ = 1, 6 do
        WowStub.AdvanceTime(1)
        local f = OnStrip(ns)
        if f and f.msgType == ns.Link.Protocol.MSG_COMMAND then n = n + 1 end
    end
    assert(n <= 1, "stopped repeating once the title changed, saw " .. n .. " more")
    ns.Link.Session.Stop()
end)

test("a command that never takes effect is repeated a bounded number of times", function()
    local ns, disk, _, realPrint = Fresh()
    Connected(ns, disk)
    Done(realPrint)
    ns.Link.Session.Command({ 0x02 }, { "title" })
    for _ = 1, 40 do WowStub.AdvanceTime(1) ns.State.Set({ positionAt = GetTime() }) end
    assertEqual(ns.Link.Session.Stats().commandRepeats, 5, "COMMAND_REPEATS then give up")
    ns.Link.Session.Stop()
end)

test("a command is refused while disconnected or stopped", function()
    local ns, _, _, realPrint = Fresh()
    local S = ns.Link.Session
    assertEqual(S.Command({ 1 }, {}), false, "not running")
    S.Start("0badcafe")
    Done(realPrint)
    assertEqual(S.Command({ 1 }, {}), false, "not connected")
    S.Stop()
end)

test("Stop tears everything down", function()
    local ns, _, _, realPrint = Fresh()
    ns.Link.Session.Start("0badcafe")
    Done(realPrint)
    ns.Link.Session.Stop()
    assertEqual(ns.Link.Session.IsRunning(), false)
    assertEqual(ns.Link.Strip.IsAnnouncing(), false)
    -- Stop used to leave the 24-cell strip on screen, painted black.
    assertEqual(ns.Link.Strip.IsShown(), false, "the strip is off screen")
end)

-- The hand-copied MsgState byte literal that used to live here is gone.
-- It pinned the Go encoder's output in a literal only this
-- language read, so a coordinated edit to Go plus its own literal left this
-- side green and silently drifted. The vector both sides now read is
-- golden.json's "state" section, consumed by protocol_spec.lua here and by
-- state_test.go there; the field grammar itself is ingest_spec.lua's.

test("pause freezes the bar and resume does not jump it by the pause length", function()
    local ns = Fresh()
    local I, St = ns.Link.Ingest, ns.State
    assertEqual(I.Apply(Body("A", true, 10, 100)), true)
    WowStub.AdvanceTime(5)
    assertEqual(I.Apply(Body("A", false, 15, 100)), true, "pause payload")
    assertEqual(St.EffectivePosition(), 15, "frozen at the paused position")
    WowStub.AdvanceTime(60)
    assertEqual(St.EffectivePosition(), 15, "still frozen a minute later")
    assertEqual(I.Apply(Body("A", true, 15, 100)), true, "resume payload")
    assertEqual(St.EffectivePosition(), 15, "no jump on resume")
    WowStub.AdvanceTime(2)
    assertEqual(St.EffectivePosition(), 17, "advances from where it paused")
end)

test("production generations are a plain counter 1, 2, 3 per nonce", function()
    local ns, disk, _, realPrint = Fresh()
    Connected(ns, disk)
    Done(realPrint)
    local seen, base = {}, ns.Link.Session.Stats().gen
    local orig = ns.Link.Reader.Expect
    ns.Link.Reader.Expect = function(g) seen[#seen + 1] = g orig(g) end
    Step(13) -- short of the staleness limit, after which the announce loop names slots
    assert(#seen >= 3, "a few heartbeats")
    for i, g in ipairs(seen) do assertEqual(g, base + i, "next counter value") end
    ns.Link.Session.Stop()
end)

test("Expect is called when the request is shown, not when it is queued", function()
    local ns, disk, _, realPrint = Fresh()
    Connected(ns, disk)
    Done(realPrint)
    Step(2)
    local expects = 0
    local orig = ns.Link.Reader.Expect
    ns.Link.Reader.Expect = function(g) expects = expects + 1 orig(g) end
    ns.Link.Session.Command({ 0x02 }, { "title" }) -- its request is queued behind it
    assertEqual(expects, 0, "the queued request has not been shown")
    -- Nobody answers here, so after 5 s of silence a hello may also be queued
    -- ahead of the request: wait for the request itself.
    local shown
    for _ = 1, 24 do
        WowStub.AdvanceTime(0.25)
        local f = OnStrip(ns)
        if f and f.msgType == ns.Link.Protocol.MSG_REQUEST then shown = true break end
        assertEqual(expects, 0, "nothing is expected before a request is on the strip")
    end
    assertEqual(shown, true, "a request was shown")
    assertEqual(expects, 1, "shown, so the window starts now")
    ns.Link.Session.Stop()
end)

test("a hidden player is not asked for data and not judged stale; showing asks at once", function()
    local ns, disk, _, realPrint = Fresh()
    local shown = true
    ns.Player = { IsShown = function() return shown end }
    Connected(ns, disk)
    Done(realPrint)
    shown = false
    Step(1)
    local before = ns.Link.Session.Stats().requests
    Step(30)
    assertEqual(ns.Link.Session.Stats().requests, before, "no heartbeat while hidden")
    assertEqual(ns.State.Get().connected, true, "silence while hidden is not staleness")
    shown = true
    Step(1)
    assertEqual(ns.Link.Session.Stats().requests, before + 1, "asked as soon as it was shown")
    assertEqual(ns.State.Get().connected, true, "still connected")
    ns.Link.Session.Stop()
end)

-- The Critical from review: no clock may address a slot. Here the stand-in
-- harness keeps its own clock 15000 s away from the addon's and starts
-- counting 1 s after the addon does (two human keypresses). Both count elapsed
-- time at the same rate; it must still connect and follow data. Like
-- companion/cmd/linkcheck, at its index j it has slots base+j-1 .. base+j+1
-- written: the write-ahead is what absorbs the gap between the keypresses.
test("harness cadence: arm, then start; connects across clocks that disagree", function()
    local ns, _, _, realPrint = Fresh()
    local S = ns.Link.Session
    S.Start("0badcafe")
    Done(realPrint)
    Step(3) -- a disconnected request or two go out first
    local gens = {}
    local orig = ns.Link.Reader.Expect
    ns.Link.Reader.Expect = function(g) gens[#gens + 1] = g orig(g) end

    local step, base = S.StartCadence()
    assertEqual(step, "armed", "the first call arms")
    assertEqual(base, S.Stats().gen + 1, "and names the next unused slot")
    Step(10)
    assertEqual(#gens, 0, "armed: no request moves the slot while the user types the command")
    assertEqual(S.Stats().gen + 1, base, "so the printed slot is still the next one")

    assertEqual(S.StartCadence(), "started", "the second call starts the clock")
    assertEqual(S.StartCadence(), false, "a third does nothing")
    local SKEW = 15000
    local companionStart, written = nil, 0
    for step20 = 1, 400 do -- 20 s
        WowStub.AdvanceTime(0.05)
        if step20 == 20 then companionStart = GetTime() + SKEW end -- starts a second later
        if companionStart then
            local idx = math.floor((GetTime() + SKEW - companionStart) / S.CADENCE_SECONDS) + 1
            while written < idx + 2 do
                written = written + 1
                local title = written >= 6 and "Two" or "One"
                Answer(ns, nil, "0badcafe", base + written - 1, Body(title, true, written, 100))
            end
        end
    end
    local state = ns.State.Get()
    assertEqual(state.connected, true, "connected")
    assertEqual(state.title, "Two", "follows the data")
    assert(#gens >= 8, "requested on the cadence, got " .. #gens)
    -- While disconnected the announce loop offers a request every other tick,
    -- so the first index or two can pass unasked; after that, one per index.
    assertEqual(gens[1] >= base and gens[1] <= base + 1, true, "starts at the armed base: " .. gens[1])
    for i = 2, #gens do
        local gap = gens[i] - gens[i - 1]
        assertEqual(gap >= 1 and gap <= 2, true, "slots only go up, by the cadence: gap " .. gap)
    end
    assertEqual(gens[#gens] <= base + 10, true, "a counter, not a clock: " .. gens[#gens])
    assert(ns.Link.Reader.Stats().decoded >= 8, "and nearly every one was answered in time")
    assertEqual(S.Stats().cadence, true)
    S.Stop()
end)

test("StartCadence needs a running link", function()
    local ns = Fresh()
    local ok, reason = ns.Link.Session.StartCadence()
    assertEqual(ok, false, "refused")
    assertEqual(reason, "link not running", "with a reason")
end)

-- SLOTS BELONG TO THE CLIENT SESSION. A loaded file's content is fixed until
-- the client exits, so a counter that restarted at 1 after a /reload would
-- re-read slots whose content the client cached -- every one a dead look.

test("the slot counter is saved and survives a Stop and a new Start", function()
    local ns, db = Fresh()
    local S = ns.Link.Session
    S.Start("0badcafe")
    Step(12)
    local used = S.Stats().gen
    assert(used >= 2, "a few slots were named")
    assertEqual(db.link.slot, used, "saved as it goes")
    S.Stop()
    S.Start("0badcaff")
    WowStub.AdvanceTime(1)
    assertEqual(GenOf(OnStrip(ns)), used + 1, "carries on, though the nonce is new")
    S.Stop()
end)

test("a /reload carries on from the saved slot", function()
    local ns, db = Fresh()
    ns.Link.Session.Start("0badcafe")
    Step(12)
    local used = ns.Link.Session.Stats().gen
    ns.Link.Session.Stop()
    -- /reload: new Lua state, same client (same font cache), same SavedVariables.
    local ns2 = Load(db)
    ns2.Link.Session.Start("11112222")
    WowStub.AdvanceTime(1)
    local slot = GenOf(OnStrip(ns2))
    assertEqual(slot, used + 1, "the first slot after a reload is the next unused one")
    AnswerNoChange(ns2, nil, "11112222", slot)
    Step(2)
    assertEqual(ns2.State.Get().connected, true, "and it is readable")
    ns2.Link.Session.Stop()
end)

test("a new session token means a new client session: the counter starts again", function()
    local ns, db = Fresh()
    WriteSession(ns, "00000a01")
    ns.Link.Session.Start("0badcafe")
    Step(12)
    assert(ns.Link.Session.Stats().gen >= 2, "slots were named")
    assertEqual(db.link.token, 0xa01, "the token is remembered")
    ns.Link.Session.Stop()

    -- The client restarts: nothing is cached, the companion wrote a new token.
    WowStub.Reset()
    WowStub.SetTime(500)
    local ns2 = Load(db)
    for slot = 1, POOL do WowStub.SetFontFile(ns2.Link.Reader.SlotPath(slot), true) end
    WriteSession(ns2, "00000a02")
    ns2.Link.Session.Start("11112222")
    WowStub.AdvanceTime(1)
    assertEqual(GenOf(OnStrip(ns2)), 1, "back to slot 1")
    assertEqual(db.link.token, 0xa02, "new token remembered")
    ns2.Link.Session.Stop()
end)

test("the same session token after a reload keeps the counter", function()
    local ns, db = Fresh()
    WriteSession(ns, "00000a01")
    ns.Link.Session.Start("0badcafe")
    Step(12)
    local used = ns.Link.Session.Stats().gen
    ns.Link.Session.Stop()
    local ns2 = Load(db)
    ns2.Link.Session.Start("11112222")
    WowStub.AdvanceTime(1)
    assertEqual(GenOf(OnStrip(ns2)), used + 1, "same client session: carry on")
    ns2.Link.Session.Stop()
end)

test("no sentinel at all keeps the counter: wasting slots is safe, reusing them is not", function()
    local ns, db = Fresh()
    db.link = { slot = 37, token = 0xa01 }
    ns.Link.Session.Start("0badcafe")
    WowStub.AdvanceTime(1)
    assertEqual(GenOf(OnStrip(ns)), 38, "carries on from the saved slot")
    ns.Link.Session.Stop()
end)

test("no slot is named until the sentinel has been read", function()
    local ns = Fresh()
    WowStub.SetFontLatency(0.2) -- the sentinel takes a moment to load
    WriteSession(ns, "00000a01")
    local S = ns.Link.Session
    S.Start("0badcafe")
    assertEqual(S.Stats().booting, true, "still reading the sentinel")
    assertEqual(S.Stats().requests, 0, "nothing asked")
    Step(0.5, 0.05)
    assertEqual(S.Stats().booting, false, "sentinel read")
    Step(2)
    assert(S.Stats().requests >= 1, "then it asks")
    S.Stop()
end)

test("the hello carries the session token once it is known", function()
    local ns = Fresh()
    WriteSession(ns, "00000a01")
    ns.Link.Session.Start("0badcafe")
    Step(2.25)
    local hello
    for _ = 1, 8 do
        local f = OnStrip(ns)
        if f and f.msgType == ns.Link.Protocol.MSG_HELLO then hello = f break end
        WowStub.AdvanceTime(0.5)
    end
    assert(hello, "a hello was shown")
    assertEqual(#hello.payload, 8, "nonce + token")
    assertEqual(table.concat(hello.payload, ","), "11,173,202,254,0,0,10,1", "0badcafe then 00000a01")
    ns.Link.Session.Stop()
end)

test("a missing pool is reported once and no more slots are spent", function()
    local ns = Fresh(0)
    local S = ns.Link.Session
    local lines = Capture(function()
        S.Start("0badcafe")
        Step(60)
    end)
    assertEqual(Count(lines, "pool missing"), 1, "the user is told once")
    assertEqual(S.Stats().poolMissing, true, "flagged")
    assertEqual(S.Stats().requests, 1, "one request found out; none followed")
    assertEqual(OnStrip(ns).msgType, ns.Link.Protocol.MSG_HELLO, "the hello still goes out")
    -- /wowify link restarts the session: it may try again (the companion may
    -- have been started and the UI reloaded since).
    lines = Capture(function()
        S.Start("0badcaff")
        Step(10)
    end)
    assertEqual(Count(lines, "pool missing"), 1, "told again after a restart")
    S.Stop()
end)

test("the pool running out stops requests and tells the user once", function()
    local ns, db = Fresh()
    local P = ns.Link.Protocol
    db.link = { slot = P.POOL_SIZE - 1 }
    WowStub.SetFontFile(ns.Link.Reader.SlotPath(P.POOL_SIZE), true)
    local S = ns.Link.Session
    local lines = Capture(function()
        S.Start("0badcafe")
        Step(60)
    end)
    assertEqual(S.Stats().gen, P.POOL_SIZE, "the last slot was used")
    assertEqual(S.Stats().requests, 1, "and nothing after it")
    assertEqual(Count(lines, "exhausted"), 1, "the user is told once")
    assertEqual(S.Stats().exhausted, true, "flagged")
    S.Stop()
end)

test("showing the player resets the disconnected backoff", function()
    local ns = Fresh()
    local shown = true
    ns.Player = { IsShown = function() return shown end }
    local S = ns.Link.Session
    S.Start("0badcafe")
    Step(50) -- deep into the backoff: the next request is tens of seconds away
    shown = false
    Step(1)
    shown = true
    local before = S.Stats().requests
    Step(3)
    assertEqual(S.Stats().requests, before + 1, "asked promptly once the player is open again")
    S.Stop()
end)

-- The companion rotates the sentinel only when a hello
-- reports the token, and a companion that answers the first request ends the
-- announce for good -- so the very first hello must already carry it.
test("the first hello ever shown already carries the session token", function()
    local ns = Fresh()
    WowStub.SetFontLatency(0.02)
    WriteSession(ns, "00000a01")
    local hellos = {}
    local orig = ns.Link.Strip.SendBytes
    ns.Link.Strip.SendBytes = function(bytes)
        local frame = ns.Link.Protocol.DecodeFrame(bytes)
        if frame and frame.msgType == ns.Link.Protocol.MSG_HELLO then
            hellos[#hellos + 1] = table.concat(frame.payload, ",")
        end
        return orig(bytes)
    end
    ns.Link.Session.Start("0badcafe")
    assertEqual(#hellos, 0, "nothing is announced before the sentinel is read")
    Run(ns, 4, function(slot) AnswerNoChange(ns, nil, "0badcafe", slot) end)
    assertEqual(ns.State.Get().connected, true, "the companion answered the first request")
    assert(#hellos >= 1, "a hello was shown")
    for _, h in ipairs(hellos) do
        assertEqual(h, "11,173,202,254,0,0,10,1", "every hello carries the token")
    end
    ns.Link.Session.Stop()
end)

-- A sentinel that could not be read at one load may still
-- have been cached by the client; reading it at the next /reload is not a
-- restart and must not send the counter back over slots already opened.
test("a token first seen after an unreadable sentinel is adopted without a reset", function()
    local ns, db = Fresh()
    WowStub.SetFontFile(ns.Link.Reader.SessionPath(), true) -- exists, empty: unreadable
    ns.Link.Session.Start("0badcafe")
    Step(12)
    local used = ns.Link.Session.Stats().gen
    assert(used >= 2, "slots were named")
    ns.Link.Session.Stop()
    -- The next load can read a token (modelled as a new client so the stub
    -- serves it; the saved state is what is under test).
    WowStub.Reset()
    WowStub.SetTime(500)
    local ns2 = Load(db)
    for slot = 1, POOL do WowStub.SetFontFile(ns2.Link.Reader.SlotPath(slot), true) end
    WriteSession(ns2, "00000a05")
    ns2.Link.Session.Start("11112222")
    WowStub.AdvanceTime(1)
    assertEqual(GenOf(OnStrip(ns2)), used + 1, "carries on")
    assertEqual(db.link.token, 0xa05, "the token is adopted")
    ns2.Link.Session.Stop()
    -- And from then on a different token IS a restart.
    WowStub.Reset()
    WowStub.SetTime(900)
    local ns3 = Load(db)
    for slot = 1, POOL do WowStub.SetFontFile(ns3.Link.Reader.SlotPath(slot), true) end
    WriteSession(ns3, "00000a06")
    ns3.Link.Session.Start("33334444")
    WowStub.AdvanceTime(1)
    assertEqual(GenOf(OnStrip(ns3)), 1, "a later new token resets")
    ns3.Link.Session.Stop()
end)

-- A command's follow-up request used to take its slot when
-- it was queued. With a request still in flight whose answer turned out to be
-- two chunks, that was the continuation slot: the reader claimed it, the
-- follow-up's Expect was refused, and the answer confirming the command was
-- never read.
test("a command sent while a multi-chunk answer is in flight still gets its own slot", function()
    local ns = Fresh()
    local S = ns.Link.Session
    S.Start("0badcafe")
    WowStub.AdvanceTime(1)
    local first = GenOf(OnStrip(ns))
    Answer(ns, nil, "0badcafe", first, Body("A", true, 0, 100))
    local body = Body("Chunked", true, 4, 60)
    local head, tail = {}, {}
    for i = 1, 6 do head[i] = body[i] end
    for i = 7, #body do tail[#tail + 1] = body[i] end
    local clicked = false
    Run(ns, 12, function(slot)
        if slot == first then return end -- already answered above
        if not clicked then
            -- The on-connect request: click while it is in flight, then answer
            -- it with two chunks.
            clicked = true
            assertEqual(S.Command({ 0x02 }, { "title" }), true, "command accepted")
            AnswerChunked(ns, nil, "0badcafe", slot, { head, tail })
        else
            Answer(ns, nil, "0badcafe", slot, Body("After", true, 0, 100))
        end
    end)
    assertEqual(clicked, true, "the scenario ran")
    assertEqual(ns.Link.Reader.Stats().refused, 0, "no slot was named twice")
    assertEqual(ns.State.Get().title, "After", "and the command's effect was read")
    S.Stop()
end)

-- ---------------------------------------------------------------------------
-- Hiding the player, and re-announcing after silence.
-- ---------------------------------------------------------------------------

-- Records every frame put on the strip as { at, type, seq }.
local function RecordFrames(ns)
    local log = {}
    local orig = ns.Link.Strip.SendBytes
    ns.Link.Strip.SendBytes = function(bytes)
        local frame = ns.Link.Protocol.DecodeFrame(bytes)
        if frame then
            log[#log + 1] = { at = GetTime(), type = frame.msgType, seq = frame.seq, payload = frame.payload }
        end
        return orig(bytes)
    end
    return log
end

local function OfType(log, msgType)
    local out = {}
    for _, e in ipairs(log) do if e.type == msgType then out[#out + 1] = e end end
    return out
end

-- A command frame left on the strip when the player is hidden is captured
-- again and again by the companion.
test("hiding the player mid-command idles the strip and it stays idle", function()
    local ns, disk = Fresh()
    local shown = true
    ns.Player = { IsShown = function() return shown end }
    Connected(ns, disk)
    Step(2)
    local P = ns.Link.Protocol
    assertEqual(ns.Link.Session.Command({ 0x02 }, { "title" }), true, "accepted")
    assertEqual(OnStrip(ns).msgType, P.MSG_COMMAND, "precondition: the command is on the strip")
    shown = false
    Step(0.5)
    assertEqual(OnStrip(ns), nil, "the strip is idle once the player is hidden")
    local emits, repeats = ns.Link.Strip.GetEmitCount(), ns.Link.Session.Stats().commandRepeats
    for _ = 1, 120 do -- 30 s
        WowStub.AdvanceTime(0.25)
        assertEqual(OnStrip(ns), nil, "and stays idle while hidden")
    end
    assertEqual(ns.Link.Strip.GetEmitCount(), emits, "nothing was put on the strip while hidden")
    assertEqual(ns.Link.Session.Stats().commandRepeats, repeats, "the command is not repeated")
    -- Showing again continues the link, but the dropped command does not return.
    shown = true
    local log = RecordFrames(ns)
    Step(8)
    assertEqual(#OfType(log, P.MSG_COMMAND), 0, "the dropped command is not shown again")
    assert(#OfType(log, P.MSG_REQUEST) >= 1, "the link continues with requests")
    ns.Link.Session.Stop()
end)

test("a command is refused while the player is hidden", function()
    local ns, disk = Fresh()
    local shown = true
    ns.Player = { IsShown = function() return shown end }
    Connected(ns, disk)
    shown = false
    Step(1)
    local ok, reason = ns.Link.Session.Command({ 0x02 }, { "title" })
    assertEqual(ok, false, "refused")
    assertEqual(reason, "player hidden", "with a reason")
    assertEqual(OnStrip(ns), nil, "and nothing is on the strip")
    ns.Link.Session.Stop()
end)

-- The companion drops a window that shows nothing for 20 s, and a
-- request from an unlinked window is ignored: the first thing after reshow has
-- to be a hello.
test("showing the player again says hello first, then asks", function()
    local ns, disk = Fresh()
    local shown = true
    ns.Player = { IsShown = function() return shown end }
    Connected(ns, disk)
    shown = false
    Step(25)
    local slotBefore = ns.Link.Session.Stats().gen
    shown = true
    local log = RecordFrames(ns)
    Step(4)
    local P = ns.Link.Protocol
    assert(#log >= 2, "frames were shown, got " .. #log)
    assertEqual(log[1].type, P.MSG_HELLO, "the first frame is a hello")
    assertEqual(table.concat(log[1].payload, ","), "11,173,202,254,0,0,0,0", "carrying this load's nonce and token")
    assertEqual(log[2].type, P.MSG_REQUEST, "then the request")
    assertEqual(#OfType(log, P.MSG_HELLO), 1, "one hello")
    assertEqual(GenOf({ payload = log[2].payload }), slotBefore + 1, "the counter went on, not back")
    assertEqual(ns.State.Get().connected, true, "the hello did not touch the connected state")
    ns.Link.Session.Stop()
end)

-- Answers have stopped (the companion lost the window, or restarted).
test("answers older than the heartbeat plus two seconds bring one hello before the next request", function()
    local ns, disk = Fresh()
    Connected(ns, disk)
    local log = RecordFrames(ns)
    Step(10) -- silence; the link is not stale until 15 s
    assertEqual(ns.State.Get().connected, true, "precondition: still connected")
    local P = ns.Link.Protocol
    local hellos = OfType(log, P.MSG_HELLO)
    assert(#hellos >= 1, "a hello went out")
    for i = 2, #hellos do
        assertEqual(hellos[i].at - hellos[i - 1].at >= ns.Link.Session.HEARTBEAT_SECONDS, true,
            "no hello spam: at most one per heartbeat")
    end
    local first
    for i, e in ipairs(log) do if e.type == P.MSG_HELLO then first = i break end end
    local nextFrame = log[first + 1]
    assert(nextFrame and nextFrame.type == P.MSG_REQUEST, "the hello is followed by a request")
    -- The hello is not shown before the answers are overdue.
    assertEqual(hellos[1].at - (log[1].at) >= 0, true)
    ns.Link.Session.Stop()
end)

test("with timely answers no hello is ever shown", function()
    local ns, disk = Fresh()
    Connected(ns, disk)
    local log = RecordFrames(ns)
    Run(ns, 40, function(slot) AnswerNoChange(ns, disk, "0badcafe", slot) end)
    assertEqual(ns.State.Get().connected, true, "connected throughout")
    assert(#OfType(log, ns.Link.Protocol.MSG_REQUEST) >= 8, "requests did go out")
    assertEqual(#OfType(log, ns.Link.Protocol.MSG_HELLO), 0, "no hello")
    ns.Link.Session.Stop()
end)

-- ---------------------------------------------------------------------------
-- A state is dated to its request's show time, and confirmation of commands.
-- ---------------------------------------------------------------------------

-- Records { at, askedAt, position, positionAt, effective } for every state the
-- link applies, by wrapping State.Set's observer: positionAt moving means a
-- full state landed.
local function Landed(ns)
    local list = {}
    ns.State.Subscribe("positionAt", function(_, s)
        list[#list + 1] = { at = GetTime(), positionAt = s.positionAt, position = s.position,
            effective = ns.State.EffectivePosition() }
    end)
    return list
end

test("end to end: the bar is credited with the time between the request and the read", function()
    local ns, disk = Fresh()
    ns.Link.Session.Start("0badcafe")
    WowStub.AdvanceTime(1)
    local f = OnStrip(ns)
    assertEqual(f.msgType, ns.Link.Protocol.MSG_REQUEST, "a request is on the strip")
    local shownAt = GetTime()
    local landed = Landed(ns)
    Answer(ns, disk, "0badcafe", GenOf(f), Body("A", true, 20, 300))
    Step(2, 0.05)
    assert(#landed >= 1, "the state landed")
    local first = landed[1]
    assertEqual(first.positionAt <= shownAt + 0.05, true, "dated to when the request was shown, got "
        .. first.positionAt .. " vs " .. shownAt)
    assertEqual(first.at - first.positionAt >= 0.5, true, "it was read at least READ_DELAY later")
    assertEqual(math.abs(first.effective - (20 + (first.at - first.positionAt))) < 1e-6, true,
        "so the bar already includes that time")
    ns.Link.Session.Stop()
end)

-- Drives a command through the real Controls and the real Session. Returns
-- ns, and the slot of the request that was on the strip before the command.
local function PendingRequestThenCommand()
    local ns, disk = Fresh()
    Connected(ns, disk)
    Step(2)
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "Link/Controls.lua"))("WoWify", ns)
    return ns, disk
end

test("an answer to a request shown BEFORE the command does not confirm it", function()
    local ns, disk = PendingRequestThenCommand()
    local P = ns.Link.Protocol
    -- Let a request go out and sit on the strip, unanswered.
    local stale
    for _ = 1, 80 do
        WowStub.AdvanceTime(0.05)
        local f = OnStrip(ns)
        if f and f.msgType == P.MSG_REQUEST then stale = GenOf(f) break end
    end
    assert(stale, "a request is on the strip")
    -- The user clicks while it is there: the command queues BEHIND it.
    assertEqual(ns.Link.Controls.Seek(30), true, "accepted")
    assertEqual(ns.Link.Session.Stats().commands >= 1, true)
    -- The companion answers the OLD request (it has not seen the command yet).
    Answer(ns, disk, "0badcafe", stale, Body("A", true, 5, 300))
    local before = ns.Link.Session.Stats().commandRepeats
    local sawCommand = 0
    for _ = 1, 60 do
        WowStub.AdvanceTime(0.05)
        local f = OnStrip(ns)
        if f and f.msgType == P.MSG_COMMAND then sawCommand = sawCommand + 1 end
        if ns.Link.Session.Stats().commandRepeats > before then break end
    end
    assertEqual(ns.State.Get().position, 5, "the stale answer was applied")
    assert(ns.Link.Session.Stats().commandRepeats > before,
        "but the command was NOT taken as confirmed: it is repeated")
    ns.Link.Session.Stop()
end)

test("an answer to a request shown AFTER the command confirms it", function()
    local ns, disk = PendingRequestThenCommand()
    assertEqual(ns.Link.Controls.Seek(30), true, "accepted")
    -- The companion answers every request it sees, after the command, with the
    -- effect of the command (31 s: not the optimistic 30, so the answer is
    -- visibly the companion's).
    Run(ns, 14, function(slot)
        Answer(ns, disk, "0badcafe", slot, Body("A", true, 31, 300))
    end)
    assertEqual(ns.State.Get().position, 31, "the companion's answer landed")
    local repeats = ns.Link.Session.Stats().commandRepeats
    assert(repeats < 5, "the command was confirmed and not repeated to exhaustion, repeats = " .. repeats)
    ns.Link.Session.Stop()
end)

-- ---------------------------------------------------------------------------
-- A command that took effect stops costing time
-- ---------------------------------------------------------------------------

-- Runs the companion for `seconds`: states carry `title`, a command frame on the
-- strip is noted by `onCommand`.
local function ConfirmingCompanion(ns, disk, seconds, titleOf, onCommand)
    local P = ns.Link.Protocol
    local seen = {}
    for _ = 1, seconds * 20 do
        WowStub.AdvanceTime(0.05)
        local f = OnStrip(ns)
        if f and f.msgType == P.MSG_COMMAND and onCommand then onCommand(f) end
        if f and f.msgType == P.MSG_REQUEST and not seen[GenOf(f)] then
            seen[GenOf(f)] = true
            Answer(ns, disk, "0badcafe", GenOf(f), Body(titleOf(), true, 0, 100))
        end
    end
end

test("a confirmed search command's queued repeat and follow-up are dropped when its state answer is applied", function()
    local ns, disk = Fresh()
    Connected(ns, disk)
    Step(2)
    local P = ns.Link.Protocol
    local log = RecordFrames(ns)
    local appliedAt
    ns.State.Subscribe("title", function(_, s)
        if s.title == "B" and not appliedAt then appliedAt = GetTime() end
    end)
    assertEqual(ns.Link.Session.Command({ 0x02 }, { "title" }, "search"), true, "accepted")
    ConfirmingCompanion(ns, disk, 2.5, function() return "B" end)
    assert(appliedAt, "the effect was seen")
    local after = 0
    for _, e in ipairs(log) do
        if e.at > appliedAt + 0.001 and e.at <= appliedAt + 1.5
            and (e.type == P.MSG_REQUEST or e.type == P.MSG_COMMAND) then
            after = after + 1
        end
    end
    assertEqual(after, 0, "nothing of the confirmed command is shown after its effect was applied")
    ns.Link.Session.Stop()
end)

-- The frames of `log` shown after `at` (exclusive) up to `within` seconds later.
local function ShownAfter(log, at, within, msgType)
    local n = 0
    for _, e in ipairs(log) do
        if e.at > at + 0.001 and e.at <= at + within and e.type == msgType then n = n + 1 end
    end
    return n
end

test("a confirmed command of another kind keeps its follow-up state request, its repeat is dropped", function()
    local ns, disk = Fresh()
    Connected(ns, disk)
    Step(2)
    local P = ns.Link.Protocol
    local log = RecordFrames(ns)
    local appliedAt
    ns.State.Subscribe("title", function(_, s)
        if s.title == "B" and not appliedAt then appliedAt = GetTime() end
    end)
    assertEqual(ns.Link.Session.Command({ 0x02 }, { "title" }), true, "accepted")
    ConfirmingCompanion(ns, disk, 2.5, function() return "B" end)
    assert(appliedAt, "the effect was seen")
    assertEqual(ShownAfter(log, appliedAt, 1.5, P.MSG_COMMAND), 0, "the command is not repeated")
    assert(ShownAfter(log, appliedAt, 1.5, P.MSG_REQUEST) >= 1, "the follow-up state request still goes out")
    ns.Link.Session.Stop()
end)

test("a hello queued between a search command and its follow-up does not leave the follow-up behind", function()
    local ns, disk = Fresh()
    Connected(ns, disk)
    Step(5.5) -- no answer for longer than a heartbeat and two seconds: a hello is due
    local P = ns.Link.Protocol
    local log = RecordFrames(ns)
    local appliedAt
    ns.State.Subscribe("title", function(_, s)
        if s.title == "B" and not appliedAt then appliedAt = GetTime() end
    end)
    assertEqual(ns.Link.Session.Command({ 0x02 }, { "title" }, "search"), true, "accepted")
    ConfirmingCompanion(ns, disk, 6, function() return "B" end)
    assert(#OfType(log, P.MSG_HELLO) >= 1, "a hello went out between")
    assert(appliedAt, "the effect was seen")
    assertEqual(ShownAfter(log, appliedAt, 1, P.MSG_REQUEST), 0, "no orphaned follow-up request")
    ns.Link.Session.Stop()
end)

test("a state answer whose request is answered releases the strip at once", function()
    local ns, disk = Fresh()
    ns.Player = { IsShown = function() return true end, IsQueueTabVisible = function() return true end }
    Connected(ns, disk)
    local P = ns.Link.Protocol
    local log = RecordFrames(ns)
    local appliedAt
    ns.State.Subscribe("queueRev", function(_, s)
        if s.queueRev == 7 and not appliedAt then appliedAt = GetTime() end
    end)
    assertEqual(ns.Link.Session.Request(), true, "a request goes out")
    local answered
    for _ = 1, 500 do
        WowStub.AdvanceTime(0.01)
        local f = OnStrip(ns)
        if f and f.msgType == P.MSG_REQUEST and not answered then
            answered = true
            local b = Body("A", true, 0, 100)
            b[#b + 1] = 0x13
            b[#b + 1] = 7 -- a new queue revision: the queue is asked for next
            Answer(ns, disk, "0badcafe", GenOf(f), b)
        end
        if appliedAt then break end
    end
    assert(appliedAt, "the answer was applied")
    -- The queue request that the new revision calls for is shown at once, not
    -- after the rest of the dwell of the state request just answered (a plain
    -- state request is held a second).
    local queueAt
    for _ = 1, 30 do
        for _, e in ipairs(OfType(log, P.MSG_QUEUE_REQUEST)) do queueAt = queueAt or e.at end
        if queueAt then break end
        WowStub.AdvanceTime(0.01)
    end
    assert(queueAt, "the queue was asked for")
    assert(queueAt - appliedAt <= 0.05, "the queue request waited " .. (queueAt - appliedAt) .. " s")
    ns.Link.Session.Stop()
end)

test("confirming one command keeps the others waiting", function()
    local ns, disk = Fresh()
    Connected(ns, disk)
    Step(2)
    local P = ns.Link.Protocol
    local log = RecordFrames(ns)
    assertEqual(ns.Link.Session.Command({ 0x02 }, { "title" }), true, "first accepted")
    assertEqual(ns.Link.Session.Command({ 0x03 }, { "volume" }), true, "second accepted")
    ConfirmingCompanion(ns, disk, 4, function() return "B" end)
    local second = 0
    for _, e in ipairs(OfType(log, P.MSG_COMMAND)) do
        if e.payload[1] == 0x03 then second = second + 1 end
    end
    assert(second >= 2, "the unconfirmed command was shown and repeated, saw " .. second)
    ns.Link.Session.Stop()
end)

test("an unconfirmed command is still repeated", function()
    local ns, disk = Fresh()
    Connected(ns, disk)
    Step(2)
    local P = ns.Link.Protocol
    local log = RecordFrames(ns)
    ns.Link.Session.Command({ 0x02 }, { "title" })
    ConfirmingCompanion(ns, disk, 4, function() return "A" end)
    assert(#OfType(log, P.MSG_COMMAND) >= 3, "repeated while nothing changed")
    assert(ns.Link.Session.Stats().commandRepeats >= 2, "repeats counted")
    ns.Link.Session.Stop()
end)

test("successive applied states have different positionAt", function()
    local ns, disk = Fresh()
    Connected(ns, disk)
    local stamps = {}
    ns.State.Subscribe("positionAt", function(_, s) stamps[#stamps + 1] = s.positionAt end)
    Run(ns, 20, function(slot)
        Answer(ns, disk, "0badcafe", slot, Body("A", true, 1, 300))
    end)
    assert(#stamps >= 3, "several states landed, got " .. #stamps)
    for i = 2, #stamps do
        assertEqual(stamps[i] ~= stamps[i - 1], true, "stamp " .. i .. " differs from the one before")
    end
    ns.Link.Session.Stop()
end)

-- ---------------------------------------------------------------------------
-- Click latency (in-game 2026-12-12: seeks took several clicks, then all ran).
-- ---------------------------------------------------------------------------

test("a second command is on the strip well inside a second of the first", function()
    local ns, disk = Fresh()
    Connected(ns, disk)
    Step(2)
    local P = ns.Link.Protocol
    local log = RecordFrames(ns)
    ns.Link.Session.Command({ 0x02 }, { "title" })
    WowStub.AdvanceTime(0.05)
    ns.Link.Session.Command({ 0x03 }, { "title" })
    Step(1, 0.05)
    local commands = OfType(log, P.MSG_COMMAND)
    assert(#commands >= 2, "both commands were shown within a second, got " .. #commands)
    assert(commands[2].seq ~= commands[1].seq, "the second frame is the second command")
    assert(commands[2].at - commands[1].at <= 0.75,
        "the second command waited " .. (commands[2].at - commands[1].at) .. " s")
    ns.Link.Session.Stop()
end)

test("a command clicked while a request is on the strip does not wait out its second", function()
    local ns, disk = Fresh()
    Connected(ns, disk)
    Step(2)
    local P = ns.Link.Protocol
    Run(ns, 4, function() end, function()
        local f = OnStrip(ns)
        return f ~= nil and f.msgType == P.MSG_REQUEST
    end)
    assertEqual(OnStrip(ns).msgType, P.MSG_REQUEST, "precondition: a request is on the strip")
    local log = RecordFrames(ns)
    local at = GetTime()
    ns.Link.Session.Command({ 0x02 }, { "title" })
    Step(1, 0.05)
    local commands = OfType(log, P.MSG_COMMAND)
    assert(#commands >= 1, "the command was shown")
    assert(commands[1].at - at <= 0.35, "the command waited " .. (commands[1].at - at) .. " s")
    ns.Link.Session.Stop()
end)

test("a newer seek replaces the ones still waiting, and the one on the strip is not repeated", function()
    local ns, disk = Fresh()
    Connected(ns, disk)
    Step(2)
    local P = ns.Link.Protocol
    local log = RecordFrames(ns)
    ns.Link.Session.Command({ 0x05, 0, 0, 0x10, 0 }, { "positionAt" }, "seek")
    ns.Link.Session.Command({ 0x05, 0, 0, 0x20, 0 }, { "positionAt" }, "seek")
    ns.Link.Session.Command({ 0x05, 0, 0, 0x30, 0 }, { "positionAt" }, "seek")
    Step(4, 0.05)
    local shown, order = {}, {}
    for _, e in ipairs(OfType(log, P.MSG_COMMAND)) do
        if not shown[e.seq] then order[#order + 1] = e end
        shown[e.seq] = (shown[e.seq] or 0) + 1
    end
    assertEqual(#order, 2, "only the first (already on the strip) and the last seek were shown")
    assertEqual(shown[order[1].seq], 1, "the superseded seek is not repeated")
    assertEqual(order[2].payload[4], 0x30, "the last seek is the one that follows")
    ns.Link.Session.Stop()
end)

test("withdrawing a kind drops the commands of it still waiting and stops repeating the one shown", function()
    local ns, disk = Fresh()
    Connected(ns, disk)
    Step(2)
    local P = ns.Link.Protocol
    local log = RecordFrames(ns)
    ns.Link.Session.Command({ 0x05, 0, 0, 0x10, 0 }, { "positionAt" }, "mine")
    ns.Link.Session.Command({ 0x03 }, { "title" }, "other")
    ns.Link.Session.Command({ 0x05, 0, 0, 0x20, 0 }, { "positionAt" }, "mine")
    assertEqual(ns.Link.Session.Withdraw("mine"), 1, "one waiting command was taken back")
    Step(4, 0.05)
    local shown, order = {}, {}
    for _, e in ipairs(OfType(log, P.MSG_COMMAND)) do
        if not shown[e.seq] then order[#order + 1] = e end
        shown[e.seq] = (shown[e.seq] or 0) + 1
    end
    assertEqual(#order, 2, "the one on the strip and the other kind's command")
    assertEqual(shown[order[1].seq], 1, "the withdrawn command already shown is not repeated")
    assertEqual(order[2].payload[1], 0x03, "the other kind's command still goes out")
    ns.Link.Session.Stop()
end)

test("a newer command of a kind says how many waiting ones it replaced", function()
    local ns, disk = Fresh()
    Connected(ns, disk)
    Step(2)
    ns.Link.Session.Command({ 0x05, 0, 0, 0x10, 0 }, { "positionAt" }, "mine")
    ns.Link.Session.Command({ 0x05, 0, 0, 0x20, 0 }, { "positionAt" }, "mine")
    local ok, replaced = ns.Link.Session.Command({ 0x05, 0, 0, 0x30, 0 }, { "positionAt" }, "mine")
    assertEqual(ok, true)
    assertEqual(replaced, 1, "the second was still waiting")
    ns.Link.Session.Stop()
end)

test("commands without a kind are all kept", function()
    local ns, disk = Fresh()
    Connected(ns, disk)
    Step(2)
    local P = ns.Link.Protocol
    local log = RecordFrames(ns)
    ns.Link.Session.Command({ 0x03 }, { "title" })
    ns.Link.Session.Command({ 0x03 }, { "title" })
    ns.Link.Session.Command({ 0x03 }, { "title" })
    Step(4, 0.05)
    local seqs, n = {}, 0
    for _, e in ipairs(OfType(log, P.MSG_COMMAND)) do
        if not seqs[e.seq] then seqs[e.seq] = true n = n + 1 end
    end
    assertEqual(n, 3, "three next-track clicks are three commands")
    ns.Link.Session.Stop()
end)

-- ---------------------------------------------------------------------------
-- Queue requests
-- ---------------------------------------------------------------------------

local QUEUE_TRACKS = {
    { title = "Moonwell Static", artist = "Deep Anvil", ms = 215000 },
    { title = "Second", artist = "Someone", ms = 61000 },
}

local function QueueBodyOf(rev, tracks)
    local b = { rev, #tracks }
    local function put(s)
        b[#b + 1] = math.floor(#s / 256)
        b[#b + 1] = #s % 256
        for i = 1, #s do b[#b + 1] = s:byte(i) end
    end
    for _, t in ipairs(tracks) do
        put(t.title)
        put(t.artist)
        for _, v in ipairs({ math.floor(t.ms / 16777216) % 256, math.floor(t.ms / 65536) % 256,
            math.floor(t.ms / 256) % 256, t.ms % 256 }) do b[#b + 1] = v end
    end
    return b
end

-- The companion's queue answer: the body split into `chunks` frames in
-- consecutive slots, chunk k in slot gen+k-1.
local function AnswerQueue(ns, nonce, gen, body, chunks)
    local P = ns.Link.Protocol
    chunks = chunks or 1
    local size = math.ceil(#body / chunks)
    for k = 1, chunks do
        local part = {}
        for i = (k - 1) * size + 1, math.min(#body, k * size) do part[#part + 1] = body[i] end
        local bytes = { P.MAGIC0, P.MAGIC1, P.MSG_QUEUE, 7, k - 1, chunks, #part }
        for _, v in ipairs(part) do bytes[#bytes + 1] = v end
        bytes[#bytes + 1] = P.CRC8(bytes)
        WowStub.SetFontData(ns.Link.Reader.SlotPath(gen + k - 1),
            SlotBody(ns, P.SLOT_KIND_FRAME, gen + k - 1, nonce, bytes))
    end
end

local function StateWithRev(rev)
    local b = Body("A", true, 0, 1000)
    b[#b + 1] = 0x13
    b[#b + 1] = rev
    return b
end

-- Starts a session, answers the first request with a state carrying queueRev
-- `rev`, and gives the stub player a Queue tab switch.
local function QueueSession(rev)
    local ns, disk = Fresh()
    local tab = { visible = false, shown = true }
    ns.Player = { IsShown = function() return tab.shown end,
        IsQueueTabVisible = function() return tab.visible end }
    ns.Link.Session.Start("0badcafe")
    WowStub.AdvanceTime(1)
    Answer(ns, disk, "0badcafe", GenOf(OnStrip(ns)), StateWithRev(rev))
    Step(3)
    assertEqual(ns.State.Get().connected, true, "precondition: connected")
    assertEqual(ns.State.Get().queueRev, rev, "precondition: queueRev")
    return ns, tab
end

-- Runs a companion for `seconds`. `onState(slot)` answers a heartbeat request,
-- `onQueue(slot)` a queue request. Records the time of every request of each
-- kind and fails if a request is shown while the reader still waits for one.
local function Companion(ns, seconds, onState, onQueue)
    local P = ns.Link.Protocol
    local seen, log = {}, { state = {}, queue = {}, overlap = 0 }
    local orig = ns.Link.Reader.Expect
    ns.Link.Reader.Expect = function(g)
        if ns.Link.Reader.HasPending() then log.overlap = log.overlap + 1 end
        return orig(g)
    end
    for _ = 1, seconds * 20 do
        WowStub.AdvanceTime(0.05)
        local f = OnStrip(ns)
        if f and (f.msgType == P.MSG_REQUEST or f.msgType == P.MSG_QUEUE_REQUEST) and not seen[GenOf(f)] then
            seen[GenOf(f)] = true
            if f.msgType == P.MSG_QUEUE_REQUEST then
                log.queue[#log.queue + 1] = { at = GetTime(), slot = GenOf(f) }
                onQueue(GenOf(f))
            else
                log.state[#log.state + 1] = { at = GetTime(), slot = GenOf(f) }
                onState(GenOf(f))
            end
        end
    end
    ns.Link.Reader.Expect = orig
    return log
end

local function StateAnswerer(ns, rev)
    return function(slot) Answer(ns, nil, "0badcafe", slot, StateWithRev(rev)) end
end

test("ShouldRequestQueue: true only when every condition holds", function()
    local ns = Fresh()
    local S = ns.Link.Session
    local base = { connected = true, queueRev = 3, queueHeldRev = 2 }
    local function copy(over)
        local t = {}
        for k, v in pairs(base) do t[k] = v end
        for k, v in pairs(over or {}) do t[k] = v end
        return t
    end
    assertEqual(S.ShouldRequestQueue(100, copy(), true, 90, false), true, "all conditions")
    assertEqual(S.ShouldRequestQueue(100, copy(), true, -math.huge, false), true, "never asked")
    assertEqual(S.ShouldRequestQueue(100, copy({ connected = false }), true, 90, false), false, "disconnected")
    assertEqual(S.ShouldRequestQueue(100, copy(), false, 90, false), false, "tab not visible")
    assertEqual(S.ShouldRequestQueue(100, copy({ queueRev = 0 }), true, 90, false), false, "no queue source")
    assertEqual(S.ShouldRequestQueue(100, copy({ queueHeldRev = 3 }), true, 90, false), false, "already held")
    assertEqual(S.ShouldRequestQueue(100, copy(), true, 90, true), false, "a request is in flight")
    assertEqual(S.ShouldRequestQueue(100, copy(), true, 96, false), false, "asked 4 s ago")
    assertEqual(S.ShouldRequestQueue(100, copy(), true, 95, false), true, "exactly 5 s ago")
    assertEqual(S.ShouldRequestQueue(100, copy(), true, 90), true, "in flight defaults to none")
end)

test("QueueWanted: the Queue tab being visible or this player hosting a session", function()
    local ns = Fresh()
    local S = ns.Link.Session
    assertEqual(S.QueueWanted(), false, "nothing offers either answer")
    local tabVisible, hosting = false, false
    ns.Player = { IsQueueTabVisible = function() return tabVisible end }
    assertEqual(S.QueueWanted(), false, "tab hidden, no session module")
    ns.Link.TogetherWire = { IsHosting = function() return hosting end }
    assertEqual(S.QueueWanted(), false, "tab hidden, not hosting")
    hosting = true
    assertEqual(S.QueueWanted(), true, "hosting keeps the queue fresh")
    hosting, tabVisible = false, true
    assertEqual(S.QueueWanted(), true, "tab visible")
    local shown = true
    ns.Player = { IsQueueTabVisible = function() return false end, IsShown = function() return shown end }
    assertEqual(S.QueueWanted(), true, "tab hidden, player on screen: loaded ahead of time")
    shown = false
    assertEqual(S.QueueWanted(), false, "a hidden player loads nothing ahead")
    shown = true
    ns.db = { preloadPlaylists = false }
    assertEqual(S.QueueWanted(), false, "loading ahead turned off")
    ns.db = nil
    ns.Link.TogetherWire = {}
    ns.Player = nil
    assertEqual(S.QueueWanted(), false, "a module without the function is tolerated")
end)

test("a hidden Queue tab on a shown player has the queue loaded ahead, once", function()
    local ns = QueueSession(3)
    local log = Companion(ns, 20, StateAnswerer(ns, 3), function(slot)
        AnswerQueue(ns, "0badcafe", slot, QueueBodyOf(3, QUEUE_TRACKS))
    end)
    assertEqual(#log.queue, 1, "one queue request, none once it is held")
    assertEqual(ns.State.Get().queueHeldRev, 3, "held before the tab is ever opened")
    ns.Link.Session.Stop()
end)

test("a hidden Queue tab spends no slot on the queue when loading ahead is off", function()
    local ns = QueueSession(3)
    ns.db = { preloadPlaylists = false }
    local log = Companion(ns, 20, StateAnswerer(ns, 3), function() end)
    assertEqual(#log.queue, 0, "no queue request")
    assert(#log.state >= 4, "heartbeats carried on")
    ns.Link.Session.Stop()
end)

test("showing the Queue tab asks on the next tick, and the answer fills the pane's data", function()
    local ns, tab = QueueSession(3)
    local P = ns.Link.Protocol
    local before = ns.Link.Session.Stats().requests
    tab.visible = true
    assertEqual(ns.Link.Session.Stats().requests, before, "nothing happens inside the click")
    local log = Companion(ns, 10, StateAnswerer(ns, 3), function(slot)
        AnswerQueue(ns, "0badcafe", slot, QueueBodyOf(3, QUEUE_TRACKS))
    end)
    assertEqual(#log.queue, 1, "exactly one queue request, none once it is held")
    local s = ns.State.Get()
    assertEqual(#s.queue, 2, "rows")
    assertEqual(s.queue[1].title, "Moonwell Static", "first row")
    assertEqual(s.queue[2].duration, 61, "seconds")
    assertEqual(s.queueHeldRev, 3, "held")
    assertEqual(log.overlap, 0, "never two requests in flight")
    assertEqual(P.MSG_QUEUE_REQUEST, 5, "wire id")
    ns.Link.Session.Stop()
end)

test("a changed revision is fetched again, at most once every 5 s", function()
    local ns, tab = QueueSession(3)
    tab.visible = true
    local rev = 3
    Companion(ns, 12, function(slot)
        Answer(ns, nil, "0badcafe", slot, StateWithRev(rev))
    end, function(slot)
        AnswerQueue(ns, "0badcafe", slot, QueueBodyOf(rev, QUEUE_TRACKS))
    end)
    assertEqual(ns.State.Get().queueHeldRev, 3, "first fetch")
    rev = 4
    local log = Companion(ns, 12, function(slot)
        Answer(ns, nil, "0badcafe", slot, StateWithRev(rev))
    end, function(slot)
        AnswerQueue(ns, "0badcafe", slot, QueueBodyOf(rev, QUEUE_TRACKS))
    end)
    assertEqual(ns.State.Get().queueHeldRev, 4, "second fetch")
    assertEqual(#log.queue, 1, "one request for the one change")
    ns.Link.Session.Stop()
end)

test("a stale queue answer is dropped, asked again no sooner than 5 s, and the heartbeat is not starved", function()
    local ns, tab = QueueSession(3)
    tab.visible = true
    -- The companion keeps answering with a revision that is already old.
    local log = Companion(ns, 32, StateAnswerer(ns, 3), function(slot)
        AnswerQueue(ns, "0badcafe", slot, QueueBodyOf(2, QUEUE_TRACKS))
    end)
    assertEqual(#ns.State.Get().queue, 0, "never applied")
    assertEqual(ns.State.Get().queueHeldRev, 0, "never held")
    assert(#log.queue >= 4 and #log.queue <= 7, "asked repeatedly but sparsely, got " .. #log.queue)
    for i = 2, #log.queue do
        local gap = log.queue[i].at - log.queue[i - 1].at
        assertEqual(gap >= 4.95, true, "5 s apart, got " .. gap) -- 0.05 s look resolution
    end
    -- One heartbeat every 3 s is about 10 in 32 s; the queue must not eat them.
    assert(#log.state >= 8, "heartbeats kept their schedule, got " .. #log.state)
    local worst = 0
    for i = 2, #log.state do worst = math.max(worst, log.state[i].at - log.state[i - 1].at) end
    assertEqual(worst <= 5, true, "no heartbeat gap beyond 5 s, worst " .. worst)
    assertEqual(log.overlap, 0, "never two requests in flight")
    ns.Link.Session.Stop()
end)

test("a queue request is never sent while a heartbeat request is waiting", function()
    local ns, tab = QueueSession(3)
    tab.visible = true
    local orig = ns.Link.Reader.HasPending
    -- Pretend the reader is busy: no request of either kind may go out.
    ns.Link.Reader.HasPending = function() return true end
    local log = Companion(ns, 10, StateAnswerer(ns, 3), function() end)
    ns.Link.Reader.HasPending = orig
    assertEqual(#log.queue + #log.state, 0, "nothing sent while a request is in flight")
    ns.Link.Session.Stop()
end)

test("a multi-chunk queue answer reserves every slot it spans", function()
    local ns, tab = QueueSession(3)
    tab.visible = true
    local named, gen = {}, nil
    local orig = ns.Link.Reader.Expect
    ns.Link.Reader.Expect = function(g) named[#named + 1] = g return orig(g) end
    local log = Companion(ns, 10, StateAnswerer(ns, 3), function(slot)
        gen = slot
        AnswerQueue(ns, "0badcafe", slot, QueueBodyOf(3, QUEUE_TRACKS), 3)
    end)
    ns.Link.Reader.Expect = orig
    assertEqual(#log.queue, 1, "one queue request")
    assertEqual(#ns.State.Get().queue, 2, "all chunks applied")
    for _, g in ipairs(named) do
        assertEqual(g > gen and g < gen + 3, false, "slot " .. g .. " lies inside the span " ..
            gen .. ".." .. (gen + 2))
    end
    ns.Link.Session.Stop()
end)

test("a queue answer, even a stale one, keeps the link from going stale", function()
    local ns, tab = QueueSession(3)
    tab.visible = true
    -- Heartbeats go unanswered; only queue requests are, with an old revision.
    Companion(ns, 20, function() end, function(slot)
        AnswerQueue(ns, "0badcafe", slot, QueueBodyOf(2, QUEUE_TRACKS))
    end)
    assertEqual(ns.State.Get().connected, true, "still linked after 20 s")
    assertEqual(ns.State.Get().queueHeldRev, 0, "and the stale list was not applied")
    ns.Link.Session.Stop()
end)

test("losing the companion clears the queue and its revisions", function()
    local ns, tab = QueueSession(3)
    tab.visible = true
    Companion(ns, 8, StateAnswerer(ns, 3), function(slot)
        AnswerQueue(ns, "0badcafe", slot, QueueBodyOf(3, QUEUE_TRACKS))
    end)
    assertEqual(#ns.State.Get().queue, 2, "precondition: rows held")
    Step(20) -- nobody answers: stale after 15 s
    local s = ns.State.Get()
    assertEqual(s.connected, false, "stale")
    assertEqual(#s.queue, 0, "rows gone")
    assertEqual(s.queueRev, 0, "queueRev reset")
    assertEqual(s.queueHeldRev, 0, "queueHeldRev reset")
    ns.Link.Session.Stop()
end)

-- ---------------------------------------------------------------------------
-- List requests
-- ---------------------------------------------------------------------------

-- A MSG_LIST body: kind status rev item offset total count, then index rows.
local function ListBody(kind, status, rev, item, offset, total, rows, arts)
    local b = { kind, status, rev, math.floor(item / 256), item % 256, math.floor(offset / 256), offset % 256,
        math.floor(total / 256), total % 256, #(rows or {}) }
    local function put(s)
        b[#b + 1] = math.floor(#s / 256)
        b[#b + 1] = #s % 256
        for i = 1, #s do b[#b + 1] = s:byte(i) end
    end
    for i, r in ipairs(rows or {}) do
        b[#b + 1] = 3
        put(r)
        put("")
        b[#b + 1] = 0
        b[#b + 1] = 7
        b[#b + 1] = arts and arts[i] or 0
    end
    return b
end

local function AnswerList(ns, nonce, gen, body)
    local P = ns.Link.Protocol
    local bytes = { P.MAGIC0, P.MAGIC1, P.MSG_LIST, 5, 0, 1, #body }
    for _, v in ipairs(body) do bytes[#bytes + 1] = v end
    bytes[#bytes + 1] = P.CRC8(bytes)
    WowStub.SetFontData(ns.Link.Reader.SlotPath(gen), SlotBody(ns, P.SLOT_KIND_FRAME, gen, nonce, bytes))
end

local function LibrarySession(rev)
    local ns, disk = Fresh()
    local tab = { visible = false }
    ns.Player = { IsShown = function() return tab.shown ~= false end,
        IsPlaylistsTabVisible = function() return tab.visible end }
    ns.Link.Session.Start("0badcafe")
    WowStub.AdvanceTime(1)
    local b = Body("A", true, 0, 1000)
    b[#b + 1] = 0x14
    b[#b + 1] = rev
    Answer(ns, disk, "0badcafe", GenOf(OnStrip(ns)), b)
    Step(3)
    assertEqual(ns.State.Get().libraryRev, rev, "precondition: libraryRev")
    return ns, tab
end

-- Runs a companion for `seconds`, answering heartbeats with the library
-- revision and handing every list request's parameters to `onList(slot, req)`.
local function ListCompanion(ns, seconds, rev, onList, searchRev, lyricsRev)
    local P = ns.Link.Protocol
    local seen, requests, states = {}, {}, {}
    for _ = 1, seconds * 20 do
        WowStub.AdvanceTime(0.05)
        local f = OnStrip(ns)
        if f and not seen[GenOf(f)] then
            if f.msgType == P.MSG_REQUEST then
                seen[GenOf(f)] = true
                states[#states + 1] = GetTime()
                local b = Body("A", true, 0, 1000)
                b[#b + 1] = 0x14
                b[#b + 1] = type(rev) == "function" and rev() or rev
                if searchRev then
                    -- The search tags: can search, and the revision of its set.
                    for _, v in ipairs({ 0x19, 1, 0x1A, searchRev }) do b[#b + 1] = v end
                end
                if lyricsRev then
                    -- The lyrics revision tag.
                    for _, v in ipairs({ 0x1B, type(lyricsRev) == "function" and lyricsRev() or lyricsRev }) do
                        b[#b + 1] = v
                    end
                end
                Answer(ns, nil, "0badcafe", GenOf(f), b)
            elseif f.msgType == P.MSG_LIST_REQUEST then
                seen[GenOf(f)] = true
                local p = f.payload
                local req = { kind = p[5], rev = p[6], item = p[7] * 256 + p[8], offset = p[9] * 256 + p[10],
                    length = #p, at = GetTime() }
                requests[#requests + 1] = req
                onList(GenOf(f), req)
            end
        end
    end
    return requests, states
end

-- A companion with `total` playlists that answers a page of up to PAGE at once:
-- as many of these rows as fit the one frame AnswerList writes.
local PAGE = 18
local function PagesOf(ns, total, rev)
    return function(slot, req)
        local page = {}
        -- Every row comes with its cover, so no covers request is needed.
        local arts = {}
        for i = req.offset + 1, math.min(req.offset + PAGE, total) do
            page[#page + 1] = "P" .. i
            arts[#arts + 1] = 5
        end
        AnswerList(ns, "0badcafe", slot, ListBody(0, 0, rev, 2, req.offset, total, page, arts))
        ns.Link.Library.SetLastVisible(req.offset + #page)
    end
end

test("with the setting off a hidden Playlists tab spends no slot on the library", function()
    local ns = LibrarySession(2)
    ns.db.preloadPlaylists = false
    local requests = ListCompanion(ns, 12, 2, function() end)
    assertEqual(#requests, 0, "no list request")
    ns.Link.Session.Stop()
end)

test("a hidden Playlists tab preloads index pages only, then stops", function()
    local ns = LibrarySession(2)
    local requests = ListCompanion(ns, 14, 2, PagesOf(ns, 100, 2))
    assertEqual(#requests, 6, "five pages of 18, one of 10, and nothing after")
    for i, r in ipairs(requests) do
        assertEqual(r.kind, 0, "request " .. i .. " is an index page")
    end
    assertEqual(requests[2].offset, PAGE, "the second page")
    assertEqual(#ns.State.Get().library.rows, 100, "the window opens already filled")
    ns.Link.Session.Stop()
end)

test("preload is on when the setting was never written", function()
    local ns = LibrarySession(2)
    assertEqual(ns.db.preloadPlaylists, nil, "never written")
    local requests = ListCompanion(ns, 4, 2, PagesOf(ns, 10, 2))
    assertEqual(#requests >= 1, true, "asked")
    ns.Link.Session.Stop()
end)

test("a revision change starts the preload again", function()
    local ns = LibrarySession(2)
    local rev = 2
    local requests = ListCompanion(ns, 8, function() return rev end, PagesOf(ns, 10, 2))
    assertEqual(#requests, 1, "one page for revision 2")
    rev = 3
    requests = ListCompanion(ns, 10, function() return rev end, PagesOf(ns, 10, 3))
    assertEqual(requests[1].kind, 0, "the index")
    assertEqual(requests[1].rev, 3, "for the new revision")
    assertEqual(requests[1].offset, 0, "from the start")
    ns.Link.Session.Stop()
end)

test("nothing is preloaded while the player is hidden or the library revision is 0", function()
    local ns, tab = LibrarySession(2)
    tab.shown = false
    local requests = ListCompanion(ns, 8, 2, PagesOf(ns, 10, 2))
    assertEqual(#requests, 0, "hidden player")
    ns.Link.Session.Stop()
    ns = LibrarySession(0)
    requests = ListCompanion(ns, 8, 0, PagesOf(ns, 10, 0))
    assertEqual(#requests, 0, "no library")
    ns.Link.Session.Stop()
end)

test("list requests chain on the answer at about half a second each, not on the tick", function()
    local ns, tab = LibrarySession(2)
    tab.visible = true
    local requests = ListCompanion(ns, 12, 2, PagesOf(ns, 400, 2))
    local pages = {}
    for _, r in ipairs(requests) do
        if r.kind == 0 then pages[#pages + 1] = r end
    end
    assertEqual(#pages >= 8, true, "at least eight pages in twelve seconds, got " .. #pages)
    -- A heartbeat falls between two pages every three seconds or so and makes
    -- that gap longer; the others follow one another directly.
    local quick = 0
    for i = 3, #pages do
        if pages[i].at - pages[i - 1].at <= 0.75 then quick = quick + 1 end
    end
    assertEqual(quick >= (#pages - 2) * 2 / 3, true,
        "most pages follow within 0.75 s: " .. quick .. " of " .. (#pages - 2))
    ns.Link.Session.Stop()
end)

test("a heartbeat that falls due goes out before the next list request", function()
    local ns, tab = LibrarySession(2)
    tab.visible = true
    local requests, states = ListCompanion(ns, 20, 2, PagesOf(ns, 2000, 2))
    assertEqual(#requests > 10, true, "a long run of list requests")
    for i = 2, #states do
        assertEqual(states[i] - states[i - 1] <= 4.2, true,
            "heartbeat " .. i .. " came " .. (states[i] - states[i - 1]) .. " s after the one before")
    end
    ns.Link.Session.Stop()
end)

test("the visible Playlists tab asks for the index and pages it in as the answers arrive", function()
    local ns, tab = LibrarySession(2)
    tab.visible = true
    local names = { "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L" }
    local requests = ListCompanion(ns, 30, 2, function(slot, req)
        local from = req.offset + 1
        local page = {}
        for i = from, math.min(from + 9, #names) do page[#page + 1] = names[i] end
        AnswerList(ns, "0badcafe", slot, ListBody(0, 0, 2, 2, req.offset, #names, page))
        ns.Link.Library.SetLastVisible(req.offset + #page)
    end)
    assertEqual(requests[1].length, 10, "the slot and the six parameter bytes")
    assertEqual(requests[1].kind, 0, "the index first")
    assertEqual(requests[1].rev, 2, "the revision State announces")
    assertEqual(requests[1].offset, 0, "from the start")
    -- Covers for the playlist rows take turns with the pages (a covers request
    -- has kind 2), so the pages are counted on their own.
    local pages = {}
    for _, r in ipairs(requests) do
        if r.kind == 0 then pages[#pages + 1] = r end
    end
    assertEqual(pages[2].offset, 10, "then the next page")
    assertEqual(#pages, 2, "and no more once everything is loaded")
    assertEqual(#ns.State.Get().library.rows, 12, "rows loaded")
    assertEqual(ns.State.Get().library.rows[12].name, "L", "in order")
    ns.Link.Session.Stop()
end)

test("a song id is asked for at once, ahead of the index pages, and its answer reaches the callback", function()
    local ns, tab = LibrarySession(2)
    local P = ns.Link.Protocol
    local ID = "4uLU6hMCjMI75M1A2tKUQC"
    tab.visible = true
    -- A long index, so pages keep coming while the song id is wanted.
    local pages = PagesOf(ns, 400, 2)
    local got, calls, askedAt
    local requests = ListCompanion(ns, 6, 2, function(slot, req)
        if req.kind == P.LIST_TRACK_ID then
            local b = { 3, 0, 2, 0, req.item, 0, req.offset, 0, 1, 1, 0, #ID }
            for i = 1, #ID do b[#b + 1] = ID:byte(i) end
            AnswerList(ns, "0badcafe", slot, b)
            return
        end
        pages(slot, req)
        local library = ns.State.Get().library
        if not askedAt and library and #library.rows >= 18 then
            askedAt, calls = GetTime(), 0
            ns.Link.Library.TrackID(3, 5, function(id) got, calls = id, calls + 1 end)
        end
    end)
    assertEqual(askedAt ~= nil, true, "precondition: the index was loading")
    local songRequest, pagesAfter = nil, 0
    for _, r in ipairs(requests) do
        if r.kind == P.LIST_TRACK_ID then songRequest = songRequest or r
        elseif songRequest then pagesAfter = pagesAfter + 1 end
    end
    assertEqual(songRequest ~= nil, true, "a song id request went out")
    assertEqual(songRequest.item, 3, "library row")
    assertEqual(songRequest.offset, 5, "song number")
    assertEqual(songRequest.rev, 2, "revision")
    assertEqual(songRequest.at - askedAt < 1.5, true, "within the next second or so")
    assertEqual(got, ID, "the callback got the id")
    assertEqual(calls, 1, "once")
    assertEqual(pagesAfter > 0, true, "the pages carried on after it")
    ns.Link.Session.Stop()
end)

test("losing the companion forgets the library", function()
    local ns, tab = LibrarySession(2)
    tab.visible = true
    ListCompanion(ns, 8, 2, function(slot, req)
        AnswerList(ns, "0badcafe", slot, ListBody(0, 0, 2, 2, req.offset, 1, { "A" }))
    end)
    assertEqual(#ns.State.Get().library.rows, 1, "precondition: rows held")
    Step(20)
    assertEqual(ns.State.Get().connected, false, "stale")
    assertEqual(ns.State.Get().library, nil, "library gone")
    assertEqual(ns.State.Get().libraryRev, 0, "libraryRev reset")
    ns.Link.Session.Stop()
end)

-- ---------------------------------------------------------------------------
-- Search requests
-- ---------------------------------------------------------------------------

-- A session whose Search window is open (or not) with a search just typed: the
-- companion announces set `rev` in its heartbeats.
local function SearchSession(open)
    local ns, tab = LibrarySession(2)
    tab.search = open
    ns.Player.IsSearchVisible = function() return tab.search end
    -- The set is announced before the first heartbeat of the run below, as it is
    -- once a typed query has been acted on.
    ns.State.Set({ canSearch = true, searchRev = 4,
        search = { query = "abba", rev = 0, status = "loading", total = 0, rows = {}, depth = 0 } })
    return ns, tab
end

-- Answers search results with `total` playlists as one page, and library pages.
local function SearchAnswerer(ns, total)
    return function(slot, req)
        if req.kind == 4 then
            local names, arts = {}, {}
            for i = 1, total do names[i], arts[i] = "R" .. i, 5 end
            AnswerList(ns, "0badcafe", slot, ListBody(4, 0, 4, req.item, req.offset, total, names, arts))
        elseif req.kind == 0 then
            PagesOf(ns, 10, 2)(slot, req)
        end
    end
end

test("a search is asked for ahead of the library's hidden preloading", function()
    local ns = SearchSession(true)
    local requests = ListCompanion(ns, 6, 2, SearchAnswerer(ns, 3), 4)
    assertEqual(#requests >= 2, true, "requests were made")
    assertEqual(requests[1].kind, 4, "the search results first")
    assertEqual(requests[1].rev, 4, "for the announced set")
    assertEqual(requests[1].offset, 0, "from the top")
    local firstIndex
    for i, r in ipairs(requests) do
        if r.kind == 0 then firstIndex = i break end
    end
    assertEqual(firstIndex ~= nil and firstIndex > 1, true, "the library's index comes after")
    assertEqual(#ns.State.Get().search.rows, 3, "the rows were applied")
    assertEqual(ns.State.Get().search.status, "ok")
    ns.Link.Session.Stop()
end)

test("a visible Playlists tab does not hold a search back, and a heartbeat still goes first", function()
    local ns, tab = SearchSession(true)
    tab.visible = true
    local requests, states = ListCompanion(ns, 8, 2, SearchAnswerer(ns, 3), 4)
    assertEqual(requests[1].kind, 4, "search before the visible library")
    for i = 2, #states do
        assertEqual(states[i] - states[i - 1] <= 4.2, true, "heartbeat " .. i .. " on time")
    end
    ns.Link.Session.Stop()
end)

test("nothing is asked for a search while its window is hidden", function()
    local ns = SearchSession(false)
    local requests = ListCompanion(ns, 6, 2, SearchAnswerer(ns, 3), 4)
    for _, r in ipairs(requests) do
        assertEqual(r.kind, 0, "only the library's preload goes out")
    end
    assertEqual(#ns.State.Get().search.rows, 0)
    ns.Link.Session.Stop()
end)

test("rows are asked for in the frame the state answer with the new search revision is applied", function()
    local ns, tab = LibrarySession(2)
    local P = ns.Link.Protocol
    tab.search = true
    ns.Player.IsSearchVisible = function() return tab.search end
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Link/Controls.lua"))("WoWify", ns)
    ns.State.Set({ canSearch = true, searchRev = 3 })
    local log = RecordFrames(ns)
    local appliedAt, commandSeen
    ns.State.Subscribe("searchRev", function(_, s)
        if s.searchRev == 4 and not appliedAt then appliedAt = GetTime() end
    end)
    assertEqual(ns.Link.Search.Submit("abba"), true, "submitted")
    local seen = {}
    for _ = 1, 12 * 100 do
        WowStub.AdvanceTime(0.01)
        local f = OnStrip(ns)
        if f and not seen[f.msgType .. ":" .. (f.seq or 0) .. ":" .. (f.payload and f.payload[4] or 0)] then
            if f.msgType == P.MSG_COMMAND then
                commandSeen = true
            elseif f.msgType == P.MSG_REQUEST and not seen[GenOf(f)] then
                seen[GenOf(f)] = true
                local b = Body("A", true, 0, 1000)
                for _, v in ipairs({ 0x14, 2, 0x19, 1, 0x1A, commandSeen and 4 or 3 }) do b[#b + 1] = v end
                Answer(ns, nil, "0badcafe", GenOf(f), b)
            elseif f.msgType == P.MSG_LIST_REQUEST and not seen[GenOf(f)] then
                seen[GenOf(f)] = true
                if f.payload[5] == P.LIST_SEARCH then
                    AnswerList(ns, "0badcafe", GenOf(f), ListBody(4, 0, 4, f.payload[7] * 256 + f.payload[8],
                        0, 3, { "R1", "R2", "R3" }, { 5, 5, 5 }))
                end
            end
        end
        if #ns.State.Get().search.rows > 0 then break end
    end
    assert(appliedAt, "the new search revision was applied")
    local listAt
    for _, e in ipairs(OfType(log, P.MSG_LIST_REQUEST)) do
        if e.payload[5] == P.LIST_SEARCH then listAt = e.at break end
    end
    assert(listAt, "the rows were asked for")
    -- Not 0.05 s: when the state is applied the follow-up request of the command
    -- is on the strip, shown 0.2 s before (the read comes 0.5 s after the first
    -- request, the follow-up follows it by the 0.3 s command dwell). That frame
    -- keeps its full 0.3 s dwell so the companion is sure to see it, which
    -- leaves 0.1 s to wait.
    assert(listAt - appliedAt <= 0.12, "rows asked " .. (listAt - appliedAt) .. " s after the revision was applied")
    ns.Link.Session.Stop()
end)

test("losing the companion forgets the search", function()
    local ns = SearchSession(true)
    ListCompanion(ns, 4, 2, SearchAnswerer(ns, 3), 4)
    assertEqual(#ns.State.Get().search.rows, 3, "precondition: rows held")
    Step(20)
    assertEqual(ns.State.Get().connected, false, "stale")
    assertEqual(ns.State.Get().search, nil, "search gone")
    assertEqual(ns.State.Get().searchRev, 0, "searchRev reset")
    ns.Link.Session.Stop()
end)

-- ---------------------------------------------------------------------------
-- Lyrics requests
-- ---------------------------------------------------------------------------

-- A session whose Lyrics pane is open (or not); the heartbeats announce lyrics
-- revision 6 (see ListCompanion's last argument).
local function LyricsSession(open)
    local ns, tab = LibrarySession(2)
    tab.lyrics = open
    ns.Player.IsLyricsTabVisible = function() return tab.lyrics end
    -- Announced before the first heartbeat of the run below.
    ns.State.Set({ lyricsRev = 6 })
    return ns, tab
end

-- Answers lyrics requests with `total` lines, LYRIC_PAGE at a time (what fits
-- the one frame AnswerList writes), and library pages.
local LYRIC_PAGE = 4
local function LyricsAnswerer(ns, total, rev)
    return function(slot, req)
        if req.kind == 7 then
            local b = { 7, 0, rev, 0, 0, math.floor(req.offset / 256), req.offset % 256,
                math.floor(total / 256), total % 256, 0 }
            local count = 0
            for i = req.offset + 1, math.min(req.offset + LYRIC_PAGE, total) do
                local text = "L" .. i
                for _, v in ipairs({ 0, 0, 0, i * 10, 0, #text }) do b[#b + 1] = v end
                for k = 1, #text do b[#b + 1] = text:byte(k) end
                count = count + 1
            end
            b[10] = count
            AnswerList(ns, "0badcafe", slot, b)
        elseif req.kind == 0 then
            PagesOf(ns, 10, 2)(slot, req)
        end
    end
end

test("lyrics are asked page after page ahead of the library's hidden preloading", function()
    local ns = LyricsSession(true)
    local requests = ListCompanion(ns, 8, 2, LyricsAnswerer(ns, 10, 6), nil, 6)
    assertEqual(requests[1].kind, 7, "the lyrics first")
    assertEqual(requests[1].rev, 6, "for the announced revision")
    assertEqual(requests[1].item, 0, "item 0")
    assertEqual(requests[1].offset, 0, "from the top")
    assertEqual(requests[2].kind, 7, "then the next page")
    assertEqual(requests[2].offset, LYRIC_PAGE, "after the lines held")
    local firstIndex
    for i, r in ipairs(requests) do
        if r.kind == 0 then firstIndex = i break end
    end
    assertEqual(firstIndex, 4, "the index waits for all three pages of lyrics")
    local s = ns.State.Get()
    assertEqual(#s.lyrics, 10, "every line held")
    assertEqual(s.lyrics[2].text, "L2", "text")
    assertEqual(s.lyrics[2].time, 0.02, "seconds")
    assertEqual(s.lyricsStatus, "ok")
    assertEqual(s.lyricsSynced, true)
    assertEqual(s.lyricsHeldRev, 6)
    ns.Link.Session.Stop()
end)

test("a visible Playlists tab is served before the lyrics, a heartbeat still goes first", function()
    local ns, tab = LyricsSession(true)
    tab.visible = true
    local requests, states = ListCompanion(ns, 8, 2, LyricsAnswerer(ns, 10, 6), nil, 6)
    assertEqual(requests[1].kind, 0, "the visible library first")
    local lyricsAt
    for i, r in ipairs(requests) do
        if r.kind == 7 then lyricsAt = i break end
    end
    assertEqual(lyricsAt ~= nil and lyricsAt > 1, true, "the lyrics follow")
    for i = 2, #states do
        assertEqual(states[i] - states[i - 1] <= 4.2, true, "heartbeat " .. i .. " on time")
    end
    ns.Link.Session.Stop()
end)

test("nothing is asked for lyrics while the pane is hidden or lyrics are off", function()
    local ns = LyricsSession(false)
    local requests = ListCompanion(ns, 5, 2, LyricsAnswerer(ns, 10, 6), nil, 6)
    for _, r in ipairs(requests) do
        assertEqual(r.kind, 0, "only the library's preload goes out")
    end
    ns.Link.Session.Stop()
    ns = LyricsSession(true)
    ns.db.lyricsEnabled = false
    requests = ListCompanion(ns, 5, 2, LyricsAnswerer(ns, 10, 6), nil, 6)
    for _, r in ipairs(requests) do
        assertEqual(r.kind, 0, "the setting off: nothing for lyrics")
    end
    ns.Link.Session.Stop()
end)

test("stopping the link forgets the lyrics, so the same revision is fetched again afterwards", function()
    local ns = LyricsSession(true)
    ListCompanion(ns, 5, 2, LyricsAnswerer(ns, 6, 6), nil, 6)
    assertEqual(#ns.State.Get().lyrics, 6, "precondition: lines held")
    ns.Link.Session.Stop()
    local s = ns.State.Get()
    assertEqual(s.lyrics, nil, "lines gone")
    assertEqual(s.lyricsHeldRev, nil, "held revision gone")
    -- The same revision, announced again, is not taken for already fetched.
    ns.State.Set({ connected = true, lyricsRev = 6 })
    local req = ns.Link.Lyrics.NextRequest(GetTime(), ns.State.Get(), true, false)
    assertEqual(req ~= nil and req.kind, 7, "asked again")
    assertEqual(req.offset, 0, "from the top")
end)

test("losing the companion forgets the lyrics", function()
    local ns = LyricsSession(true)
    ListCompanion(ns, 5, 2, LyricsAnswerer(ns, 6, 6), nil, 6)
    assertEqual(#ns.State.Get().lyrics, 6, "precondition: lines held")
    Step(20)
    local s = ns.State.Get()
    assertEqual(s.connected, false, "stale")
    assertEqual(s.lyrics, nil, "lines gone")
    assertEqual(s.lyricsStatus, nil, "status gone")
    assertEqual(s.lyricsRev, 0, "lyricsRev reset")
    ns.Link.Session.Stop()
end)

-- ---------------------------------------------------------------------------
-- Views: a second window tells the link what is on screen
-- ---------------------------------------------------------------------------

test("a view that is on screen lets a hidden small player's link ask and command", function()
    local ns, disk = Fresh()
    local shown = true
    ns.Player = { IsShown = function() return shown end }
    Connected(ns, disk)
    shown = false
    Step(1)
    assertEqual(ns.Link.Session.CanCommand(), false, "nothing shows the player")
    ns.Views.Register("full", { IsVisible = function() return true end })
    assertEqual(ns.Link.Session.CanCommand(), true, "a view is on screen")
    local log = RecordFrames(ns)
    Step(4)
    assert(#OfType(log, ns.Link.Protocol.MSG_REQUEST) >= 1, "the tick asks")
    ns.Link.Session.Stop()
end)

test("a view that is on screen with the small player's IsVisible false keeps the link asking", function()
    local ns, disk = Fresh()
    local visible, playerVisible = false, true
    ns.Player = { IsVisible = function() return playerVisible end }
    Connected(ns, disk)
    playerVisible = false
    ns.Views.Register("full", { IsVisible = function() return visible end })
    Step(1)
    assertEqual(ns.Link.Session.CanCommand(), false, "view hidden")
    visible = true
    assertEqual(ns.Link.Session.CanCommand(), true, "view shown")
    ns.Link.Session.Stop()
end)

test("QueueWanted is true when a view shows the queue, and not for a view that does not", function()
    local ns = Fresh()
    local S = ns.Link.Session
    ns.Player = { IsShown = function() return false end }
    assertEqual(S.QueueWanted(), false, "nothing")
    ns.Views.Register("full", { IsVisible = function() return true end })
    assertEqual(S.QueueWanted(), false, "a view that is shown but has no queue")
    local queue = false
    ns.Views.Register("full", { IsVisible = function() return true end, ShowsQueue = function() return queue end })
    assertEqual(S.QueueWanted(), false, "queue not shown")
    queue = true
    assertEqual(S.QueueWanted(), true, "queue shown")
end)

-- A library session whose small player is hidden, with loading ahead off so
-- only a visible list makes the library asked for.
local function HiddenPlayerSession(open)
    local ns, tab = LibrarySession(2)
    tab.shown = false
    ns.db.preloadPlaylists = false
    local view = { IsVisible = function() return true end }
    for question, flag in pairs(open) do view[question] = function() return flag end end
    ns.Views.Register("full", view)
    return ns, tab
end

test("a view showing the library gets list requests while the small player is hidden", function()
    local ns = HiddenPlayerSession({})
    local requests = ListCompanion(ns, 5, 2, PagesOf(ns, 10, 2))
    assertEqual(#requests, 0, "a view that shows no library asks for none")
    ns.Link.Session.Stop()
    ns = HiddenPlayerSession({ ShowsLibrary = true })
    requests = ListCompanion(ns, 5, 2, PagesOf(ns, 10, 2))
    assertEqual(#requests >= 1, true, "the library is asked for")
    assertEqual(requests[1].kind, 0, "the playlist index")
    ns.Link.Session.Stop()
end)

test("a view showing search gets search requests while the small player is hidden", function()
    local ns = HiddenPlayerSession({ ShowsSearch = true })
    ns.State.Set({ canSearch = true, searchRev = 4,
        search = { query = "abba", rev = 0, status = "loading", total = 0, rows = {}, depth = 0 } })
    local requests = ListCompanion(ns, 6, 2, SearchAnswerer(ns, 3), 4)
    assertEqual(requests[1] ~= nil and requests[1].kind, 4, "the search results")
    ns.Link.Session.Stop()
end)

test("a view showing lyrics gets lyrics requests while the small player is hidden", function()
    local ns = HiddenPlayerSession({ ShowsLyrics = true })
    ns.State.Set({ lyricsRev = 6 })
    local requests = ListCompanion(ns, 8, 2, LyricsAnswerer(ns, 10, 6), nil, 6)
    assertEqual(requests[1] ~= nil and requests[1].kind, 7, "the lyrics")
    ns.Link.Session.Stop()
end)

test("SlotsUsed is the slot counter: zero before any request, the last slot named after", function()
    local ns, disk = Fresh()
    assertEqual(ns.Link.Session.SlotsUsed(), 0, "nothing named yet")
    ns.Link.Session.Start("0badcafe")
    WowStub.AdvanceTime(1)
    local gen = GenOf(OnStrip(ns))
    assertEqual(ns.Link.Session.SlotsUsed(), gen, "the slot on the strip is the last one named")
    Answer(ns, disk, "0badcafe", gen, Body("A", true, 0, 100))
    Step(3)
    assertEqual(ns.Link.Session.SlotsUsed(), ns.Link.Session.Stats().gen, "the same number Stats reports")
    assertEqual(ns.Link.Session.SlotsUsed() >= gen, true, "it never goes down")
    ns.Link.Session.Stop()
end)

test("the heartbeat comes sooner while a queue change is awaited, and not after it showed", function()
    local ns = Fresh()
    local S = ns.Link.Session
    assertEqual(S.HeartbeatGap(100, nil, nil, 4), 3, "nothing awaited")
    assertEqual(S.HeartbeatGap(100, 105, 4, 4), 0.7, "the old revision still: look again soon")
    assertEqual(S.HeartbeatGap(100, 105, 4, 5), 3, "the new revision is here")
    assertEqual(S.HeartbeatGap(106, 105, 4, 4), 3, "given up after the window")
    Done()
end)

-- THE SHORT PAUSE. A companion whose session token carries the marker and the
-- no-hold bit may be asked to answer at once, and is read after 0.2 s.
local NEW_TOKEN, CAPS2_TOKEN, ROWS_TOKEN, OLD_TOKEN = "12345a71", "12345a72", "12345a73", "12345678"

local function IsFlagged(P, frame)
    if frame.msgType == P.MSG_REQUEST then return #frame.payload == 5 and frame.payload[5] == P.REQUEST_NO_HOLD end
    if frame.msgType == P.MSG_LIST_REQUEST then return frame.payload[5] >= P.LIST_NO_HOLD end
    return false
end

-- Records every request frame shown and every Expect (slot, delay).
local function Watch(ns)
    local P = ns.Link.Protocol
    local log, frames = {}, {}
    local sendBytes = ns.Link.Strip.SendBytes
    ns.Link.Strip.SendBytes = function(bytes)
        local f = P.DecodeFrame(bytes)
        if f and (f.msgType == P.MSG_REQUEST or f.msgType == P.MSG_LIST_REQUEST
            or f.msgType == P.MSG_QUEUE_REQUEST) then
            frames[GenOf(f)] = f
        end
        return sendBytes(bytes)
    end
    local expect = ns.Link.Reader.Expect
    ns.Link.Reader.Expect = function(g, d)
        local f = frames[g]
        log[#log + 1] = { slot = g, delay = d, frame = f, flagged = f and IsFlagged(P, f) or nil }
        return expect(g, d)
    end
    return log
end

local function Put(b, s)
    b[#b + 1] = math.floor(#s / 256)
    b[#b + 1] = #s % 256
    for i = 1, #s do b[#b + 1] = s:byte(i) end
end

-- A companion that answers states (library revision 2) and the list kinds of a
-- one-playlist library of 100 songs; opts.skip(slot, entry) returns true to leave
-- a request unanswered; opts.each() runs every step.
local function ShortCompanion(ns, seconds, nonce, opts)
    local P = ns.Link.Protocol
    opts = opts or {}
    local seen = {}
    for _ = 1, seconds * 20 do
        WowStub.AdvanceTime(0.05)
        if opts.each then opts.each() end
        local f = OnStrip(ns)
        if f and (f.msgType == P.MSG_REQUEST or f.msgType == P.MSG_LIST_REQUEST) and not seen[GenOf(f)] then
            local slot = GenOf(f)
            seen[slot] = true
            if not (opts.skip and opts.skip(slot, f, IsFlagged(P, f))) then
                if f.msgType == P.MSG_REQUEST then
                    local b = Body("A", true, 0, 1000)
                    b[#b + 1] = 0x14
                    b[#b + 1] = 2
                    Answer(ns, nil, nonce, slot, b)
                else
                    local p = f.payload
                    local kind, offset = p[5] % P.LIST_NO_HOLD, p[9] * 256 + p[10]
                    local b
                    if kind == P.LIST_INDEX then
                        b = { 0, 0, p[6], p[7], p[8], p[9], p[10], 0, 1, 1, 3 }
                        Put(b, "L") Put(b, "")
                        b[#b + 1] = 0 b[#b + 1] = 100 b[#b + 1] = 0
                    elseif kind == P.LIST_TRACKS then
                        local n = math.min(16, 100 - offset)
                        b = { 1, 0, p[6], p[7], p[8], p[9], p[10], 0, 100, n }
                        for i = 1, n do
                            Put(b, "T" .. (offset + i)) Put(b, "A")
                            for _, v in ipairs({ 0, 0, 3, 232 }) do b[#b + 1] = v end
                        end
                        AnswerList(ns, nonce, slot, b)
                        ns.Link.Library.SetLastVisible(offset + n)
                        b = nil
                    end
                    if b then AnswerList(ns, nonce, slot, b) end
                end
            end
        end
    end
end

local function TokenSession(token, withTab)
    local ns = Fresh()
    ns.Player = { IsShown = function() return true end,
        IsPlaylistsTabVisible = function() return withTab == true end }
    if withTab then
        assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Link/SongCovers.lua"))("WoWify", ns)
    end
    if token then WriteSession(ns, token) end
    return ns
end

local function ShortLog(token)
    local ns = TokenSession(token)
    local log = Watch(ns)
    ns.Link.Session.Start("0badcafe")
    ShortCompanion(ns, 12, "0badcafe")
    ns.Link.Session.Stop()
    return log, ns
end

local function AssertFlagsMatchDelay(log)
    for _, e in ipairs(log) do
        if e.flagged then assertEqual(e.delay, 0.2, "a flagged request is read after 0.2 s")
        else assertEqual(e.delay, nil, "an unflagged request is read after 0.5 s") end
    end
end

test("a new companion's token turns the short pause on", function()
    local log, ns = ShortLog(NEW_TOKEN)
    local flagged = 0
    for _, e in ipairs(log) do if e.flagged then flagged = flagged + 1 end end
    assertEqual(flagged >= 2, true, "state requests are flagged, got " .. flagged)
    AssertFlagsMatchDelay(log)
    assertEqual(ns.Link.Session.Stats().noHoldAllowed, true, "allowed")
    assertEqual(ns.Link.Session.Stats().shortRequests >= 2, true, "counted")
    assertEqual(ns.Link.Session.Stats().shortLost, 0, "none lost")
end)

local UNFLAGGED = { ["an old companion's"] = OLD_TOKEN, ["a companion with only the picture bit's"] = CAPS2_TOKEN }
for name, token in pairs(UNFLAGGED) do
    test(name .. " token keeps every request unflagged and read at 0.5 s", function()
        local log, ns = ShortLog(token)
        assertEqual(#log >= 3, true, "requests went out")
        for _, e in ipairs(log) do
            assertEqual(e.flagged ~= true, true, "no flag")
            assertEqual(e.delay, nil, "read at 0.5 s")
        end
        assertEqual(ns.Link.Session.Stats().noHoldAllowed, false, "not allowed")
        assertEqual(ns.Link.Session.Stats().shortRequests, 0, "none counted")
    end)
end

test("no sentinel at all keeps the long pause", function()
    local log, ns = ShortLog(nil)
    assertEqual(#log >= 3, true, "requests went out")
    for _, e in ipairs(log) do
        assertEqual(e.flagged ~= true, true, "no flag")
        assertEqual(e.delay, nil, "read at 0.5 s")
    end
    assertEqual(ns.Link.Session.Stats().noHoldAllowed, false, "not allowed")
end)

local function PageLog(token)
    local ns = TokenSession(token, true)
    local log = Watch(ns)
    local opened
    ns.Link.Session.Start("0badcafe")
    ShortCompanion(ns, 30, "0badcafe", { each = function()
        local library = ns.State.Get().library
        if not opened and library and #library.rows >= 1 then
            opened = true
            ns.Link.Library.Open(0)
        end
    end })
    ns.Link.Session.Stop()
    return log, ns
end

test("an old companion's token flags no page request, at offset 0 or above", function()
    local log, ns = PageLog(OLD_TOKEN)
    local P, further = ns.Link.Protocol, 0
    for _, e in ipairs(log) do
        local f = e.frame
        if f and f.msgType == P.MSG_LIST_REQUEST and f.payload[5] % 128 == P.LIST_TRACKS
            and f.payload[9] * 256 + f.payload[10] > 0 then further = further + 1 end
        assertEqual(e.flagged ~= true, true, "no flag")
        assertEqual(e.delay, nil, "read at 0.5 s")
    end
    assertEqual(further >= 2, true, "further pages were asked for, got " .. further)
end)

test("the first page of a list and a covers request are never flagged, a further page is", function()
    local log, ns = PageLog(NEW_TOKEN)
    local P = ns.Link.Protocol
    local first, further, others = 0, 0, 0
    for _, e in ipairs(log) do
        local f = e.frame
        if f and f.msgType == P.MSG_LIST_REQUEST then
            local kind, offset = f.payload[5] % 128, f.payload[9] * 256 + f.payload[10]
            if kind == P.LIST_TRACKS and offset > 0 then
                further = further + 1
                assertEqual(e.flagged, true, "a further page is flagged")
                assertEqual(f.payload[5], P.LIST_TRACKS + P.LIST_NO_HOLD, "in the kind byte")
            else
                if kind == P.LIST_TRACKS then first = first + 1 else others = others + 1 end
                assertEqual(e.flagged ~= true, true, "kind " .. kind .. " offset " .. offset .. " is not flagged")
            end
        end
    end
    assertEqual(first >= 1, true, "the first page was asked for")
    assertEqual(further >= 2, true, "further pages were asked for, got " .. further)
    assertEqual(others >= 1, true, "the index (or covers) was asked for")
    AssertFlagsMatchDelay(log)
end)

test("a lost short read turns the short pause off for a while, and a new start allows it again", function()
    local ns = TokenSession(NEW_TOKEN)
    local log = Watch(ns)
    local S = ns.Link.Session
    S.Start("0badcafe")
    local lostSlot
    ShortCompanion(ns, 4, "0badcafe")
    ShortCompanion(ns, 10, "0badcafe", { skip = function(slot, _, flagged)
        if flagged and not lostSlot then lostSlot = slot return true end
    end })
    assertEqual(lostSlot ~= nil, true, "a flagged request went unanswered")
    assertEqual(S.Stats().shortLost, 1, "one short read lost")
    assertEqual(S.Stats().noHoldAllowed, false, "the short pause is off")
    local after = 0
    for _, e in ipairs(log) do
        if e.slot > lostSlot then
            after = after + 1
            assertEqual(e.flagged ~= true, true, "no flag after the loss")
            assertEqual(e.delay, nil, "read at 0.5 s after the loss")
        end
    end
    assertEqual(after >= 1, true, "requests went on")
    S.Stop()
    S.Start("0badcb00")
    ShortCompanion(ns, 8, "0badcb00")
    assertEqual(S.Stats().noHoldAllowed, true, "allowed again after a new start")
    local last
    for _, e in ipairs(log) do
        if e.frame and e.frame.msgType == ns.Link.Protocol.MSG_REQUEST then last = e end
    end
    assertEqual(last.flagged, true, "flagged again")
    S.Stop()
end)

test("WantsNoHold flags state requests and further pages only", function()
    local ns = Fresh()
    local P, W = ns.Link.Protocol, ns.Link.Session.WantsNoHold
    assertEqual(W(P.MSG_REQUEST), true, "state request")
    assertEqual(W(P.MSG_REQUEST, nil, 0), true, "state request ignores offset")
    for _, kind in ipairs({ P.LIST_TRACKS, P.LIST_SEARCH_TRACKS, P.LIST_SEARCH }) do
        assertEqual(W(P.MSG_LIST_REQUEST, kind, 18), true, "page above 0, kind " .. kind)
        assertEqual(W(P.MSG_LIST_REQUEST, kind, 0), false, "first page, kind " .. kind)
    end
    for _, kind in ipairs({ P.LIST_INDEX, P.LIST_COVERS, P.LIST_TRACK_ID, P.LIST_SEARCH_COVERS, P.LIST_LYRICS,
        P.LIST_SEARCH_TRACK_ID, P.LIST_SONG_COVERS, P.LIST_SEARCH_SONG_COVERS }) do
        assertEqual(W(P.MSG_LIST_REQUEST, kind, 18), false, "kind " .. kind .. " keeps the long pause")
    end
    assertEqual(W(P.MSG_QUEUE_REQUEST), false, "queue request")
    assertEqual(W(P.MSG_HELLO), false, "hello")
end)

test("the follow-up of a command is a flagged state request", function()
    local ns = TokenSession(NEW_TOKEN)
    local log = Watch(ns)
    local S = ns.Link.Session
    S.Start("0badcafe")
    ShortCompanion(ns, 6, "0badcafe")
    local before = #log
    assertEqual(S.Command({ 0x02 }, { "title" }), true, "command sent")
    ShortCompanion(ns, 2, "0badcafe")
    local follow
    for i = before + 1, #log do
        if log[i].frame and log[i].frame.msgType == ns.Link.Protocol.MSG_REQUEST then follow = log[i] break end
    end
    assertEqual(follow ~= nil, true, "a request followed the command")
    assertEqual(follow.flagged, true, "flagged")
    assertEqual(follow.delay, 0.2, "read after 0.2 s")
    S.Stop()
end)

test("a token with the picture bit tells Ingest the companion places rows, before any covers answer", function()
    local ns = TokenSession(ROWS_TOKEN)
    ns.Link.Session.Start("0badcafe")
    ShortCompanion(ns, 3, "0badcafe")
    assertEqual(ns.Link.Ingest.RowPlacesKnown(), true, "known from the token")
    ns.Link.Session.Stop()
    for _, token in ipairs({ NEW_TOKEN, OLD_TOKEN }) do
        ns = TokenSession(token)
        ns.Link.Session.Start("0badcafe")
        ShortCompanion(ns, 3, "0badcafe")
        assertEqual(ns.Link.Ingest.RowPlacesKnown(), false, "token " .. token .. " says nothing")
        ns.Link.Session.Stop()
    end
end)

test("row places are forgotten when the link is lost and noted again by the next token", function()
    local ns = TokenSession(ROWS_TOKEN)
    local S = ns.Link.Session
    S.Start("0badcafe")
    ShortCompanion(ns, 3, "0badcafe")
    assertEqual(ns.State.Get().connected, true, "connected")
    assertEqual(ns.Link.Ingest.RowPlacesKnown(), true, "known")
    Step(30)
    assertEqual(ns.State.Get().connected, false, "the link was lost")
    assertEqual(ns.Link.Ingest.RowPlacesKnown(), false, "forgotten")
    S.Stop()
    S.Start("0badcb00")
    ShortCompanion(ns, 3, "0badcb00")
    assertEqual(ns.Link.Ingest.RowPlacesKnown(), true, "noted again by the next token")
    S.Stop()
end)

test("a token with both bits allows the short pause and notes row places", function()
    local ns = TokenSession(ROWS_TOKEN)
    local log = Watch(ns)
    ns.Link.Session.Start("0badcafe")
    ShortCompanion(ns, 8, "0badcafe")
    assertEqual(ns.Link.Session.Stats().noHoldAllowed, true, "allowed")
    local flagged = 0
    for _, e in ipairs(log) do if e.flagged then flagged = flagged + 1 end end
    assertEqual(flagged >= 2, true, "state requests are flagged, got " .. flagged)
    ns.Link.Session.Stop()
end)

test("row places come back when the link recovers without a restart, if the token said so", function()
    for token, expected in pairs({ [ROWS_TOKEN] = true, [OLD_TOKEN] = false, [NEW_TOKEN] = false }) do
        local ns = TokenSession(token)
        local S = ns.Link.Session
        S.Start("0badcafe")
        ShortCompanion(ns, 3, "0badcafe")
        Step(30)
        assertEqual(ns.State.Get().connected, false, "the link was lost")
        assertEqual(ns.Link.Ingest.RowPlacesKnown(), false, "forgotten while lost")
        ShortCompanion(ns, 8, "0badcafe")
        assertEqual(ns.State.Get().connected, true, "recovered")
        assertEqual(ns.Link.Ingest.RowPlacesKnown(), expected, "token " .. token .. " after recovery")
        S.Stop()
    end
end)

test("the short pause survives a link that dropped and came back with no short read lost", function()
    local ns = TokenSession(NEW_TOKEN)
    local log = Watch(ns)
    local S = ns.Link.Session
    S.Start("0badcafe")
    ShortCompanion(ns, 3, "0badcafe")
    ns.State.Set({ connected = false })
    assertEqual(S.Stats().shortLost, 0, "nothing lost")
    ShortCompanion(ns, 8, "0badcafe")
    assertEqual(S.Stats().noHoldAllowed, true, "still allowed")
    local last
    for _, e in ipairs(log) do
        if e.frame and e.frame.msgType == ns.Link.Protocol.MSG_REQUEST then last = e end
    end
    assertEqual(last.flagged, true, "flagged after the recovery")
    S.Stop()
end)

local function LoseOneShortRead(ns)
    local lostSlot
    ShortCompanion(ns, 6, "0badcafe", { skip = function(slot, _, flagged)
        if flagged and not lostSlot then lostSlot = slot return true end
    end })
    return lostSlot
end

local function LastStateRequest(ns, log)
    local last
    for _, e in ipairs(log) do
        if e.frame and e.frame.msgType == ns.Link.Protocol.MSG_REQUEST then last = e end
    end
    return last
end

test("a lost short read is forgiven when the link has been lost and comes back", function()
    local ns = TokenSession(NEW_TOKEN)
    local log = Watch(ns)
    local S = ns.Link.Session
    S.Start("0badcafe")
    ShortCompanion(ns, 3, "0badcafe")
    local lostSlot = LoseOneShortRead(ns)
    assertEqual(lostSlot ~= nil, true, "a flagged request went unanswered")
    assertEqual(S.Stats().shortLost, 1, "one short read lost")
    Step(30)
    assertEqual(ns.State.Get().connected, false, "the link was lost")
    local before = #log
    for _, e in ipairs(log) do
        if e.slot > lostSlot then assertEqual(e.flagged ~= true, true, "no flag while off") end
    end
    ShortCompanion(ns, 8, "0badcafe")
    assertEqual(ns.State.Get().connected, true, "recovered")
    assertEqual(S.Stats().noHoldAllowed, true, "allowed again")
    assertEqual(S.Stats().shortLost, 1, "the count over the whole run is kept")
    local last = LastStateRequest(ns, log)
    assertEqual(#log > before, true, "requests went on")
    assertEqual(last.flagged, true, "flagged again")
    assertEqual(last.delay, 0.2, "read at 0.2 s again")
    S.Stop()
end)

-- A short read lost while the link stays up costs a cool-off: 30 s, doubling with
-- each further loss up to 480 s. Returns the seconds the cool-off has left.
local function Lose(ns)
    local lostSlot = LoseOneShortRead(ns)
    assertEqual(lostSlot ~= nil, true, "a flagged request went unanswered")
    return ns.Link.Session.Stats().shortOffFor, lostSlot
end

-- Lets the cool-off run out with the link up, answering everything.
local function WaitOutCooloff(ns)
    ShortCompanion(ns, ns.Link.Session.Stats().shortOffFor + 4, "0badcafe")
    assertEqual(ns.State.Get().connected, true, "the link never dropped")
end

test("a lost short read keeps the short pause off for 30 s, then it is allowed again", function()
    local ns = TokenSession(NEW_TOKEN)
    local log = Watch(ns)
    local S = ns.Link.Session
    S.Start("0badcafe")
    ShortCompanion(ns, 3, "0badcafe")
    local left, lostSlot = Lose(ns)
    assertEqual(left > 0 and left <= 30, true, "a cool-off of at most 30 s, got " .. left)
    assertEqual(S.Stats().noHoldAllowed, false, "off")
    -- 29 s after the loss: still off.
    ShortCompanion(ns, left - 1, "0badcafe")
    assertEqual(S.Stats().noHoldAllowed, false, "still off just before the end")
    assertEqual(S.Stats().shortOffFor > 0, true, "time is left")
    for _, e in ipairs(log) do
        if e.slot > lostSlot then
            assertEqual(e.flagged ~= true, true, "no flag during the cool-off")
            assertEqual(e.delay, nil, "read at 0.5 s")
        end
    end
    -- Past the end the next state request is flagged again.
    ShortCompanion(ns, 8, "0badcafe")
    assertEqual(S.Stats().noHoldAllowed, true, "allowed again")
    assertEqual(S.Stats().shortOffFor, 0, "nothing left")
    assertEqual(S.Stats().shortLost, 1, "the loss stays counted")
    local last = LastStateRequest(ns, log)
    assertEqual(last.flagged, true, "flagged again")
    assertEqual(last.delay, 0.2, "read at 0.2 s")
    S.Stop()
end)

test("the cool-off counts down and each further loss doubles it, up to 480 s", function()
    local ns = TokenSession(NEW_TOKEN)
    local S = ns.Link.Session
    S.Start("0badcafe")
    ShortCompanion(ns, 3, "0badcafe")
    local left = Lose(ns)
    assertEqual(left > 0 and left <= 30, true, "first loss: 30 s, got " .. left)
    ShortCompanion(ns, 5, "0badcafe")
    local later = S.Stats().shortOffFor
    assertEqual(later < left, true, "counts down, " .. left .. " then " .. later)
    local bounds = { 60, 120, 240, 480, 480 }
    for i, top in ipairs(bounds) do
        WaitOutCooloff(ns)
        left = Lose(ns)
        assertEqual(left > top / 2 and left <= top, true,
            "loss " .. (i + 1) .. " costs " .. top .. " s, got " .. left)
    end
    assertEqual(S.Stats().shortLost, 6, "every loss counted")
    S.Stop()
end)

test("a link that is established again starts the cool-off afresh", function()
    local ns = TokenSession(NEW_TOKEN)
    local S = ns.Link.Session
    S.Start("0badcafe")
    ShortCompanion(ns, 3, "0badcafe")
    Lose(ns)
    WaitOutCooloff(ns)
    local second = Lose(ns)
    assertEqual(second > 30, true, "the second loss costs more than 30 s, got " .. second)
    ns.State.Set({ connected = false })
    ShortCompanion(ns, 8, "0badcafe")
    assertEqual(ns.State.Get().connected, true, "recovered")
    assertEqual(S.Stats().noHoldAllowed, true, "allowed again at once")
    assertEqual(S.Stats().shortOffFor, 0, "no cool-off")
    local again = Lose(ns)
    assertEqual(again > 0 and again <= 30, true, "the cost is 30 s again, got " .. again)
    S.Stop()
end)

test("a flagged request shown after a loss began the cool-off is read at 0.5 s and does not double it", function()
    local ns = TokenSession(NEW_TOKEN)
    local P = ns.Link.Protocol
    local S = ns.Link.Session
    local lost
    local setOnLost = ns.Link.Reader.SetOnLost
    ns.Link.Reader.SetOnLost = function(fn)
        lost = fn
        return setOnLost(fn)
    end
    local answered = {}
    local setOnAnswer = ns.Link.Reader.SetOnAnswer
    ns.Link.Reader.SetOnAnswer = function(fn)
        return setOnAnswer(function(slot, ...)
            answered[slot] = true
            return fn(slot, ...)
        end)
    end
    local log = Watch(ns)
    S.Start("0badcafe")
    ShortCompanion(ns, 4, "0badcafe")
    assertEqual(S.Stats().noHoldAllowed, true, "allowed before")
    -- The loss of an earlier short read is reported just before the next flagged
    -- request is shown (it was built while the short pause was still allowed).
    local reported
    local sendBytes = ns.Link.Strip.SendBytes
    ns.Link.Strip.SendBytes = function(bytes)
        local f = P.DecodeFrame(bytes)
        if f and f.msgType == P.MSG_REQUEST and IsFlagged(P, f) and not reported then
            reported = GenOf(f)
            lost(reported - 1)
        end
        return sendBytes(bytes)
    end
    ShortCompanion(ns, 10, "0badcafe")
    assertEqual(reported ~= nil, true, "a flagged request was shown")
    local entry
    for _, e in ipairs(log) do if e.slot == reported then entry = e end end
    assertEqual(IsFlagged(P, entry.frame), true, "the frame still carries the flag")
    assertEqual(entry.delay, nil, "but its slot is read at 0.5 s")
    assertEqual(S.Stats().shortLost, 1, "one loss")
    local left = S.Stats().shortOffFor
    assertEqual(left > 0 and left <= 30, true, "the cool-off is 30 s, not doubled, got " .. left)
    assertEqual(answered[reported], true, "its answer was taken")
    S.Stop()
end)

test("an old companion's token is never flagged, however long the run", function()
    local ns = TokenSession(OLD_TOKEN)
    local log = Watch(ns)
    local S = ns.Link.Session
    S.Start("0badcafe")
    ShortCompanion(ns, 70, "0badcafe")
    assertEqual(#log >= 10, true, "requests went out")
    for _, e in ipairs(log) do
        assertEqual(e.flagged ~= true, true, "no flag")
        assertEqual(e.delay, nil, "read at 0.5 s")
    end
    assertEqual(S.Stats().noHoldAllowed, false, "not allowed")
    assertEqual(S.Stats().shortOffFor, 0, "no cool-off")
    S.Stop()
end)

test("an old companion's token is never flagged, before or after the link comes back", function()
    local ns = TokenSession(OLD_TOKEN)
    local log = Watch(ns)
    local S = ns.Link.Session
    S.Start("0badcafe")
    ShortCompanion(ns, 4, "0badcafe")
    Step(30)
    assertEqual(ns.State.Get().connected, false, "the link was lost")
    ShortCompanion(ns, 8, "0badcafe")
    assertEqual(ns.State.Get().connected, true, "recovered")
    assertEqual(#log >= 4, true, "requests went out")
    for _, e in ipairs(log) do
        assertEqual(e.flagged ~= true, true, "no flag")
        assertEqual(e.delay, nil, "read at 0.5 s")
    end
    assertEqual(S.Stats().noHoldAllowed, false, "not allowed")
    S.Stop()
end)
