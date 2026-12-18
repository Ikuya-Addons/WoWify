local _, ns = ...

-- UI/Pages/List.lua -- the list page of the full player window: a playlist, an album or
-- Liked Songs. A header band (the small cover, what it is, its name, whose it is and how
-- many songs), a large play button, and the songs as a table in the main addon's virtual
-- list (ns.api.Panes.List). Double-clicking a song plays it; a single click does nothing.
-- The header is drawn at once from the page logic's header, before any song exists.
--
-- One page object serves two address kinds: `list` (a library list, from the Library model)
-- and `searchList` (an album or playlist opened from search, from the Search model). The two
-- data sources sit behind one small adapter (SOURCES) chosen by the address kind, so nothing
-- else here asks which one it is.
--
-- A row's widgets are regions (textures and font strings) of the list's pooled row
-- button, never child frames: the pool is shared with the sidebar, and a child frame left
-- on a row would show up there. The number turns into the play icon while the pointer is
-- over the row (OnEnter / OnLeave hooks; no timer, no OnUpdate).
--
-- Controller operation is a recorded exclusion for this window: no PAD handling.
--
-- Widget calls (checked against the calls the main addon already makes for the same
-- purpose; not run in game): Button:HookScript, the OnDoubleClick script of a Button
-- (wiki: "Fires when double-clicking a Button"; UNVERIFIED for this client),
-- Texture:SetGradient(orientation, min, max) as Widgets.lua paints a gradient token,
-- Frame:IsMouseOver (guarded), GameTooltip:SetOwner / SetText / Show / Hide.

local PageList = {}
ns.PageList = PageList

local PAD = 20 -- panel edge to the band's contents and to the play button
local TABLE_INSET = 12 -- panel edge to the song table (its headings and rows)
local BAND_PAD = 20 -- the band's edge to its cover, above and below
local COVER = 120
local BAND_HEIGHT = COVER + 2 * BAND_PAD
local TEXT_GAP = 18 -- cover to text in the band
local KIND_HEIGHT = 16
local NAME_HEIGHT = 40
local META_HEIGHT = 18
local LINE_SPACE = 4 -- between the lines of the band's text
local CORNER = 12 -- the page card's corner radius, which the band's top follows
local PLAY_SIZE = 48
local PLAY_ROW = PLAY_SIZE + 16
local PLAY_ICON = 24
local COLUMNS_HEIGHT = 28
local ROW_HEIGHT = 52
local NUM_PAD = 8
local NUM_WIDTH = 40
local TEXT_LEFT = NUM_PAD + NUM_WIDTH + 8
local LENGTH_WIDTH = 56
local LINE_GAP = 2
local PLAY_ICON_ROW = 16
local DOUBLE_CLICK_SECONDS = 0.3 -- the second click of a double click on a tile lands here
local COVER_PAD = 6 -- a song's picture square to the row's top and bottom
local COVER_ROW = ROW_HEIGHT - 2 * COVER_PAD -- the square's side
local COVER_GAP = 8 -- the square to the title
local EMPTY = {}
local BODY_TOP = BAND_HEIGHT + PLAY_ROW
local REPORTER = "full" -- this window's name for the library's and search's last-visible reports

-- ============================================================================
-- Pure parts
-- ============================================================================

