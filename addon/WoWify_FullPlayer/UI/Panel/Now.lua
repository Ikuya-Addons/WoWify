local _, ns = ...

-- UI/Panel/Now.lua -- the "Now playing" view of the full player's right-hand panel: the
-- playing cover as wide as the panel, the title and the artist under it and, in a raised
-- box, the next song of the queue (a click on the box opens the Queue view). It registers
-- its builder with RightPanel; the panel builds it the first time the view is on screen and
-- hands it theme, layout and state changes while it is the view shown.
--
-- Nothing here runs on its own: no timer and no OnUpdate. A state change that holds none
-- of the keys below makes no widget call.
--
-- The box needs room: when the panel is too short for the cover, the texts and the box,
-- the box is hidden (the cover is as wide as the panel and is never made smaller).
--
-- Controller operation is a recorded exclusion for this window: no PAD handling.
--
-- Verified: the pure model and the wiring against fake frames in the headless specs. Not
-- verified: any of it in game or in a simulator.
-- UNVERIFIED: the widget calls below were not checked against the Forever documentation;
-- they are the ones the bottom bar and the sidebar already make: Texture SetTexture /
-- SetTexCoord / SetVertexColor, FontString SetJustifyH / SetWordWrap / GetStringWidth /
-- GetWidth, Frame SetShown / EnableMouse, Button RegisterForClicks / OnClick, GameTooltip
-- SetOwner / SetText / AddLine / Show / Hide.

local Now = {}
ns.PanelNow = Now

