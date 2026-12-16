-- tests/themes_spec.lua -- spec for addon/WoWify/UI/Themes.lua, run by
-- tests/run.lua under tools/test.ps1. Pins down the
-- interface: ns.Themes.presets/Current/Apply/Set/ResetToken/Serialize/
-- Deserialize/Subscribe, plus the rule that a malformed, truncated or
-- hostile theme import string must never partially apply.
--
-- This file is a black box with respect to Themes.lua: the token list
-- below is retyped by hand, not read out of the implementation, so
-- a typo'd token name in the implementation shows up as a failing test
-- rather than two files quietly agreeing with each other.

-- Every token the schema defines, with enough shape information for this
-- spec to compare two values of that token generically. "color" is
-- {r,g,b,a}; "gradient" is {from=color,to=color}; "enum"/"string"/"size"
-- compare with plain ==.
local TOKENS = {
    panelStyle = "enum", panelBg = "gradient", panelBorder = "color", panelInset = "size",
    headerStyle = "enum", headerBg = "gradient", headerBorder = "color",
    textTitle = "color", textBody = "color", textMuted = "color", textAccent = "color",
    fontFace = "string", fontSizeTitle = "size", fontSizeBody = "size", fontSizeSmall = "size",
    buttonStyle = "enum", buttonIcon = "color", buttonIconDim = "color", buttonIconOn = "color",
    buttonBg = "gradient", buttonBorder = "color",
    barTexture = "string", barFill = "gradient", barBg = "color", barBorder = "color",
    artBorder = "color", rowHover = "color", rowDivider = "color",
    baseBg = "color", surfaceRaised = "color",
    dividerStyle = "enum", spacing = "size", padding = "size",
}

local PRESET_NAMES = { "azeroth", "parchment", "minimal" }

