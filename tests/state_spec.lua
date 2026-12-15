-- tests/state_spec.lua -- spec for addon/WoWify/State.lua, run by
-- tests/run.lua under tools/test.ps1. Pins down the
-- interface: ns.State.Get/Set/Subscribe/Reset,
-- EffectivePosition and Progress.

-- Loads a brand-new copy of State.lua into a brand-new namespace table, so
-- every test starts from a clean store with no leftover subscribers from a
-- previous test.
local function FreshState()
    local ns = {}
    local chunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/State.lua"))
    chunk("WoWify", ns)
    return ns.State
end

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

test("Set notifies only on real change", function()
    local State = FreshState()
    local calls = 0
    local unsub = State.Subscribe("title", function() calls = calls + 1 end)

    State.Set({ title = "Same" })
    State.Set({ title = "Same" })

    assertEqual(calls, 1, "same value set twice should notify once")
    unsub()
end)

test("Subscribe('*') sees every field change", function()
    local State = FreshState()
    local calls = 0
    local lastChanged = nil
    local unsub = State.Subscribe("*", function(changed)
        calls = calls + 1
        lastChanged = changed
    end)

    State.Set({ title = "A", artist = "B", album = "C" })

    assertEqual(calls, 1, "a 3-field patch should notify a '*' subscriber once")
    assert(lastChanged and lastChanged.title, "expected 'title' marked changed")
    assert(lastChanged and lastChanged.artist, "expected 'artist' marked changed")
    assert(lastChanged and lastChanged.album, "expected 'album' marked changed")
    unsub()
end)

test("unsubscribe stops notifications", function()
    local State = FreshState()
    local calls = 0
    local unsub = State.Subscribe("title", function() calls = calls + 1 end)

    State.Set({ title = "A" })
    unsub()
    State.Set({ title = "B" })

    assertEqual(calls, 1, "no notification should arrive after unsubscribe")
end)

test("EffectivePosition extrapolates while playing", function()
    local State = FreshState()
    WowStub.SetTime(100)
    State.Set({ playing = true, position = 10, positionAt = 100, duration = 200 })

    WowStub.SetTime(103)

    assertEqual(State.EffectivePosition(), 13, "position should advance with the clock while playing")
end)

test("EffectivePosition is static while paused", function()
    local State = FreshState()
    WowStub.SetTime(100)
    State.Set({ playing = false, position = 42, positionAt = 100, duration = 200 })

    WowStub.SetTime(150)

    assertEqual(State.EffectivePosition(), 42, "position should not move while paused")
end)

test("EffectivePosition clamps to duration", function()
    local State = FreshState()
    WowStub.SetTime(0)
    State.Set({ playing = true, position = 95, positionAt = 0, duration = 100 })

    WowStub.SetTime(50) -- naive extrapolation would be 145, well past duration

    assertEqual(State.EffectivePosition(), 100, "position should clamp to duration, never overshoot")
end)

test("EffectivePosition is nil when position is nil", function()
    local State = FreshState()

    assertEqual(State.EffectivePosition(), nil, "a fresh store has no position yet")
end)

-- A track with unknown or zero duration must never divide
-- by zero -- Progress() must report "unknown", not 0/0 or inf/nan.
test("zero or nil duration never divides by zero", function()
    local State = FreshState()

    State.Set({ position = 10 })
    assertEqual(State.Progress(), nil, "nil duration should yield nil Progress, not 0/0")

    State.Set({ duration = 0 })
    assertEqual(State.Progress(), nil, "zero duration should yield nil Progress, not 0/0")
end)

-- There is no companion link yet, so the common case is no
-- data source at all. A fresh store -- and a store coming back from
-- Reset() -- must be visibly disconnected with every capability false,
-- never half-populated.
test("a fresh store is disconnected with every capability false", function()
    local State = FreshState()
    local snap = State.Get()

    assertEqual(snap.connected, false, "fresh store should be disconnected")
    assertEqual(snap.canSeek, false, "fresh store canSeek should be false")
    assertEqual(snap.canNext, false, "fresh store canNext should be false")
    assertEqual(snap.canPrev, false, "fresh store canPrev should be false")
    assertEqual(snap.canLike, false, "fresh store canLike should be false")

    State.Set({
        connected = true, playing = true, title = "X",
        canSeek = true, canNext = true, canPrev = true, canLike = true,
    })
    State.Reset()
    local resetSnap = State.Get()

    assertEqual(resetSnap.connected, false, "Reset() should clear connected")
    assertEqual(resetSnap.canSeek, false, "Reset() should clear canSeek")
    assertEqual(resetSnap.canNext, false, "Reset() should clear canNext")
    assertEqual(resetSnap.canPrev, false, "Reset() should clear canPrev")
    assertEqual(resetSnap.canLike, false, "Reset() should clear canLike")
    assertEqual(resetSnap.title, nil, "Reset() should clear title")
end)

