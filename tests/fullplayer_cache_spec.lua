-- tests/fullplayer_cache_spec.lua -- spec for the full player's page cache.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local function Fresh()
    local ns = {}
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/Logic/PageCache.lua"))("WoWify_FullPlayer", ns)
    return ns.PageCache
end

test("a hit returns the snapshot", function()
    local c = Fresh().New(12, 4000)
    local snap = {}
    c:Put("a", 1, snap, 10)
    assertEqual(c:Get("a", 1), snap)
    assertEqual(c:Count(), 1)
end)

test("a revision mismatch misses and drops the entry", function()
    local c = Fresh().New(12, 4000)
    c:Put("a", 1, {}, 10)
    assertEqual(c:Get("a", 2), nil)
    assertEqual(c:Count(), 0)
    assertEqual(c:Peek("a"), nil)
end)

test("Peek returns a stale entry without reordering", function()
    local c = Fresh().New(2, 4000)
    local snap = {}
    c:Put("a", 1, snap, 1)
    c:Put("b", 1, {}, 1)
    assertEqual(c:Peek("a"), snap, "any revision")
    c:Put("c", 1, {}, 1)
    assertEqual(c:Peek("a"), nil, "a stayed least recent")
    assert(c:Peek("b"), "b kept")
end)

test("the 13th page evicts the least recently used", function()
    local c = Fresh().New(12, 4000)
    for i = 1, 13 do c:Put("k" .. i, 1, {}, 1) end
    assertEqual(c:Count(), 12)
    assertEqual(c:Peek("k1"), nil)
    assert(c:Peek("k2"), "k2 kept")
    assert(c:Peek("k13"), "k13 kept")
end)

test("a Get hit protects from eviction", function()
    local c = Fresh().New(12, 4000)
    for i = 1, 12 do c:Put("k" .. i, 1, {}, 1) end
    assert(c:Get("k1", 1))
    c:Put("k13", 1, {}, 1)
    assert(c:Peek("k1"), "k1 protected")
    assertEqual(c:Peek("k2"), nil)
end)

test("rows evict before pages when rows are large", function()
    local c = Fresh().New(12, 4000)
    c:Put("a", 1, {}, 2000)
    c:Put("b", 1, {}, 1500)
    c:Put("c", 1, {}, 1000)
    assertEqual(c:Peek("a"), nil)
    assert(c:Peek("b") and c:Peek("c"))
    assertEqual(c:Count(), 2)
end)

test("one page larger than the row limit is kept alone", function()
    local c = Fresh().New(12, 4000)
    c:Put("a", 1, {}, 10)
    c:Put("big", 1, {}, 5000)
    assertEqual(c:Count(), 1)
    assert(c:Peek("big"))
end)

test("Put on an existing key updates in place and counts rows once", function()
    local c = Fresh().New(12, 4000)
    c:Put("a", 1, {}, 3000)
    local snap = {}
    c:Put("a", 2, snap, 100)
    assertEqual(c:Count(), 1)
    assertEqual(c:Get("a", 2), snap)
    c:Put("b", 1, {}, 3000)
    assertEqual(c:Count(), 2, "rows were replaced, not added: 100 + 3000")
end)

test("Put on an existing key makes it most recent", function()
    local c = Fresh().New(2, 4000)
    c:Put("a", 1, {}, 1)
    c:Put("b", 1, {}, 1)
    c:Put("a", 2, {}, 1)
    c:Put("c", 1, {}, 1)
    assertEqual(c:Peek("b"), nil)
    assert(c:Peek("a"))
end)

test("Drop and Clear remove entries and free their rows", function()
    local c = Fresh().New(12, 4000)
    c:Put("a", 1, {}, 3000)
    c:Drop("a")
    c:Drop("missing")
    assertEqual(c:Count(), 0)
    c:Put("b", 1, {}, 3000)
    c:Put("c", 1, {}, 900)
    assertEqual(c:Count(), 2, "dropped rows no longer counted")
    c:Clear()
    assertEqual(c:Count(), 0)
    c:Put("d", 1, {}, 4000)
    assertEqual(c:Count(), 1)
end)
