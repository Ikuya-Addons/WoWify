-- Minimap.lua -- the addon-compartment entry and an optional draggable
-- minimap button. Both guarded so a client that lacks either degrades
-- silently (CLAUDE.md: "guard every Blizzard frame global").
--
-- Addon compartment: VERIFIED by docs/research/2026-11-22-forever-ui-api.md
-- section E, plus an independent re-read of the same source this task
-- (Interface/AddOns/Blizzard_Minimap/Mainline/AddonCompartment.lua:102-141,
-- same Forever pin eac30af597e5aaa43a60f6675ef5fdcea100375f /
-- 1.60.1.70790 the facts sheet itself uses there) to pin down the exact
-- callback signatures, which the facts sheet names but does not spell
-- out argument-by-argument:
--   addonData.func = function(data, menuInputData, menu)
--       CallAddonGlobalFunc(addonCompartmentFunc, name, menuInputData.buttonName)
--   end
--   -- i.e. the click global is called as (addonName, buttonName).
--   addonData.funcOnEnter = function(btn) CallAddonGlobalFunc(onEnterGlobal, name, btn) end
--   addonData.funcOnLeave = function(btn) CallAddonGlobalFunc(onLeaveGlobal, name, btn) end
--   -- i.e. the OnEnter/OnLeave globals are each called as (addonName, buttonFrame).
-- These three globals are defined below exactly as the facts sheet's own
-- note requires -- "a real global, not a dotted ns.Foo path", because
-- AddonCompartment looks them up as `_G[addonCompartmentFunc]`. There is
-- nothing to guard on THIS side for the compartment mechanism itself:
-- this file only ever DEFINES these globals, it never calls into
-- Blizzard's compartment code directly, so a client that has no
-- compartment system at all simply never calls them -- always safe
-- either way.
--
-- KNOWN GAP, flagged in task-6-report.md: the compartment entry and icon
-- only actually appear once the controller adds
-- `## AddonCompartmentFunc: WoWify_OnAddonCompartmentClick` (and
-- optionally the OnEnter/OnLeave directive names below) to both TOCs --
-- this task may not edit either TOC (controller-owned). `## IconTexture`
-- is already present in both and is reused automatically; no change
-- needed there.
--
-- Minimap button: the facts sheet explicitly leaves
-- Shared/MinimapButtonTemplate.lua's mixin/method contract UNVERIFIED
-- beyond "the file loads on Forever" and recommends, as the safe
-- fallback, "a plain CreateFrame('Button', nil, Minimap) positioned with
-- GetMinimapShape()/trig math" -- taken here rather than guessing the
-- template's contract. GetMinimapShape()'s own square/round shape table
-- and the angle-to-edge-point maths below are the same long-standing
-- algorithm essentially every minimap-button addon has used for a
-- decade-plus; not re-verified against Forever's generated docs this
-- session (it predates the C_* namespace entirely, so check_api.py has
-- nothing to check), flagged rather than silently assumed.

local _, ns = ...

local Minimap_ = {}
ns.Minimap = Minimap_

-- ============================================================================
-- Addon compartment (primary, verified mechanism).
-- ============================================================================

