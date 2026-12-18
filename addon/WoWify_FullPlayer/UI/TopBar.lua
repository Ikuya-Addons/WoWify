local _, ns = ...

-- UI/TopBar.lua -- the top bar of the full player window: back and forward, the
-- search box and the one close button. It fills the `top` region the shell hands
-- to its builders and leaves the empty parts of that region alone, so they stay the
-- window's drag handle. Navigation always goes through ns.Window (which repaints
-- and shows a refusal), never through the page logic directly.
--
-- Controller operation is a recorded exclusion for this window: no PAD handling.
--
-- Widget calls (checked against the wiki pages for Forever, not run in game):
-- C_Timer.NewTimer(seconds, callback) returns a handle with :Cancel(); the EditBox
-- OnTextChanged handler is called (self, userInput) with userInput false for text
-- set by code. EditBox SetAutoFocus, SetMaxBytes, SetTextInsets, HasFocus,
-- ClearFocus, SetText, GetText are the same calls the main addon's search box makes.

local TopBar = {}
ns.TopBar = TopBar

local BUTTON = 32 -- back, forward, home and close
local CLEAR = 22 -- the clear button inside the box
local PAD = 16 -- bar edge to the first button
local GAP = 8
local BOX_HEIGHT = 32
local BOX_MAX, BOX_MIN = 420, 180
local ICON = 16 -- the search icon inside the box
local INSET = 8
-- UNVERIFIED: that EditBox:GetText() returns a typed "|" as "||" (the wiki's
-- EditBox:GetText page says so), as the main addon's search box assumes; the text
-- is collapsed on the way out and doubled on the way in.
local BOX_ESCAPES_PIPES = true

local SEARCH_KINDS = { search = true, artist = true, searchList = true }

-- ============================================================================
-- Pure parts
-- ============================================================================

-- What the bar shows. `into` (optional) is a table to fill, to spare an allocation.
function TopBar.Model(state, nav, current, into)
    local model = into or {}
    model.back = nav ~= nil and nav:CanBack() == true
    model.forward = nav ~= nil and nav:CanForward() == true
    model.searchShown = type(state) == "table" and state.canSearch == true
    local query = ""
    if current and SEARCH_KINDS[current.kind] and type(current.query) == "string" then
        query = current.query
    end
    model.query = query
    model.kind = current and current.kind or nil
    return model
end

-- Width of the search box for a bar of this width.
function TopBar.SearchWidth(barWidth)
    local side = PAD + BUTTON * 3 + GAP * 2
    local width = barWidth - 2 * (side + GAP)
    if width > BOX_MAX then width = BOX_MAX end
    if width < BOX_MIN then width = BOX_MIN end
    return width
end

-- ============================================================================
-- Frames
-- ============================================================================

