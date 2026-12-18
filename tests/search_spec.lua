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
            local withdrawn = ns.Link.Controls.withdrawn or 0
            ns.Link.Controls.withdrawn = nil
            return true, withdrawn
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
        local list = answer(req)
        if list.kind == P.LIST_SEARCH then list.item = req.item end
        local ok, why = S.Apply(list)
        assert(ok, tostring(why))
    end
    return req
end

-- Submits "abba", lets the companion announce `rev` and loads `n` result rows.
local function Searched(rev, n, kind, typed)
    local ns, S = Fresh(0)
    assertEqual(S.Submit("abba", nil, typed), true, "submit")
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

test("a command that never answers falls back to the set the companion holds, with a notice", function()
    local ns, S = Searched(2, 3)
    S.Submit("zzzz")
    WowStub.SetTime(103.9)
    assertEqual(Next(ns, S), nil, "still waiting")
    assertEqual(ns.State.Get().searchNotice, 0, "no notice yet")
    WowStub.SetTime(104)
    local req = Next(ns, S)
    local s = ns.State.Get().search
    assertEqual(s.query, "abba", "the label of the set held")
    assertEqual(s.rev, 2, "the set the companion holds")
    assertEqual(s.status, "loading", "fetched again")
    assertEqual(ns.State.Get().searchNotice, 1, "one notice")
    assertEqual(req.rev, 2, "the rows of that set are asked for")
    assertEqual(req.kind, P.LIST_SEARCH)
    assertEqual(Next(ns, S, true, true), nil)
    Next(ns, S)
    assertEqual(ns.State.Get().searchNotice, 1, "the notice is said once")
end)

test("a lost first search goes back to idle with a notice", function()
    local ns, S = Fresh(0)
    S.Submit("abba")
    WowStub.SetTime(104)
    assertEqual(Next(ns, S), nil)
    assertEqual(S.View(ns.State.Get()).mode, "idle")
    assertEqual(ns.State.Get().searchNotice, 1)
end)

test("a lost Back returns to the artist page it came from", function()
    local ns, S = Searched(2, 2, P.ROW_ARTIST)
    S.OpenArtist(1)
    ns.State.Set({ searchRev = 3 })
    Ask(ns, S, function(r) return ResultList(3, r.offset, 1, Rows(1, 1)) end)
    assertEqual(ns.State.Get().search.depth, 1)
    S.Back()
    WowStub.SetTime(104)
    Next(ns, S)
    local s = ns.State.Get().search
    assertEqual(s.depth, 1, "still the artist page")
    assertEqual(s.title, "N2", "its name")
    assertEqual(s.rev, 3)
end)

test("a lost artist command returns to the results", function()
    local ns, S = Searched(2, 2, P.ROW_ARTIST)
    S.OpenArtist(1)
    WowStub.SetTime(104)
    Next(ns, S)
    local s = ns.State.Get().search
    assertEqual(s.depth, 0)
    assertEqual(s.title, nil)
    assertEqual(s.query, "abba")
end)

test("a failed state followed by no set at all returns to idle", function()
    local ns, S = Fresh(0)
    S.Submit("abba")
    ns.State.Set({ searchRev = 2 })
    Ask(ns, S, function(r) return ResultList(2, r.offset, 0, {}, P.LIST_FAILED) end)
    assertEqual(S.View(ns.State.Get()).failed, true)
    ns.State.Set({ searchRev = 0 })
    Next(ns, S)
    assertEqual(S.View(ns.State.Get()).mode, "idle")
    assertEqual(S.View(ns.State.Get()).failed, false)
end)

test("overlapping submits: only the revision after the last command is shown", function()
    local ns, S = Fresh(5)
    S.Submit("ab")
    S.Submit("abc")
    ns.State.Set({ searchRev = 6 })
    assertEqual(Next(ns, S), nil, "the first query's set is not fetched")
    assertEqual(S.View(ns.State.Get()).loading, true)
    assertEqual(S.View(ns.State.Get()).query, "abc")
    ns.State.Set({ searchRev = 7 })
    local req = Next(ns, S)
    assertEqual(req.rev, 7)
    assertEqual(ns.State.Get().search.query, "abc")
end)

test("three overlapping submits wait for the third revision", function()
    local ns, S = Fresh(5)
    S.Submit("ab") S.Submit("abc") S.Submit("abcd")
    ns.State.Set({ searchRev = 6 })
    assertEqual(Next(ns, S), nil)
    ns.State.Set({ searchRev = 7 })
    assertEqual(Next(ns, S), nil)
    ns.State.Set({ searchRev = 8 })
    assertEqual(Next(ns, S).rev, 8)
end)

test("a superseded submit is not waited for", function()
    local ns, S = Fresh(5)
    S.Submit("ab")
    ns.Link.Controls.withdrawn = 1 -- the session dropped the first before it was shown
    S.Submit("abc")
    ns.State.Set({ searchRev = 6 })
    assertEqual(Next(ns, S).rev, 6)
end)

test("when fewer revisions come than commands, the last one is used after the wait", function()
    local ns, S = Fresh(5)
    S.Submit("ab")
    S.Submit("abc") -- the first never reached the strip, but the session did not say so
    ns.State.Set({ searchRev = 6 })
    assertEqual(Next(ns, S), nil)
    WowStub.SetTime(103.9)
    assertEqual(Next(ns, S), nil)
    WowStub.SetTime(104)
    assertEqual(Next(ns, S).rev, 6)
    assertEqual(ns.State.Get().searchNotice, 0, "not a lost command")
end)

