local _, ns = ...

-- UI/Suggest.lua: the suggestion dropdown that hangs under a search box. One
-- piece of code for both search bars (the small Search window and the Full
-- Player's top bar). The lines come from the host (ns.Link.Suggest builds
-- them), the keys and clicks go through ns.Link.SuggestKeys; this file decides
-- what to show and when, and draws it.
--
-- Layout of the file: pure helpers, then the controller (every decision, driven
-- in tests with a fake view and a fake box), then the frames (a thin view the
-- controller draws through), then Suggest.Create.
--
-- What a host forwards from its edit box (nothing else is needed):
--   OnEditFocusGained -> d:OnFocusGained()      OnEditFocusLost -> d:OnFocusLost()
--   OnTextChanged(self, userInput) -> d:OnTextChanged(userInput)
--   OnKeyDown and OnArrowPressed (same handler for both) -> d:OnKey(key)
--   OnEscapePressed -> if not d:OnEscape() then <what Escape did before> end
--   OnEnterPressed  -> if not d:OnEnter() then <run the host's own search> end
-- and d:Close() whenever the box text is set by code. The host's window hiding is
-- handled here (one HookScript on the parent). A host whose canSearch changes
-- while the list is open calls d:Refresh() (isEnabled is not watched). Hosts never
-- need to destroy a dropdown: the two windows keep theirs for the whole session,
-- and Close() leaves it subscribed to nothing. d:IsMouseOver() tells a click on
-- the dropdown from one outside it. Picking a recent does not put its text in the
-- box and Enter does not clear the focus: onPick and the host do.
--
-- Why a line acts on OnMouseDown and not on a click: pressing the mouse may take
-- the edit focus from the box before the button comes up, and the focus loss
-- must not hide the line that is being pressed. The focus loss is therefore
-- rechecked after a moment (Suggest.CloseCheck) instead of closing at once.
--
-- Why the parent is the host's window and not UIParent: the dropdown then takes
-- that window's scale and hides with it. The parent must have no clipping
-- ancestor; the dropdown is never a child of a list pane.
--
-- UNVERIFIED (to be checked in game): that OnKeyDown / OnArrowPressed fire for
-- Up and Down on a focused EditBox in this client and with which key words
-- ("UP" / "DOWN" assumed, any case accepted; a second delivery of the same key
-- at the same instant is dropped; OnArrowPressed is confirmed to fire for the
-- arrows on an EditBox with "UP" / "DOWN", OnKeyDown for them is not); that
-- Frame:SetFixedFrameStrata keeps the strata when the parent's changes; the
-- order of OnMouseDown and OnEditFocusLost; and that Escape in the focused box is not passed on to the
-- game when OnEscapePressed handled it (the windows already rely on this).
-- Controller note: the dropdown is mouse and keyboard only, like the box.
-- Input: the keys the dropdown does not use stay with the box, and no PAD* key is touched.
local Suggest = {}
ns.Suggest = Suggest

Suggest.LINE_HEIGHT = 28
Suggest.PAD = 2
Suggest.MAX_RECHECKS = 4
Suggest.CLOSE_DELAY_SECONDS = 0.1
Suggest.RECHECK_SECONDS = 0.4

local GAP = 2 -- between the box and the dropdown
local FRAME_LEVEL = 10
local COVER_INSET = 6 -- from the left edge of a line to its picture
local TEXT_GAP = 6
local MAX_CAPTION_WIDTH = 140
local REMOVE_SIZE = 20
local MARK_INSET = 2 -- from the dropdown's right edge to the position mark
local GLASS_TEXTURE = "Interface/Common/UI-Searchbox-Icon"
local GLASS_SIZE = 12
local GLASS_OFFSET_X, GLASS_OFFSET_Y = 2, -2 -- the glass is drawn up and left of the middle of its file

-- ============================================================================
-- Pure helpers
-- ============================================================================

