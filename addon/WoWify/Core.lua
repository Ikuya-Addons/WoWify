-- Core.lua -- addon skeleton: event dispatch, version metadata, /wowify.

local addonName, ns = ...

ns.version = C_AddOns.GetAddOnMetadata(addonName, "Version")

local handlers = {}

-- Hiding the player when connected goes false must be undone on reconnect.
-- Tracks whether THIS
-- file's own "show when disconnected" handler (ADDON_LOADED, below) is
-- what hid the player, so reconnecting only re-shows a player this exact
-- setting closed -- never one the user separately closed for an unrelated
-- reason (the header close button, /wowify, the quick menu's Hide) while
-- it happened to also be disconnected. File-scope so the ns.State.Subscribe
-- closure (set up once, inside ADDON_LOADED) keeps the same upvalue across
-- every later connected/disconnected transition during the session.
local hiddenForDisconnect = false

-- Prints the same version/build/flavor/iface line /wowify version has
-- always printed. Forward-declared as a plain `local function` (rather
-- than defined further down, after handlers.ADDON_LOADED) so both that
-- handler's "debug on" print (Settings.lua's Advanced "debug"
-- checkbox, ns.db.debug) and HandleSlashCommand's "version" branch close
-- over the SAME local, not a global that happens to not exist yet.
local function PrintStatus()
    local flavor = ns.isForever and "forever" or "unknown"
    print(("WoWify %s on %s build %s iface %s"):format(
        ns.version, flavor, tostring(ns.build), tostring(ns.iface)))
end

