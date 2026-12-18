-- tests/songcovers_spec.lua -- spec for addon/WoWify/Link/SongCovers.lua: which
-- songs of an opened list are worth asking an album picture for, how an answer
-- is folded into the rows, and what is remembered between openings.
-- Pure logic: no frames, no timers; time is passed in.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local P, SC

local function Fresh()
    local ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/SongCovers.lua"))("WoWify", ns)
    P = ns.Link.Protocol
    SC = ns.Link.SongCovers
    return SC.New()
end

local function Songs(n)
    local rows = {}
    for i = 1, n do rows[i] = { title = "T" .. i, artist = "A", duration = 60 } end
    return rows
end

local function Open(n, kind)
    return { kind = kind or P.ROW_PLAYLIST, status = "ok", rows = Songs(n) }
end

-- A tracker whose view has rested: last visible song and rows that fit, then
-- time passed beyond the rest time. Returns the tracker and the time to ask at.
local function Rested(last, viewRows)
    local t = Fresh()
    t:SetView(last, viewRows, 100)
    return t, 100 + SC.REST_SECONDS + 0.01
end

local function Answer(offset, total, rows)
    return { kind = P.LIST_SONG_COVERS, offset = offset, total = total, rows = rows }
end

-- Files `pictures` ({ file, cell } per row from the first) in the memo of a
-- list `id` of `total` songs, as an answer for a list that is not the current one.
local function Put(t, id, total, pictures)
    t:Fold(nil, Answer(0, 0, pictures), id, total)
end

test("nothing is asked before the view has rested", function()
    local t = Fresh()
    local open = Open(50)
    assertEqual(t:Wanted(open, "lib:1:2", nil, 1, 100, P), nil, "no view yet")
    assertEqual(t:SetView(5, 5, 100), 100 + SC.REST_SECONDS, "poke time")
    assertEqual(t:Wanted(open, "lib:1:2", nil, 1, 100.1, P), nil, "still resting")
    local offset, count = t:Wanted(open, "lib:1:2", nil, 1, 100.21, P)
    assertEqual(offset, 0, "first row")
    assertEqual(count, P.MAX_SONG_COVER_ROWS, "the visible rows and a page ahead, capped by the protocol")
end)

test("a view that did not change restarts nothing", function()
    local t = Fresh()
    t:SetView(5, 5, 100)
    assertEqual(t:SetView(5, 5, 100.3), nil, "same view, no poke")
    assertEqual(select(1, t:Wanted(Open(50), "i", nil, 1, 100.41, P)), 0, "still rested")
    assertEqual(t:SetView(6, 5, 100.5) ~= nil, true, "a changed view pokes")
end)

test("a 500 song list with the view at the top asks rows 1 to 45 at most", function()
    local t, now = Rested(5, 5)
    local offset, count = t:Wanted(Open(500), "i", nil, 1, now, P)
    assertEqual(offset, 0, "offset")
    assertEqual(count, P.MAX_SONG_COVER_ROWS, "count")
    local open = Open(500)
    for i = 1, 44 do open.rows[i].art = 0; open.rows[i].cell = 0 end
    local offset2, count2 = t:Wanted(open, "i", nil, 1, now, P)
    assertEqual(offset2, 44, "row 45 is the last of the window")
    assertEqual(count2, 1, "only that row")
end)

test("the first row without an answer starts the range", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    for i = 1, 3 do open.rows[i].art = (i == 2) and 0 or 2; open.rows[i].cell = 0 end
    local offset, count = t:Wanted(open, "i", nil, 1, now, P)
    assertEqual(offset, 3, "rows 1 to 3 are answered")
    assertEqual(count, 30, "up to the protocol's row limit, inside the window")
end)

test("rows above the window are not asked", function()
    local t, now = Rested(100, 8)
    local offset, count = t:Wanted(Open(500), "i", nil, 1, now, P)
    assertEqual(offset, 92, "first row of the window is 93")
    assertEqual(count, 30, "window is 93 to 140, capped by the protocol")
end)

test("the count is capped and ends inside the window", function()
    local t, now = Rested(40, 40)
    local offset, count = t:Wanted(Open(500), "i", nil, 1, now, P)
    assertEqual(offset, 0, "offset")
    assertEqual(count, P.MAX_SONG_COVER_ROWS, "capped at the protocol's row limit")
end)

test("the window stops at the last loaded row", function()
    local t, now = Rested(8, 5)
    local offset, count = t:Wanted(Open(9), "i", nil, 1, now, P)
    assertEqual(offset, 3, "window starts at row 4")
    assertEqual(count, 6, "rows 4 to 9")
end)

