-- tests/fullplayer_transition_spec.lua -- spec for the full player's open and close states.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local function Fresh()
    local ns = {}
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/Logic/Transition.lua"))("WoWify_FullPlayer", ns)
    return ns.Transition
end

local rows = {
    { "closed", "open", "opening", "playOpen" },
    { "closed", "instantOpen", "open", "snapOpen" },
    { "opening", "finished", "open", nil },
    { "opening", "close", "closing", "reverse" },
    { "opening", "hidden", "closed", "snapClosed" },
    { "opening", "instantOpen", "open", "snapOpen" },
    { "open", "close", "closing", "playClose" },
    { "open", "hidden", "closed", "snapClosed" },
    { "closing", "finished", "closed", "snapClosed" },
    { "closing", "open", "opening", "reverse" },
    { "closing", "hidden", "closed", "snapClosed" },
    { "closing", "instantOpen", "open", "snapOpen" },
    -- unlisted pairs keep the state and return no action
    { "open", "open", "open", nil },
    { "closed", "close", "closed", nil },
}

for _, row in ipairs(rows) do
    test(("%s + %s"):format(row[1], row[2]), function()
        local state, action = Fresh().Next(row[1], row[2])
        assertEqual(state, row[3], "state")
        assertEqual(action, row[4], "action")
    end)
end

test("SECONDS is a quarter second", function()
    assertEqual(Fresh().SECONDS, 0.25)
end)
