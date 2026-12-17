local _, ns = ...

-- UI/Window.lua -- the shell of the full player window: the frame, moving and
-- resizing, the saved place, the open and close transition, Escape and the
-- registration with the main addon. The contents (top bar, sidebar, pages, bottom
-- bar, panel) are other files' business: they fill the five regions Window.Regions()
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
local sizeW, sizeH -- the size the layout was last computed for
local state = "closed"
local layoutCallbacks, stateCallbacks = {}, {}
local buildCallbacks, themeCallbacks = {}, {}
local built = false -- the frame is complete (Build ran to its end)
local specialListed = false -- the name is in UISpecialFrames (once a session, whatever the frame)
local runToken = 0 -- changes with every Play and every Stop; a finish of another one is stale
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
    sizeW, sizeH = width, height
    layout = ns.Layout.Compute(width, height, ns.panel ~= nil and ns.panel:IsOpen())
    if not regions then return end
    regions.sidebar:SetWidth(layout.sidebar)
    -- The page ends at the panel when there is one, at the window's edge when not. The
    -- hidden panel region costs nothing: it is hidden and gets no layout callback.
    local shown = layout.panel > 0
    regions.page:ClearAllPoints()
    regions.page:SetPoint("TOPLEFT", regions.sidebar, "TOPRIGHT", 0, 0)
    if shown then
        regions.panel:SetWidth(layout.panel)
        regions.panel:Show()
        regions.page:SetPoint("BOTTOMRIGHT", regions.panel, "BOTTOMLEFT", -Window.GAP, 0)
    else
        regions.panel:Hide()
        regions.page:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -Window.GAP, ns.Layout.BOTTOM + Window.GAP)
    end
    local crossed = old == nil or old.sidebarCompact ~= layout.sidebarCompact or old.columns ~= layout.columns
        or old.panel ~= layout.panel or old.panelRoom ~= layout.panelRoom
    if crossed or always then
        for _, region in pairs(regions) do
            if region ~= regions.panel or shown then region:Relayout(layout) end
        end
        for _, fn in ipairs(layoutCallbacks) do
            fn(layout)
        end
    end
end

local function SetResizeLimits(screenW, screenH)
    if frame.SetResizeBounds then
        -- A screen smaller than the minimum (an extreme UI scale) leaves the minimum as the maximum.
        local maxW = screenW and math.max(ns.Layout.MIN_WIDTH, screenW) or nil
        local maxH = screenH and math.max(ns.Layout.MIN_HEIGHT, screenH) or nil
        frame:SetResizeBounds(ns.Layout.MIN_WIDTH, ns.Layout.MIN_HEIGHT, maxW, maxH)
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
    -- While an animation runs the rectangle is scaled; the next drag or resize saves it.
    if state == "opening" or state == "closing" then return end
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
    return layout or ns.Layout.Compute(
        ns.Layout.DEFAULT_WIDTH, ns.Layout.DEFAULT_HEIGHT, ns.panel ~= nil and ns.panel:IsOpen())
end

