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

test("a new state is closed with nothing highlighted", function()
    Fresh()
    Check(K.New(), false, 0, "New")
end)

test("focus and text open the list when there are lines and close it when there are none", function()
    Fresh()
    local s, a = Run({ { "focus", 3 } })
    Check(s, true, 0, "focus with lines")
    assertEqual(a, nil, "focus action")
    Check(Run({ { "focus", 0 } }), false, 0, "focus without lines")
    s = Run({ { "focus", 3 }, { "down", 3 }, { "text", 2 } })
    Check(s, true, 0, "text resets the highlight")
    Check(Run({ { "focus", 3 }, { "text", 0 } }), false, 0, "text without lines closes")
end)

test("down walks the lines and wraps to none, up goes the other way", function()
    Fresh()
    local s, _, seen = Run({ { "focus", 3 }, { "down", 3 }, { "down", 3 }, { "down", 3 }, { "down", 3 } })
    assertEqual(table.concat(seen, ","), "0,1,2,3,0", "down walks and wraps to none")
    Check(s, true, 0, "after wrap")
    _, _, seen = Run({ { "up", 3 }, { "up", 3 }, { "up", 3 }, { "up", 3 } }, s)
    assertEqual(table.concat(seen, ","), "3,2,1,0", "up from none goes to the last, then back")
end)

test("Enter picks the highlighted line and closes the list", function()
    Fresh()
    local s, a = Run({ { "focus", 3 }, { "down", 3 }, { "down", 3 }, { "enter", 3 } })
    assertEqual(a.type, "pick", "enter picks")
    assertEqual(a.index, 2, "picked index")
    Check(s, false, 0, "after pick")
end)

test("Enter with nothing highlighted, with the list closed, or past the lines searches the text", function()
    Fresh()
    local s, a = Run({ { "focus", 3 }, { "enter", 3 } })
    assertEqual(a.type, "submit", "enter with no highlight submits")
    Check(s, false, 0, "after submit")
    s, a = Run({ { "enter", 3 } })
    assertEqual(a.type, "submit", "enter while closed submits")
    Check(s, false, 0, "closed enter")
    local _, past = K.Step({ open = true, highlight = 5 }, "enter", 3)
    assertEqual(past.type, "submit", "a highlight past the lines submits")
end)

test("the first Escape closes the list, the second leaves the box, typing reopens", function()
    Fresh()
    local s, a = Run({ { "focus", 3 }, { "down", 3 }, { "escape", 3 } })
    assertEqual(a.type, "close", "first escape closes")
    Check(s, false, 0, "after first escape")
    s, a = K.Step(s, "escape", 3)
    assertEqual(a.type, "defocus", "second escape defocuses")
    Check(s, false, 0, "after second escape")
    s = K.Step(s, "text", 3)
    Check(s, true, 0, "typing reopens")
end)

test("after Escape new lines do not reopen the list but Down does", function()
    Fresh()
    local s = Run({ { "focus", 3 }, { "escape", 3 } })
    s = K.Step(s, "lines", 4)
    Check(s, false, 0, "lines does not reopen")
    local a
    s, a = K.Step(s, "down", 3)
    assertEqual(a.type, "open", "down opens")
    Check(s, true, 0, "opened by down")
    s, a = K.Step(s, "down", 3)
    assertEqual(a, nil, "second down has no action")
    Check(s, true, 1, "second down highlights")
end)

test("Down and Up do nothing while the list is closed and empty or closed", function()
    Fresh()
    local s, a = K.Step(K.New(), "down", 0)
    assertEqual(a, nil, "down with no lines does nothing")
    Check(s, false, 0, "down with no lines")
    s, a = K.Step(K.New(), "up", 3)
    assertEqual(a, nil, "up while closed does nothing")
    Check(s, false, 0, "up while closed")
end)

test("changed lines cut the highlight, keep it, or close an empty list", function()
    Fresh()
    local s = K.Step({ open = true, highlight = 3 }, "lines", 2)
    Check(s, true, 2, "highlight is cut to the lines")
    s = K.Step({ open = true, highlight = 1 }, "lines", 2)
    Check(s, true, 1, "highlight kept")
    s = K.Step({ open = true, highlight = 1 }, "lines", 0)
    Check(s, false, 0, "no lines closes")
end)

test("losing focus closes the list without an action", function()
    Fresh()
    local s, a = K.Step({ open = true, highlight = 2 }, "blur", 3)
    Check(s, false, 0, "blur")
    assertEqual(a, nil, "blur action")
end)

