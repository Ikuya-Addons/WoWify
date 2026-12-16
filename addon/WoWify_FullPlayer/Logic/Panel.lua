local _, ns = ...

-- The right-hand panel of the full player: whether it is open and which view it
-- shows (now playing, queue or lyrics). Pure logic, no frames, no game API.

local Panel = {
    VIEWS = { "now", "queue", "lyrics" },
}
ns.Panel = Panel

local KNOWN = {}
for _, view in ipairs(Panel.VIEWS) do KNOWN[view] = true end

local Model = {}
Model.__index = Model

function Panel.New(db)
    local model = setmetatable({ db = db }, Model)
    model.open = db.panelOpen ~= false
    model.view = KNOWN[db.panelView] and db.panelView or "now"
    return model
end

function Model:IsOpen() return self.open end
function Model:View() return self.view end

function Model:Save()
    self.db.panelOpen = self.open
    self.db.panelView = self.view
end

-- A press on a view button: opens on it, switches to it, or closes when it is
-- already the view on screen. Returns whether anything changed.
function Model:Press(view)
    if not KNOWN[view] then return false end
    if self.open and self.view == view then
        self.open = false
    else
        self.open = true
        self.view = view
    end
    self:Save()
    return true
end

function Model:Close()
    if not self.open then return false end
    self.open = false
    self:Save()
    return true
end

function Panel.Shown(model, layout)
    return model:IsOpen() and layout.panel > 0
end

function Panel.ShowsQueue(model, layout)
    local view = model:View()
    return Panel.Shown(model, layout) and (view == "now" or view == "queue")
end

function Panel.ShowsLyrics(model, layout)
    return Panel.Shown(model, layout) and model:View() == "lyrics"
end

function Panel.ButtonState(model, layout, view)
    local enabled = layout.panelRoom
    return {
        active = Panel.Shown(model, layout) and model:View() == view,
        enabled = enabled,
        reasonKey = (not enabled) and "FULLPLAYER_PANEL_NO_ROOM" or nil,
    }
end
