-- tests/fullplayer_budget_spec.lua -- spec for the full player's budget check
-- (Logic/Budget.lua): when a running-down budget is three quarters spent.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local function Budget()
    local ns = {}
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/Logic/Budget.lua"))("WoWify_FullPlayer", ns)
    return ns.Budget
end

test("below three quarters nothing warns and the flag stays down", function()
    local warnNow, warned = Budget().Check(11, 16, false)
    assertEqual(warnNow, false, "11 of 16")
    assertEqual(warned, false, "flag")
    warnNow = Budget().Check(0, 16384, nil)
    assertEqual(warnNow, false, "nothing used, nil flag")
end)

test("exactly three quarters warns", function()
    local warnNow, warned = Budget().Check(12, 16, false)
    assertEqual(warnNow, true, "12 of 16")
    assertEqual(warned, true, "flag")
    local at = Budget().Check(12288, 16384, false)
    assertEqual(at, true, "the slot pool at 12288")
    assertEqual((Budget().Check(12287, 16384, false)), false, "one below it")
end)

test("above three quarters warns, and a full budget does too", function()
    assertEqual((Budget().Check(14, 16, false)), true, "14 of 16")
    assertEqual((Budget().Check(255, 255, false)), true, "all spent")
    assertEqual((Budget().Check(300, 255, false)), true, "more than there is")
end)

test("it never warns twice for the same budget", function()
    local B = Budget()
    local warnNow, warned = B.Check(13, 16, false)
    assertEqual(warnNow, true, "first")
    warnNow, warned = B.Check(13, 16, warned)
    assertEqual(warnNow, false, "second")
    assertEqual(warned, true, "flag stays")
    warnNow, warned = B.Check(16, 16, warned)
    assertEqual(warnNow, false, "even when fuller")
    warnNow, warned = B.Check(1, 16, warned)
    assertEqual(warnNow, false, "or when it drops back")
    assertEqual(warned, true, "flag stays")
end)

test("bad inputs never warn", function()
    local B = Budget()
    assertEqual((B.Check(10, nil, false)), false, "nil size")
    assertEqual((B.Check(10, 0, false)), false, "zero size")
    assertEqual((B.Check(10, -4, false)), false, "negative size")
    assertEqual((B.Check(nil, 16, false)), false, "nil used")
    assertEqual((B.Check("15", 16, false)), false, "string used")
    assertEqual((B.Check(15, "16", false)), false, "string size")
    assertEqual((B.Check(0 / 0, 16, false)), false, "NaN used")
    assertEqual((B.Check(15, 0 / 0, false)), false, "NaN size")
    local _, warned = B.Check(15, 0, false)
    assertEqual(warned, false, "a bad size does not set the flag")
end)
