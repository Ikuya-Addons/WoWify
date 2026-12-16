-- UI/Skin.lua -- what the Full Player's widgets take from the art and the theme:
-- icon cells, the rounded background, theme colours and fonts. Holds no colour
-- value of its own; every colour is read from a theme token (ns.api.Themes).
--
-- ns.Skin interface:
--   Skin.Icon(name) -> path, left, right, top, bottom   (nil for an unknown name)
--   Skin.SetIcon(texture, name, colour) -> true | false  path, tex coords and tint
--   Skin.ApplyRound(frame, colour)                       rounded, tinted background
--   Skin.ApplyCircle(frame, colour)                      round (circle) tinted background
--   Skin.Colours(theme) -> table                         see below
--   Skin.Font(fontString, role) -> true | false          roles: title, body, small, display
--
-- Skin.Colours(theme): `theme` is a table from Themes.Current(). Each field is
-- the token's own table, never a copy or a literal:
--   base    = baseBg          colour {r, g, b, a}
--   panel   = panelBg         the GRADIENT token itself, {from = colour, to = colour}
--   panelTop = panelBg.from   the gradient's first stop, for where one colour is needed
--   raised  = surfaceRaised   colour
--   text    = textBody        colour
--   muted   = textMuted       colour
--   accent  = textAccent      colour
--   hover   = rowHover        colour (carries its own alpha)
--   divider = rowDivider      colour (carries its own alpha)

local _, ns = ...

local Skin = {}
ns.Skin = Skin

local MEDIA = "Interface\\AddOns\\WoWify_FullPlayer\\media\\"
local ICON_SHEET = MEDIA .. "icons"
local ROUND_TEXTURE = MEDIA .. "round"
local CIRCLE_TEXTURE = MEDIA .. "circle"

-- Sheet geometry, as printed by tools/build-fullplayer-art.py.
local SHEET_COLUMNS = 8

-- Cell order, as printed by tools/build-fullplayer-art.py (cell = position - 1).
local ICON_NAMES = {
    "chevron-left",  -- cell 0 (column 0, row 0)
    "chevron-right",  -- cell 1 (column 1, row 0)
    "search",  -- cell 2 (column 2, row 0)
    "x",  -- cell 3 (column 3, row 0)
    "library",  -- cell 4 (column 4, row 0)
    "play",  -- cell 5 (column 5, row 0)
    "pause",  -- cell 6 (column 6, row 0)
    "skip-back",  -- cell 7 (column 7, row 0)
    "skip-forward",  -- cell 8 (column 0, row 1)
    "shuffle",  -- cell 9 (column 1, row 1)
    "repeat",  -- cell 10 (column 2, row 1)
    "repeat-1",  -- cell 11 (column 3, row 1)
    "heart",  -- cell 12 (column 4, row 1)
    "volume-2",  -- cell 13 (column 5, row 1)
    "volume-x",  -- cell 14 (column 6, row 1)
    "music",  -- cell 15 (column 7, row 1)  -- Lucide audio-lines
    "user",  -- cell 16 (column 0, row 2)
    "disc",  -- cell 17 (column 1, row 2)
    "list-music",  -- cell 18 (column 2, row 2)
    "maximize-2",  -- cell 19 (column 3, row 2)
}

local CELLS = {}
for index, name in ipairs(ICON_NAMES) do
    local column, row = (index - 1) % SHEET_COLUMNS, math.floor((index - 1) / SHEET_COLUMNS)
    local step = 1 / SHEET_COLUMNS
    CELLS[name] = { column * step, (column + 1) * step, row * step, (row + 1) * step }
end

function Skin.Icon(name)
    local cell = name and CELLS[name]
    if not cell then return nil end
    return ICON_SHEET, cell[1], cell[2], cell[3], cell[4]
end

function Skin.SetIcon(texture, name, colour)
    local path, left, right, top, bottom = Skin.Icon(name)
    if not path then return false end
    texture:SetTexture(path)
    texture:SetTexCoord(left, right, top, bottom)
    if colour then
        texture:SetVertexColor(colour.r, colour.g, colour.b, colour.a)
    end
    return true
end

-- ---- rounded background ---------------------------------------------------

-- round.tga is 64 pixels with a corner radius of 12; the corners keep their
-- size and the rest stretches.
local ROUND_SIZE = 64
local ROUND_CORNER = 12
local ROUND_EDGE = ROUND_CORNER / ROUND_SIZE
local ROUND_LAYER, ROUND_SUBLEVEL = "BACKGROUND", -8

-- UNVERIFIED at runtime: Texture:SetTextureSliceMargins(left, top, right, bottom)
-- and SetTextureSliceMode are declared for this client in the generated widget
-- documentation, so they are feature-detected and a hand-built nine-patch is the fallback.
local function CanSlice(texture)
    local mode = _G.Enum and _G.Enum.UITextureSliceMode
    return type(texture.SetTextureSliceMargins) == "function"
        and type(texture.SetTextureSliceMode) == "function"
        and type(mode) == "table" and mode.Stretched ~= nil
end

