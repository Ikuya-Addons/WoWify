local _, ns = ...

-- UI/Pages/Search.lua -- the search results page and the artist page of the full player
-- window. One page object serves both kinds: the results of a query, or the page of one
-- artist (their top songs, albums, singles and related artists). The body is the main
-- addon's virtual list (ns.api.Panes.List) fed by ns.Rows.Results: section headings, songs
-- as rows and every other kind as strips of cover tiles (UI/Tiles.lua).
--
-- Rows have three heights (a heading, a song, a strip of tiles): the page gives the list a
-- rowHeightFor. On a client whose list view has no per-element height calculator, every
-- row takes the fixed height, a strip's.
--
-- A row's widgets are regions of the list's pooled row button, never child frames: the pool
-- is shared with the sidebar. A song plays on a double click (HookScript, so it never
-- replaces the list page's own OnDoubleClick on a shared button); the play icon shows while
-- the pointer is over the song (OnEnter / OnLeave hooks; no timer, no OnUpdate).
--
-- Not here: a top result, filter chips, "Show all", follow, context menus.
-- Controller operation is a recorded exclusion for this window: no PAD handling.
--
-- Widget calls (checked against the calls the main addon already makes for the same
-- purpose; not run in game): Button:HookScript, the OnDoubleClick script of a Button
-- (wiki: "Fires when double-clicking a Button"; UNVERIFIED for this client),
-- C_Timer.After, Frame:IsMouseOver (guarded).

local PageSearch = {}
ns.PageSearch = PageSearch

local PAD = 16 -- panel edge to the page's contents
local TITLE_HEIGHT = 76 -- the title and the notice line under it
local TITLE_TOP = 16
local NOTICE_TOP = 52
local NOTICE_HEIGHT = 16
local HEADING_HEIGHT = 44
local SONG_HEIGHT = 52
local STATUS_HEIGHT = 40
local SIDE_PAD = 8
local ICON_WIDTH = 40 -- the column that holds the play icon
local ICON_SIZE = 16
local TEXT_LEFT = SIDE_PAD + ICON_WIDTH + 8
local LENGTH_WIDTH = 56
local LINE_GAP = 2
local NOTICE_SECONDS = 4
local EMPTY = {}

-- ============================================================================
-- Pure parts
-- ============================================================================

-- How many result rows lie at or before display position `position`: every song is one, a
-- strip counts every tile in it. Headings and status rows are not result rows.
function PageSearch.LoadedUpTo(display, position)
    local n = 0
    for i = 1, math.min(tonumber(position) or 0, #display) do
        local row = display[i]
        if row.type == "song" then
            n = n + 1
        elseif row.type == "tiles" then
            n = n + #row.tiles
        end
    end
    return n
end

-- The height of one display row.
function PageSearch.RowHeight(row, tileHeight)
    local kind = type(row) == "table" and row.type or nil
    if kind == "song" then return SONG_HEIGHT end
    if kind == "tiles" then return tileHeight end
    if kind == "header" then return HEADING_HEIGHT end
    return STATUS_HEIGHT
end

-- Whether the result set the Search model holds is the one `address` names, so rows of an
-- earlier query or page are never drawn under a new title. `view` is Link.Search.View(state).
function PageSearch.Matches(view, address)
    if type(view) ~= "table" or view.mode ~= "results" or type(address) ~= "table" then return false end
    if view.query ~= address.query then return false end
    if address.kind == "artist" then
        return view.depth == 1 and view.name == address.name
    end
    return (view.depth or 0) == 0
end

-- The address a tile opens, from the page's own address: an artist's page, or the songs of
-- an album, a single, a compilation or a playlist. `protocol` is the main addon's Link.Protocol.
-- On an artist's page a related artist is opened from that page (`fromArtist`, and its row in
-- the query's results), and an album names the artist page, and its parent, it sits under.
function PageSearch.TileAddress(tile, current, protocol)
    if tile.kind == protocol.ROW_ARTIST then
        local address = { kind = "artist", query = current.query, item = tile.item, name = tile.name }
        if current.kind == "artist" then
            address.fromArtist, address.fromArtistItem = current.name, current.item
        end
        return address
    end
    local address = { kind = "searchList", query = current.query, item = tile.item, name = tile.name,
        sub = tile.sub, kindRow = tile.kind, art = tile.art,
        cell = tile.cell }
    if current.kind == "artist" then
        address.artist, address.artistItem = current.name, current.item
        address.fromArtist, address.fromArtistItem = current.fromArtist, current.fromArtistItem
    end
    return address
end

-- The display rows as this page shows them. Artist tiles say "Artist" under the name, as the
-- small window's rows do. On an artist page that was itself reached from an artist's page
-- (`nested`) the related artists are left out: the model can open an artist from the first
-- artist page only through its results, so a tile there would open nothing.
function PageSearch.Shape(display, protocol, caption, nested)
    local out = display
    if nested then
        out = {}
        for i = 1, #display do
            local row, after = display[i], display[i + 1]
            local strip = row.type == "tiles" and row
                or (row.type == "header" and after and after.type == "tiles" and after) or nil
            local first = strip and strip.tiles[1]
            if not (first and first.kind == protocol.ROW_ARTIST) then out[#out + 1] = row end
        end
    end
    for i = 1, #out do
        local row = out[i]
        if row.type == "tiles" then
            for t = 1, #row.tiles do
                if row.tiles[t].kind == protocol.ROW_ARTIST then row.tiles[t].sub = caption end
            end
        end
    end
    return out
end

-- ============================================================================
-- Frames
-- ============================================================================

local function Api() return ns.api end

-- Widgets and what was painted: replaced as a whole by every Build.
local title, noticeText, list
local colours, iconTint
local built = false
local shown = false -- on show: a hidden page paints and reports nothing
local columns = 3
local fontEpoch = 0 -- changes with the theme: rows set their fonts again
local model = EMPTY -- the display rows
local current = { kind = nil, query = nil, item = nil, name = nil } -- the address on show (and its parent artist)
local lastStatus, lastSource
local shownStatus, shownRows, shownLoading, shownFailed, shownTitle
local seenNotice, noticeSeq = 0, 0

local function Colours()
    if not colours then colours = ns.Skin.Colours(Api().Themes.Current()) end
    return colours
end

local function SetColour(region, c)
    if region.SetTextColor then
        region:SetTextColor(c.r, c.g, c.b, c.a)
    else
        region:SetColorTexture(c.r, c.g, c.b, c.a)
    end
end

local function IsOver(frame)
    local probe = frame.IsMouseOver
    if type(probe) ~= "function" then return false end
    local ok, over = pcall(probe, frame)
    return ok and over == true
end

local function ElementData(button)
    local bound = button:GetElementData()
    return bound and bound.data
end

local tiles = ns.Tiles.New({
    colours = Colours,
    iconTint = function() return iconTint end,
    pad = PAD,
    onClick = function(tile)
        local address = PageSearch.TileAddress(tile, current, Api().Link.Protocol)
        ns.Window.Go(address)
        local session = Api().Link.Session
        if session and session.Poke then session.Poke() end -- ask for the songs now, not on the link's next tick
    end,
})

-- ---- notice ------------------------------------------------------------------

local function ShowNotice(text)
    if not noticeText then return end
    noticeText:SetText(text)
    noticeText:Show()
    noticeSeq = noticeSeq + 1
    local mine = noticeSeq
    C_Timer.After(NOTICE_SECONDS, function()
        if mine == noticeSeq and noticeText then noticeText:Hide() end
    end)
end

local function ClearNotice()
    noticeSeq = noticeSeq + 1
    if noticeText then noticeText:Hide() end
end

-- ---- playing a song --------------------------------------------------------------

local function PlaySong(item)
    -- Held rows stand in for rows the live model has not sent yet: the command would name a row of
    -- another revision.
    if type(item) ~= "number" or lastStatus ~= "rows" then return end
    -- The rows are a picture while a typing session is live: it ends, the page loads again.
    if ns.Window.EndPreview() then return end
    local browser = Api().Browser
    local blocked = browser.PlayBlocked()
    if blocked then
        ShowNotice(browser.BlockedNotice(blocked))
        return
    end
    local Link = Api().Link
    local ok, why = Link.Search.Play(item, nil, Link.Protocol.SEARCH_ACT_PLAY)
    -- A refusal for rows that were only a picture (a typing session was live) says nothing.
    if not ok and not (why ~= nil and why == Link.Search.STALE) then
        ShowNotice(Api().L.WOWIFY_SEARCH_SEND_FAILED)
    end
end

-- ---- rows --------------------------------------------------------------------------

local function SetOver(button, over)
    button.FSOver = over
    ns.Skin.RowPatch(button, over and Colours().hover or nil)
    if button.FSIcon then button.FSIcon:SetShown(over) end
end

local function OnRowEnter(button)
    if button.ownerList == list and button.FSSong then SetOver(button, true) end
end

local function OnRowLeave(button)
    if button.ownerList == list and button.FSSong then SetOver(button, false) end
end

local function OnRowDoubleClick(button)
    if button.ownerList ~= list then return end
    local data = ElementData(button)
    if type(data) == "table" and data.type == "song" then PlaySong(data.item) end
end

local function EnsureFields(button)
    if button.FSTitle then return end
    button.FSIcon = button:CreateTexture(nil, "OVERLAY")
    button.FSIcon:SetSize(ICON_SIZE, ICON_SIZE)
    ns.Skin.SetIcon(button.FSIcon, "play")
    button.FSTitle = button:CreateFontString(nil, "OVERLAY")
    ns.Skin.Font(button.FSTitle, "body")
    button.FSTitle:SetJustifyH("LEFT")
    button.FSTitle:SetWordWrap(false)
    button.FSArtist = button:CreateFontString(nil, "OVERLAY")
    ns.Skin.Font(button.FSArtist, "small")
    button.FSArtist:SetJustifyH("LEFT")
    button.FSArtist:SetWordWrap(false)
    button.FSLength = button:CreateFontString(nil, "OVERLAY")
    ns.Skin.Font(button.FSLength, "small")
    button.FSLength:SetJustifyH("RIGHT")
    button:HookScript("OnEnter", OnRowEnter)
    button:HookScript("OnLeave", OnRowLeave)
    -- A hook, not SetScript: the list page sets its own on the same pooled buttons.
    -- UNVERIFIED: the OnDoubleClick script of a Button on this client (wiki: fires on a double click).
    button:HookScript("OnDoubleClick", OnRowDoubleClick)
end

local function Anchor(button, key, fn)
    if button.FSAnchorKey == key then return end
    button.FSAnchorKey = key
    button.FSIcon:ClearAllPoints()
    button.FSTitle:ClearAllPoints()
    button.FSArtist:ClearAllPoints()
    button.FSLength:ClearAllPoints()
    fn()
end

local function AnchorSong(button)
    Anchor(button, "song", function()
        local half = LINE_GAP / 2
        button.FSIcon:SetPoint("CENTER", button, "LEFT", SIDE_PAD + ICON_WIDTH / 2, 0)
        button.FSLength:SetPoint("RIGHT", button, "RIGHT", -PAD, 0)
        button.FSLength:SetWidth(LENGTH_WIDTH)
        local right = -(PAD + LENGTH_WIDTH + 8)
        button.FSTitle:SetPoint("BOTTOMLEFT", button, "LEFT", TEXT_LEFT, half)
        button.FSTitle:SetPoint("BOTTOMRIGHT", button, "RIGHT", right, half)
        button.FSArtist:SetPoint("TOPLEFT", button, "LEFT", TEXT_LEFT, -half)
        button.FSArtist:SetPoint("TOPRIGHT", button, "RIGHT", right, -half)
    end)
end

local function AnchorLine(button, key, vertical)
    Anchor(button, key, function()
        if vertical then
            button.FSTitle:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", SIDE_PAD, 8)
            button.FSTitle:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -PAD, 8)
        else
            button.FSTitle:SetPoint("LEFT", button, "LEFT", SIDE_PAD, 0)
            button.FSTitle:SetPoint("RIGHT", button, "RIGHT", -PAD, 0)
        end
    end)
end

local function HideSong(button)
    button.FSSong = false
    button.FSIcon:Hide()
    button.FSArtist:Hide()
    button.FSLength:Hide()
end

-- Draws one display row. Called on every bind (rows are reused), so it sets everything.
local function RenderRowBody(button, data)
    button.tooltipText = nil
    ns.Skin.QuietRow(button)
    local c = Colours()
    if data.type ~= "song" then ns.Skin.RowPatch(button, nil) end
    if data.type == "tiles" then
        if button.FSTitle then
            HideSong(button)
            button.FSTitle:Hide()
        end
        if button.FGStatus then button.FGStatus:Hide() end
        tiles:Render(button, data)
        return
    end
    tiles:HideAll(button)
    EnsureFields(button)
    if button.FSFontEpoch ~= fontEpoch then
        button.FSFontEpoch = fontEpoch
        ns.Skin.Font(button.FSTitle, "body")
        ns.Skin.Font(button.FSArtist, "small")
        ns.Skin.Font(button.FSLength, "small")
    end
    if data.type == "header" then
        HideSong(button)
        AnchorLine(button, "header", true)
        ns.Skin.Font(button.FSTitle, "title")
        button.FSTitle:SetText(data.text or "")
        SetColour(button.FSTitle, c.text)
        button.FSTitle:Show()
        button.FSTitle.heading = true
        return
    end
    if button.FSTitle.heading then
        button.FSTitle.heading = nil
        ns.Skin.Font(button.FSTitle, "body")
    end
    if data.type ~= "song" then
        -- A status row: one quiet line.
        HideSong(button)
        AnchorLine(button, "status", false)
        button.FSTitle:SetText(data.type == "failed" and ns.L.FULLPLAYER_FAILED or ns.L.FULLPLAYER_PAGE_LOADING)
        SetColour(button.FSTitle, c.muted)
        button.FSTitle:Show()
        return
    end
    button.FSSong = true
    AnchorSong(button)
    local over = IsOver(button)
    button.FSOver = over
    ns.Skin.RowPatch(button, over and c.hover or nil)
    local tint = c.text
    button.FSIcon:SetVertexColor(tint.r, tint.g, tint.b, tint.a)
    button.FSIcon:SetShown(over)
    button.FSTitle:SetText(data.title or "")
    SetColour(button.FSTitle, c.text)
    button.FSTitle:Show()
    button.FSArtist:SetText(data.artist or "")
    SetColour(button.FSArtist, c.muted)
    button.FSArtist:Show()
    local duration = data.duration
    button.FSLength:SetText(type(duration) == "number" and duration > 0 and Api().Player.FormatTime(duration) or "")
    SetColour(button.FSLength, c.muted)
    button.FSLength:Show()
end

-- Times one bind while Logic/Timing.lua is on; the body is RenderRowBody.
local function RenderRow(button, data)
    local timing = ns.Timing
    if timing and timing.IsOn() then
        local from = timing.Now()
        RenderRowBody(button, data)
        timing.Bind("search", timing.Now() - from)
        return
    end
    RenderRowBody(button, data)
end

local function OnRowClick(data, _, button)
    tiles:Click(data, button) -- a song plays on a double click only
end

local function IsClickable(data)
    return type(data) == "table" and data.type == "song"
end

local function OnLastVisible(position, data)
    if not shown or lastStatus ~= "rows" then return end
    if ns.Window.EndPreview() then return end
    -- Under this window's own name, so the small player's windows never reset its wait.
    Api().Link.Search.SetLastVisible(PageSearch.LoadedUpTo(data, position), "full")
end

local function GetData() return model end
local function GetEmptyText() return "" end -- the host says it
local function GetViewKey()
    return tostring(current.kind) .. "\1" .. tostring(current.query) .. "\1" .. tostring(current.item)
        .. "\1" .. tostring(current.fromArtist)
end

local function RowHeightFor(data)
    return PageSearch.RowHeight(data, ns.Tiles.ROW_HEIGHT)
end

-- ============================================================================
-- Page
-- ============================================================================

local Search = {}

-- What an empty result says: nothing was found for the query (or the artist), in the main
-- addon's words. What the user typed is raw text, so its pipes are doubled for the client to
-- print them; an artist's name comes from the model already escaped.
function Search.EmptyText(address)
    local what = ""
    if address and address.kind == "artist" then
        what = tostring(address.name or "")
    elseif address then
        what = (tostring(address.query or ""):gsub("|", "||"))
    end
    return Api().L.WOWIFY_SEARCH_NONE:format(what)
end

function Search.Body() return TITLE_HEIGHT end

local pending = { rows = EMPTY, loading = true, failed = false }

function Search.View(state, address)
    local view = Api().Link.Search.View(state)
    if PageSearch.Matches(view, address) then return view end
    return pending
end

function Search.Build(parent)
    built, shown = false, false
    tiles:SetActive(false)
    model, shownStatus, shownRows, shownTitle = EMPTY, nil, nil, nil
    colours, iconTint = nil, nil
    fontEpoch = fontEpoch + 1
    columns = ns.Window.GetLayout().columns

    title = parent:CreateFontString(nil, "OVERLAY")
    ns.Skin.Font(title, "display")
    title:SetJustifyH("LEFT")
    title:SetWordWrap(false)
    title:SetPoint("TOPLEFT", parent, "TOPLEFT", PAD, -TITLE_TOP)
    title:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -PAD, -TITLE_TOP)

    noticeText = parent:CreateFontString(nil, "OVERLAY")
    ns.Skin.Font(noticeText, "small")
    noticeText:SetJustifyH("LEFT")
    noticeText:SetWordWrap(false)
    noticeText:SetPoint("TOPLEFT", parent, "TOPLEFT", PAD, -NOTICE_TOP)
    noticeText:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -PAD, -NOTICE_TOP)
    noticeText:SetHeight(NOTICE_HEIGHT)
    noticeText:Hide()

    list = Api().Panes.List.Create(parent, {
        rowHeight = ns.Tiles.ROW_HEIGHT,
        rowHeightFor = RowHeightFor,
        getData = GetData,
        getEmptyText = GetEmptyText,
        emptyText = "",
        getViewKey = GetViewKey,
        renderRow = RenderRow,
        isClickable = IsClickable,
        onClick = OnRowClick,
        onLastVisible = OnLastVisible,
        timed = true,
    })
    list:SetPoint("TOPLEFT", parent, "TOPLEFT", PAD, -TITLE_HEIGHT)
    list:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -PAD, PAD)
    tiles:Attach(list)
    tiles:SetGeometry(columns, tiles:Measure(ns.Window.GetLayout()))
    built = true
