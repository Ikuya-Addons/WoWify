local _, ns = ...

-- UI/Pages/Library.lua -- the library page of the full player window: the player's
-- playlists and albums as a grid of covers. The grid is the main addon's virtual list
-- (ns.api.Panes.List); one list row is one strip of tiles, so only the strips on
-- screen exist as widgets. A click opens the list's page through ns.Window.
--
-- The tiles themselves (drawing, the lit tile under the pointer, the click) are UI/Tiles.lua's,
-- shared with the search and artist pages.
--
-- Controller operation is a recorded exclusion for this window: no PAD handling.
--
local PageLibrary = {}
ns.PageLibrary = PageLibrary

local TILE_PAD = 8 -- the status line's edge to the row's edge, as the tiles' own
local TITLE_HEIGHT = 56 -- the page title's band
local PAD = 16 -- panel edge to the title and the grid
local ROW_HEIGHT = ns.Tiles.ROW_HEIGHT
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

PageLibrary.TileColumn = ns.Tiles.TileColumn
PageLibrary.CoverSide = ns.Tiles.CoverSide

-- ============================================================================
-- Frames
-- ============================================================================

local function Api() return ns.api end

-- Widgets and what was painted: replaced as a whole by every Build.
local title, list
local colours, iconTint
local columns = 3
local epoch = 0 -- changes with every Show: the list starts at the top
local fontEpoch = 0 -- changes with the theme: tiles set their fonts again
local model = EMPTY -- the display rows
local loaded = 0 -- index rows held
local shownTitle
local built = false
local shown = false -- on show: a hidden page paints and reports nothing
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

local tiles = ns.Tiles.New({
    colours = Colours,
    iconTint = function() return iconTint end,
    pad = PAD,
    onClick = function(tile)
        ns.Window.Go({ kind = "list", item = tile.item })
        local session = Api().Link.Session
        if session and session.Poke then session.Poke() end -- ask for its songs now, not on the link's next tick
    end,
})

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
local function RenderRowBody(button, data)
    button.tooltipText = nil
    ns.Skin.QuietRow(button)
    if data.type ~= "tiles" then
        tiles:HideAll(button)
        RenderStatus(button, data, Colours())
        return
    end
    if button.FGStatus then button.FGStatus:Hide() end
    tiles:Render(button, data)
end

-- Times one bind while Logic/Timing.lua is on; the body is RenderRowBody.
local function RenderRow(button, data)
    local timing = ns.Timing
    if timing and timing.IsOn() then
        local from = timing.Now()
        RenderRowBody(button, data)
        timing.Bind("library", timing.Now() - from)
        return
    end
    RenderRowBody(button, data)
end

local function OnRowClick(data, _, button)
    tiles:Click(data, button)
end

local function OnLastVisible(position, data)
    if not shown then return end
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

local Library = {}
local pending = { rows = EMPTY, loading = true, failed = false }

function Library.Body() return TITLE_HEIGHT end

function Library.View(state)
    local view = Api().Link.Library.IndexView(state)
    -- No library announced yet is not an empty library: the rows are still to come.
    if (state.libraryRev or 0) == 0 and not view.failed and #(view.rows or EMPTY) == 0 then return pending end
    return view
end

function Library.Build(parent)
    built, shown = false, false
    tiles:SetActive(false)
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

    tiles:Attach(list)
    tiles:SetGeometry(columns, tiles:Measure(ns.Window.GetLayout()))
    built = true
end

function Library.Theme(theme)
    if not built then return end
    colours = ns.Skin.Colours(theme)
    iconTint = theme.buttonIcon
    fontEpoch = fontEpoch + 1
    ns.Skin.Font(title, "display")
    SetColour(title, colours.text)
    ns.Tiles.ThemeChanged()
    tiles:Theme(colours)
    -- A hidden page is painted when it is shown, not now: a refresh reports visible rows.
    if shown then list:Refresh(true) end
end

local function SetLayout(layout)
    columns = layout.columns
    tiles:SetGeometry(columns, tiles:Measure(layout))
end

function Library.Show(_, layout)
    if not built then return end
    shown = true
    tiles:SetActive(true)
    epoch = epoch + 1
    shownStatus = nil -- the first paint after this builds the strips again
    if layout then SetLayout(layout) end
end

function Library.Hide()
    shown = false
    tiles:SetActive(false)
    if built then ns.Page.ReportIndexVisible("grid", 0) end
end

-- A resize ended: the strips are made and drawn again at the new columns and width, also when
-- only the width changed (the tiles are as wide as the list is).
function Library.Layout(layout)
    if not (built and shown) then return end
    SetLayout(layout)
    tiles:Stop()
    if lastStatus then Library.Paint(nil, nil, nil, lastStatus, lastSource) end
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
    if ns.Timing and ns.Timing.IsOn() then ns.Timing.Mark("header") end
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
        if status == "rows" and ns.Timing and ns.Timing.IsOn() then
            ns.Timing.Flag("rows", #model)
            ns.Timing.Mark("rows")
        end
    end
end

ns.Page.Register("library", Library)
PageLibrary.Page = Library
