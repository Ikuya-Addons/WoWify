-- State.lua -- the one observable store every player-UI piece renders
-- from. During development ns.Fixture drives it; later a real companion
-- source will, with no change on this side. Deliberately free of any WoW
-- API call other than GetTime so it can run, unmodified, in the headless
-- Lua 5.1 harness under tests/ -- see CLAUDE.md "Testing".

local _, ns = ...

-- Table-valued fields are never diffed -- a new table handed to Set() is
-- always treated as a change, even if its contents happen to match the
-- old table. Diffing playlists/queue/lyrics field-by-field would cost more
-- than it is worth for data that always comes from a full refresh.
local TABLE_FIELDS = {
    playlists = true,
    queue = true,
    lyrics = true,
    library = true,
    openList = true,
    search = true,
}

-- Sentinel for State.Set() patches. A plain Lua table constructor cannot
-- express "set this key to nil" -- `{ title = nil }` never creates the
-- `title` key at all, so pairs() never sees it and Set() would silently
-- leave the old value in place. Pass ns.State.CLEAR as a field's value in
-- a patch to explicitly clear it to nil instead. CLEAR is a private,
-- opaque table: Set() recognizes it by identity and always converts it to
-- real nil before storing, so it is never itself a value in the snapshot.
local CLEAR = {}

-- Returns a fresh copy of the default snapshot shape -- fresh table
-- instances for playlists/queue every time, never one shared mutable
-- default that a caller could accidentally mutate in place.
local function DefaultSnapshot()
    return {
        connected = false,
        -- True from the moment the player is opened until the companion has
        -- answered once (or the wait ran out): what is known may be old.
        syncing = false,
        source = nil,
        playing = false,
        title = nil,
        artist = nil,
        coArtists = nil, -- the track's other artists as one text, nil when none
        album = nil,
        duration = nil,
        position = nil,
        positionAt = nil,
        artSlot = nil,
        shuffle = false,
        repeatMode = "off",
        liked = false,
        volume = nil,
        canSeek = false,
        canNext = false,
        canPrev = false,
        canLike = false,
        canShuffle = false,
        canRepeat = false,
        playlists = {},
        queue = {},
        -- The companion's revision of the upcoming-track list (0 = no queue
        -- source) and the revision `queue` was fetched for.
        queueRev = 0,
        queueHeldRev = 0,
        libraryRev = 0,
        -- The browsable library and the one list opened from it (see
        -- Link/Library.lua). nil means nothing is loaded.
        library = nil,
        openList = nil,
        -- The search the user is looking at (see Link/Search.lua); nil means
        -- nothing was searched. `canSearch` and `searchRev` (the companion's
        -- current result set, 0 = none) are set by the link, as canQueueEdit is.
        search = nil,
        -- Counts the times a search command was lost and the search fell back to the
        -- set the companion holds (the window says so briefly).
        searchNotice = 0,
        lyrics = nil,
    }
end

local state = DefaultSnapshot()

-- subscribers[key][id] = fn. key is a field name or "*". id is private to
-- Subscribe/unsubscribe so two subscriptions of the same function under
-- different keys can be removed independently.
local subscribers = {}
local nextSubscriberId = 0

local State = {}
ns.State = State
State.CLEAR = CLEAR

-- Calls every subscriber whose key is in `changedKeys` (plus every "*"
-- subscriber), each at most once, even if several of its keys changed in
-- this batch. The list of functions to call is captured up front so that a
-- subscriber unsubscribing itself (or another) mid-dispatch can't disturb
-- the in-progress iteration -- it only ever mutates `subscribers`, which
-- this loop no longer reads from.
local function Notify(changedKeys)
    local toCall = {}

    for key in pairs(changedKeys) do
        local list = subscribers[key]
        if list then
            for _, fn in pairs(list) do
                toCall[fn] = true
            end
        end
    end

    local starList = subscribers["*"]
    if starList then
        for _, fn in pairs(starList) do
            toCall[fn] = true
        end
    end

    for fn in pairs(toCall) do
        fn(changedKeys, state)
    end