test("a fling asks nothing until the last change has rested, then for the final window", function()
    local t = Fresh()
    local open = Open(500)
    for i = 1, 20 do t:SetView(i * 20, 5, 100 + i * 0.005) end
    assertEqual(t:Wanted(open, "i", nil, 1, 100.2, P), nil, "too soon after the last change")
    local offset, count = t:Wanted(open, "i", nil, 1, 100.1 + SC.REST_SECONDS + 0.01, P)
    assertEqual(offset, 395, "the window of the final position, 396 to 445")
    assertEqual(count, 30, "count, capped by the protocol")
end)

test("an album, a failed list and an empty list yield nothing", function()
    local t, now = Rested(5, 5)
    assertEqual(t:Wanted(Open(50, P.ROW_ALBUM), "i", nil, 1, now, P), nil, "album")
    assertEqual(t:Wanted(Open(50, P.ROW_SINGLE), "i", nil, 1, now, P), nil, "single")
    local failed = Open(50)
    failed.status = "failed"
    assertEqual(t:Wanted(failed, "i", nil, 1, now, P), nil, "failed")
    assertEqual(t:Wanted(Open(0), "i", nil, 1, now, P), nil, "no rows")
end)

test("a row answered with no picture is never asked again", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    for i = 1, 45 do open.rows[i].art = 0; open.rows[i].cell = 0 end
    assertEqual(t:Wanted(open, "i", nil, 1, now, P), nil, "everything in the window is answered")
end)

test("the window reaches a page of rows ahead of the view", function()
    assertEqual(SC.AHEAD_ROWS, 40, "a page of rows")
    local t, now = Rested(10, 10)
    local offset, count = t:Wanted(Open(100), "i", nil, 1, now, P)
    assertEqual(offset, 0, "offset")
    assertEqual(count, 30, "rows 1 to 50 are the window, capped by the protocol's row limit")
    local all = Open(100)
    for i = 1, 50 do all.rows[i].art = 0; all.rows[i].cell = 0 end
    assertEqual(t:Wanted(all, "i", nil, 1, now, P), nil, "rows 1 to 50 answered: nothing more is in the window")
    all.rows[50].art = nil
    local offset2, count2 = t:Wanted(all, "i", nil, 1, now, P)
    assertEqual(offset2, 49, "row 50 is the last of the window")
    assertEqual(count2, 1, "only that row")
end)

test("a view taller than a page still reaches its own height ahead", function()
    local t, now = Rested(10, 50)
    local open = Open(200)
    for i = 1, 59 do open.rows[i].art = 0; open.rows[i].cell = 0 end
    local offset, count = t:Wanted(open, "i", nil, 1, now, P)
    assertEqual(offset, 59, "row 60 is the last of the window")
    assertEqual(count, 1, "only that row")
    open.rows[60].art = 0
    assertEqual(t:Wanted(open, "i", nil, 1, now, P), nil, "nothing past row 60")
end)

test("the view rests for two tenths of a second", function()
    local t = Fresh()
    assertEqual(SC.REST_SECONDS, 0.2, "rest")
    t:SetView(5, 5, 100)
    assertEqual(t:Wanted(Open(50), "i", nil, 1, 100.19, P), nil, "still resting")
    assertEqual(t:Wanted(Open(50), "i", nil, 1, 100.2, P), 0, "rested")
end)

test("asks keep their spacing", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    assertEqual(t:Wanted(open, "i", nil, 1, now, P) ~= nil, true, "first ask")
    t:MarkAsked(now)
    assertEqual(t:Wanted(open, "i", nil, 1, now + 0.1, P), nil, "too soon after the last ask")
    assertEqual(t:Wanted(open, "i", nil, 1, now + SC.ASK_SPACING_SECONDS + 0.01, P) ~= nil, true, "spacing passed")
end)

test("unanswered asks stop the asking and one answer that changes a row starts it again", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    for i = 1, SC.MAX_UNANSWERED do
        now = now + 1
        assertEqual(t:Wanted(open, "i", nil, 1, now, P) ~= nil, true, "ask " .. i)
        t:MarkAsked(now)
    end
    assertEqual(t:Wanted(open, "i", nil, 1, now + 5, P), nil, "a companion that never answers is left alone")
    t:Fold(open, Answer(0, 1, { { file = 7, cell = 0 } }), "i")
    assertEqual(t:Wanted(open, "i", nil, 1, now + 5, P) ~= nil, true, "an answer with a picture asks again")
end)

