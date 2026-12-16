local _, ns = ...

-- UI/Pages/Library.lua -- the library page of the full player window: the player's
-- playlists and albums as a grid of covers. The grid is the main addon's virtual list
-- (ns.api.Panes.List); one list row is one strip of tiles, so only the strips on
-- screen exist as widgets. A click opens the list's page through ns.Window.
--
-- Tiles are regions of the strip's row (textures and font strings), not frames: the
-- list's rows come from a pool the sidebar shares, and a child frame left on a row
-- would show up in the sidebar. Which tile the pointer is over is worked out from the
-- cursor; while the pointer is over a strip a C_Timer ticker follows it (never OnUpdate,
-- and nothing runs while the pointer is elsewhere).
--
-- Controller operation is a recorded exclusion for this window: no PAD handling.
--
-- Widget calls (checked against the calls the main addon already makes for the
-- same purpose; not run in game): Frame:HookScript, Frame:SetFrameLevel,
-- Region:GetEffectiveScale / GetLeft / GetWidth, GetCursorPosition, C_Timer.NewTicker,
-- Region:SetWidth on a font string, GameTooltip:SetOwner / SetText / Show / Hide.

local PageLibrary = {}
ns.PageLibrary = PageLibrary

local TITLE_HEIGHT = 56 -- the page title's band
local PAD = 16 -- panel edge to the title and the grid
local TILE_PAD = 8 -- tile edge to its content
local COVER_MAX = 168 -- the largest cover; tiles are 150 to 200 wide
local TEXT_GAP = 6 -- cover to name
local LINE_GAP = 2 -- name to sub
local NAME_HEIGHT = 18
local SUB_HEIGHT = 14
local ROW_HEIGHT = TILE_PAD + COVER_MAX + TEXT_GAP + NAME_HEIGHT + LINE_GAP + SUB_HEIGHT + TILE_PAD
local HOVER_INSET = 2
local HOVER_TICK_SECONDS = 0.08
local EMPTY = {}

-- ============================================================================
-- Pure parts
-- ============================================================================

