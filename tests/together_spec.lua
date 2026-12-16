-- tests/together_spec.lua -- spec for addon/WoWify/Link/Together.lua: the Listen
-- Along session. Pure logic: a small in-memory "world" gives every session its
-- own fake game (clock, party and guild membership, whispers, ignore list, own
-- music player) and carries each sent message to the sessions that would hear it.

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

local function assertNear(actual, expected, tolerance, message)
    if type(actual) ~= "number" or math.abs(actual - expected) > tolerance then
        error(("%s (expected %s +- %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(tolerance), tostring(actual)), 2)
    end
end

local Together

local function Load()
    WowStub.Reset()
    local ns = { Link = {} }
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Link/Together.lua"))("WoWify", ns)
    Together = ns.Link.Together
end

local function Id(n) return ("%022d"):format(n) end

-- A wire message built by hand: version, kind, session id, then the fields.
local function Raw(kind, sid, ...) return table.concat({ "1", kind, sid, ... }, SEP) end

local function Fields(text)
    local out, from = {}, 1
    while true do
        local at = text:find(SEP, from, true)
        if not at then
            out[#out + 1] = text:sub(from)
            return out
        end
        out[#out + 1] = text:sub(from, at - 1)
        from = at + 1
    end
end

-- ---------------------------------------------------------------------------
-- The world.

local function NewWorld()
    local w = { t = 100, base = 1700000000, inbox = {}, entries = {}, byName = {}, refuse = false,
        group = {}, guild = {}, sent = {}, rnd = 12345 }

    function w:Server() return self.base + math.floor(self.t) end

    function w:Add(name, o)
        o = o or {}
        local e = {
            name = name, cmds = {}, ignored = {}, invites = true, changes = 0, saves = 0,
            apply = o.apply ~= false, queue = {},
            p = { trackId = o.trackId, title = o.title or "", artist = o.artist or "", duration = 200,
                position = o.position or 0, playing = o.playing or false, canPlayTrack = o.canPlay ~= false },
        }
        e.deps = {
            send = function(prefix, text, chatType, target) return w:Send(e, prefix, text, chatType, target) end,
            now = function() return w.t end,
            serverTime = function() return w:Server() end,
            me = function() return name end,
            isIgnored = function(n) return e.ignored[n] == true end,
            player = function() return e.p end,
            queue = function() return e.queue end,
            command = function(cmd, a, b)
                e.cmds[#e.cmds + 1] = { cmd, a, b, at = w.t }
                if e.down then return false, "link not running" end
                if not e.apply then return end
                if cmd == "playTrack" then
                    e.p.trackId, e.p.position, e.p.playing = a, b, true
                elseif cmd == "seek" then
                    e.p.position = a
                elseif cmd == "pause" then
                    e.p.playing = false
                elseif cmd == "resume" then
                    e.p.playing = true
                end
            end,
            withdraw = function() e.withdrawn = (e.withdrawn or 0) + 1 end,
            changed = function() e.changes = e.changes + 1 end,
            save = function(tbl) e.saved = tbl; e.saves = e.saves + 1 end,
            invitesEnabled = function() return e.invites end,
            random = function(lo, hi)
                w.rnd = (w.rnd * 1103515245 + 12345) % 2147483648
                return lo + math.floor(w.rnd / 65536) % (hi - lo + 1)
            end,
        }
        e.s = Together.New(e.deps, o.saved)
        self.entries[#self.entries + 1] = e
        self.byName[name] = e
        return e
    end

    function w:Reload(e)
        e.s = Together.New(e.deps, e.saved)
        self:Settle()
    end

    function w:Send(e, prefix, text, chatType, target)
        if self.refuse then return false end
        assertTrue(#text <= 255, "message over 255 bytes: " .. #text)
        assertTrue(not text:find("\0", 1, true), "NUL in a message")
        local fields = Fields(text)
        self.sent[#self.sent + 1] = { from = e.name, prefix = prefix, text = text, chatType = chatType,
            target = target, t = self.t, kind = fields[2], f = fields }
        local to = {}
        if chatType == "WHISPER" then
            if self.byName[target] then to[1] = self.byName[target] end
        else
            local members = chatType == "GUILD" and self.guild or self.group
            for _, other in ipairs(self.entries) do
                if members[other.name] and (other ~= e or self.selfHear) then to[#to + 1] = other end
            end
        end
        for _, other in ipairs(to) do
            self.inbox[#self.inbox + 1] = { to = other, prefix = prefix, text = text, chatType = chatType,
                sender = e.name }
        end
        return true
    end

    function w:Settle()
        local n = 0
        while #self.inbox > 0 do
            local m = table.remove(self.inbox, 1)
            m.to.s:OnMessage(m.prefix, m.text, m.chatType, m.sender)
            n = n + 1
            assertTrue(n < 50000, "messages never settle")
        end
    end

    function w:Advance(seconds)
        for _ = 1, math.floor(seconds / 0.5 + 0.5) do
            self.t = self.t + 0.5
            for _, e in ipairs(self.entries) do
                if e.p.playing then e.p.position = e.p.position + 0.5 end
            end
            for _, e in ipairs(self.entries) do
                if not e.silent then e.s:Tick() end
                self:Settle()
            end
        end
    end

    -- Messages of one kind sent since index `from` (default all).
    function w:Count(kind, o)
        local n = 0
        for i = (o and o.from or 0) + 1, #self.sent do
            local m = self.sent[i]
            if m.kind == kind and (not o or ((not o.from_name or m.from == o.from_name)
                    and (not o.chatType or m.chatType == o.chatType)
                    and (not o.target or m.target == o.target))) then
                n = n + 1
            end
        end
        return n
    end

    function w:Commands(e, name)
        local out = {}
        for _, c in ipairs(e.cmds) do if c[1] == name then out[#out + 1] = c end end
        return out
    end

    return w
end

-- A host playing a song and three listeners, each on a different carrier: Ann
-- through the group, Bob through the guild, Cy by name. All have accepted.
local function Party(opts)
    opts = opts or {}
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), title = "Song One", artist = "Artist", playing = true,
        position = 50 })
    local a = w:Add("Ann-Realm", { canPlay = opts.annCanPlay })
    local b = w:Add("Bob-Realm")
    local c = w:Add("Cy-Realm")
    w.group["Host-Realm"], w.group["Ann-Realm"] = true, true
    w.guild["Host-Realm"], w.guild["Bob-Realm"] = true, true
    assertTrue(h.s:Host())
    assertTrue(h.s:Invite("group"))
    assertTrue(h.s:Invite("guild"))
    assertTrue(h.s:Invite("player", "Cy-Realm"))
    w:Settle()
    for _, e in ipairs({ a, b, c }) do assertTrue(e.s:Accept()) end
    w:Settle()
    -- The host's answers (a dozen messages) wait for the game's budget; let them through.
    w:Advance(25)
    return w, h, a, b, c
end

local function Names(view)
    local out = {}
    for _, person in ipairs(view.people) do out[#out + 1] = person.name end
    return table.concat(out, ",")
end

local function PersonOf(view, name)
    for _, person in ipairs(view.people) do if person.name == name then return person end end
end

-- ---------------------------------------------------------------------------

test("together: constants", function()
    Load()
    assertEqual(Together.PREFIX_SYNC, "WoWifySync")
    assertEqual(Together.PREFIX_CHAT, "WoWifyChat")
    assertEqual(Together.MAX_PEOPLE, 40)
end)

test("together: a fresh session is idle and its view is complete", function()
    Load()
    local w = NewWorld()
    local e = w:Add("Solo-Realm")
    local v = e.s:View()
    assertEqual(v.role, "none")
    assertEqual(v.invite, nil)
    assertEqual(v.canControl, false)
    assertEqual(v.locked, false)
    assertEqual(v.waiting, false)
    assertEqual(#v.people, 0)
    assertEqual(#v.queue, 0)
    assertEqual(#v.chat, 0)
    assertEqual(v.song, nil)
    local ok, why = e.s:Leave()
    assertEqual(ok, false)
    assertEqual(type(why), "string")
    assertEqual(select(1, e.s:End()), false)
    assertEqual(select(1, e.s:Invite("group")), false)
    assertEqual(select(1, e.s:Say("hi")), false)
    assertEqual(select(1, e.s:Accept()), false)
end)

test("together: host, invite on three carriers, all three follow the host", function()
    Load()
    local w, h, a, b, c = Party()
    for _, e in ipairs({ a, b, c }) do
        local plays = w:Commands(e, "playTrack")
        assertEqual(#plays, 1, e.name .. " starts the host's song once")
        assertEqual(plays[1][2], Id(1))
        assertNear(plays[1][3], 50 + plays[1].at - 100, 1.5, "the host's position")
        assertEqual(e.s:View().role, "listener")
        assertEqual(e.s:View().host, "Host-Realm")
        assertEqual(e.s:View().song.title, "Song One")
    end
    -- The host goes on to the next song and then pauses: everyone follows.
    h.p.trackId, h.p.title, h.p.position = Id(2), "Song Two", 0
    w:Advance(5)
    for _, e in ipairs({ a, b, c }) do
        assertEqual(e.p.trackId, Id(2), e.name .. " follows to the next song")
        assertEqual(e.s:View().song.title, "Song Two")
    end
    h.p.playing = false
    w:Advance(5)
    for _, e in ipairs({ a, b, c }) do
        assertEqual(e.p.playing, false, e.name .. " pauses with the host")
    end
    h.p.playing = true
    w:Advance(5)
    for _, e in ipairs({ a, b, c }) do
        assertEqual(e.p.playing, true, e.name .. " resumes with the host")
    end
    assertEqual(Names(h.s:View()), "Host-Realm,Ann-Realm,Bob-Realm,Cy-Realm")
    assertEqual(Names(a.s:View()), "Host-Realm,Ann-Realm,Bob-Realm,Cy-Realm", "the people list reaches listeners")
    assertEqual(PersonOf(a.s:View(), "Host-Realm").role, "host")
    assertEqual(PersonOf(a.s:View(), "Bob-Realm").role, "listener")
end)

test("together: every message fits 255 bytes with long names, titles and chat", function()
    Load()
    local w = NewWorld()
    local long = string.rep("W", 120)
    local h = w:Add("Host-Realm", { trackId = Id(1), title = string.rep("T", 300), artist = string.rep("A", 300),
        playing = true })
    local names = {}
    for i = 1, 6 do names[i] = ("L%d-"):format(i) .. long end
    h.queue = {}
    for i = 1, 12 do h.queue[i] = { title = string.rep("Q", 200) .. i, artist = string.rep("R", 200) } end
    w.group["Host-Realm"] = true
    h.s:Host()
    h.s:Invite("group")
    for _, name in ipairs(names) do
        local e = w:Add(name)
        w.group[name] = true
        e.s:Accept()
    end
    w:Settle()
    local sid = h.saved.sid
    for _, name in ipairs(names) do
        h.s:OnMessage(Together.PREFIX_SYNC, Raw("join", sid, "1"), "WHISPER", name)
        h.s:OnMessage(Together.PREFIX_CHAT, Raw("say", sid, string.rep("x", 400)), "WHISPER", name)
    end
    h.s:Say(string.rep("y", 500) .. SEP .. "\1\2\3")
    w:Advance(60)
    assertTrue(#w.sent > 10, "something was sent")
    for _, m in ipairs(w.sent) do assertTrue(#m.text <= 255) end
end)

test("together: garbage, other versions and foreign sessions are ignored", function()
    Load()
    local w, h, a = Party()
    local sid = h.saved.sid
    local before = #a.cmds
    local junk = { "", "x", "1", "1" .. SEP, "1" .. SEP .. "sync", string.rep("a", 300),
        "2" .. SEP .. "sync" .. SEP .. "abc",
        "1" .. SEP .. "nonsense" .. SEP .. sid, Raw("sync", "OTHERSID", Id(9), "1.0", "1", "5", "0", "1"),
        Raw("sync", sid, Id(9)), Raw("sync", sid, Id(9), "abc", "1", "5", "0", "1"), Raw("song", sid),
        Raw("people", sid, "x", "y", "z"), Raw("sync", sid, Id(9), "1.0", "1", "5", "0", "1") .. "\0" }
    for _, text in ipairs(junk) do
        assertTrue(pcall(a.s.OnMessage, a.s, Together.PREFIX_SYNC, text, "WHISPER", "Host-Realm"), text)
        assertTrue(pcall(h.s.OnMessage, h.s, Together.PREFIX_SYNC, text, "WHISPER", "Ann-Realm"), text)
    end
    assertTrue(pcall(a.s.OnMessage, a.s, nil, nil, nil, nil))
    assertTrue(pcall(a.s.OnMessage, a.s, Together.PREFIX_SYNC, 42, "WHISPER", "Host-Realm"))
    assertTrue(pcall(a.s.OnMessage, a.s, "Other", Raw("sync", sid, Id(1), "1.0", "1", "5", "0", "9"),
        "WHISPER", "Host-Realm"))
    -- A sync message arriving on the chat prefix is not a sync message.
    assertTrue(pcall(a.s.OnMessage, a.s, Together.PREFIX_CHAT, Raw("sync", sid, Id(9), "1.0", "1", "5", "0", "9"),
        "WHISPER", "Host-Realm"))
    w:Settle()
    w:Advance(5)
    assertEqual(#a.cmds, before, "nothing was commanded")
    assertEqual(a.s:View().song.title, "Song One")
    assertEqual(#h.s:View().people, 4)
end)

test("together: a sync from someone other than the host is ignored", function()
    Load()
    local w, h, a = Party()
    local sid = h.saved.sid
    local before = #a.cmds
    a.s:OnMessage(Together.PREFIX_SYNC, Raw("sync", sid, Id(77), "1.0", "1", tostring(w:Server()), "0", "99999999999"),
        "WHISPER", "Mallory-Realm")
    a.s:OnMessage(Together.PREFIX_SYNC, Raw("removed", sid, "removed"), "WHISPER", "Mallory-Realm")
    a.s:OnMessage(Together.PREFIX_SYNC, Raw("ended", sid), "RAID", "Mallory-Realm")
    a.s:OnMessage(Together.PREFIX_CHAT, Raw("chat", sid, "Mallory", "hello"), "RAID", "Mallory-Realm")
    w:Advance(2)
    assertEqual(#a.cmds, before)
    assertEqual(a.s:View().role, "listener")
    assertEqual(#a.s:View().chat, 0)
end)

test("together: an invite is shown under the sender's name however the host spells its own", function()
    Load()
    local w = NewWorld()
    local l = w:Add("Lis-Realm")
    -- The host calls itself "One-Realm"; the game delivers its messages as "One Last-Realm".
    local text = Raw("invite", "abcdefgh", "One-Realm", "")
    l.s:OnMessage(Together.PREFIX_SYNC, text, "WHISPER", "One Last-Realm")
    local invite = l.s:View().invite
    assertEqual(invite and invite.host, "One Last-Realm", "shown, under the name the game gave")
    l.s:OnMessage(Together.PREFIX_SYNC, text, "WHISPER", "Two-Realm")
    assertEqual(l.s.inviteDrop, "busy", "the next one says why it was not shown")
end)

test("together: invites are filtered, one at a time, and a decline is remembered", function()
    Load()
    local w = NewWorld()
    local h1 = w:Add("One-Realm", { trackId = Id(1), playing = true })
    local h2 = w:Add("Two-Realm", { trackId = Id(2), playing = true })
    local l = w:Add("Lis-Realm")
    h1.s:Host(); h2.s:Host()

    l.ignored["One-Realm"] = true
    h1.s:Invite("player", "Lis-Realm"); w:Settle()
    assertEqual(l.s:View().invite, nil, "an ignored player's invite is dropped silently")
    l.ignored["One-Realm"] = nil

    l.invites = false
    h1.s:Invite("player", "Lis-Realm"); w:Settle()
    assertEqual(l.s:View().invite, nil, "invites turned off")
    l.invites = true

    h1.s:Invite("player", "Lis-Realm"); w:Settle()
    h2.s:Invite("player", "Lis-Realm"); w:Settle()
    assertEqual(l.s:View().invite.host, "One-Realm", "one pending invite at a time")
    assertEqual(#l.cmds, 0, "nothing happens before Accept")
    w:Advance(3)
    assertEqual(#l.cmds, 0, "nothing happens before Accept, later either")

    assertTrue(l.s:Decline())
    assertEqual(l.s:View().invite, nil)
    assertEqual(#l.cmds, 0, "a decline commands nothing")
    w.t = w.t + 30
    h1.s:Invite("player", "Lis-Realm"); w:Settle()
    assertEqual(l.s:View().invite, nil, "the same host again within a minute of a decline")
    w.t = w.t + 40
    h1.s:Invite("player", "Lis-Realm"); w:Settle()
    assertEqual(l.s:View().invite.host, "One-Realm", "a minute later it is allowed")
    assertEqual(select(1, l.s:Decline()), true)
    assertEqual(select(1, l.s:Decline()), false)
    assertEqual(select(1, l.s:Accept()), false)
end)

test("together: a listener corrects position, play state and song, at most once in 3 seconds", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), title = "S", artist = "A", playing = true, position = 10 })
    local l = w:Add("Lis-Realm", { trackId = Id(1), playing = true, position = 100, apply = false })
    w.group["Host-Realm"], w.group["Lis-Realm"] = true, true
    h.s:Host(); h.s:Invite("group"); w:Settle()
    l.s:Accept(); w:Settle()
    assertEqual(#l.cmds, 1)
    assertEqual(l.cmds[1][1], "seek", "same track, far off: seek")
    assertNear(l.cmds[1][2], 10, 1.5)
    w:Advance(2)
    assertEqual(#l.cmds, 1, "nothing again inside 3 seconds")
    w:Advance(2)
    assertEqual(#l.cmds, 2, "the correction is repeated after 3 seconds while it still holds")

    -- A newer wanted correction replaces an older one that was not sent yet.
    h.p.trackId, h.p.position = Id(2), 5
    w:Advance(0.5)
    assertEqual(#l.cmds, 2)
    w:Advance(3)
    local last = l.cmds[#l.cmds]
    assertEqual(last[1], "playTrack", "the new song replaces the seek that was waiting")
    assertEqual(last[2], Id(2))

    -- Same track, on time, but the play state differs.
    l.p.trackId, l.p.position, l.p.playing = Id(2), h.p.position, true
    h.p.playing = false
    w:Advance(4)
    assertEqual(l.cmds[#l.cmds][1], "pause")
    h.p.playing = true
    l.p.playing = false
    l.p.position = h.p.position
    w:Advance(4)
    assertEqual(l.cmds[#l.cmds][1], "resume")

    -- Within the drift allowance nothing is done.
    l.p.playing, l.p.position = true, h.p.position + 2
    local n = #l.cmds
    w:Advance(8)
    assertEqual(#l.cmds, n)
end)

test("together: a listener who cannot play sends no commands and is marked as not hearing", function()
    Load()
    local w, h, a = Party({ annCanPlay = false })
    assertEqual(#a.cmds, 0)
    w:Advance(12)
    assertEqual(#a.cmds, 0)
    assertEqual(PersonOf(h.s:View(), "Ann-Realm").hears, false)
    assertEqual(PersonOf(a.s:View(), "Ann-Realm").hears, false)
    assertEqual(PersonOf(h.s:View(), "Bob-Realm").hears, true)
    assertEqual(a.s:View().song.title, "Song One", "she still sees the song")
end)

test("together: a song the listener cannot start is marked unavailable until the next song", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), title = "S", artist = "A", playing = true, position = 10 })
    local l = w:Add("Lis-Realm", { apply = false })
    w.group["Host-Realm"], w.group["Lis-Realm"] = true, true
    h.s:Host(); h.s:Invite("group"); w:Settle()
    l.s:Accept(); w:Settle()
    assertEqual(#l.cmds, 1)
    assertEqual(l.cmds[1][1], "playTrack")
    w:Advance(8)
    assertEqual(#l.cmds, 1, "no retry while waiting for the player to report the song")
    assertEqual(l.s:View().song.unavailable, false)
    w:Advance(3)
    assertEqual(#l.cmds, 2)
    assertEqual(l.cmds[2][1], "pause", "one pause")
    assertEqual(l.s:View().song.unavailable, true)
    w:Advance(40)
    assertEqual(#l.cmds, 2, "nothing more is tried for this song")
    -- The next song of the host is tried again.
    h.p.trackId, h.p.position = Id(2), 0
    w:Advance(3)
    assertEqual(#l.cmds, 3)
    assertEqual(l.cmds[3][1], "playTrack")
    assertEqual(l.cmds[3][2], Id(2))
    assertEqual(l.s:View().song.unavailable, false)
end)

test("together: a listener who changes song is pulled back at the next sync", function()
    Load()
    local w, h, a = Party()
    w:Advance(2)
    a.p.trackId = Id(55)
    w:Advance(12)
    assertEqual(a.p.trackId, Id(1))
    assertEqual(h.p.trackId, Id(1))
end)

test("together: no host message for 30 s is waiting, 120 s ends it with no pause", function()
    Load()
    local w, h, a = Party()
    w:Advance(2)
    local before = #a.cmds
    h.silent = true
    w:Advance(20)
    assertEqual(a.s:View().waiting, false)
    w:Advance(15)
    assertEqual(a.s:View().waiting, true)
    assertEqual(a.s:View().role, "listener")
    w:Advance(30)
    assertEqual(a.s:View().role, "listener")
    w:Advance(60)
    assertEqual(a.s:View().role, "none")
    assertEqual(#a.cmds, before, "no command while waiting, none at the end, in particular no pause")
    assertEqual(a.saved, nil, "nothing is kept to resume")
end)

test("together: waiting clears when the host is heard again", function()
    Load()
    local w, h, a = Party()
    h.silent = true
    w:Advance(35)
    assertEqual(a.s:View().waiting, true)
    h.silent = false
    w:Advance(11)
    assertEqual(a.s:View().waiting, false)
end)

test("together: leaving stops everything and never pauses", function()
    Load()
    local w, h, a, b = Party()
    w:Advance(2)
    local before = #a.cmds
    assertTrue(a.s:Leave())
    w:Settle()
    assertEqual(a.s:View().role, "none")
    h.p.trackId = Id(9)
    h.p.playing = false
    w:Advance(15)
    assertEqual(#a.cmds, before, "nothing after Leave")
    assertEqual(#w:Commands(a, "pause"), 0)
    assertEqual(Names(h.s:View()), "Host-Realm,Bob-Realm,Cy-Realm")
    assertEqual(b.s:View().role, "listener")
    assertEqual(a.saved, nil)
    assertEqual(select(1, a.s:Leave()), false)
end)

test("together: ending the session releases everyone without a pause", function()
    Load()
    local w, h, a, b, c = Party()
    assertEqual(select(1, a.s:End()), false, "a listener cannot end it")
    local before = #a.cmds + #b.cmds + #c.cmds
    assertTrue(h.s:End())
    w:Settle()
    w:Advance(2)
    for _, e in ipairs({ a, b, c }) do assertEqual(e.s:View().role, "none", e.name) end
    assertEqual(h.s:View().role, "none")
    assertEqual(#a.cmds + #b.cmds + #c.cmds, before)
    assertEqual(h.saved, nil)
    h.p.trackId = Id(8)
    w:Advance(12)
    assertEqual(a.p.trackId, Id(1), "a released listener is not followed any more")
end)

test("together: the control switch, requests and the host carrying them out", function()
    Load()
    local w, h, a, b = Party()
    local sentBefore = #w.sent
    local ok, why = a.s:Control("pause")
    assertEqual(ok, false)
    assertEqual(why, "locked")
    assertEqual(select(1, a.s:Request(Id(7), "T", "Ar", "queue")), false)
    assertEqual(a.s:View().locked, true)
    assertEqual(a.s:View().canControl, false)
    w:Settle()
    assertEqual(#w.sent, sentBefore, "a locked listener sends nothing")

    assertTrue(h.s:SetControl(true))
    w:Advance(1)
    assertEqual(a.s:View().controlOn, true)
    assertEqual(a.s:View().canControl, true)
    assertEqual(a.s:View().locked, false)
    local hostCmds = #h.cmds
    assertTrue(a.s:Control("pause"))
    w:Settle()
    assertEqual(h.cmds[hostCmds + 1][1], "pause")
    assertTrue(b.s:Control("seek", 42))
    w:Settle()
    assertEqual(h.cmds[hostCmds + 2][1], "seek")
    assertEqual(h.cmds[hostCmds + 2][2], 42)
    assertTrue(a.s:Control("next")); assertTrue(a.s:Control("previous")); assertTrue(a.s:Control("resume"))
    w:Settle()
    assertEqual(h.cmds[hostCmds + 3][1], "next")
    assertEqual(h.cmds[hostCmds + 4][1], "previous")
    assertEqual(h.cmds[hostCmds + 5][1], "resume")
    assertEqual(select(1, a.s:Control("explode")), false)
    assertEqual(select(1, a.s:Control("seek", "x")), false)

    hostCmds = #h.cmds
    assertTrue(a.s:Request(Id(7), "Fresh", "Band", "now"))
    w:Settle()
    assertEqual(h.cmds[hostCmds + 1][1], "playTrack")
    assertEqual(h.cmds[hostCmds + 1][2], Id(7))
    assertEqual(h.cmds[hostCmds + 1][3], 0)
    assertTrue(b.s:Request(Id(8), "Later", "Band", "queue"))
    w:Settle()
    assertEqual(h.cmds[hostCmds + 2][1], "queueTrack")
    assertEqual(h.cmds[hostCmds + 2][2], Id(8))
    assertEqual(select(1, a.s:Request("", "x", "y", "queue")), false)
    assertEqual(select(1, a.s:Request(Id(8), "x", "y", "sideways")), false)

    -- The host's queue shows who asked, matched by title and artist.
    h.queue = { { title = "Other", artist = "Someone" }, { title = "Later", artist = "Band" } }
    w:Advance(4)
    local q = h.s:View().queue
    assertEqual(q[1].by, "")
    assertEqual(q[2].by, "Bob-Realm")
    q = a.s:View().queue
    assertEqual(#q, 2)
    assertEqual(q[2].title, "Later")
    assertEqual(q[2].by, "Bob-Realm")
    assertEqual(q[1].by, "")

    -- Switching it off locks listeners again; a message that still arrives is not carried out.
    assertTrue(h.s:SetControl(false))
    w:Advance(1)
    assertEqual(a.s:View().locked, true)
    hostCmds = #h.cmds
    a.s:OnMessage(Together.PREFIX_SYNC, Raw("control", h.saved.sid, "pause", ""), "WHISPER", "Ann-Realm")
    h.s:OnMessage(Together.PREFIX_SYNC, Raw("control", h.saved.sid, "pause", ""), "WHISPER", "Ann-Realm")
    h.s:OnMessage(Together.PREFIX_SYNC, Raw("request", h.saved.sid, Id(3), "t", "a", "n"), "WHISPER", "Ann-Realm")
    assertEqual(#h.cmds, hostCmds)
end)

test("together: helpers may control, flip the switch and remove; only the host names them or ends", function()
    Load()
    local w, h, a, b, c = Party()
    local sid = h.saved.sid
    assertEqual(select(1, a.s:SetHelper("Bob-Realm", true)), false)
    assertEqual(select(1, h.s:SetHelper("Nobody-Realm", true)), false)
    assertTrue(h.s:SetHelper("Bob-Realm", true))
    w:Advance(3)
    assertEqual(PersonOf(a.s:View(), "Bob-Realm").role, "helper")
    assertEqual(b.s:View().canControl, true, "a helper may control with the switch off")
    assertEqual(b.s:View().locked, false)
    local hostCmds = #h.cmds
    assertTrue(b.s:Control("pause"))
    w:Settle()
    assertEqual(h.cmds[hostCmds + 1][1], "pause")

    assertEqual(select(1, a.s:SetControl(true)), false)
    assertEqual(select(1, a.s:Remove("Cy-Realm")), false)
    assertTrue(b.s:SetControl(true))
    w:Advance(2)
    assertEqual(h.s:View().controlOn, true, "a helper flipped the switch")
    assertEqual(a.s:View().controlOn, true)
    -- A forged helper message from a plain listener changes nothing.
    h.s:OnMessage(Together.PREFIX_SYNC, Raw("helper", sid, "control", "0"), "WHISPER", "Ann-Realm")
    h.s:OnMessage(Together.PREFIX_SYNC, Raw("helper", sid, "remove", "Bob-Realm"), "WHISPER", "Ann-Realm")
    w:Advance(2)
    assertEqual(h.s:View().controlOn, true)
    assertEqual(#h.s:View().people, 4)

    assertEqual(select(1, b.s:Remove("Host-Realm")), false, "nobody removes the host")
    assertTrue(b.s:Remove("Cy-Realm"))
    w:Advance(3)
    assertEqual(Names(h.s:View()), "Host-Realm,Ann-Realm,Bob-Realm")
    assertEqual(c.s:View().role, "none", "the removed listener is released")
    assertEqual(c.s:View().endReason, "removed")
    -- A removed listener cannot join the same session again.
    local cmds = #c.cmds
    h.s:OnMessage(Together.PREFIX_SYNC, Raw("join", sid, "1"), "WHISPER", "Cy-Realm")
    w:Advance(3)
    assertEqual(Names(h.s:View()), "Host-Realm,Ann-Realm,Bob-Realm")
    assertEqual(#c.cmds, cmds)
    assertTrue(h.s:Remove("Ann-Realm"))
    assertEqual(select(1, h.s:Remove("Ann-Realm")), false)
    assertEqual(select(1, h.s:Remove("Host-Realm")), false)
    w:Advance(2)
    assertEqual(a.s:View().role, "none")
    assertTrue(h.s:SetHelper("Bob-Realm", false))
    w:Advance(2)
    assertEqual(PersonOf(b.s:View(), "Bob-Realm").role, "listener")
end)

test("together: the 41st joiner is refused", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), playing = true })
    local real = w:Add("Real-Realm")
    w.group["Host-Realm"], w.group["Real-Realm"] = true, true
    h.s:Host(); h.s:Invite("group"); w:Settle()
    real.s:Accept(); w:Settle()
    local sid = h.saved.sid
    for i = 2, 40 do
        h.s:OnMessage(Together.PREFIX_SYNC, Raw("join", sid, "1"), "WHISPER", ("Pal%02d-Some-Long-Realm"):format(i))
    end
    -- 40 listeners: the real one and 39 others; the 41st name was the 40th fake.
    assertEqual(#h.s:View().people, 1 + Together.MAX_PEOPLE)
    local before = #w.sent
    h.s:OnMessage(Together.PREFIX_SYNC, Raw("join", sid, "1"), "WHISPER", "Late-Realm")
    w:Advance(60)
    assertEqual(#h.s:View().people, 1 + Together.MAX_PEOPLE)
    local refused
    for i = before + 1, #w.sent do
        local m = w.sent[i]
        if m.target == "Late-Realm" and m.kind == "removed" then refused = m end
    end
    assertTrue(refused, "the refused joiner is told")
    assertEqual(refused.f[4], "full")
    -- The long list reaches a listener in several messages.
    assertEqual(#real.s:View().people, 1 + Together.MAX_PEOPLE)
    assertTrue(w:Count("people", { chatType = "RAID" }) >= 2)
    -- Someone who is already in may join again (a reload) even when it is full.
    h.s:OnMessage(Together.PREFIX_SYNC, Raw("join", sid, "0"), "WHISPER", "Pal02-Some-Long-Realm")
    assertEqual(#h.s:View().people, 1 + Together.MAX_PEOPLE)
end)

test("together: chat is relayed, clipped, cleaned and escaped; ignore and mute apply", function()
    Load()
    local w, h, a, b, c = Party()
    w:Advance(15)
    a.s:Say("hello")
    w:Advance(3)
    for _, e in ipairs({ h, a, b, c }) do
        local chat = e.s:View().chat
        assertEqual(#chat, 1, e.name)
        assertEqual(chat[1].from, "Ann-Realm")
        assertEqual(chat[1].text, "hello")
    end
    -- Ignore is checked by each receiver.
    b.ignored["Ann-Realm"] = true
    a.s:Say("two")
    w:Advance(3)
    assertEqual(#b.s:View().chat, 1)
    assertEqual(#c.s:View().chat, 2)
    -- Mute is per listener and can be taken back.
    b.ignored["Ann-Realm"] = nil
    assertTrue(c.s:Mute("Ann-Realm", true))
    assertEqual(PersonOf(c.s:View(), "Ann-Realm").muted, true)
    assertEqual(PersonOf(b.s:View(), "Ann-Realm").muted, false)
    a.s:Say("three")
    w:Advance(3)
    assertEqual(#c.s:View().chat, 2)
    assertEqual(#b.s:View().chat, 2)
    assertTrue(c.s:Mute("Ann-Realm", false))
    a.s:Say("four")
    w:Advance(3)
    assertEqual(#c.s:View().chat, 3)

    -- Clipping, control characters and the escape character.
    h.s:Say(string.rep("x", 400))
    h.s:Say("a\1b\nc" .. SEP .. "d")
    h.s:Say("|cffff0000red|r |Hitem:1|h[x]|h")
    w:Advance(3)
    local chat = b.s:View().chat
    assertEqual(#chat, 6)
    assertEqual(#chat[4].text, 180)
    assertEqual(chat[5].text, "abcd")
    assertEqual(chat[6].text, "||cffff0000red||r ||Hitem:1||h[x]||h")
    assertEqual(chat[6].from, "Host-Realm")
    assertEqual(select(1, h.s:Say("")), false)
    assertEqual(select(1, h.s:Say("\1\2")), false)
end)

test("together: the host drops a chatty sender past a burst of four, one a second", function()
    Load()
    local w, _, a, b = Party()
    w:Advance(15)
    local function lines()
        local n = 0
        for _, line in ipairs(b.s:View().chat) do if line.from == "Ann-Realm" then n = n + 1 end end
        return n
    end
    for i = 1, 8 do a.s:Say("line " .. i) end
    w:Advance(4)
    assertEqual(lines(), 4, "burst of four")
    -- A line a second is regained.
    w:Advance(1)
    a.s:Say("one more")
    w:Advance(2)
    assertEqual(lines(), 5)
    w:Advance(8)
    for i = 1, 6 do a.s:Say("again " .. i) end
    w:Advance(4)
    assertEqual(lines(), 9, "the bucket refilled to four, no more")
    -- Someone else is not held back by her.
    b.s:Say("my turn")
    w:Advance(2)
    assertEqual(b.s:View().chat[#b.s:View().chat].from, "Bob-Realm")
end)

test("together: a host that ignores a sender drops the line", function()
    Load()
    local w, h, a, b = Party()
    w:Advance(15)
    h.ignored["Ann-Realm"] = true
    a.s:Say("psst")
    w:Advance(3)
    assertEqual(#h.s:View().chat, 0)
    assertEqual(#b.s:View().chat, 0)
end)

test("together: chat never exceeds the game's budget and sync goes out first", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), playing = true })
    h.s:Host(); h.s:Invite("group")
    w.group["Host-Realm"] = true
    local sid = h.saved.sid
    local names = {}
    for i = 1, 25 do
        names[i] = ("Pal%02d-Realm"):format(i)
        h.s:OnMessage(Together.PREFIX_SYNC, Raw("join", sid, "1"), "WHISPER", names[i])
    end
    w:Advance(40)
    -- Twenty people each say one line, five a second (all the host relays) for four
    -- seconds, which is more than the group's budget of ten and one regained a second.
    local from = #w.sent
    for i = 1, 20 do
        if i > 1 and i % 5 == 1 then w.t = w.t + 1 end
        h.s:OnMessage(Together.PREFIX_CHAT, Raw("say", sid, "line " .. i), "WHISPER", names[i])
    end
    local function chatSince(index)
        local n = 0
        for i = index + 1, #w.sent do if w.sent[i].prefix == Together.PREFIX_CHAT then n = n + 1 end end
        return n
    end
    assertEqual(chatSince(from), 13, "chat is held to the burst of ten and what was regained since")
    -- A song change goes out at once on its own prefix, while chat is still queued.
    h.p.trackId, h.p.title = Id(2), "Next"
    local syncFrom = #w.sent
    h.s:Tick()
    local synced = false
    for i = syncFrom + 1, #w.sent do if w.sent[i].kind == "sync" then synced = true end end
    assertTrue(synced, "sync is not held up by chat")
    assertEqual(chatSince(from), 13)
    -- Then one more a second.
    w:Advance(4)
    assertEqual(chatSince(from), 17)
    w:Advance(60)
    assertTrue(chatSince(from) <= 10 + 10, "nothing beyond the budget, and what waited over 10 s is dropped")
end)

test("together: a refused send stays queued; sync is first; stale messages drop but ended is kept", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), title = "S", artist = "A", playing = true })
    local l = w:Add("Lis-Realm")
    w.group["Host-Realm"], w.group["Lis-Realm"] = true, true
    h.s:Host()
    w.refuse = true
    h.s:Invite("group")
    h.p.trackId = Id(2)
    h.s:Tick()
    w:Advance(2)
    assertEqual(#w.sent, 0)
    w.refuse = false
    w:Advance(0.5)
    assertTrue(#w.sent >= 2)
    assertEqual(w.sent[1].kind, "sync", "sync before everything else")
    assertEqual(l.s:View().invite.host, "Host-Realm", "the invite waited and was sent")

    -- Messages older than 10 seconds are dropped.
    local w2 = NewWorld()
    local h2 = w2:Add("Host-Realm", { trackId = Id(1), playing = true })
    w2.group["Host-Realm"] = true
    h2.s:Host()
    w2.refuse = true
    h2.s:Invite("group")
    w2:Advance(12)
    w2.refuse = false
    w2:Advance(1)
    assertEqual(w2:Count("invite"), 0, "the stale invite is gone")
    -- "ended" is kept however old.
    local w3 = NewWorld()
    local h3 = w3:Add("Host-Realm", { trackId = Id(1), playing = true })
    local l3 = w3:Add("Lis-Realm")
    w3.group["Host-Realm"], w3.group["Lis-Realm"] = true, true
    h3.s:Host(); h3.s:Invite("group"); w3:Settle()
    l3.s:Accept(); w3:Settle()
    w3.refuse = true
    h3.s:End()
    w3:Advance(20)
    assertEqual(l3.s:View().role, "listener")
    w3.refuse = false
    w3:Advance(1)
    assertEqual(l3.s:View().role, "none")

    -- A newer sync replaces an older one that was not sent yet.
    local w4 = NewWorld()
    local h4 = w4:Add("Host-Realm", { trackId = Id(1), playing = true, position = 5 })
    w4.group["Host-Realm"] = true
    h4.s:Host(); h4.s:Invite("group"); w4:Settle()
    w4:Advance(1)
    w4.refuse = true
    h4.p.playing = false; w4:Advance(0.5)
    h4.p.playing = true; w4:Advance(0.5)
    h4.p.playing = false; w4:Advance(0.5)
    local from = #w4.sent
    w4.refuse = false
    w4:Advance(0.5)
    assertEqual(w4:Count("sync", { from = from, chatType = "RAID" }), 1)
    for i = from + 1, #w4.sent do
        if w4.sent[i].kind == "sync" then assertEqual(w4.sent[i].f[6], "0", "the newest state") end
    end
end)

test("together: the host sends sync on changes and every ten seconds, not otherwise", function()
    Load()
    local w, h = Party()
    w:Advance(2)
    local function syncs() return w:Count("sync", { from_name = "Host-Realm", chatType = "RAID" }) end
    local base = syncs()
    w:Advance(25)
    local n = syncs() - base
    assertTrue(n >= 2 and n <= 3, "a sync every 10 s, got " .. n)
    -- Start just after a periodic one, so none falls inside the checks below.
    repeat
        base = syncs()
        w:Advance(0.5)
    until syncs() > base
    base = syncs()
    h.p.position = h.p.position + 2
    w:Advance(2)
    assertEqual(syncs(), base, "a 2 s wobble is not a jump")
    h.p.position = h.p.position + 20
    w:Advance(1)
    assertEqual(syncs(), base + 1, "a position jump")
    h.p.playing = false
    w:Advance(1)
    assertEqual(syncs(), base + 2, "pause")
    h.s:SetControl(true)
    w:Advance(1)
    assertEqual(syncs(), base + 3, "the control switch")
    h.p.trackId, h.p.title = Id(3), "Third"
    w:Advance(1)
    assertEqual(syncs(), base + 4, "a track change")
    assertEqual(w:Count("song", { from_name = "Host-Realm", chatType = "RAID" }) >= 1, true)
    -- The fields of a sync.
    local last
    for _, m in ipairs(w.sent) do if m.kind == "sync" and m.chatType == "RAID" then last = m end end
    assertEqual(last.f[1], "1")
    assertEqual(last.f[4], Id(3))
    assertEqual(last.f[6], "0")
    assertEqual(last.f[8], "1")
    assertNear(tonumber(last.f[7]), w:Server(), 1)
end)

test("together: the queue is sent on change, at most every 3 s, at most 10 songs", function()
    Load()
    local w, h, a = Party()
    w:Advance(6)
    local function queues() return w:Count("queue", { from_name = "Host-Realm", chatType = "RAID" }) end
    assertEqual(queues(), 0, "an empty queue is not announced")
    h.queue = {}
    for i = 1, 14 do h.queue[i] = { title = "Song " .. i, artist = "Band" } end
    w:Advance(0.5)
    local n = queues()
    assertTrue(n >= 1)
    assertEqual(#a.s:View().queue, 10)
    assertEqual(a.s:View().queue[1].title, "Song 1")
    assertEqual(a.s:View().queue[1].by, "")
    assertEqual(#h.s:View().queue, 10)
    h.queue = { { title = "Only", artist = "One" } }
    w:Advance(1)
    assertEqual(queues(), n, "not again inside 3 s")
    w:Advance(3)
    assertTrue(queues() > n)
    assertEqual(#a.s:View().queue, 1)
    assertEqual(a.s:View().queue[1].title, "Only")
    h.queue = {}
    w:Advance(4)
    assertEqual(#a.s:View().queue, 0)
end)

test("together: a host that cannot name the track still hosts; listeners only see", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = nil, title = "Local File", artist = "Me", playing = true })
    local l = w:Add("Lis-Realm")
    w.group["Host-Realm"], w.group["Lis-Realm"] = true, true
    assertTrue(h.s:Host()); h.s:Invite("group"); w:Settle()
    l.s:Accept(); w:Settle()
    w:Advance(12)
    assertEqual(#l.cmds, 0)
    assertEqual(l.s:View().song.title, "Local File")
    assertEqual(l.s:View().song.artist, "Me")
    assertEqual(PersonOf(l.s:View(), "Lis-Realm").hears, false)
    assertEqual(PersonOf(h.s:View(), "Lis-Realm").hears, false)
    -- Once the host's player can name a track they hear.
    h.p.trackId = Id(4)
    w:Advance(5)
    assertEqual(l.p.trackId, Id(4))
    assertEqual(PersonOf(l.s:View(), "Lis-Realm").hears, true)
end)

test("together: the host's session survives a reload and the listener keeps following", function()
    Load()
    local w, h, a, b, c = Party()
    w:Advance(12)
    h.s:SetControl(true)
    h.s:SetHelper("Bob-Realm", true)
    w:Advance(1)
    local saved = h.saved
    assertEqual(type(saved.sid), "string")
    assertEqual(saved.control, true)
    assertEqual(saved.carriers.group, true)
    assertEqual(saved.carriers.guild, true)
    assertEqual(#saved.people, 3)
    assertEqual(type(saved.time), "number")
    local syncFrom = w:Count("sync", { from_name = "Host-Realm" })
    local peopleFrom = w:Count("people", { from_name = "Host-Realm" })
    w:Advance(3)
    w:Reload(h)
    assertEqual(h.s:View().role, "host")
    assertEqual(h.s:View().controlOn, true)
    assertEqual(Names(h.s:View()), "Host-Realm,Ann-Realm,Bob-Realm,Cy-Realm")
    assertEqual(PersonOf(h.s:View(), "Bob-Realm").role, "helper")
    w:Advance(2)
    assertTrue(w:Count("sync", { from_name = "Host-Realm" }) > syncFrom, "it announces itself again")
    assertTrue(w:Count("people", { from_name = "Host-Realm" }) > peopleFrom)
    -- The listeners went on following and the session carries on.
    h.p.trackId = Id(6)
    w:Advance(4)
    for _, e in ipairs({ a, b, c }) do
        assertEqual(e.s:View().role, "listener")
        assertEqual(e.p.trackId, Id(6), e.name)
    end
    -- And the old session id still works: a listener's control message is carried out.
    local before = #h.cmds
    a.s:Control("pause")
    w:Settle()
    assertEqual(h.cmds[before + 1][1], "pause")
end)

test("together: a listener resumes after a reload and joins again", function()
    Load()
    local w, h, a = Party()
    w:Advance(12)
    local saved = a.saved
    assertEqual(saved.host, "Host-Realm")
    assertEqual(saved.sid, h.saved.sid)
    local joins = w:Count("join", { from_name = "Ann-Realm" })
    w:Advance(5)
    w:Reload(a)
    assertEqual(a.s:View().role, "listener")
    assertEqual(a.s:View().host, "Host-Realm")
    assertEqual(w:Count("join", { from_name = "Ann-Realm" }), joins + 1)
    w:Advance(5)
    assertEqual(a.s:View().song.title, "Song One")
    h.p.trackId = Id(5)
    w:Advance(5)
    assertEqual(a.p.trackId, Id(5))
end)

test("together: nothing is resumed after 120 seconds", function()
    Load()
    local w, h, a = Party()
    w:Advance(12)
    w.t = w.t + 130
    local savesBefore = h.saves
    w:Reload(h)
    assertEqual(h.s:View().role, "none")
    assertEqual(h.saved, nil)
    assertTrue(h.saves > savesBefore, "the old record is cleared")
    w:Reload(a)
    assertEqual(a.s:View().role, "none")
    assertEqual(a.saved, nil)
    -- Rubbish that was saved does not resume either.
    local e = w:Add("Odd-Realm", { saved = { kind = "host", time = w:Server() } })
    assertEqual(e.s:View().role, "none")
    local f = w:Add("Odd2-Realm", { saved = "nonsense" })
    assertEqual(f.s:View().role, "none")
end)

test("together: the view changes call changed(), idle ticks do not", function()
    Load()
    local w, _, a = Party()
    w:Advance(2)
    local n = a.changes
    assertTrue(n > 0)
    w:Advance(0.5)
    local idle = a.changes
    w:Advance(4)
    assertEqual(a.changes, idle, "a quiet session does not repaint")
end)

test("together: a host that ends, then hosts again, starts a clean session", function()
    Load()
    local w, h, a = Party()
    local sid = h.saved.sid
    h.s:End(); w:Settle()
    assertTrue(h.s:Host())
    assertTrue(h.saved.sid ~= sid)
    assertEqual(#h.s:View().people, 1)
    assertEqual(select(1, h.s:Host()), false, "already hosting")
    assertEqual(select(1, h.s:Leave()), false)
    assertEqual(select(1, a.s:Host()), true, "a released listener can host")
end)

test("together: a pending invite expires after 60 seconds", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), playing = true })
    local l = w:Add("Lis-Realm")
    h.s:Host()
    h.s:Invite("player", "Lis-Realm"); w:Settle()
    assertEqual(l.s:View().invite.host, "Host-Realm")
    local before = l.changes
    w:Advance(55)
    assertEqual(l.s:View().invite.host, "Host-Realm", "still there at 55 s")
    w:Advance(7)
    assertEqual(l.s:View().invite, nil, "gone after a minute")
    assertTrue(l.changes > before, "the view was told")
    assertEqual(select(1, l.s:Accept()), false, "Accept finds nothing")
    assertEqual(#l.cmds, 0, "and nothing was commanded")
    -- It was not a decline: a new invite from the same host is shown at once.
    h.s:Invite("player", "Lis-Realm"); w:Settle()
    assertEqual(l.s:View().invite.host, "Host-Realm")
    -- An expired invite is gone even when nothing ticked in between.
    local w2 = NewWorld()
    local h2 = w2:Add("Host-Realm", { trackId = Id(1), playing = true })
    local l2 = w2:Add("Lis-Realm")
    h2.s:Host(); h2.s:Invite("player", "Lis-Realm"); w2:Settle()
    w2.t = w2.t + 61
    assertEqual(l2.s:View().invite, nil)
    assertEqual(select(1, l2.s:Accept()), false)
end)

test("together: listeners keep alive every minute and a silent one is dropped after 150 seconds", function()
    Load()
    local w, h, a, b, c = Party()
    w:Advance(2)
    local joinsFrom = #w.sent
    local songFrom = w:Count("song", { from_name = "Host-Realm" })
    local peopleFrom = w:Count("people", { from_name = "Host-Realm" })
    local cmdsFrom = #a.cmds + #b.cmds + #c.cmds
    w:Advance(200)
    assertEqual(Names(h.s:View()), "Host-Realm,Ann-Realm,Bob-Realm,Cy-Realm", "everyone is still there")
    local joins = w:Count("join", { from_name = "Ann-Realm", from = joinsFrom })
    assertTrue(joins >= 3 and joins <= 4, "about one a minute, got " .. joins)
    assertEqual(w:Count("song", { from_name = "Host-Realm" }), songFrom, "a keep-alive announces nothing")
    assertEqual(w:Count("people", { from_name = "Host-Realm" }), peopleFrom, "and changes no list")
    assertEqual(#a.cmds + #b.cmds + #c.cmds, cmdsFrom, "the listeners stayed in step the whole time")

    -- Ann goes quiet (no ticks, so no keep-alive). Others carry on.
    a.silent = true
    local removedFrom = w:Count("removed")
    w:Advance(60)
    assertTrue(PersonOf(h.s:View(), "Ann-Realm") ~= nil, "not yet, under 150 s since the last keep-alive")
    w:Advance(100)
    assertEqual(PersonOf(h.s:View(), "Ann-Realm"), nil, "gone after 150 s of silence")
    assertTrue(PersonOf(h.s:View(), "Bob-Realm") ~= nil, "the others stay")
    assertEqual(w:Count("removed"), removedFrom, "no removed message: she may simply be back")
    w:Advance(3)
    assertEqual(Names(b.s:View()), "Host-Realm,Bob-Realm,Cy-Realm", "the others were told")
    -- Coming back, she joins again like anyone.
    a.silent = false
    a.s:Tick(); w:Advance(61)
    assertTrue(PersonOf(h.s:View(), "Ann-Realm") ~= nil, "her keep-alive brought her back in")
end)

test("together: a keep-alive join from a known listener is not a new join", function()
    Load()
    local w, h = Party()
    w:Advance(2)
    local sid = h.saved.sid
    local from = #w.sent
    h.s:OnMessage(Together.PREFIX_SYNC, Raw("join", sid, "1", "k"), "WHISPER", "Ann-Realm")
    w:Advance(1)
    assertEqual(#w.sent, from, "nothing is sent back")
    assertEqual(#h.s:View().people, 4)
    -- An old-style join (no flag) still re-announces, which a reloaded listener needs.
    h.s:OnMessage(Together.PREFIX_SYNC, Raw("join", sid, "1"), "WHISPER", "Ann-Realm")
    w:Advance(1)
    assertTrue(#w.sent > from, "a real join gets the state again")
    -- A keep-alive from someone the host does not know is a join.
    h.s:OnMessage(Together.PREFIX_SYNC, Raw("join", sid, "1", "k"), "WHISPER", "New-Realm")
    assertTrue(PersonOf(h.s:View(), "New-Realm") ~= nil)
    -- A banned player's keep-alive is refused as before.
    h.s:Remove("Bob-Realm")
    local removed = w:Count("removed")
    h.s:OnMessage(Together.PREFIX_SYNC, Raw("join", sid, "1", "k"), "WHISPER", "Bob-Realm")
    assertEqual(PersonOf(h.s:View(), "Bob-Realm"), nil)
    assertEqual(w:Count("removed"), removed + 1)
end)

test("together: any message from a listener counts as being heard", function()
    Load()
    local w, h, a = Party()
    w:Advance(2)
    a.silent = true
    w:Advance(100)
    a.s:Say("still here")
    w:Advance(100)
    assertTrue(PersonOf(h.s:View(), "Ann-Realm") ~= nil, "a chat line 100 s ago keeps her")
    w:Advance(60)
    assertEqual(PersonOf(h.s:View(), "Ann-Realm"), nil)
end)

test("together: whispers do not use the per-prefix budget, but at most 20 go out a second", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), playing = true })
    h.s:Host()
    local from = #w.sent
    for i = 1, 15 do h.s:Invite("player", ("Pal%02d-Realm"):format(i)) end
    assertEqual(w:Count("invite", { from = from }), 15, "15 whispers at once, more than the burst of ten")

    local w2 = NewWorld()
    local h2 = w2:Add("Host-Realm", { trackId = Id(1), playing = true })
    h2.s:Host()
    local from2 = #w2.sent
    for i = 1, 35 do h2.s:Invite("player", ("Pal%02d-Realm"):format(i)) end
    assertEqual(w2:Count("invite", { from = from2 }), 20, "20 in the first second")
    w2:Advance(1)
    assertEqual(w2:Count("invite", { from = from2 }), 35, "the rest in the next")
    -- In no window of one second are there more than twenty.
    local times = {}
    for i = from2 + 1, #w2.sent do if w2.sent[i].chatType == "WHISPER" then times[#times + 1] = w2.sent[i].t end end
    for i = 1, #times do
        local n = 0
        for j = i, #times do if times[j] - times[i] < 1 then n = n + 1 end end
        assertTrue(n <= 20, "more than twenty whispers inside one second")
    end

    -- Group messages keep the game's burst of ten even while whispers flow.
    local w3 = NewWorld()
    local h3 = w3:Add("Host-Realm", { trackId = Id(1), playing = true })
    w3.group["Host-Realm"] = true
    h3.s:Host(); h3.s:Invite("group")
    local base = #w3.sent
    for i = 1, 12 do h3.s:Invite("player", ("Pal%02d-Realm"):format(i)) end
    local group = 0
    for i = base + 1, #w3.sent do if w3.sent[i].chatType == "RAID" then group = group + 1 end end
    assertEqual(w3:Count("invite", { from = base, chatType = "WHISPER" }), 12, "whispers unaffected by the group sends")
    assertTrue(group <= 10, "group traffic still holds to its burst")
end)

test("together: every chat line carries a number that only goes up, even past the 100 line cap", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), playing = true })
    h.s:Host()
    h.s:Say("one"); h.s:Say("two")
    local chat = h.s:View().chat
    assertTrue(chat[2].id > chat[1].id, "increasing")
    local last = chat[2].id
    for i = 1, 130 do
        w.t = w.t + 1
        h.s:Say("line " .. i)
    end
    chat = h.s:View().chat
    assertEqual(#chat, 100, "capped")
    assertEqual(chat[100].id, last + 130, "the newest keeps counting")
    assertEqual(chat[1].id, chat[100].id - 99, "and the oldest is 99 behind it")
    h.s:End()
    h.s:Host()
    h.s:Say("again")
    assertTrue(h.s:View().chat[1].id > last + 130, "a new session does not start over")
end)

-- ---------------------------------------------------------------------------
-- Sending: a refused destination does not stall the rest.

test("together: a refused group send does not hold back the whispers queued behind it", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), playing = true })
    local mode, log = "all", {}
    h.deps.send = function(_, text, chatType, target)
        if mode == "all" or (mode == "raid" and chatType == "RAID") then return false end
        log[#log + 1] = { kind = Fields(text)[2], chatType = chatType, target = target }
        return true
    end
    h.s:Host()
    h.s:Invite("group")
    h.s:Invite("player", "Aa-Realm")
    h.s:Invite("player", "Bb-Realm")
    assertTrue(h.s:HasPending(), "everything is refused and waits")
    mode = "raid"
    h.s:Tick()
    assertEqual(#log, 2, "both whispers went out in the one pump")
    assertEqual(log[1].target, "Aa-Realm")
    assertEqual(log[2].target, "Bb-Realm")
    assertTrue(h.s:HasPending(), "the group invite is still queued")
    mode = "ok"
    h.s:Tick()
    assertEqual(#log, 3)
    assertEqual(log[3].chatType, "RAID")
    assertEqual(h.s:HasPending(), false)
end)

test("together: whispers to one person keep their order when an earlier one is refused", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), playing = true })
    local refuse, log = true, {}
    h.deps.send = function(_, text, _, target)
        if refuse then return false end
        log[#log + 1] = Fields(text)[2] .. ":" .. target
        return true
    end
    h.s:Host()
    h.s:Invite("player", "Aa-Realm")
    h.s:Invite("player", "Aa-Realm")
    refuse = false
    h.s:Tick()
    assertEqual(#log, 2)
end)

-- ---------------------------------------------------------------------------
-- Sending after the session is over.

local function ByName(w, h, count)
    for i = 1, count do
        local name = ("Pal%03d-Realm"):format(i)
        h.s.invited[#h.s.invited + 1] = name
        h.s:OnMessage(Together.PREFIX_SYNC, Raw("join", h.s.sid, "1"), "WHISPER", name)
    end
    w:Advance(30)
end

test("together: the ended messages beyond the whisper limit still go out after the session is over", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), playing = true })
    h.s:Host()
    ByName(w, h, 30)
    w.t = w.t + 2
    local base = #w.sent
    assertTrue(h.s:End())
    assertEqual(h.s:View().role, "none")
    assertEqual(w:Count("ended", { from = base }), 20, "the whisper limit")
    assertTrue(h.s:HasPending())
    w.t = w.t + 1
    h.s:Tick()
    assertEqual(w:Count("ended", { from = base }), 30, "the rest follow on a tick without a session")
    assertEqual(h.s:HasPending(), false)
end)

test("together: a queued ending that can never be sent is given up on", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), playing = true })
    h.s:Host()
    ByName(w, h, 3)
    w.refuse = true
    h.s:End()
    assertTrue(h.s:HasPending())
    w.t = w.t + 200
    h.s:Tick()
    assertEqual(h.s:HasPending(), false, "so the tick can stop")
end)

-- ---------------------------------------------------------------------------
-- Chat relay and the queue bound.

local function Crowd(count)
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), playing = true })
    h.s:Host()
    local list = {}
    for i = 1, count do
        local e = w:Add(("Lis%02d-Realm"):format(i))
        assertTrue(h.s:Invite("player", e.name))
        list[i] = e
    end
    w:Settle()
    for _, e in ipairs(list) do assertTrue(e.s:Accept()) end
    w:Settle()
    w:Advance(30)
    return w, h, list
end

test("together: the host relays at most five chat lines a second in all", function()
    Load()
    local w, h, list = Crowd(8)
    local base = #w.sent
    for _, e in ipairs(list) do assertTrue(e.s:Say("hello " .. e.name)) end
    w:Settle()
    assertEqual(#h.s:View().chat, 5, "five lines shown and relayed, the rest dropped")
    w:Advance(4)
    assertEqual(w:Count("chat", { from = base }), 5 * 8, "five lines to each of the eight, no more")
    assertTrue(list[1].s:Say("again"))
    w:Settle()
    assertEqual(#h.s:View().chat, 6, "the next second has room again")
end)

test("together: a send queue is bounded and sync still goes out first under a flood", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), playing = true })
    w.group["Host-Realm"] = true
    h.s:Host()
    h.s:Invite("group")
    w.refuse = true
    for i = 1, 700 do h.s:Invite("player", ("Flood%03d-Realm"):format(i)) end
    local q = h.s.q[Together.PREFIX_SYNC]
    assertEqual(#q, 600, "bounded")
    assertEqual(q[1].target, "Flood101-Realm", "the oldest went first")
    h.s:SetControl(true)
    h.s:Tick()
    assertEqual(#h.s.q[Together.PREFIX_SYNC], 600, "still bounded")
    local hasSync = false
    for _, e in ipairs(h.s.q[Together.PREFIX_SYNC]) do if e.kind == "sync" then hasSync = true end end
    assertTrue(hasSync, "a sync displaces an older, lower class entry")
    w.refuse = false
    local base = #w.sent
    h.s:Tick()
    assertEqual(w.sent[base + 1].kind, "sync", "sync first")
end)

-- ---------------------------------------------------------------------------
-- The listener's own player.

test("together: a refused command is not an attempt and never ends in unavailable", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), title = "S", artist = "A", playing = true, position = 10 })
    local l = w:Add("Lis-Realm")
    local refuse = true
    local apply = l.deps.command
    l.deps.command = function(cmd, a, b)
        if refuse then
            l.cmds[#l.cmds + 1] = { cmd, a, b, at = w.t }
            return false
        end
        return apply(cmd, a, b)
    end
    w.group["Host-Realm"], w.group["Lis-Realm"] = true, true
    h.s:Host(); h.s:Invite("group"); w:Settle()
    l.s:Accept(); w:Settle()
    w:Advance(15)
    assertEqual(l.s:View().song.unavailable, false, "never attempted, so never unavailable")
    assertTrue(#l.cmds >= 4, "it keeps trying at the normal pace")
    refuse = false
    w:Advance(4)
    assertEqual(l.p.trackId, Id(1), "and the song starts once the command is accepted")
    assertEqual(l.s:View().song.unavailable, false)
end)

test("together: a player with no track id that is playing is waited for, then the normal rule resumes", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), title = "S", artist = "A", playing = true, position = 10 })
    local l = w:Add("Lis-Realm", { apply = false, playing = true })
    w.group["Host-Realm"], w.group["Lis-Realm"] = true, true
    h.s:Host(); h.s:Invite("group"); w:Settle()
    l.s:Accept(); w:Settle()
    w:Advance(30)
    assertEqual(#l.cmds, 0, "nothing is sent to a player that is busy with something else")
    assertEqual(l.s:View().song.unavailable, false)
    assertEqual(l.s:View().song.holding, true)
    w:Advance(35)
    assertEqual(l.s:View().song.holding, false)
    assertEqual(l.cmds[1] and l.cmds[1][1], "playTrack", "after a minute it tries as usual")
    w:Advance(12)
    assertEqual(l.s:View().song.unavailable, true)
end)

test("together: a player on another song is still tried and marked unavailable as before", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), title = "S", artist = "A", playing = true, position = 10 })
    local l = w:Add("Lis-Realm", { apply = false, playing = true, trackId = Id(9) })
    w.group["Host-Realm"], w.group["Lis-Realm"] = true, true
    h.s:Host(); h.s:Invite("group"); w:Settle()
    l.s:Accept(); w:Settle()
    assertEqual(l.s:View().song.holding, false)
    w:Advance(12)
    assertEqual(l.s:View().song.unavailable, true)
end)

-- ---------------------------------------------------------------------------
-- Remembered names are bounded.

test("together: the lists of remote names hold at most 200 names, oldest dropped first", function()
    Load()
    local w = NewWorld()
    local h = w:Add("Host-Realm", { trackId = Id(1), playing = true })
    h.s:Host()
    for i = 1, 250 do h.s:Invite("player", ("Inv%03d-Realm"):format(i)) end
    assertEqual(#h.s.invited, 200)
    assertEqual(h.s.invited[1], "Inv051-Realm")
    for i = 1, 250 do
        local name = ("Ban%03d-Realm"):format(i)
        h.s:OnMessage(Together.PREFIX_SYNC, Raw("join", h.s.sid, "1"), "WHISPER", name)
        assertTrue(h.s:Remove(name))
    end
    assertEqual(#h.s.banned, 200)
    assertEqual(h.s.banned[1], "Ban051-Realm")
    for i = 1, 250 do h.s:Mute(("Mut%03d-Realm"):format(i), true) end
    local muted = 0
    for _ in pairs(h.s.muted) do muted = muted + 1 end
    assertEqual(muted, 200)
    assertEqual(h.s.muted["mut001-realm"], nil)
    assertTrue(h.s.muted["mut250-realm"] ~= nil)

    local l = w:Add("Lis-Realm")
    for i = 1, 250 do
        local host = ("Hst%03d-Realm"):format(i)
        l.s:OnMessage(Together.PREFIX_SYNC, Raw("invite", "sid12345", host, ""), "WHISPER", host)
        assertTrue(l.s:Decline())
        w.t = w.t + 1
    end
    local declined = 0
    for _ in pairs(l.s.declined) do declined = declined + 1 end
    assertEqual(declined, 200)
    assertEqual(l.s.declined["hst001-realm"], nil)
    assertTrue(l.s.declined["hst250-realm"] ~= nil)
end)

-- ---------------------------------------------------------------------------
-- A spammed join.

test("together: a repeated join brings the full state at most once in five seconds", function()
    Load()
    local w, h = Party()
    local base = #w.sent
    for _ = 1, 10 do h.s:OnMessage(Together.PREFIX_SYNC, Raw("join", h.s.sid, "1"), "WHISPER", "Ann-Realm") end
    assertEqual(w:Count("song", { from = base, target = "Ann-Realm" }), 1, "one answer to the first")
    w.t = w.t + 5
    h.s:OnMessage(Together.PREFIX_SYNC, Raw("join", h.s.sid, "1"), "WHISPER", "Ann-Realm")
    assertEqual(w:Count("song", { from = base, target = "Ann-Realm" }), 2, "and one again later")
end)

-- ---------------------------------------------------------------------------
-- A saved session belongs to the character that made it.

test("together: a saved session is resumed only by the character that saved it", function()
    Load()
    local w, h, a = Party()
    w:Advance(12)
    assertEqual(h.saved.me, "Host-Realm", "the host's record names its character")
    assertEqual(a.saved.me, "Ann-Realm", "the listener's record names its character")
    local other = w:Add("Other-Realm", { saved = h.saved })
    assertEqual(other.s:View().role, "none", "another character does not host the record")
    assertEqual(other.saved, nil, "and the record is discarded")
    local joins = w:Count("join", { from_name = "Other-Realm" })
    local second = w:Add("Second-Realm", { saved = a.saved })
    assertEqual(second.s:View().role, "none", "another character does not join as the listener")
    assertEqual(w:Count("join", { from_name = "Second-Realm" }), joins, "and sends no join")
    local old = w:Add("Old-Realm", { saved = { kind = "listener", sid = "abc", host = "Host-Realm",
        time = w:Server() } })
    assertEqual(old.s:View().role, "none", "a record with no character is not resumed")
    w:Reload(a)
    assertEqual(a.s:View().role, "listener", "the same character still resumes")
end)

-- ---------------------------------------------------------------------------
-- A request the player's side refused.

test("together: a host's request that the player refused says why and is not recorded or announced", function()
    Load()
    local w, h, a = Party()
    h.down = true
    local sent = #w.sent
    local ok, why = h.s:Request(Id(7), "Fresh", "Band", "now")
    assertEqual(ok, false)
    assertEqual(why, "notConnected")
    ok, why = h.s:Request(Id(8), "Later", "Band", "queue")
    assertEqual(ok, false)
    assertEqual(why, "notConnected")
    h.queue = { { title = "Later", artist = "Band" } }
    w:Advance(4)
    assertEqual(h.s:View().queue[1].by, "", "a refused song is not credited to anyone")
    assertEqual(#h.s:View().chat, 0, "nothing was announced")
    assertEqual(w:Count("note", { from = sent }), 0)
    h.down = false
    assertTrue(h.s:Request(Id(8), "Later", "Band", "queue"))
    w:Advance(4)
    assertEqual(h.s:View().queue[1].by, "Host-Realm")
    assertEqual(a.s:View().chat[1].mode, "q")
end)

test("together: a listener's request the host cannot carry out is neither recorded nor announced", function()
    Load()
    local w, h, a = Party()
    h.s:SetControl(true)
    w:Advance(2)
    h.down = true
    local sent = #w.sent
    assertTrue(a.s:Request(Id(8), "Later", "Band", "queue"))
    w:Advance(2)
    assertEqual(w:Count("note", { from = sent }), 0)
    assertEqual(#a.s:View().chat, 0)
    h.queue = { { title = "Later", artist = "Band" } }
    w:Advance(4)
    assertEqual(h.s:View().queue[1].by, "")
end)

-- ---------------------------------------------------------------------------
-- The host says what it carried out.

test("together: a carried-out request is announced to everyone as a note", function()
    Load()
    local w, h, a, b = Party()
    h.s:SetControl(true)
    w:Advance(2)
    assertTrue(a.s:Request(Id(7), "Fresh", "Band", "now"))
    w:Advance(2)
    assertTrue(b.s:Request(Id(8), "Later", "Band", "queue"))
    w:Advance(2)
    for _, e in ipairs({ h, a, b }) do
        local chat = e.s:View().chat
        assertEqual(#chat, 2, e.name)
        assertEqual(chat[1].mode, "n")
        assertEqual(chat[1].from, "Ann-Realm")
        assertEqual(chat[1].text, "Fresh")
        assertEqual(chat[2].mode, "q")
        assertEqual(chat[2].from, "Bob-Realm")
        assertEqual(chat[2].text, "Later")
    end
    -- It goes out on the chat prefix, last in line.
    for _, m in ipairs(w.sent) do
        if m.kind == "note" then assertEqual(m.prefix, Together.PREFIX_CHAT) end
    end
    -- The host's own pick is announced too.
    assertTrue(h.s:Request(Id(9), "Mine", "Me", "queue"))
    w:Advance(2)
    assertEqual(h.s:View().chat[3].from, "Host-Realm")
    assertEqual(a.s:View().chat[3].text, "Mine")
end)

test("together: a note counts only from the host of this session, and is cleaned and escaped", function()
    Load()
    local _, h, a = Party()
    local sid = h.saved.sid
    local text = Raw("note", sid, "Eve-Realm", "n", "Song")
    a.s:OnMessage(Together.PREFIX_CHAT, text, "WHISPER", "Bob-Realm")
    a.s:OnMessage(Together.PREFIX_CHAT, Raw("note", "OTHERSID", "Eve-Realm", "n", "Song"), "WHISPER", "Host-Realm")
    a.s:OnMessage(Together.PREFIX_CHAT, Raw("note", sid, "Eve-Realm", "x", "Song"), "WHISPER", "Host-Realm")
    a.s:OnMessage(Together.PREFIX_CHAT, Raw("note", sid, "Eve-Realm", "n", ""), "WHISPER", "Host-Realm")
    a.s:OnMessage(Together.PREFIX_CHAT, Raw("note", sid, "Eve-Realm", "n"), "WHISPER", "Host-Realm")
    a.s:OnMessage(Together.PREFIX_SYNC, text, "WHISPER", "Host-Realm")
    h.s:OnMessage(Together.PREFIX_CHAT, text, "WHISPER", "Ann-Realm")
    assertEqual(#a.s:View().chat, 0, "from the wrong sender, session, mode or prefix nothing is shown")
    assertEqual(#h.s:View().chat, 0, "a host takes no notes")
    a.s:OnMessage(Together.PREFIX_CHAT, Raw("note", sid, "Eve|cffff0000-Realm", "q", "So|Hurl" .. string.rep("n", 200)),
        "WHISPER", "Host-Realm")
    local line = a.s:View().chat[1]
    assertEqual(line.mode, "q")
    assertEqual(line.from, "Eve||cffff0000-Realm", "the escape character is doubled")
    assertTrue(line.text:find("^So||Hurl"), "and so is it in the title")
    assertTrue(#line.text <= 80 + 1, "the title is clipped")
    a.s:Mute("Eve|cffff0000-Realm", true)
    a.s:OnMessage(Together.PREFIX_CHAT, Raw("note", sid, "Eve|cffff0000-Realm", "q", "Again"), "WHISPER", "Host-Realm")
    assertEqual(#a.s:View().chat, 1, "a muted player's notes are not shown")
end)

-- ---------------------------------------------------------------------------
-- A host that is never heard.

test("together: a host never heard from after joining is unreachable after 15 seconds", function()
    Load()
    local w = NewWorld()
    local l = w:Add("Lis-Realm")
    l.s:OnMessage(Together.PREFIX_SYNC, Raw("invite", "SID12345", "Host-Realm", ""), "WHISPER", "Host-Realm")
    assertTrue(l.s:Accept())
    w:Advance(14)
    assertEqual(l.s:View().role, "listener")
    w:Advance(2)
    assertEqual(l.s:View().role, "none")
    assertEqual(l.s:View().endReason, "unreachable")
    assertEqual(l.saved, nil)
end)

test("together: a host heard once is waited for, not given up on at 15 seconds", function()
    Load()
    local w, h, a = Party()
    h.silent = true
    w:Advance(20)
    assertEqual(a.s:View().role, "listener")
    assertEqual(a.s:View().endReason, nil)
end)

-- ---------------------------------------------------------------------------
-- What this player can play changes after joining.

test("together: a listener who becomes able to play tells the host at once, at most every 5 seconds", function()
    Load()
    local w, h, a = Party({ annCanPlay = false })
    assertEqual(PersonOf(h.s:View(), "Ann-Realm").hears, false)
    local joins = w:Count("join", { from_name = "Ann-Realm" })
    a.p.canPlayTrack = true
    w:Advance(1)
    assertEqual(w:Count("join", { from_name = "Ann-Realm" }), joins + 1, "told within a second")
    w:Advance(3)
    assertEqual(PersonOf(h.s:View(), "Ann-Realm").hears, true, "the host knows")
    assertEqual(PersonOf(a.s:View(), "Ann-Realm").hears, true, "and the people list says so")
    a.p.canPlayTrack = false
    w:Advance(1)
    a.p.canPlayTrack = true
    w:Advance(1)
    a.p.canPlayTrack = false
    w:Advance(8)
    assertTrue(w:Count("join", { from_name = "Ann-Realm" }) <= joins + 3, "a flapping flag is rate limited")
    assertEqual(PersonOf(h.s:View(), "Ann-Realm").hears, false)
end)

-- ---------------------------------------------------------------------------
-- Leaving takes back what was handed to the player.

test("together: leaving, being removed and the end all withdraw the session's pending commands", function()
    Load()
    local w, h, a, b, c = Party()
    assertEqual(a.withdrawn, nil)
    assertTrue(a.s:Leave())
    assertEqual(a.withdrawn, 1, "leaving")
    assertTrue(h.s:Remove("Bob-Realm"))
    w:Settle()
    assertEqual(b.withdrawn, 1, "removed")
    assertTrue(h.s:End())
    w:Settle()
    assertEqual(c.withdrawn, 1, "ended")
    assertEqual(h.withdrawn, nil, "the host follows nobody")
end)

test("together: a queue changed by a song request goes out at once, inside the 3 s spacing", function()
    Load()
    local w, h, a = Party()
    w:Advance(6)
    local function queues() return w:Count("queue", { from_name = "Host-Realm", chatType = "RAID" }) end
    h.queue = { { title = "First", artist = "Band" } }
    w:Advance(0.5)
    local n = queues()
    assertTrue(n >= 1)
    assertTrue(h.s:Request(Id(5), "Asked For", "Band", "queue"))
    h.queue = { { title = "First", artist = "Band" }, { title = "Asked For", artist = "Band" } }
    w:Advance(0.5)
    assertTrue(queues() > n, "sent without waiting out the spacing")
    assertEqual(a.s:View().queue[2].title, "Asked For")
    assertEqual(a.s:View().queue[2].by, "Host-Realm")
end)
