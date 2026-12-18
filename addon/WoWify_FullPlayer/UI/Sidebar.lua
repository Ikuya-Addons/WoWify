local _, ns = ...

-- UI/Sidebar.lua -- the sidebar of the full player window: the "Your Library"
-- heading, the filter chips and the player's library as a scrolling list. It fills
-- the `sidebar` region the shell hands to its builders. The list is the main addon's
-- virtual list (ns.api.Panes.List); rows are drawn here. A click opens the list's page
-- through ns.Window, never through the page logic directly.
--
-- Controller operation is a recorded exclusion for this window: no PAD handling.
--
-- Verified: the pure parts (model, repaint rule, last-visible mapping) and the wiring
-- against fake frames in the headless specs. Not verified: any of it in game or in a
-- simulator.
-- UNVERIFIED: the widget calls below were not checked against the Forever
-- documentation; they are the ones the main addon's own list and browser already make
-- in the client: Texture:SetTexCoord(l, r, t, b), SetVertexColor, SetColorTexture;
-- FontString SetJustifyH, SetWordWrap, GetStringWidth; Frame:SetShown,
-- Button:RegisterForClicks and the OnClick / OnEnter / OnLeave scripts. The tooltip of a
-- row is the list's own (it shows `button.tooltipText` on enter), so no GameTooltip call
-- is made for rows.
--
-- The module follows the content module pattern: its callbacks are registered once, when
-- the file loads; Build makes a fresh widget set each time it is called; every font
-- string gets its font before its first text.
--
-- In the compact layout the list keeps its scroll bar gutter, so a cover is centred in
-- the width that is left of it, not in the whole panel.

local Sidebar = {}
ns.Sidebar = Sidebar

