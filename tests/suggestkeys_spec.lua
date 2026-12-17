-- tests/suggestkeys_spec.lua -- spec for addon/WoWify/Link/SuggestKeys.lua: the
-- keyboard state machine of the suggestion list. Pure logic.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local ns, K

local function Fresh()
    ns = { Link = {} }
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Link/SuggestKeys.lua"))("WoWify", ns)
    K = ns.Link.SuggestKeys
end

-- Run threads the state through { event, n, count } steps and returns the final
-- state, the last action and the list of highlights seen.
local function Run(steps, state)
    state = state or K.New()
    local action
    local seen = {}
    for i = 1, #steps do
        local step = steps[i]
        state, action = K.Step(state, step[1], step[2], step[3])
        seen[i] = state.highlight
    end
    return state, action, seen
end

local function Check(state, open, highlight, message)
    assertEqual(state.open, open, message .. ": open")
    assertEqual(state.highlight, highlight, message .. ": highlight")
end

-- New
Fresh()
Check(K.New(), false, 0, "New")

-- focus and text
Fresh()
do
    local s, a = Run({ { "focus", 3 } })
    Check(s, true, 0, "focus with lines")
    assertEqual(a, nil, "focus action")
    Check(Run({ { "focus", 0 } }), false, 0, "focus without lines")
    s = Run({ { "focus", 3 }, { "down", 3 }, { "text", 2 } })
    Check(s, true, 0, "text resets the highlight")
    Check(Run({ { "focus", 3 }, { "text", 0 } }), false, 0, "text without lines closes")
end

-- down and up
Fresh()
do
    local s, _, seen = Run({ { "focus", 3 }, { "down", 3 }, { "down", 3 }, { "down", 3 }, { "down", 3 } })
    assertEqual(table.concat(seen, ","), "0,1,2,3,0", "down walks and wraps to none")
    Check(s, true, 0, "after wrap")
    _, _, seen = Run({ { "up", 3 }, { "up", 3 }, { "up", 3 }, { "up", 3 } }, s)
    assertEqual(table.concat(seen, ","), "3,2,1,0", "up from none goes to the last, then back")
end

-- enter
Fresh()
do
    local s, a = Run({ { "focus", 3 }, { "down", 3 }, { "down", 3 }, { "enter", 3 } })
    assertEqual(a.type, "pick", "enter picks")
    assertEqual(a.index, 2, "picked index")
    Check(s, false, 0, "after pick")
    s, a = Run({ { "focus", 3 }, { "enter", 3 } })
    assertEqual(a.type, "submit", "enter with no highlight submits")
    Check(s, false, 0, "after submit")
    s, a = Run({ { "enter", 3 } })
    assertEqual(a.type, "submit", "enter while closed submits")
    Check(s, false, 0, "closed enter")
    local _, past = K.Step({ open = true, highlight = 5 }, "enter", 3)
    assertEqual(past.type, "submit", "a highlight past the lines submits")
end

-- escape order
Fresh()
do
    local s, a = Run({ { "focus", 3 }, { "down", 3 }, { "escape", 3 } })
    assertEqual(a.type, "close", "first escape closes")
    Check(s, false, 0, "after first escape")
    s, a = K.Step(s, "escape", 3)
    assertEqual(a.type, "defocus", "second escape defocuses")
    Check(s, false, 0, "after second escape")
    s = K.Step(s, "text", 3)
    Check(s, true, 0, "typing reopens")

    -- closed by escape
    s = Run({ { "focus", 3 }, { "escape", 3 } })
    s = K.Step(s, "lines", 4)
    Check(s, false, 0, "lines does not reopen")
    local a2
    s, a2 = K.Step(s, "down", 3)
    assertEqual(a2.type, "open", "down opens")
    Check(s, true, 0, "opened by down")
    s, a2 = K.Step(s, "down", 3)
    assertEqual(a2, nil, "second down has no action")
    Check(s, true, 1, "second down highlights")
    s, a2 = K.Step(K.New(), "down", 0)
    assertEqual(a2, nil, "down with no lines does nothing")
    Check(s, false, 0, "down with no lines")
    s, a2 = K.Step(K.New(), "up", 3)
    assertEqual(a2, nil, "up while closed does nothing")
    Check(s, false, 0, "up while closed")
end

-- lines
Fresh()
do
    local s = K.Step({ open = true, highlight = 3 }, "lines", 2)
    Check(s, true, 2, "highlight is cut to the lines")
    s = K.Step({ open = true, highlight = 1 }, "lines", 2)
    Check(s, true, 1, "highlight kept")
    s = K.Step({ open = true, highlight = 1 }, "lines", 0)
    Check(s, false, 0, "no lines closes")
end

-- blur, click, remove
Fresh()
do
    local s, a = K.Step({ open = true, highlight = 2 }, "blur", 3)
    Check(s, false, 0, "blur")
    assertEqual(a, nil, "blur action")
    s, a = K.Step({ open = true, highlight = 1 }, "click", 2, 3)
    assertEqual(a.type, "pick", "click picks")
    assertEqual(a.index, 2, "clicked index")
    Check(s, false, 0, "click closes")
    s, a = K.Step({ open = true, highlight = 1 }, "click", 4, 3)
    assertEqual(a, nil, "invalid click has no action")
    Check(s, true, 1, "invalid click changes nothing")
    local _, zero = K.Step({ open = true, highlight = 1 }, "click", 0, 3)
    assertEqual(zero, nil, "click on 0")
    s, a = K.Step({ open = true, highlight = 2 }, "remove", 1)
    assertEqual(a.type, "remove", "remove action")
    assertEqual(a.index, 1, "remove index")
    Check(s, true, 2, "remove keeps the state")
end

-- purity and unknown events
Fresh()
do
    local state = { open = true, highlight = 2 }
    for _, event in ipairs({ "focus", "text", "lines", "down", "up", "enter", "escape", "blur", "click", "remove" }) do
        K.Step(state, event, 2, 3)
        assertEqual(state.open, true, event .. " leaves the argument open")
        assertEqual(state.highlight, 2, event .. " leaves the argument highlight")
    end
    local s, a = K.Step(state, "nonsense", 3)
    assertEqual(s.open, true, "unknown event keeps open")
    assertEqual(s.highlight, 2, "unknown event keeps highlight")
    assertEqual(a, nil, "unknown event has no action")
end
