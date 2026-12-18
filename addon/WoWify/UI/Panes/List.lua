-- UI/Panes/List.lua -- a reusable scrolling list pane for the expanded
-- layout's tab strip (Playlists, Queue). Built over
-- ScrollBox/ScrollUtil/CreateScrollBoxListLinearView -- the current,
-- non-deprecated system on this client (verified by direct source read
-- at the Forever pin). HybridScrollFrame/FauxScrollFrame exist on this
-- client but are NOT this pattern and are never used here.
--
-- The row-count/empty-state DECISION is kept in one pure function,
-- ns.Panes.List.RowCount(data) -> count, isEmpty, so it is testable
-- headlessly (tests/panes_spec.lua) without a client -- the actual frame
-- assembly below (ScrollBox/DataProvider/row buttons) cannot be, same split
-- every other UI file already uses (Widgets.lua's Truncate vs. its
-- CreateXxx constructors; Player.lua's ComputeControlState/ClampToScreen vs.
-- its EnsureBuilt/ApplyLayout).
--
-- Design decision, not a fact to verify: the empty state is not an edge
-- case here, so it must look deliberate. With no data source at all, every list IS empty by default --
-- this file renders that as a centred, explanatory message (the pane's own
-- emptyText) rather than a blank scroll box with nothing in it, which would
-- read as broken, not deliberate.

local _, ns = ...

ns.Panes = ns.Panes or {}
local Panes = ns.Panes
Panes.List = Panes.List or {}
local List = Panes.List

-- ============================================================================
-- Pure helper (headlessly tested -- tests/panes_spec.lua)
-- ============================================================================

-- ns.Panes.List.RowCount(data) -> count, isEmpty
--
-- `data` is whatever opts.getData() returned: normally an array, but this
-- never assumes that -- anything that isn't a table (nil included, the
-- disconnected/no-source-yet default) is treated as zero rows rather than
-- erroring, the same defensive stance every other pure helper in this addon
-- takes on a malformed/absent input (Widgets.Truncate, Player.ClampToScreen).
-- `isEmpty` is returned explicitly rather than left for the caller to infer
-- from `count == 0` (the list yields the empty state, not zero rows
-- silently): the decision to show the empty state is made
-- HERE, once, not re-derived ad hoc at every call site.
function List.RowCount(data)
    if type(data) ~= "table" then
        return 0, true
    end

    local count = #data
    return count, count == 0
end

-- ns.Panes.List.QueuePaneState(state, fixtureRunning) -> "rows" | "empty" | "noSource" | "loading"
--
-- Pure: what the Queue tab shows. Rows when there are any; the greyed
-- "connect Spotify" reason when nothing supplies a queue (revision 0) and the
-- demo is not running; "loading" while the companion has announced a queue the
-- game has not been given yet; otherwise a deliberately empty queue.
function List.QueuePaneState(state, fixtureRunning)
    state = state or {}
    if type(state.queue) == "table" and #state.queue > 0 then
        return "rows"
    end
    if (state.queueRev or 0) == 0 and not fixtureRunning then
        return "noSource"
    end
    if state.connected == true and (state.queueRev or 0) ~= 0 and state.queueRev ~= (state.queueHeldRev or 0) then
        return "loading"
    end
    return "empty"
end

-- ns.Panes.List.PlaylistsPaneState(state, fixtureRunning) -> "library" | "demo" | "noSource"
--
-- Pure: what the Playlists tab shows. The browsable library once the companion
-- announces one (libraryRev > 0); the demo's own playlist rows while the demo
-- runs without a library; otherwise the greyed "connect Spotify" reason.
function List.PlaylistsPaneState(state, fixtureRunning)
    state = state or {}
    if (state.libraryRev or 0) > 0 then
        return "library"
    end
    if fixtureRunning then
        return "demo"
    end
    return "noSource"
end

