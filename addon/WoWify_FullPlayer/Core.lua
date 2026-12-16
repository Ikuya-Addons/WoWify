local addonName, ns = ...

-- Loaded on demand by WoWify the first time the Full Player is opened. Checks that
-- the main addon publishes the version of its table this one was written for, then
-- hands over to the window, which registers itself with the main addon's bridge.

local EXPECTED_API = 1

local mismatchSaid = false
local handlers = {}
local frame

function handlers.ADDON_LOADED(loaded)
    if loaded ~= addonName then return end
    -- Our own load is handled below, once; later addon loads are not our business.
    frame:UnregisterEvent("ADDON_LOADED")
    if WoWify == nil or WoWify.apiVersion ~= EXPECTED_API then
        if not mismatchSaid then
            mismatchSaid = true
            print(ns.L.FULLPLAYER_VERSION_MISMATCH)
        end
        return
    end
    ns.api = WoWify
    WoWifyFullPlayerDB = WoWifyFullPlayerDB or {}
    ns.db = WoWifyFullPlayerDB
    ns.Window.Init()
end

frame = CreateFrame("Frame")
frame:SetScript("OnEvent", function(_, event, ...)
    local handler = handlers[event]
    if handler then handler(...) end
end)
for event in pairs(handlers) do
    pcall(frame.RegisterEvent, frame, event)
end