test("the wait steps: one, two and a lost command", function()
    local S = select(2, Fresh(5))
    local p = S.NewPending(5, 100)
    local v, q = S.Step(p, 101, 5)
    assertEqual(v, "wait")
    v = S.Step(q, 101.5, 6)
    assertEqual(v, "settled", "one command, one revision")
    p = S.AddCommand(S.NewPending(5, 100), 100, 0)
    v, q = S.Step(p, 100.5, 6)
    assertEqual(v, "wait", "two commands, one revision")
    v = S.Step(q, 100.6, 7)
    assertEqual(v, "settled")
    p = S.AddCommand(S.NewPending(5, 100), 100, 1)
    assertEqual(S.Step(p, 100.5, 6), "settled", "superseded")
    assertEqual(S.Step(S.NewPending(5, 100), 104, 5), "lost")
end)

test("a typed pipe is read back once, and shown escaped once", function()
    local ns, S = Fresh(0)
    assertEqual(S.Unescape("a||b", true), "a|b")
    assertEqual(S.Unescape("a||b", false), "a||b")
    S.Submit("a||b", true)
    assertEqual(sent[1].text, "a|b")
    assertEqual(ns.State.Get().search.query, "a|b")
end)

test("typing below two characters clears what is shown", function()
    local _, S = Fresh(0)
    assertEqual(S.AutoAction(true, "a", "abba"), "clear")
    assertEqual(S.AutoAction(true, "", "abba"), "clear")
    assertEqual(S.AutoAction(true, "", nil), nil, "nothing shown")
    assertEqual(S.AutoAction(true, "ab", "abba"), "submit")
    assertEqual(S.AutoAction(false, "a", "abba"), nil, "setting off")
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

test("covers of a search the user asked for outright are asked after 0.1 s on screen", function()
    local ns, S = Searched(2, 5)
    assertEqual(Next(ns, S), nil, "the clock starts when the set is first seen")
    WowStub.SetTime(GetTime() + 0.05)
    assertEqual(Next(ns, S), nil, "not yet")
    WowStub.SetTime(GetTime() + 0.06)
    assertEqual(Next(ns, S).kind, P.LIST_SEARCH_COVERS, "kind")
end)

test("covers of a typed search are not asked, and are asked from the first row once it is picked", function()
    local ns, S = Searched(2, 5, nil, true)
    WowStub.SetTime(105)
    assertEqual(Next(ns, S), nil, "typing asks for no covers, however long it rests")
    assertEqual(S.Promote(), true, "picked")
    assertEqual(Next(ns, S), nil, "the clock starts when the set is first seen")
    WowStub.SetTime(105.05)
    assertEqual(Next(ns, S), nil, "not yet")
    WowStub.SetTime(105.2)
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

-- Rows in the shape the decoder gives them: { file = , cell = }, from { file, cell } pairs.
local function Decoded(places)
    local rows = {}
    for i, p in ipairs(places) do rows[i] = { file = p[1], cell = p[2] } end
    return rows
end

local function PlacesAnswer(rev, offset, total, places, status)
    return { kind = P.LIST_SEARCH_COVERS, status = status or P.LIST_OK, rev = rev, item = P.ROW_PLACES,
        offset = offset, total = total, rows = Decoded(places), places = true }
end

test("search: the rows request is sent with NO_ROW_ART and never with SEARCH_WITH_COVERS", function()
    local ns, S = Fresh(0)
    assertEqual(S.Submit("abba"), true)
    ns.State.Set({ searchRev = 2 })
    local req = Next(ns, S)
    assertEqual(req.kind, P.LIST_SEARCH, "kind")
    assertEqual(req.item, P.NO_ROW_ART, "a set asked for outright")
    local typed, T = Fresh(0)
    assertEqual(T.Submit("abba", nil, true), true)
    typed.State.Set({ searchRev = 2 })
    assertEqual(Next(typed, T).item, P.NO_ROW_ART, "a set typed while previewing")
    assertEqual(P.NO_ROW_ART ~= P.SEARCH_WITH_COVERS, true, "not the old flag")
end)

test("search: covers request asks by place", function()
    local ns, S = Searched(2, 5)
    Next(ns, S)
    WowStub.SetTime(GetTime() + 0.2)
    local req = Next(ns, S)
    assertEqual(req.kind, P.LIST_SEARCH_COVERS, "kind")
    assertEqual(req.item, P.ROW_PLACES, "item")
end)

test("search: a places answer sets art and cell", function()
    local ns, S = Searched(2, 3)
    Next(ns, S)
    WowStub.SetTime(GetTime() + 0.2)
    local req = Next(ns, S)
    S.MarkAsked(GetTime(), req)
    assertEqual(S.Apply(PlacesAnswer(2, 0, 1, { { 7, 4 }, { 0, 0 }, { 8, 255 } })), true)
    local rows = ns.State.Get().search.rows
    assertEqual(rows[1].art, 7, "file")
    assertEqual(rows[1].cell, 4, "cell")
    assertEqual(rows[2].art, nil, "still being fetched: unknown")
    assertEqual(rows[2].cell, nil, "no cell")
    assertEqual(rows[3].art, 8, "file")
    assertEqual(rows[3].cell, 255, "whole file")
    assertEqual(rows[1].name, "N1", "the rest of the row is kept")
    WowStub.SetTime(GetTime() + 1)
    local again = Next(ns, S)
    assertEqual(again.offset, 1, "the unknown row is asked again")
    S.MarkAsked(GetTime(), again)
    assertEqual(S.Apply(PlacesAnswer(2, 1, 0, { { 0, 0 }, { 8, 255 } })), true)
    assertEqual(ns.State.Get().search.rows[2].art, 0, "file 0 with total 0 is final")
    assertEqual(ns.State.Get().search.rows[2].cell, nil, "no cell")
end)

test("search: an old-form answer is accepted", function()
    local ns, S = Searched(2, 3)
    Next(ns, S)
    WowStub.SetTime(GetTime() + 0.2)
    local req = Next(ns, S)
    assertEqual(req.item, P.ROW_PLACES, "asked by place")
    S.MarkAsked(GetTime(), req)
    assertEqual(S.Apply(CoversList(2, 0, 0, { 7, 0, 8 })), true)
    local rows = ns.State.Get().search.rows
    assertEqual(rows[1].art, 7, "file")
    assertEqual(rows[1].cell, nil, "cell implied")
    assertEqual(rows[2].art, 0, "no picture")
    assertEqual(rows[3].art, 8, "file")
    assertEqual(rows[3].cell, nil, "cell implied")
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

test("an opened list that is complete is not asked for again, nor its cover when it is known", function()
    local ns, S = Searched(2, 3, P.ROW_PLAYLIST)
    S.Open(0)
    Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 4, 4) end)
    ns.State.Get().search.rows[1].art = 4
    WowStub.SetTime(105)
    assertEqual(Next(ns, S), nil)
    S.Back()
    assertEqual(ns.State.Get().search.open, nil, "closed locally")
    WowStub.SetTime(106)
    assertEqual(Next(ns, S), nil, "the results are on screen again: the clock starts")
    WowStub.SetTime(107)
    assertEqual(Next(ns, S).kind, P.LIST_SEARCH_COVERS, "covers again with the results shown")
end)

-- An opened list whose own row has no cover yet.
local function OpenedWithoutCover()
    local ns, S = Searched(2, 3, P.ROW_ALBUM)
    assertEqual(S.Open(2), true)
    return ns, S
end

test("an opened list whose row has no cover asks for that cover once its songs are loaded", function()
    local ns, S = OpenedWithoutCover()
    assertEqual(Next(ns, S).kind, P.LIST_SEARCH_TRACKS, "the songs come first")
    Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 4, 4) end)
    assertEqual(Next(ns, S), nil, "the clock starts when the set is first seen")
    WowStub.SetTime(GetTime() + 0.2)
    local req = Next(ns, S)
    assertEqual(req.kind, P.LIST_SEARCH_COVERS, "kind")
    assertEqual(req.rev, 2, "rev")
    assertEqual(req.item, P.ROW_PLACES, "item")
    assertEqual(req.offset, 2, "the opened row alone")
    S.MarkAsked(GetTime(), req)
    assertEqual(S.Apply(CoversList(2, 2, 0, { 7 })), true)
    assertEqual(ns.State.Get().search.rows[3].art, 7, "the cover is kept on the row")
    assertEqual(ns.State.Get().search.rows[1].art, nil, "other rows are not asked for")
    assertEqual(Next(ns, S), nil, "answered: nothing more")