-- ns.Panes.List.BuildLibraryRows(view, protocol) -> display rows
--
-- Pure: turns a Library.View result into the rows the pane draws.
--   { type = "header", kind }                         non-clickable section title
--   { type = "index", item, kind, name, sub, count, art }  one library row; `item`
--                                                      is its 0-based library number,
--                                                      `art` its cover's pool file (or nil)
--   { type = "track", track, title, artist, duration, art, cell, room } `track` is
--                                                      0-based; `art` and `cell` name the
--                                                      song's picture (nil until answered, 0
--                                                      for none); `room` is whether the list
--                                                      has pictures, so the row keeps its square
--   { type = "loading" } / { type = "failed" }        non-clickable status rows
-- Headers sit before the first row of the recent, playlist and album kinds
-- (Liked Songs has none) and never shift a row's `item`. `protocol` is
-- ns.Link.Protocol (a parameter so the spec needs no namespace).
function List.BuildLibraryRows(view, protocol)
    local out = {}
    if type(view) ~= "table" or view.mode == "none" then
        return out
    end
    local rows = view.rows or {}
    if view.mode == "detail" then
        local room = view.songArt == true
        for i = 1, #rows do
            local r = rows[i]
            out[#out + 1] = { type = "track", track = i - 1, title = r.title,
                artist = r.artist, duration = r.duration, art = r.art, cell = r.cell, room = room }
        end
    else
        local headed = {}
        for i = 1, #rows do
            local r = rows[i]
            local kind = r.kind
            if (kind == protocol.ROW_RECENT or kind == protocol.ROW_PLAYLIST
                or kind == protocol.ROW_ALBUM) and not headed[kind] then
                headed[kind] = true
                out[#out + 1] = { type = "header", kind = kind }
            end
            out[#out + 1] = { type = "index", item = i - 1, kind = kind, name = r.name,
                sub = r.sub, count = r.count, art = r.art, cell = r.cell }
        end
    end
    if view.failed then
        out[#out + 1] = { type = "failed" }
    elseif view.loading or (view.total or 0) > #rows then
        out[#out + 1] = { type = "loading" }
    end
    return out
end

-- ns.Panes.List.LoadedRowsUpTo(display, index) -> n
--
-- Pure: how many library rows (index or track rows, not headers or status
-- rows) lie at or before display position `index`. The library counts its
-- rows without the headers, so the pane converts before reporting.
--
-- A display table made only of song rows (an opened list) is counted once and
-- remembered, so the count for any index afterwards reads no row at all.
local songCounts = setmetatable({}, { __mode = "k" })

local function SongCount(display)
    local length = #display
    local known = songCounts[display]
    if known and known.length == length then return known.count end
    local count = 0
    for i = 1, length do
        local t = display[i].type
        if t == "track" then
            count = count + 1
        elseif t == "index" or t == "header" then
            count = nil -- another kind of list: counted row by row
            break
        end
    end
    songCounts[display] = { length = length, count = count or false }
    return count
end

function List.LoadedRowsUpTo(display, index)
    local songs = SongCount(display)
    if songs then
        return math.max(0, math.min(index or 0, songs))
    end
    local n = 0
    for i = 1, math.min(index or 0, #display) do
        local t = display[i].type
        if t == "index" or t == "track" then
            n = n + 1
        end
    end
    return n
end

-- ns.Panes.List.SyncSongRows(display, oldSource, newSource, set, list) -> n | nil
--
-- Pure: brings the picture (`art`, `cell`) of the song display rows up to date
-- with `newSource`, a copy of `oldSource` (same length) in which only some
-- rows were replaced. Every replaced row that differs in its picture is
-- updated in place and noted in `set` (display index -> true) and `list` (the
-- same indexes in order), both emptied first; the number of those rows is
-- returned. nil, with the display rows no longer to be trusted, when a replaced
-- row is another song: the caller then builds the rows again.
--
-- `only` (optional, ascending) names the rows that were replaced, when the
-- caller knows them: only those are visited.
function List.SyncSongRows(display, oldSource, newSource, set, list, only)
    for k = 1, #list do
        set[list[k]] = nil
        list[k] = nil
    end
    for k = 1, only and #only or #newSource do
        local i = only and only[k] or k
        local row = newSource[i]
        if row ~= oldSource[i] then
            local shown = display[i]
            if type(shown) ~= "table" or shown.type ~= "track" or shown.title ~= row.title
                or shown.artist ~= row.artist or shown.duration ~= row.duration then
                return nil
            end
            if shown.art ~= row.art or shown.cell ~= row.cell then
                shown.art, shown.cell = row.art, row.cell
                list[#list + 1] = i
                set[i] = true
            end
        end
    end
    return #list
end

-- ns.Panes.List.UpdateDisplay(cache, view, same, key, build) -> rows, changed
--
-- The display rows of a library or search view, kept in `cache` (its rows, its
-- source rows, its songArt, its key). `same` says that everything else the rows
-- are made from (mode, status rows, totals) is as it was when they were built,
-- `key` names the list shown and `build(view)` makes the rows. They are built
-- again when the view differs in anything but the pictures of its songs; when
-- a list of the same length only gained pictures, the rows (the very same
-- table) are updated in place and `changed` is the set of display indexes that
-- moved (nil when none did), so nothing is built and the pane keeps its data.
function List.UpdateDisplay(cache, view, same, key, build)
    local songArt = view.songArt == true
    local source = cache.source
    if cache.rows ~= nil and same and view.mode == "detail" and cache.key == key
        and cache.songArt == songArt and source ~= view.rows
        and type(source) == "table" and type(view.rows) == "table" and #source == #view.rows then
        cache.changedSet = cache.changedSet or {}
        cache.changedList = cache.changedList or {}
        local songCovers = ns.Link and ns.Link.SongCovers
        local only = songCovers and songCovers.ChangedRows(view.rows, source) or nil
        local count = List.SyncSongRows(cache.rows, source, view.rows, cache.changedSet, cache.changedList, only)
        if count then
            cache.source = view.rows
            return cache.rows, count > 0 and cache.changedSet or nil
        end
    end
    if cache.rows == nil or not same or source ~= view.rows or cache.songArt ~= songArt then
        cache.rows = build(view)
        cache.source = view.rows
        cache.songArt = songArt
    end
    cache.key = key
    return cache.rows, nil
end

-- ns.Panes.List.RebindChanged(scrollBox, changed, render) -> bool
--
-- Draws again the rows on screen whose display index is in `changed`, each
-- through `render(button, data, index)`; the rows off screen are drawn when
-- they scroll in. Returns false when the scroll box cannot walk its rows (the
-- caller then rebuilds the list).
function List.RebindChanged(scrollBox, changed, render)
    -- ScrollBoxListMixin:ForEachFrame(func) walks the frames on screen (func gets the
    -- frame and its element data) and a frame's GetElementData() returns what the
    -- provider holds (here { data, index }). Both are verified against the client's
    -- FrameXML source for the mainline family, not yet run in game on Forever; the
    -- guard stays, and the pane rebuilds when ForEachFrame is absent.
    if type(scrollBox) ~= "table" or type(scrollBox.ForEachFrame) ~= "function" then
        return false
    end
    local blind = false
    scrollBox:ForEachFrame(function(button)
        local get = button.GetElementData
        if type(get) ~= "function" then
            blind = true
            return
        end
        local element = get(button)
        if element and changed[element.index] then
            render(button, element.data, element.index)
        end
    end)
    -- A frame that cannot say what it shows cannot be redrawn by index: the
    -- caller rebuilds the list.
    return not blind
end

-- ns.Panes.List.ShouldRebuild(lastData, newData, force) -> bool
--
-- Review fix (post-first-pass): Refresh() used to rebuild the whole
-- DataProvider (up to one Insert() per row) on EVERY ns.State change,
-- including a once-a-second position/positionAt tick during playback that
-- touches neither `queue` nor `playlists` at all -- tearing down and
-- rebuilding a 200-row list every single second a list tab was left open
-- while a track played. `force` is true, or `newData` is not the exact
-- same table reference as `lastData`. Reference identity IS content
-- identity for every caller in this codebase: State.lua's own TABLE_FIELDS
-- comment is explicit that playlists/queue/lyrics are always REPLACED
-- wholesale (a fresh table), never mutated in place, when they actually
-- change -- ns.Fixture.lua's own LoadTrack always builds a brand new
-- `BuildQueue(...)` table, and Set()'s own "table-valued fields are always
-- treated as changed when present in the patch" rule only fires Notify()
-- at all when a NEW table was actually handed to Set(). `force` exists so
-- a genuine theme change (same data, different colours) can still force a
-- full repaint of every bound row regardless of reference identity.
function List.ShouldRebuild(lastData, newData, force)
    if force then
        return true
    end
    return newData ~= lastData
end

-- ns.Panes.List.BindButtonToList(button, listFrame) -> isFirstBind
--
-- History: a first version closed the live crash
-- (found in the UIForever simulator: the client's generic "Button"
-- frameType pool for view:SetElementInitializer is shared ACROSS SEPARATE
-- ScrollBox instances, not scoped to the one that acquired it -- see this
-- file's git history) by gating the Hover texture/OnClick rebuild on
-- `button.ownerList ~= listFrame` instead of a shared `created` flag. That
-- stopped the crash but not the cause: Player.lua's renderRow callbacks
-- each still only checked THEIR OWN one-time flag
-- (`playlistRowBuilt`/`queueRowBuilt`), so a button a DIFFERENT renderer
-- had already built fields on (e.g. Queue's TitleText/ArtistText) kept
-- those fields alive and SHOWN while a new renderer (Playlists)
-- unconditionally built and showed ITS OWN fields on the exact same
-- button, in the same OVERLAY layer, at overlapping anchors -- garbled,
-- stale text with no Lua error, exactly why the original 0-errors
-- simulator pass could not have caught it.
--
-- Fix: this function is the ONE place ownership is decided, and it is
-- renderer-agnostic -- it does not know or care what fields any renderer
-- (today's two, or a future third one) might have created. The instant
-- ownership changes to `listFrame`, it hides EVERY region on the button
-- except the one region this file itself manages (Hover, intentionally
-- shared/reused across every pane -- see Create() below), via
-- GetRegions() (verified present on Forever against
-- SimpleFrameAPIDocumentation.lua; UNVERIFIED whether it returns exactly
-- one value or several in this generation, so this always captures its
-- return via a table constructor, correct either way). Returns true
-- exactly when the caller must treat the button as a blank slate -- it
-- is the caller's job (not this function's, which cannot know the
-- caller's own field names) to recreate-or-reuse-and-reshow whatever it
-- needs when told true, every time, not just once per physical button
-- object. This makes "a stranger's leftover fields never bleed through"
-- an enforced property of ns.Panes.List itself, not a convention every
-- renderRow has to separately remember.
function List.BindButtonToList(button, listFrame)
    local isFirstBind = button.ownerList ~= listFrame
    if isFirstBind then
        button.ownerList = listFrame
        for _, region in ipairs({ button:GetRegions() }) do
            -- The three regions this file manages itself are shared by every
            -- pane; everything else belongs to a renderer.
            if region ~= button.Hover and region ~= button.Pressed and region ~= button.Divider then
                region:Hide()
            end
        end
        -- A list that draws its own hover may have left these two transparent.
        if button.Hover and button.Hover.SetAlpha then button.Hover:SetAlpha(1) end
        if button.Pressed and button.Pressed.SetAlpha then button.Pressed:SetAlpha(1) end
    end
    return isFirstBind
end

-- ns.Panes.List.HeaderHeight(header) -> the strip's height now: what
-- `header.heightFor()` answers when it gives a number of 0 or more, otherwise
-- `header.height`.
function List.HeaderHeight(header)
    if type(header.heightFor) == "function" then
        local height = header.heightFor()
        if type(height) == "number" and height >= 0 then
            return height
        end
    end
    return header.height
end

-- The pressed look of a row: the hover colour with twice its alpha (capped at
-- 1), so it follows whatever the theme's row hover is.
function List.PressedColor(color)
    return { r = color.r, g = color.g, b = color.b, a = math.min(1, (color.a or 1) * 2) }
end

-- ============================================================================
-- Frame assembly (never exercised by the headless harness; verified in the
-- UIForever simulator)
-- ============================================================================

local ROW_HEIGHT_DEFAULT = 20
local SCROLLBAR_GUTTER = 18 -- reserves room for MinimalScrollBar so rows never sit under it.
List.SCROLLBAR_GUTTER = SCROLLBAR_GUTTER -- published: a page that lays out inside the list needs it
local ROW_HOVER_INSET = 0
local ROW_DIVIDER_UNITS = 1

-- ns.Panes.List.ConfigureExtent(view, rowHeight, rowHeightFor) -> usesCalculator
--
-- Sets how tall the view's rows are, from exactly one source. With `rowHeightFor(data) ->
-- number` the view's per-element calculator is asked for each row's height from the row's
-- data (`rowHeight` is only the answer for a row it cannot size), and no fixed extent is set
-- beside it. Without it, or on a view that has no calculator or refuses it, every row is the
-- fixed `rowHeight`.
-- Confirmed: SetElementExtentCalculator(function(dataIndex, elementData) -> extent) exists
-- on the view CreateScrollBoxListLinearView makes on this client, and is called as written
-- (seen in two addons that target it). UNVERIFIED: which of a fixed extent and a calculator
-- the view obeys when both are set, which is why only one is ever set.
function List.ConfigureExtent(view, rowHeight, rowHeightFor)
    if type(rowHeightFor) == "function" and type(view.SetElementExtentCalculator) == "function" then
        local ok = pcall(view.SetElementExtentCalculator, view, function(_, elementData)
            local height = rowHeightFor(elementData and elementData.data)
            if type(height) == "number" and height > 0 then return height end
            return rowHeight
        end)
        if ok then return true end
    end
    view:SetElementExtent(rowHeight)
    return false
end

-- Whether the cursor is over `frame`. UNVERIFIED: Frame:IsMouseOver() on
-- Forever; falls back to the global MouseIsOver (also UNVERIFIED), and to
-- false when neither is there or the call fails.
local function CursorOver(frame)
    local probe = frame.IsMouseOver
    if type(probe) ~= "function" then
        probe = _G.MouseIsOver
    end
    if type(probe) ~= "function" then
        return false
    end
    local ok, over = pcall(probe, frame)
    return ok and over == true
end

-- Shows the row's cut-text tooltip, if its renderer set one.
local function ShowRowTooltip(button)
    local text = button.tooltipText
    if text and text ~= "" then
        GameTooltip:SetOwner(button, "ANCHOR_RIGHT")
        GameTooltip:SetText(text, 1, 1, 1, 1, true)
        GameTooltip:Show()
    end
end

-- Puts a row's hover, pressed and tooltip state right for what is under the
-- cursor now. A pooled row is rebound to other data while the cursor stays
-- put, and no leave event follows, so every bind starts from here.
local function SyncRowHover(button)
    button.Pressed:Hide()
    local over = CursorOver(button)
    button.Hover:SetShown(over and button.hoverEnabled == true)
    if GameTooltip:GetOwner() == button then
        GameTooltip:Hide()
    end
    if over then
        ShowRowTooltip(button)
        if button.onHover then button.onHover(button) end
    end
end

-- Create(parent, opts) -- opts:
--   onHover(data) optional; the row the pointer rests on, or nil when it
--                leaves a row.
--   rowHeight    fixed row height in px (default 20).
--   rowHeightFor(data) -> px, optional. Rows of different heights: asked for each row's
--                height from its data (see ConfigureExtent). Without it, or on a client
--                whose view has no per-element calculator, every row is `rowHeight`. Visible
--                range, onLastVisible and LoadedRowsUpTo count rows by index, not by height.
--   getData()    -> array. Called on every Refresh(); never cached across
--                calls, so a caller whose underlying data changed (e.g. a
--                new ns.State.Set) sees it the next refresh.
--   renderRow(button, data, index)  caller-owned row content. Called on
--                every acquire, new row AND reused row alike (the
--                ScrollBox contract: "initializer... runs on every acquire"), so
--                `renderRow` must set every piece of content it owns every
--                time -- this file never assumes a reused button still
--                shows the right thing from a previous bind.
--   onClick(data, index, button)  called only when the row is clicked. `data`/
--                `index` are read fresh off the row's OWN current
--                GetElementData() at click time, never a closed-over
--                value from when the row was bound -- the ScrollBox's
--                own warning ("read CURRENT data... it is reused across
--                rows").
--   onRightClick(data, index, button)  optional; the same for a right click.
--                Without it a row takes left clicks only, as before.
--   getEmptyText() -> string, optional. Overrides emptyText and is asked on
--                every Refresh, for a pane whose empty message depends on state.
--   emptyText    shown, centred, instead of the list when getData()
--                yields zero rows. Defaults to a generic placeholder;
--                every caller supplies its own (Player.lua).
--   isClickable(data) -> bool, optional. A row it rejects gets no hover
--                highlight. Without it every row highlights.
--   getViewKey() -> value, optional. When it changes between refreshes the
--                list starts at the top; otherwise a refresh keeps the scroll
--                position.
--   onLastVisible(index, data), optional. The 1-based position of the last row
--                on screen (and the data array), after a scroll and after each
--                refresh. Without a way to read the visible range it is the
--                last row of the list, so a caller that pages still proceeds.
--   timed        optional. true: the pane reports its rebuilds and its covers to Link/Timing.lua
--                (the measuring build's recorder); nothing happens while that is off.
--   header = { height, heightFor(), build(strip), update(strip), isShown() }, optional. A
--                strip above the list, built once and shown while isShown(). `heightFor`,
--                when given, answers the strip's height on each refresh while it is shown
--                (see List.HeaderHeight); the list is laid out again when that changes.
function List.Create(parent, opts)
    opts = opts or {}
    local rowHeight = opts.rowHeight or ROW_HEIGHT_DEFAULT
    local getData = opts.getData or function() return {} end
    local renderRow = opts.renderRow
    local onClick = opts.onClick
    local onRightClick = opts.onRightClick
    local emptyText = opts.emptyText or ns.L.WOWIFY_PANE_LIST_EMPTY_DEFAULT
    local getEmptyText = opts.getEmptyText
    local isClickable = opts.isClickable
    local getViewKey = opts.getViewKey
    local onLastVisible = opts.onLastVisible
    local onHover = opts.onHover
    local header = opts.header
    local timed = opts.timed == true

    local frame = CreateFrame("Frame", nil, parent)

    -- WowScrollBoxList / MinimalScrollBar: real Forever template names
    -- (ScrollTemplates.xml/MinimalScrollBar.xml).
    -- Both are declared as <Frame.../>/<EventFrame.../> in XML, so they are
    -- created with those literal frameType strings, never "ScrollFrame".
    frame.ScrollBox = CreateFrame("Frame", nil, frame, "WowScrollBoxList")
    frame.ScrollBar = CreateFrame("EventFrame", nil, frame, "MinimalScrollBar")

    -- Places the list under the header strip while the strip is shown.
    local function Layout(top)
        frame.ScrollBox:ClearAllPoints()
        frame.ScrollBox:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -top)
        frame.ScrollBox:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -SCROLLBAR_GUTTER, 0)
        frame.ScrollBar:ClearAllPoints()
        frame.ScrollBar:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, -top)
        frame.ScrollBar:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        if frame.Empty then
            frame.Empty:ClearAllPoints()
            frame.Empty:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -top)
            frame.Empty:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        end
    end
    Layout(0)

    if header then
        frame.Header = CreateFrame("Frame", nil, frame)
        frame.Header:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        frame.Header:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
        frame.Header:SetHeight(header.height)
        frame.Header:Hide()
        header.build(frame.Header)
    end
    local headerShown = false
    local headerLaidOut = 0 -- the height the list was last laid out under

    local view = CreateScrollBoxListLinearView()
    List.ConfigureExtent(view, rowHeight, opts.rowHeightFor)
    view:SetElementInitializer("Button", function(button, elementData)
        -- List.BindButtonToList does the ownership check/region wipe (see
        -- its own comment for the full history -- it replaces what used
        -- to be an inline `button.ownerList ~= frame` check here). Hover
        -- is the one region this file manages directly and intentionally
        -- preserves/reuses across every pane that ever claims this
        -- button -- BindButtonToList already knows to skip hiding it.
        local isFirstBind = List.BindButtonToList(button, frame)

        if isFirstBind then
            if not button.Hover then
                button.Hover = button:CreateTexture(nil, "BACKGROUND")
                button.Hover:SetPoint("TOPLEFT", ROW_HOVER_INSET, -ROW_HOVER_INSET)
                button.Hover:SetPoint("BOTTOMRIGHT", -ROW_HOVER_INSET, ROW_HOVER_INSET)
                button.Hover:Hide()

                -- The pressed look sits just above the hover.
                button.Pressed = button:CreateTexture(nil, "BACKGROUND", nil, 1)
                button.Pressed:SetAllPoints(button.Hover)
                button.Pressed:Hide()

                -- A one-pixel line along the row's bottom edge.
                button.Divider = button:CreateTexture(nil, "BORDER")
                ns.Widgets.SetHairline(button.Divider, "h", ROW_DIVIDER_UNITS)
                button.Divider:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", 0, 0)
                button.Divider:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", 0, 0)

                button:SetScript("OnEnter", function(self)
                    if self.hoverEnabled ~= false then
                        self.Hover:Show()
                    end
                    ShowRowTooltip(self)
                    if self.onHover then self.onHover(self) end
                end)
                button:SetScript("OnLeave", function(self)
                    if onHover then onHover(nil) end
                    self.Hover:Hide()
                    self.Pressed:Hide()
                    if GameTooltip:GetOwner() == self then
                        GameTooltip:Hide()
                    end
                end)
                button:SetScript("OnMouseDown", function(self)
                    if self.hoverEnabled ~= false then
                        self.Pressed:Show()
                    end
                end)
                button:SetScript("OnMouseUp", function(self)
                    self.Pressed:Hide()
                end)
            end

            -- OnClick MUST be rebuilt every time ownership changes, even
            -- though Hover above is not: it closes over THIS Create()
            -- call's own `onClick`/`frame` upvalues, which are wrong for
            -- this button the instant a different pane claims it next.
            -- Right clicks are delivered only to a pane that wants them; the
            -- registration is rebuilt with the handler, like OnClick.
            if onRightClick then
                button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
            else
                button:RegisterForClicks("LeftButtonUp")
            end
            button:SetScript("OnClick", function(self, mouseButton)
                -- GetElementData(), not a captured upvalue: this button is
                -- reused across unrelated rows as the list scrolls, so the
                -- only correct source for "what row is this RIGHT NOW" is
                -- the live binding (the ScrollBox's own warning).
                local handler = (mouseButton == "RightButton") and onRightClick or onClick
                if handler then
                    local bound = self:GetElementData()
                    handler(bound.data, bound.index, self)
                end
            end)
        end

        button.hoverEnabled = (not isClickable) or isClickable(elementData.data) or false
        -- The row under the pointer is reported with the data it shows now,
        -- read at that moment: a pooled row is rebound as the list scrolls.
        button.onHover = onHover and function(self)
            local bound = self:GetElementData()
            onHover(bound and bound.data)
        end or nil
        button.tooltipText = nil -- the renderer sets it when its text is cut

        local theme = ns.Themes.Current()
        local hover = theme.rowHover
        local pressed = List.PressedColor(hover)
        button.Hover:SetColorTexture(hover.r, hover.g, hover.b, hover.a)
        button.Pressed:SetColorTexture(pressed.r, pressed.g, pressed.b, pressed.a)
        local divider = theme.rowDivider
        button.Divider:SetColorTexture(divider.r, divider.g, divider.b, divider.a)
        button.Divider:SetShown(theme.dividerStyle ~= "none")

        if renderRow then
            -- 4th argument (beyond the plain
            -- `renderRow(button, data, index)` signature, backward compatible
            -- -- Lua ignores extra arguments a callback doesn't declare):
            -- isFirstBind, so a caller can self-clean/re-show its own
            -- fields correctly instead of relying on a same-named flag
            -- convention this file cannot enforce across renderers.
            renderRow(button, elementData.data, elementData.index, isFirstBind)
        end

        SyncRowHover(button)
        -- The row may not be placed yet at this point, so the cursor test is
        -- repeated once it is -- only while the cursor is over the list.
        if C_Timer and C_Timer.After and CursorOver(frame.ScrollBox) then
            C_Timer.After(0, function()
                if button.ownerList == frame and button:IsShown() then
                    SyncRowHover(button)
                end
            end)
        end
    end)

    ScrollUtil.InitScrollBoxListWithScrollBar(frame.ScrollBox, frame.ScrollBar, view)

    local lastData
    local lastViewKey

    -- Tells the caller which row is last on screen.
    local function ReportVisible()
        if not onLastVisible or type(lastData) ~= "table" then
            return
        end
        local last
        -- UNVERIFIED: ScrollBoxListMixin:GetDataIndexEnd() (index of the last
        -- data element in the visible range); guarded, so the fallback below
        -- is used if it is absent or errors.
        local getEnd = frame.ScrollBox.GetDataIndexEnd
        if type(getEnd) == "function" then
            local ok, value = pcall(getEnd, frame.ScrollBox)
            if ok and type(value) == "number" and value > 0 then
                last = value
            end
        end
        onLastVisible(last or #lastData, lastData)
    end

    -- UNVERIFIED: ScrollBoxListMixin.Event.OnDataRangeChanged (fires when the
    -- visible range changes) and ScrollBox:RegisterCallback; guarded so the
    -- tab still lists rows without them.
    local mixin = _G.ScrollBoxListMixin
    local rangeEvent = type(mixin) == "table" and type(mixin.Event) == "table"
        and mixin.Event.OnDataRangeChanged or nil
    if rangeEvent and type(frame.ScrollBox.RegisterCallback) == "function" then
        pcall(frame.ScrollBox.RegisterCallback, frame.ScrollBox, rangeEvent, ReportVisible, frame)
    end

    frame.Empty = ns.Widgets.CreateLabel(frame, "muted")
    frame.Empty:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    frame.Empty:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    frame.Empty:SetJustifyH("CENTER")
    frame.Empty:SetWordWrap(true)
    frame.Empty:SetText(emptyText)

    -- Refresh(force) re-fetches getData() and rebuilds the data provider
    -- from scratch rather than diffing -- the same "a full-refresh data
    -- source is not worth diffing" call State.lua's own TABLE_FIELDS
    -- comment already makes for playlists/queue/lyrics. BUT only when
    -- List.ShouldRebuild says the data actually changed (or `force` is
    -- true) -- this used to rebuild unconditionally on every
    -- single ns.State change, including a once-a-second position tick
    -- during playback that touches neither `queue` nor `playlists`,
    -- tearing down and rebuilding a 200-row provider every second a list
    -- tab was left open while a track played. `lastData` is deliberately
    -- a plain upvalue, not a field on `frame` -- nothing outside this
    -- closure needs it.
    local shownEmptyText = emptyText

    -- Measuring only (Link/Timing.lua), for a pane that opts in with `timed`: how many rows are
    -- on screen and how many of them have a cover in state. Not called while timing is off.
    local function TimeRows(rows)
        local box = frame.ScrollBox
        local first, last = 1, #rows
        local getFirst, getLast = box.GetDataIndexBegin, box.GetDataIndexEnd
        if type(getFirst) == "function" and type(getLast) == "function" then
            local okFirst, from = pcall(getFirst, box)
            local okLast, to = pcall(getLast, box)
            if okFirst and okLast and type(from) == "number" and type(to) == "number" and from >= 1 and to >= from then
                first, last = from, to
            end
        end
        local visible, withCover, kind = 0, 0, nil
        for i = first, last do
            local row = rows[i]
            if type(row) == "table" and (row.type == "index" or row.type == "track") then
                visible = visible + 1
                if type(row.art) == "number" and row.art > 0 then
                    withCover = withCover + 1
                    kind = row.type == "track" and "songcovers" or "covers"
                end
            end
        end
        if kind then ns.Timing.View(kind, visible, withCover) end
    end

    -- A row drawn again where it stands (not a new bind: the button keeps its
    -- owner, hover and scripts).
    local function RebindRow(button, rowData, index)
        if renderRow then renderRow(button, rowData, index, false) end
    end

    function frame:Refresh(force)
        -- Before the rebuild check: the message can change while the (empty)
        -- data table stays the very same one.
        if getEmptyText then
            local text = getEmptyText()
            if text ~= shownEmptyText then
                shownEmptyText = text
                frame.Empty:SetText(text)
            end
        end
        if header then
            local want = header.isShown() and true or false
            local height = want and List.HeaderHeight(header) or 0
            if want ~= headerShown or height ~= headerLaidOut then
                if want ~= headerShown then
                    headerShown = want
                    frame.Header:SetShown(want)
                end
                headerLaidOut = height
                if want then
                    frame.Header:SetHeight(height)
                end
                Layout(height)
            end
            if want then
                header.update(frame.Header)
            end
        end
        -- A second result names the display rows that were changed in place (a
        -- fold of pictures): the data is the same table, and only the rows on
        -- screen among them are drawn again.
        local data, changed = getData()
        data = data or {}
        local rebuild = List.ShouldRebuild(lastData, data, force)
        if not rebuild and changed then
            rebuild = not List.RebindChanged(frame.ScrollBox, changed, RebindRow)
        end
        if not rebuild then
            if changed and timed and ns.TimingOn then TimeRows(data) end
            return
        end
        lastData = data
        local viewKey = getViewKey and getViewKey() or nil
        local keepScroll = viewKey == lastViewKey
        lastViewKey = viewKey

        local count, isEmpty = List.RowCount(data)

        frame.Empty:SetShown(isEmpty)
        frame.ScrollBox:SetShown(not isEmpty)
        frame.ScrollBar:SetShown(not isEmpty)

        if isEmpty then
            -- The ScrollBox is only hidden: a page that starts empty (loading) must not hand
            -- its old offset to the rows that arrive under the same key.
            if not keepScroll then
                frame.ScrollBox:SetDataProvider(CreateDataProvider(), false)
            end
        else
            local provider = CreateDataProvider()
            for index = 1, count do
                provider:Insert({ data = data[index], index = index })
            end
            -- retainScrollPosition = true: a Refresh() triggered by an
            -- unrelated State change (e.g. the fixture's queue rotating)
            -- should not fling the user back to the top of a list they
            -- were scrolled through.
            frame.ScrollBox:SetDataProvider(provider, keepScroll)
        end
        if isEmpty then
            -- Nothing on screen: the last row is the (absent) end of the list.
            if onLastVisible then onLastVisible(0, data) end
        else
            ReportVisible()
        end
        if timed and ns.TimingOn then
            ns.Timing.Painted()
            TimeRows(data)
        end
    end

    -- Theme/visibility wiring: re-styles the chrome this file owns
    -- (Empty's label already self-restyles via its own CreateLabel) and
    -- re-renders whenever State changes, but ONLY while effectively
    -- visible -- CLAUDE.md's performance rule ("zero cost while hidden")
    -- plus the same "built while the whole window is still hidden" case
    -- Widgets.lua's AttachThemeAutoRestyle exists to handle (panes are built lazily, often while already
    -- visible, but the FIRST tab's pane is built during Player.lua's EnsureBuilt, while the whole
    -- player window is still hidden -- see UI/Tabs.lua's own header
    -- comment). ns.Widgets.AttachThemeAutoRestyle
    -- claims OnShow/OnHide for the theme half; HookScript layers the State
    -- half on top without clobbering it, the exact pattern Player.lua's
    -- own EnsureBuilt already uses for the panel itself.
    local stateUnsubscribe

    -- force = true: a theme change repaints every bound row's colours
    -- regardless of whether the underlying data array changed -- the
    -- ShouldRebuild skip above exists for the once-a-second State case
    -- below, not for this one.
    ns.Widgets.AttachThemeAutoRestyle(frame, function()
        frame:Refresh(true)
    end)

    -- Factored out of the OnShow script so it
    -- can also run once, directly, right after construction -- the same
    -- bootstrap UI/Widgets.lua's own AttachThemeAutoRestyle already applies
    -- to the theme half just above. OnShow never fires for a frame created
    -- (and left) shown under an ALREADY-visible parent -- exactly
    -- UI/Tabs.lua's own EnsurePaneBuilt case: a tab's pane is built the
    -- instant its button is first clicked, while PaneHost (and the whole
    -- player window) is already on screen. Without this, the pane rendered
    -- once from whatever ns.State happened to be at build time and then
    -- never subscribed at all -- it looked like it worked (one correct
    -- paint) and then silently stopped updating.
    local function OnShow()
        if not stateUnsubscribe then
            -- No force: ShouldRebuild's own reference check already
            -- rebuilds correctly if the data actually changed while this
            -- pane was hidden, and correctly no-ops if it didn't.
            stateUnsubscribe = ns.State.Subscribe("*", function()
                frame:Refresh()
            end)
        end
        frame:Refresh()
    end

    local function OnHide()
        if stateUnsubscribe then
            stateUnsubscribe()
            stateUnsubscribe = nil
        end
    end

    frame:HookScript("OnShow", OnShow)
    frame:HookScript("OnHide", OnHide)

    if frame:IsVisible() then
        OnShow()
    end

    return frame
end
