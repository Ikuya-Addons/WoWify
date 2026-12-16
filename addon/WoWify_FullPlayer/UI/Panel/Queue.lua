local _, ns = ...

-- UI/Panel/Queue.lua -- the "Queue" view of the full player's right-hand panel: a "Now
-- playing" heading with the playing song (its title in the accent colour, the artist under
-- it), a "Next up" heading and the upcoming songs in the main addon's virtual list. A row is
-- two lines, the title over "artist  m:ss". A right click on a row opens the same menu the
-- small player's Queue tab has (play now, play next, move, remove, clear); there is no
-- left-click action. The menu says what it did, or why it did not, in the window's notice
-- strip (Notice.Say).
--
-- The list repaints itself while it is shown (it subscribes to the state then); this view
-- repaints only the "Now playing" row, and not on a position change. With nothing playing the
-- "Now playing" heading and row are hidden and "Next up" and the list move up to their place.
-- The list ends at the bottom of the host whatever the window's height: it is anchored there.
--
-- A row's widgets are regions (font strings) of the list's pooled row button, never child
-- frames: the pool is shared with the sidebar and the pages, and the list hides every region
-- of a button it takes over (Panes.List.BindButtonToList, which the list calls itself), so
-- they are shown again on every bind.
--
-- Controller operation is a recorded exclusion for this window: no PAD handling.
--
-- Verified: the pure model and the wiring against fake frames in the headless specs. Not
-- verified: any of it in game or in a simulator.
-- UNVERIFIED: the widget calls below were not checked against the Forever documentation;
-- they are the ones the sidebar and the pages already make (FontString SetJustifyH /
-- SetWordWrap / SetPoint, Frame IsMouseOver (guarded), Button HookScript).

local Queue = {}
ns.PanelQueue = Queue

local HEADING_HEIGHT = 20
local NOW_TITLE_HEIGHT = 20
local NOW_ARTIST_HEIGHT = 16
local GAP = 10 -- between the blocks
local ROW_HEIGHT = 48
local ROW_PAD = 8
local LINE_GAP = 2
local EMPTY = {}

-- The keys whose change repaints the "Now playing" row.
local NOW_KEYS = { connected = true, title = true, artist = true, coArtists = true }

local function Api() return ns.api end

local function Touches(changed, keys)
    for key in pairs(keys) do
        if changed[key] ~= nil then return true end
    end
    return false
end

local function IsOver(frame)
    local probe = frame.IsMouseOver
    if type(probe) ~= "function" then return false end
    local ok, over = pcall(probe, frame)
    return ok and over == true
end

-- ============================================================================
-- Pure parts
-- ============================================================================

-- What the view shows for `state`: { now = { title, artist } or nil, kind = "rows" | "empty" |
-- "noSource" | "loading", rows = state.queue }. Nothing is playing when the source is not
-- connected or reports no title. `fixtureRunning` is the demo's flag the main addon's
-- QueuePaneState takes.
function Queue.Model(state, fixtureRunning)
    state = type(state) == "table" and state or {}
    local api = Api()
    local model = {
        kind = api.Panes.List.QueuePaneState(state, fixtureRunning),
        rows = state.queue,
    }
    if state.connected == true and state.title ~= nil and state.title ~= "" then
        model.now = {
            title = state.title,
            artist = api.Player.ArtistLine(state.artist, state.coArtists, true),
        }
    end
    return model
end

-- The sentence a list with no rows shows, in the main addon's own words.
function Queue.EmptyText(kind, strings)
    if kind == "noSource" then return strings.WOWIFY_PANE_QUEUE_NO_SOURCE end
    if kind == "loading" then return strings.WOWIFY_PANE_QUEUE_LOADING end
    return strings.WOWIFY_PANE_QUEUE_EMPTY
end

-- ============================================================================
-- The view
-- ============================================================================

