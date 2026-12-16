local _, ns = ...

-- Least-recently-used cache of page snapshots, bounded by pages and by total rows.
-- A plain array ordered by recency (index 1 is the most recent): with a dozen pages
-- a scan is cheaper than any bookkeeping, and nothing is allocated per call.

local PageCache = {}
ns.PageCache = PageCache

local Methods = {}
local Meta = { __index = Methods }

function PageCache.New(maxPages, maxRows)
    return setmetatable({
        maxPages = maxPages or 12,
        maxRows = maxRows or 4000,
        list = {},
        rows = 0,
    }, Meta)
end

local function Find(self, key)
    local list = self.list
    for i = 1, #list do
        if list[i].key == key then return i end
    end
    return nil
end

local function MoveToFront(list, index)
    if index == 1 then return end
    local entry = list[index]
    for i = index, 2, -1 do
        list[i] = list[i - 1]
    end
    list[1] = entry
end

local function Remove(self, index)
    local list = self.list
    self.rows = self.rows - list[index].rows
    table.remove(list, index)
end

function Methods:Put(key, rev, snapshot, rowCount)
    local list = self.list
    local index = Find(self, key)
    local rows = rowCount or 0
    if index then
        local entry = list[index]
        self.rows = self.rows - entry.rows + rows
        entry.rev, entry.snapshot, entry.rows = rev, snapshot, rows
        MoveToFront(list, index)
    else
        table.insert(list, 1, { key = key, rev = rev, snapshot = snapshot, rows = rows })
        self.rows = self.rows + rows
    end
    -- Evict the least recent until both limits hold; a lone page stays even if too big.
    while #list > 1 and (#list > self.maxPages or self.rows > self.maxRows) do
        Remove(self, #list)
    end
end

function Methods:Get(key, rev)
    local index = Find(self, key)
    if not index then return nil end
    local entry = self.list[index]
    if entry.rev ~= rev then
        Remove(self, index)
        return nil
    end
    MoveToFront(self.list, index)
    return entry.snapshot
end

function Methods:Peek(key)
    local index = Find(self, key)
    return index and self.list[index].snapshot or nil
end

function Methods:Drop(key)
    local index = Find(self, key)
    if index then Remove(self, index) end
end

function Methods:Clear()
    local list = self.list
    for i = #list, 1, -1 do list[i] = nil end
    self.rows = 0
end

function Methods:Count()
    return #self.list
end