end

function Search.Theme(theme)
    if not built then return end
    colours = ns.Skin.Colours(theme)
    iconTint = theme.buttonIcon
    fontEpoch = fontEpoch + 1
    ns.Tiles.ThemeChanged()
    ns.Skin.Font(title, "display")
    ns.Skin.Font(noticeText, "small")
    SetColour(title, colours.text)
    SetColour(noticeText, colours.muted)
    tiles:Theme(colours)
    -- A hidden page is painted when it is shown, not now: a refresh reports visible rows.
    if shown then list:Refresh(true) end
end

local function SetLayout(layout)
    columns = layout.columns
    tiles:SetGeometry(columns, tiles:Measure(layout))
end

function Search.Show(address, layout)
    if not built then return end
    shown = true
    tiles:SetActive(true)
    tiles:Stop()
    ClearNotice()
    seenNotice = Api().State.Get().searchNotice or 0
    current.kind = address and address.kind
    current.query = address and address.query
    current.item = address and address.item
    current.name = address and address.name
    current.fromArtist = address and address.fromArtist
    current.fromArtistItem = address and address.fromArtistItem
    shownStatus, shownTitle = nil, nil -- the first paint after this builds the rows again
    if layout then SetLayout(layout) end
end

function Search.Hide()
    shown = false
    tiles:SetActive(false)
    ClearNotice()
