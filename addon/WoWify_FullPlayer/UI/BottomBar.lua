local _, ns = ...

-- UI/BottomBar.lua -- the bottom bar of the full player window. It fills the `bottom`
-- region the shell hands to its builders: on the left the playing cover, title, artist
-- and the like button; in the centre shuffle, previous, play / pause, next, repeat and
-- the progress bar with both times; on the right the three buttons of the side panel
-- (now playing, lyrics, queue; greyed with a reason while the window has no room for
-- the panel) and the volume (only when the source can set it). It mirrors the small
-- player's rules and commands: every button takes its
-- enabled / active / reason from Player.ComputeControlState(state, together), a click
-- goes through Player.Control (the small player's own dispatcher, so Listen Along locks
-- and routing are the same), the bar seeks through Player.SeekTo. Nothing is changed
-- locally before the state says so.
--
-- Controller operation is a recorded exclusion for this window: no PAD handling.
--
-- Verified: the pure parts (zones, model) and the wiring against fake frames in the
-- headless specs. Not verified: any of it in game or in a simulator.
-- UNVERIFIED: the widget calls below were not checked against the Forever
-- documentation; they are the ones the main addon's own player makes in the client:
-- Texture SetTexture / SetTexCoord / SetVertexColor, FontString SetJustifyH /
-- SetWordWrap / GetStringWidth / GetWidth, Frame SetShown / EnableMouse / IsVisible,
-- GameTooltip SetOwner / SetText / AddLine / Show / Hide, C_Timer.NewTicker(seconds,
-- callback) with :Cancel().
--
-- The module follows the content module pattern: its callbacks are registered once, when
-- the file loads; Build makes a fresh widget set each time it is called; every font
-- string gets its font before its first text. The one timer is a C_Timer ticker that
-- exists only while the bar is shown and a song is playing.

local BottomBar = {}
ns.BottomBar = BottomBar

local COVER = 56
local PAD = 16 -- bar edge to the first thing in a zone
local GAP = 8
local PROGRESS_PAD = 12 -- the centre zone's edge to the times
local CTL_GAP = 18 -- between the transport glyphs
local CTL_GAP_NARROW = 10 -- the same, when the centre zone is short of room
local CTL_WIDTH = 28 + 32 + 40 + 32 + 28 -- the five transport controls without their gaps
local TEXT_GAP = 12 -- cover to text
local SMALL_BUTTON = 28 -- shuffle, repeat, like, volume
local MID_BUTTON = 32 -- previous, next
local PLAY = 40
local TIME_WIDTH = 44
local ROW_HEIGHT = 16
local BAR_HEIGHT = 6
local PLAY_ICON = 20
local GLYPH_MARGIN = 8 -- a control's glyph is this much smaller than its button: 20 and 24 units
local SLIDER_WIDTH = 100
local SLIDER_MIN_WINDOW = 900 -- below this the slider is hidden and the button stays
local LEFT_SHARE, RIGHT_SHARE, LEFT_MIN = 0.3, 0.3, 180
local PANEL_BUTTONS = 3
-- What the right zone needs: the three panel buttons and the volume button with their gaps,
-- and with the slider the slider and its gap. The zone is widened to this where its share is short.
local RIGHT_NEED = GAP + PANEL_BUTTONS * MID_BUTTON + (PANEL_BUTTONS - 1) * GAP + GAP + SMALL_BUTTON + PAD
local RIGHT_NEED_SLIDER = RIGHT_NEED + GAP + SLIDER_WIDTH
-- The panel buttons, left to right: the view each opens.
local PANEL_VIEWS = {
    { view = "now", icon = "panel-right", text = "FULLPLAYER_PANEL_NOW" },
    { view = "lyrics", icon = "mic", text = "FULLPLAYER_PANEL_LYRICS" },
    { view = "queue", icon = "list-music", text = "FULLPLAYER_PANEL_QUEUE" },
}
local TICK_SECONDS = 0.5 -- two looks a second, so the seconds never skip one
local NEVER = -2 -- a shown second no real value has

