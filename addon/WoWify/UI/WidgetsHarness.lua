-- UI/WidgetsHarness.lua -- throwaway demo frame showing one of each
-- UI/Widgets.lua primitive, built only to drive Task 3's UIForever
-- simulator check (and available to any later task that wants to eyeball
-- widget primitives again before Player.lua exists). Never registered in
-- either WoWify.toc or WoWify_Camelot.toc -- the controller that owns those
-- files does not add it -- and even if it were loaded by accident, it does
-- nothing on its own: every frame below is built lazily, the first time
-- `/wowifywidgets` is typed, never at file load.
--
-- Physically inside addon/WoWify/UI/ rather than spike/ (CLAUDE.md's usual
-- home for throwaway experiments) because it needs this addon's own live
-- ns.Widgets/ns.Themes/ns.L -- spike/WoWifySpike is a wholly separate addon
-- with its own namespace and could not reach them. Not part of
-- ns.Widgets' documented interface and never imported by any production
-- file.
--
-- Usage once loaded (see the task report for how it was loaded into
-- UIForever without touching either committed TOC):
--   /wowifywidgets                 -- toggle the demo panel
--   /wowifywidgets azeroth|parchment|minimal   -- show it and switch theme

local _, ns = ...

local harness

local function AddRow(parent, previous, gapY)
    local row = CreateFrame("Frame", nil, parent)
    row:SetHeight(1)
    if previous then
        row:SetPoint("TOPLEFT", previous, "BOTTOMLEFT", 0, -(gapY or 10))
        row:SetPoint("TOPRIGHT", previous, "BOTTOMRIGHT", 0, -(gapY or 10))
    else
        row:SetPoint("TOPLEFT", parent, "TOPLEFT", 12, -12)
        row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -12, -12)
    end
    return row
end

