-- tests/fullplayer_tiles_spec.lua -- spec for the full player's tile helper (UI/Tiles.lua): the
-- pure geometry at several column counts, how a strip is drawn and hit-tested at one width, and
-- when the hover ticker is made and cancelled. Frames are fakes; the look is checked in game.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local ROOT = WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/"
local P = { ROW_ALBUM = 2, COVER_SHEET_SIDE = 4 }

local function NewNode(kind, parent)
    local f = { kind = kind, parent = parent, shown = true, points = {}, hooks = {}, over = true,
        sets = {} }
    function f:SetPoint(...) self.points[#self.points + 1] = { ... } end
    function f:ClearAllPoints() self.points = {} end
    function f:Show() self.shown = true end
    function f:Hide() self.shown = false end
    function f:SetShown(v) self.shown = v and true or false end
    function f:IsShown() return self.shown end
    function f:SetSize(w, h) self.width, self.height = w, h end
    function f:SetWidth(w) self.width = w end
    function f:GetWidth() return self.width end
    function f:SetText(t) self.text = t end
    function f:SetTexCoord(l, r, t, b) self.coords = { l, r, t, b } end
    function f:GetStringWidth() return 10 end
    function f:CreateTexture() return NewNode("Texture", self) end
    function f:CreateFontString() return NewNode("FontString", self) end
    function f:GetFrameLevel() return 1 end
    function f:SetFrameLevel() end
    function f:HookScript(name, fn)
        self.hooks[name] = self.hooks[name] or {}
        table.insert(self.hooks[name], fn)
    end
    function f:IsMouseOver() return self.over end
    function f:SetClipsChildren() end
    setmetatable(f, { __index = function(_, key)
        if key == "ownerList" or key == "FGTiles" or key == "FGHooked" or key == "GetUnboundedStringWidth" then
            return nil
        end
        return function() end
    end })
    return f
end

local function Rig()
    local saved = { CreateFrame = rawget(_G, "CreateFrame"), C_Timer = rawget(_G, "C_Timer"),
        GetCursorPosition = rawget(_G, "GetCursorPosition") }
    local rig = { tickers = {}, clicks = {}, cursor = 0, rects = {} }
    rawset(_G, "CreateFrame", function(kind, _, parent) return NewNode(kind, parent) end)
    rawset(_G, "C_Timer", { NewTicker = function(_, fn)
        local ticker = { cancelled = false, fn = fn }
        function ticker:Cancel() self.cancelled = true end
        rig.tickers[#rig.tickers + 1] = ticker
        return ticker
    end })
    rawset(_G, "GetCursorPosition", function() return rig.cursor, 0 end)
    local ns = {
        Skin = { Font = function() end, ApplyRound = function() end },
        Window = { GAP = 8, GetLayout = function() return { tile = 200, columns = 3 } end },
        api = {
            Browser = {
                CoverPath = function(d) if d.art then return "file" .. d.art, false end return nil end,
                -- Records what the draw site asked for; the numbers say which cell it was.
                CoverRect = function(item, cell)
                    rig.rects[#rig.rects + 1] = { item = item, cell = cell }
                    local n = cell or (item % 16)
                    return n, n + 1, 0, 1
                end,
                CutTooltip = function() return nil end,
            },
            Link = { Protocol = P },
            Panes = { List = { SCROLLBAR_GUTTER = 18 } },
        },
    }
    assert(loadfile(ROOT .. "UI/Tiles.lua"))("WoWify_FullPlayer", ns)
    rig.ns, rig.Tiles = ns, ns.Tiles
    function rig.list(width)
        local list = NewNode("Frame")
        list.ScrollBox = NewNode("Frame", list)
        list.ScrollBox.width = width
        return list
    end
    -- An instance on a list `width` wide, `columns` columns, active.
    function rig.instance(columns, width)
        local list = rig.list(width)
        local instance = rig.Tiles.New({
            colours = function()
                local c = { r = 1, g = 1, b = 1, a = 1 }
                return { raised = c, text = c, muted = c, hover = c }
            end,
            onClick = function(tile) rig.clicks[#rig.clicks + 1] = tile end,
            pad = 16,
        })
        instance:Attach(list)
        instance:SetActive(true)
        instance:SetGeometry(columns, instance:Measure({ tile = 200, columns = columns }))
        rig.theList = list
        return instance, list
    end
    function rig.button(list, tiles)
        local button = NewNode("Button")
        button.ownerList = list
        local data = { type = "tiles", tiles = tiles }
        function button:GetElementData() return { data = data, index = 1 } end
        function button:GetLeft() return 0 end
        function button:GetEffectiveScale() return 1 end
        function button:IsShown() return true end
        function button:HookScript(name, fn)
            self.hooks[name] = self.hooks[name] or {}
            table.insert(self.hooks[name], fn)
        end
        function button:Fire(name)
            for _, fn in ipairs(self.hooks[name] or {}) do fn(self) end
        end
        return button, data
    end
    function rig.restore()
        rawset(_G, "CreateFrame", saved.CreateFrame)
        rawset(_G, "C_Timer", saved.C_Timer)
        rawset(_G, "GetCursorPosition", saved.GetCursorPosition)
    end
    return rig
end

local function With(fn)
    local rig = Rig()
    local ok, err = pcall(fn, rig)
    rig.restore()
    if not ok then error(err, 0) end
end

local function Tiles(n)
    local out = {}
    for i = 1, n do out[i] = { item = i - 1, kind = P.ROW_ALBUM, name = "N" .. i, sub = "S" .. i } end
    return out
end

test("the tile under an offset at 2, 3 and 5 columns, with the boundaries on the right tile", function()
    With(function(rig)
        local C = rig.Tiles.TileColumn
        assertEqual(C(0, 600, 2, 2), 1)
        assertEqual(C(299.9, 600, 2, 2), 1)
        assertEqual(C(300, 600, 2, 2), 2, "the boundary belongs to the next tile")
        assertEqual(C(599.9, 600, 2, 2), 2)
        assertEqual(C(600, 600, 2, 2), nil, "past the strip")
        assertEqual(C(-1, 600, 3, 3), nil, "left of the strip")
        assertEqual(C(199.9, 600, 3, 3), 1)
        assertEqual(C(200, 600, 3, 3), 2)
        assertEqual(C(400, 600, 3, 3), 3)
        assertEqual(C(119, 600, 5, 5), 1)
        assertEqual(C(120, 600, 5, 5), 2)
        assertEqual(C(480, 600, 5, 5), 5)
    end)
end)

test("the partial last strip has no tile where it has no tile", function()
    With(function(rig)
        local C = rig.Tiles.TileColumn
        assertEqual(C(100, 600, 3, 2), 1)
        assertEqual(C(300, 600, 3, 2), 2)
        assertEqual(C(450, 600, 3, 2), nil, "the empty third column")
        assertEqual(C(450, 600, 3, 0), nil)
        assertEqual(C(10, 0, 3, 3), nil, "no width")
        assertEqual(C(10, 600, 0, 3), nil, "no columns")
        assertEqual(C(nil, 600, 3, 3), nil)
    end)
end)

test("the cover side follows the tile width and is capped", function()
    With(function(rig)
        assertEqual(rig.Tiles.CoverSide(135), 119)
        assertEqual(rig.Tiles.CoverSide(400), 168)
        assertEqual(rig.Tiles.CoverSide(5), 1)
    end)
end)

test("the width is measured from the list, or worked out from the layout while it has none", function()
    With(function(rig)
        local instance = rig.instance(3, 700)
        assertEqual(instance:Measure({ tile = 200, columns = 3 }), 700)
        rig.theList.ScrollBox.width = nil
        -- 200 * 4 - 2 * 8 (gap and the window's margin) - 2 * 16 (pad) - 18 (scroll bar)
        assertEqual(instance:Measure({ tile = 200, columns = 4 }), 734)
    end)
end)

test("strips are drawn at the width and columns they were given, at 2, 3 and 5 columns", function()
    With(function(rig)
        for _, columns in ipairs({ 2, 3, 5 }) do
            local instance, list = rig.instance(columns, 600)
            local button, data = rig.button(list, Tiles(columns))
            instance:Render(button, data)
            local width = 600 / columns
            for i = 1, columns do
                local tile = button.FGTiles[i]
                local point = tile.back.points[1]
                assertEqual(point[4], (i - 1) * width + 8, "tile " .. i .. " of " .. columns)
                assertEqual(tile.name.width, width - 16)
                assertEqual(tile.name.text, "N" .. i)
            end
            -- a new width at the same columns moves and narrows every tile
            instance:SetGeometry(columns, 900)
            instance:Render(button, data)
            assertEqual(button.FGTiles[columns].back.points[1][4], (columns - 1) * 900 / columns + 8)
        end
    end)
end)

test("tiles: a tile with a cell draws that cell", function()
    With(function(rig)
        local instance, list = rig.instance(2, 600)
        local tiles = Tiles(2)
        tiles[1].art, tiles[1].cell = 3, 9
        tiles[2].art, tiles[2].cell = 3, 255
        local button, data = rig.button(list, tiles)
        instance:Render(button, data)
        assertEqual(button.FGTiles[1].cover.coords[1], 9, "the placed cell")
        assertEqual(button.FGTiles[2].cover.coords[1], 255, "a whole file")
        assertEqual(rig.rects[1].cell, 9, "cell handed over")
        assertEqual(rig.rects[2].cell, 255, "whole-file cell handed over")
    end)
end)

test("tiles: a tile without one draws the cell of its row", function()
    With(function(rig)
        local instance, list = rig.instance(2, 600)
        local tiles = Tiles(2)
        tiles[1].art, tiles[2].art = 3, 3
        local button, data = rig.button(list, tiles)
        instance:Render(button, data)
        assertEqual(rig.rects[1].cell, nil, "no cell")
        assertEqual(rig.rects[2].item, 1, "the row")
        assertEqual(button.FGTiles[2].cover.coords[1], 1, "item % 16")
    end)
end)

test("a partial last strip hides the tiles a longer strip left on the row", function()
    With(function(rig)
        local instance, list = rig.instance(3, 600)
        local button, full = rig.button(list, Tiles(3))
        instance:Render(button, full)
        assertEqual(button.FGTiles[3].name.shown, true)
        local _, partial = rig.button(list, Tiles(2))
        instance:Render(button, partial)
        assertEqual(button.FGTiles[2].name.shown, true)
        assertEqual(button.FGTiles[3].name.shown, false)
        assertEqual(button.FGTiles[3].back.shown, false)
        instance:HideAll(button)
        assertEqual(button.FGTiles[1].name.shown, false)
    end)
end)

test("a click goes to the tile under the pointer, at the column boundaries", function()
    With(function(rig)
        local instance, list = rig.instance(3, 600)
        local button, data = rig.button(list, Tiles(2))
        for _, case in ipairs({ { 0, "N1" }, { 199, "N1" }, { 200, "N2" }, { 399, "N2" }, { 400, nil },
            { 599, nil } }) do
            rig.cursor = case[1]
            rig.clicks = {}
            instance:Click(data, button)
            local clicked = rig.clicks[1]
            assertEqual(clicked and clicked.name, case[2], "x = " .. case[1])
        end
        instance:Click({ type = "song" }, button)
        assertEqual(#rig.clicks, 0, "a row that is not a strip")
    end)
end)

test("the hover ticker is made on entering a strip of the page's list, once", function()
    With(function(rig)
        local instance, list = rig.instance(3, 600)
        local button, data = rig.button(list, Tiles(3))
        instance:Render(button, data)
        button:Fire("OnEnter")
        assertEqual(#rig.tickers, 1)
        assertEqual(rig.tickers[1].cancelled, false)
        button:Fire("OnEnter") -- entered again: the first is cancelled, one runs
        assertEqual(#rig.tickers, 2)
        assertEqual(rig.tickers[1].cancelled, true)
        assertEqual(rig.tickers[2].cancelled, false)
    end)
end)

test("no ticker is made for an inactive page or a row another list owns", function()
    With(function(rig)
        local instance, list = rig.instance(3, 600)
        local button, data = rig.button(list, Tiles(3))
        instance:Render(button, data)
        instance:SetActive(false)
        button:Fire("OnEnter")
        assertEqual(#rig.tickers, 0, "inactive")
        instance:SetActive(true)
        button.ownerList = rig.list(600)
        button:Fire("OnEnter")
        assertEqual(#rig.tickers, 0, "another list's row")
    end)
end)

test("the ticker is cancelled on leaving, going inactive, a lost pointer, a new list and Stop", function()
    With(function(rig)
        local instance, list = rig.instance(3, 600)
        local button, data = rig.button(list, Tiles(3))
        instance:Render(button, data)
        local function Entered()
            button.over = true
            button:Fire("OnEnter")
            return rig.tickers[#rig.tickers]
        end
        local ticker = Entered()
        button:Fire("OnLeave")
        assertEqual(ticker.cancelled, true, "left")
        ticker = Entered()
        instance:SetActive(false)
        assertEqual(ticker.cancelled, true, "page hidden")
        instance:SetActive(true)
        ticker = Entered()
        button.over = false
        ticker.fn() -- the next tick finds the pointer gone
        assertEqual(ticker.cancelled, true, "pointer gone")
        ticker = Entered()
        button.ownerList = nil
        ticker.fn()
        assertEqual(ticker.cancelled, true, "the row went to another pane")
        button.ownerList = list
        ticker = Entered()
        instance:Attach(rig.list(600))
        assertEqual(ticker.cancelled, true, "a new list")
        instance:SetActive(true)
        ticker = Entered()
        instance:Stop()
        assertEqual(ticker.cancelled, true, "stopped")
    end)
end)
