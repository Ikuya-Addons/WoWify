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

test("nothing is asked before the view has rested", function()
    local t = Fresh()
    local open = Open(50)
    assertEqual(t:Wanted(open, "lib:1:2", 1, 100, P), nil, "no view yet")
    assertEqual(t:SetView(5, 5, 100), 100 + SC.REST_SECONDS, "poke time")
    assertEqual(t:Wanted(open, "lib:1:2", 1, 100.2, P), nil, "still resting")
    local offset, count = t:Wanted(open, "lib:1:2", 1, 100.41, P)
    assertEqual(offset, 0, "first row")
    assertEqual(count, 10, "visible rows and as many again")
end)

test("a view that did not change restarts nothing", function()
    local t = Fresh()
    t:SetView(5, 5, 100)
    assertEqual(t:SetView(5, 5, 100.3), nil, "same view, no poke")
    assertEqual(select(1, t:Wanted(Open(50), "i", 1, 100.41, P)), 0, "still rested")
    assertEqual(t:SetView(6, 5, 100.5) ~= nil, true, "a changed view pokes")
end)

test("a 500 song list with the view at the top asks rows 1 to 10 only", function()
    local t, now = Rested(5, 5)
    local offset, count = t:Wanted(Open(500), "i", 1, now, P)
    assertEqual(offset, 0, "offset")
    assertEqual(count, 10, "count")
end)

test("the first row without an answer starts the range", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    for i = 1, 3 do open.rows[i].art = (i == 2) and 0 or 2; open.rows[i].cell = 0 end
    local offset, count = t:Wanted(open, "i", 1, now, P)
    assertEqual(offset, 3, "rows 1 to 3 are answered")
    assertEqual(count, 7, "to the end of the window")
end)

test("rows above the window are not asked", function()
    local t, now = Rested(100, 8)
    local offset, count = t:Wanted(Open(500), "i", 1, now, P)
    assertEqual(offset, 92, "first row of the window is 93")
    assertEqual(count, 16, "window is 93 to 108")
end)

test("the count is capped and ends inside the window", function()
    local t, now = Rested(40, 40)
    local offset, count = t:Wanted(Open(500), "i", 1, now, P)
    assertEqual(offset, 0, "offset")
    assertEqual(count, P.MAX_SONG_COVER_ROWS, "capped at the protocol's row limit")
end)

test("the window stops at the last loaded row", function()
    local t, now = Rested(8, 5)
    local offset, count = t:Wanted(Open(9), "i", 1, now, P)
    assertEqual(offset, 3, "window starts at row 4")
    assertEqual(count, 6, "rows 4 to 9")
end)

test("a fling asks nothing until the last change has rested, then for the final window", function()
    local t = Fresh()
    local open = Open(500)
    for i = 1, 20 do t:SetView(i * 20, 5, 100 + i * 0.005) end
    assertEqual(t:Wanted(open, "i", 1, 100.3, P), nil, "too soon after the last change")
    local offset, count = t:Wanted(open, "i", 1, 100.1 + SC.REST_SECONDS + 0.01, P)
    assertEqual(offset, 395, "the window of the final position, 396 to 405")
    assertEqual(count, 10, "count")
end)

test("an album, a failed list and an empty list yield nothing", function()
    local t, now = Rested(5, 5)
    assertEqual(t:Wanted(Open(50, P.ROW_ALBUM), "i", 1, now, P), nil, "album")
    assertEqual(t:Wanted(Open(50, P.ROW_SINGLE), "i", 1, now, P), nil, "single")
    local failed = Open(50)
    failed.status = "failed"
    assertEqual(t:Wanted(failed, "i", 1, now, P), nil, "failed")
    assertEqual(t:Wanted(Open(0), "i", 1, now, P), nil, "no rows")
end)

test("a row answered with no picture is never asked again", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    for i = 1, 10 do open.rows[i].art = 0; open.rows[i].cell = 0 end
    assertEqual(t:Wanted(open, "i", 1, now, P), nil, "everything in the window is answered")
end)

test("asks keep their spacing", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    assertEqual(t:Wanted(open, "i", 1, now, P) ~= nil, true, "first ask")
    t:MarkAsked(now)
    assertEqual(t:Wanted(open, "i", 1, now + 0.1, P), nil, "too soon after the last ask")
    assertEqual(t:Wanted(open, "i", 1, now + SC.ASK_SPACING_SECONDS + 0.01, P) ~= nil, true, "spacing passed")
end)

test("unanswered asks stop the asking and one answer starts it again", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    for i = 1, SC.MAX_UNANSWERED do
        now = now + 1
        assertEqual(t:Wanted(open, "i", 1, now, P) ~= nil, true, "ask " .. i)
        t:MarkAsked(now)
    end
    assertEqual(t:Wanted(open, "i", 1, now + 5, P), nil, "a companion that never answers is left alone")
    t:Fold(open, Answer(0, 1, { { file = 0, cell = 0 } }))
    assertEqual(t:Wanted(open, "i", 1, now + 5, P) ~= nil, true, "any answer asks again")
end)