-- Whether a State change touches what the page draws. `changed` is the table of changed
-- State keys, or nil for "everything"; `kind` is the address kind on show ("searchList"
-- reads the Search model, anything else the Library's). A position tick touches nothing.
function PageList.ShouldRepaint(changed, kind)
    if changed == nil then return true end
    if changed.title ~= nil or changed.artist ~= nil then return true end
    if kind == "searchList" then return changed.search ~= nil end
    return changed.openList ~= nil or changed.library ~= nil or changed.libraryRev ~= nil
        or changed.libraryFailed ~= nil
end

PageList.COVER_PAD, PageList.COVER_ROW, PageList.COVER_GAP = COVER_PAD, COVER_ROW, COVER_GAP

-- Where a song row's title and artist start: right of the number column, and right of the
-- picture's square too when the list has pictures (`room`), so no row shifts as they arrive.
function PageList.TextLeft(room)
    if room == true then return TEXT_LEFT + COVER_ROW + COVER_GAP end
    return TEXT_LEFT
end

-- The word for what a list is, in the main addon's own words; `strings` is its string table.
function PageList.KindLabel(kind, protocol, strings)
    if kind == protocol.ROW_ALBUM then return strings.WOWIFY_PANE_PLAYLISTS_KIND_ALBUM end
    if kind == protocol.ROW_COMPILATION then return strings.WOWIFY_PANE_PLAYLISTS_KIND_COMPILATION end
    return strings.WOWIFY_PANE_PLAYLISTS_KIND_PLAYLIST
end

-- The line under the name: whose it is and how many songs it holds, each left out when
-- not known. Liked Songs is the player's own, so it names no owner. `formatCount` is the
-- main addon's song count wording.
function PageList.MetaLine(header, protocol, formatCount)
    local parts = {}
    if header.kind ~= protocol.ROW_LIKED and type(header.sub) == "string" and header.sub ~= "" then
        parts[#parts + 1] = header.sub
    end
    if (tonumber(header.meta) or 0) > 0 then
        parts[#parts + 1] = formatCount(header.meta)
    end
    return table.concat(parts, " - ")
end

-- The key under which the list keeps its scroll position: a list re-found at another
-- index row keeps the key the model gave it; a new list starts at the top.
function PageList.ViewKey(open, address)
    if open and address and open.item == address.item then return open.viewKey or open.item end
    return address and address.item or "none"
end

-- ============================================================================
-- Frames
-- ============================================================================

local function Api() return ns.api end

-- Widgets and what was painted: replaced as a whole by every Build.
local band, bandBg, cover, coverBack, kindText, nameText, nameHit, metaText
local play, playIcon
local columnsRow, numHead, titleHead, lengthHead, rule
local list
local colours, headerGradient, iconTint
local built = false
local shown = false -- on show: a hidden page paints and reports nothing
local shownAt = 0 -- GetTime() of the last show
local fontEpoch = 0 -- changes with the theme: rows set their fonts again
local model = EMPTY -- the display rows
local pendingChanged = nil -- the display rows patched in place since the list last drew them
local shownRoom = false -- whether the title heading stands where a list with pictures puts its text
local rowsCache = {} -- what UpdateDisplay keeps of the display rows
local current = { kind = nil, item = nil } -- the address on show
local lastStatus, shownStatus
local shownHeader = {} -- the header texts last drawn
local playing = { title = nil, artist = nil }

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

local function StringWidth(fontString)
    local measure = fontString.GetUnboundedStringWidth or fontString.GetStringWidth
    local width = measure(fontString)
    return type(width) == "number" and width or 0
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

-- ---- the two data sources ----------------------------------------------------

local pending = { rows = EMPTY, loading = true, failed = false }

-- { View(state, address), Play(item, track), Ready(state), SetLastVisible(count),
--   SetViewRows(count) or nil, ViewKey(state, address), CacheKey(state, address) }
-- `SetLastVisible` reports under this window's own name; `CacheKey` is a number naming the list shown.
local SOURCES = {
    list = {
        View = function(state, address)
            local open = state.openList
            if open and address and open.item == address.item then
                return Api().Link.Library.View(state)
            end
            return pending
        end,
        Play = function(item, track) return Api().Link.Controls.PlayList(item, track) end,
        Ready = function(state) return (state.libraryRev or 0) ~= 0 end,
        SetLastVisible = function(count) Api().Link.Library.SetLastVisible(count, REPORTER) end,
        -- Through the host: the sidebar says how many rows it shows too, and the larger one wins.
        SetViewRows = function(count) ns.Page.ReportViewRows("list", count) end,
        ViewKey = function(state, address) return PageList.ViewKey(state.openList, address) end,
        -- The list shown, as one number: the library's revision and the index row.
        CacheKey = function(state, address) return (state.libraryRev or 0) * 65536 + (tonumber(address.item) or 0) end,
    },
    searchList = {
        View = function(state, address)
            local s = state.search
            local open = s and s.open
            -- The list the model holds open must be the one the address names: while the page logic
            -- converges, another list can sit at the same row.
            if open and address and open.item == address.item and s.query == address.query
                and open.name == address.name
                and (address.kindRow == nil or open.kind == address.kindRow) then
                return Api().Link.Search.View(state)
            end
            return pending
        end,
        Play = function(item, track)
            -- The rows are a picture while a typing session is live: it ends, the page loads again.
            if ns.Window.EndPreview() then return true end
            local Link = Api().Link
            local ok, why = Link.Search.Play(item, track, Link.Protocol.SEARCH_ACT_PLAY)
            -- Rows that were only a picture (a typing session was live): nothing to report.
            return ok or (why ~= nil and why == Link.Search.STALE)
        end,
        Ready = function(state) return state.search ~= nil end,
        SetLastVisible = function(count)
            if ns.Window.EndPreview() then return end
            Api().Link.Search.SetLastVisible(count, REPORTER)
        end,
        SetViewRows = function(count)
            if ns.Window.EndPreview() then return end
            Api().Link.Search.SetViewRows(count)
        end,
        CacheKey = function(state, address)
            local s = state.search
            return (s and s.rev or 0) * 65536 + (tonumber(address.item) or 0)
        end,
        ViewKey = function(state, address)
            local s = state.search
            return tostring(s and s.rev or 0) .. ":" .. tostring(address and address.item)
        end,
    },
}
local source = SOURCES.list -- the one the address on show uses

-- ---- playing a list --------------------------------------------------------

-- Why a click may not start something on this player right now, or nil.
local function BlockedReason()
    local browser = Api().Browser
    local blocked = browser.PlayBlocked()
    if blocked then return browser.BlockedNotice(blocked) end
    return nil
end

-- Starts the list on show (from song `track`, 0-based). Refused while this player follows
-- a Listen Along host, and while the page draws held rows: they stand in for songs the live
-- model has not sent, and the command would name a song of another revision.
function PageList.Play(item, track)
    if type(item) ~= "number" or lastStatus == "held" or BlockedReason() then return false end
    return source.Play(item, track)
end

local function ShowPlayTip(self)
    if not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(BlockedReason() or Api().L.WOWIFY_PANE_PLAYLISTS_PLAY_TIP, 1, 1, 1, 1, true)
    GameTooltip:Show()
end

-- Paints the play button for what the player may do now; an open tooltip says why too.
local function PaintPlayButton()
    if not (play and colours) then return end
    local blocked = BlockedReason() ~= nil
    ns.Skin.ApplyCircle(play, blocked and colours.raised or colours.accent)
    local icon = blocked and colours.muted or colours.base
    playIcon:SetVertexColor(icon.r, icon.g, icon.b, icon.a)
    if play.blocked ~= blocked and GameTooltip and GameTooltip:GetOwner() == play then ShowPlayTip(play) end
    play.blocked = blocked
end

local function OnPlayClick()
    -- The second click of a double click on a tile of the library page opens this page under the
    -- pointer; it must not start the list.
    local now = _G.GetTime and GetTime()
    if type(now) == "number" and now - shownAt < DOUBLE_CLICK_SECONDS then return end
    PaintPlayButton()
    if play.blocked then return end
    PageList.Play(current.item, 0)
end

local function OnPlayEnter(self)
    PaintPlayButton()
    ShowPlayTip(self)
end

local function OnLeaveTip(self)
    if GameTooltip and GameTooltip:GetOwner() == self then GameTooltip:Hide() end
end

local function OnNameEnter(self)
    if not GameTooltip then return end
    local width = self:GetWidth()
    if type(width) ~= "number" or StringWidth(nameText) <= width then return end
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:SetText(nameText:GetText() or "", 1, 1, 1, 1, true)
    GameTooltip:Show()
end

-- ---- rows ------------------------------------------------------------------

local function SetOver(button, over)
    button.FLOver = over
    ns.Skin.RowPatch(button, over and Colours().hover or nil)
    if button.FLNum then
        button.FLNum:SetShown(not over)
        button.FLIcon:SetShown(over)
    end
end

local function OnRowEnter(button)
    if button.ownerList == list and button.FLTrack then SetOver(button, true) end
end

local function OnRowLeave(button)
    if button.ownerList == list and button.FLTrack then SetOver(button, false) end
end

local function OnRowDoubleClick(button)
    if button.ownerList ~= list then return end
    local data = ElementData(button)
    if type(data) == "table" and data.type == "track" then
        PageList.Play(current.item, data.track)
    end
end

local function EnsureFields(button)
    if button.FLTitle then return end
    button.FLNum = button:CreateFontString(nil, "OVERLAY")
    button.FLNum:SetJustifyH("CENTER")
    button.FLIcon = button:CreateTexture(nil, "OVERLAY")
    button.FLIcon:SetSize(PLAY_ICON_ROW, PLAY_ICON_ROW)
    ns.Skin.SetIcon(button.FLIcon, "play")
    -- The song's album picture: a fixed square at the title column's start, shown only for
    -- a row that has one (see BindCover).
    button.FLCover = button:CreateTexture(nil, "ARTWORK")
    button.FLCover:SetSize(COVER_ROW, COVER_ROW)
    button.FLCover:SetPoint("LEFT", button, "LEFT", TEXT_LEFT, 0)
    button.FLCover:Hide()
    button.FLTitle = button:CreateFontString(nil, "OVERLAY")
    button.FLTitle:SetJustifyH("LEFT")
    button.FLTitle:SetWordWrap(false)
    button.FLArtist = button:CreateFontString(nil, "OVERLAY")
    button.FLArtist:SetJustifyH("LEFT")
    button.FLArtist:SetWordWrap(false)
    button.FLLength = button:CreateFontString(nil, "OVERLAY")
    button.FLLength:SetJustifyH("RIGHT")
    button:HookScript("OnEnter", OnRowEnter)
    button:HookScript("OnLeave", OnRowLeave)
    -- Not set by the list: a song plays on a double click only.
    -- UNVERIFIED: the OnDoubleClick script of a Button on this client (wiki: fires on a double click).
    button:SetScript("OnDoubleClick", OnRowDoubleClick)
end

local function Anchor(button, key, fn)
    if button.FLAnchorKey == key then return end
    button.FLAnchorKey = key
    button.FLNum:ClearAllPoints()
    button.FLIcon:ClearAllPoints()
    button.FLTitle:ClearAllPoints()
    button.FLArtist:ClearAllPoints()
    button.FLLength:ClearAllPoints()
    fn()
end

local function AnchorTrack(button, room)
    local left = PageList.TextLeft(room)
    Anchor(button, room and "trackRoom" or "track", function()
        local half = LINE_GAP / 2
        button.FLNum:SetPoint("LEFT", button, "LEFT", NUM_PAD, 0)
        button.FLNum:SetWidth(NUM_WIDTH)
        button.FLIcon:SetPoint("CENTER", button.FLNum, "CENTER", 0, 0)
        button.FLLength:SetPoint("RIGHT", button, "RIGHT", -NUM_PAD, 0)
        button.FLLength:SetWidth(LENGTH_WIDTH)
        local right = -(NUM_PAD + LENGTH_WIDTH + 8)
        button.FLTitle:SetPoint("BOTTOMLEFT", button, "LEFT", left, half)
        button.FLTitle:SetPoint("BOTTOMRIGHT", button, "RIGHT", right, half)
        button.FLArtist:SetPoint("TOPLEFT", button, "LEFT", left, -half)
        button.FLArtist:SetPoint("TOPRIGHT", button, "RIGHT", right, -half)
    end)
end

local function AnchorStatus(button)
    Anchor(button, "status", function()
        button.FLTitle:SetPoint("LEFT", button, "LEFT", NUM_PAD, 0)
        button.FLTitle:SetPoint("RIGHT", button, "RIGHT", -NUM_PAD, 0)
    end)
end

-- The picture square of a row. `button.FLCoverSpec` remembers what the square holds (nil: not
-- drawn yet; false: empty; else the main addon's one spec table of that picture), so binding the
-- same picture again, which a scroll does for every row it recycles, sets nothing, and another cell
-- of the same file moves only the coordinates. A row with no picture (not answered, or none), and
-- every row of a list without pictures, leaves the square empty.
local function BindCover(button, data)
    local square = button.FLCover
    local spec = data.room == true and Api().Browser.CoverSpec(data.art, data.cell) or false
    local held = button.FLCoverSpec
    if held == spec then return end
    if not spec then
        square:SetTexture(nil)
        square:Hide()
        button.FLCoverSpec = false
        return
    end
    if not held then square:SetVertexColor(1, 1, 1, 1) end
    if not held or held.path ~= spec.path then
        square:SetTexture(spec.path)
        local timing = Api().Timing -- the main addon's measuring recorder, when it is there
        if timing and timing.on then timing.Tex("songcovers", data.track) end
    end
    square:SetTexCoord(spec.left, spec.right, spec.top, spec.bottom)
    square:Show()
    button.FLCoverSpec = spec
end

-- Draws one display row. Called on every bind (rows are reused), so it sets everything.
local function RenderRowBody(button, data, isFirstBind)
    EnsureFields(button)
    -- A button that changed owner has had every region hidden by the pane: the square holds nothing.
    if isFirstBind then button.FLCoverSpec = nil end
    ns.Skin.QuietRow(button)
    local c = Colours()
    if button.FLFontEpoch ~= fontEpoch then
        button.FLFontEpoch = fontEpoch
        ns.Skin.Font(button.FLNum, "body")
        ns.Skin.Font(button.FLTitle, "body")
        ns.Skin.Font(button.FLArtist, "small")
        ns.Skin.Font(button.FLLength, "small")
    end
    button.tooltipText = nil
    if data.type ~= "track" then
        -- A status row: one quiet line.
        button.FLTrack = false
        ns.Skin.RowPatch(button, nil)
        AnchorStatus(button)
        button.FLNum:Hide()
        button.FLIcon:Hide()
        button.FLArtist:Hide()
        button.FLLength:Hide()
        if button.FLCoverSpec ~= false then BindCover(button, data) end
        button.FLTitle:SetText(data.type == "failed" and ns.L.FULLPLAYER_FAILED or ns.L.FULLPLAYER_PAGE_LOADING)
        SetColour(button.FLTitle, c.muted)
        button.FLTitle:Show()
        return
    end
    button.FLTrack = true
    AnchorTrack(button, data.room == true)
    BindCover(button, data)
    local accent = data.isPlaying
    local over = IsOver(button)
    button.FLOver = over
    ns.Skin.RowPatch(button, over and c.hover or nil)
    button.FLNum:SetText(tostring(data.track + 1))
    SetColour(button.FLNum, accent and c.accent or c.muted)
    button.FLNum:SetShown(not over)
    local tint = c.text
    button.FLIcon:SetVertexColor(tint.r, tint.g, tint.b, tint.a)
    button.FLIcon:SetShown(over)
    button.FLTitle:SetText(data.title or "")
    SetColour(button.FLTitle, accent and c.accent or c.text)
    button.FLTitle:Show()
    button.FLArtist:SetText(data.artist or "")
    SetColour(button.FLArtist, c.muted)
    button.FLArtist:Show()
    local duration = data.duration
    button.FLLength:SetText(type(duration) == "number" and duration > 0 and Api().Player.FormatTime(duration) or "")
    SetColour(button.FLLength, c.muted)
    button.FLLength:Show()
end

-- Times one bind while Logic/Timing.lua is on; the body is RenderRowBody.
local function RenderRow(button, data, _, isFirstBind)
    local timing = ns.Timing
    if timing and timing.IsOn() then
        local from = timing.Now()
        RenderRowBody(button, data, isFirstBind)
        timing.Bind("list", timing.Now() - from)
        return
    end
    RenderRowBody(button, data, isFirstBind)
end

local function IsClickable(data)
    return type(data) == "table" and data.type == "track"
end

local function OnLastVisible(position, data)
    if not shown or not source.Ready(Api().State.Get()) or lastStatus ~= "rows" then return end
    local box = list and list.ScrollBox
    local height = box and box:GetHeight() or 0
    if type(height) == "number" and height >= ROW_HEIGHT and source.SetViewRows then
        source.SetViewRows(math.ceil(height / ROW_HEIGHT))
    end
    source.SetLastVisible(Api().Panes.List.LoadedRowsUpTo(data, position))
end

local function GetData() return model, pendingChanged end

-- Moves the playing marker of the display rows to the song now playing, in place: only the rows
-- whose marker changes are touched. Returns the set of display indexes that changed (this one
-- merged with `patched`, the set a fold of pictures made, when there is one), or `patched`.
local function PatchPlaying(rows, title, artist, patched)
    local set = rowsCache.playSet or {}
    local moved = rowsCache.playList or {}
    rowsCache.playSet, rowsCache.playList = set, moved
    for k = 1, #moved do
        set[moved[k]] = nil
        moved[k] = nil
    end
    for i = 1, #rows do
        local row = rows[i]
        if row.type == "track" then
            local want = title ~= nil and row.title == title and row.artist == artist
            if row.isPlaying ~= want then
                row.isPlaying = want
                moved[#moved + 1] = i
                set[i] = true
            end
        end
    end
    if #moved == 0 then return patched end
    if patched then
        for i in pairs(patched) do
            if not set[i] then
                set[i] = true
                moved[#moved + 1] = i
            end
        end
    end
    return set
end

-- Forgets the rows, what was drawn of them and what the page last painted (a new Build).
local function ForgetRows()
    model, shownStatus, lastStatus = EMPTY, nil, nil
    pendingChanged, rowsCache, shownRoom = nil, {}, false
end
local function GetEmptyText() return "" end -- the host says it
local function BuildRows(view) return ns.Rows.Songs(view, playing) end
local function GetViewKey()
    return source.ViewKey(Api().State.Get(), current)
end

-- ---- header ----------------------------------------------------------------

local shim = { type = "index" } -- what the main addon's cover lookup reads

local function DrawCover(header)
    local browser = Api().Browser
    local c = Colours()
    SetColour(coverBack, c.raised)
    shim.kind, shim.art = header.kind, header.art
    local path, isIcon = browser.CoverPath(shim)
    if not path then
        cover:SetTexture(nil)
        cover:Hide()
        return
    end
    local side = isIcon and math.floor(COVER * 0.5) or COVER
    cover:SetSize(side, side)
    cover:SetTexture(path)
    if not isIcon and ns.Timing and ns.Timing.IsOn() then ns.Timing.Mark("art") end
    if isIcon then
        cover:SetTexCoord(0, 1, 0, 1)
        if iconTint then
            cover:SetVertexColor(iconTint.r, iconTint.g, iconTint.b, iconTint.a or 1)
        else
            cover:SetVertexColor(1, 1, 1, 1)
        end
    else
        cover:SetTexCoord(browser.CoverRect(header.artItem, header.artCell))
        cover:SetVertexColor(1, 1, 1, 1)
    end
    cover:Show()
end

local function PaintHeader()
    local header = ns.pages:Header()
    local protocol = Api().Link.Protocol
    local browser = Api().Browser
    local kindLabel = PageList.KindLabel(header.kind, protocol, Api().L)
    local meta = PageList.MetaLine(header, protocol, browser.FormatTrackCount)
    local name = header.title or ""
    if shownHeader.kind ~= kindLabel then
        shownHeader.kind = kindLabel
        kindText:SetText(kindLabel)
    end
    if shownHeader.name ~= name then
        shownHeader.name = name
        nameText:SetText(name)
    end
    if shownHeader.meta ~= meta then
        shownHeader.meta = meta
        metaText:SetText(meta)
    end
    if shownHeader.art ~= header.art or shownHeader.item ~= header.artItem
        or shownHeader.cell ~= header.artCell or shownHeader.coverKind ~= header.kind then
        shownHeader.art, shownHeader.item, shownHeader.coverKind = header.art, header.artItem, header.kind
        shownHeader.cell = header.artCell
        DrawCover(header)
    end
    if ns.Timing and ns.Timing.IsOn() then ns.Timing.Mark("header") end
end

-- The band's gradient: the accent mixed into the panel colour at the top, the panel colour
-- at the bottom. It starts CORNER units down (the rounded patch covers the first stretch),
-- so its first colour is where the full band would be by then.
local function BandGradient(c)
    if not (c.band and c.panelTop) then return nil end
    local share = CORNER / BAND_HEIGHT
    return { from = ns.Skin.Mix(c.panelTop, c.band, share), to = c.panelTop }
end

local function PaintGradient()
    if not (bandBg and headerGradient) then return end
    local published = Api().Widgets.PaintGradient
    if published then
        published(bandBg, headerGradient)
        return
    end
    -- The same two calls as PaintGradient in addon/WoWify/UI/Widgets.lua, which that file does not publish.
    bandBg:SetColorTexture(1, 1, 1, 1)
    bandBg:SetGradient("VERTICAL", headerGradient.to, headerGradient.from)
end

local function PaintColours()
    local c = Colours()
    SetColour(kindText, c.muted)
    SetColour(nameText, c.text)
    SetColour(metaText, c.muted)
    SetColour(numHead, c.muted)
    SetColour(titleHead, c.muted)
    SetColour(lengthHead, c.muted)
    SetColour(rule, c.divider)
    SetColour(coverBack, c.raised)
    if c.band then ns.Skin.ApplyRound(band, c.band) end
    PaintGradient()
    PaintPlayButton()
end

-- ============================================================================
-- Page
-- ============================================================================

local List = { Keys = { "title", "artist" } }

function List.Body() return BODY_TOP end

-- The live songs of the address: the open list when it is this one, else none yet.
function List.View(state, address)
    return (SOURCES[address and address.kind] or SOURCES.list).View(state, address)
end

function List.Build(parent)
    built, shown = false, false
    ForgetRows()
    shownHeader = {}
    colours, headerGradient, iconTint = nil, nil, nil
    fontEpoch = fontEpoch + 1
    local widgets = Api().Widgets

    band = CreateFrame("Frame", nil, parent)
    band:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
    band:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, 0)
    band:SetHeight(BAND_HEIGHT)
    -- The top corners are a rounded patch, so they stay inside the card's own corners; the
    -- tinted gradient starts under them.
    bandBg = band:CreateTexture(nil, "BACKGROUND")
    bandBg:SetPoint("TOPLEFT", band, "TOPLEFT", 0, -CORNER)
    bandBg:SetPoint("BOTTOMRIGHT", band, "BOTTOMRIGHT", 0, 0)
    coverBack = band:CreateTexture(nil, "ARTWORK", nil, -1)
    coverBack:SetSize(COVER, COVER)
    coverBack:SetPoint("TOPLEFT", band, "TOPLEFT", PAD, -BAND_PAD)
    cover = band:CreateTexture(nil, "ARTWORK")
    cover:SetPoint("CENTER", coverBack, "CENTER", 0, 0)

    -- Kind, name and meta stand on the cover's bottom edge, one above the other.
    local left = PAD + COVER + TEXT_GAP
    local metaY = BAND_PAD
    local nameY = metaY + META_HEIGHT + LINE_SPACE
    local kindY = nameY + NAME_HEIGHT + LINE_SPACE
    kindText = band:CreateFontString(nil, "OVERLAY")
    ns.Skin.Font(kindText, "small")
    kindText:SetJustifyH("LEFT")
    kindText:SetWordWrap(false)
    kindText:SetPoint("BOTTOMLEFT", band, "BOTTOMLEFT", left, kindY)
    kindText:SetPoint("BOTTOMRIGHT", band, "BOTTOMRIGHT", -PAD, kindY)
    kindText:SetHeight(KIND_HEIGHT)
    nameText = band:CreateFontString(nil, "OVERLAY")
    ns.Skin.Font(nameText, "display")
    nameText:SetJustifyH("LEFT")
    nameText:SetWordWrap(false)
    nameText:SetPoint("BOTTOMLEFT", band, "BOTTOMLEFT", left, nameY)
    nameText:SetPoint("BOTTOMRIGHT", band, "BOTTOMRIGHT", -PAD, nameY)
    nameText:SetHeight(NAME_HEIGHT)
    metaText = band:CreateFontString(nil, "OVERLAY")
    ns.Skin.Font(metaText, "body")
    metaText:SetJustifyH("LEFT")
    metaText:SetWordWrap(false)
    metaText:SetPoint("BOTTOMLEFT", band, "BOTTOMLEFT", left, metaY)
    metaText:SetPoint("BOTTOMRIGHT", band, "BOTTOMRIGHT", -PAD, metaY)
    metaText:SetHeight(META_HEIGHT)
    nameHit = CreateFrame("Button", nil, band)
    nameHit:SetAllPoints(nameText)
    nameHit:SetScript("OnEnter", OnNameEnter)
    nameHit:SetScript("OnLeave", OnLeaveTip)

    play = CreateFrame("Button", nil, parent)
    play:SetSize(PLAY_SIZE, PLAY_SIZE)
    play:SetPoint("TOPLEFT", band, "BOTTOMLEFT", PAD, -(PLAY_ROW - PLAY_SIZE) / 2)
    play:RegisterForClicks("LeftButtonUp")
    playIcon = play:CreateTexture(nil, "OVERLAY")
    playIcon:SetSize(PLAY_ICON, PLAY_ICON)
    playIcon:SetPoint("CENTER", play, "CENTER", 0, 0)
    ns.Skin.SetIcon(playIcon, "play")
    play:SetScript("OnClick", OnPlayClick)
    play:SetScript("OnEnter", OnPlayEnter)
    play:SetScript("OnLeave", OnLeaveTip)

    columnsRow = CreateFrame("Frame", nil, parent)
    columnsRow:SetPoint("TOPLEFT", parent, "TOPLEFT", TABLE_INSET, -BODY_TOP)
    columnsRow:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -TABLE_INSET, -BODY_TOP)
    columnsRow:SetHeight(COLUMNS_HEIGHT)
    numHead = columnsRow:CreateFontString(nil, "OVERLAY")
    ns.Skin.Font(numHead, "small")
    numHead:SetJustifyH("CENTER")
    numHead:SetPoint("LEFT", columnsRow, "LEFT", NUM_PAD, 0)
    numHead:SetWidth(NUM_WIDTH)
    numHead:SetText(ns.L.FULLPLAYER_COL_NUMBER)
    titleHead = columnsRow:CreateFontString(nil, "OVERLAY")
    ns.Skin.Font(titleHead, "small")
    titleHead:SetJustifyH("LEFT")
    titleHead:SetPoint("LEFT", columnsRow, "LEFT", TEXT_LEFT, 0)
    titleHead:SetText(ns.L.FULLPLAYER_COL_TITLE)
    lengthHead = columnsRow:CreateFontString(nil, "OVERLAY")
    ns.Skin.Font(lengthHead, "small")
    lengthHead:SetJustifyH("RIGHT")
    -- Over the rows' length column: those end where the list's scroll bar gutter begins.
    lengthHead:SetPoint("RIGHT", columnsRow, "RIGHT", -(NUM_PAD + (Api().Panes.List.SCROLLBAR_GUTTER or 0)), 0)
    lengthHead:SetWidth(LENGTH_WIDTH)
    lengthHead:SetText(ns.L.FULLPLAYER_COL_LENGTH)
    rule = columnsRow:CreateTexture(nil, "BORDER")
    widgets.SetHairline(rule, "h", 1)
    rule:SetPoint("BOTTOMLEFT", columnsRow, "BOTTOMLEFT", 0, 0)
    rule:SetPoint("BOTTOMRIGHT", columnsRow, "BOTTOMRIGHT", 0, 0)
    columnsRow:Hide()

    list = Api().Panes.List.Create(parent, {
        rowHeight = ROW_HEIGHT,
        getData = GetData,
        getEmptyText = GetEmptyText,
        emptyText = "",
        getViewKey = GetViewKey,
        renderRow = RenderRow,
        isClickable = IsClickable,
        onClick = function() end, -- a single click does nothing
        onLastVisible = OnLastVisible,
        timed = true,
    })
    list:SetPoint("TOPLEFT", parent, "TOPLEFT", TABLE_INSET, -(BODY_TOP + COLUMNS_HEIGHT))
    list:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -TABLE_INSET, TABLE_INSET)
    built = true
end

function List.Theme(theme)
    if not built then return end
    colours = ns.Skin.Colours(theme)
    headerGradient = BandGradient(colours)
    iconTint = theme.buttonIcon
    fontEpoch = fontEpoch + 1
    ns.Skin.Font(kindText, "small")
    ns.Skin.Font(nameText, "display")
    ns.Skin.Font(metaText, "body")
    ns.Skin.Font(numHead, "small")
    ns.Skin.Font(titleHead, "small")
    ns.Skin.Font(lengthHead, "small")
    PaintColours()
    shownHeader = {} -- the cover takes the new tint
    -- A hidden page is painted when it is shown, not now: a refresh reports visible rows.
    if shown and shownStatus then
        PaintHeader()
        list:Refresh(true)
    end
end

function List.Layout() end -- the band and the table follow the panel's anchors

function List.Show(address)
    if not built then return end
    shown = true
    shownAt = _G.GetTime and GetTime() or 0
    current.kind, current.item = address and address.kind, address and address.item
    source = SOURCES[current.kind] or SOURCES.list
    shownStatus = nil -- the first paint after this builds the rows and reports what is visible
    shownHeader = {}
end

function List.Hide()
    shown = false
    if not built then return end
    -- A hidden page holds no rows: the next show paints them again.
    ForgetRows()
    ns.Page.ReportViewRows("list", 0)
    if GameTooltip then
        local owner = GameTooltip:GetOwner()
        if owner == play or owner == nameHit then GameTooltip:Hide() end
    end
end

function List.Paint(changed, state, _, status, view)
    if not built then return end
    local all = changed == nil
    if not (all or PageList.ShouldRepaint(changed, current.kind) or status ~= shownStatus) then return end
    lastStatus = status
    PaintHeader()
    PaintPlayButton()
    local showRows = status == "rows" or status == "held"
    columnsRow:SetShown(showRows)
    -- A rebuild of the list (new data provider, scroll position kept by key) unless the only
    -- thing that moved is the pictures of songs of the very list on show: those are patched into
    -- the rows in place and only the rows on screen that changed are drawn again.
    local force = all or status ~= shownStatus
    if showRows then
        playing.title, playing.artist = state.title, state.artist
        local same = rowsCache.status == status and rowsCache.loading == view.loading
            and rowsCache.failed == view.failed and rowsCache.total == view.total
        local rows, patched = Api().Panes.List.UpdateDisplay(rowsCache, view, same,
            source.CacheKey(state, current), BuildRows)
        rowsCache.status, rowsCache.loading, rowsCache.failed, rowsCache.total =
            status, view.loading, view.failed, view.total
        if rows ~= model then
            force = true
        elseif rowsCache.title ~= state.title or rowsCache.artist ~= state.artist then
            patched = PatchPlaying(rows, state.title, state.artist, patched)
        end
        rowsCache.title, rowsCache.artist = state.title, state.artist
        local room = view.songArt == true
        if room ~= shownRoom then
            shownRoom = room
            titleHead:ClearAllPoints()
            titleHead:SetPoint("LEFT", columnsRow, "LEFT", PageList.TextLeft(room), 0)
        end
        model, pendingChanged = rows, patched
    else
        model, pendingChanged = EMPTY, nil
        force = true
    end
    shownStatus = status
    list:Refresh(force)
    pendingChanged = nil
    if showRows and ns.Timing and ns.Timing.IsOn() then
        ns.Timing.Flag("rows", #model)
        ns.Timing.Mark("rows")
    end
end

ns.Page.Register("list", List)
ns.Page.Register("searchList", List)
PageList.Page = List