end)

test("an opened list asks for no cover when its row has one", function()
    local ns, S = OpenedWithoutCover()
    Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 4, 4) end)
    ns.State.Get().search.rows[3].art = 5
    WowStub.SetTime(GetTime() + 5)
    assertEqual(Next(ns, S), nil)
end)

test("an opened list asks for no cover past the limit of covers requests per set", function()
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
    ns.State.Get().search.rows[3].kind = P.ROW_ALBUM
    assertEqual(S.Open(2), true)
    Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 4, 4) end)
    WowStub.SetTime(GetTime() + 5)
    assertEqual(Next(ns, S), nil, "given up")
end)

test("an opened list asks for its cover at the covers pace", function()
    local ns, S = OpenedWithoutCover()
    Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 4, 4) end)
    Next(ns, S)
    WowStub.SetTime(GetTime() + 0.2)
    local req = Next(ns, S)
    S.MarkAsked(GetTime(), req)
    S.Apply(CoversList(2, 2, 1, { 0 }))
    assertEqual(Next(ns, S), nil, "still being fetched: the pace holds it back")
    WowStub.SetTime(GetTime() + 0.3)
    assertEqual(Next(ns, S).offset, 2, "asked again")
end)

test("an opened list that still wants a page asks for the page before the cover", function()
    local ns, S = OpenedWithoutCover()
    Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 60, 18) end)
    Next(ns, S)
    WowStub.SetTime(GetTime() + 5)
    S.SetLastVisible(18)
    local req = Next(ns, S)
    assertEqual(req.kind, P.LIST_SEARCH_TRACKS, "the page wins")
    assertEqual(req.offset, 18)
end)

test("only albums and playlists open, and only rows that exist", function()
    local ns, S = Searched(2, 3, P.ROW_SONG)
    local ok = S.Open(0)
    assertEqual(ok, false, "a song has no list")
    assertEqual(ns.State.Get().search.open, nil)
    assertEqual(S.Open(9), false)
end)

