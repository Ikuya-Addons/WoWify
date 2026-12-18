local _, ns = ...

-- Link/Timing.lua -- a recorder for where the waits come from: opening a list, paging,
-- searching, cover pictures, the playing cover and the first open of the Full Player. It
-- measures; it changes no timing, order or behaviour of the addon.
--
-- OFF BY DEFAULT. The switch lives in WoWifyDB.timing = { on, runs }. While it is off every
-- call here returns at once after one boolean test and builds nothing, and the callers test
-- `ns.TimingOn` (one table read) before they call at all. `/wowify timing on|off|clear`
-- switches it, `/wowify timing` prints what was recorded.
--
-- A RUN is one flat table of numbers and short fixed strings: `kind`, `fps` (the frame rate at
-- the start), `t0` (the clock at the start, ms), marks (ms since t0, each stamped once, the
-- first time), counters, and at the end `ended` ("ok", "superseded" or "timeout") and `total`
-- (the last mark). Nothing else is ever stored: names are checked against a fixed list per
-- kind, values must be numbers, so no song, artist, playlist, search text, Spotify address or
-- account name can enter a run. A run that does not finish within TIMEOUT_MS is stored with
-- the marks it reached and ended = "timeout"; this is noticed the next time anything here is
-- called (there is no timer), so the last run before a logout may carry no `ended`.
--
-- ONE RUN PER KIND AT A TIME. Starting a run of a kind that has one running ends the old one
-- as "superseded".
--
-- WHICH ANSWER BELONGS TO WHICH RUN. Session tags the request it queues with the run that
-- asked (Asked), and when the frame reaches the strip (Shown) the slot is bound to that run.
-- Reader reports the slot opening (SlotOpened) or lost (SlotLost); Session reports each chunk
-- of an answer (Answer) and Ingest the moment a whole list message is about to be applied
-- (Applying, Applied). `done` is stamped just before it is applied, because the pane repaints
-- inside the state change that the application makes, and `painted` has to come after it.
--
-- The clock is debugprofilestop (milliseconds, sub-frame, not cached per frame); GetTimePreciseSec
-- * 1000 where a client has none. SetClock replaces it (tests).

local Timing = {}
ns.Timing = Timing

local MAX_RUNS = 400
local TIMEOUT_MS = 15000

local floor = math.floor

-- ---- what a run of each kind may hold -----------------------------------------------------

local KINDS = { "list", "page", "search", "covers", "songcovers", "nowcover", "fullopen" }

local LIST_NAMES = { "queued", "shown", "open", "first", "done", "painted",
    "chunks", "bytes", "rows", "loading", "miss", "warm", "asks", "rowKind", "offset" }
local SEARCH_NAMES = { "cmdShown", "revSeen", "listShown", "open", "first", "done", "painted",
    "chunks", "bytes", "rows", "loading", "miss", "asks", "typed", "debounce" }
local COVER_NAMES = { "ask1", "ans1", "tex1", "texAll", "asks", "answers", "visible", "withCover" }

local NAMES = {
    list = LIST_NAMES,
    page = LIST_NAMES,
    search = SEARCH_NAMES,
    covers = COVER_NAMES,
    songcovers = COVER_NAMES,
    nowcover = { "slotSeen", "tex", "states" },
    fullopen = { "loaded", "shown" },
}

-- Counters that start at 0 so a run that never reached one still shows it.
local ZEROS = {
    list = { "chunks", "bytes", "rows", "loading", "miss", "warm", "asks" },
    page = { "chunks", "bytes", "rows", "loading", "miss", "warm", "asks" },
    search = { "chunks", "bytes", "rows", "loading", "miss", "asks" },
    covers = { "asks", "answers" },
    songcovers = { "asks", "answers" },
    nowcover = { "states" },
}

local ALLOWED = {}
for kind, names in pairs(NAMES) do
    local set = {}
    for _, name in ipairs(names) do set[name] = true end
    ALLOWED[kind] = set
