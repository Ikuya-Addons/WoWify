-- tests/suggest_flow_spec.lua -- the suggestion list from start to end with the
-- real modules (Search, Recents, Suggest, SuggestKeys) and no frames. A small
-- driver in this file plays the part of the dropdown: it keeps the key state,
-- builds the lines, steps the keys and runs the actions the way the windows do.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local ns, P, Search, Recents, Suggest, Keys
local sent

local function Fresh()
    WowStub.Reset()
    WowStub.SetTime(100)
    ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "Locales/enUS.lua"))("WoWify", ns)
    assert(loadfile(base .. "State.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/SongCovers.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Search.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Recents.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Suggest.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/SuggestKeys.lua"))("WoWify", ns)
    P, Search = ns.Link.Protocol, ns.Link.Search
    Recents, Suggest, Keys = ns.Link.Recents, ns.Link.Suggest, ns.Link.SuggestKeys
    ns.db = {}
    sent = {}
    ns.Link.Session = { Poke = function() end }
    ns.Link.Controls = {
        refuse = nil,
        Search = function(op, item, text)
            if ns.Link.Controls.refuse then return false, ns.Link.Controls.refuse end
            sent[#sent + 1] = { op = op, item = item, text = text }
            return true, 0
        end,
    }
    ns.State.Set({ connected = true, canSearch = true, searchRev = 0 })
end

-- The part the dropdown plays. library: the library index rows, or nil.
local function NewDriver(library)
    local d = { typed = "", keys = Keys.New(), token = 0, gaveUp = false, library = library }

    function d.Lines()
        local wanted = Search.AsYouTypeOn(ns.db) and #d.typed >= Search.AUTO_MIN_CHARS
        local spotify = Suggest.SpotifyInput(Search.Live(ns.State.Get()), d.typed, wanted, d.gaveUp)
        return Suggest.Build({ typed = d.typed, recents = Recents.Get(),
            libraryRows = d.library, spotify = spotify })
    end

    function d.Key(event, count)
        local action
        d.keys, action = Keys.Step(d.keys, event, Suggest.SelectableCount(d.Lines()), count)
        return action
    end

    -- A search sent outright (Enter, a pick): sent, then recorded when it should be.
    function d.Send(text)
        local ok = Search.Submit(text, false, false)
        if Recents.ShouldRecord(ns.State.Get().canSearch, ok, false) then Recents.Record(text) end
        return ok
    end

    function d.Run(action)
        if not action then return end
        if action.type == "submit" then
            d.Send(d.typed)
        elseif action.type == "pick" then
            local line = d.Lines()[action.index]
            if line.type == "recent" then
                d.typed = line.text
                d.Send(line.text)
            elseif line.type == "clear" then
                Recents.Clear()
            end
        end
    end

    function d.Press(event, count)
        local action = d.Key(event, count)
        d.Run(action)
        return action
    end

    -- A user keystroke: the text changes, the list follows at once, and one
    -- pause timer (the last keystroke's, found by its token) may send the search.
    function d.Type(text)
        d.typed = text
        d.gaveUp = false
        d.token = d.token + 1
        local mine = d.token
        d.Key("text")
        C_Timer.After(Search.AUTO_DELAY_SECONDS, function()
            if mine ~= d.token then return end
            local state = ns.State.Get()
            local live = Search.Live(state)
            local current = live and live.query or nil
            if Search.ShouldAutoSubmit(Search.AsYouTypeOn(ns.db), d.typed, current) then
                Search.Submit(d.typed, false, true)
            end
        end)
        C_Timer.After(Suggest.GIVE_UP_SECONDS, function()
            if mine ~= d.token then return end
            d.gaveUp = true
            d.Key("lines")
        end)
    end

    return d
end

local function Rows(names)
    local rows = {}
    for i, name in ipairs(names) do
        rows[i] = { kind = P.ROW_SONG, name = name, sub = "S", count = 10 + i }
    end
    return rows
end

-- The companion announces `rev`; the rows for the query last sent arrive.
local function Arrive(rev, names)
    ns.State.Set({ searchRev = rev })
    local req = Search.NextRequest(GetTime(), ns.State.Get(), true, false)
    assert(req, "a request was expected")
    Search.MarkAsked(GetTime(), req)
    local ok, why = Search.Apply({ kind = P.LIST_SEARCH, status = P.LIST_OK, rev = rev,
        item = req.item, offset = req.offset, total = #names, rows = Rows(names) })
    assert(ok, tostring(why))
end

local function Count(lines, kind)
    local n = 0
    for i = 1, #lines do
        if lines[i].type == kind then n = n + 1 end
    end
    return n
end

local function TypeLetters(d, text)
    for i = 1, #text do
        d.Type(text:sub(1, i))
        WowStub.AdvanceTime(0.1)
    end
end

test("four keystrokes send one search after the pause and record nothing", function()
    Fresh()
    local d = NewDriver()
    TypeLetters(d, "abba")
    assertEqual(#sent, 0, "nothing sent before the pause is over")
    WowStub.AdvanceTime(Search.AUTO_DELAY_SECONDS)
    assertEqual(#sent, 1, "one request for four keystrokes")
    assertEqual(sent[1].text, "abba", "the last text")
    assertEqual(ns.State.Get().suggest.query, "abba", "held for the dropdown")
    assertEqual(ns.State.Get().search, nil, "the window shows nothing new")
    assertEqual(#Recents.Get(), 0, "typing records nothing")
end)

test("a picked Spotify line promotes first, and losing focus afterwards sends no second search", function()
    Fresh()
    local d = NewDriver()
    TypeLetters(d, "abba")
    WowStub.AdvanceTime(Search.AUTO_DELAY_SECONDS)
    Arrive(1, { "Quill One", "Quill Two" })
    assertEqual(#sent, 1, "one search while typing")
    -- The pick acts on mouse down: the host promotes, then the focus loss restores.
    assertEqual(Search.Promote(), true, "the pick promotes")
    assertEqual(ns.State.Get().search.query, "abba", "the window shows the picked set")
    assertEqual(Search.Restore(), false, "the focus loss has nothing to restore")
    assertEqual(#sent, 1, "no second search")
end)

test("losing focus after typing alone restores what the window showed", function()
    Fresh()
    local d = NewDriver()
    d.typed = "abb"
    Search.Submit("abb", false, false)
    Arrive(1, { "Quill One" })
    local before = ns.State.Get().search
    TypeLetters(d, "abba")
    WowStub.AdvanceTime(Search.AUTO_DELAY_SECONDS)
    assertEqual(ns.State.Get().search, before, "the window did not change while typing")
    sent = {}
    assertEqual(Search.Restore(), true, "restored on focus loss")
    assertEqual(#sent, 1, "the shown query is asked for again")
    assertEqual(sent[1].text, "abb", "the shown query")
end)

test("results of an older text are not shown for the text now typed", function()
    Fresh()
    local d = NewDriver()
    d.typed = "abb"
    Search.Submit("abb", false, true)
    Arrive(1, { "Quill One", "Quill Two" })
    local lines = d.Lines()
    assertEqual(Count(lines, "spotify"), 2, "the rows of abb show for abb")

    d.Type("abba")
    lines = d.Lines()
    assertEqual(Count(lines, "spotify"), 0, "no line of the older text")
    assertEqual(Count(lines, "searching"), 1, "one quiet searching line")

    WowStub.AdvanceTime(Search.AUTO_DELAY_SECONDS)
    lines = d.Lines()
    assertEqual(Count(lines, "spotify"), 0, "still none while the new set loads")
    assertEqual(Count(lines, "searching"), 1, "still searching")

    Arrive(2, { "Lantern One", "Lantern Two", "Lantern Three" })
    lines = d.Lines()
    assertEqual(Count(lines, "spotify"), 3, "the rows of abba show")
    assertEqual(Count(lines, "searching"), 0, "searching is gone")
    assertEqual(lines[1].name, "Lantern One", "in result order")
end)

test("searching goes away after the give-up time and no stale line takes its place", function()
    Fresh()
    local d = NewDriver({ { kind = P.ROW_PLAYLIST, name = "Abba Mix", sub = "", count = 3 } })
    d.typed = "abb"
    Search.Submit("abb", false, true)
    Arrive(1, { "Quill One" })
    d.Type("abba")
    WowStub.AdvanceTime(Search.AUTO_DELAY_SECONDS)
    assertEqual(Count(d.Lines(), "searching"), 1, "waiting")
    WowStub.AdvanceTime(Suggest.GIVE_UP_SECONDS)
    local lines = d.Lines()
    assertEqual(Count(lines, "searching"), 0, "searching is gone")
    assertEqual(Count(lines, "spotify"), 0, "no stale line")
    assertEqual(Count(lines, "library"), 1, "the local match stays")
end)

test("a list holding only the searching line stays closed and opens when a pickable line arrives", function()
    Fresh()
    local d = NewDriver()
    d.Key("focus")
    d.Type("abba")
    assertEqual(Suggest.SelectableCount(d.Lines()), 0, "nothing pickable")
    assertEqual(d.keys.open, false, "closed")
    WowStub.AdvanceTime(Search.AUTO_DELAY_SECONDS)
    Arrive(1, { "Lantern One" })
    d.Key("lines")
    assertEqual(d.keys.open, true, "opens with the first pickable line")
end)

test("Enter on a highlighted recent searches it, moves it to the top and keeps the older entry's place", function()
    Fresh()
    ns.db.recentSearches = { "zebra lane", "Quill Harbor", "mango" }
    local d = NewDriver()
    d.Key("focus")
    assertEqual(d.keys.open, true, "open on focus")
    d.Press("down")
    d.Press("down")
    assertEqual(d.keys.highlight, 2, "second line highlighted")
    local action = d.Press("enter")
    assertEqual(action.type, "pick", "pick")
    assertEqual(action.index, 2, "index")
    assertEqual(#sent, 1, "searched")
    assertEqual(sent[1].text, "Quill Harbor", "the recent's text")
    local list = Recents.Get()
    assertEqual(#list, 3, "no duplicate")
    assertEqual(list[1], "Quill Harbor", "moved to the top")
    assertEqual(list[2], "zebra lane", "the rest follows")
    assertEqual(d.keys.open, false, "closed after the pick")
end)

test("Enter on typed text in another case keeps the new case at the top", function()
    Fresh()
    ns.db.recentSearches = { "zebra lane", "quill harbor" }
    local d = NewDriver()
    d.Key("focus")
    d.Type("QUILL HARBOR")
    local action = d.Press("enter")
    assertEqual(action.type, "submit", "nothing highlighted")
    assertEqual(sent[#sent].text, "QUILL HARBOR", "sent as typed")
    local list = Recents.Get()
    assertEqual(#list, 2, "one entry per text")
    assertEqual(list[1], "QUILL HARBOR", "the new case")
    assertEqual(list[2], "zebra lane", "the other stays")
end)

test("Escape closes the list first, then clears focus, and typing opens it again", function()
    Fresh()
    ns.db.recentSearches = { "zebra lane", "mango" }
    local d = NewDriver()
    d.Key("focus")
    local lines = d.Lines()
    assertEqual(#lines, 3, "two recents and clear")
    assertEqual(lines[3].type, "clear", "clear last")
    assertEqual(d.keys.open, true, "open")
    d.Press("down")
    assertEqual(d.keys.highlight, 1, "highlighted")
    local action = d.Press("escape")
    assertEqual(action.type, "close", "first escape closes")
    assertEqual(d.keys.open, false, "closed")
    d.Key("lines")
    assertEqual(d.keys.open, false, "new lines do not reopen a list the player closed")
    action = d.Press("escape")
    assertEqual(action.type, "defocus", "second escape clears focus")
    d.Type("z")
    assertEqual(d.keys.open, true, "a user keystroke reopens it")
    assertEqual(#sent, 0, "escape searched nothing")
end)

test("Enter with nothing highlighted sends and records, and records nothing when search is unavailable", function()
    Fresh()
    local d = NewDriver()
    d.Key("focus")
    d.Type("lantern")
    local action = d.Press("enter")
    assertEqual(action.type, "submit", "submit")
    assertEqual(#sent, 1, "sent")
    assertEqual(Recents.Get()[1], "lantern", "recorded")

    ns.State.Set({ canSearch = false })
    d.Type("harbor")
    d.Press("enter")
    assertEqual(#Recents.Get(), 1, "nothing recorded without search")
    assertEqual(Recents.Get()[1], "lantern", "the list is unchanged")

    ns.State.Set({ canSearch = true })
    ns.Link.Controls.refuse = "busy"
    d.Type("meadow")
    d.Press("enter")
    assertEqual(#Recents.Get(), 1, "a refused search is not recorded")
end)

test("recording the same text in another case keeps one entry and the list stays at ten", function()
    Fresh()
    local d = NewDriver()
    d.Send("Hello Moon")
    d.Send("hello moon")
    d.Send("  HELLO MOON ")
    assertEqual(#Recents.Get(), 1, "one entry")
    assertEqual(Recents.Get()[1], "HELLO MOON", "newest spelling")
    for i = 1, 25 do d.Send("term " .. i) end
    local list = Recents.Get()
    assertEqual(#list, 10, "ten at most")
    assertEqual(list[1], "term 25", "newest first")
    assertEqual(list[10], "term 16", "oldest kept")
end)

test("the typing search follows the setting: on by default, off sends nothing and shows local matches only", function()
    Fresh()
    assertEqual(Search.AsYouTypeOn({}), true, "unset means on")
    assertEqual(Search.AsYouTypeOn({ searchAsYouType = false }), false, "explicit false is off")
    local d = NewDriver()
    TypeLetters(d, "abba")
    WowStub.AdvanceTime(Search.AUTO_DELAY_SECONDS)
    assertEqual(#sent, 1, "on: the driver submitted")

    Fresh()
    ns.db.searchAsYouType = false
    ns.db.recentSearches = { "quill harbor" }
    d = NewDriver({ { kind = P.ROW_ALBUM, name = "Quill Dawn", sub = "", count = 5 } })
    TypeLetters(d, "quill")
    WowStub.AdvanceTime(Search.AUTO_DELAY_SECONDS + 1)
    assertEqual(#sent, 0, "off: nothing sent")
    local lines = d.Lines()
    assertEqual(Count(lines, "recent"), 1, "the recent match")
    assertEqual(Count(lines, "library"), 1, "the library match")
    assertEqual(Count(lines, "searching"), 0, "no searching line")
    assertEqual(Count(lines, "spotify"), 0, "no result line")
    assertEqual(#lines, 2, "only local lines")
end)
