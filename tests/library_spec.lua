-- tests/library_spec.lua -- spec for addon/WoWify/Link/Library.lua: what is
-- asked for next, how answers are folded into State, and the view the pane
-- renders. Pure logic: no frames, no strip.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local P

local function Fresh(libraryRev)
    WowStub.Reset()
    WowStub.SetTime(100)
    local ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "State.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/SongCovers.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Library.lua"))("WoWify", ns)
    P = ns.Link.Protocol
    ns.State.Set({ connected = true, libraryRev = libraryRev == nil and 3 or libraryRev })
    return ns, ns.Link.Library
end

local function IndexRows(from, to, kind)
    local rows = {}
    for i = from, to do rows[#rows + 1] = { kind = kind or P.ROW_PLAYLIST, name = "P" .. i, sub = "", count = i } end
    return rows
end

local function TrackRows(from, to)
    local rows = {}
    for i = from, to do rows[#rows + 1] = { title = "T" .. i, artist = "A", duration = 60 } end
    return rows
end

local function IndexList(rev, offset, total, rows, status)
    return { kind = P.LIST_INDEX, status = status or P.LIST_OK, rev = rev, item = P.NO_ROW_ART, offset = offset,
        total = total, rows = rows or {} }
end

local function TrackList(rev, item, offset, total, rows, status)
    return { kind = P.LIST_TRACKS, status = status or P.LIST_OK, rev = rev, item = item, offset = offset,
        total = total, rows = rows or {} }
end

-- Asks and answers in one go; returns the request that was asked.
local function Ask(ns, L, answer)
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    assert(req, "a request was expected")
    L.MarkAsked(GetTime(), req)
    if answer then
        local ok, why = L.Apply(answer(req))
        assert(ok, tostring(why))
    end
    return req
end

test("nothing is asked while the tab is hidden (without preload), busy, or there is no library", function()
    local ns, L = Fresh()
    assertEqual(L.NextRequest(100, ns.State.Get(), false, false), nil, "tab hidden")
    assertEqual(L.NextRequest(100, ns.State.Get(), true, true), nil, "busy")
    ns.State.Set({ libraryRev = 0 })
    assertEqual(L.NextRequest(100, ns.State.Get(), true, false), nil, "no library source")
end)

test("the first page of the index is asked as soon as the tab is visible", function()
    local ns, L = Fresh()
    local req = L.NextRequest(100, ns.State.Get(), true, false)
    assertEqual(req.kind, P.LIST_INDEX, "kind")
    assertEqual(req.rev, 3, "State's revision")
    assertEqual(req.item, P.NO_ROW_ART, "item")
    assertEqual(req.offset, 0, "offset")
end)

test("an index page is appended in a new rows table, and the next is wanted near the end", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 25, IndexRows(1, 10, P.ROW_LIKED)) end)
    local first = ns.State.Get().library
    assertEqual(#first.rows, 10, "ten rows")
    assertEqual(first.total, 25, "total")
    -- Loading runs ahead of the reader: more is wanted before anything is scrolled.
    local req = L.NextRequest(100, ns.State.Get(), true, false)
    assertEqual(req.offset, 10, "the page after the loaded rows")
    L.MarkAsked(100, req)
    assertEqual(L.Apply(IndexList(3, 10, 25, IndexRows(11, 20, P.ROW_LIKED))), true, "applied")
    local second = ns.State.Get().library
    assertEqual(#second.rows, 20, "twenty rows")
    assertEqual(second.rows ~= first.rows, true, "a new rows table")
    assertEqual(#first.rows, 10, "the old table is untouched")
    assertEqual(second.rows[11].name, "P11", "in order")
end)

test("loading stops once it is far enough ahead of the last row on screen", function()
    local ns, L = Fresh()
    local function Page(offset)
        return IndexList(3, offset, 200, IndexRows(offset + 1, offset + 10, P.ROW_LIKED))
    end
    Ask(ns, L, function(r) return Page(r.offset) end)
    while true do
        local req = L.NextRequest(100, ns.State.Get(), true, false)
        if not req then break end
        L.MarkAsked(100, req)
        assert(L.Apply(Page(req.offset)))
        assert(req.offset < 200, "never past the total")
    end
    assertEqual(#ns.State.Get().library.rows, 50, "40 rows beyond the screen, to the next whole page")
    L.SetLastVisible(10)
    assertEqual(L.NextRequest(100, ns.State.Get(), true, false) ~= nil, true, "scrolling asks for more")
end)

test("a full library is not asked for again", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 3, IndexRows(1, 3, P.ROW_LIKED)) end)
    L.SetLastVisible(3)
    assertEqual(L.NextRequest(100, ns.State.Get(), true, false), nil, "loaded = total")
end)

test("an answer that was not asked for is ignored", function()
    local ns, L = Fresh()
    assertEqual(L.Apply(IndexList(3, 0, 3, IndexRows(1, 3))), false, "nothing asked")
    L.MarkAsked(100, { kind = P.LIST_INDEX, rev = 3, item = P.NO_ROW_ART, offset = 0 })
    assertEqual(L.Apply(TrackList(3, 0, 0, 3, TrackRows(1, 3))), false, "wrong kind")
    assertEqual(L.Apply(IndexList(3, 10, 30, IndexRows(11, 13))), false, "wrong offset")
    assertEqual(ns.State.Get().library, nil, "nothing loaded")
    assertEqual(L.Apply(IndexList(3, 0, 3, IndexRows(1, 3))), true, "the right one still counts")
end)

test("rows that do not start at the loaded end are ignored", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 25, IndexRows(1, 10)) end)
    L.MarkAsked(100, { kind = P.LIST_INDEX, rev = 3, item = P.NO_ROW_ART, offset = 20 })
    assertEqual(L.Apply(IndexList(3, 20, 25, IndexRows(21, 25))), false, "a gap")
    assertEqual(#ns.State.Get().library.rows, 10, "unchanged")
end)

test("a loading answer retries after a moment, a failed one does not retry", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 0, nil, P.LIST_LOADING) end)
    assertEqual(L.View(ns.State.Get()).loading, true, "loading shows")
    assertEqual(L.NextRequest(GetTime() + 0.1, ns.State.Get(), true, false), nil, "too soon")
    assertEqual(L.NextRequest(GetTime() + 0.2, ns.State.Get(), true, false).offset, 0, "after the wait")
    WowStub.AdvanceTime(1)
    Ask(ns, L, function(r) return IndexList(3, r.offset, 0, nil, P.LIST_FAILED) end)
    assertEqual(L.View(ns.State.Get()).failed, true, "failed shows")
    assertEqual(L.NextRequest(GetTime() + 60, ns.State.Get(), true, false), nil, "no retry on its own")
    L.Back()
    assertEqual(L.NextRequest(GetTime() + 60, ns.State.Get(), true, false).kind, P.LIST_INDEX,
        "returning to the index tries again")
end)

test("a stale answer without an open list drops the index and starts again from it", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 3, IndexRows(1, 3)) end)
    L.MarkAsked(GetTime(), { kind = P.LIST_COVERS, rev = 3, item = 0, offset = 0 })
    assertEqual(L.Apply({ kind = P.LIST_COVERS, status = P.LIST_STALE, rev = 4, item = 0, offset = 0,
        total = 0, rows = {} }), true, "applied")
    assertEqual(ns.State.Get().library, nil, "library dropped")
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    assertEqual(req.kind, P.LIST_INDEX, "index again")
    assertEqual(req.rev, 4, "with the revision the answer named")
    assertEqual(req.offset, 0, "from the start")
end)

test("a revision in State that differs from the library's drops the index but not the open list", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 3, IndexRows(1, 3)) end)
    L.Open(0)
    local open = ns.State.Get().openList
    ns.State.Set({ libraryRev = 5 })
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    assertEqual(ns.State.Get().library, nil, "library dropped")
    assertEqual(ns.State.Get().openList, open, "the open list is still shown")
    assertEqual(req.kind, P.LIST_INDEX, "index")
    assertEqual(req.rev, 5, "new revision")
end)

-- ---------------------------------------------------------------------------
-- A revision bump while a list is open: the list is found again in the new index
-- ---------------------------------------------------------------------------

local function NamedIndex(rev, names)
    local rows = {}
    for i, name in ipairs(names) do rows[i] = { kind = P.ROW_PLAYLIST, name = name, sub = "", count = i } end
    return IndexList(rev, 0, #rows, rows)
end

-- An index of P1..P3 with P2 open and its first `n` of `total` songs loaded.
local function WithOpenList(n, total)
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 3, IndexRows(1, 3)) end)
    L.Open(1)
    Ask(ns, L, function(r) return TrackList(3, r.item, r.offset, total, TrackRows(1, n)) end)
    return ns, L
end

local function AskIndex(ns, L, names, rev)
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    assertEqual(req.kind, P.LIST_INDEX, "the index is asked for first")
    assertEqual(req.rev, rev, "with the new revision")
    L.MarkAsked(GetTime(), req)
    assertEqual(L.Apply(NamedIndex(rev, names)), true, "index applied")
end

