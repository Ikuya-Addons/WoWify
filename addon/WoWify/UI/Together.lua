-- UI/Together.lua -- the Listen Along window: start or end a session, see who is
-- listening, what is coming up, and chat. A window of its own beside the expanded
-- player, like the Playlists window (UI/Browser.lua, whose position helpers it
-- reuses): built lazily on the first Show, draggable by its header, its place
-- saved in the player's profile (profile.togetherPosition, the same record as
-- profile.browserPosition), the player's theme and scale, hidden with the player.
-- With nothing saved it opens on the side of the player the Playlists window does
-- not use by default (Together.Side).
--
-- Everything shown comes from the session's view (ns.Link.Together Session:View()),
-- which Link/TogetherWire.lua hands to Together.Refresh whenever it changes. While
-- the window is hidden a refresh only remembers what matters for the player's tab;
-- no layout work is done until it is shown again.
--
-- Three states, one frame tree: no session (start button, the invites setting and
-- how the last one ended), hosting (invite row, control switch, End) and listening
-- (banner, Leave); the last two share People, Up next and Chat. The pure part --
-- row models, who may do what to whom, name display, the tab's lit state, the
-- pinned-to-bottom rule, placement -- is tested in tests/togetherui_spec.lua.
--
-- Chat is a ScrollingMessageFrame that is fed the new lines of TogetherWire's log;
-- lines the chat frame already got while this window was closed are not repeated.
-- The EditBoxes never take focus by themselves.

local _, ns = ...

local Together = {}
ns.Together = Together

local WINDOW_WIDTH = 440
local WINDOW_HEIGHT = 450
local CONTROL_HEIGHT = 22
local ROW_PADDING = 6
local PERSON_ROW_HEIGHT = 22
local QUEUE_ROW_HEIGHT = 36
local CAPTION_HEIGHT = 16
local CHAT_HEIGHT = 84 -- before the now-playing strip took its lines from it
local NOW_HEIGHT = 18
local STATUS_HEIGHT = 14
local ARTIST_SHARE = 0.4 -- of the strip's width, at most, for the artist
local FEEDBACK_HEIGHT = 14
local CHAT_MAX_BYTES = 180 -- the session's own clip of a line
local NAME_MAX_BYTES = 48
local CHAT_MAX_LINES = 100
local FEEDBACK_SECONDS = 5
local CHECKBOX_SIZE = 14
local DOT_SIZE = 6

-- ============================================================================
-- Pure helpers (headlessly tested -- tests/togetherui_spec.lua)
-- ============================================================================

-- Two names are the same player when they agree and do not disagree on a realm
-- both of them have (the game hands names with or without the realm).
function Together.SameName(a, b)
    if type(a) ~= "string" or type(b) ~= "string" or a == "" or b == "" then
        return false
    end
    local la, lb = a:lower(), b:lower()
    if la == lb then
        return true
    end
    local nameA, realmA = la:match("^([^%-]+)%-(.+)$")
    local nameB, realmB = lb:match("^([^%-]+)%-(.+)$")
    nameA, nameB = nameA or la, nameB or lb
    return nameA == nameB and (realmA == nil or realmB == nil)
end

-- Together.DisplayName(name, ownRealm): the name without its realm when that is
-- the player's own, so only people from elsewhere show where they are from.
function Together.DisplayName(name, ownRealm)
    if type(name) ~= "string" then
        return ""
    end
    if type(ownRealm) ~= "string" or ownRealm == "" then
        return name
    end
    local short, realm = name:match("^([^%-]+)%-(.+)$")
    if short and realm:gsub("[%s%-]", ""):lower() == ownRealm:gsub("[%s%-]", ""):lower() then
        return short
    end
    return name
end

-- "none", "host" or "listener".
function Together.Mode(view)
    if type(view) == "table" and (view.role == "host" or view.role == "listener") then
        return view.role
    end
    return "none"
end

-- The player's own role in the session: "host", "helper", "listener" or "none".
function Together.MyRole(view, me)
    local mode = Together.Mode(view)
    if mode ~= "listener" then
        return mode
    end
    for _, person in ipairs(view.people or {}) do
        if Together.SameName(person.name, me) and person.role == "helper" then
            return "helper"
        end
    end
    return "listener"
end