local function BuildHarness()
    if harness then
        return harness
    end

    local panel = ns.Widgets.CreatePanel(UIParent, { width = 340, height = 460 })
    panel:SetPoint("CENTER")
    panel:SetFrameStrata("DIALOG")

    -- 1. Header (also exercises the drag handle / close button).
    local header = ns.Widgets.CreateHeader(panel, "Now playing")

    -- 2. Art frame (placeholder -- design 4.0, there is no real art source yet)
    --    alongside one of each label role.
    local art = ns.Widgets.CreateArtFrame(panel, 64)
    art:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 12, -12)

    local titleLabel = ns.Widgets.CreateLabel(panel, "title")
    titleLabel:SetPoint("TOPLEFT", art, "TOPRIGHT", 10, 0)
    titleLabel:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -12, 0)
    titleLabel:SetHeight(16)
    -- Deliberately long + CJK-mixed, to exercise SetTextTruncated/tooltip
    -- (Review Focus 1) in the simulator, not just headlessly.
    titleLabel:SetTextTruncated(
        "Invincible (Wrath of the Lich King Soundtrack, Remastered) \230\151\165\230\152\143\229\165\189")

    local artistLabel = ns.Widgets.CreateLabel(panel, "body")
    artistLabel:SetPoint("TOPLEFT", titleLabel, "BOTTOMLEFT", 0, -4)
    artistLabel:SetPoint("TOPRIGHT", titleLabel, "BOTTOMRIGHT", 0, -4)
    artistLabel:SetHeight(14)
    artistLabel:SetText("Russell Brower, Jason Hayes")

    local albumLabel = ns.Widgets.CreateLabel(panel, "muted")
    albumLabel:SetPoint("TOPLEFT", artistLabel, "BOTTOMLEFT", 0, -3)
    albumLabel:SetPoint("TOPRIGHT", artistLabel, "BOTTOMRIGHT", 0, -3)
    albumLabel:SetHeight(12)
    albumLabel:SetText("Wrath of the Lich King Soundtrack")

    local smallLabel = ns.Widgets.CreateLabel(panel, "small")
    smallLabel:SetPoint("TOPLEFT", albumLabel, "BOTTOMLEFT", 0, -3)
    smallLabel:SetPoint("TOPRIGHT", albumLabel, "BOTTOMRIGHT", 0, -3)
    smallLabel:SetHeight(12)
    smallLabel:SetText("small role: 70%")

    -- 3. Status bars: determinate (43%, matching the accepted mockup) and indeterminate.
    local barRow = AddRow(panel, art, 14)

    local determinateBar = ns.Widgets.CreateStatusBar(barRow, { canSeek = true })
    determinateBar:SetPoint("TOPLEFT", barRow, "TOPLEFT", 0, 0)
    determinateBar:SetPoint("TOPRIGHT", barRow, "TOPRIGHT", 0, 0)
    determinateBar:SetValue(0.43)

    local determinateCaption = ns.Widgets.CreateLabel(panel, "small")
    determinateCaption:SetPoint("TOPLEFT", determinateBar, "BOTTOMLEFT", 0, -2)
    determinateCaption:SetPoint("TOPRIGHT", determinateBar, "BOTTOMRIGHT", 0, -2)
    determinateCaption:SetHeight(12)
    determinateCaption:SetText("determinate (43%)")

    local indeterminateBar = ns.Widgets.CreateStatusBar(panel, { canSeek = false, indeterminate = true })
    indeterminateBar:SetPoint("TOPLEFT", determinateCaption, "BOTTOMLEFT", 0, -10)
    indeterminateBar:SetPoint("TOPRIGHT", determinateCaption, "BOTTOMRIGHT", 0, -10)

    local indeterminateCaption = ns.Widgets.CreateLabel(panel, "small")
    indeterminateCaption:SetPoint("TOPLEFT", indeterminateBar, "BOTTOMLEFT", 0, -2)
    indeterminateCaption:SetPoint("TOPRIGHT", indeterminateBar, "BOTTOMRIGHT", 0, -2)
    indeterminateCaption:SetHeight(12)
    indeterminateCaption:SetText("indeterminate (unknown length)")

    -- 4. Divider.
    local divider = ns.Widgets.CreateDivider(panel)
    divider:SetPoint("TOPLEFT", indeterminateCaption, "BOTTOMLEFT", 0, -10)
    divider:SetPoint("TOPRIGHT", indeterminateCaption, "BOTTOMRIGHT", 0, -10)

    -- 5. Icon buttons: enabled, disabled-with-reason, and active (toggle-on).
    local buttonRow = AddRow(panel, divider, 12)

    local enabledButton = ns.Widgets.CreateIconButton(buttonRow, {
        size = 26,
        icon = { glyph = "P" },
        enabled = true,
        onClick = function() print("WoWify widgets harness: enabled button clicked") end,
    })
    enabledButton:SetPoint("TOPLEFT", buttonRow, "TOPLEFT", 0, 0)

    local disabledButton = ns.Widgets.CreateIconButton(buttonRow, {
        size = 26,
        icon = { glyph = "N" },
        enabled = false,
        disabledReason = "Next track -- not connected to a source yet.",
    })
    disabledButton:SetPoint("LEFT", enabledButton, "RIGHT", 10, 0)

    local activeButton = ns.Widgets.CreateIconButton(buttonRow, {
        size = 26,
        icon = { glyph = "R" },
        active = true,
    })
    activeButton:SetPoint("LEFT", disabledButton, "RIGHT", 10, 0)

    local dimButton = ns.Widgets.CreateIconButton(buttonRow, {
        size = 26,
        icon = { glyph = "S" },
        active = false,
    })
    dimButton:SetPoint("LEFT", activeButton, "RIGHT", 10, 0)

    local buttonCaption = ns.Widgets.CreateLabel(panel, "small")
    buttonCaption:SetPoint("TOPLEFT", buttonRow, "BOTTOMLEFT", 0, -6)
    buttonCaption:SetPoint("TOPRIGHT", buttonRow, "BOTTOMRIGHT", 0, -6)
    buttonCaption:SetHeight(28)
    buttonCaption.Text:SetWordWrap(true)
    buttonCaption:SetText("P enabled | N disabled (hover for reason) | R active/on | S inactive/dim")

    harness = panel
    return harness
end

local function ToggleOrApplyTheme(themeName)
    local panel = BuildHarness()

    if themeName and themeName ~= "" then
        local ok = ns.Themes.Apply(themeName)
        if not ok then
            print(("WoWify widgets harness: unknown theme '%s'"):format(themeName))
        end
        panel:Show()
        return
    end

    if panel:IsShown() then
        panel:Hide()
    else
        panel:Show()
    end
end

SLASH_WOWIFYWIDGETS1 = "/wowifywidgets"
SlashCmdList["WOWIFYWIDGETS"] = ToggleOrApplyTheme
