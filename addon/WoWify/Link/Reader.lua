local _, ns = ...

-- Turns answered slots back into frames.
--
-- A SLOT is a placeholder file linkdata\s<NNNNN>.ttf that exists (empty) when
-- the UI loads. The companion answers a request by replacing the slot it names
-- with a font whose glyph widths are the message; Link/Probe.lua measures it.
--
-- Three client rules govern everything here (build 71346):
--   1. A slot is single use: its content is read at the first SetFont and is
--      fixed for the rest of the client session.
--   2. There is no free look: opening a slot the companion has not answered
--      yet spends it, and the answer, if it comes later, is never seen.
--   3. Existence carries no signal. Only content crosses.
--
-- HOW EACH IS HELD. Rule 1: `usedSlots` is every slot this Lua state has
-- accepted and Expect refuses a repeat; across /reload the counter that feeds
-- Expect lives in SavedVariables (Session). Rule 2: a slot is not opened until
-- READ_DELAY after it was asked for, and there is exactly one attempt -- a
-- slot that does not verify within LOAD_TIMEOUT is abandoned, never retried.
--
-- THE SLOT BODY, in data bytes (Protocol.DecodeSlotPrefix):
--   kind(1) slot(2) nonce(4) crc8(1)   then, for kind FRAME, one protocol frame
-- The prefix must name THIS slot and THIS load's nonce. That single check
-- rejects an empty slot (the meter is still measuring the previous slot's
-- font), a stale file left by an earlier session, and a misplaced write.
--
-- A message of several frames uses consecutive slots, one frame each. On a
-- non-final chunk the reader claims slot+1 itself and reads it next.
--
-- THE SENTINEL is linkdata\session.ttf: kind SESSION, slot 0, and the companion's
-- random session token in the nonce field. ReadSession fetches it; Session
-- uses it to tell a client restart from a /reload.

ns.Link = ns.Link or {}
local Reader = {}
ns.Link.Reader = Reader

local LINK_DIR = "Interface\\AddOns\\WoWify\\linkdata\\"
local SESSION_PATH = LINK_DIR .. "session.ttf"

-- How long after a request is shown before its slot is opened. The companion
-- has to capture the strip and replace the file inside this; there is one look.
local READ_DELAY = 0.5
-- The shorter pause for a request the companion has been asked to answer at once
-- (Session decides which, and only when the session token says the companion obeys).
-- A short read that fails is reported through SetOnLost.
local SHORT_READ_DELAY = 0.2
-- Follow-on chunks were written with the first one, long before it was read,
-- so the next is opened on the following frame or so. A page of songs is
-- several chunks, and a tenth of a second each was most of its loading time.
local CHUNK_DELAY = 0.02
-- A font is usable one frame (~10 ms) after SetFont. Past this, nobody answered.
local LOAD_TIMEOUT = 0.5
-- BYTES PER FRAME. A byte costs ~0.003 ms to read, but that varies with the machine,
-- so a poll reads for a time budget, not a byte count: READ_BUDGET_MS of the clock,
-- looked at every CLOCK_STRIDE bytes, and never more than MAX_BYTES_HARD bytes. A
-- fast machine reads more per frame and a slow one fewer, and both stay inside
-- CLAUDE.md's "< 1 ms during a transfer". The clock is debugprofilestop (milliseconds;
-- documented on the wiki as API:debugprofilestop, and used by Link/Timing.lua in game).
-- Without a clock, or when it returns something that is not a number or runs
-- backwards, a poll reads MAX_BYTES_PER_POLL bytes (~0.4 ms), as it always did.
-- A poll that has a slot open always reads at least CLOCK_STRIDE bytes.
local MAX_BYTES_PER_POLL = 128
local READ_BUDGET_MS = 0.8
local CLOCK_STRIDE = 8
local MAX_BYTES_HARD = 320

Reader.READ_DELAY, Reader.LOAD_TIMEOUT = READ_DELAY, LOAD_TIMEOUT
Reader.SHORT_READ_DELAY = SHORT_READ_DELAY
Reader.MAX_BYTES_PER_POLL, Reader.READ_BUDGET_MS = MAX_BYTES_PER_POLL, READ_BUDGET_MS
Reader.CLOCK_STRIDE, Reader.MAX_BYTES_HARD = CLOCK_STRIDE, MAX_BYTES_HARD

