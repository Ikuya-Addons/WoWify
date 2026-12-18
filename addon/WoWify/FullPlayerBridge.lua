-- FullPlayerBridge.lua -- the link between this addon and the optional,
-- load-on-demand "WoWify - Full Player" addon (a large window).
--
-- That addon cannot see this namespace, so it reads the published table
-- (Api.lua) and calls ns.FullPlayer.Register(impl) when it loads. This file
-- knows whether it is installed, loads it the first time it is wanted, and
-- opens and closes it. Every way in (the header button, /wowify full, the
-- quick menu, the key binding) asks IsAvailable() and shows itself only when
-- the other addon exists and can be loaded.
--
-- The C_AddOns calls below are declared in the Forever client's generated
-- documentation and have not been confirmed in game. Each is feature-tested
-- and wrapped in pcall, so a client that lacks one or rejects an argument
-- makes the Full Player unavailable instead of throwing.

local _, ns = ...

local FullPlayer = {}
ns.FullPlayer = FullPlayer

FullPlayer.ADDON = "WoWify_FullPlayer"

local impl -- what the second addon registered
local loadedOnce = false -- a successful load is remembered for the session

-- Calls fn(...) under pcall and returns its first two results, or nil.
local function Safe(fn, ...)
    if type(fn) ~= "function" then
        return nil
    end
    local ok, a, b = pcall(fn, ...)
    if ok then
        return a, b
    end
    return nil
end

local function IsAlreadyLoaded()
    if not (C_AddOns and C_AddOns.IsAddOnLoaded) then
        return false
    end
    -- UNVERIFIED: C_AddOns.IsAddOnLoaded(name) -> loadedOrLoading, loaded is declared
    -- in the client docs and not yet confirmed in game.
    local _, loaded = Safe(C_AddOns.IsAddOnLoaded, FullPlayer.ADDON)
    return loaded == true
end

-- True when the second addon is installed and can be loaded on demand. Cheap:
-- two table lookups and two calls, nothing cached but a successful load.
function FullPlayer.IsAvailable()
    if loadedOnce or impl then
        return true
    end
    if not (C_AddOns and C_AddOns.DoesAddOnExist and C_AddOns.IsAddOnLoadable) then
        return false
    end
    -- UNVERIFIED: C_AddOns.DoesAddOnExist(name) -> exists is declared in the client
    -- docs and not yet confirmed in game.
    if not Safe(C_AddOns.DoesAddOnExist, FullPlayer.ADDON) then
        return false
    end
    local character = (UnitName and UnitName("player")) or "0"
    -- UNVERIFIED: C_AddOns.IsAddOnLoadable(name, character, demandLoaded) -> loadable,
    -- reason is declared in the client docs and not yet confirmed in game.
    return Safe(C_AddOns.IsAddOnLoadable, FullPlayer.ADDON, character, true) == true
end

-- Called by the second addon while it loads.
function FullPlayer.Register(registered)
    if type(registered) == "table" then
        impl = registered
    end
end

local failureSaid = false -- one line per session, not one per click

local function PrintLoadFailed(reason)
    if failureSaid then return end
    failureSaid = true
    if reason then
        -- The client has a localized sentence for each load-failure token.
        local text = rawget(_G, "ADDON_" .. tostring(reason)) or tostring(reason)
        print(ns.L.WOWIFY_FULLPLAYER_LOAD_FAILED:format(text))
    else
        print(ns.L.WOWIFY_FULLPLAYER_LOAD_FAILED_NOREASON)
    end
end

-- Loads the second addon once. Returns true, or false and the reason.
local function EnsureLoaded()
    if loadedOnce or impl then
        return true
    end
    if IsAlreadyLoaded() then
        loadedOnce = true
        return true
    end
    if not (C_AddOns and C_AddOns.LoadAddOn) then
        return false
    end
    -- UNVERIFIED: C_AddOns.LoadAddOn(name) -> loaded, reason is declared in the client
    -- docs and not yet confirmed in game.
    local loaded, reason = Safe(C_AddOns.LoadAddOn, FullPlayer.ADDON)
    if loaded or impl then
        loadedOnce = true
        return true
    end
    return false, reason
end

-- Opens the window, loading the addon on first use. Returns true, or false
-- and a reason. A failure prints one line and leaves the small player alone.
local declined = false
function FullPlayer.Open(instant)
    -- Measuring only (Link/Timing.lua): the first open of the window, which loads the addon.
    local timed = ns.TimingOn and not impl
    if timed then ns.Timing.Begin("fullopen") end
    local ok, reason = EnsureLoaded()
    if timed and ok then ns.Timing.Mark("fullopen", "loaded") end
    if ok and not impl then
        -- Loaded, but it never registered: it declined (a version mismatch) and said why
        -- itself, once. Only a later attempt gets this addon's own line.
        if not declined then
            declined = true
            if timed then ns.Timing.Cancel("fullopen") end
            return false
        end
        ok = false
    end
    if not ok then
        if timed then ns.Timing.Cancel("fullopen") end
        PrintLoadFailed(reason)
        return false, reason
    end
    -- The window is another addon's code: an error in it must not leave the
    -- small player hidden behind a window that did not open.
    local called, err = pcall(impl.Open, instant)
    if timed then
        if called then
            ns.Timing.Mark("fullopen", "shown")
            ns.Timing.End("fullopen", "ok")
        else
            ns.Timing.Cancel("fullopen")
        end
    end
    if not called then
        FullPlayer.NoteOpen(false)
        if ns.Player and ns.Player.SetSuppressed then ns.Player.SetSuppressed(false) end
        PrintLoadFailed(nil)
        return false, err
    end
    return true
end

function FullPlayer.IsOpen()
    if not impl then return false end
    local called, open = pcall(impl.IsOpen)
    return called and open == true
end

function FullPlayer.Close(instant)
    if FullPlayer.IsOpen() then
        pcall(impl.Close, instant)
    end
end

function FullPlayer.Toggle()
    if FullPlayer.IsOpen() then
        FullPlayer.Close()
    else
        FullPlayer.Open()
    end
end

-- The second addon reports its state; the flag lets the next login reopen it.
function FullPlayer.NoteOpen(isOpen)
    if ns.db then
        ns.db.fullPlayerOpen = isOpen and true or nil
    end
end

-- PLAYER_LOGIN, after the link has started: reopen the window that was open
-- at logout. Never throws, and never leaves the small player hidden behind a
-- window that did not open.
function FullPlayer.RestoreOnLogin()
    if not (ns.db and ns.db.fullPlayerOpen) then
        return
    end
    if not FullPlayer.IsAvailable() then
        ns.db.fullPlayerOpen = nil
        return
    end
    local called, opened = pcall(FullPlayer.Open, true)
    if not (called and opened) then
        -- Not retried at every login: the next open is the player's own.
        ns.db.fullPlayerOpen = nil
        if ns.Player and ns.Player.SetSuppressed then ns.Player.SetSuppressed(false) end
    end
end
