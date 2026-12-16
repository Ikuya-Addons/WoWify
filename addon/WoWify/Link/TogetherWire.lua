local _, ns = ...

-- Listen Along, bound to the game: creates the one live Together session with
-- real dependencies (the addon-message API, the clock, the ignore list, the
-- player's own state and controls, the saved variables) and everything around
-- it that is not the session's own logic: the invite prompt, the chat lines,
-- the lock on a listener's player and the /wowify commands.
--
-- Costs nothing while idle: the session ticks twice a second only while there
-- is a session or an invite waiting, and the one event frame sees only addon
-- messages of the two prefixes.
--
-- AN INVITE IS SHOWN TWICE, both only to the invited player: the invite window,
-- and one line the addon prints in that player's own chat frame with a link to
-- join. Nothing is written into a chat that anyone else reads.
--
-- NAMES. The game hands names with a realm when the player is from another
-- realm and without one for the same realm, and it is not documented what
-- Forever does (its UnitName second return is a surname, not a realm, so it is
-- not used). Every name from outside and our own are therefore brought to the
-- one form "Name-Realm" with the normalised realm of this character
-- (GetNormalizedRealmName), so the host's comparison of "who sent this" and a
-- whisper target mean the same player however the game spelled the name.

ns.Link = ns.Link or {}
local TogetherWire = {}
ns.Link.TogetherWire = TogetherWire

local TICK_SECONDS = 0.5

local PROMPT_WIDTH = 300
local PROMPT_TOP = 160
local PROMPT_BUTTON_WIDTH, PROMPT_BUTTON_HEIGHT = 104, 24

-- How tall the invite window is under a theme: its border, the header, the one
-- line of text and the row of buttons, with the theme's spacing between them. A
-- theme with a wide border (the gold dialog art) needs a taller window. Pure.
function TogetherWire.PromptHeight(theme, headerHeight)
    return 2 * theme.panelInset + headerHeight + 4 * theme.spacing + 2 * PROMPT_BUTTON_HEIGHT
end

local session       -- the live Together session, nil before Start
local ticker        -- the half-second tick, only while there is something to tick
local eventFrame
local reporter
local wlog = nil        -- the Together window's lines, see NewLog
local playerState   -- what the player UI reads, nil unless listening
local playerKey = ""
local promptFrame, promptText, promptShownFor

local function Together() return ns.Link.Together end

-- Counts for the debug command: what went out, what came in. Memory only.
local diag = { sent = 0, refused = 0, refusal = nil, heard = 0, last = nil }

-- ---------------------------------------------------------------------------
-- Names.

local realmCache

local function Realm()
    if realmCache then return realmCache end
    -- UNVERIFIED: on Forever, when GetNormalizedRealmName first answers after a
    -- load, and whether the sender of CHAT_MSG_ADDON carries this same realm form.
    local realm = GetNormalizedRealmName and GetNormalizedRealmName()
    if type(realm) ~= "string" or realm == "" then
        realm = GetRealmName and GetRealmName()
        if type(realm) == "string" then realm = (realm:gsub("[%s%-]", "")) end
    end
    if type(realm) == "string" and realm ~= "" then
        realmCache = realm
        return realm
    end
    return nil
end

-- "Name" becomes "Name-Realm" (this character's realm); a name that already has
-- a realm stays as it is.
function TogetherWire.NormalizeName(name)
    if type(name) ~= "string" or name == "" then return "" end
    if name:find("-", 1, true) then return name end
    local realm = Realm()
    return realm and (name .. "-" .. realm) or name
end

local function Me()
    return TogetherWire.NormalizeName(UnitName and UnitName("player") or "")
end

-- Whether `name` (as a session line spells it) is this player.
function TogetherWire.IsMe(name)
    local me = Me()
    return me ~= "" and type(name) == "string" and name:lower() == me:lower()
end

-- ---------------------------------------------------------------------------
-- The game, as the session wants it.

-- The send result is an Enum.SendAddonMessageResult (0 = Success); older
-- clients returned a boolean.
function TogetherWire.IsSendSuccess(result)
    if result == true then return true end
    local codes = Enum and Enum.SendAddonMessageResult
    return result == (codes and codes.Success or 0)
end

-- The game's own word for a send result ("AddOnMessageLockdown"), or the number.
local function ResultName(result)
    local codes = Enum and Enum.SendAddonMessageResult
    if type(codes) == "table" then
        for name, value in pairs(codes) do
            if value == result then return name end
        end
    end
    return tostring(result)
end

local function Send(prefix, text, chatType, target)
    local api = C_ChatInfo and C_ChatInfo.SendAddonMessage
    if not api then return false end
    -- The session says RAID for the group; the game falls back to PARTY outside a
    -- raid. An instance group (a queue, a battleground) is reached by INSTANCE_CHAT.
    -- UNVERIFIED: that Forever defines LE_PARTY_CATEGORY_INSTANCE; its value is 2.
    if chatType == "RAID" and IsInGroup and IsInGroup(LE_PARTY_CATEGORY_INSTANCE or 2) then
        chatType = "INSTANCE_CHAT"
    end
    local ok, result = pcall(api, prefix, text, chatType, target)
    local sent = ok and TogetherWire.IsSendSuccess(result)
    if sent then
        diag.sent = diag.sent + 1
    else
        diag.refused, diag.refusal = diag.refused + 1, chatType .. " " .. ResultName(result)
    end
    return sent
end

-- ---------------------------------------------------------------------------
-- The invite as a line in the invited player's own chat frame.

local LINK_PATTERN = "^addon:WoWify:join:(%w+)$"
local MAX_LINKS = 20

local linkInvites, linkOrder = {}, {} -- session id -> { host, carrier }, of the lines printed
local announcedSid                    -- the invite the chat frame was last told about
local lastLinkAt

-- The line, with the link. Pure.
function TogetherWire.InviteLine(host, sid)
    local L = ns.L
    local link = ("|cff71d5ff|Haddon:WoWify:join:%s|h%s|h|r"):format(sid, L.WOWIFY_TOGETHER_INVITE_LINK)
    return L.WOWIFY_TOGETHER_INVITE_LINE:format(tostring(host), link)
end

-- The session id a clicked link carries, or nil. Pure.
function TogetherWire.ParseInviteLink(link)
    if type(link) ~= "string" then return nil end
    return link:match(LINK_PATTERN)
end

local function IsIgnored(name)
    if not (C_FriendList and C_FriendList.IsIgnored) then return false end
    local ok, ignored = pcall(C_FriendList.IsIgnored, name)
    return ok and ignored == true
end

local function Plain(s)
    if type(s) ~= "string" then return s end
    return (s:gsub("||", "|")) -- State holds display text, with the escape character doubled
end

-- The player's own music as the session reads it. Pure.
function TogetherWire.PlayerSnapshot(state, position)
    if type(state) ~= "table" or state.connected ~= true then return {} end
    return {
        trackId = state.trackId, title = Plain(state.title), artist = Plain(state.artist),
        duration = state.duration, position = position or state.position or 0,
        playing = state.playing == true, canPlayTrack = state.canPlayTrack == true,
    }
end

local function Player()
    return TogetherWire.PlayerSnapshot(ns.State.Get(), ns.State.EffectivePosition())
end

-- The host's next songs, as the session wants them. Pure.
function TogetherWire.QueueSnapshot(rows)
    local out = {}
    for i, row in ipairs(rows or {}) do
        out[i] = { title = Plain(row.title), artist = Plain(row.artist) }
    end
    return out
end

local function Queue()
    return TogetherWire.QueueSnapshot(ns.State.Get().queue)
end

-- What the session asks of the player's own music, by its command names.
-- The kinds the session's own play and seek commands carry, so that leaving can
-- take back the ones the link has not shown yet (Session.Withdraw).
local KIND_PLAY, KIND_SEEK = "together-play", "together-seek"

local COMMANDS = {
    playTrack = function(c, a, b) return c.PlayTrack(a, b, KIND_PLAY) end,
    queueTrack = function(c, a) return c.QueueTrack(a) end,
    pause = function(c) return c.Pause() end,
    resume = function(c) return c.Play() end,
    next = function(c) return c.Next() end,
    previous = function(c) return c.Prev() end,
    seek = function(c, a) return c.Seek(a, KIND_SEEK) end,
}

function TogetherWire.Command(name, a, b)
    local controls = ns.Link.Controls
    local run = COMMANDS[name]
    if not (controls and run) then return false end
    return run(controls, a, b)
end

-- Takes back this session's play and seek commands that are not on the strip yet.
function TogetherWire.Withdraw()
    local link = ns.Link.Session
    if link and link.Withdraw then
        link.Withdraw(KIND_PLAY)
        link.Withdraw(KIND_SEEK)
    end
end

-- Whether this player is hosting a session now. Link/Session.lua asks, to keep the
-- queue fresh for the host's "Up next" while the Queue tab is not on screen.
function TogetherWire.IsHosting()
    return session ~= nil and session:IsHosting()
end

-- ---------------------------------------------------------------------------
-- What to say in the chat frame. Pure: Update(view) returns the new lines.

local END_REASON = {
    left = "WOWIFY_TOGETHER_END_LEFT", ended = "WOWIFY_TOGETHER_END_ENDED",
    removed = "WOWIFY_TOGETHER_END_REMOVED", full = "WOWIFY_TOGETHER_END_FULL",
    timeout = "WOWIFY_TOGETHER_END_TIMEOUT", unreachable = "WOWIFY_TOGETHER_END_UNREACHABLE",
}

function TogetherWire.NewReporter()
    local r = { role = "none", lastChat = 0 }

    local function Forget()
        r.known, r.seeded, r.waiting, r.unavailable, r.holding = {}, false, false, false, false
    end
    Forget()

    -- What changed since the last view, as events { kind, text, ... }. The kinds:
    -- start and end (the session began or finished), chat (from, body), join and
    -- leave (name), status (waiting, back, unavailable, holding).
    function r:Events(view)
        local L = ns.L
        local out = {}
        local function Add(kind, text, extra)
            local event = extra or {}
            event.kind, event.text = kind, text
            out[#out + 1] = event
        end
        if view.role ~= self.role then
            if view.role == "host" then
                Add("start", L.WOWIFY_TOGETHER_HOSTING)
            elseif view.role == "listener" then
                Add("start", L.WOWIFY_TOGETHER_LISTENING:format(view.host or ""))
            elseif self.role == "host" then
                Add("end", L.WOWIFY_TOGETHER_ENDED_HOST)
            else
                Add("end", L[END_REASON[view.endReason] or "WOWIFY_TOGETHER_END_ENDED"]:format(self.host or ""))
            end
            self.role, self.host = view.role, view.host
            Forget()
        end
        for _, line in ipairs(view.chat) do
            if line.id > self.lastChat then
                self.lastChat = line.id
                if line.mode then
                    -- A song request the host carried out: worded here, from our own texts.
                    local text = (line.mode == "n" and L.WOWIFY_TOGETHER_NOTE_PLAYED or L.WOWIFY_TOGETHER_NOTE_ADDED)
                        :format(line.from, line.text)
                    Add("note", text)
                else
                    -- Your own lines are "You", whatever your name.
                    local from = TogetherWire.IsMe(line.from) and L.WOWIFY_TOGETHER_YOU or line.from
                    Add("chat", L.WOWIFY_TOGETHER_CHAT:format(from, line.text), { from = from, body = line.text })
                end
            end
        end
        if view.role == "none" then return out end
        -- People coming and going. The list a newcomer first receives is taken in
        -- silently: it is not forty people arriving.
        if #view.people > 0 then
            local now = {}
            for _, person in ipairs(view.people) do
                if person.role ~= "host" then
                    now[person.name] = true
                    if self.seeded and not self.known[person.name] then
                        Add("join", L.WOWIFY_TOGETHER_JOINED:format(person.name), { name = person.name })
                    end
                end
            end
            if self.seeded then
                for name in pairs(self.known) do
                    if not now[name] then Add("leave", L.WOWIFY_TOGETHER_LEFT:format(name), { name = name }) end
                end
            end
            self.known, self.seeded = now, true
        end
        if view.waiting ~= self.waiting then
            self.waiting = view.waiting
            Add("status", (view.waiting and L.WOWIFY_TOGETHER_WAITING or L.WOWIFY_TOGETHER_BACK)
                :format(view.host or ""))
        end
        local unavailable = view.song ~= nil and view.song.unavailable == true
        if unavailable and not self.unavailable then Add("status", L.WOWIFY_TOGETHER_UNAVAILABLE) end
        self.unavailable = unavailable
        local holding = view.song ~= nil and view.song.holding == true
        if holding and not self.holding then Add("status", L.WOWIFY_TOGETHER_HOLDING) end
        self.holding = holding
        return out
    end

    -- The same, as the lines the chat frame gets.
    function r:Update(view)
        local lines = {}
        for i, event in ipairs(self:Events(view)) do lines[i] = event.text end
        return lines
    end

    return r
end

-- The lines /wowify together prints. Pure.
function TogetherWire.Describe(view)
    local L = ns.L
    if view.role == "none" then return { L.WOWIFY_TOGETHER_STATUS_IDLE } end
    local out = {}
    if view.role == "host" then
        out[#out + 1] = L.WOWIFY_TOGETHER_STATUS_HOST
    else
        out[#out + 1] = L.WOWIFY_TOGETHER_LISTENING:format(view.host or "")
    end
    out[#out + 1] = view.controlOn and L.WOWIFY_TOGETHER_STATUS_CONTROL_ON or L.WOWIFY_TOGETHER_STATUS_CONTROL_OFF
    if view.song and (view.song.title ~= "" or view.song.artist ~= "") then
        out[#out + 1] = L.WOWIFY_TOGETHER_STATUS_SONG:format(view.song.title, view.song.artist)
    end
    local names = {}
    for i, person in ipairs(view.people) do
        local note = {}
        if person.role == "host" then note[#note + 1] = L.WOWIFY_TOGETHER_ROLE_HOST end
        if person.role == "helper" then note[#note + 1] = L.WOWIFY_TOGETHER_ROLE_HELPER end
        if not person.hears then note[#note + 1] = L.WOWIFY_TOGETHER_NO_SOUND end
        names[i] = #note > 0 and ("%s (%s)"):format(person.name, table.concat(note, ", ")) or person.name
    end
    out[#out + 1] = L.WOWIFY_TOGETHER_STATUS_PEOPLE:format(#names, table.concat(names, ", "))
    return out
end

local function Say(text)
    print(ns.L.WOWIFY_TOGETHER_LINE:format(text))
end

-- ---------------------------------------------------------------------------
-- Where the lines go: the Together window while it is on screen, the chat frame
-- otherwise. Pure.

local MAX_LOG = 100
-- What the window shows while it is open instead of the chat frame: the chat, who
-- came and went, and how the session ended (which it shows above its start button).
local IN_WINDOW = { chat = true, note = true, join = true, leave = true, ["end"] = true }
-- What the window keeps as lines of its chat area.
local IN_LOG = { chat = true, note = true, join = true, leave = true }

-- Whether an event of this kind goes to the chat frame, given whether the window is
-- on screen.
function TogetherWire.ShouldPrint(kind, windowVisible)
    return not (windowVisible == true and IN_WINDOW[kind] == true)
end

-- The window's lines, oldest first. Each is { seq, kind, text, from, body, printed };
-- `printed` says the chat frame got it (the window was closed), and the window then
-- leaves it out, so no line is shown twice. A line the window was open for is never
-- printed. A session's lines start afresh when the next one begins.
function TogetherWire.NewLog()
    local log = { entries = {}, seq = 0, endLine = nil }

    log.gen = 0 -- counts the times the lines were thrown away, so a reader knows to start over

    function log:Clear()
        self.entries, self.endLine, self.gen = {}, nil, self.gen + 1
    end

    -- Takes in the events of one view and says the ones that are to be printed.
    function log:Deliver(events, windowVisible, say)
        for _, event in ipairs(events) do
            local toChat = TogetherWire.ShouldPrint(event.kind, windowVisible)
            if event.kind == "start" then
                self:Clear()
            elseif event.kind == "end" then
                self.endLine = { text = event.text, printed = toChat }
            elseif IN_LOG[event.kind] then
                self.seq = self.seq + 1
                local entries = self.entries
                entries[#entries + 1] = { seq = self.seq, kind = event.kind, text = event.text,
                    from = event.from, body = event.body, printed = toChat }
                if #entries > MAX_LOG then table.remove(entries, 1) end
            end
            if toChat then say(event.text) end
        end
    end

    -- The way the last session ended, unless the chat frame told it already.
    function log:EndText()
        local line = self.endLine
        return line and not line.printed and line.text or nil
    end

    return log
end

-- ---------------------------------------------------------------------------
-- The player's lock.

-- What the player UI reads while listening, or nil. Pure.
function TogetherWire.PlayerStateOf(view)
    if view.role ~= "listener" then return nil end
    return { listening = true, locked = view.locked == true, canControl = view.canControl == true, host = view.host }
end

function TogetherWire.PlayerState() return playerState end

-- ---------------------------------------------------------------------------
-- The invite prompt: a small window of the addon's own, not a StaticPopup (that
-- table is the game's, and writing to it is a global write).

-- Closing the prompt with its X answers it. Only that: the prompt is also hidden
-- when the game hides the whole UI (Alt+Z, a cinematic), which answers nothing.
local function DeclineFromClose()
    if session and session:View().invite then session:Decline() end
end

local function BuildPrompt()
    local L, W = ns.L, ns.Widgets
    promptFrame = W.CreatePanel(UIParent, { width = PROMPT_WIDTH })
    promptFrame:Hide() -- build every child while it is not on screen, as the player does
    promptFrame:SetFrameStrata("DIALOG")
    promptFrame:SetPoint("TOP", UIParent, "TOP", 0, -PROMPT_TOP)
    promptFrame:SetClampedToScreen(true)
    promptFrame:EnableMouse(true)
    local header = W.CreateHeader(promptFrame, L.WOWIFY_TOGETHER_PROMPT_TITLE)
    header.CloseButton:HookScript("OnClick", DeclineFromClose)
    -- The panel keeps its own theme handling; the layout below has a frame of its own.
    local body = CreateFrame("Frame", nil, promptFrame)
    body:SetAllPoints(promptFrame.Content)
    promptText = W.CreateLabel(body, "body")
    local accept = W.CreateIconButton(body, {
        icon = { glyph = L.WOWIFY_TOGETHER_ACCEPT }, tooltip = L.WOWIFY_TOGETHER_ACCEPT_TIP,
        onClick = function() if session then session:Accept() end end,
    })
    local decline = W.CreateIconButton(body, {
        icon = { glyph = L.WOWIFY_TOGETHER_DECLINE }, tooltip = L.WOWIFY_TOGETHER_DECLINE_TIP,
        onClick = function() if session then session:Decline() end end,
    })
    accept:SetSize(PROMPT_BUTTON_WIDTH, PROMPT_BUTTON_HEIGHT)
    decline:SetSize(PROMPT_BUTTON_WIDTH, PROMPT_BUTTON_HEIGHT)
    -- Placed under the header, inside the panel's content area, again on a theme
    -- change since the header height, spacing and insets are theme tokens.
    W.AttachThemeAutoRestyle(body, function(theme)
        local top = -(W.HeaderHeight(theme) + 2 * theme.spacing)
        promptFrame:SetHeight(TogetherWire.PromptHeight(theme, W.HeaderHeight(theme)))
        promptText:ClearAllPoints()
        promptText:SetPoint("TOPLEFT", promptFrame.Content, "TOPLEFT", theme.spacing, top)
        promptText:SetPoint("TOPRIGHT", promptFrame.Content, "TOPRIGHT", -theme.spacing, top)
        promptText:SetHeight(PROMPT_BUTTON_HEIGHT)
        accept:ClearAllPoints()
        accept:SetPoint("BOTTOMRIGHT", promptFrame.Content, "BOTTOM", -theme.spacing, theme.spacing)
        decline:ClearAllPoints()
        decline:SetPoint("BOTTOMLEFT", promptFrame.Content, "BOTTOM", theme.spacing, theme.spacing)
    end)
end

local function ShowPrompt(invite)
    if not promptFrame then
        if not (CreateFrame and ns.Widgets and ns.Widgets.CreatePanel and UIParent) then return end
        BuildPrompt()
    end
    if promptShownFor ~= invite.host then
        promptShownFor = invite.host
        promptText:SetTextTruncated(ns.L.WOWIFY_TOGETHER_PROMPT_TEXT:format(invite.host))
    end
    promptFrame:Show()
end

local function HidePrompt()
    promptShownFor = nil
    if promptFrame and promptFrame:IsShown() then promptFrame:Hide() end
end

-- ---------------------------------------------------------------------------
-- Keeping everything in step with the session.

-- Whether the half-second tick is needed: a session, an invite waiting, or messages
-- still queued (the last ones of a session that just ended). Pure.
function TogetherWire.WantsTicker(view, pending)
    return view.role ~= "none" or view.invite ~= nil or pending == true
end

local function SyncTicker(view)
    local active = TogetherWire.WantsTicker(view, session ~= nil and session:HasPending())
    if active and not ticker then
        ticker = C_Timer.NewTicker(TICK_SECONDS, function()
            if not session then return end
            session:Tick()
            -- Looked at after every tick, not only when the view changed: the queue
            -- empties without any change to the view.
            if session then SyncTicker(session:View()) end
        end)
    elseif not active and ticker then
        ticker:Cancel()
        ticker = nil
    end
end

local function Refresh(view)
    SyncTicker(view)

    local together = ns.Together
    local visible = together ~= nil and together.IsVisible ~= nil and together.IsVisible() == true
    wlog:Deliver(reporter:Events(view), visible, Say)

    local invite = view.invite
    if invite then
        ShowPrompt(invite)
        if invite.sid ~= announcedSid then
            announcedSid = invite.sid
            if not linkInvites[invite.sid] then
                linkOrder[#linkOrder + 1] = invite.sid
                if #linkOrder > MAX_LINKS then linkInvites[table.remove(linkOrder, 1)] = nil end
            end
            linkInvites[invite.sid] = { host = invite.host, carrier = invite.carrier }
            Say(TogetherWire.InviteLine(invite.host, invite.sid))
        end
    else
        announcedSid = nil
        HidePrompt()
    end

    playerState = TogetherWire.PlayerStateOf(view)
    local key = playerState
        and ("%s|%s|%s"):format(tostring(playerState.locked), tostring(playerState.canControl),
            tostring(playerState.host)) or ""
    if key ~= playerKey then
        playerKey = key
        if ns.Player and ns.Player.Refresh then ns.Player.Refresh() end
        if ns.Views and ns.Views.Refresh then ns.Views.Refresh() end
    end

    if ns.Together and ns.Together.Refresh then ns.Together.Refresh(view) end
end

local function OnChanged()
    if session then Refresh(session:View()) end
end

local function SavedRecord()
    return type(ns.db) == "table" and ns.db.together or nil
end

local function Save(record)
    if type(ns.db) == "table" then ns.db.together = record end
end

local handlers = {}

function handlers.CHAT_MSG_ADDON(prefix, text, channel, sender)
    local T = Together()
    if (prefix ~= T.PREFIX_SYNC and prefix ~= T.PREFIX_CHAT) or not session then return end
    diag.heard, diag.last = diag.heard + 1, tostring(channel) .. " " .. tostring(sender)
    session:OnMessage(prefix, text, channel, TogetherWire.NormalizeName(sender))
end

-- A click on the link of an invite line accepts that invite. One whose window has
-- timed out meanwhile is taken as if it had just come.
function TogetherWire.JoinFromLink(sid)
    local known = linkInvites[sid]
    if not (session and known) then
        Say(ns.L.WOWIFY_TOGETHER_WHY_NO_INVITE)
        return false
    end
    session:OnInviteAgain(sid, known.host, known.carrier)
    local invite = session:View().invite
    if not (invite and invite.sid == sid) then
        Say(ns.L.WOWIFY_TOGETHER_WHY_NO_INVITE)
        return false
    end
    local ok, why = session:Accept()
    if not ok then Say(TogetherWire.ReasonText(why)) end
    return ok == true
end

local function OnLink(link)
    local sid = TogetherWire.ParseInviteLink(link)
    if not sid then return end
    -- The game may tell a click both ways below: once is enough.
    local t = GetTime()
    if lastLinkAt == t then return end
    lastLinkAt = t
    TogetherWire.JoinFromLink(sid)
end

local linkHooked = false

local function HookLink()
    if linkHooked then return end
    linkHooked = true
    -- UNVERIFIED: in game, that Forever passes a click on an "addon:" link to the
    -- "SetItemRef" callback, as the mainline client does. The invite window and
    -- /wowify accept answer the same invite without the link.
    if EventRegistry and EventRegistry.RegisterCallback then
        pcall(EventRegistry.RegisterCallback, EventRegistry, "SetItemRef",
            function(_, link) OnLink(link) end, TogetherWire)
    end
    if SetItemRef and hooksecurefunc then
        pcall(hooksecurefunc, "SetItemRef", OnLink)
    end
end

-- Starts the session (once), resuming a saved one from a recent reload.
function TogetherWire.Start()
    if session then return session end
    local T = Together()
    if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
        pcall(C_ChatInfo.RegisterAddonMessagePrefix, T.PREFIX_SYNC)
        pcall(C_ChatInfo.RegisterAddonMessagePrefix, T.PREFIX_CHAT)
    end
    if not eventFrame then
        eventFrame = CreateFrame("Frame")
        eventFrame:SetScript("OnEvent", function(_, event, ...)
            local handler = handlers[event]
            if handler then handler(...) end
        end)
        ns.RegisterEvents(eventFrame, handlers)
    end
    HookLink()
    reporter = TogetherWire.NewReporter()
    wlog = TogetherWire.NewLog()
    playerState, playerKey = nil, ""
    local created = T.New({
        send = Send,
        now = GetTime,
        serverTime = GetServerTime,
        me = Me,
        isIgnored = IsIgnored,
        player = Player,
        queue = Queue,
        command = TogetherWire.Command,
        withdraw = TogetherWire.Withdraw,
        changed = OnChanged,
        save = Save,
        invitesEnabled = function() return type(ns.db) ~= "table" or ns.db.togetherInvites ~= false end,
    }, SavedRecord())
    session = created
    OnChanged() -- the session's own first report came before `session` was set
    return session
end

function TogetherWire.Stop()
    if ticker then ticker:Cancel() end
    ticker, session, playerState, playerKey = nil, nil, nil, ""
    HidePrompt()
end

-- One line for the debug command: messages sent and refused, messages heard, and why
-- the last invite was not shown.
function TogetherWire.DebugLine()
    return ns.L.WOWIFY_TOGETHER_DEBUG:format(tostring(Me()), tostring(session ~= nil), diag.sent, diag.refused,
        diag.refusal or "-", diag.heard, diag.last or "-", session and session.inviteDrop or "-")
end

-- The one live session, or nil before Start.
function TogetherWire.Session() return session end

-- This player's name as the session knows it ("Name-Realm"), and this
-- character's realm, for the window to tell its own entry from the others and to
-- leave its own realm off names.
function TogetherWire.Me() return Me() end
function TogetherWire.MyRealm() return Realm() end

-- The window's chat lines (see NewLog), and the sentence for how the last
-- session ended while the chat frame has not told it. Empty before Start.
function TogetherWire.WindowLines() return wlog and wlog.entries or {} end
function TogetherWire.EndText() return wlog and wlog:EndText() or nil end
function TogetherWire.WindowGeneration() return wlog and wlog.gen or 0 end

-- ---------------------------------------------------------------------------
-- /wowify host | invite | end | leave | say | control | together | accept | decline

local WHY = {
    busy = "WOWIFY_TOGETHER_WHY_BUSY", notHost = "WOWIFY_TOGETHER_WHY_NOT_HOST",
    invalid = "WOWIFY_TOGETHER_WHY_INVALID", unknown = "WOWIFY_TOGETHER_WHY_UNKNOWN",
    noInvite = "WOWIFY_TOGETHER_WHY_NO_INVITE", notListening = "WOWIFY_TOGETHER_WHY_NOT_LISTENING",
    notInSession = "WOWIFY_TOGETHER_WHY_NOT_IN_SESSION", empty = "WOWIFY_TOGETHER_WHY_EMPTY",
    notAllowed = "WOWIFY_TOGETHER_WHY_NOT_ALLOWED", locked = "WOWIFY_TOGETHER_WHY_LOCKED",
    cannotPlay = "WOWIFY_TOGETHER_WHY_CANNOT_PLAY", ignored = "WOWIFY_TOGETHER_WHY_IGNORED",
    rate = "WOWIFY_TOGETHER_WHY_RATE", notConnected = "WOWIFY_TOGETHER_WHY_NOT_CONNECTED",
}

-- The sentence for a reason key the session returned.
function TogetherWire.ReasonText(why)
    local key = WHY[why]
    return key and ns.L[key] or ns.L.WOWIFY_TOGETHER_WHY_INVALID
end

local function Report(ok, why)
    if not ok then Say(TogetherWire.ReasonText(why)) end
end

-- Invites the group, the guild or the player `name`. Returns whether it worked
-- and the sentence to tell the user either way (the slash command and the window
-- say the same thing).
function TogetherWire.DoInvite(target, name)
    local L = ns.L
    if not session then return false, L.WOWIFY_TOGETHER_NOT_RUNNING end
    local ok, why, done
    local refusedBefore = diag.refused
    if target == "group" then
        if IsInGroup and not IsInGroup() then return false, L.WOWIFY_TOGETHER_NOT_IN_GROUP end
        ok, why = session:Invite("group")
        done = L.WOWIFY_TOGETHER_INVITED_GROUP
    elseif target == "guild" then
        if IsInGuild and not IsInGuild() then return false, L.WOWIFY_TOGETHER_NOT_IN_GUILD end
        ok, why = session:Invite("guild")
        done = L.WOWIFY_TOGETHER_INVITED_GUILD
    else
        -- The name as it was typed: the game knows how it spells its players (a
        -- surname, a realm), and a realm added here could be the wrong one.
        name = (tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", ""))
        ok, why = session:Invite("player", name)
        done = L.WOWIFY_TOGETHER_INVITED_PLAYER:format(name)
    end
    if not ok then return false, TogetherWire.ReasonText(why) end
    if diag.refused > refusedBefore then
        -- Say what the game answered instead of "invited".
        return false, L.WOWIFY_TOGETHER_INVITE_REFUSED:format(diag.refusal or "?")
    end
    return true, done
end

local COMMAND_NAMES = {
    host = true, invite = true, ["end"] = true, leave = true, say = true, control = true,
    together = true, accept = true, decline = true,
}

-- Handles a /wowify subcommand; false when it is not one of ours.
function TogetherWire.HandleSlash(command, rest)
    if not COMMAND_NAMES[command] then return false end
    local L = ns.L
    if not session then
        Say(L.WOWIFY_TOGETHER_NOT_RUNNING)
        return true
    end
    rest = rest or ""
    if command == "host" then
        Report(session:Host())
    elseif command == "invite" then
        local target = rest:lower()
        if rest == "" then
            Say(L.WOWIFY_TOGETHER_INVITE_USAGE)
        elseif target == "group" or target == "guild" then
            Say(select(2, TogetherWire.DoInvite(target)))
        else
            Say(select(2, TogetherWire.DoInvite("player", rest)))
        end
    elseif command == "end" then
        Report(session:End())
    elseif command == "leave" then
        Report(session:Leave())
    elseif command == "say" then
        if rest == "" then Say(L.WOWIFY_TOGETHER_SAY_USAGE) else Report(session:Say(rest)) end
    elseif command == "control" then
        local word = rest:lower()
        if word ~= "on" and word ~= "off" then
            Say(L.WOWIFY_TOGETHER_CONTROL_USAGE)
        else
            local ok, why = session:SetControl(word == "on")
            if ok then
                Say(word == "on" and L.WOWIFY_TOGETHER_CONTROL_ON or L.WOWIFY_TOGETHER_CONTROL_OFF)
            else
                Report(ok, why)
            end
        end
    elseif command == "together" then
        for _, line in ipairs(TogetherWire.Describe(session:View())) do Say(line) end
    elseif command == "accept" then
        Report(session:Accept())
    elseif command == "decline" then
        Report(session:Decline())
    end
    return true
end