test("a bump that moves the open list re-opens it at its new index and keeps what is shown", function()
    local ns, L = WithOpenList(10, 30)
    local before = ns.State.Get().openList
    ns.State.Set({ libraryRev = 4 })
    AskIndex(ns, L, { "P3", "P1", "P2" }, 4)
    local open = ns.State.Get().openList
    assertEqual(open ~= nil, true, "still open")
    assertEqual(open.item, 2, "at its new index")
    assertEqual(open.name, "P2", "same list")
    assertEqual(open.rows, before.rows, "the rows shown are the ones it had")
    assertEqual(L.View(ns.State.Get()).mode, "detail", "no flash to the menu")
    assertEqual(L.View(ns.State.Get()).failed, false, "nor to an error")
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    assertEqual(req.kind, P.LIST_TRACKS, "its songs are fetched again")
    assertEqual(req.item, 2, "from the new index")
    assertEqual(req.offset, 0, "from the top")
    assertEqual(req.rev, 4, "at the new revision")
    L.MarkAsked(GetTime(), req)
    assertEqual(L.Apply(TrackList(4, 2, 0, 30, TrackRows(1, 10))), true, "page applied")
    local now = ns.State.Get().openList
    assertEqual(now.rows ~= before.rows, true, "the fresh rows replace the old")
    assertEqual(#now.rows, 10, "ten songs")
    assertEqual(now.status, "ok", "status")
    assertEqual(now.viewKey, before.item, "the pane keeps its scroll position")
    local more = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    assertEqual(more.kind, P.LIST_TRACKS, "the next page of the list follows as usual")
    assertEqual(more.offset, 10, "after the fresh rows")
end)

test("the old rows stay until the fresh ones are as many, when the song count is unchanged", function()
    local ns, L = WithOpenList(10, 30)
    L.SetLastVisible(9)
    Ask(ns, L, function(r) return TrackList(3, r.item, r.offset, 30, TrackRows(11, 20)) end)
    local before = ns.State.Get().openList
    assertEqual(#before.rows, 20, "twenty loaded")
    ns.State.Set({ libraryRev = 4 })
    AskIndex(ns, L, { "P2", "P1" }, 4)
    Ask(ns, L, function(r) return TrackList(4, r.item, r.offset, 30, TrackRows(1, 10)) end)
    assertEqual(ns.State.Get().openList.rows, before.rows, "ten fresh songs are not yet as many as were shown")
    local req = Ask(ns, L, function(r) return TrackList(4, r.item, r.offset, 30, TrackRows(11, 20)) end)
    assertEqual(req.offset, 10, "the next page follows the fresh rows")
    local now = ns.State.Get().openList
    assertEqual(#now.rows, 20, "now as many")
    assertEqual(now.rows ~= before.rows, true, "replaced")
    assertEqual(now.viewKey, before.item, "scroll kept")
end)

test("a changed song count replaces the rows at once and lets the scroll start over", function()
    local ns, L = WithOpenList(10, 30)
    ns.State.Set({ libraryRev = 4 })
    AskIndex(ns, L, { "P1", "P2" }, 4)
    Ask(ns, L, function(r) return TrackList(4, r.item, r.offset, 12, TrackRows(1, 10)) end)
    local open = ns.State.Get().openList
    assertEqual(open.total, 12, "the new total")
    assertEqual(#open.rows, 10, "the fresh page")
    assertEqual(open.viewKey or open.item, open.item, "no scroll position carried over")
end)

test("a bump that removes the open list returns to the index", function()
    local ns, L = WithOpenList(10, 30)
    ns.State.Set({ libraryRev = 4 })
    AskIndex(ns, L, { "P1", "P3" }, 4)
    assertEqual(ns.State.Get().openList, nil, "closed")
    assertEqual(#ns.State.Get().library.rows, 2, "the new index is there")
    assertEqual(L.View(ns.State.Get()).mode, "index", "the menu")
    local next = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    assertEqual(next == nil or next.kind ~= P.LIST_INDEX, true, "the index is complete")
end)

test("the new index is read page by page until the open list turns up", function()
    local ns, L = WithOpenList(10, 30)
    ns.State.Set({ libraryRev = 4 })
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    L.MarkAsked(GetTime(), req)
    local first = {}
    for i = 1, 40 do first[i] = { kind = P.ROW_PLAYLIST, name = "Q" .. i, sub = "", count = 1 } end
    L.Apply(IndexList(4, 0, 45, first))
    assertEqual(ns.State.Get().openList.item, 1, "not found yet: still where it was")
    req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    assertEqual(req.kind, P.LIST_INDEX, "more index")
    assertEqual(req.offset, 40, "after the rows loaded")
    L.MarkAsked(GetTime(), req)
    local rest = {}
    for i = 41, 45 do
        rest[#rest + 1] = { kind = P.ROW_PLAYLIST, name = i == 43 and "P2" or "Q" .. i, sub = "", count = 1 }
    end
    L.Apply(IndexList(4, 40, 45, rest))
    assertEqual(ns.State.Get().openList.item, 42, "found in the second page")
end)

-- Two playlists named alike: an index of rows given as { name, count } pairs.
local function CountedIndex(rev, pairsList)
    local rows = {}
    for i, v in ipairs(pairsList) do rows[i] = { kind = P.ROW_PLAYLIST, name = v[1], sub = "", count = v[2] } end
    return IndexList(rev, 0, #rows, rows)
end

local function RebuildWith(rowsAfter)
    local ns, L = WithOpenList(10, 30) -- "P2" open at row 1, 30 songs
    ns.State.Set({ libraryRev = 4 })
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    L.MarkAsked(GetTime(), req)
    L.Apply(CountedIndex(4, rowsAfter))
    return ns
end

test("twins: the row at the same index wins when it still matches", function()
    local ns = RebuildWith({ { "P2", 30 }, { "P2", 7 }, { "P2", 30 } })
    assertEqual(ns.State.Get().openList.item, 1, "kept its row, though the others match too")
end)

test("twins: the only matching row is taken when it moved", function()
    local ns = RebuildWith({ { "X", 1 }, { "Y", 1 }, { "P2", 9 } })
    assertEqual(ns.State.Get().openList.item, 2, "the single match, whatever its count")
end)

test("twins: several matches are told apart by song count", function()
    local ns = RebuildWith({ { "P2", 5 }, { "X", 1 }, { "P2", 30 }, { "P2", 6 } })
    assertEqual(ns.State.Get().openList.item, 2, "the one with 30 songs")
end)

test("twins: still ambiguous by song count returns to the index", function()
    local ns = RebuildWith({ { "P2", 5 }, { "X", 1 }, { "P2", 6 }, { "P2", 6 } })
    assertEqual(ns.State.Get().openList, nil, "gave up rather than guess")
    assertEqual(#ns.State.Get().library.rows, 4, "the index is shown")
    ns = RebuildWith({ { "P2", 30 }, { "X", 1 }, { "P2", 30 }, { "P2", 6 } }) -- same index? no: row 1 is X
    assertEqual(ns.State.Get().openList, nil, "two with the same count")
end)

test("twins: a match is not taken before the index is complete unless it is at the old index", function()
    local ns, L = WithOpenList(10, 30)
    ns.State.Set({ libraryRev = 4 })
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    L.MarkAsked(GetTime(), req)
    L.Apply(IndexList(4, 0, 3, { { kind = P.ROW_PLAYLIST, name = "P2", sub = "", count = 30 },
        { kind = P.ROW_PLAYLIST, name = "X", sub = "", count = 1 } }))
    assertEqual(ns.State.Get().openList.item, 1, "a twin may still come: not moved yet")
end)

test("a list is told apart by kind and sub as well as by name", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 2, {
        { kind = P.ROW_ALBUM, name = "Same", sub = "A", count = 0 },
        { kind = P.ROW_PLAYLIST, name = "Same", sub = "", count = 0 } }) end)
    L.Open(1)
    ns.State.Set({ libraryRev = 4 })
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    L.MarkAsked(GetTime(), req)
    L.Apply(IndexList(4, 0, 3, {
        { kind = P.ROW_PLAYLIST, name = "Same", sub = "x", count = 0 },
        { kind = P.ROW_ALBUM, name = "Same", sub = "", count = 0 },
        { kind = P.ROW_PLAYLIST, name = "Same", sub = "", count = 0 } }))
    assertEqual(ns.State.Get().openList.item, 2, "the playlist, not the album with the same name")
end)

test("a bump during a page fetch keeps the list and ignores the late answer", function()
    local ns, L = WithOpenList(10, 30)
    L.SetLastVisible(9)
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    assertEqual(req.kind, P.LIST_TRACKS, "the next page is out")
    L.MarkAsked(GetTime(), req)
    local before = ns.State.Get().openList
    ns.State.Set({ libraryRev = 4 })
    local index = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    assertEqual(index.kind, P.LIST_INDEX, "the index is asked for")
    assertEqual(L.Apply(TrackList(3, req.item, req.offset, 30, TrackRows(11, 20))), false, "the late page is ignored")
    assertEqual(ns.State.Get().openList.rows, before.rows, "rows untouched")
    L.MarkAsked(GetTime(), index)
    L.Apply(NamedIndex(4, { "P1", "P2" }))
    assertEqual(ns.State.Get().openList.item, 1, "found again")
end)

test("a stale answer to a page request keeps the open list and takes the new revision", function()
    local ns, L = WithOpenList(10, 30)
    L.SetLastVisible(9)
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    L.MarkAsked(GetTime(), req)
    local before = ns.State.Get().openList
    assertEqual(L.Apply(TrackList(4, req.item, req.offset, 0, nil, P.LIST_STALE)), true, "applied")
    assertEqual(ns.State.Get().libraryRev, 4, "the new revision")
    assertEqual(ns.State.Get().openList, before, "the open list is untouched")
    assertEqual(L.NextRequest(GetTime(), ns.State.Get(), true, false).kind, P.LIST_INDEX, "the index is next")
end)

test("a list that was still loading is found again and loaded", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 3, IndexRows(1, 3)) end)
    L.Open(1)
    L.MarkAsked(GetTime(), L.NextRequest(GetTime(), ns.State.Get(), true, false))
    L.Apply(TrackList(3, 1, 0, 30, nil, P.LIST_LOADING))
    ns.State.Set({ libraryRev = 4 })
    AskIndex(ns, L, { "P1", "P2" }, 4)
    assertEqual(L.View(ns.State.Get()).mode, "detail", "still the list")
    assertEqual(ns.State.Get().openList.status, "loading", "still loading")
    local req = Ask(ns, L, function(r) return TrackList(4, r.item, r.offset, 30, TrackRows(1, 10)) end)
    assertEqual(req.kind, P.LIST_TRACKS, "its songs")
    assertEqual(#ns.State.Get().openList.rows, 10, "loaded")
    assertEqual(ns.State.Get().openList.status, "ok", "ok")
end)

test("a failed page after a bump shows the list as failed, and the index failing returns to the menu", function()
    local ns, L = WithOpenList(10, 30)
    ns.State.Set({ libraryRev = 4 })
    AskIndex(ns, L, { "P1", "P2" }, 4)
    Ask(ns, L, function(r) return TrackList(4, r.item, r.offset, 0, nil, P.LIST_FAILED) end)
    assertEqual(L.View(ns.State.Get()).failed, true, "failed")
    assertEqual(#ns.State.Get().openList.rows, 0, "old rows are not kept past a failure")

    ns, L = WithOpenList(10, 30)
    ns.State.Set({ libraryRev = 4 })
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    L.MarkAsked(GetTime(), req)
    L.Apply(IndexList(4, 0, 0, nil, P.LIST_FAILED))
    assertEqual(ns.State.Get().openList, nil, "closed")
    assertEqual(L.View(ns.State.Get()).failed, true, "the index failed")
end)

test("going back or opening another list during a bump ends the search", function()
    local ns, L = WithOpenList(10, 30)
    ns.State.Set({ libraryRev = 4 })
    L.NextRequest(GetTime(), ns.State.Get(), true, false)
    L.Back()
    assertEqual(ns.State.Get().openList, nil, "closed")
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    L.MarkAsked(GetTime(), req)
    L.Apply(NamedIndex(4, { "P2", "P1" }))
    assertEqual(ns.State.Get().openList, nil, "not re-opened behind the user's back")
end)

test("pages fetched ahead and a pending song id belong to the old revision", function()
    local ns, L = Fresh()
    local rows = {}
    for i = 1, 3 do rows[i] = { kind = P.ROW_PLAYLIST, name = "P" .. i, sub = "", count = 9, art = 5 } end
    ns.State.Set({ library = { rev = 3, total = 3, rows = rows } })
    L.Hover(0)
    WowStub.SetTime(101)
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false, true)
    assertEqual(req.hover, true, "a hover fetch")
    L.MarkAsked(GetTime(), req)
    L.Apply(TrackList(3, 0, 0, 5, TrackRows(1, 5)))
    L.Open(1)
    local got, calls = "unset", 0
    L.TrackID(1, 0, function(id) got, calls = id, calls + 1 end)
    ns.State.Set({ libraryRev = 4 })
    L.NextRequest(GetTime(), ns.State.Get(), true, false)
    assertEqual(calls, 1, "the song id request ends")
    assertEqual(got, nil, "with nothing")
    AskIndex(ns, L, { "P1", "P2" }, 4)
    L.Back()
    L.Open(0)
    assertEqual(ns.State.Get().openList.status, "loading", "the page fetched ahead was for the old index")
end)

test("a none answer is tried again shortly and gives up only after a while", function()
    local ns, L = WithOpenList(10, 30)
    L.SetLastVisible(9)
    local open = ns.State.Get().openList
    local function AskNone()
        local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
        assertEqual(req ~= nil, true, "a request is due")
        L.MarkAsked(GetTime(), req)
        assertEqual(L.Apply(TrackList(3, req.item, req.offset, 0, nil, P.LIST_NONE)), true, "applied")
    end
    AskNone()
    assertEqual(ns.State.Get().openList, open, "the view is kept")
    assertEqual(ns.State.Get().library ~= nil, true, "so is the index")
    assertEqual(L.NextRequest(GetTime(), ns.State.Get(), true, false), nil, "not at once")
    WowStub.SetTime(GetTime() + 1)
    AskNone()
    WowStub.SetTime(GetTime() + 3)
    AskNone()
    assertEqual(ns.State.Get().openList, open, "still kept after a few seconds")
    WowStub.SetTime(GetTime() + 6)
    AskNone()
    assertEqual(ns.State.Get().openList, nil, "given up")
    assertEqual(ns.State.Get().library, nil, "everything dropped")
end)

test("an answer that is not none ends the wait for the library", function()
    local ns, L = WithOpenList(10, 30)
    L.SetLastVisible(9)
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    L.MarkAsked(GetTime(), req)
    L.Apply(TrackList(3, req.item, req.offset, 0, nil, P.LIST_NONE))
    WowStub.SetTime(GetTime() + 5)
    Ask(ns, L, function(r) return TrackList(3, r.item, r.offset, 30, TrackRows(11, 20)) end)
    WowStub.SetTime(GetTime() + 5)
    req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    L.MarkAsked(GetTime(), req)
    L.Apply(TrackList(3, req.item, req.offset, 0, nil, P.LIST_NONE))
    assertEqual(ns.State.Get().openList ~= nil, true, "the clock started over")
end)

test("an answer for another revision drops everything instead of being used", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 3, IndexRows(1, 3)) end)
    L.MarkAsked(100, { kind = P.LIST_INDEX, rev = 3, item = P.NO_ROW_ART, offset = 3 })
    L.Apply(IndexList(2, 3, 6, IndexRows(4, 6)))
    assertEqual(ns.State.Get().library, nil, "dropped")
end)

test("Open takes the name and kind from the index and asks for the first page at once", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 3, IndexRows(1, 3)) end)
    assertEqual(L.Open(5), false, "no such row")
    assertEqual(L.Open(1), true)
    local open = ns.State.Get().openList
    assertEqual(open.item, 1, "item")
    assertEqual(open.name, "P2", "name")
    assertEqual(open.kind, P.ROW_PLAYLIST, "kind")
    local view = L.View(ns.State.Get())
    assertEqual(view.mode, "detail", "mode")
    assertEqual(view.name, "P2", "header name")
    assertEqual(view.loading, true, "loading row")
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    assertEqual(req.kind, P.LIST_TRACKS, "tracks")
    assertEqual(req.item, 1, "item")
    assertEqual(req.offset, 0, "offset")
end)

test("track pages append, the next one follows the scroll, and an empty list is asked once", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 3, IndexRows(1, 3)) end)
    L.Open(0)
    Ask(ns, L, function(r) return TrackList(3, r.item, r.offset, 12, TrackRows(1, 10)) end)
    local first = ns.State.Get().openList
    assertEqual(#first.rows, 10, "ten songs")
    assertEqual(first.status, "ok", "status")
    L.SetLastVisible(8)
    local req = Ask(ns, L, function(r) return TrackList(3, r.item, r.offset, 12, TrackRows(11, 12)) end)
    assertEqual(req.offset, 10, "second page")
    assertEqual(#ns.State.Get().openList.rows, 12, "all songs")
    assertEqual(ns.State.Get().openList ~= first, true, "a new table")
    assertEqual(L.View(ns.State.Get()).loading, false, "done")
    L.Back()
    L.Open(1)
    Ask(ns, L, function(r) return TrackList(3, r.item, r.offset, 0, {}) end)
    assertEqual(L.NextRequest(GetTime(), ns.State.Get(), true, false), nil, "an empty list is not asked again")
end)

test("opening the open list again keeps its rows; a failed one retries", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 3, IndexRows(1, 3)) end)
    L.Open(0)
    Ask(ns, L, function(r) return TrackList(3, r.item, r.offset, 3, TrackRows(1, 3)) end)
    local rows = ns.State.Get().openList.rows
    L.Open(0)
    assertEqual(ns.State.Get().openList.rows, rows, "rows kept")
    L.Back()
    L.Open(1)
    Ask(ns, L, function(r) return TrackList(3, r.item, r.offset, 0, nil, P.LIST_FAILED) end)
    assertEqual(L.View(ns.State.Get()).failed, true, "failed")
    assertEqual(L.NextRequest(GetTime(), ns.State.Get(), true, false), nil, "not on its own")
    L.Open(1)
    assertEqual(L.NextRequest(GetTime(), ns.State.Get(), true, false).item, 1, "asked again after Open")