test("a click on a valid line picks it and an invalid click changes nothing", function()
    Fresh()
    local s, a = K.Step({ open = true, highlight = 1 }, "click", 2, 3)
    assertEqual(a.type, "pick", "click picks")
    assertEqual(a.index, 2, "clicked index")
    Check(s, false, 0, "click closes")
    s, a = K.Step({ open = true, highlight = 1 }, "click", 4, 3)
    assertEqual(a, nil, "invalid click has no action")
    Check(s, true, 1, "invalid click changes nothing")
    local _, zero = K.Step({ open = true, highlight = 1 }, "click", 0, 3)
    assertEqual(zero, nil, "click on 0")
end)

test("removing a line reports it and keeps the state", function()
    Fresh()
    local s, a = K.Step({ open = true, highlight = 2 }, "remove", 1)
    assertEqual(a.type, "remove", "remove action")
    assertEqual(a.index, 1, "remove index")
    Check(s, true, 2, "remove keeps the state")
end)

test("Step never changes the state it is given", function()
    Fresh()
    local state = { open = true, highlight = 2 }
    for _, event in ipairs({ "focus", "text", "lines", "down", "up", "enter", "escape", "blur", "click", "remove" }) do
        K.Step(state, event, 2, 3)
        assertEqual(state.open, true, event .. " leaves the argument open")
        assertEqual(state.highlight, 2, event .. " leaves the argument highlight")
    end
end)

test("an unknown event returns the same state and no action", function()
    Fresh()
    local s, a = K.Step({ open = true, highlight = 2 }, "nonsense", 3)
    assertEqual(s.open, true, "unknown event keeps open")
    assertEqual(s.highlight, 2, "unknown event keeps highlight")
    assertEqual(a, nil, "unknown event has no action")
end)

test("the list opens when lines arrive for text that had no line to show", function()
    Fresh()
    local s = Run({ { "focus", 0 } })
    Check(s, false, 0, "nothing to show")
    s = K.Step(s, "text", 0)
    Check(s, false, 0, "typed text with only the searching line")
    local a
    s, a = K.Step(s, "lines", 4)
    Check(s, true, 0, "results arrive")
    assertEqual(a, nil, "no action")
    s = K.Step(s, "escape", 4)
    Check(s, false, 0, "escape closes")
    s = K.Step(s, "lines", 5)
    Check(s, false, 0, "more results do not reopen a dismissed list")
    s = K.Step(s, "text", 5)
    Check(s, true, 0, "another letter opens it again")
end)

test("a list closed for lack of lines opens again when lines come, but a dismissed one does not", function()
    Fresh()
    local s = Run({ { "focus", 3 }, { "lines", 0 } })
    Check(s, false, 0, "no lines closes")
    s = K.Step(s, "lines", 2)
    Check(s, true, 0, "lines open it again")
    local function dismissedBy(event, n, count)
        local closed = K.Step({ open = true, highlight = 1 }, event, n, count)
        return (K.Step(closed, "lines", 3))
    end
    Check(dismissedBy("enter", 3), false, 0, "enter dismisses")
    Check(dismissedBy("blur", 3), false, 0, "blur dismisses")
    Check(dismissedBy("click", 2, 3), false, 0, "click dismisses")
    Check(dismissedBy("escape", 3), false, 0, "escape dismisses")
    local focused = K.Step(K.Step({ open = true, highlight = 1 }, "blur", 3), "focus", 3)
    Check(focused, true, 0, "focus clears it")
    local down = K.Step(K.Step({ open = true, highlight = 1 }, "escape", 3), "down", 3)
    local again = K.Step(K.Step(down, "escape", 3), "lines", 3)
    Check(again, false, 0, "down opens, and a new escape dismisses again")
end)

test("a stale highlight above the line count is cut before Up moves it", function()
    Fresh()
    local s = K.Step({ open = true, highlight = 5 }, "up", 3)
    Check(s, true, 2, "cut to three, then one up")
end)

test("remove ignores an index that is not a whole number from one", function()
    Fresh()
    for _, bad in ipairs({ 0, -1, 1.5 }) do
        local s, a = K.Step({ open = true, highlight = 1 }, "remove", bad)
        assertEqual(a, nil, "no action for " .. bad)
        Check(s, true, 1, "state kept for " .. bad)
    end
    local _, none = K.Step({ open = true, highlight = 1 }, "remove", nil)
    assertEqual(none, nil, "no action for nil")
end)