-- fn(layout) runs when a breakpoint is crossed or a resize ended. Registered after the
-- frame exists, it is also called once at once with the current layout.
function Window.OnLayout(fn)
    layoutCallbacks[#layoutCallbacks + 1] = fn
    if built and layout then fn(layout) end
end

-- fn(changed, snapshot) paints from the state. `changed` is the set of State keys that
-- changed; `changed == nil` means "repaint everything" (every show, every navigation
-- through Window.Go/Back/Forward). Never called while the window is hidden.
function Window.OnState(fn)
    stateCallbacks[#stateCallbacks + 1] = fn
end

-- fn(regions, layout) runs once per built frame, inside Build, after the five regions
-- exist and before the frame is first shown, in registration order. regions =
-- { top, sidebar, page, bottom, panel }. A builder registered after the frame exists runs at
-- once. An error in a builder fails the build (the next Open builds again).
function Window.OnBuild(fn)
    buildCallbacks[#buildCallbacks + 1] = fn
    if built then fn(regions, Window.GetLayout()) end
end

-- fn(theme) runs after the shell restyled itself: on every show and on a theme change
-- while shown. This is the one Themes subscription; modules do not subscribe themselves.
function Window.OnTheme(fn)
    themeCallbacks[#themeCallbacks + 1] = fn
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
    runToken = runToken + 1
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
    -- No smoothing: Progress() is linear in time and reverses a run from where it stands.
    local alpha = group:CreateAnimation("Alpha")
    local scale = group:CreateAnimation("Scale")
    local set = { group = group, alpha = alpha, scale = scale, token = 0 }
    -- Nothing but the state machine runs from here. A group we stopped ourselves (it
    -- reports `requested`), one no longer `running`, and a finish of an earlier Play
    -- (another token) are ignored.
    group:SetScript("OnFinished", function(self, requested)
        if requested or running ~= self or set.token ~= runToken then return end
        running = nil
        -- The Alpha animation's end state may not hold on a client without SetToFinalAlpha.
        if frame then ResetVisual() end
        Window.Event("finished")
    end)
    return set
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
    runToken = runToken + 1
    set.token = runToken
    -- The animation applies its start state on its first update; until then the frame
    -- must not be drawn at full alpha.
    frame:SetAlpha(progress)
    set.group:Play()
end

-- ============================================================================
-- State machine
-- ============================================================================

function Window.IsOpen()
    return state == "opening" or state == "open"
end

local Build

local EnsureFirstPage

-- Timing (Logic/Timing.lua): the record of an open starts before the build, under the kind
-- of page the window opens on.
local function TimeOpen()
    if ns.Timing and ns.Timing.IsOn() then
        local address = ns.pages and ns.pages:Current()
        ns.Timing.Begin("open", address and address.kind or "library")
    end
end

local function TimeBuilt()
    if ns.Timing and ns.Timing.IsOn() then ns.Timing.Mark("built") end
end

function Actions.playOpen()
    TimeOpen()
    Build()
    TimeBuilt()
    StopRunning()
    -- Faded out before it is shown, so no frame is drawn whole before the fade-in.
    if groups then frame:SetAlpha(0) end
    frame:Show()
    EnsureFirstPage()
    Api().Player.SetSuppressed(true, ns.Transition.SECONDS)
    PlayFrom("open", 0)
end

function Actions.snapOpen()
    TimeOpen()
    Build()
    TimeBuilt()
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
    if new == "open" and ns.Timing and ns.Timing.IsOn() then ns.Timing.Mark("shown") end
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
    -- Hidden with the whole UI: no fade could play, so it closes at once.
    if frame and frame:IsShown() and not frame:IsVisible() then instant = true end
    Request(instant and "hidden" or "close")
end

-- ============================================================================
-- Navigation: always through the shell, so every painter redraws afterwards
-- ============================================================================

-- A refused command. The main addon publishes no notice function, so the shell says
-- it in chat. The reason itself is an internal English word and is not shown.
local function SayRefusal()
    local text = ns.L.FULLPLAYER_REFUSED
    local chat = rawget(_G, "DEFAULT_CHAT_FRAME")
    if chat and chat.AddMessage then
        chat:AddMessage(text)
    else
        print(text)
    end
end

local opening = false -- the first page of an open is part of the open's record

-- Typing in the search box only fills its suggestion list: the main addon holds the
-- list's result set while the page still shows the one it had. Going anywhere but to a
-- query page puts that set back first (a query page's own steps promote or replace it).
local function LeavePreview(method, address)
    if method == "Open" and address and address.kind == "search" then return end
    local api = Api()
    if api.State.Get().suggest then api.Link.Search.Restore() end
end

-- Window.EndPreview() -> whether a typing session was ended: the page on show is put
-- back (a search page, an artist's page or an opened list is entered again), for a click
-- inside the page, the box losing focus or the window hiding.
function Window.EndPreview()
    local api = Api()
    if not api.State.Get().suggest then return false end
    if not api.Link.Search.Restore() then return false end
    if ns.pages then ns.pages:Reenter() end
    if frame and frame:IsShown() then
        Window.Changed(nil, api.State.Get())
    end
    return true
end

local function Navigate(method, address, ...)
    if not opening and ns.Timing and ns.Timing.IsOn() then
        ns.Timing.Begin("page", address and address.kind or nil)
    end
    LeavePreview(method, address)
    local pages = ns.pages
    local ok, reason = pages[method](pages, address, ...)
    if frame and frame:IsShown() then
        Window.Changed(nil, Api().State.Get())
    end
    if not ok and reason ~= "empty query" then SayRefusal() end
    return ok, reason
end

-- -> ok, reason (the page controller's own return)
function Window.Go(address, opts) return Navigate("Open", address, opts) end
function Window.Back() return Navigate("Back") end
function Window.Forward() return Navigate("Forward") end

function EnsureFirstPage()
    if ns.nav:Current() == nil then
        opening = true
        local ok, err = pcall(Window.Go, { kind = "library" })
        opening = false
        if not ok then error(err, 0) end
    end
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
    for _, fn in ipairs(themeCallbacks) do
        fn(theme)
    end
end

local function PaintState(changed, snapshot)
    ns.pages:Advance()
    ns.pages:Remember()
    Window.Changed(changed, snapshot)
end

-- This runs inside the main addon's state change: an error here must not stop the link
-- or the small player. The first one goes to the client's error handler, once.
local stateErrorSaid = false
local function OnState(changed, snapshot)
    local ok, err = pcall(PaintState, changed, snapshot)
    if ok or stateErrorSaid then return end
    stateErrorSaid = true
    local get = _G.geterrorhandler -- UNVERIFIED: on this client; absent means no report
    local handler = get and get()
    if handler then pcall(handler, err) end
end

local function ShowsLibrary() return true end

-- The link asks for the queue and the lyrics only while they are on screen.
local VIEW = {
    IsVisible = ShowsLibrary,
    ShowsLibrary = ShowsLibrary,
    ShowsSearch = function() return ns.pages:ShowsSearch() end,
    ShowsQueue = function() return ns.Panel.ShowsQueue(ns.panel, Window.GetLayout()) end,
    ShowsLyrics = function() return ns.Panel.ShowsLyrics(ns.panel, Window.GetLayout()) end,
    -- A change no State key announces (the Listen Along role, a setting): repaint everything.
    Refresh = function() Window.Changed(nil, Api().State.Get()) end,
}

local function RefreshHairlines()
    local widgets = Api().Widgets
    if widgets.RefreshHairlines then widgets.RefreshHairlines() end
    if ns.Skin and ns.Skin.RefreshRims then ns.Skin.RefreshRims() end
end

local function OnEvent(_, event)
    if event == "DISPLAY_SIZE_CHANGED" or event == "UI_SCALE_CHANGED" then
        -- Always: a changed size must re-zone the bars even when no breakpoint is crossed.
        RestorePlace(true)
        RefreshHairlines()
    end
end

local function OnShowed()
    -- A second show with no hide between (a parent's show and hide) would leak a subscription.
    if unsubscribeState then return end
    local api = Api()
    RestorePlace(false)
    -- A UI scale changed while hidden leaves the border at the old thickness.
    RefreshHairlines()
    api.Link.Library.SetSplit(true)
    unregisterView = api.Views.Register("fullplayer", VIEW)
    unsubscribeState = api.State.Subscribe("*", OnState)
    pcall(frame.RegisterEvent, frame, "DISPLAY_SIZE_CHANGED")
    pcall(frame.RegisterEvent, frame, "UI_SCALE_CHANGED")
    -- A page waiting on the library takes its next step with what arrived while hidden,
    -- and the first frame the player sees is current.
    ns.pages:Advance()
    Window.Changed(nil, api.State.Get())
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
    if ns.Timing and ns.Timing.IsOn() then ns.Timing.End() end
    -- Hidden only because a parent is (Alt+Z, a cinematic): the frame's own shown flag is
    -- still set (IsShown, not IsVisible), so the window stays open and the small player
    -- stays away. OnShowed takes the subscriptions again when the parent shows.
    if frame:IsShown() then
        -- An animation stopped half way would never finish: settle it at its end.
        if state == "opening" or state == "closing" then Window.Event("finished") end
        return
    end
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
    local top, sidebar, page, bottom, panel =
        CreateRegion(frame), CreateRegion(frame), CreateRegion(frame), CreateRegion(frame), CreateRegion(frame)
    top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    top:SetHeight(ns.Layout.TOP)
    bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
    bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    bottom:SetHeight(ns.Layout.BOTTOM)
    -- The two cards keep a margin to the window's edge, so the rim round each is seen.
    sidebar:SetPoint("TOPLEFT", frame, "TOPLEFT", Window.GAP, -(ns.Layout.TOP + Window.GAP))
    sidebar:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", Window.GAP, ns.Layout.BOTTOM + Window.GAP)
    -- The panel's width and the page's right edge are set by Relayout.
    panel:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -Window.GAP, -(ns.Layout.TOP + Window.GAP))
    panel:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -Window.GAP, ns.Layout.BOTTOM + Window.GAP)
    panel:SetWidth(ns.Layout.PANEL)
    page:SetPoint("TOPLEFT", sidebar, "TOPRIGHT", 0, 0)
    page:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -Window.GAP, ns.Layout.BOTTOM + Window.GAP)
    regions = { top = top, sidebar = sidebar, page = page, bottom = bottom, panel = panel }
end

local function EndSizing()
    frame:StopMovingOrSizing()
    SavePlace()
    RestorePlace(true)
end

local function BuildFrame()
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

    if not specialListed and type(UISpecialFrames) == "table" then
        specialListed = true
        local listed = false
        for _, name in ipairs(UISpecialFrames) do
            if name == FRAME_NAME then listed = true end
        end
        if not listed then table.insert(UISpecialFrames, FRAME_NAME) end
    end

    RestorePlace(false)
    -- Content builders; the list may grow while it runs.
    local i = 1
    while buildCallbacks[i] do
        buildCallbacks[i](regions, layout)
        i = i + 1
    end
    api.Widgets.StackWindow(frame)
    built = true
end

-- Builds the frame once, on first use, all or nothing: a failure hides and orphans what
-- was made and forgets it, so the next Open builds again from nothing (the new frame
-- takes the global name over).
function Build()
    if frame then return end
    local ok, err = pcall(BuildFrame)
    if ok then return end
    if frame then
        pcall(frame.Hide, frame)
        if frame.SetParent then pcall(frame.SetParent, frame, nil) end
    end
    frame, regions, groups, background, edges, grip, gripTexture, dragRegion, layout =
        nil, nil, nil, nil, nil, nil, nil, nil, nil
    built = false
    running = nil
    rawset(_G, FRAME_NAME, nil)
    error(err, 0)
end

-- The five empty regions the other files fill: top bar, sidebar, page, bottom bar, panel.
function Window.Regions()
    Build()
    return regions.top, regions.sidebar, regions.page, regions.bottom, regions.panel
end

-- A press on one of the panel's buttons: opens, switches or closes the panel, lays the
-- window out again, repaints, and has the link look for the queue or lyrics now.
-- Returns whether anything changed.
function Window.PressPanel(view)
    local wasOpen = ns.panel:IsOpen()
    if not ns.panel:Press(view) then return false end
    if frame and sizeW and sizeH then
        -- Only opening or closing changes the layout; a switch of view needs the repaint alone.
        Relayout(sizeW, sizeH, ns.panel:IsOpen() ~= wasOpen)
        if frame:IsShown() then
            Window.Changed(nil, Api().State.Get())
            local link = Api().Link
            if link and link.Session and link.Session.Poke then link.Session.Poke() end
        end
    end
    return true
end

-- Registers with the main addon's bridge and makes the logic objects. No frame yet.
function Window.Init()
    ns.nav = ns.Nav.New(50)
    ns.cache = ns.PageCache.New(12, 4000)
    ns.pages = ns.Pages.New(ns.api, ns.nav, ns.cache)
    ns.panel = ns.Panel.New(ns.db)
    ns.api.FullPlayer.Register({
        Open = Window.Open,
        Close = Window.Close,
        IsOpen = Window.IsOpen,
    })
end
