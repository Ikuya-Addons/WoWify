-- UI/Tabs.lua -- the tab strip mounted in the player's
-- expanded layout. Each tab's pane is built lazily, the first time that
-- tab is activated, not when the tab strip is created -- the
-- first spec's pane is the one exception, since SOME tab must be the
-- default active one and building it is exactly what "first activation"
-- means for it. Only the active tab's pane is ever shown.
--
-- No Blizzard tab-button template is used here: none is verified for
-- Forever, and this addon's own
-- precedent (UI/Widgets.lua's header close button: a plain glyph rather
-- than a guessed UIPanelCloseButton) is to never guess a template name
-- that was not confirmed. The tab strip is instead built from
-- plain frames/textures, themed entirely through ns.Themes tokens, the
-- same discipline every other custom bit in UI/Widgets.lua already
-- follows.
--
-- Visual intent (a "character-sheet tab treatment"): a full-width
-- underline runs beneath the whole tab row; every tab's text is dimmed
-- (textMuted) except the active one (textAccent, full strength); the
-- active tab additionally gets a top/left/right border in the same accent
-- colour, with NO bottom border of its own -- rather than drawing a literal
-- gap in the underline (the CSS-style trick: a transparent border-bottom
-- plus a negative margin to visually erase that stretch of the line below
-- it), this file paints a small mask texture, coloured to match the
-- panel's own background, directly over the underline's span beneath the
-- active tab -- the same visual result (the active tab reads as "merged
-- into" the border line beneath it, raised out of the row) via the
-- texture-layering equivalent of that CSS trick. Approximation, stated
-- once: the mask uses panelBg's top gradient stop as a flat colour, not
-- the true gradient value at that exact vertical position -- the same
-- simplification UI/Widgets.lua's own CreateArtFrame placeholder already
-- makes for the same token, acknowledged there for the same reason (no
-- separate flat-colour token exists for this).

local _, ns = ...

local Tabs = {}
ns.Tabs = Tabs

local TAB_HEIGHT = 20
-- The height of the tab row alone, which is all that shows while the panes are
-- collapsed.
Tabs.ROW_HEIGHT = TAB_HEIGHT
local TAB_GAP = 2
local TAB_PAD_X = 10
local TAB_PAD_X_MIN = 2 -- the least side padding when the tabs are squeezed to fit
local UNDERLINE_HEIGHT = 1
local ACTIVE_MASK_HEIGHT = 2 -- one px of slack over the underline so it is fully covered.
local BORDER_THICKNESS = 1

-- Builds one tab button's static chrome (border textures + label
-- FontString) once; ApplyButtonStyle (below) re-paints it on every theme
-- change AND every SelectTab, so this never re-measures/re-creates
-- anything, it only ever sets colours/fonts/size.
local function BuildTabButton(tabRow, spec)
    local button = CreateFrame("Button", nil, tabRow)
    button:SetHeight(TAB_HEIGHT)

    button.Border = {}
    button.Border.Top = button:CreateTexture(nil, "BORDER")
    ns.Widgets.SetHairline(button.Border.Top, "h", BORDER_THICKNESS)
    button.Border.Top:SetPoint("TOPLEFT", button, "TOPLEFT", 0, 0)
    button.Border.Top:SetPoint("TOPRIGHT", button, "TOPRIGHT", 0, 0)

    button.Border.Left = button:CreateTexture(nil, "BORDER")
    ns.Widgets.SetHairline(button.Border.Left, "w", BORDER_THICKNESS)
    button.Border.Left:SetPoint("TOPLEFT", button, "TOPLEFT", 0, 0)
    button.Border.Left:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", 0, 0)

    button.Border.Right = button:CreateTexture(nil, "BORDER")
    ns.Widgets.SetHairline(button.Border.Right, "w", BORDER_THICKNESS)
    button.Border.Right:SetPoint("TOPRIGHT", button, "TOPRIGHT", 0, 0)
    button.Border.Right:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", 0, 0)

    button.Label = button:CreateFontString(nil, "OVERLAY")
    -- Placeholder font immediately -- see UI/Panes/Lyrics.lua's own comment
    -- on why (UI/Widgets.lua's SetPlaceholderFont precedent): a freshly
    -- created FontString throws on :SetText() with no font ever set, and
    -- the real font is only applied once this strip becomes visible.
    local placeholderTheme = ns.Themes.Current()
    ns.Themes.SetFont(button.Label, placeholderTheme, placeholderTheme.fontSizeSmall, "")
    button.Label:SetPoint("CENTER", button, "CENTER", 0, 0)
    button.Label:SetText(spec.label or spec.id or "")

    button:SetScript("OnClick", function()
        tabRow.owner:ClickTab(spec.id)
    end)

    return button
end

-- Re-paints one button for the current theme + active/inactive state, and
-- resizes it to fit its own label under the CURRENT font (re-run on every
-- theme change, not just once at construction, since a future preset could
-- give fontSizeSmall a different value than the one the button was sized
-- under -- today's three presets happen to share one value, but nothing
-- guarantees that stays true).
local function ApplyButtonStyle(theme, button, isActive, isLit, padX)
    local color = (isActive or isLit) and theme.textAccent or theme.textMuted
    ns.Themes.SetFont(button.Label, theme, theme.fontSizeSmall, "")
    button.Label:SetTextColor(color.r, color.g, color.b, color.a)
    button:SetWidth(button.Label:GetStringWidth() + (padX or TAB_PAD_X) * 2)

    button.Border.Top:SetShown(isActive)
    button.Border.Left:SetShown(isActive)
    button.Border.Right:SetShown(isActive)
    if isActive then
        local borderColor = theme.textAccent
        button.Border.Top:SetColorTexture(borderColor.r, borderColor.g, borderColor.b, borderColor.a)
        button.Border.Left:SetColorTexture(borderColor.r, borderColor.g, borderColor.b, borderColor.a)
        button.Border.Right:SetColorTexture(borderColor.r, borderColor.g, borderColor.b, borderColor.a)
    end
end

-- ns.Tabs.FitPadding(rowWidth, textWidth, count) -> side padding per tab
--
-- The padding each of `count` tabs gets on either side of its label so that
-- they fit a row `rowWidth` wide, their labels taking `textWidth` in all: the
-- full padding when there is room (or the row's width is not known yet),
-- less when there is not, never below the minimum. Pure.
function Tabs.FitPadding(rowWidth, textWidth, count)
    if not rowWidth or rowWidth <= 0 or not count or count <= 0 then
        return TAB_PAD_X
    end
    local room = rowWidth - (textWidth or 0) - TAB_GAP * (count - 1)
    local padX = math.floor(room / (2 * count))
    return math.max(TAB_PAD_X_MIN, math.min(TAB_PAD_X, padX))
end

-- ns.Tabs.Create(parent, specs) -> tabStrip
--
-- specs: array of { id, label, build(parent) -> frame, onClick, isLit }. A spec
-- with `onClick` is an action, not a pane: selecting it calls onClick() and
-- changes neither the active tab nor the shown pane (it needs no `build`).
-- `isLit()`, optional, makes its label accent-coloured while it returns true
-- (a window the action opened); strip:Refresh() repaints after that changes.
-- Clicking the tab of the pane on show collapses the panes, leaving the tab row
-- alone with no tab marked active; clicking a pane's tab shows them again.
-- strip.OnCollapsedChanged(collapsed), when set, is told of every change.
-- `label` is
-- already caller-localized text (ns.L[...] resolved by the caller, per
-- this addon's "every file that touches ns.L owns its own keys"
-- convention) -- this file only ever displays it verbatim.
function Tabs.Create(parent, specs)
    specs = specs or {}

    local strip = CreateFrame("Frame", nil, parent)

    strip.TabRow = CreateFrame("Frame", nil, strip)
    strip.TabRow.owner = strip
    strip.TabRow:SetPoint("TOPLEFT", strip, "TOPLEFT", 0, 0)
    strip.TabRow:SetPoint("TOPRIGHT", strip, "TOPRIGHT", 0, 0)
    strip.TabRow:SetHeight(TAB_HEIGHT)

    strip.Underline = strip.TabRow:CreateTexture(nil, "ARTWORK")
    strip.Underline:SetHeight(UNDERLINE_HEIGHT)
    strip.Underline:SetPoint("BOTTOMLEFT", strip.TabRow, "BOTTOMLEFT", 0, 0)
    strip.Underline:SetPoint("BOTTOMRIGHT", strip.TabRow, "BOTTOMRIGHT", 0, 0)

    -- OVERLAY: drawn above the underline's ARTWORK layer, so it can mask
    -- (paint over) the stretch of underline beneath the active tab. See
    -- this file's header comment.
    strip.ActiveMask = strip.TabRow:CreateTexture(nil, "OVERLAY")
    strip.ActiveMask:SetHeight(ACTIVE_MASK_HEIGHT)
    strip.ActiveMask:Hide()

    strip.PaneHost = CreateFrame("Frame", nil, strip)
    strip.PaneHost:SetPoint("TOPLEFT", strip.TabRow, "BOTTOMLEFT", 0, 0)
    strip.PaneHost:SetPoint("TOPRIGHT", strip.TabRow, "BOTTOMRIGHT", 0, 0)
    strip.PaneHost:SetPoint("BOTTOM", strip, "BOTTOM", 0, 0)

    local buttons = {}
    local panes = {}
    local activeId = nil
    local collapsed = false

    local previousButton
    for _, spec in ipairs(specs) do
        local button = BuildTabButton(strip.TabRow, spec)
        button:ClearAllPoints()
        if previousButton then
            button:SetPoint("LEFT", previousButton, "RIGHT", TAB_GAP, 0)
        else
            button:SetPoint("LEFT", strip.TabRow, "LEFT", 0, 0)
        end
        previousButton = button
        buttons[spec.id] = button
    end

    local function PositionActiveMask()
        local button = buttons[activeId]
        if not button or collapsed then
            strip.ActiveMask:Hide()
            return
        end

        strip.ActiveMask:ClearAllPoints()
        strip.ActiveMask:SetPoint("LEFT", button, "LEFT", 0, 0)
        strip.ActiveMask:SetPoint("RIGHT", button, "RIGHT", 0, 0)
        strip.ActiveMask:SetPoint("BOTTOM", strip.TabRow, "BOTTOM", 0, 0)
        strip.ActiveMask:Show()
    end

    local function ApplyStyle(theme)
        strip.Underline:SetColorTexture(
            theme.panelBorder.r, theme.panelBorder.g, theme.panelBorder.b, theme.panelBorder.a)
        -- See header comment: approximates the panel background with its
        -- gradient's top stop, the same simplification CreateArtFrame's
        -- placeholder already makes for this token.
        strip.ActiveMask:SetColorTexture(
            theme.panelBg.from.r, theme.panelBg.from.g, theme.panelBg.from.b, theme.panelBg.from.a)

        for _, spec in ipairs(specs) do
            ApplyButtonStyle(theme, buttons[spec.id], spec.id == activeId and not collapsed,
                spec.isLit ~= nil and spec.isLit() == true)
        end

        -- A theme with a thick border leaves a narrower row: when the tabs do
        -- not fit it at full padding, they share what room there is.
        local rowWidth = strip.TabRow:GetWidth() or 0
        local textWidth = 0
        for _, spec in ipairs(specs) do
            textWidth = textWidth + (buttons[spec.id].Label:GetStringWidth() or 0)
        end
        local padX = Tabs.FitPadding(rowWidth, textWidth, #specs)
        if padX ~= TAB_PAD_X then
            for _, spec in ipairs(specs) do
                local button = buttons[spec.id]
                button:SetWidth((button.Label:GetStringWidth() or 0) + padX * 2)
            end
        end
    end

    local function ShowPane(id)
        for otherId, pane in pairs(panes) do
            pane:SetShown(otherId == id)
        end
    end

    local function EnsurePaneBuilt(spec)
        local pane = panes[spec.id]
        if pane then
            return pane
        end

        pane = spec.build(strip.PaneHost)
        pane:ClearAllPoints()
        pane:SetPoint("TOPLEFT", strip.PaneHost, "TOPLEFT", 0, 0)
        pane:SetPoint("BOTTOMRIGHT", strip.PaneHost, "BOTTOMRIGHT", 0, 0)
        panes[spec.id] = pane
        return pane
    end

    function strip:SelectTab(id)
        local matchedSpec
        for _, spec in ipairs(specs) do
            if spec.id == id then
                matchedSpec = spec
                break
            end
        end
        if not matchedSpec then
            return false
        end

        if matchedSpec.onClick then
            matchedSpec.onClick()
            ApplyStyle(ns.Themes.Current())
            return true
        end

        activeId = id
        EnsurePaneBuilt(matchedSpec)
        ShowPane(id)
        if collapsed then
            strip:SetCollapsed(false)
            return true
        end
        PositionActiveMask()
        ApplyStyle(ns.Themes.Current())
        return true
    end

    -- Hides or shows the panes. `quiet` leaves OnCollapsedChanged uncalled.
    function strip:SetCollapsed(value, quiet)
        value = value and true or false
        if value == collapsed then
            return
        end
        collapsed = value
        strip.PaneHost:SetShown(not collapsed)
        PositionActiveMask()
        ApplyStyle(ns.Themes.Current())
        if not quiet and strip.OnCollapsedChanged then
            strip.OnCollapsedChanged(collapsed)
        end
    end

    function strip:IsCollapsed()
        return collapsed
    end

    -- A click on a tab: the tab of the pane on show collapses the panes,
    -- anything else selects.
    function strip:ClickTab(id)
        if id == activeId and not collapsed then
            strip:SetCollapsed(true)
            return true
        end
        return strip:SelectTab(id)
    end

    function strip:Refresh()
        ApplyStyle(ns.Themes.Current())
    end

    function strip:GetActiveTab()
        return activeId
    end

    -- Theme wiring via the exported Widgets.lua helper (see that file's
    -- own comment on why it is exported) -- handles the "already visible
    -- at attach time" bootstrap this strip needs, since Player.lua builds
    -- it once inside EnsureBuilt while the whole player window is still
    -- hidden.
    ns.Widgets.AttachThemeAutoRestyle(strip, ApplyStyle)
    -- The row's width is known only once it is laid out, and changes with the
    -- theme's border: fit the tabs again whenever it does.
    strip.TabRow:SetScript("OnSizeChanged", function()
        ApplyStyle(ns.Themes.Current())
    end)

    if specs[1] then
        strip:SelectTab(specs[1].id)
    end

    return strip
end