end)

test("an answer for a list that is no longer open is ignored", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 3, IndexRows(1, 3)) end)
    L.Open(0)
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    L.MarkAsked(GetTime(), req)
    L.Back()
    assertEqual(L.Apply(TrackList(3, 0, 0, 3, TrackRows(1, 3))), false, "ignored")
    assertEqual(ns.State.Get().openList, nil, "still closed")
end)

test("View: none without a library, index with rows, and Reset forgets", function()
    local ns, L = Fresh(0)
    assertEqual(L.View(ns.State.Get()).mode, "none", "no source")
    ns.State.Set({ libraryRev = 3 })
    local view = L.View(ns.State.Get())
    assertEqual(view.mode, "index", "index")
    assertEqual(view.loading, true, "first page pending")
    Ask(ns, L, function(r) return IndexList(3, r.offset, 2, IndexRows(1, 2)) end)
    view = L.View(ns.State.Get())
    assertEqual(#view.rows, 2, "rows")
    assertEqual(view.total, 2, "total")
    assertEqual(view.loading, false, "all loaded")
    L.Reset()
    assertEqual(ns.State.Get().library, nil, "Reset empties State")
    assertEqual(L.NextRequest(GetTime(), ns.State.Get(), true, false).offset, 0, "and starts over")
end)

-- ---------------------------------------------------------------------------
-- Covers
-- ---------------------------------------------------------------------------

local function CoversList(rev, offset, total, rows, status)
    return { kind = P.LIST_COVERS, status = status or P.LIST_OK, rev = rev, item = 0, offset = offset,
        total = total, rows = rows or {} }
end

-- Puts `count` playlist rows into State as an index that is fully loaded
-- (`total` = count unless given), so no page request competes.
local function Loaded(ns, count, total)
    ns.State.Set({ library = { rev = 3, total = total or count, rows = IndexRows(1, count) } })
end

local function Next(ns, L, now)
    return L.NextRequest(now, ns.State.Get(), true, false)
end

test("covers are asked for once the index is loaded, from the first row", function()
    local ns, L = Fresh()
    Loaded(ns, 3)
    local req = Next(ns, L, 100)
    assertEqual(req.kind, P.LIST_COVERS, "kind")
    assertEqual(req.rev, 3, "revision")
    assertEqual(req.item, P.ROW_PLACES, "item")
    assertEqual(req.offset, 0, "offset")
end)

test("covers are asked for the rows up to a little past the last visible one", function()
    local ns, L = Fresh()
    Loaded(ns, 100)
    L.SetLastVisible(50)
    assertEqual(Next(ns, L, 100).offset, 26, "the 30 rows that end a little past row 50")
    L.SetLastVisible(100)
    assertEqual(Next(ns, L, 100).offset, 70, "clamped to the loaded rows")
end)

test("the first row without an answer starts the range, answered rows are skipped", function()
    local ns, L = Fresh()
    Loaded(ns, 20)
    L.SetLastVisible(20)
    local req = Ask(ns, L, function(r) return CoversList(3, r.offset, 0, { 4, 5, 6 }) end)
    assertEqual(req.offset, 0, "first ask")
    assertEqual(Next(ns, L, 102).offset, 3, "the next ask starts after the answered rows")
end)

test("covers are asked at most every 0.4 s while a row in view has no answer", function()
    local ns, L = Fresh()
    Loaded(ns, 3)
    L.MarkAsked(100, Next(ns, L, 100))
    assertEqual(Next(ns, L, 100.3), nil, "too soon")
    assertEqual(Next(ns, L, 100.4).kind, P.LIST_COVERS, "after 0.4 s")
end)

test("covers are asked at most once a second while only look-ahead rows lack an answer", function()
    local ns, L = Fresh()
    Loaded(ns, 40)
    L.SetViewRows(10)
    L.SetLastVisible(10)
    -- rows 1..10 are in view and answered; 11..16 are look-ahead
    L.MarkAsked(99, Next(ns, L, 99))
    assert(L.Apply(CoversList(3, 0, 0, { 5, 5, 5, 5, 5, 5, 5, 5, 5, 5 })))
    local req = Next(ns, L, 100)
    assertEqual(req.offset, 10, "the look-ahead rows")
    L.MarkAsked(100, req)
    assertEqual(Next(ns, L, 100.9), nil, "too soon")
    assertEqual(Next(ns, L, 101).kind, P.LIST_COVERS, "after a second")
end)

test("an answer that changed nothing is asked again no sooner than the interval", function()
    local ns, L = Fresh()
    Loaded(ns, 3)
    L.MarkAsked(100, Next(ns, L, 100))
    assert(L.Apply(CoversList(3, 0, 3, { 0, 0, 0 })))
    assertEqual(Next(ns, L, 100.1), nil, "not at once")
    assertEqual(Next(ns, L, 100.4).kind, P.LIST_COVERS, "after the floor")
end)

test("the first covers request goes out before the second index page", function()
    local ns, L = Fresh()
    local first = L.NextRequest(100, ns.State.Get(), true, false)
    L.MarkAsked(100, first)
    assert(L.Apply(IndexList(3, 0, 100, IndexRows(1, 40))))
    assertEqual(L.NextRequest(100, ns.State.Get(), true, false).kind, P.LIST_COVERS, "covers first")
end)

test("a non-zero number is final and a replaced rows table carries it", function()
    local ns, L = Fresh()
    Loaded(ns, 3)
    local before = ns.State.Get().library
    Ask(ns, L, function(r) return CoversList(3, r.offset, 0, { 7, 8, 9 }) end)
    local after = ns.State.Get().library
    assertEqual(after ~= before, true, "library replaced")
    assertEqual(after.rows ~= before.rows, true, "rows table replaced")
    assertEqual(after.rows[1].art, 7, "first")
    assertEqual(after.rows[3].art, 9, "third")
    assertEqual(before.rows[1].art, nil, "the old table is untouched")
    assertEqual(Next(ns, L, 200), nil, "every row answered: nothing more to ask")
end)

test("a 0 while rows are still being fetched is asked about again, 0 with nothing pending is final", function()
    local ns, L = Fresh()
    Loaded(ns, 3)
    Ask(ns, L, function(r) return CoversList(3, r.offset, 2, { 5, 0, 0 }) end)
    local rows = ns.State.Get().library.rows
    assertEqual(rows[1].art, 5, "answered")
    assertEqual(rows[2].art, nil, "still unanswered")
    assertEqual(Next(ns, L, 102).offset, 1, "asked again from the first unanswered row")
    L.MarkAsked(102, Next(ns, L, 102))
    assertEqual(L.Apply(CoversList(3, 1, 0, { 0, 6 })), true)
    rows = ns.State.Get().library.rows
    assertEqual(rows[2].art, 0, "final 0")
    assertEqual(rows[3].art, 6, "answered")
    assertEqual(Next(ns, L, 300), nil, "nothing left")
end)

test("an answer that changes nothing leaves the library table alone", function()
    local ns, L = Fresh()
    Loaded(ns, 3)
    local before = ns.State.Get().library
    Ask(ns, L, function(r) return CoversList(3, r.offset, 3, { 0, 0, 0 }) end)
    assertEqual(ns.State.Get().library, before, "same table")
end)

-- A covers answer in the form that places rows: item echoed, rows { file, cell }.
-- Rows in the shape the decoder gives them: { file = , cell = }, from { file, cell } pairs.
local function Decoded(places)
    local rows = {}
    for i, p in ipairs(places) do rows[i] = { file = p[1], cell = p[2] } end
    return rows
end

test("library: the spec's places rows have the shape the decoder gives", function()
    local list = P.DecodeList({ P.LIST_COVERS, P.LIST_OK, 3, 0, P.ROW_PLACES, 0, 0, 0, 0, 2, 7, 4, 0, 0 })
    local same = Decoded({ { 7, 4 }, { 0, 0 } })
    assertEqual(list.places, true)
    for i = 1, 2 do
        assertEqual(list.rows[i].file, same[i].file, "file of row " .. i)
        assertEqual(list.rows[i].cell, same[i].cell, "cell of row " .. i)
        assertEqual(list.rows[i][1], nil, "no positional fields")
    end
end)

local function PlacesList(rev, offset, total, places, status)
    return { kind = P.LIST_COVERS, status = status or P.LIST_OK, rev = rev, item = P.ROW_PLACES,
        offset = offset, total = total, rows = Decoded(places), places = true }
end

test("library: covers request asks by place (item ROW_PLACES)", function()
    local ns, L = Fresh()
    Loaded(ns, 3)
    local req = Next(ns, L, 100)
    assertEqual(req.kind, P.LIST_COVERS, "kind")
    assertEqual(req.item, P.ROW_PLACES, "item")
end)

test("library: index request says NO_ROW_ART", function()
    local ns, L = Fresh()
    local first = L.NextRequest(100, ns.State.Get(), true, false)
    assertEqual(first.kind, P.LIST_INDEX, "the first page")
    assertEqual(first.item, P.NO_ROW_ART, "item of the first page")
    L.MarkAsked(100, first)
    assert(L.Apply(IndexList(3, 0, 100, IndexRows(1, 40))))
    L.SetLastVisible(40)
    local cover = L.NextRequest(100, ns.State.Get(), true, false)
    L.MarkAsked(100, cover)
    assert(L.Apply(PlacesList(3, cover.offset, 0, { { 1, 0 } })))
    local more = L.NextRequest(105, ns.State.Get(), true, false)
    if more.kind ~= P.LIST_INDEX then
        L.MarkAsked(105, more)
        more = L.NextRequest(106, ns.State.Get(), true, false)
    end
    assertEqual(more.kind, P.LIST_INDEX, "a further page")
    assertEqual(more.item, P.NO_ROW_ART, "item of a further page")
end)

test("library: a places answer sets art and cell on the rows", function()
    local ns, L = Fresh()
    Loaded(ns, 3)
    local before = ns.State.Get().library
    Ask(ns, L, function(r) return PlacesList(3, r.offset, 0, { { 7, 0 }, { 7, 15 }, { 9, 255 } }) end)
    local rows = ns.State.Get().library.rows
    assertEqual(rows[1].art, 7, "file")
    assertEqual(rows[1].cell, 0, "cell 0")
    assertEqual(rows[2].cell, 15, "cell 15")
    assertEqual(rows[3].art, 9, "file of the whole picture")
    assertEqual(rows[3].cell, 255, "whole file")
    assertEqual(rows[1].name, "P1", "the rest of the row is kept")
    assertEqual(before.rows[1].art, nil, "the old table is untouched")
    assertEqual(Next(ns, L, 200), nil, "nothing more to ask")
end)

test("library: a places answer with file 0 and total above 0 leaves the row unknown", function()
    local ns, L = Fresh()
    Loaded(ns, 3)
    Ask(ns, L, function(r) return PlacesList(3, r.offset, 2, { { 5, 3 }, { 0, 0 }, { 0, 0 } }) end)
    local rows = ns.State.Get().library.rows
    assertEqual(rows[1].art, 5, "placed")
    assertEqual(rows[1].cell, 3, "its cell")
    assertEqual(rows[2].art, nil, "still unknown")
    assertEqual(rows[2].cell, nil, "no cell")
    assertEqual(Next(ns, L, 102).offset, 1, "asked again from the first unknown row")
end)

test("library: file 0 with total 0 settles the row as no picture", function()
    local ns, L = Fresh()
    Loaded(ns, 2)
    Ask(ns, L, function(r) return PlacesList(3, r.offset, 0, { { 0, 0 }, { 4, 2 } }) end)
    local rows = ns.State.Get().library.rows
    assertEqual(rows[1].art, 0, "no picture")
    assertEqual(rows[1].cell, nil, "no cell")
    assertEqual(rows[2].cell, 2, "the other is placed")
    assertEqual(Next(ns, L, 300), nil, "nothing left to ask")
end)

test("library: an old-form answer to a places request (item 0, one byte per row) is accepted and leaves cell nil",
    function()
    local ns, L = Fresh()
    Loaded(ns, 3)
    local req = Ask(ns, L, function(r)
        assertEqual(r.item, P.ROW_PLACES, "a places request was sent")
        return CoversList(3, r.offset, 0, { 4, 0, 6 })
    end)
    assertEqual(req.item, P.ROW_PLACES, "asked by place")
    local rows = ns.State.Get().library.rows
    assertEqual(rows[1].art, 4, "file")
    assertEqual(rows[1].cell, nil, "cell stays implied")
    assertEqual(rows[2].art, 0, "no picture")
    assertEqual(rows[3].art, 6, "file")
    assertEqual(rows[3].cell, nil, "cell stays implied")
end)

test("library: a stale places answer rebases", function()
    local ns, L = Fresh()
    Loaded(ns, 3)
    local req = Next(ns, L, 100)
    L.MarkAsked(100, req)
    assertEqual(L.Apply(PlacesList(4, 0, 0, { { 0, 0 }, { 0, 0 }, { 0, 0 } }, P.LIST_STALE)), true)
    assertEqual(ns.State.Get().libraryRev, 4, "the new revision is taken")
    assertEqual(ns.State.Get().library, nil, "the old index is dropped")
end)

test("liked songs never cause a covers ask, albums and recents do", function()
    local ns, L = Fresh()
    ns.State.Set({ library = { rev = 3, total = 1, rows = {
        { kind = P.ROW_LIKED, name = "Liked", sub = "", count = 5 } } } })
    assertEqual(Next(ns, L, 100), nil, "nothing to ask")
    ns.State.Set({ library = { rev = 3, total = 2, rows = {
        { kind = P.ROW_LIKED, name = "Liked", sub = "", count = 5 },
        { kind = P.ROW_ALBUM, name = "Album", sub = "A", count = 5 } } } })
    assertEqual(Next(ns, L, 100).offset, 1, "an album row is asked about")
    ns.State.Set({ library = { rev = 3, total = 3, rows = {
        { kind = P.ROW_LIKED, name = "Liked", sub = "", count = 5 },
        { kind = P.ROW_RECENT, name = "Recent", sub = "", count = 5 },
        { kind = P.ROW_ALBUM, name = "Album", sub = "A", count = 5 } } } })
    assertEqual(Next(ns, L, 100).offset, 1, "a recent row is asked about")
end)

test("a cover answer for a non-cover row is not stored", function()
    local ns, L = Fresh()
    ns.State.Set({ library = { rev = 3, total = 3, rows = {
        { kind = P.ROW_PLAYLIST, name = "P", sub = "", count = 5 },
        { kind = P.ROW_LIKED, name = "Liked", sub = "", count = 5 },
        { kind = P.ROW_PLAYLIST, name = "Q", sub = "", count = 5 } } } })
    Ask(ns, L, function(r) return CoversList(3, r.offset, 0, { 5, 9, 8 }) end)
    local rows = ns.State.Get().library.rows
    assertEqual(rows[1].art, 5, "playlist")
    assertEqual(rows[2].art, nil, "liked")
    assertEqual(rows[3].art, 8, "playlist")
end)

test("no covers are asked while a list is open, the tab is hidden, or the index failed", function()
    local ns, L = Fresh()
    Loaded(ns, 3)
    assertEqual(L.NextRequest(100, ns.State.Get(), false, false), nil, "tab hidden")
    assertEqual(L.NextRequest(100, ns.State.Get(), true, true), nil, "busy")
    L.Open(0)
    assertEqual(Next(ns, L, 100).kind, P.LIST_TRACKS, "the list's songs, not covers")
end)

test("covers and pages take turns when both are due", function()
    local ns, L = Fresh()
    Loaded(ns, 10, 100)
    L.SetLastVisible(10)
    local first = Next(ns, L, 100)
    assertEqual(first.kind, P.LIST_COVERS, "covers first")
    L.MarkAsked(100, first)
    assertEqual(Next(ns, L, 101).kind, P.LIST_INDEX, "only the page is due within two seconds")
    assertEqual(Next(ns, L, 102).kind, P.LIST_INDEX, "both due: the page follows covers")
    L.MarkAsked(102, Next(ns, L, 102))
    assertEqual(Next(ns, L, 104).kind, P.LIST_COVERS, "both due: covers follow the page")
    L.MarkAsked(104, Next(ns, L, 104))
    assertEqual(Next(ns, L, 106).kind, P.LIST_INDEX, "and the page again")
end)

test("a none or failed covers answer keeps the index and is tried again after a second", function()
    for _, status in ipairs({ P.LIST_NONE, P.LIST_FAILED, P.LIST_LOADING }) do
        local ns, L = Fresh()
        Loaded(ns, 3)
        local library = ns.State.Get().library
        L.MarkAsked(100, Next(ns, L, 100))
        assertEqual(L.Apply(CoversList(3, 0, 0, nil, status)), true, "applied")
        assertEqual(ns.State.Get().library, library, "index kept")
        assertEqual(L.View(ns.State.Get()).mode, "index", "still the index")
        assertEqual(Next(ns, L, 100.3), nil, "not before the interval")
        assertEqual(Next(ns, L, 100.4).kind, P.LIST_COVERS, "then again")
    end
end)

test("a stale covers answer drops everything and takes the new revision", function()
    local ns, L = Fresh()
    Loaded(ns, 3)
    L.MarkAsked(100, Next(ns, L, 100))
    assertEqual(L.Apply(CoversList(4, 0, 0, nil, P.LIST_STALE)), true, "applied")
    assertEqual(ns.State.Get().library, nil, "dropped")
    assertEqual(ns.State.Get().libraryRev, 4, "new revision")
    assertEqual(Next(ns, L, 100).kind, P.LIST_INDEX, "the index again")
end)

test("a covers answer for another revision drops everything instead of being used", function()
    local ns, L = Fresh()
    Loaded(ns, 3)
    L.MarkAsked(100, Next(ns, L, 100))
    assertEqual(L.Apply(CoversList(2, 0, 0, { 5, 5, 5 })), true)
    assertEqual(ns.State.Get().library, nil, "dropped")
end)

test("a covers answer that is not the one asked for is ignored", function()
    local ns, L = Fresh()
    Loaded(ns, 5)
    L.MarkAsked(100, Next(ns, L, 100))
    assertEqual(L.Apply(CoversList(3, 2, 0, { 5 })), false, "wrong offset")
    assertEqual(ns.State.Get().library.rows[3].art, nil, "nothing stored")
end)

test("a revision change and Reset forget the covers", function()
    local ns, L = Fresh()
    Loaded(ns, 3)
    Ask(ns, L, function(r) return CoversList(3, r.offset, 0, { 5, 6, 7 }) end)
    ns.State.Set({ libraryRev = 5 })
    local req = Next(ns, L, 200)
    assertEqual(ns.State.Get().library, nil, "covers went with the library")
    assertEqual(req.kind, P.LIST_INDEX, "index again")
    Loaded(ns, 3)
    ns.State.Set({ libraryRev = 3 })
    Loaded(ns, 3)
    Ask(ns, L, function(r) return CoversList(3, r.offset, 0, { 5, 6, 7 }) end)
    L.Reset()
    assertEqual(ns.State.Get().library, nil, "Reset forgets")
    assertEqual(Next(ns, L, 300).kind, P.LIST_INDEX, "and starts over from the index")
end)

-- ---------------------------------------------------------------------------
-- A page of 40 rows, covers in the index rows, preload
-- ---------------------------------------------------------------------------

test("a page of 40 rows applies and the next page starts after them", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r)
        local rows = IndexRows(1, 40)
        for _, row in ipairs(rows) do row.art = 2 end
        return IndexList(3, r.offset, 100, rows)
    end)
    assertEqual(#ns.State.Get().library.rows, 40, "forty rows")
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    assertEqual(req.offset, 40, "the next page follows the rows the answer carried")
end)