-- State keys. A painter returns before any widget call unless the change holds one of
-- the keys it shows (or is nil, which means everything).
local TRACK_KEYS = { connected = true, title = true, artist = true, coArtists = true, artSlot = true }
local CONTROL_KEYS = {
    connected = true, playing = true, shuffle = true, repeatMode = true, liked = true,
    canShuffle = true, canRepeat = true, canLike = true, canNext = true, canPrev = true,
    canSeek = true, canVolume = true, volume = true,
}
local PROGRESS_KEYS = { connected = true, playing = true, position = true, positionAt = true, duration = true }

-- The fields of a model entry, in the order they are compared.
local FIELDS = { "present", "enabled", "active", "reason", "mode", "value", "muted" }
local BUTTONS = { "shuffle", "prev", "play", "next", "repeatMode", "like", "volume", "seek" }

-- ============================================================================
-- Pure parts
-- ============================================================================

-- The three zones of a bar of this width, left to right, and whether the volume slider
-- fits. Each zone is { x, width }; together they fill the width.
function BottomBar.Zones(width)
    if type(width) ~= "number" or width <= 0 then width = ns.Layout.DEFAULT_WIDTH end
    local left = math.max(LEFT_MIN, math.floor(width * LEFT_SHARE))
    local right = math.floor(width * RIGHT_SHARE)
    local sliderShown = width >= SLIDER_MIN_WINDOW
    right = math.max(right, sliderShown and RIGHT_NEED_SLIDER or RIGHT_NEED)
    local centre = width - left - right
    return {
        left = { x = 0, width = left },
        centre = { x = left, width = centre },
        right = { x = left + centre, width = right },
        sliderShown = sliderShown,
    }
end

-- The gap between the transport glyphs for a centre zone `width` wide: 18, or 10 when
-- the five controls would not fit with 18 and some room on each side.
function BottomBar.ControlGap(width)
    if type(width) ~= "number" or width <= 0 then return CTL_GAP end
    if width < CTL_WIDTH + 4 * CTL_GAP + 2 * GAP then return CTL_GAP_NARROW end
    return CTL_GAP
end

local function Fill(into, name, present, entry)
    local slot = into[name]
    if not slot then
        slot = {}
        into[name] = slot
    end
    slot.present = present
    slot.enabled = entry.enabled == true
    slot.active = entry.active
    slot.reason = (not slot.enabled) and entry.disabledReason or nil
    slot.mode, slot.value, slot.muted = nil, nil, nil
    return slot
end

-- What every control looks like for this state. `control` is the table
-- Player.ComputeControlState returned for it. `into` (optional) is a model to fill,
-- to spare allocations. One entry per control: present (drawn at all), enabled, active
-- and, while it is not enabled, the reason the small player shows. The shuffle,
-- previous, next, repeat, like and seek controls are always drawn (the small player
-- greys them with their reason); the volume is drawn only when the source can set it.
function BottomBar.Model(state, control, into)
    local m = into or {}
    state = type(state) == "table" and state or {}
    Fill(m, "shuffle", true, control.shuffle)
    Fill(m, "prev", true, control.prev)
    Fill(m, "play", true, control.play)
    Fill(m, "next", true, control.next)
    Fill(m, "repeatMode", true, control.repeatMode).mode = state.repeatMode or "off"
    Fill(m, "like", true, control.like)
    Fill(m, "seek", true, control.seek)
    local volume = Fill(m, "volume", state.canVolume == true, control.volume)
    volume.value = control.volume.value or 0
    volume.muted = volume.enabled and volume.value <= 0
    return m
end

local function SameEntry(a, b)
    for i = 1, #FIELDS do
        local field = FIELDS[i]
        if a[field] ~= b[field] then return false end
    end
    return true
end

local function Touches(changed, keys)
    for key in pairs(keys) do
        if changed[key] ~= nil then return true end
    end
    return false
end

-- ============================================================================
-- Frames
-- ============================================================================

