-- tests/search_preview_spec.lua -- typing fills only the dropdown: the `suggest`
-- key of addon/WoWify/Link/Search.lua. What the window shows (`search`) changes only
-- on Enter, the search button or a picked line.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local P
local sent, pokes
local placesKnown
local realIngest = false

local function Fresh(searchRev)
    WowStub.Reset()
    WowStub.SetTime(100)
    local ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "State.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/SongCovers.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Search.lua"))("WoWify", ns)
    P = ns.Link.Protocol
    sent, pokes = {}, 0
    ns.Link.Session = { Poke = function() pokes = pokes + 1 end }
    ns.Link.Controls = {
        refuse = nil,
        Search = function(op, item, text)
            if ns.Link.Controls.refuse then return false, ns.Link.Controls.refuse end
            sent[#sent + 1] = { op = op, item = item, text = text }
            return true, 0
        end,
        SearchPlay = function(rev, item, track, action)
            sent[#sent + 1] = { play = true, rev = rev, item = item, track = track, action = action }
            return true
        end,
    }
    ns.State.Set({ connected = true, canSearch = true, searchRev = searchRev or 0 })
    -- Whether the companion is known to place rows: off unless a spec turns it on.
    placesKnown = false
    if realIngest then
        -- The real thing: what the companion answers decides what the dropdown asks for.
        assert(loadfile(base .. "Link/Library.lua"))("WoWify", ns)
        assert(loadfile(base .. "Link/Ingest.lua"))("WoWify", ns)
    else
        ns.Link.Ingest = { RowPlacesKnown = function() return placesKnown end }
    end
    return ns, ns.Link.Search
end

local function Rows(from, to, kind)
    local rows = {}
    for i = from, to do
        rows[#rows + 1] = { kind = kind or P.ROW_SONG, name = "N" .. i, sub = "S", count = 100 + i }
    end
    return rows
end

local function ResultList(rev, offset, total, rows)
    return { kind = P.LIST_SEARCH, status = P.LIST_OK, rev = rev, item = 0, offset = offset,
        total = total, rows = rows or {} }
end

local function Next(ns, S)
    return S.NextRequest(GetTime(), ns.State.Get(), true, false)
end

local function Ask(ns, S, answer)
    local req = Next(ns, S)
    assert(req, "a request was expected")
    S.MarkAsked(GetTime(), req)
    if answer then
        local list = answer(req)
        if list.kind == P.LIST_SEARCH then list.item = req.item end
        local ok, why = S.Apply(list)
        assert(ok, tostring(why))
    end
    return req
end

-- Searched "abba" outright, announced `rev`, loaded `n` rows of `kind`.
local function Searched(rev, n, kind)
    local ns, S = Fresh(0)
    assertEqual(S.Submit("abba"), true, "submit")
    ns.State.Set({ searchRev = rev })
    Ask(ns, S, function(r) return ResultList(rev, r.offset, n, Rows(1, n, kind)) end)
    sent = {}
    return ns, S
end

-- A typed search on top of a shown set: the companion announces `rev` and answers.
local function Typed(ns, S, text, rev, n)
    assertEqual(S.Submit(text, nil, true), true, "typed submit")
    if rev then
        ns.State.Set({ searchRev = rev })
        Ask(ns, S, function(r) return ResultList(rev, r.offset, n or 3, Rows(1, n or 3)) end)
    end
end

test("a typed search leaves a shown result set the very same table and fills suggest", function()
    local ns, S = Searched(5, 3)
    local before = ns.State.Get().search
    S.Submit("beatles", nil, true)
    assertEqual(ns.State.Get().search, before, "search untouched")
    local g = ns.State.Get().suggest
    assertEqual(g.query, "beatles", "suggest query")
    assertEqual(g.status, "loading", "suggest loading")
    assertEqual(g.depth, 0, "depth 0")
    assertEqual(#sent, 1, "one command")
    assertEqual(S.Live(ns.State.Get()), g, "Live is suggest")
end)

test("a typed search leaves an artist page and an opened list untouched", function()
    local ns, S = Searched(5, 3, P.ROW_ALBUM)
    assertEqual(S.Open(0), true, "open the list")
    local opened = ns.State.Get().search
    S.Submit("beatles", nil, true)
    assertEqual(ns.State.Get().search, opened, "opened list untouched")
    assert(ns.State.Get().search.open, "still open")
    local ns2, S2 = Searched(5, 3, P.ROW_ARTIST)
    S2.OpenArtist(0)
    local page = ns2.State.Get().search
    S2.Submit("beatles", nil, true)
    assertEqual(ns2.State.Get().search, page, "artist page untouched")
    assertEqual(page.depth, 1, "still depth 1")
end)

test("a typed search with nothing shown leaves search nil and fills suggest", function()
    local ns, S = Fresh(0)
    S.Submit("beatles", nil, true)
    assertEqual(ns.State.Get().search, nil, "no search")
    assertEqual(ns.State.Get().suggest.query, "beatles", "suggest")
    assertEqual(S.Live(ns.State.Get()).query, "beatles", "Live")
end)

test("answers for a typed search land in suggest and never touch search", function()
    local ns, S = Searched(5, 3)
    local before = ns.State.Get().search
    Typed(ns, S, "beatles", 6, 4)
    assertEqual(ns.State.Get().search, before, "search untouched")
    local g = ns.State.Get().suggest
    assertEqual(g.status, "ok", "ok")
    assertEqual(#g.rows, 4, "rows")
    assertEqual(g.rev, 6, "rev")
end)

test("no subscriber of search is called while typing", function()
    local ns, S = Searched(5, 3)
    local calls = 0
    ns.State.Subscribe("search", function() calls = calls + 1 end)
    Typed(ns, S, "beatles", 6, 4)
    Typed(ns, S, "beatles x", 7, 2)
    assertEqual(calls, 0, "search subscribers")
end)

-- A typed search an older companion answers as a plain query (it ignored the suggest
-- operation, so the set is not mixed).
local function PlainTyped(ns, S, text, rev, n)
    assertEqual(S.Submit(text, nil, true), true, "typed submit")
    WowStub.SetTime(GetTime() + 10)
    assertEqual(Next(ns, S), nil, "the lost command is sent again")
    ns.State.Set({ searchRev = rev })
    if n then Ask(ns, S, function(r) return ResultList(rev, r.offset, n, Rows(1, n)) end) end
end

test("Enter with the typed text promotes a plain set and sends nothing", function()
    local ns, S = Searched(5, 3)
    PlainTyped(ns, S, "beatles", 6, 4)
    local g = ns.State.Get().suggest
    sent = {}
    assertEqual(S.Submit("beatles"), true, "submit")
    assertEqual(#sent, 0, "no command")
    assertEqual(ns.State.Get().search, g, "search is the suggest set")
    assertEqual(ns.State.Get().suggest, nil, "suggest cleared")
end)

test("Enter while the plain typed search is still loading promotes it too", function()
    local ns, S = Searched(5, 3)
    PlainTyped(ns, S, "beatles", 6)
    local g = ns.State.Get().suggest
    sent = {}
    S.Submit("beatles")
    assertEqual(#sent, 0, "no command")
    assertEqual(ns.State.Get().search, g, "promoted")
    assertEqual(ns.State.Get().suggest, nil, "cleared")
end)

test("Enter with other text sends and clears suggest", function()
    local ns, S = Searched(5, 3)
    Typed(ns, S, "beatles", 6, 4)
    sent = {}
    S.Submit("stones")
    assertEqual(#sent, 1, "one command")
    assertEqual(sent[1].text, "stones", "text")
    assertEqual(ns.State.Get().suggest, nil, "suggest cleared")
    assertEqual(ns.State.Get().search.query, "stones", "search begun")
    assertEqual(ns.State.Get().search.status, "loading", "loading")
end)

test("Promote hands the set over and the item functions act on it", function()
    local ns, S = Searched(5, 3)
    Typed(ns, S, "beatles", 6, 3)
    assertEqual(S.Promote(), true, "promoted")
    assertEqual(ns.State.Get().suggest, nil, "cleared")
    assertEqual(ns.State.Get().search.query, "beatles", "search")
    sent = {}
    assertEqual(S.Play(1, nil, P.SEARCH_ACT_PLAY), true, "play")
    assertEqual(sent[1].rev, 6, "play names the promoted rev")
    assertEqual(S.Promote(), false, "nothing to promote any more")
end)

test("Promote then Open and OpenArtist act on the promoted rows", function()
    local ns, S = Searched(5, 3)
    S.Submit("beatles", nil, true)
    ns.State.Set({ searchRev = 6 })
    Ask(ns, S, function(r) return ResultList(6, r.offset, 2, { { kind = P.ROW_ALBUM, name = "A", sub = "s", count = 3 },
        { kind = P.ROW_ARTIST, name = "B", sub = "s", count = 0 } }) end)
    S.Promote()
    assertEqual(S.Open(0), true, "open")
    assertEqual(ns.State.Get().search.open.name, "A", "the promoted list opened")
    local ok = S.OpenArtist(1)
    assertEqual(ok, true, "artist")
    assertEqual(ns.State.Get().search.title, "B", "artist page of the promoted row")
end)

test("Restore with a frozen result set sends its query once and reloads at depth 0", function()
    local ns, S = Searched(5, 3)
    Typed(ns, S, "beatles", 6, 4)
    sent = {}
    assertEqual(S.Restore(), true, "restored")
    assertEqual(ns.State.Get().suggest, nil, "suggest cleared")
    assertEqual(#sent, 1, "one command")
    assertEqual(sent[1].op, P.SEARCH_OP_QUERY, "op")
    assertEqual(sent[1].text, "abba", "the frozen query")
    local s = ns.State.Get().search
    assertEqual(s.query, "abba", "query")
    assertEqual(s.status, "loading", "reloads")
    assertEqual(s.depth, 0, "depth 0")
    assertEqual(#s.rows, 0, "no rows to act on")
    ns.State.Set({ searchRev = 7 })
    Ask(ns, S, function(r) return ResultList(7, r.offset, 3, Rows(1, 3)) end)
    assertEqual(ns.State.Get().search.status, "ok", "loaded again")
    assertEqual(S.Restore(), false, "a second Restore is a no-op")
    assertEqual(#sent, 1, "still one command")
end)

test("Restore of an artist page returns to its query's results", function()
    local ns, S = Searched(5, 3, P.ROW_ARTIST)
    S.OpenArtist(0)
    ns.State.Set({ searchRev = 6 })
    Ask(ns, S, function(r) return ResultList(6, r.offset, 2, Rows(1, 2)) end)
    Typed(ns, S, "beatles", 7, 2)
    sent = {}
    S.Restore()
    assertEqual(sent[1].op, P.SEARCH_OP_QUERY, "query again")
    assertEqual(sent[1].text, "abba", "its query")
    assertEqual(ns.State.Get().search.depth, 0, "depth 0")
end)

test("Restore with nothing shown drops the companion's set and fetches and shows nothing", function()
    local ns, S = Fresh(0)
    Typed(ns, S, "beatles", 6, 3)
    sent = {}
    assertEqual(S.Restore(), true, "restored")
    assertEqual(#sent, 1, "one command")
    assertEqual(sent[1].op, P.SEARCH_OP_QUERY, "op")
    assertEqual(sent[1].text, "", "drop")
    assertEqual(ns.State.Get().suggest, nil, "cleared")
    assertEqual(ns.State.Get().search, nil, "nothing shown")
    assertEqual(ns.State.Get().searchRev, 6, "the companion still announces its old set")
    assertEqual(Next(ns, S), nil, "nothing fetched")
    assertEqual(ns.State.Get().search, nil, "still nothing shown")
end)

test("Restore with an idle search fetches nothing although the revision is not zero", function()
    local ns, S = Searched(5, 3)
    S.Submit("", nil, false)
    ns.State.Set({ searchRev = 5 })
    Typed(ns, S, "beatles", 6, 3)
    ns.State.Set({ search = { query = "", rev = 0, status = "idle", total = 0, rows = {}, depth = 0 } })
    sent = {}
    S.Restore()
    assertEqual(sent[1].text, "", "drop")
    assertEqual(Next(ns, S), nil, "nothing fetched")
    assertEqual(ns.State.Get().search.status, "idle", "still idle")
end)

test("Restore is a no-op without a preview", function()
    local ns, S = Searched(5, 3)
    assertEqual(S.Restore(), false, "false")
    assertEqual(#sent, 0, "nothing sent")
    assertEqual(ns.State.Get().search.status, "ok", "search untouched")
end)

test("a refused resend leaves no rows that cannot be acted on", function()
    local ns, S = Searched(5, 3)
    Typed(ns, S, "beatles", 6, 4)
    ns.Link.Controls.refuse = "busy"
    S.Restore()
    local s = ns.State.Get().search
    assertEqual(#s.rows, 0, "no rows")
    assertEqual(s.status, "idle", "idle")
    assertEqual(ns.State.Get().suggest, nil, "suggest cleared")
    assertEqual(Next(ns, S), nil, "nothing fetched")
end)

test("the stale guard: view calls during a preview restore and act on nothing", function()
    local calls = {
        function(S) return S.OpenArtist(0) end,
        function(S) return S.Open(0) end,
        function(S) return S.Back() end,
        function(S) return S.Play(0, nil, P.SEARCH_ACT_PLAY) end,
        function(S) return S.RestoreOpen({ item = 0, kind = P.ROW_ALBUM, name = "N1", sub = "S" }, 5) end,
        function(S) return S.SetLastVisible(3) end,
        function(S) return S.SetViewRows(8) end,
    }
    for i, call in ipairs(calls) do
        local ns, S = Searched(5, 3, P.ROW_ARTIST)
        Typed(ns, S, "beatles", 6, 3)
        sent = {}
        local ok = call(S)
        assertEqual(ok, false, "guarded call " .. i)
        assertEqual(ns.State.Get().suggest, nil, "restored " .. i)
        assertEqual(#sent, 1, "only the restore query " .. i)
        assertEqual(sent[1].op, P.SEARCH_OP_QUERY, "restore " .. i)
        assertEqual(sent[1].text, "abba", "restore text " .. i)
    end
end)

test("the stale guard: TrackID answers nil and restores", function()
    local ns, S = Searched(5, 3)
    Typed(ns, S, "beatles", 6, 3)
    sent = {}
    local got = "unset"
    S.TrackID(0, nil, function(id) got = id end)
    assertEqual(got, nil, "callback nil")
    assertEqual(ns.State.Get().suggest, nil, "restored")
    assertEqual(#sent, 1, "restore only")
end)

test("while a preview is live only result rows are asked for, never covers or songs", function()
    local ns, S = Searched(5, 3, P.ROW_ALBUM)
    S.Open(0)
    Typed(ns, S, "beatles", 6, 3)
    ns.State.Set({ suggest = ns.State.Get().suggest })
    WowStub.SetTime(200)
    for _ = 1, 5 do
        local req = Next(ns, S)
        if req then
            assertEqual(req.kind, P.LIST_SEARCH, "only result rows")
            assertEqual(req.item, P.NO_ROW_ART, "no pictures with the rows")
            S.MarkAsked(GetTime(), req)
        end
        WowStub.SetTime(GetTime() + 5)
    end
    assertEqual(Next(ns, S), nil, "nothing further")
end)

test("two typed searches in a row: answers for the first revision are ignored", function()
    local ns, S = Searched(5, 3)
    S.Submit("be", nil, true)
    S.Submit("bea", nil, true)
    assertEqual(#sent, 2, "two commands")
    ns.State.Set({ searchRev = 6 })
    assertEqual(Next(ns, S), nil, "waits for the second revision")
    ns.State.Set({ searchRev = 7 })
    local req = Ask(ns, S, function(r) return ResultList(7, r.offset, 2, Rows(1, 2)) end)
    assertEqual(req.rev, 7, "asked with the last")
    assertEqual(ns.State.Get().suggest.query, "bea", "the last text")
    local ok = S.Apply(ResultList(6, 0, 2, Rows(1, 2)))
    assertEqual(ok, false, "an answer for the first revision is ignored")
end)

-- The dropdown's pictures: a typed set whose first page is in, the companion known
-- to place rows.
-- Rows in the shape the decoder gives them: { file = , cell = }, from { file, cell } pairs.
local function Decoded(places)
    local rows = {}
    for i, p in ipairs(places) do rows[i] = { file = p[1], cell = p[2] } end
    return rows
end

local function PlacesAnswer(rev, offset, total, places)
    return { kind = P.LIST_SEARCH_COVERS, status = P.LIST_OK, rev = rev, item = P.ROW_PLACES,
        offset = offset, total = total, rows = Decoded(places), places = true }
end

local function TypedKnown(n)
    local ns, S = Searched(5, 3)
    placesKnown = true
    Typed(ns, S, "beatles", 6, n or 3)
    return ns, S
end

test("dropdown: asks for the lines' pictures 0.3 s after the rows are shown, with ROW_PLACES", function()
    local ns, S = TypedKnown()
    assertEqual(Next(ns, S), nil, "the clock starts when the rows are first seen")
    WowStub.SetTime(GetTime() + 0.31)
    local req = Next(ns, S)
    assert(req, "a request")
    assertEqual(req.kind, P.LIST_SEARCH_COVERS, "kind")
    assertEqual(req.item, P.ROW_PLACES, "item")
    assertEqual(req.rev, 6, "rev")
    assertEqual(req.offset, 0, "from the first line")
end)

test("dropdown: the session is woken once the settle time is over, with no tick in between", function()
    local ns, S = TypedKnown()
    WowStub.AdvanceTime(0.001) -- the zero-delay pokes of the revision change run first
    assertEqual(Next(ns, S), nil, "the clock starts")
    local before = pokes
    WowStub.AdvanceTime(0.2)
    assertEqual(pokes, before, "not woken early")
    WowStub.AdvanceTime(0.1)
    assertEqual(pokes, before + 1, "woken once after 0.3 s")
    local req = Next(ns, S)
    assert(req, "the request goes out at that wake")
    assertEqual(req.kind, P.LIST_SEARCH_COVERS, "kind")
end)

test("dropdown: the wake of a replaced set asks nothing, and the new set gets its own", function()
    local ns, S = TypedKnown()
    assertEqual(Next(ns, S), nil, "the clock starts")
    WowStub.AdvanceTime(0.2)
    Typed(ns, S, "beatlesx", 7, 3)
    WowStub.AdvanceTime(0.001)
    assertEqual(Next(ns, S), nil, "the clock of the new set starts")
    local before = pokes
    WowStub.AdvanceTime(0.15)
    assertEqual(pokes, before, "the old wake does not poke the session")
    assertEqual(Next(ns, S), nil, "nothing to ask for the new set yet")
    WowStub.AdvanceTime(0.151)
    assertEqual(pokes, before + 1, "the new set's wake")
    assertEqual(Next(ns, S).rev, 7, "asked for the new set")
end)

test("dropdown: no wake while the companion is not known to place rows or no line lacks a picture", function()
    local ns, S = Searched(5, 3)
    Typed(ns, S, "beatles", 6, 3)
    WowStub.AdvanceTime(0.001)
    Next(ns, S)
    local before = pokes
    WowStub.AdvanceTime(2)
    assertEqual(pokes, before, "no wake without the companion placing rows")
    local ns2, S2 = TypedKnown()
    local rows = ns2.State.Get().suggest.rows
    for i = 1, #rows do rows[i].art = 3 end
    WowStub.AdvanceTime(0.001)
    Next(ns2, S2)
    before = pokes
    WowStub.AdvanceTime(2)
    assertEqual(pokes, before, "no wake when every line has its picture")
end)

test("dropdown: asks nothing before the settle time", function()
    local ns, S = TypedKnown()
    assertEqual(Next(ns, S), nil, "start")
    WowStub.SetTime(GetTime() + 0.25)
    assertEqual(Next(ns, S), nil, "not yet")
end)

test("dropdown: a set replaced before the settle time asks nothing for the old set, restarts the wait for the new one",
    function()
    local ns, S = TypedKnown()
    assertEqual(Next(ns, S), nil, "start")
    WowStub.SetTime(GetTime() + 0.25)
    Typed(ns, S, "beatlesx", 7, 3)
    WowStub.SetTime(GetTime() + 0.1)
    assertEqual(Next(ns, S), nil, "the clock of the new set starts")
    WowStub.SetTime(GetTime() + 0.25)
    assertEqual(Next(ns, S), nil, "the new set has not settled")
    WowStub.SetTime(GetTime() + 0.1)
    local req = Next(ns, S)
    assertEqual(req.kind, P.LIST_SEARCH_COVERS, "asked for the new set")
    assertEqual(req.rev, 7, "with its revision")
end)

test("dropdown: asks nothing while the companion is not known to place rows", function()
    local ns, S = Searched(5, 3)
    Typed(ns, S, "beatles", 6, 3)
    WowStub.SetTime(GetTime() + 5)
    assertEqual(Next(ns, S), nil, "nothing")
    WowStub.SetTime(GetTime() + 5)
    assertEqual(Next(ns, S), nil, "still nothing")
end)

test("dropdown: asks nothing for rows that already have a picture", function()
    local ns, S = TypedKnown()
    local rows = ns.State.Get().suggest.rows
    for i = 1, #rows do rows[i].art = 4 + i end
    Next(ns, S)
    WowStub.SetTime(GetTime() + 1)
    assertEqual(Next(ns, S), nil, "every line has its picture")
    rows[2].art = nil
    local req = Next(ns, S)
    assertEqual(req.offset, 1, "from the first line without one")
end)

test("dropdown: a places answer puts file and cell on the lines", function()
    local ns, S = TypedKnown()
    Next(ns, S)
    WowStub.SetTime(GetTime() + 0.31)
    local req = Next(ns, S)
    S.MarkAsked(GetTime(), req)
    local before = ns.State.Get().suggest
    local seen = 0
    ns.State.Subscribe("suggest", function() seen = seen + 1 end)
    assertEqual(S.Apply(PlacesAnswer(6, 0, 0, { { 7, 2 }, { 7, 3 }, { 0, 0 } })), true)
    local set = ns.State.Get().suggest
    assertEqual(set ~= before, true, "the set is replaced, so the dropdown is told")
    assertEqual(seen >= 1, true, "the dropdown's subscribers are called")
    assertEqual(set.rows[1].art, 7, "file")
    assertEqual(set.rows[1].cell, 2, "cell")
    assertEqual(set.rows[2].cell, 3, "second cell")
    assertEqual(set.rows[3].art, 0, "no picture")
    assertEqual(ns.State.Get().search.rows[1].art, nil, "the window's set is not touched")
end)

test("dropdown: an answer for a replaced set is ignored (revision and item)", function()
    local ns, S = TypedKnown()
    Next(ns, S)
    WowStub.SetTime(GetTime() + 0.31)
    local req = Next(ns, S)
    S.MarkAsked(GetTime(), req)
    Typed(ns, S, "beatlesx", 7, 3)
    assertEqual(S.Apply(PlacesAnswer(6, 0, 0, { { 7, 2 }, { 7, 3 }, { 8, 4 } })), false, "late answer dropped")
    assertEqual(ns.State.Get().suggest.rows[1].art, nil, "no picture on the new set")
    local other = Next(ns, S)
    assertEqual(other, nil, "nothing is due for the new set yet")
end)

test("dropdown: after Promote the same set is asked for only the rows still without a picture and without the wait",
    function()
    local ns, S = TypedKnown()
    Next(ns, S)
    WowStub.SetTime(GetTime() + 0.31)
    local req = Next(ns, S)
    S.MarkAsked(GetTime(), req)
    assertEqual(S.Apply(PlacesAnswer(6, 0, 1, { { 7, 0 }, { 0, 0 }, { 0, 0 } })), true)
    local set = ns.State.Get().suggest
    assertEqual(S.Promote(), true, "promoted")
    assertEqual(ns.State.Get().search, set, "the same table")
    WowStub.SetTime(GetTime() + 0.5)
    local again = Next(ns, S)
    assert(again, "the rest is asked for")
    assertEqual(again.kind, P.LIST_SEARCH_COVERS, "kind")
    assertEqual(again.offset, 1, "only the rows without a picture")
    assertEqual(again.item, P.ROW_PLACES, "item")
end)

test("dropdown: Promote asks at once for rows whose wait has passed, none that have a picture", function()
    local ns, S = TypedKnown()
    Next(ns, S)
    WowStub.SetTime(GetTime() + 0.31)
    local req = Next(ns, S)
    S.MarkAsked(GetTime(), req)
    assertEqual(S.Apply(PlacesAnswer(6, 0, 0, { { 7, 0 }, { 7, 1 }, { 8, 2 } })), true)
    assertEqual(S.Promote(), true)
    WowStub.SetTime(GetTime() + 5)
    assertEqual(Next(ns, S), nil, "every row has its picture")
end)

test("dropdown: Restore asks for nothing", function()
    local ns, S = Searched(5, 3)
    ns.State.Get().search.rows[1].art = 3
    ns.State.Get().search.rows[2].art = 3
    ns.State.Get().search.rows[3].art = 3
    placesKnown = true
    Typed(ns, S, "beatles", 6, 3)
    Next(ns, S)
    WowStub.SetTime(GetTime() + 0.31)
    assertEqual(Next(ns, S).kind, P.LIST_SEARCH_COVERS, "asked while typing")
    assertEqual(S.Restore(), true, "restored")
    sent = {}
    WowStub.SetTime(GetTime() + 5)
    local req = Next(ns, S)
    if req then
        assertEqual(req.kind ~= P.LIST_SEARCH_COVERS, true, "no pictures asked after Restore")
    end
end)

test("dropdown: asks at most COVER_MAX_ASKS times for a picture that never comes", function()
    local ns, S = TypedKnown()
    Next(ns, S)
    local asks = 0
    for _ = 1, 40 do
        WowStub.SetTime(GetTime() + 2)
        local req = Next(ns, S)
        if req then
            assertEqual(req.kind, P.LIST_SEARCH_COVERS, "only pictures")
            S.MarkAsked(GetTime(), req)
            asks = asks + 1
            assertEqual(S.Apply(PlacesAnswer(6, req.offset, 2, { { 0, 0 }, { 0, 0 }, { 0, 0 } })), true)
        end
    end
    assertEqual(asks, 12, "given up after the limit")
end)

test("dropdown: file 0 with total 0 settles a line so it is not asked again", function()
    local ns, S = TypedKnown()
    Next(ns, S)
    WowStub.SetTime(GetTime() + 0.31)
    local req = Next(ns, S)
    S.MarkAsked(GetTime(), req)
    assertEqual(S.Apply(PlacesAnswer(6, 0, 0, { { 0, 0 }, { 0, 0 }, { 0, 0 } })), true)
    assertEqual(ns.State.Get().suggest.rows[1].art, 0, "settled")
    WowStub.SetTime(GetTime() + 5)
    assertEqual(Next(ns, S), nil, "nothing left to ask")
end)

test("dropdown: asks for no songs, tracks or song pictures", function()
    local ns, S = TypedKnown()
    Next(ns, S)
    for _ = 1, 20 do
        WowStub.SetTime(GetTime() + 1)
        local req = Next(ns, S)
        if req then
            assertEqual(req.kind == P.LIST_SEARCH_COVERS or req.kind == P.LIST_SEARCH, true, "kind")
            S.MarkAsked(GetTime(), req)
            if req.kind == P.LIST_SEARCH_COVERS then
                S.Apply(PlacesAnswer(6, req.offset, 1, { { 0, 0 }, { 0, 0 }, { 0, 0 } }))
            end
        end
    end
end)

test("Reset clears suggest as well as search", function()
    local ns, S = Searched(5, 3)
    Typed(ns, S, "beatles", 6, 3)
    S.Reset()
    assertEqual(ns.State.Get().suggest, nil, "suggest")
    assertEqual(ns.State.Get().search, nil, "search")
end)

test("a typed empty text during a preview restores", function()
    local ns, S = Searched(5, 3)
    Typed(ns, S, "beatles", 6, 3)
    sent = {}
    assertEqual(S.Submit("", nil, true), true, "ok")
    assertEqual(ns.State.Get().suggest, nil, "cleared")
    assertEqual(sent[1].text, "abba", "frozen query resent")
end)

test("a lost typed command ends the preview and keeps what is shown", function()
    local ns, S = Searched(5, 3)
    local before = ns.State.Get().search
    S.Submit("beatles", nil, true)
    WowStub.SetTime(GetTime() + 10)
    Next(ns, S) -- the suggest operation is sent again as a plain query
    WowStub.SetTime(GetTime() + 10)
    Next(ns, S)
    assertEqual(ns.State.Get().suggest, nil, "preview ended")
    assertEqual(ns.State.Get().search, before, "search untouched")
    assertEqual(ns.State.Get().searchNotice or 0, 0, "a search the player did not ask for raises no notice")
    assertEqual(ns.State.Get().search.status, "ok", "what is shown stays usable")
    sent = {}
    assertEqual(S.Play(0, nil, P.SEARCH_ACT_PLAY), true, "and can be acted on")
    assertEqual(sent[1].rev, 5, "from the set the companion still holds")
end)

test("a lost typed command announces no notice change to any subscriber", function()
    local ns, S = Searched(5, 3)
    local seen = {}
    ns.State.Subscribe("searchNotice", function(_, state) seen[#seen + 1] = state.searchNotice end)
    S.Submit("beatles", nil, true)
    WowStub.SetTime(GetTime() + 10)
    Next(ns, S)
    WowStub.SetTime(GetTime() + 10)
    Next(ns, S)
    assertEqual(#seen, 0, "no notice change announced")
end)

test("the guard gives one recognisable reason and TrackID passes it on", function()
    local _, S0 = Searched(5, 3, P.ROW_ARTIST)
    assertEqual(type(S0.STALE), "string", "published reason")
    local calls = {
        function(S) return S.OpenArtist(0) end,
        function(S) return S.Open(0) end,
        function(S) return S.Back() end,
        function(S) return S.Play(0, nil, P.SEARCH_ACT_PLAY) end,
    }
    for i, call in ipairs(calls) do
        local ns1, S1 = Searched(5, 3, P.ROW_ARTIST)
        Typed(ns1, S1, "beatles", nil)
        local ok, why = call(S1)
        assertEqual(ok, false, "refused " .. i)
        assertEqual(why, S1.STALE, "reason " .. i)
    end
    local ns, S = Searched(5, 3, P.ROW_ARTIST)
    Typed(ns, S, "beatles", nil)
    local got, reason = "unset", nil
    S.TrackID(0, nil, function(id, why) got, reason = id, why end)
    assertEqual(got, nil, "nil id")
    assertEqual(reason, S.STALE, "with the reason")
end)

test("an empty typed text with no typed search live changes nothing", function()
    local ns, S = Searched(5, 3)
    local before = ns.State.Get().search
    sent = {}
    assertEqual(S.Submit("", nil, true), true, "ok")
    assertEqual(ns.State.Get().search, before, "the window keeps what it shows")
    assertEqual(#sent, 0, "nothing sent")
end)

-- With the real Ingest: the dropdown asks for pictures only of a companion that
-- answered a covers request with places and status ok.
local function DropdownAsksAfter(status, rows)
    realIngest = true
    local ok, result = pcall(function()
        local ns, S = Searched(5, 3)
        local body = { P.LIST_COVERS, status, 1, 0, P.ROW_PLACES, 0, 0, 0, #rows, #rows }
        for _, row in ipairs(rows) do
            body[#body + 1] = row[1]
            body[#body + 1] = row[2]
        end
        ns.Link.Ingest.ApplyList(body)
        Typed(ns, S, "beatles", 6, 3)
        Next(ns, S) -- the clock starts
        WowStub.SetTime(GetTime() + 0.31)
        return Next(ns, S)
    end)
    realIngest = false
    assert(ok, tostring(result))
    return result
end

test("dropdown, with the real Ingest: pictures are asked for after an ok answer with places", function()
    local req = DropdownAsksAfter(P.LIST_OK, { { 7, 0 }, { 7, 1 } })
    assert(req, "a request")
    assertEqual(req.kind, P.LIST_SEARCH_COVERS, "kind")
    assertEqual(req.item, P.ROW_PLACES, "item")
end)

test("dropdown, with the real Ingest: nothing is asked after a none, loading or failed answer", function()
    for _, status in ipairs({ P.LIST_NONE, P.LIST_LOADING, P.LIST_FAILED }) do
        assertEqual(DropdownAsksAfter(status, {}), nil, "status " .. status)
    end
end)
