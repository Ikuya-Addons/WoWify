local _, ns = ...

-- UI/Window.lua -- the shell of the full player window: the frame, moving and
-- resizing, the saved place, the open and close transition, Escape and the
-- registration with the main addon. The contents (top bar, sidebar, pages, bottom
-- bar) are other files' business: they fill the four regions Window.Regions()
-- returns and register painters with Window.OnLayout / Window.OnState. The shell
-- paints nothing of its own beyond the background, the border and the grip.
--
-- Controller operation is a recorded exclusion for this window (the project
-- owner's standing decision): no gamepad handling here and no PAD* bindings.
--
-- Nothing runs while the window is hidden: the state and theme subscriptions, the
-- view, the split mode and the display events exist from OnShow to OnHide.
--
-- Widget calls and what was checked against the Forever client documentation
-- (generated, not run in game): CreateAnimationGroup, Alpha SetFromAlpha/SetToAlpha,
-- Scale SetScaleFrom/SetScaleTo/SetOrigin(point, x, y), SetDuration, SetSmoothing,
-- Play(), Stop(), SetResizable, SetResizeBounds(minW, minH, maxW, maxH),
-- SetClampedToScreen, SetFrameStrata, StartMoving, StartSizing, StopMovingOrSizing.
-- The documentation's Play takes no argument and there is no Reverse, so a reversal is a
-- second group started from the visual state the first one had reached.

local Window = { GAP = 8, GRIP = 16 }
ns.Window = Window

local FRAME_NAME = "WoWifyFullPlayerFrame"
local SCALE_FROM = 0.92 -- the scale a closed window is drawn at, at the start of opening
local MIN_RUN = 0.01 -- shortest animation the client is asked for
-- Stock corner grab handle of the chat window. UNVERIFIED: the file in this client.
local GRIP_TEXTURE = "Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up"

local frame, dragRegion, grip, background, edges, gripTexture
local regions
local layout
local state = "closed"
local layoutCallbacks, stateCallbacks = {}, {}
local unsubscribeState, unregisterView
local groups -- { open = {group, alpha, scale}, close = {...} }
local running, runFrom, runTo, runStart, runSeconds

local Actions = {}

local function Num(value, fallback)
    if type(value) == "number" then return value end
    return fallback
end

local function ScreenSize()
    return Num(UIParent:GetWidth(), nil), Num(UIParent:GetHeight(), nil)
end

local function Api() return ns.api end

-- ============================================================================
-- Layout
-- ============================================================================

-- Applies the layout of a window of this size. Callbacks run when a breakpoint was
-- crossed, or `always` (a resize that ended).
local function Relayout(width, height, always)
    local old = layout
    layout = ns.Layout.Compute(width, height)
    if not regions then return end
    regions.sidebar:SetWidth(layout.sidebar)
    local crossed = old == nil or old.sidebarCompact ~= layout.sidebarCompact or old.columns ~= layout.columns
    if crossed or always then
        for _, region in pairs(regions) do
            region:Relayout(layout)
        end
        for _, fn in ipairs(layoutCallbacks) do
            fn(layout)
        end
    end
end

local function SetResizeLimits(screenW, screenH)
    if frame.SetResizeBounds then
        frame:SetResizeBounds(ns.Layout.MIN_WIDTH, ns.Layout.MIN_HEIGHT, screenW, screenH)
    end
end

-- Puts the window where it was saved (or in the middle), at a saved size kept
-- inside the limits and the screen.
local function RestorePlace(always)
    local db = ns.db or {}
    local screenW, screenH = ScreenSize()
    local width, height = ns.Layout.Clamp(
        Num(db.width, ns.Layout.DEFAULT_WIDTH), Num(db.height, ns.Layout.DEFAULT_HEIGHT), screenW, screenH)
    local x, y = Num(db.x, 0), Num(db.y, 0)
    if screenW and screenH then
        local limitX, limitY = math.max(0, (screenW - width) / 2), math.max(0, (screenH - height) / 2)
        x = math.max(-limitX, math.min(limitX, x))
        y = math.max(-limitY, math.min(limitY, y))
    end
    SetResizeLimits(screenW, screenH)
    frame:SetSize(width, height)
    -- The client's own clamping re-anchors a frame it moves; ours must stay CENTER.
    frame:SetClampedToScreen(false)
    frame:ClearAllPoints()
    frame:SetPoint("CENTER", UIParent, "CENTER", x, y)
    frame:SetClampedToScreen(true)
    Relayout(width, height, always)
end

-- Saves size and place from the frame's rectangle, never from GetPoint: after a
-- drag the client may have changed the anchor.
local function SavePlace()
    local db = ns.db
    local left, bottom, right, top = frame:GetLeft(), frame:GetBottom(), frame:GetRight(), frame:GetTop()
    local screenW, screenH = ScreenSize()
    if not (db and Num(left) and Num(bottom) and Num(right) and Num(top) and screenW and screenH) then
        return
    end
    db.width, db.height = right - left, top - bottom
    db.x, db.y = (left + right) / 2 - screenW / 2, (bottom + top) / 2 - screenH / 2
end

-- Sets a size from inside (a later task, a test): kept inside the limits, saved, laid out.
function Window.SetSize(width, height)
    if not frame then return end
    local screenW, screenH = ScreenSize()
    width, height = ns.Layout.Clamp(width, height, screenW, screenH)
    if ns.db then ns.db.width, ns.db.height = width, height end
    RestorePlace(false)
end

function Window.GetLayout()
    return layout or ns.Layout.Compute(ns.Layout.DEFAULT_WIDTH, ns.Layout.DEFAULT_HEIGHT)
end

function Window.OnLayout(fn)
    layoutCallbacks[#layoutCallbacks + 1] = fn
end

function Window.OnState(fn)
    stateCallbacks[#stateCallbacks + 1] = fn
end

-- Runs the painters. Called by the one state subscription, never while hidden.
function Window.Changed(changed, snapshot)
    for _, fn in ipairs(stateCallbacks) do
        fn(changed, snapshot)
    end
end

-- ============================================================================
-- Animation
-- ============================================================================

local function ResetVisual()
    frame:SetAlpha(1)
    frame:SetScale(1)
end

-- Stops what runs and leaves the frame drawn whole. OnFinished of the stopped group
-- finds `running` cleared and does nothing.
local function StopRunning()
    local group = running
    running = nil
    if group then group:Stop() end
    if frame then ResetVisual() end
end

-- How far along the opening the picture is, 0 (closed) to 1 (open).
local function Progress()
    if not running then return 1 end
    local t = (GetTime() - runStart) / runSeconds
    if t > 1 then t = 1 elseif t < 0 then t = 0 end
    return runFrom + (runTo - runFrom) * t
end

-- The corner of the window nearest the small player's rectangle, as an anchor point.
local function OriginPoint()
    local left, bottom, width, height = Api().Player.GetRect()
    local screenW, screenH = ScreenSize()
    if not (Num(left) and Num(bottom) and Num(width) and Num(height) and screenW and screenH) then
        return "CENTER"
    end
    local db = ns.db or {}
    local windowX, windowY = screenW / 2 + Num(db.x, 0), screenH / 2 + Num(db.y, 0)
    local playerX, playerY = left + width / 2, bottom + height / 2
    return (playerY < windowY and "BOTTOM" or "TOP") .. (playerX < windowX and "LEFT" or "RIGHT")
end

local function MakeGroup()
    local group = frame:CreateAnimationGroup()
    -- UNVERIFIED: not in the generated Forever documentation; the wiki lists it.
    if group.SetToFinalAlpha then group:SetToFinalAlpha(true) end
    local alpha = group:CreateAnimation("Alpha")
    alpha:SetSmoothing("OUT")
    local scale = group:CreateAnimation("Scale")
    scale:SetSmoothing("OUT")
    -- Nothing but the state machine runs from here. A group we stopped ourselves is no
    -- longer `running` and is ignored.
    group:SetScript("OnFinished", function(self)
        if running ~= self then return end
        running = nil
        Window.Event("finished")
    end)
    return { group = group, alpha = alpha, scale = scale }
end

-- Plays the opening ("open") or the closing ("close") from where the picture is now.
local function PlayFrom(direction, progress)
    if not groups then
        -- No animation API: cut straight to the end.
        Window.Event("finished")
        return
    end
    local target = direction == "open" and 1 or 0
    local seconds = math.max(MIN_RUN, ns.Transition.SECONDS * math.abs(target - progress))
    local set = groups[direction]
    local scaleFrom = SCALE_FROM + (1 - SCALE_FROM) * progress
    local scaleTo = SCALE_FROM + (1 - SCALE_FROM) * target
    set.alpha:SetFromAlpha(progress)
    set.alpha:SetToAlpha(target)
    set.alpha:SetDuration(seconds)
    set.scale:SetScaleFrom(scaleFrom, scaleFrom)
    set.scale:SetScaleTo(scaleTo, scaleTo)
    set.scale:SetDuration(seconds)
    set.scale:SetOrigin(OriginPoint(), 0, 0)
    running, runFrom, runTo, runStart, runSeconds = set.group, progress, target, GetTime(), seconds
    set.group:Play()
end

-- ============================================================================
-- State machine
-- ============================================================================

function Window.IsOpen()
    return state == "opening" or state == "open"
end

local Build

local function EnsureFirstPage()
    if ns.nav:Current() == nil then
        ns.pages:Open({ kind = "library" })
    end
end

function Actions.playOpen()
    Build()
    StopRunning()
    frame:Show()
    EnsureFirstPage()
    Api().Player.SetSuppressed(true, ns.Transition.SECONDS)
    PlayFrom("open", 0)
end

function Actions.snapOpen()
    Build()
    StopRunning()
    frame:Show()
    EnsureFirstPage()
    Api().Player.SetSuppressed(true, 0)
end

function Actions.playClose()
    Api().Player.SetSuppressed(false, ns.Transition.SECONDS)
    PlayFrom("close", 1)
end

-- The state has already changed: `closing` means an opening is turned around.
function Actions.reverse()
    local progress = Progress()
    StopRunning()
    if state == "closing" then
        Api().Player.SetSuppressed(false, ns.Transition.SECONDS)
        PlayFrom("close", progress)
    else
        Api().Player.SetSuppressed(true, ns.Transition.SECONDS)
        PlayFrom("open", progress)
    end
end

function Actions.snapClosed()
    StopRunning()
    if frame and frame:IsShown() then frame:Hide() end
    Api().Player.SetSuppressed(false, ns.Transition.SECONDS)
end

-- Feeds one event to the state machine and runs the action it names.
function Window.Event(event)
    local wasOpen = Window.IsOpen()
    local new, action = ns.Transition.Next(state, event)
    state = new
    if action then Actions[action]() end
    local isOpen = Window.IsOpen()
    if isOpen ~= wasOpen then
        Api().FullPlayer.NoteOpen(isOpen)
    end
end

-- An error in a build or an action must not leave the state half way, or the window
-- could never be opened again and the small player would stay away.
local function Request(event)
    local ok, err = pcall(Window.Event, event)
    if ok then return end
    local wasOpen = Window.IsOpen()
    state = "closed"
    running = nil
    if frame then
        pcall(frame.Hide, frame)
        pcall(ResetVisual)
    end
    Api().Player.SetSuppressed(false, 0)
    if wasOpen then Api().FullPlayer.NoteOpen(false) end
    error(err, 0)
end

function Window.Open(instant)
    Request(instant and "instantOpen" or "open")
end

function Window.Close(instant)
    Request(instant and "hidden" or "close")
end

-- ============================================================================
-- Frame
-- ============================================================================

local function ApplyStyle(theme)
    local base, border = theme.baseBg, theme.panelBorder
    background:SetColorTexture(base.r, base.g, base.b, base.a)
    for _, edge in pairs(edges) do
        edge:SetColorTexture(border.r, border.g, border.b, border.a)
    end
    gripTexture:SetVertexColor(border.r, border.g, border.b, border.a)
end

local function OnState(changed, snapshot)
    ns.pages:Advance()
    ns.pages:Remember()
    Window.Changed(changed, snapshot)
end

local function ShowsLibrary() return true end

local VIEW = {
    IsVisible = ShowsLibrary,
    ShowsLibrary = ShowsLibrary,
    ShowsSearch = function() return ns.pages:ShowsSearch() end,
}

local function OnEvent(_, event)
    if event == "DISPLAY_SIZE_CHANGED" or event == "UI_SCALE_CHANGED" then
        RestorePlace(false)
        local widgets = Api().Widgets
        if widgets.RefreshHairlines then widgets.RefreshHairlines() end
    end
end

local function OnShowed()
    local api = Api()
    RestorePlace(false)
    api.Link.Library.SetSplit(true)
    unregisterView = api.Views.Register("fullplayer", VIEW)
    unsubscribeState = api.State.Subscribe("*", OnState)
    pcall(frame.RegisterEvent, frame, "DISPLAY_SIZE_CHANGED")
    pcall(frame.RegisterEvent, frame, "UI_SCALE_CHANGED")
end

local function OnHidden()
    local api = Api()
    if unsubscribeState then unsubscribeState(); unsubscribeState = nil end
    if unregisterView then unregisterView(); unregisterView = nil end
    api.Link.Library.SetSplit(false)
    pcall(frame.UnregisterEvent, frame, "DISPLAY_SIZE_CHANGED")
    pcall(frame.UnregisterEvent, frame, "UI_SCALE_CHANGED")
    frame:StopMovingOrSizing()
    StopRunning()
    -- Hidden by the game (Escape) or by anything else: the state machine learns of it.
    if state ~= "closed" then Window.Event("hidden") end
end

local function CreateEdge(point1, point2, axis)
    local edge = frame:CreateTexture(nil, "BORDER")
    edge:SetPoint(point1, frame, point1, 0, 0)
    edge:SetPoint(point2, frame, point2, 0, 0)
    Api().Widgets.SetHairline(edge, axis, 1)
    return edge
end

local function CreateRegion(parent)
    local region = CreateFrame("Frame", nil, parent)
    region.Relayout = function() end
    return region
end

local function CreateRegions()
    local top, sidebar, page, bottom =
        CreateRegion(frame), CreateRegion(frame), CreateRegion(frame), CreateRegion(frame)
    top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    top:SetHeight(ns.Layout.TOP)
    bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
    bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    bottom:SetHeight(ns.Layout.BOTTOM)
    sidebar:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -(ns.Layout.TOP + Window.GAP))
    sidebar:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, ns.Layout.BOTTOM + Window.GAP)
    page:SetPoint("TOPLEFT", sidebar, "TOPRIGHT", 0, 0)
    page:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, ns.Layout.BOTTOM + Window.GAP)
    regions = { top = top, sidebar = sidebar, page = page, bottom = bottom }