-- Widgets and what was painted: replaced as a whole by every Build, because the shell
-- throws a failed frame away and builds again on new regions.
local bar, leftZone, centreZone, rightZone
local cover, placeholder, placeholderIcon, titleText, artistText, titleHit
local shuffleButton, prevButton, playButton, nextButton, repeatButton, likeButton
local elapsedText, totalText, progress
local volumeButton, volumeSlider
local panelButtons = {} -- the three side-panel buttons, in PANEL_VIEWS order
local volumePresent = false -- whether the volume button is drawn (the source can set it)
local seekDrag, volumeDrag
local ticker
local visible = false
local sliderRoom = true -- whether the bar is wide enough for the slider
local colours, colourTheme
local shown = {} -- the model last painted
local scratch = {} -- reused for each new model
local shownTitle, shownArtist, shownCover
local shownElapsed, shownTotal = NEVER, NEVER
local tipOwner

local function Api() return ns.api end

local function Colours()
    local theme = Api().Themes.Current()
    if theme ~= colourTheme or not colours then
        colourTheme = theme
        colours = ns.Skin.Colours(theme)
    end
    return colours
end

local function CancelTicker()
    if ticker then
        ticker:Cancel()
        ticker = nil
    end
end

local function Together()
    local wire = Api().Link and Api().Link.TogetherWire
    return wire and wire.PlayerState and wire.PlayerState() or nil
end

-- ---- tooltips ---------------------------------------------------------------

local function HideTip()
    if tipOwner and GameTooltip then GameTooltip:Hide() end
    tipOwner = nil
end

local function ShowTip(owner, text, second)
    if not GameTooltip or not text or text == "" then return end
    GameTooltip:SetOwner(owner, "ANCHOR_TOP")
    local c = Colours()
    GameTooltip:SetText(text, c.text.r, c.text.g, c.text.b, c.text.a, true)
    if second and second ~= "" then GameTooltip:AddLine(second, c.muted.r, c.muted.g, c.muted.b, true) end
    GameTooltip:Show()
    tipOwner = owner
end

-- ---- commands ---------------------------------------------------------------

-- A click on a control that cannot be used now does nothing; the reason is its tooltip.
local function Press(name)
    local entry = shown[name]
    if not entry or entry.enabled ~= true then return end
    local api = Api()
    local state = api.State.Get()
    local Control = api.Player.Control
    if name == "play" then
        Control(state.playing == true and "Pause" or "Play")
    elseif name == "prev" then
        Control("Prev")
    elseif name == "next" then
        Control("Next")
    elseif name == "shuffle" then
        Control("SetShuffle", state.shuffle ~= true)
    elseif name == "repeatMode" then
        Control("SetRepeat", api.Player.NextRepeatMode(state.repeatMode))
    elseif name == "like" then
        Control("SetLike", state.liked ~= true)
    end
end

-- The volume is the listener's own loudness: not routed (Listen Along never locks it),
-- as the small player sets it. Any way in but the mute click drops what a mute kept.
local function SetVolumePercent(percent, keepMute)
    if not keepMute then Api().Player.SetMuteMemory(nil) end
    local controls = Api().Link and Api().Link.Controls
    if controls then controls.SetVolume(percent) end
end

local function ToggleMute()
    local entry = shown.volume
    if not entry or entry.enabled ~= true then return end
    local percent = math.floor((Api().State.Get().volume or 0) * 100 + 0.5)
    -- The level a mute kept is the small player's: one memory for both mute buttons.
    local player = Api().Player
    local target, keep = player.NextMute(percent, player.GetMuteMemory())
    player.SetMuteMemory(keep)
    SetVolumePercent(target, true)
end

-- ---- building ---------------------------------------------------------------

local function IconButton(parent, name, size, tooltip, onClick, active, activeIcon)
    return ns.Skin.GlyphButton(parent, {
        icon = name,
        activeIcon = activeIcon,
        iconSize = size - GLYPH_MARGIN,
        tooltip = tooltip,
        tooltipAnchor = "ANCHOR_TOP",
        size = size,
        active = active,
        onClick = onClick,
    })
end

local function Label(parent, role, justify)
    local text = parent:CreateFontString(nil, "OVERLAY")
    ns.Skin.Font(text, role) -- a font before any text: the client refuses SetText without one
    text:SetJustifyH(justify or "LEFT")
    return text
end