-- Together.MenuActions(view, me, person) -> { id, ... }
--
-- What the player may do to `person` (a row of the view): "makeHelper",
-- "removeHelper" and "remove" for the host, "remove" of a plain listener for a
-- helper (what the session permits, Together:Remove), "mute"/"unmute" for
-- everyone. Nothing for the player's own row or the host's.
function Together.MenuActions(view, me, person)
    local out = {}
    if Together.Mode(view) == "none" or type(person) ~= "table"
        or person.role == "host" or Together.SameName(person.name, me) then
        return out
    end
    local mine = Together.MyRole(view, me)
    if mine == "host" then
        out[#out + 1] = person.role == "helper" and "removeHelper" or "makeHelper"
        out[#out + 1] = "remove"
    elseif mine == "helper" and person.role == "listener" then
        out[#out + 1] = "remove"
    end
    out[#out + 1] = person.muted and "unmute" or "mute"
    return out
end

-- Together.PersonRows(view, me, ownRealm) -> rows
--
-- One row per person of the view: { name (as the session spells it), display,
-- role, tag (the localized Host/Helper, or nil), noSound (cannot hear), muted,
-- isMe, actions }.
function Together.PersonRows(view, me, ownRealm)
    local L = ns.L
    local rows = {}
    for i, person in ipairs(view.people or {}) do
        local tag
        if person.role == "host" then
            tag = L.WOWIFY_TOGETHER_TAG_HOST
        elseif person.role == "helper" then
            tag = L.WOWIFY_TOGETHER_TAG_HELPER
        end
        rows[i] = {
            name = person.name,
            display = Together.DisplayName(person.name, ownRealm),
            role = person.role,
            tag = tag,
            noSound = person.hears == false,
            muted = person.muted == true,
            isMe = Together.SameName(person.name, me),
            actions = Together.MenuActions(view, me, person),
        }
    end
    return rows
end

-- Together.QueueRows(view, me, ownRealm) -> rows { title, artist, by, detail }
--
-- `by` says who added the song ("" when nobody did; "you" for the player), and
-- `detail` is the second line of its row: the artist, and who added it.
function Together.QueueRows(view, me, ownRealm)
    local L = ns.L
    local rows = {}
    for i, entry in ipairs(view.queue or {}) do
        local by = ""
        if type(entry.by) == "string" and entry.by ~= "" then
            local who = Together.SameName(entry.by, me) and L.WOWIFY_TOGETHER_BY_YOU
                or Together.DisplayName(entry.by, ownRealm)
            by = L.WOWIFY_TOGETHER_ADDED_BY:format(who)
        end
        local artist = entry.artist or ""
        local detail = artist
        if by ~= "" then
            detail = artist ~= "" and (artist .. "  -  " .. by) or by
        end
        rows[i] = { title = entry.title or "", artist = artist, by = by, detail = detail }
    end
    return rows
end

-- Together.QueueMenuOpens(view, canEdit, index, ownCount) -> boolean
--
-- Whether a right click on row `index` (1-based) of "Up next" opens the queue
-- menu: only for the host, only while the player's own queue can be edited
-- (`canEdit`), and only for a row that is a row of that queue (`ownCount` rows):
-- for the host, row i of "Up next" is row i of the player's own queue. A
-- listener, also one with control or a helper, is refused by the queue edit
-- itself, so the rows offer nothing to them.
function Together.QueueMenuOpens(view, canEdit, index, ownCount)
    return Together.Mode(view) == "host" and canEdit == true and type(index) == "number"
        and index % 1 == 0 and index >= 1 and index <= (tonumber(ownCount) or 0)
end

-- Whether the player may add songs now: the host, a helper, or a listener while
-- the host lets listeners control (the view's canControl, in a session).
function Together.CanAdd(view)
    return Together.Mode(view) ~= "none" and view.canControl == true
end

-- Whether the player sees the control switch ("Listeners can control"): the host,
-- and a helper who may flip it too. Other listeners only read what it is set to.
function Together.HasControlSwitch(view, me)
    local role = Together.MyRole(view, me)
    return role == "host" or role == "helper"
end

-- Together.NowStrip(view, ownRealm, canPlay) -> { title, artist, empty, notes }
--
-- The "now playing" strip: the session's song (the host's own, or what the host
-- announced) and, as `notes`, what is in the way of the player following it:
-- waiting to hear from the host, a song Spotify cannot play, a player busy with
-- something else, and a listener who sees the session but cannot hear it.
-- `canPlay` is whether this player's own Spotify can start a chosen song.
function Together.NowStrip(view, ownRealm, canPlay)
    local L = ns.L
    local song = view.song
    local strip = { title = "", artist = "", empty = true, notes = {} }
    if type(song) == "table" and ((song.title or "") ~= "" or (song.artist or "") ~= "") then
        strip.title, strip.artist, strip.empty = song.title or "", song.artist or "", false
    else
        strip.title = L.WOWIFY_TOGETHER_NOW_NOTHING
    end
    local notes = strip.notes
    if view.waiting then
        notes[#notes + 1] = L.WOWIFY_TOGETHER_NOW_WAITING:format(Together.DisplayName(view.host or "", ownRealm))
    end
    if type(song) == "table" and song.unavailable == true then
        notes[#notes + 1] = L.WOWIFY_TOGETHER_NOW_UNAVAILABLE
    end
    if type(song) == "table" and song.holding == true then
        notes[#notes + 1] = L.WOWIFY_TOGETHER_HOLDING
    end
    if Together.Mode(view) == "listener" and canPlay ~= true then
        notes[#notes + 1] = L.WOWIFY_TOGETHER_NOW_NO_SOUND
    end
    return strip
end

-- Whether the player's Together tab is lit: a session is on, or the window is open.
function Together.TabLit(view, windowShown)
    return windowShown == true or Together.Mode(view) ~= "none"
end

-- The chat stays at its newest line unless the reader scrolled up. `offset` is
-- how many lines the view is above the bottom (0 at the bottom).
function Together.StaysPinned(offset)
    return type(offset) ~= "number" or offset <= 0
end

-- "rrggbb" for a colour token, for the game's colour escape.
function Together.ColorHex(color)
    local function Byte(v)
        return math.max(0, math.min(255, math.floor((v or 0) * 255 + 0.5)))
    end
    return ("%02x%02x%02x"):format(Byte(color.r), Byte(color.g), Byte(color.b))
end

-- Together.ChatLine(entry, accentHex) -> { text, dim }
--
-- What a log entry of TogetherWire says in the chat area: a chat line has its
-- sender in the accent colour; the others (someone joined or left) are dim.
function Together.ChatLine(entry, accentHex)
    if entry.kind == "chat" then
        return { text = ("|cff%s%s:|r %s"):format(accentHex, entry.from or "", entry.body or ""), dim = false }
    end
    return { text = entry.text or "", dim = true }
end

-- Together.NewLines(entries, afterSeq) -> the entries after `afterSeq` that the
-- chat frame did not already get.
function Together.NewLines(entries, afterSeq)
    local out = {}
    for _, entry in ipairs(entries or {}) do
        if entry.seq > afterSeq and not entry.printed then
            out[#out + 1] = entry
        end
    end
    return out
end

-- The sentence for a reason the session refused something with.
function Together.RefusalText(why)
    local wire = ns.Link and ns.Link.TogetherWire
    if wire and wire.ReasonText then
        return wire.ReasonText(why)
    end
    return ns.L.WOWIFY_TOGETHER_WHY_INVALID
end

-- Together.Side(playerLeft, playerRight, screenWidth, windowWidth, gap, avoid)
--   -> "RIGHT" | "LEFT"
--
-- The side of the player to open on: the opposite of `avoid` (the side the
-- Playlists window uses) when the window fits there, else `avoid` itself.
function Together.Side(playerLeft, playerRight, screenWidth, windowWidth, gap, avoid)
    if type(playerLeft) ~= "number" or type(playerRight) ~= "number"
        or type(screenWidth) ~= "number" or type(windowWidth) ~= "number" then
        return avoid
    end
    gap = type(gap) == "number" and gap or 0
    local preferred = avoid == "RIGHT" and "LEFT" or "RIGHT"
    if preferred == "RIGHT" and playerRight + gap + windowWidth <= screenWidth then
        return "RIGHT"
    end
    if preferred == "LEFT" and playerLeft - gap - windowWidth >= 0 then
        return "LEFT"
    end
    return avoid
end

-- ============================================================================
-- The window
-- ============================================================================

local EMPTY_VIEW = { role = "none", people = {}, queue = {}, chat = {} }

local window, body, windowHeader
local side, edge = "LEFT", "TOP" -- where the window sits now, kept for re-anchoring
local lastRole = "none" -- the role of the latest view, for the tab while hidden
local lastLit = false
local shownMode -- the mode the frames are arranged for
local styled = {} -- functions that restyle one control for a theme

local noneGroup, sessionGroup, hostBar, listenBar
local introLabel, endLabel, startButton, invitesCheck
local groupButton, guildButton, nameBox, inviteButton, controlCheck, endButton
local bannerLabel, leaveButton, controlLine, helperCheck
local nowTitle, nowArtist, nowNote
local peopleCaption, upNextCaption, addButton, peopleList, queueList
local chatCaption, chatBox, chatInput, sendButton, feedbackLabel
local dividers = {}
local boxBorders = {}
local model = { people = {}, queue = {} }
local texts = {} -- last text given to each label, so unchanged text is not set again
local chat = { gen = nil, seq = 0 }
local feedbackSeq = 0

local function Wire() return ns.Link and ns.Link.TogetherWire end

local function Session()
    local wire = Wire()
    return wire and wire.Session and wire.Session() or nil
end

local function CurrentView()
    local session = Session()
    return session and session:View() or EMPTY_VIEW
end

local function Me()
    local wire = Wire()
    return wire and wire.Me and wire.Me() or ""
end

local function Realm()
    local wire = Wire()
    return wire and wire.MyRealm and wire.MyRealm() or nil
end

local function Host()
    return ns.Player and ns.Player.GetFrame and ns.Player.GetFrame() or nil
end

local function SetText(label, key, text)
    if texts[key] ~= text then
        texts[key] = text
        label:SetText(text)
    end
end

-- ---- Placement (the Playlists window's helpers, a record of its own) --------

local function SavedRecord()
    local profile = ns.Player and ns.Player.GetProfile and ns.Player.GetProfile() or nil
    return profile and profile.togetherPosition or nil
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
    if not (window and host) then
        return
    end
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
    local x, y = ns.Browser.SavedToOffset(SavedRecord(), WINDOW_WIDTH, WINDOW_HEIGHT,
        RelativeScale(), UIParent:GetWidth(), UIParent:GetHeight())
    if x == nil then
        return false
    end
    window:SetClampedToScreen(false)
    window:ClearAllPoints()
    window:SetPoint("CENTER", UIParent, "CENTER", x, y)
    window:SetClampedToScreen(true)
    return true
end

local function SavePosition()
    local profile = ns.Player and ns.Player.GetProfile and ns.Player.GetProfile() or nil
    if not (window and profile) then
        return
    end
    local saved = ns.Browser.RectToSaved(window:GetLeft(), window:GetBottom(), window:GetRight(),
        window:GetTop(), RelativeScale(), UIParent:GetWidth(), UIParent:GetHeight())
    if saved then
        profile.togetherPosition = saved
    end
end

local function Place()
    if not ApplySaved() then
        Anchor(side, edge)
    end
end

-- Places the window again: where the user left it, else beside the player on
-- the side the Playlists window does not use. Called when it is shown, after the
-- player moved or was rescaled, and after a reset.
function Together.Reposition()
    local host = Host()
    if not (window and host and window:IsShown()) then
        return
    end
    if ApplySaved() then
        return
    end
    local left, right = host:GetLeft(), host:GetRight()
    local screen = UIParent:GetWidth()
    local uiScale, hostScale = UIParent:GetEffectiveScale(), host:GetEffectiveScale()
    if type(screen) == "number" and type(uiScale) == "number" and type(hostScale) == "number" and hostScale > 0 then
        screen = screen * uiScale / hostScale
    end
    local gap = ns.Themes.Current().spacing
    local browser = ns.Browser
    local playlistsSide = browser.Side(left, right, screen, browser.WindowWidth(), gap)
    Anchor(Together.Side(left, right, screen, WINDOW_WIDTH, gap, playlistsSide),
        browser.Edge(host:GetTop(), WINDOW_HEIGHT))
end

-- Forgets the saved position (with the Playlists window's, from the settings).
function Together.ResetPosition()
    local profile = ns.Player and ns.Player.GetProfile and ns.Player.GetProfile() or nil
    if profile then
        profile.togetherPosition = nil
    end
    if window and window:IsShown() then
        Together.Reposition()
    end
end

function Together.SetLocked(locked)
    if windowHeader then
        windowHeader:SetDragEnabled(not locked)
    end
end

-- ---- Small controls ----------------------------------------------------------

local function PaintColor(texture, color)
    texture:SetColorTexture(color.r, color.g, color.b, color.a)
end

-- Four one-pixel lines around `frame`.
local function MakeBorder(frame)
    local border = {
        top = frame:CreateTexture(nil, "BORDER"), bottom = frame:CreateTexture(nil, "BORDER"),
        left = frame:CreateTexture(nil, "BORDER"), right = frame:CreateTexture(nil, "BORDER"),
    }
    ns.Widgets.SetHairline(border.top, "h", 1)
    border.top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    border.top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    ns.Widgets.SetHairline(border.bottom, "h", 1)
    border.bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
    border.bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    ns.Widgets.SetHairline(border.left, "w", 1)
    border.left:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    border.left:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
    ns.Widgets.SetHairline(border.right, "w", 1)
    border.right:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    border.right:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    return border
end

local function PaintBorder(border, color)
    for _, line in pairs(border) do
        PaintColor(line, color)
    end
end

-- A text button: the player's icon button with its text as the glyph, sized to it.
local function TextButton(parent, text, tooltip, onClick)
    local button = ns.Widgets.CreateIconButton(parent, {
        icon = { glyph = text }, tooltip = tooltip, onClick = onClick, flat = true,
    })
    button:SetHeight(CONTROL_HEIGHT)
    button.labelText = text
    return button
end

-- A box with a tick and a label, made of plain textures in the theme's colours.
local function MakeCheckbox(parent, text, tooltip, onToggle)
    local check = CreateFrame("Button", nil, parent)
    check:SetHeight(CONTROL_HEIGHT)
    check.Box = CreateFrame("Frame", nil, check)
    check.Box:SetSize(CHECKBOX_SIZE, CHECKBOX_SIZE)
    check.Box:SetPoint("LEFT", check, "LEFT", 0, 0)
    check.BoxBg = check.Box:CreateTexture(nil, "BACKGROUND")
    check.BoxBg:SetAllPoints(check.Box)
    check.BoxBorder = MakeBorder(check.Box)
    check.Tick = check.Box:CreateTexture(nil, "ARTWORK")
    check.Tick:SetPoint("TOPLEFT", check.Box, "TOPLEFT", 3, -3)
    check.Tick:SetPoint("BOTTOMRIGHT", check.Box, "BOTTOMRIGHT", -3, 3)
    check.Tick:Hide()
    check.Label = check:CreateFontString(nil, "OVERLAY")
    local theme = ns.Themes.Current()
    ns.Themes.SetFont(check.Label, theme, theme.fontSizeBody, "") -- a font before any text
    check.Label:SetPoint("LEFT", check.Box, "RIGHT", ROW_PADDING, 0)
    check.Label:SetText(text)
    check.checked = false
    function check:SetChecked(value)
        self.checked = value and true or false
        self.Tick:SetShown(self.checked)
    end
    check:SetScript("OnClick", function(self)
        onToggle(not self.checked)
    end)
    check:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(tooltip, 1, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    check:SetScript("OnLeave", function(self)
        if GameTooltip:GetOwner() == self then
            GameTooltip:Hide()
        end
    end)
    styled[#styled + 1] = function(t)
        ns.Themes.SetFont(check.Label, t, t.fontSizeBody, "")
        check.Label:SetTextColor(t.textBody.r, t.textBody.g, t.textBody.b, t.textBody.a)
        check.BoxBg:SetColorTexture(t.barBg.r, t.barBg.g, t.barBg.b, t.barBg.a)
        PaintBorder(check.BoxBorder, t.buttonBorder)
        PaintColor(check.Tick, t.textAccent)
        check:SetWidth(CHECKBOX_SIZE + ROW_PADDING + math.ceil(ns.Widgets.NaturalTextWidth(check.Label)) + 2)
    end
    return check
end

-- A one-line text box that never takes focus by itself and says what it is for
-- while it is empty.
local function MakeInput(parent, hint, maxBytes)
    local box = CreateFrame("EditBox", nil, parent)
    box:SetHeight(CONTROL_HEIGHT)
    box:SetAutoFocus(false)
    box:SetMaxBytes(maxBytes)
    box:SetTextInsets(ROW_PADDING, ROW_PADDING, 0, 0)
    local theme = ns.Themes.Current()
    ns.Themes.SetFont(box, theme, theme.fontSizeBody, "") -- a font before any text
    box.Bg = box:CreateTexture(nil, "BACKGROUND")
    box.Bg:SetAllPoints(box)
    box.Border = MakeBorder(box)
    box.Hint = box:CreateFontString(nil, "OVERLAY")
    ns.Themes.SetFont(box.Hint, theme, theme.fontSizeBody, "")
    box.Hint:SetPoint("LEFT", box, "LEFT", ROW_PADDING, 0)
    box.Hint:SetText(hint)
    local function UpdateHint()
        box.Hint:SetShown((box:GetText() or "") == "" and not box:HasFocus())
    end
    box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    box:SetScript("OnEditFocusGained", UpdateHint)
    box:SetScript("OnEditFocusLost", UpdateHint)
    box:SetScript("OnTextChanged", UpdateHint)
    styled[#styled + 1] = function(t)
        ns.Themes.SetFont(box, t, t.fontSizeBody, "")
        box:SetTextColor(t.textBody.r, t.textBody.g, t.textBody.b, t.textBody.a)
        ns.Themes.SetFont(box.Hint, t, t.fontSizeBody, "")
        box.Hint:SetTextColor(t.textMuted.r, t.textMuted.g, t.textMuted.b, t.textMuted.a)
        box.Bg:SetColorTexture(t.barBg.r, t.barBg.g, t.barBg.b, t.barBg.a)
        PaintBorder(box.Border, t.buttonBorder)
        UpdateHint()
    end
    return box
end

local function MakeDivider(parent)
    local line = parent:CreateTexture(nil, "BORDER")
    ns.Widgets.SetHairline(line, "h", 1)
    dividers[#dividers + 1] = line
    return line
end

-- Says `text` under the chat box for a few seconds.
local function Feedback(text)
    if not feedbackLabel then
        return
    end
    feedbackSeq = feedbackSeq + 1
    local mine = feedbackSeq
    feedbackLabel:SetText(text)
    C_Timer.After(FEEDBACK_SECONDS, function()
        if feedbackSeq == mine then
            feedbackLabel:SetText("")
        end
    end)
end

-- ---- Rows --------------------------------------------------------------------

local function SetColor(fontString, color)
    fontString:SetTextColor(color.r, color.g, color.b, color.a)
end

local function RenderPerson(button, row)
    if not button.TogetherName then
        local theme = ns.Themes.Current()
        button.TogetherDot = button:CreateTexture(nil, "ARTWORK")
        button.TogetherDot:SetSize(DOT_SIZE, DOT_SIZE)
        button.TogetherDot:SetPoint("LEFT", button, "LEFT", ROW_PADDING, 0)
        button.TogetherName = button:CreateFontString(nil, "OVERLAY")
        button.TogetherTag = button:CreateFontString(nil, "OVERLAY")
        for _, text in ipairs({ button.TogetherName, button.TogetherTag }) do
            ns.Themes.SetFont(text, theme, theme.fontSizeSmall, "")
            text:SetWordWrap(false)
        end
        button.TogetherName:SetJustifyH("LEFT")
        button.TogetherTag:SetJustifyH("RIGHT")
        button.TogetherTag:SetPoint("RIGHT", button, "RIGHT", -ROW_PADDING, 0)
        button.TogetherName:SetPoint("LEFT", button.TogetherDot, "RIGHT", ROW_PADDING, 0)
        button.TogetherName:SetPoint("RIGHT", button.TogetherTag, "LEFT", -4, 0)
    end
    local theme = ns.Themes.Current()
    local dot, name, tag = button.TogetherDot, button.TogetherName, button.TogetherTag
    dot:SetColorTexture(1, 1, 1, 1)
    local dotColor = row.noSound and theme.textMuted or theme.textAccent
    dot:SetVertexColor(dotColor.r, dotColor.g, dotColor.b, dotColor.a)
    dot:Show()
    ns.Themes.SetFont(name, theme, theme.fontSizeBody, "")
    SetColor(name, row.muted and theme.textMuted or theme.textBody)
    name:SetText(row.display)
    name:Show()
    ns.Themes.SetFont(tag, theme, theme.fontSizeSmall, "")
    SetColor(tag, row.tag and theme.textAccent or theme.textMuted)
    tag:SetText(row.tag or (row.noSound and ns.L.WOWIFY_TOGETHER_NO_SOUND_MARK) or "")
    tag:Show()
    button.tooltipText = row.noSound and ns.L.WOWIFY_TOGETHER_NO_SOUND_TIP or nil
end

local function RenderQueueRow(button, row)
    if not button.TogetherTitle then
        local theme = ns.Themes.Current()
        button.TogetherTitle = button:CreateFontString(nil, "OVERLAY")
        button.TogetherDetail = button:CreateFontString(nil, "OVERLAY")
        for _, text in ipairs({ button.TogetherTitle, button.TogetherDetail }) do
            ns.Themes.SetFont(text, theme, theme.fontSizeSmall, "")
            text:SetWordWrap(false)
            text:SetJustifyH("LEFT")
        end
        button.TogetherTitle:SetPoint("TOPLEFT", button, "TOPLEFT", ROW_PADDING, -5)
        button.TogetherTitle:SetPoint("TOPRIGHT", button, "TOPRIGHT", -ROW_PADDING, -5)
        button.TogetherDetail:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", ROW_PADDING, 5)
        button.TogetherDetail:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -ROW_PADDING, 5)
    end
    local theme = ns.Themes.Current()
    local title, detail = button.TogetherTitle, button.TogetherDetail
    ns.Themes.SetFont(title, theme, theme.fontSizeBody, "")
    SetColor(title, theme.textAccent)
    title:SetText(row.title)
    title:Show()
    ns.Themes.SetFont(detail, theme, theme.fontSizeSmall, "")
    SetColor(detail, theme.textMuted)
    detail:SetText(row.detail)
    detail:Show()
    button.tooltipText = nil
end

-- ---- Actions -----------------------------------------------------------------

-- Whether an "Up next" row still shows the song the player's own queue has at that
-- place. The session's copy of a title may be cut short, so one may be the start of
-- the other. Pure.
function Together.SameSong(shown, own)
    if type(shown) ~= "string" or type(own) ~= "string" then return false end
    local a, b = shown:gsub("||", "|"):lower(), own:gsub("||", "|"):lower()
    if a == "" or b == "" then return a == b end
    if #a > #b then a, b = b, a end
    return b:sub(1, #a) == a
end

-- A right click on a song under "Up next": the host gets the Queue tab's own menu
-- (UI/Player.lua), its sentences said in the feedback line. Mouse only, the same
-- known limit as the Queue tab's: a gamepad cannot open it.
local function OpenQueueRowMenu(data, index, row)
    local player = ns.Player
    if not (player and player.OpenQueueMenu and player.CanEditQueue) then
        return
    end
    local own = ns.State.Get().queue or {}
    if not Together.QueueMenuOpens(CurrentView(), player.CanEditQueue(), index, #own) then
        return
    end
    -- The list under the pointer may be a moment behind the player's queue: a menu
    -- is offered only for the song the row really shows.
    if not (type(data) == "table" and own[index] and Together.SameSong(data.title, own[index].title)) then
        Feedback(ns.L.WOWIFY_QUEUE_CHANGED)
        return
    end
    player.OpenQueueMenu(index, row, Feedback)
end

local function Unescape(name)
    return (name:gsub("||", "|"))
end

local ACTION_TEXT = {
    makeHelper = "WOWIFY_TOGETHER_MENU_MAKE_HELPER", removeHelper = "WOWIFY_TOGETHER_MENU_REMOVE_HELPER",
    remove = "WOWIFY_TOGETHER_MENU_REMOVE", mute = "WOWIFY_TOGETHER_MENU_MUTE",
    unmute = "WOWIFY_TOGETHER_MENU_UNMUTE",
}

local function RunAction(id, name)
    local session = Session()
    if not session then
        return
    end
    local ok, why
    if id == "makeHelper" then
        ok, why = session:SetHelper(name, true)
    elseif id == "removeHelper" then
        ok, why = session:SetHelper(name, false)
    elseif id == "remove" then
        ok, why = session:Remove(name)
    elseif id == "mute" then
        ok, why = session:Mute(name, true)
    elseif id == "unmute" then
        ok, why = session:Mute(name, false)
    end
    if ok == false then
        Feedback(Together.RefusalText(why))
    end
end

-- The small menu of what the player may do to a person: the game's context menu
-- (MenuUtil.CreateContextMenu, as UI/QuickMenu.lua uses it), its items worked out
-- again from the view at the moment of the click.
local function OpenPersonMenu(row)
    local view = CurrentView()
    local actions = Together.MenuActions(view, Me(), row)
    if #actions == 0 then
        return
    end
    if not (MenuUtil and MenuUtil.CreateContextMenu) then
        Feedback(ns.L.WOWIFY_TOGETHER_MENU_UNAVAILABLE)
        return
    end
    local name = Unescape(row.name)
    MenuUtil.CreateContextMenu(window, function(_, root)
        for _, id in ipairs(actions) do
            root:Insert(MenuUtil.CreateButton(ns.L[ACTION_TEXT[id]], function() RunAction(id, name) end))
        end
    end)
end

local function StartSession()
    local session = Session()
    if not session then
        return
    end
    local ok, why = session:Host()
    if not ok then
        Feedback(Together.RefusalText(why))
    end
end

local function Invite(target)
    local wire = Wire()
    if not (wire and wire.DoInvite) then
        return
    end
    local name = target == "player" and (nameBox:GetText() or "") or nil
    if target == "player" and name == "" then
        return
    end
    local ok, text = wire.DoInvite(target, name)
    if ok and target == "player" then
        nameBox:SetText("")
        nameBox:ClearFocus()
    end
    Feedback(text)
end

local function SendChat()
    local text = chatInput:GetText() or ""
    chatInput:ClearFocus()
    local session = Session()
    if text == "" or not session then
        return
    end
    local ok, why = session:Say(text)
    if ok then
        chatInput:SetText("")
    else
        Feedback(Together.RefusalText(why))
    end
end

-- Opens the Playlists window in pick mode, and the Search window beside it: a
-- song can be picked from either.
local function OpenPicker()
    local picking = ns.Browser.Pick(function(trackId, title, artist, mode)
        local session = Session()
        if not session then
            return false, "notInSession"
        end
        return session:Request(trackId, title, artist, mode)
    end)
    if picking and ns.Search and ns.Search.Show then
        ns.Search.Show()
    end
end

local function InvitesEnabled()
    return type(ns.db) ~= "table" or ns.db.togetherInvites ~= false
end

-- ---- Showing the view --------------------------------------------------------

local function RefreshPlayerTabs()
    if ns.Player and ns.Player.RefreshTabs then
        ns.Player.RefreshTabs()
    end
end

-- Feeds the chat area with the lines it has not shown, keeping it at the bottom
-- unless the reader scrolled up; starts over when the log was thrown away (a new
-- session) or `force` (a new font).
local function SyncChat(force)
    local wire = Wire()
    if not (wire and wire.WindowLines) then
        return
    end
    local gen = wire.WindowGeneration()
    if force or gen ~= chat.gen then
        chatBox:Clear()
        chat.gen, chat.seq = gen, 0
    end
    local lines = Together.NewLines(wire.WindowLines(), chat.seq)
    if #lines == 0 then
        return
    end
    local theme = ns.Themes.Current()
    local accent = Together.ColorHex(theme.textAccent)
    local pinned = Together.StaysPinned(chatBox:GetScrollOffset())
    for _, entry in ipairs(lines) do
        local line = Together.ChatLine(entry, accent)
        local color = line.dim and theme.textMuted or theme.textBody
        chatBox:AddMessage(line.text, color.r, color.g, color.b)
        chat.seq = entry.seq
    end
    if pinned then
        chatBox:ScrollToBottom()
    end
end

local function SetMode(mode)
    if shownMode == mode then
        return
    end
    shownMode = mode
    noneGroup:SetShown(mode == "none")
    sessionGroup:SetShown(mode ~= "none")
    hostBar:SetShown(mode == "host")
    listenBar:SetShown(mode == "listener")
    if mode == "none" then
        chatInput:ClearFocus()
        nameBox:ClearFocus()
    end
end

local function ModelKey(view, me)
    local parts = { view.role, me }
    for _, person in ipairs(view.people or {}) do
        parts[#parts + 1] = ("%s:%s:%s:%s"):format(person.name, tostring(person.role), tostring(person.hears),
            tostring(person.muted))
    end
    return table.concat(parts, "|")
end

local function QueueKey(view, me)
    local parts = { me }
    for _, entry in ipairs(view.queue or {}) do
        parts[#parts + 1] = ("%s:%s:%s"):format(entry.title or "", entry.artist or "", entry.by or "")
    end
    return table.concat(parts, "|")
end

-- Whether this player's own Spotify can start a chosen song (what a listener
-- needs to hear the session).
local function CanPlayHere()
    local state = ns.State and ns.State.Get and ns.State.Get()
    return type(state) == "table" and state.canPlayTrack == true
end

-- Everything on screen, from the view. Only called while the window is visible.
local function Apply(view)
    local L = ns.L
    local mode = Together.Mode(view)
    SetMode(mode)
    if mode == "none" then
        local reason = Wire() and Wire().EndText and Wire().EndText() or nil
        endLabel:SetShown(reason ~= nil)
        if reason then
            SetText(endLabel, "end", reason)
        end
        invitesCheck:SetChecked(InvitesEnabled())
        return
    end

    local me, realm = Me(), Realm()
    if mode == "host" then
        controlCheck:SetChecked(view.controlOn == true)
    else
        local host = Together.DisplayName(view.host or "", realm)
        SetText(bannerLabel, "banner", L.WOWIFY_TOGETHER_LISTENING_WITH:format(host))
        SetText(controlLine, "control", (view.controlOn and L.WOWIFY_TOGETHER_CONTROL_LINE_ON
            or L.WOWIFY_TOGETHER_CONTROL_LINE_OFF):format(host))
        -- A helper may flip the switch; other listeners read what it is set to.
        local helper = Together.HasControlSwitch(view, me)
        helperCheck:SetShown(helper)
        controlLine:SetShown(not helper)
        helperCheck:SetChecked(view.controlOn == true)
    end

    local theme = ns.Themes.Current()
    local strip = Together.NowStrip(view, realm, CanPlayHere())
    SetText(nowTitle, "nowTitle", strip.title)
    SetColor(nowTitle, strip.empty and theme.textMuted or theme.textAccent)
    SetText(nowArtist, "nowArtist", strip.artist)
    SetText(nowNote, "nowNote", table.concat(strip.notes, "  -  "))
    SetText(peopleCaption, "people", L.WOWIFY_TOGETHER_PEOPLE:format(#view.people))
    addButton:SetShown(Together.CanAdd(view))

    local key = ModelKey(view, me)
    if key ~= model.peopleKey then
        model.peopleKey = key
        model.people = Together.PersonRows(view, me, realm)
    end
    key = QueueKey(view, me)
    if key ~= model.queueKey then
        model.queueKey = key
        model.queue = Together.QueueRows(view, me, realm)
    end
    local menu = Together.Mode(view) == "host" and ns.Player ~= nil and ns.Player.CanEditQueue ~= nil
        and ns.Player.CanEditQueue() == true
    local menuChanged = menu ~= (model.queueMenu == true)
    model.queueMenu = menu
    peopleList:Refresh()
    queueList:Refresh(menuChanged)
    SyncChat(false)
end

-- Called by Link/TogetherWire.lua whenever the session's view changed.
function Together.Refresh(view)
    lastRole = Together.Mode(view)
    local lit = Together.TabLit(view, window ~= nil and window:IsShown())
    if lit ~= lastLit then
        lastLit = lit
        RefreshPlayerTabs()
    end
    -- Picking a song only makes sense while the player may add one.
    if ns.Browser and ns.Browser.IsPicking and ns.Browser.IsPicking() and not Together.CanAdd(view) then
        ns.Browser.CancelPick()
    end
    if window and window:IsVisible() then
        Apply(view)
    end
end

-- ---- Building ----------------------------------------------------------------

-- Sizes and places everything for the theme: the layout is in theme units
-- (spacing, insets, fonts), so it runs on show and on every theme change.
local function Layout(theme)
    local sp = theme.spacing
    body:ClearAllPoints()
    body:SetPoint("TOPLEFT", window.Content, "TOPLEFT", 0, -(ns.Widgets.HeaderHeight(theme) + sp))
    body:SetPoint("BOTTOMRIGHT", window.Content, "BOTTOMRIGHT", 0, 0)
    Place()

    for _, restyle in ipairs(styled) do
        restyle(theme)
    end
    for _, line in ipairs(dividers) do
        PaintColor(line, theme.rowDivider)
    end
    for _, box in ipairs(boxBorders) do
        PaintBorder(box, theme.buttonBorder)
    end
    for _, button in ipairs({ startButton, groupButton, guildButton, inviteButton, endButton, leaveButton,
        addButton, sendButton }) do
        ns.Browser.FitButton(button, button.labelText)
    end
    chatBox.Bg:SetColorTexture(theme.barBg.r, theme.barBg.g, theme.barBg.b, theme.barBg.a)
    ns.Themes.SetFont(chatBox, theme, theme.fontSizeSmall, "")

    -- No session.
    introLabel:ClearAllPoints()
    introLabel:SetPoint("TOPLEFT", noneGroup, "TOPLEFT", sp, -sp * 3)
    introLabel:SetPoint("TOPRIGHT", noneGroup, "TOPRIGHT", -sp, -sp * 3)
    endLabel:ClearAllPoints()
    endLabel:SetPoint("TOPLEFT", introLabel, "BOTTOMLEFT", 0, -sp)
    endLabel:SetPoint("TOPRIGHT", introLabel, "BOTTOMRIGHT", 0, -sp)
    startButton:ClearAllPoints()
    startButton:SetPoint("TOP", endLabel, "BOTTOM", 0, -sp * 2)
    startButton:SetHeight(CONTROL_HEIGHT + 4)
    noneGroup.Divider:ClearAllPoints()
    noneGroup.Divider:SetPoint("BOTTOMLEFT", noneGroup, "BOTTOMLEFT", 0, CONTROL_HEIGHT + sp * 2)
    noneGroup.Divider:SetPoint("BOTTOMRIGHT", noneGroup, "BOTTOMRIGHT", 0, CONTROL_HEIGHT + sp * 2)
    invitesCheck:ClearAllPoints()
    invitesCheck:SetPoint("BOTTOMLEFT", noneGroup, "BOTTOMLEFT", sp, sp)

    -- Hosting: invite row, then control switch and End.
    local barHeight = CONTROL_HEIGHT * 2 + sp
    for _, bar in ipairs({ hostBar, listenBar }) do
        bar:ClearAllPoints()
        bar:SetPoint("TOPLEFT", sessionGroup, "TOPLEFT", 0, 0)
        bar:SetPoint("TOPRIGHT", sessionGroup, "TOPRIGHT", 0, 0)
        bar:SetHeight(barHeight)
    end
    groupButton:ClearAllPoints()
    groupButton:SetPoint("TOPLEFT", hostBar, "TOPLEFT", 0, 0)
    guildButton:ClearAllPoints()
    guildButton:SetPoint("LEFT", groupButton, "RIGHT", sp / 2, 0)
    inviteButton:ClearAllPoints()
    inviteButton:SetPoint("TOPRIGHT", hostBar, "TOPRIGHT", 0, 0)
    nameBox:ClearAllPoints()
    nameBox:SetPoint("LEFT", guildButton, "RIGHT", sp / 2, 0)
    nameBox:SetPoint("RIGHT", inviteButton, "LEFT", -sp / 2, 0)
    controlCheck:ClearAllPoints()
    controlCheck:SetPoint("BOTTOMLEFT", hostBar, "BOTTOMLEFT", 0, 0)
    endButton:ClearAllPoints()
    endButton:SetPoint("BOTTOMRIGHT", hostBar, "BOTTOMRIGHT", 0, 0)

    -- Listening: the banner with Leave, and one line about control.
    leaveButton:ClearAllPoints()
    leaveButton:SetPoint("TOPRIGHT", listenBar, "TOPRIGHT", 0, 0)
    bannerLabel:ClearAllPoints()
    bannerLabel:SetPoint("TOPLEFT", listenBar, "TOPLEFT", 0, 0)
    bannerLabel:SetPoint("TOPRIGHT", leaveButton, "TOPLEFT", -sp, 0)
    bannerLabel:SetHeight(CONTROL_HEIGHT)
    controlLine:ClearAllPoints()
    controlLine:SetPoint("BOTTOMLEFT", listenBar, "BOTTOMLEFT", 0, 0)
    controlLine:SetPoint("BOTTOMRIGHT", listenBar, "BOTTOMRIGHT", 0, 0)
    controlLine:SetHeight(CONTROL_HEIGHT)
    helperCheck:ClearAllPoints()
    helperCheck:SetPoint("BOTTOMLEFT", listenBar, "BOTTOMLEFT", 0, 0)

    sessionGroup.Divider:ClearAllPoints()
    sessionGroup.Divider:SetPoint("TOPLEFT", sessionGroup, "TOPLEFT", 0, -(barHeight + sp / 2))
    sessionGroup.Divider:SetPoint("TOPRIGHT", sessionGroup, "TOPRIGHT", 0, -(barHeight + sp / 2))

    -- People (a third) beside Up next, then Chat across the bottom.
    local inner = WINDOW_WIDTH - 2 * theme.panelInset
    local peopleWidth = math.floor((inner - sp) / 3)
    -- The now-playing strip sits between the top rows and the two lists; the chat
    -- gives it its height, so the lists and the window keep their size.
    local nowTop = barHeight + sp
    local nowHeight = NOW_HEIGHT + STATUS_HEIGHT + sp
    local chatHeight = math.max(CAPTION_HEIGHT * 2, CHAT_HEIGHT - nowHeight)
    nowArtist:ClearAllPoints()
    nowArtist:SetPoint("TOPRIGHT", sessionGroup, "TOPRIGHT", 0, -nowTop)
    nowArtist:SetSize(math.floor(inner * ARTIST_SHARE), NOW_HEIGHT)
    nowTitle:ClearAllPoints()
    nowTitle:SetPoint("TOPLEFT", sessionGroup, "TOPLEFT", 0, -nowTop)
    nowTitle:SetPoint("TOPRIGHT", nowArtist, "TOPLEFT", -sp, 0)
    nowTitle:SetHeight(NOW_HEIGHT)
    nowNote:ClearAllPoints()
    nowNote:SetPoint("TOPLEFT", sessionGroup, "TOPLEFT", 0, -(nowTop + NOW_HEIGHT))
    nowNote:SetPoint("TOPRIGHT", sessionGroup, "TOPRIGHT", 0, -(nowTop + NOW_HEIGHT))
    nowNote:SetHeight(STATUS_HEIGHT)
    local captionTop = barHeight + sp + nowHeight
    local listTop = captionTop + CAPTION_HEIGHT + 2
    local chatBottom = CONTROL_HEIGHT + 2 + FEEDBACK_HEIGHT + 2 + chatHeight
    local listBottom = chatBottom + sp + CAPTION_HEIGHT + 2
    peopleCaption:ClearAllPoints()
    peopleCaption:SetPoint("TOPLEFT", sessionGroup, "TOPLEFT", 0, -captionTop)
    peopleCaption:SetSize(peopleWidth, CAPTION_HEIGHT)
    upNextCaption:ClearAllPoints()
    upNextCaption:SetPoint("TOPLEFT", sessionGroup, "TOPLEFT", peopleWidth + sp, -captionTop)
    upNextCaption:SetSize(inner - peopleWidth - sp - 60, CAPTION_HEIGHT)
    addButton:ClearAllPoints()
    addButton:SetPoint("TOPRIGHT", sessionGroup, "TOPRIGHT", 0, -captionTop)
    addButton:SetHeight(CAPTION_HEIGHT)
    peopleList:ClearAllPoints()
    peopleList:SetPoint("TOPLEFT", sessionGroup, "TOPLEFT", 0, -listTop)
    peopleList:SetPoint("BOTTOMLEFT", sessionGroup, "BOTTOMLEFT", 0, listBottom)
    peopleList:SetWidth(peopleWidth)
    queueList:ClearAllPoints()
    queueList:SetPoint("TOPLEFT", sessionGroup, "TOPLEFT", peopleWidth + sp, -listTop)
    queueList:SetPoint("BOTTOMRIGHT", sessionGroup, "BOTTOMRIGHT", 0, listBottom)

    chatCaption:ClearAllPoints()
    chatCaption:SetPoint("BOTTOMLEFT", sessionGroup, "BOTTOMLEFT", 0, chatBottom + sp / 2)
    chatCaption:SetSize(inner, CAPTION_HEIGHT)
    chatBox:ClearAllPoints()
    chatBox:SetPoint("BOTTOMLEFT", sessionGroup, "BOTTOMLEFT", ROW_PADDING, CONTROL_HEIGHT + 2 + FEEDBACK_HEIGHT + 2)
    chatBox:SetPoint("BOTTOMRIGHT", sessionGroup, "BOTTOMRIGHT", -ROW_PADDING,
        CONTROL_HEIGHT + 2 + FEEDBACK_HEIGHT + 2)
    chatBox:SetHeight(chatHeight)
    chatBox.Frame:ClearAllPoints()
    chatBox.Frame:SetPoint("TOPLEFT", chatBox, "TOPLEFT", -ROW_PADDING, 2)
    chatBox.Frame:SetPoint("BOTTOMRIGHT", chatBox, "BOTTOMRIGHT", ROW_PADDING, -2)
    feedbackLabel:ClearAllPoints()
    feedbackLabel:SetPoint("BOTTOMLEFT", sessionGroup, "BOTTOMLEFT", 0, CONTROL_HEIGHT + 2)
    feedbackLabel:SetPoint("BOTTOMRIGHT", sessionGroup, "BOTTOMRIGHT", 0, CONTROL_HEIGHT + 2)
    feedbackLabel:SetHeight(FEEDBACK_HEIGHT)
    sendButton:ClearAllPoints()
    sendButton:SetPoint("BOTTOMRIGHT", sessionGroup, "BOTTOMRIGHT", 0, 0)
    chatInput:ClearAllPoints()
    chatInput:SetPoint("BOTTOMLEFT", sessionGroup, "BOTTOMLEFT", 0, 0)
    chatInput:SetPoint("RIGHT", sendButton, "LEFT", -sp / 2, 0)

    -- A new font means the chat's lines are drawn again.
    if window:IsVisible() then
        SyncChat(true)
        Apply(CurrentView())
    end
end

local function BuildNoneGroup()
    local L = ns.L
    noneGroup = CreateFrame("Frame", nil, body)
    noneGroup:SetAllPoints(body)
    introLabel = ns.Widgets.CreateLabel(noneGroup, "muted")
    introLabel:SetHeight(40)
    introLabel:SetJustifyH("CENTER")
    introLabel:SetWordWrap(true)
    introLabel:SetText(L.WOWIFY_TOGETHER_INTRO)
    endLabel = ns.Widgets.CreateLabel(noneGroup, "body")
    endLabel:SetHeight(30)
    endLabel:SetJustifyH("CENTER")
    endLabel:SetWordWrap(true)
    endLabel:Hide()
    startButton = TextButton(noneGroup, L.WOWIFY_TOGETHER_START, L.WOWIFY_TOGETHER_START_TIP, StartSession)
    noneGroup.Divider = MakeDivider(noneGroup)
    invitesCheck = MakeCheckbox(noneGroup, L.WOWIFY_TOGETHER_INVITES_CHECK, L.WOWIFY_TOGETHER_INVITES_TIP,
        function(value)
            if type(ns.db) == "table" then
                ns.db.togetherInvites = value
            end
            invitesCheck:SetChecked(InvitesEnabled())
        end)
end

local function BuildBars()
    local L = ns.L
    hostBar = CreateFrame("Frame", nil, sessionGroup)
    groupButton = TextButton(hostBar, L.WOWIFY_TOGETHER_GROUP, L.WOWIFY_TOGETHER_GROUP_TIP,
        function() Invite("group") end)
    guildButton = TextButton(hostBar, L.WOWIFY_TOGETHER_GUILD, L.WOWIFY_TOGETHER_GUILD_TIP,
        function() Invite("guild") end)
    inviteButton = TextButton(hostBar, L.WOWIFY_TOGETHER_INVITE, L.WOWIFY_TOGETHER_INVITE_TIP,
        function() Invite("player") end)
    nameBox = MakeInput(hostBar, L.WOWIFY_TOGETHER_NAME_HINT, NAME_MAX_BYTES)
    nameBox:SetScript("OnEnterPressed", function() Invite("player") end)
    controlCheck = MakeCheckbox(hostBar, L.WOWIFY_TOGETHER_CONTROL_CHECK, L.WOWIFY_TOGETHER_CONTROL_TIP,
        function(value)
            local session = Session()
            if session then
                session:SetControl(value)
            end
        end)
    endButton = TextButton(hostBar, L.WOWIFY_TOGETHER_END, L.WOWIFY_TOGETHER_END_TIP, function()
        local session = Session()
        if session then
            session:End()
        end
    end)

    listenBar = CreateFrame("Frame", nil, sessionGroup)
    bannerLabel = ns.Widgets.CreateLabel(listenBar, "body")
    leaveButton = TextButton(listenBar, L.WOWIFY_TOGETHER_LEAVE, L.WOWIFY_TOGETHER_LEAVE_TIP, function()
        local session = Session()
        if session then
            session:Leave()
        end
    end)
    controlLine = ns.Widgets.CreateLabel(listenBar, "muted")
    -- A helper's own switch, in the place of the read-only line.
    helperCheck = MakeCheckbox(listenBar, L.WOWIFY_TOGETHER_CONTROL_CHECK, L.WOWIFY_TOGETHER_CONTROL_TIP,
        function(value)
            local session = Session()
            if session then
                session:SetControl(value)
            end
        end)
    helperCheck:Hide()
end

-- The now-playing strip: the song in the accent colour, its artist dim, and
-- under it what keeps this player from following it, if anything.
local function BuildNow()
    nowTitle = sessionGroup:CreateFontString(nil, "OVERLAY")
    nowArtist = sessionGroup:CreateFontString(nil, "OVERLAY")
    nowNote = sessionGroup:CreateFontString(nil, "OVERLAY")
    for _, text in ipairs({ nowTitle, nowArtist, nowNote }) do
        text:SetWordWrap(false)
        text:SetJustifyH("LEFT")
    end
    nowArtist:SetJustifyH("RIGHT")
    styled[#styled + 1] = function(t)
        ns.Themes.SetFont(nowTitle, t, t.fontSizeBody, "")
        ns.Themes.SetFont(nowArtist, t, t.fontSizeSmall, "")
        ns.Themes.SetFont(nowNote, t, t.fontSizeSmall, "")
        SetColor(nowArtist, t.textMuted)
        SetColor(nowNote, t.textBody)
    end
end

local function BuildLists()
    local L = ns.L
    peopleCaption = ns.Widgets.CreateLabel(sessionGroup, "muted")
    upNextCaption = ns.Widgets.CreateLabel(sessionGroup, "muted")
    upNextCaption:SetText(L.WOWIFY_TOGETHER_UP_NEXT)
    addButton = TextButton(sessionGroup, L.WOWIFY_TOGETHER_ADD, L.WOWIFY_TOGETHER_ADD_TIP, OpenPicker)
    peopleList = ns.Panes.List.Create(sessionGroup, {
        rowHeight = PERSON_ROW_HEIGHT,
        getData = function() return model.people end,
        renderRow = RenderPerson,
        onClick = function(row) OpenPersonMenu(row) end,
        isClickable = function(row) return row ~= nil and #row.actions > 0 end,
        emptyText = L.WOWIFY_TOGETHER_PEOPLE_EMPTY,
    })
    queueList = ns.Panes.List.Create(sessionGroup, {
        rowHeight = QUEUE_ROW_HEIGHT,
        getData = function() return model.queue end,
        renderRow = RenderQueueRow,
        onRightClick = OpenQueueRowMenu,
        -- Rows highlight under the pointer only where the menu opens.
        isClickable = function() return model.queueMenu == true end,
        emptyText = L.WOWIFY_TOGETHER_UP_NEXT_EMPTY,
    })
end

local function BuildChat()
    local L = ns.L
    chatCaption = ns.Widgets.CreateLabel(sessionGroup, "muted")
    chatCaption:SetText(L.WOWIFY_TOGETHER_CHAT_TITLE)
    -- A frame behind the chat gives it the box look; the message frame sits inside it.
    local back = CreateFrame("Frame", nil, sessionGroup)
    back.Bg = back:CreateTexture(nil, "BACKGROUND")
    back.Bg:SetAllPoints(back)
    boxBorders[#boxBorders + 1] = MakeBorder(back)
    -- UNVERIFIED: ScrollingMessageFrame's SetMaxLines, SetFading, AddMessage with colour
    -- arguments, Clear, ScrollUp/ScrollDown and ScrollToBottom on Forever (GetScrollOffset is documented).
    -- New lines are inserted at the bottom, the frame's default.
    chatBox = CreateFrame("ScrollingMessageFrame", nil, sessionGroup)
    chatBox.Bg, chatBox.Frame = back.Bg, back
    chatBox:SetMaxLines(CHAT_MAX_LINES)
    chatBox:SetFading(false)
    chatBox:SetJustifyH("LEFT")
    chatBox:EnableMouseWheel(true)
    local theme = ns.Themes.Current()
    ns.Themes.SetFont(chatBox, theme, theme.fontSizeSmall, "")
    chatBox:SetScript("OnMouseWheel", function(self, delta)
        for _ = 1, 3 do
            if delta > 0 then self:ScrollUp() else self:ScrollDown() end
        end
    end)
    feedbackLabel = ns.Widgets.CreateLabel(sessionGroup, "muted")
    chatInput = MakeInput(sessionGroup, L.WOWIFY_TOGETHER_CHAT_HINT, CHAT_MAX_BYTES)
    chatInput:SetScript("OnEnterPressed", SendChat)
    sendButton = TextButton(sessionGroup, L.WOWIFY_TOGETHER_SEND, L.WOWIFY_TOGETHER_SEND, SendChat)
    -- A box with text in it does not hold the keyboard once the window is gone.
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
    ns.Widgets.StackWindow(window)
    window:SetClampedToScreen(true)
    local header = ns.Widgets.CreateHeader(window, ns.L.WOWIFY_TOGETHER_WINDOW_TITLE)
    header.OnDragStopped = function()
        SavePosition()
        ApplySaved()
    end
    windowHeader = header
    local player = ns.Player
    header:SetDragEnabled(not (player and player.IsLocked and player.IsLocked()))

    body = CreateFrame("Frame", nil, window)
    BuildNoneGroup()
    sessionGroup = CreateFrame("Frame", nil, body)
    sessionGroup:SetAllPoints(body)
    sessionGroup.Divider = MakeDivider(sessionGroup)
    BuildBars()
    BuildNow()
    BuildLists()
    BuildChat()
    noneGroup:Hide()
    sessionGroup:Hide()
    ns.Widgets.AttachThemeAutoRestyle(body, Layout)

    window:HookScript("OnShow", function()
        Together.Reposition()
        Apply(CurrentView())
        lastLit = Together.TabLit(CurrentView(), true)
        RefreshPlayerTabs()
    end)
    window:HookScript("OnHide", function()
        chatInput:ClearFocus()
        nameBox:ClearFocus()
        lastLit = Together.TabLit({ role = lastRole }, false)
        RefreshPlayerTabs()
    end)
    return true
end

-- Opens the window; false when it cannot be opened (the player is not built).
function Together.Show()
    if not EnsureBuilt() then
        return false
    end
    window:Show()
    return true
end

function Together.Hide()
    if window then
        window:Hide()
    end
end

function Together.Toggle()
    if window and window:IsShown() then
        Together.Hide()
    else
        Together.Show()
    end
end

-- Open, whether or not the player is on screen right now.
function Together.IsShown()
    return window ~= nil and window:IsShown()
end

-- Open and actually on screen (the player is shown too).
function Together.IsVisible()
    return window ~= nil and window:IsVisible()
end

-- For the player's tab: lit while a session is on or the window is open.
function Together.TabIsLit()
    return Together.TabLit({ role = lastRole }, Together.IsShown())
end