-- ns.State.CLEAR: a plain Lua table constructor can't express "set this
-- key to nil" (an absent key and a nil-valued key are indistinguishable to
-- pairs()), so Set() can't otherwise clear a field without the blunt
-- instrument of Reset() wiping connected/capabilities too. CLEAR is the
-- sentinel that fixes that.
test("clearing a set field notifies and leaves Get().field == nil", function()
    local State = FreshState()
    State.Set({ title = "Something" })

    local calls = 0
    local unsub = State.Subscribe("title", function() calls = calls + 1 end)

    State.Set({ title = State.CLEAR })

    assertEqual(calls, 1, "clearing a previously-set field should notify")
    assertEqual(State.Get().title, nil, "cleared field should read back as nil")
    unsub()
end)

test("clearing an already-nil field notifies nobody", function()
    local State = FreshState()
    local calls = 0
    local unsub = State.Subscribe("title", function() calls = calls + 1 end)

    State.Set({ title = State.CLEAR })

    assertEqual(calls, 0, "clearing an already-nil field should not notify")
    unsub()
end)

test("CLEAR in a multi-field patch still yields one notification per subscriber", function()
    local State = FreshState()
    State.Set({ title = "A", artist = "B" })

    local calls = 0
    local unsub = State.Subscribe("*", function() calls = calls + 1 end)

    State.Set({ title = State.CLEAR, artist = State.CLEAR, album = "New Album" })

    assertEqual(calls, 1, "a multi-field patch mixing CLEAR with a real value should still notify '*' once")
    assertEqual(State.Get().title, nil, "title should be cleared")
    assertEqual(State.Get().artist, nil, "artist should be cleared")
    assertEqual(State.Get().album, "New Album", "album should be set normally alongside the CLEARs")
    unsub()
end)

test("CLEAR is never itself stored as a value", function()
    local State = FreshState()
    State.Set({ title = "Something" })
    State.Set({ title = State.CLEAR })

    local stored = State.Get().title
    assert(stored ~= State.CLEAR, "the CLEAR sentinel must never be stored as a field's value")
    assertEqual(stored, nil, "clearing a field must store real nil, not the sentinel")
end)

test("the queue revisions start at 0 and Reset puts them back", function()
    local State = FreshState()
    assertEqual(State.Get().queueRev, 0, "fresh queueRev")
    assertEqual(State.Get().queueHeldRev, 0, "fresh queueHeldRev")
    State.Set({ queueRev = 4, queueHeldRev = 4 })
    State.Reset()
    assertEqual(State.Get().queueRev, 0, "Reset queueRev")
    assertEqual(State.Get().queueHeldRev, 0, "Reset queueHeldRev")
end)

test("library and openList start empty, are replaced as tables, and Reset empties them", function()
    local State = FreshState()
    assertEqual(State.Get().library, nil, "fresh library")
    assertEqual(State.Get().openList, nil, "fresh openList")
    assertEqual(State.Get().libraryRev, 0, "fresh libraryRev")
    local calls = 0
    State.Subscribe("library", function() calls = calls + 1 end)
    State.Set({ library = { rev = 1, total = 0, rows = {} } })
    State.Set({ library = { rev = 1, total = 0, rows = {} } })
    assertEqual(calls, 2, "a new table is always a change")
    State.Set({ library = State.CLEAR })
    assertEqual(State.Get().library, nil, "cleared")
end)

test("Reset tells the subscribers of a field that had a value and has none by default", function()
    local State = FreshState()
    State.Set({ title = "Song", canSearch = true })
    local seen = {}
    State.Subscribe("title", function() seen.title = true end)
    State.Subscribe("canSearch", function() seen.canSearch = true end)
    State.Reset()
    assertEqual(seen.title, true, "title went back to nil")
    assertEqual(seen.canSearch, true, "canSearch went back to its default")
    assertEqual(State.Get().title, nil)
end)
