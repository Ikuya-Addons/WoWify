local _, ns = ...

-- SongCovers: works out which songs of an opened list are worth asking an album
-- picture for, folds the answers into the rows, and remembers the pictures it
-- was given. Pure logic: no frames, no timers; time comes in as an argument.
-- One tracker per scope (the library, the search). Tables are replaced, never
-- mutated in place.

ns.Link = ns.Link or {}
local SongCovers = {}
ns.Link.SongCovers = SongCovers

SongCovers.REST_SECONDS = 0.4
SongCovers.MAX_UNANSWERED = 6
SongCovers.KEEP_LISTS = 8
SongCovers.ASK_SPACING_SECONDS = 0.25

-- Clock values are floats; a gap of exactly the limit counts as passed.
local EPSILON = 1e-6

local MAX_SPACING_SECONDS = 4
-- The memo holds one number per row: file * 256 + cell, or NO_PICTURE.
local NO_PICTURE = -1

local Tracker = {}
Tracker.__index = Tracker

function SongCovers.New()
    local t = setmetatable({}, Tracker)
    t:Reset()
    return t
end

-- ResetView forgets the view, the rest timer, the counts and the current list,
-- and keeps the memo: used when a list is left or opened again.
function Tracker:ResetView()
    self.last = nil
    self.viewRows = nil
    self.viewAt = nil
    self.askedAt = nil
    self.unanswered = 0
    self.spacing = SongCovers.ASK_SPACING_SECONDS
    self.identity = nil
end

-- Reset forgets everything, the memo too.
function Tracker:Reset()
    self:ResetView()
    self.memo = {}
    self.order = {}
end

-- SetView(last, viewRows, now) -> dueAt | nil
function Tracker:SetView(last, viewRows, now)
    if last == self.last and viewRows == self.viewRows then return nil end
    self.last, self.viewRows, self.viewAt = last, viewRows, now
    self.unanswered = 0
    self.spacing = SongCovers.ASK_SPACING_SECONDS
    return now + SongCovers.REST_SECONDS
end

-- Answered() clears the unanswered count: for an answer of this kind that the
-- caller dropped because it did not match.
function Tracker:Answered()
    self.unanswered = 0
end

-- Moves a list to the most recently used end of the order.
local function Touch(self, identity)
    local order = self.order
    local n = #order
    if order[n] == identity then return end
    for i = 1, n do
        if order[i] == identity then
            table.remove(order, i)
            break
        end
    end
    order[#order + 1] = identity
end

local function Known(self, identity, i)
    local memo = identity and self.memo[identity]
    return memo and memo[i] or nil
end

-- Wanted(open, identity, rev, now, P) -> offset | nil, count
function Tracker:Wanted(open, identity, _, now, P)
    local rows = open and open.rows
    if not rows or #rows == 0 then return nil end
    if P.IsAlbumRow(open.kind) or open.status == "failed" then return nil end
    self.identity = identity
    if not self.last or not self.viewRows or not self.viewAt then return nil end
    if now - self.viewAt < SongCovers.REST_SECONDS - EPSILON then return nil end
    if self.unanswered >= SongCovers.MAX_UNANSWERED then return nil end
    if self.askedAt and now - self.askedAt < self.spacing - EPSILON then return nil end
    if identity and self.memo[identity] then Touch(self, identity) end

    local first = math.max(1, self.last - self.viewRows + 1)
    local lastRow = math.min(#rows, self.last + self.viewRows)
    for i = first, lastRow do
        if rows[i].art == nil and not Known(self, identity, i) then
            return i - 1, math.min(P.MAX_SONG_COVER_ROWS, lastRow - i + 1)
        end
    end
    return nil
end

function Tracker:MarkAsked(now)
    self.unanswered = self.unanswered + 1
    self.askedAt = now
end

local function Remember(self, identity, i, art, cell)
    local memo = self.memo[identity]
    if not memo then
        memo = {}
        self.memo[identity] = memo
        while #self.order >= SongCovers.KEEP_LISTS do
            self.memo[table.remove(self.order, 1)] = nil
        end
        self.order[#self.order + 1] = identity
    else
        Touch(self, identity)
    end
    memo[i] = (art == 0) and NO_PICTURE or (art * 256 + cell)
end

-- Fold(open, list, identity) -> patch | nil. identity names the list the answer
-- belongs to; the pictures are remembered under it. An answer for a list other
-- than the one the tracker is on is remembered but changes no count.
function Tracker:Fold(open, list, identity)
    local current = identity ~= nil and identity == self.identity
    local rows = open and open.rows
    if not rows or not list or not list.rows then return nil end
    local out, gotPicture = nil, false
    for j, answer in ipairs(list.rows) do
        local i = (list.offset or 0) + j
        local row = rows[i]
        if row and row.art == nil then
            local art, cell
            if answer.file and answer.file > 0 then
                art, cell = answer.file, answer.cell
                gotPicture = true
            elseif list.total == 0 then
                art, cell = 0, 0
            end
            if art then
                if not out then
                    out = {}
                    for k = 1, #rows do out[k] = rows[k] end
                end
                local copy = {}
                for key, value in pairs(row) do copy[key] = value end
                copy.art, copy.cell = art, cell
                out[i] = copy
                if identity then Remember(self, identity, i, art, cell) end
            end
        end
    end
    if current then
        if out then
            self.unanswered = 0
            self.spacing = SongCovers.ASK_SPACING_SECONDS
        else
            self.spacing = math.min(MAX_SPACING_SECONDS, self.spacing * 2)
        end
    end
    if not out then return nil end
    return { rows = out, songArt = (gotPicture or open.songArt) and true or nil }
end

-- Keep(identity, rows): remembers the answered rows of a list.
function Tracker:Keep(identity, rows)
    if not identity or not rows then return end
    for i = 1, #rows do
        local row = rows[i]
        if row.art ~= nil then Remember(self, identity, i, row.art, row.cell) end
    end
end

-- Recall(identity, rows) -> rows | nil: copies the known pictures onto rows
-- that have none yet; nil when that adds nothing.
function Tracker:Recall(identity, rows)
    local memo = identity and self.memo[identity]
    if not memo or not rows then return nil end
    Touch(self, identity)
    local out
    for i, packed in pairs(memo) do
        local row = rows[i]
        if row and row.art == nil then
            if not out then
                out = {}
                for k = 1, #rows do out[k] = rows[k] end
            end
            local copy = {}
            for key, value in pairs(row) do copy[key] = value end
            if packed == NO_PICTURE then
                copy.art, copy.cell = 0, 0
            else
                copy.art, copy.cell = math.floor(packed / 256), packed % 256
            end
            out[i] = copy
        end
    end
    return out
end