-- Suggest.Height(count) -> the dropdown's height for `count` lines.
function Suggest.Height(count)
    if count == 0 then return 0 end
    return count * Suggest.LINE_HEIGHT + 2 * Suggest.PAD
end

-- SCROLLING. The list holds up to ns.Link.Suggest.MAX_LINES lines and shows
-- ns.Link.Suggest.MAX_VISIBLE at once, from line `first` (1-based) on. The count
-- shown at once is the builder's, read when needed, never copied.
Suggest.WHEEL_LINES = 2   -- lines a wheel notch moves
Suggest.MARK_WIDTH = 2    -- the position mark's width, in screen pixels
Suggest.MARK_MIN_HEIGHT = 8

local function PageSize()
    return ns.Link.Suggest.MAX_VISIBLE
end

-- Suggest.MaxFirst(count) -> the first line of the last full page (1 when it all fits).
function Suggest.MaxFirst(count)
    return math.max(1, (count or 0) - PageSize() + 1)
end

-- Suggest.ClampFirst(first, count) -> `first` brought into 1 .. MaxFirst(count).
function Suggest.ClampFirst(first, count)
    return math.max(1, math.min(first or 1, Suggest.MaxFirst(count)))
end

-- Suggest.WheelFirst(first, delta, count) -> the first line after a wheel move of
-- `delta` notches (positive: the wheel rolled up, showing earlier lines).
function Suggest.WheelFirst(first, delta, count)
    return Suggest.ClampFirst((first or 1) - delta * Suggest.WHEEL_LINES, count)
end

-- Suggest.KeepInView(first, highlight, count) -> the first line that keeps line
-- `highlight` (0 for none) on the page, moving the page by the least needed.
function Suggest.KeepInView(first, highlight, count)
    first = Suggest.ClampFirst(first, count)
    if not highlight or highlight < 1 then return first end
    if highlight < first then return highlight end
    local last = first + PageSize() - 1
    if highlight > last then return Suggest.ClampFirst(highlight - PageSize() + 1, count) end
    return first
end

-- Suggest.ClickIndex(first, row) -> the line a press on visible row `row` (1-based) means.
function Suggest.ClickIndex(first, row)
    return (first or 1) + row - 1
end

-- Suggest.Mark(count, first) -> top, height (pixels, from the top of the line area)
-- of the position mark, or nil when every line fits. The track is the lines' own
-- height; the bar is the share of the lines that is shown, at the matching place.
function Suggest.Mark(count, first)
    local page = PageSize()
    if (count or 0) <= page then return nil end
    local track = page * Suggest.LINE_HEIGHT
    local height = math.max(Suggest.MARK_MIN_HEIGHT, math.floor(track * page / count + 0.5))
    local maxFirst = Suggest.MaxFirst(count)
    local at = (Suggest.ClampFirst(first, count) - 1) / (maxFirst - 1)
    return math.floor((track - height) * at + 0.5), height
end

-- Suggest.CloseCheck(hasFocus, mouseOver, checks) -> "keep" | "recheck" | "close"
-- What to do some moments after the box lost its focus.
function Suggest.CloseCheck(hasFocus, mouseOver, checks)
    if hasFocus then return "keep" end
    if mouseOver and checks < Suggest.MAX_RECHECKS then return "recheck" end
    return "close"
end

-- Suggest.ArrowKey(key) -> "up" | "down" | nil, whatever the case of the word.
function Suggest.ArrowKey(key)
    if type(key) ~= "string" then return nil end
    local lowered = key:lower()
    if lowered == "up" or lowered == "down" then return lowered end
    return nil
end

-- Suggest.SameArrow(lastAt, lastKey, now, key): the same arrow at the same
-- instant is one press delivered twice (by two scripts).
function Suggest.SameArrow(lastAt, lastKey, now, key)
    return lastAt ~= nil and lastAt == now and lastKey == key
end

