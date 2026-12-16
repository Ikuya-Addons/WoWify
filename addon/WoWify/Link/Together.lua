local _, ns = ...

-- The Listen Along session: one host plays, the people it let in follow along,
-- everyone can see who is there, what is coming and chat. Pure logic. Nothing
-- here calls the game: the clock, the player's own music, the addon-message
-- send, the ignore list, the saved variables and the commands to the player's
-- own Spotify all come in through `deps`, so the headless specs can run any
-- number of sessions against each other in memory.
--
-- WIRE. A message is text of at most 255 bytes without NUL. Fields are separated
-- by one control character (US, byte 31) that is stripped from every text a
-- player can influence, so a field can never run into the next one. The first
-- three fields of every message are
--     1 | kind | session id
-- (format version, kind, the short random token the host made). A message that
-- does not parse, has another version or names another session is ignored.
--
-- Sync prefix, host to listeners (after the three common fields):
--     invite   host name, note
--     song     track id, title, artist, duration
--     sync     track id, position, playing 1/0, server time, control 1/0, sequence
--     people   generation, offset, total, then name, role h/p/l, hears 1/0 per person
--     queue    generation, offset, total, then title, artist, by per song
--     removed  reason ("removed" or "full")
--     ended
-- Sync prefix, listener to host:
--     join     can play 1/0, optionally "k" (a keep-alive: sent every minute so the
--              host knows the listener is there; it changes and announces nothing
--              for a listener the host already has)
--     leave
--     control  action, seconds (seek only)
--     request  track id, title, artist, mode n (now) / q (queue)
--     helper   "control" 1/0, or "remove" name (honoured from helpers only)
-- Chat prefix: `say` (listener to host: text), `chat` (host to all: who, text) and
-- `note` (host to all: who, mode n/q, title: a song request the host carried out; the
-- receiver words it from its own texts, never from the sender's).
-- A list (people, queue) that does not fit one message is split; the parts carry
-- the same generation and an offset, and a receiver shows a list only once it has
-- all of it.
--
-- HUB. The host sends each update once per carrier in use (RAID, GUILD) plus one
-- whisper per listener it was told about by name. A listener sends only to the
-- host, by whisper. The host relays chat and the people list.
--
-- SENDING. One queue per prefix with the game's budget (burst 10, one regained a
-- second). Whispers do not use that budget (the game does not throttle them outside
-- instances); at most 20 whispers go out in any second instead. Lower number first: sync, then song/people/queue,
-- then chat. A refused send stays queued and the rest of the queue goes on to other
-- destinations; anything older than 10 s is dropped except `ended` and `removed`
-- (which wait up to two minutes); a newer sync/song/people/queue replaces an unsent
-- older one for the same target. A queue holds at most 600 entries, the oldest of
-- the lowest class going first, and the host relays at most five chat lines a second.
--
-- Text that came from other players reaches the view with the game's escape
-- character doubled, so it can never become a link or a colour.

ns.Link = ns.Link or {}
local Together = {}
ns.Link.Together = Together

Together.PREFIX_SYNC = "WoWifySync"
Together.PREFIX_CHAT = "WoWifyChat"
Together.MAX_PEOPLE = 40

local PREFIX_SYNC, PREFIX_CHAT = Together.PREFIX_SYNC, Together.PREFIX_CHAT

local VERSION = "1"
local SEP = "\31"
local MAX_MESSAGE = 255
local MAX_CHAT = 180
local MAX_CHAT_LINES = 100
local NAME_MAX = 48
local TITLE_MAX = 80
local ARTIST_MAX = 60
local NOTE_MAX = 60
local ID_MAX = 32
local MAX_QUEUE_SHOWN = 10
local SID_LENGTH = 8
local SID_ALPHABET = "abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"

local BUDGET_BURST = 10          -- the game's addon-message budget, per prefix
local STALE_AFTER = 10           -- an unsent message this old is dropped
local DRIFT = 3                  -- seconds off before a listener seeks
local COMMAND_GAP = 3            -- at most one command to the player this often
local SYNC_EVERY = 10
local QUEUE_EVERY = 3
local WAIT_AFTER = 30
local END_AFTER = 120
local RESUME_WITHIN = 120
local UNAVAILABLE_AFTER = 10
local INVITE_COOLDOWN = 60
local INVITE_LIFETIME = 60       -- an invite nobody answered goes away after this
local KEEPALIVE_EVERY = 60       -- a listener tells the host it is still there
local LISTENER_SILENCE = 150     -- the host forgets a listener it has not heard from
local WHISPER_LIMIT = 20         -- whispers sent in any one second
local CHAT_BURST = 4
local RELAY_PER_SECOND = 5       -- chat lines the host relays in all, in any second
local MAX_QUEUED = 600           -- entries in one send queue
local KEEP_LIMIT = 120           -- an ended/removed that cannot be sent for this long is given up
local MAX_REMEMBERED = 200       -- names kept in each table keyed by remote names
local RESEND_EVERY = 5           -- a spammed join brings the full state this often at most
local UNREACHABLE_AFTER = 15     -- a host never heard from after joining is not there
local HOLD_FOR = 60              -- seconds to wait for a player busy with something else

local SYNC_KINDS = {
    invite = true, song = true, sync = true, people = true, queue = true, removed = true, ended = true,
    join = true, leave = true, control = true, request = true, helper = true,
}
local CHAT_KINDS = { say = true, chat = true, note = true }
local PRIORITY = {
    sync = 1, ended = 1, removed = 1,
    song = 2, people = 2, queue = 2, invite = 2, join = 2, leave = 2, control = 2, request = 2, helper = 2,
    chat = 3, say = 3, note = 4,
}
local KEEP_WHEN_STALE = { ended = true, removed = true }
local REPLACEABLE = { sync = true, song = true, people = true, queue = true }
local ROLE_CODE = { host = "h", helper = "p", listener = "l" }
local CODE_ROLE = { h = "host", p = "helper", l = "listener" }
-- How many fields follow the common three; the two lists carry at least their header.
local ARITY = {
    invite = 2, song = 4, sync = 6, removed = 1, ended = 0, join = 1, leave = 0, control = 2, request = 4,
    helper = 2, chat = 2, say = 1, note = 3,
}
local ACTIONS = { pause = true, resume = true, next = true, previous = true, seek = true }
local INVITE_CARRIERS = { RAID = true, PARTY = true, INSTANCE_CHAT = true, GUILD = true, WHISPER = true }

-- ---------------------------------------------------------------------------
-- Text helpers.

local function Key(name) return (tostring(name or ""):lower()) end

local function SplitRealm(name)
    local short, realm = name:match("^([^%-]+)%-(.+)$")
    if short then return short, realm end
    return name, nil
end

