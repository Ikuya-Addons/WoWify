-- tests/timing_spec.lua -- spec for the measuring build's recorder (Link/Timing.lua), under a
-- fake clock: off does nothing, marks count from the start of a run, the record is capped,
-- runs end as superseded or timeout, and nothing but numbers and fixed strings is stored.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local now = 0
local searchRev = 0
local subscribers

-- A fresh module with a fake clock, a fresh saved table, the locale and a small fake state.
local function Fresh(off)
    local ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "Locales/enUS.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Timing.lua"))("WoWify", ns)
    subscribers = {}
    searchRev = 0
    ns.State = {
        Get = function() return { searchRev = searchRev } end,
        Subscribe = function(key, fn) subscribers[key] = fn return function() end end,
    }
    ns.db = {}
    now = 0
    ns.Timing.SetClock(function() return now end)
    ns.Timing.Init()
    if not off then ns.Timing.SetOn(true) end
    return ns.Timing, ns
end

local function Last(T)
    local runs = T.Runs()
    return runs[#runs]
end

-- The newest stored run of `kind`.
local function Find(T, kind)
    local runs = T.Runs()
    for i = #runs, 1, -1 do
        if runs[i].kind == kind then return runs[i] end
    end
    return nil
end

test("off does nothing and stores nothing", function()
    local T, ns = Fresh(true)
    assertEqual(ns.TimingOn, false, "the switch is published off")
    T.Begin("list")
    T.Mark("list", "done")
    T.Count("list", "asks", 1)
    T.ListOpened("library", 3, 3, false)
    T.Asked({ kind = ns.Link.Protocol.LIST_TRACKS, item = 3, offset = 0 })
    T.Keystroke()
    T.SearchBegin(true)
    T.StateApplied({ title = "x" }, {})
    assertEqual(#T.Runs(), 0, "no run stored")
    assertEqual(T.Active("list"), false, "no run active")
    assertEqual(ns.db.timing, nil, "no saved table made while off")
end)

test("the switch is kept in the saved variables and read back", function()
    local T, ns = Fresh(true)
    T.SetOn(true)
    assertEqual(ns.db.timing.on, true, "saved on")
    assertEqual(ns.TimingOn, true, "published on")
    T.Begin("list")
    T.SetOn(false)
    assertEqual(ns.db.timing.on, false, "saved off")
    assertEqual(ns.TimingOn, false, "published off")
    assertEqual(Last(T).ended, "superseded", "a run still going is ended when it is switched off")
    T.SetOn(true)
    T.Init() -- a reload reads it back
    assertEqual(T.IsOn(), true, "on again after a reload")
end)

test("marks are milliseconds since the start of the run and are stamped once", function()
    local T = Fresh()
    now = 1000
    T.Begin("list")
    now = 1041.234
    T.Mark("list", "queued")
    now = 1100
    T.Mark("list", "queued") -- a second mark of the same name is ignored
    now = 1290
    T.Mark("list", "shown")
    local run = Last(T)
    assertEqual(run.kind, "list", "kind")
    assertEqual(run.queued, 41.2, "queued, rounded to a tenth")
    assertEqual(run.shown, 290, "shown")
    assertEqual(run.done, nil, "done never marked")
    assertEqual(run.t0, 1000, "the start")
    assertEqual(run.asks, 0, "counters start at zero")
    assertEqual(type(run.fps), "number", "the frame rate is stored")
end)

test("the frame rate is read at the start of the run", function()
    local T = Fresh()
    local saved = _G.GetFramerate
    _G.GetFramerate = function() return 59.96 end
    T.Begin("search")
    _G.GetFramerate = saved
    assertEqual(Last(T).fps, 60, "fps")
end)

test("a name that is not one of the kind's, and a value that is not a number, are refused", function()
    local T = Fresh()
    T.Begin("list")
    T.Mark("list", "title")
    T.Count("list", "artist", 1)
    T.Set("list", "rowKind", "Some Playlist")
    T.Set("list", "uri", 7)
    T.Count("list", "asks", "x")
    T.Mark("covers", "tex1") -- no such run running
    local run = Last(T)
    assertEqual(run.title, nil, "no title")
    assertEqual(run.artist, nil, "no artist")
    assertEqual(run.rowKind, nil, "no text value")
    assertEqual(run.uri, nil, "no address")
    assertEqual(run.asks, 0, "a counter takes numbers only")
    assertEqual(#T.Runs(), 1, "no stray run")
end)

test("the record keeps the newest 400 runs", function()
    local T = Fresh()
    for i = 1, 405 do
        now = i
        T.Begin("page")
        T.Set("page", "offset", i)
    end
    local runs = T.Runs()
    assertEqual(#runs, 400, "capped")
    assertEqual(runs[1].offset, 6, "the oldest were dropped")
    assertEqual(runs[400].offset, 405, "the newest is kept")
end)

test("a run begun over a running one ends it as superseded", function()
    local T = Fresh()
    now = 10
    T.Begin("search")
    now = 30
    T.Mark("search", "cmdShown")
    now = 50
    T.Begin("search")
    local runs = T.Runs()
    assertEqual(#runs, 2, "both are stored")
    assertEqual(runs[1].ended, "superseded", "the first")
    assertEqual(runs[1].total, 20, "total is the last mark")
    assertEqual(runs[2].ended, nil, "the second still runs")
end)

test("a run that does not finish in 15 seconds ends as timeout the next time anything runs", function()
    local T = Fresh()
    now = 0
    T.Begin("covers")
    now = 14999
    T.Begin("nowcover")
    assertEqual(T.Active("covers"), true, "still waiting")
    now = 15001
    T.Begin("fullopen")
    assertEqual(T.Active("covers"), false, "swept")
    local runs = T.Runs()
    assertEqual(runs[1].ended, "timeout", "ended as timeout")
    assertEqual(runs[2].ended, nil, "one begun 2 ms before is not timed out yet")
    assertEqual(runs[3].ended, nil, "the new one runs")
end)

-- A whole list opened from the index: every mark of the run is recorded, in order.
test("a list run follows the request, the slot, the answer, the apply and the paint", function()
    local T, ns = Fresh()
    local P = ns.Link.Protocol
    now = 100
    T.ListOpened("library", 4, P.ROW_PLAYLIST, false)
    now = 110
    local owner = T.Asked({ kind = P.LIST_TRACKS, item = 4, offset = 0, rev = 1 })
    assertEqual(owner, "list", "the request belongs to the list run")
    now = 130
    T.Shown(owner, 20)
    now = 650
    T.SlotOpened(20)
    -- a loading answer first
    now = 660
    T.Answer(20, { index = 0, count = 1, payload = { 1, 2, 3, 4 } })
    T.Applying({ kind = P.LIST_TRACKS, status = P.LIST_LOADING, rows = {}, offset = 0 })
    T.Applied(true)
    T.AnswerDone()
    -- asked again
    now = 900
    owner = T.Asked({ kind = P.LIST_TRACKS, item = 4, offset = 0, rev = 1 })
    now = 910
    T.Shown(owner, 22)
    now = 1400
    T.SlotOpened(22)
    now = 1410
    T.Answer(22, { index = 0, count = 2, payload = { 1, 2, 3, 4, 5 } })
    now = 1420
    T.Answer(23, { index = 1, count = 2, payload = { 1, 2 } })
    now = 1430
    T.Applying({ kind = P.LIST_TRACKS, status = P.LIST_OK, rows = { {}, {}, {} }, offset = 0 })
    T.Applied(true)
    T.AnswerDone()
    now = 1445
    T.Painted()
    local run = Find(T, "list")
    assertEqual(run.queued, 10, "queued")
    assertEqual(run.shown, 30, "shown")
    assertEqual(run.open, 550, "open (the first slot only)")
    assertEqual(run.first, 560, "first")
    assertEqual(run.done, 1330, "done")
    assertEqual(run.painted, 1345, "painted")
    assertEqual(run.chunks, 3, "chunks")
    assertEqual(run.bytes, 11, "bytes")
    assertEqual(run.rows, 3, "rows")
    assertEqual(run.loading, 1, "loading answers")
    assertEqual(run.asks, 2, "asks")
    assertEqual(run.miss, 0, "miss")
    assertEqual(run.warm, 0, "warm")
    assertEqual(run.rowKind, P.ROW_PLAYLIST, "the row kind")
    assertEqual(run.ended, "ok", "ended")
    assertEqual(run.total, 1345, "total")
    assertEqual(T.Active("list"), false, "finished")
end)

test("painted needs a done before it: a rebuild earlier is not it", function()
    local T, ns = Fresh()
    T.ListOpened("library", 1, 3, false)
    T.Painted()
    local run = Last(T)
    assertEqual(run.painted, nil, "not painted before the rows are in")
    assertEqual(T.Active("list"), true, "still running")
    assertEqual(ns.TimingOn, true, "")
end)

test("a lost slot counts as a miss on the run that asked", function()
    local T, ns = Fresh()
    local P = ns.Link.Protocol
    T.ListOpened("library", 2, 3, false)
    local owner = T.Asked({ kind = P.LIST_TRACKS, item = 2, offset = 0 })
    T.Shown(owner, 40)
    T.SlotOpened(40)
    T.SlotLost(40)
    assertEqual(Last(T).miss, 1, "one miss")
end)

test("a warm list is done as it is opened, and its pictures are waited for from then", function()
    local T, ns = Fresh()
    now = 50
    T.ListOpened("library", 2, ns.Link.Protocol.ROW_ALBUM, true, 40)
    local runs = T.Runs()
    assertEqual(runs[1].kind, "list", "the list run")
    assertEqual(runs[1].warm, 1, "warm")
    assertEqual(runs[1].rows, 40, "rows")
    assertEqual(runs[1].done, 0, "done at once")
    assertEqual(runs[2].kind, "songcovers", "the song pictures start")
    assertEqual(runs[2].t0, 50, "from then")
end)

test("a message that was not applied takes back its done and the run it began", function()
    local T, ns = Fresh()
    local P = ns.Link.Protocol
    T.ListOpened("library", 2, 3, false)
    local owner = T.Asked({ kind = P.LIST_TRACKS, item = 2, offset = 0 })
    T.Shown(owner, 60)
    T.Answer(60, { index = 0, count = 1, payload = { 1 } })
    T.Applying({ kind = P.LIST_TRACKS, status = P.LIST_OK, rows = { {} }, offset = 0 })
    assertEqual(T.Has("list", "done"), true, "stamped for the apply")
    assertEqual(T.Active("songcovers"), true, "the pictures started")
    T.Applied(false)
    assertEqual(T.Has("list", "done"), false, "taken back")
    assertEqual(T.Active("songcovers"), false, "the started run is gone")
    local kinds = {}
    for _, run in ipairs(T.Runs()) do kinds[#kinds + 1] = run.kind end
    assertEqual(table.concat(kinds, ","), "list", "only the list is stored")
end)

test("a further page is its own run from the moment it was wanted", function()
    local T, ns = Fresh()
    local P = ns.Link.Protocol
    T.ListOpened("library", 5, 3, true, 40)
    now = 1000
    T.PageWanted("library", 5, 40)
    now = 1200
    local owner = T.Asked({ kind = P.LIST_TRACKS, item = 5, offset = 40 })
    assertEqual(owner, "page", "a page")
    T.Shown(owner, 70)
    now = 2000
    T.Answer(70, { index = 0, count = 1, payload = { 1, 2 } })
    T.Applying({ kind = P.LIST_TRACKS, status = P.LIST_OK, rows = { {}, {} }, offset = 40 })
    T.Applied(true)
    T.AnswerDone()
    now = 2010
    T.Painted()
    local page
    for _, run in ipairs(T.Runs()) do
        if run.kind == "page" then page = run end
    end
    assertEqual(page.offset, 40, "the offset")
    assertEqual(page.queued, 200, "queued counts from the moment it was wanted")
    assertEqual(page.painted, 1010, "painted")
    assertEqual(page.ended, "ok", "ended")
end)

test("a search records the command, the revision, the list request and the typing pause", function()
    local T, ns = Fresh()
    local P = ns.Link.Protocol
    now = 500
    T.Keystroke()
    now = 1000
    T.SearchBegin(true)
    now = 1020
    T.Mark("search", "cmdShown")
    searchRev = 7
    now = 1300
    subscribers.searchRev(nil, { searchRev = 7 })
    now = 1310
    local owner = T.Asked({ kind = P.LIST_SEARCH, item = 0, offset = 0 })
    assertEqual(owner, "search", "the list request is the search's")
    T.Shown(owner, 90)
    now = 1800
    T.SlotOpened(90)
    T.Answer(90, { index = 0, count = 1, payload = { 1, 2, 3 } })
    T.Applying({ kind = P.LIST_SEARCH, status = P.LIST_OK, rows = { {}, {} }, offset = 0 })
    T.Applied(true)
    T.AnswerDone()
    now = 1830
    T.Painted("suggest")
    local run
    for _, r in ipairs(T.Runs()) do
        if r.kind == "search" then run = r end
    end
    assertEqual(run.typed, 1, "typed")
    assertEqual(run.debounce, 500, "the pause between the last key and the submit")
    assertEqual(run.cmdShown, 20, "cmdShown")
    assertEqual(run.revSeen, 300, "revSeen")
    assertEqual(run.listShown, 310, "listShown")
    assertEqual(run.open, 800, "open")
    assertEqual(run.first, 800, "first")
    assertEqual(run.done, 800, "done")
    assertEqual(run.painted, 830, "painted by the dropdown")
    assertEqual(run.ended, "ok", "ended")
    -- the rows are in: their covers are waited for
    local covers
    for _, r in ipairs(T.Runs()) do
        if r.kind == "covers" then covers = r end
    end
    assertEqual(covers ~= nil, true, "a covers run began")
    assertEqual(covers.t0, 1800, "at the done of the search")
end)

test("a search typed without a dropdown is painted by the pane, an untyped one is not by the dropdown", function()
    local T, ns = Fresh()
    local P = ns.Link.Protocol
    T.SearchBegin(false)
    local owner = T.Asked({ kind = P.LIST_SEARCH, item = 1, offset = 0 })
    T.Shown(owner, 5)
    T.Answer(5, { index = 0, count = 1, payload = {} })
    T.Applying({ kind = P.LIST_SEARCH, status = P.LIST_OK, rows = {}, offset = 0 })
    T.Applied(true)
    T.Painted("suggest")
    assertEqual(T.Has("search", "painted"), false, "the dropdown does not paint an untyped search")
    T.Painted()
    assertEqual(T.Active("search"), false, "the pane does")
end)

test("covers: asks, the answer, the first picture and every visible one", function()
    local T, ns = Fresh()
    local P = ns.Link.Protocol
    now = 0
    T.Begin("covers")
    now = 100
    local owner = T.Asked({ kind = P.LIST_COVERS, item = 0, offset = 0 })
    T.Shown(owner, 11)
    now = 700
    T.Answer(11, { index = 0, count = 1, payload = {} })
    T.Applying({ kind = P.LIST_COVERS, status = P.LIST_OK, rows = { 1, 2 }, offset = 0 })
    T.Applied(true)
    T.AnswerDone()
    now = 720
    T.View("covers", 5, 2)
    now = 730
    T.Tex("covers", 0)
    T.Tex("covers", 0) -- the same row again
    assertEqual(T.Active("covers"), true, "one of two")
    now = 760
    T.Tex("covers", 1)
    local run = Last(T)
    assertEqual(run.ask1, 100, "ask1")
    assertEqual(run.ans1, 700, "ans1")
    assertEqual(run.tex1, 730, "tex1")
    assertEqual(run.texAll, 760, "texAll")
    assertEqual(run.asks, 1, "asks")
    assertEqual(run.answers, 1, "answers")
    assertEqual(run.visible, 5, "visible")
    assertEqual(run.withCover, 2, "withCover")
    assertEqual(run.ended, "ok", "ended")
end)

test("the playing cover: the new song, the slot, the picture", function()
    local T = Fresh()
    now = 0
    T.StateApplied({ title = "A", artSlot = 1 }, { title = "Old", artSlot = 1 })
    now = 40
    T.StateApplied({ title = "A", artSlot = 1 }, { title = "A", artSlot = 1 })
    now = 90
    T.NowTex() -- the old picture still on: the new slot has not been seen
    assertEqual(T.Active("nowcover"), true, "waiting")
    now = 100
    T.StateApplied({ title = "A", artSlot = 2 }, { title = "A", artSlot = 1 })
    now = 130
    T.NowTex()
    local run = Last(T)
    assertEqual(run.states, 2, "states in between")
    assertEqual(run.slotSeen, 100, "slotSeen")
    assertEqual(run.tex, 130, "tex")
    assertEqual(run.ended, "ok", "ended")
end)

test("a first open of the full player records the load and the window", function()
    local T = Fresh()
    now = 5
    T.Begin("fullopen")
    now = 85
    T.Mark("fullopen", "loaded")
    now = 120
    T.Mark("fullopen", "shown")
    T.End("fullopen", "ok")
    local run = Last(T)
    assertEqual(run.loaded, 80, "loaded")
    assertEqual(run.shown, 115, "shown")
    assertEqual(run.ended, "ok", "ended")
end)

test("only numbers and the fixed strings are stored, whatever a flow carries", function()
    local T, ns = Fresh()
    local P = ns.Link.Protocol
    T.ListOpened("library", 3, P.ROW_PLAYLIST, false)
    local owner = T.Asked({ kind = P.LIST_TRACKS, item = 3, offset = 0 })
    T.Shown(owner, 8)
    T.Answer(8, { index = 0, count = 1, payload = { 1 } })
    T.Applying({ kind = P.LIST_TRACKS, status = P.LIST_OK, rows = { { title = "Secret Song" } }, offset = 0 })
    T.Applied(true)
    T.Painted()
    T.StateApplied({ title = "Secret Song", artSlot = 3 }, { title = "Other" })
    T.SearchBegin(true)
    local fixed = { list = true, page = true, search = true, covers = true, songcovers = true,
        nowcover = true, fullopen = true, ok = true, superseded = true, timeout = true }
    local seen = 0
    for _, run in ipairs(T.Runs()) do
        for key, value in pairs(run) do
            seen = seen + 1
            if type(value) == "string" then
                assertEqual(fixed[value], true, "string value " .. value .. " of " .. key)
                assertEqual(key == "kind" or key == "ended", true, "a string only under kind or ended: " .. key)
            else
                assertEqual(type(value), "number", "value of " .. key)
            end
        end
    end
    assertEqual(seen > 10, true, "something was checked")
end)

test("clear forgets every run and the ones running", function()
    local T = Fresh()
    T.Begin("list")
    T.Begin("search")
    T.Clear()
    assertEqual(#T.Runs(), 0, "no runs")
    assertEqual(T.Active("list"), false, "none running")
end)

test("the summary counts the runs and takes the median of the finished ones", function()
    local T = Fresh()
    for _, total in ipairs({ 300, 100, 200 }) do
        now = 0
        T.Begin("list")
        now = total
        T.Mark("list", "done")
        T.End("list", "ok")
    end
    now = 0
    T.Begin("list") -- never finished
    local s = T.Summary().list
    assertEqual(s.count, 4, "all runs")
    assertEqual(s.ok, 3, "finished ones")
    assertEqual(s.median, 200, "median total")
    T.Begin("search")
    now = 10
    T.Mark("search", "done")
    T.End("search", "ok")
    assertEqual(T.Summary().search.median, 10, "one run")
end)

test("the slash text: on, off, clear, the printout and the usage", function()
    local T, ns = Fresh(true)
    assertEqual(T.Command("on")[1], ns.L.WOWIFY_TIMING_ON, "on")
    assertEqual(T.IsOn(), true, "is on")
    T.Begin("list")
    now = 12
    T.Mark("list", "done")
    T.End("list", "ok")
    local lines = T.Command("")
    assertEqual(lines[1], ns.L.WOWIFY_TIMING_STATUS_ON:format(1), "status line")
    assertEqual(lines[2], ns.L.WOWIFY_TIMING_KIND:format("list", 1, 1, 12), "kind line")
    assertEqual(T.Command("CLEAR")[1], ns.L.WOWIFY_TIMING_CLEARED, "clear")
    assertEqual(#T.Runs(), 0, "cleared")
    assertEqual(T.Command("off")[1], ns.L.WOWIFY_TIMING_OFF, "off")
    assertEqual(T.Command(nil)[1], ns.L.WOWIFY_TIMING_STATUS_OFF:format(0), "printout while off")
    assertEqual(T.Command("nonsense")[1], ns.L.WOWIFY_TIMING_USAGE, "usage")
end)

test("the default clock reads debugprofilestop, else GetTimePreciseSec in ms, else GetTime", function()
    local ns = { Link = {} }
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Link/Timing.lua"))("WoWify", ns)
    local profile, precise, game = _G.debugprofilestop, _G.GetTimePreciseSec, _G.GetTime
    _G.debugprofilestop = function() return 7 end
    ns.Timing.SetOn(true)
    ns.Timing.Begin("list")
    assertEqual(ns.Timing.Runs()[1].t0, 7, "debugprofilestop")
    _G.debugprofilestop = nil
    _G.GetTimePreciseSec = function() return 2 end
    ns.Timing.Clear()
    ns.Timing.Begin("list")
    assertEqual(ns.Timing.Runs()[1].t0, 2000, "GetTimePreciseSec")
    _G.GetTimePreciseSec = nil
    _G.GetTime = function() return 3 end
    ns.Timing.Clear()
    ns.Timing.Begin("list")
    assertEqual(ns.Timing.Runs()[1].t0, 3000, "GetTime")
    _G.debugprofilestop, _G.GetTimePreciseSec, _G.GetTime = profile, precise, game
end)
