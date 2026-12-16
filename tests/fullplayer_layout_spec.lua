-- tests/fullplayer_layout_spec.lua -- spec for the full player's window geometry.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local function Fresh()
    local ns = {}
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/Logic/Layout.lua"))("WoWify_FullPlayer", ns)
    return ns.Layout
end

test("constants", function()
    local L = Fresh()
    assertEqual(L.MIN_WIDTH, 820)
    assertEqual(L.MIN_HEIGHT, 520)
    assertEqual(L.DEFAULT_WIDTH, 1180)
    assertEqual(L.DEFAULT_HEIGHT, 720)
    assertEqual(L.TOP, 56)
    assertEqual(L.BOTTOM, 76)
    assertEqual(L.COMPACT_BELOW, 980)
end)

test("1180 wide gets the full sidebar", function()
    local r = Fresh().Compute(1180, 720)
    assertEqual(r.sidebar, 250)
    assertEqual(r.sidebarCompact, false)
    assertEqual(r.columns, 6)
    assertEqual(r.tile, 155)
    assertEqual(r.showAlbumColumn, false)
end)

test("900 wide gets the compact sidebar", function()
    local r = Fresh().Compute(900, 600)
    assertEqual(r.sidebar, 80)
    assertEqual(r.sidebarCompact, true)
    assertEqual(r.columns, 5)
    assertEqual(r.tile, 164)
end)

test("the sidebar switches exactly at the threshold", function()
    local L = Fresh()
    assertEqual(L.Compute(979, 600).sidebar, 80)
    assertEqual(L.Compute(980, 600).sidebar, 250)
end)

test("columns never fall below 2", function()
    local r = Fresh().Compute(300, 600)
    assertEqual(r.columns, 2)
    assertEqual(r.tile, 110)
end)

test("the panel takes 270 from the page when it is open and there is room", function()
    local l = Fresh().Compute(1180, 720, true)
    assertEqual(l.panel, 270)
    assertEqual(l.panelRoom, true)
    assertEqual(l.sidebar, 250)
    assertEqual(l.columns, 4)   -- (1180 - 250 - 270) / 150
    assertEqual(l.tile, 165)
end)

test("a closed panel, and no third argument, leave the layout as it was", function()
    local L = Fresh()
    local closed = L.Compute(1180, 720, false)
    assertEqual(closed.panel, 0); assertEqual(closed.columns, 6); assertEqual(closed.tile, 155)
    local l = L.Compute(1180, 720)
    assertEqual(l.panel, 0); assertEqual(l.columns, 6); assertEqual(l.panelRoom, true)
end)

test("below 1100 wide there is no panel even when it is open", function()
    local L = Fresh()
    assertEqual(L.Compute(1099, 720, true).panel, 0)
    assertEqual(L.Compute(1099, 720, true).panelRoom, false)
    assertEqual(L.Compute(1100, 720, true).panel, 270)
end)

test("Clamp raises to the minimum", function()
    local w, h = Fresh().Clamp(600, 300, 1920, 1080)
    assertEqual(w, 820)
    assertEqual(h, 520)
end)

test("Clamp lowers to the screen", function()
    local w, h = Fresh().Clamp(3000, 2000, 1920, 1080)
    assertEqual(w, 1920)
    assertEqual(h, 1080)
end)

test("Clamp keeps a size that fits", function()
    local w, h = Fresh().Clamp(1180, 720, 1920, 1080)
    assertEqual(w, 1180)
    assertEqual(h, 720)
end)

test("the minimum wins on a screen smaller than the minimum", function()
    local w, h = Fresh().Clamp(1000, 700, 700, 400)
    assertEqual(w, 820)
    assertEqual(h, 520)
end)
