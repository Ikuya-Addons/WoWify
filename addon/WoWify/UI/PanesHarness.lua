-- UI/PanesHarness.lua -- throwaway debug aid built only to drive Task 5's
-- UIForever simulator check (and available to any later task that wants
-- to re-exercise a large list without a real 200-entry data source). Same
-- precedent and same guarantees as UI/WidgetsHarness.lua (Task 3): never
-- registered in either WoWify.toc or WoWify_Camelot.toc -- the controller
-- that owns those files does not add it -- and does nothing on its own,
-- even if loaded by accident, until its slash command is actually typed.
--
-- Unlike UI/WidgetsHarness.lua (which builds its own standalone demo
-- panel), this harness builds nothing of its own: it only seeds
-- ns.State with a synthetic queue/playlists array through the SAME public
-- ns.State.Set() every real source would use, then leaves the REAL
-- ns.Player/ns.Tabs/ns.Panes.List code to render it. This is a stronger
-- check than a parallel demo panel would be -- it exercises the actual
-- production Queue/Playlists tabs' ScrollBox at a row count
-- (ns.Fixture.lua's own 3-track/2-playlist data never reaches) rather than
-- a copy of the rendering logic.
--
-- Usage once loaded (see the task report for how it was loaded into
-- UIForever without touching either committed TOC):
--   /wowifypanes queue200       -- connected=true, 200-row synthetic queue
--   /wowifypanes playlists200   -- connected=true, 200-row synthetic playlists
--   /wowifypanes empty          -- ns.State.Reset() (back to fully disconnected/empty)
--   /wowifypanes tab <id>       -- ns.Player._debug.SelectExpandedTab(id); id one of
--                                  lyrics|playlists|search|queue|zones. A debug-only
--                                  accessor (see UI/Player.lua's own comment on it) that
--                                  selects an expanded-layout tab without a mouse click on
--                                  the game canvas -- this project's own UIForever workflow
--                                  notes the canvas cannot be driven by screen coordinate
--                                  (it is WebGL and unreadable).

local _, ns = ...

local function SeedBigQueue()
    local queue = {}
    for i = 1, 200 do
        queue[i] = {
            title = ("Track %d"):format(i),
            artist = ("Artist %d"):format(i),
            album = "Harness Album",
            duration = 180,
        }
    end
    ns.State.Set({ connected = true, queue = queue })
    print("WoWify panes harness: seeded a 200-row queue. /wowify layout expanded, then the Queue tab.")
end

local function SeedBigPlaylists()
    local playlists = {}
    for i = 1, 200 do
        playlists[i] = { name = ("Playlist %d"):format(i), trackCount = i }
    end
    ns.State.Set({ connected = true, playlists = playlists })
    print("WoWify panes harness: seeded 200 playlists. /wowify layout expanded, then the Playlists tab.")
end

local function ClearToEmpty()
    ns.State.Reset()
    print("WoWify panes harness: state reset to the disconnected/empty default.")
end

local function SelectTab(id)
    if not (ns.Player and ns.Player._debug) then
        print("WoWify panes harness: the player hasn't been built yet -- run /wowify first.")
        return
    end

    local ok = ns.Player._debug.SelectExpandedTab(id)
    if ok then
        print(("WoWify panes harness: selected the '%s' tab."):format(id))
    else
        print(("WoWify panes harness: '%s' isn't a known tab id, or the expanded "
            .. "layout's tab strip isn't built yet."):format(id))
    end
end

local function HandleSlashCommand(msg)
    msg = (msg or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
    local command, rest = msg:match("^(%S*)%s*(.-)$")

    if command == "queue200" then
        SeedBigQueue()
    elseif command == "playlists200" then
        SeedBigPlaylists()
    elseif command == "empty" then
        ClearToEmpty()
    elseif command == "tab" then
        SelectTab(rest)
    else
        print("WoWify panes harness: /wowifypanes queue200|playlists200|empty|tab <id>")
    end
end

SLASH_WOWIFYPANES1 = "/wowifypanes"
SlashCmdList["WOWIFYPANES"] = HandleSlashCommand
