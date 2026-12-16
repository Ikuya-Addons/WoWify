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
    "user", "disc", "list-music", "maximize-2",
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
        function t:SetSize() end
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
