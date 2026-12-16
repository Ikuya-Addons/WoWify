-- UI/Panes/Lyrics.lua -- the Lyrics tab pane for the expanded layout's tab
-- strip. It renders ns.State.Get().lyrics, an array of { time = seconds,
-- text = string }, up to five lines at a time. A line too long for the pane's
-- width wraps onto further rows; lines are then dropped from the far ends
-- (Lyrics.Fit) so that what is shown fits the pane's height.
--
-- SYNCED lyrics (lyricsSynced ~= false) follow the song: the current line is
-- highlighted in textAccent and centred, and the view moves on exactly when the
-- next line starts. That is done with one C_Timer timer aimed at the next
-- line's start (Lyrics.NextWake), re-aimed after every render and on every
-- State change (play, pause, seek, track), never more often than MIN_WAKE and
-- never later than MAX_WAKE (so drift and seeks are caught). The timer exists
-- ONLY while this pane is visible, lyrics are enabled, the link is connected
-- and the track is playing; there is no OnUpdate. Clicking a line seeks the
-- song to that line by the seek bar's own path (ns.Player.SeekTo). The mouse
-- wheel looks through the lines without touching the song: the view then stays
-- where it was scrolled to (the highlight still moves on) until the follow
-- button in the pane's corner, a click on a line, scrolling back onto the
-- current line or a new song returns it to following.
--
-- UNSYNCED lyrics (lyricsSynced == false: every time is 0) are a plain list in
-- the muted style, scrolled with the mouse wheel over the pane, one line per
-- notch, starting at the top for each song. No highlight, no timer.
--
-- The decisions are kept in pure functions (LineAt, NextWake, WakeDelay,
-- FirstVisible, ClampScroll, Fit, Browse, SlotText, EmptyMessageKey, ShouldTick), tested
-- headlessly in tests/panes_spec.lua; the frames are checked in the simulator.
--
-- A non-empty string in State.lyrics is accepted and normalized to one line at
-- time 0 (see NormalizeLines); a table is assumed to be in the real
-- { time, text } shape. nil is no lyrics. Fixture.lua fills the lines of its
-- fake tracks itself; the real ones come from Link/Lyrics.lua.
--
-- Settings.lua's "Enable lyrics" checkbox (ns.db.lyricsEnabled, on when unset)
-- gates what Render() shows and whether the timer may exist. There is no change
-- notification for a plain ns.db field, so a toggle flipped while the pane is
-- shown takes effect on its next re-render (the next State change or show).

local _, ns = ...

ns.Panes = ns.Panes or {}
local Panes = ns.Panes
Panes.Lyrics = Panes.Lyrics or {}
local Lyrics = Panes.Lyrics

-- ============================================================================
-- Pure helpers (headlessly tested -- tests/panes_spec.lua)
-- ============================================================================

-- The timer is never aimed closer than this, nor farther than MAX_WAKE.
local MIN_WAKE = 0.05
local MAX_WAKE = 5

