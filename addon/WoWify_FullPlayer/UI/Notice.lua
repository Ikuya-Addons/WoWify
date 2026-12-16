local _, ns = ...

-- UI/Notice.lua -- the full player's quiet notice line: one thin strip over the top of
-- the page, under the top bar, saying that a budget is running low. Two things can be
-- said, each once per game session: the link's slots (a game restart frees them) and
-- the cover picture files (a /reload frees them). A message stays until the player
-- dismisses it, and a second one waits for the first.
--
-- The check runs on one 30 second ticker that exists only while the window is shown
-- (a holder frame that follows the window's visibility), plus one check on show.
-- Nothing runs while the window is hidden. The notice offers no button that reloads:
-- ReloadUI() is protected on this client, the text only tells the player to type /reload.
--
-- Controller operation is a recorded exclusion for this window: no PAD handling.
--
-- Widget calls (checked against the wiki pages for Forever, not run in game):
-- C_Timer.NewTicker(seconds, callback) and C_Timer.NewTimer(seconds, callback) return a
-- handle with :Cancel() (the timer times a sentence from Notice.Say);
-- Frame:SetFrameLevel, FontString:SetJustifyH and :SetWordWrap.

local Notice = {}
ns.Notice = Notice

local CHECK_SECONDS = 30
local SENTENCE_SECONDS = 4 -- how long a sentence from Say stays
local HEIGHT = 28
local DROP = 0 -- the strip's top to the page's top
local BELOW = 8 -- the gap between the strip and the page panel it pushes down
local PAD = 10 -- the strip's edge to its text
local BUTTON = 20
local LEVEL = 40 -- above the page panel and its overlay

-- What can be said, in the order it is checked.
local MESSAGES = {
    slots = "FULLPLAYER_NOTICE_SLOTS",
    art = "FULLPLAYER_NOTICE_COVERS",
}

-- Per game session, not saved: a /reload starts these over, which is right for the
-- covers and at worst repeats the slot notice once.
local warnedSlots, warnedArt = false, false
local queue = {} -- keys waiting for the one on show to be dismissed
local current -- the key on show, or nil

-- Replaced as a whole by every Build.
local holder, strip, label, dismiss
local ticker
local sentence -- the text of a ready sentence on show, or nil
local sentenceTimer

local function Api() return ns.api end

local function CancelSentenceTimer()
    if sentenceTimer then
        sentenceTimer:Cancel()
        sentenceTimer = nil
    end
end

local function CancelTicker()
    if ticker then
        ticker:Cancel()
        ticker = nil
    end
end

-- The page panel makes room for the strip while it shows, so no title is covered.
local function Reserve(on)
    local page = ns.Page
    if page and page.SetTopInset then page.SetTopInset(on and (DROP + HEIGHT + BELOW) or 0) end
end

-- Puts the next waiting message on show when none is.
local function Pump()
    if not strip or current or sentence or #queue == 0 then return end
    current = table.remove(queue, 1)
    label:SetText(ns.L[MESSAGES[current]])
    strip:Show()
    Reserve(true)
end

-- Takes the sentence off the strip and lets a waiting warning through.
local function EndSentence()
    CancelSentenceTimer()
    sentence = nil
    if strip then strip:Hide() end
    Reserve(false)
    Pump()
end

-- Notice.Say(text): shows a ready sentence in the strip for SENTENCE_SECONDS. A newer sentence
-- replaces it and restarts the time. A warning on show goes back to the head of the waiting
-- ones and shows again after the sentence, so none is lost. Does nothing before the strip
-- is built.
function Notice.Say(text)
    if not strip or type(text) ~= "string" then return end
    if current then
        table.insert(queue, 1, current)
        current = nil
    end
    CancelSentenceTimer()
    sentence = text
    label:SetText(text)
    strip:Show()
    Reserve(true)
    sentenceTimer = C_Timer.NewTimer(SENTENCE_SECONDS, function()
        sentenceTimer = nil
        EndSentence()
    end)
end

local function Enqueue(key)
    queue[#queue + 1] = key
end

local function Dismiss()
    CancelSentenceTimer()
    sentence = nil
    current = nil
    if strip then strip:Hide() end
    Reserve(false)
    Pump()
end

-- Notice.Check(): asks both budgets and shows what is newly due. No table is made
-- unless a warning is.
function Notice.Check()
    if not strip then return end
    local api = Api()
    local link = api.Link
    local session, protocol = link and link.Session, link and link.Protocol
    local due
    if session and protocol and session.SlotsUsed then
        due, warnedSlots = ns.Budget.Check(session.SlotsUsed(), protocol.POOL_SIZE, warnedSlots)
        if due then Enqueue("slots") end
    end
    local browser = api.Browser
    if browser and browser.ArtFilesUsed and protocol then
        due, warnedArt = ns.Budget.Check(browser.ArtFilesUsed(), protocol.ART_FILES, warnedArt)
        if due then Enqueue("art") end
    end
    Pump()
end

-- Notice.Current() -> the key of the message on show ("slots" or "art"), or nil.
function Notice.Current() return current end

local function StartTicker()
    CancelTicker() -- never two
    ticker = C_Timer.NewTicker(CHECK_SECONDS, Notice.Check)
    Notice.Check()
end

function Notice.Build(regions)
    CancelTicker() -- a ticker of an earlier build must not outlive its frame
    CancelSentenceTimer() -- nor a sentence's timer: the sentence belongs to the frame that is gone
    sentence = nil
    local L = ns.L
    local page = regions.page
    local window = regions.top and regions.top.GetParent and regions.top:GetParent() or page
    if not window or window == regions.top then window = page end

    -- The holder is always "shown", so its OnShow and OnHide are the window's.
    holder = CreateFrame("Frame", nil, window)
    holder:SetSize(1, 1)
    holder:SetPoint("TOPLEFT", page, "TOPLEFT", 0, 0)
    holder:SetScript("OnShow", StartTicker)
    holder:SetScript("OnHide", function()
        CancelTicker()
        -- A sentence is not carried over a closed window; a warning waits and shows on the next show.
        if sentence then
            CancelSentenceTimer()
            sentence = nil
            strip:Hide()
            Reserve(false)
        end
    end)

    strip = CreateFrame("Frame", nil, holder)
    strip:SetHeight(HEIGHT)
    strip:SetPoint("TOPLEFT", page, "TOPLEFT", ns.Window.GAP or 0, -DROP)
    strip:SetPoint("TOPRIGHT", page, "TOPRIGHT", 0, -DROP)
    local level = window.GetFrameLevel and window:GetFrameLevel()
    if type(level) == "number" then strip:SetFrameLevel(level + LEVEL) end
    strip:EnableMouse(true) -- so a click on the line does not reach the page below it

    dismiss = Api().Widgets.CreateIconButton(strip, {
        icon = { texture = (ns.Skin.Icon("x")) },
        tooltip = L.FULLPLAYER_NOTICE_DISMISS,
        tooltipAnchor = "ANCHOR_BOTTOM",
        size = BUTTON,
        iconSize = BUTTON - 8,
        onClick = Dismiss,
    })
    ns.Skin.SetIcon(dismiss.Icon, "x")
    dismiss:SetPoint("RIGHT", strip, "RIGHT", -4, 0)

    label = strip:CreateFontString(nil, "OVERLAY")
    -- A font before any text: the client refuses SetText on a font string with none.
    ns.Skin.Font(label, "body")
    label:SetPoint("LEFT", strip, "LEFT", PAD, 0)
    label:SetPoint("RIGHT", dismiss, "LEFT", -PAD, 0)
    label:SetJustifyH("LEFT")
    label:SetWordWrap(false)

    strip:Hide()
    -- What was on show belongs to the frame that is gone: show it again on this one.
    if current then
        table.insert(queue, 1, current)
        current = nil
        Pump()
    end
    if holder:IsVisible() then StartTicker() end
end

function Notice.Theme(theme)
    if not strip then return end
    local colours = ns.Skin.Colours(theme)
    ns.Skin.ApplyRound(strip, colours.raised)
    ns.Skin.Font(label, "body")
    local t = colours.text
    label:SetTextColor(t.r, t.g, t.b, t.a)
end

ns.Window.OnBuild(Notice.Build)
ns.Window.OnTheme(Notice.Theme)
