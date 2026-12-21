-- tests/companion_spec.lua -- spec for addon/WoWify/UI/Companion.lua: the pure
-- decision of which key press counts as a copy. The window itself builds real
-- frames and is checked in the game.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local function Load()
    local ns = {}
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Companion.lua"))("WoWify", ns)
    return ns.Companion
end

test("IsCopyKey: Ctrl and C, either case", function()
    local C = Load()
    assertEqual(C.IsCopyKey("C", true), true, "Ctrl+C")
    assertEqual(C.IsCopyKey("c", true), true, "lower case c")
end)

test("IsCopyKey: C alone, other keys and a missing modifier are not a copy", function()
    local C = Load()
    assertEqual(C.IsCopyKey("C", false), false, "C without Ctrl")
    assertEqual(C.IsCopyKey("C", nil), false, "unknown modifier state")
    assertEqual(C.IsCopyKey("V", true), false, "Ctrl+V")
    assertEqual(C.IsCopyKey("LCTRL", true), false, "the Ctrl key itself")
    assertEqual(C.IsCopyKey(nil, true), false, "no key")
end)
