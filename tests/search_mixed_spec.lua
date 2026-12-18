-- tests/search_mixed_spec.lua -- the dropdown's search in Spotify's own order: the
-- suggest operation (op 4), its `mixed` sets, the fallback for a companion that does
-- not know the operation, and what Enter and a picked line do with such a set.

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
        Search = function(op, item, text)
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

local function Rows(n, kind)
    local rows = {}
    for i = 1, n do rows[i] = { kind = kind or P.ROW_SONG, name = "N" .. i, sub = "S", count = 100 + i } end
    return rows
end

local function Next(ns, S)
    return S.NextRequest(GetTime(), ns.State.Get(), true, false)
end

local function Ask(ns, S, rev, n, kind)
    local req = Next(ns, S)
    assert(req, "a request was expected")
    S.MarkAsked(GetTime(), req)
    local list = { kind = P.LIST_SEARCH, status = P.LIST_OK, rev = rev, item = req.item, offset = req.offset,
        total = n, rows = Rows(n, kind) }
    local ok, why = S.Apply(list)
    assert(ok, tostring(why))
end

-- The companion answers a typed search: announces `rev`, gives `n` rows.
local function Answered(ns, S, text, rev, n, kind)
    assertEqual(S.Submit(text, nil, true), true, "typed submit")
    ns.State.Set({ searchRev = rev })
    Ask(ns, S, rev, n or 3, kind)
end

-- What an older companion does: ignores the suggest operation, never moves the revision.
local function Fallback(ns, S, text)
    assertEqual(S.Submit(text, nil, true), true, "typed submit")
    WowStub.SetTime(GetTime() + 10)
    assertEqual(Next(ns, S), nil, "nothing to ask for yet")
end