local COVER = 48 -- the cover square, in both layouts
local ROW_PAD = 8 -- row edge to the cover (and to the text's end) in the wide layout
local ROW_PAD_Y = 6 -- row edge to the cover, top and bottom
local ROW_HEIGHT = COVER + 2 * ROW_PAD_Y
local TEXT_GAP = 10 -- cover to text
local LINE_GAP = 2 -- between name and sub
local INSET = 8 -- panel edge to its contents, at the sides
local INSET_Y = 12 -- panel edge to its contents, top and bottom
local HEAD_PAD = 8 -- the heading's and the chips' edge to their content
local HEAD_HEIGHT = 36
local HEAD_ICON = 20
local CHIP_HEIGHT = 26
local COMPACT_INSET = 4 -- the rail's edge to its rows: a cover and the scroll gutter leave no more
local CHIP_PAD = 12 -- either side of a chip's label
local CHIP_GAP = 6
local SECTION_GAP = 6
local HOVER_POKE_SECONDS = 0.35 -- as the small player's library list

local FILTERS = { playlists = true, albums = true }
local EMPTY = {}

-- ============================================================================
-- Pure parts
-- ============================================================================

-- Whether a State change touches what the list draws. `changed` is the table of changed
-- State keys, or nil for "everything".
function Sidebar.ShouldRepaint(changed)
    if changed == nil then return true end
    return changed.library ~= nil or changed.libraryRev ~= nil or changed.libraryFailed ~= nil
        or changed.openList ~= nil
end

-- The index row (0-based) a page address names, when it is a list page.
function Sidebar.OpenItem(current)
    if type(current) == "table" and current.kind == "list" and type(current.item) == "number" then
        return current.item
    end
    return nil
end

-- What the sidebar shows:
--   { rows, filter, openItem, compact, empty }
-- `filter` is the effective filter: a saved one that has no chip any more (no albums in
-- the library now) is none, without the saved value being touched. `openItem` is the
-- index row (0-based) of the open page when it is a list page. `previous` (optional) is
-- an earlier model of the same index: its rows are kept instead of built again.
function Sidebar.Model(indexView, filter, current, compact, protocol, previous)
    local effective = nil
    if filter and FILTERS[filter] then
        local chips = ns.Rows.Chips(indexView, protocol, EMPTY)
        for i = 1, #chips do
            if chips[i].filter == filter then effective = filter end
        end
    end
    local rows
    if previous and previous.filter == effective then
        rows = previous.rows
    else
        rows = ns.Rows.Sidebar(indexView, effective, protocol)
    end
    local openItem = Sidebar.OpenItem(current)
    return { rows = rows, filter = effective, openItem = openItem, compact = compact == true, empty = #rows == 0 }
end

-- The 1-based index row the library should treat as the last one on screen, given the
-- display rows and the display position of the last visible one. A status row at the
-- end counts as the end of what is loaded (`loaded` = index rows held), so more is asked
-- for even when a filter keeps the rows on screen few.
function Sidebar.IndexRowAt(display, position, loaded)
    local count = #display
    local last = math.min(tonumber(position) or 0, count)
    if last < 1 then return 0 end
    if last >= count and display[count].type ~= "item" then return loaded or 0 end
    for i = last, 1, -1 do
        if display[i].type == "item" then return display[i].item + 1 end
    end
    return 0
end

-- ============================================================================
-- Frames
-- ============================================================================

local function Api() return ns.api end

local panel, heading, headingIcon, headingText, list
local chipButtons = {}
local colours, colourTheme
local compact = false
local model -- the model last painted
local painted = false
local shownChips = 0
local last = {} -- what the list was last drawn from, to skip a repaint that would change nothing
local announced = false -- has the companion announced a library?

local function Colours()
    local theme = Api().Themes.Current()
    if theme ~= colourTheme or not colours then
        colourTheme = theme
        colours = ns.Skin.Colours(theme)
    end
    return colours, theme
end

local function SavedFilter()
    return ns.db and ns.db.sidebarFilter or nil
end

local function PreloadOn()
    local db = Api().GetDB and Api().GetDB()
    return type(db) ~= "table" or db.preloadPlaylists ~= false
end

-- ---- rows ------------------------------------------------------------------

local shim = { type = "index" } -- what the main addon's cover lookup reads

local function SetColour(region, c)
    if region.SetTextColor then
        region:SetTextColor(c.r, c.g, c.b, c.a)
    else
        region:SetColorTexture(c.r, c.g, c.b, c.a)
    end
end

local function IsOver(frame)
    local probe = frame.IsMouseOver
    if type(probe) ~= "function" then return false end
    local ok, over = pcall(probe, frame)
    return ok and over == true
end

-- The rounded patch of a row: under the pointer, or for the open list.
local function PaintPatch(button)
    local c = Colours()
    ns.Skin.RowPatch(button, (button.FPItem and (button.FPOver or button.FPOpen)) and c.hover or nil)
end

local function OnRowEnter(button)
    if button.ownerList ~= list or not button.FPItem then return end
    button.FPOver = true
    PaintPatch(button)
end

local function OnRowLeave(button)
    if button.ownerList ~= list or not button.FPItem then return end
    button.FPOver = false
    PaintPatch(button)
end

local function EnsureFields(button)
    if button.FPName then return end
    button.FPCover = button:CreateTexture(nil, "ARTWORK")
    button.FPCover:SetSize(COVER, COVER)
    button.FPName = button:CreateFontString(nil, "OVERLAY")
    button.FPName:SetJustifyH("LEFT")
    button.FPName:SetWordWrap(false)
    button.FPSub = button:CreateFontString(nil, "OVERLAY")
    button.FPSub:SetJustifyH("LEFT")
    button.FPSub:SetWordWrap(false)
    button:HookScript("OnEnter", OnRowEnter)
    button:HookScript("OnLeave", OnRowLeave)
end

-- The text widths a row's name and sub have, for cut detection.
local function BoxWidth(button, left)
    local width = button:GetWidth()
    if type(width) ~= "number" or width <= 0 then
        local owner = button.ownerList
        width = owner and owner.ScrollBox and owner.ScrollBox:GetWidth()
    end
    if type(width) ~= "number" or width <= 0 then return nil end
    return width - left - ROW_PAD
end

local function StringWidth(fontString)
    local measure = fontString.GetUnboundedStringWidth or fontString.GetStringWidth
    local width = measure(fontString)
    return type(width) == "number" and width or 0
end

local function Anchor(button, key, fn)
    if button.FPAnchorKey == key then return end
    button.FPAnchorKey = key
    button.FPName:ClearAllPoints()
    button.FPSub:ClearAllPoints()
    button.FPCover:ClearAllPoints()
    fn()
end

local function AnchorItem(button)
    if compact then
        Anchor(button, "compact", function()
            button.FPCover:SetPoint("CENTER", button, "CENTER", 0, 0)
        end)
    else
        Anchor(button, "wide", function()
            local left = ROW_PAD + COVER + TEXT_GAP
            local half = LINE_GAP / 2
            -- Centred in the cover square, so a heart and a cover share one centre.
            button.FPCover:SetPoint("CENTER", button, "LEFT", ROW_PAD + COVER / 2, 0)
            button.FPName:SetPoint("BOTTOMLEFT", button, "LEFT", left, half)
            button.FPName:SetPoint("BOTTOMRIGHT", button, "RIGHT", -ROW_PAD, half)
            button.FPSub:SetPoint("TOPLEFT", button, "LEFT", left, -half)
            button.FPSub:SetPoint("TOPRIGHT", button, "RIGHT", -ROW_PAD, -half)
        end)
    end
end

local function AnchorStatus(button)
    Anchor(button, "status", function()
        button.FPName:SetPoint("LEFT", button, "LEFT", ROW_PAD, 0)
        button.FPName:SetPoint("RIGHT", button, "RIGHT", -ROW_PAD, 0)
    end)
end

local function DrawCover(button, data, theme, c)
    local cover = button.FPCover
    shim.kind, shim.art = data.kind, data.art
    local path, isIcon = Api().Browser.CoverPath(shim)
    if not path then
        -- No picture (yet): a quiet tile in the same square, in both layouts.
        cover:SetSize(COVER, COVER)
        cover:SetColorTexture(c.raised.r, c.raised.g, c.raised.b, c.raised.a)
        cover:SetTexCoord(0, 1, 0, 1)
        cover:SetVertexColor(1, 1, 1, 1)
        cover:Show()
        return
    end
    -- The heart sits a little smaller inside the square than a cover does.
    local side = isIcon and math.floor(COVER * 0.6) or COVER
    cover:SetSize(side, side)
    cover:SetTexture(path)
    local timing = Api().Timing -- the main addon's measuring recorder, when it is there
    if not isIcon and timing and timing.on then timing.Tex("covers", data.item) end
    if isIcon then
        cover:SetTexCoord(0, 1, 0, 1)
        local tint = theme.buttonIcon
        if tint then cover:SetVertexColor(tint.r, tint.g, tint.b, tint.a or 1) else cover:SetVertexColor(1, 1, 1, 1) end
    else
        cover:SetTexCoord(Api().Browser.CoverCell(data.item, Api().Link.Protocol.COVER_SHEET_SIDE))
        cover:SetVertexColor(1, 1, 1, 1)
    end
    cover:Show()
end

-- Draws one display row. Called on every bind (rows are reused), so it sets everything.
local function RenderRowBody(button, data)
    EnsureFields(button)
    ns.Skin.QuietRow(button)
    local c, theme = Colours()
    local name, sub = button.FPName, button.FPSub
    ns.Skin.Font(name, "body")
    ns.Skin.Font(sub, "small")
    if data.type ~= "item" then
        -- A status row: quiet text, no cover.
        AnchorStatus(button)
        button.FPItem, button.FPOver, button.FPOpen = false, false, false
        PaintPatch(button)
        button.FPCover:Hide()
        sub:Hide()
        local text = data.type == "failed" and ns.L.FULLPLAYER_FAILED or ns.L.FULLPLAYER_SIDEBAR_LOADING
        name:SetText(text)
        SetColour(name, c.muted)
        -- Compact: the words would be cut to a stub, so only the tooltip carries them.
        name:SetShown(not compact)
        button.tooltipText = compact and text or nil
        return
    end
    AnchorItem(button)
    local isOpen = model ~= nil and model.openItem == data.item
    button.FPItem, button.FPOpen, button.FPOver = true, isOpen, IsOver(button)
    PaintPatch(button)
    DrawCover(button, data, theme, c)
    local title, detail = data.name or "", data.sub or ""
    name:SetText(title)
    SetColour(name, isOpen and c.accent or c.text)
    sub:SetText(detail)
    SetColour(sub, c.muted)
    if compact then
        name:Hide()
        sub:Hide()
        button.tooltipText = detail ~= "" and (title .. "\n" .. detail) or title
        return
    end
    name:Show()
    sub:SetShown(detail ~= "")
    -- The list's tooltip carries the text only where it is cut.
    local browser = Api().Browser
    button.tooltipText = nil
    local box = BoxWidth(button, ROW_PAD + COVER + TEXT_GAP)
    if box and browser.CutTooltip then
        button.tooltipText = browser.CutTooltip({ layout = "two", top = title, bottom = detail },
            StringWidth(name), StringWidth(sub), box)
    end
end

-- Times one bind while Logic/Timing.lua is on; the body is RenderRowBody.
local function RenderRow(button, data)
    local timing = ns.Timing
    if timing and timing.IsOn() then
        local from = timing.Now()
        RenderRowBody(button, data)
        timing.Bind("sidebar", timing.Now() - from)
        return
    end
    RenderRowBody(button, data)
end

local function OpenRow(data)
    if type(data) == "table" and data.type == "item" then
        ns.Window.Go({ kind = "list", item = data.item })
        -- Ask for its songs now, not on the link's next tick (as the small player does).
        local session = Api().Link.Session
        if session and session.Poke then session.Poke() end
    end
end

local function IsClickable(data)
    return type(data) == "table" and data.type == "item"
end

local function OnLastVisible(position, data)
    local state = Api().State.Get()
    if (state.libraryRev or 0) == 0 then return end
    local Library = Api().Link.Library
    local box = list and list.ScrollBox
    local height = box and box:GetHeight() or 0
    if type(height) == "number" and height >= ROW_HEIGHT and Library.SetViewRows then
        local rows = math.ceil(height / ROW_HEIGHT)
        -- Shared with the open list's page: the larger of the two is what the model hears.
        if ns.Page and ns.Page.ReportViewRows then
            ns.Page.ReportViewRows("sidebar", rows)
        else
            Library.SetViewRows(rows)
        end
    end
    local view = Library.IndexView(state)
    local row = Sidebar.IndexRowAt(data, position, #view.rows)
    -- The library grid reports its own rows through the same helper; the larger one is asked for.
    if ns.Page and ns.Page.ReportIndexVisible then
        ns.Page.ReportIndexVisible("sidebar", row)
    else
        Library.SetIndexLastVisible(row)
    end
end

-- The list the pointer rests on is fetched ahead, under the small player's preload setting.
local function OnHover(data)
    local Library = Api().Link.Library
    if not (data and data.type == "item" and PreloadOn()) then
        Library.Hover(nil)
        return
    end
    Library.Hover(data.item)
    local session = Api().Link.Session
    if session and session.Poke and C_Timer and C_Timer.After then
        C_Timer.After(HOVER_POKE_SECONDS, session.Poke)
    end
end

local function GetData()
    if not model or model.empty then return EMPTY end
    return model.rows
end

local function GetEmptyText()
    if compact or not announced then return "" end
    return ns.L.FULLPLAYER_SIDEBAR_EMPTY
end

local function GetViewKey()
    return model and model.filter or "all"
end

-- ---- layout ----------------------------------------------------------------

-- Places the heading, the chips and the list for the current layout.
local function Arrange()
    if not panel then return end
    local side = compact and COMPACT_INSET or INSET
    local top = INSET_Y + HEAD_HEIGHT + SECTION_GAP
    heading:ClearAllPoints()
    heading:SetPoint("TOPLEFT", panel, "TOPLEFT", INSET, -INSET_Y)
    heading:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -INSET, -INSET_Y)
    headingIcon:ClearAllPoints()
    headingText:ClearAllPoints()
    if compact then
        headingIcon:SetPoint("CENTER", heading, "CENTER", 0, 0)
        headingText:Hide()
    else
        headingIcon:SetPoint("LEFT", heading, "LEFT", HEAD_PAD, 0)
        headingText:SetPoint("LEFT", headingIcon, "RIGHT", 8, 0)
        headingText:SetPoint("RIGHT", heading, "RIGHT", -HEAD_PAD, 0)
        headingText:Show()
    end
    local x = INSET + HEAD_PAD
    for i = 1, #chipButtons do
        local chip = chipButtons[i]
        if i <= shownChips and not compact then
            chip:ClearAllPoints()
            chip:SetPoint("TOPLEFT", panel, "TOPLEFT", x, -top)
            local width = StringWidth(chip.Label)
            chip:SetSize(math.max(width, 1) + 2 * CHIP_PAD, CHIP_HEIGHT)
            x = x + chip:GetWidth() + CHIP_GAP
            chip:Show()
        else
            chip:Hide()
        end
    end
    if shownChips > 0 and not compact then top = top + CHIP_HEIGHT + SECTION_GAP end
    list:ClearAllPoints()
    list:SetPoint("TOPLEFT", panel, "TOPLEFT", side, -top)
    list:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -side, INSET_Y)
end

local function PaintChips()
    if not colours then Colours() end
    for i = 1, #chipButtons do
        local chip = chipButtons[i]
        if i <= shownChips then
            local active = model ~= nil and model.filter == chip.filter
            ns.Skin.ApplyRound(chip, active and colours.accent or colours.raised)
            local c = active and colours.base or colours.text
            chip.Label:SetTextColor(c.r, c.g, c.b, c.a)
        end
    end
end

-- Redraws the list from the state, but only when something it shows changed: the index
-- (its rows table, totals and status), the saved filter, the open row, the layout or
-- whether a library is announced. Returns at once otherwise, so a navigation (which
-- reports a change twice) and the pages of an open list cost nothing.
local function Repaint(snapshot)
    local api = Api()
    local state = snapshot or api.State.Get()
    local view = api.Link.Library.IndexView(state)
    local saved = SavedFilter()
    local current = ns.pages and ns.pages:Current() or nil
    local openItem = Sidebar.OpenItem(current)
    local isAnnounced = (state.libraryRev or 0) ~= 0
    -- Two empty row lists are the same (the library hands out a new empty table each call while
    -- no index is loaded).
    local bothEmpty = painted and #(last.rows or EMPTY) == 0 and #(view.rows or EMPTY) == 0
    local indexSame = painted and (last.rows == view.rows or bothEmpty)
        and last.total == view.total
        and last.failed == view.failed and last.loading == view.loading
        and last.announced == isAnnounced
    if indexSame and last.saved == saved and last.compact == compact then
        if last.openItem == openItem then return end
        -- Only the open row moved: the rows stay, their marks are drawn again.
        last.openItem = openItem
        model.openItem = openItem
        list:Refresh(true)
        return
    end
    local relayout = not painted or last.compact ~= compact
    model = Sidebar.Model(view, saved, current, compact, api.Link.Protocol, indexSame and model or nil)
    announced = isAnnounced
    last.rows, last.total, last.failed, last.loading = view.rows, view.total, view.failed, view.loading
    last.announced, last.saved, last.compact, last.openItem = isAnnounced, saved, compact, openItem
    painted = true

    if not indexSame or relayout then
        local chips = ns.Rows.Chips(view, api.Link.Protocol, api.L)
        local before = shownChips
        shownChips = math.min(#chips, #chipButtons)
        for i = 1, shownChips do
            chipButtons[i].filter = chips[i].filter
            if chipButtons[i].Label:GetText() ~= chips[i].label then
                chipButtons[i].Label:SetText(chips[i].label)
                relayout = true -- a label changed: the chips are measured again
            end
        end
        if before ~= shownChips then relayout = true end
    end
    if relayout then Arrange() end
    PaintChips()
    list:Refresh(true)
end

local function OnChipClick(chip)
    if not ns.db then return end
    local active = model ~= nil and model.filter == chip.filter
    ns.db.sidebarFilter = (not active) and chip.filter or nil
    Repaint(nil)
end

local function BuildChip(index)
    local chip = CreateFrame("Button", nil, panel)
    chip:RegisterForClicks("LeftButtonUp")
    chip.Label = chip:CreateFontString(nil, "OVERLAY")
    chip.Label:SetPoint("CENTER", chip, "CENTER", 0, 0)
    ns.Skin.Font(chip.Label, "small")
    chip:SetScript("OnClick", OnChipClick)
    chip:Hide()
    chipButtons[index] = chip
end

-- Makes a fresh widget set on the sidebar region each time it is called (the shell
-- builds again after a failed build), and forgets the one before.
function Sidebar.Build(regions, layout)
    local api = Api()
    compact = layout ~= nil and layout.sidebarCompact == true
    chipButtons, colours, colourTheme, model = {}, nil, nil, nil
    painted, shownChips, announced, last = false, 0, false, {}
    panel = CreateFrame("Frame", nil, regions.sidebar)
    panel:SetAllPoints(regions.sidebar)
    -- The window tells the library nothing shows when it hides: the rows are reported again
    -- when it shows. (Before the first paint the paint itself reports.)
    panel:SetScript("OnShow", function()
        if painted then list:Refresh(true) end
    end)

    heading = CreateFrame("Button", nil, panel)
    heading:SetHeight(HEAD_HEIGHT)
    heading:RegisterForClicks("LeftButtonUp")
    headingIcon = heading:CreateTexture(nil, "ARTWORK")
    headingIcon:SetSize(HEAD_ICON, HEAD_ICON)
    headingText = heading:CreateFontString(nil, "OVERLAY")
    headingText:SetJustifyH("LEFT")
    headingText:SetWordWrap(false)
    ns.Skin.Font(headingText, "body")
    headingText:SetText(ns.L.FULLPLAYER_YOUR_LIBRARY)
    heading:SetScript("OnClick", function() ns.Window.Go({ kind = "library" }) end)
    heading:SetScript("OnEnter", function(self)
        -- Compact: the words are not drawn, so the tooltip says them.
        if compact and GameTooltip then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(ns.L.FULLPLAYER_YOUR_LIBRARY, 1, 1, 1, 1, true)
            GameTooltip:Show()
        end
    end)
    heading:SetScript("OnLeave", function(self)
        if GameTooltip and GameTooltip:GetOwner() == self then GameTooltip:Hide() end
    end)

    BuildChip(1)
    BuildChip(2)

    list = api.Panes.List.Create(panel, {
        rowHeight = ROW_HEIGHT,
        getData = GetData,
        getEmptyText = GetEmptyText,
        emptyText = ns.L.FULLPLAYER_SIDEBAR_EMPTY,
        getViewKey = GetViewKey,
        renderRow = RenderRow,
        isClickable = IsClickable,
        onClick = OpenRow,
        onLastVisible = OnLastVisible,
        onHover = OnHover,
    })
    Arrange()
end

-- ============================================================================
-- Painting
-- ============================================================================

function Sidebar.Theme(theme)
    if not panel then return end
    colourTheme, colours = theme, ns.Skin.Colours(theme)
    ns.Skin.ApplyRound(panel, colours.panelTop or colours.base)
    ns.Skin.ApplyRim(panel, colours.rim)
    ns.Skin.SetIcon(headingIcon, "library", colours.text)
    ns.Skin.Font(headingText, "body")
    local t = colours.text
    headingText:SetTextColor(t.r, t.g, t.b, t.a)
    for i = 1, #chipButtons do ns.Skin.Font(chipButtons[i].Label, "small") end
    PaintChips()
    if painted then
        Arrange()
        list:Refresh(true)
    end
end

-- Repaints what changed. `changed == nil` means everything (a show or a navigation).
function Sidebar.Paint(changed, snapshot)
    if not panel then return end
    if painted and not Sidebar.ShouldRepaint(changed) then return end
    Repaint(snapshot)
end

function Sidebar.Layout(layout)
    if not panel then return end
    local now = layout.sidebarCompact == true
    if now == compact then return end
    compact = now
    if painted then
        Repaint()
    else
        Arrange()
    end
end

ns.Window.OnBuild(Sidebar.Build)
ns.Window.OnTheme(Sidebar.Theme)
ns.Window.OnState(Sidebar.Paint)
ns.Window.OnLayout(Sidebar.Layout)