test("the releases of an artist's page open like an album, and an artist opens from an artist's page", function()
    for _, kind in ipairs({ P.ROW_SINGLE, P.ROW_COMPILATION, P.ROW_APPEARS_ON }) do
        local ns, S = Searched(2, 3, kind)
        assertEqual(S.Open(1), true, "kind " .. kind .. " opens")
        assertEqual(ns.State.Get().search.open.kind, kind, "and keeps its kind")
    end
    local ns, S = Searched(2, 3, P.ROW_ARTIST)
    assertEqual(S.OpenArtist(1), true)
    ns.State.Set({ searchRev = 3 })
    Ask(ns, S, function(r) return ResultList(3, r.offset, 2, Rows(1, 2, P.ROW_ARTIST)) end)
    assertEqual(S.OpenArtist(0), true, "a related artist opens")
    local s = ns.State.Get().search
    assertEqual(s.depth, 1, "still one step from the results")
    assertEqual(s.title, "N1", "under the new artist's name")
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

test("search as I type is on unless the saved variables say false, and off before they load", function()
    local _, S = Fresh(0)
    assertEqual(S.AsYouTypeOn({}), true, "key never set")
    assertEqual(S.AsYouTypeOn({ searchAsYouType = false }), false, "explicit false")
    assertEqual(S.AsYouTypeOn({ searchAsYouType = true }), true, "explicit true")
    assertEqual(S.AsYouTypeOn(nil), false, "saved variables not loaded")
    assertEqual(S.AsYouTypeOn("x"), false, "not a table")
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

test("RestoreOpen puts an opened list back inside the same result set, sending nothing", function()
    local ns, S = Searched(2, 3, P.ROW_ALBUM)
    S.Open(1)
    local held = ns.State.Get().search.open
    S.Back()
    assertEqual(ns.State.Get().search.open, nil, "closed")
    local before = #sent
    assertEqual(S.RestoreOpen(held, 2), true, "restored")
    assertEqual(ns.State.Get().search.open, held, "the same table")
    assertEqual(#sent, before, "no command")
end)

test("RestoreOpen refuses another set, a missing row or a row that is not the same", function()
    local ns, S = Searched(2, 3, P.ROW_ALBUM)
    S.Open(1)
    local held = ns.State.Get().search.open
    S.Back()
    assertEqual(S.RestoreOpen(held, 3), false, "the revision moved")
    assertEqual(S.RestoreOpen({ item = 9, name = "N10", sub = "S", kind = P.ROW_ALBUM, rows = {}, total = 0 }, 2),
        false, "no such row")
    assertEqual(S.RestoreOpen({ item = 1, name = "Other", sub = "S", kind = P.ROW_ALBUM, rows = {}, total = 0 }, 2),
        false, "name changed")
    assertEqual(ns.State.Get().search.open, nil, "nothing changed")
end)

-- The id of a song of the results, asked for by a caller outside the window.
local function IdAnswer(rev, req, status, id)
    return { kind = P.LIST_SEARCH_TRACK_ID, status = status or P.LIST_OK, rev = rev, item = req.item,
        offset = req.offset, total = 0, rows = id and { id } or {} }
end

test("TrackID asks at once, ahead of other requests, and hands over the id", function()
    local ns, S = Searched(2, 3)
    local got, calls = "unset", 0
    local before = pokes
    S.TrackID(1, nil, function(id) got, calls = id, calls + 1 end)
    assertEqual(pokes > before, true, "poked")
    local req = Next(ns, S)
    assertEqual(req.kind, P.LIST_SEARCH_TRACK_ID, "kind")
    assertEqual(req.rev, 2, "rev")
    assertEqual(req.item, 1, "item")
    assertEqual(req.offset, 0, "a row that is the song sends offset 0")
    assertEqual(Next(ns, S, false) ~= nil, true, "asked with the window hidden too")
    assertEqual(Next(ns, S, true, true), nil, "not while another request is busy")
    S.MarkAsked(GetTime(), req)
    assertEqual(S.Apply(IdAnswer(2, req, P.LIST_OK, "4uLU6hMCjMI75M1A2tKUQC")), true, "applied")
    assertEqual(got, "4uLU6hMCjMI75M1A2tKUQC", "the id")
    assertEqual(calls, 1, "once")
    assertEqual(Next(ns, S) == nil or Next(ns, S).kind ~= P.LIST_SEARCH_TRACK_ID, true, "not asked again")
end)

test("TrackID of a song of an opened list sends the song index", function()
    local ns, S = Searched(2, 3, P.ROW_ALBUM)
    local got = "unset"
    S.TrackID(2, 7, function(id) got = id end)
    local req = Next(ns, S)
    assertEqual(req.item, 2, "item")
    assertEqual(req.offset, 7, "offset")
    S.MarkAsked(GetTime(), req)
    S.Apply(IdAnswer(2, req, P.LIST_OK, "4uLU6hMCjMI75M1A2tKUQC"))
    assertEqual(got, "4uLU6hMCjMI75M1A2tKUQC", "the id")
end)

test("TrackID gives nil at once without results or for a row that is not loaded", function()
    local _, S = Fresh(0)
    local got = "unset"
    S.TrackID(0, nil, function(id) got = id end)
    assertEqual(got, nil, "no search")
    local ns
    ns, S = Searched(2, 3)
    got = "unset"
    S.TrackID(5, nil, function(id) got = id end)
    assertEqual(got, nil, "row 5 is not loaded")
    got = "unset"
    S.TrackID(-1, nil, function(id) got = id end)
    assertEqual(got, nil, "negative row")
    assertEqual(Next(ns, S) == nil or Next(ns, S).kind ~= P.LIST_SEARCH_TRACK_ID, true, "nothing to ask")
end)

test("TrackID gives nil when the companion has no id, a failure or no set", function()
    for _, status in ipairs({ P.LIST_OK, P.LIST_FAILED, P.LIST_NONE }) do
        local ns, S = Searched(2, 3)
        local got = "unset"
        S.TrackID(0, nil, function(id) got = id end)
        local req = Next(ns, S)
        S.MarkAsked(GetTime(), req)
        S.Apply(IdAnswer(2, req, status, nil))
        assertEqual(got, nil, "status " .. status)
    end
end)

test("TrackID waits out a loading answer and asks again", function()
    local ns, S = Searched(2, 3)
    local got = "unset"
    S.TrackID(0, nil, function(id) got = id end)
    local req = Next(ns, S)
    S.MarkAsked(GetTime(), req)
    S.Apply(IdAnswer(2, req, P.LIST_LOADING, nil))
    assertEqual(got, "unset", "still waiting")
    assertEqual(Next(ns, S), nil, "not before the retry delay")
    WowStub.SetTime(GetTime() + 1)
    req = Next(ns, S)
    assertEqual(req.kind, P.LIST_SEARCH_TRACK_ID, "asked again")
end)

test("TrackID gives nil after the time limit", function()
    local ns, S = Searched(2, 3)
    local got, calls = "unset", 0
    S.TrackID(0, nil, function(id) got, calls = id, calls + 1 end)
    WowStub.SetTime(GetTime() + 19)
    assertEqual(Next(ns, S).kind, P.LIST_SEARCH_TRACK_ID, "still asked at 19 s")
    WowStub.SetTime(GetTime() + 2)
    local req = Next(ns, S)
    assertEqual(req == nil or req.kind ~= P.LIST_SEARCH_TRACK_ID, true, "given up")
    assertEqual(got, nil, "nil")
    assertEqual(calls, 1, "once")
end)

test("a second TrackID replaces the first, whose callback gets nil", function()
    local ns, S = Searched(2, 3)
    local first, second = "unset", "unset"
    S.TrackID(0, nil, function(id) first = id end)
    S.TrackID(1, nil, function(id) second = id end)
    assertEqual(first, nil, "the first was told")
    assertEqual(second, "unset", "the second waits")
    local req = Next(ns, S)
    assertEqual(req.item, 1, "the second is asked")
    S.MarkAsked(GetTime(), req)
    S.Apply(IdAnswer(2, req, P.LIST_OK, "4uLU6hMCjMI75M1A2tKUQC"))
    assertEqual(second, "4uLU6hMCjMI75M1A2tKUQC", "the second got the id")
end)

test("TrackID gives nil when the result set changes meanwhile", function()
    local ns, S = Searched(2, 3)
    local got = "unset"
    S.TrackID(0, nil, function(id) got = id end)
    ns.State.Set({ searchRev = 3 })
    Next(ns, S)
    assertEqual(got, nil, "the announced revision moved")
    -- An answer that names another revision is not taken for the id either.
    ns, S = Searched(2, 3)
    got = "unset"
    S.TrackID(0, nil, function(id) got = id end)
    local req = Next(ns, S)
    S.MarkAsked(GetTime(), req)
    S.Apply(IdAnswer(3, req, P.LIST_STALE, nil))
    assertEqual(got, nil, "stale answer")
    assertEqual(ns.State.Get().searchRev, 3, "the new revision is kept")
    -- A new query ends it.
    local _, S2 = Searched(2, 3)
    got = "unset"
    S2.TrackID(0, nil, function(id) got = id end)
    S2.Submit("other")
    assertEqual(got, nil, "a new search")
end)

test("a song id answer nobody waits for is ignored", function()
    local ns, S = Searched(2, 3)
    S.TrackID(0, nil, function() end)
    local req = Next(ns, S)
    S.MarkAsked(GetTime(), req)
    S.Reset()
    assertEqual(ns.State.Get().search, nil, "the search is gone")
    local ok = S.Apply(IdAnswer(2, req, P.LIST_OK, "4uLU6hMCjMI75M1A2tKUQC"))
    assertEqual(ok, false, "ignored")
end)

-- ---- Album pictures of the songs of an opened list ----------------------------------

local function SongList(rev, item, offset, total, files, status)
    return { kind = P.LIST_SEARCH_SONG_COVERS, status = status or P.LIST_OK, rev = rev, item = item,
        offset = offset, total = total, rows = files or {} }
end

local function Pics(count)
    local files = {}
    for i = 1, count do files[i] = { file = 2, cell = (i - 1) % 16 } end
    return files
end

-- Results of `kind` (a playlist by default) with result row 1 (item 0) open and
-- `loaded` of `total` songs loaded; the cover of that row is known.
local function OpenSongs(kind, loaded, total)
    local ns, S = Searched(2, 3, kind or P.ROW_PLAYLIST)
    ns.State.Get().search.rows[1].art = 4
    S.Open(0)
    Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, total, loaded) end)
    return ns, S
end

local function SongAsk(ns, S, answer, wait)
    WowStub.SetTime(GetTime() + (wait or 0.5))
    local req = Next(ns, S)
    assertEqual(req and req.kind, P.LIST_SEARCH_SONG_COVERS, "a song covers request is due")
    S.MarkAsked(GetTime(), req)
    if answer then assert(S.Apply(answer(req))) end
    return req
end

test("search song pictures are asked once the view has rested, for a playlist and never an album", function()
    local ns, S = OpenSongs(P.ROW_PLAYLIST, 40, 40)
    S.SetLastVisible(8)
    assertEqual(Next(ns, S), nil, "nothing before the view has rested")
    WowStub.SetTime(GetTime() + 0.5)
    local req = Next(ns, S)
    assertEqual(req.kind, P.LIST_SEARCH_SONG_COVERS, "kind")
    assertEqual(req.rev, 2, "revision")
    assertEqual(req.item, 0, "the opened result")
    assertEqual(req.offset, 0, "the first song without a picture")
    ns, S = OpenSongs(P.ROW_ALBUM, 40, 40)
    S.SetLastVisible(8)
    WowStub.SetTime(GetTime() + 1)
    assertEqual(Next(ns, S), nil, "an album")
end)

test("the opened row's own cover and the next page of songs go before the song pictures", function()
    local ns, S = Searched(2, 3, P.ROW_PLAYLIST)
    S.Open(0)
    Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 100, 50) end)
    S.SetLastVisible(40)
    WowStub.SetTime(GetTime() + 1)
    assertEqual(Next(ns, S).kind, P.LIST_SEARCH_TRACKS, "the page")
    ns, S = Searched(2, 3, P.ROW_PLAYLIST)
    S.Open(0)
    Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 40, 40) end)
    assertEqual(Next(ns, S), nil, "the clock of the set starts")
    S.SetLastVisible(8)
    WowStub.SetTime(GetTime() + 1)
    assertEqual(Next(ns, S).kind, P.LIST_SEARCH_COVERS, "the opened row's own cover")