test("an index row's cover number above 0 is final; 0 or none leaves it unknown and asked about", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r)
        local rows = IndexRows(1, 3)
        rows[1].art = 7
        rows[2].art = 0
        return IndexList(3, r.offset, 3, rows)
    end)
    local rows = ns.State.Get().library.rows
    assertEqual(rows[1].art, 7, "stored")
    assertEqual(rows[2].art, nil, "0 is unknown")
    assertEqual(rows[3].art, nil, "absent is unknown")
    local req = Next(ns, L, GetTime())
    assertEqual(req.kind, P.LIST_COVERS, "a covers request")
    assertEqual(req.offset, 1, "from the first row without a cover")
end)

test("with every cover in the index rows no covers request is sent", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r)
        local rows = IndexRows(1, 3)
        for _, row in ipairs(rows) do row.art = 4 end
        return IndexList(3, r.offset, 3, rows)
    end)
    assertEqual(Next(ns, L, GetTime()), nil, "nothing to ask")
end)

local function Preload(ns, L, now, busy)
    return L.NextRequest(now, ns.State.Get(), false, busy or false, true)
end

test("preload asks index pages with the tab hidden, never tracks", function()
    local ns, L = Fresh()
    local req = Preload(ns, L, 100)
    assertEqual(req.kind, P.LIST_INDEX, "the index")
    assertEqual(req.offset, 0, "from the start")
    L.MarkAsked(100, req)
    assert(L.Apply(IndexList(3, 0, 100, IndexRows(1, 40))))
    L.SetLastVisible(0)
    req = Preload(ns, L, 100)
    assertEqual(req.kind, P.LIST_COVERS, "the covers of the first rows come first")
    L.MarkAsked(100, req)
    req = Preload(ns, L, 100)
    assertEqual(req.kind, P.LIST_INDEX, "more of the index although nothing is visible")
    assertEqual(req.offset, 40, "next page")
    assertEqual(Preload(ns, L, 100, true), nil, "busy")
    L.Open(0)
    assertEqual(Preload(ns, L, 100).kind, P.LIST_INDEX, "an open list does not turn it into a tracks request")
end)

test("preload stops when the index is complete and starts again on a revision change", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r)
        local rows = IndexRows(1, 3)
        for _, row in ipairs(rows) do row.art = 4 end
        return IndexList(3, r.offset, 3, rows)
    end)
    assertEqual(Preload(ns, L, 100), nil, "complete and every cover known: nothing more")
    ns.State.Set({ libraryRev = 4 })
    local req = Preload(ns, L, 100)
    assertEqual(req.kind, P.LIST_INDEX, "asked again")
    assertEqual(req.rev, 4, "with the new revision")
end)

test("preload is silent without a library revision, after a failure, and when not enabled", function()
    local ns, L = Fresh(0)
    assertEqual(Preload(ns, L, 100), nil, "libraryRev 0")
    ns.State.Set({ libraryRev = 3 })
    assertEqual(L.NextRequest(100, ns.State.Get(), false, false, false), nil, "setting off")
    Ask(ns, L, function(r) return IndexList(3, r.offset, 0, nil, P.LIST_FAILED) end)
    assertEqual(Preload(ns, L, 200), nil, "failed")
end)

test("preload waits out a loading answer for a moment", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 0, nil, P.LIST_LOADING) end)
    assertEqual(Preload(ns, L, GetTime() + 0.1), nil, "too soon")
    assertEqual(Preload(ns, L, GetTime() + 0.2).kind, P.LIST_INDEX, "then again")
end)

test("preload asks the covers of the first rows only, every 2 s, and stops when they are answered", function()
    local ns, L = Fresh()
    Loaded(ns, 100)
    L.SetViewRows(10)
    local req = Preload(ns, L, 100)
    assertEqual(req.kind, P.LIST_COVERS, "covers")
    assertEqual(req.offset, 0, "from the first row")
    L.MarkAsked(100, req)
    local answer = {}
    for i = 1, 30 do answer[i] = 5 end
    assert(L.Apply(CoversList(3, 0, 0, answer)))
    -- 10 view rows + 6 look-ahead = 16 rows, all answered (more were stored by the answer)
    assertEqual(Preload(ns, L, 200), nil, "answered: no idle traffic")
end)

test("preload covers wait 2 s between requests and stay within the first rows", function()
    local ns, L = Fresh()
    Loaded(ns, 100)
    L.SetViewRows(10)
    local req = Preload(ns, L, 100)
    L.MarkAsked(100, req)
    assert(L.Apply(CoversList(3, 0, 0, { 5, 5, 5, 5, 5 })))
    assertEqual(Preload(ns, L, 101.9), nil, "too soon")
    req = Preload(ns, L, 102)
    assertEqual(req.offset, 5, "after the answered rows")
    L.MarkAsked(102, req)
    assert(L.Apply(CoversList(3, 5, 0, { 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5 })))
    assertEqual(Preload(ns, L, 300), nil, "rows 1..16 are answered; row 17 on is not asked")
    assertEqual(ns.State.Get().library.rows[17].art, nil, "row 17 untouched")
end)

test("preload covers are given up after a few asks that bring nothing", function()
    local ns, L = Fresh()
    Loaded(ns, 5)
    local now, asks = 100, 0
    while true do
        local req = Preload(ns, L, now)
        if not req then break end
        asks = asks + 1
        assert(asks < 50, "endless")
        L.MarkAsked(now, req)
        assert(L.Apply(CoversList(3, 0, 0, nil, P.LIST_FAILED)))
        now = now + 2
    end
    assertEqual(asks, 10, "ten asks")
end)

test("without preload nothing is asked about covers while the tab is hidden", function()
    local ns, L = Fresh()
    Loaded(ns, 5)
    assertEqual(L.NextRequest(100, ns.State.Get(), false, false, false), nil)
end)

-- ---------------------------------------------------------------------------
-- Hovering: the list under the pointer is fetched ahead
-- ---------------------------------------------------------------------------

-- A fully loaded index of `count` playlists that all have their cover, so
-- neither a page nor a covers request is due.
local function Settled(ns, count)
    local rows = {}
    for i = 1, count do
        rows[i] = { kind = P.ROW_PLAYLIST, name = "P" .. i, sub = "", count = 9, art = 5 }
    end
    ns.State.Set({ library = { rev = 3, total = count, rows = rows } })
end

local function NextWith(ns, L, now, preload)
    return L.NextRequest(now, ns.State.Get(), true, false, preload)
end