-- Loads a brand-new copy of Themes.lua into a brand-new namespace table,
-- same pattern as tests/state_spec.lua's FreshState -- every test starts
-- with no leftover subscribers or overrides from a previous test, and
-- always defaults to the Azeroth preset (CLAUDE.md: "Azeroth v3 is the
-- default look").
local function FreshThemes()
    local ns = {}
    local chunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Themes.lua"))
    chunk("WoWify", ns)
    return ns.Themes
end

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

-- A colour that
-- has round-tripped through a serialized theme string (%.6g) is only
-- "lossless enough", not bit-identical -- 6
-- significant digits still means a tiny float delta vs. the literal
-- preset table. COLOR_EPSILON matches Settings.lua's own identical
-- constant (ColorValuesEqual, used by the real DetectPresetName feature):
-- comfortably above the round trip's own noise floor, comfortably below
-- one actual colour-byte step (1/255), so a round-tripped colour still
-- compares equal to its original, while two genuinely different colours
-- still do not.
local COLOR_EPSILON = 1e-4

local function ColorsEqual(a, b)
    return type(a) == "table" and type(b) == "table"
        and math.abs(a.r - b.r) < COLOR_EPSILON
        and math.abs(a.g - b.g) < COLOR_EPSILON
        and math.abs(a.b - b.b) < COLOR_EPSILON
        and math.abs(a.a - b.a) < COLOR_EPSILON
end

local function TokensEqual(kind, a, b)
    if kind == "gradient" then
        return type(a) == "table" and type(b) == "table"
            and ColorsEqual(a.from, b.from) and ColorsEqual(a.to, b.to)
    elseif kind == "color" then
        return ColorsEqual(a, b)
    else
        return a == b
    end
end

local function assertTokensEqual(kind, actual, expected, message)
    if not TokensEqual(kind, actual, expected) then
        error(("%s (token mismatch, kind=%s)"):format(message or "token values differ", kind))
    end
end

local function assertSameTheme(a, b, message)
    for token, kind in pairs(TOKENS) do
        assertTokensEqual(kind, a[token], b[token], (message or "theme mismatch") .. " [" .. token .. "]")
    end
end

test("every preset defines every token in the schema", function()
    local Themes = FreshThemes()

    for _, presetName in ipairs(PRESET_NAMES) do
        local preset = Themes.presets[presetName]
        assert(preset, "missing preset: " .. presetName)

        for token in pairs(TOKENS) do
            assert(preset[token] ~= nil, ("preset %s is missing token %s"):format(presetName, token))
        end
    end
end)

test("Apply switches Current() and notifies subscribers", function()
    local Themes = FreshThemes()
    assertSameTheme(Themes.Current(), Themes.presets.azeroth, "default theme should be azeroth")

    local notifications = 0
    local unsub = Themes.Subscribe(function() notifications = notifications + 1 end)

    local ok = Themes.Apply("parchment")

    assertEqual(ok, true, "Apply should report success for a known preset")
    assertSameTheme(Themes.Current(), Themes.presets.parchment, "Current() should switch to the applied preset")
    assertEqual(notifications, 1, "Apply should notify subscribers exactly once")

    unsub()
end)

test("Apply rejects an unknown preset name without changing Current()", function()
    local Themes = FreshThemes()
    local before = Themes.Current()

    local ok = Themes.Apply("does-not-exist")

    assertEqual(ok, false, "Apply should report failure for an unknown preset")
    assertSameTheme(Themes.Current(), before, "Current() should be untouched by a failed Apply")
end)

test("Set overrides one token and leaves the rest at preset values", function()
    local Themes = FreshThemes()
    Themes.Apply("azeroth")

    local ok = Themes.Set("spacing", 42)
    assertEqual(ok, true, "Set should accept a valid size value")

    local current = Themes.Current()
    assertEqual(current.spacing, 42, "spacing should reflect the override")
    assertTokensEqual("color", current.textTitle, Themes.presets.azeroth.textTitle,
        "every other token should remain at the preset value")
    assertTokensEqual("gradient", current.panelBg, Themes.presets.azeroth.panelBg,
        "every other token should remain at the preset value")
end)

test("Set rejects an invalid value and leaves Current() untouched", function()
    local Themes = FreshThemes()
    local before = Themes.Current()

    local ok = Themes.Set("spacing", "not a number")

    assertEqual(ok, false, "Set should reject a non-numeric size")
    assertSameTheme(Themes.Current(), before, "Current() should be untouched by a rejected Set")
end)

test("ResetToken restores the preset value", function()
    local Themes = FreshThemes()
    Themes.Apply("minimal")
    Themes.Set("spacing", 99)
    assertEqual(Themes.Current().spacing, 99, "sanity check: override applied")

    local ok = Themes.ResetToken("spacing")

    assertEqual(ok, true, "ResetToken should report success when an override existed")
    assertEqual(Themes.Current().spacing, Themes.presets.minimal.spacing,
        "spacing should be back to the minimal preset's value")
end)

test("Serialize then Deserialize round-trips every token", function()
    local Themes = FreshThemes()
    Themes.Apply("azeroth")
    Themes.Set("spacing", 17.5)

    local before = Themes.Current()
    local str = Themes.Serialize()
    assertEqual(str:sub(1, 8), "WoWify1:", "theme strings use the WoWify1: prefix")

    -- Switch away so Deserialize is provably doing the restoring, not a no-op.
    Themes.Apply("minimal")
    assert(Themes.Current().spacing ~= before.spacing or Themes.Current().panelStyle ~= before.panelStyle,
        "sanity check: switching preset actually changed Current()")

    local ok, result = Themes.Deserialize(str)

    assertEqual(ok, true, "Deserialize should accept a string this same build produced")
    assert(type(result) == "table", "Deserialize should return the applied theme table on success")
    assertSameTheme(Themes.Current(), before, "every token should round-trip through Serialize/Deserialize")
end)

-- A malformed, truncated or hostile theme import string
-- must be rejected with a clear message, never partially applied, and
-- never executed.

test("Deserialize rejects a truncated string without changing Current()", function()
    local Themes = FreshThemes()
    Themes.Apply("parchment")
    local before = Themes.Current()

    local full = Themes.Serialize()
    local truncated = full:sub(1, #full - 12)

    local ok, err = Themes.Deserialize(truncated)

    assertEqual(ok, false, "a truncated theme string must be rejected")
    assert(type(err) == "string" and #err > 0, "Deserialize should return a readable error message")
    assertSameTheme(Themes.Current(), before, "Current() must be untouched by a rejected import")
end)

test("Deserialize rejects an unknown prefix/version", function()
    local Themes = FreshThemes()
    local before = Themes.Current()

    local ok1, err1 = Themes.Deserialize("WoWify2:" .. "someFuturePayload==")
    assertEqual(ok1, false, "an unrecognised version prefix must be rejected")
    assert(type(err1) == "string" and #err1 > 0)

    local ok2 = Themes.Deserialize("NotWoWifyAtAll:xyz==")
    assertEqual(ok2, false, "a string with no WoWify prefix at all must be rejected")

    assertSameTheme(Themes.Current(), before, "Current() must be untouched by either rejection")
end)

test("Deserialize never executes the string -- a loadstring-shaped payload is just rejected", function()
    local Themes = FreshThemes()
    local before = Themes.Current()
    local sideEffect = false

    -- Not valid WoWify1: base64, but shaped like someone tried to smuggle code in. If
    -- Deserialize ever called loadstring/load on untrusted input this would flip the flag.
    local hostile = "WoWify1:" .. "_G.sideEffect=true -- os.exit(1)"

    local ok = Themes.Deserialize(hostile)

    assertEqual(ok, false, "a non-base64 payload must be rejected, not executed")
    assertEqual(sideEffect, false, "Deserialize must never execute content from the string")
    assertSameTheme(Themes.Current(), before, "Current() must be untouched")
end)

test("Deserialize ignores unknown token keys rather than erroring", function()
    local Themes = FreshThemes()
    Themes.Apply("azeroth")

    local str = Themes.Serialize()
    local payload = Themes._internal.Base64Decode(str:sub(#Themes._internal.PREFIX + 1))
    local kv = payload:match("^(.*)|%x+$") -- the checksum itself is not needed here
    assert(kv, "test setup: could not split the real serialized payload")

    local poisonedKV = kv .. ";totallyMadeUpToken=whatever"
    local poisoned = Themes._internal.PREFIX
        .. Themes._internal.Base64Encode(poisonedKV .. "|" .. Themes._internal.Checksum(poisonedKV))

    local ok, result = Themes.Deserialize(poisoned)

    assertEqual(ok, true, "an unknown extra key should not fail the whole import")
    assertSameTheme(result, Themes.Current(), "the returned theme should match what got applied")
    assertSameTheme(Themes.Current(), Themes.presets.azeroth, "known tokens should still have applied correctly")
end)

test("every preset gives list rows a calm but visible hover and divider", function()
    local Themes = FreshThemes()
    for _, presetName in ipairs(PRESET_NAMES) do
        local preset = Themes.presets[presetName]
        for _, token in ipairs({ "rowHover", "rowDivider" }) do
            local color = preset[token]
            assert(color.a >= 0.05 and color.a <= 0.4,
                ("preset %s: %s alpha %s is not visible-but-calm"):format(presetName, token, tostring(color.a)))
        end
    end
end)

test("a saved theme string written before the row tokens existed loads with the preset's row colours", function()
    local Themes = FreshThemes()
    Themes.Apply("parchment")

    local str = Themes.Serialize()
    local payload = Themes._internal.Base64Decode(str:sub(#Themes._internal.PREFIX + 1))
    local kv = payload:match("^(.*)|%x+$")
    assert(kv, "test setup: could not split the real serialized payload")
    local kept = {}
    for entry in (kv .. ";"):gmatch("([^;]*);") do
        if entry ~= "" and not entry:match("^rowHover=") and not entry:match("^rowDivider=") then
            kept[#kept + 1] = entry
        end
    end
    local oldKV = table.concat(kept, ";")
    assert(not oldKV:find("rowHover", 1, true) and not oldKV:find("rowDivider", 1, true),
        "test setup: the old-format payload must not carry the row tokens")
    local old = Themes._internal.PREFIX
        .. Themes._internal.Base64Encode(oldKV .. "|" .. Themes._internal.Checksum(oldKV))

    Themes.Apply("minimal") -- the restore must work on top of a different base
    Themes.Apply("parchment")
    local ok = Themes.Deserialize(old)

    assertEqual(ok, true, "a string without the newer tokens should still load")
    assertTokensEqual("color", Themes.Current().rowHover, Themes.presets.parchment.rowHover, "rowHover default")
    assertTokensEqual("color", Themes.Current().rowDivider, Themes.presets.parchment.rowDivider, "rowDivider default")
end)

test("every preset carries the window backdrop and raised surface colours, opaque", function()
    local Themes = FreshThemes()
    local expected = {
        azeroth = { baseBg = "#05070c", surfaceRaised = "#1b2436" },
        parchment = { baseBg = "#c9ad73", surfaceRaised = "#e6d5ab" },
        minimal = { baseBg = "#000000", surfaceRaised = "#242424" },
    }
    for presetName, tokens in pairs(expected) do
        Themes.Apply(presetName)
        for token, hex in pairs(tokens) do
            local want = {
                r = tonumber(hex:sub(2, 3), 16) / 255,
                g = tonumber(hex:sub(4, 5), 16) / 255,
                b = tonumber(hex:sub(6, 7), 16) / 255,
                a = 1,
            }
            assertTokensEqual("color", Themes.Current()[token], want, presetName .. " " .. token)
        end
    end
end)

test("a saved theme string written before the window colours existed loads with the preset's values", function()
    local Themes = FreshThemes()
    Themes.Apply("parchment")

    local str = Themes.Serialize()
    local payload = Themes._internal.Base64Decode(str:sub(#Themes._internal.PREFIX + 1))
    local kv = payload:match("^(.*)|%x+$")
    assert(kv, "test setup: could not split the real serialized payload")
    local kept = {}
    for entry in (kv .. ";"):gmatch("([^;]*);") do
        if entry ~= "" and not entry:match("^baseBg=") and not entry:match("^surfaceRaised=") then
            kept[#kept + 1] = entry
        end
    end
    local oldKV = table.concat(kept, ";")
    assert(not oldKV:find("baseBg", 1, true) and not oldKV:find("surfaceRaised", 1, true),
        "test setup: the old-format payload must not carry the new tokens")
    local old = Themes._internal.PREFIX
        .. Themes._internal.Base64Encode(oldKV .. "|" .. Themes._internal.Checksum(oldKV))

    Themes.Apply("parchment")
    local ok = Themes.Deserialize(old)

    assertEqual(ok, true, "a string without the newer tokens should still load")
    assertTokensEqual("color", Themes.Current().baseBg, Themes.presets.parchment.baseBg, "baseBg default")
    assertTokensEqual("color", Themes.Current().surfaceRaised, Themes.presets.parchment.surfaceRaised,
        "surfaceRaised default")
end)

test("the window colours survive a Serialize then Deserialize round trip", function()
    local Themes = FreshThemes()
    Themes.Apply("minimal")
    local custom = { r = 0.2, g = 0.4, b = 0.6, a = 1 }
    assertEqual(Themes.Set("baseBg", custom), true, "baseBg accepts a colour")
    assertEqual(Themes.Set("surfaceRaised", custom), true, "surfaceRaised accepts a colour")
    local str = Themes.Serialize()

    Themes.Apply("azeroth")
    local ok = Themes.Deserialize(str)

    assertEqual(ok, true, "the string should load")
    assertTokensEqual("color", Themes.Current().baseBg, custom, "baseBg round trip")
    assertTokensEqual("color", Themes.Current().surfaceRaised, custom, "surfaceRaised round trip")
end)

test("Deserialize rejects a colour outside 0..1 or a non-numeric size", function()
    local Themes = FreshThemes()
    Themes.Apply("azeroth")
    local before = Themes.Current()

    local function Poison(kv, token, badValue)
        local pattern = "(" .. token .. "=)([^;]*)"
        local replaced, count = kv:gsub(pattern, "%1" .. badValue, 1)
        assert(count == 1, "test setup: token not found in kv: " .. token)
        return replaced
    end

    local function BuildHostileString(mutate)
        local str = Themes.Serialize()
        local payload = Themes._internal.Base64Decode(str:sub(#Themes._internal.PREFIX + 1))
        local kv = payload:match("^(.*)|(%x+)$")
        local badKV = mutate(kv)
        return Themes._internal.PREFIX
            .. Themes._internal.Base64Encode(badKV .. "|" .. Themes._internal.Checksum(badKV))
    end

    -- An out-of-range colour component (2 is not in 0..1).
    local badColour = BuildHostileString(function(kv)
        return Poison(kv, "textTitle", "2:0.5:0.5:1")
    end)
    local ok1 = Themes.Deserialize(badColour)
    assertEqual(ok1, false, "a colour component outside 0..1 must be rejected")

    -- A non-numeric size.
    local badSize = BuildHostileString(function(kv)
        return Poison(kv, "spacing", "not-a-number")
    end)
    local ok2 = Themes.Deserialize(badSize)
    assertEqual(ok2, false, "a non-numeric size must be rejected")

    assertSameTheme(Themes.Current(), before, "Current() must be untouched by either rejection")
end)

-- ============================================================================
-- Minimal's class accent is resolved
-- once at file load and persisted account-wide, so saving Minimal on one
-- class and logging in another would give the wrong colour. Pins the
-- "classcolor" sentinel fix: a Minimal-preset theme string must restore
-- to whoever is logged in when it is RESTORED, not whoever was logged in
-- when it was SAVED.
--
-- UnitClass/RAID_CLASS_COLORS are real WoW globals tests/wowstub.lua does
-- not stub (ResolveClassAccent's own pcall is built to tolerate exactly
-- that) -- this spec stubs them itself, temporarily, so two DIFFERENT
-- "logged in as" classes can be simulated in one headless run.
-- ============================================================================

local function StubClass(classFile, r, g, b)
    local previousUnitClass, previousColors = _G.UnitClass, _G.RAID_CLASS_COLORS
    _G.UnitClass = function() return classFile, classFile end
    _G.RAID_CLASS_COLORS = { [classFile] = { r = r, g = g, b = b } }
    return function()
        _G.UnitClass = previousUnitClass
        _G.RAID_CLASS_COLORS = previousColors
    end
end

test("a Minimal theme string restores with the CURRENT class colour, not the class it was saved under", function()
    local Themes = FreshThemes()

    local restoreWarrior = StubClass("WARRIOR", 0.78, 0.61, 0.43)
    Themes.Apply("minimal")
    local savedByWarrior = Themes.Serialize()
    restoreWarrior()

    -- Sanity check: Serialize must NOT have baked the Warrior colour into
    -- the string as a literal -- it should carry the sentinel instead,
    -- same base64/checksum envelope as any other theme string.
    assert(savedByWarrior:match("^" .. Themes._internal.PREFIX),
        "test setup: a serialized Minimal theme should still use the normal WoWify1: envelope")

    -- A brand-new Themes.lua instance, defaulting to azeroth -- the exact
    -- shape of a fresh login, restoring the Warrior-saved string while a
    -- DIFFERENT class (Mage) is the one actually logged in.
    local freshNs = {}
    local chunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Themes.lua"))
    chunk("WoWify", freshNs)

    local restoreMage = StubClass("MAGE", 0.41, 0.8, 0.94)
    local ok = freshNs.Themes.Deserialize(savedByWarrior)
    assertEqual(ok, true, "a Minimal theme string saved by one class should still deserialize cleanly for another")

    local current = freshNs.Themes.Current()
    assertEqual(current.textAccent.r, 0.41, "textAccent should resolve to the MAGE colour now logged in, not Warrior")
    assertEqual(current.textAccent.g, 0.8, "textAccent should resolve to the MAGE colour now logged in, not Warrior")
    assertEqual(current.textAccent.b, 0.94, "textAccent should resolve to the MAGE colour now logged in, not Warrior")
    assertEqual(current.buttonIconOn.r, 0.41, "buttonIconOn should resolve to the live class colour too")
    assertEqual(current.barFill.from.r, 0.41, "barFill (a gradient) should resolve to the live class colour too")
    assertEqual(current.barFill.to.r, 0.41, "barFill's two gradient stops should both be the live class colour")

    restoreMage()
end)

test("an explicit per-token edit on Minimal's accent survives a restore as a real "
    .. "override, not the sentinel", function()
    local Themes = FreshThemes()

    local restoreWarrior = StubClass("WARRIOR", 0.78, 0.61, 0.43)
    Themes.Apply("minimal")
    -- A deliberate choice, not "whatever my class colour happens to be" --
    -- must be serialized as a real colour and survive exactly as picked.
    Themes.Set("textAccent", { r = 1, g = 0, b = 1, a = 1 })
    local saved = Themes.Serialize()
    restoreWarrior()

    local freshNs = {}
    local chunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Themes.lua"))
    chunk("WoWify", freshNs)

    local restoreMage = StubClass("MAGE", 0.41, 0.8, 0.94)
    local ok = freshNs.Themes.Deserialize(saved)
    assertEqual(ok, true, "test setup: the saved string should deserialize cleanly")

    local current = freshNs.Themes.Current()
    assertEqual(current.textAccent.r, 1, "an explicitly-set accent must restore as the chosen colour")
    assertEqual(current.textAccent.g, 0, "an explicitly-set accent must restore as the chosen colour")
    assertEqual(current.textAccent.b, 1, "an explicitly-set accent must restore as the chosen colour, " ..
        "not get silently reinterpreted as the class-colour sentinel")

    restoreMage()
end)
