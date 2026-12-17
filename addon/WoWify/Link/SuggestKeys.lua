local _, ns = ...

-- SuggestKeys: what the keys do to the suggestion list. A state is
-- { open = boolean, highlight = number } (highlight 0 is none); Step takes a
-- state and an event and returns a new state and an action (or nil). The state
-- passed in is never changed. n is the count of lines that can be picked,
-- except for "click" and "remove", where it is a line index.
local Keys = {}
ns.Link = ns.Link or {}
ns.Link.SuggestKeys = Keys

function Keys.New()
    return { open = false, highlight = 0 }
end

local function State(open, highlight)
    return { open = open, highlight = highlight }
end

local Events = {}

local function Reset(_, n)
    return State(n > 0, 0)
end
Events.focus = Reset
Events.text = Reset

function Events.lines(state, n)
    if not state.open then return state end
    if n == 0 then return State(false, 0) end
    return State(true, math.min(state.highlight, n))
end

function Events.down(state, n)
    if not state.open then
        if n > 0 then return State(true, 0), { type = "open" } end
        return state
    end
    local h = state.highlight + 1
    if h > n then h = 0 end
    return State(true, h)
end

function Events.up(state, n)
    if not state.open then return state end
    local h = state.highlight - 1
    if h < 0 then h = n end
    return State(true, h)
end

function Events.enter(state, n)
    local h = state.highlight
    if h >= 1 and h <= n then return State(false, 0), { type = "pick", index = h } end
    return State(false, 0), { type = "submit" }
end

function Events.escape(state)
    if state.open then return State(false, 0), { type = "close" } end
    return state, { type = "defocus" }
end

function Events.blur()
    return State(false, 0)
end

function Events.click(state, index, count)
    if type(index) == "number" and type(count) == "number"
        and index >= 1 and index <= count and index == math.floor(index) then
        return State(false, 0), { type = "pick", index = index }
    end
    return state
end

function Events.remove(state, index)
    return state, { type = "remove", index = index }
end

function Keys.Step(state, event, n, count)
    local handler = Events[event]
    if not handler then return state end
    return handler(state, n or 0, count)
end