test("the list under the pointer is fetched once the pointer has rested, with preload on", function()
    local ns, L = Fresh()
    Settled(ns, 4)
    assertEqual(NextWith(ns, L, 100, true), nil, "nothing hovered")
    L.Hover(2)
    assertEqual(NextWith(ns, L, 100.2, true), nil, "not rested yet")
    assertEqual(NextWith(ns, L, 100.4, false), nil, "preload off: never")
    local req = NextWith(ns, L, 100.4, true)
    assertEqual(req.kind, P.LIST_TRACKS, "a songs page")
    assertEqual(req.item, 2, "of the hovered row")
    assertEqual(req.offset, 0, "from the top")
    L.Hover(nil)
    assertEqual(NextWith(ns, L, 200, true), nil, "the pointer left")
end)

test("opening a list fetched ahead shows its songs at once, and it is not fetched twice", function()
    local ns, L = Fresh()
    Settled(ns, 4)
    L.Hover(1)
    WowStub.SetTime(101)
    local req = NextWith(ns, L, 101, true)
    L.MarkAsked(101, req)
    local songs = { { title = "A", artist = "X", duration = 1 }, { title = "B", artist = "Y", duration = 2 } }
    assertEqual(L.Apply(TrackList(3, 1, 0, 2, songs)), true, "kept")
    assertEqual(ns.State.Get().openList, nil, "nothing is opened by a hover")
    assertEqual(NextWith(ns, L, 102, true), nil, "not asked again")
    L.Open(1)
    local open = ns.State.Get().openList
    assertEqual(open.status, "ok", "ready")
    assertEqual(#open.rows, 2, "with its songs")
    assertEqual(open.total, 2, "and its total")
    assertEqual(L.View(ns.State.Get()).loading, false, "nothing more expected")
end)

test("a hovered list opened before its page arrives takes the page as its first", function()
    local ns, L = Fresh()
    Settled(ns, 4)
    L.Hover(1)
    local req = NextWith(ns, L, 101, true)
    L.MarkAsked(101, req)
    L.Open(1)
    assertEqual(L.Apply(TrackList(3, 1, 0, 1, { { title = "A", artist = "X", duration = 1 } })), true, "applied")
    assertEqual(#ns.State.Get().openList.rows, 1, "the open list has the page")
end)

test("a hover page that is loading is tried again shortly, a failed one is left alone", function()
    local ns, L = Fresh()
    Settled(ns, 4)
    L.Hover(1)
    WowStub.SetTime(101)
    L.MarkAsked(101, NextWith(ns, L, 101, true))
    L.Apply(TrackList(3, 1, 0, 0, nil, P.LIST_LOADING))
    assertEqual(NextWith(ns, L, 101.1, true), nil, "not at once")
    local again = NextWith(ns, L, 101.3, true)
    assertEqual(again and again.item, 1, "tried again")
    L.MarkAsked(101.3, again)
    L.Apply(TrackList(3, 1, 0, 0, nil, P.LIST_FAILED))
    assertEqual(NextWith(ns, L, 200, true), nil, "a failed hover is not repeated")
    L.Open(1)
    assertEqual(ns.State.Get().openList.status, "loading", "a click still tries for real")
end)

test("only the last eight hovered lists are kept, and a library change forgets them all", function()
    local ns, L = Fresh()
    Settled(ns, 12)
    for item = 0, 8 do
        L.Hover(item)
        local now = 110 + item
        WowStub.SetTime(now)
        L.MarkAsked(now, NextWith(ns, L, now, true))
        L.Apply(TrackList(3, item, 0, 1, { { title = "T" .. item, artist = "", duration = 1 } }))
    end
    L.Open(0)
    assertEqual(ns.State.Get().openList.status, "loading", "the oldest was dropped")
    L.Back()
    L.Open(8)
    assertEqual(ns.State.Get().openList.status, "ok", "the newest is kept")
    L.Reset()
    Settled(ns, 12)
    L.Open(8)
    assertEqual(ns.State.Get().openList.status, "loading", "forgotten with the library")
end)

-- ---------------------------------------------------------------------------
-- A song's id, for a request in a Listen Along session
-- ---------------------------------------------------------------------------

local TRACK = "4uLU6hMCjMI75M1A2tKUQC"

local function TrackIdList(rev, item, offset, status, id)
    return { kind = P.LIST_TRACK_ID, status = status or P.LIST_OK, rev = rev, item = item, offset = offset,
        total = id and 1 or 0, rows = id and { id } or {} }
end

-- A library with ten rows, no list open.
local function WithIndex(rev)
    local ns, L = Fresh(rev)
    Ask(ns, L, function(r) return IndexList(r.rev, r.offset, 10, IndexRows(1, 10)) end)
    return ns, L
end

test("TrackID asks for the id of one row and gives it to the callback once", function()
    local ns, L = WithIndex()
    local got, calls = "unset", 0
    L.TrackID(4, 7, function(id) got, calls = id, calls + 1 end)
    assertEqual(calls, 0, "not before the answer")
    local req = L.NextRequest(GetTime(), ns.State.Get(), false, false)
    assertEqual(req.kind, P.LIST_TRACK_ID, "kind")
    assertEqual(req.rev, 3, "revision")
    assertEqual(req.item, 4, "library row")
    assertEqual(req.offset, 7, "track index")
    L.MarkAsked(GetTime(), req)
    assertEqual(L.NextRequest(GetTime(), ns.State.Get(), false, true), nil, "busy: not asked twice")
    assertEqual(L.Apply(TrackIdList(3, 4, 7, P.LIST_OK, TRACK)), true)
    assertEqual(got, TRACK, "the id")
    assertEqual(calls, 1, "once")
    assertEqual(L.NextRequest(GetTime(), ns.State.Get(), false, false), nil, "nothing more is asked")
    assertEqual(select(1, L.Apply(TrackIdList(3, 4, 7, P.LIST_OK, TRACK))), false, "a repeat of the answer is ignored")
    assertEqual(calls, 1, "still once")
end)

test("a song id is asked ahead of pages, covers and hover fetches, even with the tab hidden", function()
    local ns, L = WithIndex()
    L.Hover(2)
    WowStub.SetTime(101)
    L.TrackID(1, 0, function() end)
    for _, tabVisible in ipairs({ true, false }) do
        local req = L.NextRequest(GetTime(), ns.State.Get(), tabVisible, false, true)
        assertEqual(req.kind, P.LIST_TRACK_ID, "tab visible = " .. tostring(tabVisible))
    end
    -- An open list that wants its next page waits too.
    L.Open(1)
    assertEqual(L.NextRequest(GetTime(), ns.State.Get(), true, false, true).kind, P.LIST_TRACK_ID)
end)

test("a song id that is still loading is asked again after a moment", function()
    local ns, L = WithIndex()
    local got, calls = "unset", 0
    L.TrackID(0, 2, function(id) got, calls = id, calls + 1 end)
    local req = L.NextRequest(GetTime(), ns.State.Get(), false, false)
    L.MarkAsked(GetTime(), req)
    assertEqual(L.Apply(TrackIdList(3, 0, 2, P.LIST_LOADING)), true)
    assertEqual(calls, 0, "no answer yet")
    assertEqual(L.NextRequest(GetTime(), ns.State.Get(), false, false), nil, "a short wait")
    WowStub.SetTime(100.2)
    req = L.NextRequest(GetTime(), ns.State.Get(), false, false)
    assertEqual(req.kind, P.LIST_TRACK_ID, "asked again")
    L.MarkAsked(GetTime(), req)
    L.Apply(TrackIdList(3, 0, 2, P.LIST_OK, TRACK))
    assertEqual(got, TRACK)
    assertEqual(calls, 1)
end)

test("a song id that failed, is not there, or answers with no row gives nil, once", function()
    for _, status in ipairs({ P.LIST_FAILED, P.LIST_NONE, P.LIST_OK }) do
        local ns, L = WithIndex()
        local got, calls = "unset", 0
        L.TrackID(0, 2, function(id) got, calls = id, calls + 1 end)
        local req = L.NextRequest(GetTime(), ns.State.Get(), false, false)
        L.MarkAsked(GetTime(), req)
        L.Apply(TrackIdList(3, 0, 2, status))
        assertEqual(got, nil, "nil for status " .. status)
        assertEqual(calls, 1, "once for status " .. status)
    end
end)

test("a stale song id answer drops the library, takes the new revision and gives nil", function()
    local ns, L = WithIndex()
    local got, calls = "unset", 0
    L.TrackID(0, 2, function(id) got, calls = id, calls + 1 end)
    L.MarkAsked(GetTime(), L.NextRequest(GetTime(), ns.State.Get(), false, false))
    L.Apply(TrackIdList(5, 0, 2, P.LIST_STALE))
    assertEqual(got, nil)
    assertEqual(calls, 1)
    assertEqual(ns.State.Get().libraryRev, 5, "the revision to ask with next")
    assertEqual(ns.State.Get().library, nil, "the rows were for the old revision")
end)

test("an answer for another revision, and a library that changes or resets, give nil", function()
    local ns, L = WithIndex()
    local calls, got = 0, "unset"
    L.TrackID(0, 2, function(id) got, calls = id, calls + 1 end)
    L.MarkAsked(GetTime(), L.NextRequest(GetTime(), ns.State.Get(), false, false))
    L.Apply(TrackIdList(2, 0, 2, P.LIST_OK, TRACK))
    assertEqual(got, nil, "another revision")
    assertEqual(calls, 1)

    local _
    _, L = WithIndex()
    calls = 0
    L.TrackID(0, 2, function(id) got, calls = id, calls + 1 end)
    L.Reset()
    assertEqual(calls, 1, "Reset cancels it")
    assertEqual(got, nil)
    L.Reset()
    assertEqual(calls, 1, "and only once")

    ns, L = WithIndex()
    calls = 0
    L.TrackID(0, 2, function() calls = calls + 1 end)
    ns.State.Set({ libraryRev = 4 })
    assertEqual(L.NextRequest(GetTime(), ns.State.Get(), false, false), nil, "the library moved on")
    assertEqual(calls, 1, "a changed revision cancels it")
end)

test("a song id nobody can ask for is answered nil at once; a second ask replaces the first", function()
    local _, L = Fresh()
    local got, calls = "unset", 0
    L.TrackID(0, 0, function(id) got, calls = id, calls + 1 end)
    assertEqual(calls, 1, "no library loaded")
    assertEqual(got, nil)
    local ns2, L2 = WithIndex()
    L = L2
    calls = 0
    L.TrackID(99, 0, function() calls = calls + 1 end)
    assertEqual(calls, 1, "no such row")
    L.TrackID(-1, 0, function() calls = calls + 1 end)
    L.TrackID(1, -1, function() calls = calls + 1 end)
    L.TrackID(1, 0, nil)
    assertEqual(calls, 3, "bad arguments, and no callback is ignored")
    local first, second = "unset", "unset"
    L.TrackID(1, 1, function(id) first = id end)
    L.TrackID(2, 2, function(id) second = id end)
    assertEqual(first, nil, "the older one is told nothing is coming")
    local req = L.NextRequest(GetTime(), ns2.State.Get(), false, false)
    assertEqual(req.item, 2, "the newer one is asked")
    L.MarkAsked(GetTime(), req)
    L.Apply(TrackIdList(3, 2, 2, P.LIST_OK, TRACK))
    assertEqual(second, TRACK)
end)

test("a song id that never arrives is given up after twenty seconds", function()
    local ns, L = WithIndex()
    local calls, got = 0, "unset"
    L.TrackID(0, 2, function(id) got, calls = id, calls + 1 end)
    WowStub.SetTime(121)
    local req = L.NextRequest(GetTime(), ns.State.Get(), false, false)
    assertEqual(calls, 1, "told nothing is coming")
    assertEqual(got, nil)
    assertEqual(req == nil or req.kind ~= P.LIST_TRACK_ID, true, "no longer asked")
end)

-- ---- Split view: the index stays alive while a list is open -------------------------

-- A fully loaded index of `n` rows with P2 open (`loaded` of `total` songs loaded).
local function SplitWithOpen(n, loaded, total, indexTotal, split)
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, indexTotal or n, IndexRows(1, n)) end)
    L.Open(1)
    L.SetLastVisible(1)
    Ask(ns, L, function(r) return TrackList(3, r.item, r.offset, total, TrackRows(1, loaded)) end)
    if split ~= false then L.SetSplit(true) end
    return ns, L
end

test("split off: an open list that wants nothing stops every other request", function()
    local ns, L = SplitWithOpen(3, 5, 5, 3, false)
    assertEqual(Next(ns, L, 100), nil, "nothing while a list is open")
end)

test("split on, list loaded: the due index page and the covers take turns", function()
    local ns, L = SplitWithOpen(10, 5, 5, 100)
    L.SetIndexLastVisible(10)
    local first = Next(ns, L, 100)
    assertEqual(first.kind, P.LIST_COVERS, "covers have the turn")
    L.MarkAsked(100, first)
    local page = Next(ns, L, 100)
    assertEqual(page.kind, P.LIST_INDEX, "then the index page")
    assertEqual(page.offset, 10, "after the loaded rows")
end)

test("split on: the index has its own last visible row, which Open and Back leave alone", function()
    local ns, L = SplitWithOpen(100, 5, 5, 100)
    L.SetIndexLastVisible(50)
    L.Back()
    L.Open(1)
    L.SetLastVisible(1)
    local tracks = Next(ns, L, 100)
    assertEqual(tracks.kind, P.LIST_TRACKS, "the reopened list first")
    L.MarkAsked(100, tracks)
    assert(L.Apply(TrackList(3, tracks.item, tracks.offset, 5, TrackRows(1, 5))))
    -- Covers are asked for the rows that end a little past index row 50.
    local cover = Next(ns, L, 100)
    assertEqual(cover.kind, P.LIST_COVERS)
    assertEqual(cover.offset, 26, "the window around index row 50")
end)

