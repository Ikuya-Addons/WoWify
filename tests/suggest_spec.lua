-- tests/suggest_spec.lua -- spec for addon/WoWify/Link/Suggest.lua: match
-- ranking and the list of suggestion lines under a search box.
-- Pure logic: no frames, no timers.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local ns, S, P

local function Fresh()
    ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "State.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Search.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Suggest.lua"))("WoWify", ns)
    S = ns.Link.Suggest
    P = ns.Link.Protocol
end

local function Row(kind, name, sub)
    return { kind = kind, name = name, sub = sub or "", count = 0 }
end

local function Names(lines)
    local out = {}
    for i = 1, #lines do out[i] = lines[i].name or lines[i].text or lines[i].type end
    return table.concat(out, "|")
end

local function Types(lines)
    local out = {}
    for i = 1, #lines do out[i] = lines[i].type end
    return table.concat(out, ",")
end

local function Many(n, prefix)
    local out = {}
    for i = 1, n do out[i] = prefix .. i end
    return out
end

test("the limits are the ones the list is built for", function()
    Fresh()
    assertEqual(S.MAX_LINES, 8, "MAX_LINES")
    assertEqual(S.MAX_RECENT_MATCHES, 3, "MAX_RECENT_MATCHES")
    assertEqual(S.MAX_LIBRARY_MATCHES, 3, "MAX_LIBRARY_MATCHES")
    assertEqual(S.MAX_RECENTS_SHOWN, 7, "MAX_RECENTS_SHOWN")
    assertEqual(S.LIBRARY_SCAN_LIMIT, 1000, "LIBRARY_SCAN_LIMIT")
    assertEqual(S.GIVE_UP_SECONDS, 8, "GIVE_UP_SECONDS")
end)

test("Rank tells the start of the name, the start of a word and elsewhere apart", function()
    Fresh()
    assertEqual(S.Rank("ABBA Gold", "abba"), 1, "start of the name")
    assertEqual(S.Rank("Dancing Queen (ABBA)", "abba"), 2, "start of a word")
    assertEqual(S.Rank("Gabba", "abba"), 3, "inside a word")
    assertEqual(S.Rank("x-ray", "ray"), 2, "after punctuation")
    assertEqual(S.Rank("Gabba abba", "abba"), 2, "a later word start still counts")
    assertEqual(S.Rank("x7abba", "abba"), 3, "a digit before is not a break")
end)

test("Rank finds nothing for an absent or empty query", function()
    Fresh()
    assertEqual(S.Rank("Mamma Mia", "zzz"), nil, "absent")
    assertEqual(S.Rank("abba", ""), nil, "empty query")
end)

test("Rank treats bytes of 0x80 and above as letters and the query as plain text", function()
    Fresh()
    assert(S.Rank("\195\156nder", "\195\156n") ~= nil, "bytes of 0x80 and above are plain text")
    assertEqual(S.Rank("a\195\156bba", "bba"), 3, "a byte of 0x80 or more is not a word break")
    assertEqual(S.Rank("a.b+c", ".b+"), 3, "plain find, no patterns")
    assertEqual(S.Rank("abc", "a.c"), nil, "pattern characters are not special")
end)

test("matches at the start of the name come first, then shorter names", function()
    Fresh()
    local lib = {
        Row(P.ROW_PLAYLIST, "Industrial"), Row(P.ROW_PLAYLIST, "Road Trip Mix"),
        Row(P.ROW_PLAYLIST, "Trip"), Row(P.ROW_PLAYLIST, "Retro Trip"),
        Row(P.ROW_PLAYLIST, "Triangle"), Row(P.ROW_PLAYLIST, "Trivia"),
    }
    local lines = S.Build({ typed = "tri", recents = {}, libraryRows = lib })
    assertEqual(Names(lines), "Trip|Trivia|Triangle", "rank 1 by length")
end)

test("a word start ranks above a match inside a word and the cap cuts the rest", function()
    Fresh()
    local lib = {
        Row(P.ROW_PLAYLIST, "Industrial"), Row(P.ROW_PLAYLIST, "Road Trip Mix"),
        Row(P.ROW_PLAYLIST, "Trip"), Row(P.ROW_PLAYLIST, "Retro Trip"),
    }
    local lines = S.Build({ typed = "tri", recents = {}, libraryRows = lib })
    assertEqual(Names(lines), "Trip|Retro Trip|Road Trip Mix", "rank, then shorter, cap cuts the rest")
end)