test("Fold sets the picture and marks the list", function()
    local t = Fresh()
    local open = Open(5)
    t:Wanted(open, "i", nil, 1, 0, P)
    local patch = t:Fold(open, Answer(1, 0, { { file = 3, cell = 7 }, { file = 3, cell = 8 } }), "i")
    assertEqual(patch.songArt, true, "songArt")
    assertEqual(patch.rows[2].art, 3, "art of row 2")
    assertEqual(patch.rows[2].cell, 7, "cell of row 2")
    assertEqual(patch.rows[3].cell, 8, "cell of row 3")
    assertEqual(patch.rows[1].art, nil, "row 1 untouched")
    assertEqual(patch.rows[1], open.rows[1], "unchanged rows are shared")
    assertEqual(patch.rows[2] ~= open.rows[2], true, "changed rows are copies")
    assertEqual(open.rows[2].art, nil, "the input is not mutated")
    assertEqual(patch.rows ~= open.rows, true, "a new array")
end)

test("no picture with nothing left to fetch is final, with something left it is open", function()
    local t = Fresh()
    local open = Open(4)
    t:Wanted(open, "i", nil, 1, 0, P)
    local patch = t:Fold(open, Answer(0, 0, { { file = 0, cell = 0 } }), "i")
    assertEqual(patch.rows[1].art, 0, "final")
    assertEqual(patch.songArt, nil, "no picture arrived")
    local t2 = Fresh()
    assertEqual(t2:Fold(open, Answer(0, 3, { { file = 0, cell = 0 } }), "i"), nil, "still being fetched")
end)

test("songArt stays once the list has it", function()
    local t = Fresh()
    local open = Open(4)
    t:Wanted(open, "i", nil, 1, 0, P)
    open.songArt = true
    local patch = t:Fold(open, Answer(0, 0, { { file = 0, cell = 0 } }), "i")
    assertEqual(patch.songArt, true, "kept")
end)