test("split on, list wanting rows: its tracks request comes first", function()
    local ns, L = SplitWithOpen(10, 5, 100, 100)
    L.SetLastVisible(5)
    local req = Next(ns, L, 100)
    assertEqual(req.kind, P.LIST_TRACKS, "tracks first")
    assertEqual(req.offset, 5, "at the loaded end")
end)

test("split on: a failed open list does not hold up the index", function()
    local ns, L = SplitWithOpen(10, 5, 100, 100)
    L.SetLastVisible(5)
    local req = Next(ns, L, 100)
    L.MarkAsked(100, req)
    assert(L.Apply(TrackList(3, req.item, req.offset, 100, nil, P.LIST_FAILED)))
    L.SetIndexLastVisible(10)
    local cover = Next(ns, L, 100)
    L.MarkAsked(100, cover)
    assertEqual(Next(ns, L, 100).kind, P.LIST_INDEX, "the index goes on")
end)

test("split on: the pointer's list is still fetched ahead while a list is open", function()
    local ns, L = SplitWithOpen(3, 5, 5)
    L.SetIndexLastVisible(3)
    -- Cover requests are due first; answer them all.
    local req = Next(ns, L, 100)
    assertEqual(req.kind, P.LIST_COVERS)
    L.MarkAsked(100, req)
    assert(L.Apply(CoversList(3, 0, 3, { 1, 2, 3 })))
    L.Hover(2)
    WowStub.AdvanceTime(1)
    -- The open list's song pictures are due first; answer them (none for good).
    local songs = L.NextRequest(GetTime(), ns.State.Get(), true, false, true)
    assertEqual(songs.kind, P.LIST_SONG_COVERS, "the open list's pictures come first")
    L.MarkAsked(GetTime(), songs)
    local none = {}
    for i = 1, 5 do none[i] = { file = 0, cell = 0 } end
    assert(L.Apply({ kind = P.LIST_SONG_COVERS, status = P.LIST_OK, rev = 3, item = songs.item,
        offset = songs.offset, total = 0, rows = none }))
    local hover = L.NextRequest(GetTime(), ns.State.Get(), true, false, true)
    assertEqual(hover.kind, P.LIST_TRACKS)
    assertEqual(hover.item, 2)
    assertEqual(hover.hover, true)
end)

test("split on: the open list is not fetched again for the pointer resting on its own row", function()
    local ns, L = SplitWithOpen(3, 5, 5)
    L.SetIndexLastVisible(3)
    local req = Next(ns, L, 100)
    L.MarkAsked(100, req)
    assert(L.Apply(CoversList(3, 0, 3, { 1, 2, 3 })))
    L.Hover(ns.State.Get().openList.item)
    WowStub.AdvanceTime(1)
    local songs = L.NextRequest(GetTime(), ns.State.Get(), true, false, true)
    assertEqual(songs.kind, P.LIST_SONG_COVERS, "only the open list's own pictures")
    L.MarkAsked(GetTime(), songs)
    local none = {}
    for i = 1, 5 do none[i] = { file = 0, cell = 0 } end
    assert(L.Apply({ kind = P.LIST_SONG_COVERS, status = P.LIST_OK, rev = 3, item = songs.item,
        offset = songs.offset, total = 0, rows = none }))
    assertEqual(L.NextRequest(GetTime(), ns.State.Get(), true, false, true), nil)
end)

test("WantIndexThrough: index pages are due until that many rows are loaded, wherever the pane looks", function()
    local ns, L = SplitWithOpen(100, 5, 5, 300)
    L.SetIndexLastVisible(3)
    local cover = Next(ns, L, 100)
    if cover and cover.kind == P.LIST_COVERS then L.MarkAsked(100, cover) end
    local req = Next(ns, L, 100)
    assertEqual(req == nil or req.kind ~= P.LIST_INDEX, true, "not asked while the last visible row is 3")
    L.WantIndexThrough(150)
    req = Next(ns, L, 100)
    assertEqual(req.kind, P.LIST_INDEX, "asked for the wanted row")
    assertEqual(req.offset, 100, "after the loaded rows")
    L.WantIndexThrough(nil)
    req = Next(ns, L, 100)
    assertEqual(req == nil or req.kind ~= P.LIST_INDEX, true, "cleared: not asked")
end)

test("WantIndexThrough: stops once enough rows are loaded, and with the split off too", function()
    local ns, L = SplitWithOpen(100, 5, 5, 300, false)
    L.Back()
    L.SetLastVisible(1)
    L.WantIndexThrough(80)
    local req = Next(ns, L, 100)
    assertEqual(req == nil or req.kind ~= P.LIST_INDEX, true, "80 rows are loaded already")
    L.WantIndexThrough(200)
    req = Next(ns, L, 100)
    if req.kind == P.LIST_COVERS then -- covers and the index page take turns
        L.MarkAsked(100, req)
        req = Next(ns, L, 100)
    end
    assertEqual(req.kind, P.LIST_INDEX, "asked, split off, index shown")
    L.WantIndexThrough(0)
    req = Next(ns, L, 100)
    assertEqual(req == nil or req.kind ~= P.LIST_INDEX, true, "0 clears it")
end)

test("WantIndexThrough is cleared by Reset", function()
    local ns, L = SplitWithOpen(100, 5, 5, 300)
    L.SetIndexLastVisible(3)
    L.WantIndexThrough(200)
    L.Reset()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 300, IndexRows(1, 100)) end)
    local req = Next(ns, L, 100)
    assertEqual(req == nil or req.kind ~= P.LIST_INDEX, true, "forgotten")
end)

test("IndexView gives the index whatever is open", function()
    local ns, L = SplitWithOpen(3, 5, 5)
    local v = L.IndexView(ns.State.Get())
    assertEqual(#v.rows, 3, "index rows")
    assertEqual(v.total, 3)
    assertEqual(v.loading, false)
    assertEqual(v.failed, false)
    assertEqual(L.View(ns.State.Get()).mode, "detail", "View is unchanged")
    ns.State.Set({ libraryRev = 0 })
    assertEqual(#L.IndexView(ns.State.Get()).rows, 0, "no library")
end)

test("Restore puts a held list back as the very table, and only for the same library", function()
    local ns, L = SplitWithOpen(3, 5, 5)
    local held = ns.State.Get().openList
    L.Back()
    assertEqual(ns.State.Get().openList, nil, "closed")
    assertEqual(L.Restore(held, 3), true, "restored")
    assertEqual(ns.State.Get().openList, held, "the same table")
    L.Back()
    assertEqual(L.Restore(held, 2), false, "another revision")
    assertEqual(ns.State.Get().openList, nil, "nothing changed")
    assertEqual(L.Restore({ item = 9, name = "P2", kind = held.kind, sub = "", rows = {}, total = 0 }, 3), false,
        "missing row")
    assertEqual(L.Restore({ item = 1, name = "Renamed", kind = held.kind, sub = "", rows = {}, total = 0 }, 3),
        false, "name changed")
    assertEqual(L.Restore({ item = 1, name = "P2", kind = P.ROW_ALBUM, sub = "", rows = {}, total = 0 }, 3),
        false, "kind changed")
    assertEqual(L.Restore({ item = 1, name = "P2", kind = held.kind, sub = "x", rows = {}, total = 0 }, 3),
        false, "sub changed")
    assertEqual(ns.State.Get().openList, nil, "still nothing")
end)

test("a restored, partly loaded list continues at its row count", function()
    local ns, L = SplitWithOpen(3, 5, 100)
    local held = ns.State.Get().openList
    L.Back()
    assertEqual(L.Restore(held, 3), true)
    L.SetLastVisible(5)
    local req = Next(ns, L, 100)
    assertEqual(req.kind, P.LIST_TRACKS)
    assertEqual(req.item, 1)
    assertEqual(req.offset, 5, "after the rows it already has")
end)

test("a failed index page is announced once as libraryFailed; going back and Reset clear it", function()
    local ns, L = Fresh()
    local seen = 0
    ns.State.Subscribe("libraryFailed", function() seen = seen + 1 end)
    Ask(ns, L, function(r) return IndexList(3, r.offset, 0, nil, P.LIST_LOADING) end)
    assertEqual(ns.State.Get().libraryFailed, nil, "loading is not failed")
    assertEqual(seen, 0, "no notification for loading")
    WowStub.AdvanceTime(1)
    Ask(ns, L, function(r) return IndexList(3, r.offset, 0, nil, P.LIST_FAILED) end)
    assertEqual(ns.State.Get().libraryFailed, true, "failed")
    assertEqual(seen, 1, "one notification")
    L.Back()
    assertEqual(ns.State.Get().libraryFailed, nil, "a retry clears it")
    assertEqual(seen, 2, "and says so")
    L.Back()
    assertEqual(seen, 2, "nothing changed, nothing said")
    WowStub.AdvanceTime(1)
    Ask(ns, L, function(r) return IndexList(3, r.offset, 0, nil, P.LIST_FAILED) end)
    assertEqual(seen, 3)
    L.Reset()
    assertEqual(ns.State.Get().libraryFailed, nil, "Reset clears it")
    assertEqual(seen, 4)
end)

test("a revision change clears libraryFailed together with the index", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 25, IndexRows(1, 10)) end)
    L.MarkAsked(GetTime(), { kind = P.LIST_INDEX, rev = 3, item = P.NO_ROW_ART, offset = 10 })
    assert(L.Apply(IndexList(3, 10, 25, nil, P.LIST_FAILED)))
    assertEqual(ns.State.Get().libraryFailed, true, "failed")
    local atNotice
    ns.State.Subscribe("libraryFailed", function(_, state)
        atNotice = { failed = state.libraryFailed, library = state.library }
    end)
    ns.State.Set({ libraryRev = 4 })
    L.NextRequest(GetTime(), ns.State.Get(), true, false)
    assertEqual(ns.State.Get().libraryFailed, nil, "cleared")
    assertEqual(atNotice.failed, nil, "listeners saw it cleared")
    assertEqual(atNotice.library, nil, "with the old index already gone")
end)

-- ---- Album pictures of the songs of an opened list ----------------------------------

local function SongList(rev, item, offset, total, files, status)
    return { kind = P.LIST_SONG_COVERS, status = status or P.LIST_OK, rev = rev, item = item,
        offset = offset, total = total, rows = files or {} }
end

-- `count` answered rows, every one with a picture: file 2, cell i - 1.
local function Pics(count)
    local files = {}
    for i = 1, count do files[i] = { file = 2, cell = (i - 1) % 16 } end
    return files
end

-- An index of three rows of `rowKind` with row 2 (item 1) open and `loaded` of `total` songs loaded.
local function OpenOf(rowKind, loaded, total)
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 3, IndexRows(1, 3, rowKind)) end)
    L.Open(1)
    Ask(ns, L, function(r) return TrackList(3, r.item, r.offset, total, TrackRows(1, loaded)) end)
    return ns, L
end

local function NextOf(ns, L)
    return L.NextRequest(GetTime(), ns.State.Get(), true, false)
end

-- Time passes beyond the rest time; the request that is due, asked and answered.
local function SongAsk(ns, L, answer, wait)
    WowStub.SetTime(GetTime() + (wait or 0.5))
    local req = NextOf(ns, L)
    assertEqual(req and req.kind, P.LIST_SONG_COVERS, "a song covers request is due")
    L.MarkAsked(GetTime(), req)
    if answer then assert(L.Apply(answer(req))) end
    return req
end

-- Loads the rest of an opened list, a page at a time, from where it stands.
local function LoadAll(ns, L, total)
    while #ns.State.Get().openList.rows < total do
        L.SetLastVisible(#ns.State.Get().openList.rows)
        Ask(ns, L, function(r)
            return TrackList(3, r.item, r.offset, total, TrackRows(r.offset + 1, math.min(total, r.offset + 40)))
        end)
    end
end

test("song pictures are asked once the view has rested, for the rows around it", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 100, 100)
    L.SetLastVisible(8)
    assertEqual(NextOf(ns, L), nil, "nothing before the view has rested")
    WowStub.SetTime(100.1)
    assertEqual(NextOf(ns, L), nil, "still resting")
    WowStub.SetTime(100.5)
    local req = NextOf(ns, L)
    assertEqual(req.kind, P.LIST_SONG_COVERS, "kind")
    assertEqual(req.rev, 3, "revision")
    assertEqual(req.item, 1, "the opened list")
    assertEqual(req.offset, 0, "the first song without a picture")
end)

test("Liked Songs and playlists ask, an album never does", function()
    local ns, L = OpenOf(P.ROW_LIKED, 20, 20)
    L.SetLastVisible(5)
    WowStub.SetTime(101)
    assertEqual(NextOf(ns, L).kind, P.LIST_SONG_COVERS, "liked songs")
    ns, L = OpenOf(P.ROW_ALBUM, 20, 20)
    L.SetLastVisible(5)
    WowStub.SetTime(101)
    assertEqual(NextOf(ns, L), nil, "an album")
end)

test("the next page of tracks goes before the song pictures", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 50, 100)
    L.SetLastVisible(40)
    WowStub.SetTime(101)
    local req = NextOf(ns, L)
    assertEqual(req.kind, P.LIST_TRACKS, "tracks")
    assertEqual(req.offset, 50, "after the loaded rows")
