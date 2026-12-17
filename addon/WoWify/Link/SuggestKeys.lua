local _, ns = ...

-- SuggestKeys: what the keys do to the suggestion list. A state is
-- { open = boolean, highlight = number, dismissed = boolean } (highlight 0 is
-- none); Step takes a state and an event and returns a new state and an action
-- (or nil). The state passed in is never changed. n is the count of lines that
-- can be picked, except for "click" and "remove", where it is a line index.
-- dismissed is true after the player closed the list (Escape, Enter, a click,
-- leaving the box): new lines then do not reopen it. A list that is closed only
-- because it had nothing to show opens when lines arrive.
local Keys = {}
ns.Link = ns.Link or {}
ns.Link.SuggestKeys = Keys

function Keys.New()
    return { open = false, highlight = 0, dismissed = false }
end

local function State(open, highlight, dismissed)
    return { open = open, highlight = highlight, dismissed = dismissed == true }
end

local Events = {}

local function Reset(_, n)
    return State(n > 0, 0, false)
end
Events.focus = Reset
Events.text = Reset

function Events.lines(state, n)
    if not state.open then
        if state.dismissed or n <= 0 then return state end
        return State(true, 0, false)
    end
    if n == 0 then return State(false, 0, state.dismissed) end
    return State(true, math.min(state.highlight, n), false)
end

function Events.down(state, n)
    if not state.open then
        if n > 0 then return State(true, 0, false), { type = "open" } end
        return state
    end
    local h = state.highlight + 1
    if h > n then h = 0 end
    return State(true, h, false)
end

function Events.up(state, n)
    if not state.open then return state end
    local h = math.min(state.highlight, n) - 1
    if h < 0 then h = n end
    return State(true, h, false)
end

function Events.enter(state, n)
    local h = state.highlight
    if h >= 1 and h <= n then return State(false, 0, true), { type = "pick", index = h } end
    return State(false, 0, true), { type = "submit" }
end

function Events.escape(state)
    if state.open then return State(false, 0, true), { type = "close" } end
    return state, { type = "defocus" }
end

function Events.blur()
    return State(false, 0, true)
end

local function IsIndex(index)
    return type(index) == "number" and index >= 1 and index == math.floor(index)
end

function Events.click(state, index, count)
    if IsIndex(index) and type(count) == "number" and index <= count then
        return State(false, 0, true), { type = "pick", index = index }
    end
    return state
end

function Events.remove(state, index)
    if not IsIndex(index) then return state end
    return state, { type = "remove", index = index }
end

function Keys.Step(state, event, n, count)
    local handler = Events[event]
    if not handler then return state end
    return handler(state, n or 0, count)
end