-- Suggest.Escaped(text): a saved search shown as the client reads text, with
-- each pipe doubled.
function Suggest.Escaped(text)
    return (tostring(text or ""):gsub("|", "||"))
end

-- The give-up time is the builder's; it is read when needed, never copied.
function Suggest.GiveUpSeconds()
    return ns.Link.Suggest.GIVE_UP_SECONDS
end

-- A library or Spotify line as the index row the lists draw, so the same
-- Browser functions read it. One table, reused: no allocation per line.
local scratch = { type = "index" }

local function AsRow(line)
    scratch.search = line.type == "spotify"
    scratch.item, scratch.kind, scratch.name = line.item, line.kind, line.name
    scratch.sub, scratch.art, scratch.count = line.sub, line.art, line.count
    scratch.cell = line.cell
    return scratch
end

-- Suggest.LineTexts(line) -> name, caption
function Suggest.LineTexts(line)
    local kind = line.type
    if kind == "recent" then return Suggest.Escaped(line.text), "" end
    if kind == "searching" then return ns.L.WOWIFY_SUGGEST_SEARCHING, "" end
    if kind == "clear" then return ns.L.WOWIFY_SUGGEST_CLEAR, "" end
    local texts = ns.Browser.RowTexts(AsRow(line))
    return texts.top, line.label or texts.bottom
end

-- Suggest.PictureFor(line) -> path, kind, left, right, top, bottom | nil
-- kind "cover": a stored cover and its cell; "icon": the Liked Songs heart;
-- "glass": a recent search's magnifier. A line whose cover has not arrived has
-- none; the cell is the line's own, or the row's place when it has none.
function Suggest.PictureFor(line)
    local kind = line.type
    if kind == "recent" then return GLASS_TEXTURE, "glass", 0, 1, 0, 1 end
    if kind ~= "library" and kind ~= "spotify" then return nil end
    local path, isIcon = ns.Browser.CoverPath(AsRow(line))
    if not path then return nil end
    if isIcon then return path, "icon", 0, 1, 0, 1 end
    return path, "cover", ns.Browser.CoverRect(line.item, line.cell)
end

-- ============================================================================
-- Controller
-- ============================================================================

-- A controller keeps the key state, the lines last asked for, and the timers.
-- `opts` is what the host passes to Create; `view` has Render(lines, highlight),
-- Hide() and MouseOver().
local Controller = {}
Controller.__index = Controller

local NO_LINES = {}

function Suggest.NewController(opts, view)
    local d = setmetatable({
        opts = opts, view = view,
        keys = ns.Link.SuggestKeys.New(),
        lines = NO_LINES, selectable = 0,
        first = 1, -- the first line shown (see SCROLLING)
        shown = false, gaveUp = false,
        token = 0, queued = false,
    }, Controller)
    -- Closures made once, not per event.
    d.runQueued = function()
        d.queued = false
        if d.unsub then d:Refresh("lines") end
    end
    d.onChange = function()
        if d.queued then return end
        d.queued = true
        C_Timer.After(0, d.runQueued)
    end
    d.onGiveUp = function()
        d.timer = nil
        d.gaveUp = true
        if d.unsub then d:Refresh("lines") end
    end
    return d
end

function Controller:IsOpen()
    return self.keys.open
end

-- Whether the pointer is over the dropdown (false while it is not built or not
-- shown), for a host that treats a click outside its window as a dismissal.
function Controller:IsMouseOver()
    return self.view.MouseOver()
end

function Controller:Typed()
    return ns.Link.Search.Unescape(self.opts.box:GetText(), true)
end

function Controller:Step(event, n, count)
    local state, action = ns.Link.SuggestKeys.Step(self.keys, event, n, count)
    self.keys = state
    return action
end

function Controller:CancelGiveUp()
    if self.timer then
        self.timer:Cancel()
        self.timer = nil
    end
end

