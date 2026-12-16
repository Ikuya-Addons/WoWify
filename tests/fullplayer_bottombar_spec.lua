-- tests/fullplayer_bottombar_spec.lua -- spec for the full player's bottom bar: the pure
-- zones and model, then the behaviour of the widgets against fake frames, window and skin,
-- with the main addon's real State and Player logic behind them. Nothing here draws
-- anything: layout and look are checked in game.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local PATH = WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/UI/BottomBar.lua"
local MAIN = WOWIFY_REPO_ROOT .. "/addon/WoWify/"

-- Counters that show which widgets a repaint touched.
local counts

-- A frame that remembers what the bar asks of it. Unknown methods return the frame. Like the
-- client, a font string refuses text until a font was set.
local function NewFrame(kind, parent, rig)
    local f = { kind = kind, parent = parent, scripts = {}, shown = true, text = "", children = {} }
    if parent and parent.children then parent.children[#parent.children + 1] = f end
    rig.frames[#rig.frames + 1] = f
    function f:SetScript(name, fn) self.scripts[name] = fn end
    function f:SetShown(v) counts.shown = counts.shown + 1; self.shown = v and true or false end
    function f:Show() counts.shown = counts.shown + 1; self.shown = true end
    function f:Hide() counts.shown = counts.shown + 1; self.shown = false end
    function f:IsShown() return self.shown end
    function f:IsVisible() return self.visible ~= false and self.shown end
    function f:GetWidth() return self.width or 1180 end
    function f:SetWidth(w) self.width = w end
    function f:SetSize(w) self.width = w end
    function f:SetFont() self.hasFont = true end
    function f:SetPoint(...) local list = rawget(self, "points")
        if not list then list = {}; self.points = list end
        list[#list + 1] = { ... } end
    function f:SetWordWrap(v) self.wordWrap = v end
    function f:GetStringWidth() return self.stringWidth or 0 end
    function f:SetText(t)
        if kind == "FontString" and not self.hasFont then error("Font not set", 2) end
        self.text = t
        counts.texts = counts.texts + 1
    end
    function f:SetTexture(t) self.texture = t; counts.textures = counts.textures + 1 end
    function f:CreateTexture() return NewFrame("Texture", self, rig) end
    function f:CreateFontString() return NewFrame("FontString", self, rig) end
    setmetatable(f, { __index = function(_, _)
        return function(obj) return obj end
    end })
    return f
end

local THEME = { name = "theme" }

local function Rig(opts)
    opts = opts or {}
    local saved = { CreateFrame = rawget(_G, "CreateFrame"), C_Timer = rawget(_G, "C_Timer"),
        GameTooltip = rawget(_G, "GameTooltip") }
    counts = { shown = 0, texts = 0, textures = 0, buttons = 0 }
    local rig = { frames = {}, builders = {}, byIcon = {}, bars = {}, tickers = {}, commands = {},
        painters = { state = {}, theme = {}, layout = {} }, hosted = {}, together = opts.together }
    rig.presses, rig.layout = {}, { panel = 300, panelRoom = true }
    rawset(_G, "CreateFrame", function(kind, _, parent) return NewFrame(kind, parent, rig) end)
    rawset(_G, "GameTooltip", nil)
    rawset(_G, "C_Timer", { NewTicker = function(seconds, fn)
        local t = { seconds = seconds, fn = fn, cancelled = false }
        function t:Cancel() self.cancelled = true end
        rig.tickers[#rig.tickers + 1] = t
        return t
    end })

    -- The main addon's own logic, not a copy of it.
    local main = {}
    assert(loadfile(MAIN .. "Locales/enUS.lua"))("WoWify", main)
    assert(loadfile(MAIN .. "State.lua"))("WoWify", main)
    assert(loadfile(MAIN .. "UI/Player.lua"))("WoWify", main)
    main.Link = {
        Controls = setmetatable({}, { __index = function(_, name)
            return function(...) rig.commands[#rig.commands + 1] = { name = name, args = { ... } } end
        end }),
        TogetherWire = {
            PlayerState = function() return rig.together end,
            Session = function()
                return { Control = function(_, action, ...)
                    rig.hosted[#rig.hosted + 1] = { action = action, args = { ... } }
                end }
            end,
        },
    }
    main.State.Reset()
    rig.state = main.State
    rig.main = main

    local ns = {
        L = setmetatable({}, { __index = function(_, k) return k end }),
        Layout = { DEFAULT_WIDTH = 1180 },
        Skin = {
            Icon = function(name) return "icons/" .. name, 0, 1, 0, 1 end,
            SetIcon = function(texture, name) texture.icon = name; return true end,
            ApplyRound = function(frame, colour) frame.roundColour = colour end,
            ApplyCircle = function(frame, colour) frame.circleColour = colour end,
            Font = function(fontString) fontString.hasFont = true; return true end,
            GlyphButton = function(parent, o)
                local b = NewFrame("Button", parent, rig)
                b.enabled = true
                b.Icon = NewFrame("Texture", b, rig)
                function b:SetButtonEnabled(on, reason)
                    counts.buttons = counts.buttons + 1
                    self.enabled = on
                    self.reason = reason
                end
                function b:SetActive(active) counts.buttons = counts.buttons + 1; self.active = active end
                function b:SetTooltip(text) counts.buttons = counts.buttons + 1; self.tooltip = text end
                function b:Restyle() self.restyled = (rawget(self, "restyled") or 0) + 1 end
                function b:Click() if self.enabled then o.onClick(self) end end
                b.opts = o
                rig.byIcon[o.icon] = b
                return b
            end,
            Colours = function()
                local c = { r = 1, g = 1, b = 1, a = 1 }
                return { raised = c, text = { r = 3, g = 3, b = 3, a = 1 },
                    muted = { r = 4, g = 4, b = 4, a = 1 }, accent = { r = 2, g = 2, b = 2, a = 1 }, base = c }
            end,
        },
        api = {
            State = main.State,
            Player = main.Player,
            L = main.L,
            Link = main.Link,
            Themes = { Current = function() return THEME end },
            Widgets = {
                CreateStatusBar = function(parent, o)
                    local b = NewFrame("StatusBar", parent, rig)
                    b.opts = o
                    b.progressCalls = 0
                    function b:SetProgress(ratio) self.progressCalls = self.progressCalls + 1; self.ratio = ratio end
                    function b:SetIndeterminate(v, static) self.indeterminate, self.static = v, static end
                    function b:SetCanSeek(v, reason) self.canSeek, self.reason = v, reason end
                    rig.bars[#rig.bars + 1] = b
                    return b
                end,
            },
        },
        Window = {
            GetLayout = function() return rig.layout end,
            PressPanel = function(view) rig.presses[#rig.presses + 1] = view; return true end,
            OnBuild = function(fn) rig.builders[#rig.builders + 1] = fn end,
            OnState = function(fn) rig.painters.state[#rig.painters.state + 1] = fn end,
            OnTheme = function(fn) rig.painters.theme[#rig.painters.theme + 1] = fn end,
            OnLayout = function(fn) rig.painters.layout[#rig.painters.layout + 1] = fn end,
        },
    }
    ns.panel = { IsOpen = function() return rig.panelOpen ~= false end,
        View = function() return rig.panelView or "now" end }
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/Logic/Panel.lua"))("WoWify_FullPlayer", ns)
    assert(loadfile(PATH))("WoWify_FullPlayer", ns)
    rig.ns = ns
    function rig.build(region)
        rig.region = region or NewFrame("Frame", nil, rig)
        rig.region.visible = false -- the window is not shown yet
        rig.builders[1]({ bottom = rig.region }, {})
        local zones = rig.region.children
        rig.left, rig.right, rig.centre = zones[1], zones[2], zones[3]
        rig.seekBar, rig.volumeBar = rig.bars[#rig.bars - 1], rig.bars[#rig.bars]
        return rig.region
    end
    function rig.paint(changed) rig.painters.state[1](changed, main.State.Get()) end
    function rig.show() rig.region.visible = true; rig.region.scripts.OnShow(rig.region) end
    function rig.hide() rig.region.visible = false; rig.region.scripts.OnHide(rig.region) end
    -- Sets state and paints with the keys that changed.
    function rig.set(patch)
        local changed = {}
        for k in pairs(patch) do changed[k] = true end
        main.State.Set(patch)
        rig.paint(changed)
    end
    function rig.texts()
        local out = {}
        for _, f in ipairs(rig.frames) do
            if f.kind == "FontString" and f.parent then out[#out + 1] = f end
        end
        return out
    end
    function rig.restore()
        rawset(_G, "CreateFrame", saved.CreateFrame)
        rawset(_G, "C_Timer", saved.C_Timer)
        rawset(_G, "GameTooltip", saved.GameTooltip)
    end
    return rig
end

local function With(opts, fn)
    local rig = Rig(opts)
    local ok, err = pcall(fn, rig)
    rig.restore()
    if not ok then error(err, 0) end
end

local function Pure()
    local rig = Rig()
    rig.restore()
    return rig.ns.BottomBar, rig
end

local PLAYING = {
    connected = true, playing = false, title = "Song", artist = "Band", artSlot = 3,
    canShuffle = true, canRepeat = true, canLike = true, canNext = true, canPrev = true,
    canSeek = true, canVolume = true, volume = 0.4, duration = 200, position = 10,
    shuffle = false, repeatMode = "off", liked = false,
}

-- A rig built, shown, with a connected state painted.
local function Ready(rig, patch)
    rig.build()
    local state = {}
    for k, v in pairs(PLAYING) do state[k] = v end
    for k, v in pairs(patch or {}) do state[k] = v end
    rig.state.Set(state)
    rig.show()
    rig.paint(nil)
end

local function Names(commands)
    local out = {}
    for i, c in ipairs(commands) do out[i] = c.name end
    return table.concat(out, ",")
end

-- ============================================================================
-- Pure parts
-- ============================================================================

test("zones: 30 / 40 / 30 of the width, the left one at least 180, filling the width", function()
    local Zones = Pure().Zones
    local z = Zones(1180)
    assertEqual(z.left.x, 0, "left x")
    assertEqual(z.left.width, 354, "left")
    assertEqual(z.centre.x, 354, "centre x")
    assertEqual(z.centre.width, 472, "centre")
    assertEqual(z.right.x, 826, "right x")
    assertEqual(z.right.width, 354, "right")
    assertEqual(z.left.width + z.centre.width + z.right.width, 1180, "fills")
    local narrow = Zones(500)
    assertEqual(narrow.left.width, 180, "minimum")
    assertEqual(narrow.left.width + narrow.centre.width + narrow.right.width, 500, "fills")
    assertEqual(Zones(nil).left.width, 354, "no width falls back to the default window")
end)

test("zones: the slider needs 900 units", function()
    local Zones = Pure().Zones
    assertEqual(Zones(900).sliderShown, true, "at 900")
    assertEqual(Zones(899).sliderShown, false, "below")
end)

test("the gap between the transport glyphs is 18, and 10 when the centre zone is short of room", function()
    local BottomBar = Pure()
    assertEqual(BottomBar.ControlGap(472), 18, "default window")
    assertEqual(BottomBar.ControlGap(328), 18, "the minimum window still fits 18")
    assertEqual(BottomBar.ControlGap(240), 10, "a short zone")
    assertEqual(BottomBar.ControlGap(nil), 18, "unknown width")
end)

test("model: every control has present, enabled, active and its reason while not enabled", function()
    local BottomBar, rig = Pure()
    rig.state.Set({ connected = true, canNext = false, canVolume = false, volume = 0, shuffle = true,
        repeatMode = "one", liked = true, playing = true })
    local state = rig.state.Get()
    local m = BottomBar.Model(state, rig.main.Player.ComputeControlState(state))
    assertEqual(m.next.present, true, "next is drawn")
    assertEqual(m.next.enabled, false, "next cannot")
    assertEqual(m.next.reason, "This source doesn't support skipping forward.", "its reason")
    assertEqual(m.prev.enabled, false, "prev has no can flag in this state")
    assertEqual(m.play.enabled, true, "play")
    assertEqual(m.play.reason, nil, "an enabled one has no reason")
    assertEqual(m.play.active, true, "playing")
    assertEqual(m.shuffle.active, true, "shuffle lit")
    assertEqual(m.repeatMode.mode, "one", "repeat one")
    assertEqual(m.like.enabled, false, "like has no canLike")
    assertEqual(m.like.active, true, "liked stays lit while greyed")
    assertEqual(m.volume.muted, false, "a source that cannot set it is not muted")
end)

test("model: the volume is drawn only when the source can set it, and reads muted at zero", function()
    local BottomBar, rig = Pure()
    rig.state.Set({ connected = true, canVolume = false })
    local state = rig.state.Get()
    local m = BottomBar.Model(state, rig.main.Player.ComputeControlState(state))
    assertEqual(m.volume.present, false, "absent without canVolume")
    rig.state.Set({ canVolume = true, volume = 0 })
    state = rig.state.Get()
    m = BottomBar.Model(state, rig.main.Player.ComputeControlState(state))
    assertEqual(m.volume.present, true, "present")
    assertEqual(m.volume.muted, true, "muted at zero")
    local into = {}
    assertEqual(BottomBar.Model(state, rig.main.Player.ComputeControlState(state), into), into, "reuses the table")
end)

-- ============================================================================
-- Widgets
-- ============================================================================

test("callbacks are registered once at load; nothing exists or paints before the build", function()
    With(nil, function(rig)
        assertEqual(#rig.builders, 1, "builder")
        assertEqual(#rig.painters.state, 1, "state painter")
        assertEqual(#rig.painters.theme, 1, "theme painter")
        assertEqual(#rig.painters.layout, 1, "layout painter")
        rig.painters.state[1](nil, rig.state.Get())
        rig.painters.theme[1](THEME)
        rig.painters.layout[1]()
        assertEqual(#rig.frames, 0, "no widgets yet")
        rig.build()
        assertEqual(#rig.painters.state, 1, "still one state painter")
    end)
end)

test("a second build makes a fresh set on the new region and the painters act on it", function()
    With(nil, function(rig)
        local first = rig.build()
        local second = rig.build()
        assertEqual(second ~= first, true, "a new region")
        assertEqual(rig.left.parent, second, "the zones are on the new region")
        assertEqual(first.children[1] ~= rig.left, true, "the old zones stay on the old region")
        rig.state.Set(PLAYING)
        rig.paint(nil)
        assertEqual(rig.byIcon["skip-forward"].enabled, true, "new next button painted")
        assertEqual(rig.left.shown, true)
    end)
end)

test("the theme painter restyles every glyph button, and the buttons are plain ones", function()
    With(nil, function(rig)
        Ready(rig)
        rig.painters.theme[1](THEME)
        for _, name in ipairs({ "shuffle", "skip-back", "skip-forward", "repeat", "heart", "volume-2" }) do
            local b = rig.byIcon[name]
            assertEqual(rawget(b, "restyled"), 1, name .. " restyled once")
            assertEqual(b.opts.circle, nil, name .. " has no circle")
        end
    end)
end)

test("every font string has a font before its first text, also after a theme change", function()
    With(nil, function(rig)
        Ready(rig)
        for _, fs in ipairs(rig.texts()) do assertEqual(fs.hasFont, true, "a font string without a font") end
        for _, fs in ipairs(rig.texts()) do fs.hasFont = false end
        rig.painters.theme[1](THEME)
        for _, fs in ipairs(rig.texts()) do assertEqual(fs.hasFont, true, "the theme sets the font again") end
    end)
end)

test("the left zone shows the title, the artist and the cover, and falls back to a placeholder", function()
    With(nil, function(rig)
        Ready(rig)
        local texts = rig.texts()
        local title, artist
        for _, fs in ipairs(texts) do
            if fs.text == "Song" then title = fs end
            if fs.text == "Band" then artist = fs end
        end
        assertEqual(title ~= nil, true, "title text")
        assertEqual(artist ~= nil, true, "artist text")
        local covers = 0
        for _, f in ipairs(rig.frames) do
            if f.texture == "Interface\\AddOns\\WoWify\\art\\a003" then
                covers = covers + 1
                assertEqual(f.shown, true)
            end
        end
        assertEqual(covers, 1, "the cover texture")
        rig.set({ artSlot = rig.state.CLEAR })
        local texture
        for _, f in ipairs(rig.frames) do
            if f.texture == "Interface\\AddOns\\WoWify\\art\\a003" then texture = f end
        end
        assertEqual(texture.shown, false, "no art hides the cover")
    end)
end)

test("a disconnected player shows the not connected title and every control greyed with its reason", function()
    With(nil, function(rig)
        rig.build()
        rig.paint(nil)
        for _, icon in ipairs({ "shuffle", "skip-back", "skip-forward", "repeat", "heart" }) do
            local b = rig.byIcon[icon]
            assertEqual(b.enabled, false, icon .. " greyed")
            assertEqual(b.reason, "Not connected to a source yet.", icon .. " reason")
        end
        assertEqual(rig.seekBar.canSeek, false, "bar locked")
        assertEqual(rig.seekBar.static, true, "static indeterminate")
        assertEqual(rig.byIcon["volume-2"].shown, false, "no volume while disconnected")
    end)
end)

test("a click sends the small player's control with the same arguments", function()
    With(nil, function(rig)
        Ready(rig)
        local b = rig.byIcon
        b.shuffle:Click()
        b["skip-back"]:Click()
        b["skip-forward"]:Click()
        b["repeat"]:Click()
        b.heart:Click()
        assertEqual(Names(rig.commands), "SetShuffle,Prev,Next,SetRepeat,SetLike", "names")
        assertEqual(rig.commands[1].args[1], true, "shuffle on")
        assertEqual(rig.commands[4].args[1], "all", "repeat steps to all")
        assertEqual(rig.commands[5].args[1], true, "like on")
        rig.commands = {}
        -- The play button is the bar's own round button.
        local play
        for _, f in ipairs(rig.frames) do
            if f.scripts.OnClick and rawget(f, "Icon") and not rawget(f, "opts") then play = f end
        end
        assertEqual(play.Icon.icon, "play-filled", "a solid play mark while paused")
        play.scripts.OnClick(play)
        assertEqual(Names(rig.commands), "Play", "play when paused")
        rig.set({ playing = true })
        assertEqual(play.Icon.icon, "pause-filled", "a solid pause mark while playing")
        play.scripts.OnClick(play)
        assertEqual(Names(rig.commands), "Play,Pause", "pause when playing")
        rig.set({ shuffle = true, repeatMode = "one", liked = true })
        rig.commands = {}
        b.shuffle:Click()
        b["repeat"]:Click()
        b.heart:Click()
        assertEqual(rig.commands[1].args[1], false, "shuffle off")
        assertEqual(rig.commands[2].args[1], "off", "repeat one steps to off")
        assertEqual(rig.commands[3].args[1], false, "like off")
        assertEqual(b["repeat"].tooltip, "FULLPLAYER_BAR_REPEAT_ONE", "repeat one is named")
        assertEqual(b["repeat"].Icon.icon, "repeat-1", "and drawn")
    end)
end)

test("a button that cannot be used sends nothing and exposes the reason", function()
    With(nil, function(rig)
        Ready(rig, { canNext = false, canShuffle = false })
        local b = rig.byIcon
        assertEqual(b["skip-forward"].enabled, false, "next greyed")
        assertEqual(b["skip-forward"].reason, "This source doesn't support skipping forward.", "its reason")
        assertEqual(b.shuffle.reason, "This source doesn't support shuffle.", "shuffle reason")
        b["skip-forward"].opts.onClick(b["skip-forward"]) -- even if the widget let a click through
        b.shuffle.opts.onClick(b.shuffle)
        assertEqual(#rig.commands, 0, "nothing sent")
    end)
end)

test("Listen Along locks the transport with its reason, and a host's permission routes to the session", function()
    With({ together = { listening = true, locked = true, canControl = false, host = "Host-Realm" } }, function(rig)
        Ready(rig)
        local next = rig.byIcon["skip-forward"]
        assertEqual(next.enabled, false, "locked")
        assertEqual(next.reason, "Listening with Host-Realm", "reason")
        assertEqual(rig.byIcon.heart.enabled, true, "like is the listener's own")
        next.opts.onClick(next)
        assertEqual(#rig.commands + #rig.hosted, 0, "nothing sent")
        rig.together = { listening = true, locked = false, canControl = true, host = "Host-Realm" }
        rig.paint(nil)
        assertEqual(next.enabled, true, "unlocked after a repaint")
        next.Click(next)
        assertEqual(#rig.commands, 0, "not done here")
        assertEqual(rig.hosted[1].action, "next", "asked of the host")
    end)
end)

test("the bar seeks through the small player's path on release only", function()
    With(nil, function(rig)
        Ready(rig)
        local o = rig.seekBar.opts
        o.onSeek(0.25)
        o.onSeek(0.5)
        assertEqual(#rig.commands, 0, "nothing while dragging")
        o.onSeekRelease()
        assertEqual(Names(rig.commands), "Seek", "one seek")
        assertEqual(rig.commands[1].args[1], 100, "half of 200 seconds")
        assertEqual(o.hoverText(0.5), "1:40", "hover time")
    end)
    With(nil, function(rig)
        Ready(rig, { canSeek = false })
        assertEqual(rig.seekBar.canSeek, false, "bar locked")
        assertEqual(rig.seekBar.reason, "This source doesn't support seeking.", "reason")
        rig.seekBar.opts.onSeek(0.5)
        rig.seekBar.opts.onSeekRelease()
        assertEqual(#rig.commands, 0, "a locked bar seeks nothing")
    end)
end)

test("the volume button mutes and brings the level back; the slider sets the level on release", function()
    With(nil, function(rig)
        Ready(rig)
        local button = rig.byIcon["volume-2"]
        assertEqual(button.tooltip, "Mute", "mute tooltip")
        button:Click()
        assertEqual(Names(rig.commands), "SetVolume", "sets the volume")
        assertEqual(rig.commands[1].args[1], 0, "to zero")
        rig.set({ volume = 0 })
        assertEqual(button.Icon.icon, "volume-x", "muted icon")
        assertEqual(button.tooltip, "Unmute", "unmute tooltip")
        button:Click()
        assertEqual(rig.commands[2].args[1], 40, "the kept level returns")
        rig.set({ volume = 0.4 })
        local o = rig.volumeBar.opts
        o.onSeek(0.5)
        assertEqual(#rig.commands, 2, "nothing while dragging")
        o.onSeekRelease()
        assertEqual(rig.commands[3].name, "SetVolume")
        assertEqual(rig.commands[3].args[1], 50, "the dragged level")
    end)
end)

test("the volume is never locked by Listen Along and never routed", function()
    With({ together = { listening = true, locked = true, canControl = false, host = "H" } }, function(rig)
        Ready(rig)
        rig.byIcon["volume-2"]:Click()
        assertEqual(Names(rig.commands), "SetVolume", "goes straight to the link")
        assertEqual(#rig.hosted, 0, "not asked of the host")
    end)
end)

test("without canVolume only the volume button and slider are absent; with it, present", function()
    With(nil, function(rig)
        Ready(rig, { canVolume = false })
        assertEqual(rig.right.shown, true, "the zone stays for the panel buttons")
        assertEqual(rig.byIcon["volume-2"].shown, false, "button absent")
        assertEqual(rig.volumeBar.shown, false, "slider absent")
        for _, icon in ipairs({ "panel-right", "mic", "list-music" }) do
            assertEqual(rig.byIcon[icon].shown, true, icon .. " still shown")
        end
        rig.set({ canVolume = true })
        assertEqual(rig.byIcon["volume-2"].shown, true, "button present")
        assertEqual(rig.volumeBar.shown, true, "slider present")
        rig.set({ canVolume = false })
        assertEqual(rig.byIcon["volume-2"].shown, false, "absent again")
    end)
end)

local function LastPoint(frame)
    local list = rawget(frame, "points") or {}
    return list[#list]
end

test("the right cluster holds panel-right, mic, list-music, then the volume button, left to right", function()
    With(nil, function(rig)
        Ready(rig)
        local b = rig.byIcon
        for _, icon in ipairs({ "panel-right", "mic", "list-music" }) do
            assertEqual(b[icon].parent, rig.right, icon .. " is in the right zone")
        end
        assertEqual(LastPoint(b["panel-right"])[2], b.mic, "panel-right ends at mic")
        assertEqual(LastPoint(b.mic)[2], b["list-music"], "mic ends at list-music")
        assertEqual(LastPoint(b["list-music"])[2], b["volume-2"], "list-music ends at the volume button")
        rig.set({ canVolume = false })
        assertEqual(LastPoint(b["list-music"])[2], rig.right, "without volume the cluster ends at the zone edge")
    end)
end)

test("a press on a panel button opens that view", function()
    With(nil, function(rig)
        Ready(rig)
        rig.byIcon["panel-right"]:Click()
        rig.byIcon.mic:Click()
        rig.byIcon["list-music"]:Click()
        assertEqual(table.concat(rig.presses, ","), "now,lyrics,queue", "views")
    end)
end)

test("the button of the view on screen is lit; without room all three are greyed with the reason", function()
    With(nil, function(rig)
        Ready(rig)
        local b = rig.byIcon
        assertEqual(b["panel-right"].active, true, "now lit")
        assertEqual(b.mic.active, false, "lyrics not lit")
        rig.panelView = "lyrics"
        rig.paint(nil)
        assertEqual(b["panel-right"].active, false, "now off")
        assertEqual(b.mic.active, true, "lyrics lit")
        rig.panelOpen = false
        rig.layout = { panel = 0, panelRoom = true }
        rig.paint(nil)
        assertEqual(b.mic.active, false, "closed panel lights nothing")
        assertEqual(b.mic.enabled, true, "but the buttons work")
        rig.layout = { panel = 0, panelRoom = false }
        rig.painters.layout[1]()
        for _, icon in ipairs({ "panel-right", "mic", "list-music" }) do
            assertEqual(b[icon].enabled, false, icon .. " greyed")
            assertEqual(b[icon].reason, "FULLPLAYER_PANEL_NO_ROOM", icon .. " reason")
        end
        b.mic.opts.onClick(b.mic) -- even if the widget let a click through
        assertEqual(#rig.presses, 0, "nothing pressed")
        assertEqual(b.mic.tooltip, "FULLPLAYER_PANEL_LYRICS", "named")
    end)
end)

test("the right zone fits three 32 buttons, the volume button and their gaps from the minimum window", function()
    local Zones = Pure().Zones
    local base = 8 + 3 * 32 + 2 * 8 + 8 + 28 + 16 -- gap, three buttons, two gaps, gap, volume, edge
    assert(Zones(820).right.width >= base, "the minimum window")
    assert(Zones(899).right.width >= base, "just below the slider")
    assert(Zones(900).right.width >= base + 8 + 100, "with the slider from 900")
    assertEqual(Zones(900).sliderShown, true, "slider at 900")
    assertEqual(Zones(900).left.width + Zones(900).centre.width + Zones(900).right.width, 900, "fills")
    assertEqual(Zones(1180).right.width, 354, "the default window keeps its share")
end)

test("the theme painter restyles the panel buttons", function()
    With(nil, function(rig)
        Ready(rig)
        rig.painters.theme[1](THEME)
        for _, icon in ipairs({ "panel-right", "mic", "list-music" }) do
            assertEqual(rawget(rig.byIcon[icon], "restyled"), 1, icon .. " restyled")
        end
    end)
end)

test("below 900 units the slider hides and the button stays", function()
    With(nil, function(rig)
        Ready(rig)
        assertEqual(rig.volumeBar.shown, true, "slider at the default width")
        rig.region.width = 800
        rig.painters.layout[1]()
        assertEqual(rig.volumeBar.shown, false, "slider hidden")
        assertEqual(rig.right.shown, true, "zone stays")
        assertEqual(rig.byIcon["volume-2"].shown, true, "button stays")
        rig.region.width = 1000
        rig.painters.layout[1]()
        assertEqual(rig.volumeBar.shown, true, "slider back")
    end)
end)

test("a position-only change touches only the bar and the two time labels", function()
    With(nil, function(rig)
        Ready(rig)
        local before = { shown = counts.shown, buttons = counts.buttons, textures = counts.textures }
        local bars = rig.seekBar.progressCalls
        local texts = counts.texts
        rig.set({ position = 20 })
        assertEqual(counts.shown, before.shown, "no frame shown or hidden")
        assertEqual(counts.buttons, before.buttons, "no button touched")
        assertEqual(counts.textures, before.textures, "no texture set")
        assertEqual(rig.seekBar.progressCalls, bars + 1, "the bar moved")
        assertEqual(counts.texts, texts + 1, "only the elapsed time changed")
        local elapsed
        for _, fs in ipairs(rig.texts()) do if fs.text == "0:20" then elapsed = fs end end
        assertEqual(elapsed ~= nil, true, "elapsed label")
        -- A change no label or button shows costs nothing.
        local progressCalls = rig.seekBar.progressCalls
        rig.set({ album = "x" })
        assertEqual(rig.seekBar.progressCalls, progressCalls, "unrelated key: nothing")
    end)
end)

test("the ticker exists only while the bar is shown and a song plays", function()
    With(nil, function(rig)
        rig.build()
        rig.state.Set(PLAYING)
        rig.set({ playing = true })
        assertEqual(#rig.tickers, 0, "none before the bar is shown")
        rig.show()
        assertEqual(#rig.tickers, 1, "created on show")
        assertEqual(rig.tickers[1].seconds, 0.5, "twice a second")
        rig.set({ playing = false })
        assertEqual(rig.tickers[1].cancelled, true, "cancelled on pause")
        rig.set({ playing = true })
        assertEqual(#rig.tickers, 2, "restarted on play")
        rig.paint(nil)
        assertEqual(#rig.tickers, 2, "a repaint does not start another")
        rig.hide()
        assertEqual(rig.tickers[2].cancelled, true, "cancelled on hide")
    end)
    With(nil, function(rig)
        rig.build()
        rig.state.Set(PLAYING) -- paused
        rig.show()
        assertEqual(#rig.tickers, 0, "shown while paused: none")
    end)
end)

test("a tick moves the bar and makes a string only when the second changed", function()
    With(nil, function(rig)
        WowStub.SetTime(100)
        rig.build()
        rig.state.Set(PLAYING)
        rig.state.Set({ playing = true, position = 10, positionAt = 100 })
        rig.show()
        rig.paint(nil)
        local tick = rig.tickers[1].fn
        local texts, bars, before = counts.texts, rig.seekBar.progressCalls, counts.buttons
        WowStub.SetTime(100.5)
        tick()
        assertEqual(counts.texts, texts, "same second: no string")
        assertEqual(rig.seekBar.progressCalls, bars + 1, "but the bar moved")
        WowStub.SetTime(101)
        tick()
        assertEqual(counts.texts, texts + 1, "a new second: one string")
        assertEqual(counts.buttons, before, "buttons untouched")
        rig.seekBar.opts.onSeek(0.5)
        local dragTexts = counts.texts
        WowStub.SetTime(102)
        tick()
        assertEqual(counts.texts, dragTexts, "the ticker leaves a dragged bar alone")
    end)
end)

test("hiding the bar releases the ticker and the drags", function()
    With(nil, function(rig)
        Ready(rig, { playing = true })
        rig.seekBar.opts.onSeek(0.3)
        rig.hide()
        rig.commands = {}
        rig.seekBar.opts.onSeekRelease()
        assertEqual(#rig.commands, 0, "a drag cancelled by the hide seeks nothing")
        assertEqual(rig.tickers[#rig.tickers].cancelled, true, "ticker")
    end)
end)

test("the theme painter tints the circular play button and the placeholder", function()
    With(nil, function(rig)
        Ready(rig)
        rig.painters.theme[1](THEME)
        local play
        for _, f in ipairs(rig.frames) do if rawget(f, "circleColour") and rawget(f, "Icon") then play = f end end
        assertEqual(play.circleColour.r, 2, "accent while enabled")
        rig.set({ connected = false })
        assertEqual(play.circleColour.r, 4, "muted while disabled")
    end)
end)

-- ============================================================================
-- Anchors, the slider's truth, the memory of a mute, tooltips, tickers, art
-- ============================================================================

local function FindText(rig, text)
    for _, fs in ipairs(rig.texts()) do if fs.text == text then return fs end end
end

local function PointNames(frame)
    local out = {}
    for i, p in ipairs(rawget(frame, "points") or {}) do out[i] = p[1] end
    return table.concat(out, ",")
end

local function ActiveTickers(rig)
    local n = 0
    for _, t in ipairs(rig.tickers) do if not t.cancelled then n = n + 1 end end
    return n
end

test("the title and the artist are one line each, anchored left and right on the same edge", function()
    With(nil, function(rig)
        Ready(rig)
        local title, artist = FindText(rig, "Song"), FindText(rig, "Band")
        assertEqual(PointNames(title), "BOTTOMLEFT,BOTTOMRIGHT", "title points")
        assertEqual(PointNames(artist), "TOPLEFT,TOPRIGHT", "artist points")
        assertEqual(rawget(title, "wordWrap"), false, "title cut, not wrapped")
        assertEqual(rawget(artist, "wordWrap"), false, "artist cut, not wrapped")
    end)
end)

test("the volume slider goes back to the player's volume when a drag's command is refused", function()
    With(nil, function(rig)
        Ready(rig)
        assertEqual(rig.volumeBar.ratio, 0.4, "shows the state")
        rig.volumeBar.opts.onSeek(0.9)
        rig.volumeBar.ratio = 0.9
        rig.volumeBar.opts.onSeekRelease()
        assertEqual(Names(rig.commands), "SetVolume", "the command went out")
        assertEqual(rig.volumeBar.ratio, 0.4, "the state did not change, so the slider returns")
        rig.set({ volume = 0.7 })
        assertEqual(rig.volumeBar.ratio, 0.7, "and follows the next volume")
    end)
end)

test("a volume drag cut off by a hide does not leave the slider at the dragged value", function()
    With(nil, function(rig)
        Ready(rig)
        rig.volumeBar.opts.onSeek(0.9)
        rig.volumeBar.ratio = 0.9
        rig.hide()
        rig.show()
        rig.paint(nil)
        assertEqual(rig.volumeBar.ratio, 0.4, "repainted from the state")
    end)
end)

test("the volume is not repainted under a drag in progress", function()
    With(nil, function(rig)
        Ready(rig)
        rig.volumeBar.opts.onSeek(0.9)
        rig.volumeBar.ratio = 0.9
        rig.set({ volume = 0.5 })
        assertEqual(rig.volumeBar.ratio, 0.9, "the cursor wins until release")
    end)
end)

test("unmuting with no kept level gives the small player's default of 50", function()
    With(nil, function(rig)
        Ready(rig, { volume = 0 })
        rig.byIcon["volume-2"]:Click()
        assertEqual(rig.commands[1].args[1], 50, "the small player's fallback")
    end)
end)

test("a cut title shows a tooltip in the theme's colours; an uncut one shows none", function()
    With(nil, function(rig)
        local lines = {}
        rawset(_G, "GameTooltip", {
            SetOwner = function() end, Show = function() end, Hide = function() end,
            SetText = function(_, text, r) lines.title = { text, r } end,
            AddLine = function(_, text, r) lines.second = { text, r } end,
        })
        Ready(rig)
        local hit
        for _, f in ipairs(rig.frames) do
            if f.kind == "Frame" and f.scripts.OnEnter then hit = f end
        end
        local title, artist = FindText(rig, "Song"), FindText(rig, "Band")
        title.width, title.stringWidth = 200, 100
        artist.width, artist.stringWidth = 200, 100
        hit.scripts.OnEnter(hit)
        assertEqual(lines.title, nil, "nothing cut: no tooltip")
        title.stringWidth = 300
        hit.scripts.OnEnter(hit)
        assertEqual(lines.title[1], "Song", "title text")
        assertEqual(lines.title[2], 3, "the theme's text colour")
        assertEqual(lines.second[1], "Band", "artist line")
        assertEqual(lines.second[2], 4, "the theme's muted colour")
    end)
end)

test("the ticker is never doubled by a second build, show/hide/show or play/pause/play", function()
    With(nil, function(rig)
        rig.build()
        rig.state.Set(PLAYING)
        rig.set({ playing = true })
        rig.show()
        rig.show()
        assertEqual(ActiveTickers(rig), 1, "show twice")
        rig.hide()
        rig.show()
        assertEqual(ActiveTickers(rig), 1, "hide and show")
        rig.set({ playing = false })
        rig.set({ playing = true })
        rig.set({ playing = false })
        rig.set({ playing = true })
        assertEqual(ActiveTickers(rig), 1, "play, pause, play")
        rig.build()
        assertEqual(ActiveTickers(rig), 0, "a rebuild cancels the old one")
        rig.state.Set({ playing = true })
        rig.show()
        assertEqual(ActiveTickers(rig), 1, "and the new bar has one")
    end)
end)

test("a cover that arrives after the track change replaces the placeholder", function()
    With(nil, function(rig)
        Ready(rig, { artSlot = rig.state.CLEAR })
        local function CoverState()
            for _, f in ipairs(rig.frames) do
                if f.kind == "Texture" and f.texture == "Interface\\AddOns\\WoWify\\art\\a005" then return f end
            end
        end
        assertEqual(CoverState(), nil, "no cover yet")
        rig.set({ title = "Next song" })
        assertEqual(CoverState(), nil, "a new title alone brings none")
        rig.set({ artSlot = 5 })
        local cover = CoverState()
        assertEqual(cover ~= nil, true, "the cover texture is set")
        assertEqual(cover.shown, true, "and shown")
    end)
end)