test("a typed search sends the suggest operation and its set is mixed", function()
    local ns, S = Fresh(0)
    assertEqual(S.Submit("abba", nil, true), true, "submit")
    assertEqual(#sent, 1, "one command")
    assertEqual(sent[1].op, P.SEARCH_OP_SUGGEST, "op 4")
    assertEqual(sent[1].text, "abba", "text")
    assertEqual(ns.State.Get().suggest.mixed, true, "mixed from the start")
end)

test("a mixed set stays mixed as rows arrive and when its revision is re-announced", function()
    local ns, S = Fresh(0)
    Answered(ns, S, "abba", 4, 3)
    assertEqual(ns.State.Get().suggest.status, "ok", "ok")
    assertEqual(ns.State.Get().suggest.mixed, true, "mixed with rows")
    ns.State.Set({ searchRev = 5 })
    Next(ns, S)
    assertEqual(ns.State.Get().suggest.mixed, true, "mixed after the companion moved on")
end)

test("a search asked for outright is not mixed", function()
    local ns, S = Fresh(0)
    S.Submit("abba")
    assertEqual(sent[1].op, P.SEARCH_OP_QUERY, "plain query")
    assertEqual(ns.State.Get().search.mixed, nil, "not mixed")
end)

test("a suggest command that never moves the revision is sent again once as a plain query", function()
    local ns, S = Fresh(0)
    Fallback(ns, S, "abba")
    assertEqual(#sent, 2, "sent again")
    assertEqual(sent[2].op, P.SEARCH_OP_QUERY, "as a plain query")
    assertEqual(sent[2].text, "abba", "the same text")
    local g = ns.State.Get().suggest
    assertEqual(g.query, "abba", "a set for it begins")
    assertEqual(g.status, "loading", "loading")
    assertEqual(g.mixed, nil, "not mixed")
    assertEqual(ns.State.Get().searchNotice or 0, 0, "no notice")
    ns.State.Set({ searchRev = 2 })
    Ask(ns, S, 2, 3)
    assertEqual(ns.State.Get().suggest.status, "ok", "the plain answer fills the set")
end)

test("typed searches after the fallback use the plain query", function()
    local ns, S = Fresh(0)
    Fallback(ns, S, "abba")
    ns.State.Set({ searchRev = 2 })
    Ask(ns, S, 2, 3)
    sent = {}
    S.Submit("abbas", nil, true)
    assertEqual(#sent, 1, "one command")
    assertEqual(sent[1].op, P.SEARCH_OP_QUERY, "plain")
    assertEqual(ns.State.Get().suggest.mixed, nil, "not mixed")
end)

test("a plain query that is lost too still ends the typed search without a notice", function()
    local ns, S = Fresh(0)
    Fallback(ns, S, "abba")
    WowStub.SetTime(GetTime() + 10)
    Next(ns, S)
    assertEqual(ns.State.Get().suggest, nil, "ended")
    assertEqual(#sent, 2, "not sent a third time")
    assertEqual(ns.State.Get().searchNotice or 0, 0, "no notice")
end)

test("Reset forgets that the operation is not understood", function()
    local ns, S = Fresh(0)
    Fallback(ns, S, "abba")
    S.Reset()
    sent = {}
    S.Submit("abba", nil, true)
    assertEqual(sent[1].op, P.SEARCH_OP_SUGGEST, "suggest again")
    assertEqual(ns.State.Get().suggest.mixed, true, "mixed again")
end)

test("Enter with the text of a mixed set sends a plain query and does not promote it", function()
    local ns, S = Fresh(0)
    Answered(ns, S, "abba", 4, 3)
    sent = {}
    assertEqual(S.Submit("abba"), true, "submit")
    assertEqual(#sent, 1, "one command")
    assertEqual(sent[1].op, P.SEARCH_OP_QUERY, "plain query")
    assertEqual(ns.State.Get().suggest, nil, "suggest cleared")
    assertEqual(ns.State.Get().search.query, "abba", "the window's search begins")
    assertEqual(ns.State.Get().search.mixed, nil, "not mixed")
    assertEqual(ns.State.Get().search.status, "loading", "loading")
end)

test("Enter with the text of a mixed set still loading sends a plain query too", function()
    local ns, S = Fresh(0)
    S.Submit("abba", nil, true)
    sent = {}
    S.Submit("abba")
    assertEqual(sent[1].op, P.SEARCH_OP_QUERY, "plain query")
    assertEqual(ns.State.Get().suggest, nil, "cleared")
end)

test("Enter with the text of a plain typed set promotes it, as before", function()
    local ns, S = Fresh(0)
    Fallback(ns, S, "abba")
    ns.State.Set({ searchRev = 2 })
    Ask(ns, S, 2, 3)
    local g = ns.State.Get().suggest
    sent = {}
    assertEqual(S.Submit("abba"), true, "submit")
    assertEqual(#sent, 0, "no command")
    assertEqual(ns.State.Get().search, g, "promoted")
end)

test("a pick promotes a mixed set, which then acts as the window's set", function()
    local ns, S = Fresh(0)
    Answered(ns, S, "abba", 4, 3)
    assertEqual(S.Promote(), true, "promoted")
    local s = ns.State.Get().search
    assertEqual(s.mixed, true, "search.mixed")
    assertEqual(ns.State.Get().suggest, nil, "suggest cleared")
    sent = {}
    assertEqual(S.Play(1, nil, P.SEARCH_ACT_PLAY), true, "play acts on it")
    assertEqual(sent[1].rev, 4, "its revision")
    assertEqual(sent[1].item, 1, "its position")
    assertEqual(S.View(ns.State.Get()).mixed, true, "the view says mixed")
end)

test("a mixed set opened under an album or playlist stays mixed", function()
    local ns, S = Fresh(0)
    Answered(ns, S, "abba", 4, 3, P.ROW_ALBUM)
    S.Promote()
    assertEqual(S.Open(0), true, "open")
    assertEqual(ns.State.Get().search.mixed, true, "still mixed")
end)

test("Back from an artist's page returns to the mixed set it came from", function()
    local ns, S = Fresh(0)
    Answered(ns, S, "abba", 4, 3, P.ROW_ARTIST)
    S.Promote()
    assertEqual(S.OpenArtist(0), true, "open the artist")
    local page = ns.State.Get().search
    assertEqual(page.depth, 1, "the artist's page")
    assertEqual(S.View(ns.State.Get()).mixed, false, "the page is not a mixed set")
    ns.State.Set({ searchRev = 5 })
    Ask(ns, S, 5, 2, P.ROW_SONG)
    sent = {}
    assertEqual(S.Back(), true, "back")
    assertEqual(sent[1].op, P.SEARCH_OP_BACK, "back sent")
    assertEqual(ns.State.Get().search.depth, 0, "depth 0")
    assertEqual(ns.State.Get().search.mixed, true, "the mixed set again")
end)

test("a plain set is not mixed when the player goes back to it", function()
    local ns, S = Fresh(0)
    S.Submit("abba")
    ns.State.Set({ searchRev = 3 })
    Ask(ns, S, 3, 3, P.ROW_ARTIST)
    assertEqual(S.OpenArtist(0), true, "open the artist")
    ns.State.Set({ searchRev = 4 })
    Ask(ns, S, 4, 2, P.ROW_SONG)
    S.Back()
    assertEqual(ns.State.Get().search.mixed, nil, "not mixed")
end)

-- ---- a typed search is fetched whatever window is on show ----

local function NextHidden(ns, S)
    return S.NextRequest(GetTime(), ns.State.Get(), false, false)
end

test("the rows of a typed search are asked for while no search page or window is on show", function()
    local ns, S = Fresh(0)
    S.Submit("abba", nil, true)
    ns.State.Set({ searchRev = 3 })
    local req = NextHidden(ns, S)
    assert(req, "the first rows page is asked for")
    assertEqual(req.kind, P.LIST_SEARCH, "result rows")
    assertEqual(req.item, P.NO_ROW_ART, "the game draws from places")
    S.MarkAsked(GetTime(), req)
    assertEqual(S.Apply({ kind = P.LIST_SEARCH, status = P.LIST_OK, rev = 3, item = P.NO_ROW_ART, offset = 0, total = 3,
        rows = Rows(3) }), true, "answered")
    assertEqual(ns.State.Get().suggest.status, "ok", "the dropdown has its lines")
    WowStub.SetTime(GetTime() + 5)
    assertEqual(NextHidden(ns, S), nil, "nothing more: no covers, no songs, no second page")
end)

test("a lost suggest command falls back to the plain query with no window on show", function()
    local ns, S = Fresh(0)
    S.Submit("abba", nil, true)
    WowStub.SetTime(GetTime() + 10)
    assertEqual(NextHidden(ns, S), nil, "nothing to ask for yet")
    assertEqual(#sent, 2, "sent again")
    assertEqual(sent[2].op, P.SEARCH_OP_QUERY, "as a plain query")
end)

test("nothing is asked for after a typing session ends with no window on show", function()
    local ns, S = Fresh(0)
    Answered(ns, S, "abba", 3, 3)
    S.Restore()
    ns.State.Set({ searchRev = 4 })
    assertEqual(NextHidden(ns, S), nil, "restored: the dropped set is not fetched")
    local ns2, S2 = Fresh(0)
    Answered(ns2, S2, "abba", 3, 3)
    S2.Promote()
    ns2.State.Set({ searchRev = 3 })
    assertEqual(NextHidden(ns2, S2), nil, "promoted: the window's own business")
end)

-- ---- an older companion is learned from any batch that includes the suggest command ----

test("type then Enter with an older companion is not paid for again and again", function()
    local ns, S = Fresh(0)
    S.Submit("abba", nil, true)
    WowStub.SetTime(GetTime() + 1)
    S.Submit("abba") -- Enter: the suggest command was already shown, so the plain query follows it
    assertEqual(sent[2].op, P.SEARCH_OP_QUERY, "a plain query")
    ns.State.Set({ searchRev = 1 }) -- the older companion acted on the plain query only
    assertEqual(Next(ns, S), nil, "the change is seen")
    WowStub.SetTime(GetTime() + 1.6)
    local req = Next(ns, S)
    assert(req, "the results are asked for well inside the long wait")
    assertEqual(req.kind, P.LIST_SEARCH, "the window's rows")
end)

test("that batch teaches the session that operation 4 is not understood", function()
    local ns, S = Fresh(0)
    S.Submit("abba", nil, true)
    WowStub.SetTime(GetTime() + 1)
    S.Submit("abba")
    ns.State.Set({ searchRev = 1 })
    Next(ns, S)
    WowStub.SetTime(GetTime() + 1.6)
    Next(ns, S)
    sent = {}
    S.Submit("abbas", nil, true)
    assertEqual(sent[1].op, P.SEARCH_OP_QUERY, "later typed searches use the plain query at once")
    assertEqual(ns.State.Get().suggest.mixed, nil, "not mixed")
end)

test("a click away after typing teaches it too", function()
    local ns, S = Fresh(0)
    S.Submit("abba")
    ns.State.Set({ searchRev = 2 })
    Ask(ns, S, 2, 3)
    S.Submit("abbas", nil, true) -- shown on the strip, never answered
    WowStub.SetTime(GetTime() + 1)
    S.Restore()
    ns.State.Set({ searchRev = 3 })
    Next(ns, S)
    WowStub.SetTime(GetTime() + 1.6)
    Next(ns, S)
    sent = {}
    S.Submit("abbas", nil, true)
    assertEqual(sent[1].op, P.SEARCH_OP_QUERY, "plain from now on")
end)

test("a companion that answers both commands is not taken for an older one", function()
    local ns, S = Fresh(0)
    S.Submit("abba", nil, true)
    WowStub.SetTime(GetTime() + 1)
    S.Submit("abba")
    ns.State.Set({ searchRev = 2 })
    Next(ns, S)
    ns.State.Set({ searchRev = 3 })
    Next(ns, S)
    WowStub.SetTime(GetTime() + 5)
    Next(ns, S)
    sent = {}
    S.Submit("abbas", nil, true)
    assertEqual(sent[1].op, P.SEARCH_OP_SUGGEST, "still the suggest operation")
end)

test("two revisions seen in one state are two answers, not one", function()
    local ns, S = Fresh(0)
    S.Submit("abba", nil, true)
    WowStub.SetTime(GetTime() + 1)
    S.Submit("abba")
    ns.State.Set({ searchRev = 3 }) -- both bumps between two looks
    Next(ns, S)
    WowStub.SetTime(GetTime() + 5)
    Next(ns, S)
    sent = {}
    S.Submit("abbas", nil, true)
    assertEqual(sent[1].op, P.SEARCH_OP_SUGGEST, "still the suggest operation")
end)