local function BuildPlayButton(parent)
    local button = CreateFrame("Button", nil, parent)
    button:SetSize(PLAY, PLAY)
    button.Icon = button:CreateTexture(nil, "ARTWORK")
    button.Icon:SetSize(PLAY_ICON, PLAY_ICON)
    button.Icon:SetPoint("CENTER", button, "CENTER", 0, 0)
    button:SetScript("OnClick", function() Press("play") end)
    button:SetScript("OnEnter", function(self) ShowTip(self, self.reason or self.tooltipText) end)
    button:SetScript("OnLeave", HideTip)
    return button
end

local function SeekHoverText(ratio)
    local duration = Api().State.Get().duration
    if duration and duration > 0 then return Api().Player.FormatTime(ratio * duration) end
    return nil
end

local function BuildProgress(parent)
    local api = Api()
    local row = CreateFrame("Frame", nil, parent)
    row:SetHeight(ROW_HEIGHT)
    row:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", PROGRESS_PAD, GAP)
    row:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -PROGRESS_PAD, GAP)

    elapsedText = Label(row, "small", "RIGHT")
    elapsedText:SetWidth(TIME_WIDTH)
    elapsedText:SetPoint("LEFT", row, "LEFT", 0, 0)
    totalText = Label(row, "small", "LEFT")
    totalText:SetWidth(TIME_WIDTH)
    totalText:SetPoint("RIGHT", row, "RIGHT", 0, 0)

    -- The bar follows the cursor while the mouse is down; the one seek command goes out on
    -- release, by the path the small player's bar uses.
    progress = api.Widgets.CreateStatusBar(row, {
        height = BAR_HEIGHT,
        hoverText = SeekHoverText,
        onSeek = function(ratio)
            seekDrag.Update(ratio)
            progress:SetProgress(ratio)
            local duration = api.State.Get().duration
            if duration and duration > 0 then
                elapsedText:SetText(api.Player.FormatTime(ratio * duration))
                shownElapsed = NEVER
            end
        end,
        onSeekRelease = function()
            local ratio = seekDrag.Release()
            local duration = api.State.Get().duration
            if ratio and duration and duration > 0 then api.Player.SeekTo(ratio * duration) end
            BottomBar.Paint(nil) -- snap back to the state if nothing changed it
        end,
    })
    progress:SetPoint("LEFT", elapsedText, "RIGHT", GAP, 0)
    progress:SetPoint("RIGHT", totalText, "LEFT", -GAP, 0)
end

local function BuildLeft(parent)
    local L = ns.L
    cover = parent:CreateTexture(nil, "ARTWORK")
    cover:SetSize(COVER, COVER)
    cover:SetPoint("LEFT", parent, "LEFT", PAD, 0)
    cover:Hide()
    placeholder = CreateFrame("Frame", nil, parent)
    placeholder:SetSize(COVER, COVER)
    placeholder:SetPoint("LEFT", parent, "LEFT", PAD, 0)
    placeholderIcon = placeholder:CreateTexture(nil, "ARTWORK")
    placeholderIcon:SetSize(COVER / 2, COVER / 2)
    placeholderIcon:SetPoint("CENTER", placeholder, "CENTER", 0, 0)

    likeButton = IconButton(parent, "heart", SMALL_BUTTON, L.FULLPLAYER_BAR_LIKE,
        function() Press("like") end, false, "heart-filled") -- a liked song shows a filled heart
    likeButton:SetPoint("RIGHT", parent, "RIGHT", -GAP, 0)

    titleText = Label(parent, "body")
    titleText:SetWordWrap(false) -- one line, cut at the edge
    titleText:SetPoint("BOTTOMLEFT", cover, "RIGHT", TEXT_GAP, 1)
    titleText:SetPoint("BOTTOMRIGHT", likeButton, "LEFT", -GAP, 1)
    artistText = Label(parent, "small")
    artistText:SetWordWrap(false)
    artistText:SetPoint("TOPLEFT", cover, "RIGHT", TEXT_GAP, -1)
    artistText:SetPoint("TOPRIGHT", likeButton, "LEFT", -GAP, -1)

    -- The tooltip of a cut title and artist.
    titleHit = CreateFrame("Frame", nil, parent)
    titleHit:EnableMouse(true)
    titleHit:SetPoint("TOPLEFT", titleText, "TOPLEFT", 0, 0)
    titleHit:SetPoint("BOTTOMRIGHT", artistText, "BOTTOMRIGHT", 0, 0)
    titleHit:SetScript("OnEnter", function(self)
        local cut = titleText:GetStringWidth() > titleText:GetWidth()
            or artistText:GetStringWidth() > artistText:GetWidth()
        if cut then ShowTip(self, shownTitle, shownArtist) end
    end)
    titleHit:SetScript("OnLeave", HideTip)