end)

-- A page of songs is due (100 of 300 loaded, the view ends at `last`), 10 rows fit on screen.
local function PageDue(last)
    local ns, S = OpenSongs(P.ROW_PLAYLIST, 100, 300)
    S.SetViewRows(10)
    S.SetLastVisible(last)
    WowStub.SetTime(GetTime() + 1)
    return ns, S
end

test("a song pictures request for rows in view goes before a page that is not urgent", function()
    local ns, S = PageDue(70)
    local req = Next(ns, S)
    assertEqual(req.kind, P.LIST_SEARCH_SONG_COVERS, "the pictures first")
    assertEqual(req.offset, 60, "from the first row without one")
end)

test("after a song pictures request the due page goes next", function()
    local ns, S = PageDue(70)
    S.MarkAsked(GetTime(), Next(ns, S))
    WowStub.SetTime(GetTime() + 1)
    local req = Next(ns, S)
    assertEqual(req.kind, P.LIST_SEARCH_TRACKS, "the page")
    assertEqual(req.offset, 100, "after the loaded rows")
end)

test("a due page goes first when the first missing picture is ahead of the view", function()
    local ns, S = PageDue(70)
    S.MarkAsked(GetTime(), { kind = P.LIST_SEARCH_SONG_COVERS, rev = 2, item = 0, offset = 60 })
    assert(S.Apply(SongList(2, 0, 60, 300, Pics(10))))
    S.MarkAsked(GetTime(), { kind = P.LIST_SEARCH_TRACKS, rev = 2, item = 0, offset = 100 })
    WowStub.SetTime(GetTime() + 1)
    assertEqual(ns.State.Get().search.open.rows[70].art, 2, "the rows in view have pictures")
    local req = Next(ns, S)
    assertEqual(req.kind, P.LIST_SEARCH_TRACKS, "the page")
end)

