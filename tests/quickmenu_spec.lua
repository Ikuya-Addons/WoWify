-- tests/quickmenu_spec.lua -- spec for addon/WoWify/UI/QuickMenu.lua, run
-- by tests/run.lua under tools/test.ps1.
--
-- Pins the C2 fix from the whole-branch review: "a theme chosen from the
-- quick menu is silently discarded on /reload." UI/QuickMenu.lua's
-- Generator builds the menu through MenuUtil.CreateButton/CreateRadio/
-- CreateCheckbox -- real WoW globals this harness does not stub -- but
-- Generator itself is a plain Lua function that only NEEDS those three to
-- exist as callables; it never needs the real Blizzard_Menu system to run.
-- So this file installs a small fake MenuUtil (captures each item's
-- label/callback, like a real elementDescription would, without any of
-- the real Menu machinery) for the duration of each test, drives
-- QuickMenu._internal.Generator directly, and exercises the actual
-- preset-button callback end to end: apply, persist, and -- simulating a
-- /reload with a brand-new UI/Themes.lua instance -- restore.
--
-- Real UI/Themes.lua and Settings.lua are loaded alongside QuickMenu.lua
-- into the same fresh `ns` (same FreshThemesAndWidgets-style pattern
-- tests/widgets_spec.lua already established for a file that needs a real
-- dependency loaded with it): both load cleanly standalone under the
-- headless harness (their own module bodies touch no WoW API, only
-- function definitions -- see their own specs' header comments), so the
-- persistence half of this fix (ns.Settings.PersistTheme, a real function)
-- is exercised for real, not faked. ns.Player is the one fake here --
-- building the real player frame tree needs a client (UI/Player.lua's own
-- header comment).

local function FakeRootDescription()
    local root = { items = {} }
    function root:Insert(desc)
        table.insert(self.items, desc)
        return desc
    end
    return root
end

-- Installs a minimal fake global MenuUtil for the duration of one test and
-- returns a function that restores whatever was there before (nil, under
-- this harness, every time -- but symmetrical regardless). Each Create*
-- just records enough to find and invoke the right item later; the real
-- MenuUtil's elementDescription objects carry far more, none of which
-- Generator (or this spec) ever reads.
local function InstallFakeMenuUtil()
    local previous = _G.MenuUtil
    _G.MenuUtil = {
        CreateButton = function(text, callback)
            return { kind = "button", text = text, callback = callback }
        end,
        CreateRadio = function(text, isSelected, setSelected)
            return { kind = "radio", text = text, isSelected = isSelected, setSelected = setSelected }
        end,
        CreateCheckbox = function(text, isSelected, setSelected)
            return { kind = "checkbox", text = text, isSelected = isSelected, setSelected = setSelected }
        end,
    }
    return function()
        _G.MenuUtil = previous
    end
end

-- Loads real Locales/enUS.lua + UI/Themes.lua + Settings.lua + UI/QuickMenu.lua
-- into one fresh `ns`, with a fake ns.Player (layout/lock state kept in
-- plain upvalues -- this spec never asserts on it, Generator just needs
-- the methods to exist) and ns.themes standing in for the WoWifyThemes
-- SavedVariable exactly like Core.lua's own ADDON_LOADED handler assigns
-- it (`ns.themes = WoWifyThemes`).
local function FreshQuickMenu()
    local ns = {}

    local localeChunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Locales/enUS.lua"))
    localeChunk("WoWify", ns)

    local themesChunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Themes.lua"))
    themesChunk("WoWify", ns)

    local settingsChunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Settings.lua"))
    settingsChunk("WoWify", ns)

    ns.themes = {}

    local layout, locked = "standard", false
    ns.Player = {
        GetLayout = function() return layout end,
        SetLayout = function(name) layout = name; return true end,
        IsLocked = function() return locked end,
        Lock = function(value) locked = value and true or false end,
        Hide = function() end,
    }

    local quickMenuChunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/QuickMenu.lua"))
    quickMenuChunk("WoWify", ns)

    return ns.QuickMenu, ns
end

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

-- Finds the one MenuUtil.CreateButton-shaped item in `root.items` whose
-- text matches `label` -- Generator inserts several buttons (one per
-- preset, Hide, Open Settings), so matching on label (not just "the first
-- button") is what actually isolates the preset button under test.
local function FindButton(root, label)
    for _, item in ipairs(root.items) do
        if item.kind == "button" and item.text == label then
            return item
        end
    end
    return nil
end

test("clicking a preset in the quick menu applies it immediately, same as before this fix", function()
    local QuickMenu, ns = FreshQuickMenu()
    local Restore = InstallFakeMenuUtil()

    ns.Themes.Apply("azeroth")

    local root = FakeRootDescription()
    QuickMenu._internal.Generator(nil, root)

    local parchmentButton = FindButton(root, ns.L.WOWIFY_QUICKMENU_THEME_PARCHMENT)
    assert(parchmentButton, "test setup: could not find the Parchment theme button in the generated menu")
    parchmentButton.callback()

    assertEqual(ns.Themes.Current().panelStyle, ns.Themes.presets.parchment.panelStyle,
        "clicking the Parchment button should apply it immediately")

    Restore()
end)

-- The actual C2 regression: apply-via-quick-menu used to call
-- ns.Themes.Apply(name) with no persistence at all -- PersistTheme lived
-- only in Settings.lua, called from the settings controls, the dropdown,
-- import and Reset, never from here. RestoreSavedTheme (what every real
-- /reload runs) then restored the last PERSISTED string, which the quick
-- menu's own click never wrote -- so a theme picked from the player's own
-- right-click menu, the PRIMARY theme switcher per
-- docs/testing/2026-11-22-final-pass.md step 3, silently reverted on the
-- next /reload.
test("applying a theme from the quick menu persists it, and survives a simulated /reload", function()
    local QuickMenu, ns = FreshQuickMenu()
    local Restore = InstallFakeMenuUtil()

    ns.Themes.Apply("azeroth")

    local root = FakeRootDescription()
    QuickMenu._internal.Generator(nil, root)

    local parchmentButton = FindButton(root, ns.L.WOWIFY_QUICKMENU_THEME_PARCHMENT)
    assert(parchmentButton, "test setup: could not find the Parchment theme button in the generated menu")
    parchmentButton.callback()

    assert(type(ns.themes.theme) == "string" and ns.themes.theme ~= "",
        "the quick menu's theme button must persist (write ns.themes.theme), not just apply, the chosen theme")

    -- Simulate a /reload: a BRAND NEW UI/Themes.lua instance (defaults to
    -- azeroth, exactly like a fresh client boot), restored the same way
    -- Settings.lua's own RestoreSavedTheme does -- Deserialize the
    -- persisted string.
    local freshNs = {}
    local freshThemesChunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Themes.lua"))
    freshThemesChunk("WoWify", freshNs)

    local ok = freshNs.Themes.Deserialize(ns.themes.theme)
    assertEqual(ok, true, "the persisted string should be a well-formed theme code")
    assertEqual(freshNs.Themes.Current().panelStyle, freshNs.Themes.presets.parchment.panelStyle,
        "restoring the persisted string after a simulated /reload should still be Parchment, " ..
        "not silently reverted to whatever was last persisted before this click")

    Restore()
end)
