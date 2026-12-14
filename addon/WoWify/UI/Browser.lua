-- UI/Browser.lua -- the Playlists window: the library browser (sections,
-- an opened list and its songs) in a window of its own beside the expanded
-- player, large enough to read, instead of the small list inside the tab strip.
--
-- The window is a child of the player's panel, so it hides with it and follows
-- its scale, strata and movement without any code here. It is not draggable on
-- its own. It sits on the right of the player, and on the left when the right
-- side would run off the screen (Browser.Side, pure and tested). It is built
-- lazily on the first Show and is only ever opened from the expanded layout.
--
-- The list itself is ns.Panes.List; this file supplies what its rows show and
-- do. Rows are two lines: the name on top, a muted line underneath, and for a
-- song its length on the right. The pure part -- what each display row says --
-- is Browser.RowTexts (tests/browser_spec.lua).

local _, ns = ...

local Browser = {}
ns.Browser = Browser

-- Window and row sizes, in UI units (the player's own scale).
local WINDOW_WIDTH = 380
local WINDOW_HEIGHT = 460
local ROW_HEIGHT = 36
local ROW_PADDING = 6
local ROW_PADDING_Y = 4
local ROW_TEXT_GAP = 10 -- between a row's text and its right-hand text

-- The opened list's header strip: back button, the list's name, Play button.
local HEADER_STRIP_HEIGHT = 28
local PLAY_BUTTON_WIDTH = 52
local SCROLLBAR_GUTTER = 18 -- matches the list pane, so Play clears the scroll bar
local HEADER_STRIP_GAP = 6

-- ============================================================================
-- Pure helpers (headlessly tested -- tests/browser_spec.lua)
-- ============================================================================

-- Browser.Side(playerLeft, playerRight, screenWidth, windowWidth, gap)
--   -> "RIGHT" | "LEFT"
--
-- Which side of the player the window goes on: the right when it fits there,
-- else the left when that fits, else the right. All values share one
-- coordinate space (the player's own scaled one). Anything unknown keeps the
-- right-hand default.
function Browser.Side(playerLeft, playerRight, screenWidth, windowWidth, gap)
    if type(playerLeft) ~= "number" or type(playerRight) ~= "number"
        or type(screenWidth) ~= "number" or type(windowWidth) ~= "number" then
        return "RIGHT"
    end
    gap = type(gap) == "number" and gap or 0
    if playerRight + gap + windowWidth <= screenWidth then
        return "RIGHT"
    end
    if playerLeft - gap - windowWidth >= 0 then
        return "LEFT"
    end
    return "RIGHT"
end

-- Browser.Edge(playerTop, windowHeight) -> "TOP" | "BOTTOM"
--
-- Which edge of the player the window lines up with: its top, hanging down
-- from there, unless that would run off the bottom of the screen; then its
-- bottom, growing upward. `playerTop` is measured from the screen's bottom.
function Browser.Edge(playerTop, windowHeight)
    if type(playerTop) ~= "number" or type(windowHeight) ~= "number" then
        return "TOP"
    end
    return playerTop - windowHeight >= 0 and "TOP" or "BOTTOM"
end

-- "%d songs"/"%d song" picked by count: a bare "%d songs" read as "1 songs"
-- for a single-song playlist.
function Browser.FormatTrackCount(count)
    count = count or 0
    if count == 1 then
        return ns.L.WOWIFY_PANE_LIST_TRACK_COUNT_ONE:format(count)
    end
    return ns.L.WOWIFY_PANE_LIST_TRACK_COUNT:format(count)
end

-- The second line of a library index row: an album's artist, otherwise the
-- song count when the library knows it, otherwise the row's own sub text.
local function IndexRowDetail(data)
    local P = ns.Link and ns.Link.Protocol
    local isAlbum = P ~= nil and data.kind == P.ROW_ALBUM
    if not isAlbum and (data.count or 0) > 0 then
        return Browser.FormatTrackCount(data.count)
    end
    if (isAlbum or (data.count or 0) == 0) and data.sub and data.sub ~= "" then
        return data.sub
    end
    return ""
end

local function HeadingText(kind)
    local P = ns.Link.Protocol
    if kind == P.ROW_RECENT then return ns.L.WOWIFY_PANE_PLAYLISTS_RECENT end
    if kind == P.ROW_ALBUM then return ns.L.WOWIFY_PANE_PLAYLISTS_ALBUMS end
    return ns.L.WOWIFY_PANE_PLAYLISTS_PLAYLISTS
end

-- Browser.RowTexts(data) -> { layout, role, top, bottom, right }
--
-- What one display row (ns.Panes.List.BuildLibraryRows, or, in the demo, a
-- fixture { name, trackCount } playlist) shows.
--   layout "two":    `top` (the name), `bottom` (muted) and `right` (muted, may be "")
--   layout "single": one centred line, `top`; `role` is "heading" (small, accent)
--                    or "status" (muted); bottom and right are "".
function Browser.RowTexts(data)
    if type(data) ~= "table" or not data.type then
        data = data or {}
        return { layout = "two", role = "name", top = data.name or "",
            bottom = Browser.FormatTrackCount(data.trackCount), right = "" }
    end
    if data.type == "track" then
        local duration = data.duration
        local right = ""
        if type(duration) == "number" and duration > 0 then
            right = ns.Player.FormatTime(duration)
        end
        return { layout = "two", role = "name", top = data.title or "",
            bottom = data.artist or "", right = right }
    end
    if data.type == "index" then
        return { layout = "two", role = "name", top = data.name or "",
            bottom = IndexRowDetail(data), right = "" }
    end
    if data.type == "header" then
        return { layout = "single", role = "heading", top = HeadingText(data.kind), bottom = "", right = "" }
    end
    if data.type == "loading" then
        return { layout = "single", role = "status", top = ns.L.WOWIFY_PANE_PLAYLISTS_LOADING,
            bottom = "", right = "" }
    end
    return { layout = "single", role = "status", top = ns.L.WOWIFY_PANE_PLAYLISTS_FAILED,
        bottom = "", right = "" }
end

local function IsRowClickable(data)
    return data ~= nil and (data.type == "index" or data.type == "track")
end

-- ============================================================================
-- Data and actions behind the list
-- ============================================================================

-- Display rows for the current library view. The pane repaints on a new table,
-- so the same one is handed back until the view really changes.
local libraryCache = {}
local EMPTY_ROWS = {}

local function PaneState(state)
    local fixtureRunning = ns.Fixture and ns.Fixture.IsRunning() or false
    return ns.Panes.List.PlaylistsPaneState(state, fixtureRunning)
end

local function GetData()
    local state = ns.State.Get()
    local kind = PaneState(state)
    if kind == "noSource" then
        return EMPTY_ROWS
    end
    if kind == "demo" then
        return state.playlists
    end
    local view = ns.Link.Library.View(state)
    local c = libraryCache
    if c.rows == nil or c.mode ~= view.mode or c.source ~= view.rows
        or c.loading ~= view.loading or c.failed ~= view.failed or c.total ~= view.total then
        c.mode, c.source, c.loading, c.failed, c.total = view.mode, view.rows, view.loading, view.failed, view.total
        c.rows = ns.Panes.List.BuildLibraryRows(view, ns.Link.Protocol)
    end
    return c.rows
end

-- True while the library's list is open on screen.
local function DetailShown()
    local state = ns.State.Get()
    return (state.libraryRev or 0) > 0 and state.openList ~= nil
end

local function GetEmptyText()
    local state = ns.State.Get()
    local kind = PaneState(state)
    if kind == "noSource" then
        return ns.L.WOWIFY_PANE_PLAYLISTS_NO_SOURCE
    end
    if kind == "library" and state.openList ~= nil then
        return ns.L.WOWIFY_PANE_PLAYLISTS_LIST_EMPTY
    end
    return ns.L.WOWIFY_PANE_PLAYLISTS_EMPTY
end

local function OnRowClick(data)
    if not IsRowClickable(data) then
        return
    end
    if data.type == "index" then
        ns.Link.Library.Open(data.item)
    else
        local open = ns.State.Get().openList
        if open then
            ns.Link.Controls.PlayList(open.item, data.track)
        end
    end
end

-- Passes the last library row on screen to the library, which decides whether
-- another page is wanted.
local function OnLastVisible(index, data)
    if (ns.State.Get().libraryRev or 0) == 0 then
        return
    end
    ns.Link.Library.SetLastVisible(ns.Panes.List.LoadedRowsUpTo(data, index))
end

local function GetViewKey()
    local open = ns.State.Get().openList
    return open and open.item or "index"
end

local function BuildHeaderStrip(strip)
    strip.Back = ns.Widgets.CreateIconButton(strip, {
        icon = { glyph = "<" },
        onClick = function() ns.Link.Library.Back() end,
    })
    strip.Back:SetPoint("LEFT", strip, "LEFT", 0, 0)
    strip.Play = ns.Widgets.CreateIconButton(strip, {
        icon = { glyph = ns.L.WOWIFY_PANE_PLAYLISTS_PLAY },
        onClick = function()
            local open = ns.State.Get().openList
            if open then
                ns.Link.Controls.PlayList(open.item, nil)
            end
        end,
    })
    strip.Play:SetWidth(PLAY_BUTTON_WIDTH)
    strip.Play:SetPoint("RIGHT", strip, "RIGHT", -SCROLLBAR_GUTTER, 0)
    strip.Name = ns.Widgets.CreateLabel(strip, "body")
    strip.Name:SetPoint("LEFT", strip.Back, "RIGHT", HEADER_STRIP_GAP, 0)
    strip.Name:SetPoint("RIGHT", strip.Play, "LEFT", -HEADER_STRIP_GAP, 0)
    strip.Name:SetHeight(HEADER_STRIP_HEIGHT)
end

local function UpdateHeaderStrip(strip)
    local open = ns.State.Get().openList
    local name = open and open.name or ""
    if strip.shownName ~= name then
        strip.shownName = name
        strip.Name:SetText(name)
    end
end

-- ============================================================================
-- Row rendering
-- ============================================================================

-- The three one-line font strings a row uses. Created once per physical row
-- button (they are only ever hidden, never destroyed) and every bind shows the
-- ones it needs and hides the rest, since buttons are shared between row kinds.
local function EnsureRowTexts(button)
    if button.BrowserTop then
        return
    end
    local theme = ns.Themes.Current()
    local function Make(justify)
        local text = button:CreateFontString(nil, "OVERLAY")
        text:SetFont(theme.fontFace, theme.fontSizeSmall, "") -- a font before any text
        text:SetWordWrap(false)
        text:SetJustifyH(justify)
        return text
    end
    button.BrowserTop = Make("LEFT")
    button.BrowserBottom = Make("LEFT")
    button.BrowserRight = Make("RIGHT")
    button.BrowserRight:SetPoint("RIGHT", button, "RIGHT", -ROW_PADDING, 0)
end

local function SetColor(text, color)
    text:SetTextColor(color.r, color.g, color.b, color.a)
end

-- Anchors the left-hand texts for the row's layout, leaving `reserve` units on
-- the right clear for the right-hand text. Two anchors on the same edge give
-- the text the row's width whatever it is, and a one-line font string cuts
-- what does not fit with an ellipsis.
local function AnchorTexts(button, layout, reserve)
    local key = layout .. ":" .. reserve
    if button.browserAnchorKey == key then
        return
    end
    button.browserAnchorKey = key
    local top, bottom = button.BrowserTop, button.BrowserBottom
    top:ClearAllPoints()
    bottom:ClearAllPoints()
    if layout == "single" then
        top:SetPoint("LEFT", button, "LEFT", ROW_PADDING, 0)
        top:SetPoint("RIGHT", button, "RIGHT", -ROW_PADDING, 0)
        return
    end
    local rightInset = -(ROW_PADDING + reserve)
    top:SetPoint("TOPLEFT", button, "TOPLEFT", ROW_PADDING, -ROW_PADDING_Y)
    top:SetPoint("TOPRIGHT", button, "TOPRIGHT", rightInset, -ROW_PADDING_Y)
    bottom:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", ROW_PADDING, ROW_PADDING_Y)
    bottom:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", rightInset, ROW_PADDING_Y)
end

local function RenderRow(button, data)
    EnsureRowTexts(button)
    local theme = ns.Themes.Current()
    local texts = Browser.RowTexts(data)
    local top, bottom, right = button.BrowserTop, button.BrowserBottom, button.BrowserRight

    top:SetFont(theme.fontFace, texts.role == "heading" and theme.fontSizeSmall or theme.fontSizeBody, "")
    if texts.role == "heading" then
        SetColor(top, theme.textAccent)
    elseif texts.role == "status" then
        SetColor(top, theme.textMuted)
    else
        SetColor(top, theme.textBody)
    end
    top:SetText(texts.top)
    top:Show()

    local reserve = 0
    if texts.layout == "two" then
        bottom:SetFont(theme.fontFace, theme.fontSizeSmall, "")
        SetColor(bottom, theme.textMuted)
        bottom:SetText(texts.bottom)
        bottom:Show()
        if texts.right ~= "" then
            right:SetFont(theme.fontFace, theme.fontSizeSmall, "")
            SetColor(right, theme.textMuted)
            right:SetText(texts.right)
            local width = math.max(ns.Widgets.NaturalTextWidth(right), 1)
            right:SetWidth(width)
            right:Show()
            reserve = width + ROW_TEXT_GAP
        else
            right:Hide()
        end
    else
        bottom:Hide()
        right:Hide()
    end
    AnchorTexts(button, texts.layout, reserve)
end

-- ============================================================================
-- The window
-- ============================================================================

local window, body, list
local side = "RIGHT"

local function Host()
    return ns.Player and ns.Player.GetFrame and ns.Player.GetFrame() or nil
end

-- Puts the window on `side` of the player, a theme-spacing gap away.
local function Anchor(which, edge)
    local host = Host()
    if not (window and host) then
        return
    end
    side = which
    edge = edge or "TOP"
    local gap = ns.Themes.Current().spacing
    window:ClearAllPoints()
    if which == "LEFT" then
        window:SetPoint(edge .. "RIGHT", host, edge .. "LEFT", -gap, 0)
    else
        window:SetPoint(edge .. "LEFT", host, edge .. "RIGHT", gap, 0)
    end
end

-- Chooses the side again from where the player is now. Called when the window
-- is shown and after the player moved or was rescaled.
function Browser.Reposition()
    local host = Host()
    if not (window and host and window:IsShown()) then
        return
    end
    local left, right = host:GetLeft(), host:GetRight()
    local screen = UIParent:GetWidth()
    local uiScale, hostScale = UIParent:GetEffectiveScale(), host:GetEffectiveScale()
    -- The player's rect is in its own scaled units, so the screen's width is
    -- taken in those units too.
    if type(screen) == "number" and type(uiScale) == "number" and type(hostScale) == "number" and hostScale > 0 then
        screen = screen * uiScale / hostScale
    end
    Anchor(Browser.Side(left, right, screen, WINDOW_WIDTH, ns.Themes.Current().spacing),
        Browser.Edge(host:GetTop(), WINDOW_HEIGHT))
end

local function RefreshPlayerTabs()
    if ns.Player and ns.Player.RefreshTabs then
        ns.Player.RefreshTabs()
    end
end

local function EnsureBuilt()
    if window then
        return true
    end
    local host = Host()
    if not host then
        return false
    end

    window = ns.Widgets.CreatePanel(host, { width = WINDOW_WIDTH, height = WINDOW_HEIGHT })
    window:Hide() -- build every child while it is not on screen, as the player does
    window:EnableMouse(true) -- clicks on the window must not fall through to the world

    local header = ns.Widgets.CreateHeader(window, ns.L.WOWIFY_TAB_PLAYLISTS)
    header:SetDragEnabled(false) -- it moves with the player, never by itself

    -- Under the header, inside the panel's content area; re-placed on a theme
    -- change since the header height, spacing and insets are theme tokens.
    body = CreateFrame("Frame", nil, window)
    ns.Widgets.AttachThemeAutoRestyle(body, function(theme)
        body:ClearAllPoints()
        body:SetPoint("TOPLEFT", window.Content, "TOPLEFT", 0, -(ns.Widgets.HeaderHeight(theme) + theme.spacing))
        body:SetPoint("BOTTOMRIGHT", window.Content, "BOTTOMRIGHT", 0, 0)
        Anchor(side)
    end)

    list = ns.Panes.List.Create(body, {
        rowHeight = ROW_HEIGHT,
        getData = GetData,
        renderRow = RenderRow,
        onClick = OnRowClick,
        isClickable = IsRowClickable,
        getViewKey = GetViewKey,
        onLastVisible = OnLastVisible,
        getEmptyText = GetEmptyText,
        emptyText = ns.L.WOWIFY_PANE_PLAYLISTS_EMPTY,
        header = {
            height = HEADER_STRIP_HEIGHT,
            build = BuildHeaderStrip,
            update = UpdateHeaderStrip,
            isShown = DetailShown,
        },
    })
    list:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
    list:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)

    -- The tab lights while the window is open; the side is chosen afresh each
    -- time the window appears (the player may have moved while it was away).
    window:HookScript("OnShow", function()
        Browser.Reposition()
        RefreshPlayerTabs()
    end)
    window:HookScript("OnHide", RefreshPlayerTabs)
    return true
end

-- Opens the window; false when it cannot be opened (the player is not built,
-- or is not in the expanded layout).
function Browser.Show()
    if not ns.Player or ns.Player.GetLayout() ~= "expanded" or not EnsureBuilt() then
        return false
    end
    window:Show()
    return true
end

function Browser.Hide()
    if window then
        window:Hide()
    end
end

function Browser.Toggle()
    if window and window:IsShown() then
        Browser.Hide()
    else
        Browser.Show()
    end
end

-- Open, whether or not the player is on screen right now.
function Browser.IsShown()
    return window ~= nil and window:IsShown()
end

-- Open and actually on screen (the player is shown too).
function Browser.IsVisible()
    return window ~= nil and window:IsVisible()
end