test("a due page goes first when less than a screen of rows is loaded past the view", function()
    local ns, S = PageDue(95)
    local req = Next(ns, S)
    assertEqual(req.kind, P.LIST_SEARCH_TRACKS, "the page")
    assertEqual(req.offset, 100, "after the loaded rows")
end)

test("a search answer puts the pictures in new rows and marks the list", function()
    local ns, S = OpenSongs(P.ROW_PLAYLIST, 40, 40)
    S.SetLastVisible(8)
    local before = ns.State.Get().search.open
    SongAsk(ns, S, function(r) return SongList(2, r.item, r.offset, 0, Pics(3)) end)
    local open = ns.State.Get().search.open
    assertEqual(open.songArt, true, "marked")
    assertEqual(open.rows ~= before.rows, true, "a new rows table")
    assertEqual(before.rows[1].art, nil, "the old rows are untouched")
    assertEqual(open.rows[3].art, 2, "file")
    assertEqual(open.rows[3].cell, 2, "cell")
    assertEqual(open.rows[4].art, nil, "no answer yet")
    assertEqual(#open.rows, 40, "no row gained or lost")
    assertEqual(S.View(ns.State.Get()).songArt, true, "the view says so")
end)

test("a list without pictures says songArt false", function()
    local ns, S = OpenSongs(P.ROW_PLAYLIST, 10, 10)
    assertEqual(S.View(ns.State.Get()).songArt, false)
end)

test("a search answer for an older set, another list or a closed list changes nothing", function()
    local ns, S = OpenSongs(P.ROW_PLAYLIST, 40, 40)
    S.SetLastVisible(8)
    local held = ns.State.Get().search
    local req = SongAsk(ns, S)
    ns.State.Set({ searchRev = 3 })
    assertEqual(S.Apply(SongList(2, req.item, req.offset, 0, Pics(3))), false, "another set")
    ns.State.Set({ searchRev = 2 })
    assertEqual(ns.State.Get().search, held, "unchanged")
    S.MarkAsked(GetTime(), { kind = P.LIST_SEARCH_SONG_COVERS, rev = 2, item = 1, offset = 0 })
    assertEqual(S.Apply(SongList(2, 1, 0, 0, Pics(3))), true, "another list")
    assertEqual(ns.State.Get().search, held, "not painted")
    req = SongAsk(ns, S)
    S.Back()
    local closed = ns.State.Get().search
    assertEqual(S.Apply(SongList(2, req.item, req.offset, 0, Pics(3))), true, "after Back")
    assertEqual(ns.State.Get().search, closed, "nothing open to paint")
end)

test("a search answer with another status changes nothing and a stale one takes the new revision", function()
    local ns, S = OpenSongs(P.ROW_PLAYLIST, 40, 40)
    S.SetLastVisible(8)
    local held = ns.State.Get().search
    for _, status in ipairs({ P.LIST_LOADING, P.LIST_FAILED, P.LIST_NONE }) do
        local req = SongAsk(ns, S, nil, 4.1)
        assertEqual(S.Apply(SongList(2, req.item, req.offset, 0, nil, status)), true, "status " .. status)
        assertEqual(ns.State.Get().search, held, "unchanged")
    end
    local req = SongAsk(ns, S, nil, 4.1)
    assertEqual(S.Apply(SongList(5, req.item, req.offset, 0, nil, P.LIST_STALE)), true)
    assertEqual(ns.State.Get().searchRev, 5, "the revision to ask with next")
end)

test("a search companion answering loading is asked at a growing spacing; failed or none stops the asks", function()
    local function Times(status, seconds)
        local ns, S = OpenSongs(P.ROW_PLAYLIST, 40, 40)
        S.SetLastVisible(8)
        local times, start = {}, nil
        for _ = 1, math.floor(seconds / 0.05) do
            WowStub.SetTime(GetTime() + 0.05)
            local req = Next(ns, S)
            if req and req.kind == P.LIST_SEARCH_SONG_COVERS then
                start = start or GetTime()
                times[#times + 1] = GetTime() - start
                S.MarkAsked(GetTime(), req)
                assert(S.Apply(SongList(2, req.item, req.offset, 0, nil, status)))
            end
        end
        return times, ns, S
    end
    local times = Times(P.LIST_LOADING, 20)
    local want = { 0, 0.5, 1.5, 3.5, 7.5, 11.5, 15.5, 19.5 }
    assertEqual(#times, #want, "loading: number of asks")
    for i, w in ipairs(want) do
        assertEqual(math.abs(times[i] - w) < 0.06, true, "ask " .. i .. " at " .. times[i])
    end
    for _, status in ipairs({ P.LIST_FAILED, P.LIST_NONE }) do
        local t, ns, S = Times(status, 60)
        assertEqual(#t, ns.Link.SongCovers.MAX_UNANSWERED, "asks for status " .. status)
        assertEqual(Next(ns, S), nil, "stopped")
    end
end)

test("a silent companion stops being asked; one that says 'still being fetched' keeps being asked", function()
    local ns, S = OpenSongs(P.ROW_PLAYLIST, 40, 40)
    S.SetLastVisible(8)
    for _ = 1, ns.Link.SongCovers.MAX_UNANSWERED do SongAsk(ns, S) end
    WowStub.SetTime(GetTime() + 30)
    assertEqual(Next(ns, S), nil, "silent: no more asks")
    ns, S = OpenSongs(P.ROW_PLAYLIST, 40, 40)
    S.SetLastVisible(8)
    for _ = 1, ns.Link.SongCovers.MAX_UNANSWERED * 2 do
        SongAsk(ns, S, function(r)
            return SongList(2, r.item, r.offset, 3, { { file = 0, cell = 0 }, { file = 0, cell = 0 } })
        end, 4.1)
    end
end)

test("a search list reopened after Back gets its pictures back and asks for none of them", function()
    local ns, S = OpenSongs(P.ROW_PLAYLIST, 40, 40)
    S.SetLastVisible(8)
    SongAsk(ns, S, function(r) return SongList(2, r.item, r.offset, 0, Pics(40)) end)
    S.Back()
    S.Open(0)
    Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 40, 40) end)
    local open = ns.State.Get().search.open
    assertEqual(open.rows[1].art, 2, "recalled")
    assertEqual(open.rows[20].cell, 3, "with its cell")
    assertEqual(open.songArt, true, "marked again")
    S.SetLastVisible(8)
    WowStub.SetTime(GetTime() + 1)
    local req = Next(ns, S)
    assertEqual(req == nil or req.kind ~= P.LIST_SEARCH_SONG_COVERS, true, "nothing to ask")
end)

test("a search list loading page by page keeps its memo, a new set forgets it", function()
    local ns, S = OpenSongs(P.ROW_PLAYLIST, 50, 100)
    S.SetLastVisible(8)
    SongAsk(ns, S, function(r) return SongList(2, r.item, r.offset, 0, Pics(20)) end)
    S.SetLastVisible(50)
    Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 100, 40) end)
    assertEqual(ns.State.Get().search.open.rows[1].art, 2, "kept while a page came")
    S.Back()
    S.Open(0)
    Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 100, 40) end)
    assertEqual(ns.State.Get().search.open.rows[20].art, 2, "recalled from the first page")
    assertEqual(ns.State.Get().search.open.rows[21].art, nil, "and no further")
    S.Back()
    assertEqual(S.Submit("again"), true)
    ns.State.Set({ searchRev = 6 })
    Ask(ns, S, function(r) return ResultList(6, r.offset, 3, Rows(1, 3, P.ROW_PLAYLIST)) end)
    ns.State.Get().search.rows[1].art = 4
    S.Open(0)
    Ask(ns, S, function(r) return TracksList(6, r.item, r.offset, 100, 40) end)
    assertEqual(ns.State.Get().search.open.rows[1].art, nil, "nothing recalled for another set")