local function Build(host)
    local L = ns.L
    local frame = CreateFrame("Frame", nil, host)
    local colours
    local fontEpoch = 0 -- changes with the theme: rows set their fonts again
    local list
    local shownTitle, shownArtist
    local nowShown = nil -- the "Now playing" block is on show; nil until the first paint

    local function Colours()
        if not colours then colours = ns.Skin.Colours(Api().Themes.Current()) end
        return colours
    end

    local function Label(role)
        local text = frame:CreateFontString(nil, "OVERLAY")
        ns.Skin.Font(text, role) -- a font before any text: the client refuses SetText without one
        text:SetJustifyH("LEFT")
        text:SetWordWrap(false)
        return text
    end

    -- ---- the top block ------------------------------------------------------
    local nowHeading = Label("title")
    nowHeading:SetHeight(HEADING_HEIGHT)
    nowHeading:SetText(L.FULLPLAYER_PANEL_NOW_HEADING)
    local nowTitle = Label("body")
    nowTitle:SetHeight(NOW_TITLE_HEIGHT)
    local nowArtist = Label("small")
    nowArtist:SetHeight(NOW_ARTIST_HEIGHT)
    local nextHeading = Label("title")
    nextHeading:SetHeight(HEADING_HEIGHT)
    nextHeading:SetText(L.FULLPLAYER_PANEL_NEXT_UP)

    local function Pin(region, top)
        region:ClearAllPoints()
        region:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, top)
        region:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, top)
    end

    -- Places the headings and the list for "something is playing" or not.
    local function Arrange(withNow)
        local top = 0
        if withNow then
            Pin(nowHeading, top)
            top = top - HEADING_HEIGHT
            Pin(nowTitle, top)
            top = top - NOW_TITLE_HEIGHT
            Pin(nowArtist, top)
            top = top - NOW_ARTIST_HEIGHT - GAP
        end
        Pin(nextHeading, top)
        list:ClearAllPoints()
        list:SetPoint("TOPLEFT", nextHeading, "BOTTOMLEFT", 0, -4)
        list:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        nowHeading:SetShown(withNow)
        nowTitle:SetShown(withNow)
        nowArtist:SetShown(withNow)
    end

    -- ---- rows -----------------------------------------------------------------
    local function SetOver(button, over)
        button.FQOver = over
        ns.Skin.RowPatch(button, over and Colours().hover or nil)
    end

    local function OnRowEnter(button)
        if button.ownerList ~= list or not Api().Player.CanEditQueue() then return end
        SetOver(button, true)
    end

    local function OnRowLeave(button)
        if button.ownerList ~= list then return end
        SetOver(button, false)
    end

    local function EnsureFields(button)
        if button.FQTitle then return end
        button.FQTitle = button:CreateFontString(nil, "OVERLAY")
        button.FQTitle:SetJustifyH("LEFT")
        button.FQTitle:SetWordWrap(false)
        button.FQDetail = button:CreateFontString(nil, "OVERLAY")
        button.FQDetail:SetJustifyH("LEFT")
        button.FQDetail:SetWordWrap(false)
        button:HookScript("OnEnter", OnRowEnter)
        button:HookScript("OnLeave", OnRowLeave)
    end

    local function AnchorRow(button)
        if button.FQAnchored then return end
        button.FQAnchored = true
        local half = LINE_GAP / 2
        button.FQTitle:ClearAllPoints()
        button.FQDetail:ClearAllPoints()
        button.FQTitle:SetPoint("BOTTOMLEFT", button, "LEFT", ROW_PAD, half)
        button.FQTitle:SetPoint("BOTTOMRIGHT", button, "RIGHT", -ROW_PAD, half)
        button.FQDetail:SetPoint("TOPLEFT", button, "LEFT", ROW_PAD, -half)
        button.FQDetail:SetPoint("TOPRIGHT", button, "RIGHT", -ROW_PAD, -half)
    end

    -- Draws one row. Called on every bind (rows are reused), so it sets everything.
    local function RenderRow(button, data)
        EnsureFields(button)
        ns.Skin.QuietRow(button)
        AnchorRow(button)
        local c = Colours()
        if button.FQFontEpoch ~= fontEpoch then
            button.FQFontEpoch = fontEpoch
            ns.Skin.Font(button.FQTitle, "body")
            ns.Skin.Font(button.FQDetail, "small")
        end
        local over = Api().Player.CanEditQueue() and IsOver(button)
        button.FQOver = over
        ns.Skin.RowPatch(button, over and c.hover or nil)
        button.FQTitle:SetText(data and data.title or "")
        button.FQTitle:SetTextColor(c.text.r, c.text.g, c.text.b, c.text.a)
        button.FQTitle:Show()
        button.FQDetail:SetText(Api().Player.QueueRowDetail(data))
        button.FQDetail:SetTextColor(c.muted.r, c.muted.g, c.muted.b, c.muted.a)
        button.FQDetail:Show()
    end

    list = Api().Panes.List.Create(frame, {
        rowHeight = ROW_HEIGHT,
        getData = function()
            local state = Api().State.Get()
            return type(state) == "table" and state.queue or EMPTY
        end,
        renderRow = RenderRow,
        -- The menu says the reason itself when editing is not possible; rows light only when it is.
        isClickable = function() return Api().Player.CanEditQueue() end,
        onRightClick = function(_, index, button)
            Api().Player.OpenQueueMenu(index, button, ns.Notice.Say)
        end,
        getEmptyText = function()
            return Queue.EmptyText(Queue.Model(Api().State.Get(), false).kind, Api().L)
        end,
        emptyText = Api().L.WOWIFY_PANE_QUEUE_EMPTY,
    })
    Arrange(false)

    -- ---- theme ----------------------------------------------------------------
    local function Theme(theme)
        local c = ns.Skin.Colours(theme)
        colours = c
        fontEpoch = fontEpoch + 1
        ns.Skin.Font(nowHeading, "title")
        ns.Skin.Font(nowTitle, "body")
        ns.Skin.Font(nowArtist, "small")
        ns.Skin.Font(nextHeading, "title")
        nowHeading:SetTextColor(c.text.r, c.text.g, c.text.b, c.text.a)
        nextHeading:SetTextColor(c.text.r, c.text.g, c.text.b, c.text.a)
        nowTitle:SetTextColor(c.accent.r, c.accent.g, c.accent.b, c.accent.a)
        nowArtist:SetTextColor(c.muted.r, c.muted.g, c.muted.b, c.muted.a)
        -- A view that is not on screen redraws its rows when the list is next shown.
        if frame:IsShown() then list:Refresh(true) end
    end

    -- ---- painting -------------------------------------------------------------
    local function Paint(changed, state)
        if not (changed == nil or Touches(changed, NOW_KEYS)) then return end
        local model = Queue.Model(state or Api().State.Get(), false)
        local now = model.now
        if (now ~= nil) ~= nowShown then
            nowShown = now ~= nil
            Arrange(nowShown)
        end
        if not now then return end
        if now.title ~= shownTitle then
            shownTitle = now.title
            nowTitle:SetText(now.title)
        end
        if now.artist ~= shownArtist then
            shownArtist = now.artist
            nowArtist:SetText(now.artist)
        end
    end

    return { frame = frame, Paint = Paint, Theme = Theme }
end

ns.RightPanel.Register("queue", Build)