local running = false
local nonce          -- 8 hex digits
local nonceValue     -- the same, as a number
local queue = {}     -- items waiting: { slot, readAt, session? }
local current        -- item in progress, plus { stage, deadline, bytes, total }
local onAnswer, onMissing, onLost
local stats = { probes = 0, generations = 0, decoded = 0, noChange = 0, abandoned = 0, discarded = 0,
                refused = 0, missing = 0, maxPollMs = 0 }

local customClock    -- set by SetClock; nil means the default
local pollClock      -- the clock of the poll in progress, nil when it has none
local pollStart      -- its reading when the poll began
local pollAllowance  -- the bytes the poll in progress may read at most

-- fn() -> milliseconds. nil restores the default: debugprofilestop when the
-- client has it, else no clock at all.
function Reader.SetClock(fn)
    customClock = type(fn) == "function" and fn or nil
end

-- Every slot this Lua state has accepted. NOT cleared by Start: slots belong
-- to the client session, not to a nonce.
local usedSlots = {}

local function Now()
    return (GetTime and GetTime()) or 0
end

function Reader.SlotPath(slot)
    return LINK_DIR .. string.format("s%05d.ttf", slot)
end

function Reader.SessionPath() return SESSION_PATH end

-- A nonce is a uint32 rendered as exactly 8 lowercase hex digits, identically
-- on both sides (companion link.NonceString; vectors in golden.json "nonces").
-- It differs on every load, so an answer written for an earlier load of this
-- addon can never be mistaken for one written for this load. It is derived
-- from the clock plus a per-load counter (odd multiplier, so distinct counters
-- never collide at the same clock tick); it deliberately does NOT touch
-- math.random/randomseed, which are shared by every addon.
local TWO32 = 4294967296
function Reader.FormatNonce(value)
    return string.format("%08x", value % TWO32)
end

local nonceCounter = 0
function Reader.NewNonce()
    nonceCounter = nonceCounter + 1
    local ms = math.floor(Now() * 1000) % TWO32
    return Reader.FormatNonce(ms + (nonceCounter * 0x9E3779B1) % TWO32)
end

function Reader.Start(newNonce)
    nonce = newNonce or Reader.NewNonce()
    nonceValue = tonumber(nonce, 16)
    queue = {}
    current = nil
    running = true
    return nonce
end

function Reader.Stop()
    running = false
    queue = {}
    current = nil
end

-- Installed by Session, which fans out to Ingest. Called once per ANSWERED
-- slot as fn(slot, frame, askedAt): `frame` is the decoded frame, or nil when
-- the companion answered "nothing changed"; `askedAt` is the GetTime() at which
-- Expect was called for the slot, i.e. when its request was shown. An abandoned
-- slot and a frame that fails to decode are not answers and do not call it.
function Reader.SetOnAnswer(fn)
    onAnswer = fn
end

-- Called as fn(slot) when a slot's path is unknown to the client: the pool is
-- not installed, or was created after this UI load.
function Reader.SetOnMissing(fn)
    onMissing = fn
end

-- Called as fn(slot) when a slot asked for with the short delay ends as
-- abandoned: nobody answered inside the short pause plus LOAD_TIMEOUT. Never for
-- a slot read after READ_DELAY, for a follow-on chunk or for the sentinel.
function Reader.SetOnLost(fn)
    onLost = fn
end

