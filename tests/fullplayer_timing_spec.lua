-- tests/fullplayer_timing_spec.lua -- spec for the full player's loading and paint-time
-- readout (Logic/Timing.lua), under a fake clock.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local now = 0

-- A fresh module with a fake clock, a fresh saved table and the locale; timing on unless told.
local function Fresh(off)
    local ns = {}
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/Locales/enUS.lua"))("WoWify_FullPlayer", ns)
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/Logic/Timing.lua"))("WoWify_FullPlayer", ns)
    ns.db = {}
    now = 0
    ns.Timing.SetClock(function() return now end)
    if not off then ns.Timing.SetOn(true) end
    return ns.Timing, ns
end

test("steps are stamped once and relative to Begin", function()
    local T = Fresh()
    now = 1000
    T.Begin("open", "library")
    now = 1041
    T.Mark("built")
    now = 1100
    T.Mark("built") -- a second mark of the same step is ignored
    now = 1290
    T.Mark("shown")
    local r = T.Records()
    assertEqual(#r, 1, "one record")
    assertEqual(r[1].steps.built, 41, "built")
    assertEqual(r[1].steps.shown, 290, "shown")
    assertEqual(r[1].steps.rows, nil, "rows never marked")
    assertEqual(r[1].kind, "open", "kind")
    assertEqual(r[1].label, "library", "label")
end)

test("built and shown belong to an open record only", function()
    local T = Fresh()
    T.Begin("page", "list")
    now = 5
    T.Mark("built")
    T.Mark("shown")
    T.Mark("answer")
    local r = T.Records()
    assertEqual(r[1].steps.built, nil, "built on a page")
    assertEqual(r[1].steps.shown, nil, "shown on a page")
    assertEqual(r[1].steps.answer, 5, "answer on a page")
end)

test("a new Begin closes the record before and only the new one is stamped", function()
    local T = Fresh()
    T.Begin("page", "list")
    now = 10
    T.Mark("answer")
    now = 20
    T.Begin("page", "search")
    now = 30
    T.Mark("answer")
    local r = T.Records()
    assertEqual(#r, 2, "two records")
    assertEqual(r[1].steps.answer, 10, "first kept as it was")
    assertEqual(r[2].steps.answer, 10, "second relative to its own Begin")
    T.End()
    now = 99
    T.Mark("header")
    assertEqual(T.Records()[2].steps.header, nil, "nothing stamped after End")
end)

test("Mark, Flag and End with no running record do nothing", function()
    local T = Fresh()
    T.Mark("answer")
    T.Flag("cached", true)
    T.End()
    assertEqual(#T.Records(), 0, "no records")
end)

test("the ring keeps the last 20 records", function()
    local T = Fresh()
    for i = 1, 25 do
        now = i
        T.Begin("page", "list")
        T.Flag("rows", i)
    end
    local r = T.Records()
    assertEqual(#r, 20, "twenty kept")
    assertEqual(r[1].rows, 6, "the oldest kept is the sixth")
    assertEqual(r[20].rows, 25, "the newest is last")
end)

test("off means nothing is recorded and Bind does nothing", function()
    local T = Fresh(true)
    assertEqual(T.IsOn(), false, "off by default")
    T.Begin("open", "library")
    T.Mark("answer")
    T.Bind("list", 3)
    assertEqual(#T.Records(), 0, "no records")
    assertEqual(next(T.Binds()), nil, "no binds")
end)

test("the switch is kept in the saved table", function()
    local T, ns = Fresh(true)
    T.SetOn(true)
    assertEqual(ns.db.timing, true, "saved on")
    assertEqual(T.IsOn(), true, "on")
    T.SetOn(false)
    assertEqual(ns.db.timing, false, "saved off")
    assertEqual(T.IsOn(), false, "off")
    ns.db = nil
    assertEqual(T.IsOn(), false, "no saved table is off")
end)

test("Bind counts, totals and keeps the maximum per label", function()
    local T = Fresh()
    T.Bind("list", 1)
    T.Bind("list", 3)
    T.Bind("sidebar", 0.5)
    local b = T.Binds()
    assertEqual(b.list.count, 2, "count")
    assertEqual(b.list.total, 4, "total")
    assertEqual(b.list.max, 3, "max")
    assertEqual(b.sidebar.count, 1, "other label")
    b.list.count = 99 -- a copy
    assertEqual(T.Binds().list.count, 2, "copy")
end)

test("Reset clears records and binds", function()
    local T = Fresh()
    T.Begin("open", "library")
    T.Bind("list", 1)
    T.Reset()
    assertEqual(#T.Records(), 0, "records")
    assertEqual(next(T.Binds()), nil, "binds")
    T.Mark("answer")
    assertEqual(#T.Records(), 0, "the running record is gone too")
end)

test("a label outside the known kinds is stored as other", function()
    local T = Fresh()
    T.Begin("page", "Fire Mage's Playlist")
    T.Begin("bogus", "library")
    T.Begin("page", nil)
    T.Begin("page", "searchList")
    T.Bind("Some Artist", 1)
    local r = T.Records()
    assertEqual(r[1].label, "other", "a name")
    assertEqual(r[2].kind, "other", "an unknown kind")
    assertEqual(r[3].label, "other", "no label")
    assertEqual(r[4].label, "searchList", "a known one")
    local b = T.Binds()
    assertEqual(b.other.count, 1, "the bind label")
    assertEqual(b["Some Artist"], nil, "no name kept")
    T.Begin("page", "other")
    T.SetLabel("Another Name")
    assertEqual(T.Records()[5].label, "other", "SetLabel is checked as well")
    T.SetLabel("artist")
    assertEqual(T.Records()[5].label, "artist", "SetLabel with a known kind")
end)

test("Flag keeps only the two known fields", function()
    local T = Fresh()
    T.Begin("page", "list")
    T.Flag("cached", true)
    T.Flag("rows", 24)
    T.Flag("title", "Secret Song")
    local r = T.Records()[1]
    assertEqual(r.cached, true, "cached")
    assertEqual(r.rows, 24, "rows")
    assertEqual(r.title, nil, "nothing else")
end)

test("Lines prints a record with an unmarked step", function()
    local T = Fresh()
    now = 0
    T.Begin("open", "library")
    now = 41
    T.Mark("built")
    now = 290
    T.Mark("shown")
    T.Mark("answer") -- also at 290
    now = 292
    T.Mark("header")
    now = 296
    T.Flag("rows", 24)
    T.Mark("rows")
    local lines = T.Lines()
    assertEqual(lines[1],
        "open library: built 41 ms, shown 290 ms, answer 290 ms, header 292 ms, rows 296 ms (24 rows), art -",
        "the record line")
end)

test("Lines says a page came from the cache", function()
    local T = Fresh()
    T.Begin("page", "list")
    T.Flag("cached", true)
    now = 2
    T.Mark("answer")
    local lines = T.Lines()
    assertEqual(lines[1],
        "page list (cached): built -, shown -, answer 2 ms, header -, rows -, art -", "cached line")
end)

test("Lines prints the row binds after the records", function()
    local T = Fresh()
    T.Begin("page", "list")
    T.Bind("list", 1)
    T.Bind("list", 1.9)
    T.Bind("sidebar", 0.5)
    local lines = T.Lines()
    assertEqual(lines[2], "bind list: 2 rows, mean 1.45 ms, max 1.9 ms", "list bind")
    assertEqual(lines[3], "bind sidebar: 1 rows, mean 0.50 ms, max 0.5 ms", "sidebar bind")
end)

test("Lines with nothing recorded says so", function()
    local T = Fresh()
    local lines = T.Lines()
    assertEqual(#lines >= 1, true, "a line")
    assertEqual(lines[1], "No timing records yet. Open or move around the window first.", "empty line")
end)

test("the default clock reads debugprofilestop, else the game time", function()
    local ns = {}
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/Logic/Timing.lua"))("WoWify_FullPlayer", ns)
    local savedProfile, savedTime = _G.debugprofilestop, _G.GetTime
    _G.debugprofilestop = function() return 7 end
    assertEqual(ns.Timing.Now(), 7, "profile clock")
    _G.debugprofilestop = nil
    _G.GetTime = function() return 2 end
    assertEqual(ns.Timing.Now(), 2000, "game time in ms")
    _G.debugprofilestop, _G.GetTime = savedProfile, savedTime
end)

test("the command switches, prints, resets and explains", function()
    local T = Fresh(true)
    assertEqual(T.Command("on")[1], "Timing is on. Open or move around the window, then type /wowifyfull timing.", "on")
    assertEqual(T.IsOn(), true, "is on")
    T.Begin("page", "list")
    assertEqual(#T.Records(), 1, "recorded")
    assertEqual(T.Command("RESET")[1], "Timing records cleared.", "reset, any case")
    assertEqual(#T.Records(), 0, "cleared")
    assertEqual(T.Command(nil)[1], "No timing records yet. Open or move around the window first.", "print")
    assertEqual(T.Command("off")[1], "Timing is off.", "off")
    assertEqual(T.IsOn(), false, "is off")
    assertEqual(T.Command("fast")[1], "Usage: /wowifyfull timing [on|off|reset]", "usage")
end)

test("the command cannot switch on without a saved table", function()
    local T, ns = Fresh(true)
    ns.db = nil
    assertEqual(T.Command("on")[1], "Timing is off.", "still off")
end)