-- A change of text (or the focus) starts the wait for Spotify's lines over.
function Controller:ArmGiveUp(typed)
    self:CancelGiveUp()
    self.gaveUp = false
    local opts = self.opts
    if opts.isEnabled() and opts.wantsSpotify(typed) then
        self.timer = C_Timer.NewTimer(Suggest.GiveUpSeconds(), self.onGiveUp)
    end
end

-- Subscribes to the two parts of the state the lines depend on while the list
-- is open (or waiting to open), and to nothing otherwise.
function Controller:Watch(on)
    if on and not self.unsub then
        local a = ns.State.Subscribe("search", self.onChange)
        local b = ns.State.Subscribe("library", self.onChange)
        local c = ns.State.Subscribe("suggest", self.onChange)
        self.unsub = function() a(); b(); c() end
    elseif not on and self.unsub then
        self.unsub()
        self.unsub = nil
    end
end

-- Draws or hides to match the key state, and watches only while it matters.
function Controller:Sync()
    local keys = self.keys
    if keys.open then
        self.shown = true
        self.view.Render(self.lines, keys.highlight, self.first)
    elseif self.shown then
        self.shown = false -- before Hide: the frame's own OnHide asks
        self.view.Hide()
    end
    -- A closed list that only holds "Searching..." waits for the lines.
    local waiting = not keys.dismissed and #self.lines > 0
    self:Watch(keys.open or waiting)
    if not (keys.open or waiting) then self:CancelGiveUp() end
end