test("equal library matches keep their index order and report the 0-based item", function()
    Fresh()
    local lines = S.Build({ typed = "ab", recents = {}, libraryRows = {
        Row(P.ROW_PLAYLIST, "Abc"), Row(P.ROW_PLAYLIST, "Abd") } })
    assertEqual(Names(lines), "Abc|Abd", "ties keep index order")
    assertEqual(lines[1].item, 0, "item is the 0-based index")
    assertEqual(lines[2].item, 1, "item of the second row")
    assertEqual(lines[1].type, "library", "library type")
    assertEqual(lines[1].kind, P.ROW_PLAYLIST, "library kind kept")
end)

test("recent matches are ordered by rank, then length, then saved order", function()
    Fresh()
    local lines = S.Build({ typed = "ab", recents = { "abc", "ab", "xab" } })
    assertEqual(Names(lines), "ab|abc|xab", "recents: rank, then shorter")
    assertEqual(lines[1].type, "recent", "recent type")
    lines = S.Build({ typed = "ab", recents = { "ab2", "ab1" } })
    assertEqual(Names(lines), "ab2|ab1", "recents ties keep saved order")
end)

test("three recent matches, three library matches and the rest from Spotify make eight lines", function()
    Fresh()
    local recents, lib, rows = {}, {}, {}
    for i = 1, 5 do
        recents[i] = "abba " .. i
        lib[i] = Row(P.ROW_PLAYLIST, "abba list " .. i)
    end
    for i = 1, 10 do rows[i] = Row(P.ROW_SONG, "song " .. i) end
    local lines = S.Build({ typed = "abba", recents = recents, libraryRows = lib,
        spotify = { wanted = true, arrived = true, rows = rows } })
    assertEqual(#lines, 8, "eight lines")
    assertEqual(Types(lines), "recent,recent,recent,library,library,library,spotify,spotify", "line order")
    assertEqual(lines[7].item, 0, "first spotify item")
    assertEqual(lines[8].item, 1, "second spotify item")
end)

test("results that have not arrived give one Searching line and never the old rows", function()
    Fresh()
    local recents, lib, rows = {}, {}, {}
    for i = 1, 5 do
        recents[i] = "abba " .. i
        lib[i] = Row(P.ROW_PLAYLIST, "abba list " .. i)
    end
    for i = 1, 10 do rows[i] = Row(P.ROW_SONG, "song " .. i) end
    local lines = S.Build({ typed = "abba", recents = recents, libraryRows = lib,
        spotify = { wanted = true, arrived = false, rows = rows } })
    assertEqual(#lines, 7, "searching line takes one place")
    assertEqual(lines[7].type, "searching", "searching is last")
    assertEqual(Types(lines), "recent,recent,recent,library,library,library,searching", "no stale rows")
end)

test("after giving up, or when Spotify is not wanted, only the local lines remain", function()
    Fresh()
    local recents, lib, rows = {}, {}, {}
    for i = 1, 5 do
        recents[i] = "abba " .. i
        lib[i] = Row(P.ROW_PLAYLIST, "abba list " .. i)
    end
    for i = 1, 10 do rows[i] = Row(P.ROW_SONG, "song " .. i) end
    local gave = S.Build({ typed = "abba", recents = recents, libraryRows = lib,
        spotify = { wanted = true, arrived = false, gaveUp = true, rows = rows } })
    assertEqual(#gave, 6, "gave up: local lines only")
    local off = S.Build({ typed = "abba", recents = recents, libraryRows = lib,
        spotify = { wanted = false, arrived = false, rows = rows } })
    assertEqual(#off, 6, "not wanted: local lines only")
end)

test("with no local match twelve arrived rows fill exactly eight Spotify lines", function()
    Fresh()
    local rows = {}
    for i = 1, 12 do rows[i] = Row(P.ROW_SONG, "song " .. i) end
    local lines = S.Build({ typed = "zzz", recents = {}, spotify = { wanted = true, arrived = true, rows = rows } })
    assertEqual(#lines, 8, "spotify fills all lines")
    assertEqual(Types(lines), "spotify,spotify,spotify,spotify,spotify,spotify,spotify,spotify", "all spotify")
end)

test("arrived results with no rows and nothing local give no lines, not Searching", function()
    Fresh()
    local lines = S.Build({ typed = "zzz", recents = {}, spotify = { wanted = true, arrived = true, rows = {} } })
    assertEqual(#lines, 0, "arrived with no rows and no local match")
    lines = S.Build({ typed = "zzz", recents = {}, spotify = { wanted = true, arrived = false } })
    assertEqual(Types(lines), "searching", "only the searching line while waiting")
end)

test("skipped kinds are left out of the Spotify lines but keep their row numbers", function()
    Fresh()
    local rows = { Row(P.ROW_SONG, "s1"), Row(P.ROW_ARTIST, "a1"), Row(P.ROW_SONG, "s2"), Row(P.ROW_ALBUM, "al") }
    local lines = S.Build({ typed = "q", recents = {}, spotify = {
        wanted = true, arrived = true, rows = rows, skip = { [P.ROW_SONG] = true } } })
    assertEqual(#lines, 2, "songs skipped")
    assertEqual(lines[1].name, "a1", "artist kept")
    assertEqual(lines[1].item, 1, "artist item")
    assertEqual(lines[2].name, "al", "album kept")
    assertEqual(lines[2].item, 3, "album item")
end)

test("an empty box shows seven recents and a Clear line", function()
    Fresh()
    local lines = S.Build({ typed = "", recents = Many(10, "r") })
    assertEqual(#lines, 8, "seven recents and clear")
    assertEqual(Types(lines), "recent,recent,recent,recent,recent,recent,recent,clear", "types")
    assertEqual(lines[1].text, "r1", "saved order")
end)

test("an empty box with few or no recents, or only blanks typed", function()
    Fresh()
    assertEqual(Types(S.Build({ typed = "", recents = { "a", "b" } })), "recent,recent,clear", "two recents")
    assertEqual(#S.Build({ typed = "", recents = {} }), 0, "no recents")
    assertEqual(Types(S.Build({ typed = "   ", recents = { "a" } })), "recent,clear", "blanks are empty")
    assertEqual(#S.Build({ typed = nil, recents = {} }), 0, "nil typed")
end)

test("Recently played is not searched but Liked Songs is, and no library is fine", function()
    Fresh()
    local lib = { Row(P.ROW_RECENT, "Recently played"), Row(P.ROW_LIKED, "Liked Songs") }
    assertEqual(#S.Build({ typed = "rec", recents = {}, libraryRows = lib }), 0, "recently played is not searched")
    local lines = S.Build({ typed = "liked", recents = {}, libraryRows = lib })
    assertEqual(#lines, 1, "liked found")
    assertEqual(lines[1].item, 1, "liked item")
    assertEqual(#S.Build({ typed = "x", recents = {}, libraryRows = nil }), 0, "nil library")
end)

test("only the first thousand library rows are scanned", function()
    Fresh()
    local big = {}
    for i = 1, 5000 do big[i] = Row(P.ROW_PLAYLIST, "zzz") end
    big[1000] = Row(P.ROW_PLAYLIST, "needle")
    local lines = S.Build({ typed = "needle", recents = {}, libraryRows = big })
    assertEqual(#lines, 1, "row 1000 is scanned")
    assertEqual(lines[1].item, 999, "its item")
    big[1000] = Row(P.ROW_PLAYLIST, "zzz")
    big[1001] = Row(P.ROW_PLAYLIST, "needle")
    assertEqual(#S.Build({ typed = "needle", recents = {}, libraryRows = big }), 0, "row 1001 is not scanned")
end)

test("a typed pipe matches the escaped library name and the raw recent", function()
    Fresh()
    local lines = S.Build({ typed = "a|b", recents = {}, libraryRows = { Row(P.ROW_PLAYLIST, "A||B") } })
    assertEqual(#lines, 1, "escaped name matches typed pipe")
    assertEqual(S.Rank("A||B", "a||b"), 1, "rank on the doubled text")
    lines = S.Build({ typed = "a|b", recents = { "a|b" } })
    assertEqual(#lines, 1, "raw recent matches raw typed text")
    assertEqual(lines[1].type, "recent", "recent line")
end)

test("SpotifyInput accepts only the finished results of the text now typed", function()
    Fresh()
    local search = { rev = 3, depth = 0, status = "ok", query = "abba", rows = { Row(P.ROW_SONG, "x") } }
    local inp = S.SpotifyInput(search, "  abba ", true, false, nil)
    assertEqual(inp.arrived, true, "arrived")
    assertEqual(inp.wanted, true, "wanted")
    assertEqual(inp.gaveUp, false, "gaveUp")
    assertEqual(inp.rows, search.rows, "rows when arrived")
    assertEqual(S.SpotifyInput(search, "abb", true).arrived, false, "other query")
    assertEqual(S.SpotifyInput(search, "abb", true).rows, nil, "no rows when not arrived")
end)

test("SpotifyInput refuses another depth, revision 0, a loading state and no search", function()
    Fresh()
    local function with(k, v)
        local s = { rev = 3, depth = 0, status = "ok", query = "abba", rows = {} }
        s[k] = v
        return s
    end
    assertEqual(S.SpotifyInput(with("depth", 1), "abba", true).arrived, false, "depth 1")
    assertEqual(S.SpotifyInput(with("rev", 0), "abba", true).arrived, false, "rev 0")
    assertEqual(S.SpotifyInput(with("status", "loading"), "abba", true).arrived, false, "loading")
    assertEqual(S.SpotifyInput(nil, "abba", true).arrived, false, "no search")
    assertEqual(S.SpotifyInput(with("depth", nil), "abba", true).arrived, true, "depth nil is 0")
end)

test("SpotifyInput passes the skip table and turns missing flags into false", function()
    Fresh()
    local search = { rev = 3, depth = 0, status = "ok", query = "abba", rows = {} }
    local skip = { [P.ROW_SONG] = true }
    assertEqual(S.SpotifyInput(search, "abba", nil, true, skip).skip, skip, "skip passed")
    assertEqual(S.SpotifyInput(search, "abba", nil, true, skip).gaveUp, true, "gaveUp true")
    assertEqual(S.SpotifyInput(search, "abba", nil, true, skip).wanted, false, "wanted nil is false")
end)

test("SelectableCount leaves out the Searching line", function()
    Fresh()
    assertEqual(S.SelectableCount({ { type = "recent" }, { type = "searching" } }), 1, "searching is not selectable")
    assertEqual(S.SelectableCount({}), 0, "empty")
end)

test("Rank does not fold accented capitals to lower case", function()
    Fresh()
    assertEqual(S.Rank("\195nnder", "\195\188n"), nil, "accented capitals do not match lower-case typing")
    assertEqual(S.Rank("\195nnder", "\195nN"), 1, "the same bytes match")
end)

test("Rank gives nothing for an empty name", function()
    Fresh()
    assertEqual(S.Rank("", "a"), nil, "empty name")
    assertEqual(S.Rank(nil, "a"), nil, "no name")
end)

local function Set(query, depth, status)
    return { rev = 0, depth = depth, status = status, query = query, rows = {} }
end

test("Spotify lines are wanted for new text of enough characters when the setting is on", function()
    Fresh()
    assertEqual(S.Wanted(nil, "abba", true, true), true, "no search shown")
    assertEqual(S.Wanted(Set("abb", 0, "ok"), "abba", true, true), true, "another text is shown")
    assertEqual(S.Wanted(nil, "a", true, true), false, "too short")
    assertEqual(S.Wanted(nil, "abba", false, true), false, "setting off")
    assertEqual(S.Wanted(nil, "abba", true, false), false, "cannot search")
    assertEqual(S.Wanted(nil, nil, true, true), false, "no text")
end)

test("Spotify lines are still wanted while the search for the typed text is loading at the top", function()
    Fresh()
    assertEqual(S.Wanted(Set("abba", 0, "loading"), " abba ", true, true), true, "loading")
    assertEqual(S.Wanted(Set("abba", nil, "loading"), "abba", true, true), true, "depth nil is 0")
end)

test("Spotify lines are not wanted when no search is on its way for the shown query", function()
    Fresh()
    assertEqual(S.Wanted(Set("abba", 0, "ok"), "abba", true, true), false, "finished")
    assertEqual(S.Wanted(Set("abba", 0, "failed"), "abba", true, true), false, "failed")
    assertEqual(S.Wanted(Set("abba", 0, "idle"), "abba", true, true), false, "idle")
    assertEqual(S.Wanted(Set("abba", 1, "ok"), "abba", true, true), false, "an opened page")
    assertEqual(S.Wanted(Set("abba", 1, "loading"), "abba", true, true), false, "an opened page loading")
end)

test("characters that mean something in patterns are matched as plain text through Build", function()
    Fresh()
    local lib = {
        Row(P.ROW_PLAYLIST, "50% [x] (y) -z"), Row(P.ROW_PLAYLIST, "100%1"),
        Row(P.ROW_PLAYLIST, "plain"),
    }
    for _, typed in ipairs({ "%", "[", "(", "-", "%1", "50%", "[x", "(y", "-z" }) do
        local lines = S.Build({ typed = typed, recents = { "a" .. typed .. "b" }, libraryRows = lib })
        assert(#lines >= 2, "typed " .. typed .. " finds the recent and a row")
        assertEqual(lines[1].type, "recent", "typed " .. typed .. " finds the recent")
    end
    local lines = S.Build({ typed = "%1", recents = {}, libraryRows = lib })
    assertEqual(Names(lines), "100%1", "%1 is not a capture reference")
    lines = S.Build({ typed = "-", recents = {}, libraryRows = lib })
    assertEqual(Names(lines), "50% [x] (y) -z", "a dash is not a repeat")
end)

test("multi-byte typed text matches rows of the same case and a row without a name is passed over", function()
    Fresh()
    local lib = {
        Row(P.ROW_PLAYLIST, "\227\131\134\227\130\185\227\131\136"),
        { kind = P.ROW_PLAYLIST }, Row(P.ROW_ALBUM, "x"),
    }
    local lines = S.Build({ typed = "\227\131\134", recents = { "\227\131\134" }, libraryRows = lib })
    assertEqual(Types(lines), "recent,library", "multi-byte text matches")
    assertEqual(lines[2].item, 0, "the row with a name")
end)