end)

-- A page of tracks is due (100 of 300 loaded, the view ends at `last`), 10 rows fit on screen.
local function PageDue(last)
    local ns, L = OpenOf(P.ROW_PLAYLIST, 100, 300)
    L.SetViewRows(10)
    L.SetLastVisible(last)
    WowStub.SetTime(GetTime() + 1)
    return ns, L
end

test("a song pictures request for rows in view goes before a page that is not urgent", function()
    local ns, L = PageDue(70)
    local req = NextOf(ns, L)
    assertEqual(req.kind, P.LIST_SONG_COVERS, "the pictures first")
    assertEqual(req.offset, 60, "from the first row without one")
end)

test("after a song pictures request the due page goes next", function()
    local ns, L = PageDue(70)
    L.MarkAsked(GetTime(), NextOf(ns, L))
    WowStub.SetTime(GetTime() + 1)
    local req = NextOf(ns, L)
    assertEqual(req.kind, P.LIST_TRACKS, "the page")
    assertEqual(req.offset, 100, "after the loaded rows")
end)

test("a due page goes first when the first missing picture is ahead of the view", function()
    local ns, L = PageDue(70)
    L.MarkAsked(GetTime(), { kind = P.LIST_SONG_COVERS, rev = 3, item = 1, offset = 60 })
    assert(L.Apply(SongList(3, 1, 60, 300, Pics(10))))
    L.MarkAsked(GetTime(), { kind = P.LIST_TRACKS, rev = 3, item = 1, offset = 100 })
    WowStub.SetTime(GetTime() + 1)
    assertEqual(ns.State.Get().openList.rows[70].art, 2, "the rows in view have pictures")
    local req = NextOf(ns, L)
    assertEqual(req.kind, P.LIST_TRACKS, "the page")
end)

test("a due page goes first when less than a screen of rows is loaded past the view", function()
    local ns, L = PageDue(95)
    local req = NextOf(ns, L)
    assertEqual(req.kind, P.LIST_TRACKS, "the page")
    assertEqual(req.offset, 100, "after the loaded rows")
end)

test("with the index split on screen the open list's song pictures come before the index", function()
    local ns, L = SplitWithOpen(10, 5, 5, 100)
    L.SetIndexLastVisible(10)
    L.SetLastVisible(3)
    WowStub.SetTime(101)
    assertEqual(NextOf(ns, L).kind, P.LIST_SONG_COVERS, "the list first")
end)

test("an answer puts the pictures in new rows, marks the list and leaves the old rows alone", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    local before = ns.State.Get().openList
    SongAsk(ns, L, function(r) return SongList(3, r.item, r.offset, 0, Pics(3)) end)
    local open = ns.State.Get().openList
    assertEqual(open.songArt, true, "marked")
    assertEqual(open.rows ~= before.rows, true, "a new rows table")
    assertEqual(before.rows[1].art, nil, "the old rows are untouched")
    assertEqual(open.rows[1].art, 2, "file")
    assertEqual(open.rows[3].cell, 2, "cell")
    assertEqual(open.rows[4].art, nil, "no answer yet")
    assertEqual(open.rows[1].title, "T1", "the rest of the row is kept")
    assertEqual(#open.rows, 40, "no row gained or lost")
    assertEqual(L.View(ns.State.Get()).songArt, true, "the view says so")
    assertEqual(open.total, 40, "total")
end)

test("a list without pictures says songArt false", function()
    local ns = OpenOf(P.ROW_PLAYLIST, 10, 10)
    assertEqual(ns.Link.Library.View(ns.State.Get()).songArt, false, "no pictures")
end)

test("a final no picture marks the row and it is not asked again", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 5, 5)
    L.SetLastVisible(3)
    SongAsk(ns, L, function(r) return SongList(3, r.item, r.offset, 0, { { file = 0, cell = 0 }, { file = 0, cell = 0 },
        { file = 0, cell = 0 }, { file = 0, cell = 0 }, { file = 0, cell = 0 } }) end)
    local open = ns.State.Get().openList
    assertEqual(open.rows[1].art, 0, "no picture for good")
    assertEqual(open.songArt, nil, "nothing to draw")
    WowStub.SetTime(GetTime() + 5)
    assertEqual(NextOf(ns, L), nil, "never asked again")
end)

test("an answer for an older revision, another list, a closed list or an unloaded row changes nothing", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    local held = ns.State.Get().openList
    -- older revision (the library has moved on to 4)
    local req = SongAsk(ns, L)
    ns.State.Set({ libraryRev = 4 })
    assertEqual(L.Apply(SongList(3, req.item, req.offset, 0, Pics(3))), true, "used up")
    assertEqual(ns.State.Get().openList, held, "older revision")
    -- another list
    ns.State.Set({ libraryRev = 3 })
    req = SongAsk(ns, L)
    assertEqual(L.Apply(SongList(3, req.item, req.offset, 0, Pics(3))), true)
    assertEqual(ns.State.Get().openList.rows[1].art, 2, "control: its own list is folded")
    -- an answer that starts past the loaded rows
    ns, L = OpenOf(P.ROW_PLAYLIST, 40, 100)
    held = ns.State.Get().openList
    L.MarkAsked(GetTime(), { kind = P.LIST_SONG_COVERS, rev = 3, item = 1, offset = 45 })
    assertEqual(L.Apply(SongList(3, 1, 45, 0, Pics(3))), true, "used up")
    assertEqual(ns.State.Get().openList, held, "rows not loaded")
    -- an answer for another item than the open one
    L.MarkAsked(GetTime(), { kind = P.LIST_SONG_COVERS, rev = 3, item = 2, offset = 0 })
    assertEqual(L.Apply(SongList(3, 2, 0, 0, Pics(3))), true, "used up")
    assertEqual(ns.State.Get().openList, held, "another list")
end)

test("an answer arriving after Back or after the list changed never touches the rows", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    local req = SongAsk(ns, L)
    L.Back()
    assertEqual(L.Apply(SongList(3, req.item, req.offset, 0, Pics(3))), true, "used up without an error")
    assertEqual(ns.State.Get().openList, nil, "nothing open")
    -- another list opened meanwhile: the answer names list 1, the open one is list 2
    L.Open(2)
    local other = ns.State.Get().openList
    L.MarkAsked(GetTime(), req)
    assertEqual(L.Apply(SongList(3, req.item, req.offset, 0, Pics(3))), true)
    assertEqual(ns.State.Get().openList, other, "another list is not painted")
end)

test("a stale answer rebases and takes the new revision", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    local req = SongAsk(ns, L)
    assertEqual(L.Apply(SongList(4, req.item, req.offset, 0, nil, P.LIST_STALE)), true)
    assertEqual(ns.State.Get().libraryRev, 4, "the revision to ask with next")
    assertEqual(ns.State.Get().openList.rows[1].art, nil, "no picture")
    local again = NextOf(ns, L)
    assertEqual(again.kind, P.LIST_INDEX, "the index is asked for again")
end)

test("an answer with another status changes nothing and is not a failure", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    for _, status in ipairs({ P.LIST_LOADING, P.LIST_FAILED, P.LIST_NONE }) do
        local held = ns.State.Get().openList
        local req = SongAsk(ns, L, nil, 4.1)
        assertEqual(L.Apply(SongList(3, req.item, req.offset, 0, nil, status)), true, "status " .. status)
        assertEqual(ns.State.Get().openList, held, "unchanged")
        assertEqual(ns.State.Get().openList.status, "ok", "not failed")
    end
    assertEqual(ns.State.Get().libraryFailed, nil, "the index is not failed")
end)

