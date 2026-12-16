-- tests/fullplayer_rightpanel_spec.lua -- spec for the full player's right-hand panel: the
-- card, its three tabs and the host that shows one view at a time, against fake frames and
-- a fake window. Nothing here draws anything: layout and look are checked in game.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)), 2)
    end
end

local ROOT = WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/"

-- A frame that remembers what the panel asks of it. Like the client, a font string refuses
-- text until a font was set. Unknown methods return the frame.
local function NewFrame(kind, parent)
    local f = { kind = kind, parent = parent, scripts = {}, shown = true, text = "", children = {},
        pointList = {} }
    if parent and parent.children then parent.children[#parent.children + 1] = f end
    function f:SetScript(name, fn) self.scripts[name] = fn end
    function f:SetShown(v) self.shown = v and true or false end
    function f:Show() self.shown = true end
    function f:Hide() self.shown = false end
    function f:SetSize(w, h) self.width, self.height = w, h end
    function f:SetWidth(w) self.width = w end
    function f:SetHeight(h) self.height = h end
    function f:SetFont() self.hasFont = true end
    function f:SetText(t)
        if kind == "FontString" and not self.hasFont then error("Font not set", 2) end
        self.text = t
    end
    function f:GetText() return self.text end
    function f:GetStringWidth() return #self.text * 6 end
    function f:CreateTexture() return NewFrame("Texture", self) end
    function f:CreateFontString() return NewFrame("FontString", self) end
    function f:SetPoint(...) self.pointList[#self.pointList + 1] = { ... } end
    function f:ClearAllPoints() self.pointList = {} end
    function f:SetAllPoints(target) self.allPoints = target end
    function f:SetTextColor(r, g, b) self.textColour = { r, g, b } end
    function f:SetColorTexture(r, g, b) self.colour = { r, g, b } end
    setmetatable(f, { __index = function(_, key)
        if key:sub(1, 1):lower() == key:sub(1, 1) then return nil end
        return function(obj) return obj end
    end })
    return f
end

local function Rig(opts)
    opts = opts or {}
    local saved = { CreateFrame = rawget(_G, "CreateFrame") }
    local rig = { builders = {}, painters = {}, presses = {}, created = 0, views = {} }
    rawset(_G, "CreateFrame", function(kind, _, parent)
        rig.created = rig.created + 1
        return NewFrame(kind, parent)
    end)
    rig.theme = { name = "a", tint = 1 }
    rig.state = { title = "x" }
    local ns = {
        L = setmetatable({}, { __index = function(_, k) return k end }),
        Skin = {
            ApplyRound = function(frame, c) frame.roundColour = c end,
            ApplyRim = function(frame, c) frame.rimColour = c end,
            Font = function(fontString) fontString.hasFont = true; return true end,
            Colours = function(theme)
                local t = theme and theme.tint or 1
                local c = { r = t, g = t, b = t, a = 1 }
                return { base = c, panelTop = c, text = c, muted = { r = 0.5, g = 0.5, b = 0.5, a = 1 },
                    accent = { r = 0.9, g = 0.1, b = 0.1, a = 1 }, rim = c }
            end,
        },
        api = {
            Themes = { Current = function() return rig.theme end },
            State = { Get = function() return rig.state end },
        },
    }
    ns.Window = {
        OnBuild = function(fn) rig.builders[#rig.builders + 1] = fn end,
        OnState = function(fn) rig.painters.state = fn end,
        OnTheme = function(fn) rig.painters.theme = fn end,
        OnLayout = function(fn) rig.painters.layout = fn end,
        GetLayout = function() return rig.layout end,
        -- As the real window: press the model, lay out again, repaint everything.
        PressPanel = function(view)
            rig.presses[#rig.presses + 1] = view
            if not ns.panel:Press(view) then return false end
            rig.layout = { panel = ns.panel:IsOpen() and 270 or 0 }
            rig.painters.layout(rig.layout)
            rig.painters.state(nil, rig.state)
            return true
        end,
    }
    assert(loadfile(ROOT .. "Logic/Panel.lua"))("WoWify_FullPlayer", ns)
    ns.panel = ns.Panel.New({ panelOpen = opts.open ~= false, panelView = opts.view })
    rig.layout = { panel = ns.panel:IsOpen() and 270 or 0 }
    assert(loadfile(ROOT .. "UI/RightPanel.lua"))("WoWify_FullPlayer", ns)
    rig.ns = ns
    rig.region = NewFrame("Frame")
    function rig.build() rig.builders[1]({ panel = rig.region }, rig.layout) end
    function rig.paint(changed) rig.painters.state(changed, rig.state) end
    -- Registers a view that records what it is asked.
    function rig.view(name)
        local rec = { name = name, builds = 0, paints = {}, themes = {}, layouts = 0 }
        ns.RightPanel.Register(name, function(host)
            rec.builds = rec.builds + 1
            rec.host = host
            rec.frame = NewFrame("Frame", host)
            return {
                frame = rec.frame,
                Paint = function(changed, state)
                    rec.paints[#rec.paints + 1] = { changed = changed, state = state }
                end,
                Theme = function(theme) rec.themes[#rec.themes + 1] = theme end,
                Layout = function() rec.layouts = rec.layouts + 1 end,
            }
        end)
        rig.views[name] = rec
        return rec
    end
    function rig.card() return rig.region.children[1] end
    function rig.tab(i) return rig.card().children[i] end
    function rig.restore() rawset(_G, "CreateFrame", saved.CreateFrame) end
    return rig
end

local function With(opts, fn)
    local rig = Rig(opts)
    local ok, err = pcall(fn, rig)
    rig.restore()
    if not ok then error(err, 0) end
end

test("tab widths: labels that fit keep their own width; ones that do not shrink by one factor", function()
    With(nil, function(rig)
        local TabWidths = rig.ns.RightPanel.TabWidths
        local fit = TabWidths({ 60, 40, 50 }, 242, 16)
        assertEqual(fit[1] .. "," .. fit[2] .. "," .. fit[3], "60,40,50")
        local cut = TabWidths({ 120, 80, 100 }, 232, 16) -- 300 of text, 200 left after the gaps
        local function near(a, b) return math.abs(a - b) < 1e-9 end
        assertEqual(near(cut[1], 80), true, "120 of 300 text in 200 is 80")
        assertEqual(near(cut[1] / 120, cut[2] / 80), true, "same factor for each")
        assertEqual(near(cut[2] / 80, cut[3] / 100), true, "same factor for each")
        assertEqual(near(cut[1] + cut[2] + cut[3] + 2 * 16, 232), true, "exactly the room")
    end)
end)

test("nothing is created while the panel is closed", function()
    With({ open = false }, function(rig)
        rig.build()
        rig.paint(nil)
        rig.painters.theme(rig.theme)
        rig.painters.layout({ panel = 0 })
        assertEqual(#rig.region.children, 0, "no card")
        assertEqual(rig.created, 0, "no frame at all")
    end)
end)

test("opening the panel builds the card once, with three tabs in order", function()
    With({ open = false }, function(rig)
        rig.build()
        rig.ns.Window.PressPanel("queue")
        assertEqual(#rig.region.children, 1, "one card")
        local created = rig.created
        rig.paint(nil)
        rig.painters.layout({ panel = 270 })
        assertEqual(rig.created, created, "nothing built again")
        local card = rig.card()
        assertEqual(card.roundColour ~= nil and card.rimColour ~= nil, true, "card skinned")
        assertEqual(rig.tab(1).label.text, "FULLPLAYER_PANEL_NOW")
        assertEqual(rig.tab(2).label.text, "FULLPLAYER_PANEL_QUEUE")
        assertEqual(rig.tab(3).label.text, "FULLPLAYER_PANEL_LYRICS")
    end)
end)

test("a panel that is built open builds its card at once", function()
    With(nil, function(rig)
        rig.build()
        assertEqual(#rig.region.children, 1)
    end)
end)

test("a builder runs once, on the first show of its view, and not for the other views", function()
    With({ view = "now" }, function(rig)
        local now, queue, lyrics = rig.view("now"), rig.view("queue"), rig.view("lyrics")
        rig.build()
        assertEqual(now.builds + queue.builds + lyrics.builds, 0, "not built before a paint")
        rig.paint(nil)
        rig.paint({ title = true })
        assertEqual(now.builds, 1)
        assertEqual(queue.builds, 0)
        assertEqual(lyrics.builds, 0)
        assertEqual(now.host ~= nil and now.host.parent, rig.card(), "the host is in the card")
        assertEqual(now.frame.allPoints, now.host, "the view fills the host")
        rig.ns.Window.PressPanel("queue")
        rig.ns.Window.PressPanel("now")
        assertEqual(now.builds, 1, "built once")
        assertEqual(queue.builds, 1)
        assertEqual(lyrics.builds, 0)
    end)
end)

test("a first-built view gets the theme, then a full paint", function()
    With(nil, function(rig)
        local now = rig.view("now")
        rig.build()
        rig.paint({ title = true })
        assertEqual(#now.themes, 1)
        assertEqual(now.themes[1], rig.theme)
        assertEqual(#now.paints, 1)
        assertEqual(now.paints[1].changed, nil, "painted from nothing known")
        assertEqual(now.paints[1].state, rig.state)
    end)
end)

test("switching hides the old view, shows the new one and paints it in full", function()
    With(nil, function(rig)
        local now, queue = rig.view("now"), rig.view("queue")
        rig.build()
        rig.paint(nil)
        assertEqual(now.frame.shown, true)
        rig.ns.Window.PressPanel("queue")
        assertEqual(now.frame.shown, false, "old view hidden")
        assertEqual(queue.frame.shown, true, "new view shown")
        assertEqual(#queue.paints, 1)
        assertEqual(queue.paints[1].changed, nil, "full paint")
        rig.ns.Window.PressPanel("now")
        assertEqual(queue.frame.shown, false)
        assertEqual(now.frame.shown, true, "shown again")
        assertEqual(#now.paints, 2)
        assertEqual(now.paints[2].changed, nil, "full paint on the way back")
    end)
end)

test("a state change goes to the active view only", function()
    With(nil, function(rig)
        local now, queue = rig.view("now"), rig.view("queue")
        rig.build()
        rig.paint(nil)
        rig.ns.Window.PressPanel("queue")
        local n, q = #now.paints, #queue.paints
        local changed = { queue = true }
        rig.paint(changed)
        assertEqual(#now.paints, n, "hidden view not painted")
        assertEqual(#queue.paints, q + 1)
        assertEqual(queue.paints[q + 1].changed, changed)
    end)
end)

test("a layout change goes to the active view only", function()
    With(nil, function(rig)
        local now, queue = rig.view("now"), rig.view("queue")
        rig.build()
        rig.paint(nil)
        rig.ns.Window.PressPanel("queue")
        local n, q = now.layouts, queue.layouts
        rig.painters.layout({ panel = 270 })
        assertEqual(now.layouts, n)
        assertEqual(queue.layouts, q + 1)
    end)
end)

test("a theme change reaches every built view, hidden ones too", function()
    With(nil, function(rig)
        local now, queue, lyrics = rig.view("now"), rig.view("queue"), rig.view("lyrics")
        rig.build()
        rig.paint(nil)
        rig.ns.Window.PressPanel("queue")
        local other = { name = "b", tint = 0.25 }
        rig.theme = other
        rig.painters.theme(other)
        assertEqual(now.themes[#now.themes], other, "hidden view")
        assertEqual(queue.themes[#queue.themes], other, "active view")
        assertEqual(#lyrics.themes, 0, "a view never built is not themed")
        assertEqual(rig.card().roundColour.r, 0.25, "the card too")
    end)
end)

test("closed, nothing is forwarded; a theme change meanwhile reaches the views once it opens", function()
    With(nil, function(rig)
        local now = rig.view("now")
        rig.build()
        rig.paint(nil)
        rig.ns.Window.PressPanel("now") -- closes
        local themes, paints = #now.themes, #now.paints
        local other = { name = "b", tint = 0.25 }
        rig.theme = other
        rig.painters.theme(other)
        rig.paint({ title = true })
        rig.painters.layout({ panel = 0 })
        assertEqual(#now.themes, themes, "no theme while closed")
        assertEqual(#now.paints, paints, "no paint while closed")
        rig.ns.Window.PressPanel("now") -- opens
        assertEqual(now.themes[#now.themes], other, "themed when it shows again")
        -- The layout callback paints it, and the press's own repaint follows.
        assertEqual(#now.paints, paints + 2, "painted in full when it shows again")
        assertEqual(now.paints[#now.paints].changed, nil)
    end)
end)

test("a view with no builder leaves the host empty without an error", function()
    With(nil, function(rig)
        rig.build()
        rig.paint(nil)
        rig.paint({ title = true })
        rig.ns.Window.PressPanel("lyrics")
        assertEqual(#rig.card().children, 4, "three tabs and the host")
        assertEqual(#rig.card().children[4].children, 0, "host empty")
    end)
end)

test("a builder registered after the card exists is used on the next paint", function()
    With(nil, function(rig)
        rig.build()
        rig.paint(nil)
        local now = rig.view("now")
        rig.paint(nil)
        assertEqual(now.builds, 1)
        assertEqual(#now.paints, 1)
        rig.paint({ title = true })
        assertEqual(now.builds, 1)
        assertEqual(#now.paints, 2)
    end)
end)

test("a tab press: the active tab does nothing, another asks the window for its view", function()
    With({ view = "now" }, function(rig)
        rig.view("now"); rig.view("queue")
        rig.build()
        rig.paint(nil)
        rig.tab(1).scripts.OnClick(rig.tab(1))
        assertEqual(#rig.presses, 0, "the active tab never closes the panel")
        assertEqual(rig.ns.panel:IsOpen(), true)
        rig.tab(2).scripts.OnClick(rig.tab(2))
        assertEqual(#rig.presses, 1)
        assertEqual(rig.presses[1], "queue")
        assertEqual(rig.ns.panel:View(), "queue")
        rig.tab(2).scripts.OnClick(rig.tab(2))
        assertEqual(#rig.presses, 1, "now the active one")
        rig.tab(3).scripts.OnClick(rig.tab(3))
        assertEqual(rig.presses[2], "lyrics")
    end)
end)

test("the active tab has the accent line and the text colour; the others are muted", function()
    With({ view = "queue" }, function(rig)
        rig.build()
        rig.paint(nil)
        assertEqual(rig.tab(2).line.shown, true)
        assertEqual(rig.tab(1).line.shown, false)
        assertEqual(rig.tab(3).line.shown, false)
        assertEqual(rig.tab(2).label.textColour[1], 1, "text colour")
        assertEqual(rig.tab(1).label.textColour[1], 0.5, "muted")
        assertEqual(rig.tab(2).line.height, 2, "two units, not a hairline")
        rig.ns.Window.PressPanel("lyrics")
        assertEqual(rig.tab(2).line.shown, false)
        assertEqual(rig.tab(3).line.shown, true)
        assertEqual(rig.tab(3).label.textColour[1], 1)
    end)
end)

-- Narrows and widens through the layout callback alone, as a resize does: no repaint
-- follows from the window.
local function Resize(rig, width)
    rig.layout = { panel = width }
    rig.painters.layout(rig.layout)
end

test("widened again by a resize alone, a view built earlier is painted in full once", function()
    With(nil, function(rig)
        local now = rig.view("now")
        rig.build()
        rig.paint(nil)
        assertEqual(#now.paints, 1)
        Resize(rig, 0)
        assertEqual(#now.paints, 1, "nothing while there is no room")
        rig.paint({ title = true })
        assertEqual(#now.paints, 1)
        Resize(rig, 270)
        assertEqual(#now.paints, 2, "painted again, once")
        assertEqual(now.paints[2].changed, nil, "in full, not a partial change")
        assertEqual(now.paints[2].state, rig.state)
        Resize(rig, 270)
        assertEqual(#now.paints, 2, "a layout that changes nothing paints nothing")
    end)
end)

test("a window opened without room builds and paints the card and the view when first widened", function()
    With({ view = "queue" }, function(rig)
        local now, queue = rig.view("now"), rig.view("queue")
        rig.layout = { panel = 0 } -- the choice is open, there is no room
        rig.build()
        rig.paint(nil)
        assertEqual(#rig.region.children, 0, "no card yet")
        Resize(rig, 270)
        assertEqual(#rig.region.children, 1, "the card is built")
        assertEqual(queue.builds, 1, "the active view is built")
        assertEqual(now.builds, 0)
        assertEqual(#queue.paints, 1, "painted once")
        assertEqual(queue.paints[1].changed, nil, "in full")
        assertEqual(queue.frame.shown, true)
        assertEqual(rig.tab(2).line.shown, true, "the tab shows the view")
    end)
end)

test("a layout and a state callback before the build make nothing and call no view builder", function()
    With({ view = "now" }, function(rig)
        local now = rig.view("now")
        rig.painters.layout(rig.layout) -- as the window's first sizing: the panel region is not known yet
        rig.paint(nil)
        rig.painters.theme(rig.theme)
        assertEqual(now.builds, 0, "no view builder ran")
        assertEqual(rig.created, 0, "no frame was made")
        assertEqual(#now.paints, 0, "nothing painted")
        rig.build()
        rig.paint(nil)
        assertEqual(now.builds, 1, "built once, after the build")
        assertEqual(now.host ~= nil, true, "with a real host")
        assertEqual(now.host.parent, rig.card(), "in the card")
        assertEqual(#now.paints, 1, "painted once")
        assertEqual(now.paints[1].changed, nil, "in full")
        rig.paint({ title = true })
        assertEqual(now.builds, 1, "still once")
    end)
end)
