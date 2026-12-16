local _, ns = ...

-- UI/Page.lua -- the page host of the full player window: it fills the `page` region
-- the shell hands to its builders, shows the page the page logic is on (the library
-- grid, a list's songs) and owns what every page shares: the loading, empty and failed
-- states, drawn over the page's body area, decided in one place.
--
-- Pages register themselves at file load:
--   ns.Page.Register(kind, page)
--   page = {
--     Build(parent)                        once per window build, on first use; makes the widgets
--     Show(address, layout)                the page is shown, or its address changed
--     Hide()                               another page shows, or the window hid: release timers, tooltips
--     View(state, address) -> view         { rows, loading, failed }: the live rows for the address
--     Paint(changed, snapshot, address, status, source)
--                                          status: "rows" | "held" | "problem" | "loading" | "empty";
--                                          source: the view to draw (the held rows for "held")
--     Theme(theme), Layout(layout)         the host passes them to the page on show only; a page
--                                          that was hidden is given the current theme just before
--                                          Show, and the current layout in Show itself
--     EmptyText(address) -> string|nil, optional   the text of the empty state, when not the generic one
--     Body() -> number, optional           where the body (under any header) starts, units from the top
--     Keys, optional                       array of extra State keys that make Paint worth calling
--   }
-- One page object may be registered under several kinds (search and artist, list and
-- searchList); it is built once per window build and told the address it shows.
-- Kinds nobody registered show the loading state, never an error.
--
-- Controller operation is a recorded exclusion for this window: no PAD handling.
-- No OnUpdate: nothing here runs on a frame; Paint is called on State changes only.

local Page = {}
ns.Page = Page

local STATE_PAD = 24 -- the status text's edge to the panel edge
local STATE_GAP = 12 -- between the status text and the Try again button
local RETRY_HEIGHT = 30
local RETRY_PAD = 16 -- either side of the button's label
local OVERLAY_LEVEL = 20 -- above every page's widgets

-- State keys that change what a page can show, whichever page it is.
local HOST_KEYS = { "library", "libraryRev", "openList", "libraryFailed", "search", "searchNotice" }

local NOTHING = {} -- stands for no address
local registered = {} -- kind -> page; set at file load, kept across window builds

function Page.Register(kind, page)
    registered[kind] = page
end

-- ============================================================================
-- Pure parts
-- ============================================================================

-- Which of the shared states a page is in.
--   problem  the page logic reports one (its text and a Try again), or the model failed with nothing to show
--   rows     the live model has rows
--   held     no live rows yet, but the page's cached rows stand in for them
--   loading  rows are expected
--   empty    nothing there
-- `view` = { rows, loading, failed }; `held` is a cached snapshot or nil.
function Page.Status(problem, view, held)
    if problem ~= nil then return "problem" end
    local rows = view and view.rows
    if rows and #rows > 0 then return "rows" end
    if held ~= nil then return "held" end
    if view and view.failed then return "problem" end
    if view and view.loading then return "loading" end
    return "empty"
end

-- Whether two addresses are the same page. A page is its kind and the row or query it
-- names, and the artist page it sits under; the other fields (name, sub, art) only describe it.
function Page.SameAddress(a, b)
    if a == b then return true end
    if a == nil or b == nil then return false end
    return a.kind == b.kind and a.item == b.item and a.query == b.query
        and a.artist == b.artist and a.fromArtist == b.fromArtist
end

-- The last index row each source (the sidebar, the grid) shows; the library is told the
-- largest, so a source that shows fewer rows never lowers what another one asked for.
-- A source that hides reports 0. Returns the number passed on.
local reported = {}
local reportedRows = {}

function Page.ReportIndexVisible(source, index)
    reported[source] = tonumber(index) or 0
    local best = 0
    for _, value in pairs(reported) do
        if value > best then best = value end
    end
    ns.api.Link.Library.SetIndexLastVisible(best)
    return best
end

-- Forgets every source and tells the library, once, that nothing shows: a closed or rebuilt
-- window leaves no row counts behind. The sidebar reports again when it is shown.
local function ClearReports()
    reported, reportedRows = {}, {}
    local Library = ns.api and ns.api.Link and ns.api.Link.Library
    if not Library then return end
    Library.SetIndexLastVisible(0)
    if Library.SetViewRows then Library.SetViewRows(0) end
end

-- How many list rows each source (the sidebar, the open list) shows at once; the library is
-- told the largest, which sets how far ahead it fetches covers. A hidden source reports 0.
function Page.ReportViewRows(source, rows)
    reportedRows[source] = tonumber(rows) or 0
    local best = 0
    for _, value in pairs(reportedRows) do
        if value > best then best = value end
    end
    local Library = ns.api.Link.Library
    if Library.SetViewRows then Library.SetViewRows(best) end
    return best
end

-- ============================================================================
-- Frames
-- ============================================================================

local function Api() return ns.api end

-- Widgets and what was painted: replaced as a whole by every Build, because the shell
-- throws a failed frame away and builds again on new regions.
local panel, overlay, stateText, retry, retryLabel
local holders = {} -- page -> the frame a built page lives in
local themedAt = {} -- page -> the theme generation it was last styled for
local themeGen = 0 -- counts theme changes
local colours, theme
local layout
local shownPage -- the page on show (nil: none, or an unregistered kind)
local shownAddress = {} -- kind, item, query of the address on show; reused
local active = false -- an address was shown since the window last hid
local overlayShown, shownText = false, nil

local function PageFor(kind)
    return kind ~= nil and registered[kind] or nil
end

local function Wants(changed, page)
    for i = 1, #HOST_KEYS do
        if changed[HOST_KEYS[i]] ~= nil then return true end
    end
    local keys = page and page.Keys
    if keys then
        for i = 1, #keys do
            if changed[keys[i]] ~= nil then return true end
        end
    end
    return false
end

local function RememberAddress(address)
    shownAddress.kind = address and address.kind or nil
    shownAddress.item = address and address.item or nil
    shownAddress.query = address and address.query or nil
    shownAddress.artist = address and address.artist or nil
    shownAddress.fromArtist = address and address.fromArtist or nil
end

-- The text the shared states say; a failure's own reason is the page logic's.
local function StateText(status, problem, address, page)
    if status == "problem" then return problem or ns.L.FULLPLAYER_FAILED end
    if status == "empty" then
        local own = page and page.EmptyText and page.EmptyText(address)
        if own then return own end
        if address and address.kind == "library" then return ns.L.FULLPLAYER_PAGE_EMPTY_LIBRARY end
        return ns.L.FULLPLAYER_PAGE_EMPTY_LIST
    end
    return ns.L.FULLPLAYER_PAGE_LOADING
end

-- Decides the shared state for a page's view and says what to draw.
-- Returns status, source, problem: `source` is the view the page draws its rows from
-- (the held rows, with the loading line after them, when the status is "held").
local heldView = { rows = nil, loading = true, failed = false }

function Page.Resolve(view)
    local pages = ns.pages
    local problem = pages:Problem()
    local held = pages:Held()
    local status = Page.Status(problem, view, held)
    if status == "held" then
        heldView.rows = held.rows or {}
        return status, heldView, nil
    end
    if status == "problem" then return status, view, problem end
    return status, view, nil
end

local function PlaceOverlay(page)
    local top = page and page.Body and page.Body() or 0
    overlay:ClearAllPoints()
    overlay:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -top)
    overlay:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", 0, 0)