-- Asks as soon as the tracker allows, answers with `status`; returns the seconds
-- after the first ask at which each ask was made, over `seconds`.
local function AskTimes(ns, L, status, seconds)
    local times, start = {}, nil
    for _ = 1, math.floor(seconds / 0.05) do
        WowStub.SetTime(GetTime() + 0.05)
        local req = NextOf(ns, L)
        if req and req.kind == P.LIST_SONG_COVERS then
            start = start or GetTime()
            times[#times + 1] = GetTime() - start
            L.MarkAsked(GetTime(), req)
            assert(L.Apply(SongList(3, req.item, req.offset, 0, nil, status)))
        end
    end
    return times
end

test("a companion that keeps answering loading is asked at a growing spacing, at most every 4 seconds", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    local times = AskTimes(ns, L, P.LIST_LOADING, 38)
    -- spacings 0.5, 1, 2, 4, 4, ...
    local want = { 0, 0.5, 1.5, 3.5, 7.5, 11.5, 15.5, 19.5, 23.5, 27.5, 31.5, 35.5 }
    assertEqual(#times, #want, "number of asks")
    for i, w in ipairs(want) do
        assertEqual(math.abs(times[i] - w) < 0.06, true, "ask " .. i .. " at " .. times[i])
    end
end)

test("a companion that answers failed or none stops being asked until the view changes", function()
    for _, status in ipairs({ P.LIST_FAILED, P.LIST_NONE }) do
        local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
        L.SetLastVisible(8)
        local times = AskTimes(ns, L, status, 60)
        assertEqual(#times, ns.Link.SongCovers.MAX_UNANSWERED, "asks for status " .. status)
        assertEqual(NextOf(ns, L), nil, "stopped")
        L.SetLastVisible(20)
        WowStub.SetTime(GetTime() + 1)
        assertEqual(NextOf(ns, L).kind, P.LIST_SONG_COVERS, "a new view asks again")
    end
end)

test("a companion that never answers is asked MAX_UNANSWERED times, and the rest of the link goes on", function()
    local ns, L = SplitWithOpen(10, 5, 5, 100)
    L.SetIndexLastVisible(10)
    L.SetLastVisible(3)
    local max = ns.Link.SongCovers.MAX_UNANSWERED
    for _ = 1, max do
        SongAsk(ns, L)
        -- the index has the next slot and uses it
        WowStub.SetTime(GetTime() + 0.5)
        local other = NextOf(ns, L)
        assertEqual(other ~= nil and other.kind ~= P.LIST_SONG_COVERS, true, "the index goes in between")
        L.MarkAsked(GetTime(), other)
    end
    WowStub.SetTime(GetTime() + 10)
    local req = NextOf(ns, L)
    assertEqual(req ~= nil and req.kind ~= P.LIST_SONG_COVERS, true, "the index covers and pages keep flowing")
end)

test("a companion that never answers does not hold back the next page of tracks", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 50, 100)
    L.SetLastVisible(8)
    for _ = 1, ns.Link.SongCovers.MAX_UNANSWERED do SongAsk(ns, L) end
    L.SetLastVisible(20)
    WowStub.SetTime(GetTime() + 10)
    local req = NextOf(ns, L)
    assertEqual(req.kind, P.LIST_TRACKS, "the page")
    assertEqual(req.offset, 50, "after the loaded rows")
end)

test("a companion that never answers leaves a plain open list alone after MAX_UNANSWERED asks", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    for _ = 1, ns.Link.SongCovers.MAX_UNANSWERED do SongAsk(ns, L) end
    WowStub.SetTime(GetTime() + 30)
    assertEqual(NextOf(ns, L), nil, "no more asks")
    L.SetLastVisible(20)
    WowStub.SetTime(GetTime() + 1)
    assertEqual(NextOf(ns, L).kind, P.LIST_SONG_COVERS, "a new view starts again")
end)

test("a companion that answers 'still being fetched' keeps being asked, at a growing spacing", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    for _ = 1, ns.Link.SongCovers.MAX_UNANSWERED * 2 do
        SongAsk(ns, L, function(r)
            return SongList(3, r.item, r.offset, 3, { { file = 0, cell = 0 }, { file = 0, cell = 0 } })
        end, 4.1)
    end
    -- The spacing has backed off: right after an ask nothing is due.
    assertEqual(NextOf(ns, L), nil, "spaced")
    assertEqual(ns.State.Get().openList.rows[1].art, nil, "still open")
end)

test("an answer dropped as not the one asked still counts as an answer", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    for _ = 1, ns.Link.SongCovers.MAX_UNANSWERED + 2 do
        local req = SongAsk(ns, L)
        local ok = L.Apply(SongList(3, req.item, req.offset + 7, 0, Pics(2)))
        assertEqual(ok, false, "not the one asked")
    end
end)

test("the unanswered count starts again after an answer that changes rows", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    for _ = 1, ns.Link.SongCovers.MAX_UNANSWERED - 1 do SongAsk(ns, L) end
    SongAsk(ns, L, function(r) return SongList(3, r.item, r.offset, 0, Pics(2)) end)
    for _ = 1, ns.Link.SongCovers.MAX_UNANSWERED - 1 do SongAsk(ns, L) end
end)

test("a list reopened after Back gets its pictures back and asks for none of them", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    SongAsk(ns, L, function(r) return SongList(3, r.item, r.offset, 0, Pics(40)) end)
    L.Back()
    L.Open(1)
    LoadAll(ns, L, 40)
    local open = ns.State.Get().openList
    assertEqual(open.rows[1].art, 2, "recalled")
    assertEqual(open.rows[20].cell, 3, "with its cell")
    assertEqual(open.songArt, true, "marked again")
    L.SetLastVisible(8)
    WowStub.SetTime(GetTime() + 1)
    assertEqual(NextOf(ns, L), nil, "nothing to ask")
end)

test("an answer that arrives after Back is kept for the list it belongs to", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    local req = SongAsk(ns, L)
    L.Back()
    assert(L.Apply(SongList(3, req.item, req.offset, 0, Pics(20))))
    L.Open(1)
    LoadAll(ns, L, 40)
    assertEqual(ns.State.Get().openList.rows[5].art, 2, "recalled")
end)

test("Liked Songs loading page by page keeps its memo", function()
    local ns, L = OpenOf(P.ROW_LIKED, 50, 100)
    L.SetLastVisible(8)
    SongAsk(ns, L, function(r) return SongList(3, r.item, r.offset, 0, Pics(20)) end)
    LoadAll(ns, L, 100)
    assertEqual(ns.State.Get().openList.rows[1].art, 2, "kept while pages came")
    assertEqual(ns.State.Get().openList.rows[60].art, nil, "later rows have none yet")
    L.Back()
    L.Open(1)
    Ask(ns, L, function(r) return TrackList(3, r.item, r.offset, 100, TrackRows(1, 40)) end)
    assertEqual(ns.State.Get().openList.rows[1].art, 2, "recalled from the first page")
    assertEqual(ns.State.Get().openList.rows[20].art, 2, "to the last remembered row")
    assertEqual(ns.State.Get().openList.rows[21].art, nil, "and no further")
end)

test("pages appended keep the pictures the earlier rows already have", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 50, 100)
    L.SetLastVisible(8)
    SongAsk(ns, L, function(r) return SongList(3, r.item, r.offset, 0, Pics(5)) end)
    L.SetLastVisible(40)
    Ask(ns, L, function(r) return TrackList(3, r.item, r.offset, 100, TrackRows(51, 90)) end)
    local open = ns.State.Get().openList
    assertEqual(#open.rows, 90, "appended")
    assertEqual(open.rows[2].art, 2, "kept")
    assertEqual(open.songArt, true, "still marked")
end)

test("a revision change forgets the pictures for good", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    SongAsk(ns, L, function(r) return SongList(3, r.item, r.offset, 0, Pics(20)) end)
    L.Back()
    ns.State.Set({ libraryRev = 4 })
    NextOf(ns, L)
    AskIndex(ns, L, { "P1", "P2", "P3" }, 4)
    L.Open(1)
    Ask(ns, L, function(r) return TrackList(4, r.item, r.offset, 40, TrackRows(1, 40)) end)
    assertEqual(ns.State.Get().openList.rows[1].art, nil, "nothing recalled")
end)

test("one coalesced timer pokes the session once the view has rested", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    local pokes, timers = 0, 0
    ns.Link.Session = { Poke = function() pokes = pokes + 1 end }
    local real = C_Timer.After
    C_Timer.After = function(seconds, fn) timers = timers + 1 return real(seconds, fn) end
    L.SetLastVisible(8)
    assertEqual(timers, 1, "one timer")
    WowStub.AdvanceTime(0.1)
    L.SetLastVisible(9)
    assertEqual(timers, 1, "a second change schedules nothing new")
    L.SetLastVisible(9)
    WowStub.AdvanceTime(0.15)
    assertEqual(pokes, 0, "not before the view rested")
    WowStub.AdvanceTime(0.3)
    assertEqual(pokes, 1, "poked once it had")
    C_Timer.After = real
end)

test("a picture that arrives while the open list is opened again is shown", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    local req = SongAsk(ns, L)
    assertEqual(L.Open(1), true, "the same row again")
    assertEqual(L.Apply(SongList(3, req.item, req.offset, 0, Pics(3))), true)
    local open = ns.State.Get().openList
    assertEqual(open.rows[1].art, 2, "drawn")
    assertEqual(open.rows[3].cell, 2, "with its cell")
    assertEqual(open.songArt, true, "marked")
end)

test("a picture that arrives while a held list is put back is shown", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    local req = SongAsk(ns, L)
    local held = ns.State.Get().openList
    L.Back()
    assertEqual(L.Restore(held, 3), true)
    assertEqual(L.Apply(SongList(3, req.item, req.offset, 0, Pics(3))), true)
    local open = ns.State.Get().openList
    assertEqual(open.rows[1].art, 2, "drawn")
    assertEqual(held.rows[1].art, nil, "the held rows are untouched")
end)

test("a held list put back gets the pictures remembered for it", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    local req = SongAsk(ns, L)
    local held = ns.State.Get().openList
    L.Back()
    assertEqual(L.Apply(SongList(3, req.item, req.offset, 0, Pics(3))), true, "filed while closed")
    assertEqual(L.Restore(held, 3), true)
    local open = ns.State.Get().openList
    assertEqual(open.rows[2].art, 2, "recalled")
    assertEqual(open.songArt, true, "marked")
    assertEqual(open ~= held, true, "a copy, as the held table has no pictures")
    assertEqual(held.rows[2].art, nil, "the held table is untouched")
end)

test("a list fetched ahead is opened with the pictures remembered for it", function()
    local ns, L = Fresh()
    Settled(ns, 4)
    L.MarkAsked(GetTime(), { kind = P.LIST_SONG_COVERS, rev = 3, item = 1, offset = 0 })
    assertEqual(L.Apply(SongList(3, 1, 0, 0, Pics(5))), true, "filed for a list that is not open")
    L.Hover(1)
    WowStub.SetTime(101)
    local hover = NextWith(ns, L, 101, true)
    L.MarkAsked(101, hover)
    assertEqual(L.Apply(TrackList(3, 1, 0, 30, TrackRows(1, 30))), true)
    assertEqual(L.Open(1), true)
    local open = ns.State.Get().openList
    assertEqual(open.rows[1].art, 2, "recalled")
    assertEqual(open.rows[5].art, 2, "to the last remembered row")
    assertEqual(open.rows[6].art, nil, "and no further")
    assertEqual(open.songArt, true, "marked")
end)

test("an answer at the revision the library moves to is not folded into rows of the old one", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    local req = SongAsk(ns, L)
    local held = ns.State.Get().openList
    ns.State.Set({ libraryRev = 4 })
    assertEqual(L.Apply(SongList(4, req.item, req.offset, 0, Pics(3))), true)
    assertEqual(ns.State.Get().openList, held, "rows of the old revision are left alone")
end)

test("two windows on one list refreshing in turn still let the pictures be asked", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8, "small")
    WowStub.SetTime(GetTime() + 0.1)
    L.SetLastVisible(20, "full")
    for _ = 1, 3 do
        WowStub.SetTime(GetTime() + 0.1)
        L.SetLastVisible(8, "small")
        L.SetLastVisible(20, "full")
    end
    WowStub.SetTime(GetTime() + 0.35)
    local req = NextOf(ns, L)
    assertEqual(req and req.kind, P.LIST_SONG_COVERS, "asked although the windows keep reporting")
    assertEqual(req.offset, 8, "for the window of the one that reported last")
end)

test("an ok answer that names no rows is not asked again in a tight loop and the asking stops", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    local asks, step = 0, 0.05
    for _ = 1, 600 do
        WowStub.SetTime(GetTime() + step)
        local req = NextOf(ns, L)
        if req then
            assertEqual(req.kind, P.LIST_SONG_COVERS)
            asks = asks + 1
            L.MarkAsked(GetTime(), req)
            assert(L.Apply(SongList(3, req.item, req.offset, 0, {})))
        end
    end
    assertEqual(asks, ns.Link.SongCovers.MAX_UNANSWERED, "bounded over 30 seconds")
end)

test("a pending answer slows the asking down and a view change speeds it up again", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    local pending = function(r)
        return SongList(3, r.item, r.offset, 3, { { file = 0, cell = 0 } })
    end
    SongAsk(ns, L, pending)
    WowStub.SetTime(GetTime() + 0.3)
    assertEqual(NextOf(ns, L), nil, "not at the first spacing")
    WowStub.SetTime(GetTime() + 0.25)
    assertEqual(NextOf(ns, L).kind, P.LIST_SONG_COVERS, "at the doubled one")
end)

test("a list opened after another one that was never answered asks again", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    for _ = 1, ns.Link.SongCovers.MAX_UNANSWERED do SongAsk(ns, L) end
    WowStub.SetTime(GetTime() + 30)
    assertEqual(NextOf(ns, L), nil, "left alone")
    L.Back()
    L.Open(2)
    Ask(ns, L, function(r) return TrackList(3, r.item, r.offset, 40, TrackRows(1, 40)) end)
    L.SetLastVisible(8)
    WowStub.SetTime(GetTime() + 1)
    assertEqual(NextOf(ns, L).kind, P.LIST_SONG_COVERS, "the count is per list")
end)

test("in split view an index request gets the slot after each song pictures request", function()
    local ns, L = SplitWithOpen(10, 40, 40, 100)
    L.SetIndexLastVisible(10)
    L.SetLastVisible(3)
    WowStub.SetTime(GetTime() + 0.5)
    local first = NextOf(ns, L)
    assertEqual(first.kind, P.LIST_SONG_COVERS, "the open list first")
    L.MarkAsked(GetTime(), first)
    assert(L.Apply(SongList(3, first.item, first.offset, 0, Pics(1))))
    WowStub.SetTime(GetTime() + 0.5)
    local second = NextOf(ns, L)
    assertEqual(second.kind == P.LIST_COVERS or second.kind == P.LIST_INDEX, true, "then the index")
    L.MarkAsked(GetTime(), second)
    if second.kind == P.LIST_COVERS then
        assert(L.Apply(CoversList(3, second.offset, 0, { 1, 1, 1, 1, 1, 1 })))
    end
    WowStub.SetTime(GetTime() + 0.5)
    local third = NextOf(ns, L)
    assertEqual(third.kind ~= nil, true, "something is due")
    L.MarkAsked(GetTime(), third)
end)

test("in split view song pictures go on when the index wants nothing", function()
    local ns, L = SplitWithOpen(3, 40, 40, 3)
    local covered = {}
    for i, row in ipairs(ns.State.Get().library.rows) do
        covered[i] = { kind = row.kind, name = row.name, sub = row.sub, count = row.count, art = 1 }
    end
    ns.State.Set({ library = { rev = 3, total = 3, rows = covered } })
    L.SetIndexLastVisible(3)
    L.SetLastVisible(3)
    WowStub.SetTime(GetTime() + 0.5)
    local req = NextOf(ns, L)
    assertEqual(req.kind, P.LIST_SONG_COVERS, "the index has nothing")
    L.MarkAsked(GetTime(), req)
    assert(L.Apply(SongList(3, req.item, req.offset, 0, Pics(1))))
    WowStub.SetTime(GetTime() + 0.5)
    assertEqual(NextOf(ns, L).kind, P.LIST_SONG_COVERS, "again")
end)

test("a list that stays open across a revision change keeps room for its pictures", function()
    local ns, L = OpenOf(P.ROW_PLAYLIST, 40, 40)
    L.SetLastVisible(8)
    SongAsk(ns, L, function(r) return SongList(3, r.item, r.offset, 0, Pics(20)) end)
    assertEqual(ns.State.Get().openList.songArt, true, "marked")
    ns.State.Set({ libraryRev = 4 })
    AskIndex(ns, L, { "P1", "P2", "P3" }, 4)
    Ask(ns, L, function(r) return TrackList(4, r.item, r.offset, 40, TrackRows(1, 40)) end)
    local open = ns.State.Get().openList
    assertEqual(open.stale, false, "resolved")
    assertEqual(open.rows[1].art, nil, "the old pictures are gone")
    assertEqual(open.songArt, true, "the room stays, so rows do not shift twice")
end)

test("a view that comes within the look-ahead of the end asks for the next page at once", function()
    local ns, L = WithOpenList(100, 300)
    local pokes = 0
    ns.Link.Session = { Poke = function() pokes = pokes + 1 end }
    L.SetLastVisible(10)
    assertEqual(pokes, 0, "far from the end: nothing")
    L.SetLastVisible(70)
    assertEqual(pokes, 1, "within the look-ahead: asked at once")
    L.SetLastVisible(72)
    assertEqual(pokes, 1, "still within it: not again")
    L.SetLastVisible(10)
    L.SetLastVisible(71)
    assertEqual(pokes, 2, "out and in again: once more")
end)

test("a list that is complete or still loading is never poked for", function()
    local ns, L = WithOpenList(30, 30)
    local pokes = 0
    ns.Link.Session = { Poke = function() pokes = pokes + 1 end }
    L.SetLastVisible(1)
    L.SetLastVisible(30)
    assertEqual(pokes, 0, "complete")
    ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 3, IndexRows(1, 3)) end)
    L.Open(1)
    ns.Link.Session = { Poke = function() pokes = pokes + 1 end }
    L.SetLastVisible(1)
    L.SetLastVisible(50)
    assertEqual(ns.State.Get().openList.status, "loading", "still loading")
    assertEqual(pokes, 0, "loading")
end)

test("an index answer echoing the no-picture item is shown, one echoing another item is not", function()
    local ns, L = Fresh()
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    assertEqual(req.item, P.NO_ROW_ART, "the item asked with")
    L.MarkAsked(GetTime(), req)
    local other = IndexList(3, 0, 2, IndexRows(1, 2))
    other.item = 0
    local ok = L.Apply(other)
    assertEqual(ok, false, "another item is not the answer asked for")
    local library = ns.State.Get().library
    assertEqual(library == nil or #library.rows == 0, true, "nothing shown")
    ok = L.Apply(IndexList(3, 0, 2, IndexRows(1, 2)))
    assertEqual(ok, true, "the echo of the item asked with is accepted")
    assertEqual(#ns.State.Get().library.rows, 2, "its rows are shown")
end)
