local _, ns = ...

-- UI/Tiles.lua -- strips of cover tiles for the full player's pages (the library grid, the
-- search and artist pages). One strip is one row of the main addon's virtual list
-- (ns.api.Panes.List), so only the strips on screen exist as widgets.
--
-- Tiles are regions of the strip's row (textures and font strings), not frames: the list's
-- rows come from a pool the sidebar shares, and a child frame left on a row would show up in
-- the sidebar. Which tile the pointer is over is worked out from the cursor; while the pointer
-- is over a strip a C_Timer ticker follows it (never OnUpdate, and nothing runs while the
-- pointer is elsewhere).
--
-- A page makes one instance with Tiles.New for each list it owns. Pooled rows may carry the
-- hooks of several instances; each one acts only on rows its own list owns.
--
-- Controller operation is a recorded exclusion for this window: no PAD handling.
--
-- Widget calls (checked against the calls the main addon already makes for the
-- same purpose; not run in game): Frame:HookScript, Frame:SetFrameLevel,
-- Region:GetEffectiveScale / GetLeft / GetWidth, GetCursorPosition, C_Timer.NewTicker,
-- Region:SetWidth on a font string, GameTooltip:SetOwner / SetText / Show / Hide.

local Tiles = {}
ns.Tiles = Tiles

local TILE_PAD = 8 -- tile edge to its content
local COVER_MAX = 168 -- the largest cover; tiles are about 135 to 200 wide
local TEXT_GAP = 6 -- cover to name
local LINE_GAP = 2 -- name to sub
local NAME_HEIGHT = 18
local SUB_HEIGHT = 14
local HOVER_INSET = 2
local HOVER_TICK_SECONDS = 0.08

Tiles.ROW_HEIGHT = TILE_PAD + COVER_MAX + TEXT_GAP + NAME_HEIGHT + LINE_GAP + SUB_HEIGHT + TILE_PAD

local fontEpoch = 0 -- changes with the theme: tiles set their fonts again

-- ============================================================================
-- Pure parts
-- ============================================================================

-- The tile (1-based, within the strip) a pointer `offset` units from the strip's left
-- edge is over, for a strip `width` wide that has `columns` columns and `count` tiles.
function Tiles.TileColumn(offset, width, columns, count)
    if type(offset) ~= "number" or type(width) ~= "number" or width <= 0 or (columns or 0) < 1 then return nil end
    local column = math.floor(offset / (width / columns)) + 1
    if column < 1 or column > (count or 0) then return nil end
    return column
end

-- The cover's side for a tile `tileWidth` wide.
function Tiles.CoverSide(tileWidth)
    return math.max(1, math.min(tileWidth - 2 * TILE_PAD, COVER_MAX))
end

-- The theme changed: every tile sets its fonts again the next time it is drawn.
function Tiles.ThemeChanged()
    fontEpoch = fontEpoch + 1
end

-- ============================================================================
-- Instances
-- ============================================================================

local Instance = {}
Instance.__index = Instance

local function Api() return ns.api end

local function SetColour(region, c)
    if region.SetTextColor then
        region:SetTextColor(c.r, c.g, c.b, c.a)
    else
        region:SetColorTexture(c.r, c.g, c.b, c.a)
    end
end

local function StringWidth(fontString)
    local measure = fontString.GetUnboundedStringWidth or fontString.GetStringWidth
    local width = measure(fontString)
    return type(width) == "number" and width or 0
end

local function ElementData(button)
    local bound = button:GetElementData()
    return bound and bound.data
end

-- Tiles.New(opts) -> instance. opts.colours() -> the page's colour table, opts.iconTint() ->
-- the theme's icon tint or nil, opts.onClick(tileData, button) called for a click on a tile,
-- opts.pad: the page's edge to its list, one side, in units (for a list not laid out yet).
function Tiles.New(opts)
    return setmetatable({
        colours = opts.colours,
        iconTint = opts.iconTint,
        onClick = opts.onClick,
        pad = opts.pad or 0,
        columns = 3,
        active = false,
    }, Instance)
end

-- Gives the instance the list its strips live in, and makes the lit-tile frame under the rows.
function Instance:Attach(list)
    self:Stop()
    self.list = list
    self.width = nil
    -- The lit tile is a sibling of the list's scroll box: the list's frame clips it, so a strip
    -- scrolled partly out of view does not light outside the list.
    if list.SetClipsChildren then list:SetClipsChildren(true) end
    -- Under the rows, over the panel: the lit tile shows through the transparent rows.
    self.hover = CreateFrame("Frame", nil, list)
    self.hover:SetFrameLevel(list:GetFrameLevel())
    self.hover:Hide()
end

-- Whether the page is on show: no ticker starts while it is not.
function Instance:SetActive(active)
    self.active = active and true or false
    if not self.active then self:Stop() end
end

