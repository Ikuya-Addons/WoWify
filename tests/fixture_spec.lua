-- tests/fixture_spec.lua -- spec for addon/WoWify/Fixture.lua, run by
-- tests/run.lua under tools/test.ps1. Fixture.lua originally shipped
-- without a pinning
-- test for Start/Stop/IsRunning, and specifically for the no-leaked-ticker
-- guard its Start() already has (`if ticker then return end`) -- this file
-- is that missing coverage, not a behaviour change.

-- Fixture.lua calls ns.State.Set/Reset, so loading it into a fresh
-- namespace (same FreshState/FreshThemes pattern as the other specs) means
-- loading State.lua into that same namespace first.
local function FreshFixture()
    local ns = {}

    local stateChunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/State.lua"))
    stateChunk("WoWify", ns)

    local fixtureChunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Fixture.lua"))
    fixtureChunk("WoWify", ns)

    return ns.Fixture, ns.State, ns
end

-- A stand-in for ns.Link.Session: demo mode and the link are mutually
-- exclusive, so the fixture has to drive it.
local function FakeLink(ns, running)
    local calls = { starts = 0, stops = 0 }
    ns.Link = {
        Session = {
            IsRunning = function() return running end,
            Start = function() calls.starts = calls.starts + 1 running = true end,
            Stop = function() calls.stops = calls.stops + 1 running = false end,
        },
    }
    return calls
end

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