function handlers.ADDON_LOADED(loadedAddon)
    if loadedAddon ~= addonName then return end

    WoWifyDB = WoWifyDB or {}
    WoWifyThemes = WoWifyThemes or {}
    ns.db = WoWifyDB
    ns.themes = WoWifyThemes

    -- The measuring build's recorder reads its switch from the saved variables (Link/Timing.lua).
    if ns.Timing then ns.Timing.Init() end

    -- "Create the player on load": wires up its persisted-settings
    -- plumbing (layout/lock read from the character profile) now that
    -- ns.db exists. The frame tree itself stays lazy -- built only on the
    -- first Show() -- per UI/Player.lua's own design decision; the player
    -- starts hidden and is opened with /wowify, never auto-shown here.
    ns.Player.Init()

    -- The Blizzard settings panel (guarded internally -- see
    -- Settings.lua's own feature test) and the addon-compartment/minimap
    -- entry (guarded internally -- see Minimap.lua). Neither depends on
    -- the other, and both are safe to call unconditionally here.
    if ns.Settings then
        ns.Settings.Register()
    end
    if ns.Minimap then
        ns.Minimap.Init()
    end

    -- "Show when disconnected" (Settings.lua's General section): real
    -- behaviour lives here, not duplicated in Settings.lua, which only
    -- persists the flag. ns.Player.Hide() is the one public entry point
    -- this needs -- never touches ns.Player's internals. A
    -- disconnected store is normal/expected today (there is no data
    -- source at all yet), so this only ever fires when the
    -- user has explicitly turned the setting off.
    if ns.State then
        -- ns.State.Subscribe's callback receives the set of changed
        -- keys, not the new value directly (State.lua's own Notify) --
        -- read the live value back through Get() rather than assuming
        -- an argument shape this file doesn't own.
        --
        -- Made symmetric (see hiddenForDisconnect's own comment above):
        -- reconnecting shows the player again, but only when THIS handler
        -- was the one that hid it.
        ns.State.Subscribe("connected", function()
            local connected = ns.State.Get().connected == true

            if not connected then
                if ns.db.showWhenDisconnected == false then
                    hiddenForDisconnect = true
                    ns.Player.Hide()
                end
            elseif hiddenForDisconnect then
                hiddenForDisconnect = false
                ns.Player.Show()
            end
        end)
    end

    if ns.db.debug then
        PrintStatus()
    end
end

-- The link starts at login, not ADDON_LOADED: the strip is sized from the
-- effective UI scale, which is only settled once the world is loading.
function handlers.PLAYER_LOGIN()
    if ns.Link and ns.Link.Session then
        ns.Link.Session.Start()
    end
    -- Also after the link: the window it reopens asks the link for its data.
    if ns.FullPlayer then
        ns.FullPlayer.RestoreOnLogin()
    end
    -- After the link, so a resumed session can command the player at once.
    if ns.Link and ns.Link.TogetherWire then
        ns.Link.TogetherWire.Start()
    end
end

-- Only a login or a reload starts the "companion not detected" clock; the
-- payload is (isInitialLogin, isReloadingUi).
function handlers.PLAYER_ENTERING_WORLD(isInitialLogin, isReloadingUi)
    if ns.Link and ns.Link.Presence then
        ns.Link.Presence.OnEnteringWorld(isInitialLogin, isReloadingUi)
    end
end

-- Written on PLAYER_LOGOUT as well as on drag-stop (UI/Player.lua's own
-- OnDragStop handler), so a crash loses at most the current drag.
function handlers.PLAYER_LOGOUT()
    ns.Player.Flush()
end

local frame = CreateFrame("Frame", addonName .. "EventFrame")
frame:SetScript("OnEvent", function(_, event, ...)
    local handler = handlers[event]
    if handler then handler(...) end
end)

ns.RegisterEvents(frame, handlers)
ns.eventFrame = frame

-- /wowify             toggle the player
-- /wowify full        open or close the Full Player (when that addon is installed)
-- /wowify companion   show where to get the companion program
-- /wowify demo        start/stop the fixture (and show the player, when starting)
-- /wowify layout <name>   compact|standard|expanded
-- /wowify scale <n>  set the player scale without opening Settings
-- /wowify lock        toggle the drag lock
-- /wowify version     the old bare-command status print, kept as a named subcommand
-- /wowify timing [on|off|clear]   record and print where waits come from (Link/Timing.lua)
local function HandleSlashCommand(msg)
    msg = strtrim(msg or "")
    local command, rest = msg:match("^(%S*)%s*(.-)$")
    command = command:lower()

    if command == "" then
        ns.Player.Toggle()
    elseif command == "full" and ns.FullPlayer and ns.FullPlayer.IsAvailable() then
        ns.FullPlayer.Toggle()
    elseif command == "companion" then
        if ns.Companion then ns.Companion.Show() end
    elseif command == "demo" then
        if ns.Fixture.IsRunning() then
            ns.Fixture.Stop()
            print(ns.L.WOWIFY_CMD_DEMO_STOPPED)
        else
            ns.Fixture.Start()
            ns.Player.Show()
            print(ns.L.WOWIFY_CMD_DEMO_STARTED)
        end
    elseif command == "layout" then
        -- ns.Player.SetLayout validates the name itself and returns false
        -- for anything it doesn't recognise -- no need to duplicate its
        -- {compact, standard, expanded} set here.
        if not ns.Player.SetLayout(rest:lower()) then
            print(ns.L.WOWIFY_CMD_LAYOUT_USAGE)
        end
    elseif command == "lock" then
        ns.Player.Lock(not ns.Player.IsLocked())
        print(ns.Player.IsLocked() and ns.L.WOWIFY_CMD_LOCKED or ns.L.WOWIFY_CMD_UNLOCKED)
    elseif command == "linkcheck" then
        -- Harness cadence for the in-game checkpoint only; see Link/Session.lua.
        -- Two steps: the first arms and prints the harness command line, the
        -- second starts the clock.
        local session = ns.Link and ns.Link.Session
        local step, slot = nil, nil
        if session then step, slot = session.StartCadence() end
        if step == "armed" then
            print(ns.L.WOWIFY_LINK_CADENCE_ARMED:format(session.Stats().nonce, slot))
        elseif step == "started" then
            print(ns.L.WOWIFY_LINK_CADENCE:format(session.CADENCE_SECONDS))
        end
    elseif command == "version" then
        PrintStatus()
    elseif command == "scale" then
        -- Scaling without the Settings window open. The player sits centred
        -- and Blizzard's options panel is centred on a higher strata, so
        -- "it disappeared while I moved the slider" and "it is behind the
        -- options window" look identical from the user's chair. This tells
        -- them apart.
        local value = tonumber(rest)
        if not value then
            print(("WoWify: scale is %s. Usage: /wowify scale 0.5-1.5")
                :format(tostring(ns.Player.GetScale())))
        else
            ns.Player.SetScale(value)
            print(("WoWify: scale set to %s."):format(tostring(ns.Player.GetScale())))
        end
    elseif command == "debug" then
        -- Diagnostic for a frame that has gone missing; see
        -- ns.Player.DebugState's own comment.
        local link = ns.Link and ns.Link.Session and ns.Link.Session.IsRunning()
            and ns.Link.Session.Stats()
        if link then
            print(ns.L.WOWIFY_LINK_DEBUG:format(
                tostring(link.nonce), tostring(link.connected), tostring(link.cadence), link.gen,
                link.lastPayloadAge and ("%.1fs"):format(link.lastPayloadAge) or "never",
                link.requests, link.commands, link.commandRepeats, link.stale,
                link.probes, link.generations,
                link.decoded, link.noChange, link.abandoned, link.discarded, link.refused,
                tostring(link.noHoldAllowed), link.shortRequests or 0, link.shortLost or 0,
                math.floor((link.shortOffFor or 0) + 0.5)))
        end
        if ns.Link and ns.Link.TogetherWire and ns.Link.TogetherWire.DebugLine then
            print(ns.Link.TogetherWire.DebugLine())
        end
        local d = ns.Player.DebugState and ns.Player.DebugState()
        if not d then
            print("WoWify: the player has not been built this session.")
        else
            print(("WoWify: shown=%s visible=%s alpha=%.2f strata=%s layout=%s")
                :format(tostring(d.shown), tostring(d.visible), d.alpha or -1,
                        tostring(d.strata), tostring(d.layout)))
            print(("WoWify: scale=%s effScale=%s dbScale=%s")
                :format(tostring(d.scale), tostring(d.effScale), tostring(d.dbScale)))
            print(("WoWify: size=%sx%s point=%s/%s off=(%s, %s)")
                :format(tostring(d.w), tostring(d.h), tostring(d.point),
                        tostring(d.relPoint), tostring(d.x), tostring(d.y)))
            print(("WoWify: rect L=%s B=%s R=%s T=%s")
                :format(tostring(d.left), tostring(d.bottom),
                        tostring(d.right), tostring(d.top)))
            print(("WoWify: UIParent=%sx%s effScale=%s saved=(%s, %s)")
                :format(tostring(d.uiW), tostring(d.uiH), tostring(d.uiEffScale),
                        tostring(d.savedX), tostring(d.savedY)))
            print(("WoWify: SettingsPanel shown=%s strata=%s rect L=%s B=%s R=%s T=%s")
                :format(tostring(d.settingsShown), tostring(d.settingsStrata),
                        tostring(d.settingsL), tostring(d.settingsB),
                        tostring(d.settingsR), tostring(d.settingsT)))
            if d.settingsShown and d.left and d.settingsL
                and d.left < d.settingsR and d.right > d.settingsL
                and d.bottom < d.settingsT and d.top > d.settingsB then
                print("WoWify: the settings window OVERLAPS the player and sits above it.")
                print("WoWify: the player is not missing -- it is behind the options panel.")
            end
        end
    elseif command == "timing" and ns.Timing then
        -- /wowify timing [on|off|clear]: the measuring build's readout (Link/Timing.lua).
        for _, line in ipairs(ns.Timing.Command(rest)) do print(line) end
    elseif ns.Link and ns.Link.TogetherWire and ns.Link.TogetherWire.HandleSlash(command, rest) then
        -- Listen Along: host, invite, end, leave, say, control, together, accept, decline.
        return
    else
        print(ns.L.WOWIFY_CMD_USAGE)
        print(ns.L.WOWIFY_TOGETHER_USAGE)
    end
end

SLASH_WOWIFY1 = "/wowify"
SlashCmdList["WOWIFY"] = HandleSlashCommand