-- ns.Panes.Lyrics.LineAt(lines, position) -> index | nil
--
-- `lines` is an array of { time = seconds, text = string }, ascending by
-- time (this function does not sort). Returns the 1-based index of the LAST
-- line whose time is <= position -- the lyrics-sync convention ("the line that
-- started most recently").
--
-- Returns nil, without erroring, for every "nothing to select" case: no
-- lines at all, no position to compare against (nil), or a position before the
-- first line's time (selects nothing, not line 1: that line has not started).
function Lyrics.LineAt(lines, position)
    if type(lines) ~= "table" or #lines == 0 or position == nil then
        return nil
    end

    local selected = nil
    for i = 1, #lines do
        local line = lines[i]
        if type(line) == "table" and type(line.time) == "number" and line.time <= position then
            selected = i
        end
    end

    return selected
end

-- ns.Panes.Lyrics.NextWake(lines, position) -> seconds | nil
--
-- Pure: how long until the next line starts, i.e. the first line whose time is
-- after `position`. nil when there is none (the last line is current, the
-- lyrics are unsynced, there are no lines) or when there is no position.
function Lyrics.NextWake(lines, position)
    if type(lines) ~= "table" or type(position) ~= "number" then
        return nil
    end
    for i = 1, #lines do
        local line = lines[i]
        if type(line) == "table" and type(line.time) == "number" and line.time > position then
            return line.time - position
        end
    end
    return nil
end

-- ns.Panes.Lyrics.WakeDelay(wake) -> seconds | nil
--
-- Pure: the delay a timer is aimed with for a NextWake result, held between
-- MIN_WAKE and MAX_WAKE. nil in, nil out.
function Lyrics.WakeDelay(wake)
    if type(wake) ~= "number" then
        return nil
    end
    return math.max(MIN_WAKE, math.min(MAX_WAKE, wake))
end

-- ns.Panes.Lyrics.FirstVisible(count, currentIndex, slots, scroll, synced) -> index
--
-- Pure: the index of the line shown in the first slot. Synced lyrics keep the
-- current line in the middle slot, but never start above line 1; before the
-- first line starts (currentIndex nil) the lines are shown from the top.
-- Unsynced lyrics start `scroll` lines down, clamped so the last slots stay full.
function Lyrics.FirstVisible(count, currentIndex, slots, scroll, synced)
    if synced == false then
        local top = Lyrics.ClampScroll(scroll, count, slots)
        return top + 1
    end
    if currentIndex == nil then
        return 1
    end
    return math.max(1, currentIndex - math.floor(slots / 2))
end

-- ns.Panes.Lyrics.ClampScroll(scroll, count, slots) -> whole number
--
-- Pure: the number of lines scrolled past, held between 0 and what leaves the
-- last line in the last slot.
function Lyrics.ClampScroll(scroll, count, slots)
    local most = math.max(0, (count or 0) - (slots or 0))
    scroll = math.floor(tonumber(scroll) or 0)
    return math.max(0, math.min(most, scroll))
end

-- ns.Panes.Lyrics.Fit(heights, anchor, available, downFirst) -> from, to, total
--
-- Pure: which run of lines is shown when each needs `heights[i]` of the
-- `available` height. The run always holds `anchor` (even when that line
-- alone is taller than the pane) and grows a line at a time while the next one
-- still fits whole: below and above in turn, or, with `downFirst`, below until
-- nothing more fits and only then above. A side stops growing at the first
-- line that does not fit. Returns nil for no heights.
function Lyrics.Fit(heights, anchor, available, downFirst)
    local count = type(heights) == "table" and #heights or 0
    if count == 0 then
        return nil
    end
    anchor = math.max(1, math.min(count, math.floor(tonumber(anchor) or 1)))
    available = tonumber(available) or 0

    local from, to, total = anchor, anchor, heights[anchor]
    local upOpen, downOpen, turnDown = true, true, true
    while upOpen or downOpen do
        local goDown
        if downFirst then
            goDown = downOpen
        else
            goDown = (turnDown and downOpen) or not upOpen
        end
        if goDown then
            local height = heights[to + 1]
            if height and total + height <= available then
                to, total = to + 1, total + height
            else
                downOpen = false
            end
        else
            local height = from > 1 and heights[from - 1] or nil
            if height and total + height <= available then
                from, total = from - 1, total + height
            else
                upOpen = false
            end
        end
        turnDown = not turnDown
    end
    return from, to, total
end

-- ns.Panes.Lyrics.Browse(browse, currentIndex, delta, count) -> index | nil
--
-- Pure: the line synced lyrics are scrolled to after one wheel notch (`delta`
-- above 0 is up, towards line 1). `browse` is the line scrolled to so far,
-- nil while the view follows the song; scrolling starts from the current line.
-- Returns nil for "follow the song": when the notch lands on the current line
-- (or on line 1 before any line has started), or when there is nothing to scroll.
function Lyrics.Browse(browse, currentIndex, delta, count)
    count = tonumber(count) or 0
    if count <= 0 or type(delta) ~= "number" or delta == 0 then
        return browse
    end
    local from = browse or currentIndex or 1
    local to = math.max(1, math.min(count, from + (delta > 0 and -1 or 1)))
    if to == (currentIndex or 1) then
        return nil
    end
    return to
end

-- ns.Panes.Lyrics.SlotText(text, isCurrent, pauseText) -> string
--
-- Pure: what a slot shows. An empty line is a pause between verses: blank,
-- except as the current line, which shows `pauseText`.
function Lyrics.SlotText(text, isCurrent, pauseText)
    if text == nil or text == "" then
        return isCurrent and pauseText or ""
    end
    return text
end

-- ns.Panes.Lyrics.EmptyMessageKey(lyricsEnabled, hasLines, status) -> ns.L key name | nil
--
-- Pure: which "nothing to show" message (if any) the empty-state label carries.
-- Lyrics being disabled wins over everything. With no lines, a fetch in
-- progress (status "loading") says so, anything else is "no lyrics". Returns nil
-- (render the real lines) only when enabled AND there is something to show.
function Lyrics.EmptyMessageKey(lyricsEnabled, hasLines, status)
    if not lyricsEnabled then
        return "WOWIFY_PANE_LYRICS_DISABLED"
    elseif not hasLines then
        if status == "loading" then
            return "WOWIFY_PANE_LYRICS_LOADING"
        end
        return "WOWIFY_PANE_LYRICS_EMPTY"
    end
    return nil
end

-- ns.Panes.Lyrics.ShouldTick(lyricsEnabled, isVisible, connected, playing, synced) -> boolean
--
-- Pure: every condition under which the follow timer may exist; any single
-- false means no timer (and an existing one must go). `synced` is the State
-- field lyricsSynced: only an explicit false (unsynced lyrics) forbids it.
function Lyrics.ShouldTick(lyricsEnabled, isVisible, connected, playing, synced)
    return lyricsEnabled == true and isVisible == true and connected == true and playing == true
        and synced ~= false
end

-- See this file's header comment for why this adapter exists.
local function NormalizeLines(rawLyrics)
    if type(rawLyrics) == "table" then
        return rawLyrics
    elseif type(rawLyrics) == "string" and rawLyrics ~= "" then
        return { { time = 0, text = rawLyrics } }
    end
    return {}
end

-- ============================================================================
-- Frame assembly (never exercised by the headless harness; verified in the
-- UIForever simulator)
-- ============================================================================

local VISIBLE_SLOTS = 5 -- odd, so the current line has an equal number above/below it.
local LINE_HEIGHT = 18 -- a one-row line; a wrapped line is taller
local LINE_PADDING = 6 -- what a line's height adds to its text's
local LARGE_SLOTS = 11 -- a large pane; odd for the same reason
local LARGE_CURRENT_GROW = 3 -- added to the theme's title size for the current line
local LARGE_OTHER_GROW = 2 -- added to the theme's body size for the other lines
local LARGE_LINE_HEIGHT = 26
local LARGE_LINE_PADDING = 12
local FOLLOW_BUTTON_SIZE = 18
local FOLLOW_BUTTON_GAP = 4 -- between the window's bottom edge and the button under it
local FOLLOW_GLYPH_OFFSET = -3 -- "^" is drawn in the upper half of its line

-- Settings.lua's "Enable lyrics" checkbox, read fresh on every call (there
-- is no change notification for a plain ns.db field). Missing ns.db or a
-- never-set field both mean "on".
local function LyricsEnabled()
    return (ns.db == nil) or (ns.db.lyricsEnabled ~= false)
