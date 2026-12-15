-- tests/search_spec.lua -- spec for addon/WoWify/Link/Search.lua: what is asked
-- for next, how answers are folded into State, and the view the window renders.
-- Pure logic: no frames, no strip. The controls and the session are stubs that
-- record what they were asked.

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
    assert(loadfile(base .. "Link/Search.lua"))("WoWify", ns)
    P = ns.Link.Protocol
    sent, pokes = {}, 0
    ns.Link.Session = { Poke = function() pokes = pokes + 1 end }
    ns.Link.Controls = {
        refuse = nil,
        Search = function(op, item, text)
            if ns.Link.Controls.refuse then return false, ns.Link.Controls.refuse end
            sent[#sent + 1] = { op = op, item = item, text = text }
            return true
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

local function ResultList(rev, offset, total, rows, status)
    return { kind = P.LIST_SEARCH, status = status or P.LIST_OK, rev = rev, item = 0, offset = offset,
        total = total, rows = rows or {} }
end

local function TracksList(rev, item, offset, total, count, status)
    local rows = {}
    for i = offset + 1, offset + count do rows[#rows + 1] = { title = "T" .. i, artist = "A", duration = 60 } end
    return { kind = P.LIST_SEARCH_TRACKS, status = status or P.LIST_OK, rev = rev, item = item, offset = offset,
        total = total, rows = rows }
end

local function CoversList(rev, offset, total, arts, status)
    return { kind = P.LIST_SEARCH_COVERS, status = status or P.LIST_OK, rev = rev, item = 0, offset = offset,
        total = total, rows = arts }
end

local function Next(ns, S, visible, busy)
    return S.NextRequest(GetTime(), ns.State.Get(), visible ~= false, busy == true)
end

-- Asks and answers in one go; returns the request.
local function Ask(ns, S, answer)
    local req = Next(ns, S)
    assert(req, "a request was expected")
    S.MarkAsked(GetTime(), req)
    if answer then
        local ok, why = S.Apply(answer(req))
        assert(ok, tostring(why))
    end
    return req
end

-- Submits "abba", lets the companion announce `rev` and loads `n` result rows.
local function Searched(rev, n, kind)
    local ns, S = Fresh(0)
    assertEqual(S.Submit("abba"), true, "submit")
    ns.State.Set({ searchRev = rev })
    Ask(ns, S, function(r) return ResultList(rev, r.offset, n, Rows(1, n, kind)) end)
    return ns, S
end

test("a query is clipped, sent, and shown as loading with the rows dropped", function()
    local ns, S = Fresh(0)
    assertEqual(S.Submit("  abba \1 "), true)
    assertEqual(#sent, 1, "one command")
    assertEqual(sent[1].op, P.SEARCH_OP_QUERY, "op")
    assertEqual(sent[1].item, 0, "item")
    assertEqual(sent[1].text, "abba", "clipped text")
    local s = ns.State.Get().search
    assertEqual(s.status, "loading", "status")
    assertEqual(s.query, "abba", "query")
    assertEqual(#s.rows, 0, "no rows")
    assertEqual(pokes >= 1, true, "the session was poked")
end)

test("a query longer than the link carries is cut at a character boundary", function()
    local _, S = Fresh(0)
    S.Submit(string.rep("\195\169", 40)) -- 80 bytes
    assertEqual(#sent[1].text, 58, "58 bytes, two per character")
end)

test("empty text clears the set only when the companion holds one", function()
    local ns, S = Fresh(0)
    assertEqual(S.Submit("   "), true)
    assertEqual(#sent, 0, "nothing sent without a set")
    assertEqual(ns.State.Get().search, nil)
    ns.State.Set({ searchRev = 4 })
    S.Submit("")
    assertEqual(#sent, 1, "the clearing query")
    assertEqual(sent[1].text, "", "empty text")
    assertEqual(sent[1].op, P.SEARCH_OP_QUERY, "op")
end)

test("a refused query shows nothing new", function()
    local ns, S = Fresh(0)
    ns.Link.Controls.refuse = "not connected"
    local ok, why = S.Submit("abba")
    assertEqual(ok, false)
    assertEqual(why, "not connected")
    assertEqual(ns.State.Get().search, nil, "no search state")
end)

test("nothing is asked before the companion has announced a new set", function()
    local ns, S = Fresh(5)
    S.Submit("abba")
    assertEqual(Next(ns, S), nil, "still the old revision")
    ns.State.Set({ searchRev = 6 })
    local req = Next(ns, S)
    assertEqual(req.kind, P.LIST_SEARCH, "kind")
    assertEqual(req.rev, 6, "the new revision")
    assertEqual(req.offset, 0, "from the top")
end)

test("a set that never comes is shown as failed after a while and is not asked for", function()
    local ns, S = Fresh(5)
    S.Submit("abba")
    WowStub.SetTime(111)
    assertEqual(Next(ns, S), nil)
    assertEqual(ns.State.Get().search.status, "failed")
    assertEqual(Next(ns, S), nil, "the old set is not asked for")
    ns.State.Set({ searchRev = 6 })
    assertEqual(Next(ns, S).rev, 6, "a later set is")
end)

test("nothing is asked while the window is hidden, busy, or nothing was searched", function()
    local ns, S = Fresh(3)
    assertEqual(Next(ns, S), nil, "nothing searched")
    S.Submit("abba")
    ns.State.Set({ searchRev = 4 })
    assertEqual(Next(ns, S, false), nil, "hidden")
    assertEqual(Next(ns, S, true, true), nil, "busy")
    assertEqual(Next(ns, S) ~= nil, true, "visible and free")
end)

test("result pages are appended in new tables until the set is complete", function()
    local ns, S = Fresh(0)
    S.Submit("abba")
    ns.State.Set({ searchRev = 2 })
    local first = Ask(ns, S, function(r) return ResultList(2, r.offset, 25, Rows(1, 18)) end)
    assertEqual(first.offset, 0)
    local held = ns.State.Get().search.rows
    assertEqual(#held, 18)
    local second = Ask(ns, S, function(r) return ResultList(2, r.offset, 25, Rows(19, 25)) end)
    assertEqual(second.offset, 18, "the next page starts after the loaded rows")
    assertEqual(#ns.State.Get().search.rows, 25)
    assertEqual(#held, 18, "the old table was not changed")
    assertEqual(ns.State.Get().search.status, "ok")
end)

test("a loading answer is asked again after the library's wait", function()
    local ns, S = Fresh(0)
    S.Submit("abba")
    ns.State.Set({ searchRev = 2 })
    Ask(ns, S, function(r) return ResultList(2, r.offset, 0, {}, P.LIST_LOADING) end)
    assertEqual(Next(ns, S), nil, "not at once")
    WowStub.SetTime(100.2)
    assertEqual(Next(ns, S).kind, P.LIST_SEARCH, "after the wait")
    assertEqual(ns.State.Get().search.status, "loading")
end)

test("answers that are not the one asked for, or are for another set, are ignored", function()
    local ns, S = Fresh(0)
    S.Submit("abba")
    ns.State.Set({ searchRev = 2 })
    assertEqual((S.Apply(ResultList(2, 0, 1, Rows(1, 1)))), false, "nothing asked yet")
    local req = Next(ns, S)
    S.MarkAsked(GetTime(), req)
    assertEqual((S.Apply(ResultList(2, 5, 1, Rows(1, 1)))), false, "another offset")
    S.MarkAsked(GetTime(), req)
    assertEqual((S.Apply(ResultList(1, 0, 1, Rows(1, 1)))), false, "another revision")
    assertEqual(ns.State.Get().search.status, "loading")
    assertEqual(#ns.State.Get().search.rows, 0)
end)

test("a stale answer adopts the revision it names and the set is fetched again", function()
    local ns, S = Searched(2, 3)
    assertEqual(ns.State.Get().search.status, "ok")
    S.MarkAsked(GetTime(), { kind = P.LIST_SEARCH_COVERS, rev = 2, item = 0, offset = 0 })
    assertEqual(S.Apply(CoversList(7, 0, 0, {}, P.LIST_STALE)), true)
    assertEqual(ns.State.Get().searchRev, 7, "adopted")
    local req = Next(ns, S)
    assertEqual(req.kind, P.LIST_SEARCH, "the results again")
    assertEqual(req.rev, 7)
    assertEqual(#ns.State.Get().search.rows, 0, "the old rows are gone")
    assertEqual(ns.State.Get().search.status, "loading")
end)

test("a revision change in State drops the rows and shows loading", function()
    local ns, S = Searched(2, 3)
    ns.State.Set({ searchRev = 3 })
    local req = Next(ns, S)
    assertEqual(req.rev, 3)
    assertEqual(#ns.State.Get().search.rows, 0)
    assertEqual(S.View(ns.State.Get()).loading, true)
end)

test("a set that the companion lets go of shows the idle window", function()
    local ns, S = Searched(2, 3)
    ns.State.Set({ searchRev = 0 })
    assertEqual(Next(ns, S), nil)
    assertEqual(S.View(ns.State.Get()).mode, "idle")
end)

test("a failed answer is shown as failed and not asked again", function()
    local ns, S = Fresh(0)
    S.Submit("abba")
    ns.State.Set({ searchRev = 2 })
    Ask(ns, S, function(r) return ResultList(2, r.offset, 0, {}, P.LIST_FAILED) end)
    assertEqual(S.View(ns.State.Get()).failed, true)
    assertEqual(Next(ns, S), nil)
end)

test("answers of none are retried for a while and then give up", function()
    local ns, S = Fresh(0)
    S.Submit("abba")
    ns.State.Set({ searchRev = 2 })
    Ask(ns, S, function(r) return ResultList(2, r.offset, 0, {}, P.LIST_NONE) end)
    assertEqual(Next(ns, S), nil, "a second's wait")
    WowStub.SetTime(101.2)
    Ask(ns, S, function(r) return ResultList(2, r.offset, 0, {}, P.LIST_NONE) end)
    WowStub.SetTime(109.5)
    Ask(ns, S, function(r) return ResultList(2, r.offset, 0, {}, P.LIST_NONE) end)
    assertEqual(ns.State.Get().search.status, "failed")
end)

test("an empty finished set is the no results state", function()
    local ns, S = Fresh(0)
    S.Submit("zzzz")
    ns.State.Set({ searchRev = 2 })
    Ask(ns, S, function(r) return ResultList(2, r.offset, 0, {}) end)
    local view = S.View(ns.State.Get())
    assertEqual(view.empty, true)
    assertEqual(view.loading, false)
    assertEqual(Next(ns, S), nil, "nothing more to ask")
end)

test("covers wait until the set has been on screen for 0.7 s, then are asked from the first row without one", function()
    local ns, S = Searched(2, 5)
    assertEqual(Next(ns, S), nil, "the clock starts when the set is first seen")
    WowStub.SetTime(100.5)
    assertEqual(Next(ns, S), nil, "not yet")
    WowStub.SetTime(100.8)
    local req = Next(ns, S)
    assertEqual(req.kind, P.LIST_SEARCH_COVERS, "kind")
    assertEqual(req.offset, 0, "first row")
    assertEqual(req.rev, 2)
    S.MarkAsked(GetTime(), req)
    assertEqual(S.Apply(CoversList(2, 0, 0, { 7, 7, 0, 8, 8 })), true)
    local rows = ns.State.Get().search.rows
    assertEqual(rows[1].art, 7)
    assertEqual(rows[3].art, 0, "0 is final when nothing is being fetched")
    assertEqual(rows[5].art, 8)
    assertEqual(Next(ns, S), nil, "everything answered")
end)

test("a 0 while the companion is still fetching is asked again at the covers pace", function()
    local ns, S = Searched(2, 3)
    Next(ns, S)
    WowStub.SetTime(101)
    local req = Next(ns, S)
    S.MarkAsked(GetTime(), req)
    S.Apply(CoversList(2, 0, 2, { 5, 0, 0 }))
    assertEqual(ns.State.Get().search.rows[1].art, 5)
    assertEqual(ns.State.Get().search.rows[2].art, nil, "not final")
    assertEqual(Next(ns, S), nil, "the pace holds it back")
    WowStub.SetTime(101.5)
    local again = Next(ns, S)
    assertEqual(again.offset, 1, "from the first row still unknown")
end)

test("a new set restarts the covers clock", function()
    local ns, S = Searched(2, 3)
    Next(ns, S)
    WowStub.SetTime(101)
    assertEqual(Next(ns, S).kind, P.LIST_SEARCH_COVERS)
    ns.State.Set({ searchRev = 3 })
    Ask(ns, S, function(r) return ResultList(3, r.offset, 3, Rows(1, 3)) end)
    assertEqual(Next(ns, S), nil, "fresh set: waiting")
    WowStub.SetTime(101.8)
    assertEqual(Next(ns, S).kind, P.LIST_SEARCH_COVERS)
end)

test("covers are not asked for past a limit per set", function()
    local ns, S = Searched(2, 3)
    Next(ns, S)
    WowStub.SetTime(101)
    for i = 1, 12 do
        local req = Next(ns, S)
        assert(req, "ask " .. i)
        S.MarkAsked(GetTime(), req)
        S.Apply(CoversList(2, 0, 3, { 0, 0, 0 }))
        WowStub.SetTime(101 + i)
    end
    assertEqual(Next(ns, S), nil, "given up")
end)

test("a hidden window resets the covers clock and asks nothing", function()
    local ns, S = Searched(2, 3)
    WowStub.SetTime(101)
    assertEqual(Next(ns, S, false), nil)
    assertEqual(Next(ns, S), nil, "the clock starts again when it is shown")
end)

test("an album opens its songs, which are asked for and paged near the end", function()
    local ns, S = Searched(2, 3, P.ROW_ALBUM)
    assertEqual(S.Open(1), true)
    local open = ns.State.Get().search.open
    assertEqual(open.item, 1)
    assertEqual(open.name, "N2")
    assertEqual(open.status, "loading")
    local req = Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 60, 18) end)
    assertEqual(req.kind, P.LIST_SEARCH_TRACKS, "kind")
    assertEqual(req.item, 1, "item")
    assertEqual(req.offset, 0, "from the top")
    assertEqual(#ns.State.Get().search.open.rows, 18)
    S.SetLastVisible(10)
    local more = Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 60, 18) end)
    assertEqual(more.offset, 18, "next page")
    assertEqual(#ns.State.Get().search.open.rows, 36)
end)

test("an opened list that is complete is not asked for again, and covers are not asked while it is open", function()
    local ns, S = Searched(2, 3, P.ROW_PLAYLIST)
    S.Open(0)
    Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 4, 4) end)
    WowStub.SetTime(105)
    assertEqual(Next(ns, S), nil)
    S.Back()
    assertEqual(ns.State.Get().search.open, nil, "closed locally")
    WowStub.SetTime(106)
    assertEqual(Next(ns, S), nil, "the results are on screen again: the clock starts")
    WowStub.SetTime(107)
    assertEqual(Next(ns, S).kind, P.LIST_SEARCH_COVERS, "covers again with the results shown")
end)

test("only albums and playlists open, and only rows that exist", function()
    local ns, S = Searched(2, 3, P.ROW_SONG)
    local ok = S.Open(0)
    assertEqual(ok, false, "a song has no list")
    assertEqual(ns.State.Get().search.open, nil)
    assertEqual(S.Open(9), false)
end)

test("back from an opened list sends nothing; back from an artist page asks the companion", function()
    local ns, S = Searched(2, 3, P.ROW_ALBUM)
    S.Open(0)
    assertEqual(S.Back(), true)
    assertEqual(#sent, 1, "only the query was ever sent")
    local ns2, S2 = Searched(2, 3, P.ROW_ARTIST)
    assertEqual(S2.OpenArtist(1), true)
    assertEqual(sent[#sent].op, P.SEARCH_OP_ARTIST)
    assertEqual(sent[#sent].item, 1)
    local s = ns2.State.Get().search
    assertEqual(s.depth, 1, "an artist page")
    assertEqual(s.title, "N2", "named after the artist")
    assertEqual(s.status, "loading")
    ns2.State.Set({ searchRev = 3 })
    Ask(ns2, S2, function(r) return ResultList(3, r.offset, 2, Rows(1, 2)) end)
    assertEqual(S2.View(ns2.State.Get()).canGoBack, true)
    assertEqual(S2.Back(), true)
    assertEqual(sent[#sent].op, P.SEARCH_OP_BACK)
    assertEqual(ns2.State.Get().search.depth, 0)
    assertEqual(ns2.State.Get().search.status, "loading")
    ns2.State.Set({ searchRev = 4 })
    assertEqual(Next(ns2, S2).rev, 4, "the previous results come back as a new set")
    assertEqual(ns2.State.Get().search.depth, 0, "depth survives the new set")
    assertEqual(ns.State.Get().search.open, nil)
end)

test("only an artist row opens an artist page, and back with nowhere to go is refused", function()
    local ns, S = Searched(2, 3, P.ROW_SONG)
    assertEqual(S.OpenArtist(0), false)
    assertEqual(S.Back(), false)
    assertEqual(ns.State.Get().search.depth, 0)
end)

test("an artist page keeps its depth across a revision it is fetched for", function()
    local ns, S = Searched(2, 3, P.ROW_ARTIST)
    S.OpenArtist(0)
    ns.State.Set({ searchRev = 3 })
    Next(ns, S)
    assertEqual(ns.State.Get().search.depth, 1)
    assertEqual(ns.State.Get().search.title, "N1")
end)

test("play names the revision the rows came from; a refused control is passed on", function()
    local ns, S = Searched(2, 3)
    assertEqual(S.Play(1, nil, P.SEARCH_ACT_PLAY), true)
    local last = sent[#sent]
    assertEqual(last.rev, 2)
    assertEqual(last.item, 1)
    assertEqual(last.track, nil, "the row itself")
    assertEqual(last.action, P.SEARCH_ACT_PLAY)
    S.Play(0, 4, P.SEARCH_ACT_QUEUE)
    assertEqual(sent[#sent].track, 4)
    local ns2, S2 = Fresh(0)
    assertEqual(S2.Play(0, nil, P.SEARCH_ACT_PLAY), false, "no results yet")
    assertEqual(ns2.State.Get().search, nil)
    assertEqual(ns.State.Get().searchRev, 2)
end)

test("the view says what the window shows", function()
    local ns, S = Fresh(0)
    assertEqual(S.View(ns.State.Get()).mode, "idle")
    ns.State.Set({ canSearch = false })
    assertEqual(S.View(ns.State.Get()).mode, "none", "no extension")
    ns.State.Set({ canSearch = true })
    S.Submit("abba")
    local view = S.View(ns.State.Get())
    assertEqual(view.mode, "results")
    assertEqual(view.loading, true)
    assertEqual(view.query, "abba")
    ns.State.Set({ searchRev = 2 })
    Ask(ns, S, function(r) return ResultList(2, r.offset, 2, Rows(1, 2, P.ROW_ALBUM)) end)
    view = S.View(ns.State.Get())
    assertEqual(#view.rows, 2)
    assertEqual(view.loading, false)
    S.Open(0)
    view = S.View(ns.State.Get())
    assertEqual(view.mode, "detail")
    assertEqual(view.name, "N1")
    assertEqual(view.loading, true)
    assertEqual(view.canGoBack, true)
end)

test("Reset forgets the search", function()
    local ns, S = Searched(2, 3)
    S.Reset()
    assertEqual(ns.State.Get().search, nil)
    assertEqual(Next(ns, S), nil)
end)

test("search as I type: from 2 characters, only when on, not for what is shown", function()
    local _, S = Fresh(0)
    assertEqual(S.ShouldAutoSubmit(true, "ab", nil), true)
    assertEqual(S.ShouldAutoSubmit(true, "a", nil), false, "one character")
    assertEqual(S.ShouldAutoSubmit(true, " a ", nil), false, "spaces do not count")
    assertEqual(S.ShouldAutoSubmit(true, "\195\169\195\169", nil), true, "two characters of two bytes")
    assertEqual(S.ShouldAutoSubmit(true, "\195\169", nil), false, "one character of two bytes")
    assertEqual(S.ShouldAutoSubmit(false, "abba", nil), false, "off")
    assertEqual(S.ShouldAutoSubmit(nil, "abba", nil), false, "never set")
    assertEqual(S.ShouldAutoSubmit(true, "abba ", "abba"), false, "already searched")
    assertEqual(S.ShouldAutoSubmit(true, nil, nil), false, "no text")
end)