local function Claim(slot, delay, front, short)
    if usedSlots[slot] then
        -- Callers discard this return, so a refusal is otherwise silent: the
        -- request goes out and nothing watches for the answer. Count it.
        stats.refused = stats.refused + 1
        return false, "slot already used"
    end
    usedSlots[slot] = true
    -- askedAt: Expect is called when the request is shown, so this is the
    -- moment the companion could first have seen it. (For a follow-on chunk it
    -- is only the claim time; Ingest uses the first chunk's.)
    local now = Now()
    local item = { slot = slot, readAt = now + delay, askedAt = now, short = short or nil }
    if front then
        table.insert(queue, 1, item)
    else
        queue[#queue + 1] = item
    end
    return true
end

-- Begins watching a slot the addon asked the companion to answer in. Call it
-- when the request is SHOWN on the strip: READ_DELAY counts from here.
-- Returns true, or false and a reason when that slot is already spent.
-- `delay` (optional) is the pause for this slot; nil means READ_DELAY.
function Reader.Expect(slot, delay)
    if type(delay) ~= "number" then delay = nil end
    return Claim(slot, delay or READ_DELAY, false, delay ~= nil and delay < READ_DELAY)
end

-- Reads the session sentinel and calls fn(token) with the companion's uint32
-- token, or fn(nil) when there is none to read. Goes to the front of the queue.
function Reader.ReadSession(fn)
    table.insert(queue, 1, { session = fn, readAt = Now() })
end

-- True while a slot is queued or being read. Session's back-pressure: one
-- request in flight.
function Reader.HasPending()
    if current and not current.session then return true end
    for _, item in ipairs(queue) do
        if not item.session then return true end
    end
    return false
end

-- Drops every slot queued and in flight, keeping `usedSlots` and `running`:
-- a dropped slot is still spent. A pending sentinel read is kept.
function Reader.FlushQueue()
    local kept = {}
    for _, item in ipairs(queue) do
        if item.session then kept[#kept + 1] = item end
    end
    queue = kept
    if current and not current.session then current = nil end
end

-- `generations` is every slot consumed: decoded + noChange + abandoned +
-- discarded + missing. `probes` is bytes measured. (The key names are the
-- presence channel's, kept so /wowify debug reads the same.)
function Reader.Stats()
    return {
        probes = stats.probes,
        generations = stats.generations,
        decoded = stats.decoded,
        noChange = stats.noChange,
        abandoned = stats.abandoned,
        discarded = stats.discarded,
        missing = stats.missing,
        -- NOT part of `generations`: a refused slot was never consumed.
        refused = stats.refused,
        -- The longest poll measured, in ms (0 without a clock).
        maxPollMs = stats.maxPollMs,
    }
end

-- Ends the item in flight. `outcome` is one of the Stats() buckets.
local function Finish(outcome)
    local item = current
    current = nil
    if item.session then return end -- the sentinel is not a slot
    if outcome ~= "decoded" and outcome ~= "noChange" and ns.TimingOn then ns.Timing.SlotLost(item.slot) end
    stats.generations = stats.generations + 1
    stats[outcome] = stats[outcome] + 1
    if outcome == "abandoned" and item.short and onLost then onLost(item.slot) end
end

-- Tries to read and verify the prefix of the open slot. Returns its kind, or
-- nil when the font on the meter is not (yet) this slot's answer.
local function ReadPrefix()
    local P, Probe = ns.Link.Protocol, ns.Link.Probe
    if not Probe.Calibrate() then return nil end
    local prefix = {}
    for i = 0, P.SLOT_PREFIX_BYTES - 1 do
        local v = Probe.ReadByte(i)
        stats.probes = stats.probes + 1
        if not v then return nil end
        prefix[i + 1] = v
    end
    local kind, slot, value = P.DecodeSlotPrefix(prefix)
    if not kind then return nil end
    if current.session then
        if kind ~= P.SLOT_KIND_SESSION or slot ~= 0 then return nil end
        return kind, value
    end
    if slot ~= current.slot or value ~= nonceValue then return nil end
    if kind ~= P.SLOT_KIND_FRAME and kind ~= P.SLOT_KIND_NO_CHANGE then return nil end
    return kind
end

-- Advances the item in flight as far as the budget allows. Returns the frame
-- when one decodes, the remaining budget, and the slot (and the time its
-- request was shown) when an ANSWER completed (with or without a frame).
local function Advance(budget)
    local P = ns.Link.Protocol
    if current.stage == "wait" then
        if Now() < current.readAt then return nil, 0 end
        local path = current.session and SESSION_PATH or Reader.SlotPath(current.slot)
        if not ns.Link.Probe.Open(path) then
            local slot, fn = current.slot, current.session
            Finish("missing")
            if fn then fn(nil) elseif onMissing then onMissing(slot) end
            return nil, budget
        end
        current.stage, current.deadline = "load", Now() + LOAD_TIMEOUT
        if ns.TimingOn and current.slot then ns.Timing.SlotOpened(current.slot) end
    end

    if current.stage == "load" then
        local kind, token = ReadPrefix()
        if not kind then
            if Now() < current.deadline then return nil, 0 end -- look again next frame
            local fn = current.session
            Finish("abandoned") -- nobody answered in time; the slot is spent
            if fn then fn(nil) end
            return nil, budget
        end
        if current.session then
            local fn = current.session
            Finish("decoded")
            fn(token)
            return nil, budget
        end
        if kind == P.SLOT_KIND_NO_CHANGE then
            -- Answered with no payload: the addon's own extrapolation stands.
            local slot, askedAt = current.slot, current.askedAt
            Finish("noChange")
            return nil, budget, slot, askedAt
        end
        current.stage, current.bytes, current.total = "header", {}, P.HEADER_BYTES
    end

    -- Frame bytes follow the prefix, so frame byte k is data byte PREFIX + k.
    local offset = P.SLOT_PREFIX_BYTES
    local bytes, read = current.bytes, ns.Link.Probe.ReadByte
    while #bytes < current.total do
        if budget < 1 then return nil, 0 end
        -- Every CLOCK_STRIDE bytes (never before the first): has the poll used its time?
        local used = pollAllowance - budget
        if pollClock and used > 0 and used % CLOCK_STRIDE == 0 then
            local now = pollClock()
            local elapsed = type(now) == "number" and now - pollStart
            if not elapsed or elapsed < 0 or elapsed >= READ_BUDGET_MS then return nil, 0 end
        end
        local v = read(offset + #bytes)
        stats.probes = stats.probes + 1
        budget = budget - 1
        if not v then
            Finish("discarded")
            return nil, budget
        end
        bytes[#bytes + 1] = v
        if current.stage == "header" and #bytes == P.HEADER_BYTES then
            local _, _, _, _, length = P.DecodeHeader(bytes)
            if not length then
                Finish("discarded")
                return nil, budget
            end
            -- length is one byte, so the frame can never exceed FRAME_BYTES:
            -- the byte width IS the bound.
            current.stage, current.total = "body", P.HEADER_BYTES + length + 1
        end
    end

    local frame = P.DecodeFrame(bytes)
    local slot, askedAt = current.slot, current.askedAt
    Finish(frame and "decoded" or "discarded")
    if not frame then return nil, budget end
    -- Mirrors the companion writer (link.Writer.Send): chunk n of a message
    -- lives in slot+n. It goes to the FRONT so chunks are read consecutively,
    -- and through Claim so the slot is spent.
    if frame.index < frame.count - 1 then
        Claim(slot + 1, CHUNK_DELAY, true)
    end
    return frame, budget, slot, askedAt
end

-- The clock of this poll: a custom one, else debugprofilestop. Returns it with
-- its first reading, or nil when there is none or it does not give a number.
local function StartClock()
    local clock = customClock
    if not clock then
        local profile = _G.debugprofilestop
        if type(profile) ~= "function" then return nil end
        clock = profile
    end
    local now = clock()
    if type(now) ~= "number" then return nil end
    return clock, now
end

-- One step, called every rendered frame. Returns a frame when one completes.
function Reader.PollOnce()
    if not running then return nil end
    pollClock, pollAllowance = nil, MAX_BYTES_PER_POLL
    local budget, frameOut = nil, nil
    while true do
        if not current then
            if #queue == 0 then break end
            current = table.remove(queue, 1)
            current.stage = "wait"
        end
        if not budget then
            -- Work to do: only now is the clock read, so an idle frame costs nothing.
            pollClock, pollStart = StartClock()
            pollAllowance = pollClock and MAX_BYTES_HARD or MAX_BYTES_PER_POLL
            budget = pollAllowance
        end
        local frame, answered, askedAt
        frame, budget, answered, askedAt = Advance(budget)
        if answered and onAnswer then onAnswer(answered, frame, askedAt) end
        if frame then frameOut = frame break end
        if budget <= 0 then break end
    end
    if pollClock and budget then
        local now = pollClock()
        if type(now) == "number" and now - pollStart > stats.maxPollMs then
            stats.maxPollMs = now - pollStart
        end
    end
    return frameOut
end