end

-- Puts the transport glyphs `gap` apart, round the play button.
local function PlaceControls(gap)
    prevButton:ClearAllPoints()
    prevButton:SetPoint("RIGHT", playButton, "LEFT", -gap, 0)
    nextButton:ClearAllPoints()
    nextButton:SetPoint("LEFT", playButton, "RIGHT", gap, 0)
    shuffleButton:ClearAllPoints()
    shuffleButton:SetPoint("RIGHT", prevButton, "LEFT", -gap, 0)
    repeatButton:ClearAllPoints()
    repeatButton:SetPoint("LEFT", nextButton, "RIGHT", gap, 0)
end

local function BuildCentre(parent)
    local L = ns.L
    playButton = BuildPlayButton(parent)
    playButton:SetPoint("TOP", parent, "TOP", 0, -GAP)
    prevButton = IconButton(parent, "skip-back", MID_BUTTON, L.FULLPLAYER_BAR_PREVIOUS, function() Press("prev") end)
    nextButton = IconButton(parent, "skip-forward", MID_BUTTON, L.FULLPLAYER_BAR_NEXT, function() Press("next") end)
    shuffleButton = IconButton(parent, "shuffle", SMALL_BUTTON, L.FULLPLAYER_BAR_SHUFFLE,
        function() Press("shuffle") end, false)
    repeatButton = IconButton(parent, "repeat", SMALL_BUTTON, L.FULLPLAYER_BAR_REPEAT,
        function() Press("repeatMode") end, false)
    PlaceControls(CTL_GAP)
    BuildProgress(parent)
end

-- A press on a panel button opens, switches or closes the panel; a greyed one does nothing.
local function PressPanelButton(view)
    local window = ns.Window
    if not (ns.panel and window.PressPanel and window.GetLayout) then return end
    if not ns.Panel.ButtonState(ns.panel, window.GetLayout(), view).enabled then return end
    window.PressPanel(view)
end

local function BuildRight(parent)
    local L = ns.L
    for i, entry in ipairs(PANEL_VIEWS) do
        panelButtons[i] = IconButton(parent, entry.icon, MID_BUTTON, L[entry.text],
            function() PressPanelButton(entry.view) end, false)
    end
    volumeButton = IconButton(parent, "volume-2", SMALL_BUTTON, nil, ToggleMute)
    volumeDrag = Api().Player.NewSeekDrag()
    volumeSlider = Api().Widgets.CreateStatusBar(parent, {
        height = BAR_HEIGHT,
        width = SLIDER_WIDTH,
        canSeek = false,
        onSeek = function(ratio)
            volumeDrag.Update(ratio)
            volumeSlider:SetProgress(ratio)
        end,
        onSeekRelease = function()
            local ratio = volumeDrag.Release()
            local entry = shown.volume
            if ratio and entry and entry.enabled then SetVolumePercent(ratio * 100) end
            BottomBar.Paint(nil) -- snap back to the state if nothing changed it
        end,
    })
    volumeSlider:SetPoint("RIGHT", parent, "RIGHT", -PAD, 0)
end

-- The three panel buttons end at the volume button, or at the zone's edge when there is none.
local function PlacePanelButtons()
    if not panelButtons[PANEL_BUTTONS] then return end
    local last = panelButtons[PANEL_BUTTONS]
    last:ClearAllPoints()
    if volumePresent then
        last:SetPoint("RIGHT", volumeButton, "LEFT", -GAP, 0)
    else
        last:SetPoint("RIGHT", rightZone, "RIGHT", -PAD, 0)
    end
    for i = PANEL_BUTTONS - 1, 1, -1 do
        panelButtons[i]:ClearAllPoints()
        panelButtons[i]:SetPoint("RIGHT", panelButtons[i + 1], "LEFT", -GAP, 0)
    end
