local _, ns = ...

-- UI/Companion.lua -- the small window that shows where to download the
-- companion program. An addon cannot open a web page, so the address sits in a
-- one-line box, selected, for the player to copy with Ctrl+C. The player's
-- "Get the companion" button (UI/Player.lua) and /wowify companion open it.
--
-- Everything here is ordinary, unprotected UI: no secure template, no
-- protected frame, so opening it in combat is safe.

local Companion = {}
ns.Companion = Companion

local FRAME_NAME = "WoWifyCompanionFrame" -- the game closes a window on Escape by its global name
local WINDOW_WIDTH = 380
local TEXT_HEIGHT = 48 -- room for three wrapped lines of the explanation
local BOX_HEIGHT = 22
local HINT_HEIGHT = 14
local BOX_PADDING = 6
local BORDER_THICKNESS = 1

-- Ctrl+C in the box: `key` is what OnKeyDown reports, `ctrlDown` the state of
-- IsControlKeyDown(). Pure.
function Companion.IsCopyKey(key, ctrlDown)
    return ctrlDown == true and type(key) == "string" and key:upper() == "C"
end

local window, box, hint, textLabel
local borderLines = {}

local function Url()
    return ns.Link.Presence.DOWNLOAD_URL
end

local function PaintColor(texture, color)
    texture:SetColorTexture(color.r, color.g, color.b, color.a)
end

local function SetFont(fontString, theme, size)
    ns.Themes.SetFont(fontString, theme, size, "")
end

-- The player cannot change the address for good: whatever they type or paste,
-- it goes back to the address, selected.
local function Reset()
    box:SetText(Url())
    box:HighlightText()
end

local function ShowHint(copied)
    hint:SetText(copied and ns.L.WOWIFY_COMPANION_COPIED or ns.L.WOWIFY_COMPANION_COPY_HINT)
end

local function Layout(theme)
    local inset = theme.panelInset
    local body = window.Body
    body:ClearAllPoints()
    body:SetPoint("TOPLEFT", window.Content, "TOPLEFT", 0, -(ns.Widgets.HeaderHeight(theme) + theme.spacing))
    body:SetPoint("TOPRIGHT", window.Content, "TOPRIGHT", 0, -(ns.Widgets.HeaderHeight(theme) + theme.spacing))
    body:SetHeight(TEXT_HEIGHT + BOX_HEIGHT + HINT_HEIGHT + 2 * theme.spacing)

    textLabel:ClearAllPoints()
    textLabel:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
    textLabel:SetPoint("TOPRIGHT", body, "TOPRIGHT", 0, 0)
    textLabel:SetHeight(TEXT_HEIGHT)
    box:ClearAllPoints()
    box:SetPoint("TOPLEFT", textLabel, "BOTTOMLEFT", 0, -theme.spacing)
    box:SetPoint("TOPRIGHT", textLabel, "BOTTOMRIGHT", 0, -theme.spacing)
    hint:ClearAllPoints()
    hint:SetPoint("TOPLEFT", box, "BOTTOMLEFT", 0, -theme.spacing)
    hint:SetPoint("TOPRIGHT", box, "BOTTOMRIGHT", 0, -theme.spacing)

    window:SetSize(WINDOW_WIDTH,
        2 * inset + ns.Widgets.HeaderHeight(theme) + 2 * theme.spacing
        + TEXT_HEIGHT + BOX_HEIGHT + HINT_HEIGHT + 2 * theme.spacing)

    SetFont(textLabel, theme, theme.fontSizeBody)
    textLabel:SetTextColor(theme.textBody.r, theme.textBody.g, theme.textBody.b, theme.textBody.a)
    SetFont(box, theme, theme.fontSizeBody)
    box:SetTextColor(theme.textBody.r, theme.textBody.g, theme.textBody.b, theme.textBody.a)
    SetFont(hint, theme, theme.fontSizeSmall)
    hint:SetTextColor(theme.textMuted.r, theme.textMuted.g, theme.textMuted.b, theme.textMuted.a)
    PaintColor(box.Bg, theme.barBg)
    for _, line in ipairs(borderLines) do
        PaintColor(line, theme.buttonBorder)
    end
end