-- The display rows of the grid: one `tiles` row per strip, then a status row while more
-- index rows are expected or the index failed. `index` is { rows, loading, failed }.
function PageLibrary.Model(index, columns)
    local strips = ns.Rows.Tiles(index.rows or EMPTY, columns)
    local out = {}
    for i = 1, #strips do
        out[i] = { type = "tiles", tiles = strips[i] }
    end
    if index.failed then
        out[#out + 1] = { type = "failed" }
    elseif index.loading then
        out[#out + 1] = { type = "loading" }
    end
    return out
end

-- The 1-based index row the library should treat as the last one on screen, given the
-- display rows and the display position (strip) of the last visible one. A status row in
-- view counts as the end of what is loaded (`loaded` = index rows held).
function PageLibrary.IndexRowAt(display, position, loaded)
    local count = #display
    local last = math.min(tonumber(position) or 0, count)
    if last < 1 then return 0 end
    if last >= count and display[count].type ~= "tiles" then return loaded or 0 end
    for i = last, 1, -1 do
        local row = display[i]
        if row.type == "tiles" then
            local tile = row.tiles[#row.tiles]
            return tile and (tile.item + 1) or 0
        end
    end
    return 0
end

-- The tile (1-based, within the strip) a pointer `offset` units from the strip's left
-- edge is over, for a strip `width` wide that has `columns` columns and `count` tiles.
function PageLibrary.TileColumn(offset, width, columns, count)
    if type(offset) ~= "number" or type(width) ~= "number" or width <= 0 or (columns or 0) < 1 then return nil end
    local column = math.floor(offset / (width / columns)) + 1
    if column < 1 or column > (count or 0) then return nil end
    return column
end

-- The cover's side for a tile `tileWidth` wide.
function PageLibrary.CoverSide(tileWidth)
    return math.max(1, math.min(tileWidth - 2 * TILE_PAD, COVER_MAX))
end

-- ============================================================================
-- Frames
-- ============================================================================

local function Api() return ns.api end

-- Widgets and what was painted: replaced as a whole by every Build.
local title, list, hover
local colours, iconTint
local columns = 3
local epoch = 0 -- changes with every Show: the list starts at the top
local fontEpoch = 0 -- changes with the theme: tiles set their fonts again
local model = EMPTY -- the display rows
local loaded = 0 -- index rows held
local shownTitle
local ticker, hoverButton, hoverColumn
local built = false
local lastStatus, lastSource -- what the host last said, for a repaint on a layout change
local shownStatus -- the status the rows were built for

local function Colours()
    if not colours then
        local themes = Api().Themes
        colours = ns.Skin.Colours(themes.Current())
    end
    return colours
end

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

local function RowWidth(button)
    local width = button:GetWidth()
    if type(width) ~= "number" or width <= 0 then
        local owner = button.ownerList
        width = owner and owner.ScrollBox and owner.ScrollBox:GetWidth()
    end
    if type(width) ~= "number" or width <= 0 then
        local layout = ns.Window.GetLayout()
        width = layout.tile * columns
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

local function DrawCover(tile, data, side, c)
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
    if isIcon then
        cover:SetTexCoord(0, 1, 0, 1)
        if iconTint then
            cover:SetVertexColor(iconTint.r, iconTint.g, iconTint.b, iconTint.a or 1)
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

-- ---- hover -----------------------------------------------------------------

local function StopHover()
    if ticker then
        ticker:Cancel()
        ticker = nil
    end
    hoverButton, hoverColumn = nil, nil
    if hover then hover:Hide() end
    if GameTooltip and hover and GameTooltip:GetOwner() == hover then GameTooltip:Hide() end
end

local function ElementData(button)
    local bound = button:GetElementData()
    return bound and bound.data
end

-- The tile of `button` the pointer is over, or nil.
local function ColumnUnderCursor(button)
    local data = ElementData(button)
    if not (data and data.type == "tiles") then return nil end
    local cursor = _G.GetCursorPosition
    local left, scale = button:GetLeft(), button:GetEffectiveScale()
    if type(cursor) ~= "function" or type(left) ~= "number" or type(scale) ~= "number" or scale <= 0 then
        return nil
    end
    local x = cursor()
    return PageLibrary.TileColumn(x / scale - left, RowWidth(button), columns, #data.tiles), data
end

local function ShowTileTooltip(button, column)
    if not GameTooltip then return end
    local tile = button.FGTiles and button.FGTiles[column]
    local data = ElementData(button)
    local item = data and data.tiles[column]
    if not (tile and item) then return end
    local box = RowWidth(button) / columns - 2 * TILE_PAD
    local text = Api().Browser.CutTooltip({ layout = "two", top = item.name or "", bottom = item.sub or "" },
        StringWidth(tile.name), StringWidth(tile.sub), box)
    if text then
        GameTooltip:SetOwner(hover, "ANCHOR_RIGHT")
        GameTooltip:SetText(text, 1, 1, 1, 1, true)
        GameTooltip:Show()
    end
end

local function FollowCursor()
    local button = hoverButton
    if not (button and button.ownerList == list and button:IsShown()) then
        StopHover()
        return
    end
    local column = ColumnUnderCursor(button)
    if column == hoverColumn then return end
    hoverColumn = column
    if GameTooltip and GameTooltip:GetOwner() == hover then GameTooltip:Hide() end
    if not column then
        hover:Hide()
        return
    end
    local width = RowWidth(button) / columns
    hover:ClearAllPoints()
    hover:SetPoint("TOPLEFT", button, "TOPLEFT", (column - 1) * width + HOVER_INSET, -HOVER_INSET)
    hover:SetSize(width - 2 * HOVER_INSET, ROW_HEIGHT - 2 * HOVER_INSET)
    hover:Show()
    ShowTileTooltip(button, column)
end

local function OnRowEnter(button)
    if button.ownerList ~= list then return end
    StopHover()
    hoverButton = button
    FollowCursor()
    if hoverButton then
        ticker = C_Timer.NewTicker(HOVER_TICK_SECONDS, FollowCursor)
    end
end

local function OnRowLeave(button)
    if button == hoverButton then StopHover() end
end

-- ---- rows ------------------------------------------------------------------

local function RenderStatus(button, data, c)
    local status = button.FGStatus
    if not status then
        status = button:CreateFontString(nil, "OVERLAY")
        status:SetJustifyH("LEFT")
        button.FGStatus = status
    end
    if status.fontEpoch ~= fontEpoch then
        status.fontEpoch = fontEpoch
        ns.Skin.Font(status, "small")
    end
    status:ClearAllPoints()
    status:SetPoint("TOPLEFT", button, "TOPLEFT", TILE_PAD, -TILE_PAD)
    status:SetPoint("TOPRIGHT", button, "TOPRIGHT", -TILE_PAD, -TILE_PAD)
    status:SetText(data.type == "failed" and ns.L.FULLPLAYER_FAILED or ns.L.FULLPLAYER_PAGE_LOADING)
    SetColour(status, c.muted)
    status:Show()
end

-- Draws one display row. Called on every bind (rows are reused), so it sets everything.
local function RenderRow(button, data)
    local c = Colours()
    if not button.FGHooked then
        button.FGHooked = true
        button:HookScript("OnEnter", OnRowEnter)
        button:HookScript("OnLeave", OnRowLeave)
    end
    button.tooltipText = nil
    local tiles = button.FGTiles
    if data.type ~= "tiles" then
        if tiles then
            for i = 1, #tiles do HideTile(tiles[i]) end
        end
        RenderStatus(button, data, c)
        return
    end
    if button.FGStatus then button.FGStatus:Hide() end
    local width = RowWidth(button) / columns
    local side = PageLibrary.CoverSide(width)
    local textWidth = width - 2 * TILE_PAD
    for i = 1, #data.tiles do
        local item = data.tiles[i]
        local tile = EnsureTile(button, i)
        local left = (i - 1) * width + TILE_PAD
        tile.back:ClearAllPoints()
        tile.back:SetPoint("TOPLEFT", button, "TOPLEFT", left, -TILE_PAD)
        tile.cover:ClearAllPoints()
        tile.cover:SetPoint("CENTER", tile.back, "CENTER", 0, 0)
        DrawCover(tile, item, side, c)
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
    if tiles then
        for i = #data.tiles + 1, #tiles do HideTile(tiles[i]) end
    end
end

local function OnRowClick(data, _, button)
    if type(data) ~= "table" or data.type ~= "tiles" then return end
    local column = ColumnUnderCursor(button)
    local tile = column and data.tiles[column]
    if not tile then return end
    ns.Window.Go({ kind = "list", item = tile.item })
    Api().Link.Session.Poke() -- ask for its songs now, not on the link's next tick
end

local function OnLastVisible(position, data)
    local state = Api().State.Get()
    if (state.libraryRev or 0) == 0 then return end
    ns.Page.ReportIndexVisible("grid", PageLibrary.IndexRowAt(data, position, loaded))
end

local function GetData() return model end
local function GetEmptyText() return "" end -- the host says it
local function GetViewKey() return epoch end
local function NotClickable() return false end -- the tile under the pointer is lit by the page itself

-- ============================================================================
-- Page
-- ============================================================================

local Library = { Keys = { "libraryFailed" } }

function Library.Body() return TITLE_HEIGHT end

function Library.View(state)
    return Api().Link.Library.IndexView(state)
end

function Library.Build(parent)
    StopHover()
    model, loaded, shownTitle, shownStatus = EMPTY, 0, nil, nil
    colours, iconTint = nil, nil
    fontEpoch = fontEpoch + 1
    columns = ns.Window.GetLayout().columns

    title = parent:CreateFontString(nil, "OVERLAY")
    ns.Skin.Font(title, "display")
    title:SetJustifyH("LEFT")
    title:SetWordWrap(false)
    title:SetPoint("TOPLEFT", parent, "TOPLEFT", PAD, -PAD)
    title:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -PAD, -PAD)

    list = Api().Panes.List.Create(parent, {
        rowHeight = ROW_HEIGHT,
        getData = GetData,
        getEmptyText = GetEmptyText,
        emptyText = "",
        getViewKey = GetViewKey,
        renderRow = RenderRow,
        isClickable = NotClickable,
        onClick = OnRowClick,
        onLastVisible = OnLastVisible,
    })
    list:SetPoint("TOPLEFT", parent, "TOPLEFT", PAD, -TITLE_HEIGHT)
    list:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -PAD, PAD)

    -- Under the rows, over the panel: the lit tile shows through the transparent rows.
    hover = CreateFrame("Frame", nil, list)
    hover:SetFrameLevel(list:GetFrameLevel())
    hover:Hide()
    built = true
end

function Library.Theme(theme)
    if not built then return end
    colours = ns.Skin.Colours(theme)
    iconTint = theme.buttonIcon
    fontEpoch = fontEpoch + 1
    ns.Skin.Font(title, "display")
    SetColour(title, colours.text)
    ns.Skin.ApplyRound(hover, colours.hover)
    list:Refresh(true)
end

function Library.Show(_, layout)
    if not built then return end
    StopHover()
    epoch = epoch + 1
    if layout then columns = layout.columns end
end

function Library.Hide()
    StopHover()
    if built then ns.Page.ReportIndexVisible("grid", 0) end
end

function Library.Layout(layout)
    if not built or layout.columns == columns then return end
    columns = layout.columns
    StopHover()
    -- The strips hold `columns` tiles: they are made again now.
    Library.Paint(nil, nil, nil, lastStatus, lastSource)
end

function Library.Paint(changed, _, _, status, source)
    if not built then return end
    lastStatus, lastSource = status, source
    local pages = ns.pages
    local text = pages:Header().title or ""
    if text ~= shownTitle then
        shownTitle = text
        title:SetText(text)
    end
    local rebuild = changed == nil or changed.library ~= nil or changed.libraryRev ~= nil
        or changed.libraryFailed ~= nil or status ~= shownStatus
    if rebuild and status then
        shownStatus = status
        if status == "rows" then
            model = PageLibrary.Model(source, columns)
            loaded = #source.rows
        else
            model, loaded = EMPTY, 0
        end
        list:Refresh(true)
    end
end

ns.Page.Register("library", Library)
PageLibrary.Page = Library
