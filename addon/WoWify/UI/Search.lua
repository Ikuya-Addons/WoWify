-- UI/Search.lua -- the Search window: a text box over a list of results (songs,
-- artists, albums and playlists), in a window of its own like the Playlists
-- window (UI/Browser.lua), whose pure placement helpers, row drawing and art
-- pre-load holder it reuses. What is asked and held lives in Link/Search.lua;
-- this file is the window and the pure decisions around it (tests/search_ui_spec.lua).
--
-- The window is a child of the player's panel, so it hides with it and takes its
-- scale and strata. It is placed on its own: dragged by its header, the place
-- saved in the player's profile (profile.searchPosition = { x, y }, the same
-- record as the Playlists window's), and with none saved it opens beside the
-- player on the side with room, off the Playlists window when that one is open.
-- Built lazily on the first Show.
--
-- Clicking: a song plays now; an album or playlist opens its songs in the same
-- window (header strip: Back, the name, Play); an artist opens the artist's page
-- as a new result set (Back returns). Right click on a song offers Play now and
-- Add to queue. While a song is picked for a Listen Along session (the Playlists
-- window in pick mode) a song row shows the two pick buttons of that window
-- instead, a click on one chooses the song, and there is no menu.
--
-- Under the box a dropdown (UI/Suggest.lua) offers recent searches, the player's
-- playlists and albums and Spotify's results for the text typed; this file only
-- supplies its lines (Search.SuggestLines) and what a picked line does
-- (Search.SuggestAction). The Spotify lines are the results of the search already
-- run as the player types; the dropdown asks for nothing of its own.
--
-- CONTROLLER: typing uses the game's own edit box, which a gamepad cannot drive
-- except through the game's own text entry; the right-click menu is mouse only
-- (the Queue tab's has the same limit). Rows are clickable list rows like the
-- Playlists window's, which is what a controller reaches. Recorded limit.

local _, ns = ...

local Search = {}
ns.Search = Search

local CONTROL_HEIGHT = 22
local SEARCH_ICON_SIZE = 12 -- the magnifying glass in the search button
local ROW_PADDING = 6

-- ============================================================================
-- Pure helpers (headlessly tested -- tests/search_ui_spec.lua)
-- ============================================================================

-- Search.HeadingText(kind, depth) -> the heading over a run of rows of `kind`.
-- Songs on an artist's page (depth 1) are that artist's top songs, and the
-- artists there are the ones listeners of that artist also like.
function Search.HeadingText(kind, depth)
    local P = ns.Link.Protocol
    local onArtistPage = (depth or 0) > 0
    if kind == P.ROW_SONG then
        return onArtistPage and ns.L.WOWIFY_SEARCH_TOP_SONGS or ns.L.WOWIFY_SEARCH_SONGS
    end
    if kind == P.ROW_ARTIST then
        return onArtistPage and ns.L.WOWIFY_SEARCH_RELATED_ARTISTS or ns.L.WOWIFY_SEARCH_ARTISTS
    end
    if kind == P.ROW_ALBUM then return ns.L.WOWIFY_SEARCH_ALBUMS end
    if kind == P.ROW_SINGLE then return ns.L.WOWIFY_SEARCH_SINGLES end
    if kind == P.ROW_COMPILATION then return ns.L.WOWIFY_SEARCH_COMPILATIONS end
    if kind == P.ROW_APPEARS_ON then return ns.L.WOWIFY_SEARCH_APPEARS_ON end
    return ns.L.WOWIFY_SEARCH_PLAYLISTS
end

-- Search.HeaderKind(view) -> "detail" | "line" | nil: the strip over the list.
-- An opened list gets the tall header (cover, name, a line about it, Play), an
-- artist's page the one line (Back and the artist's name), anything else none.
function Search.HeaderKind(view)
    if type(view) ~= "table" then return nil end
    if view.mode == "detail" then return "detail" end
    if view.mode == "results" and view.canGoBack then return "line" end
    return nil
end