end

local function PaintOverlay(status, text, page)
    if status == "rows" or status == "held" then
        if overlayShown then
            overlay:Hide()
            overlayShown = false
        end
        return
    end
    PlaceOverlay(page)
    if text ~= shownText then
        stateText:SetText(text)
        shownText = text
    end
    retry:SetShown(status == "problem")
    if not overlayShown then
        overlay:Show()
        overlayShown = true
    end
end

local function HideShownPage()
    local page = shownPage
    shownPage = nil
    if page then
        page.Hide()
        local holder = holders[page]
        if holder then holder:Hide() end
    end
end

-- A page's widgets are made once per window build, the first time it is shown.
local function EnsureBuilt(page)
    local holder = holders[page]
    if holder then return holder end
    holder = CreateFrame("Frame", nil, panel)
    holder:SetAllPoints(panel)
    holder:Hide()
    local ok, err = pcall(page.Build, holder)
    if not ok then
        -- Nothing of the failed build is kept: the next show builds again.
        holders[page] = nil
        themedAt[page] = nil
        error(err, 0)
    end
    holders[page] = holder
    return holder
end

-- Styles a page that missed a theme change while it was not on show.
local function SyncTheme(page)
    if theme and themedAt[page] ~= themeGen then
        themedAt[page] = themeGen
        page.Theme(theme)
    end
end

local function ShowPage(kind, page, address)
    local holder = EnsureBuilt(page)
    SyncTheme(page)
    shownPage = page
    holder:Show()
    page.Show(address, layout)
end

local function OnRetry()
    local current = ns.pages and ns.pages:Current()
    if current then ns.Window.Go(current, { retry = true }) end
end

local function OnPanelHide()
    -- The window hid: the page lets go of timers and tooltips, and is shown again with the window.
    if shownPage then
        shownPage.Hide()
        -- Its holder goes too: the address may change while the window is hidden, and the
        -- page shown next must not find this one still drawn under it.
        local holder = holders[shownPage]
        if holder then holder:Hide() end
    end
    shownPage = nil
    active = false
    shownAddress.kind, shownAddress.item, shownAddress.query = nil, nil, nil
    shownAddress.artist, shownAddress.fromArtist = nil, nil
    ClearReports()
end

-- Room kept free above the page panel (the notice line sits there while it shows).
local topInset = 0
local pageRegion

local function AnchorPanel()
    if not panel or not pageRegion then return end
    panel:ClearAllPoints()
    panel:SetPoint("TOPLEFT", pageRegion, "TOPLEFT", ns.Window.GAP, -topInset)
    panel:SetPoint("BOTTOMRIGHT", pageRegion, "BOTTOMRIGHT", 0, 0)
