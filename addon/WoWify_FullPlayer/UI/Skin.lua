-- UI/Skin.lua -- what the Full Player's widgets take from the art and the theme:
-- icon cells, the rounded background, theme colours and fonts. Holds no colour
-- value of its own; every colour is read from a theme token (ns.api.Themes).
--
-- ns.Skin interface:
--   Skin.Icon(name) -> path, left, right, top, bottom   (nil for an unknown name)
--   Skin.SetIcon(texture, name, colour) -> true | false  path, tex coords and tint
--   Skin.ApplyRound(frame, colour)                       rounded, tinted background
--   Skin.ApplyCircle(frame, colour)                      round (circle) tinted background
--   Skin.ApplyRim(frame, colour)                         a one-pixel rim round a rounded card
--   Skin.RefreshRims()                                   put every rim back to one pixel
--   Skin.RowPatch(button, colour)                        a list row's rounded hover / selection patch
--   Skin.QuietRow(button)                                a list row without the list's divider and flat hover
--   Skin.GlyphTint(colours, enabled, active, hovered)    colour and alpha of a glyph button's icon
--   Skin.GlyphButton(parent, opts) -> button             a plain icon button (see below)
--   Skin.Mix(a, b, share) -> colour                      `share` of colour a mixed into colour b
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
--   rim     = rowDivider      the one-pixel line round a card (Skin.ApplyRim)
--   band    = textAccent mixed 22% into panelTop; a new colour, the top of a list page's header band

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
    "heart-filled",  -- cell 20 (column 4, row 2)
    "home",  -- cell 21 (column 5, row 2)  -- Lucide house
    "panel-right",  -- cell 22 (column 6, row 2)
    "mic",  -- cell 23 (column 7, row 2)  -- Lucide mic-vocal
    "play-filled",  -- cell 24 (column 0, row 3)
    "pause-filled",  -- cell 25 (column 1, row 3)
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
local ROUND_LAYER, ROUND_SUBLEVEL = "BACKGROUND", -7 -- the rim sits one level under

-- The background is nine plain textures. The client declares texture slicing
-- (SetTextureSliceMargins), but in the UI simulator a sliced texture came out
-- stretched whole, corners and all; nine pieces look the same everywhere.

-- Creates the nine pieces of a rounded patch on `frame`, on `sublevel`. Their places are
-- set by PlacePatch.
local function BuildPatch(frame, sublevel)
    local e = ROUND_EDGE
    local c = ROUND_CORNER
    local pieces = {}
    local function Piece(left, right, top, bottom, corner)
        local t = frame:CreateTexture(nil, ROUND_LAYER, nil, sublevel)
        t:SetTexture(ROUND_TEXTURE)
        t:SetTexCoord(left, right, top, bottom)
        if corner then t:SetSize(c, c) end
        pieces[#pieces + 1] = t
    end
    -- Corners keep their size; edges and the centre stretch between them.
    Piece(0, e, 0, e, true)
    Piece(1 - e, 1, 0, e, true)
    Piece(0, e, 1 - e, 1, true)
    Piece(1 - e, 1, 1 - e, 1, true)
    Piece(e, 1 - e, 0, e)
    Piece(e, 1 - e, 1 - e, 1)
    Piece(0, e, e, 1 - e)
    Piece(1 - e, 1, e, 1 - e)
    Piece(e, 1 - e, e, 1 - e)
    return pieces
end

-- Anchors the nine pieces so the patch reaches `o` units beyond `frame` on every side
-- (0: exactly the frame).
local function PlacePatch(pieces, frame, o)
    local c = ROUND_CORNER
    local function At(piece, point, rel, x, y)
        piece:ClearAllPoints()
        piece:SetPoint(point, frame, rel, x, y)
    end
    local function Between(piece, p1, rel1, x1, y1, p2, rel2, x2, y2)
        piece:ClearAllPoints()
        piece:SetPoint(p1, frame, rel1, x1, y1)
        piece:SetPoint(p2, frame, rel2, x2, y2)
    end
    At(pieces[1], "TOPLEFT", "TOPLEFT", -o, o)
    At(pieces[2], "TOPRIGHT", "TOPRIGHT", o, o)
    At(pieces[3], "BOTTOMLEFT", "BOTTOMLEFT", -o, -o)
    At(pieces[4], "BOTTOMRIGHT", "BOTTOMRIGHT", o, -o)
    Between(pieces[5], "TOPLEFT", "TOPLEFT", c - o, o, "BOTTOMRIGHT", "TOPRIGHT", -c + o, -c + o)
    Between(pieces[6], "TOPLEFT", "BOTTOMLEFT", c - o, c - o, "BOTTOMRIGHT", "BOTTOMRIGHT", -c + o, -o)
    Between(pieces[7], "TOPLEFT", "TOPLEFT", -o, -c + o, "BOTTOMRIGHT", "BOTTOMLEFT", c - o, c - o)
    Between(pieces[8], "TOPLEFT", "TOPRIGHT", -c + o, -c + o, "BOTTOMRIGHT", "BOTTOMRIGHT", o, c - o)
    Between(pieces[9], "TOPLEFT", "TOPLEFT", c - o, -c + o, "BOTTOMRIGHT", "BOTTOMRIGHT", -c + o, c - o)
end

local function Tint(pieces, colour, shown)
    for _, texture in ipairs(pieces) do
        texture:SetVertexColor(colour.r, colour.g, colour.b, colour.a)
        if shown then texture:Show() end
    end
end

-- Gives `frame` a rounded background (once) and tints it with `colour`, a theme
-- colour {r, g, b, a}. Calling it again only changes the tint.
function Skin.ApplyRound(frame, colour)
    local round = frame.WoWifyRound
    if not round then
        round = BuildPatch(frame, ROUND_SUBLEVEL)
        PlacePatch(round, frame, 0)
        frame.WoWifyRound = round
    end
    Tint(round, colour)
end

-- A row's rounded patch: drawn in `colour`, or taken away for nil. The list a row belongs
-- to hides every region of a row it takes over, so the pieces are shown again here.
function Skin.RowPatch(button, colour)
    local round = button.WoWifyRound
    if colour then
        Skin.ApplyRound(button, colour)
        for _, texture in ipairs(button.WoWifyRound) do texture:Show() end
    elseif round then
        for _, texture in ipairs(round) do texture:Hide() end
    end
end

-- Makes a row of the main addon's list draw only what the Full Player draws itself: no
-- divider line, and the list's flat hover and pressed bands kept at zero alpha (their
-- Show and Hide calls then change nothing that can be seen).
function Skin.QuietRow(button)
    if button.Divider then button.Divider:Hide() end
    if button.Hover and button.Hover.SetAlpha then button.Hover:SetAlpha(0) end
    if button.Pressed and button.Pressed.SetAlpha then button.Pressed:SetAlpha(0) end