-- The game hands names with or without the realm; two names are the same player
-- when they agree on the name and do not disagree on a realm both of them have.
local function Same(a, b)
    if type(a) ~= "string" or type(b) ~= "string" or a == "" or b == "" then return false end
    local la, lb = a:lower(), b:lower()
    if la == lb then return true end
    local nameA, realmA = SplitRealm(la)
    local nameB, realmB = SplitRealm(lb)
    if nameA ~= nameB then return false end
    if realmA == nil or realmB == nil then return true end
    -- The game spells one realm with or without its spaces, hyphens and apostrophes.
    return realmA:gsub("[%s%-']", "") == realmB:gsub("[%s%-']", "")
end

-- Cuts to at most `max` bytes without leaving half of a multi-byte character.
local function Clip(s, max)
    if #s <= max then return s end
    local cut = max
    while cut > 0 do
        local b = s:byte(cut + 1)
        if b and b >= 128 and b < 192 then cut = cut - 1 else break end
    end
    return s:sub(1, cut)
end

-- Control characters (which include the separator) are removed, then the text is clipped.
local function Clean(s, max)
    if type(s) ~= "string" then s = s == nil and "" or tostring(s) end
    s = s:gsub("%c", "")
    return Clip(s, max)
end

local function Esc(s) return (s:gsub("|", "||")) end

local function Num(n) return ("%.0f"):format(n) end
local function Bool(b) return b and "1" or "0" end

local function ValidId(s)
    if type(s) == "string" and #s > 0 and #s <= ID_MAX and not s:find("[^%w]") then return s end
    return ""
end

local function Lower(s) return (tostring(s or ""):lower()) end

-- ---------------------------------------------------------------------------
-- Wire.

local function Split(text)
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

-- Returns kind, session id and the fields after those, or nil.
local function Parse(prefix, text)
    if type(text) ~= "string" or #text > MAX_MESSAGE or text:find("\0", 1, true) then return nil end
    local known
    if prefix == PREFIX_SYNC then known = SYNC_KINDS elseif prefix == PREFIX_CHAT then known = CHAT_KINDS end
    if not known then return nil end
    local parts = Split(text)
    local kind, sid = parts[2], parts[3]
    if parts[1] ~= VERSION or not kind or not known[kind] or not sid or sid == "" then return nil end
    local fields = {}
    for i = 4, #parts do fields[#fields + 1] = parts[i] end
    return kind, sid, fields
end

-- Fields must already be cleaned strings. nil when the message would not fit.
local function Make(kind, sid, ...)
    local text = table.concat({ VERSION, kind, sid, ... }, SEP)
    if #text > MAX_MESSAGE then return nil end
    return text
end

-- Packs a list into as many messages as it takes. Each item is an array of
-- already cleaned strings.
local function Pack(kind, sid, gen, items)
    local total = #items
    local out, nextItem = {}, 1
    repeat
        local first = nextItem
        local head = table.concat({ VERSION, kind, sid, Num(gen), tostring(first - 1), tostring(total) }, SEP)
        local text = head
        while nextItem <= total do
            local item = table.concat(items[nextItem], SEP)
            if #text + 1 + #item > MAX_MESSAGE and nextItem > first then break end
            text = text .. SEP .. item
            nextItem = nextItem + 1
        end
        if #text <= MAX_MESSAGE then out[#out + 1] = text end
    until nextItem > total
    return out
end

-- ---------------------------------------------------------------------------

local Session = {}
Session.__index = Session

local function Mark(self) self.dirty = true end

local function Flush(self)
    if self.dirty then
        self.dirty = false
        if self.deps.changed then self.deps.changed() end
    end
end

-- Everything that belongs to one session, back to nothing. What outlives a
-- session (send queues, mutes, declined invites, chat shown) is not touched.
local function Reset(self)
    self.role = "none"
    self.sid, self.host = nil, nil
    self.people, self.banned, self.invited = {}, {}, {}
    self.carriers = { group = false, guild = false }
    self.control = false
    self.requests = {}
    self.songKey, self.hostSong, self.cur = nil, nil, nil
    self.peopleSig, self.queueSig, self.queueAt, self.queueSeen = nil, "", nil, ""
    self.forceSync = false
    self.lost = {}
    self.rate, self.rx, self.relays = {}, {}, {}
    self.song, self.sync = nil, nil
    self.peopleView, self.queueView = {}, {}
    self.lastHostMsg, self.waiting, self.heard = nil, false, false
    self.joinCanPlay = nil
    self.unavailable, self.tried, self.lastCmd, self.lastSeq = nil, nil, nil, -1
    self.holding, self.holdSince = false, nil
    self.savedAt = 0
    self.joinedAt = nil
end

local function NextSeq(self)
    self.seq = self.seq + 1
    return self.seq
end