-- Search.BuildRows(view) -> display rows for ns.Panes.List, from a
-- Link.Search.View. Results carry a heading before each run of one kind:
--   { type = "header", text }
--   { type = "index", search = true, item, kind, name, sub, count, art }
--     `item` is the 0-based row of the result set; the Playlists window's row
--     drawing handles it (cover from the row's sheet, two lines, a song's length)
--   { type = "track", track, title, artist, duration, art, cell, room }   a song of an
--     opened list; `art` and `cell` name its picture, `room` keeps its square while the
--     list has pictures
--   { type = "loading" } / { type = "failed" }          status rows after the rows
-- Nothing at all when there are no rows: the empty text says why.
function Search.BuildRows(view)
    local out = {}
    if type(view) ~= "table" then return out end
    local rows = view.rows or {}
    if view.mode == "detail" then
        local room = view.songArt == true
        for i = 1, #rows do
            local r = rows[i]
            out[#out + 1] = { type = "track", track = i - 1, title = r.title, artist = r.artist,
                duration = r.duration, art = r.art, cell = r.cell, room = room }
        end
    elseif view.mode == "results" then
        -- A mixed set (Spotify's best-match order) has one heading before its first row.
        local previous
        local mixed = view.mixed == true and (view.depth or 0) == 0
        for i = 1, #rows do
            local r = rows[i]
            if mixed then
                if i == 1 then out[1] = { type = "header", text = ns.L.WOWIFY_SEARCH_TOP_RESULTS } end
            elseif r.kind ~= previous then
                previous = r.kind
                out[#out + 1] = { type = "header", text = Search.HeadingText(r.kind, view.depth) }
            end
            out[#out + 1] = { type = "index", search = true, item = i - 1, kind = r.kind, name = r.name,
                sub = r.sub, count = r.count, art = r.art, cell = r.cell }
        end
    else
        return out
    end
    if #out > 0 then
        if view.failed then
            out[#out + 1] = { type = "failed" }
        elseif view.loading then
            out[#out + 1] = { type = "loading" }
        end
    end
    return out
end

-- Search.RowAction(data, picking) -> "choose" | "play" | "artist" | "open" | nil
--
-- What a left click on a display row does. A song plays, or while a song is
-- being picked for a Listen Along session is chosen from through the pick buttons
-- on its row; an artist's page, an album or a playlist opens as ever.
function Search.RowAction(data, picking)
    if type(data) ~= "table" then return nil end
    local P = ns.Link.Protocol
    if data.type == "track" or (data.type == "index" and data.kind == P.ROW_SONG) then
        return picking and "choose" or "play"
    end
    if data.type == "index" then
        return data.kind == P.ROW_ARTIST and "artist" or "open"
    end
    return nil
end

-- Search.WantsSpotify(state, typed, asYouType) -> whether Spotify's lines are
-- worth waiting for under the box (Link.Suggest.Wanted: a search for the text is
-- still on its way).
function Search.WantsSpotify(state, typed, asYouType)
    if type(state) ~= "table" then return false end
    return ns.Link.Suggest.Wanted(ns.Link.Search.Live(state), typed, asYouType, state.canSearch)
end

-- Search.SuggestLines(state, typed, opts) -> the lines under the box
-- (Link.Suggest's). `typed` is the unescaped box text; opts = { asYouType,
-- gaveUp, picking, recents }. Nothing while the player cannot search. The Spotify
-- lines are the result rows of the search already shown, and only for the text
-- now typed. While a song is being picked its lines are left out: they would have
-- to play, and the dropdown has no pick buttons.
function Search.SuggestLines(state, typed, opts)
    if type(state) ~= "table" or state.canSearch ~= true then return {} end
    opts = opts or {}
    local P = ns.Link.Protocol
    local skip = opts.picking and { [P.ROW_SONG] = true } or nil
    local wanted = Search.WantsSpotify(state, typed, opts.asYouType)
    return ns.Link.Suggest.Build({
        typed = typed,
        recents = opts.recents,
        libraryRows = state.library and state.library.rows or nil,
        spotify = ns.Link.Suggest.SpotifyInput(ns.Link.Search.Live(state), typed, wanted, opts.gaveUp, skip),
    })
end

-- Search.SuggestAction(line, picking) -> { run, text | item } | nil
-- What picking a line does: run "term" searches the saved text, "library" opens
-- the list in the Playlists window, and a Spotify line is the click on its result
-- row ("play", "artist" or "open"; "choose" never runs from here).
function Search.SuggestAction(line, picking)
    if type(line) ~= "table" then return nil end
    if line.type == "recent" then
        return { run = "term", text = line.text }
    elseif line.type == "library" then
        return { run = "library", item = line.item }
    elseif line.type == "spotify" then
        local run = Search.RowAction({ type = "index", kind = line.kind, item = line.item }, picking)
        return { run = run, item = line.item }
    end
    return nil
end

-- Search.MenuOffered(data, picking) -> whether a right click on a row opens the
-- Play now / Add to queue menu: on a song, never while picking.
function Search.MenuOffered(data, picking)
    if picking then return false end
    local action = Search.RowAction(data, false)
    return action == "play"
end

-- Search.EmptyText(view) -> what the list says while it has no rows. Pipes in
-- what the user typed are doubled so the client prints them as typed.
function Search.EmptyText(view)
    local L = ns.L
    view = view or {}
    if view.mode == "none" then return L.WOWIFY_SEARCH_NO_EXTENSION end
    if view.mode == "idle" or view.mode == nil then return L.WOWIFY_SEARCH_IDLE end
    if view.failed then return L.WOWIFY_SEARCH_FAILED end
    if view.loading then return L.WOWIFY_SEARCH_LOADING end
    if view.mode == "detail" then return L.WOWIFY_PANE_PLAYLISTS_LIST_EMPTY end
    if view.empty then
        return L.WOWIFY_SEARCH_NONE:format((tostring(view.query or ""):gsub("|", "||")))
    end
    return ""
end

-- Search.ActionOutcome(action, isSong, before, now, elapsed) -> what a play or
-- queue click came to, from what the state said at the click (`before`) and says
-- now, `elapsed` seconds later (each { queueRev, track }):
--   "added" | "not_added"      Add to queue: the queue's revision moved within
--                              QUEUE_CHECK_SECONDS, or did not
--   "started" | "not_started"  Play now on a song: the playing track changed
--                              within PLAY_CHECK_SECONDS, or did not
--   "wait"                     not yet decided
--   "unknown"                  nothing to judge it by (no queue source, a list)
-- The companion refuses silently (a stale set, no support); this is the only sign.
Search.QUEUE_CHECK_SECONDS = 3
Search.PLAY_CHECK_SECONDS = 4

function Search.ActionOutcome(action, isSong, before, now, elapsed)
    local P = ns.Link.Protocol
    if action == P.SEARCH_ACT_QUEUE then
        if (before.queueRev or 0) == 0 then return "unknown" end
        if now.queueRev ~= before.queueRev then return "added" end
        return elapsed >= Search.QUEUE_CHECK_SECONDS and "not_added" or "wait"
    end
    if action == P.SEARCH_ACT_PLAY and isSong then
        if now.track ~= before.track then return "started" end
        return elapsed >= Search.PLAY_CHECK_SECONDS and "not_started" or "wait"
    end
    return "unknown"
end

-- Search.ChoosePlacement(left, right, top, screenWidth, width, height, gap, taken)
--   -> "RIGHT" | "LEFT", "TOP" | "BOTTOM"
--
-- Where the window opens beside the player. Alone: the Playlists window's rule
-- (the right when it fits, else the left; lined up with the player's top unless
-- that runs off the bottom). With the Playlists window beside the player
-- (`taken` = { side, edge }): the other side when it fits there, else the same
-- side on the opposite edge (below it as far as the screen allows). All values
-- share the player's scaled coordinate space.
function Search.ChoosePlacement(left, right, top, screenWidth, width, height, gap, taken)
    local Browser = ns.Browser
    local side, edge = Browser.Side(left, right, screenWidth, width, gap), Browser.Edge(top, height)
    if type(taken) ~= "table" then return side, edge end
    local other = taken.side == "RIGHT" and "LEFT" or "RIGHT"
    local known = type(left) == "number" and type(right) == "number" and type(screenWidth) == "number"
    gap = type(gap) == "number" and gap or 0
    local fits
    if not known then
        fits = true
    elseif other == "RIGHT" then
        fits = right + gap + width <= screenWidth
    else
        fits = left - gap - width >= 0
    end
    if fits then return other, edge end
    return taken.side, taken.edge == "TOP" and "BOTTOM" or "TOP"
end

-- ============================================================================
-- The window
-- ============================================================================

local window, body, windowHeader, list, inputRow, box, clearButton, searchButton, hint
local dd -- the suggestion dropdown under the box
local notice -- { layer, bg, text }
local side, edge = "RIGHT", "TOP"
local typingSeq, noticeSeq, actionSeq = 0, 0, 0
local ACTION_POLL_SECONDS = 0.5

local function Link() return ns.Link.Search end
local function Metrics() return ns.Browser.Metrics() end

local function Host()
    return ns.Player and ns.Player.GetFrame and ns.Player.GetFrame() or nil
end

local function SavedRecord()
    local profile = ns.Player and ns.Player.GetProfile and ns.Player.GetProfile() or nil
    return profile and profile.searchPosition or nil
end

local function RelativeScale()
    local own, screen = window:GetEffectiveScale(), UIParent:GetEffectiveScale()
    if type(own) == "number" and type(screen) == "number" and screen > 0 and own > 0 then
        return own / screen
    end
    return 1
end

local function Anchor(which, whichEdge)
    local host = Host()
    if not (window and host) then return end
    side = which
    edge = whichEdge or edge
    local gap = ns.Themes.Current().spacing
    window:ClearAllPoints()
    if which == "LEFT" then
        window:SetPoint(edge .. "RIGHT", host, edge .. "LEFT", -gap, 0)
    else
        window:SetPoint(edge .. "LEFT", host, edge .. "RIGHT", gap, 0)
    end
end

local function ApplySaved()
    local m = Metrics()
    local x, y = ns.Browser.SavedToOffset(SavedRecord(), m.windowWidth, m.windowHeight,
        RelativeScale(), UIParent:GetWidth(), UIParent:GetHeight())
    if x == nil then return false end
    window:SetClampedToScreen(false)
    window:ClearAllPoints()
    window:SetPoint("CENTER", UIParent, "CENTER", x, y)
    window:SetClampedToScreen(true)
    return true
end

local function SavePosition()
    local profile = ns.Player and ns.Player.GetProfile and ns.Player.GetProfile() or nil
    if not (window and profile) then return end
    local saved = ns.Browser.RectToSaved(window:GetLeft(), window:GetBottom(), window:GetRight(),
        window:GetTop(), RelativeScale(), UIParent:GetWidth(), UIParent:GetHeight())
    if saved then profile.searchPosition = saved end
end

local function Place()
    if not ApplySaved() then Anchor(side, edge) end
end

-- Places the window again: where the user left it, else beside the player, off
-- the Playlists window if that is beside it too. Called when it is shown, after
-- the player moved or was rescaled, and after a reset.
function Search.Reposition()
    local host = Host()
    if not (window and host and window:IsShown()) then return end
    if ApplySaved() then return end
    local m = Metrics()
    local screen = UIParent:GetWidth()
    local uiScale, hostScale = UIParent:GetEffectiveScale(), host:GetEffectiveScale()
    if type(screen) == "number" and type(uiScale) == "number" and type(hostScale) == "number" and hostScale > 0 then
        screen = screen * uiScale / hostScale
    end
    local takenSide, takenEdge = ns.Browser.OccupiedSide()
    Anchor(Search.ChoosePlacement(host:GetLeft(), host:GetRight(), host:GetTop(), screen, m.windowWidth,
        m.windowHeight, ns.Themes.Current().spacing,
        takenSide and { side = takenSide, edge = takenEdge } or nil))
end

-- Forgets the saved position (with the other windows', from the settings).
function Search.ResetPosition()
    local profile = ns.Player and ns.Player.GetProfile and ns.Player.GetProfile() or nil
    if profile then profile.searchPosition = nil end
    if window and window:IsShown() then Search.Reposition() end
end

function Search.SetLocked(locked)
    if windowHeader then windowHeader:SetDragEnabled(not locked) end
end

local function RefreshPlayerTabs()
    if ns.Player and ns.Player.RefreshTabs then ns.Player.RefreshTabs() end
end

-- ---- The short notice over the foot of the list ------------------------------

local function ShowNotice(text)
    if not notice then return end
    local theme = ns.Themes.Current()
    notice.bg:SetColorTexture(theme.barBg.r, theme.barBg.g, theme.barBg.b, theme.barBg.a)
    notice.text:SetText(text)
    notice.layer:Show()
    noticeSeq = noticeSeq + 1
    local mine = noticeSeq
    C_Timer.After(Metrics().noticeSeconds, function()
        if noticeSeq == mine then notice.layer:Hide() end
    end)
end

-- ---- Doing things -------------------------------------------------------------

local function SettingAsYouType()
    return Link().AsYouTypeOn(ns.db)
end

-- UNVERIFIED: that EditBox:GetText() returns a typed "|" as "||" (the wiki's
-- EditBox:GetText page says so); the text is read back with that undone.
local BOX_ESCAPES_PIPES = true

local function BoxText()
    return Link().Unescape(box:GetText(), BOX_ESCAPES_PIPES)
end

local function Submit(text, typed)
    typingSeq = typingSeq + 1
    local ok = Link().Submit(text, BOX_ESCAPES_PIPES, typed)
    -- Typing alone never shows a notice: only a search the player asked for does.
    if not ok and not typed then ShowNotice(ns.L.WOWIFY_SEARCH_SEND_FAILED) end
    return ok
end

-- A search the player asked for (Enter, the search button, a click on a saved
-- term): sent, and remembered when it really went out. The typing timer, the
-- clear button and the Spotify and library lines do not come through here.
local function RunSearch(text)
    local ok = Submit(text, false)
    local Recents = ns.Link.Recents
    if Recents and Recents.ShouldRecord(ns.State.Get().canSearch, ok, false) then
        Recents.Record(Link().Unescape(text, BOX_ESCAPES_PIPES))
    end
end

local function ActionSnapshot()
    local state = ns.State.Get()
    return { queueRev = state.queueRev or 0, track = tostring(state.title) .. "\1" .. tostring(state.artist) }
end

local ACTION_NOTICE = {
    added = "WOWIFY_SEARCH_ADDED",
    not_added = "WOWIFY_SEARCH_NOT_ADDED",
    not_started = "WOWIFY_SEARCH_NOT_STARTED",
}

-- After a play or queue command went out: says whether Spotify did it. Polled
-- with a timer, dropped when a newer click comes or the window hides.
local function WatchAction(action, isSong)
    actionSeq = actionSeq + 1
    local mine = actionSeq
    local before, startedAt = ActionSnapshot(), GetTime()
    local function Check()
        if mine ~= actionSeq or not (window and window:IsShown()) then return end
        local result = Search.ActionOutcome(action, isSong, before, ActionSnapshot(), GetTime() - startedAt)
        if result == "wait" then
            C_Timer.After(ACTION_POLL_SECONDS, Check)
        elseif ACTION_NOTICE[result] then
            ShowNotice(ns.L[ACTION_NOTICE[result]])
        end
    end
    C_Timer.After(ACTION_POLL_SECONDS, Check)
end

-- Starts `action` on result row `item` (or song `track` of its list), unless
-- this player follows a Listen Along host: then the reason is said instead (the
-- Playlists window's sentence). `isSong` is whether the target is one song.
local function PlayRow(item, track, action, isSong)
    local blocked = ns.Browser.PlayBlocked()
    if blocked then
        ShowNotice(ns.Browser.BlockedNotice(blocked))
        return
    end
    local ok, why = Link().Play(item, track, action)
    if not ok then
        -- A click on rows that were only a picture (a typing session was live): the list
        -- reloads, and there is nothing to report.
        if why == nil or why ~= Link().STALE then ShowNotice(ns.L.WOWIFY_SEARCH_SEND_FAILED) end
        return
    end
    WatchAction(action, isSong)
end

local function Picking()
    return ns.Browser.IsPicking()
end

-- The row's own address in a play command: result row `item`, and a song of an
-- opened list as `track`; a song row of the results is itself.
local chooseSeq = 0 -- the pick button last clicked; an older answer is dropped

local function Address(data)
    if data.type == "track" then
        local open = ns.State.Get().search and ns.State.Get().search.open
        return open and open.item or 0, data.track
    end
    return data.item, nil
end

-- Picking a song for a Listen Along session: the pick button under the pointer
-- says play now or add to queue, the song's id is asked for, and the Playlists
-- window's pick takes it from there. KNOWN LIMIT: the buttons are reached by the
-- mouse only, as in the Playlists window.
local function ChooseSong(data, row)
    local zone = ns.Browser.PickZoneFor(row)
    if not zone then return end
    local mode = zone == "play" and "now" or "queue"
    local item, track = Address(data)
    chooseSeq = chooseSeq + 1
    local mine = chooseSeq
    -- Titles come with the escape character doubled; the session doubles it again.
    local title = (data.title or data.name or ""):gsub("||", "|")
    local artist = (data.artist or data.sub or ""):gsub("||", "|")
    Link().TrackID(item, track, function(id, why)
        if chooseSeq ~= mine or not Picking() or (why ~= nil and why == Link().STALE) then return end
        local sentence = ns.Browser.Choose(id, title, artist, mode)
        if sentence then ShowNotice(sentence) end
    end)
end

-- What a left click on a result row does, for the list and for the dropdown.
local function RunRowAction(action, data, row)
    if action == "choose" then
        ChooseSong(data, row)
    elseif action == "play" then
        local item, track = Address(data)
        PlayRow(item, track, ns.Link.Protocol.SEARCH_ACT_PLAY, true)
    elseif action == "artist" then
        Link().OpenArtist(data.item)
    elseif action == "open" then
        Link().Open(data.item)
    end
end

local function OnRowClick(data, _, row)
    RunRowAction(Search.RowAction(data, Picking()), data, row)
end

-- A line of the dropdown was picked (click or Enter).
local function OnSuggestPick(line)
    local action = Search.SuggestAction(line, Picking())
    if not action then return end
    if action.run == "term" then
        if dd then dd:Close() end -- the box text is about to be set by code
        box:SetText(ns.Suggest.Escaped(action.text))
        RunSearch(box:GetText())
    elseif action.run == "library" then
        -- The Search window has no library view: the Playlists window shows it,
        -- as a click on its own row does.
        ns.Link.Library.Open(action.item)
        ns.Browser.Show()
        ns.Link.Session.Poke()
    elseif action.run ~= "choose" then
        -- The line came from the set the companion holds for the dropdown: that
        -- set becomes the window's before the row's action acts on it.
        Link().Promote()
        RunRowAction(action.run, { type = "index", item = action.item }, nil)
    end
    box:ClearFocus()
end

-- Right click on a song: the game's context menu (the API the Queue tab's menu
-- uses). Mouse only. UNVERIFIED: nothing beyond what UI/Player.lua's menu uses.
local function OnRowRightClick(data, _, row)
    if not Search.MenuOffered(data, Picking()) then return end
    if not (MenuUtil and MenuUtil.CreateContextMenu and MenuUtil.CreateButton) then return end
    local P = ns.Link.Protocol
    local item, track = Address(data)
    MenuUtil.CreateContextMenu(row, function(_, root)
        root:Insert(MenuUtil.CreateButton(ns.L.WOWIFY_SEARCH_MENU_PLAY, function()
            PlayRow(item, track, P.SEARCH_ACT_PLAY, true)
        end))
        root:Insert(MenuUtil.CreateButton(ns.L.WOWIFY_SEARCH_MENU_QUEUE, function()
            PlayRow(item, track, P.SEARCH_ACT_QUEUE, true)
        end))
    end)
end

local function IsRowClickable(data)
    return data ~= nil and (data.type == "index" or data.type == "track")
end

-- ---- What the list shows --------------------------------------------------------

local EMPTY_ROWS = {}
local cache = {}

local function CurrentView()
    return Link().View(ns.State.Get())
end

-- Display rows for the current view. The pane repaints on a new table, so the
-- same one is handed back until the view really changes.
local function GetData()
    local view = CurrentView()
    if view.mode == "none" or view.mode == "idle" then return EMPTY_ROWS end
    local c = cache
    local same = c.mode == view.mode and c.loading == view.loading and c.failed == view.failed
        and c.depth == view.depth
    -- The list shown, as a number (no string is built on a state change).
    local s = ns.State.Get().search
    local open = s and s.open
    local key = s and ((s.rev or 0) * 65536 + (open and (tonumber(open.item) or 0) + 1 or 0)) or 0
    local rows, changed = ns.Panes.List.UpdateDisplay(c, view, same, key, Search.BuildRows)
    c.mode, c.loading, c.failed, c.depth = view.mode, view.loading, view.failed, view.depth
    return rows, changed
end

-- Search.DisplayRows() -> rows, changed: what the pane is given (see
-- ns.Panes.List.UpdateDisplay).
Search.DisplayRows = GetData

local function GetViewKey()
    local s = ns.State.Get().search
    if not s then return "none" end
    return tostring(s.rev or 0) .. ":" .. tostring(s.open and s.open.item or "results")
end

-- Search.OnLastVisible(index, data, height): the last display row on screen and
-- the list's height (0 when unknown). Reported under this window's own name.
function Search.OnLastVisible(index, data, height)
    local rowHeight = Metrics().rowHeight
    if type(height) == "number" and height >= rowHeight then
        Link().SetViewRows(math.ceil(height / rowHeight))
    end
    Link().SetLastVisible(ns.Panes.List.LoadedRowsUpTo(data, index), "search")
end

local function OnLastVisible(index, data)
    Search.OnLastVisible(index, data, list and list.ScrollBox and list.ScrollBox:GetHeight() or 0)
end

-- ---- The header strip of an opened list or an artist's page ------------------------

-- The strip holds two layouts, one shown at a time (Search.HeaderKind): an
-- opened list's tall header, built by the Playlists window's own builder, and an
-- artist's page's one line: Back and the artist's name.
local function BuildLine(line)
    line.Back = ns.Widgets.CreateIconButton(line, {
        icon = { glyph = ns.L.WOWIFY_UI_BACK_GLYPH },
        tooltip = ns.L.WOWIFY_SEARCH_BACK_TIP,
        onClick = function() Link().Back() end,
    })
    line.Back:SetPoint("LEFT", line, "LEFT", 0, 0)
    local m = Metrics()
    line.Name = ns.Widgets.CreateLabel(line, "body")
    line.Name:SetPoint("LEFT", line.Back, "RIGHT", m.stripGap, 0)
    line.Name:SetPoint("RIGHT", line, "RIGHT", -m.scrollbarGutter, 0)
    line.Name:SetHeight(m.headerStripHeight)
end

local function BuildHeaderStrip(strip)
    strip.Detail = CreateFrame("Frame", nil, strip)
    strip.Detail:SetAllPoints(strip)
    ns.Browser.BuildDetailHeader(strip.Detail, {
        onBack = function() Link().Back() end,
        onPlay = function()
            local open = ns.State.Get().search and ns.State.Get().search.open
            if open then PlayRow(open.item, nil, ns.Link.Protocol.SEARCH_ACT_PLAY, false) end
        end,
        backTip = ns.L.WOWIFY_SEARCH_BACK_TIP,
        playTip = ns.L.WOWIFY_SEARCH_PLAY_TIP,
    })
    strip.Line = CreateFrame("Frame", nil, strip)
    strip.Line:SetAllPoints(strip)
    BuildLine(strip.Line)
end

local function UpdateLine(line, view)
    local name = view.name or ""
    local width = line.Name:GetWidth()
    if type(width) == "number" and width > 0 then
        local key = name .. ":" .. width
        if line.shownName ~= key then
            line.shownName = key
            line.Name:SetTextTruncated(name)
        end
    elseif line.shownName ~= name then
        line.shownName = name
        line.Name:SetText(name)
    end
end

local function UpdateHeaderStrip(strip)
    local view = CurrentView()
    local kind = Search.HeaderKind(view)
    strip.Detail:SetShown(kind == "detail")
    strip.Line:SetShown(kind == "line")
    if kind == "detail" then
        local state = ns.State.Get()
        local open = state.search and state.search.open
        local row = open and state.search.rows[open.item + 1]
        ns.Browser.UpdateDetailHeader(strip.Detail, {
            open = open,
            artFile = row and row.art or nil, -- a cover that has not arrived shows none
            artCell = row and row.cell or nil,
            cellItem = open and open.item or nil,
            playShown = true, -- an opened list has songs to start from the top
            liked = false,
        })
    elseif kind == "line" then
        UpdateLine(strip.Line, view)
    end
end

local function HeaderShown()
    return Search.HeaderKind(CurrentView()) ~= nil
end

-- The strip's height: the tall header's for an opened list, one line's for an
-- artist's page.
local function HeaderHeightNow()
    local m = Metrics()
    return Search.HeaderKind(CurrentView()) == "detail" and m.detailHeaderHeight or m.headerStripHeight
end

-- ---- The text box -------------------------------------------------------------------

-- Four one-pixel lines around `frame`, as the Listen Along window's text boxes
-- have them.
local function MakeBorder(frame)
    local border = {}
    local function Line(axis, a, b)
        local line = frame:CreateTexture(nil, "BORDER")
        ns.Widgets.SetHairline(line, axis, 1)
        line:SetPoint(a, frame, a, 0, 0)
        line:SetPoint(b, frame, b, 0, 0)
        border[#border + 1] = line
    end
    Line("h", "TOPLEFT", "TOPRIGHT")
    Line("h", "BOTTOMLEFT", "BOTTOMRIGHT")
    Line("w", "TOPLEFT", "BOTTOMLEFT")
    Line("w", "TOPRIGHT", "BOTTOMRIGHT")
    return border
end

local function UpdateInput()
    local text = box:GetText() or ""
    hint:SetShown(text == "" and not box:HasFocus())
    -- The search button sits beside the box and gives way only to a shown
    -- clear button.
    local clearing = text ~= ""
    if clearButton:IsShown() ~= clearing or not searchButton:GetPoint(1) then
        clearButton:SetShown(clearing)
        searchButton:ClearAllPoints()
        if clearing then
            searchButton:SetPoint("RIGHT", clearButton, "LEFT", -Metrics().stripGap, 0)
        else
            searchButton:SetPoint("RIGHT", inputRow, "RIGHT", -Metrics().scrollbarGutter, 0)
        end
    end
end

-- The box works only while the player can search; without the extension it is
-- inert and the list says why.
local function PaintBoxText(t)
    local c = ns.State.Get().canSearch == true and t.textBody or t.buttonIconDim
    box:SetTextColor(c.r, c.g, c.b, c.a)
end

local function ApplyEnabled()
    local can = ns.State.Get().canSearch == true
    box:EnableMouse(can)
    PaintBoxText(ns.Themes.Current())
    searchButton:SetButtonEnabled(can, ns.L.WOWIFY_SEARCH_NO_EXTENSION)
    if not can then
        if dd then dd:Close() end
        box:ClearFocus()
    end
end

local function OnTextChanged(_, userInput)
    UpdateInput()
    typingSeq = typingSeq + 1
    if userInput and ns.TimingOn then ns.Timing.Keystroke() end
    if userInput then
        local state = ns.State.Get()
        local text = BoxText()
        local live = Link().Live(state)
        local action = Link().AutoAction(SettingAsYouType(), text, live and live.query)
        -- Text too short to search changes nothing: the window keeps what it shows, the
        -- dropdown has no Spotify lines for it, and a focus loss puts the set back.
        if action == "submit" then
            local mine = typingSeq
            C_Timer.After(Link().AUTO_DELAY_SECONDS, function()
                if mine == typingSeq and window and window:IsShown() then
                    Submit(box:GetText(), true)
                end
            end)
        end
    end
    if dd then dd:OnTextChanged(userInput) end
end

-- The arrow keys of the dropdown; any other key stays with the box.
local function OnSuggestKey(_, key)
    if dd then dd:OnKey(key) end
end

local function BuildInput()
    inputRow = CreateFrame("Frame", nil, body)
    inputRow:SetHeight(CONTROL_HEIGHT)
    clearButton = ns.Widgets.CreateIconButton(inputRow, {
        icon = { glyph = ns.L.WOWIFY_UI_CLOSE_GLYPH },
        tooltip = ns.L.WOWIFY_SEARCH_CLEAR_TIP,
        onClick = function()
            if dd then dd:Close() end
            -- Clearing ends the typing session (Submit("") drops the dropdown's set),
            -- before the focus loss below could restore the window's.
            Submit("")
            box:SetText("")
            box:ClearFocus()
        end,
    })
    -- The same as Enter in the box, for the mouse.
    searchButton = ns.Widgets.CreateIconButton(inputRow, {
        -- The magnifying glass of the game's own search boxes.
        -- The glass is drawn up and left of the middle of its file.
        icon = { texture = "Interface/Common/UI-Searchbox-Icon", offsetX = 2, offsetY = -2 },
        iconSize = SEARCH_ICON_SIZE,
        tooltip = ns.L.WOWIFY_SEARCH_GO_TIP,
        onClick = function()
            if dd then dd:Close() end
            RunSearch(box:GetText())
            box:ClearFocus()
        end,
    })
    searchButton:SetSize(CONTROL_HEIGHT, CONTROL_HEIGHT)
    clearButton:SetSize(CONTROL_HEIGHT, CONTROL_HEIGHT)
    clearButton:SetPoint("RIGHT", inputRow, "RIGHT", -Metrics().scrollbarGutter, 0)
    clearButton:Hide()

    box = CreateFrame("EditBox", nil, inputRow)
    box:SetHeight(CONTROL_HEIGHT)
    box:SetPoint("LEFT", inputRow, "LEFT", 0, 0)
    box:SetPoint("RIGHT", searchButton, "LEFT", -Metrics().stripGap, 0)
    box:SetAutoFocus(false) -- never takes the keyboard by itself
    box:SetMaxBytes(ns.Link.Protocol.MAX_SEARCH_BYTES)
    box:SetTextInsets(ROW_PADDING, ROW_PADDING, 0, 0)
    local theme = ns.Themes.Current()
    ns.Themes.SetFont(box, theme, theme.fontSizeBody, "") -- a font before any text
    box.Bg = box:CreateTexture(nil, "BACKGROUND")
    box.Bg:SetAllPoints(box)
    box.Border = MakeBorder(box)
    hint = box:CreateFontString(nil, "OVERLAY")
    ns.Themes.SetFont(hint, theme, theme.fontSizeBody, "")
    hint:SetPoint("LEFT", box, "LEFT", ROW_PADDING, 0)
    hint:SetText(ns.L.WOWIFY_SEARCH_PLACEHOLDER)

    box:SetScript("OnEnterPressed", function(self)
        if dd and dd:OnEnter() then return end -- a lit line was picked
        RunSearch(self:GetText())
        self:ClearFocus()
    end)
    box:SetScript("OnEscapePressed", function(self)
        if dd and dd:OnEscape() then return end -- the first Escape only closes the list
        self:ClearFocus()
    end)
    box:SetScript("OnEditFocusGained", function()
        UpdateInput()
        if dd then dd:OnFocusGained() end
    end)
    box:SetScript("OnEditFocusLost", function()
        UpdateInput()
        -- A typing session that led nowhere: the window's own set is put back. A
        -- pick or Enter has promoted or searched already, so this does nothing then.
        -- Pressing the mouse on a line of the dropdown takes the focus before the
        -- line hears the press: the set that line belongs to is kept until the
        -- press has been handled, and put back a moment later if nothing picked it.
        typingSeq = typingSeq + 1
        if dd and dd:IsMouseOver() then
            C_Timer.After(0, function()
                if not box:HasFocus() then Link().Restore() end
            end)
        else
            Link().Restore()
        end
        if dd then dd:OnFocusLost() end
    end)
    box:SetScript("OnTextChanged", OnTextChanged)
    box:SetScript("OnKeyDown", OnSuggestKey)
    box:SetScript("OnArrowPressed", OnSuggestKey)

    ns.Widgets.AttachThemeAutoRestyle(inputRow, function(t)
        ns.Themes.SetFont(box, t, t.fontSizeBody, "")
        PaintBoxText(t)
        ns.Themes.SetFont(hint, t, t.fontSizeBody, "")
        hint:SetTextColor(t.textMuted.r, t.textMuted.g, t.textMuted.b, t.textMuted.a)
        box.Bg:SetColorTexture(t.barBg.r, t.barBg.g, t.barBg.b, t.barBg.a)
        for _, line in ipairs(box.Border) do
            line:SetColorTexture(t.buttonBorder.r, t.buttonBorder.g, t.buttonBorder.b, t.buttonBorder.a)
        end
        UpdateInput()
    end)
    UpdateInput()
end

local function BuildNotice()
    local layer = CreateFrame("Frame", nil, list)
    layer:SetFrameLevel(list:GetFrameLevel() + 20)
    layer:SetHeight(Metrics().noticeHeight)
    layer:SetPoint("BOTTOMLEFT", list, "BOTTOMLEFT", 0, 0)
    layer:SetPoint("BOTTOMRIGHT", list, "BOTTOMRIGHT", 0, 0)
    local bg = layer:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(layer)
    local text = ns.Widgets.CreateLabel(layer, "body")
    text:SetPoint("TOPLEFT", layer, "TOPLEFT", 0, 0)
    text:SetPoint("BOTTOMRIGHT", layer, "BOTTOMRIGHT", 0, 0)
    text:SetJustifyH("CENTER")
    layer:Hide()
    notice = { layer = layer, bg = bg, text = text }
end

local function EnsureBuilt()
    if window then return true end
    local host = Host()
    if not host then return false end
    local m = Metrics()

    window = ns.Widgets.CreatePanel(host, { width = m.windowWidth, height = m.windowHeight })
    window:Hide() -- build every child while it is not on screen, as the player does
    window:EnableMouse(true) -- clicks on the window must not fall through to the world
    ns.Widgets.StackWindow(window)
    window:SetClampedToScreen(true)
    local header = ns.Widgets.CreateHeader(window, ns.L.WOWIFY_TAB_SEARCH)
    header.OnDragStopped = function()
        SavePosition()
        ApplySaved()
    end
    windowHeader = header
    local player = ns.Player
    header:SetDragEnabled(not (player and player.IsLocked and player.IsLocked()))

    body = CreateFrame("Frame", nil, window)
    BuildInput() -- before the body's restyle below, which places it
    -- The dropdown is not built until there is something to show. Without the
    -- file (not listed in the TOC) the box works as before.
    if ns.Suggest and ns.Suggest.Create then
        dd = ns.Suggest.Create(window, {
            box = box,
            anchor = box,
            isEnabled = function() return ns.State.Get().canSearch == true end,
            wantsSpotify = function(typed)
                return Search.WantsSpotify(ns.State.Get(), typed, SettingAsYouType())
            end,
            getLines = function(typed, gaveUp)
                return Search.SuggestLines(ns.State.Get(), typed, {
                    asYouType = SettingAsYouType(),
                    gaveUp = gaveUp,
                    picking = Picking(),
                    recents = ns.Link.Recents.Get(),
                })
            end,
            onPick = OnSuggestPick,
            onRemove = function(line) ns.Link.Recents.Remove(line.text) end,
            onClear = function() ns.Link.Recents.Clear() end,
        })
    end
    ns.Widgets.AttachThemeAutoRestyle(body, function(theme)
        body:ClearAllPoints()
        body:SetPoint("TOPLEFT", window.Content, "TOPLEFT", 0, -(ns.Widgets.HeaderHeight(theme) + theme.spacing))
        body:SetPoint("BOTTOMRIGHT", window.Content, "BOTTOMRIGHT", 0, 0)
        inputRow:ClearAllPoints()
        inputRow:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
        inputRow:SetPoint("TOPRIGHT", body, "TOPRIGHT", 0, 0)
        if list then
            list:ClearAllPoints()
            list:SetPoint("TOPLEFT", body, "TOPLEFT", 0, -(CONTROL_HEIGHT + theme.spacing))
            list:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)
        end
        Place()
    end)

    list = ns.Panes.List.Create(body, {
        rowHeight = m.rowHeight,
        getData = GetData,
        renderRow = function(button, data, _, isFirstBind)
            ns.Browser.RenderRow(button, data, Picking(), isFirstBind)
        end,
        onClick = OnRowClick,
        onRightClick = OnRowRightClick,
        isClickable = IsRowClickable,
        getViewKey = GetViewKey,
        onLastVisible = OnLastVisible,
        timed = true,
        getEmptyText = function() return Search.EmptyText(CurrentView()) end,
        emptyText = ns.L.WOWIFY_SEARCH_IDLE,
        header = { height = m.detailHeaderHeight, heightFor = HeaderHeightNow, build = BuildHeaderStrip,
            update = UpdateHeaderStrip, isShown = HeaderShown },
    })
    local theme = ns.Themes.Current()
    list:ClearAllPoints()
    list:SetPoint("TOPLEFT", body, "TOPLEFT", 0, -(CONTROL_HEIGHT + theme.spacing))
    list:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)
    BuildNotice()

    -- The box follows whether the player can search while the window is open.
    local unsubscribe, unsubscribeNotice
    local seenNotice = 0
    window:HookScript("OnShow", function()
        Search.Reposition()
        RefreshPlayerTabs()
        ApplyEnabled()
        if not unsubscribe then
            unsubscribe = ns.State.Subscribe("canSearch", ApplyEnabled)
        end
        if not unsubscribeNotice then
            seenNotice = ns.State.Get().searchNotice or 0
            -- A search command that was lost: the search fell back (Link/Search.lua).
            unsubscribeNotice = ns.State.Subscribe("searchNotice", function(_, state)
                if (state.searchNotice or 0) > seenNotice then ShowNotice(ns.L.WOWIFY_SEARCH_FAILED) end
                seenNotice = state.searchNotice or 0
            end)
        end
    end)
    -- The box never keeps the keyboard while the window is hidden, and a search
    -- waiting on a typing pause is dropped.
    window:HookScript("OnHide", function()
        RefreshPlayerTabs()
        typingSeq = typingSeq + 1
        actionSeq = actionSeq + 1 -- a play or queue check still waiting is dropped
        if dd then dd:Close() end
        box:ClearFocus()
        Link().Restore()
        if unsubscribe then
            unsubscribe()
            unsubscribe = nil
        end
        if unsubscribeNotice then
            unsubscribeNotice()
            unsubscribeNotice = nil
        end
    end)
    return true
end

-- Repaints the rows, as when pick mode turns on or off (their buttons change).
function Search.Refresh()
    if list then list:Refresh(true) end
    -- Song lines depend on pick mode: an open list is drawn again.
    if dd and dd:IsOpen() then dd:Refresh() end
end

-- Opens the window; false when it cannot be opened (the player is not built).
function Search.Show()
    if not EnsureBuilt() then return false end
    window:Show()
    return true
end

function Search.Hide()
    if window then window:Hide() end
end

function Search.Toggle()
    if window and window:IsShown() then
        Search.Hide()
    else
        Search.Show()
    end
end

-- Open, whether or not the player is on screen right now.
function Search.IsShown()
    return window ~= nil and window:IsShown()
end

-- Open and actually on screen (the player is shown too).
function Search.IsVisible()
    return window ~= nil and window:IsVisible()
end

-- Files of covers the results name are loaded ahead of the rows drawing them, by
-- the Playlists window's holder. Works with the window never built.
if ns.State and ns.State.Subscribe then
    ns.State.Subscribe("search", function(_, state)
        local s = state.search
        if s and s.rows and #s.rows > 0 and ns.Browser and ns.Browser.PreloadArtFiles then
            ns.Browser.PreloadArtFiles(s.rows)
        end
    end)
end
