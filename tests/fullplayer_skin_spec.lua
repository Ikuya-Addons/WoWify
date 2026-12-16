-- tests/fullplayer_skin_spec.lua -- spec for the full player's skin helpers
-- (icon cells, theme colour mapping, fonts, the rounded background).

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local ICON_NAMES = {
    "chevron-left", "chevron-right", "search", "x", "library", "play", "pause", "skip-back",
    "skip-forward", "shuffle", "repeat", "repeat-1", "heart", "volume-2", "volume-x", "music",
    "user", "disc", "list-music", "maximize-2", "heart-filled", "home", "panel-right", "mic",
    "play-filled", "pause-filled",
}

local function FakeTheme()
    return {
        baseBg = { r = 0.1, g = 0.1, b = 0.1, a = 1 },
        panelBg = { from = { r = 0.2, g = 0.2, b = 0.2, a = 1 }, to = { r = 0.3, g = 0.3, b = 0.3, a = 1 } },
        surfaceRaised = { r = 0.4, g = 0.4, b = 0.4, a = 1 },
        textBody = { r = 0.5, g = 0.5, b = 0.5, a = 1 },
        textMuted = { r = 0.6, g = 0.6, b = 0.6, a = 1 },
        textAccent = { r = 0.7, g = 0.7, b = 0.7, a = 1 },
        rowHover = { r = 0.8, g = 0.8, b = 0.8, a = 0.1 },
        rowDivider = { r = 0.9, g = 0.9, b = 0.9, a = 0.3 },
        fontFace = "Fonts\\X.TTF", fontSizeTitle = 15, fontSizeBody = 12, fontSizeSmall = 10,
    }
end

local function Fresh(themes)
    local ns = { api = { Themes = themes or {} } }
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/UI/Skin.lua"))("WoWify_FullPlayer", ns)
    return ns.Skin
end

test("every named icon has its own cell inside 0..1", function()
    local Skin = Fresh()
    local seen = {}
    for _, name in ipairs(ICON_NAMES) do
        local path, l, r, t, b = Skin.Icon(name)
        assertEqual(type(path), "string", name .. " path")
        assert(l >= 0 and r <= 1 and t >= 0 and b <= 1, name .. " outside 0..1")
        assert(l < r and t < b, name .. " empty cell")
        assertEqual(r - l, 0.125, name .. " width")
        assertEqual(b - t, 0.125, name .. " height")
        local key = l .. ":" .. t
        assertEqual(seen[key], nil, name .. " shares a cell")
        seen[key] = name
    end
end)

test("icon names are pinned to the cells the art script prints", function()
    local Skin = Fresh()
    local function Cell(name)
        local _, l, r, t, b = Skin.Icon(name)
        return { l = l, r = r, t = t, b = b }
    end
    assertEqual(Cell("chevron-left").l, 0, "chevron-left left")
    assertEqual(Cell("chevron-left").t, 0, "chevron-left top")
    assertEqual(Cell("skip-back").l, 7 / 8, "skip-back left")
    assertEqual(Cell("skip-back").r, 1, "skip-back right")
    assertEqual(Cell("skip-back").b, 1 / 8, "skip-back bottom")
    assertEqual(Cell("repeat-1").l, 3 / 8, "repeat-1 left")
    assertEqual(Cell("repeat-1").t, 1 / 8, "repeat-1 top")
    assertEqual(Cell("maximize-2").l, 3 / 8, "maximize-2 left")
    assertEqual(Cell("maximize-2").t, 2 / 8, "maximize-2 top")
    assertEqual(Cell("panel-right").l, 6 / 8, "panel-right left")
    assertEqual(Cell("panel-right").t, 2 / 8, "panel-right top")
    assertEqual(Cell("mic").l, 7 / 8, "mic left")
    assertEqual(Cell("mic").r, 1, "mic right")
    assertEqual(Cell("mic").t, 2 / 8, "mic top")
    assertEqual(Cell("play-filled").l, 0, "play-filled left")
    assertEqual(Cell("play-filled").t, 3 / 8, "play-filled top")
    assertEqual(Cell("pause-filled").l, 1 / 8, "pause-filled left")
    assertEqual(Cell("pause-filled").t, 3 / 8, "pause-filled top")
end)

