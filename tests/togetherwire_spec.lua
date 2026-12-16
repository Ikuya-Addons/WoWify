-- tests/togetherwire_spec.lua -- spec for addon/WoWify/Link/TogetherWire.lua:
-- the Listen Along session bound to the game, against stubs of the game's
-- addon-message API, clock, ignore list and the player's controls. The invite
-- prompt is a frame tree and is checked in the simulator, not here.

local SEP = "\31"

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)), 2)
    end
end

local function assertTrue(value, message)
    if not value then error(message or "expected a true value", 2) end
end

local ID = "4uLU6hMCjMI75M1A2tKUQC"
local SAVED_GLOBALS = { "C_ChatInfo", "C_FriendList", "UnitName", "GetNormalizedRealmName", "GetRealmName",
    "GetServerTime", "IsInGroup", "IsInGuild", "Enum", "print", "UIParent", "C_Timer", "IsInRaid",
    "ChatFrame_AddMessageEventFilter", "ChatFrameUtil", "SetItemRef", "EventRegistry", "issecretvalue" }

local env, printed
local originals = {}

-- A fresh addon namespace with the real Together and TogetherWire, and a fake
-- game around them.
local function Load(opts)
    opts = opts or {}
    WowStub.Reset()
    WowStub.SetTime(100)
    if not originals.saved then
        originals.saved = true
        for _, name in ipairs(SAVED_GLOBALS) do originals[name] = _G[name] end
        originals.CreateFrame = _G.CreateFrame
    end
    env = { frames = {}, sent = {}, prefixes = {}, cmds = {}, tickers = 0, cancelled = 0, ignored = {}, result = 0,
        group = true, instanceGroup = false, guild = true, refreshes = 0, chat = {}, filters = {}, raid = false }
    _G.IsInRaid = function() return env.raid end
    _G.ChatFrameUtil, _G.SetItemRef, _G.EventRegistry, _G.issecretvalue = nil, nil, nil, nil
    _G.ChatFrame_AddMessageEventFilter = function(event, fn) env.filters[event] = fn end
    printed = {}
    _G.print = function(s) printed[#printed + 1] = s end
    _G.UnitName = function() return "Me" end
    _G.GetNormalizedRealmName = function() return "Realm" end
    _G.GetRealmName = function() return "Realm" end
    _G.GetServerTime = function() return 1700000000 + math.floor(GetTime()) end
    _G.IsInGroup = function(kind)
        if kind ~= nil then return env.instanceGroup end
        return env.group
    end
    _G.IsInGuild = function() return env.guild end
    if opts.noEnum then
        _G.Enum = nil
    else
        _G.Enum = { SendAddonMessageResult = { Success = 0, AddonMessageThrottle = 3 } }
    end
    _G.C_ChatInfo = {
        RegisterAddonMessagePrefix = function(prefix) env.prefixes[#env.prefixes + 1] = prefix return 0 end,
        SendAddonMessage = function(prefix, text, chatType, target)
            env.sent[#env.sent + 1] = { prefix = prefix, text = text, chatType = chatType, target = target }
            return env.result
        end,
    }
    if not opts.noChat then
        _G.C_ChatInfo.SendChatMessage = function(text, chatType, _, target)
            env.chat[#env.chat + 1] = { text = text, chatType = chatType, target = target }
        end
    end
    _G.C_FriendList = { IsIgnored = function(name) return env.ignored[name] == true end }
    local realTimer = originals.C_Timer
    _G.CreateFrame = function(...)
        local frame = originals.CreateFrame(...)
        env.frames[#env.frames + 1] = frame
        return frame
    end
    _G.C_Timer = {
        After = realTimer.After,
        NewTicker = function(seconds, fn)
            env.tickers = env.tickers + 1
            local handle = realTimer.NewTicker(seconds, fn)
            return { Cancel = function() env.cancelled = env.cancelled + 1 handle:Cancel() end }
        end,
    }
    local ns = { Link = {}, db = opts.db or {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "State.lua"))("WoWify", ns)
    assert(loadfile(base .. "Locales/enUS.lua"))("WoWify", ns)
    ns.RegisterEvents = function(frame, handlers)
        for event in pairs(handlers) do pcall(frame.RegisterEvent, frame, event) end
    end
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Together.lua"))("WoWify", ns)
    ns.Link.Controls = setmetatable({}, { __index = function(_, name)
        return function(...)
            env.cmds[#env.cmds + 1] = { name, ... }
            return true
        end
    end })
    ns.Player = { Refresh = function() env.refreshes = env.refreshes + 1 end }
    assert(loadfile(base .. "Link/TogetherWire.lua"))("WoWify", ns)
    return ns, ns.Link.TogetherWire
end

local function Cleanup()
    for _, name in ipairs(SAVED_GLOBALS) do _G[name] = originals[name] end
    _G.CreateFrame = originals.CreateFrame
end

local function Raw(kind, sid, ...) return table.concat({ "1", kind, sid, ... }, SEP) end

-- The frame Start made, and the game delivering an addon message to it.
local function Deliver(ns, prefix, text, channel, sender)
    local frame
    for _, f in ipairs(env.frames) do
        if f.events and f.events.CHAT_MSG_ADDON then frame = f end
    end
    assert(frame, "no frame listens for addon messages")
    frame.scripts.OnEvent(frame, "CHAT_MSG_ADDON", prefix, text, channel, sender)
    return ns
end

local function Step(seconds) WowStub.AdvanceTime(seconds) end

test("wire: names get the realm once, and keep one they have", function()
    local _, W = Load()
    assertEqual(W.NormalizeName("Ann"), "Ann-Realm")
    assertEqual(W.NormalizeName("Ann-Other"), "Ann-Other")
    assertEqual(W.NormalizeName(""), "")
    assertEqual(W.NormalizeName(nil), "")
    Cleanup()
    local _, W2 = Load()
    _G.GetNormalizedRealmName = nil
    _G.GetRealmName = function() return "Twilight's Hammer" end
    assertEqual(W2.NormalizeName("Ann"), "Ann-Twilight'sHammer", "the spaces of the plain realm name go")
    Cleanup()
    local _, W3 = Load()
    _G.GetNormalizedRealmName = function() return nil end
    _G.GetRealmName = function() return nil end
    assertEqual(W3.NormalizeName("Ann"), "Ann", "no realm known: the name as it is")
    Cleanup()
end)

test("wire: a send counts only a Success result, and a boolean true from an older game", function()
    local _, W = Load()
    assertEqual(W.IsSendSuccess(0), true)
    assertEqual(W.IsSendSuccess(true), true)
    assertEqual(W.IsSendSuccess(3), false, "throttled")
    assertEqual(W.IsSendSuccess(11), false, "lockdown")
    assertEqual(W.IsSendSuccess(false), false)
    assertEqual(W.IsSendSuccess(nil), false)
    Cleanup()
    local _, W2 = Load({ noEnum = true })
    assertEqual(W2.IsSendSuccess(0), true, "without the enum, 0 is success")
    assertEqual(W2.IsSendSuccess(1), false)
    Cleanup()
end)

test("wire: start registers both prefixes, the event and same-realm senders", function()
    local ns, W = Load()
    W.Start()
    assertEqual(env.prefixes[1], "WoWifySync")
    assertEqual(env.prefixes[2], "WoWifyChat")
    local session = W.Session()
    assertTrue(session ~= nil)
    -- An invite from "Host" (same realm) names "Host-Realm" in its body.
    Deliver(ns, "WoWifySync", Raw("invite", "sid12345", "Host-Realm", ""), "WHISPER", "Host")
    assertEqual(session:View().invite.host, "Host-Realm")
    -- Other prefixes are not ours.
    local before = #printed
    Deliver(ns, "SomethingElse", Raw("invite", "sid12345", "Evil-Realm", ""), "WHISPER", "Evil")
    assertEqual(session:View().invite.host, "Host-Realm")
    assertEqual(#printed, before)
    W.Stop()
    Cleanup()
end)

test("wire: the tick runs only while there is a session or an invite", function()
    local ns, W = Load()
    W.Start()
    Step(5)
    assertEqual(env.tickers, 0, "idle: no ticker")
    Deliver(ns, "WoWifySync", Raw("invite", "sid12345", "Host-Realm", ""), "WHISPER", "Host-Realm")
    assertEqual(env.tickers, 1, "an invite starts it")
    assertEqual(W.Session():Decline(), true)
    assertEqual(env.cancelled, 1, "the answer stops it")
    Deliver(ns, "WoWifySync", Raw("invite", "sid99999", "Host-Realm", ""), "WHISPER", "Other-Realm")
    assertEqual(W.Session():View().invite.host, "Other-Realm", "the host is whoever the game says sent it")
    assertEqual(W.Session():Decline(), true)
    assertEqual(env.cancelled, 2)
    assertEqual(W.Session():Host(), true)
    assertEqual(env.tickers, 3, "hosting starts it")
    assertEqual(W.Session():End(), true)
    assertEqual(env.cancelled, 3)
    -- An invite nobody answers goes away on its own, and the tick with it.
    Deliver(ns, "WoWifySync", Raw("invite", "sid55555", "Late-Realm", ""), "WHISPER", "Late-Realm")
    assertEqual(env.tickers, 4)
    Step(61)
    assertEqual(W.Session():View().invite, nil)
    assertEqual(env.cancelled, 4)
    W.Stop()
    Cleanup()
end)

test("wire: invites can be turned off in the settings", function()
    local ns, W = Load({ db = { togetherInvites = false } })
    W.Start()
    Deliver(ns, "WoWifySync", Raw("invite", "sid12345", "Host-Realm", ""), "WHISPER", "Host-Realm")
    assertEqual(W.Session():View().invite, nil)
    ns.db.togetherInvites = nil
    Deliver(ns, "WoWifySync", Raw("invite", "sid12345", "Host-Realm", ""), "WHISPER", "Host-Realm")
    assertEqual(W.Session():View().invite.host, "Host-Realm", "on unless false")
    W.Stop()
    Cleanup()
end)

test("wire: an ignored sender's invite is dropped", function()
    local ns, W = Load()
    W.Start()
    env.ignored["Host-Realm"] = true
    Deliver(ns, "WoWifySync", Raw("invite", "sid12345", "Host-Realm", ""), "WHISPER", "Host")
    assertEqual(W.Session():View().invite, nil)
    W.Stop()
    Cleanup()
end)

test("wire: the host announces what the player plays, and the record survives a restart of the module", function()
    local ns, W = Load()
    ns.State.Set({ connected = true, trackId = ID, title = "A|Song", artist = "Art", duration = 200,
        position = 30, positionAt = 100, playing = true, canPlayTrack = true })
    W.Start()
    local session = W.Session()
    assertEqual(session:Host(), true)
    local song = session:View().song
    assertEqual(song.trackId, ID)
    assertEqual(song.title, "A||Song", "the title is shown escaped once, not twice")
    assertEqual(ns.db.together.kind, "host", "saved in the one saved table")
    local sid = ns.db.together.sid
    -- Messages go out through the addon API, a minute of them on the right prefix.
    assertTrue(#env.sent == 0 or env.sent[1].prefix == "WoWifySync" or env.sent[1].prefix == "WoWifyChat")
    W.Stop()
    local db = ns.db
    local ns2, W2 = Load({ db = db })
    ns2.State.Set({ connected = true, trackId = ID, title = "A", artist = "B", duration = 200, position = 1,
        positionAt = 100, playing = true, canPlayTrack = true })
    W2.Start()
    assertEqual(W2.Session():View().role, "host", "resumed")
    assertEqual(db.together.sid, sid, "the same session")
    W2.Stop()
    Cleanup()
end)

test("wire: a send refused leaves it queued, and the group carrier follows an instance group", function()
    local _, W = Load()
    W.Start()
    local s = W.Session()
    s:Host()
    env.result = 3
    s:Invite("group")
    local refused = #env.sent
    assertTrue(refused >= 1, "tried")
    assertEqual(env.sent[#env.sent].chatType, "RAID", "the group")
    env.result = 0
    env.instanceGroup = true
    Step(1)
    local sentAfter = #env.sent
    assertTrue(sentAfter > refused, "retried")
    assertEqual(env.sent[#env.sent].chatType, "INSTANCE_CHAT", "an instance group has its own channel")
    W.Stop()
    Cleanup()
end)

test("wire: commands reach the player's controls by name", function()
    local _, W = Load()
    W.Command("playTrack", ID, 12.5)
    W.Command("queueTrack", ID)
    W.Command("pause")
    W.Command("resume")
    W.Command("next")
    W.Command("previous")
    W.Command("seek", 44)
    local names = {}
    for i, c in ipairs(env.cmds) do names[i] = c[1] end
    assertEqual(table.concat(names, ","), "PlayTrack,QueueTrack,Pause,Play,Next,Prev,Seek")
    assertEqual(env.cmds[1][2], ID)
    assertEqual(env.cmds[1][3], 12.5)
    assertEqual(env.cmds[7][2], 44)
    assertEqual(W.Command("explode"), false, "an unknown command does nothing")
    Cleanup()
end)

test("wire: a listener's lock is told to the player when it changes, not otherwise", function()
    local ns, W = Load()
    W.Start()
    local s = W.Session()
    Deliver(ns, "WoWifySync", Raw("invite", "sid12345", "Host-Realm", ""), "WHISPER", "Host-Realm")
    assertEqual(W.PlayerState(), nil, "nothing before accepting")
    assertEqual(s:Accept(), true)
    local state = W.PlayerState()
    assertEqual(state.listening, true)
    assertEqual(state.locked, true)
    assertEqual(state.canControl, false)
    assertEqual(state.host, "Host-Realm")
    local refreshes = env.refreshes
    assertTrue(refreshes >= 1, "the player redrew")
    Deliver(ns, "WoWifySync", Raw("sync", "sid12345", ID, "5.0", "1", "1700000100", "1", "5"), "WHISPER", "Host")
    assertEqual(W.PlayerState().canControl, true, "the host let listeners control")
    assertEqual(W.PlayerState().locked, false)
    assertEqual(env.refreshes, refreshes + 1)
    Deliver(ns, "WoWifySync", Raw("sync", "sid12345", ID, "6.0", "1", "1700000101", "1", "6"), "WHISPER", "Host")
    assertEqual(env.refreshes, refreshes + 1, "no change, no redraw")
    assertEqual(s:Leave(), true)
    assertEqual(W.PlayerState(), nil)
    assertEqual(env.refreshes, refreshes + 2)
    W.Stop()
    Cleanup()
end)

test("wire: a reporter prints each chat line, join, leave and ending once", function()
    local _, W = Load()
    local r = W.NewReporter()
    local function view(o)
        local v = { role = "host", host = "Me-Realm", people = {}, chat = {}, queue = {}, waiting = false }
        for k, x in pairs(o or {}) do v[k] = x end
        return v
    end
    local lines = r:Update(view())
    assertEqual(#lines, 1, "hosting")
    assertTrue(lines[1]:find("hosting", 1, true) ~= nil)
    -- The first list is taken in silently; later comings and goings are told.
    local people = { { name = "Me-Realm", role = "host", hears = true }, { name = "Ann-Realm", role = "listener" } }
    assertEqual(#r:Update(view({ people = people })), 0, "the first list is silent")
    people = { people[1], people[2], { name = "Bob-Realm", role = "listener" } }
    lines = r:Update(view({ people = people }))
    assertEqual(#lines, 1)
    assertTrue(lines[1]:find("Bob-Realm joined", 1, true) ~= nil)
    people = { people[1], people[3] }
    lines = r:Update(view({ people = people }))
    assertEqual(#lines, 1)
    assertTrue(lines[1]:find("Ann-Realm left", 1, true) ~= nil)
    -- Chat: only the lines not shown before, by number.
    local chat = { { id = 1, from = "Bob-Realm", text = "hi" }, { id = 2, from = "Me-Realm", text = "yo" } }
    lines = r:Update(view({ people = people, chat = chat }))
    assertEqual(#lines, 2)
    assertEqual(lines[1], "Bob-Realm: hi")
    assertEqual(#r:Update(view({ people = people, chat = chat })), 0, "nothing twice")
    chat = { chat[2], { id = 3, from = "Bob-Realm", text = "more" } }
    lines = r:Update(view({ people = people, chat = chat }))
    assertEqual(#lines, 1, "only the new one, though the first fell off")
    assertEqual(lines[1], "Bob-Realm: more")
    -- Ending.
    lines = r:Update(view({ role = "none", chat = chat }))
    assertEqual(#lines, 1)
    assertTrue(lines[1]:find("You ended", 1, true) ~= nil)

    local l = W.NewReporter()
    l:Update({ role = "listener", host = "Host-Realm", people = {}, chat = {}, waiting = false })
    lines = l:Update({ role = "listener", host = "Host-Realm", people = {}, chat = {}, waiting = true })
    assertTrue(lines[1]:find("Waiting to hear from Host-Realm", 1, true) ~= nil)
    lines = l:Update({ role = "listener", host = "Host-Realm", people = {}, chat = {}, waiting = false,
        song = { unavailable = true, title = "", artist = "" } })
    assertEqual(#lines, 2, "back in touch, and the song is not available")
    lines = l:Update({ role = "none", host = nil, people = {}, chat = {}, endReason = "timeout" })
    assertTrue(lines[1]:find("Lost contact with Host-Realm", 1, true) ~= nil)
    local m = W.NewReporter()
    m:Update({ role = "listener", host = "H-Realm", people = {}, chat = {} })
    lines = m:Update({ role = "none", people = {}, chat = {}, endReason = "removed" })
    assertTrue(lines[1]:find("removed", 1, true) ~= nil)
    Cleanup()
end)

test("wire: slash commands drive the session and answer through ns.L", function()
    local ns, W = Load()
    assertEqual(W.HandleSlash("demo", ""), false, "not ours")
    assertEqual(W.HandleSlash("host", ""), true)
    assertTrue(printed[#printed]:find("not running", 1, true) ~= nil, "before Start")
    W.Start()
    W.HandleSlash("host", "")
    assertEqual(W.Session():View().role, "host")
    printed = {}
    W.HandleSlash("host", "")
    assertEqual(printed[1], "[WoWify] You are already in a listen along.")
    W.HandleSlash("invite", "")
    assertEqual(printed[2], "[WoWify] Usage: /wowify invite group|guild|<name>")
    W.HandleSlash("invite", "Ann")
    assertEqual(printed[3], "[WoWify] Invited Ann.")
    env.group = false
    W.HandleSlash("invite", "group")
    assertEqual(printed[4], "[WoWify] You are not in a group.")
    env.group, env.guild = true, false
    W.HandleSlash("invite", "guild")
    assertEqual(printed[5], "[WoWify] You are not in a guild.")
    env.guild = true
    W.HandleSlash("invite", "GROUP")
    assertEqual(printed[6], "[WoWify] Invited your group.")
    W.HandleSlash("control", "maybe")
    assertEqual(printed[7], "[WoWify] Usage: /wowify control on|off")
    W.HandleSlash("control", "on")
    assertEqual(printed[8], "[WoWify] Listeners can now control the music.")
    assertEqual(W.Session():View().controlOn, true)
    W.HandleSlash("say", "hello there")
    assertEqual(W.Session():View().chat[1].text, "hello there")
    printed = {}
    W.HandleSlash("together", "")
    assertTrue(printed[1]:find("hosting", 1, true) ~= nil)
    assertTrue(printed[#printed]:find("People (1): Me-Realm (host)", 1, true) ~= nil, printed[#printed])
    W.HandleSlash("leave", "")
    assertEqual(printed[#printed], "[WoWify] You are not listening along.")
    W.HandleSlash("end", "")
    assertEqual(W.Session():View().role, "none")
    W.HandleSlash("accept", "")
    assertEqual(printed[#printed], "[WoWify] There is no invite to answer.")
    printed = {}
    W.HandleSlash("together", "")
    assertEqual(printed[1], "[WoWify] You are not in a listen along.")
    -- An invite is answered from the keyboard too.
    Deliver(ns, "WoWifySync", Raw("invite", "sid12345", "Host-Realm", ""), "WHISPER", "Host-Realm")
    W.HandleSlash("accept", "")
    assertEqual(W.Session():View().role, "listener")
    W.Stop()
    Cleanup()
end)

test("wire: the tick is wanted while there is a session, an invite or something still to send", function()
    local _, W = Load()
    assertEqual(W.WantsTicker({ role = "none" }, false), false)
    assertEqual(W.WantsTicker({ role = "host" }, false), true)
    assertEqual(W.WantsTicker({ role = "listener" }, false), true)
    assertEqual(W.WantsTicker({ role = "none", invite = { host = "H" } }, false), true)
    assertEqual(W.WantsTicker({ role = "none" }, true), true)
    Cleanup()
end)

test("wire: the tick goes on after the session is over until the queue is empty", function()
    local ns, W = Load()
    W.Start()
    Deliver(ns, "WoWifySync", Raw("invite", "sid12345", "Host-Realm", ""), "WHISPER", "Host-Realm")
    env.result = 3 -- the game refuses every send
    assertEqual(W.Session():Accept(), true)
    assertEqual(W.Session():Leave(), true)
    assertEqual(W.Session():View().role, "none")
    assertEqual(W.Session():HasPending(), true)
    local cancelled = env.cancelled
    Step(2)
    assertEqual(env.cancelled, cancelled, "the leave is still waiting, so the tick stays")
    env.result = 0
    Step(2)
    assertEqual(W.Session():HasPending(), false)
    assertEqual(env.cancelled, cancelled + 1, "sent, and the tick stops")
    W.Stop()
    Cleanup()
end)

test("wire: the reporter says once that it waits for the player to finish what it is playing", function()
    local _, W = Load()
    local r = W.NewReporter()
    local function view(holding)
        return { role = "listener", host = "H-Realm", people = {}, chat = {}, waiting = false,
            song = { holding = holding, title = "", artist = "" } }
    end
    r:Update(view(false))
    local lines = r:Update(view(true))
    assertEqual(#lines, 1)
    assertTrue(lines[1]:find("finish what it is playing", 1, true) ~= nil, lines[1])
    assertEqual(#r:Update(view(true)), 0, "once")
    assertEqual(#r:Update(view(false)), 0)
    assertEqual(#r:Update(view(true)), 1, "again at the next hold")
    Cleanup()
end)

test("wire: the reporter shows your own lines as You and a carried-out request as a note", function()
    local _, W = Load()
    local r = W.NewReporter()
    local view = { role = "host", host = "Me-Realm", people = {}, queue = {}, waiting = false, chat = {
        { id = 1, from = "Me-Realm", text = "yo" },
        { id = 2, from = "Bob-Realm", text = "Fresh", mode = "n" },
        { id = 3, from = "Ann-Realm", text = "Later", mode = "q" },
        { id = 4, from = "Ann-Realm", text = "hi" },
    } }
    local events = r:Events(view)
    assertEqual(events[2].kind, "chat")
    assertEqual(events[2].text, "You: yo")
    assertEqual(events[2].from, "You")
    assertEqual(events[3].kind, "note")
    assertEqual(events[3].text, "Bob-Realm played Fresh")
    assertEqual(events[4].text, "Ann-Realm added Later")
    assertEqual(events[5].text, "Ann-Realm: hi")
    -- A note goes to the window, like chat, while it is open.
    assertEqual(W.ShouldPrint("note", true), false)
    assertEqual(W.ShouldPrint("note", false), true)
    local log = W.NewLog()
    log:Deliver({ events[3] }, true, function() error("printed") end)
    assertEqual(log.entries[1].kind, "note")
    -- A session that could not be reached says so.
    local l = W.NewReporter()
    l:Update({ role = "listener", host = "Host-Realm", people = {}, chat = {} })
    local lines = l:Update({ role = "none", people = {}, chat = {}, endReason = "unreachable" })
    assertEqual(lines[1], "Could not reach Host-Realm.")
    assertEqual(W.ReasonText("notConnected"), "Your player is not connected.")
    Cleanup()
end)

test("wire: the session's play and seek commands carry a kind that leaving withdraws", function()
    local ns, W = Load()
    local seen = {}
    ns.Link.Controls = {
        PlayTrack = function(_, _, kind) seen.play = kind return true end,
        Seek = function(_, kind) seen.seek = kind return true end,
    }
    local withdrawn = {}
    ns.Link.Session = { Withdraw = function(kind) withdrawn[#withdrawn + 1] = kind end }
    W.Command("playTrack", ID, 0)
    W.Command("seek", 5)
    assertTrue(seen.play ~= nil and seen.seek ~= nil and seen.play ~= seen.seek, "two different kinds")
    W.Withdraw()
    table.sort(withdrawn)

    assertEqual(#withdrawn, 2)
    assertTrue((withdrawn[1] == seen.play and withdrawn[2] == seen.seek)
        or (withdrawn[1] == seen.seek and withdrawn[2] == seen.play), "both kinds are taken back")
    Cleanup()
end)

test("wire: the host is told apart for the link's queue requests", function()
    local _, W = Load()
    assertEqual(W.IsHosting(), false, "before Start")
    W.Start()
    assertEqual(W.IsHosting(), false, "idle")
    W.Session():Host()
    assertEqual(W.IsHosting(), true)
    W.Session():End()
    assertEqual(W.IsHosting(), false)
    W.Stop()
    Cleanup()
end)

test("wire: a saved session of another character is not resumed", function()
    local _, W = Load({ db = { together = { kind = "listener", me = "Someone-Realm", sid = "sid12345",
        host = "Host-Realm", time = 1700000100 } } })
    W.Start()
    assertEqual(W.Session():View().role, "none")
    W.Stop()
    Cleanup()
end)

-- The game delivering a line of chat to the frame Start made.
local function DeliverChat(event, text, sender)
    for _, f in ipairs(env.frames) do
        if f.events and f.events[event] then f.scripts.OnEvent(f, event, text, sender) end
    end
end

test("wire: an invite also goes out as one chat line, to the name as typed", function()
    local _, W = Load()
    W.Start()
    W.Session():Host()
    local sid = W.Session().sid
    assertEqual(select(2, W.DoInvite("player", "  Gero Hoofman-PvP ")), "Invited Gero Hoofman-PvP.")
    assertEqual(#env.chat, 1)
    assertEqual(env.chat[1].chatType, "WHISPER")
    assertEqual(env.chat[1].target, "Gero Hoofman-PvP")
    assertEqual(W.ParseInviteChat(env.chat[1].text), sid, "the line carries the session")
    assertEqual(env.sent[#env.sent].target, "Gero Hoofman-PvP", "the addon message goes to the same name")
    W.DoInvite("player", "Gero Hoofman-PvP")
    assertEqual(#env.chat, 1, "clicking again at once does not repeat the line")
    Step(11)
    W.DoInvite("player", "Gero Hoofman-PvP")
    assertEqual(#env.chat, 2)
    W.DoInvite("group")
    W.DoInvite("guild")
    assertEqual(#env.chat, 2, "a group or guild invite writes nothing in a chat others read")
    local own = env.filters.CHAT_MSG_WHISPER_INFORM
    assertEqual(own(nil, "CHAT_MSG_WHISPER_INFORM", env.chat[1].text), true, "the host's own copy is hidden")
    assertEqual(own(nil, "CHAT_MSG_WHISPER_INFORM", "hello"), false)
    W.Stop()
    Cleanup()
end)

test("wire: a chat line with the mark is the invite, and its link joins", function()
    local _, W = Load()
    W.Start()
    local text = W.InviteChatText("sid12345")
    DeliverChat("CHAT_MSG_WHISPER", "just talking", "Gero Hoofman-PvP")
    assertEqual(W.Session():View().invite, nil, "ordinary chat is nothing")
    DeliverChat("CHAT_MSG_WHISPER", text, "Gero Hoofman-PvP")
    local invite = W.Session():View().invite
    assertTrue(invite ~= nil, "the invite is waiting")
    assertEqual(invite.host, "Gero Hoofman-PvP")

    local filter = env.filters.CHAT_MSG_WHISPER
    assertTrue(filter ~= nil, "the whisper filter is set")
    local drop, shown, author, extra = filter(nil, "CHAT_MSG_WHISPER", text, "Gero Hoofman-PvP", "x")
    assertEqual(drop, false)
    assertEqual(shown, "Gero Hoofman-PvP invited you to listen together on WoWify! "
        .. "|cff71d5ff|Haddon:WoWify:join:sid12345|h[Click here]|h|r to join.")
    assertEqual(author, "Gero Hoofman-PvP")
    assertEqual(extra, "x", "the rest of the line passes through")
    assertEqual(filter(nil, "CHAT_MSG_WHISPER", "hello", "Gero Hoofman-PvP"), false)
    assertEqual(select("#", filter(nil, "CHAT_MSG_WHISPER", "hello", "Gero Hoofman-PvP")), 1, "untouched")

    assertEqual(W.ParseInviteLink("addon:WoWify:join:sid12345"), "sid12345")
    assertEqual(W.ParseInviteLink("item:1234"), nil)
    assertEqual(W.JoinFromLink("nosuchsid"), false)
    assertEqual(W.JoinFromLink("sid12345"), true)
    assertEqual(W.Session():View().role, "listener")
    local join = env.sent[#env.sent]
    assertEqual(join.chatType, "WHISPER")
    assertEqual(join.target, "Gero Hoofman-PvP", "the join goes to the name the game gave")
    assertEqual(join.text, Raw("join", "sid12345", "0"))
    W.Stop()
    Cleanup()
end)

test("wire: the link still joins after the invite window timed out", function()
    local _, W = Load()
    W.Start()
    DeliverChat("CHAT_MSG_WHISPER", W.InviteChatText("sid12345"), "Host Name-PvP")
    Step(600)
    W.Session():Tick()
    assertEqual(W.Session():View().invite, nil, "the window is gone")
    assertEqual(W.JoinFromLink("sid12345"), true)
    assertEqual(W.Session():View().host, "Host Name-PvP")
    W.Stop()
    Cleanup()
end)

test("wire: a chat line the addon may not read is left alone", function()
    local _, W = Load()
    W.Start()
    _G.issecretvalue = function() return true end
    DeliverChat("CHAT_MSG_WHISPER", W.InviteChatText("sid12345"), "Host Name-PvP")
    assertEqual(W.Session():View().invite, nil)
    assertEqual(env.filters.CHAT_MSG_WHISPER(nil, "CHAT_MSG_WHISPER", "x", "y"), false)
    W.Stop()
    Cleanup()
end)

test("wire: an invite the game refused both ways is not called sent", function()
    local _, W = Load({ noChat = true })
    W.Start()
    W.Session():Host()
    env.result = 11
    _G.Enum.SendAddonMessageResult.AddOnMessageLockdown = 11
    local ok, text = W.DoInvite("group")
    assertEqual(ok, false)
    assertEqual(text, "The game did not send the invite (RAID AddOnMessageLockdown).")
    W.Stop()
    Cleanup()
end)
