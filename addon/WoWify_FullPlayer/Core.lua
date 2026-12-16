local addonName = ...

-- Loaded on demand by WoWify the first time the Full Player is opened.
local frame = CreateFrame("Frame")
pcall(frame.RegisterEvent, frame, "ADDON_LOADED")
frame:SetScript("OnEvent", function(_, _, loaded)
    if loaded ~= addonName then return end
    print("WoWify - Full Player: loaded, saved settings " .. (WoWifyFullPlayerDB == nil and "new" or "found"))
    WoWifyFullPlayerDB = WoWifyFullPlayerDB or {}
end)
