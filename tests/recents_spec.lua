-- tests/recents_spec.lua -- spec for addon/WoWify/Link/Recents.lua: the list of
-- searches the player ran, newest first, ten at most, without repeats.
-- Pure logic: no frames, no timers.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local function assertList(actual, expected, message)
    assertEqual(type(actual), "table", (message or "list") .. ": not a table")
    assertEqual(#actual, #expected, (message or "list") .. ": length")
    for i = 1, #expected do
        assertEqual(actual[i], expected[i], (message or "list") .. ": entry " .. i)
    end
end

local ns, R

local function Fresh()
    ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Recents.lua"))("WoWify", ns)
    R = ns.Link.Recents
    ns.db = {}
end

test("Key trims, lower-cases and gives nothing for a non-string", function()
    Fresh()
    assertEqual(R.MAX, 10, "MAX")
    assertEqual(R.Key("  Hello World "), "hello world", "Key trims and lower-cases")
    assertEqual(R.Key(5), "", "Key of a number")
    assertEqual(R.Key(nil), "", "Key of nil")
end)

test("Added moves a repeat to the top with the new case and leaves its argument alone", function()
    Fresh()
    local list = { "b", "a" }
    local out = R.Added(list, "  A ")
    assertList(out, { "A", "b" }, "Added moves a repeat to the top with the new case")
    assertList(list, { "b", "a" }, "Added leaves its argument alone")
    assert(out ~= list, "Added returns a new table")
end)

test("Added keeps ten entries, newest first", function()
    Fresh()
    local list = {}
    for i = 1, 11 do list = R.Added(list, tostring(i)) end
    assertEqual(#list, 10, "Added cuts to ten")
    assertEqual(list[1], "11", "newest first")
    assertEqual(list[10], "2", "oldest kept")
end)

test("Added ignores blank text, removes control characters and clips long text", function()
    Fresh()
    local list = { "a" }
    assertEqual(R.Added(list, "   "), list, "empty text returns the same list")
    assertEqual(R.Added(list, ""), list, "empty string returns the same list")
    assertEqual(R.Added(list, "ab")[1], "ab", "control characters are removed")
    assert(#R.Added({}, string.rep("x", 70))[1] <= 58, "long text is clipped")
end)

test("Removed ignores case and spaces and leaves its argument alone", function()
    Fresh()
    local list = { "A", "b" }
    assertList(R.Removed(list, " a "), { "b" }, "Removed ignores case and spaces")
    assertList(list, { "A", "b" }, "Removed leaves its argument alone")
    assertEqual(R.Removed(list, "zzz"), list, "no match returns the same list")
end)

test("Sanitized keeps only clean strings without repeats", function()
    Fresh()
    assertList(R.Sanitized({ "a", 5, "", "A", "  b ", false }), { "a", "b" }, "Sanitized mixed")
    assertList(R.Sanitized("x"), {}, "Sanitized string")
    assertList(R.Sanitized(nil), {}, "Sanitized nil")
    assertEqual(R.Sanitized({ "ab" })[1], "ab", "Sanitized cleans text")
end)

test("Sanitized cuts a long list to ten and drops five hundred repeats", function()
    Fresh()
    local many = {}
    for i = 1, 30 do many[i] = "term" .. i end
    assertEqual(#R.Sanitized(many), 10, "Sanitized cuts to ten")
    local big = {}
    for i = 1, 500 do big[i] = "same" end
    assertList(R.Sanitized(big), { "same" }, "Sanitized drops duplicates")
end)

test("Record stores a search, moves a repeat up and keeps a pipe as typed", function()
    Fresh()
    assertEqual(R.Record("abba"), true, "Record stores")
    assertEqual(R.Record("ABBA "), true, "Record stores a repeat")
    assertList(ns.db.recentSearches, { "ABBA" }, "repeat keeps the newest case")
    assertEqual(R.Record("a|b"), true, "Record with a pipe")
    assertEqual(ns.db.recentSearches[1], "a|b", "pipe unchanged")
end)

test("Record of blank text creates no key", function()
    Fresh()
    assertEqual(R.Record(" "), false, "Record of blank is false")
    assertEqual(ns.db.recentSearches, nil, "no key created")
end)

test("Record and Get without saved variables do nothing", function()
    Fresh()
    ns.db = nil
    assertEqual(R.Record("x"), false, "Record without db")
    assertList(R.Get(), {}, "Get without db")
end)

test("Get reads corrupt saved data as empty and Record repairs it", function()
    Fresh()
    ns.db.recentSearches = "garbage"
    assertList(R.Get(), {}, "Get of corrupt data")
    R.Record("x")
    assertList(ns.db.recentSearches, { "x" }, "Record repairs corrupt data")
end)

test("Remove drops one entry and Clear empties the list", function()
    Fresh()
    R.Record("abba")
    R.Record("other")
    R.Remove("ABBA")
    assertList(ns.db.recentSearches, { "other" }, "Remove")
    R.Clear()
    assertEqual(ns.db.recentSearches, nil, "Clear sets the key to nil")
end)

test("Remove and Clear without saved variables do nothing", function()
    Fresh()
    ns.db = nil
    R.Remove("x")
    R.Clear()
    assertEqual(ns.db, nil, "still no db")
end)

test("ShouldRecord is true only for a sent search that the typing timer did not start", function()
    Fresh()
    assertEqual(R.ShouldRecord(true, true, false), true, "sent from Enter")
    assertEqual(R.ShouldRecord(true, true, true), false, "typing timer")
    assertEqual(R.ShouldRecord(false, true, false), false, "no search")
    assertEqual(R.ShouldRecord(true, false, false), false, "not sent")
    assertEqual(R.ShouldRecord(true, true, nil), true, "typed unset")
end)
