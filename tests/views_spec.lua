-- tests/views_spec.lua -- spec for addon/WoWify/Views.lua: the registry a second
-- window uses to tell the link layer what it shows. Pure logic, no frames.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local function Fresh()
    local ns = {}
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Views.lua"))("WoWify", ns)
    return ns.Views
end

test("Any is false with nothing registered", function()
    local Views = Fresh()
    assertEqual(Views.Any("IsVisible"), false)
end)

test("Any is true when one of two views answers true", function()
    local Views = Fresh()
    Views.Register("a", { IsVisible = function() return false end })
    Views.Register("b", { IsVisible = function() return true end })
    assertEqual(Views.Any("IsVisible"), true)
end)

test("a view without the function counts as false", function()
    local Views = Fresh()
    Views.Register("a", { IsVisible = function() return true end })
    assertEqual(Views.Any("ShowsQueue"), false, "no such function")
end)

test("only a true answer counts", function()
    local Views = Fresh()
    Views.Register("a", { IsVisible = function() return 1 end })
    assertEqual(Views.Any("IsVisible"), false)
end)

test("the unregister function removes exactly its view", function()
    local Views = Fresh()
    local off = Views.Register("a", { IsVisible = function() return true end })
    Views.Register("b", { ShowsQueue = function() return true end })
    off()
    assertEqual(Views.Any("IsVisible"), false, "a is gone")
    assertEqual(Views.Any("ShowsQueue"), true, "b stays")
end)

test("an old unregister function does not remove a view that replaced its id", function()
    local Views = Fresh()
    local off = Views.Register("a", { IsVisible = function() return true end })
    Views.Register("a", { IsVisible = function() return true end })
    off()
    assertEqual(Views.Any("IsVisible"), true)
end)

test("registering an id again replaces the view", function()
    local Views = Fresh()
    Views.Register("a", { IsVisible = function() return true end })
    Views.Register("a", { ShowsQueue = function() return true end })
    assertEqual(Views.Any("IsVisible"), false, "the first is replaced")
    assertEqual(Views.Any("ShowsQueue"), true)
end)

test("Refresh calls every view that has a Refresh, and one error does not stop the rest", function()
    local Views = Fresh()
    local calls = 0
    Views.Register("a", { Refresh = function() error("broken") end })
    Views.Register("b", { Refresh = function() calls = calls + 1 end })
    Views.Register("c", { IsVisible = function() return true end })
    Views.Refresh()
    assertEqual(calls, 1)
end)