end

local ENDINGS = { ok = true, superseded = true, timeout = true }

-- The mark a request frame reaching the strip makes, by the run that asked.
local SHOWN_MARK = { list = "shown", page = "shown", search = "listShown", covers = "ask1", songcovers = "ask1" }

-- ---- state ---------------------------------------------------------------------------------

local on = false
local active = {}   -- kind -> the running run (a table also held in the stored runs)
local meta = {}     -- kind -> what the run needs and must not store (src, item, last, ...)
local gens = {}     -- the first slot of an answer -> the kind of run that asked
local inMessage     -- the first slot of the answer being read, while it has more chunks
local msgOwner      -- the kind that owns the message being handled (Answer .. AnswerDone)
local msgDone       -- the kind whose `done` the message being applied stamped
local msgBegan      -- the kind the message being applied started
local lastKey       -- the clock at the last keystroke in a search box
local fallback = { runs = {} } -- where runs go when there are no saved variables (headless tests)
local unsubscribe

local function DefaultClock()
    local profile = _G.debugprofilestop
    if profile then return profile() end
    local precise = _G.GetTimePreciseSec
    if precise then return precise() * 1000 end
    local game = _G.GetTime
    if game then return game() * 1000 end
    return 0
end

local clock = DefaultClock

function Timing.SetClock(fn)
    clock = type(fn) == "function" and fn or DefaultClock
end

local function Round(ms)
    return floor(ms * 10 + 0.5) / 10
end

local function Framerate()
    local get = _G.GetFramerate
    local fps = get and get()
    if type(fps) ~= "number" then return 0 end
    return Round(fps)
end

local function Runs()
    local db = ns.db
    if type(db) ~= "table" then return fallback.runs end
    local store = db.timing
    if type(store) ~= "table" then
        store = { on = on, runs = {} }
        db.timing = store
    end
    if type(store.runs) ~= "table" then store.runs = {} end
    return store.runs
end

-- ---- runs ----------------------------------------------------------------------------------

local function Forget(kind)
    for slot, owner in pairs(gens) do
        if owner == kind then gens[slot] = nil end
    end
    if inMessage and gens[inMessage] == nil then inMessage = nil end
end

local function Finish(kind, ended)
    local run = active[kind]
    if not run then return end
    local m = meta[kind]
    active[kind], meta[kind] = nil, nil
    run.ended = ENDINGS[ended] and ended or "ok"
    run.total = m and m.last or 0
    Forget(kind)
end

-- Ends the runs that have run past the timeout. Called by everything that starts a run, and
-- by the printout.
local function Sweep(now)
    for kind, run in pairs(active) do
        if now - run.t0 > TIMEOUT_MS then Finish(kind, "timeout") end
    end
end

