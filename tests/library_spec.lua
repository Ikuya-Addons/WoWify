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
    assert(loadfile(base .. "Link/Library.lua"))("WoWify", ns)
    P = ns.Link.Protocol
    ns.State.Set({ connected = true, libraryRev = libraryRev == nil and 3 or libraryRev })
    return ns, ns.Link.Library
end

local function IndexRows(from, to)
    local rows = {}
    for i = from, to do rows[#rows + 1] = { kind = P.ROW_PLAYLIST, name = "P" .. i, sub = "", count = i } end
    return rows
end

local function TrackRows(from, to)
    local rows = {}
    for i = from, to do rows[#rows + 1] = { title = "T" .. i, artist = "A", duration = 60 } end
    return rows
end

local function IndexList(rev, offset, total, rows, status)
    return { kind = P.LIST_INDEX, status = status or P.LIST_OK, rev = rev, item = 0, offset = offset,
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

test("nothing is asked while the tab is hidden, busy, or there is no library", function()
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
    assertEqual(req.item, 0, "item")
    assertEqual(req.offset, 0, "offset")
end)

test("an index page is appended in a new rows table, and the next is wanted near the end", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 25, IndexRows(1, 10)) end)
    local first = ns.State.Get().library
    assertEqual(#first.rows, 10, "ten rows")
    assertEqual(first.total, 25, "total")
    -- Loading runs ahead of the reader: more is wanted before anything is scrolled.
    local req = L.NextRequest(100, ns.State.Get(), true, false)
    assertEqual(req.offset, 10, "the page after the loaded rows")
    L.MarkAsked(100, req)
    assertEqual(L.Apply(IndexList(3, 10, 25, IndexRows(11, 20))), true, "applied")
    local second = ns.State.Get().library
    assertEqual(#second.rows, 20, "twenty rows")
    assertEqual(second.rows ~= first.rows, true, "a new rows table")
    assertEqual(#first.rows, 10, "the old table is untouched")
    assertEqual(second.rows[11].name, "P11", "in order")
end)

test("loading stops once it is far enough ahead of the last row on screen", function()
    local ns, L = Fresh()
    local function Page(offset)
        return IndexList(3, offset, 200, IndexRows(offset + 1, offset + 10))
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
    Ask(ns, L, function(r) return IndexList(3, r.offset, 3, IndexRows(1, 3)) end)
    L.SetLastVisible(3)
    assertEqual(L.NextRequest(100, ns.State.Get(), true, false), nil, "loaded = total")
end)

test("an answer that was not asked for is ignored", function()
    local ns, L = Fresh()
    assertEqual(L.Apply(IndexList(3, 0, 3, IndexRows(1, 3))), false, "nothing asked")
    L.MarkAsked(100, { kind = P.LIST_INDEX, rev = 3, item = 0, offset = 0 })
    assertEqual(L.Apply(TrackList(3, 0, 0, 3, TrackRows(1, 3))), false, "wrong kind")
    assertEqual(L.Apply(IndexList(3, 10, 30, IndexRows(11, 13))), false, "wrong offset")
    assertEqual(ns.State.Get().library, nil, "nothing loaded")
    assertEqual(L.Apply(IndexList(3, 0, 3, IndexRows(1, 3))), true, "the right one still counts")
end)

test("rows that do not start at the loaded end are ignored", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 25, IndexRows(1, 10)) end)
    L.MarkAsked(100, { kind = P.LIST_INDEX, rev = 3, item = 0, offset = 20 })
    assertEqual(L.Apply(IndexList(3, 20, 25, IndexRows(21, 25))), false, "a gap")
    assertEqual(#ns.State.Get().library.rows, 10, "unchanged")
end)

test("a loading answer retries after one second, a failed one does not retry", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 0, nil, P.LIST_LOADING) end)
    assertEqual(L.View(ns.State.Get()).loading, true, "loading shows")
    assertEqual(L.NextRequest(GetTime() + 0.5, ns.State.Get(), true, false), nil, "too soon")
    assertEqual(L.NextRequest(GetTime() + 1, ns.State.Get(), true, false).offset, 0, "after a second")
    WowStub.AdvanceTime(1)
    Ask(ns, L, function(r) return IndexList(3, r.offset, 0, nil, P.LIST_FAILED) end)
    assertEqual(L.View(ns.State.Get()).failed, true, "failed shows")
    assertEqual(L.NextRequest(GetTime() + 60, ns.State.Get(), true, false), nil, "no retry on its own")
    L.Back()
    assertEqual(L.NextRequest(GetTime() + 60, ns.State.Get(), true, false).kind, P.LIST_INDEX,
        "returning to the index tries again")
end)

test("a stale or none answer drops everything and starts again from the index", function()
    for _, status in ipairs({ P.LIST_STALE, P.LIST_NONE }) do
        local ns, L = Fresh()
        Ask(ns, L, function(r) return IndexList(3, r.offset, 3, IndexRows(1, 3)) end)
        assertEqual(L.Open(1), true)
        local asked = L.NextRequest(GetTime(), ns.State.Get(), true, false)
        L.MarkAsked(GetTime(), asked)
        ns.State.Set({ libraryRev = 4 }) -- the companion moved on while the request was out
        assertEqual(L.Apply(TrackList(4, asked.item, asked.offset, 0, nil, status)), true, "applied")
        assertEqual(ns.State.Get().library, nil, "library dropped")
        assertEqual(ns.State.Get().openList, nil, "open list dropped")
        local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
        assertEqual(req.kind, P.LIST_INDEX, "index again")
        assertEqual(req.rev, 4, "with the revision now in State")
        assertEqual(req.offset, 0, "from the start")
    end
end)

test("a revision in State that differs from the library's drops everything", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 3, IndexRows(1, 3)) end)
    L.Open(0)
    ns.State.Set({ libraryRev = 5 })
    local req = L.NextRequest(GetTime(), ns.State.Get(), true, false)
    assertEqual(ns.State.Get().library, nil, "library dropped")
    assertEqual(ns.State.Get().openList, nil, "open list dropped")
    assertEqual(req.kind, P.LIST_INDEX, "index")
    assertEqual(req.rev, 5, "new revision")
end)

test("an answer for another revision drops everything instead of being used", function()
    local ns, L = Fresh()
    Ask(ns, L, function(r) return IndexList(3, r.offset, 3, IndexRows(1, 3)) end)
    L.MarkAsked(100, { kind = P.LIST_INDEX, rev = 3, item = 0, offset = 3 })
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