end)

test("SetViewRows widens the window of the song pictures asked", function()
    local ns, S = OpenSongs(P.ROW_PLAYLIST, 100, 100)
    S.SetViewRows(4)
    S.SetLastVisible(4)
    SongAsk(ns, S, function(r) return SongList(2, r.item, r.offset, 0, Pics(30)) end)
    SongAsk(ns, S, function(r) return SongList(2, r.item, r.offset, 0, Pics(14)) end)
    -- rows 1 to 44 are the window (last 4 plus a page ahead): all answered, so a view that rests asks nothing.
    WowStub.SetTime(GetTime() + 1)
    assertEqual(Next(ns, S), nil, "the narrow window is answered")
    S.SetViewRows(60)
    S.SetLastVisible(5)
    WowStub.SetTime(GetTime() + 1)
    local req = Next(ns, S)
    assertEqual(req.kind, P.LIST_SEARCH_SONG_COVERS, "a taller view reaches rows without pictures")
    assertEqual(req.offset, 44, "from the first row without one")
end)

test("one coalesced timer pokes the session once the view has rested", function()
    local _, S = OpenSongs(P.ROW_PLAYLIST, 40, 40)
    local timers = 0
    WowStub.AdvanceTime(0.1) -- timers left over from setting the set up
    pokes = 0
    local real = C_Timer.After
    C_Timer.After = function(seconds, fn) timers = timers + 1 return real(seconds, fn) end
    S.SetLastVisible(8)
    assertEqual(timers, 1, "one timer")
    WowStub.AdvanceTime(0.1)
    S.SetLastVisible(9)
    assertEqual(timers, 1, "a second change schedules nothing new")
    WowStub.AdvanceTime(0.15)
    assertEqual(pokes, 0, "not before the view rested")
    WowStub.AdvanceTime(0.3)
    assertEqual(pokes, 1, "poked once it had")
    C_Timer.After = real
end)

test("a picture that arrives while the open list is opened again or put back is shown", function()
    local ns, S = OpenSongs(P.ROW_PLAYLIST, 40, 40)
    S.SetLastVisible(8)
    local req = SongAsk(ns, S)
    assertEqual(S.Open(0), true, "the same row again")
    assertEqual(S.Apply(SongList(2, req.item, req.offset, 0, Pics(3))), true)
    assertEqual(ns.State.Get().search.open.rows[1].art, 2, "drawn after Open")
    ns, S = OpenSongs(P.ROW_PLAYLIST, 40, 40)
    S.SetLastVisible(8)
    req = SongAsk(ns, S)
    local held = ns.State.Get().search.open
    S.Back()
    assertEqual(S.RestoreOpen(held, 2), true)
    assertEqual(S.Apply(SongList(2, req.item, req.offset, 0, Pics(3))), true)
    assertEqual(ns.State.Get().search.open.rows[1].art, 2, "drawn after RestoreOpen")
    assertEqual(held.rows[1].art, nil, "the held rows are untouched")
end)

