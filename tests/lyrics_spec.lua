-- tests/lyrics_spec.lua -- spec for addon/WoWify/Link/Lyrics.lua: what is asked
-- for next, how answers are folded into State. Pure logic: no frames, no strip.
-- The session is a stub that records pokes.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local P
local pokes

local function Fresh(rev)
    WowStub.Reset()
    WowStub.SetTime(100)
    local ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "State.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Lyrics.lua"))("WoWify", ns)
    P = ns.Link.Protocol
    pokes = 0
    ns.Link.Session = { Poke = function() pokes = pokes + 1 end }
    ns.State.Set({ connected = true, lyricsRev = rev or 0 })
    return ns, ns.Link.Lyrics
end

local function Lines(from, to, timed)
    local rows = {}
    for i = from, to do
        rows[#rows + 1] = { time = timed == false and 0 or i, text = "line " .. i }
    end
    return rows
end

local function Page(rev, offset, total, rows, status)
    return { kind = P.LIST_LYRICS, status = status or P.LIST_OK, rev = rev, item = 0, offset = offset,
        total = total, rows = rows or {} }
end

local function Next(ns, L, visible, busy)
    return L.NextRequest(GetTime(), ns.State.Get(), visible ~= false, busy == true)
end

-- Asks and answers in one go; returns the request.
local function Ask(ns, L, list)
    local req = Next(ns, L)
    assert(req, "a request was expected")
    L.MarkAsked(GetTime(), req)
    if list then
        local ok, reason = L.Apply(list(req))
        assert(ok, reason)
    end
    return req
end

test("lyrics are asked for only while wanted", function()
    local ns, L = Fresh(5)
    assertEqual(Next(ns, L, false), nil, "pane hidden")
    assertEqual(Next(ns, L, true, true), nil, "another request in flight")
    ns.db = { lyricsEnabled = false }
    assertEqual(Next(ns, L), nil, "setting off")
    ns.db = { lyricsEnabled = true }
    local req = Next(ns, L)
    assertEqual(req.kind, P.LIST_LYRICS, "kind")
    assertEqual(req.rev, 5, "the announced revision")
    assertEqual(req.item, 0, "item")
    assertEqual(req.offset, 0, "from the first line")
    ns.State.Set({ connected = false })
    assertEqual(Next(ns, L), nil, "link down")
    ns.State.Set({ connected = true, lyricsRev = 0 })
    assertEqual(Next(ns, L), nil, "no lyrics source")
end)

test("a missing database means lyrics are on", function()
    local ns, L = Fresh(5)
    assertEqual(ns.db, nil, "no db")
    assertEqual(Next(ns, L) ~= nil, true, "asked")
end)

test("nothing is asked while the demo runs, and its lyrics stay", function()
    local ns, L = Fresh(5)
    ns.Fixture = { IsRunning = function() return true end }
    local demo = { { time = 0, text = "demo" } }
    ns.State.Set({ lyrics = demo, lyricsStatus = ns.State.CLEAR })
    assertEqual(Next(ns, L), nil, "no request")
    ns.State.Set({ lyricsRev = 6 })
    L.Reset()
    assertEqual(ns.State.Get().lyrics, demo, "the demo's lines untouched")
    assertEqual(ns.State.Get().lyricsStatus, nil, "no status written")
end)

test("pages follow each other until every line is held", function()
    local ns, L = Fresh(5)
    assertEqual(ns.State.Get().lyricsStatus, "loading", "loading from the first state")
    local req = Ask(ns, L, function() return Page(5, 0, 5, Lines(1, 3)) end)
    assertEqual(req.offset, 0)
    local s = ns.State.Get()
    assertEqual(#s.lyrics, 3, "three held")
    assertEqual(s.lyricsStatus, "loading", "more to come")
    assertEqual(s.lyricsHeldRev, 5, "held revision")
    assertEqual(s.lyricsSynced, true, "synced")
    assertEqual(s.lyrics[2].time, 2, "time")
    assertEqual(s.lyrics[2].text, "line 2", "text")
    req = Ask(ns, L, function() return Page(5, 3, 5, Lines(4, 5)) end)
    assertEqual(req.offset, 3, "offset = lines held")
    s = ns.State.Get()
    assertEqual(#s.lyrics, 5, "all held")
    assertEqual(s.lyricsStatus, "ok", "done")
    assertEqual(Next(ns, L), nil, "nothing more is asked")
end)

test("a page replaces the lines as a whole", function()
    local ns, L = Fresh(5)
    Ask(ns, L, function() return Page(5, 0, 5, Lines(1, 3)) end)
    local before = ns.State.Get().lyrics
    Ask(ns, L, function() return Page(5, 3, 5, Lines(4, 5)) end)
    assertEqual(ns.State.Get().lyrics ~= before, true, "a new table")
    assertEqual(#before, 3, "the old one is not changed in place")
end)

test("lines stay while the pane is closed and reopened, with no fetch again", function()
    local ns, L = Fresh(5)
    Ask(ns, L, function() return Page(5, 0, 3, Lines(1, 3)) end)
    assertEqual(Next(ns, L, false), nil, "closed")
    assertEqual(#ns.State.Get().lyrics, 3, "kept")
    assertEqual(Next(ns, L, true), nil, "reopened: complete, nothing asked")
    -- A partial set resumes where it stopped.
    ns, L = Fresh(5)
    Ask(ns, L, function() return Page(5, 0, 6, Lines(1, 3)) end)
    assertEqual(Next(ns, L, false), nil, "closed")
    assertEqual(Next(ns, L, true).offset, 3, "resumes after the held lines")
end)

test("unsynced lyrics have every time at 0", function()
    local ns, L = Fresh(5)
    Ask(ns, L, function() return Page(5, 0, 3, Lines(1, 3, false)) end)
    assertEqual(ns.State.Get().lyricsSynced, false, "unsynced")
    assertEqual(ns.State.Get().lyricsStatus, "ok")
end)

test("an empty line is kept as a pause", function()
    local ns, L = Fresh(5)
    Ask(ns, L, function() return Page(5, 0, 2, { { time = 1, text = "a" }, { time = 2, text = "" } }) end)
    assertEqual(#ns.State.Get().lyrics, 2, "both held")
    assertEqual(ns.State.Get().lyrics[2].text, "", "empty")
end)

test("a new revision drops the lines at once and asks again", function()
    local ns, L = Fresh(5)
    Ask(ns, L, function() return Page(5, 0, 3, Lines(1, 3)) end)
    WowStub.AdvanceTime(0.01)
    pokes = 0
    ns.State.Set({ lyricsRev = 6 })
    local s = ns.State.Get()
    assertEqual(s.lyrics, nil, "lines gone with the state change")
    assertEqual(s.lyricsStatus, "loading", "loading")
    assertEqual(s.lyricsSynced, nil, "synced gone")
    assertEqual(s.lyricsHeldRev, 6, "held revision follows")
    WowStub.AdvanceTime(0.01)
    assertEqual(pokes, 1, "the session is asked to look again")
    local req = Next(ns, L)
    assertEqual(req.rev, 6, "the new revision")
    assertEqual(req.offset, 0, "from the first line")
end)

test("a revision of 0 says there are no lyrics and nothing is asked", function()
    local ns, L = Fresh(5)
    Ask(ns, L, function() return Page(5, 0, 3, Lines(1, 3)) end)
    ns.State.Set({ lyricsRev = 0 })
    local s = ns.State.Get()
    assertEqual(s.lyrics, nil, "lines gone")
    assertEqual(s.lyricsStatus, "none", "none")
    assertEqual(Next(ns, L), nil, "nothing asked")
end)

test("a revision is seen as no lyrics from the first state when it is 0", function()
    local ns = Fresh(0)
    assertEqual(ns.State.Get().lyricsStatus, "none")
end)

test("the setting off shows no status, turned on later it starts loading", function()
    local ns, L = Fresh(0)
    ns.db = { lyricsEnabled = false }
    ns.State.Set({ lyricsRev = 5 })
    assertEqual(ns.State.Get().lyricsStatus, nil, "off: nothing to say")
    assertEqual(Next(ns, L), nil, "nothing asked")
    ns.db.lyricsEnabled = true
    assertEqual(Next(ns, L).rev, 5, "asked once it is on")
    assertEqual(ns.State.Get().lyricsStatus, "loading")
end)

test("a stale answer adopts the revision it names", function()
    local ns, L = Fresh(5)
    Ask(ns, L, function() return Page(7, 0, 0, nil, P.LIST_STALE) end)
    assertEqual(ns.State.Get().lyricsRev, 7, "adopted")
    assertEqual(ns.State.Get().lyricsStatus, "loading")
    local req = Next(ns, L)
    assertEqual(req.rev, 7, "asked with the new one")
    assertEqual(req.offset, 0)
end)

test("a stale answer from a held partial set drops the lines", function()
    local ns, L = Fresh(5)
    Ask(ns, L, function() return Page(5, 0, 6, Lines(1, 3)) end)
    Ask(ns, L, function() return Page(8, 3, 0, nil, P.LIST_STALE) end)
    assertEqual(ns.State.Get().lyrics, nil, "old lines gone")
    assertEqual(Next(ns, L).rev, 8)
end)

test("ok with a total of 0 is final for the revision", function()
    local ns, L = Fresh(5)
    Ask(ns, L, function() return Page(5, 0, 0) end)
    assertEqual(ns.State.Get().lyricsStatus, "none")
    assertEqual(ns.State.Get().lyrics, nil)
    assertEqual(Next(ns, L), nil, "not asked again")
    ns.State.Set({ lyricsRev = 6 })
    assertEqual(Next(ns, L).rev, 6, "a later revision starts fresh")
end)

test("none and failed answers mean no lyrics", function()
    local ns, L = Fresh(5)
    Ask(ns, L, function() return Page(0, 0, 0, nil, P.LIST_NONE) end)
    assertEqual(ns.State.Get().lyricsStatus, "none", "none")
    assertEqual(Next(ns, L), nil, "not asked again")
    ns, L = Fresh(5)
    Ask(ns, L, function() return Page(5, 0, 0, nil, P.LIST_FAILED) end)
    assertEqual(ns.State.Get().lyricsStatus, "none", "failed")
    assertEqual(Next(ns, L), nil, "not asked again")
end)

test("a failed answer after some pages keeps the lines held", function()
    local ns, L = Fresh(5)
    Ask(ns, L, function() return Page(5, 0, 6, Lines(1, 3)) end)
    Ask(ns, L, function() return Page(5, 3, 0, nil, P.LIST_FAILED) end)
    assertEqual(#ns.State.Get().lyrics, 3, "kept")
    assertEqual(ns.State.Get().lyricsStatus, "ok", "what is held is what there is")
    assertEqual(Next(ns, L), nil, "not asked again")
end)

test("a loading answer is asked again after 0.15 s", function()
    local ns, L = Fresh(5)
    Ask(ns, L, function() return Page(5, 0, 0, nil, P.LIST_LOADING) end)
    assertEqual(Next(ns, L), nil, "not at once")
    WowStub.AdvanceTime(0.1)
    assertEqual(Next(ns, L), nil, "not yet")
    WowStub.AdvanceTime(0.06)
    assertEqual(Next(ns, L).offset, 0, "now")
    assertEqual(ns.State.Get().lyricsStatus, "loading", "still loading")
end)

test("eight loading answers in a row give up quietly, a later revision starts fresh", function()
    local ns, L = Fresh(5)
    for i = 1, 7 do
        Ask(ns, L, function() return Page(5, 0, 0, nil, P.LIST_LOADING) end)
        WowStub.AdvanceTime(0.2)
        assertEqual(ns.State.Get().lyricsStatus, "loading", "still waiting after " .. i)
    end
    Ask(ns, L, function() return Page(5, 0, 0, nil, P.LIST_LOADING) end)
    assertEqual(ns.State.Get().lyricsStatus, "none", "given up")
    WowStub.AdvanceTime(1)
    assertEqual(Next(ns, L), nil, "not asked again")
    ns.State.Set({ lyricsRev = 6 })
    assertEqual(Next(ns, L).rev, 6, "fresh")
    for _ = 1, 7 do
        Ask(ns, L, function() return Page(6, 0, 0, nil, P.LIST_LOADING) end)
        WowStub.AdvanceTime(0.2)
    end
    assertEqual(ns.State.Get().lyricsStatus, "loading", "the count started over")
end)

test("a page in between resets the run of loading answers", function()
    local ns, L = Fresh(5)
    for _ = 1, 7 do
        Ask(ns, L, function() return Page(5, 0, 0, nil, P.LIST_LOADING) end)
        WowStub.AdvanceTime(0.2)
    end
    Ask(ns, L, function() return Page(5, 0, 6, Lines(1, 3)) end)
    for _ = 1, 7 do
        Ask(ns, L, function() return Page(5, 3, 0, nil, P.LIST_LOADING) end)
        WowStub.AdvanceTime(0.2)
    end
    assertEqual(ns.State.Get().lyricsStatus, "loading", "still going")
    assertEqual(#ns.State.Get().lyrics, 3, "lines kept")
end)

test("answers that are not the ones asked for are ignored", function()
    local ns, L = Fresh(5)
    assertEqual(L.Apply(Page(5, 0, 3, Lines(1, 3))), false, "nothing asked yet")
    local req = Next(ns, L)
    L.MarkAsked(GetTime(), req)
    assertEqual(L.Apply(Page(5, 3, 6, Lines(4, 6))), false, "another offset")
    assertEqual(L.Apply(Page(5, 0, 6, Lines(1, 3))), true, "the one asked for")
    assertEqual(L.Apply(Page(5, 3, 6, Lines(4, 6))), false, "the request was spent")
    req = Next(ns, L)
    assertEqual(req.offset, 3, "the next page")
    L.MarkAsked(GetTime(), req)
    local other = Page(5, 3, 6, Lines(4, 6))
    other.kind = P.LIST_SEARCH
    assertEqual(L.Apply(other), false, "another kind")
    assertEqual(L.Apply(Page(4, 3, 6, Lines(4, 6))), false, "another revision")
    assertEqual(#ns.State.Get().lyrics, 3, "nothing more was taken")
end)

test("losing the link clears everything", function()
    local ns, L = Fresh(5)
    Ask(ns, L, function() return Page(5, 0, 3, Lines(1, 3)) end)
    ns.State.Set({ connected = false, lyricsRev = 0 })
    L.Reset()
    local s = ns.State.Get()
    assertEqual(s.lyrics, nil, "lines")
    assertEqual(s.lyricsStatus, nil, "status")
    assertEqual(s.lyricsSynced, nil, "synced")
    assertEqual(s.lyricsHeldRev, nil, "held revision")
    -- And the same revision is fetched again when the link returns.
    ns.State.Set({ connected = true, lyricsRev = 5 })
    local req = Next(ns, L)
    assertEqual(req.rev, 5)
    assertEqual(req.offset, 0, "from the start")
end)
