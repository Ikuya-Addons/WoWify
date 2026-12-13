-- UI/QuickMenu.lua -- the player's right-click menu: layout, theme, lock,
-- hide and "open settings". UI/Player.lua (Task 5, this plan) calls
-- `ns.QuickMenu and ns.QuickMenu.Toggle(frame)` from its own right-click
-- handler -- a guarded call, so load order between that file and this one
-- never matters (that file's own task brief). This file's only documented
-- entry point is ns.QuickMenu.Toggle(anchorFrame); everything else here is
-- private.
--
-- Built on MenuUtil/the Menu system (Blizzard_Menu), NOT the legacy
-- UIDropDownMenu/EasyMenu API -- Blizzard_Menu.toc carries `## LoadFirst: 1`
-- and `## AllowLoad: Both` (no Camelot exclusion), so MenuUtil is a global
-- by the time any addon's own files run. The facts sheet (docs/research/
-- 2026-11-22-forever-ui-api.md) does not cover this API at all -- it is
-- verified here instead, by direct source read at the SAME "everything
-- else" Forever pin the facts sheet itself uses, commit
-- eac30af597e5aaa43a60f6675ef5fdcea100375f (version 1.60.1.70790):
--   Interface/AddOns/Blizzard_Menu/MenuUtil.lua:151
--     function MenuUtil.CreateContextMenu(ownerRegion, generator, ...)
--       -- "Creates a context menu at the cursor." generator(ownerRegion,
--       -- rootDescription) populates it.
--   Interface/AddOns/Blizzard_Menu/Menu.lua:427
--     function BaseMenuDescriptionMixin:Insert(description, index)
--   Interface/AddOns/Blizzard_Menu/MenuUtil.lua:209/216/224
--     MenuUtil.CreateButton(text, callback, data) /
--     CreateCheckbox(text, isSelected, setSelected, data) /
--     CreateRadio(text, isSelected, setSelected, data) -- each wraps
--     MenuTemplates.CreateX + ConfigureTextButton and returns an
--     elementDescription ready to :Insert() into rootDescription.
--   Interface/AddOns/Blizzard_Menu/Menu.lua:699 (IsSelected) / :892
--     (SecureCallResponder) -- isSelected/setSelected are each called
--     with one positional `data` argument (nil here, since this file
--     passes none); every closure below ignores it, which is always
--     safe in Lua regardless of how many extra arguments a call passes.
-- Guarded the same way Settings.lua guards the Settings API: if MenuUtil
-- or CreateContextMenu is absent, Toggle degrades to a one-line message
-- naming /wowify rather than guessing an older dropdown API (CLAUDE.md /
-- the plan's Global Constraints).
--
-- Theme choice here is a plain action (MenuUtil.CreateButton), not a
-- radio: ns.Themes exposes no "active preset name" getter (Current() is
-- resolved tokens, not a name -- Settings.lua's own header comment covers
-- this the same way), and this file may not add one to UI/Themes.lua
-- (closed, Task 2). Layout and lock DO have public getters
-- (ns.Player.GetLayout/IsLocked, Task 4), so those are radios/a checkbox
-- that reflect the real current state.

local _, ns = ...

local QuickMenu = {}
ns.QuickMenu = QuickMenu

local LAYOUT_NAMES = { "compact", "standard", "expanded" }
local LAYOUT_LABEL_KEYS = {
    compact = "WOWIFY_QUICKMENU_LAYOUT_COMPACT",
    standard = "WOWIFY_QUICKMENU_LAYOUT_STANDARD",
    expanded = "WOWIFY_QUICKMENU_LAYOUT_EXPANDED",
}

local PRESET_NAMES = { "azeroth", "parchment", "minimal" }
local PRESET_LABEL_KEYS = {
    azeroth = "WOWIFY_QUICKMENU_THEME_AZEROTH",
    parchment = "WOWIFY_QUICKMENU_THEME_PARCHMENT",
    minimal = "WOWIFY_QUICKMENU_THEME_MINIMAL",
}

-- Builds the menu's contents. `rootDescription:Insert(...)` is the one
-- call every item below goes through -- see header comment for why that
-- specific shape (not e.g. the CreateButtonContextMenu sugar, which only
-- supports one item-shape at a time and can't mix radios with a
-- checkbox and plain buttons in one menu).
local function Generator(_owner, rootDescription)
    for _, name in ipairs(LAYOUT_NAMES) do
        local label = ns.L[LAYOUT_LABEL_KEYS[name]]
        rootDescription:Insert(MenuUtil.CreateRadio(
            label,
            function() return ns.Player.GetLayout() == name end,
            function() ns.Player.SetLayout(name) end))
    end

    for _, name in ipairs(PRESET_NAMES) do
        local label = ns.L[PRESET_LABEL_KEYS[name]]
        rootDescription:Insert(MenuUtil.CreateButton(label, function()
            -- C2 fix (whole-branch review): this used to call ns.Themes.Apply
            -- alone, with no persistence -- the quick menu is the PRIMARY
            -- theme switcher (docs/testing/2026-11-22-final-pass.md step 3),
            -- so a theme picked here rendered correctly all session and then
            -- silently reverted on the next /reload, since only
            -- Settings.lua's own controls ever called PersistTheme. Settings.lua
            -- now exposes that one function (see its own comment on why
            -- persistence stays there rather than moving into UI/Themes.lua)
            -- for exactly this call.
            if ns.Themes.Apply(name) and ns.Settings then
                ns.Settings.PersistTheme()
            end
        end))
    end

    rootDescription:Insert(MenuUtil.CreateCheckbox(
        ns.L.WOWIFY_QUICKMENU_LOCK,
        function() return ns.Player.IsLocked() end,
        function() ns.Player.Lock(not ns.Player.IsLocked()) end))

    rootDescription:Insert(MenuUtil.CreateButton(ns.L.WOWIFY_QUICKMENU_HIDE, function()
        ns.Player.Hide()
    end))

    if ns.Settings then
        rootDescription:Insert(MenuUtil.CreateButton(ns.L.WOWIFY_QUICKMENU_OPEN_SETTINGS, function()
            ns.Settings.Open()
        end))
    end
end

-- Not part of the documented ns.QuickMenu interface -- exposed solely so
-- tests/quickmenu_spec.lua can drive Generator directly (a fake
-- rootDescription + a fake, test-installed global MenuUtil) to pin the C2
-- fix (apply-via-quick-menu now persists) without a real client's Menu
-- system. Same test-only-exposure precedent as UI/Themes.lua's own
-- Themes._internal and UI/Player.lua's Player._debug.
QuickMenu._internal = {
    Generator = Generator,
}

-- ns.QuickMenu.Toggle(anchorFrame) -- opens the quick menu at the cursor,
-- owned by `anchorFrame` (so hiding that frame closes the menu too, per
-- MenuUtil.CreateContextMenu's own documented behaviour). Named Toggle to
-- match every other player-chrome entry point's naming (ns.Player.Toggle,
-- the brief's own interface line) -- the underlying Menu system already
-- closes an open menu on any click outside it or on Escape, so a second
-- invocation while one is open does not need special-casing here.
function QuickMenu.Toggle(anchorFrame)
    if not (MenuUtil and MenuUtil.CreateContextMenu) then
        print(ns.L.WOWIFY_QUICKMENU_UNAVAILABLE)
        return
    end

    MenuUtil.CreateContextMenu(anchorFrame, Generator)
end