end

-- Lit for the view on screen; greyed with the reason when the window has no room.
local function PaintPanelButtons()
    local window = ns.Window
    if not (ns.panel and window.GetLayout and panelButtons[1]) then return end
    local layout = window.GetLayout()
    for i, entry in ipairs(PANEL_VIEWS) do
        local st = ns.Panel.ButtonState(ns.panel, layout, entry.view)
        local button = panelButtons[i]
        button:SetButtonEnabled(st.enabled, st.reasonKey and ns.L[st.reasonKey] or nil)
        button:SetActive(st.active == true)
        button:SetTooltip(ns.L[entry.text])
    end
end

local function Zone(point, x, width)
    local zone = CreateFrame("Frame", nil, bar)
    zone:SetPoint("TOP" .. point, bar, "TOP" .. point, x, 0)
    zone:SetPoint("BOTTOM" .. point, bar, "BOTTOM" .. point, x, 0)
    zone:SetWidth(width)
    return zone
end

-- The slider shows the player's own volume, whatever a drag left on it; a drag in
-- progress keeps the cursor.
local function PaintVolumeSlider()
    local entry = shown.volume
    if not entry or not volumeSlider or volumeDrag.IsActive() then return end
    volumeSlider:SetProgress(entry.enabled and entry.value or 0)
end

local function OnShow()
    visible = true
    PaintVolumeSlider()
    BottomBar.Sync(Api().State.Get())
end

local function OnHide()
    visible = false
    CancelTicker()
    if seekDrag then seekDrag.Cancel() end
    if volumeDrag then volumeDrag.Cancel() end
    HideTip()
end

-- Zone widths and the volume's arrangement for the bar's width now.
local function Resize()
    if not bar then return end
    local zones = BottomBar.Zones(bar:GetWidth())
    leftZone:SetWidth(zones.left.width)
    rightZone:SetWidth(zones.right.width)
    sliderRoom = zones.sliderShown
    volumeButton:ClearAllPoints()
    if sliderRoom then
        volumeButton:SetPoint("RIGHT", volumeSlider, "LEFT", -GAP, 0)
    else
        volumeButton:SetPoint("RIGHT", rightZone, "RIGHT", -PAD, 0)
    end
    volumeSlider:SetShown(sliderRoom and volumePresent)
    PlacePanelButtons()
    PaintPanelButtons()
    PlaceControls(BottomBar.ControlGap(zones.centre.width))
end

function BottomBar.Build(regions)
    CancelTicker()
    HideTip()
    bar = regions.bottom
    shown, scratch = {}, {}
    shownTitle, shownArtist, shownCover = nil, nil, nil
    shownElapsed, shownTotal = NEVER, NEVER
    visible = false
    seekDrag = Api().Player.NewSeekDrag()
    volumeDrag = nil
    panelButtons = {}
    volumePresent = false

    local zones = BottomBar.Zones(bar:GetWidth())
    leftZone = Zone("LEFT", 0, zones.left.width)
    rightZone = Zone("RIGHT", 0, zones.right.width)
    centreZone = CreateFrame("Frame", nil, bar)
    centreZone:SetPoint("TOPLEFT", leftZone, "TOPRIGHT", 0, 0)
    centreZone:SetPoint("BOTTOMRIGHT", rightZone, "BOTTOMLEFT", 0, 0)

    BuildLeft(leftZone)
    BuildCentre(centreZone)
    BuildRight(rightZone)
    volumeButton:Hide() -- until a state says the volume works
    volumeSlider:Hide()
    Resize()

    -- The ticker exists only while the window is shown.
    bar:SetScript("OnShow", OnShow)
    bar:SetScript("OnHide", OnHide)
    visible = bar:IsVisible() == true -- built while the window is already shown: no OnShow comes
end

-- ============================================================================
-- Painting
-- ============================================================================

