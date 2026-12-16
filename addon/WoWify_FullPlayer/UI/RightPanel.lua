local _, ns = ...

-- UI/RightPanel.lua -- the card on the right of the full player window: three text tabs
-- (Now playing, Queue, Lyrics) and, under them, a host that shows one view at a time. It
-- fills the `panel` region the shell hands to its builders. The views themselves are other
-- files; each registers a builder with RightPanel.Register(view, builder):
--
--   builder(host) -> { frame = <Frame>, Paint = fn(changed, state),
--                      Theme = fn(theme) (optional), Layout = fn() (optional) }
--
-- `host` is the frame under the tabs and `frame` is anchored to fill it. A builder runs
-- once, the first time its view is on screen. A view is built, themed (Theme, then every
-- later theme change, hidden or not) and painted from nothing known (changed == nil) at
-- its first show and at every switch to it; after that a state change or a layout change
-- reaches the active view only. A view that is not on screen is hidden, so what it holds
-- (lists, timers) stops. A view without a builder leaves the host empty.
--
-- While the panel is not shown (closed, or no room) nothing is built and nothing is
-- forwarded; a theme change in that time is applied when the panel is shown again.
--
-- Controller operation is a recorded exclusion for this window: no PAD handling.
--
-- Verified: the wiring against fake frames in the headless specs. Not verified: any of it
-- in game or in a simulator.
-- UNVERIFIED: the widget calls below were not checked against the Forever documentation;
-- they are the ones the Sidebar already makes: Frame:SetAllPoints, SetShown, Show, Hide,
-- SetSize, SetHeight, Button:RegisterForClicks and the OnClick script, Texture:SetColorTexture,
-- FontString SetJustifyH, SetWordWrap, GetStringWidth.

local RightPanel = {}
ns.RightPanel = RightPanel

local PAD = 14 -- the card's edge to its contents (the design's card padding)
local SECTION_GAP = 12 -- the tabs to the view
local TAB_GAP = 16 -- between two tabs
local TAB_HEIGHT = 24 -- a label and the room for its line
local LINE_HEIGHT = 2 -- the active tab's accent line: two units, not a hairline
local DEFAULT_WIDTH = 270

-- The tabs, in order, with the string each takes.
local TABS = {
    { view = "now", key = "FULLPLAYER_PANEL_NOW" },
    { view = "queue", key = "FULLPLAYER_PANEL_QUEUE" },
    { view = "lyrics", key = "FULLPLAYER_PANEL_LYRICS" },
}

-- ============================================================================
-- Pure parts
-- ============================================================================

-- The widths three tabs get in `available` units with `gap` between two: their own text
-- widths when they fit, otherwise all of them scaled by one factor so the row ends exactly
-- at the edge. A label that is cut then shows less, never overlaps its neighbour.
function RightPanel.TabWidths(widths, available, gap)
    local count = #widths
    local sum = 0
    for i = 1, count do sum = sum + widths[i] end
    local room = available - gap * (count - 1)
    local out = {}
    local factor = (sum > room and sum > 0) and math.max(room, 0) / sum or 1
    for i = 1, count do out[i] = widths[i] * factor end
    return out
end

-- ============================================================================
-- State
-- ============================================================================

local builders = {} -- view -> builder, kept across builds
local panelRegion, card, host
local tabs = {}
local instances = {} -- view -> { frame, Paint, Theme, Layout }
local active -- the view whose frame is shown
local colours
local pending -- a theme change that came while the panel was not shown
local wasShown = false -- was the panel shown at the last layout (or paint)?

local function Api() return ns.api end

local function Shown(layout)
    return ns.panel ~= nil and layout ~= nil and ns.Panel.Shown(ns.panel, layout)
end

local function StringWidth(fontString)
    local width = fontString:GetStringWidth()
    return type(width) == "number" and width or 0
end

-- ============================================================================
-- Card and tabs
-- ============================================================================

local function ArrangeTabs()
    if not card then return end
    local width = card.GetWidth and card:GetWidth()
    if type(width) ~= "number" or width <= 0 then width = DEFAULT_WIDTH end
    local natural = {}
    for i = 1, #tabs do natural[i] = math.max(StringWidth(tabs[i].label), 1) end
    local widths = RightPanel.TabWidths(natural, width - 2 * PAD, TAB_GAP)
    local x = PAD
    for i = 1, #tabs do
        tabs[i]:ClearAllPoints()
        tabs[i]:SetPoint("TOPLEFT", card, "TOPLEFT", x, -PAD)
        tabs[i]:SetSize(widths[i], TAB_HEIGHT)
        x = x + widths[i] + TAB_GAP
    end
end

local function PaintTabs()
    if not (card and colours) then return end
    local current = ns.panel:View()
    for i = 1, #tabs do
        local on = tabs[i].view == current
        local c = on and colours.text or colours.muted
        tabs[i].label:SetTextColor(c.r, c.g, c.b, c.a)
        tabs[i].line:SetShown(on)
    end
end

local function OnTabClick(tab)
    -- A tab never closes the panel (the bar button does), and the view on screen needs nothing.
    if ns.panel:View() == tab.view and ns.panel:IsOpen() then return end
    ns.Window.PressPanel(tab.view)
end