test("a held search list put back gets the pictures remembered for it", function()
    local ns, S = OpenSongs(P.ROW_PLAYLIST, 40, 40)
    S.SetLastVisible(8)
    local req = SongAsk(ns, S)
    local held = ns.State.Get().search.open
    S.Back()
    assertEqual(S.Apply(SongList(2, req.item, req.offset, 0, Pics(3))), true, "filed while closed")
    assertEqual(S.RestoreOpen(held, 2), true)
    local open = ns.State.Get().search.open
    assertEqual(open.rows[2].art, 2, "recalled")
    assertEqual(open.songArt, true, "marked")
    assertEqual(held.rows[2].art, nil, "the held table is untouched")
end)

test("an ok search answer that names no rows is not asked again in a tight loop and the asking stops", function()
    local ns, S = OpenSongs(P.ROW_PLAYLIST, 40, 40)
    S.SetLastVisible(8)
    local asks = 0
    for _ = 1, 600 do
        WowStub.SetTime(GetTime() + 0.05)
        local req = Next(ns, S)
        if req then
            assertEqual(req.kind, P.LIST_SEARCH_SONG_COVERS)
            asks = asks + 1
            S.MarkAsked(GetTime(), req)
            assert(S.Apply(SongList(2, req.item, req.offset, 0, {})))
        end
    end
    assertEqual(asks, ns.Link.SongCovers.MAX_UNANSWERED, "bounded over 30 seconds")
end)

test("a pending search answer slows the asking down", function()
    local ns, S = OpenSongs(P.ROW_PLAYLIST, 40, 40)
    S.SetLastVisible(8)
    SongAsk(ns, S, function(r) return SongList(2, r.item, r.offset, 3, { { file = 0, cell = 0 } }) end)
    WowStub.SetTime(GetTime() + 0.3)
    assertEqual(Next(ns, S), nil, "not at the first spacing")
    WowStub.SetTime(GetTime() + 0.25)
    assertEqual(Next(ns, S).kind, P.LIST_SEARCH_SONG_COVERS, "at the doubled one")
end)

test("two search windows refreshing in turn still let the pictures be asked", function()
    local ns, S = OpenSongs(P.ROW_PLAYLIST, 40, 40)
    S.SetLastVisible(8, "small")
    WowStub.SetTime(GetTime() + 0.1)
    S.SetLastVisible(20, "full")
    for _ = 1, 3 do
        WowStub.SetTime(GetTime() + 0.1)
        S.SetLastVisible(8, "small")
        S.SetLastVisible(20, "full")
    end
    WowStub.SetTime(GetTime() + 0.35)
    local req = Next(ns, S)
    assertEqual(req and req.kind, P.LIST_SEARCH_SONG_COVERS, "asked although the windows keep reporting")
    assertEqual(req.offset, 8, "for the window of the one that reported last")
end)

test("the count of unanswered asks is per list", function()
    local ns, S = OpenSongs(P.ROW_PLAYLIST, 40, 40)
    S.SetLastVisible(8)
    for _ = 1, ns.Link.SongCovers.MAX_UNANSWERED do SongAsk(ns, S) end
    WowStub.SetTime(GetTime() + 30)
    assertEqual(Next(ns, S), nil, "left alone")
    S.Back()
    ns.State.Get().search.rows[2].art = 4
    S.Open(1)
    Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 40, 40) end)
    S.SetLastVisible(8)
    WowStub.SetTime(GetTime() + 1)
    assertEqual(Next(ns, S).kind, P.LIST_SEARCH_SONG_COVERS, "asked again for the next list")
end)

test("a view that comes within the look-ahead of the end asks for the next page at once", function()
    local ns, S = Searched(2, 3, P.ROW_PLAYLIST)
    S.Open(0)
    Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 300, 100) end)
    pokes = 0
    S.SetLastVisible(10)
    assertEqual(pokes, 0, "far from the end: nothing")
    S.SetLastVisible(70)
    assertEqual(pokes, 1, "within the look-ahead: asked at once")
    S.SetLastVisible(72)
    assertEqual(pokes, 1, "still within it: not again")
end)

test("a result list that is complete or still loading is never poked for", function()
    local ns, S = Searched(2, 3, P.ROW_PLAYLIST)
    S.Open(0)
    pokes = 0
    S.SetLastVisible(1)
    S.SetLastVisible(50)
    assertEqual(ns.State.Get().search.open.status, "loading", "still loading")
    assertEqual(pokes, 0, "loading")
    Ask(ns, S, function(r) return TracksList(2, r.item, r.offset, 30, 30) end)
    pokes = 0
    S.SetLastVisible(1)
    S.SetLastVisible(30)
    assertEqual(pokes, 0, "complete")
end)

test("a rows answer echoing the no-picture item is shown, one echoing another item is not", function()
    local ns, S = Fresh(0)
    assertEqual(S.Submit("abba"), true, "submit")
    ns.State.Set({ searchRev = 5 })
    local req = Next(ns, S)
    assertEqual(req.item, P.NO_ROW_ART, "the item asked with")
    S.MarkAsked(GetTime(), req)
    local other = ResultList(5, 0, 2, Rows(1, 2))
    other.item = 0
    local ok = S.Apply(other)
    assertEqual(ok, false, "another item is not the answer asked for")
    assertEqual(#S.Live(ns.State.Get()).rows, 0, "nothing shown")
    local echoed = ResultList(5, 0, 2, Rows(1, 2))
    echoed.item = P.NO_ROW_ART
    ok = S.Apply(echoed)
    assertEqual(ok, true, "the echo of the item asked with is accepted")
    assertEqual(#S.Live(ns.State.Get()).rows, 2, "its rows are shown")
end)