end

-- Returns the current snapshot. Immutable by convention: callers must
-- treat it as read-only and go through Set() to change anything.
function State.Get()
    return state
end

-- Merges `patch` into the store. Scalars are compared with ~= before
-- assigning; table-valued fields (playlists, queue, lyrics) are always
-- treated as changed when present in the patch. Pass ns.State.CLEAR as a
-- field's value to explicitly set it to nil (see CLEAR's own comment for
-- why a plain `= nil` in the patch can't do this) -- clearing a field that
-- was already nil counts as no change. Notifies each subscriber at most
-- once for the whole call, and not at all if nothing changed.
function State.Set(patch)
    if type(patch) ~= "table" then
        return
    end

    local changed = {}
    local anyChanged = false

    for key, value in pairs(patch) do
        local newValue = value
        local isDifferent

        if value == CLEAR then
            newValue = nil
            isDifferent = state[key] ~= nil
        elseif TABLE_FIELDS[key] then
            isDifferent = true
        else
            isDifferent = state[key] ~= newValue
        end

        if isDifferent then
            state[key] = newValue
            changed[key] = true
            anyChanged = true
        end
    end

    if anyChanged then
        Notify(changed)
    end
end

-- Subscribes `fn` to changes on `key` (a field name, or "*" for every
-- field). Returns an unsubscribe function; calling it more than once is
-- harmless.
function State.Subscribe(key, fn)
    key = key or "*"

    subscribers[key] = subscribers[key] or {}
    local list = subscribers[key]

    nextSubscriberId = nextSubscriberId + 1
    local id = nextSubscriberId
    list[id] = fn

    local unsubscribed = false
    return function()
        if unsubscribed then return end
        unsubscribed = true
        list[id] = nil
    end
end

-- Resets every field back to its default (disconnected, nothing playing,
-- empty playlists/queue/lyrics) and notifies subscribers of every field.
-- Existing subscriptions are left in place -- Reset() clears data, not
-- who is listening to it.
function State.Reset()
    local old = state
    state = DefaultSnapshot()

    -- Every field the old or the new snapshot holds: a field whose default is
    -- nil (the title, the search results) is in the old one only.
    local changed = { library = true, openList = true }
    for key in pairs(old) do
        changed[key] = true
    end
    for key in pairs(state) do
        changed[key] = true
    end

    Notify(changed)
end

-- The SMTC behaviour: `position` is a stale snapshot taken at
-- `positionAt`, not a live clock. While playing, extrapolate from how much
-- time has passed since that snapshot; while paused, the snapshot is
-- already correct. Clamped to duration so a long gap between updates (or a
-- paused-but-stale positionAt) can never report past the end of the track.
-- Returns nil when there is no position to report at all.
function State.EffectivePosition()
    local position = state.position
    if position == nil then
        return nil
    end

    if not state.playing or state.positionAt == nil then
        return position
    end

    local elapsed = GetTime() - state.positionAt
    local effective = position + elapsed

    local duration = state.duration
    if duration ~= nil and effective > duration then
        effective = duration
    end

    if effective < 0 then
        effective = 0
    end

    return effective
end

-- Progress as a 0..1 ratio for a progress bar. Deliberately divides
-- EffectivePosition() -- the extrapolated, live position -- and not the
-- raw `position` field: a progress bar should visibly advance between
-- Set() calls, not freeze at whatever snapshot the source last reported
-- (see EffectivePosition's own comment: position is a stale snapshot, not
-- a clock). A track with unknown or zero duration (a live
-- stream, a podcast, a source that hasn't reported length yet) must never
-- divide by zero. Returns nil rather than 0/0 or an infinite/NaN ratio so
-- callers can render an indeterminate progress bar instead of a wrong one.
function State.Progress()
    local duration = state.duration
    if duration == nil or duration == 0 then
        return nil
    end

    local position = State.EffectivePosition()
    if position == nil then
        return nil
    end

    local progress = position / duration
    if progress < 0 then
        progress = 0
    elseif progress > 1 then
        progress = 1
    end

    return progress
end
