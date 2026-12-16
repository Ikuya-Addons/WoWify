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
    local rig = { builders = {}, presses = {}, calls = {}, tips = {} }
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
            Colours = function()
                return { text = colour, muted = colour, raised = { name = "raised" }, hover = { name = "hover" } }
            end,
        },
        RightPanel = { Register = function(view, builder) rig.builders[view] = builder end },
        Window = { PressPanel = function(view) rig.presses[#rig.presses + 1] = view end },
        api = {
            Themes = { Current = function() return rig.theme end },
            State = { Get = function() return rig.state end },
            Player = {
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
