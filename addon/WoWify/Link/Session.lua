local _, ns = ...

-- Owns the link's lifecycle: starts the reader, ingest and strip, polls the
-- reader, asks the companion for data, repeats commands, and notices when the
-- companion has gone.
--
-- The addon asks rather than waits. A request is a strip frame naming the
-- generation the companion should answer in (MSG_REQUEST, uint32 big-endian).
-- Requests go out
--   * on connect (the first payload proves the channel; the next one is fresh),
--   * after every command (the command's effect is what we want to see),
--   * when the current track is predicted to be about to end,
--   * as a slow heartbeat, which also keeps the staleness clock fed,
--   * and when the player is shown again after being hidden.
-- While the player is hidden nothing is requested, nothing is shown (the strip
-- is blanked when the player is hidden, so a frame left there is not captured
-- over and over) and the link is not judged stale: the player is the only
-- consumer of the data.
--
-- HELLO WHILE CONNECTED. The companion unlinks a window that shows nothing
-- decodable for 20 s and ignores requests from a window it has not adopted. So
-- a hello (nonce + session token, no slot) is queued ahead of the next request
-- when the player is shown again, and whenever the last answer is older than
-- HEARTBEAT + 2 s (at most one per HEARTBEAT). The same nonce is re-adopted
-- without forgetting the slots already answered.
--
-- SLOTS ARE A COUNTER, NEVER A CLOCK. A request names slot = previous slot + 1. The
-- addon's clock is not the machine's (it differs by about 15 s and the
-- difference is not constant), so no slot number may be derived from any time
-- source, on either side. A slot is single use for the whole CLIENT session,
-- which outlives a /reload, so the counter is kept in SavedVariables
-- (WoWifyDB.link.slot) and a reload carries on where it stopped. A multi-chunk
-- answer occupies slot, slot+1, ... and the whole span is reserved when the
-- first chunk arrives (OnAnswer). Multi-chunk is reachable today -- a 45-byte
-- fixed overhead leaves 210 bytes for title+artist+album+source, and lyrics
-- are ~3 KB -- so nothing about this is hypothetical.
--
-- RESTART DETECTION. After a client restart every slot is fresh and the
-- counter should go back to zero, but nothing tells an addon a restart from a
-- reload. The sentinel does: the companion keeps a random token in
-- linkdata\session.ttf, and a loaded file's content is fixed for the client
-- session. A token different from the one in WoWifyDB.link.token can only be a
-- new client session; the same token (or none) is treated as the same session,
-- which only ever wastes slots. Until the sentinel has been read (a frame or
-- so, at most Reader.LOAD_TIMEOUT) no slot is named and no hello is shown.
--
-- EVERY LOOK COSTS A SLOT. There is no way to ask "is there anything new"
-- without spending one, so the request rate IS the budget: 16384 slots is
-- about 13 hours of a visible, connected player at one request per
-- HEARTBEAT. While disconnected the requests back off (ROLL_STEPS) so a
-- companion that is not running costs about 60 slots an hour, not 1200. When the
-- pool runs out, or was never installed, requests stop and the user is told.
--
-- BACK-PRESSURE. One request is in flight at a time: Request() refuses while
-- the reader still has a slot queued or being read. A refused heartbeat is not
-- rescheduled: Tick retries every TICK_SECONDS, so the request goes out as
-- soon as the reader is free again.
--
-- QUEUE REQUESTS. While the player shows the Queue tab and the state's queueRev
-- differs from the revision the game holds, a request of a different kind
-- (MSG_QUEUE_REQUEST) names the next slot exactly as a heartbeat does and goes
-- through the same single-request path, so the two can never be in flight
-- together, and a multi-chunk queue answer reserves its span like a state's.
-- At most one per QUEUE_ASK_SECONDS, decided by ShouldRequestQueue on Tick, and
-- only when no heartbeat is due: the heartbeat keeps its schedule. With the
-- preload setting on (see PRELOAD) the queue is also asked for while the tab is
-- hidden and the player is on screen, so the tab opens already filled; that
-- costs one request per change of the queue. Nothing is asked while the player
-- is hidden.
--
-- LIST REQUESTS. While the Playlists tab is visible, the library module
-- (Link/Library.lua) says which page of the index or of an opened list it wants
-- next, and a request of its own kind (MSG_LIST_REQUEST: the slot, then kind,
-- revision, item and offset) goes through the same single-request path. It is
-- the last ask in the chain, so it never delays the heartbeat, the end-of-track
-- ask or the queue ask. There is no gap of its own: the single request in
-- flight paces it (about 0.6 s a request: the strip frame is shown for
-- COMMAND_DWELL_SECONDS, the answer is read READ_DELAY after it is shown).
--
-- A list request is shown for the short dwell that commands use, and so is
-- whatever frame is on the strip while one waits behind it.
--
-- CHAINING. When a list answer has been applied, the same ask chain Tick runs
-- (end of track, heartbeat, queue, list) runs at once instead of waiting for
-- the next Tick. A heartbeat that is due therefore still goes first, and a long
-- run of list requests delays it by at most the one request in flight.
--
-- PRELOAD. With the preload setting on (WoWifyDB.preloadPlaylists, on unless
-- false) the library module is also asked while the Playlists tab is hidden, for
-- index pages only, until the index is complete; see Link/Library.lua. Nothing
-- is asked while the player is hidden. A library revision costs about one slot
-- per 40 playlists.
--
-- SEARCH REQUESTS. The Search window (Link/Search.lua) asks through the same
-- list request frame, with the search kinds. They sit in the chain after the
-- queue and ahead of the library, hidden preloading included: a person types and
-- waits. Nothing is asked while the window is hidden.
--
-- LYRICS REQUESTS. The Lyrics pane (Link/Lyrics.lua) asks for the playing song's
-- lines, a page at a time, through the same frame. They sit after the Search
-- window's and the visible Playlists window's requests and before hidden
-- preloading. Nothing is asked while the pane is hidden.
--
-- Reader.Expect is called when a request frame is actually SHOWN on the strip,
-- not when it is queued: the reader opens the slot Reader.READ_DELAY after
-- Expect, and the companion cannot answer a request it has not seen.
--
-- THE SHORT PAUSE. A companion that knows the no-hold flag says so in the session
-- token it drew (Protocol.TokenCaps). Only then, and only for the kinds
-- WantsNoHold names (state requests, further pages), a request carries the flag, so
-- the companion answers at once, and its slot is read after
-- Reader.SHORT_READ_DELAY instead of Reader.READ_DELAY. The first short read that
-- is abandoned turns the short pause off for a cool-off of 30 s, doubled by each
-- further loss on the same connection up to 480 s; after it the short pause is
-- allowed again, and a link that is established again starts afresh. Stats() shows
-- noHoldAllowed, shortRequests, shortLost (the last counts the whole UI load) and
-- shortOffFor. The same token tells Ingest whether the companion places row
-- pictures (CAP_ROW_PLACES).
--
-- HARNESS CADENCE (checkpoint only, NOT the production scheme). The linkcheck
-- harness has no screen capture, so it cannot read a request and cannot learn
-- a slot number. For the in-game checkpoint the user runs /wowify linkcheck
-- once to ARM: every other request stops, so the next slot is fixed, and the
-- addon prints the linkcheck command line carrying its nonce and that slot.
-- A second /wowify linkcheck, typed as the user presses Enter in the harness,
-- STARTS the cadence: the addon names base + n - 1 every CADENCE_SECONDS
-- (n = 1, 2, ... counted from that moment on GetTime, which is elapsed time,
-- never an absolute clock) and the harness keeps the same slot and the two
-- after it freshly written from its own Enter. Neither side's absolute time
-- matters, only the rate; the difference between two human keypresses is
-- absorbed by the harness writing ahead.
--
-- STALENESS. Every ANSWER -- a frame, or the companion's "nothing changed" --
-- stamps lastPayloadAt in OnAnswer. Nothing else may: the fixture used to tick
-- positionAt once a second, which forged this signal and defeated the timeout
-- for the whole client session. STALE_SECONDS without an answer while
-- connected sets connected = false; Strip's own announce loop then takes over,
-- which is the only way a restarted companion learns the nonce again.
--   HEARTBEAT 3 s: worst case from an out-of-band change (a track skipped in
--     Spotify) to the screen is 3 + 1 (strip dwell) + 0.5 (read delay) = ~4.5 s,
--     inside the user's stated 5 s bound, at 1200 slots an hour.
--   STALE 15 s: an answer lands within about 1.5 s of a request being shown.
--     One lost request or one late answer costs a whole heartbeat, so a gap of
--     ~7 s happens in ordinary use and two in a row is ~10 s. 15 s rides both
--     out, while a dead companion is still called within a quarter of a minute.
--
-- STRIP SCHEDULING. The strip shows one frame at a time and the companion
-- samples it, so each frame is held for DWELL seconds. Outgoing frames queue
-- and are shown in turn; a command that has not yet had its effect is queued
-- again (same bytes, same seq: the companion dedupes) up to COMMAND_REPEATS
-- times, each time followed by a fresh request. While disconnected, Strip's
-- announce loop owns the strip and alternates the hello with a request --
-- except while the player is hidden, when DisconnectedFrame returns nil and
-- only the hello goes out. Nothing is transferred while the player is hidden
-- (the player is the only consumer), but a companion must still be able to
-- learn the nonce.
--
-- POLLING. The reader is polled once per RENDERED FRAME, from a driver
-- frame's OnUpdate, not on a timer: a new font becomes usable one frame after
-- it is asked for, and a frame that is reading measures bytes for at most about
-- 0.8 ms (a time budget, see Link/Reader.lua; 128 bytes without a clock), inside
-- CLAUDE.md's "< 1 ms during a transfer". A frame with no slot in flight does
-- nothing at all, so the 0.3 ms idle budget is untouched.

ns.Link = ns.Link or {}
local Session = {}
ns.Link.Session = Session

local TICK_SECONDS = 0.5
local HEARTBEAT_SECONDS = 3
local STALE_SECONDS = 15
local DWELL_SECONDS = 1
-- A command frame, and whatever is on the strip while a command waits behind
-- it, is held only this long. The companion samples the strip every 50 ms, so
-- 0.3 s is six looks; a full second per frame made a click wait up to a second
-- to be shown and every further click two more (in-game, 2026-12-12).
local COMMAND_DWELL_SECONDS = 0.3
local COMMAND_REPEATS = 5
-- Seconds between requests while disconnected: every one spends a slot.
local ROLL_STEPS = { 3, 6, 12, 24, 48, 60 }
-- A link that was up and went quiet usually comes back (the game was covered
-- for a while, the companion was restarted), so for this long after it is lost
-- no wait between requests is longer than RECOVER_STEP_SECONDS: about twenty
-- slots, against a minute of "not connected" with the companion already there.
local RECOVER_SECONDS = 120
local RECOVER_STEP_SECONDS = 6
-- Ticks come every TICK_SECONDS. A gap this long between two of them means the
-- client's timers stood still (a loading screen): nothing was read meanwhile,
-- so the silence is not counted toward staleness.
local TICK_GAP_SECONDS = 5
-- How long a player that was just opened says "loading" with no answer. An
-- answer lands within about 1.5 s of a request being shown and the first
-- request goes out at once, so this covers one lost request; after it the
-- player shows what it knows (the content, or "not connected").
local SYNC_SECONDS = 5
local QUEUE_ASK_SECONDS = 5
-- After a list answer, look once more this much later: just past the library's
-- wait after a "loading" answer.
local LIST_RECHECK_SECONDS = 0.2
local END_COOLDOWN_SECONDS = 2
local END_LEAD_SECONDS = 1  -- ask this long before the predicted end: the answer takes about as long

-- Harness cadence: the constant companion/cmd/linkcheck repeats.
local CADENCE_SECONDS = 2

Session.HEARTBEAT_SECONDS, Session.STALE_SECONDS = HEARTBEAT_SECONDS, STALE_SECONDS
Session.CADENCE_SECONDS = CADENCE_SECONDS

local running = false
local nonce
local lastGen = 0         -- the last slot named; mirrored in WoWifyDB.link.slot
local booting = false     -- true until the sentinel has been read: no slot may be named
local poolMissing = false -- the client does not know the slot files
local exhausted = false   -- every slot has been named
local discStep = 0        -- index into ROLL_STEPS of the wait now running; 0 = ask at once
local lastPayloadAt
local nextHeartbeatAt = 0
local lastEndRequestAt = -math.huge
local lastQueueAskAt = -math.huge
local lastHelloAt = -math.huge -- the last hello queued while connected
local queue = {}          -- items waiting for the strip: { bytes, gen?, command? }
local showing             -- the item on the strip: { bytes, gen?, command?, shownAt }
local discFrame, discRolledAt
local recoverUntil -- while Now() is before this, a lost link is asked for often
local lastTickAt
local pollFrame, tickTicker
local unsubs = {}
local wasVisible = true
local syncUntil -- when the opened player stops saying "loading" by itself; nil when it is not

-- The player was just opened: until an answer comes it says it is loading.
local function BeginSync(now)
    syncUntil = now + SYNC_SECONDS
    ns.State.Set({ syncing = true })
end

local function EndSync()
    if not syncUntil then return end
    syncUntil = nil
    ns.State.Set({ syncing = false })
end
local cadence             -- nil, or { base, startedAt?, index, queuedIndex, expectedGen }
local stats = { requests = 0, commands = 0, commandRepeats = 0, stale = 0, hellos = 0,
                shortRequests = 0, shortLost = 0 }
-- Does the session token read at Start prove the companion knows the no-hold flag?
-- Whether a request built now may use it is NoHoldNow: a lost short read also
-- switches the short pause off for a cool-off.
local noHoldCap = false
-- A lost short read costs EARLY_COOLOFF_SECONDS, and each further loss on the same
-- connection doubles it, up to EARLY_COOLOFF_MAX_SECONDS. `earlyOffUntil` is the
-- clock time the cool-off ends and `earlyCost` the cost of the last loss (0 for none);
-- both start afresh when the link is established again and at Start. No timer: the
-- check is made when a request is built.
local EARLY_COOLOFF_SECONDS = 30
local EARLY_COOLOFF_MAX_SECONDS = 480
Session.EARLY_COOLOFF_SECONDS, Session.EARLY_COOLOFF_MAX_SECONDS = EARLY_COOLOFF_SECONDS, EARLY_COOLOFF_MAX_SECONDS
local earlyOffUntil, earlyCost = 0, 0
-- The capabilities of the token read at Start (0 until read), kept so that the
-- memory of row places, forgotten when the link is lost, is noted again when the
-- link comes back, and the short pause is judged afresh then too.
local tokenCaps = 0

-- Pure. Does a request of this kind get the no-hold flag (and the short pause)?
-- A state request always; a further page (offset above 0) of a track list, of a
-- search's tracks or of a search's rows. Everything else keeps the long pause.
function Session.WantsNoHold(msgType, kind, offset)
    local P = ns.Link.Protocol
    if msgType == P.MSG_REQUEST then return true end
    if msgType ~= P.MSG_LIST_REQUEST then return false end
    if kind ~= P.LIST_TRACKS and kind ~= P.LIST_SEARCH_TRACKS and kind ~= P.LIST_SEARCH then return false end
    return type(offset) == "number" and offset > 0
end
local fallbackStore = {}  -- used when there are no SavedVariables (headless tests)

-- What Session.Command needs to know about the full states applied so far.
local appliedCount = 0         -- full states applied
local lastAppliedAskedAt       -- when the request answered by the latest one was shown
local messageAskedAt           -- the first chunk's request time of the message in progress

local function Now() return GetTime() end

-- Would a request built now be flagged and read after the short pause?
local function NoHoldNow()
    return noHoldCap and Now() >= earlyOffUntil
end

-- Seconds left of the cool-off after a lost short read, 0 when there is none.
local function EarlyOffFor()
    local left = earlyOffUntil - Now()
    return left > 0 and left or 0
end

-- The cool-off and its doubling start afresh.
local function ResetCooloff()
    earlyOffUntil, earlyCost = 0, 0
end

-- Does a registered view (see Views.lua) answer `true` to `question`? False
-- where the registry is not loaded.
local function ViewsAny(question)
    return ns.Views ~= nil and ns.Views.Any(question)
end

-- Is the player on screen? True when there is no player to ask (headless).
local function Visible()
    local player = ns.Player
    -- IsVisible, where there is one: a player that is shown inside a hidden
    -- interface draws no strip, and a request nobody can see wastes its slot.
    local shown = true
    if player and player.IsVisible then
        shown = player.IsVisible()
    elseif player and player.IsShown then
        shown = player.IsShown()
    end
    return shown or ViewsAny("IsVisible")
end

-- Where the slot counter and the session token survive a /reload.
local function Store()
    local db = ns.db
    if type(db) ~= "table" then return fallbackStore end
    if type(db.link) ~= "table" then db.link = {} end
    return db.link
end

-- Records `slot` as named. Slots only ever go up within a client session.
local function Spend(slot)
    if slot > lastGen then lastGen = slot end
    Store().slot = lastGen
end

local function GenBytes(gen)
    return { math.floor(gen / 16777216) % 256, math.floor(gen / 65536) % 256,
             math.floor(gen / 256) % 256, gen % 256 }
end

-- `tail` is the bytes that follow the slot in a request of a kind that has
-- parameters (a list request); the plain request is the slot alone.
local function RequestFrame(gen, msgType, tail)
    local payload = GenBytes(gen)
    for _, b in ipairs(tail or {}) do payload[#payload + 1] = b end
    return ns.Link.Strip.EncodeFrame(msgType or ns.Link.Protocol.MSG_REQUEST, gen % 256, payload)
end

-- The current cadence index (1, 2, ...) by elapsed time since cadence started.
local function CadenceIndex()
    return math.floor((Now() - cadence.startedAt) / CADENCE_SECONDS) + 1
end

-- The slot the cadence names at `index`, or nil past the end of the pool.
local function CadenceSlot(index)
    local slot = cadence.base + index - 1
    if slot > ns.Link.Protocol.POOL_SIZE then return nil end
    return slot
end

-- A request for the next slot, or nil when none may be named: in cadence mode
-- (requests come only from the cadence), before the sentinel has been read,
-- with no pool, or with the pool spent. Returns bytes, slot. The reader is NOT
-- told here: see Pump, which calls Expect when the frame is shown.
local function NewRequest(msgType, tail)
    if cadence or booting or poolMissing or exhausted then return nil end
    if lastGen >= ns.Link.Protocol.POOL_SIZE then
        exhausted = true
        print(ns.L.WOWIFY_LINK_EXHAUSTED)
        return nil
    end
    local frame = RequestFrame(lastGen + 1, msgType, tail)
    if not frame then return nil end
    Spend(lastGen + 1)
    stats.requests = stats.requests + 1
    return frame, lastGen
end

-- Shown by Strip's announce loop in place of every other hello while
-- disconnected, so it is called exactly when a frame is about to be shown and
-- is where Expect happens for these. One request per ROLL_STEPS interval; in
-- cadence mode, the cadence's current slot.
--
-- nil means "say nothing on this tick" and Strip leaves the strip as it is.
-- That is what a hidden player gets: naming a generation costs paths for the
-- rest of the client session, and nothing consumes the answer while the
-- player is closed. (Cadence mode is the harness and keeps its rate.)
local function DisconnectedFrame()
    local now = Now()
    if not cadence and not Visible() then return nil end
    if cadence then
        if not cadence.startedAt then return nil end -- armed: hold every slot
        local index = CadenceIndex()
        cadence.index = math.max(cadence.index, index)
        local gen = CadenceSlot(index)
        if not gen then return nil end
        if gen > cadence.expectedGen then
            cadence.expectedGen = gen
            stats.requests = stats.requests + 1
            Spend(gen)
            ns.Link.Reader.Expect(gen)
        end
        return RequestFrame(gen)
    end
    local wait = ROLL_STEPS[math.max(discStep, 1)]
    if recoverUntil and now < recoverUntil then wait = math.min(wait, RECOVER_STEP_SECONDS) end
    if not discRolledAt or now - discRolledAt >= wait then
        local gen
        discFrame, gen = NewRequest()
        if gen then
            discRolledAt = now
            if discStep < #ROLL_STEPS then discStep = discStep + 1 end
            ns.Link.Reader.Expect(gen)
        end
    end
    -- Shown for one announce tick only: the slot gets one look, and showing
    -- the request longer would only invite a companion that starts late to
    -- answer a slot nobody will read.
    local frame = discFrame
    discFrame = nil
    return frame
end

-- Nothing may be put on the strip while the player is hidden: Tick does not
-- pump then, so a frame shown now would stay there and be captured over and
-- over (a command would run again every few seconds). Cadence mode is the
-- harness and keeps its rate regardless.
local function Silenced()
    return not cadence and not Visible()
end

-- A command or a list request waits in the queue: the frame in front of it
-- is cut short.
local function HurryQueued()
    for _, item in ipairs(queue) do
        if item.command or item.list then return true end
    end
    return false
end

local pumpTimerAt -- when the one-shot short-dwell pump is due, or nil

local Pump

-- Tick pumps every TICK_SECONDS, which is coarser than the short dwell: ask
-- for one more pump when the frame on the strip has been held long enough.
local function PumpAfter(seconds)
    local due = Now() + seconds
    if pumpTimerAt and pumpTimerAt <= due then return end
    pumpTimerAt = due
    C_Timer.After(seconds, function()
        if pumpTimerAt ~= due then return end -- replaced by an earlier one
        pumpTimerAt = nil
        Pump()
    end)
end

Pump = function()
    if not running or not ns.State.Get().connected or Silenced() then return end
    local now = Now()
    if showing then
        local hurry = showing.command or showing.list or HurryQueued()
        local dwell = hurry and COMMAND_DWELL_SECONDS or DWELL_SECONDS
        -- A request whose answer is in has done its work: holding it longer
        -- only delays the next frame.
        local left = showing.answered and 0 or dwell - (now - showing.shownAt)
        -- A sliver left over from rounding counts as done: waiting for it
        -- would arm a timer that is already due, again and again.
        if left > 0.001 then
            if hurry then PumpAfter(left) end
            return
        end
    end

    if showing and showing.command then
        local c = showing.command
        if c.left > 0 and not c.done() then
            c.left = c.left - 1
            stats.commandRepeats = stats.commandRepeats + 1
            queue[#queue + 1] = showing
            queue[#queue + 1] = { ask = true, of = c }
        end
    end
    showing = nil

    -- A command's follow-up request ("ask") gets its slot only now, when it is
    -- about to be shown and the reader is idle. Named when it was queued, it
    -- could collide with the continuation slot of a multi-chunk answer that
    -- was still being read, and the answer confirming the command would then
    -- never be looked at.
    local item = queue[1]
    while item and item.ask do
        if ns.Link.Reader.HasPending() then return end -- try again next tick
        table.remove(queue, 1)
        local noHold = NoHoldNow()
        local request, gen = NewRequest(nil, noHold and { ns.Link.Protocol.REQUEST_NO_HOLD } or nil)
        if request then
            item = { bytes = request, gen = gen }
            if noHold then
                item.delay = ns.Link.Reader.SHORT_READ_DELAY
                stats.shortRequests = stats.shortRequests + 1
            end
            table.insert(queue, 1, item)
        else
            item = queue[1]
        end
    end
    item = table.remove(queue, 1)
    if item then
        item.shownAt = now
        if item.command and not item.command.firstShownAt then item.command.firstShownAt = now end
        if item.command and item.command.kind == "search" and ns.TimingOn then
            ns.Timing.Mark("search", "cmdShown")
        end
        showing = item
        ns.Link.Strip.SendBytes(item.bytes)
        if item.timing and ns.TimingOn then ns.Timing.Shown(item.timing, item.gen) end
        -- A request built flagged is read early only if the short pause is allowed
        -- now: after a loss began the cool-off it is read after the long pause (the
        -- companion answered at once and the file waits), so one stall loses one answer.
        if item.gen then ns.Link.Reader.Expect(item.gen, NoHoldNow() and item.delay or nil) end
    else
        ns.Link.Strip.Idle()
    end
end

local function HasQueuedRequest()
    for _, item in ipairs(queue) do
        if not item.command then return true end
    end
    return false
end

-- Asks the companion for fresh state. No-op while disconnected (the announce
-- loop is already asking), while a request is already waiting its turn, while
-- the reader still has a generation to read (back-pressure: one request in
-- flight), and in cadence mode. Deliberately does NOT touch nextHeartbeatAt
-- on a refusal -- Tick retries every TICK_SECONDS, so a suppressed heartbeat
-- goes out as soon as the reader is free instead of a whole heartbeat later.
--
-- `want` (a list request's kind, rev, item and offset) builds the tail here, so the
-- no-hold flag is decided in one place.
local function RequestOfKind(msgType, tail, isList, want)
    if not running or not ns.State.Get().connected or HasQueuedRequest() then return false end
    if Silenced() then return false end -- naming a slot nobody will be shown for wastes it
    if ns.Link.Reader.HasPending() then return false end
    local P = ns.Link.Protocol
    local noHold = false
    if want then
        noHold = NoHoldNow() and Session.WantsNoHold(msgType, want.kind, want.offset)
        tail = P.ListRequestTail(want.kind, want.rev, want.item, want.offset, noHold)
    elseif msgType == nil or msgType == P.MSG_REQUEST then
        noHold = NoHoldNow()
        if noHold then tail = { P.REQUEST_NO_HOLD } end
    end
    local frame, gen = NewRequest(msgType, tail)
    if not frame then return false end
    local item = { bytes = frame, gen = gen, list = isList }
    if noHold then
        item.delay = ns.Link.Reader.SHORT_READ_DELAY
        stats.shortRequests = stats.shortRequests + 1
    end
    queue[#queue + 1] = item
    return true
end

-- While a queue change is awaited (Session.HurryQueue) the next heartbeat is close.
local HURRY_STATE_SECONDS = 0.7
local HURRY_FOR_SECONDS = 5
local hurryUntil, hurryRev

-- Pure. Seconds until the next heartbeat: short while a queue change is awaited
-- and the state still names the old revision.
function Session.HeartbeatGap(now, until_, awaitedRev, queueRev)
    if until_ and now < until_ and queueRev == awaitedRev then return HURRY_STATE_SECONDS end
    return HEARTBEAT_SECONDS
end

function Session.Request()
    if not RequestOfKind() then return false end
    local now = Now()
    local gap = Session.HeartbeatGap(now, hurryUntil, hurryRev, ns.State.Get().queueRev)
    if gap == HEARTBEAT_SECONDS then hurryUntil = nil end
    nextHeartbeatAt = now + gap
    Pump()
    return true
end

-- Pure. Should the queue be asked for now? `requestInFlight` is true while a
-- request of either kind is queued or waiting for its answer. A missing
-- `requestInFlight` means none.
function Session.ShouldRequestQueue(now, state, tabVisible, lastAskedAt, requestInFlight)
    return state.connected == true
        and tabVisible == true
        and state.queueRev ~= 0
        and state.queueRev ~= state.queueHeldRev
        and not requestInFlight
        and now - lastAskedAt >= QUEUE_ASK_SECONDS
end

-- Is the Queue tab on screen? Asked of the player, which keeps a plain flag
-- of what is selected; the session never builds a frame.
local function QueueTabVisible()
    local player = ns.Player
    if player ~= nil and player.IsQueueTabVisible ~= nil and player.IsQueueTabVisible() == true then return true end
    return ViewsAny("ShowsQueue")
end

-- Is this player hosting a Listen Along session? That module loads after this
-- one, so it is looked up when asked, and may be missing.
local function IsHosting()
    local wire = ns.Link.TogetherWire
    return wire ~= nil and wire.IsHosting ~= nil and wire.IsHosting() == true
end

-- Is loading ahead of time on? On unless the user turned it off.
local function PreloadEnabled()
    local db = ns.db
    return type(db) ~= "table" or db.preloadPlaylists ~= false
end

-- Is there a player on screen to load the queue ahead of time for? Unlike
-- Visible(), false when there is no player to ask.
local function QueuePreloadWanted()
    local player = ns.Player
    if not player or not PreloadEnabled() then return false end
    if player.IsVisible then return player.IsVisible() == true end
    return player.IsShown ~= nil and player.IsShown() == true
end

-- Whether the queue is wanted at all: the Queue tab shows it, the host's
-- session announces it as "Up next", or it is loaded ahead of time so the tab
-- opens filled.
function Session.QueueWanted()
    return QueueTabVisible() or IsHosting() or QueuePreloadWanted()
end

local function RequestQueue(now)
    if not RequestOfKind(ns.Link.Protocol.MSG_QUEUE_REQUEST) then return false end
    -- nextHeartbeatAt is left alone: a heartbeat that falls due while this
    -- one is in flight goes out the tick the reader is free.
    lastQueueAskAt = now
    Pump()
    return true
end

-- Is the Playlists tab on screen? Absent until the player offers it.
local function ListTabVisible()
    local player = ns.Player
    if player ~= nil and player.IsPlaylistsTabVisible ~= nil and player.IsPlaylistsTabVisible() == true then
        return true
    end
    return ViewsAny("ShowsLibrary")
end

-- Asks for the next page of the library when the Library module wants one
-- (see Link/Library.lua). The request's parameters are fixed here, in the
-- frame, and remembered by the library, so what is shown is what is matched.
local function RequestList(now, state, preload)
    local Library = ns.Link.Library
    local busy = HasQueuedRequest() or ns.Link.Reader.HasPending()
    local want = Library.NextRequest(now, state, ListTabVisible(), busy, preload and PreloadEnabled())
    if not want then return false end
    local P = ns.Link.Protocol
    if not RequestOfKind(P.MSG_LIST_REQUEST, nil, true, want) then return false end
    Library.MarkAsked(now, want)
    if ns.TimingOn then queue[#queue].timing = ns.Timing.Asked(want) end
    Pump()
    return true
end

-- Is the Search window on screen? Absent until the player offers it.
local function SearchVisible()
    local player = ns.Player
    if player ~= nil and player.IsSearchVisible ~= nil and player.IsSearchVisible() == true then return true end
    return ViewsAny("ShowsSearch")
end

-- Asks for what the Search module wants next (see Link/Search.lua), if there is
-- such a module. Same path as a list request.
local function RequestSearch(now, state)
    local Search = ns.Link.Search
    if not Search then return false end
    local busy = HasQueuedRequest() or ns.Link.Reader.HasPending()
    local want = Search.NextRequest(now, state, SearchVisible(), busy)
    if not want then return false end
    local P = ns.Link.Protocol
    if not RequestOfKind(P.MSG_LIST_REQUEST, nil, true, want) then return false end
    Search.MarkAsked(now, want)
    if ns.TimingOn then queue[#queue].timing = ns.Timing.Asked(want) end
    Pump()
    return true
end

-- Is the Lyrics pane on screen? Absent until the player offers it.
local function LyricsTabVisible()
    local player = ns.Player
    if player ~= nil and player.IsLyricsTabVisible ~= nil and player.IsLyricsTabVisible() == true then return true end
    return ViewsAny("ShowsLyrics")
end

-- Asks for the next page of the playing song's lyrics when the Lyrics module
-- wants one (see Link/Lyrics.lua). Same path as a list request.
local function RequestLyrics(now, state)
    local Lyrics = ns.Link.Lyrics
    if not Lyrics then return false end
    local busy = HasQueuedRequest() or ns.Link.Reader.HasPending()
    local want = Lyrics.NextRequest(now, state, LyricsTabVisible(), busy)
    if not want then return false end
    local P = ns.Link.Protocol
    if not RequestOfKind(P.MSG_LIST_REQUEST, nil, true, want) then return false end
    Lyrics.MarkAsked(now, want)
    Pump()
    return true
end

-- Takes back the commands of `kind` (see `supersedes` below) that have not
-- reached the strip, with their follow-up requests, and stops repeating the one
-- on the strip. A frame already shown was seen by the companion and stands.
-- Returns how many commands were taken back before they were ever shown.
function Session.Withdraw(kind)
    if kind == nil then return 0 end
    if showing and showing.command and showing.command.kind == kind then
        showing.command.left = 0
    end
    local kept, i, dropped = {}, 1, 0
    while i <= #queue do
        local item = queue[i]
        if item.command and item.command.kind == kind then
            dropped = dropped + 1
            local after = queue[i + 1]
            if after and after.ask then i = i + 1 end -- its follow-up request goes with it
        else
            kept[#kept + 1] = item
        end
        i = i + 1
    end
    queue = kept
    return dropped
end

-- Whether Command would take a command now: true, or false and the reason.
function Session.CanCommand()
    if not running then return false, "link not running" end
    if not ns.State.Get().connected then return false, "not connected" end
    if Silenced() then return false, "player hidden" end
    return true
end

-- Sends a command and repeats it until one of `watchKeys` (State fields) is
-- seen to change, or COMMAND_REPEATS repeats have been spent. A request follows
-- every showing so the effect can come back. Returns true and the number of
-- waiting commands of the same kind it took back, or false and a reason.
--
-- `supersedes`, when given, names a kind of command whose newest instance is
-- the only one that matters (a seek: the bar should end where the last click
-- put it). Commands of that kind still waiting are dropped with their
-- follow-up requests, and one already on the strip is not repeated.
function Session.Command(payload, watchKeys, supersedes)
    local can, why = Session.CanCommand()
    if not can then return false, why end
    local frame, err = ns.Link.Strip.BuildCommand(payload)
    if not frame then return false, err end
    local before = {}
    for _, key in ipairs(watchKeys or {}) do before[key] = ns.State.Get()[key] end
    -- With nothing to watch there is no sign to wait for, so the command is
    -- shown once more (the companion drops the repeat by its sequence) and no
    -- further.
    local command = { left = (watchKeys and #watchKeys == 0) and 1 or COMMAND_REPEATS, kind = supersedes }
    local withdrawn = supersedes ~= nil and Session.Withdraw(supersedes) or 0
    local appliedAtSend = appliedCount
    local function done()
        -- Only an answer to a request shown AFTER the command's frame first
        -- appeared may confirm it. If the newest full state applied since the
        -- command was queued answers an earlier request (or the command has
        -- not been shown yet), whatever changed in State is not its effect:
        -- the optimistic positionAt a control writes at click time is newer
        -- than such an answer's stamp, so the two differ and would "confirm".
        if appliedCount > appliedAtSend
            and (command.firstShownAt == nil or lastAppliedAskedAt <= command.firstShownAt) then
            return false
        end
        local state = ns.State.Get()
        for key, old in pairs(before) do
            if state[key] ~= old then return true end
        end
        return false
    end
    command.done = done
    stats.commands = stats.commands + 1
    queue[#queue + 1] = { bytes = frame, command = command }
    queue[#queue + 1] = { ask = true, of = command } -- its slot is chosen when it is shown: see Pump
    nextHeartbeatAt = Now() + HEARTBEAT_SECONDS
    Pump()
    return true, withdrawn
end

-- True when the current track is within END_LEAD_SECONDS of ending by our own
-- extrapolation (or past it: the clamp holds the position at the duration).
local function TrackEnded(state)
    if not state.playing or not state.duration or state.duration <= 0 then return false end
    local position = ns.State.EffectivePosition()
    return position ~= nil and position >= state.duration - END_LEAD_SECONDS
end

-- Cadence mode, connected: queue the request for each new index.
local function CadenceTick()
    if not cadence.startedAt then return end
    local index = CadenceIndex()
    if index <= cadence.queuedIndex then return end
    cadence.index, cadence.queuedIndex = index, index
    local gen = CadenceSlot(index)
    -- The announce loop may already have asked for this index just before the
    -- link came up; a slot is asked for once.
    if not gen or gen <= cadence.expectedGen then return end
    local frame = RequestFrame(gen)
    if not frame then return end
    stats.requests = stats.requests + 1
    Spend(gen)
    cadence.expectedGen = math.max(cadence.expectedGen, gen)
    queue[#queue + 1] = { bytes = frame, gen = gen }
end

local AskNext -- the chain of asks, defined with Tick

-- A state answer was just applied: every command it confirmed has had its
-- effect, so its unsent repeats are dropped instead of being shown (and read)
-- for nothing. The follow-up request of a confirmed SEARCH command goes with
-- them: it was only there to bring the confirmation back. Any other command's
-- follow-up stays, because it also picks up what changes a moment after the
-- command (a new cover, the queue, the settled position). Commands not yet
-- confirmed, or of other kinds, stay as they are.
local function PruneConfirmed()
    local dropAsksOf = {}
    local function Settled(command)
        if command.kind == "search" and command.done() then dropAsksOf[command] = true end
    end
    local kept = {}
    for _, item in ipairs(queue) do
        if item.command then
            Settled(item.command)
            if not item.command.done() then kept[#kept + 1] = item end
        else
            kept[#kept + 1] = item
        end
    end
    if showing and showing.command and showing.command.done() then
        showing.command.left = 0
        Settled(showing.command)
    end
    queue = {}
    for _, item in ipairs(kept) do
        if not (item.ask and item.of and dropAsksOf[item.of]) then queue[#queue + 1] = item end
    end
end

-- THE ANSWER HANDLER. Session owns Reader's single answer slot and fans out
-- to Ingest, because this is the only place that can see both the
-- generation an answer came from and how many generations it spans.
--
-- `frame` is nil for a no-change answer (the companion's doorbell: nothing
-- changed, the addon's own extrapolation still stands). Such an answer
-- carries no payload and never reaches State, so Session is the ONLY thing
-- that can treat it as proof the companion is alive -- which is why the
-- staleness clock is stamped here, from the real signal, and not inferred
-- from a State field that anything else could also write.
--
-- `askedAt` is when the request this answer is for was shown. It dates the
-- state (Ingest) and decides whether the state may confirm a command: the
-- companion cannot have acted on a command it had not yet seen, so an answer to
-- a request shown BEFORE the command's frame says nothing about the command.
-- A multi-chunk message is dated, and judged, by its first chunk's request.
local function OnAnswer(gen, frame, askedAt)
    -- Reserve the WHOLE span of a multi-chunk answer before anything else can
    -- name a slot: the companion puts chunk k in slot+k, so the next request
    -- must not name one the answer is still using. The span ENDS at
    -- slot + (count - 1 - index): `gen` here is the slot this chunk arrived
    -- in, not the message's first.
    if frame then Spend(gen + (frame.count - 1 - frame.index)) end
    lastPayloadAt = Now()
    if showing and showing.gen == gen then showing.answered = true end
    if not ns.State.Get().connected then ns.State.Set({ connected = true }) end
    EndSync()
    if frame then
        if frame.index == 0 then messageAskedAt = askedAt end
        -- Only a full STATE confirms a command; a queue answer says nothing
        -- about what the command did.
        if ns.TimingOn then ns.Timing.Answer(gen, frame) end
        local applied = ns.Link.Ingest.OnFrame(frame, askedAt)
        if ns.TimingOn then ns.Timing.AnswerDone() end
        if applied == true and frame.msgType == ns.Link.Protocol.MSG_STATE then
            appliedCount = appliedCount + 1
            lastAppliedAskedAt = messageAskedAt or askedAt or Now()
            PruneConfirmed()
            if not cadence then
                -- Chain: what the state announced (a new search set) is asked
                -- for now, not on the next Tick.
                AskNext(Now(), ns.State.Get())
                Pump()
            end
        elseif applied == true and frame.msgType == ns.Link.Protocol.MSG_LIST and not cadence then
            -- Chain: the next ask goes out now, not on the next Tick. After a
            -- "loading" answer the library waits a moment before it asks
            -- again; one more look just after that wait catches it.
            AskNext(Now(), ns.State.Get())
            C_Timer.After(LIST_RECHECK_SECONDS, Session.Poke)
        end
    end
end

-- Queues a hello, ahead of the first request or follow-up request waiting
-- (commands keep their place). A hello costs no slot and changes nothing in the
-- link's own state: it only lets a companion that has unlinked this window
-- adopt it again with the same nonce, which keeps the answered slots.
local function QueueHello(now)
    local bytes = ns.Link.Strip.BuildHello(nonce)
    if not bytes then return end
    lastHelloAt = now
    stats.hellos = stats.hellos + 1
    local at = #queue + 1
    for i, item in ipairs(queue) do
        if not item.command then at = i break end
    end
    table.insert(queue, at, { bytes = bytes })
end

-- While connected, a hello goes out when the last answer is older than
-- HEARTBEAT + 2 s (an answer lands within ~1.5 s of a request, so this is one
-- missed answer), and then at most once per HEARTBEAT.
local function HelloIfSilent(now)
    if not lastPayloadAt or now - lastPayloadAt <= HEARTBEAT_SECONDS + 2 then return end
    if now - lastHelloAt < HEARTBEAT_SECONDS then return end
    QueueHello(now)
end

-- The player was just hidden: whatever is waiting or showing goes, and the
-- strip is blanked. Tick stops pumping while hidden, so a frame left on the
-- strip would be captured again and again. A command in flight is not
-- repeated (it has been on the strip long enough to be captured, or it is
-- lost). The reader is left alone: a slot already shown is read or abandoned
-- as usual, and a slot only queued was never opened. Spent slots stay spent.
local function OnHidden()
    queue, showing = {}, nil
    ns.Link.Strip.Idle()
end

-- The chain of asks, in priority order: the end of the track, the heartbeat,
-- the queue, search, the library. At most one goes out. Run by Tick and, right after a
-- list answer was applied, by OnAnswer.
AskNext = function(now, state)
    if TrackEnded(state) and now - lastEndRequestAt >= END_COOLDOWN_SECONDS then
        -- Arm the cooldown only if the request really went out. Now that
        -- Request() can be refused (back-pressure), stamping first would
        -- swallow the end-of-track ask for the whole cooldown -- and a
        -- track ending is the event the prediction exists to make fast.
        if Session.Request() then lastEndRequestAt = now end
    elseif now >= nextHeartbeatAt then
        Session.Request()
    elseif Session.ShouldRequestQueue(now, state, Session.QueueWanted(), lastQueueAskAt,
        HasQueuedRequest() or ns.Link.Reader.HasPending()) then
        RequestQueue(now)
    elseif not RequestSearch(now, state)
        -- Search is a person waiting, so it goes ahead of the library. The
        -- Playlists window comes next, then the lyrics of the Lyrics pane on
        -- screen, then hidden preloading of the index.
        and not RequestList(now, state, false)
        and not RequestLyrics(now, state) then
        RequestList(now, state, true)
    end
end

-- Runs the chain of asks now instead of on the next Tick: for a click or a
-- rested pointer in the Playlists window, where half a second is felt. It
-- follows every rule Tick does, so calling it when nothing is due is free.
function Session.Poke()
    if not running or cadence or not ns.State.Get().connected then return end
    AskNext(Now(), ns.State.Get())
    Pump()
end

-- The queue was just edited: the next tick asks for it again as soon as a state
-- announces a new revision, without waiting out the usual spacing between asks.
-- The new revision comes with a state, and the music app needs a moment to change
-- its queue. So for HURRY_FOR_SECONDS the heartbeat comes every HURRY_STATE_SECONDS
-- instead of every HEARTBEAT_SECONDS, and goes back to normal as soon as a state
-- names a new revision.
function Session.HurryQueue()
    lastQueueAskAt = -math.huge
    local now = Now()
    hurryUntil, hurryRev = now + HURRY_FOR_SECONDS, ns.State.Get().queueRev
    local soon = now + HURRY_STATE_SECONDS
    if nextHeartbeatAt > soon then nextHeartbeatAt = soon end
end

-- One housekeeping pass, every TICK_SECONDS.
function Session.Tick()
    if not running then return end
    local now = Now()
    local state = ns.State.Get()
    if lastTickAt and now - lastTickAt > TICK_GAP_SECONDS and lastPayloadAt then
        lastPayloadAt = now
    end
    lastTickAt = now

    -- Hidden: the strip is blanked, nothing is requested and nothing is judged
    -- stale (cadence mode is the harness and keeps its rate regardless). Coming
    -- back, say hello (the companion may have dropped this window after 20 s of
    -- an idle strip, and ignores requests from a window it has not adopted),
    -- then ask at once.
    local visible = Visible()
    if visible ~= wasVisible then
        wasVisible = visible
        if not visible and not cadence then OnHidden() end
        if not visible then EndSync() end
        if visible then discStep, discRolledAt = 0, nil end -- the user is looking: ask promptly
        if visible and not cadence then BeginSync(now) end
        if visible and not cadence and state.connected then
            queue, showing = {}, nil
            lastPayloadAt = now
            QueueHello(now)
            Session.Request()
        end
    end
    if syncUntil and now >= syncUntil then EndSync() end
    if not visible and not cadence then return end

    if state.connected then
        if lastPayloadAt and now - lastPayloadAt > STALE_SECONDS then
            stats.stale = stats.stale + 1
            lastPayloadAt = nil
            recoverUntil = now + RECOVER_SECONDS
            -- What the player could do goes with the link, so no control
            -- looks usable while nothing can answer it.
            ns.State.Set({ connected = false, playing = false, canSearch = false, canQueueEdit = false,
                canPlayTrack = false, canVolume = false })
            ns.Link.Ingest.ForgetRowPlaces()
            return
        end
        if not cadence then HelloIfSilent(now) end
        if cadence then
            CadenceTick()
        else
            AskNext(now, state)
        end
    end
    Pump()
end

-- Harness cadence, in two steps (see the header). The first call ARMS: every
-- other request stops, so the next slot is fixed, and it returns "armed" and
-- that slot for the user to give linkcheck. The second call STARTS the clock
-- and returns "started". Returns false and a reason when neither is possible.
function Session.StartCadence()
    if not running then return false, "link not running" end
    if booting then return false, "still starting" end
    if not cadence then
        -- Nothing may still be reading: a multi-chunk answer in flight could
        -- reserve the very slot about to be promised to the harness.
        ns.Link.Reader.FlushQueue()
        cadence = { base = lastGen + 1, index = 0, queuedIndex = 0, expectedGen = 0 }
        discFrame = nil
        queue, showing = {}, nil
        return "armed", cadence.base
    end
    if cadence.startedAt then return false, "already on" end
    cadence.startedAt = Now()
    return "started", cadence.base
end

function Session.IsCadence() return cadence ~= nil end

-- Session.SlotsUsed() -> number
--
-- How many slots this client session has spent: the counter itself, so the call
-- builds nothing. It goes back to zero only when a new client session is seen, and
-- Protocol.POOL_SIZE is what it is measured against.
function Session.SlotsUsed() return lastGen end

function Session.Stats()
    local reader = ns.Link.Reader.Stats()
    return {
        connected = ns.State.Get().connected == true,
        nonce = nonce,
        cadence = cadence ~= nil,
        gen = lastGen,
        booting = booting,
        poolMissing = poolMissing,
        exhausted = exhausted,
        missing = reader.missing,
        requests = stats.requests,
        commands = stats.commands,
        commandRepeats = stats.commandRepeats,
        stale = stats.stale,
        hellos = stats.hellos,
        -- The short pause: whether a request built now would be read short, how many
        -- requests asked for it, how many short reads were lost (over the whole UI load)
        -- and the seconds left of the cool-off a loss costs.
        noHoldAllowed = NoHoldNow(),
        shortRequests = stats.shortRequests,
        shortLost = stats.shortLost,
        shortOffFor = EarlyOffFor(),
        lastPayloadAge = lastPayloadAt and (Now() - lastPayloadAt) or nil,
        probes = reader.probes,
        -- Every generation consumed, then what became of them. A climbing
        -- `abandoned` is the one in-game signal that a backlog is forming (or
        -- that the companion has stopped answering); `noChange` climbing on
        -- its own is the doorbell working as designed.
        generations = reader.generations,
        decoded = reader.decoded,
        noChange = reader.noChange,
        abandoned = reader.abandoned,
        discarded = reader.discarded,
        -- Non-zero means a request was advertised for a generation the reader
        -- had already spent, so nothing is watching for its answer. It should
        -- never happen in production (every Start draws a fresh nonce); it is
        -- reachable by starting twice with the same fixed nonce.
        refused = reader.refused,
    }
end

function Session.GetNonce() return nonce end
function Session.IsRunning() return running end

-- DEVIATION (CLAUDE.md prefers C_Timer over OnUpdate): the probe loop must
-- run at the client's actual frame rate, and that is what OnUpdate is for. A
-- C_Timer interval cannot express "every frame" -- C_Timer.NewTicker's
-- documented contract is only "seconds: time between each iteration"
-- (warcraft.wiki.gg/wiki/API:C_Timer.NewTicker; it is not in Blizzard's
-- generated docs at all, so a 0-second ticker firing once per frame is not a
-- documented behaviour to rely on). The rule this deviates from exists to
-- stop unthrottled per-frame work: this loop is throttled by the reader's own
-- probe budget (24 a poll, ~0.86 ms) and does nothing at all on a frame with
-- no generation in flight, which is the great majority of them.
--
-- The driver frame draws nothing. It must still be SHOWN: OnUpdate is
-- "blocked by hiding a frame or its parent". It is parented to UIParent so
-- that polling stops while the UI is hidden (a cinematic), which is correct
-- -- nothing is consuming data then -- and it is created once and reused.
local function StartPolling()
    if not pollFrame then
        if not CreateFrame then return end -- headless: no frames at all
        pollFrame = CreateFrame("Frame", nil, UIParent)
        pollFrame:SetSize(1, 1)
    end
    pollFrame:SetScript("OnUpdate", function() ns.Link.Reader.PollOnce() end)
    pollFrame:Show()
end

function Session.Stop()
    running = false
    EndSync()
    for _, fn in ipairs(unsubs) do fn() end
    unsubs = {}
    -- What the lyrics module holds belongs to this run of the link: kept, the
    -- same revision announced after a restart would look already fetched.
    if ns.Link.Lyrics then ns.Link.Lyrics.Reset() end
    -- The driver frame is kept and reused: a frame can never be destroyed or
    -- garbage-collected, so creating one per Start would leak one per demo
    -- toggle. Hiding it is what stops OnUpdate ("blocked by hiding a frame or
    -- its parent"); clearing the script too means a stray Show cannot restart
    -- polling behind our back.
    if pollFrame then
        pollFrame:SetScript("OnUpdate", nil)
        pollFrame:Hide()
    end
    if tickTicker then tickTicker:Cancel() end
    tickTicker = nil
    queue, showing, discFrame, discRolledAt, cadence = {}, nil, nil, nil, nil
    -- lastGen is NOT reset: slots belong to the client session, not to a Start.
    if ns.Link.Strip then
        ns.Link.Strip.Stop()
        -- Stop used to leave the 24 cells on screen, painted black.
        ns.Link.Strip.Hide()
    end
    ns.Link.Reader.Stop()
end

-- The sentinel has been read (token) or there was none to read (nil).
local function OnSession(token)
    if not booting then return end
    booting = false
    local store = Store()
    if not token then
        -- Unreadable this time. The client may still have loaded the file, in
        -- which case a later /reload reads a token that is new to us without
        -- any restart having happened. Remember that, so it is adopted then
        -- rather than taken for a restart.
        store.unread = true
    elseif store.unread then
        store.unread = nil
        store.token = token
    elseif token ~= store.token then
        -- A token this installation has not seen: a new client session, so
        -- every slot is fresh again.
        store.token = token
        lastGen = 0
        store.slot = 0
    end
    -- The hello goes out only now, so that the FIRST one already carries the
    -- token. A companion that answers the first request stops the announce
    -- for good, and it rotates the sentinel only when a hello reports the
    -- token: one hello without it and a client restart would never be seen.
    -- What the companion says it can do, in the token it drew: the short pause
    -- needs the no-hold bit, and a companion that places row pictures says so here.
    local P = ns.Link.Protocol
    -- Read once per start. The session file is fixed for the whole client session, so
    -- a companion replaced while the game runs is noticed at the next client restart.
    local caps = P.TokenCaps(token)
    tokenCaps = caps
    noHoldCap = P.HasCap(caps, P.CAP_NO_HOLD)
    if P.HasCap(caps, P.CAP_ROW_PLACES) then ns.Link.Ingest.NoteRowPlaces() end
    ns.Link.Strip.SetSessionToken(token or 0)
    ns.Link.Strip.Start(nonce, DisconnectedFrame)
end

-- A slot read after the short pause was not answered in time: the companion is
-- slower than it promised, so the short pause is off for a cool-off: 30 s the first
-- time on a connection, twice as long with each further loss, 480 s at most.
local function OnLost()
    stats.shortLost = stats.shortLost + 1
    earlyCost = earlyCost == 0 and EARLY_COOLOFF_SECONDS or math.min(earlyCost * 2, EARLY_COOLOFF_MAX_SECONDS)
    earlyOffUntil = Now() + earlyCost
end

local function OnMissing()
    if poolMissing then return end
    poolMissing = true
    print(ns.L.WOWIFY_LINK_POOL_MISSING)
end

-- Brings the whole link up. `fixedNonce` is for tests; a real load draws one.
function Session.Start(fixedNonce)
    Session.Stop()
    local L = ns.L
    nonce = ns.Link.Reader.Start(fixedNonce or ns.Link.Reader.NewNonce())
    ns.Link.Ingest.Reset()
    ns.Link.Reader.SetOnAnswer(OnAnswer)
    ns.Link.Reader.SetOnMissing(OnMissing)
    ns.Link.Reader.SetOnLost(OnLost)
    noHoldCap, tokenCaps = false, 0
    ResetCooloff()
    running = true
    wasVisible = Visible()
    lastPayloadAt, nextHeartbeatAt, lastEndRequestAt = nil, 0, -math.huge
    lastQueueAskAt = -math.huge
    lastHelloAt = -math.huge
    lastGen = math.max(lastGen, tonumber(Store().slot) or 0)
    booting, poolMissing, exhausted, discStep = true, false, false, 0
    recoverUntil, lastTickAt = nil, nil
    ns.Link.Strip.SetSessionToken(0)
    -- A player that is already open when the link starts (logging in, /reload)
    -- is loading too, instead of saying "not connected" for its first second.
    if wasVisible then BeginSync(Now()) end

    unsubs[#unsubs + 1] = ns.State.Subscribe("connected", function(_, state)
        queue, showing = {}, nil
        if state.connected then
            local P = ns.Link.Protocol
            if P.HasCap(tokenCaps, P.CAP_ROW_PLACES) then ns.Link.Ingest.NoteRowPlaces() end
            -- A new connection starts afresh: a short read lost on the last one
            -- (a companion that went away) does not count against this one.
            noHoldCap = P.HasCap(tokenCaps, P.CAP_NO_HOLD)
            ResetCooloff()
            lastPayloadAt = lastPayloadAt or Now()
            -- Next frame, not now: Strip's own connected handler idles the
            -- strip when it stops announcing, and which handler runs first is
            -- not defined, so a request shown here could be wiped at once.
            C_Timer.After(0, Session.Request)
        else
            -- Start again from the short interval: a companion that has just
            -- gone is the one most likely to come straight back.
            discFrame, discRolledAt, discStep = nil, nil, 0
            -- The reader's queue goes too, not just the strip's: a slot named
            -- before the companion died is one a returning companion was never
            -- asked for.
            ns.Link.Reader.FlushQueue()
            -- The list belongs to the companion that went away; a returning
            -- one announces its own revision.
            ns.State.Set({ queue = {}, queueRev = 0, queueHeldRev = 0, libraryRev = 0, searchRev = 0,
                lyricsRev = 0 })
            ns.Link.Library.Reset()
            if ns.Link.Search then ns.Link.Search.Reset() end
            if ns.Link.Lyrics then ns.Link.Lyrics.Reset() end
        end
    end)

    ns.Link.Strip.Show() -- the announce itself starts in OnSession

    StartPolling()
    tickTicker = C_Timer.NewTicker(TICK_SECONDS, Session.Tick)

    print((L.WOWIFY_LINK_NONCE):format(nonce))

    -- Last, so the callback finds everything above in place. One poll now lets
    -- a sentinel that is already cached resolve without waiting for a frame.
    ns.Link.Reader.ReadSession(OnSession)
    ns.Link.Reader.PollOnce()
    return nonce
end