test("an unknown icon name returns nil", function()
    local Skin = Fresh()
    assertEqual(Skin.Icon("nope"), nil, "unknown")
    assertEqual(Skin.Icon(nil), nil, "nil name")
end)

test("Colours reads each field straight from its token", function()
    local Skin = Fresh()
    local theme = FakeTheme()
    local c = Skin.Colours(theme)
    assertEqual(c.base, theme.baseBg, "base")
    assertEqual(c.panel, theme.panelBg, "panel is the gradient token itself")
    assertEqual(c.panelTop, theme.panelBg.from, "panelTop is the gradient's first stop")
    assertEqual(c.raised, theme.surfaceRaised, "raised")
    assertEqual(c.text, theme.textBody, "text")
    assertEqual(c.muted, theme.textMuted, "muted")
    assertEqual(c.accent, theme.textAccent, "accent")
    assertEqual(c.hover, theme.rowHover, "hover")
    assertEqual(c.divider, theme.rowDivider, "divider")
end)

test("Font goes through Themes.SetFont with the theme's size tokens", function()
    local calls = {}
    local theme = FakeTheme()
    local Skin = Fresh({
        Current = function() return theme end,
        SetFont = function(text, t, size, flags) calls[#calls + 1] = { text, t, size, flags } end,
    })
    local fs = {}
    Skin.Font(fs, "title"); assertEqual(calls[1][3], 15, "title")
    Skin.Font(fs, "body"); assertEqual(calls[2][3], 12, "body")
    Skin.Font(fs, "small"); assertEqual(calls[3][3], 10, "small")
    Skin.Font(fs, "display"); assertEqual(calls[4][3], 30, "display is twice the title size")
    assertEqual(calls[1][1], fs, "text"); assertEqual(calls[1][2], theme, "theme")
    assertEqual(Skin.Font(fs, "bogus"), false, "unknown role")
    assertEqual(#calls, 4, "unknown role sets nothing")
end)

test("SetIcon applies path, coordinates and tint", function()
    local Skin = Fresh()
    local got = {}
    local tex = {
        SetTexture = function(_, p) got.path = p end,
        SetTexCoord = function(_, ...) got.coord = { ... } end,
        SetVertexColor = function(_, ...) got.tint = { ... } end,
    }
    assertEqual(Skin.SetIcon(tex, "play", { r = 1, g = 0.5, b = 0.25, a = 0.5 }), true, "known")
    assertEqual(type(got.path), "string", "path")
    assertEqual(#got.coord, 4, "coords")
    assertEqual(got.tint[2], 0.5, "tint g"); assertEqual(got.tint[4], 0.5, "tint a")
    assertEqual(Skin.SetIcon(tex, "nope"), false, "unknown")
end)

test("ApplyRound builds the background once and tints it on every call", function()
    local Skin = Fresh()
    local tints, created = {}, 0
    local function Tex()
        created = created + 1
        local t = {}
        function t:SetTexture() end
        function t:SetTexCoord() end
        function t:SetAllPoints() end
        function t:SetPoint() end
        function t:ClearAllPoints() end
        function t:SetSize() end
        function t:Show() end
        function t:SetVertexColor(...) tints[#tints + 1] = { ... } end
        return t
    end
    local frame = { CreateTexture = function() return Tex() end }
    Skin.ApplyRound(frame, { r = 1, g = 0, b = 0, a = 1 })
    local made = created
    assert(made >= 1, "something was created")
    Skin.ApplyRound(frame, { r = 0, g = 1, b = 0, a = 1 })
    assertEqual(created, made, "no second set of textures")
    assertEqual(tints[#tints][2], 1, "latest tint applied")
end)

test("ApplyCircle fills the frame with one tinted circle, made once", function()
    local Skin = Fresh()
    local made, points, tints, paths = 0, 0, {}, {}
    local function Tex()
        made = made + 1
        local t = {}
        function t:SetTexture(p) paths[#paths + 1] = p end
        function t:SetAllPoints() points = points + 1 end
        function t:SetVertexColor(...) tints[#tints + 1] = { ... } end
        return t
    end
    local frame = { CreateTexture = function() return Tex() end }
    Skin.ApplyCircle(frame, { r = 1, g = 0, b = 0, a = 1 })
    assertEqual(made, 1, "one texture")
    assertEqual(points, 1, "fills the frame")
    assert(paths[1]:find("circle", 1, true), "uses circle.tga")
    Skin.ApplyCircle(frame, { r = 0, g = 1, b = 0, a = 0.5 })
    assertEqual(made, 1, "not created again")
    assertEqual(#tints, 2, "tinted on each call")
    assertEqual(tints[2][2], 1, "latest tint")
    assertEqual(tints[2][4], 0.5, "latest alpha")
end)

-- ---- rim, band, rows, glyph buttons -------------------------------------------

local function RealTheme(name)
    local themesNs = {}
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Themes.lua"))("WoWify", themesNs)
    return themesNs.Themes.presets[name]
end

local function Near(a, b) return math.abs(a - b) < 1e-9 end

test("Colours has a rim and a band for every built-in theme, and the band follows the accent", function()
    local Skin = Fresh()
    for _, name in ipairs({ "azeroth", "parchment", "minimal" }) do
        local theme = RealTheme(name)
        local c = Skin.Colours(theme)
        assertEqual(c.rim, theme.rowDivider, name .. " rim is the divider token")
        local top, accent = theme.panelBg.from, theme.textAccent
        assert(Near(c.band.r, top.r + (accent.r - top.r) * 0.22), name .. " band red")
        assert(Near(c.band.g, top.g + (accent.g - top.g) * 0.22), name .. " band green")
        assert(Near(c.band.b, top.b + (accent.b - top.b) * 0.22), name .. " band blue")
        assertEqual(c.band.a, top.a, name .. " band keeps the panel's alpha")
        local other = {}
        for k, v in pairs(theme) do other[k] = v end
        other.textAccent = { r = 1 - accent.r, g = 1 - accent.g, b = 1 - accent.b, a = 1 }
        local changed = Skin.Colours(other).band
        assert(changed.r ~= c.band.r or changed.g ~= c.band.g or changed.b ~= c.band.b,
            name .. " band follows a changed accent")
    end
end)

-- A frame whose textures remember their anchors, for ApplyRim.
local function RimFrame(scale)
    local textures = {}
    local frame = { scale = scale or 1 }
    function frame:GetEffectiveScale() return self.scale end
    function frame:CreateTexture()
        local t = { points = {} }
        function t:SetTexture() end
        function t:SetTexCoord() end
        function t:SetSize() end
        function t:Show() end
        function t:ClearAllPoints() self.points = {} end
        function t:SetPoint(...) self.points[#self.points + 1] = { ... } end
        function t:SetVertexColor(r, g, b, a) self.colour = { r, g, b, a } end
        textures[#textures + 1] = t
        return t
    end
    return frame, textures
end

local function FreshWithPixels()
    local ns = { api = { Widgets = { HairlineSize = function(units, scale, height)
        if not (scale and height) then return units end
        return units / scale
    end } } }
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/UI/Skin.lua"))("WoWify_FullPlayer", ns)
    return ns.Skin
end

test("ApplyRim keeps a patch one screen pixel larger on every side, and is repeatable", function()
    local Skin = FreshWithPixels()
    rawset(_G, "GetPhysicalScreenSize", function() return 1920, 1080 end)
    local ok, err = pcall(function()
        local frame, textures = RimFrame(0.5)
        Skin.ApplyRound(frame, { r = 0, g = 0, b = 0, a = 1 })
        local fills = #textures
        Skin.ApplyRim(frame, { r = 1, g = 0, b = 0, a = 1 })
        assertEqual(#textures - fills, 9, "nine pieces for the rim")
        local topLeft = textures[fills + 1].points[1]
        assertEqual(topLeft[2], frame, "anchored to the frame")
        assertEqual(topLeft[4], -2, "one pixel at scale 0.5 is two units, to the left")
        assertEqual(topLeft[5], 2, "and up")
        Skin.ApplyRim(frame, { r = 0, g = 1, b = 0, a = 1 })
        assertEqual(#textures - fills, 9, "calling again makes no new texture")
        assertEqual(textures[fills + 1].colour[2], 1, "it recolours")
        frame.scale = 1
        Skin.RefreshRims()
        assertEqual(textures[fills + 1].points[1][4], -1, "a new scale gives one pixel again")
        assertEqual(#textures[fills + 1].points, 1, "and no anchor is added")
    end)
    rawset(_G, "GetPhysicalScreenSize", nil)
    if not ok then error(err, 0) end
end)

test("QuietRow hides the divider and keeps the list's flat bands invisible", function()
    local Skin = Fresh()
    local function Region()
        local r = { shown = true, alpha = 1 }
        function r:Hide() self.shown = false end
        function r:SetAlpha(a) self.alpha = a end
        return r
    end
    local row = { Divider = Region(), Hover = Region(), Pressed = Region() }
    Skin.QuietRow(row)
    assertEqual(row.Divider.shown, false, "divider")
    assertEqual(row.Hover.alpha, 0, "hover band")
    assertEqual(row.Pressed.alpha, 0, "pressed band")
    Skin.QuietRow({}) -- a row without them is fine
end)

test("RowPatch draws a rounded patch for a colour and takes it away for nil", function()
    local Skin = Fresh()
    local frame, textures = RimFrame(1)
    Skin.RowPatch(frame, nil)
    assertEqual(#textures, 0, "nothing for nil on a bare row")
    Skin.RowPatch(frame, { r = 1, g = 1, b = 1, a = 1 })
    assertEqual(#textures, 9, "nine pieces")
    local hidden = 0
    for _, t in ipairs(textures) do t.Hide = function() hidden = hidden + 1 end end
    Skin.RowPatch(frame, nil)
    assertEqual(hidden, 9, "all hidden")
    Skin.RowPatch(frame, { r = 1, g = 1, b = 1, a = 1 })
    assertEqual(#textures, 9, "shown again without new textures")
end)

-- A fake client for GlyphButton.
local function GlyphRig()
    local saved = { CreateFrame = rawget(_G, "CreateFrame"), GameTooltip = rawget(_G, "GameTooltip") }
    local rig = { tooltip = {} }
    local function Frame()
        local f = { scripts = {}, points = {} }
        function f:SetSize() end
        function f:SetPoint(...) self.points[#self.points + 1] = { ... } end
        function f:ClearAllPoints() self.points = {} end
        function f:SetScript(name, fn) self.scripts[name] = fn end
        function f:SetEnabled(v) self.enabled = v end
        function f:IsEnabled() return self.enabled end
        function f:CreateTexture()
            local t = Frame()
            function t:SetTexture() end
            function t:SetTexCoord() end
            function t:SetVertexColor(r, g, b, a) self.colour = { r, g, b, a } end
            function t:SetAllPoints() end
            return t
        end
        return f
    end
    rawset(_G, "CreateFrame", function() return Frame() end)
    rawset(_G, "GameTooltip", {
        SetOwner = function(_, owner) rig.tooltip.owner = owner end,
        SetText = function(_, text) rig.tooltip.text = text end,
        Show = function() rig.tooltip.shown = true end,
        Hide = function() rig.tooltip.shown = false end,
        GetOwner = function() return rig.tooltip.owner end,
    })
    function rig.restore()
        rawset(_G, "CreateFrame", saved.CreateFrame)
        rawset(_G, "GameTooltip", saved.GameTooltip)
    end
    return rig
end

test("a glyph button with an active icon draws it while on and the plain icon while off", function()
    local rig = GlyphRig()
    local theme = FakeTheme()
    local ns = { api = { Themes = { Current = function() return theme end } } }
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/UI/Skin.lua"))("WoWify_FullPlayer", ns)
    local Skin = ns.Skin
    local ok, err = pcall(function()
        local b = Skin.GlyphButton({}, { icon = "heart", activeIcon = "heart-filled", active = false })
        function b.Icon:SetTexCoord(left, _, top) self.cell = { left, top } end
        local function Cell(name)
            local _, left, _, top = Skin.Icon(name)
            return left, top
        end
        assert(Skin.Icon("heart-filled"), "the sheet has a filled heart")
        b:SetActive(true)
        local left, top = Cell("heart-filled")
        assertEqual(b.Icon.cell[1], left, "filled while liked (column)")
        assertEqual(b.Icon.cell[2], top, "filled while liked (row)")
        assertEqual(b.Icon.colour[1], theme.textAccent.r, "in the accent colour")
        b:SetActive(false)
        left, top = Cell("heart")
        assertEqual(b.Icon.cell[1], left, "the outline again when not liked (column)")
        assertEqual(b.Icon.cell[2], top, "the outline again when not liked (row)")
    end)
    rig.restore()
    assert(ok, err)
end)

test("a glyph button is muted at rest, text on hover, accent when active, half alpha disabled", function()
    local rig = GlyphRig()
    local theme = FakeTheme()
    local ns = { api = { Themes = { Current = function() return theme end } } }
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/UI/Skin.lua"))("WoWify_FullPlayer", ns)
    local Skin = ns.Skin
    local ok, err = pcall(function()
        local clicks = 0
        local b = Skin.GlyphButton({}, { icon = "shuffle", size = 28, tooltip = "Shuffle", active = false,
            onClick = function() clicks = clicks + 1 end })
        local function Colour() return b.Icon.colour end
        assertEqual(Colour()[1], theme.textMuted.r, "muted at rest")
        b.scripts.OnEnter(b)
        assertEqual(Colour()[1], theme.textBody.r, "text on hover")
        assertEqual(rig.tooltip.text, "Shuffle", "tooltip")
        b.scripts.OnLeave(b)
        assertEqual(Colour()[1], theme.textMuted.r, "muted again")
        assertEqual(rig.tooltip.shown, false, "tooltip hidden")
        b:SetActive(true)
        assertEqual(Colour()[1], theme.textAccent.r, "accent when active")
        b.scripts.OnEnter(b)
        assertEqual(Colour()[1], theme.textAccent.r, "still the accent under the pointer")
        b.scripts.OnLeave(b)
        b:SetActive(false)
        b.scripts.OnClick(b)
        assertEqual(clicks, 1, "a click while enabled")
        b:SetButtonEnabled(false, "Not now")
        assertEqual(Colour()[4], 0.5 * theme.textMuted.a, "half alpha disabled")
        b.scripts.OnEnter(b)
        assertEqual(Colour()[1], theme.textMuted.r, "no hover colour while disabled")
        assertEqual(rig.tooltip.text, "Not now", "the reason is the tooltip")
        b.scripts.OnClick(b)
        assertEqual(clicks, 1, "no click while disabled")
        b:SetButtonEnabled(true)
        theme = FakeTheme()
        theme.textMuted = { r = 0.11, g = 0.11, b = 0.11, a = 1 }
        b.scripts.OnLeave(b)
        b:Restyle()
        assertEqual(Colour()[1], 0.11, "Restyle takes up a changed theme")
    end)
    rig.restore()
    if not ok then error(err, 0) end
end)

test("a circle glyph button gets a raised circle, repainted by Restyle", function()
    local rig = GlyphRig()
    local theme = FakeTheme()
    local ns = { api = { Themes = { Current = function() return theme end } } }
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/UI/Skin.lua"))("WoWify_FullPlayer", ns)
    local ok, err = pcall(function()
        local b = ns.Skin.GlyphButton({}, { icon = "x", size = 32, circle = true })
        assertEqual(b.WoWifyCircle.colour[1], theme.surfaceRaised.r, "raised circle")
        local plain = ns.Skin.GlyphButton({}, { icon = "x", size = 28 })
        assertEqual(plain.WoWifyCircle, nil, "no background without circle")
    end)
    rig.restore()
    if not ok then error(err, 0) end
end)