test("Fold sets the picture and marks the list", function()
    local t = Fresh()
    local open = Open(5)
    local patch = t:Fold(open, Answer(1, 0, { { file = 3, cell = 7 }, { file = 3, cell = 8 } }))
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
    local patch = t:Fold(open, Answer(0, 0, { { file = 0, cell = 0 } }))
    assertEqual(patch.rows[1].art, 0, "final")
    assertEqual(patch.songArt, nil, "no picture arrived")
    local t2 = Fresh()
    assertEqual(t2:Fold(open, Answer(0, 3, { { file = 0, cell = 0 } })), nil, "still being fetched")
end)

test("songArt stays once the list has it", function()
    local t = Fresh()
    local open = Open(4)
    open.songArt = true
    local patch = t:Fold(open, Answer(0, 0, { { file = 0, cell = 0 } }))
    assertEqual(patch.songArt, true, "kept")
end)

test("an answered row is not overwritten and rows beyond the list are ignored", function()
    local t = Fresh()
    local open = Open(2)
    open.rows[1].art = 4
    open.rows[1].cell = 1
    assertEqual(t:Fold(open, Answer(0, 0, { { file = 9, cell = 9 } })), nil, "nothing changes")
    local patch = t:Fold(open, Answer(1, 0, { { file = 5, cell = 2 }, { file = 5, cell = 3 }, { file = 5, cell = 4 } }))
    assertEqual(patch.rows[2].art, 5, "row 2")
    assertEqual(#patch.rows, 2, "no rows invented")
end)

test("Recall gives a reloaded list its pictures and nothing is asked for them", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    t:Wanted(open, "lib:1:2", 1, now, P)
    local patch = t:Fold(open, Answer(0, 0, {
        { file = 2, cell = 0 }, { file = 2, cell = 1 }, { file = 0, cell = 0 } }))
    assertEqual(patch ~= nil, true, "folded")
    local fresh = Songs(50)
    local recalled = t:Recall("lib:1:2", fresh)
    assertEqual(recalled[1].art, 2, "row 1")
    assertEqual(recalled[2].cell, 1, "row 2")
    assertEqual(recalled[3].art, 0, "row 3 final")
    assertEqual(fresh[1].art, nil, "input not mutated")
    assertEqual(t:Recall("lib:1:2", recalled), nil, "nothing to add the second time")
    local offset = t:Wanted({ kind = P.ROW_PLAYLIST, status = "ok", rows = fresh }, "lib:1:2", 1, now + 1, P)
    assertEqual(offset, 3, "known rows are not asked")
end)

test("Keep stores what a caller hands it", function()
    local t = Fresh()
    local rows = Songs(3)
    rows[2].art, rows[2].cell = 6, 5
    t:Keep("s:1:4", rows)
    local recalled = t:Recall("s:1:4", Songs(3))
    assertEqual(recalled[2].art, 6, "art")
    assertEqual(recalled[2].cell, 5, "cell")
end)

test("another revision or item recalls nothing", function()
    local t = Fresh()
    local rows = Songs(3)
    rows[1].art, rows[1].cell = 6, 5
    t:Keep("lib:1:2", rows)
    assertEqual(t:Recall("lib:2:2", Songs(3)), nil, "revision moved")
    assertEqual(t:Recall("lib:1:3", Songs(3)), nil, "another item")
    assertEqual(t:Recall("search:1:2", Songs(3)), nil, "another scope")
end)

test("only the last lists are kept, the oldest goes first", function()
    local t = Fresh()
    for i = 1, SC.KEEP_LISTS + 1 do
        local rows = Songs(1)
        rows[1].art, rows[1].cell = 2, 0
        t:Keep("lib:1:" .. i, rows)
    end
    assertEqual(t:Recall("lib:1:1", Songs(1)), nil, "oldest forgotten")
    assertEqual(t:Recall("lib:1:2", Songs(1)) ~= nil, true, "second oldest kept")
    assertEqual(t:Recall("lib:1:" .. (SC.KEEP_LISTS + 1), Songs(1)) ~= nil, true, "newest kept")
end)

test("Reset forgets the view, the counts and the memo", function()
    local t, now = Rested(5, 5)
    local open = Open(50)
    local rows = Songs(3)
    rows[1].art, rows[1].cell = 2, 0
    t:Keep("i", rows)
    for _ = 1, SC.MAX_UNANSWERED do t:MarkAsked(now) end
    t:Reset()
    assertEqual(t:Recall("i", Songs(3)), nil, "memo gone")
    assertEqual(t:Wanted(open, "i", 1, now + 10, P), nil, "view gone")
    t:SetView(5, 5, now + 10)
    assertEqual(t:Wanted(open, "i", 1, now + 11, P) ~= nil, true, "counts gone")
end)
