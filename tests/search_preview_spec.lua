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
            assertEqual(req.item, 0, "no covers with the rows")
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