local function PaintPlay(entry, c)
    local button = playButton
    local tint = entry.enabled and c.accent or c.muted
    ns.Skin.ApplyCircle(button, tint)
    ns.Skin.SetIcon(button.Icon, entry.active and "pause-filled" or "play-filled", c.base)
end

function BottomBar.Theme(theme)
    if not bar then return end
    local c = ns.Skin.Colours(theme)
    colours, colourTheme = c, theme
    ns.Skin.Font(titleText, "body")
    ns.Skin.Font(artistText, "small")
    ns.Skin.Font(elapsedText, "small")
    ns.Skin.Font(totalText, "small")
    titleText:SetTextColor(c.text.r, c.text.g, c.text.b, c.text.a)
    local m = c.muted
    artistText:SetTextColor(m.r, m.g, m.b, m.a)
    elapsedText:SetTextColor(m.r, m.g, m.b, m.a)
    totalText:SetTextColor(m.r, m.g, m.b, m.a)
    ns.Skin.ApplyRound(placeholder, c.raised)
    ns.Skin.SetIcon(placeholderIcon, "music", m)
    if shown.play then PaintPlay(shown.play, c) end
    shuffleButton:Restyle()
    prevButton:Restyle()
    nextButton:Restyle()
    repeatButton:Restyle()
    likeButton:Restyle()
    volumeButton:Restyle()
    for i = 1, #panelButtons do panelButtons[i]:Restyle() end
end

local function PaintTrack(state)
    local api = Api()
    local title, artist
    if state.connected == true then
        title = state.title or api.L.WOWIFY_UI_UNKNOWN_TRACK
        artist = api.Player.ArtistLine(state.artist, state.coArtists, true)
    else
        title, artist = api.L.WOWIFY_UI_NOT_CONNECTED, ""
    end
    if title ~= shownTitle then
        shownTitle = title
        titleText:SetText(title)
    end
    if artist ~= shownArtist then
        shownArtist = artist
        artistText:SetText(artist)
    end
    -- The cover is a pre-existing file the companion rewrites; none means the quiet placeholder.
    local path = api.Player.ArtTexture(state)
    if path ~= shownCover then
        shownCover = path
        if path then
            cover:SetTexture(path)
            cover:SetTexCoord(0, 1, 0, 1)
            local timing = api.Timing -- the main addon's measuring recorder, when it is there
            if timing and timing.on then timing.NowTex() end
        end
        cover:SetShown(path ~= nil)
        placeholder:SetShown(path == nil)
    end
end

-- The icon buttons: enabled and reason through the widget, the tooltip for the enabled
-- state, the lit look through its own active flag.
local function PaintButton(button, entry, tooltip)
    button:SetButtonEnabled(entry.enabled, entry.reason)
    if entry.active ~= nil then button:SetActive(entry.active == true) end
    if tooltip then button:SetTooltip(tooltip) end
end

