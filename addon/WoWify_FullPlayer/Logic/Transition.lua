local _, ns = ...

-- State machine for opening and closing the full player window. Next returns the new
-- state and the action the window should run; unlisted pairs change nothing.

local Transition = { SECONDS = 0.25 }
ns.Transition = Transition

local TABLE = {
    closed = {
        open = { "opening", "playOpen" },
        instantOpen = { "open", "snapOpen" },
    },
    opening = {
        finished = { "open", nil },
        close = { "closing", "reverse" },
        hidden = { "closed", "snapClosed" },
        instantOpen = { "open", "snapOpen" },
    },
    open = {
        close = { "closing", "playClose" },
        hidden = { "closed", "snapClosed" },
    },
    closing = {
        finished = { "closed", "snapClosed" },
        open = { "opening", "reverse" },
        hidden = { "closed", "snapClosed" },
        instantOpen = { "open", "snapOpen" },
    },
}

function Transition.Next(state, event)
    local row = TABLE[state]
    local step = row and row[event]
    if not step then return state, nil end
    return step[1], step[2]
end