-- Starts a run of `kind`, ending the one that was running. `at` is the clock reading the run
-- counts from (default: now). Returns the clock reading it used.
function Timing.Begin(kind, at)
    if not on or not ALLOWED[kind] then return nil end
    local now = clock()
    Sweep(now)
    if active[kind] then Finish(kind, "superseded") end
    local t0 = at or now
    local run = { kind = kind, fps = Framerate(), t0 = Round(t0) }
    local zeros = ZEROS[kind]
    if zeros then
        for i = 1, #zeros do run[zeros[i]] = 0 end
    end
    active[kind] = run
    meta[kind] = { last = 0, t0 = t0 }
    if kind == "covers" or kind == "songcovers" then
        meta[kind].seen, meta[kind].nseen = {}, 0
    end
    local runs = Runs()
    runs[#runs + 1] = run
    if #runs > MAX_RUNS then table.remove(runs, 1) end
    return t0
end

-- Takes a run that was just started back out of the record (its start turned out not to be one).
function Timing.Cancel(kind)
    if not on then return end
    local run = active[kind]
    if not run then return end
    active[kind], meta[kind] = nil, nil
    Forget(kind)
    local runs = Runs()
    for i = #runs, 1, -1 do
        if runs[i] == run then
            table.remove(runs, i)
            return
        end
    end
end

-- Stamps `name` of the running run of `kind`: milliseconds since its start, the first time only.
function Timing.Mark(kind, name)
    if not on then return end
    local run = active[kind]
    if not run or run[name] ~= nil or not ALLOWED[kind][name] then return end
    local ms = Round(clock() - meta[kind].t0)
    run[name] = ms
    local m = meta[kind]
    if ms > m.last then m.last = ms end
end

-- Adds `n` to a counter of the running run.
function Timing.Count(kind, name, n)
    if not on then return end
    local run = active[kind]
    if not run or not ALLOWED[kind][name] or type(n) ~= "number" then return end
    run[name] = (run[name] or 0) + n
end

-- Sets a number (an offset, a count seen) on the running run.
function Timing.Set(kind, name, value)
    if not on then return end
    local run = active[kind]
    if not run or not ALLOWED[kind][name] or type(value) ~= "number" then return end
    run[name] = value
end

function Timing.End(kind, ended)
    if not on then return end
    Finish(kind, ended)
end

function Timing.Active(kind)
    return on and active[kind] ~= nil
end

function Timing.Has(kind, name)
    local run = on and active[kind] or nil
    return run ~= nil and run[name] ~= nil
end

-- ---- switch --------------------------------------------------------------------------------

local function Publish()
    Timing.on = on
    ns.TimingOn = on
end

-- Reads the switch from the saved variables; called once the saved variables are there.
function Timing.Init()
    local db = ns.db
    local store = type(db) == "table" and db.timing or nil
    on = type(store) == "table" and store.on == true
    Publish()
    if not unsubscribe and ns.State and ns.State.Subscribe then
        -- The state answer that carries the new search revision.
        unsubscribe = ns.State.Subscribe("searchRev", function(_, state)
            if not on then return end
            local m = meta.search
            if m and m.rev0 ~= nil and (state.searchRev or 0) ~= m.rev0 then
                Timing.Mark("search", "revSeen")
            end
        end)
    end
end

function Timing.IsOn() return on end

function Timing.SetOn(value)
    value = value == true
    if value then
        on = true
        Publish()
        Runs() -- makes the saved table
        local db = ns.db
        if type(db) == "table" then db.timing.on = true end
        return
    end
    if on then
        for kind in pairs(active) do Finish(kind, "superseded") end
    end
    on = false
    Publish()
    local db = ns.db
    if type(db) == "table" and type(db.timing) == "table" then db.timing.on = false end
end

-- Forgets every stored run (and the ones running).
function Timing.Clear()
    active, meta, gens = {}, {}, {}
    inMessage, msgOwner, msgDone, msgBegan, lastKey = nil, nil, nil, nil, nil
    fallback.runs = {}
    local db = ns.db
    if type(db) == "table" and type(db.timing) == "table" then db.timing.runs = {} end
end

-- The stored runs, oldest first (the saved table itself: callers must not change it).
function Timing.Runs()
    local db = ns.db
    if type(db) == "table" and type(db.timing) == "table" and type(db.timing.runs) == "table" then
        return db.timing.runs
    end
    return fallback.runs
end

-- ---- the hooks ----------------------------------------------------------------------------

-- A list was opened (Library.Open, Search.Open). `warm`: its first page was already held.
function Timing.ListOpened(source, item, rowKind, warm, rows)
    if not on then return end
    if active.page then Finish("page", "superseded") end
    if not Timing.Begin("list") then return end
    local m = meta.list
    m.src, m.item = source, item
    if type(rowKind) == "number" then Timing.Set("list", "rowKind", rowKind) end
    if warm then
        Timing.Set("list", "warm", 1)
        Timing.Set("list", "rows", type(rows) == "number" and rows or 0)
        Timing.Mark("list", "done")
        Timing.Begin("songcovers", meta.list.t0 + (active.list.done or 0))
    end
end

-- More rows of the open list are wanted (the reader is near the end of what is loaded).
function Timing.PageWanted(source, item, offset)
    if not on then return end
    local m = meta.page
    if active.page and m.src == source and m.item == item and m.offset == offset then return end
    if not Timing.Begin("page") then return end
    m = meta.page
    m.src, m.item, m.offset = source, item, offset
    Timing.Set("page", "offset", offset)
end

-- A request is queued: which run asked for it? Returns that run's kind, or nil. `want` is
-- { kind, rev, item, offset, hover }.
function Timing.Asked(want)
    if not on then return nil end
    local P = ns.Link and ns.Link.Protocol
    if not P then return nil end
    local k = want.kind
    local owner
    if k == P.LIST_TRACKS or k == P.LIST_SEARCH_TRACKS then
        if want.hover then return nil end
        local source = k == P.LIST_TRACKS and "library" or "search"
        local run, m = active.list, meta.list
        if run and run.done == nil and m.src == source and m.item == want.item and want.offset == 0 then
            owner = "list"
        else
            local page, pm = active.page, meta.page
            if not (page and pm.src == source and pm.item == want.item and pm.offset == want.offset) then
                if want.offset == 0 then return nil end
                Timing.PageWanted(source, want.item, want.offset)
            end
            owner = "page"
        end
    elseif k == P.LIST_SEARCH then
        local run = active.search
        if run and run.done == nil then owner = "search" end
    elseif k == P.LIST_COVERS or k == P.LIST_SEARCH_COVERS then
        if active.covers then owner = "covers" end
    elseif k == P.LIST_SONG_COVERS or k == P.LIST_SEARCH_SONG_COVERS then
        if active.songcovers then owner = "songcovers" end
    end
    if not owner then return nil end
    Timing.Count(owner, "asks", 1)
    if owner == "list" or owner == "page" then Timing.Mark(owner, "queued") end
    return owner
end

-- The frame of a request this run asked for is on the strip, in slot `gen`.
function Timing.Shown(owner, gen)
    if not on or not active[owner] then return end
    if type(gen) == "number" then gens[gen] = owner end
    local name = SHOWN_MARK[owner]
    if name then Timing.Mark(owner, name) end
end

-- The reader opened the slot to read its answer.
function Timing.SlotOpened(slot)
    if not on then return end
    local owner = gens[slot]
    if owner then Timing.Mark(owner, "open") end
end

-- A slot ended without an answer (nobody answered in time, no such file, unreadable).
function Timing.SlotLost(slot)
    if not on then return end
    local owner = gens[slot] or (inMessage and gens[inMessage]) or nil
    if not owner then return end
    Timing.Count(owner, "miss", 1)
    gens[slot] = nil
    if inMessage then
        gens[inMessage] = nil
        inMessage = nil
    end
end

-- One chunk of an answer was read. It stays the message being handled until AnswerDone.
function Timing.Answer(gen, frame)
    if not on then return end
    msgOwner = nil
    local start = gen - frame.index
    local owner = gens[start]
    if not owner or not active[owner] then return end
    msgOwner = owner
    Timing.Count(owner, "chunks", 1)
    Timing.Count(owner, "bytes", #frame.payload)
    if frame.index == 0 then Timing.Mark(owner, "first") end
    if frame.index >= frame.count - 1 then
        gens[start] = nil
        inMessage = nil
    else
        inMessage = start
    end
end

function Timing.AnswerDone()
    msgOwner, msgDone, msgBegan = nil, nil, nil
end

-- A whole list message is decoded and about to be applied to the state.
function Timing.Applying(list)
    if not on then return end
    local P = ns.Link.Protocol
    local owner, status = msgOwner, list.status
    if owner == "list" or owner == "page" or owner == "search" then
        local run = active[owner]
        if status == P.LIST_LOADING then
            Timing.Count(owner, "loading", 1)
        elseif status == P.LIST_OK and run and run.done == nil then
            Timing.Set(owner, "rows", #list.rows)
            Timing.Mark(owner, "done")
            msgDone = owner
            -- The rows are in: their pictures are what is waited for next.
            local at = meta[owner].t0 + run.done
            if owner == "search" then
                if Timing.Begin("covers", at) then msgBegan = "covers" end
            elseif owner == "list" then
                if Timing.Begin("songcovers", at) then msgBegan = "songcovers" end
            end
        end
    elseif owner == "covers" or owner == "songcovers" then
        if status == P.LIST_OK then
            Timing.Count(owner, "answers", 1)
            if active[owner] and active[owner].ans1 == nil then
                Timing.Mark(owner, "ans1")
                msgDone = owner
            end
        end
    elseif list.kind == P.LIST_INDEX and status == P.LIST_OK and list.offset == 0 and #list.rows > 0 then
        if Timing.Begin("covers") then msgBegan = "covers" end
    end
end

-- The message was applied (`ok`) or ignored. An ignored one takes back what Applying stamped.
function Timing.Applied(ok)
    if not on then return end
    if ok == false or ok == nil then
        if msgDone and active[msgDone] then
            local run = active[msgDone]
            if msgDone == "covers" or msgDone == "songcovers" then
                run.ans1 = nil
            else
                run.done = nil
            end
        end
        if msgBegan then Timing.Cancel(msgBegan) end
    end
    msgDone, msgBegan = nil, nil
end

-- A list pane rebuilt its rows: the first rebuild after `done` is `painted`. `source` is
-- "suggest" when the typing dropdown drew its lines: that paints a typed search only.
function Timing.Painted(source)
    if not on then return end
    local run
    if source == "suggest" then
        run = active.search
        if run and run.typed == 1 and run.done ~= nil and run.painted == nil then
            Timing.Mark("search", "painted")
            Finish("search", "ok")
        end
        return
    end
    run = active.list
    if run and run.done ~= nil and run.painted == nil then
        Timing.Mark("list", "painted")
        Finish("list", "ok")
    end
    run = active.page
    if run and run.done ~= nil and run.painted == nil then
        Timing.Mark("page", "painted")
        Finish("page", "ok")
    end
    run = active.search
    if run and run.done ~= nil and run.painted == nil then
        Timing.Mark("search", "painted")
        Finish("search", "ok")
    end
end

-- ---- search --------------------------------------------------------------------------------

-- A key was typed in a search box.
function Timing.Keystroke()
    if not on then return end
    lastKey = clock()
end

-- A search command is about to be sent. `typed`: it comes from the typing pause.
function Timing.SearchBegin(typed)
    if not on then return end
    local now = Timing.Begin("search")
    if not now then return end
    meta.search.rev0 = (ns.State and ns.State.Get().searchRev) or 0
    if typed then
        Timing.Set("search", "typed", 1)
        if lastKey and now - lastKey >= 0 and now - lastKey < TIMEOUT_MS then
            Timing.Set("search", "debounce", Round(now - lastKey))
        end
    end
    lastKey = nil
end

-- ---- covers --------------------------------------------------------------------------------

-- A cover picture was set on a row. `kind` is "covers" (index and result rows) or
-- "songcovers"; `key` tells the rows apart (the row's position in its list).
function Timing.Tex(kind, key)
    if not on then return end
    local run, m = active[kind], meta[kind]
    if not run then return end
    Timing.Mark(kind, "tex1")
    if type(key) == "number" and not m.seen[key] then
        m.seen[key] = true
        m.nseen = m.nseen + 1
    end
    if run.texAll == nil and run.withCover ~= nil and run.withCover > 0 and m.nseen >= run.withCover then
        Timing.Mark(kind, "texAll")
        Finish(kind, "ok")
    end
end

-- The pane shows `visible` rows, `withCover` of them with a cover in state.
function Timing.View(kind, visible, withCover)
    if not on then return end
    local run, m = active[kind], meta[kind]
    if not run then return end
    run.visible, run.withCover = visible, withCover
    if run.texAll == nil and run.tex1 ~= nil and withCover > 0 and m.nseen >= withCover then
        Timing.Mark(kind, "texAll")
        Finish(kind, "ok")
    end
end

-- ---- the playing cover ---------------------------------------------------------------------

local function Differs(new, held)
    return type(new) == "string" and new ~= held
end

-- A state is about to be applied (`patch`; `held` is what the state holds now).
function Timing.StateApplied(patch, held)
    if not on then return end
    if Differs(patch.trackId, held.trackId) or Differs(patch.title, held.title) then
        if Timing.Begin("nowcover") and patch.artSlot ~= nil and patch.artSlot ~= held.artSlot then
            Timing.Mark("nowcover", "slotSeen")
        end
        return
    end
    local run = active.nowcover
    if not run then return end
    Timing.Count("nowcover", "states", 1)
    if patch.artSlot ~= nil and patch.artSlot ~= held.artSlot then
        Timing.Mark("nowcover", "slotSeen")
    end
end

-- The playing cover was put on a bottom bar or panel. Counts only once the new slot was seen:
-- a paint before that shows the previous song's picture.
function Timing.NowTex()
    if not on then return end
    local run = active.nowcover
    if run and run.slotSeen ~= nil and run.tex == nil then
        Timing.Mark("nowcover", "tex")
        Finish("nowcover", "ok")
    end
end

-- ---- the printout --------------------------------------------------------------------------

-- Pure. kind -> { count, ok, median } for the stored runs; the median is of `total` over the
-- runs that ended "ok" (nil when none did).
function Timing.Summary()
    local out = {}
    local totals = {}
    local runs = Timing.Runs()
    for i = 1, #runs do
        local run = runs[i]
        local kind = run.kind
        local s = out[kind]
        if not s then
            s = { count = 0, ok = 0 }
            out[kind] = s
            totals[kind] = {}
        end
        s.count = s.count + 1
        if run.ended == "ok" and type(run.total) == "number" then
            s.ok = s.ok + 1
            local t = totals[kind]
            t[#t + 1] = run.total
        end
    end
    for kind, list in pairs(totals) do
        if #list > 0 then
            table.sort(list)
            local mid = floor((#list + 1) / 2)
            out[kind].median = #list % 2 == 1 and list[mid] or (list[mid] + list[mid + 1]) / 2
        end
    end
    return out
end

-- The lines `/wowify timing` prints.
function Timing.Lines()
    if on then Sweep(clock()) end
    local L = ns.L
    local runs = Timing.Runs()
    local lines = { (on and L.WOWIFY_TIMING_STATUS_ON or L.WOWIFY_TIMING_STATUS_OFF):format(#runs) }
    local summary = Timing.Summary()
    for _, kind in ipairs(KINDS) do
        local s = summary[kind]
        if s then
            lines[#lines + 1] = L.WOWIFY_TIMING_KIND:format(kind, s.count, s.ok, s.median or 0)
        end
    end
    return lines
end

-- The text of `/wowify timing <arg>`: arg is "on", "off", "clear" or nothing (print).
-- Returns the lines to print; nothing is printed here.
function Timing.Command(arg)
    arg = arg and tostring(arg):lower() or ""
    local L = ns.L
    if arg == "on" then
        Timing.SetOn(true)
        return { L.WOWIFY_TIMING_ON }
    elseif arg == "off" then
        Timing.SetOn(false)
        return { L.WOWIFY_TIMING_OFF }
    elseif arg == "clear" then
        Timing.Clear()
        return { L.WOWIFY_TIMING_CLEARED }
    elseif arg == "" then
        return Timing.Lines()
    end
    return { L.WOWIFY_TIMING_USAGE }
end