-- function(addonName, buttonName) -- buttonName is "LeftButton"/"RightButton"
-- (the compartment row is registered for "AnyUp" clicks on Blizzard's
-- side; see this file's header comment).
function WoWify_OnAddonCompartmentClick(_addonName, buttonName)
    if buttonName == "RightButton" then
        if ns.QuickMenu then
            ns.QuickMenu.Toggle(WoWifyEventFrame or UIParent)
        end
    else
        ns.Player.Toggle()
    end
end

function WoWify_OnAddonCompartmentOnEnter(_addonName, buttonFrame)
    if GameTooltip and buttonFrame then
        GameTooltip:SetOwner(buttonFrame, "ANCHOR_LEFT")
        GameTooltip:SetText(ns.L.WOWIFY_MINIMAP_TOOLTIP_TITLE, 1, 1, 1)
        GameTooltip:AddLine(ns.L.WOWIFY_MINIMAP_TOOLTIP_HINT, nil, nil, nil, true)
        GameTooltip:Show()
    end
end

function WoWify_OnAddonCompartmentOnLeave(_addonName, _buttonFrame)
    if GameTooltip then
        GameTooltip:Hide()
    end
end

-- ============================================================================
-- Optional minimap button (secondary, best-effort fallback -- see header
-- comment). Angle persisted account-wide in ns.db.minimapButtonAngle;
-- degrees, 0 = due east, increasing counter-clockwise (standard atan2
-- convention), matching the positioning maths below.
-- ============================================================================

local MINIMAP_BUTTON_SIZE = 31
local DEFAULT_ANGLE_DEGREES = 225 -- bottom-left of the minimap, out of the way of the clock/tracking menu.

local button

-- GetMinimapShape() (confirmed live in the UIForever simulator this task:
-- returns "ROUND" for a stock, unskinned Minimap) distinguishes round
-- from square-cornered shapes on real clients; a square shape can hug a
-- larger radius on each axis independently than a round one can. Not
-- implemented here -- every shape this file has actually observed is
-- ROUND, and guessing the square-specific maths without a client that
-- reports one to check against would be exactly the kind of unverified
-- guess CLAUDE.md rules out. The smaller half-extent below is correct
-- for ROUND and merely conservative (hugs slightly closer to centre
-- than it could) for any other shape -- never wrong, never off-minimap.
local function GetMinimapRadius()
    local width = Minimap:GetWidth() or 140
    local height = Minimap:GetHeight() or 140
    return math.min(width, height) / 2
end

local function PositionButton()
    if not button then
        return
    end

    local angle = math.rad((ns.db and ns.db.minimapButtonAngle) or DEFAULT_ANGLE_DEGREES)
    local radius = GetMinimapRadius()
    local x = radius * math.cos(angle)
    local y = radius * math.sin(angle)

    button:ClearAllPoints()
    button:SetPoint("CENTER", Minimap, "CENTER", x, y)
end

local function SaveAngleFromCursorPosition()
    local centerX, centerY = Minimap:GetCenter()
    local cursorX, cursorY = GetCursorPosition()
    local scale = Minimap:GetEffectiveScale()
    if not (centerX and centerY and cursorX and cursorY and scale and scale > 0) then
        return
    end

    cursorX = cursorX / scale
    cursorY = cursorY / scale

    local angle = math.deg(math.atan2(cursorY - centerY, cursorX - centerX))
    if ns.db then
        ns.db.minimapButtonAngle = angle
    end
    PositionButton()
end

local function CreateMinimapButton()
    if not Minimap then
        return
    end

    button = CreateFrame("Button", "WoWifyMinimapButton", Minimap)
    button:SetSize(MINIMAP_BUTTON_SIZE, MINIMAP_BUTTON_SIZE)
    button:SetFrameStrata("MEDIUM")
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    button:RegisterForDrag("LeftButton")

    -- Deliberately plain SetColorTexture primitives throughout, same
    -- "no Blizzard template to get wrong" reasoning as this file's
    -- header comment: a round minimap-button border atlas exists on
    -- retail but no source this task read confirmed one for Forever, so
    -- the border below is a plain 1px tinted edge (UI/Widgets.lua's own
    -- CreateIconButton uses the identical flat-border technique for its
    -- own "no verified atlas" case) rather than a guessed asset path.
    button.Bg = button:CreateTexture(nil, "BACKGROUND")
    button.Bg:SetAllPoints(button)
    button.Bg:SetColorTexture(0, 0, 0, 0.6)

    button.Icon = button:CreateTexture(nil, "ARTWORK")
    button.Icon:SetPoint("CENTER")
    button.Icon:SetSize(MINIMAP_BUTTON_SIZE - 10, MINIMAP_BUTTON_SIZE - 10)
    button.Icon:SetTexture("Interface\\AddOns\\WoWify\\media\\icon")

    -- Four thin edge textures, not one full-area overlay -- an overlay
    -- would wash the icon out instead of framing it.
    button.BorderTop = button:CreateTexture(nil, "OVERLAY")
    button.BorderTop:SetHeight(1)
    button.BorderTop:SetPoint("TOPLEFT", button, "TOPLEFT", 0, 0)
    button.BorderTop:SetPoint("TOPRIGHT", button, "TOPRIGHT", 0, 0)
    button.BorderBottom = button:CreateTexture(nil, "OVERLAY")
    button.BorderBottom:SetHeight(1)
    button.BorderBottom:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", 0, 0)
    button.BorderBottom:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", 0, 0)
    button.BorderLeft = button:CreateTexture(nil, "OVERLAY")
    button.BorderLeft:SetWidth(1)
    button.BorderLeft:SetPoint("TOPLEFT", button, "TOPLEFT", 0, 0)
    button.BorderLeft:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", 0, 0)
    button.BorderRight = button:CreateTexture(nil, "OVERLAY")
    button.BorderRight:SetWidth(1)
    button.BorderRight:SetPoint("TOPRIGHT", button, "TOPRIGHT", 0, 0)
    button.BorderRight:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", 0, 0)
    for _, edge in ipairs({ button.BorderTop, button.BorderBottom, button.BorderLeft, button.BorderRight }) do
        edge:SetColorTexture(0.8, 0.8, 0.8, 0.8)
    end

    button:SetScript("OnClick", function(_self, buttonName)
        if buttonName == "RightButton" then
            if ns.QuickMenu then
                ns.QuickMenu.Toggle(button)
            end
        else
            ns.Player.Toggle()
        end
    end)

    button:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", SaveAngleFromCursorPosition)
    end)
    button:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
    end)

    button:SetScript("OnEnter", function(self)
        if GameTooltip then
            GameTooltip:SetOwner(self, "ANCHOR_LEFT")
            GameTooltip:SetText(ns.L.WOWIFY_MINIMAP_TOOLTIP_TITLE, 1, 1, 1)
            GameTooltip:AddLine(ns.L.WOWIFY_MINIMAP_TOOLTIP_HINT, nil, nil, nil, true)
            GameTooltip:Show()
        end
    end)
    button:SetScript("OnLeave", function()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)

    PositionButton()
end

-- ns.Minimap.Init() -- called once from Core.lua's ADDON_LOADED handler.
-- The addon-compartment globals above are always defined regardless (no
-- guard needed -- see header comment); only the optional minimap button
-- construction is gated on Minimap actually existing.
function Minimap_.Init()
    if Minimap and not button then
        CreateMinimapButton()
    end
end
