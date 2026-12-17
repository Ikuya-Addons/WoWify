local _, ns = ...

-- Recents: the searches the player ran, newest first, ten at most, without
-- repeats. What is stored is the raw text the player typed (clipped as the
-- search request clips it), kept in ns.db.recentSearches (SavedVariables).
-- Only text that was actually submitted is recorded, and it is never sent
-- anywhere except as the search request itself. Pure logic: no frames, no
-- timers; the list functions never change the table they are given.
local Recents = {}
ns.Link = ns.Link or {}
ns.Link.Recents = Recents

Recents.MAX = 10

-- Key is what two entries are compared by: surrounding whitespace removed and
-- lower-cased with string.lower (ASCII only; non-ASCII letters are not folded).
function Recents.Key(text)
    if type(text) ~= "string" then return "" end
    return (text:match("^%s*(.-)%s*$"):lower())
end

-- Clean is the text as it would be sent: trimmed, control characters removed,
-- cut to the search limit on a character boundary.
function Recents.Clean(text)
    return ns.Link.Protocol.ClipSearchText(text)
end

-- Added returns a new list with the cleaned text first and any entry with the
-- same key removed. An empty cleaned text returns list itself.
function Recents.Added(list, text)
    local clean = Recents.Clean(text)
    if clean == "" then return list end
    local key = Recents.Key(clean)
    local out = { clean }
    for i = 1, #list do
        if #out >= Recents.MAX then break end
        local entry = list[i]
        if Recents.Key(entry) ~= key then out[#out + 1] = entry end
    end
    return out
end

-- Removed returns a new list without the entry with the same key, or list
-- itself when none matches.
function Recents.Removed(list, text)
    local key = Recents.Key(text)
    local out, found = {}, false
    for i = 1, #list do
        if Recents.Key(list[i]) == key then
            found = true
        else
            out[#out + 1] = list[i]
        end
    end
    if not found then return list end
    return out
end

-- Sanitized makes whatever was saved safe: only strings, each cleaned, empty
-- ones and later duplicates dropped, cut to MAX. Saved data may be damaged, so
-- the work is bounded: at most four times MAX entries are looked at and each is
-- cut to four times the search limit before it is trimmed.
function Recents.Sanitized(value)
    local out = {}
    if type(value) ~= "table" then return out end
    local seen = {}
    local maxBytes = 4 * ns.Link.Protocol.MAX_SEARCH_BYTES
    for i = 1, math.min(#value, 4 * Recents.MAX) do
        if #out >= Recents.MAX then break end
        local v = value[i]
        if type(v) == "string" then
            local clean = Recents.Clean(v:sub(1, maxBytes))
            local key = Recents.Key(clean)
            if clean ~= "" and not seen[key] then
                seen[key] = true
                out[#out + 1] = clean
            end
        end
    end
    return out
end

-- Get returns the saved list made safe. The caller reads it, never changes it.
-- The result is kept until the saved table is replaced or changes length, so
-- asking on every keystroke costs nothing (the list is only ever replaced as a
-- whole, never edited in place).
local cachedSource, cachedLength, cachedList

function Recents.Get()
    if not ns.db then return {} end
    local saved = ns.db.recentSearches
    if type(saved) ~= "table" then return {} end
    if saved ~= cachedSource or #saved ~= cachedLength then
        cachedSource, cachedLength = saved, #saved
        cachedList = Recents.Sanitized(saved)
    end
    return cachedList
end

-- Record stores text as the newest entry. False when there is no saved
-- variable table yet or the cleaned text is empty.
function Recents.Record(text)
    if not ns.db then return false end
    if Recents.Clean(text) == "" then return false end
    ns.db.recentSearches = Recents.Added(Recents.Get(), text)
    return true
end

function Recents.Remove(text)
    if not ns.db then return end
    ns.db.recentSearches = Recents.Removed(Recents.Get(), text)
end

function Recents.Clear()
    if not ns.db then return end
    ns.db.recentSearches = nil
end

-- ShouldRecord: a search was really sent (Enter, the search button or a click
-- on a term), and not by the typing timer.
function Recents.ShouldRecord(canSearch, ok, typed)
    return canSearch == true and ok == true and typed ~= true
end