end

-- ns.Page.SetTopInset(units): moves the page panel's top edge down by `units`
-- (0 puts it back), so a line shown above it covers nothing of the page.
function Page.SetTopInset(units)
    units = tonumber(units) or 0
    if units < 0 then units = 0 end
    if units == topInset then return end
    topInset = units
    AnchorPanel()
end

function Page.Build(regions, newLayout)
    layout = newLayout
    holders, themedAt = {}, {}
    shownPage, shownText, overlayShown = nil, nil, false
    active = false
    ClearReports()
    shownAddress = {}
    colours, theme = nil, nil

    panel = CreateFrame("Frame", nil, regions.page)
    pageRegion = regions.page
    AnchorPanel()
    panel:SetScript("OnHide", OnPanelHide)

    overlay = CreateFrame("Frame", nil, panel)
    overlay:SetFrameLevel(panel:GetFrameLevel() + OVERLAY_LEVEL)
    overlay:Hide()
    stateText = overlay:CreateFontString(nil, "OVERLAY")
    ns.Skin.Font(stateText, "body")
    stateText:SetJustifyH("CENTER")
    stateText:SetWordWrap(true)
    stateText:SetPoint("LEFT", overlay, "LEFT", STATE_PAD, 0)
    stateText:SetPoint("RIGHT", overlay, "RIGHT", -STATE_PAD, 0)

    retry = CreateFrame("Button", nil, overlay)
    retry:RegisterForClicks("LeftButtonUp")
    retryLabel = retry:CreateFontString(nil, "OVERLAY")
    ns.Skin.Font(retryLabel, "body")
    retryLabel:SetPoint("CENTER", retry, "CENTER", 0, 0)
    retryLabel:SetText(ns.L.FULLPLAYER_TRY_AGAIN)
    local width = retryLabel:GetStringWidth()
    retry:SetSize((type(width) == "number" and width or 60) + 2 * RETRY_PAD, RETRY_HEIGHT)
    retry:SetPoint("TOP", stateText, "BOTTOM", 0, -STATE_GAP)
    retry:SetScript("OnClick", OnRetry)
    retry:Hide()
end

-- ============================================================================
-- Painting
-- ============================================================================

function Page.Theme(newTheme)
    if not panel then return end
    theme = newTheme
    themeGen = themeGen + 1
    colours = ns.Skin.Colours(newTheme)
    ns.Skin.ApplyRound(panel, colours.panelTop or colours.base)
    ns.Skin.ApplyRim(panel, colours.rim)
    ns.Skin.Font(stateText, "body")
    local m = colours.muted
    stateText:SetTextColor(m.r, m.g, m.b, m.a)
    ns.Skin.ApplyRound(retry, colours.raised)
    ns.Skin.Font(retryLabel, "body")
    local t = colours.text
    retryLabel:SetTextColor(t.r, t.g, t.b, t.a)
    -- Only the page on show: the others are styled when they are shown (SyncTheme).
    if shownPage then
        themedAt[shownPage] = themeGen
        shownPage.Theme(newTheme)
    end
end

function Page.Layout(newLayout)
    layout = newLayout
    if not panel then return end
    -- Only the page on show; a page shown later gets the layout in Show.
    if shownPage then shownPage.Layout(newLayout) end
end

-- Timing (Logic/Timing.lua), called only while it is on: the first paint that can draw
-- rows is the answer; rows held from the page cache say so.
local function TimeStatus(status)
    if status == "held" then ns.Timing.Flag("cached", true) end
    if status == "rows" or status == "held" then ns.Timing.Mark("answer") end
end

-- Repaints what changed. `changed == nil` means everything.
function Page.Paint(changed, snapshot)
    if not panel then return end
    local address = ns.pages:Current()
    local kind = address and address.kind or nil
    local page = PageFor(kind)
    local moved = not active or not Page.SameAddress(address or NOTHING, shownAddress)
    if not moved and changed ~= nil and not Wants(changed, page) then return end

    if moved then
        if page ~= shownPage then
            HideShownPage()
            if page then ShowPage(kind, page, address) end
        elseif page then
            page.Show(address, layout)
        end
        active = true
        RememberAddress(address)
        if ns.Timing and ns.Timing.IsOn() then ns.Timing.SetLabel(kind) end
    end
    if not page then
        PaintOverlay("loading", StateText("loading", nil, address, nil), nil)
        return
    end
    local state = snapshot or Api().State.Get()
    local view = page.View(state, address)
    local status, source, problem = Page.Resolve(view)
    if ns.Timing and ns.Timing.IsOn() then TimeStatus(status) end
    PaintOverlay(status, StateText(status, problem, address, page), page)
    page.Paint(changed, state, address, status, source)
    if ns.Timing and ns.Timing.IsOn() and ns.Timing.Marked("art") then ns.Timing.End() end
end

ns.Window.OnBuild(Page.Build)
ns.Window.OnTheme(Page.Theme)
ns.Window.OnState(Page.Paint)
ns.Window.OnLayout(Page.Layout)
