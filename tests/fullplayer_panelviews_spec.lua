-- tests/fullplayer_panelviews_spec.lua -- spec for the views of the full player's right-hand
-- panel (UI/Panel/*.lua): their pure models and their wiring against fake frames that count
-- the calls made on them. Nothing here draws anything: layout and look are checked in game.
--
-- The rig captures the builders the views register with RightPanel and hands them a fake
-- host; a view's file is loaded with Rig.load(name).

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)), 2)
    end
end

local ROOT = WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/"

-- A frame or region that counts what it is asked. Like the client, a font string refuses
-- text until a font was set. Unknown methods return the frame.
local function NewFrame(kind, parent, calls)
    local f = { kind = kind, parent = parent, scripts = {}, shown = true, text = "", children = {},
        calls = calls }
    if parent and parent.children then parent.children[#parent.children + 1] = f end
    local function Count(name) calls[name] = (calls[name] or 0) + 1 end
    function f:SetScript(name, fn) self.scripts[name] = fn end
    function f:SetShown(v) Count("SetShown"); self.shown = v and true or false end
    function f:IsShown() return self.shown end
    function f:Show() self.shown = true end
    function f:Hide() self.shown = false end
    function f:SetSize(w, h) self.width, self.height = w, h end
    function f:SetWidth(w) self.width = w end
    function f:SetHeight(h) self.height = h end
    function f:GetWidth() return self.width end
    function f:GetHeight() return self.height end
    function f:SetFont() self.hasFont = true end
    function f:SetText(t)
        if kind == "FontString" and not self.hasFont then error("Font not set", 2) end
        Count("SetText")
        self.text = t
    end
    function f:GetStringWidth() return #self.text * 6 end
    function f:SetTexture(path) Count("SetTexture"); self.texture = path end
    function f:SetTexCoord() Count("SetTexCoord") end
    function f:CreateTexture() return NewFrame("Texture", self, calls) end
    function f:CreateFontString() return NewFrame("FontString", self, calls) end
    function f:SetPoint(...) self.points = self.points or {}; self.points[#self.points + 1] = { ... } end
    function f:ClearAllPoints() self.points = nil end
    function f:SetAllPoints(target) self.allPoints = target end
    function f:SetTextColor(r, g, b) self.textColour = { r, g, b } end
    setmetatable(f, { __index = function(_, key)
        if key:sub(1, 1):lower() == key:sub(1, 1) then return nil end
        return function(obj) return obj end
    end })
    return f
end

local function Rig()
    local saved = { CreateFrame = rawget(_G, "CreateFrame"), GameTooltip = rawget(_G, "GameTooltip") }
    local rig = { builders = {}, presses = {}, calls = {}, tips = {}, menus = {}, refreshes = 0, canEdit = true }
    rawset(_G, "CreateFrame", function(kind, _, parent) return NewFrame(kind, parent, rig.calls) end)
    rawset(_G, "GameTooltip", {
        SetOwner = function(_, owner) rig.tips[#rig.tips + 1] = { owner = owner } end,
        SetText = function(_, text) rig.tips[#rig.tips].text = text end,
        AddLine = function(_, text) rig.tips[#rig.tips].line = text end,
        Show = function() end,
        Hide = function() rig.tips.hidden = (rig.tips.hidden or 0) + 1 end,
    })
    rig.theme = { name = "a" }
    local colour = { r = 1, g = 1, b = 1, a = 1 }
    local ns = {
        L = setmetatable({}, { __index = function(_, k) return k end }),
        Skin = {
            ApplyRound = function(frame, c) frame.roundColour = c end,
            Font = function(fontString) fontString.hasFont = true; return true end,
            SetIcon = function(texture, name) texture.icon = name; return true end,
            RowPatch = function(button, c) button.patch = c end,
            QuietRow = function() end,
            Colours = function()
                return { text = colour, muted = colour, accent = { r = 0, g = 1, b = 0, a = 1 },
                    raised = { name = "raised" }, hover = { name = "hover" } }
            end,
        },
        RightPanel = { Register = function(view, builder) rig.builders[view] = builder end },
        Notice = { Say = function() end },
        Window = { PressPanel = function(view) rig.presses[#rig.presses + 1] = view end },
        api = {
            Themes = { Current = function() return rig.theme end },
            State = { Get = function() return rig.state end },
            Panes = {
                List = {
                    -- The list pane: remembers how it was made; Refresh is counted.
                    Create = function(parent, opts)
                        local list = NewFrame("List", parent, rig.calls)
                        list.opts = opts
                        function list:Refresh() rig.refreshes = rig.refreshes + 1 end
                        rig.list = list
                        return list
                    end,
                    QueuePaneState = function(state, fixtureRunning)
                        rig.fixtureAsked = fixtureRunning
                        if type(state.queue) == "table" and #state.queue > 0 then return "rows" end
                        if (state.queueRev or 0) == 0 then return "noSource" end
                        if state.connected == true and state.queueRev ~= (state.queueHeldRev or 0) then
                            return "loading"
                        end
                        return "empty"
                    end,
                },
            },
            L = {
                WOWIFY_PANE_QUEUE_EMPTY = "queue empty", WOWIFY_PANE_QUEUE_LOADING = "queue loading",
                WOWIFY_PANE_QUEUE_NO_SOURCE = "queue no source",
            },
            Player = {
                QueueRowDetail = function(row)
                    local seconds = row.duration
                    return ("%s  %d:%02d"):format(row.artist, math.floor(seconds / 60), seconds % 60)
                end,
                CanEditQueue = function() return rig.canEdit end,
                OpenQueueMenu = function(index, anchor, notify)
                    rig.menus[#rig.menus + 1] = { index = index, anchor = anchor, notify = notify }
                end,
                ArtTexture = function(state) return state.artSlot and ("art\\" .. state.artSlot) or nil end,
                ArtistLine = function(artist, co)
                    if co and #co > 0 then return artist .. ", " .. table.concat(co, ", ") end
                    return artist or ""
                end,
            },
        },
    }
    rig.ns = ns
    rig.state = {}
    -- Loads the file of a view, which registers its builder.
    function rig.load(file) assert(loadfile(ROOT .. file))("WoWify_FullPlayer", ns) end
    -- Builds a view into a fake host of this size, themed and painted in full as the panel does.
    function rig.show(view, width, height, state)
        local host = NewFrame("Frame", nil, rig.calls)
        host.width, host.height = width or 242, height or 520
        local instance = rig.builders[view](host)
        instance.frame.allPoints = host
        instance.Theme(rig.theme)
        instance.Paint(nil, state or rig.state)
        rig.host = host
        return instance
    end
    function rig.restore()
        rawset(_G, "CreateFrame", saved.CreateFrame)
        rawset(_G, "GameTooltip", saved.GameTooltip)
    end
    return rig
end

local function With(_, fn)
    local rig = Rig()
    local ok, err = pcall(fn, rig)
    rig.restore()
    if not ok then error(err, 0) end
end

-- ============================================================================
-- Now playing
-- ============================================================================

local PLAYING = {
    connected = true, title = "Moonwell Static", artist = "Ember Coil", coArtists = {}, artSlot = 3,
    queue = { { title = "Cold Iron Morning", artist = "Sable Run", duration = 200 },
        { title = "Second", artist = "Other", duration = 100 } },
}

-- The box is the one Button child of the view's frame; the cover is its first texture.
local function Parts(instance)
    local frame = instance.frame
    local parts = { frame = frame }
    for _, child in ipairs(frame.children) do
        if child.kind == "Button" then parts.box = child end
    end
    parts.cover = frame.children[1]
    parts.texts = {}
    for _, child in ipairs(frame.children) do
        if child.kind == "FontString" then parts.texts[#parts.texts + 1] = child end
    end
    parts.title, parts.artist = parts.texts[1], parts.texts[2]
    return parts
end

test("now model: a playing song shows its cover, title, artist and the first queued song", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        local m = rig.ns.PanelNow.Model(PLAYING)
        assertEqual(m.idle, false)
        assertEqual(m.cover, "art\\3")
        assertEqual(m.title, "Moonwell Static")
        assertEqual(m.artist, "Ember Coil")
        assertEqual(m.next.title, "Cold Iron Morning")
        assertEqual(m.next.artist, "Sable Run")
    end)
end)

test("now model: co-artists go through the artist line", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        local m = rig.ns.PanelNow.Model({ connected = true, title = "T", artist = "A", coArtists = { "B" } })
        assertEqual(m.artist, "A, B")
    end)
end)

test("now model: not connected, or no title, is idle with the string, no cover, no artist and no next", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        local Model = rig.ns.PanelNow.Model
        local off = Model({ connected = false, title = "Moonwell Static", artSlot = 3, queue = PLAYING.queue })
        assertEqual(off.idle, true)
        assertEqual(off.title, "FULLPLAYER_NOTHING_PLAYING")
        assertEqual(off.artist, "")
        assertEqual(off.cover, nil)
        assertEqual(off.next, nil)
        local untitled = Model({ connected = true, queue = PLAYING.queue })
        assertEqual(untitled.idle, true)
        assertEqual(untitled.next, nil)
        assertEqual(Model(nil).idle, true, "no state at all")
    end)
end)

test("now model: connected with an empty queue has no next song", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        local state = { connected = true, title = "T", artist = "A", queue = {} }
        local m = rig.ns.PanelNow.Model(state)
        assertEqual(m.idle, false)
        assertEqual(m.next, nil)
        state.queue = nil
        assertEqual(rig.ns.PanelNow.Model(state).next, nil, "no queue field either")
    end)
end)

test("now model: a title with the doubled escape character passes through unchanged", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        local m = rig.ns.PanelNow.Model({ connected = true, title = "100|| Pure", artist = "A",
            queue = { { title = "a||b", artist = "c||d" } } })
        assertEqual(m.title, "100|| Pure")
        assertEqual(m.next.title, "a||b")
        assertEqual(m.next.artist, "c||d")
    end)
end)

test("now view registers as the now view and fills the first paint", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        assertEqual(type(rig.builders.now), "function")
        local p = Parts(rig.show("now", 242, 520, PLAYING))
        assertEqual(p.title.text, "Moonwell Static")
        assertEqual(p.artist.text, "Ember Coil")
        assertEqual(p.cover.texture, "art\\3")
        assertEqual(p.cover.shown, true)
        assertEqual(p.box.shown, true, "a next song and room for it")
    end)
end)

test("now view: the box is hidden without a next song", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        local state = { connected = true, title = "T", artist = "A", queue = {} }
        local view = rig.show("now", 242, 520, state)
        assertEqual(Parts(view).box.shown, false)
        view.Paint({ queue = true }, { connected = true, title = "T", artist = "A", queue = PLAYING.queue })
        assertEqual(Parts(view).box.shown, true, "a queue arrives")
        view.Paint({ queue = true }, state)
        assertEqual(Parts(view).box.shown, false, "and goes")
    end)
end)

test("now view: idle shows the string and the placeholder, with no box", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        local view = rig.show("now", 242, 520, { connected = false })
        local p = Parts(view)
        assertEqual(p.title.text, "FULLPLAYER_NOTHING_PLAYING")
        assertEqual(p.cover.shown, false)
        assertEqual(p.box.shown, false)
    end)
end)

test("now view: a change holding only the position sets no texture and no text", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        local view = rig.show("now", 242, 520, PLAYING)
        local before = {}
        for k, v in pairs(rig.calls) do before[k] = v end
        view.Paint({ position = true }, PLAYING)
        view.Paint({ playing = true, position = true, volume = true }, PLAYING)
        for k, v in pairs(rig.calls) do assertEqual(v, before[k], "calls to " .. k) end
    end)
end)

test("now view: the cover is set only when its path changed", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        local view = rig.show("now", 242, 520, PLAYING)
        local sets = rig.calls.SetTexture
        view.Paint({ title = true }, PLAYING)
        view.Paint({ artist = true }, PLAYING)
        assertEqual(rig.calls.SetTexture, sets, "same path, no new texture")
        local other = { connected = true, title = "Next", artist = "A", artSlot = 4, queue = {} }
        view.Paint({ title = true, artSlot = true }, other)
        assertEqual(rig.calls.SetTexture, sets + 1)
        assertEqual(Parts(view).cover.texture, "art\\4")
        view.Paint({ title = true, artSlot = true }, { connected = true, title = "No art", artist = "A", queue = {} })
        assertEqual(Parts(view).cover.shown, false, "no picture: the placeholder")
    end)
end)

test("now view: a queue change repaints the box and not the cover or the title", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        local view = rig.show("now", 242, 520, PLAYING)
        local p = Parts(view)
        local texts, textures = p.title.calls.SetText, p.title.calls.SetTexture
        local shownBefore = p.title.text
        local changedQueue = { connected = true, title = "Moonwell Static", artist = "Ember Coil",
            artSlot = 3, queue = { { title = "Brand New", artist = "Someone" } } }
        view.Paint({ queue = true }, changedQueue)
        assertEqual(p.title.text, shownBefore)
        assertEqual(rig.calls.SetTexture, textures)
        assertEqual(rig.calls.SetText, texts + 2, "the box's title and artist only")
    end)
end)

test("now view: a click on the box opens the queue view", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        local p = Parts(rig.show("now", 242, 520, PLAYING))
        p.box.scripts.OnClick(p.box)
        assertEqual(#rig.presses, 1)
        assertEqual(rig.presses[1], "queue")
    end)
end)

test("now view: the box lights on hover and is plain again after", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        local p = Parts(rig.show("now", 242, 520, PLAYING))
        local hover
        for _, child in ipairs(p.box.children) do
            if child.allPoints == p.box and child.roundColour and child.roundColour.name == "hover" then
                hover = child
            end
        end
        assertEqual(hover ~= nil, true, "a hover patch in the theme's hover colour")
        assertEqual(hover.shown, false)
        p.box.scripts.OnEnter(p.box)
        assertEqual(hover.shown, true)
        p.box.scripts.OnLeave(p.box)
        assertEqual(hover.shown, false)
    end)
end)

test("now view: a panel too short for the box hides it, and taller shows it again", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        local view = rig.show("now", 242, 330, PLAYING) -- the cover and the texts alone take 300
        local p = Parts(view)
        assertEqual(p.box.shown, false, "no room")
        rig.host.height = 520
        view.Layout()
        assertEqual(p.box.shown, true, "room now")
        rig.host.width = 200 -- narrower: a smaller cover leaves room again
        rig.host.height = 360
        view.Layout()
        assertEqual(p.cover.width, 200, "the cover is the host's width")
        assertEqual(p.cover.height, 200, "and square")
        assertEqual(p.box.shown, true)
    end)
end)

test("now view: built before the host has a width, it lays out when the size arrives, once per size", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        local view = rig.show("now", 0, 0, PLAYING) -- the anchors have not settled yet
        local p = Parts(view)
        assertEqual(p.cover.width, nil, "no cover size from a width of 0")
        assertEqual(type(view.frame.scripts.OnSizeChanged), "function", "watches its own size")
        view.frame.scripts.OnSizeChanged(view.frame, 0, 0)
        assertEqual(p.cover.width, nil, "still nothing for a width of 0")
        rig.host.width, rig.host.height = 242, 520
        view.frame.scripts.OnSizeChanged(view.frame, 242, 520)
        assertEqual(p.cover.width, 242, "laid out at the new width")
        assertEqual(p.cover.height, 242, "square")
        p.cover.width = "marker"
        view.frame.scripts.OnSizeChanged(view.frame, 242, 520)
        assertEqual(p.cover.width, "marker", "the same size again does nothing")
        rig.host.width = 200
        view.frame.scripts.OnSizeChanged(view.frame, 200, 520)
        assertEqual(p.cover.width, 200, "a new size lays out again")
    end)
end)

test("now view: the texts sit under the cover and the box under the texts", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        local p = Parts(rig.show("now", 242, 520, PLAYING))
        local function top(region) return -region.points[#region.points][5] end
        assertEqual(top(p.title) > 242, true, "the title starts below the cover")
        assertEqual(top(p.artist) >= top(p.title) + p.title.height, true, "the artist below the title")
        assertEqual(top(p.box) >= top(p.artist) + p.artist.height, true, "the box below the artist")
    end)
end)

test("now view: a cut title shows its full text in a tooltip, a whole one shows none", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Now.lua")
        local view = rig.show("now", 242, 520, PLAYING)
        local p = Parts(view)
        local hit
        for _, child in ipairs(p.frame.children) do
            if child.scripts.OnEnter and child.kind == "Frame" then hit = child end
        end
        p.title.width, p.artist.width = 500, 500
        hit.scripts.OnEnter(hit)
        assertEqual(#rig.tips, 0, "fits: no tooltip")
        p.title.width = 20
        hit.scripts.OnEnter(hit)
        assertEqual(#rig.tips, 1)
        assertEqual(rig.tips[1].text, "Moonwell Static")
        assertEqual(rig.tips[1].line, "Ember Coil")
    end)
end)

-- ============================================================================
-- Queue
-- ============================================================================

local QUEUE_STATE = {
    connected = true, title = "Moonwell Static", artist = "Ember Coil", coArtists = {}, queueRev = 4,
    queue = { { title = "Cold Iron Morning", artist = "Sable Run", duration = 200 },
        { title = "Second", artist = "Other", duration = 100 },
        { title = "Third", artist = "Another", duration = 75 } },
}

test("queue model: rows, with the playing song", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Queue.lua")
        local m = rig.ns.PanelQueue.Model(QUEUE_STATE, true)
        assertEqual(m.kind, "rows")
        assertEqual(m.rows, QUEUE_STATE.queue)
        assertEqual(m.now.title, "Moonwell Static")
        assertEqual(m.now.artist, "Ember Coil")
        assertEqual(rig.fixtureAsked, true, "the demo flag reaches the pane state")
    end)
end)

test("queue model: empty, no source and loading", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Queue.lua")
        local Model = rig.ns.PanelQueue.Model
        assertEqual(Model({ connected = true, title = "T", queueRev = 2, queueHeldRev = 2, queue = {} }).kind, "empty")
        assertEqual(Model({ connected = true, title = "T", queue = {} }).kind, "noSource")
        assertEqual(Model({ connected = true, title = "T", queueRev = 3, queueHeldRev = 2 }).kind, "loading")
    end)
end)

test("queue model: nothing playing has no now row", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Queue.lua")
        local Model = rig.ns.PanelQueue.Model
        assertEqual(Model({ connected = false, title = "T", queue = QUEUE_STATE.queue }).now, nil)
        assertEqual(Model({ connected = true, title = "" }).now, nil)
        assertEqual(Model(nil).now, nil)
        assertEqual(Model(nil).kind, "noSource")
    end)
end)

test("queue view: the empty sentences are the main addon's own", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Queue.lua")
        rig.state = { connected = true, title = "T", queueRev = 2, queueHeldRev = 2, queue = {} }
        rig.show("queue", 242, 520)
        local opts = rig.list.opts
        assertEqual(opts.getEmptyText(), "queue empty")
        rig.state = { queueRev = 0 }
        assertEqual(opts.getEmptyText(), "queue no source")
        rig.state = { connected = true, queueRev = 3, queueHeldRev = 2 }
        assertEqual(opts.getEmptyText(), "queue loading")
    end)
end)

test("queue view: the list is the queue and ends in the host", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Queue.lua")
        rig.state = QUEUE_STATE
        local view = rig.show("queue", 242, 300, QUEUE_STATE)
        assertEqual(rig.list.opts.getData(), QUEUE_STATE.queue)
        local bottom
        for _, p in ipairs(rig.list.points) do if p[1] == "BOTTOMRIGHT" then bottom = p end end
        assertEqual(bottom[2], view.frame, "anchored to the bottom of the view")
        assertEqual(bottom[3], "BOTTOMRIGHT")
    end)
end)

test("queue view: the playing song is painted and repainted only on its keys", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Queue.lua")
        local view = rig.show("queue", 242, 520, QUEUE_STATE)
        local texts = {}
        for _, child in ipairs(view.frame.children) do
            if child.kind == "FontString" then texts[#texts + 1] = child end
        end
        local heading, title, artist, nextUp = texts[1], texts[2], texts[3], texts[4]
        assertEqual(heading.text, "FULLPLAYER_PANEL_NOW_HEADING")
        assertEqual(nextUp.text, "FULLPLAYER_PANEL_NEXT_UP")
        assertEqual(title.text, "Moonwell Static")
        assertEqual(artist.text, "Ember Coil")
        assertEqual(heading.shown, true)
        local before = rig.calls.SetText
        view.Paint({ position = true, queue = true }, QUEUE_STATE)
        assertEqual(rig.calls.SetText, before, "a position or queue change sets no text")
        view.Paint({ title = true }, { connected = true, title = "Other", artist = "Ember Coil", coArtists = {} })
        assertEqual(title.text, "Other")
        view.Paint({ connected = true }, { connected = false })
        assertEqual(heading.shown, false, "nothing playing: no heading")
        assertEqual(title.shown, false, "and no row")
        assertEqual(nextUp.shown, true, "the list's heading stays")
        view.Paint({ title = true }, QUEUE_STATE)
        assertEqual(heading.shown, true, "playing again")
    end)
end)

test("queue view: a right click on row 3 opens the menu with the notice's Say", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Queue.lua")
        rig.show("queue", 242, 520, QUEUE_STATE)
        local button = NewFrame("Button", nil, rig.calls)
        rig.list.opts.onRightClick(QUEUE_STATE.queue[3], 3, button)
        assertEqual(#rig.menus, 1)
        assertEqual(rig.menus[1].index, 3)
        assertEqual(rig.menus[1].anchor, button)
        assertEqual(rig.menus[1].notify, rig.ns.Notice.Say)
    end)
end)

test("queue view: rows light only when the queue can be edited, and a right click still opens the menu", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Queue.lua")
        rig.show("queue", 242, 520, QUEUE_STATE)
        assertEqual(rig.list.opts.isClickable(QUEUE_STATE.queue[1]), true)
        rig.canEdit = false
        assertEqual(rig.list.opts.isClickable(QUEUE_STATE.queue[1]), false)
        rig.list.opts.onRightClick(QUEUE_STATE.queue[1], 1, NewFrame("Button", nil, rig.calls))
        assertEqual(#rig.menus, 1, "the menu shows the reason")
        assertEqual(rig.list.opts.onClick, nil, "no left-click action")
    end)
end)

test("queue view: a row is two lines, the detail from the main addon, and no hover without edit rights", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Queue.lua")
        rig.show("queue", 242, 520, QUEUE_STATE)
        local button = setmetatable(NewFrame("Button", nil, rig.calls), nil) -- unknown fields are nil
        button.HookScript = function(self, name, fn) self.scripts["hook" .. name] = fn end
        rig.list.opts.renderRow(button, QUEUE_STATE.queue[1], 1, true)
        assertEqual(button.FQTitle.text, "Cold Iron Morning")
        assertEqual(button.FQDetail.text, "Sable Run  3:20")
        assertEqual(button.patch, nil, "no hover patch")
        button.ownerList = rig.list
        button.scripts.hookOnEnter(button)
        assertEqual(button.patch.name, "hover", "lit under the pointer")
        button.scripts.hookOnLeave(button)
        assertEqual(button.patch, nil)
        rig.canEdit = false
        button.scripts.hookOnEnter(button)
        assertEqual(button.patch, nil, "a follower's rows do not light")
    end)
end)

test("queue view: a theme change redraws the rows of a shown list only", function()
    With(nil, function(rig)
        rig.load("UI/Panel/Queue.lua")
        local view = rig.show("queue", 242, 520, QUEUE_STATE)
        local before = rig.refreshes
        view.frame.shown = false
        view.Theme(rig.theme)
        assertEqual(rig.refreshes, before, "a hidden view leaves the list alone")
        view.frame.shown = true
        view.Theme(rig.theme)
        assertEqual(rig.refreshes, before + 1)
    end)
end)

-- ============================================================================
-- Lyrics
-- ============================================================================

-- A fake lyrics pane that remembers how it was made.
local function FakeLyrics(rig)
    rig.lyricsMade = {}
    rig.ns.api.Panes.Lyrics = {
        Create = function(parent, opts)
            local pane = NewFrame("Frame", parent, rig.calls)
            rig.lyricsMade[#rig.lyricsMade + 1] = { parent = parent, opts = opts, pane = pane }
            return pane
        end,
    }
end

test("lyrics view: registers, and makes no pane until its builder runs", function()
    With(nil, function(rig)
        FakeLyrics(rig)
        rig.load("UI/Panel/Lyrics.lua")
        assertEqual(type(rig.builders.lyrics), "function")
        assertEqual(#rig.lyricsMade, 0, "nothing before the first show")
    end)
end)

test("lyrics view: one pane, the host holds its follow button and a right click does nothing", function()
    With(nil, function(rig)
        FakeLyrics(rig)
        rig.load("UI/Panel/Lyrics.lua")
        local host = NewFrame("Frame", nil, rig.calls)
        local view = rig.builders.lyrics(host)
        assertEqual(#rig.lyricsMade, 1)
        assertEqual(rig.lyricsMade[1].opts.followAnchor, host)
        assertEqual(rig.lyricsMade[1].opts.onRightClick, false)
        assertEqual(rig.lyricsMade[1].opts.large, true, "the panel is tall: more lines, bigger text")
        assertEqual(type(view.Paint), "function")
        view.Paint(nil, {})
        assertEqual(#rig.lyricsMade, 1, "a paint makes no second pane")
    end)
end)

test("lyrics view: the pane is a child of the view's frame, which is a child of the host and fills it", function()
    With(nil, function(rig)
        FakeLyrics(rig)
        rig.load("UI/Panel/Lyrics.lua")
        local host = NewFrame("Frame", nil, rig.calls)
        local view = rig.builders.lyrics(host)
        assertEqual(view.frame.parent, host)
        assertEqual(rig.lyricsMade[1].parent, view.frame, "hiding the view hides the pane")
        local pane = rig.lyricsMade[1].pane
        assertEqual(#pane.points, 2)
        assertEqual(pane.points[1][2], view.frame)
        assertEqual(pane.points[2][2], view.frame)
    end)
end)