-- The width of the list's scroll area for `layout`: measured, or worked out from the layout
-- (the page minus the panel's gap, the page's two edges and the list's scroll bar gutter)
-- while the list has no size yet.
function Instance:Measure(layout)
    local box = self.list and self.list.ScrollBox
    local width = box and box:GetWidth()
    if type(width) == "number" and width > 0 then return width end
    local gutter = Api().Panes.List.SCROLLBAR_GUTTER or 0
    return layout.tile * layout.columns - 2 * ns.Window.GAP - 2 * self.pad - gutter
end

-- The columns and the width the strips are drawn and hit-tested at. Called at every show and
-- every settled layout: drawing and hit test read the same two numbers.
function Instance:SetGeometry(columns, width)
    self.columns = columns
    self.width = width
end

function Instance:Theme(colours)
    if self.hover then ns.Skin.ApplyRound(self.hover, colours.hover) end
end

function Instance:Stop()
    local hover = self.hover
    if self.ticker then
        self.ticker:Cancel()
        self.ticker = nil
    end
    self.hoverButton, self.hoverColumn = nil, nil
    if hover then hover:Hide() end
    if GameTooltip and hover and GameTooltip:GetOwner() == hover then GameTooltip:Hide() end
end

function Instance:RowWidth()
    -- Not the button's own width: a pooled button can still be as wide as another list's row.
    local width = self.width
    if type(width) ~= "number" or width <= 0 then
        width = self.list and self.list.ScrollBox and self.list.ScrollBox:GetWidth()
    end
    if type(width) ~= "number" or width <= 0 then
        local layout = ns.Window.GetLayout()
        width = layout.tile * self.columns
    end
    return width
end

local function EnsureTile(button, index)
    local tiles = button.FGTiles
    if not tiles then
        tiles = {}
        button.FGTiles = tiles
    end
    local tile = tiles[index]
    if not tile then
        tile = {
            back = button:CreateTexture(nil, "BACKGROUND", nil, 1),
            cover = button:CreateTexture(nil, "ARTWORK"),
            name = button:CreateFontString(nil, "OVERLAY"),
            sub = button:CreateFontString(nil, "OVERLAY"),
        }
        tile.name:SetJustifyH("LEFT")
        tile.name:SetWordWrap(false)
        tile.sub:SetJustifyH("LEFT")
        tile.sub:SetWordWrap(false)
        tiles[index] = tile
    end
    if tile.fontEpoch ~= fontEpoch then
        tile.fontEpoch = fontEpoch
        ns.Skin.Font(tile.name, "body")
        ns.Skin.Font(tile.sub, "small")
    end
    return tile
end

local shim = { type = "index" } -- what the main addon's cover lookup reads

function Instance:DrawCover(tile, data, side, c)
    local cover, back = tile.cover, tile.back
    back:SetSize(side, side)
    SetColour(back, c.raised)
    back:Show()
    shim.kind, shim.art = data.kind, data.art
    local browser = Api().Browser
    local path, isIcon = browser.CoverPath(shim)
    if not path then
        cover:SetTexture(nil)
        cover:Hide()
        return
    end
    -- The heart sits a little smaller inside the square than a cover does.
    local drawn = isIcon and math.floor(side * 0.5) or side
    cover:SetSize(drawn, drawn)
    cover:SetTexture(path)
    if not isIcon and ns.Timing and ns.Timing.IsOn() then ns.Timing.Mark("art") end
    local timing = Api().Timing -- the main addon's measuring recorder, when it is there
    if not isIcon and timing and timing.on then timing.Tex("covers", data.item) end
    if isIcon then
        cover:SetTexCoord(0, 1, 0, 1)
        local tint = self.iconTint and self.iconTint()
        if tint then
            cover:SetVertexColor(tint.r, tint.g, tint.b, tint.a or 1)
        else
            cover:SetVertexColor(1, 1, 1, 1)
        end
    else
        cover:SetTexCoord(browser.CoverCell(data.item, Api().Link.Protocol.COVER_SHEET_SIDE))
        cover:SetVertexColor(1, 1, 1, 1)
    end
    cover:Show()
end

local function HideTile(tile)
    tile.back:Hide()
    tile.cover:Hide()
    tile.name:Hide()
    tile.sub:Hide()
end

-- Hides every tile of a row that now shows something else.
function Instance.HideAll(_, button)
    local tiles = button.FGTiles
    if tiles then
        for i = 1, #tiles do HideTile(tiles[i]) end
    end
end

-- ---- hover -----------------------------------------------------------------

-- The tile of `button` the pointer is over, or nil; and the row's data.
function Instance:Column(button)
    local data = ElementData(button)
    if not (data and data.type == "tiles") then return nil end
    local cursor = _G.GetCursorPosition
    local left, scale = button:GetLeft(), button:GetEffectiveScale()
    if type(cursor) ~= "function" or type(left) ~= "number" or type(scale) ~= "number" or scale <= 0 then
        return nil
    end
    local x = cursor()
    return Tiles.TileColumn(x / scale - left, self:RowWidth(), self.columns, #data.tiles), data
end

function Instance:ShowTooltip(button, column)
    if not GameTooltip then return end
    local tile = button.FGTiles and button.FGTiles[column]
    local data = ElementData(button)
    local item = data and data.tiles[column]
    if not (tile and item) then return end
    local box = self:RowWidth() / self.columns - 2 * TILE_PAD
    local text = Api().Browser.CutTooltip({ layout = "two", top = item.name or "", bottom = item.sub or "" },
        StringWidth(tile.name), StringWidth(tile.sub), box)
    if text then
        GameTooltip:SetOwner(self.hover, "ANCHOR_RIGHT")
        GameTooltip:SetText(text, 1, 1, 1, 1, true)
        GameTooltip:Show()
    end
end

local function PointerOver(frame)
    local probe = frame.IsMouseOver
    if type(probe) ~= "function" then return true end
    local ok, over = pcall(probe, frame)
    return not ok or over == true
end

function Instance:Follow()
    local button, hover = self.hoverButton, self.hover
    -- A row rebound in place sends no leave: the pointer is checked on every tick.
    if not (button and button.ownerList == self.list and button:IsShown() and PointerOver(button)) then
        self:Stop()
        return
    end
    local column = self:Column(button)
    if column == self.hoverColumn then return end
    self.hoverColumn = column
    if GameTooltip and GameTooltip:GetOwner() == hover then GameTooltip:Hide() end
    if not column then
        hover:Hide()
        return
    end
    local width = self:RowWidth() / self.columns
    hover:ClearAllPoints()
    hover:SetPoint("TOPLEFT", button, "TOPLEFT", (column - 1) * width + HOVER_INSET, -HOVER_INSET)
    hover:SetSize(width - 2 * HOVER_INSET, Tiles.ROW_HEIGHT - 2 * HOVER_INSET)
    hover:Show()
    self:ShowTooltip(button, column)
end

function Instance:OnEnter(button)
    if not self.active or button.ownerList ~= self.list then return end
    self:Stop()
    self.hoverButton = button
    self:Follow()
    if self.hoverButton and C_Timer and C_Timer.NewTicker then
        self.ticker = C_Timer.NewTicker(HOVER_TICK_SECONDS, function() self:Follow() end)
    end
end

function Instance:OnLeave(button)
    if button == self.hoverButton then self:Stop() end
end

-- A click on a row of tiles: the tile under the pointer goes to opts.onClick.
function Instance:Click(data, button)
    if type(data) ~= "table" or data.type ~= "tiles" then return end
    local column = self:Column(button)
    local tile = column and data.tiles[column]
    if tile then self.onClick(tile, button) end
end

-- ---- drawing -----------------------------------------------------------------

-- Draws a row of tiles (`data.tiles`). Called on every bind (rows are reused), so it sets everything.
function Instance:Render(button, data)
    local c = self.colours()
    local hooked = button.FGHooked
    if not hooked then
        hooked = {}
        button.FGHooked = hooked
    end
    if not hooked[self] then
        hooked[self] = true
        button:HookScript("OnEnter", function(row) self:OnEnter(row) end)
        button:HookScript("OnLeave", function(row) self:OnLeave(row) end)
    end
    local columns = self.columns
    local width = self:RowWidth() / columns
    local side = Tiles.CoverSide(width)
    local textWidth = width - 2 * TILE_PAD
    for i = 1, #data.tiles do
        local item = data.tiles[i]
        local tile = EnsureTile(button, i)
        local left = (i - 1) * width + TILE_PAD
        tile.back:ClearAllPoints()
        tile.back:SetPoint("TOPLEFT", button, "TOPLEFT", left, -TILE_PAD)
        tile.cover:ClearAllPoints()
        tile.cover:SetPoint("CENTER", tile.back, "CENTER", 0, 0)
        self:DrawCover(tile, item, side, c)
        tile.name:ClearAllPoints()
        tile.name:SetPoint("TOPLEFT", tile.back, "BOTTOMLEFT", 0, -TEXT_GAP)
        tile.name:SetWidth(textWidth)
        tile.name:SetText(item.name or "")
        SetColour(tile.name, c.text)
        tile.name:Show()
        tile.sub:ClearAllPoints()
        tile.sub:SetPoint("TOPLEFT", tile.name, "BOTTOMLEFT", 0, -LINE_GAP)
        tile.sub:SetWidth(textWidth)
        tile.sub:SetText(item.sub or "")
        SetColour(tile.sub, c.muted)
        tile.sub:Show()
    end
    local tiles = button.FGTiles
    if tiles then
        for i = #data.tiles + 1, #tiles do HideTile(tiles[i]) end
    end
end
