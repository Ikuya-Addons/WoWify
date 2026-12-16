-- tests/fullplayer_nav_spec.lua -- spec for the full player's page history and address keys.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local function Fresh()
    local ns = {}
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/Logic/Nav.lua"))("WoWify_FullPlayer", ns)
    return ns.Nav
end

local function List(item) return { kind = "list", item = item } end

test("equal addresses share a key and different items do not", function()
    local Nav = Fresh()
    assertEqual(Nav.Key(List("a")), Nav.Key(List("a")))
    assert(Nav.Key(List("a")) ~= Nav.Key(List("b")), "items differ")
    assert(Nav.Key({ kind = "library" }) ~= Nav.Key(List("a")), "kinds differ")
end)

test("the artist name is display only", function()
    local Nav = Fresh()
    assertEqual(Nav.Key({ kind = "artist", query = "q", item = 1, name = "x" }),
        Nav.Key({ kind = "artist", query = "q", item = 1, name = "y" }))
end)

test("the same item under different queries is a different page", function()
    local Nav = Fresh()
    assert(Nav.Key({ kind = "artist", query = "a", item = 1 })
        ~= Nav.Key({ kind = "artist", query = "b", item = 1 }))
    assert(Nav.Key({ kind = "searchList", query = "a", item = 1 })
        ~= Nav.Key({ kind = "searchList", query = "b", item = 1 }))
    assert(Nav.Key({ kind = "searchList", query = "a", item = 1, artist = 2 })
        ~= Nav.Key({ kind = "searchList", query = "a", item = 1 }))
end)

test("a query containing the separator cannot collide", function()
    local Nav = Fresh()
    assert(Nav.Key({ kind = "artist", query = "a|1", item = 2 })
        ~= Nav.Key({ kind = "artist", query = "a", item = "1|2" }))
    assert(Nav.Key({ kind = "search", query = "a:b" }) ~= Nav.Key({ kind = "search", query = "a" }))
end)

test("back then forward returns the same addresses", function()
    local Nav = Fresh()
    local nav = Nav.New(50)
    local a, b, c = List(1), List(2), List(3)
    nav:Go(a); nav:Go(b); nav:Go(c)
    assertEqual(nav:Back(), b)
    assertEqual(nav:Back(), a)
    assertEqual(nav:Forward(), b)
    assertEqual(nav:Current(), b)
    assertEqual(nav:CanBack(), true)
    assertEqual(nav:CanForward(), true)
end)

test("Back at the oldest and Forward at the newest return nil", function()
    local Nav = Fresh()
    local nav = Nav.New(50)
    nav:Go(List(1)); nav:Go(List(2))
    assertEqual(nav:Forward(), nil)
    assertEqual(nav:Current().item, 2)
    nav:Back()
    assertEqual(nav:Back(), nil)
    assertEqual(nav:Current().item, 1)
    assertEqual(nav:CanBack(), false)
end)

test("Go after Back clears the forward tail", function()
    local Nav = Fresh()
    local nav = Nav.New(50)
    nav:Go(List(1)); nav:Go(List(2)); nav:Back()
    nav:Go(List(3))
    assertEqual(nav:CanForward(), false)
    assertEqual(nav:Current().item, 3)
    assertEqual(nav:Back().item, 1)
end)

test("Go to the current key is a no-op", function()
    local Nav = Fresh()
    local nav = Nav.New(50)
    nav:Go(List(1)); nav:Go(List(2)); nav:Back()
    nav:Go(List(1))
    assertEqual(nav:CanForward(), true, "forward kept")
    nav:Forward()
    assertEqual(nav:Back().item, 1)
    assertEqual(nav:Back(), nil, "no duplicate entry")
end)

test("the 51st page drops the oldest", function()
    local Nav = Fresh()
    local nav = Nav.New(50)
    for i = 1, 51 do nav:Go(List(i)) end
    assertEqual(nav:Current().item, 51)
    local last
    while true do
        local a = nav:Back()
        if not a then break end
        last = a
    end
    assertEqual(last.item, 2)
end)

test("Replace swaps the current entry and keeps back and forward", function()
    local Nav = Fresh()
    local nav = Nav.New(50)
    nav:Go(List(1)); nav:Go(List(2)); nav:Go(List(3)); nav:Back()
    nav:Replace(List(9))
    assertEqual(nav:Current().item, 9)
    assertEqual(nav:CanForward(), true)
    assertEqual(nav:Forward().item, 3)
    nav:Back(); nav:Back()
    assertEqual(nav:Current().item, 1)
end)

test("an empty history has no current page", function()
    local nav = Fresh().New(50)
    assertEqual(nav:Current(), nil)
    assertEqual(nav:CanBack(), false)
    assertEqual(nav:Back(), nil)
    assertEqual(nav:Forward(), nil)
end)
