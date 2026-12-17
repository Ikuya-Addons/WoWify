-- tests/settings_spec.lua -- spec for addon/WoWify/Settings.lua, run by
-- tests/run.lua under tools/test.ps1. Pins down the one
-- headlessly-testable contract: the pure mapping between UI/Themes.lua's
-- 31-token schema and the Blizzard Settings control list Settings.lua
-- builds from it (ns.Settings.BuildThemeControlSpecs()). Everything else
-- in Settings.lua (Register/Open, every Settings.* call, the colour-swatch
-- hex encode/decode, MenuUtil, the addon compartment) touches real WoW
-- globals and is checked in the UIForever simulator instead, same split
-- every other UI spec in this suite already uses.
--
-- Black box with respect to Settings.lua, same precedent tests/themes_spec.lua
-- and tests/player_spec.lua already established: every token name/kind/value
-- set below is retyped from UI/Themes.lua's SCHEMA
-- (which exposes no schema getter, so
-- Settings.lua necessarily carries its own retyped copy too; see that
-- file's own comment on why). Retyping here independently means a typo'd
-- token name in the implementation shows up as a failing test rather than
-- two files quietly agreeing with each other.

local function FreshSettings()
    local ns = {}
    local chunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Settings.lua"))
    chunk("WoWify", ns)
    return ns.Settings
end

-- Loads a brand-new copy of UI/Themes.lua into the SAME fresh ns table a
-- brand-new copy of Settings.lua then loads into -- same
-- FreshThemes/FreshPlayer-style pattern tests/player_spec.lua already
-- uses for a file that needs a real dependency loaded alongside it.
-- Settings.DetectPresetName itself is pure (takes current/presets as
-- plain arguments, below), but the regression test below wants
-- to exercise it against a REAL ns.Themes.Serialize()/Apply()/
-- Deserialize() round trip, not a synthetic stand-in, since that round
-- trip is exactly where the bug this test pins was found.
local function FreshSettingsWithThemes()
    local ns = {}

    local themesChunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Themes.lua"))
    themesChunk("WoWify", ns)

    local settingsChunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Settings.lua"))
    settingsChunk("WoWify", ns)

    return ns.Settings, ns.Themes
end

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

-- Every "color"-kind token in UI/Themes.lua's SCHEMA -- retyped from that
-- file's own token list (15 entries: every token whose kind is "color").
local COLOR_TOKENS = {
    "panelBorder", "headerBorder", "textTitle", "textBody", "textMuted", "textAccent",
    "buttonIcon", "buttonIconDim", "buttonIconOn", "buttonBorder", "barBg", "barBorder",
    "artBorder", "rowHover", "rowDivider", "baseBg", "surfaceRaised",
}

-- Every "gradient"-kind token (4 entries) -- each is two colours (a top
-- stop and a bottom stop, UI/Themes.lua's own Gradient() convention), so
-- the control list must carry one colour-swatch spec per half.
local GRADIENT_TOKENS = { "panelBg", "headerBg", "buttonBg", "barFill" }

-- Every "enum"-kind token (4 entries), with its exact value set retyped
-- from UI/Themes.lua's own ENUM_PANEL_STYLE/ENUM_HEADER_STYLE/
-- ENUM_BUTTON_STYLE/ENUM_DIVIDER_STYLE tables.
local ENUM_TOKENS = {
    panelStyle = { "nineslice-dialog", "nineslice-tooltip", "backdrop", "flat" },
    headerStyle = { "plate", "bar", "none" },
    buttonStyle = { "native", "flat" },
    dividerStyle = { "line", "none" },
}

-- Every "size"-kind token (6 entries) -- a plain pixel inset/gap/font
-- size, mapped to a slider.
local SIZE_TOKENS = {
    "panelInset", "fontSizeTitle", "fontSizeBody", "fontSizeSmall", "spacing", "padding",
}

-- The 2 "string"-kind tokens (fontFace, barTexture): resource identifier
-- paths (a font file, a statusbar texture file), not safely editable
-- through any control type the panel offers
-- (checkbox/slider/dropdown/colour swatch) -- Settings.lua's own design
-- decision is to explicitly exclude them from the per-token control list
-- rather than invent an edit-box control that was never verified.
-- They stay reachable through the theme import/export string instead.
local EXCLUDED_TOKENS = { "fontFace", "barTexture" }

-- 17 + 4 + 4 + 6 + 2 = 33, matching the 33-token schema and
-- tests/themes_spec.lua's own TOKENS table size -- a cheap cross-check
-- that this file's retyped breakdown didn't drop or double-count a token.
local function AllSchemaTokenCount()
    return #COLOR_TOKENS + #GRADIENT_TOKENS + 4 --[[ENUM_TOKENS]] + #SIZE_TOKENS + #EXCLUDED_TOKENS
end

local function CountMatching(specs, predicate)
    local n = 0
    for _, spec in ipairs(specs) do
        if predicate(spec) then
            n = n + 1
        end
    end
    return n
end

test("sanity check: this spec's retyped token breakdown covers all 33 schema tokens", function()
    assertEqual(AllSchemaTokenCount(), 33, "retyped token counts should sum to the 33-token schema")
end)

test("every colour token in the schema gets exactly one swatch spec", function()
    local Settings = FreshSettings()
    local specs = Settings.BuildThemeControlSpecs()

    for _, token in ipairs(COLOR_TOKENS) do
        local count = CountMatching(specs, function(spec)
            return spec.token == token and spec.controlType == "colorSwatch" and spec.part == nil
        end)
        assertEqual(count, 1, ("colour token %s should get exactly one swatch spec"):format(token))
    end
end)

test("every non-colour token maps to a control type or is explicitly excluded", function()
    local Settings = FreshSettings()
    local specs = Settings.BuildThemeControlSpecs()

    -- Gradient tokens: two colour-swatch specs each, one per stop, never
    -- bare (every gradient spec carries a part of "from" or "to").
    for _, token in ipairs(GRADIENT_TOKENS) do
        local fromCount = CountMatching(specs, function(spec)
            return spec.token == token and spec.controlType == "colorSwatch" and spec.part == "from"
        end)
        local toCount = CountMatching(specs, function(spec)
            return spec.token == token and spec.controlType == "colorSwatch" and spec.part == "to"
        end)
        assertEqual(fromCount, 1, ("gradient token %s should get exactly one 'from' swatch spec"):format(token))
        assertEqual(toCount, 1, ("gradient token %s should get exactly one 'to' swatch spec"):format(token))
    end

    -- Enum tokens: exactly one dropdown spec each, carrying the token's
    -- exact value set.
    for token, values in pairs(ENUM_TOKENS) do
        local matches = {}
        for _, spec in ipairs(specs) do
            if spec.token == token and spec.controlType == "dropdown" then
                table.insert(matches, spec)
            end
        end
        assertEqual(#matches, 1, ("enum token %s should get exactly one dropdown spec"):format(token))

        local spec = matches[1]
        assert(type(spec.values) == "table", ("dropdown spec for %s should carry its value set"):format(token))
        assertEqual(#spec.values, #values, ("dropdown spec for %s should carry every enum value"):format(token))
        for i, value in ipairs(values) do
            assertEqual(spec.values[i], value, ("dropdown spec for %s, value #%d"):format(token, i))
        end
    end

    -- Size tokens: exactly one slider spec each.
    for _, token in ipairs(SIZE_TOKENS) do
        local count = CountMatching(specs, function(spec)
            return spec.token == token and spec.controlType == "slider"
        end)
        assertEqual(count, 1, ("size token %s should get exactly one slider spec"):format(token))
    end

    -- Excluded tokens: explicitly absent from the control list altogether
    -- (never silently dropped -- this spec names them and asserts it).
    for _, token in ipairs(EXCLUDED_TOKENS) do
        local count = CountMatching(specs, function(spec)
            return spec.token == token
        end)
        assertEqual(count, 0, ("excluded token %s should never appear in the control list"):format(token))
    end
end)

test("the control list is stable in order across calls", function()
    local Settings = FreshSettings()
    local first = Settings.BuildThemeControlSpecs()
    local second = Settings.BuildThemeControlSpecs()

    assertEqual(#first, #second, "both calls should produce the same number of specs")

    for i = 1, #first do
        local a, b = first[i], second[i]
        assertEqual(a.token, b.token, ("spec #%d token should match across calls"):format(i))
        assertEqual(a.part, b.part, ("spec #%d part should match across calls"):format(i))
        assertEqual(a.controlType, b.controlType, ("spec #%d controlType should match across calls"):format(i))
    end
end)

-- Regression: the preset dropdown's
-- displayed selection must be DERIVED from the live token values
-- (ns.Settings.DetectPresetName), never cached separately -- a cached
-- name went stale across exactly this round trip: pick a non-default
-- preset, persist it, relog (RestoreSavedTheme restores through
-- ns.Themes.Deserialize alone, with no reason to know about a
-- Settings-panel-only cache).

test("DetectPresetName survives a save/restore round trip through Deserialize", function()
    local Settings, Themes = FreshSettingsWithThemes()

    Themes.Apply("parchment")
    local saved = Themes.Serialize()

    -- Simulate a fresh login: UI/Themes.lua always boots at its own
    -- default (Azeroth) before anything restores a saved string, exactly
    -- as a real client does before Settings.lua's RestoreSavedTheme runs.
    Themes.Apply("azeroth")

    local ok = Themes.Deserialize(saved)
    assertEqual(ok, true, "test setup: the saved string should deserialize cleanly")

    local detected = Settings.DetectPresetName(Themes.Current(), Themes.presets)
    assertEqual(detected, "parchment",
        "the dropdown's reported selection should match the preset restored through Deserialize, " ..
        "not whatever was active before the restore")
end)

test("DetectPresetName matches immediately after a plain Apply, with no restore involved", function()
    local Settings, Themes = FreshSettingsWithThemes()

    Themes.Apply("minimal")

    assertEqual(Settings.DetectPresetName(Themes.Current(), Themes.presets), "minimal",
        "picking a preset directly should be detected too, not just a restored one")
end)

test("DetectPresetName returns nil (no false claim) after a one-off token edit", function()
    local Settings, Themes = FreshSettingsWithThemes()

    Themes.Apply("azeroth")
    Themes.Set("spacing", Themes.Current().spacing + 1)

    assertEqual(Settings.DetectPresetName(Themes.Current(), Themes.presets), nil,
        "a current theme that no longer exactly matches any preset must not claim one -- " ..
        "the same mechanism that fixes the relog bug must not invent a different false claim")
end)

-- Search as I type: on unless the saved variables hold an explicit false.
-- Loads the real Link/Search.lua beside Settings.lua in one fresh ns.
local function FreshSettingsWithSearch()
    local ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "State.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Search.lua"))("WoWify", ns)
    assert(loadfile(base .. "Settings.lua"))("WoWify", ns)
    return ns
end

test("the value stored for search as I type is nil for on and false for off", function()
    local ns = FreshSettingsWithSearch()
    assertEqual(ns.Settings.SearchAsYouTypeValue(true), nil, "on removes the key")
    assertEqual(ns.Settings.SearchAsYouTypeValue(false), false, "off is an explicit false")
    local db = {}
    db.searchAsYouType = ns.Settings.SearchAsYouTypeValue(false)
    assertEqual(ns.Link.Search.AsYouTypeOn(db), false, "off reads back off")
    assertEqual(rawget(db, "searchAsYouType"), false, "false is stored, not nil")
    db.searchAsYouType = ns.Settings.SearchAsYouTypeValue(true)
    assertEqual(ns.Link.Search.AsYouTypeOn(db), true, "on reads back on")
end)

test("the settings panel checkbox for search as I type defaults on and reads and writes the saved variables", function()
    local ns = FreshSettingsWithSearch()
    ns.L = setmetatable({}, { __index = function(_, k) return k end })
    ns.Player = {}
    local registered = {}
    local noop = function() end
    local stub = {
        VarType = { Boolean = "boolean", String = "string", Number = "number" },
        RegisterProxySetting = function(_, name, _, _, default, getter, setter)
            registered[name] = { default = default, get = getter, set = setter }
            return name
        end,
        CreateCheckbox = noop, CreateDropdown = noop, CreateSlider = noop,
        CreateSliderOptions = function() return {} end,
        CreateControlTextContainer = function() return { Add = noop, GetData = noop } end,
    }
    local saved = rawget(_G, "Settings")
    rawset(_G, "Settings", stub)
    local ok, err = pcall(ns.Settings._internal.RegisterGeneralSection, {})
    rawset(_G, "Settings", saved)
    assert(ok, err)
    local entry = registered.WOWIFY_SEARCH_AS_YOU_TYPE
    assert(entry, "the checkbox is registered")
    assertEqual(entry.default, true, "default")
    ns.db = {}
    assertEqual(entry.get(), true, "no key reads on")
    ns.db.searchAsYouType = false
    assertEqual(entry.get(), false, "false reads off")
    entry.set(true)
    assertEqual(rawget(ns.db, "searchAsYouType"), nil, "ticking removes the key")
    assertEqual(entry.get(), true, "ticked reads on")
    entry.set(false)
    assertEqual(rawget(ns.db, "searchAsYouType"), false, "unticking stores false")
    assertEqual(entry.get(), false, "unticked reads off")
end)

-- ============================================================================
-- The 31-token schema is retyped three
-- times, so a test must check that they agree. UI/Themes.lua's SCHEMA is the real
-- source of truth; this file's own TOKEN_KINDS (above) retypes it by
-- hand; this spec's own COLOR_TOKENS/GRADIENT_TOKENS/ENUM_TOKENS/
-- SIZE_TOKENS/EXCLUDED_TOKENS retype it a THIRD time -- and until now the
-- only cross-check was AllSchemaTokenCount's own arithmetic against
-- itself, which proves nothing about whether TOKEN_KINDS still matches
-- the real schema. Add a 30th token to UI/Themes.lua's SCHEMA and every
-- test above still passes with a green suite while the settings panel
-- silently never grows a control for it. This test compares the actual
-- implementation artifact (Settings_._internal.TOKEN_KINDS) against the
-- actual schema's own real key set (Themes.presets.azeroth, which -- per
-- tests/themes_spec.lua's own "every preset defines every token in the
-- schema" test -- always carries every SCHEMA token as a literal key),
-- both directions, so a drift in EITHER direction fails loudly.
-- ============================================================================

test("Settings.lua's retyped TOKEN_KINDS key set matches UI/Themes.lua's real schema "
    .. "key set, both directions", function()
    local Settings, Themes = FreshSettingsWithThemes()
    local tokenKinds = Settings._internal.TOKEN_KINDS
    local azeroth = Themes.presets.azeroth

    for token in pairs(tokenKinds) do
        assert(azeroth[token] ~= nil,
            ("TOKEN_KINDS has %q but UI/Themes.lua's schema (azeroth preset) does not"):format(token))
    end
    for token in pairs(azeroth) do
        assert(tokenKinds[token] ~= nil,
            ("UI/Themes.lua's schema (azeroth preset) has %q but TOKEN_KINDS does not"):format(token))
    end
end)

-- ============================================================================
-- panelInset/spacing/padding's slider minima
-- used to be 0, which UI/Themes.lua's ValidateSize (strictly > 0) silently
-- rejects -- dragging to 0 did nothing, persisted nothing, and the slider
-- snapped back on the next refresh. Pins the fix (minima raised to 1)
-- generically across every size token, so this also catches a FUTURE size
-- token added with a 0 minimum, not just these three by name.
-- ============================================================================

test("every size-token slider's minimum stays inside ValidateSize's own floor (never 0)", function()
    local Settings = FreshSettings()
    local ranges = Settings._internal.SIZE_SLIDER_RANGES

    for _, token in ipairs(SIZE_TOKENS) do
        local range = ranges[token]
        assert(range ~= nil, ("size token %s should have a slider range"):format(token))
        assert(range[1] >= 1,
            ("%s's slider minimum (%s) must be >= 1 -- UI/Themes.lua's ValidateSize rejects 0"):format(
                token, tostring(range[1])))
    end
end)
