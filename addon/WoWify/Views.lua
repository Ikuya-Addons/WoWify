local _, ns = ...

-- Views.lua -- the registry of windows that show the player's data. The link
-- layer asks it, besides the small player, whether anything is on screen and
-- which lists are being looked at. It holds no frames and calls no game API.
--
-- A view is a table of optional functions that each return a boolean:
-- IsVisible, ShowsQueue, ShowsLibrary, ShowsSearch, ShowsLyrics. It may also
-- have a `Refresh` function (see Views.Refresh).

local Views = {}
ns.Views = Views

local registered = {}

-- Adds `view` under `id`, replacing what was there. Returns a function that
-- removes it again; that function does nothing once the id belongs to another
-- view.
function Views.Register(id, view)
    registered[id] = view
    return function()
        if registered[id] == view then registered[id] = nil end
    end
end

-- Is any registered view answering `true` to `question`? A view without that
-- function counts as false.
function Views.Any(question)
    for _, view in pairs(registered) do
        local ask = view[question]
        if ask and ask() == true then return true end
    end
    return false
end

-- Asks every view that has a `Refresh` function to redraw from the current
-- state: for a change that alters how the same state is shown and that no
-- State key announces (a setting, the Listen Along role). One view's error
-- does not stop the others.
function Views.Refresh()
    for _, view in pairs(registered) do
        local refresh = view.Refresh
        if refresh then pcall(refresh) end
    end
end
