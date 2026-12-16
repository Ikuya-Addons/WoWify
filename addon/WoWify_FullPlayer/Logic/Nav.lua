local _, ns = ...

-- Page history for the full player: an address names a page, a nav object walks
-- back and forward through the pages already visited. Pure logic, no frames.

local Nav = {}
ns.Nav = Nav

-- Which fields make up the key, per kind. `name` on an artist address is display only.
local KEY_FIELDS = {
    library = {},
    list = { "item" },
    search = { "query" },
    artist = { "query", "fromArtist", "fromArtistItem", "item" },
    searchList = { "query", "fromArtist", "fromArtistItem", "artist", "artistItem", "item" },
}

-- Every value is length-prefixed, so user text with any character cannot make two
-- different addresses produce the same key. A missing value is "~".
local function Part(value)
    if value == nil then return "~" end
    local text = tostring(value)
    return #text .. ":" .. text
end

function Nav.Key(address)
    local kind = address.kind
    local fields = KEY_FIELDS[kind]
    local key = Part(kind)
    if fields then
        for i = 1, #fields do
            key = key .. "|" .. Part(address[fields[i]])
        end
    end
    return key
end

local Methods = {}
local Meta = { __index = Methods }

function Nav.New(limit)
    return setmetatable({ limit = limit or 50, entries = {}, keys = {}, pos = 0 }, Meta)
end

function Methods:Current()
    return self.entries[self.pos]
end

function Methods:CanBack()
    return self.pos > 1
end

function Methods:CanForward()
    return self.pos < #self.entries
end

function Methods:Go(address)
    local key = Nav.Key(address)
    if self.keys[self.pos] == key then return end
    local entries, keys = self.entries, self.keys
    for i = #entries, self.pos + 1, -1 do
        entries[i] = nil
        keys[i] = nil
    end
    entries[#entries + 1] = address
    keys[#keys + 1] = key
    if #entries > self.limit then
        table.remove(entries, 1)
        table.remove(keys, 1)
    end
    self.pos = #entries
end

function Methods:Back()
    if self.pos <= 1 then return nil end
    self.pos = self.pos - 1
    return self.entries[self.pos]
end

function Methods:Forward()
    if self.pos >= #self.entries then return nil end
    self.pos = self.pos + 1
    return self.entries[self.pos]
end

function Methods:Replace(address)
    if self.pos == 0 then
        self:Go(address)
        return
    end
    self.entries[self.pos] = address
    self.keys[self.pos] = Nav.Key(address)
end
