-- Api.lua -- the one global this addon publishes, for the optional
-- "WoWify - Full Player" addon, which cannot see this namespace. The last
-- file loaded, so every module below is assigned by now. Nothing else goes
-- in the table and the namespace itself is never exposed.

local _, ns = ...

WoWify = {
    apiVersion = 6,
    State = ns.State,
    Link = ns.Link,
    Themes = ns.Themes,
    Widgets = ns.Widgets,
    Panes = ns.Panes,
    Player = ns.Player,
    Browser = ns.Browser,
    Suggest = ns.Suggest,
    Views = ns.Views,
    FullPlayer = ns.FullPlayer,
    -- The measuring build's recorder (Link/Timing.lua); nil where that file is not loaded.
    Timing = ns.Timing,
    Settings = ns.Settings,
    L = ns.L,
    -- The saved variables table; nil until this addon's ADDON_LOADED.
    GetDB = function() return ns.db end,
}