end

local function EndSizing()
    frame:StopMovingOrSizing()
    SavePlace()
    RestorePlace(true)
end

-- Builds the frame once, on first use.
function Build()
    if frame then return end
    local api = Api()
    frame = CreateFrame("Frame", FRAME_NAME, UIParent)
    frame:Hide()
    frame:SetFrameStrata("HIGH")
    frame:SetMovable(true)
    frame:SetResizable(true)
    frame:SetClampedToScreen(true)
    frame:EnableMouse(true)

    background = frame:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints(frame)
    edges = {
        top = CreateEdge("TOPLEFT", "TOPRIGHT", "h"),
        bottom = CreateEdge("BOTTOMLEFT", "BOTTOMRIGHT", "h"),
        left = CreateEdge("TOPLEFT", "BOTTOMLEFT", "w"),
        right = CreateEdge("TOPRIGHT", "BOTTOMRIGHT", "w"),
    }

    -- The drag region is made before the regions, so the top bar's buttons sit above it.
    dragRegion = CreateFrame("Frame", nil, frame)
    dragRegion:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    dragRegion:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    dragRegion:SetHeight(ns.Layout.TOP)
    dragRegion:EnableMouse(true)
    dragRegion:RegisterForDrag("LeftButton")
    dragRegion:SetScript("OnDragStart", function() frame:StartMoving() end)
    dragRegion:SetScript("OnDragStop", function()
        frame:StopMovingOrSizing()
        SavePlace()
        RestorePlace(false)
    end)

    CreateRegions()

    grip = CreateFrame("Frame", nil, frame)
    grip:SetSize(Window.GRIP, Window.GRIP)
    grip:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    grip:SetFrameLevel(Num(frame:GetFrameLevel(), 0) + 50)
    grip:EnableMouse(true)
    gripTexture = grip:CreateTexture(nil, "OVERLAY")
    gripTexture:SetAllPoints(grip)
    gripTexture:SetTexture(GRIP_TEXTURE)
    grip:SetScript("OnMouseDown", function(_, button)
        if button == "LeftButton" then frame:StartSizing("BOTTOMRIGHT") end
    end)
    grip:SetScript("OnMouseUp", function(_, button)
        if button == "LeftButton" then EndSizing() end
    end)

    if frame.CreateAnimationGroup then
        groups = { open = MakeGroup(), close = MakeGroup() }
    end

    frame:SetScript("OnEvent", OnEvent)
    api.Widgets.AttachThemeAutoRestyle(frame, ApplyStyle, OnShowed, OnHidden)

    if type(UISpecialFrames) == "table" then
        local listed = false
        for _, name in ipairs(UISpecialFrames) do
            if name == FRAME_NAME then listed = true end
        end
        if not listed then table.insert(UISpecialFrames, FRAME_NAME) end
    end

    RestorePlace(false)
    api.Widgets.StackWindow(frame)
end

-- The four empty regions the other files fill: top bar, sidebar, page, bottom bar.
function Window.Regions()
    Build()
    return regions.top, regions.sidebar, regions.page, regions.bottom
end

-- Registers with the main addon's bridge and makes the logic objects. No frame yet.
function Window.Init()
    ns.nav = ns.Nav.New(50)
    ns.cache = ns.PageCache.New(12, 4000)
    ns.pages = ns.Pages.New(ns.api, ns.nav, ns.cache)
    ns.api.FullPlayer.Register({
        Open = Window.Open,
        Close = Window.Close,
        IsOpen = Window.IsOpen,
    })
end