local function MakeBoxBorder()
    local function Line(axis, point1, point2)
        local line = box:CreateTexture(nil, "BORDER")
        ns.Widgets.SetHairline(line, axis, BORDER_THICKNESS)
        line:SetPoint(point1, box, point1, 0, 0)
        line:SetPoint(point2, box, point2, 0, 0)
        borderLines[#borderLines + 1] = line
    end
    Line("h", "TOPLEFT", "TOPRIGHT")
    Line("h", "BOTTOMLEFT", "BOTTOMRIGHT")
    Line("w", "TOPLEFT", "BOTTOMLEFT")
    Line("w", "TOPRIGHT", "BOTTOMRIGHT")
end

local function Build()
    window = ns.Widgets.CreatePanel(UIParent, { width = WINDOW_WIDTH, height = 160 })
    window:Hide() -- build every child while it is not on screen
    window:SetFrameStrata("FULLSCREEN_DIALOG") -- above the player and its windows
    if window.SetFixedFrameStrata then window:SetFixedFrameStrata(true) end
    window:SetPoint("CENTER", UIParent, "CENTER", 0, 80)
    window:SetClampedToScreen(true)
    window:EnableMouse(true) -- clicks on the window must not fall through to the world
    ns.Widgets.StackWindow(window)
    ns.Widgets.CreateHeader(window, ns.L.WOWIFY_COMPANION_TITLE) -- drags the window; its close button hides it

    window.Body = CreateFrame("Frame", nil, window)
    textLabel = window.Body:CreateFontString(nil, "OVERLAY")
    textLabel:SetJustifyH("LEFT")
    textLabel:SetJustifyV("TOP")
    textLabel:SetWordWrap(true)
    -- A font goes on before any text: SetText on a font string with no font
    -- throws. Layout restyles all three whenever the theme applies.
    local theme = ns.Themes.Current()
    SetFont(textLabel, theme, theme.fontSizeBody)
    textLabel:SetText(ns.L.WOWIFY_COMPANION_TEXT)

    box = CreateFrame("EditBox", nil, window.Body)
    SetFont(box, theme, theme.fontSizeBody)
    box:SetHeight(BOX_HEIGHT)
    box:SetAutoFocus(false)
    box:SetTextInsets(BOX_PADDING, BOX_PADDING, 0, 0)
    box.Bg = box:CreateTexture(nil, "BACKGROUND")
    box.Bg:SetAllPoints(box)
    MakeBoxBorder()
    box:SetScript("OnTextChanged", function(_, userInput)
        if userInput then Reset() end
    end)
    box:SetScript("OnKeyDown", function(_, key)
        if Companion.IsCopyKey(key, IsControlKeyDown and IsControlKeyDown()) then ShowHint(true) end
    end)
    box:SetScript("OnEscapePressed", function() window:Hide() end)
    -- A click moves the caret and drops the selection, and Ctrl+C then copies
    -- nothing: select the whole address again.
    box:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
    box:SetScript("OnMouseUp", function(self) self:HighlightText() end)
    box:SetScript("OnEditFocusLost", function(self) self:HighlightText(0, 0) end)

    hint = window.Body:CreateFontString(nil, "OVERLAY")
    SetFont(hint, theme, theme.fontSizeSmall)
    hint:SetJustifyH("LEFT")

    ns.Widgets.AttachThemeAutoRestyle(window.Body, Layout)

    window:HookScript("OnShow", function()
        ShowHint(false)
        Reset()
        box:SetFocus()
        box:HighlightText()
    end)
    window:HookScript("OnHide", function() box:ClearFocus() end)

    -- Escape closes the window from anywhere, like the game's own windows.
    rawset(_G, FRAME_NAME, window)
    if type(UISpecialFrames) == "table" then
        local listed = false
        for _, name in ipairs(UISpecialFrames) do
            if name == FRAME_NAME then listed = true end
        end
        if not listed then table.insert(UISpecialFrames, FRAME_NAME) end
    end
end

function Companion.Show()
    if not window then
        -- A build that fails leaves nothing behind, so the next try builds again.
        local ok, err = pcall(Build)
        if not ok then
            window, box, hint, textLabel = nil, nil, nil, nil
            borderLines = {}
            error(err, 0)
        end
    end
    local player = ns.Player
    window:SetScale(player and player.GetScale and player.GetScale() or 1)
    window:Show()
end

function Companion.Hide()
    if window then window:Hide() end
end

function Companion.IsShown()
    return window ~= nil and window:IsShown()
end