end

-- What a right click on a line does. `opts.onRightClick` set to a function
-- replaces the default; `false` means nothing; unset means `default`.
-- Returns the function to call, or nil for nothing.
function Lyrics.RightClickAction(opts, default)
    local custom = opts and opts.onRightClick
    if custom == false then
        return nil
    elseif custom ~= nil then
        return custom
    end
    return default
end

-- The frame the Follow button sits inside, or nil for the default place under
-- the outermost window.
function Lyrics.FollowAnchor(opts)
    return opts and opts.followAnchor or nil
end

-- ns.Panes.Lyrics.SlotCount(opts) -> how many lines a pane can show at once. Odd,
-- so the current line has an equal number above and below it.
function Lyrics.SlotCount(opts)
    return opts and opts.large and LARGE_SLOTS or VISIBLE_SLOTS
end

-- ns.Panes.Lyrics.Sizes(opts, theme) -> currentSize, otherSize, lineHeight, linePadding
-- The font size of the current line and of the others, the height of a
-- one-row line and what a line's height adds to its text's. A large pane (a
-- tall, roomy place such as a side panel) grows them from the same theme sizes.
function Lyrics.Sizes(opts, theme)
    if opts and opts.large then
        return theme.fontSizeTitle + LARGE_CURRENT_GROW, theme.fontSizeBody + LARGE_OTHER_GROW,
            LARGE_LINE_HEIGHT, LARGE_LINE_PADDING
    end
    return theme.fontSizeBody, theme.fontSizeSmall, LINE_HEIGHT, LINE_PADDING
end