-- Widgets and what was painted: replaced as a whole by every Build, because the shell
-- throws a failed frame away and builds again on new regions.
local bar
local back, forward, home, close
local searchBg, searchIcon, box, hint, clear
local dropdown -- the suggestion list under the box (the main addon's widget)
local timer, timerToken
local shown = {} -- the model last painted
local scratch = {} -- reused for each new model
local painted = false

local function Api() return ns.api end

local function Escape(text)
    if BOX_ESCAPES_PIPES then return (text:gsub("|", "||")) end
    return text
end

local function BoxText()
    return Api().Link.Search.Unescape(box:GetText(), BOX_ESCAPES_PIPES)
end

local function CancelTimer()
    if timer then
        timer:Cancel()
        timer = nil
    end
    timerToken = nil
end

local function AsYouType()
    local db = Api().GetDB and Api().GetDB()
    return Api().Link.Search.AsYouTypeOn(db)
end

-- Only the text and focus handlers and the places that set text call this.
local function UpdateClear()
    if not box then return end
    local empty = (box:GetText() or "") == ""
    clear:SetShown(shown.searchShown == true and not empty)
    hint:SetShown(shown.searchShown == true and empty and not box:HasFocus())
end

local function Open(text, opts)
    return ns.Window.Go({ kind = "search", query = text }, opts)
end

local function CloseDropdown()
    if dropdown then dropdown:Close() end
end

-- The pause after typing is over: search for what is in the box now. A timer that was
-- cancelled (or replaced, or belongs to an earlier build) finds its token gone.
local function TimerFired(token)
    if token ~= timerToken then return end
    timer, timerToken = nil, nil
    if not (shown.searchShown and box:IsVisible()) then return end
    -- Typing fills only the suggestion list: the page stays as it is until Enter, the
    -- search button's equivalent or a picked line.
    Api().Link.Search.Submit(BoxText(), false, true)
end

local function OnTextChanged(_, userInput)
    UpdateClear()
    if userInput then
        local timing = Api().Timing -- the main addon's measuring recorder, when it is there
        if timing and timing.on then timing.Keystroke() end
        local live = Api().Link.Search.Live(Api().State.Get())
        local action = Api().Link.Search.AutoAction(AsYouType(), BoxText(), live and live.query or nil)
        CancelTimer()
        -- "clear" needs nothing more than the cancel above: text too short to search changes
        -- nothing, and the list has no Spotify lines for it.
        if action == "submit" then
            local token = {}
            timerToken = token
            timer = C_Timer.NewTimer(Api().Link.Search.AUTO_DELAY_SECONDS, function() TimerFired(token) end)
        end
    end
    if dropdown then dropdown:OnTextChanged(userInput) end
end

local function OnEnterPressed(self)
    if dropdown and dropdown:OnEnter() then return end
    CancelTimer()
    local text = BoxText()
    local ok = Open(text, { typed = false })
    local Link = Api().Link
    if Link.Recents.ShouldRecord(Api().State.Get().canSearch, ok, false) then Link.Recents.Record(text) end
    self:ClearFocus()
end

local function OnEscapePressed(self)
    -- The first Escape only closes an open list and keeps the focus.
    if dropdown and dropdown:OnEscape() then return end
    self:ClearFocus()
end

local function OnEditFocusGained()
    UpdateClear()
    if dropdown then dropdown:OnFocusGained() end
end

local function OnEditFocusLost()
    UpdateClear()
    -- A search still waiting for its pause is dropped, and a typing session that led
    -- nowhere ends: the page's own set is put back. A pick or Enter has promoted or
    -- searched already, so this does nothing then.
    CancelTimer()
    ns.Window.EndPreview()
    if dropdown then dropdown:OnFocusLost() end
end

-- Up and Down move the list's highlight; the other keys stay with the box.
local function OnKey(_, key)
    if dropdown then dropdown:OnKey(key) end
end

local function OnBoxHide(self)
    CancelTimer()
    CloseDropdown()
    self:ClearFocus()
    ns.Window.EndPreview()
end

-- Navigation by the buttons drops a search still waiting for its pause.
local function Navigating(fn)
    return function()
        CancelTimer()
        CloseDropdown()
        fn()
    end
end

-- A line of the list was picked (by the mouse or by Enter): what it says happens, and
-- a search still waiting for its pause does not take the player somewhere else after.
local function OnPick(line)
    CancelTimer()
    -- A Spotify line came from the set the main addon holds for the list: that set
    -- becomes the page's before the plan acts on it.
    if type(line) == "table" and line.type == "spotify" then Api().Link.Search.Promote() end
    local plan = ns.Suggestions.Plan(line, Api().State.Get().search, Api().Link.Protocol)
    if not plan then return end
    if plan.run == "search" then
        box:SetText(Escape(plan.text)) -- the box shows what was searched
    end
    CloseDropdown()
    ns.Suggestions.Run(plan, Api())
    box:ClearFocus()
end

local function MakeDropdown()
    local api = Api()
    return api.Suggest.Create(bar:GetParent() or bar, {
        box = box,
        anchor = searchBg,
        isEnabled = function()
            return shown.searchShown == true and api.State.Get().canSearch == true
        end,
        getLines = function(typed, gaveUp)
            return ns.Suggestions.Lines(api, typed, gaveUp)
        end,
        wantsSpotify = function(typed)
            return ns.Suggestions.Wants(api, typed)
        end,
        onPick = OnPick,
        onRemove = function(line) api.Link.Recents.Remove(line.text) end,
        onClear = function() api.Link.Recents.Clear() end,
    })
end

local function Resize()
    if not bar then return end
    local width = bar:GetWidth()
    if type(width) ~= "number" or width <= 0 then width = ns.Layout.DEFAULT_WIDTH end
    searchBg:SetSize(TopBar.SearchWidth(width), BOX_HEIGHT)
end

local function IconButton(parent, name, tooltip, onClick, size, circle)
    return ns.Skin.GlyphButton(parent, {
        icon = name,
        tooltip = tooltip,
        tooltipAnchor = "ANCHOR_BOTTOM",
        size = size,
        circle = circle,
        onClick = onClick,
    })
end

function TopBar.Build(regions)
    CancelTimer() -- a pending search of an earlier build must not reach the new one
    local L = ns.L
    local skin = ns.Skin
    bar = regions.top
    shown, painted = {}, false

    back = IconButton(bar, "chevron-left", L.FULLPLAYER_BACK, Navigating(function() ns.Window.Back() end), BUTTON, true)
    back:SetPoint("LEFT", bar, "LEFT", PAD, 0)
    forward = IconButton(bar, "chevron-right", L.FULLPLAYER_FORWARD,
        Navigating(function() ns.Window.Forward() end), BUTTON, true)
    forward:SetPoint("LEFT", back, "RIGHT", GAP, 0)
    close = IconButton(bar, "x", L.FULLPLAYER_CLOSE, Navigating(function() ns.Window.Close() end), BUTTON, true)
    close:SetPoint("RIGHT", bar, "RIGHT", -PAD, 0)

    searchBg = CreateFrame("Frame", nil, bar)
    searchBg:SetPoint("CENTER", bar, "CENTER", 0, 0)
    searchBg:SetSize(BOX_MAX, BOX_HEIGHT)
    searchIcon = searchBg:CreateTexture(nil, "ARTWORK")
    searchIcon:SetSize(ICON, ICON)
    searchIcon:SetPoint("LEFT", searchBg, "LEFT", INSET, 0)

    clear = IconButton(searchBg, "x", L.FULLPLAYER_SEARCH_CLEAR, function()
        CancelTimer()
        ns.Window.EndPreview() -- what was typed led nowhere: the page's own set is put back
        box:SetText("")
        box:SetFocus() -- the player keeps typing
        -- A box that already has focus fires no focus event: tell the list, which
        -- shows the recent searches again.
        if dropdown then dropdown:OnFocusGained() end
        UpdateClear()
    end, CLEAR)
    clear:SetPoint("RIGHT", searchBg, "RIGHT", -4, 0)

    -- Home is the page the window opens on.
    home = IconButton(bar, "home", L.FULLPLAYER_HOME,
        Navigating(function() ns.Window.Go({ kind = "library" }) end), BUTTON, true)
    home:SetPoint("LEFT", forward, "RIGHT", GAP, 0)

    box = CreateFrame("EditBox", nil, searchBg)
    box:SetPoint("TOPLEFT", searchBg, "TOPLEFT", INSET + ICON + 4, 0)
    box:SetPoint("BOTTOMRIGHT", searchBg, "BOTTOMRIGHT", -(CLEAR + 8), 0)
    box:SetAutoFocus(false) -- never takes the keyboard by itself
    box:SetMaxBytes(Api().Link.Protocol.MAX_SEARCH_BYTES)
    box:SetTextInsets(0, 0, 0, 0)
    -- A font before any text: the client refuses SetText on a widget with none.
    skin.Font(box, "body")
    hint = box:CreateFontString(nil, "OVERLAY")
    skin.Font(hint, "body")
    hint:SetPoint("LEFT", box, "LEFT", 0, 0)
    hint:SetText(L.FULLPLAYER_SEARCH_PLACEHOLDER)
    box:SetScript("OnTextChanged", OnTextChanged)
    box:SetScript("OnEnterPressed", OnEnterPressed)
    box:SetScript("OnEscapePressed", OnEscapePressed)
    box:SetScript("OnEditFocusGained", OnEditFocusGained)
    box:SetScript("OnEditFocusLost", OnEditFocusLost)
    -- UNVERIFIED: that OnKeyDown fires for Up and Down on a focused EditBox; OnArrowPressed
    -- is the second route to the same handler (the list drops a double delivery).
    box:SetScript("OnKeyDown", OnKey)
    box:SetScript("OnArrowPressed", OnKey)
    box:SetScript("OnHide", OnBoxHide) -- also when the window or the bar hides
    dropdown = MakeDropdown()
    searchBg:Hide()
    clear:Hide()

    Resize()
end

-- ============================================================================
-- Painting
-- ============================================================================

function TopBar.Theme(theme)
    if not bar then return end
    local colours = ns.Skin.Colours(theme)
    ns.Skin.ApplyRound(searchBg, colours.raised)
    ns.Skin.SetIcon(searchIcon, "search", colours.muted)
    ns.Skin.Font(box, "body")
    ns.Skin.Font(hint, "body")
    local t = colours.text
    box:SetTextColor(t.r, t.g, t.b, t.a)
    local m = colours.muted
    hint:SetTextColor(m.r, m.g, m.b, m.a)
    back:Restyle()
    forward:Restyle()
    home:Restyle()
    close:Restyle()
    clear:Restyle()
end

-- Repaints what changed. `changed == nil` means everything.
function TopBar.Paint(changed, snapshot)
    if not bar then return end
    local state = snapshot or Api().State.Get()
    local nav = ns.nav
    local model = TopBar.Model(state, nav, nav and nav:Current() or nil, scratch)
    local all = not painted
    if not all and model.back == shown.back and model.forward == shown.forward
        and model.searchShown == shown.searchShown and model.query == shown.query
        and model.kind == shown.kind then
        return
    end
    painted = true

    if all or model.back ~= shown.back then
        back:SetButtonEnabled(model.back, ns.L.FULLPLAYER_NO_BACK)
    end
    if all or model.forward ~= shown.forward then
        forward:SetButtonEnabled(model.forward, ns.L.FULLPLAYER_NO_FORWARD)
    end
    local hidden = all or model.searchShown ~= shown.searchShown
    local queryChanged = all or model.query ~= shown.query
    -- A search still waiting for its pause belongs to the page it was typed on. The
    -- timer's own search clears the timer before it navigates, so a pending one here
    -- means somebody else moved the player.
    if timer and (queryChanged or model.kind ~= shown.kind) then CancelTimer() end
    shown.back, shown.forward = model.back, model.forward
    shown.searchShown, shown.query, shown.kind = model.searchShown, model.query, model.kind

    if hidden then
        searchBg:SetShown(model.searchShown)
        if not model.searchShown then
            CancelTimer()
            CloseDropdown()
            box:ClearFocus()
        end
    end
    -- Text the player is typing is never overwritten.
    if model.searchShown and (queryChanged or hidden) and not box:HasFocus() then
        local text = Escape(model.query)
        if box:GetText() ~= text then box:SetText(text) end
        CloseDropdown() -- text set by code is not a question to the list
    end
    if hidden or queryChanged then UpdateClear() end
end

ns.Window.OnBuild(TopBar.Build)
ns.Window.OnTheme(TopBar.Theme)
ns.Window.OnState(TopBar.Paint)
ns.Window.OnLayout(Resize)