local function NewSid(self)
    local random = self.deps.random or math.random
    local chars = {}
    for i = 1, SID_LENGTH do
        local at = random(1, #SID_ALPHABET)
        chars[i] = SID_ALPHABET:sub(at, at)
    end
    return table.concat(chars)
end

local function MyName(self) return Clean(self.deps.me(), NAME_MAX) end

local function FindPerson(self, name)
    for i, person in ipairs(self.people) do
        if Same(person.name, name) then return i, person end
    end
end

-- An invite nobody answered goes away by itself.
local function PendingExpired(self)
    local pending = self.pending
    return pending ~= nil and self.deps.now() - pending.at >= INVITE_LIFETIME
end

local function ExpirePending(self)
    if PendingExpired(self) then
        self.pending = nil
        Mark(self)
    end
end

-- A list of remote names that keeps the newest MAX_REMEMBERED.
local function AppendBounded(list, name)
    list[#list + 1] = name
    if #list > MAX_REMEMBERED then table.remove(list, 1) end
end

-- A table keyed by remote names, with the same bound; `self.order` says which is oldest.
local function Remember(self, field, key, value)
    local map, order = self[field], self.order[field]
    self.counter = self.counter + 1
    map[key], order[key] = value, self.counter
    local count, oldest, oldestAt = 0, nil, nil
    for k in pairs(map) do
        count = count + 1
        local at = order[k] or 0
        if not oldestAt or at < oldestAt then oldest, oldestAt = k, at end
    end
    if count > MAX_REMEMBERED then map[oldest], order[oldest] = nil, nil end
end

local function IsBanned(self, name)
    for _, banned in ipairs(self.banned) do if Same(banned, name) then return true end end
    return false
end

local function InvitedByName(self, name)
    for _, invited in ipairs(self.invited) do if Same(invited, name) then return true end end
    return false
end

local function IsMuted(self, name)
    for _, muted in pairs(self.muted) do if Same(muted, name) then return true end end
    return false
end

local function IsHelperSelf(self)
    for _, person in ipairs(self.peopleView) do
        if Same(person.name, self.deps.me()) and person.role == "helper" then return true end
    end
    return false
end

-- Whether this player may use the transport and make requests right now.
local function MayControl(self)
    if self.role == "host" then return true end
    if self.role ~= "listener" then return false end
    return self.control or IsHelperSelf(self)
end

-- ---------------------------------------------------------------------------
-- Sending.

local function Enqueue(self, prefix, kind, text, chatType, target)
    self.counter = self.counter + 1
    local q = self.q[prefix]
    q[#q + 1] = { prefix = prefix, kind = kind, text = text, chatType = chatType, target = target,
        prio = PRIORITY[kind] or 2, at = self.deps.now(), n = self.counter }
    if #q > MAX_QUEUED then
        -- Full: the oldest entry of the lowest class goes (chat, then lists, then sync).
        local victim, worst = 1, 0
        for i, e in ipairs(q) do
            if e.prio > worst then victim, worst = i, e.prio end
        end
        self.lost[q[victim].kind] = true
        table.remove(q, victim)
    end
end

function Session:IsHosting()
    return self.role == "host"
end

function Session:HasPending()
    return #self.q[PREFIX_SYNC] > 0 or #self.q[PREFIX_CHAT] > 0
end

local function DropQueued(self, prefix, kind, chatType, target)
    local q = self.q[prefix]
    for i = #q, 1, -1 do
        local e = q[i]
        if e.kind == kind and e.chatType == chatType and e.target == target then table.remove(q, i) end
    end
end

-- Everything except what must still be told (`ended`, `removed`) is forgotten.
local function Purge(self)
    for _, prefix in ipairs({ PREFIX_SYNC, PREFIX_CHAT }) do
        local kept = {}
        for _, e in ipairs(self.q[prefix]) do
            if KEEP_WHEN_STALE[e.kind] then kept[#kept + 1] = e end
        end
        self.q[prefix] = kept
    end
end

local function QueueTo(self, kind, texts, chatType, target)
    local prefix = CHAT_KINDS[kind] and PREFIX_CHAT or PREFIX_SYNC
    if REPLACEABLE[kind] then DropQueued(self, prefix, kind, chatType, target) end
    for _, text in ipairs(texts) do Enqueue(self, prefix, kind, text, chatType, target) end
end

local function Targets(self)
    local list = {}
    if self.carriers.group then list[#list + 1] = { "RAID" } end
    if self.carriers.guild then list[#list + 1] = { "GUILD" } end
    for _, person in ipairs(self.people) do
        if person.byName then list[#list + 1] = { "WHISPER", person.name } end
    end
    return list
end

local function Broadcast(self, kind, texts)
    for _, target in ipairs(Targets(self)) do QueueTo(self, kind, texts, target[1], target[2]) end
end

local function ToHost(self, kind, text)
    if text then QueueTo(self, kind, { text }, "WHISPER", self.host) end
end

local function ByPriority(a, b)
    if a.prio ~= b.prio then return a.prio < b.prio end
    return a.n < b.n
end

local function Pump(self)
    if self.pumping then return end
    self.pumping = true
    local d = self.deps
    local t = d.now()
    local whispers = self.whispers
    while whispers[1] and t - whispers[1] >= 1 do table.remove(whispers, 1) end
    for _, prefix in ipairs({ PREFIX_SYNC, PREFIX_CHAT }) do
        local q, bucket = self.q[prefix], self.bucket[prefix]
        local elapsed = t - bucket.at
        if elapsed > 0 then bucket.tokens = math.min(BUDGET_BURST, bucket.tokens + elapsed) end
        bucket.at = t
        for i = #q, 1, -1 do
            local e = q[i]
            local age = t - e.at
            if KEEP_WHEN_STALE[e.kind] then
                if age > KEEP_LIMIT then table.remove(q, i) end
            elseif age > STALE_AFTER then
                -- A list or song that never went out is announced again by the host's next tick.
                self.lost[e.kind] = true
                table.remove(q, i)
            end
        end
        if #q > 0 then
            -- One pass over the queue in sending order. An entry that is refused, or has no
            -- budget, stays queued and shuts its destination for the rest of the pass, so the
            -- order within one destination is kept and the other destinations go on.
            local order = {}
            for i, e in ipairs(q) do order[i] = e end
            table.sort(order, ByPriority)
            local shut, sent = {}, {}
            for _, e in ipairs(order) do
                local whisper = e.chatType == "WHISPER"
                local room = whisper and #whispers < WHISPER_LIMIT or (not whisper and bucket.tokens >= 1)
                if not whisper and not room and #whispers >= WHISPER_LIMIT then break end
                local dest = e.chatType .. SEP .. (e.target or "")
                if not shut[dest] then
                    if room and d.send(e.prefix, e.text, e.chatType, e.target) then
                        sent[e] = true
                        if whisper then
                            whispers[#whispers + 1] = t
                        else
                            bucket.tokens = bucket.tokens - 1
                        end
                    else
                        shut[dest] = true
                    end
                end
            end
            -- A send may have run other code that changed the queue: filter it as it is now.
            local kept = {}
            for _, e in ipairs(self.q[prefix]) do
                if not sent[e] then kept[#kept + 1] = e end
            end
            self.q[prefix] = kept
        end
    end
    self.pumping = false
end

-- ---------------------------------------------------------------------------
-- Saving.

local function Persist(self)
    local d = self.deps
    if self.role == "host" then
        local people = {}
        for _, person in ipairs(self.people) do
            people[#people + 1] = { name = person.name, role = person.role, canPlay = person.canPlay,
                byName = person.byName }
        end
        local banned, invited = {}, {}
        for _, name in ipairs(self.banned) do banned[#banned + 1] = name end
        for _, name in ipairs(self.invited) do invited[#invited + 1] = name end
        d.save({ kind = "host", me = MyName(self), sid = self.sid, people = people, control = self.control,
            carriers = { group = self.carriers.group, guild = self.carriers.guild },
            banned = banned, invited = invited, time = d.serverTime() })
    elseif self.role == "listener" then
        d.save({ kind = "listener", me = MyName(self), sid = self.sid, host = self.host, time = d.serverTime() })
    end
    self.savedAt = d.now()
end

-- ---------------------------------------------------------------------------
-- Host: what it announces.

local function SongInfo(p)
    local duration = tonumber(p.duration) or 0
    return { trackId = ValidId(p.trackId), title = Clean(p.title, TITLE_MAX), artist = Clean(p.artist, ARTIST_MAX),
        duration = math.max(0, math.floor(duration)) }
end

local function SongText(self)
    local s = self.hostSong
    return Make("song", self.sid, s.trackId, s.title, s.artist, Num(s.duration))
end

local function SyncText(self, pos, playing)
    return Make("sync", self.sid, self.hostSong.trackId, ("%.1f"):format(pos), Bool(playing),
        Num(self.deps.serverTime()), Bool(self.control), Num(NextSeq(self)))
end

local function Expected(cur, t)
    if not cur then return 0 end
    return cur.pos + (cur.playing and (t - cur.at) or 0)
end

local function PeopleList(self)
    local list = { { name = MyName(self), role = "host", hears = true } }
    local hasTrack = self.hostSong ~= nil and self.hostSong.trackId ~= ""
    for _, person in ipairs(self.people) do
        list[#list + 1] = { name = Clean(person.name, NAME_MAX), role = person.role,
            hears = (person.canPlay and hasTrack) and true or false }
    end
    return list
end

local function PeopleTexts(self, list)
    local items = {}
    for i, person in ipairs(list) do items[i] = { person.name, ROLE_CODE[person.role], Bool(person.hears) } end
    return Pack("people", self.sid, NextSeq(self), items)
end

local function PeopleSync(self, force)
    local list = PeopleList(self)
    local sig = {}
    for i, person in ipairs(list) do sig[i] = person.name .. ":" .. person.role .. ":" .. Bool(person.hears) end
    sig = table.concat(sig, "|")
    if not force and sig == self.peopleSig then return end
    self.peopleSig = sig
    Broadcast(self, "people", PeopleTexts(self, list))
    Mark(self)
end

-- The host's next songs, each with who asked for it when the host carried the request out.
local function BuildQueue(self)
    local out, used = {}, {}
    local list = self.deps.queue() or {}
    for i = 1, math.min(#list, MAX_QUEUE_SHOWN) do
        local entry = list[i]
        local title, artist = Clean(entry.title, TITLE_MAX), Clean(entry.artist, ARTIST_MAX)
        local by = ""
        for j, request in ipairs(self.requests) do
            if not used[j] and Lower(request.title) == Lower(title) and Lower(request.artist) == Lower(artist) then
                used[j], by = true, request.by
                break
            end
        end
        out[i] = { title = title, artist = artist, by = by }
    end
    return out
end

local function QueueSig(list)
    local parts = {}
    for i, entry in ipairs(list) do parts[i] = entry.title .. SEP .. entry.artist .. SEP .. entry.by end
    return table.concat(parts, "\n")
end

local function QueueTexts(self, list)
    local items = {}
    for i, entry in ipairs(list) do items[i] = { entry.title, entry.artist, entry.by } end
    return Pack("queue", self.sid, NextSeq(self), items)
end

local function QueueSync(self, t)
    local list = BuildQueue(self)
    local sig = QueueSig(list)
    if sig ~= self.queueSeen then
        self.queueSeen = sig
        Mark(self)
    end
    if sig == self.queueSig then return end
    if self.queueAt and t - self.queueAt < QUEUE_EVERY then return end
    self.queueSig, self.queueAt = sig, t
    Broadcast(self, "queue", QueueTexts(self, list))
end

-- What a newcomer (or someone who reloaded) needs to catch up.
local function SendState(self, name)
    local d = self.deps
    local t = d.now()
    local texts = { SongText(self) }
    QueueTo(self, "song", texts, "WHISPER", name)
    local cur = self.cur
    if cur then
        QueueTo(self, "sync", { SyncText(self, Expected(cur, t), cur.playing) }, "WHISPER", name)
    end
    QueueTo(self, "queue", QueueTexts(self, BuildQueue(self)), "WHISPER", name)
    QueueTo(self, "people", PeopleTexts(self, PeopleList(self)), "WHISPER", name)
end

local function ForgetRequest(self, info)
    for i, request in ipairs(self.requests) do
        if Lower(request.title) == Lower(info.title) and Lower(request.artist) == Lower(info.artist) then
            table.remove(self.requests, i)
            return
        end
    end
end

-- The host's own player, looked at about twice a second.
local function HostTick(self)
    local d = self.deps
    local t = d.now()
    local p = d.player() or {}
    local info = SongInfo(p)
    local key = info.trackId ~= "" and info.trackId or (info.title .. SEP .. info.artist)
    local playing = p.playing and true or false
    local pos = math.max(0, tonumber(p.position) or 0)
    local songChanged = key ~= self.songKey
    if songChanged then
        self.songKey, self.hostSong = key, info
        ForgetRequest(self, info)
        Broadcast(self, "song", { SongText(self) })
        Mark(self)
    end
    local cur = self.cur
    if songChanged or self.forceSync or not cur or playing ~= cur.playing
        or math.abs(pos - Expected(cur, t)) > DRIFT or t - cur.at >= SYNC_EVERY then
        self.forceSync = false
        self.cur = { pos = pos, at = t, playing = playing }
        Broadcast(self, "sync", { SyncText(self, pos, playing) })
    end
    for i = #self.people, 1, -1 do
        local person = self.people[i]
        if person.heard and t - person.heard >= LISTENER_SILENCE then
            table.remove(self.people, i)
            Persist(self)
            Mark(self)
        end
    end
    local lost = self.lost
    self.lost = {}
    if lost.song and not songChanged then Broadcast(self, "song", { SongText(self) }) end
    PeopleSync(self, lost.people)
    if lost.queue then self.queueSig, self.queueAt = nil, nil end
    QueueSync(self, t)
    if t - self.savedAt >= SYNC_EVERY then Persist(self) end
end

-- ---------------------------------------------------------------------------
-- Chat.

-- `mode` marks a line that is not someone's chat but a note about a song request
-- ("n" played, "q" added): `from` is who asked, `text` the song's title.
local function AddChat(self, from, text, mode)
    local lines = self.chat
    self.chatSeq = self.chatSeq + 1
    lines[#lines + 1] = { id = self.chatSeq, from = Esc(from), text = Esc(text), mode = mode }
    if #lines > MAX_CHAT_LINES then table.remove(lines, 1) end
    Mark(self)
end

-- The host's side: rate limit per sender, show, relay.
local function HostChat(self, from, text)
    text = Clean(text, MAX_CHAT)
    if text == "" then return false, "empty" end
    local me = self.deps.me()
    if not Same(from, me) and self.deps.isIgnored(from) then return false, "ignored" end
    local t = self.deps.now()
    local key = Key(from)
    local bucket = self.rate[key] or { tokens = CHAT_BURST, at = t }
    bucket.tokens = math.min(CHAT_BURST, bucket.tokens + math.max(0, t - bucket.at))
    bucket.at = t
    self.rate[key] = bucket
    if bucket.tokens < 1 then return false, "rate" end
    -- The host relays only so many lines in all, whoever sent them; the rest are dropped.
    local relays = self.relays
    while relays[1] and t - relays[1] >= 1 do table.remove(relays, 1) end
    if #relays >= RELAY_PER_SECOND then return false, "rate" end
    relays[#relays + 1] = t
    bucket.tokens = bucket.tokens - 1
    local who = Clean(from, NAME_MAX)
    if not IsMuted(self, from) then AddChat(self, who, text) end
    Broadcast(self, "chat", { Make("chat", self.sid, who, text) })
    return true
end

-- ---------------------------------------------------------------------------
-- Host: carrying out what listeners ask.

local function Transport(self, action, arg)
    if action == "seek" then self.deps.command("seek", arg) else self.deps.command(action) end
end

-- Tells everyone what the host just did for a request (the host's own chat too).
local function Announce(self, by, mode, title)
    local who = Clean(by, NAME_MAX)
    local code = mode == "now" and "n" or "q"
    title = Clean(title, TITLE_MAX)
    if not IsMuted(self, who) then AddChat(self, who, title, code) end
    Broadcast(self, "note", { Make("note", self.sid, who, code, title) })
end

-- Returns true, or false and the reason it was not done: the player cannot play
-- a chosen song, or the player's side refused the command (the link is down).
local function CarryOutRequest(self, trackId, title, artist, mode, by)
    local p = self.deps.player() or {}
    if not p.canPlayTrack then return false, "cannotPlay" end
    local result
    if mode == "now" then
        result = self.deps.command("playTrack", trackId, 0)
    else
        result = self.deps.command("queueTrack", trackId)
    end
    if result == false then return false, "notConnected" end
    if mode ~= "now" then
        self.requests[#self.requests + 1] = { title = title, artist = artist, by = by }
        if #self.requests > 20 then table.remove(self.requests, 1) end
        -- Someone is waiting to see this in "Up next": the changed queue goes out as
        -- soon as the player shows it, without the usual spacing between queue messages.
        self.queueAt = nil
    end
    Announce(self, by, mode, title)
    return true
end

local function SetControlHost(self, on)
    if self.control == on then return end
    self.control = on
    self.forceSync = true
    Persist(self)
    Mark(self)
end

local function RemovePerson(self, name, why)
    local index, person = FindPerson(self, name)
    if not person then return false, "unknown" end
    table.remove(self.people, index)
    if why then
        AppendBounded(self.banned, person.name)
        QueueTo(self, "removed", { Make("removed", self.sid, why) }, "WHISPER", person.name)
    end
    PeopleSync(self, false)
    Persist(self)
    Mark(self)
    return true
end

-- ---------------------------------------------------------------------------
-- Host: messages from listeners.

local HOST_HANDLERS = {}

function HOST_HANDLERS.join(self, f, sender)
    if self.deps.isIgnored(sender) then return end
    local keepAlive = f[2] == "k"
    local name = Clean(sender, NAME_MAX)
    if IsBanned(self, name) then
        QueueTo(self, "removed", { Make("removed", self.sid, "removed") }, "WHISPER", sender)
        return
    end
    local canPlay = f[1] == "1"
    local _, person = FindPerson(self, name)
    -- A keep-alive from someone the host already has only says they are there.
    if person and keepAlive and person.canPlay == canPlay then return end
    local t = self.deps.now()
    if person then
        person.canPlay = canPlay
        if person.resent and t - person.resent < RESEND_EVERY then
            -- Asked for the state a moment ago: only what the join itself changed is told.
            PeopleSync(self, false)
            Mark(self)
            return
        end
    else
        if #self.people >= Together.MAX_PEOPLE then
            QueueTo(self, "removed", { Make("removed", self.sid, "full") }, "WHISPER", sender)
            return
        end
        -- With no group or guild invited, a whisper is the only way to this listener,
        -- whatever spelling of the name the invite was typed with.
        local byName = InvitedByName(self, name) or not (self.carriers.group or self.carriers.guild)
        person = { name = name, role = "listener", canPlay = canPlay, byName = byName, heard = t }
        self.people[#self.people + 1] = person
        Persist(self)
    end
    person.resent = t
    SendState(self, person.name)
    PeopleSync(self, false)
    Mark(self)
end

function HOST_HANDLERS.leave(self, _, sender)
    RemovePerson(self, sender, nil)
end

function HOST_HANDLERS.control(self, f, sender)
    local _, person = FindPerson(self, sender)
    if not person or not (self.control or person.role == "helper") then return end
    local action = f[1]
    if not ACTIONS[action] then return end
    local arg
    if action == "seek" then
        arg = tonumber(f[2])
        if not arg or arg < 0 or arg > 1e6 then return end
    end
    Transport(self, action, arg)
end

function HOST_HANDLERS.request(self, f, sender)
    local _, person = FindPerson(self, sender)
    if not person or not (self.control or person.role == "helper") then return end
    local trackId = ValidId(f[1])
    local mode = f[4] == "n" and "now" or (f[4] == "q" and "queue" or nil)
    if trackId == "" or not mode then return end
    CarryOutRequest(self, trackId, Clean(f[2], TITLE_MAX), Clean(f[3], ARTIST_MAX), mode, Clean(sender, NAME_MAX))
end

function HOST_HANDLERS.helper(self, f, sender)
    local _, person = FindPerson(self, sender)
    if not person or person.role ~= "helper" then return end
    if f[1] == "control" then
        SetControlHost(self, f[2] == "1")
    elseif f[1] == "remove" then
        local _, target = FindPerson(self, f[2])
        if target and target.role == "listener" then RemovePerson(self, target.name, "removed") end
    end
end

function HOST_HANDLERS.say(self, f, sender)
    local _, person = FindPerson(self, sender)
    if not person then return end
    HostChat(self, person.name, f[1])
end

-- ---------------------------------------------------------------------------
-- Listener: following the host.

local function Issue(self, name, a, b)
    local t = self.deps.now()
    if self.lastCmd and t - self.lastCmd < COMMAND_GAP then return false end
    self.lastCmd = t
    -- A command the player's side refused (the companion link is down) was not an
    -- attempt; it is tried again at the next gap. Nothing at all counts as accepted.
    if self.deps.command(name, a, b) == false then return false end
    return true
end

-- Works out what the player should be doing to be where the host is, and does at
-- most one thing. Run on every sync and every tick, so a correction that had to
-- wait for the 3 second gap is recomputed from the situation as it is by then.
local function FollowStep(self)
    if self.role ~= "listener" or self.waiting then return end
    local sync = self.sync
    if not sync or sync.trackId == "" then return end
    local d = self.deps
    local p = d.player() or {}
    if not p.canPlayTrack then return end
    local t = d.now()
    local hostPos = sync.pos
    if sync.playing then hostPos = hostPos + math.max(0, d.serverTime() - sync.st) end
    if p.trackId == sync.trackId then
        self.tried = nil
        if self.unavailable == sync.trackId then
            self.unavailable = nil
            Mark(self)
        end
        if (p.playing and true or false) ~= sync.playing then
            Issue(self, sync.playing and "resume" or "pause")
        elseif math.abs((tonumber(p.position) or 0) - hostPos) > DRIFT then
            Issue(self, "seek", hostPos)
        end
        return
    end
    if self.unavailable == sync.trackId then return end
    -- A player that plays something with no track id (an advert, a local file) is left
    -- alone for a while: its own state says nothing about whether the song can be played.
    local busy = (p.trackId == nil or p.trackId == "") and p.playing
    if not busy then
        self.holdSince = nil
    else
        self.holdSince = self.holdSince or t
        if t - self.holdSince < HOLD_FOR then
            self.holding, self.tried = true, nil
            return
        end
    end
    local tried = self.tried
    if tried and tried.trackId == sync.trackId then
        if t - tried.at >= UNAVAILABLE_AFTER then
            self.unavailable, self.tried = sync.trackId, nil
            Mark(self)
            Issue(self, "pause")
        end
        return
    end
    if Issue(self, "playTrack", sync.trackId, hostPos) then
        self.tried = { trackId = sync.trackId, at = t }
    end
end

local function Follow(self)
    local was = self.holding
    self.holding = false
    FollowStep(self)
    if self.holding ~= was then Mark(self) end
end

-- Takes a list part; returns the whole list once every part of one generation is in.
local function Assemble(self, kind, f, arity, maxTotal)
    local gen, offset, total = tonumber(f[1]), tonumber(f[2]), tonumber(f[3])
    if not gen or not offset or not total or total < 0 or total > maxTotal or offset < 0
        or offset % 1 ~= 0 or total % 1 ~= 0 then
        return nil
    end
    local buf = self.rx[kind]
    if buf and gen < buf.gen then return nil end
    if not buf or gen > buf.gen then
        buf = { gen = gen, total = total, items = {}, got = 0, done = false }
        self.rx[kind] = buf
    end
    if buf.done or total ~= buf.total then return nil end
    local count = #f - 3
    if count % arity ~= 0 then return nil end
    for k = 0, count / arity - 1 do
        local index = offset + k + 1
        if index > total then return nil end
        if not buf.items[index] then
            local item = {}
            for j = 1, arity do item[j] = f[3 + k * arity + j] end
            buf.items[index] = item
            buf.got = buf.got + 1
        end
    end
    if buf.got == total then
        buf.done = true
        return buf.items
    end
    return nil
end

local function StopListening(self, reason)
    -- Following stops at once: a play or seek not yet shown to the player is taken back.
    if self.deps.withdraw then self.deps.withdraw() end
    Reset(self)
    self.endReason = reason
    self.deps.save(nil)
    Mark(self)
end

local LISTENER_HANDLERS = {}

function LISTENER_HANDLERS.song(self, f)
    self.song = { trackId = ValidId(f[1]), title = Clean(f[2], TITLE_MAX), artist = Clean(f[3], ARTIST_MAX),
        duration = math.max(0, tonumber(f[4]) or 0) }
    Mark(self)
end

function LISTENER_HANDLERS.sync(self, f)
    local pos, st, seq = tonumber(f[2]), tonumber(f[4]), tonumber(f[6])
    if not pos or not st or not seq or #f ~= 6 then return end
    if seq <= self.lastSeq then return end
    self.lastSeq = seq
    local trackId, playing, control = ValidId(f[1]), f[3] == "1", f[5] == "1"
    local old = self.sync
    if not old or old.trackId ~= trackId or old.playing ~= playing or self.control ~= control then Mark(self) end
    if old and old.trackId ~= trackId then
        self.unavailable, self.tried, self.holdSince = nil, nil, nil
    end
    self.control = control
    self.sync = { trackId = trackId, pos = pos, playing = playing, st = st }
    Follow(self)
end

function LISTENER_HANDLERS.people(self, f)
    local items = Assemble(self, "people", f, 3, Together.MAX_PEOPLE + 1)
    if not items then return end
    local view = {}
    for i, item in ipairs(items) do
        view[i] = { name = Clean(item[1], NAME_MAX), role = CODE_ROLE[item[2]] or "listener", hears = item[3] == "1" }
    end
    self.peopleView = view
    Mark(self)
end

function LISTENER_HANDLERS.queue(self, f)
    local items = Assemble(self, "queue", f, 3, MAX_QUEUE_SHOWN)
    if not items then return end
    local view = {}
    for i, item in ipairs(items) do
        view[i] = { title = Clean(item[1], TITLE_MAX), artist = Clean(item[2], ARTIST_MAX),
            by = Clean(item[3], NAME_MAX) }
    end
    self.queueView = view
    Mark(self)
end

function LISTENER_HANDLERS.chat(self, f)
    local from, text = Clean(f[1], NAME_MAX), Clean(f[2], MAX_CHAT)
    if from == "" or text == "" then return end
    if self.deps.isIgnored(from) or IsMuted(self, from) then return end
    AddChat(self, from, text)
end

function LISTENER_HANDLERS.note(self, f)
    local who, title = Clean(f[1], NAME_MAX), Clean(f[3], TITLE_MAX)
    if who == "" or title == "" or (f[2] ~= "n" and f[2] ~= "q") then return end
    if self.deps.isIgnored(who) or IsMuted(self, who) then return end
    AddChat(self, who, title, f[2])
end

function LISTENER_HANDLERS.removed(self, f)
    StopListening(self, f[1] == "full" and "full" or "removed")
end

function LISTENER_HANDLERS.ended(self)
    StopListening(self, "ended")
end

-- ---------------------------------------------------------------------------
-- Receiving.

local function OnInvite(self, f, sender, chatType, sid)
    ExpirePending(self)
    -- Why the last invite was not shown, for the debug readout: one word, kept in memory only.
    self.inviteDrop = nil
    if self.role ~= "none" or self.pending then self.inviteDrop = "busy"; return end
    local d = self.deps
    if d.invitesEnabled and not d.invitesEnabled() then self.inviteDrop = "invites off"; return end
    if d.isIgnored(sender) then self.inviteDrop = "ignored"; return end
    if not INVITE_CARRIERS[chatType] then self.inviteDrop = "channel " .. tostring(chatType); return end
    -- The host is whoever the game says sent this. The name the message carries is not
    -- compared: a client may spell the sender (a surname, a realm) unlike the host itself does.
    local declined = self.declined[Key(sender)]
    if declined and d.now() - declined < INVITE_COOLDOWN then self.inviteDrop = "declined lately"; return end
    self.pending = { host = sender, sid = sid, note = Clean(f[2], NOTE_MAX), at = d.now(), carrier = chatType }
    Mark(self)
end

local function Receive(self, prefix, text, chatType, sender)
    local kind, sid, f = Parse(prefix, text)
    if not kind or type(sender) ~= "string" or sender == "" then return end
    if Same(sender, self.deps.me()) then return end
    if ARITY[kind] then
        if #f ~= ARITY[kind] and not (kind == "join" and #f == 2 and f[2] == "k") then return end
    elseif #f < 3 then
        return
    end
    if kind == "invite" then
        OnInvite(self, f, sender, chatType, sid)
    elseif self.role == "host" and HOST_HANDLERS[kind] then
        if sid == self.sid then
            local _, person = FindPerson(self, sender)
            if person then person.heard = self.deps.now() end
            HOST_HANDLERS[kind](self, f, sender)
        end
    elseif self.role == "listener" and LISTENER_HANDLERS[kind] then
        if sid == self.sid and Same(sender, self.host) then
            self.lastHostMsg, self.heard = self.deps.now(), true
            if self.waiting then
                self.waiting = false
                Mark(self)
            end
            LISTENER_HANDLERS[kind](self, f)
        end
    end
end

local function ListenerTick(self)
    local d = self.deps
    local t = d.now()
    local age = t - self.lastHostMsg
    if age >= END_AFTER then
        StopListening(self, "timeout")
        return
    end
    -- Nothing at all since joining: the host is not there (the waiting rule is for a
    -- host that was heard at least once).
    if not self.heard and age >= UNREACHABLE_AFTER then
        StopListening(self, "unreachable")
        return
    end
    local waiting = age >= WAIT_AFTER
    if waiting ~= self.waiting then
        self.waiting = waiting
        Mark(self)
    end
    Follow(self)
    if self.joinedAt then
        local p = d.player() or {}
        local can = Bool(p.canPlayTrack)
        -- Besides the minute's keep-alive, one at once when what this player can do
        -- changed since the host last heard (the companion reports a moment after joining).
        local changed = can ~= self.joinCanPlay and t - self.joinedAt >= RESEND_EVERY
        if changed or t - self.joinedAt >= KEEPALIVE_EVERY then
            self.joinedAt, self.joinCanPlay = t, can
            ToHost(self, "join", Make("join", self.sid, can, "k"))
        end
    end
    if t - self.savedAt >= SYNC_EVERY then Persist(self) end
end

-- ---------------------------------------------------------------------------
-- The public methods. Each pumps the send queues and reports a changed view.

local function Public(name, fn)
    Session[name] = function(self, ...)
        local ok, why = fn(self, ...)
        Pump(self)
        Flush(self)
        return ok, why
    end
end

Public("Host", function(self)
    if self.role ~= "none" then return false, "busy" end
    local d = self.deps
    self.pending = nil
    Reset(self)
    self.role, self.sid = "host", NewSid(self)
    self.seq = d.serverTime() * 100
    self.chat = {}
    self.endReason = nil
    HostTick(self)
    Persist(self)
    Mark(self)
    return true
end)

Public("Invite", function(self, kind, name)
    if self.role ~= "host" then return false, "notHost" end
    local text = Make("invite", self.sid, MyName(self), "")
    if kind == "group" then
        self.carriers.group = true
        QueueTo(self, "invite", { text }, "RAID")
    elseif kind == "guild" then
        self.carriers.guild = true
        QueueTo(self, "invite", { text }, "GUILD")
    elseif kind == "player" then
        name = Clean(name, NAME_MAX)
        if name == "" or Same(name, self.deps.me()) then return false, "invalid" end
        if not InvitedByName(self, name) then AppendBounded(self.invited, name) end
        local _, person = FindPerson(self, name)
        if person then person.byName = true end
        QueueTo(self, "invite", { text }, "WHISPER", name)
    else
        return false, "invalid"
    end
    Persist(self)
    Mark(self)
    return true
end)

Public("End", function(self)
    if self.role ~= "host" then return false, "notHost" end
    local sid = self.sid
    Purge(self)
    Broadcast(self, "ended", { Make("ended", sid) })
    Reset(self)
    self.deps.save(nil)
    Mark(self)
    return true
end)

Public("SetControl", function(self, on)
    on = on and true or false
    if self.role == "host" then
        SetControlHost(self, on)
        return true
    end
    -- A helper's switch goes to the host, which checks the sender.
    if self.role == "listener" and IsHelperSelf(self) then
        ToHost(self, "helper", Make("helper", self.sid, "control", Bool(on)))
        return true
    end
    return false, "notAllowed"
end)

Public("SetHelper", function(self, name, on)
    if self.role ~= "host" then return false, "notHost" end
    local _, person = FindPerson(self, name)
    if not person then return false, "unknown" end
    person.role = on and "helper" or "listener"
    PeopleSync(self, false)
    Persist(self)
    Mark(self)
    return true
end)

Public("Remove", function(self, name)
    if self.role == "host" then
        local _, person = FindPerson(self, name)
        if not person then return false, "unknown" end
        return RemovePerson(self, person.name, "removed")
    end
    if self.role == "listener" and IsHelperSelf(self) then
        if type(name) ~= "string" or name == "" then return false, "invalid" end
        local target
        for _, person in ipairs(self.peopleView) do
            if Same(person.name, name) then target = person end
        end
        if not target then return false, "unknown" end
        if target.role ~= "listener" then return false, "notAllowed" end
        ToHost(self, "helper", Make("helper", self.sid, "remove", Clean(name, NAME_MAX)))
        return true
    end
    return false, "notAllowed"
end)

Public("Accept", function(self)
    ExpirePending(self)
    local inv = self.pending
    if not inv or self.role ~= "none" then return false, "noInvite" end
    local d = self.deps
    self.pending = nil
    Reset(self)
    self.role, self.sid, self.host = "listener", inv.sid, inv.host
    self.lastHostMsg = d.now()
    self.chat = {}
    self.endReason = nil
    local p = d.player() or {}
    ToHost(self, "join", Make("join", self.sid, Bool(p.canPlayTrack)))
    self.joinedAt, self.joinCanPlay = d.now(), Bool(p.canPlayTrack)
    Persist(self)
    Mark(self)
    return true
end)

Public("Decline", function(self)
    ExpirePending(self)
    local inv = self.pending
    if not inv then return false, "noInvite" end
    self.pending = nil
    Remember(self, "declined", Key(inv.host), self.deps.now())
    Mark(self)
    return true
end)

Public("Leave", function(self)
    if self.role ~= "listener" then return false, "notListening" end
    Purge(self)
    ToHost(self, "leave", Make("leave", self.sid))
    StopListening(self, "left")
    return true
end)

Public("Say", function(self, text)
    if self.role == "none" then return false, "notInSession" end
    text = Clean(text, MAX_CHAT)
    if text == "" then return false, "empty" end
    if self.role == "host" then return HostChat(self, self.deps.me(), text) end
    QueueTo(self, "say", { Make("say", self.sid, text) }, "WHISPER", self.host)
    return true
end)

Public("Mute", function(self, name, on)
    if type(name) ~= "string" or name == "" then return false, "invalid" end
    if on then
        Remember(self, "muted", Key(name), name)
    else
        for key, muted in pairs(self.muted) do
            if Same(muted, name) then self.muted[key], self.order.muted[key] = nil, nil end
        end
    end
    Mark(self)
    return true
end)

Public("Control", function(self, action, arg)
    if self.role == "none" then return false, "notInSession" end
    if not ACTIONS[action] then return false, "invalid" end
    if action == "seek" then
        arg = tonumber(arg)
        if not arg or arg < 0 or arg > 1e6 then return false, "invalid" end
    end
    if self.role == "host" then
        Transport(self, action, arg)
        return true
    end
    if not MayControl(self) then return false, "locked" end
    ToHost(self, "control", Make("control", self.sid, action, arg and ("%.1f"):format(arg) or ""))
    return true
end)

Public("Request", function(self, trackId, title, artist, mode)
    if self.role == "none" then return false, "notInSession" end
    trackId = ValidId(trackId)
    if trackId == "" or (mode ~= "now" and mode ~= "queue") then return false, "invalid" end
    title, artist = Clean(title, TITLE_MAX), Clean(artist, ARTIST_MAX)
    if self.role == "host" then
        return CarryOutRequest(self, trackId, title, artist, mode, MyName(self))
    end
    if not MayControl(self) then return false, "locked" end
    ToHost(self, "request", Make("request", self.sid, trackId, title, artist, mode == "now" and "n" or "q"))
    return true
end)

Public("OnMessage", function(self, prefix, text, chatType, sender)
    Receive(self, prefix, text, chatType, sender)
end)

-- An invite this player was already shown, asked for again (a click on the link of
-- its chat line after the window timed out).
Public("OnInviteAgain", function(self, sid, sender, chatType)
    sid = ValidId(sid)
    if sid == "" or type(sender) ~= "string" or sender == "" then return false, "invalid" end
    if self.pending and self.pending.sid == sid then return true end
    OnInvite(self, { "", "" }, sender, chatType, sid)
    return true
end)

Public("Tick", function(self)
    ExpirePending(self)
    if self.role == "host" then
        HostTick(self)
    elseif self.role == "listener" then
        ListenerTick(self)
    end
end)

-- ---------------------------------------------------------------------------
-- The view.

function Session:View()
    local role = self.role
    local v = { role = role, people = {}, queue = {}, chat = {}, waiting = self.waiting, endReason = self.endReason }
    v.host = role == "host" and MyName(self) or self.host
    if self.pending and not PendingExpired(self) then
        v.invite = { host = self.pending.host, note = self.pending.note, sid = self.pending.sid,
            carrier = self.pending.carrier }
    end
    v.canControl = MayControl(self)
    v.controlOn = (role == "host" or role == "listener") and self.control or false
    v.locked = role == "listener" and not v.canControl

    local people
    if role == "host" then people = PeopleList(self) elseif role == "listener" then people = self.peopleView end
    for i, person in ipairs(people or {}) do
        v.people[i] = { name = Esc(person.name), role = person.role, hears = person.hears,
            muted = IsMuted(self, person.name) }
    end

    local queue = self.queueView
    if role == "host" then queue = BuildQueue(self) end
    for i, entry in ipairs(queue) do
        v.queue[i] = { title = Esc(entry.title), artist = Esc(entry.artist), by = Esc(entry.by) }
    end

    local song
    if role == "host" then song = self.hostSong elseif role == "listener" then song = self.song end
    if song then
        v.song = { trackId = song.trackId, title = Esc(song.title), artist = Esc(song.artist),
            duration = song.duration,
            unavailable = role == "listener" and self.unavailable ~= nil
                and self.unavailable == song.trackId,
            holding = role == "listener" and self.holding }
    end

    for i, line in ipairs(self.chat) do
        v.chat[i] = { id = line.id, from = line.from, text = line.text, mode = line.mode }
    end
    return v
end

-- ---------------------------------------------------------------------------

local function ResumeHost(self, saved)
    if type(saved.sid) ~= "string" or saved.sid == "" or type(saved.people) ~= "table" then return false end
    self.role, self.sid = "host", saved.sid
    self.control = saved.control == true
    if type(saved.carriers) == "table" then
        self.carriers.group, self.carriers.guild = saved.carriers.group == true, saved.carriers.guild == true
    end
    for _, person in ipairs(saved.people) do
        if type(person) == "table" and type(person.name) == "string" and #self.people < Together.MAX_PEOPLE then
            self.people[#self.people + 1] = { name = Clean(person.name, NAME_MAX),
                role = person.role == "helper" and "helper" or "listener",
                canPlay = person.canPlay ~= false, byName = person.byName == true, heard = self.deps.now() }
        end
    end
    for _, key in ipairs({ "banned", "invited" }) do
        if type(saved[key]) == "table" then
            for _, name in ipairs(saved[key]) do
                if type(name) == "string" then AppendBounded(self[key], Clean(name, NAME_MAX)) end
            end
        end
    end
    -- A fresh sequence base from the shared clock keeps it above anything it sent before.
    self.seq = self.deps.serverTime() * 100
    return true
end

local function ResumeListener(self, saved)
    if type(saved.sid) ~= "string" or saved.sid == "" or type(saved.host) ~= "string" or saved.host == "" then
        return false
    end
    self.role, self.sid, self.host = "listener", saved.sid, saved.host
    self.lastHostMsg = self.deps.now()
    local p = self.deps.player() or {}
    ToHost(self, "join", Make("join", self.sid, Bool(p.canPlayTrack)))
    self.joinedAt, self.joinCanPlay = self.deps.now(), Bool(p.canPlayTrack)
    return true
end

function Together.New(deps, saved)
    local self = setmetatable({
        deps = deps, q = { [PREFIX_SYNC] = {}, [PREFIX_CHAT] = {} },
        bucket = { [PREFIX_SYNC] = { tokens = BUDGET_BURST, at = deps.now() },
            [PREFIX_CHAT] = { tokens = BUDGET_BURST, at = deps.now() } },
        counter = 0, seq = 0, dirty = false, pumping = false, whispers = {},
        pending = nil, declined = {}, muted = {}, order = { declined = {}, muted = {} },
        chat = {}, chatSeq = 0, endReason = nil,
    }, Session)
    Reset(self)
    if saved ~= nil then
        local ok = false
        -- The record is account-wide: only the character that wrote it may resume it.
        if type(saved) == "table" and type(saved.time) == "number" and type(saved.me) == "string"
            and Key(saved.me) == Key(MyName(self)) then
            local age = deps.serverTime() - saved.time
            if age < RESUME_WITHIN and age > -RESUME_WITHIN then
                if saved.kind == "host" then
                    ok = ResumeHost(self, saved)
                elseif saved.kind == "listener" then
                    ok = ResumeListener(self, saved)
                end
            end
        end
        if not ok then
            Reset(self)
            deps.save(nil)
        end
    end
    if self.role == "host" then
        self.forceSync = true
        HostTick(self)
        Persist(self)
    elseif self.role == "listener" then
        Persist(self)
    end
    Pump(self)
    Flush(self)
    return self
end