local function PaintControls(state, control)
    local L = ns.L
    local api = Api()
    local model = BottomBar.Model(state, control, scratch)
    -- (the volume slider is repainted from the state below, whether or not its entry changed)
    for i = 1, #BUTTONS do
        local name = BUTTONS[i]
        local entry = model[name]
        local before = shown[name]
        if not before then
            before = {}
            shown[name] = before
        elseif SameEntry(before, entry) then
            entry = nil
        end
        if entry then
            for f = 1, #FIELDS do before[FIELDS[f]] = entry[FIELDS[f]] end
            if name == "shuffle" then
                PaintButton(shuffleButton, entry, L.FULLPLAYER_BAR_SHUFFLE)
            elseif name == "prev" then
                PaintButton(prevButton, entry, L.FULLPLAYER_BAR_PREVIOUS)
            elseif name == "next" then
                PaintButton(nextButton, entry, L.FULLPLAYER_BAR_NEXT)
            elseif name == "play" then
                playButton.reason = entry.reason
                playButton.tooltipText = entry.active and L.FULLPLAYER_BAR_PAUSE or L.FULLPLAYER_BAR_PLAY
                PaintPlay(entry, Colours())
            elseif name == "repeatMode" then
                ns.Skin.SetIcon(repeatButton.Icon, entry.mode == "one" and "repeat-1" or "repeat")
                PaintButton(repeatButton, entry,
                    entry.mode == "one" and L.FULLPLAYER_BAR_REPEAT_ONE or L.FULLPLAYER_BAR_REPEAT)
            elseif name == "like" then
                PaintButton(likeButton, entry, entry.active and L.FULLPLAYER_BAR_UNLIKE or L.FULLPLAYER_BAR_LIKE)
            elseif name == "seek" then
                progress:SetCanSeek(entry.enabled, entry.reason)
                -- The bar drops a drag in progress when seeking turns off; so does the drag.
                if not entry.enabled then seekDrag.Cancel() end
            elseif name == "volume" then
                volumePresent = entry.present == true
                volumeButton:SetShown(volumePresent)
                PlacePanelButtons()
                ns.Skin.SetIcon(volumeButton.Icon, entry.muted and "volume-x" or "volume-2")
                PaintButton(volumeButton, entry, entry.muted and api.L.WOWIFY_UI_UNMUTE or api.L.WOWIFY_UI_MUTE)
                volumeSlider:SetCanSeek(entry.enabled, entry.reason)
                volumeSlider:SetShown(sliderRoom and entry.present)
                if not entry.enabled then volumeDrag.Cancel() end
            end
        end
    end
    PaintVolumeSlider()
end

-- The bar and the two times from the state; the ticker calls the same for a playing song.
-- A string is made only when the shown second (or the length) changed.
local function PaintProgress(state)
    local api = Api()
    local connected = state.connected == true
    local dragging = seekDrag.IsActive()
    if not connected then
        progress:SetIndeterminate(true, true)
    elseif not dragging then
        progress:SetProgress(api.State.Progress())
    end
    local position = connected and api.State.EffectivePosition() or nil
    local duration = connected and state.duration or nil
    if not dragging then
        local second = position and math.floor(math.max(position, 0)) or -1
        if second ~= shownElapsed then
            shownElapsed = second
            elapsedText:SetText(api.Player.FormatTime(position))
        end
    end
    local total = duration and math.floor(math.max(duration, 0)) or -1
    if total ~= shownTotal then
        shownTotal = total
        totalText:SetText(api.Player.FormatTime(duration))
    end
end

local function Tick()
    if seekDrag.IsActive() then return end -- the bar follows the cursor until release
    local api = Api()
    local state = api.State.Get()
    if not (state.connected == true and state.playing == true) then return end
    progress:SetProgress(api.State.Progress())
    local position = api.State.EffectivePosition()
    local second = position and math.floor(math.max(position, 0)) or -1
    if second ~= shownElapsed then
        shownElapsed = second
        elapsedText:SetText(api.Player.FormatTime(position))
    end
end

-- The ticker runs only while the bar is shown and a song is playing.
function BottomBar.Sync(state)
    local want = visible and state.connected == true and state.playing == true
    if want and not ticker then
        ticker = C_Timer.NewTicker(TICK_SECONDS, Tick)
    elseif not want and ticker then
        CancelTicker()
    end
end

-- Repaints what changed. `changed == nil` means everything.
function BottomBar.Paint(changed, snapshot)
    if not bar then return end
    local all = changed == nil
    local track = all or Touches(changed, TRACK_KEYS)
    local controls = all or Touches(changed, CONTROL_KEYS)
    local progressKeys = all or Touches(changed, PROGRESS_KEYS)
    if not (track or controls or progressKeys) then return end
    local api = Api()
    local state = snapshot or api.State.Get()
    if track then PaintTrack(state) end
    if controls then PaintControls(state, api.Player.ComputeControlState(state, Together())) end
    if progressKeys then PaintProgress(state) end
    if all then PaintPanelButtons() end -- what Window.PressPanel asks for
    if all or changed.playing ~= nil or changed.connected ~= nil then BottomBar.Sync(state) end
end

ns.Window.OnBuild(BottomBar.Build)
ns.Window.OnTheme(BottomBar.Theme)
ns.Window.OnState(BottomBar.Paint)
ns.Window.OnLayout(Resize)