end

-- ---- rim -------------------------------------------------------------------

local rims = setmetatable({}, { __mode = "k" }) -- frame -> its rim pieces

-- One screen pixel, in UI units, for a region of `frame`'s scale.
local function PixelSize(frame)
    local widgets = ns.api and ns.api.Widgets
    if not (widgets and widgets.HairlineSize) then return 1 end
    local height
    if GetPhysicalScreenSize then
        local _, h = GetPhysicalScreenSize()
        height = h
    end
    local scale = frame.GetEffectiveScale and frame:GetEffectiveScale() or nil
    return widgets.HairlineSize(1, scale, height)
end

local RIM_SUBLEVEL = ROUND_SUBLEVEL - 1

-- Gives `frame` a rim (once): a rounded patch one whole screen pixel larger than the
-- frame on every side, drawn under the frame's own fill, so one pixel of it shows all
-- round. Calling it again only recolours the rim.
function Skin.ApplyRim(frame, colour)
    local rim = rims[frame]
    if not rim then
        rim = BuildPatch(frame, RIM_SUBLEVEL)
        rims[frame] = rim
        PlacePatch(rim, frame, PixelSize(frame))
    end
    Tint(rim, colour)
end

-- The UI scale or the display size changed: every rim is one pixel again.
function Skin.RefreshRims()
    for frame, rim in pairs(rims) do
        PlacePatch(rim, frame, PixelSize(frame))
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

-- How much of the accent the tinted band of a list page holds.
local BAND_SHARE = 0.22

-- `share` of colour `a` mixed into colour `b`, opaque as `b`.
local function Mix(a, b, share)
    return {
        r = b.r + (a.r - b.r) * share,
        g = b.g + (a.g - b.g) * share,
        b = b.b + (a.b - b.b) * share,
        a = b.a,
    }
end

Skin.Mix = Mix