-- `opts` (optional): `large`, true for more lines in bigger text;
-- `followAnchor`, a frame the Follow button is placed
-- inside; `onRightClick`, a function called for a right click on a line in
-- place of the player window's menu, or false for no action.
function Lyrics.Create(parent, opts)
    local frame = CreateFrame("Frame", nil, parent)
    local slots = Lyrics.SlotCount(opts)

    local shownLines = {} -- the lines of the last render, for the click targets
    local scroll = 0 -- unsynced lyrics: lines scrolled past
    local scrollKey -- the song the scroll belongs to
    local browse -- synced lyrics: the line scrolled to, nil while following the song
    local onWheel -- forward-declared: the slots' click targets pass the wheel on to it

    frame.Slots = {}
    frame.Buttons = {}

    -- A slot's colour: the accent for the current line, the body colour for a
    -- line under the pointer that a click would seek to, else muted.
    local function ColorSlot(slot)
        local theme = ns.Themes.Current()
        local button = frame.Buttons[slot]
        local color = theme.textMuted
        if button.isCurrent then
            color = theme.textAccent
        elseif button.canSeek and button:IsShown() and button:IsMouseOver() then
            color = theme.textBody
        end
        frame.Slots[slot]:SetTextColor(color.r, color.g, color.b, color.a)
    end
    for i = 1, slots do
        local fs = frame:CreateFontString(nil, "OVERLAY")
        -- Placeholder font immediately on creation, before anything else
        -- touches it (UI/Widgets.lua's SetPlaceholderFont comment): a freshly
        -- created FontString throws on :SetText() if no font was ever set, and
        -- the real font below only gets applied in Render.
        local placeholderTheme = ns.Themes.Current()
        ns.Themes.SetFont(fs, placeholderTheme, placeholderTheme.fontSizeSmall, "")
        fs:SetJustifyH("CENTER")
        -- A line longer than the pane is wide wraps; Render gives the slot its
        -- width, measures it and places it. A slot never gets a height of its
        -- own: a height left from a short line would cut the next, longer one.
        fs:SetWordWrap(true)
        fs:Hide()
        frame.Slots[i] = fs

        -- The slot's click target, created once.
        local button = CreateFrame("Button", nil, frame)
        button:RegisterForClicks("LeftButtonUp")
        button:SetScript("OnEnter", function() ColorSlot(i) end)
        button:SetScript("OnLeave", function() ColorSlot(i) end)
        button:SetScript("OnMouseWheel", function(_, delta)
            if onWheel then onWheel(delta) end
        end)
        -- A line takes the mouse, so the player window's right-click menu is
        -- opened from here.
        button:SetScript("OnMouseUp", function(_, mouseButton)
            if mouseButton ~= "RightButton" then return end
            local action = Lyrics.RightClickAction(opts, ns.Player and ns.Player.ToggleQuickMenu)
            if action then action() end
        end)
        button:SetScript("OnClick", function()
            local state = ns.State.Get()
            local line = shownLines[button.lineIndex or 0]
            if line and state.lyricsSynced ~= false and ns.Player and ns.Player.SeekTo then
                browse = nil
                ns.Player.SeekTo(line.time)
            end
        end)
        button:Hide()
        frame.Buttons[i] = button
    end

    frame.Empty = ns.Widgets.CreateLabel(frame, "muted")
    frame.Empty:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    frame.Empty:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    frame.Empty:SetJustifyH("CENTER")
    frame.Empty:SetWordWrap(true)
    -- Real text is set on every Render() below; this placeholder only has to
    -- be non-empty before the first real font assignment.
    frame.Empty:SetText(ns.L.WOWIFY_PANE_LYRICS_EMPTY)

    local Render -- forward-declared: the follow button renders

    -- Shown only while synced lyrics are scrolled away from the song.
    frame.Follow = ns.Widgets.CreateIconButton(frame, {
        size = FOLLOW_BUTTON_SIZE,
        icon = { glyph = ns.L.WOWIFY_PANE_LYRICS_FOLLOW_GLYPH, offsetY = FOLLOW_GLYPH_OFFSET },
        tooltip = ns.L.WOWIFY_PANE_LYRICS_FOLLOW_TIP,
        tooltipAnchor = "ANCHOR_LEFT",
        onClick = function()
            browse = nil
            Render()
        end,
    })
    -- The button hangs under the window the pane is in, at its right end, so
    -- it covers no line. The window is the pane's outermost ancestor.
    local function PlaceFollow()
        local anchor = Lyrics.FollowAnchor(opts)
        if anchor then
            frame.Follow:ClearAllPoints()
            frame.Follow:SetPoint("BOTTOMRIGHT", anchor, "BOTTOMRIGHT", -FOLLOW_BUTTON_GAP, FOLLOW_BUTTON_GAP)
            return
        end
        local window = frame
        while window:GetParent() and window:GetParent() ~= UIParent do
            window = window:GetParent()
        end
        frame.Follow:ClearAllPoints()
        frame.Follow:SetPoint("TOPRIGHT", window, "BOTTOMRIGHT", 0, -FOLLOW_BUTTON_GAP)
    end
    PlaceFollow()
    frame.Follow:SetFrameLevel(frame:GetFrameLevel() + 5) -- above the lines' click targets
    frame.Follow:Hide()

    local timer = nil

    local function CancelTimer()
        if timer then
            timer:Cancel()
            timer = nil
        end
    end

    -- Renders up to `slots` lines (see Lyrics.FirstVisible), fewer when
    -- wrapped lines leave no room for all of them (see Lyrics.Fit).
    function Render()
        local theme = ns.Themes.Current()
        local currentSize, otherSize, lineHeight, linePadding = Lyrics.Sizes(opts, theme)
        local state = ns.State.Get()
        local lines = NormalizeLines(state.lyrics)
        shownLines = lines

        local emptyKey = Lyrics.EmptyMessageKey(LyricsEnabled(), #lines > 0, state.lyricsStatus)
        if emptyKey then
            for i = 1, slots do
                frame.Slots[i]:Hide()
                frame.Buttons[i]:Hide()
            end
            frame.Empty:SetText(ns.L[emptyKey])
            frame.Empty:Show()
            frame.Follow:Hide()
            frame:EnableMouseWheel(false)
            return
        end
        frame.Empty:Hide()

        local synced = state.lyricsSynced ~= false
        frame:EnableMouseWheel(true)

        -- A new song starts at the top.
        local key = tostring(state.lyricsHeldRev) .. "\n" .. tostring(state.title)
        if key ~= scrollKey then
            scrollKey, scroll, browse = key, 0, nil
        end
        if not synced then
            browse = nil
        elseif browse then
            browse = math.max(1, math.min(#lines, browse))
        end
        if browse and not frame.Follow:IsShown() then
            PlaceFollow()
        end
        frame.Follow:SetShown(browse ~= nil)
        -- Wrapped lines can leave room for one line only, so the last line may
        -- have to be scrolled to the top to be reached.
        scroll = Lyrics.ClampScroll(scroll, #lines, 1)

        local currentIndex = nil
        if synced then
            local position = state.connected and ns.State.EffectivePosition() or nil
            currentIndex = Lyrics.LineAt(lines, position)
        end
        -- The candidates: `slots` lines, slot k holding line first-1+k.
        -- Unsynced lyrics near their end keep the slots full, so the lines
        -- above the scrolled-to one can fill the pane.
        local first
        if synced then
            first = Lyrics.FirstVisible(#lines, browse or currentIndex, slots, scroll, synced)
        else
            first = math.max(1, math.min(scroll + 1, #lines - slots + 1))
        end

        local width = frame:GetWidth() or 0
        local available = frame:GetHeight() or 0
        if available <= 0 then
            available = slots * lineHeight
        end

        -- Each candidate gets its text, font and width, then says how tall it is.
        local heights, textHeights = {}, {}
        for slot = 1, slots do
            local lineIndex = first - 1 + slot
            local fs = frame.Slots[slot]
            local line = lines[lineIndex]
            if line then
                local isCurrent = currentIndex ~= nil and lineIndex == currentIndex
                if isCurrent then
                    ns.Themes.SetFont(fs, theme, currentSize, "")
                else
                    ns.Themes.SetFont(fs, theme, otherSize, "")
                end
                frame.Buttons[slot].isCurrent = isCurrent
                if width > 0 then
                    fs:SetWidth(width)
                end
                fs:SetText(Lyrics.SlotText(line.text, isCurrent, ns.L.WOWIFY_PANE_LYRICS_PAUSE))
                local textHeight = math.ceil(fs.GetStringHeight and fs:GetStringHeight() or 0)
                textHeights[slot] = textHeight
                heights[slot] = math.max(lineHeight, textHeight + linePadding)
            end
        end

        -- The run that fits: around the current line (or the one scrolled
        -- to), or for a list down from the scrolled-to one.
        local anchor = (synced and (browse or currentIndex) or scroll + 1) - first + 1
        local from, to, total = Lyrics.Fit(heights, anchor, available, not synced)
        from, to, total = from or 1, to or 0, total or 0
        if not synced then
            -- The scroll is where the view really starts, so no wheel notch is
            -- spent on a position that looks the same.
            scroll = first - 1 + from - 1
        end

        -- Synced lyrics sit in the middle of the pane, a list starts at its top.
        local y = synced and math.floor(math.max(0, available - total) / 2) or 0
        for slot = 1, slots do
            local fs = frame.Slots[slot]
            local button = frame.Buttons[slot]
            if slot < from or slot > to then
                fs:Hide()
                button:Hide()
            else
                local height = heights[slot]
                fs:ClearAllPoints()
                -- The text sits in the middle of its row.
                fs:SetPoint("TOP", frame, "TOP", 0, -(y + math.floor((height - textHeights[slot]) / 2)))
                fs:Show()
                button:ClearAllPoints()
                button:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -y)
                button:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, -y)
                button:SetHeight(height)
                button.lineIndex = first - 1 + slot
                button:EnableMouse(synced)
                button:EnableMouseWheel(true)
                button:Show()
                -- Only a line with words is worth pointing out as a seek target.
                button.canSeek = synced and (shownLines[button.lineIndex].text or "") ~= ""
                ColorSlot(slot)
                y = y + height
            end
        end
    end

    -- One line per wheel notch. Synced lyrics stop following the song while
    -- they are scrolled away from it (Lyrics.Browse).
    function onWheel(delta)
        local state = ns.State.Get()
        if type(delta) ~= "number" or delta == 0 then return end
        local lines = NormalizeLines(state.lyrics)
        local count = #lines
        if state.lyricsSynced ~= false then
            local position = state.connected and ns.State.EffectivePosition() or nil
            browse = Lyrics.Browse(browse, Lyrics.LineAt(lines, position), delta, count)
            Render()
            return
        end
        scroll = Lyrics.ClampScroll(scroll + (delta > 0 and -1 or 1), count, 1)
        Render()
    end
    frame:SetScript("OnMouseWheel", function(_, delta) onWheel(delta) end)

    local Aim

    local function OnWake()
        timer = nil
        Render()
        Aim()
    end

    -- Aims the one timer at the next line's start. Re-evaluated after every
    -- render and on every State change, so it always matches what is playing.
    function Aim()
        CancelTimer()
        local state = ns.State.Get()
        if not Lyrics.ShouldTick(LyricsEnabled(), frame:IsVisible(), state.connected, state.playing,
            state.lyricsSynced) then
            return
        end
        local position = ns.State.EffectivePosition()
        local delay = Lyrics.WakeDelay(Lyrics.NextWake(NormalizeLines(state.lyrics), position))
        if delay then
            timer = C_Timer.NewTimer(delay, OnWake)
        end
    end

    local stateUnsubscribe

    -- Theme half via the exported helper (handles the "already visible at
    -- attach time" bootstrap correctly); State half + timer lifecycle layered
    -- on top via HookScript, same pattern as UI/Panes/List.lua.
    ns.Widgets.AttachThemeAutoRestyle(frame, function()
        Render()
    end)

    -- Factored out of the OnShow hook so it can also run once, directly, when
    -- the pane is already effectively visible at construction (OnShow never
    -- fires then).
    local function OnShow()
        if not stateUnsubscribe then
            stateUnsubscribe = ns.State.Subscribe("*", function()
                Render()
                Aim()
            end)
        end
        Render()
        Aim()
        -- Opening the tab mid-song starts the fetch now, not at the link's next tick.
        local session = ns.Link and ns.Link.Session
        if session and session.Poke then
            C_Timer.After(0, session.Poke)
        end
    end

    local function OnHide()
        if stateUnsubscribe then
            stateUnsubscribe()
            stateUnsubscribe = nil
        end
        -- Unconditional: hidden must always mean "no timer".
        CancelTimer()
    end

    -- A wrap depends on the pane's width, so a resized pane is laid out again.
    frame:HookScript("OnSizeChanged", function()
        if frame:IsVisible() then
            Render()
        end
    end)

    frame:HookScript("OnShow", OnShow)
    frame:HookScript("OnHide", OnHide)

    if frame:IsVisible() then
        OnShow()
    end

    return frame
end