-- The nine pieces: anchor points, size and the part of the texture each shows.
local function BuildPatch(frame)
    local pieces = {}
    local e = ROUND_EDGE
    local c = ROUND_CORNER
    local function Corner(point, left, right, top, bottom)
        local t = frame:CreateTexture(nil, ROUND_LAYER, nil, ROUND_SUBLEVEL)
        t:SetTexture(ROUND_TEXTURE)
        t:SetTexCoord(left, right, top, bottom)
        t:SetPoint(point, frame, point)
        t:SetSize(c, c)
        pieces[#pieces + 1] = t
    end
    Corner("TOPLEFT", 0, e, 0, e)
    Corner("TOPRIGHT", 1 - e, 1, 0, e)
    Corner("BOTTOMLEFT", 0, e, 1 - e, 1)
    Corner("BOTTOMRIGHT", 1 - e, 1, 1 - e, 1)
    -- Edges and the centre stretch between the corners.
    local function Stretch(left, right, top, bottom, p1, rel1, x1, y1, p2, rel2, x2, y2)
        local t = frame:CreateTexture(nil, ROUND_LAYER, nil, ROUND_SUBLEVEL)
        t:SetTexture(ROUND_TEXTURE)
        t:SetTexCoord(left, right, top, bottom)
        t:SetPoint(p1, frame, rel1, x1, y1)
        t:SetPoint(p2, frame, rel2, x2, y2)
        pieces[#pieces + 1] = t
    end
    Stretch(e, 1 - e, 0, e, "TOPLEFT", "TOPLEFT", c, 0, "BOTTOMRIGHT", "TOPRIGHT", -c, -c)
    Stretch(e, 1 - e, 1 - e, 1, "TOPLEFT", "BOTTOMLEFT", c, c, "BOTTOMRIGHT", "BOTTOMRIGHT", -c, 0)
    Stretch(0, e, e, 1 - e, "TOPLEFT", "TOPLEFT", 0, -c, "BOTTOMRIGHT", "BOTTOMLEFT", c, c)
    Stretch(1 - e, 1, e, 1 - e, "TOPLEFT", "TOPRIGHT", -c, -c, "BOTTOMRIGHT", "BOTTOMRIGHT", 0, c)
    Stretch(e, 1 - e, e, 1 - e, "TOPLEFT", "TOPLEFT", c, -c, "BOTTOMRIGHT", "BOTTOMRIGHT", -c, c)
    return pieces
end

local function BuildRound(frame)
    local texture = frame:CreateTexture(nil, ROUND_LAYER, nil, ROUND_SUBLEVEL)
    if CanSlice(texture) then
        texture:SetTexture(ROUND_TEXTURE)
        texture:SetTextureSliceMargins(ROUND_CORNER, ROUND_CORNER, ROUND_CORNER, ROUND_CORNER)
        texture:SetTextureSliceMode(_G.Enum.UITextureSliceMode.Stretched)
        texture:SetAllPoints(frame)
        return { texture }
    end
    -- Without slicing: the nine pieces replace this single texture.
    texture:SetTexture(nil)
    return BuildPatch(frame)
end

-- Gives `frame` a rounded background (once) and tints it with `colour`, a theme
-- colour {r, g, b, a}. Calling it again only changes the tint.
function Skin.ApplyRound(frame, colour)
    local round = frame.WoWifyRound
    if not round then
        round = BuildRound(frame)
        frame.WoWifyRound = round
    end
    for _, texture in ipairs(round) do
        texture:SetVertexColor(colour.r, colour.g, colour.b, colour.a)
    end
end

-- Gives `frame` a circular background (once): one texture of circle.tga filling
-- the frame, tinted with `colour`. Calling it again only changes the tint.
function Skin.ApplyCircle(frame, colour)
    local circle = frame.WoWifyCircle
    if not circle then
        circle = frame:CreateTexture(nil, ROUND_LAYER, nil, ROUND_SUBLEVEL)
        circle:SetTexture(CIRCLE_TEXTURE)
        circle:SetAllPoints(frame)
        frame.WoWifyCircle = circle
    end
    circle:SetVertexColor(colour.r, colour.g, colour.b, colour.a)
end

-- ---- colours and fonts ----------------------------------------------------

function Skin.Colours(theme)
    return {
        base = theme.baseBg,
        panel = theme.panelBg,
        panelTop = theme.panelBg and theme.panelBg.from,
        raised = theme.surfaceRaised,
        text = theme.textBody,
        muted = theme.textMuted,
        accent = theme.textAccent,
        hover = theme.rowHover,
        divider = theme.rowDivider,
    }
end

-- A large page title is the title size times this.
local DISPLAY_SCALE = 2

local FONT_SIZE_TOKEN = { title = "fontSizeTitle", body = "fontSizeBody", small = "fontSizeSmall" }

function Skin.Font(fontString, role)
    local token = FONT_SIZE_TOKEN[role] or (role == "display" and FONT_SIZE_TOKEN.title)
    if not token then return false end
    local themes = ns.api.Themes
    local theme = themes.Current()
    local size = theme[token]
    if role == "display" then size = size * DISPLAY_SCALE end
    themes.SetFont(fontString, theme, size, "")
    return true
end