test("Start populates state", function()
    local Fixture, State = FreshFixture()
    WowStub.SetTime(1000)

    Fixture.Start()

    local snap = State.Get()
    assertEqual(snap.connected, true, "Start should mark the store connected")
    assertEqual(snap.source, "fixture", "Start should set source to 'fixture'")
    assertEqual(snap.playing, true, "Start should begin in a playing state")
    assert(snap.title ~= nil, "Start should populate a track title")
    assert(snap.artist ~= nil, "Start should populate a track artist")
    assert(snap.duration ~= nil and snap.duration > 0, "Start should populate a positive duration")
    assert(#snap.playlists > 0, "Start should populate at least one playlist")
    assert(#snap.queue > 0, "Start should populate a queue")

    Fixture.Stop()
end)

test("Stop clears state back to the disconnected default", function()
    local Fixture, State = FreshFixture()
    WowStub.SetTime(2000)

    Fixture.Start()
    WowStub.AdvanceTime(5)
    Fixture.Stop()

    local snap = State.Get()
    assertEqual(snap.connected, false, "Stop should leave the store disconnected")
    assertEqual(snap.title, nil, "Stop should clear the track title")
    assertEqual(snap.duration, nil, "Stop should clear the duration")
    assertEqual(snap.position, nil, "Stop should clear the position")
    assertEqual(#snap.playlists, 0, "Stop should clear playlists back to the default empty table")
end)

test("IsRunning tracks Start/Stop correctly", function()
    local Fixture = FreshFixture()
    WowStub.SetTime(3000)

    assertEqual(Fixture.IsRunning(), false, "a fresh fixture should not be running")

    Fixture.Start()
    assertEqual(Fixture.IsRunning(), true, "IsRunning should report true after Start")

    Fixture.Stop()
    assertEqual(Fixture.IsRunning(), false, "IsRunning should report false after Stop")
end)

-- Fixture.Start() guards against a redundant call while already running
-- (`if ticker then return end`). This is what stands between a harmless
-- no-op and the "leaked second ticker" this test is named for: without that
-- guard, a second Start() would both create a second C_Timer.NewTicker
-- alongside the still-running first one AND call LoadTrack(1) again,
-- snapping position back to 0 and resetting trackStartedAt to "now" --
-- exactly the symptom this test checks for, since the stub's internal
-- ticker registry isn't part of any public API this spec can inspect
-- directly.
test("Start twice does not leak a second ticker or reset progress", function()
    local Fixture, State = FreshFixture()
    WowStub.SetTime(5000)

    Fixture.Start()
    WowStub.AdvanceTime(10) -- 10 seconds into track 1

    local titleBefore = State.Get().title
    local positionBefore = State.Get().position
    assert(positionBefore and positionBefore > 0, "sanity check: the fixture should have advanced by now")

    Fixture.Start() -- the redundant call under test

    assertEqual(State.Get().title, titleBefore, "a second Start must not reload track 1")
    assertEqual(State.Get().position, positionBefore, "a second Start must not reset in-progress playback")

    -- If a second ticker had leaked, one AdvanceTime tick fires Tick() twice; Tick()
    -- always assigns the clock's own absolute elapsed time rather than incrementing, so
    -- a leaked duplicate wouldn't show up as a doubled position -- but it would still be
    -- two live tickers from here on. Stop() must silence all of it with the one call.
    WowStub.AdvanceTime(1)
    Fixture.Stop()
    assertEqual(Fixture.IsRunning(), false, "Stop should fully stop the fixture even after a redundant Start")
    assertEqual(State.Get().connected, false, "Stop should leave the store disconnected even after a redundant Start")
end)

-- The fixture wrote connected = true and ticked positionAt every second,
-- which forged BOTH of the link's liveness signals: `/wowify demo` silenced
-- the uplink for the whole client session (Strip's announce loop is driven by
-- `connected`), defeated the staleness timeout, and left `/wowify debug`
-- reporting connected=true with no companion. A user who ran demo to look at
-- the themes could never connect again without /reload. Demo mode
-- and the link are mutually exclusive.
test("starting demo stops a running link, and leaving demo restores it", function()
    local Fixture, State, ns = FreshFixture()
    local link = FakeLink(ns, true)
    WowStub.SetTime(2000)

    Fixture.Start()
    assertEqual(link.stops, 1, "starting demo stopped the link")
    assertEqual(ns.Link.Session.IsRunning(), false, "the link is down while demo runs")
    assertEqual(State.Get().connected, true, "demo data reports connected, as it always has")

    Fixture.Stop()
    assertEqual(link.starts, 1, "leaving demo brought the link back")
    assertEqual(ns.Link.Session.IsRunning(), true, "it is running again")
    assertEqual(State.Get().connected, false,
        "and demo left no forged connection behind for the link to inherit")
end)

test("the fixture never leaves connected true with the link stopped", function()
    local Fixture, State, ns = FreshFixture()
    FakeLink(ns, true)
    WowStub.SetTime(3000)

    Fixture.Start()
    -- Run the fixture for a while: every tick it writes position/positionAt.
    WowStub.AdvanceTime(5)
    -- The invariant: whenever the store claims a connection, the thing that
    -- owns the real connection is the one running.
    assertEqual(State.Get().connected and not ns.Link.Session.IsRunning(), true,
        "precondition: demo owns the store while the link is stopped")
    Fixture.Stop()
    assertEqual(State.Get().connected, false, "no connection claimed once demo ends")
    assertEqual(ns.Link.Session.IsRunning(), true, "the link owns it again")
end)

test("leaving demo does not start a link that was not running", function()
    local Fixture, _, ns = FreshFixture()
    local link = FakeLink(ns, false)
    WowStub.SetTime(4000)

    Fixture.Start()
    assertEqual(link.stops, 0, "nothing to stop")
    Fixture.Stop()
    assertEqual(link.starts, 0, "and nothing to restore")
end)

-- The headless harness and UIForever both load Fixture.lua with no Link at
-- all, and /wowify demo must still work there.
test("demo mode works with no link loaded", function()
    local Fixture, State = FreshFixture()
    WowStub.SetTime(5500)

    Fixture.Start()
    assertEqual(Fixture.IsRunning(), true, "started without a link")
    Fixture.Stop()
    assertEqual(State.Get().connected, false, "and stopped cleanly")
end)

test("the demo keeps showing its queue: a revision is set beside the rows", function()
    local Fixture, State = FreshFixture()
    WowStub.SetTime(4000)
    Fixture.Start()
    local s = State.Get()
    assert(#s.queue > 0, "rows")
    assert(s.queueRev ~= 0, "a non-zero revision, or the pane would show the no-source reason")
    assertEqual(s.queueHeldRev, s.queueRev, "held, so nothing asks for it")
    Fixture.Stop()
    assertEqual(State.Get().queueRev, 0, "Stop clears it with the rest")
end)
