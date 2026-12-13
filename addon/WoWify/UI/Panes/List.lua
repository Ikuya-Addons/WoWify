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

-- ns.Panes.List.QueuePaneState(state, fixtureRunning) -> "rows" | "empty" | "noSource"
--
-- Pure: what the Queue tab shows. Rows when there are any; the greyed
-- "connect Spotify" reason when nothing supplies a queue (revision 0) and the
-- demo is not running; otherwise a deliberately empty queue.
function List.QueuePaneState(state, fixtureRunning)
    state = state or {}
    if type(state.queue) == "table" and #state.queue > 0 then
        return "rows"
    end
    if (state.queueRev or 0) == 0 and not fixtureRunning then
        return "noSource"
    end
    return "empty"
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
            if region ~= button.Hover then
                region:Hide()
            end
        end
    end
    return isFirstBind
end

-- ============================================================================
-- Frame assembly (never exercised by the headless harness; verified in the
-- UIForever simulator)
-- ============================================================================

local ROW_HEIGHT_DEFAULT = 20
local SCROLLBAR_GUTTER = 18 -- reserves room for MinimalScrollBar so rows never sit under it.
local ROW_HOVER_INSET = 0

-- Create(parent, opts) -- opts:
--   rowHeight    fixed row height in px (default 20).
--   getData()    -> array. Called on every Refresh(); never cached across
--                calls, so a caller whose underlying data changed (e.g. a
--                new ns.State.Set) sees it the next refresh.
--   renderRow(button, data, index)  caller-owned row content. Called on
--                every acquire, new row AND reused row alike (the
--                ScrollBox contract: "initializer... runs on every acquire"), so
--                `renderRow` must set every piece of content it owns every
--                time -- this file never assumes a reused button still
--                shows the right thing from a previous bind.
--   onClick(data, index)  called only when the row is clicked. `data`/
--                `index` are read fresh off the row's OWN current
--                GetElementData() at click time, never a closed-over
--                value from when the row was bound -- the ScrollBox's
--                own warning ("read CURRENT data... it is reused across
--                rows").
--   getEmptyText() -> string, optional. Overrides emptyText and is asked on
--                every Refresh, for a pane whose empty message depends on state.
--   emptyText    shown, centred, instead of the list when getData()
--                yields zero rows. Defaults to a generic placeholder;
--                every caller supplies its own (Player.lua).
function List.Create(parent, opts)
    opts = opts or {}
    local rowHeight = opts.rowHeight or ROW_HEIGHT_DEFAULT
    local getData = opts.getData or function() return {} end
    local renderRow = opts.renderRow
    local onClick = opts.onClick
    local emptyText = opts.emptyText or ns.L.WOWIFY_PANE_LIST_EMPTY_DEFAULT
    local getEmptyText = opts.getEmptyText

    local frame = CreateFrame("Frame", nil, parent)

    -- WowScrollBoxList / MinimalScrollBar: real Forever template names
    -- (ScrollTemplates.xml/MinimalScrollBar.xml).
    -- Both are declared as <Frame.../>/<EventFrame.../> in XML, so they are
    -- created with those literal frameType strings, never "ScrollFrame".
    frame.ScrollBox = CreateFrame("Frame", nil, frame, "WowScrollBoxList")
    frame.ScrollBar = CreateFrame("EventFrame", nil, frame, "MinimalScrollBar")

    frame.ScrollBox:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    frame.ScrollBox:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -SCROLLBAR_GUTTER, 0)
    frame.ScrollBar:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    frame.ScrollBar:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)

    local view = CreateScrollBoxListLinearView()
    view:SetElementExtent(rowHeight)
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
                button:SetScript("OnEnter", function(self)
                    self.Hover:Show()
                end)
                button:SetScript("OnLeave", function(self)
                    self.Hover:Hide()
                end)
            end

            -- OnClick MUST be rebuilt every time ownership changes, even
            -- though Hover above is not: it closes over THIS Create()
            -- call's own `onClick`/`frame` upvalues, which are wrong for
            -- this button the instant a different pane claims it next.
            button:SetScript("OnClick", function(self)
                -- GetElementData(), not a captured upvalue: this button is
                -- reused across unrelated rows as the list scrolls, so the
                -- only correct source for "what row is this RIGHT NOW" is
                -- the live binding (the ScrollBox's own warning).
                if onClick then
                    local bound = self:GetElementData()
                    onClick(bound.data, bound.index)
                end
            end)
        end

        local theme = ns.Themes.Current()
        button.Hover:SetColorTexture(
            theme.buttonBg.from.r, theme.buttonBg.from.g, theme.buttonBg.from.b, theme.buttonBg.from.a)

        if renderRow then
            -- 4th argument (beyond the plain
            -- `renderRow(button, data, index)` signature, backward compatible
            -- -- Lua ignores extra arguments a callback doesn't declare):
            -- isFirstBind, so a caller can self-clean/re-show its own
            -- fields correctly instead of relying on a same-named flag
            -- convention this file cannot enforce across renderers.
            renderRow(button, elementData.data, elementData.index, isFirstBind)
        end
    end)

    ScrollUtil.InitScrollBoxListWithScrollBar(frame.ScrollBox, frame.ScrollBar, view)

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
    local lastData
    local shownEmptyText = emptyText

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
        local data = getData() or {}
        if not List.ShouldRebuild(lastData, data, force) then
            return
        end
        lastData = data

        local count, isEmpty = List.RowCount(data)

        frame.Empty:SetShown(isEmpty)
        frame.ScrollBox:SetShown(not isEmpty)
        frame.ScrollBar:SetShown(not isEmpty)

        if not isEmpty then
            local provider = CreateDataProvider()
            for index = 1, count do
                provider:Insert({ data = data[index], index = index })
            end
            -- retainScrollPosition = true: a Refresh() triggered by an
            -- unrelated State change (e.g. the fixture's queue rotating)
            -- should not fling the user back to the top of a list they
            -- were scrolled through.
            frame.ScrollBox:SetDataProvider(provider, true)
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