function Skin.Colours(theme)
    local panelTop = theme.panelBg and theme.panelBg.from
    local accent = theme.textAccent
    return {
        base = theme.baseBg,
        panel = theme.panelBg,
        panelTop = panelTop,
        raised = theme.surfaceRaised,
        text = theme.textBody,
        muted = theme.textMuted,
        accent = accent,
        hover = theme.rowHover,
        divider = theme.rowDivider,
        rim = theme.rowDivider,
        -- The top of a list page's header band: the accent mixed into the panel colour.
        band = accent and Mix(accent, panelTop or theme.baseBg or accent, BAND_SHARE) or nil,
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

-- ---- glyph buttons ---------------------------------------------------------

local GLYPH_DISABLED_ALPHA = 0.5 -- of the colour's own alpha
local GLYPH_PRESS_OFFSET = 1
local GLYPH_ICON = 16 -- the icon's side, as the accepted picture draws it

-- The colour a glyph is drawn in: muted at rest, the text colour under the pointer, the
-- accent while the control is on, half alpha while it is disabled. -> colour, alpha
function Skin.GlyphTint(colours, enabled, active, hovered)
    local colour = colours.muted
    if active then
        colour = colours.accent
    elseif hovered and enabled then
        colour = colours.text
    end
    local alpha = colour.a or 1
    if not enabled then alpha = alpha * GLYPH_DISABLED_ALPHA end
    return colour, alpha
end

-- Skin.GlyphButton(parent, opts) -> a plain Button with one icon of the sheet and no border art.
-- opts: icon (a sheet name), size (default 28), iconSize (default 16), circle (true: on a raised circle),
-- tooltip, tooltipAnchor (default "ANCHOR_RIGHT"), active (nil: not a toggle), activeIcon (a
-- sheet name drawn instead of icon while the control is on, e.g. a filled heart), enabled
-- (default true), disabledReason, onClick(self) (called only while enabled).
-- The button has .Icon (the texture, for a swap of the icon), :SetActive(bool),
-- :SetButtonEnabled(enabled, reason), :SetTooltip(text) and :Restyle(), which a module
-- calls from its theme handler.
function Skin.GlyphButton(parent, opts)
    local size = opts.size or 28
    local button = CreateFrame("Button", nil, parent)
    button:SetSize(size, size)
    local iconSize = opts.iconSize or GLYPH_ICON
    button.Icon = button:CreateTexture(nil, "ARTWORK")
    button.Icon:SetSize(iconSize, iconSize)
    button.Icon:SetPoint("CENTER", button, "CENTER", 0, 0)
    if opts.icon then Skin.SetIcon(button.Icon, opts.icon) end

    local tooltipAnchor = opts.tooltipAnchor or "ANCHOR_RIGHT"
    local enabled = opts.enabled ~= false
    local active = opts.active
    local hovered, pressed = false, false
    local colours
    local shownIcon = opts.icon
    button.tooltipText = opts.tooltip
    button.disabledReason = (not enabled) and opts.disabledReason or nil

    local function Paint()
        if not colours then colours = Skin.Colours(ns.api.Themes.Current()) end
        local colour, alpha = Skin.GlyphTint(colours, enabled, active == true, hovered)
        local icon = (active == true and opts.activeIcon) or opts.icon
        if opts.activeIcon and icon ~= shownIcon then
            shownIcon = icon
            Skin.SetIcon(button.Icon, icon)
        end
        button.Icon:SetVertexColor(colour.r, colour.g, colour.b, alpha)
        local dy = (enabled and pressed) and -GLYPH_PRESS_OFFSET or 0
        button.Icon:ClearAllPoints()
        button.Icon:SetPoint("CENTER", button, "CENTER", 0, dy)
    end

    local function ShowTooltip(self)
        if not GameTooltip then return end
        local text = self.disabledReason
        if not text and enabled then text = self.tooltipText end
        if text and text ~= "" then
            GameTooltip:SetOwner(self, tooltipAnchor)
            GameTooltip:SetText(text, 1, 1, 1, 1, true)
            GameTooltip:Show()
        end
    end

    button:SetScript("OnEnter", function(self)
        hovered = true
        Paint()
        ShowTooltip(self)
    end)
    button:SetScript("OnLeave", function(self)
        hovered, pressed = false, false
        Paint()
        if GameTooltip and GameTooltip:GetOwner() == self then GameTooltip:Hide() end
    end)
    button:SetScript("OnMouseDown", function()
        pressed = true
        Paint()
    end)
    button:SetScript("OnMouseUp", function()
        pressed = false
        Paint()
    end)
    if opts.onClick then
        button:SetScript("OnClick", function(self, ...)
            if enabled then opts.onClick(self, ...) end
        end)
    end

    function button:Restyle()
        colours = Skin.Colours(ns.api.Themes.Current())
        if opts.circle then Skin.ApplyCircle(self, colours.raised) end
        Paint()
    end

    function button:SetActive(isActive)
        active = isActive
        Paint()
    end

    function button:SetButtonEnabled(isEnabled, reason)
        enabled = isEnabled and true or false
        self:SetEnabled(enabled)
        self.disabledReason = (not enabled) and reason or nil
        Paint()
    end

    function button:SetTooltip(text)
        self.tooltipText = text
        if hovered and GameTooltip and GameTooltip:GetOwner() == self then
            GameTooltip:Hide()
            ShowTooltip(self)
        end
    end

    button:SetEnabled(enabled)
    button:Restyle()
    return button
end
