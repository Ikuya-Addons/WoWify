local _, ns = ...

-- Logic/Timing.lua -- a loading and paint-time readout for the full player window. It
-- measures; it changes nothing. A record follows one open of the window or one page
-- change: each step (the frames built, the open animation done, the data arrived, the
-- header and the first rows painted, a cover on screen) is stamped once, in milliseconds
-- since Begin. Row binds are counted and timed per label.
--
-- Nothing runs while it is off (the default, kept in WoWifyFullPlayerDB.timing): no
-- record is made, Bind does nothing, and no timer or OnUpdate exists in either case.
-- Records hold a kind (open, page), a label from a fixed list (the page kind) and
-- numbers. No song, playlist or artist name and no address ever enters one: anything
-- else is stored as "other".
--
-- The clock is injected (SetClock). The default is debugprofilestop (milliseconds since
-- profiling started; documented on the wiki, unrestricted) and, where a client has none,
-- GetTime() * 1000.

local Timing = {}
ns.Timing = Timing

local MAX_RECORDS = 20

local STEPS = { "built", "shown", "answer", "header", "rows", "art" }
local STEP_OK = {}
for _, step in ipairs(STEPS) do STEP_OK[step] = true end
-- Steps that belong to the opening of the window only.
local OPEN_ONLY = { built = true, shown = true }

local KINDS = { open = true, page = true }
local LABELS = { library = true, list = true, search = true, artist = true, searchList = true }
local BIND_LABELS = { sidebar = true, library = true, list = true, search = true }

local records = {} -- oldest first, at most MAX_RECORDS
local current -- the running record, also the last of `records`
local binds = {} -- label -> { count, total, max }

local function DefaultClock()
    if _G.debugprofilestop then return _G.debugprofilestop() end
    if _G.GetTime then return _G.GetTime() * 1000 end
    return 0
end

local clock = DefaultClock

function Timing.SetClock(fn)
    clock = type(fn) == "function" and fn or DefaultClock
end

-- The clock's reading, for a caller that times a stretch of its own (a row bind).
function Timing.Now()
    return clock()
end

-- ============================================================================
-- Switch
-- ============================================================================

function Timing.IsOn()
    local db = ns.db
    return db ~= nil and db.timing == true
end

function Timing.SetOn(on)
    local db = ns.db
    if not db then return end
    db.timing = on and true or false
    if not on then current = nil end
end

-- ============================================================================
-- Records
-- ============================================================================

local function Label(label)
    return LABELS[label] and label or "other"
end

function Timing.Begin(kind, label)
    if not Timing.IsOn() then return end
    current = nil -- the one before is closed
    local record = {
        kind = KINDS[kind] and kind or "other",
        label = Label(label),
        start = clock(),
        steps = {},
    }
    records[#records + 1] = record
    if #records > MAX_RECORDS then table.remove(records, 1) end
    current = record
end

function Timing.Mark(step)
    local record = current
    if not record or not STEP_OK[step] then return end
    if record.steps[step] ~= nil then return end
    if OPEN_ONLY[step] and record.kind ~= "open" then return end
    record.steps[step] = clock() - record.start
end

-- Has the running record this step? False with no running record.
function Timing.Marked(step)
    return current ~= nil and current.steps[step] ~= nil
end

-- Sets a field of the running record. Only the two known fields are kept.
function Timing.Flag(name, value)
    local record = current
    if not record then return end
    if name == "cached" then
        record.cached = value == true
    elseif name == "rows" and type(value) == "number" then
        record.rows = value
    end
end

-- Names the running page record's kind once the page is known (a Back or Forward does
-- not know it when it begins).
function Timing.SetLabel(label)
    local record = current
    if record and record.kind == "page" then record.label = Label(label) end
end

function Timing.End()
    current = nil
end

function Timing.Bind(label, ms)
    if not Timing.IsOn() or type(ms) ~= "number" then return end
    label = BIND_LABELS[label] and label or "other"
    local bucket = binds[label]
    if not bucket then
        bucket = { count = 0, total = 0, max = 0 }
        binds[label] = bucket
    end
    bucket.count = bucket.count + 1
    bucket.total = bucket.total + ms
    if ms > bucket.max then bucket.max = ms end
end