local function BuildTab(entry)
    local tab = CreateFrame("Button", nil, card)
    tab.view = entry.view
    tab:RegisterForClicks("LeftButtonUp")
    tab.label = tab:CreateFontString(nil, "OVERLAY")
    tab.label:SetJustifyH("LEFT")
    tab.label:SetWordWrap(false)
    ns.Skin.Font(tab.label, "small")
    tab.label:SetText(ns.L[entry.key])
    tab.label:SetPoint("TOPLEFT", tab, "TOPLEFT", 0, 0)
    tab.label:SetPoint("TOPRIGHT", tab, "TOPRIGHT", 0, 0)
    tab.line = tab:CreateTexture(nil, "ARTWORK")
    tab.line:SetHeight(LINE_HEIGHT)
    tab.line:SetPoint("BOTTOMLEFT", tab, "BOTTOMLEFT", 0, 0)
    tab.line:SetPoint("BOTTOMRIGHT", tab, "BOTTOMRIGHT", 0, 0)
    tab.line:Hide()
    tab:SetScript("OnClick", OnTabClick)
    return tab
end

-- Applies a theme to the card, the tabs and every view that was built.
local function ApplyTheme(theme)
    colours = ns.Skin.Colours(theme)
    if card then
        ns.Skin.ApplyRound(card, colours.panelTop or colours.base)
        ns.Skin.ApplyRim(card, colours.rim)
        for i = 1, #tabs do
            ns.Skin.Font(tabs[i].label, "small")
            local a = colours.accent
            tabs[i].line:SetColorTexture(a.r, a.g, a.b, a.a)
        end
        ArrangeTabs()
        PaintTabs()
    end
    for _, instance in pairs(instances) do
        if instance.Theme then instance.Theme(theme) end
    end
end

local function EnsureCard()
    if card or not panelRegion then return end
    card = CreateFrame("Frame", nil, panelRegion)
    card:SetAllPoints(panelRegion)
    tabs = {}
    for i = 1, #TABS do tabs[i] = BuildTab(TABS[i]) end
    host = CreateFrame("Frame", nil, card)
    host:SetPoint("TOPLEFT", card, "TOPLEFT", PAD, -(PAD + TAB_HEIGHT + SECTION_GAP))
    host:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -PAD, PAD)
    pending = nil
    ApplyTheme(Api().Themes.Current())
end

-- ============================================================================
-- Views
-- ============================================================================

-- The built view, building it on first use. nil while no builder is registered for it.
local function Instance(view)
    local instance = instances[view]
    if instance then return instance, false end
    local builder = builders[view]
    if not builder then return nil, false end
    instance = builder(host)
    instances[view] = instance
    instance.frame:SetAllPoints(host)
    if instance.Theme then instance.Theme(Api().Themes.Current()) end
    return instance, true
end

-- ============================================================================
-- Callbacks
-- ============================================================================

-- Registers the builder of a view ("now", "queue" or "lyrics"). It may come before or
-- after the card exists.
function RightPanel.Register(view, builder)
    builders[view] = builder
end

-- Keeps the region the shell hands over and forgets the widgets of an earlier build (the
-- shell builds again after a failed build). The card itself waits for the first show.
function RightPanel.Build(regions, layout)
    panelRegion = regions.panel
    card, host, colours, active, pending, wasShown = nil, nil, nil, nil, nil, false
    tabs, instances = {}, {}
    if Shown(layout) then
        EnsureCard()
        wasShown = true
    end
end

-- Paints the active view for a state that is known to be shown. `changed` nil is "everything".
local function PaintShown(changed, state)
    EnsureCard()
    if not card then return end -- the window has not handed over the panel region yet
    wasShown = true
    if pending then
        local theme = pending
        pending = nil
        ApplyTheme(theme)
    end
    local view = ns.panel:View()
    local fresh = false
    if view ~= active then
        local old = active and instances[active]
        if old then old.frame:Hide() end
        active = view
        fresh = true
        PaintTabs()
    end
    local instance, built = Instance(view)
    if not instance then return end
    if built then fresh = true end
    if fresh then
        instance.frame:Show()
        if instance.Layout then instance.Layout() end
        instance.Paint(nil, state)
    else
        instance.Paint(changed, state)
    end
end

-- When the panel comes back after a time without room (or shows for the first time because the
-- window was opened narrow), the window repaints nothing by itself: this paints it in full.
function RightPanel.Layout(layout)
    if not panelRegion then return end -- before the build: nothing to lay out, nothing to show
    if not Shown(layout) then
        wasShown = false
        return
    end
    if not wasShown then
        local instance = active and instances[active]
        if instance and instance.Layout then instance.Layout() end
        PaintShown(nil, Api().State.Get())
        return
    end
    local instance = active and instances[active]
    if instance and instance.Layout then instance.Layout() end
end

function RightPanel.Theme(theme)
    if not card or not Shown(ns.Window.GetLayout()) then
        pending = theme
        return
    end
    pending = nil
    ApplyTheme(theme)
end

-- Paints the active view: `changed` is the table of changed State keys, or nil for
-- "everything". A view that has just come on screen is painted in full.
function RightPanel.Paint(changed, state)
    if not Shown(ns.Window.GetLayout()) then return end
    PaintShown(changed, state)
end

ns.Window.OnBuild(RightPanel.Build)
ns.Window.OnLayout(RightPanel.Layout)
ns.Window.OnTheme(RightPanel.Theme)
ns.Window.OnState(RightPanel.Paint)
