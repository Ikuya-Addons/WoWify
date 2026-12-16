-- luacheck config for WoW addons.
-- Run:  luacheck .
-- The WoW client injects a large global API, so without this every Blizzard call
-- reads as an "undefined global" and the real bugs drown in noise.

std = "lua51"
max_line_length = 120

-- Addon files receive (addonName, namespace) as varargs.
unused_args = false
self = false

exclude_files = {
    "Libs/",
    ".luacheckrc",
}

globals = {
    -- This addon's saved variables are written as globals by the client.
    "WoWifyDB",
    "WoWifyThemes",
    "WoWifyFullPlayerDB",
    "WoWifyFullPlayerFrame",
    "WoWify",
    "SlashCmdList",
    "SLASH_WOWIFY1",

    -- UI/WidgetsHarness.lua: throwaway, never-TOC-registered demo frame
    -- (see that file's own header) -- still linted since it lives under
    -- addon/, so its slash command needs the same declaration as /wowify.
    "SLASH_WOWIFYWIDGETS1",

    -- UI/PanesHarness.lua: same precedent, a throwaway,
    -- never-TOC-registered harness (see that file's own header).
    "SLASH_WOWIFYPANES1",

    -- WoWify_FullPlayer/Core.lua: the shipped /wowifyfull command (the timing
    -- readout); its demo harness in UI/Harness.lua extends the same handler.
    "SLASH_WOWIFYFULL1",

    -- SavedVariables and slash command of a throwaway spike addon that was
    -- never shipped in addon/WoWify.
    "WoWifySpikeDB",
    "SLASH_WSPIKE1",

    -- Slash commands and the payload global of the other throwaway spikes
    -- (the probe and load-on-demand experiments). Same precedent
    -- as SLASH_WSPIKE1 above.
    "WoWifyLoDPayload",
    "SLASH_WOWIFYPROBE1",
    "SLASH_WOWIFYLOD1",

    -- Minimap.lua's header comment already explains why these three MUST be real globals rather than
    -- ns.Foo paths -- AddonCompartment.lua looks them up as
    -- `_G[addonCompartmentFunc]` by the exact name the TOC's own
    -- `## AddonCompartmentFunc*` directives name. This addon only ever
    -- DEFINES them (never reads one back), so they belong in `globals`
    -- (write-visible), not `read_globals`.
    "WoWify_OnAddonCompartmentClick",
    "WoWify_OnAddonCompartmentOnEnter",
    "WoWify_OnAddonCompartmentOnLeave",

    -- UI/Player.lua Player.Init: the Key Bindings window reads these by name.
    "BINDING_HEADER_WOWIFY", "BINDING_NAME_WOWIFY_VOLUME_UP", "BINDING_NAME_WOWIFY_VOLUME_DOWN",
    "BINDING_NAME_WOWIFY_FULLPLAYER_TOGGLE",
}

read_globals = {
    -- Core
    "CreateFrame", "GetBuildInfo", "GetLocale", "GetRealmName", "UnitName", "UnitClass", "UnitGUID",
    "UnitExists", "UnitIsUnit", "UnitHealth", "UnitHealthMax", "UnitLevel",
    "IsInGroup", "IsInRaid", "IsInInstance", "GetNumGroupMembers",
    "InCombatLockdown", "hooksecurefunc", "issecurevariable",
    "GetTime", "print", "wipe", "strsplit", "strjoin", "tContains", "tInvert",
    "format", "gsub", "strtrim", "tostringall", "securecall",
    "WOW_PROJECT_ID", "WOW_PROJECT_MAINLINE", "WOW_PROJECT_CLASSIC", "WOW_PROJECT_CAMELOT",
    "LE_EXPANSION_LEVEL_CURRENT", "LibStub",
    "SendChatMessage", "SendAddonMessage", "RegisterAddonMessagePrefix",
    -- Link/TogetherWire.lua: names, groups and the party category constant.
    "GetNormalizedRealmName", "IsInGuild", "LE_PARTY_CATEGORY_INSTANCE",
    "UIParent", "GameTooltip", "GameFontNormal", "GameFontHighlight",
    "C_Timer", "C_AddOns", "C_Item", "C_Container", "C_Spell", "C_UnitAuras",
    "C_ChatInfo", "C_Map", "C_QuestLog", "C_CVar", "C_Seasons", "C_EventUtils",
    "C_PlayerInfo", "C_TooltipInfo", "C_Social", "C_FriendList", "C_PartyInfo",
    "Enum", "Settings", "Mixin", "CreateFromMixins", "CreateFramePool",
    "BackdropTemplateMixin", "NineSliceUtil", "GetCursorPosition",

    -- UI/QuickMenu.lua, Minimap.lua, Settings.lua: the Menu system
    -- (verified by direct source read, see Settings.lua's and
    -- UI/QuickMenu.lua's own header comments), the Minimap frame and the
    -- import/export EditBox's font object. "WoWifyEventFrame" is this
    -- addon's own named event frame (Core.lua's `CreateFrame("Frame",
    -- addonName .. "EventFrame")`) -- nothing in Lua source ever assigns
    -- to that bare global (CreateFrame's naming side effect creates it),
    -- so it is read-only from luacheck's point of view, same reasoning
    -- as every other Blizzard-provided global in this list.
    "MenuUtil", "EventRegistry", "issecretvalue", "ChatFrameUtil", "ChatFrame_AddMessageEventFilter",
    "SetItemRef", "UISpecialFrames", "Minimap", "ChatFontNormal", "WoWifyEventFrame",

    -- UI/Panes/List.lua: the ScrollBox/ScrollUtil list system. The two
    -- template names it passes as CreateFrame's 4th argument
    -- ("WowScrollBoxList", "MinimalScrollBar") are strings, not globals,
    -- and need no declaration here.
    "CreateScrollBoxListLinearView", "ScrollUtil", "CreateDataProvider",
    -- NOTE: "SlashCmdList" is deliberately NOT listed here even though it is
    -- a read-only-ish Blizzard global in spirit: it is already declared
    -- read-write in `globals` above (every addon mutates it via
    -- SlashCmdList["X"] = handler), and declaring it in both lists made
    -- luacheck's read/write resolution for it depend on Lua's internal
    -- table rehashing (observed: adding unrelated entries elsewhere in
    -- `globals` flipped SlashCmdList from writable to read-only). One
    -- declaration, in `globals`, is both correct and stable.

    -- Throwaway spike addon only: bit library (Strip.lua's CRC-8) and the
    -- physical-pixel screen size query (Strip.lua's layout math).
    "bit", "GetPhysicalScreenSize",

    -- Settings.lua and UI/Player.lua: the Settings window's own frame global.
    -- The player is raised to DIALOG strata while this is open, because the
    -- options panel (MEDIUM, centred) otherwise occludes the player (MEDIUM,
    -- centred) and the player looks like it has vanished when the scale
    -- slider is used. Every reference is guarded with `if SettingsPanel then`;
    -- the addon only ever reads it.
    "SettingsPanel",

    -- Real WoW API globals used only by the throwaway spikes: the sound and
    -- texture presence oracles that were tried and rejected before the font
    -- oracle (the probe spike), the millisecond profiler the probe timings
    -- were measured with, and the clocks the generation-numbering research
    -- used. None is referenced from addon/WoWify.
    "PlaySoundFile", "StopSound", "PlaySound", "C_Sound",
    "GetCVar", "debugprofilestop", "GetServerTime", "time",

    -- Classic-line globals that do not exist on mainline. Listed so the compat
    -- shims in Compat.lua lint cleanly on every flavor.
    "GetItemInfo", "GetItemCount", "GetContainerNumSlots", "GetContainerItemInfo",
    "GetSpellInfo", "GetAddOnMetadata", "UnitAura",

    -- UI/Themes.lua: Minimal preset's class-colour accent lookup
    -- (ResolveClassAccent's own comment -- a real Blizzard global this
    -- headless harness does not stub, read inside a pcall so an
    -- unpopulated table at load time falls back safely rather than
    -- erroring).
    "RAID_CLASS_COLORS",

    -- The headless harness's own globals (CI lints tests/ as well as
    -- addon/, see .github/workflows/ci.yml). tests/run.lua defines `test`
    -- (every spec is a list of test(name, fn) calls) and
    -- WOWIFY_REPO_ROOT (the absolute repo root, so a spec can loadfile an
    -- addon source whatever the working directory is); tests/wowstub.lua
    -- defines WowStub (the fake clock and the font-file registry). `arg`
    -- is Lua's own script argument vector, read by tests/run.lua only --
    -- declared here rather than assumed, since it is a script-only global.
    -- All four are only ever READ by name (they are defined as fields of
    -- _G), which is why they belong in this list and not in `globals`.
    "test", "WOWIFY_REPO_ROOT", "WowStub", "arg",
}

-- The harness DEFINES the slice of the client API that the addon reads, so
-- inside tests/ these six are written as well as read (tests/wowstub.lua
-- installs them; session_spec.lua swaps print to capture the nonce line).
-- Scoped to tests/ so that addon/ keeps treating every one of them as
-- read-only, which is what it should be: an addon that assigns to
-- CreateFrame has a bug.
-- Both spellings of the same path set, because luacheck is not installed in
-- the environment this was written in: the directory-prefix form is what
-- luacheck's own config uses, the explicit glob is what CI's `luacheck
-- addon tests` expands to, and neither could be verified here. Declaring one
-- table under both keys cannot conflict -- they carry identical options.
local harness = {
    globals = { "C_Timer", "CreateFrame", "GetTime", "GetLocale", "issecretvalue", "print" },
}
files["tests"] = harness
files["tests/*.lua"] = harness