end

-- A resize ended: the strips are made and drawn again at the new columns and width, also when
-- only the width changed (the tiles are as wide as the list is).
function Search.Layout(layout)
    if not (built and shown) then return end
    SetLayout(layout)
    tiles:Stop()
    shownStatus = nil
    if lastStatus then Search.Paint(nil, nil, nil, lastStatus, lastSource) end
end

function Search.Paint(changed, state, _, status, source)
    if not built then return end
    if changed ~= nil and changed.search == nil and changed.searchNotice == nil then return end
    lastStatus, lastSource = status, source
    local text = ns.pages:Header().title or ""
    if current.kind == "search" then text = text:gsub("|", "||") end -- the query is raw text
    if text ~= shownTitle then
        shownTitle = text
        title:SetText(text)
    end
    if ns.Timing and ns.Timing.IsOn() then ns.Timing.Mark("header") end
    local count = state and state.searchNotice
    if count and count ~= seenNotice then
        if count > seenNotice then ShowNotice(Api().L.WOWIFY_SEARCH_FAILED) end
        seenNotice = count
    end
    local rows = source and source.rows
    if status == shownStatus and rows == shownRows and (source and source.loading) == shownLoading
        and (source and source.failed) == shownFailed then
        return
    end
    shownStatus, shownRows = status, rows
    shownLoading, shownFailed = source and source.loading, source and source.failed
    if status == "rows" or status == "held" then
        -- The covers' files are loaded ahead by the main addon's own subscription to the results.
        local protocol = Api().Link.Protocol
        model = PageSearch.Shape(ns.Rows.Results(source, columns, current.kind == "artist", protocol, Api().L),
            protocol, Api().L.WOWIFY_SEARCH_ARTIST, current.kind == "artist" and current.fromArtist ~= nil)
    else
        model = EMPTY
    end
    list:Refresh(true)
    if model ~= EMPTY and ns.Timing and ns.Timing.IsOn() then
        ns.Timing.Flag("rows", #model)
        ns.Timing.Mark("rows")
    end
end

ns.Page.Register("search", Search)
ns.Page.Register("artist", Search)
PageSearch.Page = Search