test("an answered row is not overwritten and rows beyond the list are ignored", function()
    local t = Fresh()
    local open = Open(2)
    t:Wanted(open, "i", nil, 1, 0, P)
    open.rows[1].art = 4
    open.rows[1].cell = 1
    assertEqual(t:Fold(open, Answer(0, 0, { { file = 9, cell = 9 } }), "i"), nil, "nothing changes")
    local patch = t:Fold(open,
        Answer(1, 0, { { file = 5, cell = 2 }, { file = 5, cell = 3 }, { file = 5, cell = 4 } }), "i")
    assertEqual(patch.rows[2].art, 5, "row 2")
    assertEqual(#patch.rows, 2, "no rows invented")
end)

test("Recall gives a reloaded list its pictures and nothing is asked for them", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    t:Wanted(open, "lib:1:2", nil, 1, now, P)
    local patch = t:Fold(open, Answer(0, 0, {
        { file = 2, cell = 0 }, { file = 2, cell = 1 }, { file = 0, cell = 0 } }), "lib:1:2")
    assertEqual(patch ~= nil, true, "folded")
    local fresh = Songs(50)
    local recalled = t:Recall("lib:1:2", nil, fresh)
    assertEqual(recalled[1].art, 2, "row 1")
    assertEqual(recalled[2].cell, 1, "row 2")
    assertEqual(recalled[3].art, 0, "row 3 final")
    assertEqual(fresh[1].art, nil, "input not mutated")
    assertEqual(t:Recall("lib:1:2", nil, recalled), nil, "nothing to add the second time")
    local offset = t:Wanted({ kind = P.ROW_PLAYLIST, status = "ok", rows = fresh }, "lib:1:2", nil, 1, now + 1, P)
    assertEqual(offset, 3, "known rows are not asked")
end)

test("another revision or item recalls nothing", function()
    local t = Fresh()
    Put(t, "lib:1:2", 3, { { file = 6, cell = 5 } })
    assertEqual(t:Recall("lib:2:2", nil, Songs(3)), nil, "revision moved")
    assertEqual(t:Recall("lib:1:3", nil, Songs(3)), nil, "another item")
    assertEqual(t:Recall("search:1:2", nil, Songs(3)), nil, "another scope")
end)

test("only the last lists are kept, the oldest goes first", function()
    local t = Fresh()
    for i = 1, SC.KEEP_LISTS + 1 do Put(t, "lib:1:" .. i, 1, { { file = 2, cell = 0 } }) end
    assertEqual(t:Recall("lib:1:1", nil, Songs(1)), nil, "oldest forgotten")
    assertEqual(t:Recall("lib:1:2", nil, Songs(1)) ~= nil, true, "second oldest kept")
    assertEqual(t:Recall("lib:1:" .. (SC.KEEP_LISTS + 1), nil, Songs(1)) ~= nil, true, "newest kept")
end)

test("Reset forgets the view, the counts and the memo", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    Put(t, "i", 3, { { file = 2, cell = 0 } })
    for _ = 1, SC.MAX_UNANSWERED do t:MarkAsked(now) end
    t:Reset()
    assertEqual(t:Recall("i", nil, Songs(3)), nil, "memo gone")
    assertEqual(t:Wanted(open, "i", nil, 1, now + 10, P), nil, "view gone")
    t:SetView(5, 5, now + 10)
    assertEqual(t:Wanted(open, "i", nil, 1, now + 11, P) ~= nil, true, "counts gone")
end)

local function Ask(t, open, id, now)
    local offset = t:Wanted(open, id, nil, 1, now, P)
    assertEqual(offset ~= nil, true, "asked at " .. now)
    t:MarkAsked(now)
end

local function Pending() return Answer(0, 3, { { file = 0, cell = 0 } }) end

test("Fold files pictures under the identity it is given, not the last one asked about", function()
    local t, now = Rested(5, 5)
    t:Wanted(Open(50), "A", nil, 1, now, P)
    t:Wanted(Open(50), "B", nil, 1, now + 1, P)
    t:Fold(Open(50), Answer(0, 0, { { file = 4, cell = 2 } }), "A")
    assertEqual(t:Recall("A", nil, Songs(50))[1].art, 4, "under A")
    assertEqual(t:Recall("B", nil, Songs(50)), nil, "not under B")
end)

test("an answer for another list is remembered but resets no counter", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    for i = 1, SC.MAX_UNANSWERED do Ask(t, open, "B", now + i) end
    assertEqual(t:Fold(open, Answer(0, 0, { { file = 4, cell = 2 } }), "A"), nil, "no patch for another list")
    assertEqual(t:Recall("A", nil, Songs(50))[1].art, 4, "kept under A")
    assertEqual(t:Wanted(open, "B", nil, 1, now + 20, P), nil, "B still stopped")
end)

test("ResetView keeps the memo and a reopened list asks nothing for rows it knows", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    Ask(t, open, "lib:1:2", now)
    local answers = {}
    for i = 1, 45 do answers[i] = { file = 2, cell = (i - 1) % 16 } end
    t:Fold(open, Answer(0, 0, answers), "lib:1:2")
    t:ResetView()
    assertEqual(t:Wanted(open, "lib:1:2", nil, 1, now + 10, P), nil, "view is gone")
    local fresh = t:Recall("lib:1:2", nil, Songs(50))
    assertEqual(fresh[10].cell, 9, "pictures return")
    t:SetView(5, 5, now + 10)
    assertEqual(t:Wanted({ kind = P.ROW_PLAYLIST, status = "ok", rows = fresh }, "lib:1:2", nil, 1, now + 11, P),
        nil, "nothing to ask for")
    local offset = t:Wanted(open, "lib:1:2", nil, 1, now + 11, P)
    assertEqual(offset, nil, "rows the memo knows are not asked even before Recall")
end)

test("ResetView clears the unanswered count and the spacing", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    for i = 1, SC.MAX_UNANSWERED do Ask(t, open, "i", now + i) end
    t:ResetView()
    t:SetView(5, 5, now + 10)
    assertEqual(t:Wanted(open, "i", nil, 1, now + 10.5, P), 0, "asks again")
end)

test("Reset wipes the memo too", function()
    local t = Fresh()
    Put(t, "i", 2, { { file = 3, cell = 1 } })
    t:ResetView()
    assertEqual(t:Recall("i", nil, Songs(2)) ~= nil, true, "ResetView keeps it")
    t:Reset()
    assertEqual(t:Recall("i", nil, Songs(2)), nil, "Reset wipes it")
end)

test("answers that change nothing double the spacing, up to four seconds", function()
    local t = Fresh()
    local open = Open(50)
    t:SetView(5, 5, 100)
    Ask(t, open, "i", 100.4)
    for _, gap in ipairs({ 0.5, 1, 2, 4, 4 }) do
        t:Fold(open, Pending(), "i")
        assertEqual(t:Wanted(open, "i", nil, 1, 100.4 + gap - 0.01, P), nil, "too soon for " .. gap)
        assertEqual(t:Wanted(open, "i", nil, 1, 100.4 + gap, P), 0, "spacing of " .. gap .. " has passed")
    end
end)

test("an answer that changes a row, or a view change, puts the spacing back", function()
    local t = Fresh()
    local open = Open(50)
    t:SetView(5, 5, 0)
    Ask(t, open, "i", 1)
    t:Fold(open, Pending(), "i")
    t:Fold(open, Pending(), "i")
    assertEqual(t:Wanted(open, "i", nil, 1, 1 + 0.5, P), nil, "backed off to one second")
    t:Fold(open, Answer(0, 0, { { file = 2, cell = 0 } }), "i")
    assertEqual(t:Wanted(open, "i", nil, 1, 1.25, P), 1, "a picture arrived: spacing is back to a quarter second")
    Ask(t, open, "i", 2)
    t:Fold(open, Pending(), "i")
    t:Fold(open, Pending(), "i")
    t:SetView(6, 5, 2.1)
    assertEqual(t:Wanted(open, "i", nil, 1, 2.5 + 0.25, P) ~= nil, true, "a view change puts it back")
end)

test("a companion that keeps saying still being fetched is stopped by the unanswered count", function()
    local t = Fresh()
    local open = Open(50)
    t:SetView(5, 5, 0)
    local at = 1
    for i = 1, SC.MAX_UNANSWERED do
        assertEqual(t:Wanted(open, "i", nil, 1, at, P) ~= nil, true, "ask " .. i)
        t:MarkAsked(at)
        t:Fold(open, Pending(), "i")
        at = at + 10
    end
    assertEqual(t:Wanted(open, "i", nil, 1, at + 100, P), nil, "stopped")
end)

test("a view change clears the unanswered count", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    for i = 1, SC.MAX_UNANSWERED do Ask(t, open, "i", now + i) end
    assertEqual(t:Wanted(open, "i", nil, 1, now + 20, P), nil, "stopped")
    local due = t:SetView(6, 5, now + 20)
    assertEqual(due, now + 20 + SC.REST_SECONDS, "poke time")
    assertEqual(t:Wanted(open, "i", nil, 1, due, P) ~= nil, true, "asks again after the rest")
end)

test("Answered clears the unanswered count without folding", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    for i = 1, SC.MAX_UNANSWERED do Ask(t, open, "i", now + i) end
    t:Answered()
    assertEqual(t:Wanted(open, "i", nil, 1, now + 20, P), 0, "asks again")
end)

test("a view with no rows to show or a last row past the list asks nothing", function()
    local t = Fresh()
    t:SetView(5, 0, 100)
    assertEqual(t:Wanted(Open(50), "i", nil, 1, 101, P), 5, "no rows fit: only the rows ahead are asked")
    t:SetView(5, nil, 102)
    assertEqual(t:Wanted(Open(50), "i", nil, 1, 103, P), nil, "no row count")
    t:SetView(80, 5, 104)
    local offset, count = t:Wanted(Open(50), "i", nil, 1, 105, P)
    assertEqual(offset, nil, "a view past the last row has nothing to ask")
    assertEqual(count, nil, "no count")
end)

test("a list in use is not the one evicted", function()
    local t = Fresh()
    local function Fill(id) Put(t, id, 1, { { file = 2, cell = 0 } }) end
    Fill("keep")
    for i = 1, SC.KEEP_LISTS - 1 do Fill("l" .. i) end
    t:Recall("keep", nil, Songs(1))
    Fill("new1")
    assertEqual(t:Recall("keep", nil, Songs(1)) ~= nil, true, "the list used last survives")
    assertEqual(t:Recall("l1", nil, Songs(1)), nil, "the least recently used goes")
end)

test("a row with no picture is recalled as no picture", function()
    local t = Fresh()
    t:Fold(nil, Answer(0, 0, { { file = 0, cell = 0 }, { file = 255, cell = P.CELL_WHOLE } }), "i", 2)
    local recalled = t:Recall("i", nil, Songs(2))
    assertEqual(recalled[1].art, 0, "final no picture")
    assertEqual(recalled[1].cell, 0, "cell")
    assertEqual(recalled[2].art, 255, "last file")
    assertEqual(recalled[2].cell, P.CELL_WHOLE, "whole file cell")
end)

test("an answer for another list never reads or writes the rows it is handed", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    open.rows[1].art, open.rows[1].cell = 9, 9
    t:Wanted(open, "current", nil, 1, now, P)
    local before = open.rows
    local answer = Answer(0, 0, { { file = 4, cell = 2 }, { file = 0, cell = 0 } })
    assertEqual(t:Fold(open, answer, "other"), nil, "no patch")
    assertEqual(open.rows, before, "same rows table")
    assertEqual(open.rows[1].art, 9, "row untouched")
    assertEqual(open.rows[2].art, nil, "row untouched")
    local recalled = t:Recall("other", nil, Songs(50))
    assertEqual(recalled[1].art, 4, "the picture of row 1 is remembered by offset")
    assertEqual(recalled[2].art, 0, "no picture is remembered too")
    assertEqual(t:Recall("current", nil, Songs(50)), nil, "nothing under the current list")
end)

test("a fold without an identity changes nothing", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    for i = 1, SC.MAX_UNANSWERED do Ask(t, open, "i", now + i) end
    assertEqual(t:Fold(open, Answer(0, 0, { { file = 4, cell = 2 } }), nil), nil, "no patch")
    assertEqual(t:Wanted(open, "i", nil, 1, now + 20, P), nil, "count unchanged")
    assertEqual(t:Recall("i", nil, Songs(50)), nil, "nothing remembered")
end)

test("a picture without a cell is taken as cell 0", function()
    local t = Fresh()
    local open = Open(2)
    t:Wanted(open, "i", nil, 1, 0, P)
    local patch = t:Fold(open, Answer(0, 0, { { file = 3 } }), "i")
    assertEqual(patch.rows[1].cell, 0, "folded")
    t:Fold(nil, Answer(0, 0, { { file = 3 } }), "k", 2)
    assertEqual(t:Recall("k", nil, Songs(2))[1].cell, 0, "filed for another list")
end)

test("Wanted counts as use even when it asks nothing", function()
    local t = Fresh()
    local function Fill(id) Put(t, id, 1, { { file = 2, cell = 0 } }) end
    Fill("keep")
    for i = 1, SC.KEEP_LISTS - 1 do Fill("l" .. i) end
    assertEqual(t:Wanted(Open(1), "keep", nil, 1, 0, P), nil, "no view, nothing asked")
    Fill("new1")
    assertEqual(t:Recall("keep", nil, Songs(1)) ~= nil, true, "kept")
    assertEqual(t:Recall("l1", nil, Songs(1)), nil, "the least recently used went")
end)

test("every answer that changes nothing doubles the spacing, known rows, no rows or still being fetched", function()
    local t = Fresh()
    local open = Open(50)
    open.rows[1].art, open.rows[1].cell = 2, 0
    t:SetView(5, 5, 0)
    Ask(t, open, "i", 1)
    t:Fold(open, Answer(0, 0, { { file = 9, cell = 9 } }), "i")
    assertEqual(t:Wanted(open, "i", nil, 1, 1.25, P), nil, "a known row doubles it")
    assertEqual(t:Wanted(open, "i", nil, 1, 1.5, P), 1, "to half a second")
    t:MarkAsked(1.5)
    t:Fold(open, Answer(0, 0, {}), "i")
    assertEqual(t:Wanted(open, "i", nil, 1, 2.4, P), nil, "an empty answer doubles it again")
    assertEqual(t:Wanted(open, "i", nil, 1, 2.5, P), 1, "to one second")
    t:MarkAsked(2.5)
    t:Fold(open, Answer(1, 4, { { file = 0, cell = 0 } }), "i")
    assertEqual(t:Wanted(open, "i", nil, 1, 4.4, P), nil, "pending doubles it")
    assertEqual(t:Wanted(open, "i", nil, 1, 4.5, P), 1, "to two seconds")
end)

local function TenPictures()
    local pictures = {}
    for i = 1, 10 do pictures[i] = { file = 2, cell = i - 1 } end
    return pictures
end

test("a list whose total changed recalls nothing and asks again", function()
    local t, now = Rested(5, 5)
    Put(t, "i", 20, TenPictures())
    assertEqual(t:Recall("i", 21, Songs(21)), nil, "different total")
    assertEqual(t:Wanted(Open(21), "i", 21, 1, now, P), 0, "asks again")
end)

test("a fold on a list of another total forgets the old memo", function()
    local t, now = Rested(5, 5)
    Put(t, "i", 20, TenPictures())
    local open = Open(21)
    t:Wanted(open, "i", 21, 1, now, P)
    t:Fold(open, Answer(0, 0, { { file = 5, cell = 1 } }), "i", 21)
    local recalled = t:Recall("i", 21, Songs(21))
    assertEqual(recalled[1].art, 5, "the new answer")
    assertEqual(recalled[2].art, nil, "the old memo is gone")
end)

test("a list loading page by page keeps its memo while its total stays the same", function()
    local t, now = Rested(5, 5)
    local first = Open(40)
    t:Wanted(first, "i", 5000, 1, now, P)
    local patch = t:Fold(first, Answer(0, 0, { { file = 2, cell = 0 }, { file = 2, cell = 1 } }), "i", 5000)
    assertEqual(patch.rows[2].art, 2, "folded on the first page")
    local second = Open(80)
    assertEqual(t:Wanted(second, "i", 5000, 1, now + 1, P), 2, "the second page keeps the known rows known")
    local recalled = t:Recall("i", 5000, Songs(80))
    assertEqual(recalled[1].art, 2, "row 1 recalled")
    assertEqual(recalled[2].cell, 1, "row 2 recalled")
    t:Fold(second, Answer(2, 0, { { file = 2, cell = 2 } }), "i", 5000)
    assertEqual(t:Recall("i", 5000, Songs(80))[3].cell, 2, "and the fold on 80 rows joined the memo")
end)

test("a total that changes from 5000 to 5001 drops the memo", function()
    local t = Fresh()
    Put(t, "i", 5000, TenPictures())
    assertEqual(t:Recall("i", 5001, Songs(80)), nil, "dropped")
    assertEqual(t:Recall("i", 5000, Songs(80)), nil, "and gone for good")
end)

test("an unknown total never drops a memo", function()
    local t = Fresh()
    Put(t, "i", 5000, TenPictures())
    assertEqual(t:Recall("i", nil, Songs(80)) ~= nil, true, "recalled with no total")
    assertEqual(t:Recall("i", 5000, Songs(80)) ~= nil, true, "the memo is still there")
    local u = Fresh()
    Put(u, "j", nil, TenPictures())
    assertEqual(u:Recall("j", 5000, Songs(80)) ~= nil, true, "a memo without a total takes the first one seen")
    assertEqual(u:Recall("j", 5001, Songs(80)), nil, "and then holds to it")
end)

test("the window follows the loaded rows whatever the total", function()
    local t, now = Rested(8, 5)
    local offset, count = t:Wanted(Open(9), "i", 5000, 1, now, P)
    assertEqual(offset, 3, "window starts at row 4")
    assertEqual(count, 6, "ends at the last loaded row")
end)

-- Asks as often as the tracker allows over `seconds`, answering each with `answer`;
-- returns the times of the asks.
local function Run(t, open, seconds, answer)
    local times = {}
    for k = 0, math.floor(seconds / 0.05) do
        local now = 0.4 + k * 0.05
        if t:Wanted(open, "i", nil, 1, now, P) then
            times[#times + 1] = now
            t:MarkAsked(now)
            t:Answered()
            t:Fold(open, answer, "i")
        end
    end
    return times
end

local function AssertTimes(times, expected, message)
    assertEqual(#times, #expected, message .. ": number of asks")
    for i, want in ipairs(expected) do
        if math.abs(times[i] - want) > 0.06 then
            error(("%s: ask %d at %s, expected %s"):format(message, i, tostring(times[i]), tostring(want)))
        end
    end
end

test("an ok answer that resolves nothing backs off and then stops, whatever its total", function()
    local t = Fresh()
    t:SetView(5, 5, 0)
    local times = Run(t, Open(50), 30, Answer(0, 0, {}))
    AssertTimes(times, { 0.4, 0.9, 1.9, 3.9, 7.9, 11.9 }, "no rows, nothing left to fetch")
end)

test("an ok answer naming only known rows backs off like one that names none", function()
    local t = Fresh()
    local open = Open(50)
    open.rows[1].art, open.rows[1].cell = 2, 0
    t:SetView(5, 5, 0)
    -- the first row is known, so the asks start at row 2; the answer names row 1 only
    local times = Run(t, open, 30, Answer(0, 0, { { file = 9, cell = 9 } }))
    AssertTimes(times, { 0.4, 0.9, 1.9, 3.9, 7.9, 11.9 }, "known rows only")
end)

test("a companion that keeps saying still being fetched is asked at the backed-off spacing for ever", function()
    local t = Fresh()
    t:SetView(5, 5, 0)
    local times = Run(t, Open(50), 30, Answer(0, 3, { { file = 0, cell = 0 } }))
    AssertTimes(times, { 0.4, 0.9, 1.9, 3.9, 7.9, 11.9, 15.9, 19.9, 23.9, 27.9 }, "still being fetched")
end)

local function RunNoProgress(t, open, seconds, final)
    local times = {}
    for k = 0, math.floor(seconds / 0.05) do
        local now = 0.4 + k * 0.05
        if t:Wanted(open, "i", nil, 1, now, P) then
            times[#times + 1] = now
            t:MarkAsked(now)
            t:Answered()
            t:NoProgress(final)
        end
    end
    return times
end

test("answers that say still loading back off to one ask per 4 seconds and never stop", function()
    local t = Fresh()
    t:SetView(5, 5, 0)
    local times = RunNoProgress(t, Open(50), 30, false)
    AssertTimes(times, { 0.4, 0.9, 1.9, 3.9, 7.9, 11.9, 15.9, 19.9, 23.9, 27.9 }, "loading")
end)

test("final answers with no progress back off and stop after MAX_UNANSWERED asks", function()
    local t = Fresh()
    t:SetView(5, 5, 0)
    local times = RunNoProgress(t, Open(50), 30, true)
    AssertTimes(times, { 0.4, 0.9, 1.9, 3.9, 7.9, 11.9 }, "final")
    t:SetView(6, 5, 100)
    assertEqual(t:Wanted(Open(50), "i", nil, 1, 100.5, P) ~= nil, true, "a view change asks again")
end)

test("an answer that changes a row resets the back-off after no-progress answers", function()
    local t = Fresh()
    local open = Open(50)
    t:SetView(5, 5, 0)
    t:Wanted(open, "i", nil, 1, 0.4, P)
    t:MarkAsked(0.4)
    t:NoProgress(true)
    t:NoProgress(true)
    assertEqual(t:Wanted(open, "i", nil, 1, 1.0, P), nil, "backed off")
    t:Fold(open, Answer(0, 3, { { file = 2, cell = 0 } }), "i")
    assertEqual(t:Wanted(open, "i", nil, 1, 1.3, P) ~= nil, true, "spacing and stop count are reset")
end)

test("a fold and a recall say which rows they changed, and only against the rows they were made from", function()
    local t = Fresh()
    t:SetView(5, 5, 0)
    local open = Open(50)
    t:Wanted(open, "i", 50, 1, 1, P)
    local answer = Answer(2, 3, { { file = 2, cell = 0 }, { file = 0, cell = 0 }, { file = 3, cell = 1 } })
    local patch = t:Fold(open, answer, "i", 50)
    local at = SC.ChangedRows(patch.rows, open.rows)
    assertEqual(table.concat(at, ","), "3,5", "the rows that got a picture (row 4 is answered 'still being fetched')")
    assertEqual(SC.ChangedRows(patch.rows, {}), nil, "another source")
    assertEqual(SC.ChangedRows(open.rows, patch.rows), nil, "nothing is known of rows not made by a fold")
    local fresh = Open(50)
    local out = t:Recall("i", 50, fresh.rows)
    assertEqual(table.concat(SC.ChangedRows(out, fresh.rows), ","), "3,5", "recall names the rows it filled")
end)

test("rows answered no picture are marked and not asked again", function()
    local t = Fresh()
    local open = Open(50)
    t:SetView(5, 5, 0)
    local none = {}
    for i = 1, 45 do none[i] = { file = 0, cell = 0 } end
    local times = Run(t, open, 30, Answer(0, 0, none))
    assertEqual(#times, 1, "one ask resolves the window")
end)

test("a change of the view starts the asking again after the answers that resolved nothing", function()
    local t = Fresh()
    local open = Open(50)
    t:SetView(5, 5, 0)
    Run(t, open, 30, Answer(0, 0, {}))
    assertEqual(t:Wanted(open, "i", nil, 1, 100, P), nil, "stopped")
    t:SetView(6, 5, 100)
    assertEqual(t:Wanted(open, "i", nil, 1, 100.5, P) ~= nil, true, "asks again")
end)

test("two windows reporting in turn restart nothing once each has reported", function()
    local t = Fresh()
    assertEqual(t:SetView(8, 12, 100, "small"), 100.2, "the first report")
    assertEqual(t:SetView(20, 12, 100.1, "full"), 100.3, "the second window is the one that counts")
    for i = 1, 6 do
        assertEqual(t:SetView(8, 12, 100.1 + i * 0.01, "small"), nil, "a refresh of the first changes nothing")
        assertEqual(t:SetView(20, 12, 100.1 + i * 0.01, "full"), nil, "a refresh of the second changes nothing")
    end
    local offset = t:Wanted(Open(100), "i", nil, 1, 100.55, P)
    assertEqual(offset, 8, "asks for the window of the one that reported last (rows 9 to 20)")
    assertEqual(t:SetView(21, 12, 100.6, "full") ~= nil, true, "a window that moved restarts the rest")
end)

test("one window moving back to an earlier row is a change", function()
    local t = Fresh()
    assertEqual(t:SetView(8, 12, 100) ~= nil, true)
    assertEqual(t:SetView(20, 12, 101) ~= nil, true)
    assertEqual(t:SetView(8, 12, 102) ~= nil, true, "back again")
end)