function Timing.Reset()
    records = {}
    current = nil
    binds = {}
end

function Timing.Records()
    local out = {}
    for i = 1, #records do
        local record = records[i]
        local copy = { kind = record.kind, label = record.label, cached = record.cached,
            rows = record.rows, steps = {} }
        for step, ms in pairs(record.steps) do copy.steps[step] = ms end
        out[i] = copy
    end
    return out
end

function Timing.Binds()
    local out = {}
    for label, bucket in pairs(binds) do
        out[label] = { count = bucket.count, total = bucket.total, max = bucket.max }
    end
    return out
end

-- ============================================================================
-- Printing
-- ============================================================================

-- The frame rate and this addon's memory, when the client has the calls. Nil otherwise.
-- UNVERIFIED on Forever: GetFramerate, GetAddOnMemoryUsage and UpdateAddOnMemoryUsage (the
-- wiki lists the last two as globals; a C_AddOns form is tried first); all are guarded.
function Timing.SystemLine()
    local fps = type(_G.GetFramerate) == "function" and _G.GetFramerate() or nil
    local kb
    local addons = _G.C_AddOns
    local update = (addons and addons.UpdateAddOnMemoryUsage) or _G.UpdateAddOnMemoryUsage
    local get = (addons and addons.GetAddOnMemoryUsage) or _G.GetAddOnMemoryUsage
    if type(update) == "function" and type(get) == "function" then
        update()
        kb = get("WoWify_FullPlayer")
    end
    if type(fps) ~= "number" and type(kb) ~= "number" then return nil end
    if type(fps) == "number" and type(kb) == "number" then
        return ns.L.FULLPLAYER_TIMING_SYSTEM:format(fps, kb)
    end
    if type(fps) == "number" then return ns.L.FULLPLAYER_TIMING_FPS:format(fps) end
    return ns.L.FULLPLAYER_TIMING_MEMORY:format(kb)
end

local function Ms(value)
    if value == nil then return "-" end
    return ns.L.FULLPLAYER_TIMING_MS:format(value)
end

local function RecordLine(record)
    local parts = {}
    for _, step in ipairs(STEPS) do
        local text = step .. " " .. Ms(record.steps[step])
        if step == "rows" and record.rows and record.steps.rows ~= nil then
            text = text .. " " .. ns.L.FULLPLAYER_TIMING_ROWS:format(record.rows)
        end
        parts[#parts + 1] = text
    end
    local head = record.kind .. " " .. record.label
    if record.cached then head = head .. " " .. ns.L.FULLPLAYER_TIMING_CACHED end
    return head .. ": " .. table.concat(parts, ", ")
end

function Timing.Lines()
    local lines = {}
    for i = 1, #records do
        lines[#lines + 1] = RecordLine(records[i])
    end
    local labels = {}
    for label in pairs(binds) do labels[#labels + 1] = label end
    table.sort(labels)
    for _, label in ipairs(labels) do
        local bucket = binds[label]
        lines[#lines + 1] = ns.L.FULLPLAYER_TIMING_BIND:format(
            label, bucket.count, bucket.total / bucket.count, bucket.max)
    end
    if #lines == 0 then lines[1] = ns.L.FULLPLAYER_TIMING_NONE end
    local system = Timing.SystemLine()
    if system then lines[#lines + 1] = system end
    return lines
end

-- The text of `/wowifyfull timing <arg>`: arg is "on", "off", "reset" or nothing (print).
-- Returns the lines to print; nothing is printed here.
function Timing.Command(arg)
    arg = arg and tostring(arg):lower() or nil
    if arg == "on" then
        Timing.SetOn(true)
        -- No saved table (the main addon did not match): it cannot be switched on.
        return { Timing.IsOn() and ns.L.FULLPLAYER_TIMING_ON or ns.L.FULLPLAYER_TIMING_OFF }
    elseif arg == "off" then
        Timing.SetOn(false)
        return { ns.L.FULLPLAYER_TIMING_OFF }
    elseif arg == "reset" then
        Timing.Reset()
        return { ns.L.FULLPLAYER_TIMING_RESET }
    elseif arg == nil or arg == "" then
        return Timing.Lines()
    end
    return { ns.L.FULLPLAYER_TIMING_USAGE }
end