local GAP = 12 -- between the cover, the texts and the box (the design's gap)
local TEXT_GAP = 2 -- the title to the artist
local TITLE_HEIGHT = 26 -- a line of the large title and the room for its descenders
local ARTIST_HEIGHT = 18
local BOX_PAD = 12
local BOX_GAP = 8
local HEADING_HEIGHT = 16
local ROW_HEIGHT = 32 -- the song's title over its artist
local BOX_HEIGHT = BOX_PAD + HEADING_HEIGHT + BOX_GAP + ROW_HEIGHT + BOX_PAD

-- The keys whose change repaints the cover and the texts, and the box: the box also shows
-- the idle state (nothing playing: no next song), so it follows the same keys.
local TRACK_KEYS = { connected = true, title = true, artist = true, coArtists = true, artSlot = true }
local BOX_KEYS = { queue = true, connected = true, title = true }

local function Api() return ns.api end

local function Touches(changed, keys)
    for key in pairs(keys) do
        if changed[key] ~= nil then return true end
    end
    return false
end

-- ============================================================================
-- Pure parts
-- ============================================================================

-- What the view shows for `state`: { cover (a texture path or nil), title, artist, idle,
-- next ({ title, artist } or nil) }. Nothing is playing when the source is not connected or
-- reports no title; then there is no cover, no artist and no next song. Texts are display
-- text and pass through unchanged.
function Now.Model(state)
    state = type(state) == "table" and state or {}
    local api = Api()
    if state.connected ~= true or state.title == nil or state.title == "" then
        return { cover = nil, title = ns.L.FULLPLAYER_NOTHING_PLAYING, artist = "", idle = true, next = nil }
    end
    local model = {
        cover = api.Player.ArtTexture(state),
        title = state.title,
        artist = api.Player.ArtistLine(state.artist, state.coArtists, true),
        idle = false,
    }
    local row = type(state.queue) == "table" and state.queue[1] or nil
    if row then model.next = { title = row.title or "", artist = row.artist or "" } end
    return model
end

-- ============================================================================
-- The view
-- ============================================================================

local function Build(host)
    local L = ns.L
    local frame = CreateFrame("Frame", nil, host)
    local colours
    local shownTitle, shownArtist, shownNextTitle, shownNextArtist
    local shownCover = false -- a path, or nil for the placeholder; false until the first paint
    local nextShown = false -- the model has a next song
    local roomForBox = true

    local function Label(parent, role)
        local text = parent:CreateFontString(nil, "OVERLAY")
        ns.Skin.Font(text, role) -- a font before any text: the client refuses SetText without one
        text:SetJustifyH("LEFT")
        text:SetWordWrap(false)
        return text
    end

    -- ---- cover and texts ----------------------------------------------------
    local cover = frame:CreateTexture(nil, "ARTWORK")
    cover:Hide()
    local placeholder = CreateFrame("Frame", nil, frame)
    local placeholderIcon = placeholder:CreateTexture(nil, "ARTWORK")
    local titleText = Label(frame, "title")
    local artistText = Label(frame, "body")

    -- The tooltip of a title or artist that is cut.
    local hit = CreateFrame("Frame", nil, frame)
    hit:EnableMouse(true)
    hit:SetPoint("TOPLEFT", titleText, "TOPLEFT", 0, 0)
    hit:SetPoint("BOTTOMRIGHT", artistText, "BOTTOMRIGHT", 0, 0)
    hit:SetScript("OnEnter", function(self)
        local cut = titleText:GetStringWidth() > titleText:GetWidth()
            or artistText:GetStringWidth() > artistText:GetWidth()
        if not (cut and GameTooltip) then return end
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        local c = colours or ns.Skin.Colours(Api().Themes.Current())
        GameTooltip:SetText(shownTitle or "", c.text.r, c.text.g, c.text.b, c.text.a, true)
        if shownArtist and shownArtist ~= "" then
            GameTooltip:AddLine(shownArtist, c.muted.r, c.muted.g, c.muted.b, true)
        end
        GameTooltip:Show()
    end)
    hit:SetScript("OnLeave", function()
        if GameTooltip then GameTooltip:Hide() end
    end)

    -- ---- the box ------------------------------------------------------------
    local box = CreateFrame("Button", nil, frame)
    box:RegisterForClicks("LeftButtonUp")
    box:SetHeight(BOX_HEIGHT)
    local hover = CreateFrame("Frame", nil, box) -- under the content: the texts stay clear
    hover:SetAllPoints(box)
    hover:Hide()
    local content = CreateFrame("Frame", nil, box)
    content:SetAllPoints(box)
    local heading = Label(content, "body")
    heading:SetPoint("TOPLEFT", content, "TOPLEFT", BOX_PAD, -BOX_PAD)
    heading:SetPoint("TOPRIGHT", content, "TOPRIGHT", -BOX_PAD, -BOX_PAD)
    heading:SetText(L.FULLPLAYER_PANEL_NEXT)
    local nextTitle = Label(content, "body")
    nextTitle:SetPoint("TOPLEFT", heading, "BOTTOMLEFT", 0, -BOX_GAP)
    nextTitle:SetPoint("TOPRIGHT", heading, "BOTTOMRIGHT", 0, -BOX_GAP)
    local nextArtist = Label(content, "small")
    nextArtist:SetPoint("TOPLEFT", nextTitle, "BOTTOMLEFT", 0, 0)
    nextArtist:SetPoint("TOPRIGHT", nextTitle, "BOTTOMRIGHT", 0, 0)
    box:SetScript("OnEnter", function() hover:Show() end)
    box:SetScript("OnLeave", function() hover:Hide() end)
    box:SetScript("OnClick", function() ns.Window.PressPanel("queue") end)
    box:Hide()

    local function ApplyBox()
        local show = nextShown and roomForBox
        box:SetShown(show)
        if not show then hover:Hide() end -- no OnLeave comes for a hidden box
    end

    -- ---- layout -------------------------------------------------------------
    -- The cover is square at the panel's width, so everything under it moves with the width.
    local function Layout()
        local width, height = host:GetWidth(), host:GetHeight()
        if type(width) ~= "number" or width <= 0 then return end
        cover:ClearAllPoints()
        cover:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        cover:SetSize(width, width)
        placeholder:ClearAllPoints()
        placeholder:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        placeholder:SetSize(width, width)
        placeholderIcon:SetSize(width / 2, width / 2)
        placeholderIcon:SetPoint("CENTER", placeholder, "CENTER", 0, 0)
        local titleTop = -(width + GAP)
        titleText:ClearAllPoints()
        titleText:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, titleTop)
        titleText:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, titleTop)
        titleText:SetHeight(TITLE_HEIGHT)
        local artistTop = titleTop - TITLE_HEIGHT - TEXT_GAP
        artistText:ClearAllPoints()
        artistText:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, artistTop)
        artistText:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, artistTop)
        artistText:SetHeight(ARTIST_HEIGHT)
        local boxTop = artistTop - ARTIST_HEIGHT - GAP
        box:ClearAllPoints()
        box:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, boxTop)
        box:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, boxTop)
        roomForBox = type(height) ~= "number" or (-boxTop + BOX_HEIGHT) <= height
        ApplyBox()
    end

    -- ---- theme --------------------------------------------------------------
    local function Theme(theme)
        local c = ns.Skin.Colours(theme)
        colours = c
        ns.Skin.Font(titleText, "title")
        ns.Skin.Font(artistText, "body")
        ns.Skin.Font(heading, "body")
        ns.Skin.Font(nextTitle, "body")
        ns.Skin.Font(nextArtist, "small")
        titleText:SetTextColor(c.text.r, c.text.g, c.text.b, c.text.a)
        artistText:SetTextColor(c.muted.r, c.muted.g, c.muted.b, c.muted.a)
        heading:SetTextColor(c.text.r, c.text.g, c.text.b, c.text.a)
        nextTitle:SetTextColor(c.text.r, c.text.g, c.text.b, c.text.a)
        nextArtist:SetTextColor(c.muted.r, c.muted.g, c.muted.b, c.muted.a)
        ns.Skin.ApplyRound(placeholder, c.raised)
        ns.Skin.SetIcon(placeholderIcon, "music", c.muted)
        ns.Skin.ApplyRound(box, c.raised)
        ns.Skin.ApplyRound(hover, c.hover)
    end

    -- ---- painting -----------------------------------------------------------
    local function PaintTrack(model)
        if model.title ~= shownTitle then
            shownTitle = model.title
            titleText:SetText(model.title)
        end
        if model.artist ~= shownArtist then
            shownArtist = model.artist
            artistText:SetText(model.artist)
        end
        -- The cover is a pre-existing file the companion rewrites; none means the quiet placeholder.
        if model.cover ~= shownCover then
            shownCover = model.cover
            if model.cover then
                cover:SetTexture(model.cover)
                cover:SetTexCoord(0, 1, 0, 1)
                local timing = Api().Timing -- the main addon's measuring recorder, when it is there
                if timing and timing.on then timing.NowTex() end
            end
            cover:SetShown(model.cover ~= nil)
            placeholder:SetShown(model.cover == nil)
        end
    end

    local function PaintBox(model)
        local row = model.next
        nextShown = row ~= nil
        if row then
            if row.title ~= shownNextTitle then
                shownNextTitle = row.title
                nextTitle:SetText(row.title)
            end
            if row.artist ~= shownNextArtist then
                shownNextArtist = row.artist
                nextArtist:SetText(row.artist)
            end
        end
        ApplyBox()
    end

    local function Paint(changed, state)
        local track = changed == nil or Touches(changed, TRACK_KEYS)
        local boxKeys = changed == nil or Touches(changed, BOX_KEYS)
        if not (track or boxKeys) then return end
        local model = Now.Model(state or Api().State.Get())
        if track then PaintTrack(model) end
        if boxKeys then PaintBox(model) end
    end

    -- The anchors may not have settled when the builder runs (a width of 0 lays nothing out);
    -- the frame's own size then tells when there is something to lay out, and only a changed size does.
    local laidW, laidH
    frame:SetScript("OnSizeChanged", function(_, width, height)
        if width == laidW and height == laidH then return end
        laidW, laidH = width, height
        Layout()
    end)

    Layout()
    return { frame = frame, Paint = Paint, Theme = Theme, Layout = Layout }
end

ns.RightPanel.Register("now", Build)