-- Refresh(event): asks the host for the lines of the text now in the box and
-- feeds the key state. `event` is "lines" (the default), "focus", "text",
-- "up" or "down". `typed` is the box text already read, when the caller has it.
function Controller:Refresh(event, typed)
    local opts = self.opts
    if not opts.isEnabled() then
        self:Close()
        return
    end
    local lines = opts.getLines(typed or self:Typed(), self.gaveUp)
    self.lines = lines
    self.selectable = ns.Link.Suggest.SelectableCount(lines)
    self:Step(event or "lines", self.selectable)
    -- New text or a new focus starts at the top; otherwise the page stays where it is
    -- while it is still valid, and the lit line is kept on it.
    if event == "text" or event == "focus" then self.first, self.wheeled = 1, false end
    if self.wheeled and event == "lines" then
        -- The player scrolled with the wheel: a state change keeps the page where it is.
        self.first = Suggest.ClampFirst(self.first, #lines)
    else
        self.wheeled = false
        self.first = Suggest.KeepInView(self.first, self.keys.highlight, #lines)
    end
    self:Sync()
end

-- OnWheel(delta): a mouse wheel notch over the dropdown (positive: rolled up).
-- Moves the page WHEEL_LINES lines a notch, within the lines there are; the view is
-- told to look up which line is under the pointer, as the rows have new content.
function Controller:OnWheel(delta)
    if not self.keys.open then return end
    local first = Suggest.WheelFirst(self.first, delta, #self.lines)
    if first == self.first then return end
    self.first, self.wheeled = first, true
    self.view.Render(self.lines, self.keys.highlight, first, true)
end

function Controller:Close()
    self.token = self.token + 1
    self:Step("blur", 0)
    self.first, self.wheeled = 1, false
    self.lines, self.selectable = NO_LINES, 0
    self:Sync()
    self:CancelGiveUp()
end

function Controller:OnFocusGained()
    self.token = self.token + 1
    local typed = self:Typed()
    self:ArmGiveUp(typed)
    self:Refresh("focus", typed)
end

function Controller:OnTextChanged(userInput)
    if not userInput then return end
    local typed = self:Typed()
    self:ArmGiveUp(typed)
    self:Refresh("text", typed)
end

-- OnKey(key) -> true when the key was an arrow the dropdown took.
function Controller:OnKey(key)
    local arrow = Suggest.ArrowKey(key)
    if not arrow then return false end
    local now = GetTime()
    if Suggest.SameArrow(self.lastAt, self.lastKey, now, arrow) then return true end
    self.lastAt, self.lastKey = now, arrow
    if self.keys.open then
        self:Step(arrow, self.selectable)
        self.wheeled = false
        self.first = Suggest.KeepInView(self.first, self.keys.highlight, #self.lines)
        self:Sync()
        return true
    end
    if arrow == "up" or not self.opts.isEnabled() then return false end
    self:Refresh(arrow)
    return true
end

-- OnEscape() -> true when it only closed the list (the key is used up).
function Controller:OnEscape()
    local action = self:Step("escape", self.selectable)
    self:Sync()
    return action ~= nil and action.type == "close"
end

-- The Clear line, from a click or from Enter: the host empties the list, the
-- box keeps the focus.
function Controller:ClearRecents()
    self.opts.onClear()
    self:Refresh("lines")
    self.opts.box:SetFocus()
end

-- OnEnter() -> true when a line was picked; false when the host should search.
function Controller:OnEnter()
    local action = self:Step("enter", self.selectable)
    self:Sync()
    if action and action.type == "pick" then
        local line = self.lines[action.index]
        if line.type == "clear" then
            self:ClearRecents()
        else
            self.opts.onPick(line)
        end
        return true
    end
    return false
end

-- ClickLine(index): the mouse went down on line `index`.
function Controller:ClickLine(index)
    local action = self:Step("click", index, self.selectable)
    if not action then return end
    self:Sync()
    local line = self.lines[index]
    if line.type == "clear" then
        self:ClearRecents()
        return
    end
    self.opts.onPick(line)
    self.opts.box:ClearFocus()
end

-- RemoveLine(index): the x on recent line `index`.
function Controller:RemoveLine(index)
    local line = self.lines[index]
    if not (line and line.type == "recent") then return end
    if not self:Step("remove", index) then return end
    self.opts.onRemove(line)
    self:Refresh("lines")
    self.opts.box:SetFocus()
end

function Controller:CheckClose(token, checks)
    if token ~= self.token then return end
    local verdict = Suggest.CloseCheck(self.opts.box:HasFocus(), self.view.MouseOver(), checks)
    if verdict == "recheck" then
        C_Timer.After(Suggest.RECHECK_SECONDS, function() self:CheckClose(token, checks + 1) end)
    elseif verdict == "close" then
        self:Close()
    end
end

-- The box lost its focus: look again in a moment, once. Nothing is scheduled
-- for a list that is closed and waits for nothing.
function Controller:OnFocusLost()
    if not (self.keys.open or self.unsub) then return end
    self.token = self.token + 1
    local token = self.token
    C_Timer.After(Suggest.CLOSE_DELAY_SECONDS, function() self:CheckClose(token, 0) end)
end

-- ============================================================================
-- The frames
-- ============================================================================

local function SetColor(fontString, color)
    fontString:SetTextColor(color.r, color.g, color.b, color.a)
end

local function CursorOver(frame)
    local probe = frame.IsMouseOver -- ScriptRegion:IsMouseOver() exists on Forever (wiki); the guard stays for the stub
    if type(probe) ~= "function" then return false end
    local ok, over = pcall(probe, frame)
    return ok and over == true
end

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

-- The look of one line for `theme`; the content is bound separately.
local function StyleRow(row, theme)
    row.styledTheme, row.styledType, row.styledPicture = theme, row.lineType, row.pictureKind
    local hover = theme.rowHover
    row.Hover:SetColorTexture(hover.r, hover.g, hover.b, hover.a)
    ns.Themes.SetFont(row.Name, theme, theme.fontSizeBody, "")
    ns.Themes.SetFont(row.Caption, theme, theme.fontSizeSmall, "")
    ns.Themes.SetFont(row.Glyph, theme, theme.fontSizeSmall, "")
    local quiet = row.lineType == "searching" or row.lineType == "clear"
    SetColor(row.Name, quiet and theme.textMuted or theme.textBody)
    SetColor(row.Caption, theme.textMuted)
    SetColor(row.Glyph, theme.textMuted)
    local tint = (row.pictureKind == "icon" or row.pictureKind == "glass") and theme.buttonIcon
    if tint then
        row.Cover:SetVertexColor(tint.r, tint.g, tint.b, tint.a or 1)
    else
        row.Cover:SetVertexColor(1, 1, 1, 1)
    end
end

local function PaintRowHover(row)
    row.Hover:SetShown(row.lit == true or row.over == true)
end

-- Binds one line to one row frame. Rows are reused; every field is set again.
local function BindRow(row, line, theme, lit)
    row.lineType, row.lit = line.type, lit
    local name, caption = Suggest.LineTexts(line)
    local path, kind, left, right, top, bottom = Suggest.PictureFor(line)
    row.pictureKind = kind
    local side = Suggest.LINE_HEIGHT - 8
    local cover = row.Cover
    if path then
        local size = side
        if kind == "icon" then size = math.floor(side * 0.6) elseif kind == "glass" then size = GLASS_SIZE end
        cover:SetSize(size, size)
        cover:ClearAllPoints()
        if kind == "glass" then
            cover:SetPoint("CENTER", row, "LEFT", COVER_INSET + side / 2 + GLASS_OFFSET_X, GLASS_OFFSET_Y)
        else
            cover:SetPoint("CENTER", row, "LEFT", COVER_INSET + side / 2, 0)
        end
        cover:SetTexture(path)
        if kind == "cover" and line.type == "spotify" and ns.TimingOn then ns.Timing.Tex("covers", line.item) end
        cover:SetTexCoord(left, right, top, bottom)
        cover:Show()
    else
        cover:SetTexture(nil)
        cover:Hide()
    end
    -- Restyled only when the theme, the kind of line or its picture changed;
    -- a theme change restyles every shown row through the frame's own hook.
    if row.styledTheme ~= theme or row.styledType ~= line.type or row.styledPicture ~= kind then
        StyleRow(row, theme)
    end

    local isRecent = line.type == "recent"
    row.Remove:SetShown(isRecent)
    local rightEdge = -COVER_INSET
    if isRecent then rightEdge = -(COVER_INSET + REMOVE_SIZE) end

    local captionText = row.Caption
    -- A long label ("Playlist - owner") is cut by the width given below, as every caption
    -- is (word wrap off): one measure, and no cut inside a doubled pipe.
    captionText:SetText(caption)
    row.Name:SetText(name)
    row.Name:ClearAllPoints()
    row.Name:SetPoint("LEFT", row, "LEFT", COVER_INSET + side + TEXT_GAP, 0)
    if caption ~= "" then
        local width = math.min(math.ceil(ns.Widgets.NaturalTextWidth(captionText)), MAX_CAPTION_WIDTH)
        captionText:SetWidth(width)
        captionText:ClearAllPoints()
        captionText:SetPoint("RIGHT", row, "RIGHT", rightEdge, 0)
        captionText:Show()
        row.Name:SetPoint("RIGHT", row, "RIGHT", rightEdge - width - TEXT_GAP, 0)
    else
        captionText:Hide()
        row.Name:SetPoint("RIGHT", row, "RIGHT", rightEdge, 0)
    end
    PaintRowHover(row)
end

-- The frames are made on the first Render. Returns the view the controller
-- draws through (its `controller` field is set by Create).
local function NewView(parent, opts)
    local view = { first = 1 } -- first: the line the top row shows (the controller's, as last drawn)
    local frame
    local rows = {}

    local function MakeRow(index)
        local row = CreateFrame("Button", nil, frame)
        row:SetHeight(Suggest.LINE_HEIGHT)
        local y = -(Suggest.PAD + (index - 1) * Suggest.LINE_HEIGHT)
        row:SetPoint("TOPLEFT", frame, "TOPLEFT", Suggest.PAD, y)
        row:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -Suggest.PAD, y)
        row.index = index
        row.Hover = row:CreateTexture(nil, "BACKGROUND")
        row.Hover:SetAllPoints(row)
        row.Hover:Hide()
        row.Cover = row:CreateTexture(nil, "ARTWORK")
        row.Name = row:CreateFontString(nil, "OVERLAY")
        row.Caption = row:CreateFontString(nil, "OVERLAY")
        local theme = ns.Themes.Current()
        ns.Themes.SetFont(row.Name, theme, theme.fontSizeBody, "") -- a font before any text
        ns.Themes.SetFont(row.Caption, theme, theme.fontSizeSmall, "")
        row.Name:SetJustifyH("LEFT")
        row.Name:SetWordWrap(false)
        row.Caption:SetJustifyH("RIGHT")
        row.Caption:SetWordWrap(false)

        local remove = CreateFrame("Button", nil, row)
        remove:SetSize(REMOVE_SIZE, REMOVE_SIZE)
        remove:SetPoint("RIGHT", row, "RIGHT", -COVER_INSET + 2, 0)
        remove:Hide()
        row.Glyph = remove:CreateFontString(nil, "OVERLAY")
        ns.Themes.SetFont(row.Glyph, theme, theme.fontSizeSmall, "")
        row.Glyph:SetPoint("CENTER", remove, "CENTER", 0, 0)
        row.Glyph:SetText(ns.L.WOWIFY_UI_CLOSE_GLYPH)
        row.Remove = remove

        -- Acts on the mouse going down: see the header.
        row:SetScript("OnMouseDown", function(self, button)
            if button == "LeftButton" and view.controller then
                view.controller:ClickLine(Suggest.ClickIndex(view.first, self.index))
            end
        end)
        row:SetScript("OnEnter", function(self)
            self.over = true
            PaintRowHover(self)
        end)
        row:SetScript("OnLeave", function(self)
            -- Leaving for the x (a child) is still inside the line.
            self.over = CursorOver(self)
            PaintRowHover(self)
        end)
        remove:SetScript("OnMouseDown", function(_, button)
            if button == "LeftButton" and view.controller then
                view.controller:RemoveLine(Suggest.ClickIndex(view.first, row.index))
            end
        end)
        remove:SetScript("OnEnter", function(self)
            local theme_ = ns.Themes.Current()
            SetColor(row.Glyph, theme_.textBody)
            if GameTooltip then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetText(ns.L.WOWIFY_SUGGEST_REMOVE_TIP)
                GameTooltip:Show()
            end
        end)
        remove:SetScript("OnLeave", function()
            SetColor(row.Glyph, ns.Themes.Current().textMuted)
            if GameTooltip then GameTooltip:Hide() end
        end)
        return row
    end

    local function Build()
        frame = CreateFrame("Frame", nil, parent)
        frame:Hide()
        frame:SetFrameStrata("FULLSCREEN_DIALOG")
        -- UNVERIFIED: whether a parent's strata change would carry over without this.
        if frame.SetFixedFrameStrata then frame:SetFixedFrameStrata(true) end
        -- The level is kept too, so a parent that raises its own level cannot shift this one.
        -- Both methods exist on this client (libraries installed there call them unguarded).
        if frame.SetFixedFrameLevel then frame:SetFixedFrameLevel(true) end
        frame:SetFrameLevel(FRAME_LEVEL)
        frame:SetPoint("TOPLEFT", opts.anchor, "BOTTOMLEFT", 0, -GAP)
        frame:SetPoint("TOPRIGHT", opts.anchor, "BOTTOMRIGHT", 0, -GAP)
        frame:EnableMouse(true) -- clicks on the list must not fall through
        frame.Bg = frame:CreateTexture(nil, "BACKGROUND")
        frame.Bg:SetAllPoints(frame)
        frame.Border = MakeBorder(frame)
        -- The wheel over the dropdown scrolls it and goes no further (a frame that takes
        -- the wheel is not passed over for the list or page under it).
        -- UNVERIFIED: EnableMouseWheel / OnMouseWheel on this client, and that the row
        -- buttons (mouse on, wheel off) leave the wheel to this frame.
        frame:EnableMouseWheel(true)
        frame:SetScript("OnMouseWheel", function(_, delta)
            if view.controller then view.controller:OnWheel(delta) end
        end)
        -- The position mark: drawn only while there are more lines than fit.
        frame.Mark = frame:CreateTexture(nil, "OVERLAY")
        ns.Widgets.SetHairline(frame.Mark, "w", Suggest.MARK_WIDTH)
        frame.Mark:Hide()
        ns.Widgets.AttachThemeAutoRestyle(frame, function(theme)
            local bg, edge = theme.barBg, theme.buttonBorder
            local mark = theme.textMuted
            frame.Mark:SetColorTexture(mark.r, mark.g, mark.b, mark.a)
            frame.Bg:SetColorTexture(bg.r, bg.g, bg.b, bg.a)
            for _, line in ipairs(frame.Border) do
                line:SetColorTexture(edge.r, edge.g, edge.b, edge.a)
            end
            for _, row in ipairs(rows) do
                if row.lineType then StyleRow(row, theme) end
            end
        end)
    end

    -- Binds the lines first .. first + MAX_VISIBLE - 1 to the row frames (made once) and
    -- hides the rows that are not needed. `rederive`: the rows have new content under a
    -- pointer that did not move (a wheel notch), so which row it is over is asked again.
    function view.Render(lines, highlight, first, rederive)
        if not frame then Build() end
        local theme = ns.Themes.Current()
        local total = #lines
        first = Suggest.ClampFirst(first, total)
        view.first = first
        local count = math.min(total - first + 1, ns.Link.Suggest.MAX_VISIBLE)
        for i = 1, count do
            local row = rows[i]
            if not row then
                row = MakeRow(i)
                rows[i] = row
            end
            if rederive then row.over = CursorOver(row) end
            BindRow(row, lines[first + i - 1], theme, first + i - 1 == highlight)
            row:Show()
        end
        for i = count + 1, #rows do
            rows[i].lineType = nil
            rows[i]:Hide()
        end
        frame:SetHeight(Suggest.Height(count))
        local top, height = Suggest.Mark(total, first)
        if top then
            frame.Mark:ClearAllPoints()
            frame.Mark:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -MARK_INSET, -(Suggest.PAD + top))
            frame.Mark:SetHeight(height)
            frame.Mark:Show()
        else
            frame.Mark:Hide()
        end
        if not frame:IsShown() then frame:Show() end
        if ns.TimingOn then ns.Timing.Painted("suggest") end
    end

    function view.Hide()
        if not frame then return end
        for i = 1, #rows do rows[i].over = false end
        frame:Hide()
    end

    function view.MouseOver()
        return frame ~= nil and frame:IsShown() and CursorOver(frame)
    end

    return view
end

-- Suggest.Create(parent, opts) -> the dropdown (a controller; see the header
-- for what the host forwards to it).
--   opts.box          the EditBox
--   opts.anchor       the frame the dropdown hangs from (its width is taken)
--   opts.getLines(typed, gaveUp) -> lines
--   opts.isEnabled() -> boolean       false shows nothing at all
--   opts.wantsSpotify(typed) -> boolean
--   opts.onPick(line)  opts.onRemove(line)  opts.onClear()
-- The frame is not built until the first time there is something to show.
function Suggest.Create(parent, opts)
    local view = NewView(parent, opts)
    local d = Suggest.NewController(opts, view)
    view.controller = d
    -- The host's window hiding closes the list, built frame or not.
    if parent.HookScript then
        parent:HookScript("OnHide", function()
            if d.keys.open or d.unsub then d:Close() end
        end)
    end
    return d
end
