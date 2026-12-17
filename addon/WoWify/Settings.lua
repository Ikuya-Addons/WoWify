-- Settings.lua -- the Blizzard options panel: General/Theme/Lyrics/Advanced,
-- with the theme editor (a native colour swatch per colour token, a slider
-- per size token, a dropdown per enum token) as the point of this file.
--
-- Facts: grepped directly out of Blizzard_Settings_Shared/Blizzard_Settings.lua
-- at the Forever pin commit 9dc84f0d3bbae1768ac3405b3716000bd93eda06 (version
-- 1.60.1.70862). Every Settings.* call below is one of the functions that
-- grep turned up, called with that exact argument order, EXCEPT where
-- a comment next to the call says otherwise and names the extra source
-- read that verified it (the same commit).
--
-- Design decisions:
--   - Guard the ENTIRE registration behind a feature test. If the modern
--     Settings API is absent, print one line naming /wowify and return --
--     never guess an older API shape (CLAUDE.md, Global Constraints).
--   - Never cache the category's numeric id. Settings.Open() always calls
--     category:GetID() fresh.
--   - Every colour token gets exactly one native colour swatch (ns.Themes
--     Set() underneath); every size token a slider; every enum token a
--     dropdown. The 2 "string" tokens (fontFace, barTexture -- resource
--     paths) are explicitly excluded from the per-token list: no edit-box
--     Settings control exists in the verified surface, and guessing one
--     is exactly what CLAUDE.md's "what not to do" rules out. They stay
--     reachable through the import/export string instead.
--   - Changing any control restyles the open player live: every one of
--     these controls writes through ns.Themes.Set()/Apply(), which
--     already notifies every subscriber (UI/Player.lua's own
--     ns.Themes.Subscribe(FullRefresh)) -- this file is wiring
--     only.
--   - Import/export is a plain multi-line EditBox the user can paste into
--     and copy from; ns.Themes.Deserialize's ok/err is surfaced verbatim,
--     never swallowed, and a failed import never touches Current()
--     (already Deserialize's own guarantee).
--
-- Token-kind table below is retyped from UI/Themes.lua's SCHEMA rather
-- than read out of it: Themes.lua has no schema-introspection getter,
-- and even if it had one, a token's "kind" alone can't be recovered by
-- inspecting a live value -- an enum and a resource-path string are both
-- plain Lua strings at runtime, indistinguishable by shape. Same black-box
-- precedent tests/themes_spec.lua and tests/player_spec.lua already use
-- for retyping another file's contract; update this table if
-- UI/Themes.lua's schema ever changes.

local _, ns = ...

local Settings_ = {}
ns.Settings = Settings_

-- ============================================================================
-- Pure section: the token-kind schema and the theme control-spec builder.
-- Nothing below touches a WoW API or ns.*; tests/settings_spec.lua loads
-- this whole file standalone under the headless Lua 5.1 harness.
-- ============================================================================

-- Every token in UI/Themes.lua's 33-token SCHEMA, by kind. "string" tokens
-- (fontFace, barTexture) are listed for completeness but deliberately
-- produce no control -- see this file's header comment.
local TOKEN_KINDS = {
    panelStyle    = "enum",
    panelBg       = "gradient",
    panelBorder   = "color",
    panelInset    = "size",
    headerStyle   = "enum",
    headerBg      = "gradient",
    headerBorder  = "color",
    textTitle     = "color",
    textBody      = "color",
    textMuted     = "color",
    textAccent    = "color",
    fontFace      = "string",
    fontSizeTitle = "size",
    fontSizeBody  = "size",
    fontSizeSmall = "size",
    buttonStyle   = "enum",
    buttonIcon    = "color",
    buttonIconDim = "color",
    buttonIconOn  = "color",
    buttonBg      = "gradient",
    buttonBorder  = "color",
    barTexture    = "string",
    barFill       = "gradient",
    barBg         = "color",
    barBorder     = "color",
    artBorder     = "color",
    rowHover      = "color",
    rowDivider    = "color",
    baseBg        = "color",
    surfaceRaised = "color",
    dividerStyle  = "enum",
    spacing       = "size",
    padding       = "size",
}

-- Allowed values per enum token, retyped from UI/Themes.lua's own
-- ENUM_PANEL_STYLE/ENUM_HEADER_STYLE/ENUM_BUTTON_STYLE/ENUM_DIVIDER_STYLE.
local ENUM_VALUES = {
    panelStyle   = { "nineslice-dialog", "nineslice-tooltip", "backdrop", "flat" },
    headerStyle  = { "plate", "bar", "none" },
    buttonStyle  = { "native", "flat" },
    dividerStyle = { "line", "none" },
}

-- Deterministic iteration order, same technique UI/Themes.lua's own
-- TOKEN_ORDER uses: alphabetical, built once from TOKEN_KINDS so the
-- control list (and therefore the Settings panel's own row order) never
-- depends on Lua's unspecified table/hash order -- this is what
-- tests/settings_spec.lua's "stable in order across calls" test pins.
local TOKEN_ORDER = {}
for token in pairs(TOKEN_KINDS) do
    table.insert(TOKEN_ORDER, token)
end
table.sort(TOKEN_ORDER)

-- A pretty ns.L key name derived from a token/part/value identifier --
-- deterministic and collision-free (every token/value name in the schema
-- is already unique), so this file carries no separate token->key lookup
-- table to keep in sync by hand. Resolve_: callers do ns.L[LabelKey(...)]
-- themselves; this stays pure string manipulation.
local function TokenLabelKey(token, part)
    if part then
        return "WOWIFY_SETTINGS_TOKEN_" .. token:upper() .. "_" .. part:upper()
    end
    return "WOWIFY_SETTINGS_TOKEN_" .. token:upper()
end

local function ValueLabelKey(value)
    return "WOWIFY_SETTINGS_VALUE_" .. value:upper():gsub("%-", "_")
end

-- ns.Settings.BuildThemeControlSpecs() -> array of specs, stable order.
--
-- Every spec: { token, part, kind, controlType, labelKey, variable }.
-- part is nil for every non-gradient token, "from"/"to" for a gradient
-- half. controlType is "colorSwatch" | "slider" | "dropdown". Enum specs
-- additionally carry `values` (the exact ordered value list) and
-- `valueLabelKeys` (one ns.L key per value, same order).
--
-- tests/settings_spec.lua's three tests pin exactly this: every "color"
-- token gets exactly one colorSwatch spec; every "gradient" token gets
-- exactly two (one per half); every "enum" token gets exactly one
-- dropdown spec carrying its full value set; every "size" token gets
-- exactly one slider spec; both "string" tokens produce zero specs
-- (explicitly excluded, never silently dropped -- see header comment);
-- and the whole list is in the same order on every call.
function Settings_.BuildThemeControlSpecs()
    local specs = {}

    for _, token in ipairs(TOKEN_ORDER) do
        local kind = TOKEN_KINDS[token]

        if kind == "color" then
            table.insert(specs, {
                token = token, part = nil, kind = kind, controlType = "colorSwatch",
                labelKey = TokenLabelKey(token), variable = "WOWIFY_THEME_" .. token:upper(),
            })
        elseif kind == "gradient" then
            for _, part in ipairs({ "from", "to" }) do
                table.insert(specs, {
                    token = token, part = part, kind = kind, controlType = "colorSwatch",
                    labelKey = TokenLabelKey(token, part),
                    variable = "WOWIFY_THEME_" .. token:upper() .. "_" .. part:upper(),
                })
            end
        elseif kind == "size" then
            table.insert(specs, {
                token = token, part = nil, kind = kind, controlType = "slider",
                labelKey = TokenLabelKey(token), variable = "WOWIFY_THEME_" .. token:upper(),
            })
        elseif kind == "enum" then
            local values = ENUM_VALUES[token] or {}
            local valueLabelKeys = {}
            for i, value in ipairs(values) do
                valueLabelKeys[i] = ValueLabelKey(value)
            end
            table.insert(specs, {
                token = token, part = nil, kind = kind, controlType = "dropdown",
                labelKey = TokenLabelKey(token), variable = "WOWIFY_THEME_" .. token:upper(),
                values = values, valueLabelKeys = valueLabelKeys,
            })
        end
        -- kind == "string": deliberately excluded, see header comment.
    end

    return specs
end

-- Stable preset iteration order -- also used by DetectPresetName below and
-- by RegisterPresetDropdown further down, so both the dropdown's options
-- list and its detected selection are built from the same one list.
local PRESET_NAMES = { "azeroth", "parchment", "minimal" }

-- UI/Themes.lua's theme-string format round-trips a colour through 6
-- significant digits (%.6g), not full double precision -- "lossless enough
-- for 0..1 colour components" means visually/functionally
-- identical, not bit-identical. DetectPresetName (below) compares a
-- RESTORED theme's Current() against the literal preset tables to decide
-- which preset the dropdown should claim -- an exact `==` would make
-- EVERY preset read back as "Custom" after a plain /reload (Settings.lua's
-- own RestoreSavedTheme restores through this exact Serialize/Deserialize
-- round trip), which is a real regression, not a test-strictness
-- nitpick. COLOR_EPSILON is comfortably above the round trip's own noise
-- floor (~1e-6 for a byte/255 value at 6 significant digits) and
-- comfortably below one actual colour-byte step (1/255 ~= 0.0039), so it
-- absorbs the serialization format's own imprecision without ever
-- treating two genuinely different colours as the same one.
local COLOR_EPSILON = 1e-4

local function ColorValuesEqual(a, b)
    return type(a) == "table" and type(b) == "table"
        and math.abs(a.r - b.r) < COLOR_EPSILON
        and math.abs(a.g - b.g) < COLOR_EPSILON
        and math.abs(a.b - b.b) < COLOR_EPSILON
        and math.abs(a.a - b.a) < COLOR_EPSILON
end

local function TokenValuesEqual(kind, a, b)
    if kind == "gradient" then
        return type(a) == "table" and type(b) == "table"
            and ColorValuesEqual(a.from, b.from) and ColorValuesEqual(a.to, b.to)
    elseif kind == "color" then
        return ColorValuesEqual(a, b)
    else -- "enum", "size", "string"
        return a == b
    end
end

-- ns.Settings.DetectPresetName(current, presets) -> name | nil
--
-- Derives "which preset is this?" from the actual resolved token values
-- instead of from a separately-tracked name -- the fix for a
-- bug: a module-local `Settings_.currentPresetName` cache was
-- updated only by the preset dropdown's own setValue and by the Reset
-- button, never by RestoreSavedTheme() (which restores through
-- ns.Themes.Deserialize and has no reason to know about a
-- Settings-panel-only cache) -- so after any relog once the theme had
-- been changed, the dropdown kept reporting "Azeroth" while the player
-- rendered correctly as whatever was actually restored. The narrower
-- case (an import that happens to
-- exactly match a preset) was never handled either, for the identical
-- reason. Comparing against the live values instead means there is no
-- cache to go stale: whatever actually produced `current` -- Apply(),
-- Deserialize(), or a one-off Set() -- the right answer falls out the
-- same way every time, including "none of these" (returns nil, the
-- honest answer, rather than defaulting to a guess) after a custom
-- per-token edit that no longer matches any preset exactly.
--
-- Pure: takes both tables as arguments rather than reaching into
-- ns.Themes itself, so tests/settings_spec.lua can pin it against a
-- synthetic current/presets pair without needing the real client's
-- Settings API at all.
function Settings_.DetectPresetName(current, presets)
    for _, name in ipairs(PRESET_NAMES) do
        local preset = presets[name]
        if preset then
            local matches = true
            for token, kind in pairs(TOKEN_KINDS) do
                if not TokenValuesEqual(kind, current[token], preset[token]) then
                    matches = false
                    break
                end
            end
            if matches then
                return name
            end
        end
    end
    return nil
end

-- ============================================================================
-- Colour <-> hex bridge for Settings.CreateColorSwatch.
--
-- Verified by direct source read (CreateColorSwatch's value format is
-- not documented elsewhere), same
-- pin (9dc84f0d3b, 1.60.1.70862), of
-- Blizzard_Settings_Shared/Blizzard_SettingControls.lua's
-- SettingsColorSwatchMixin:SetValue -- `CreateColorFromHexString(value)` --
-- and Blizzard_ColorPickerFrame/Shared/ColorPickerFrame.lua's
-- OnSwatchClick's own GetColorString, confirming the setting's value is
-- an 8-hex-digit "AARRGGBB" string (Blizzard_SharedXML/ColorUtil.lua's
-- COLOR_FORMAT_ARGB), NOT a {r,g,b,a} table and NOT the old
-- `ColorPickerFrame.func` style. The native picker also never edits
-- alpha here (SettingsColorSwatchMixin's own OnSwatchClick never sets
-- info.hasOpacity), so DecodeColorComponent below only ever reads a
-- fixed "ff" alpha byte out of the picker's own writes -- HexToColor
-- keeps the token's EXISTING alpha instead of trusting that byte, so a
-- token whose preset alpha is ever not 1 can't be silently flattened to
-- opaque by a colour-only edit.
-- ============================================================================

local function ByteToUnit(byte)
    return byte / 255
end

local function UnitToByte(value)
    return math.floor((value or 0) * 255 + 0.5)
end

-- ColorToHexARGB({r,g,b,a}) -> "AARRGGBB", encoding the token's REAL alpha
-- (not a hardcoded ff) so the swatch always displays truthfully.
local function ColorToHexARGB(color)
    return ("%02x%02x%02x%02x"):format(
        UnitToByte(color.a == nil and 1 or color.a),
        UnitToByte(color.r), UnitToByte(color.g), UnitToByte(color.b))
end

-- HexARGBToColor("AARRGGBB", keepAlpha) -> {r,g,b,a}, or nil for anything
-- not exactly 8 hex digits. `keepAlpha`, when given, overrides the
-- decoded alpha byte -- see this section's header comment on why the
-- caller always passes the token's own current alpha here rather than
-- trusting the picker's fixed "ff".
local function HexARGBToColor(hex, keepAlpha)
    if type(hex) ~= "string" or #hex ~= 8 then
        return nil
    end

    local a, r, g, b = tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16),
        tonumber(hex:sub(5, 6), 16), tonumber(hex:sub(7, 8), 16)
    if not (a and r and g and b) then
        return nil
    end

    return {
        r = ByteToUnit(r), g = ByteToUnit(g), b = ByteToUnit(b),
        a = (keepAlpha ~= nil) and keepAlpha or ByteToUnit(a),
    }
end

-- ============================================================================
-- Theme persistence (WoWifyThemes / ns.themes, set up by Core.lua's
-- ADDON_LOADED handler before this file's Register() ever runs).
--
-- UI/Themes.lua itself keeps the active preset/overrides purely in
-- memory -- nothing restores it across a /reload or relog today (that
-- file validates a theme string but does not persist one). The WoWifyThemes
-- SavedVariable exists for exactly this and nothing else in the addon
-- reads or writes it, so this file owns it: one serialized theme string,
-- written after every settings-driven change, restored once at load.
-- Reuses UI/Themes.lua's own already-reviewed Serialize/Deserialize
-- round trip rather than inventing a second persistence format.
-- ============================================================================

-- The player sits centred on MEDIUM and so does Blizzard's options window,
-- which opens later and therefore covers it completely -- see
-- ns.Player.SetElevated. Guarded on the global existing, per CLAUDE.md, and
-- hooked once: HookScript stacks, so doing this on every category build would
-- add a handler per call.
local settingsVisibilityHooked = false

local function HookSettingsVisibility()
    if settingsVisibilityHooked or not SettingsPanel then
        return
    end
    settingsVisibilityHooked = true
    SettingsPanel:HookScript("OnShow", function()
        if ns.Player and ns.Player.SetElevated then
            ns.Player.SetElevated(true)
        end
    end)
    SettingsPanel:HookScript("OnHide", function()
        if ns.Player and ns.Player.SetElevated then
            ns.Player.SetElevated(false)
        end
    end)
end

local function PersistTheme()
    if ns.themes then
        ns.themes.theme = ns.Themes.Serialize()
    end
end

-- Exposed so UI/QuickMenu.lua's theme buttons can persist too. The quick menu
-- is the PRIMARY theme switcher (users are sent there, not to the Settings
-- panel). Before this, only the Settings panel's own
-- controls (the per-token editor, the preset dropdown, import, Reset) ever
-- called PersistTheme, so a theme picked from the quick menu rendered
-- correctly all session but silently reverted to whatever was last
-- persisted on the next /reload. ns.themes (the WoWifyThemes SavedVariable)
-- conceptually belongs to UI/Themes.lua, but moving persistence there would
-- mean Themes.lua -- today a pure, client-API-free module exercised
-- headlessly in tests/themes_spec.lua -- reaching into a SavedVariable on
-- every Apply/Set/Deserialize call, coupling a file with no WoW-API
-- dependency today to one. Exporting the one function Settings.lua already
-- owns is the smaller, more local fix: QuickMenu.lua calls
-- ns.Settings.PersistTheme() right after ns.Themes.Apply(), the exact same
-- sequence RegisterPresetDropdown's own setValue already uses above.
Settings_.PersistTheme = PersistTheme

local function RestoreSavedTheme()
    local saved = ns.themes and ns.themes.theme
    if type(saved) == "string" then
        -- A corrupt/stale string (e.g. from a future WoWify version's
        -- schema) is rejected by Deserialize itself, Current() untouched
        -- -- falls back to the default Azeroth look already in effect,
        -- never an error.
        ns.Themes.Deserialize(saved)
    end
end

-- ============================================================================
-- The theme editor: builds one Settings control per BuildThemeControlSpecs()
-- entry, each writing straight through ns.Themes.Set()/Apply() (which
-- already notifies every subscriber -- UI/Player.lua restyles
-- the open player on every one of these, no /reload).
-- ============================================================================

-- Range (min, max, step) per size token for its slider. Not part of
-- UI/Themes.lua's schema (that file only requires > 0, no upper bound) --
-- this file's own presentational choice, chosen generously enough that
-- every preset's current value sits comfortably inside its own token's
-- range.
-- panelInset/spacing/padding's minima used to
-- be 0, but UI/Themes.lua's ValidateSize requires strictly > 0 (that file's
-- own schema comment: "size ... a positive number, never 0 or negative").
-- Dragging any of these three sliders all the way down produced a value
-- Themes.Set() silently rejects -- no visible error, no persistence, and
-- the slider snaps back to its last valid value on the next refresh, which
-- reads as a broken control. Two ways to close this gap (either raise
-- these minima to 1, or relax ValidateSize to allow 0 for "gap-like"
-- tokens); this file picks raising the minima: it is a one-line, local
-- change confined to this file's own presentational choice (the comment
-- above SIZE_SLIDER_RANGES already calls these ranges "not part of
-- UI/Themes.lua's schema"), and it keeps ValidateSize's existing invariant
-- intact for every OTHER caller of Themes.Set/Deserialize (a hand-edited
-- theme string, a future caller) rather than special-casing three tokens
-- inside a schema-wide validator.
local SIZE_SLIDER_RANGES = {
    -- Azeroth's own panelInset default is 24 (tuned to
    -- clear the Dialog nineslice's real corner-art footprint, see
    -- UI/Themes.lua's own comment) -- max raised from 24 to 32 so the
    -- slider has headroom above the shipped default instead of pegging a
    -- stock Azeroth install at the very top of its own range.
    panelInset    = { 1, 32, 1 },
    fontSizeTitle = { 8, 28, 1 },
    fontSizeBody  = { 8, 24, 1 },
    fontSizeSmall = { 6, 20, 1 },
    spacing       = { 1, 24, 1 },
    padding       = { 1, 24, 1 },
}

-- Pure. What to store for "search as I type": nil for on (the key is removed, as the
-- Reset button does too) and an explicit false for off.
function Settings_.SearchAsYouTypeValue(on)
    if on then
        return nil
    end
    return false
end

-- Not part of the documented ns.Settings interface -- exposed solely so
-- tests/settings_spec.lua can pin that every size-token slider's minimum
-- stays inside ValidateSize's own > 0 floor and that TOKEN_KINDS's key set
-- never silently drifts from UI/Themes.lua's real schema) without this file
-- growing a getter it has no other use for. Same test-only-exposure
-- precedent as UI/Themes.lua's own Themes._internal and UI/Player.lua's
-- Player._debug.
Settings_._internal = {
    TOKEN_KINDS = TOKEN_KINDS,
    SIZE_SLIDER_RANGES = SIZE_SLIDER_RANGES,
}
-- Also test-only: the General section's registration, so the spec can read the
-- checkboxes' defaults, getters and setters through a stubbed Settings API.
-- (Assigned after RegisterGeneralSection is defined, below.)

local function CurrentTokenValue(spec)
    local value = ns.Themes.Current()[spec.token]
    if spec.part then
        value = value[spec.part]
    end
    return value
end

local function RegisterColorSwatch(category, spec)
    local function GetColor()
        return CurrentTokenValue(spec)
    end

    local function getValue()
        return ColorToHexARGB(GetColor())
    end

    local function setValue(hex)
        local decoded = HexARGBToColor(hex, GetColor().a)
        if not decoded then
            return
        end

        if spec.part then
            local whole = ns.Themes.Current()[spec.token]
            local gradient = {
                from = (spec.part == "from") and decoded or whole.from,
                to = (spec.part == "to") and decoded or whole.to,
            }
            ns.Themes.Set(spec.token, gradient)
        else
            ns.Themes.Set(spec.token, decoded)
        end

        PersistTheme()
    end

    local setting = Settings.RegisterProxySetting(
        category, spec.variable, Settings.VarType.String, ns.L[spec.labelKey], getValue(), getValue, setValue)
    -- `options` (4th arg) is nil: VERIFIED unused by
    -- SettingsColorSwatchControlMixin:Init, same source read as the hex
    -- format above -- only `tooltip` (3rd arg) is read.
    Settings.CreateColorSwatch(category, setting, nil, nil)
end

local function RegisterSlider(category, spec)
    local function getValue()
        return CurrentTokenValue(spec)
    end

    local function setValue(value)
        ns.Themes.Set(spec.token, value)
        PersistTheme()
    end

    local setting = Settings.RegisterProxySetting(
        category, spec.variable, Settings.VarType.Number, ns.L[spec.labelKey], getValue(), getValue, setValue)
    local range = SIZE_SLIDER_RANGES[spec.token] or { 0, 48, 1 }
    local options = Settings.CreateSliderOptions(range[1], range[2], range[3])
    Settings.CreateSlider(category, setting, options, nil)
end

local function RegisterDropdown(category, spec)
    local function getValue()
        return CurrentTokenValue(spec)
    end

    local function setValue(value)
        ns.Themes.Set(spec.token, value)
        PersistTheme()
    end

    local setting = Settings.RegisterProxySetting(
        category, spec.variable, Settings.VarType.String, ns.L[spec.labelKey], getValue(), getValue, setValue)

    local function GetOptions()
        local container = Settings.CreateControlTextContainer()
        for i, value in ipairs(spec.values) do
            container:Add(value, ns.L[spec.valueLabelKeys[i]])
        end
        return container:GetData()
    end

    Settings.CreateDropdown(category, setting, GetOptions, nil)
end

local function RegisterThemeEditor(subcategory)
    for _, spec in ipairs(Settings_.BuildThemeControlSpecs()) do
        if spec.controlType == "colorSwatch" then
            RegisterColorSwatch(subcategory, spec)
        elseif spec.controlType == "slider" then
            RegisterSlider(subcategory, spec)
        elseif spec.controlType == "dropdown" then
            RegisterDropdown(subcategory, spec)
        end
    end
end

-- ============================================================================
-- Preset dropdown + import/export (Theme subcategory, above the per-token
-- editor).
-- ============================================================================

local PRESET_LABEL_KEYS = {
    azeroth = "WOWIFY_SETTINGS_PRESET_AZEROTH",
    parchment = "WOWIFY_SETTINGS_PRESET_PARCHMENT",
    minimal = "WOWIFY_SETTINGS_PRESET_MINIMAL",
}

-- Settings_.DetectPresetName returns nil by
-- design after any one-off token edit (pinned by
-- tests/settings_spec.lua's own "DetectPresetName returns nil... after a
-- one-off token edit" test) -- but a Settings dropdown has no option whose
-- data is nil, so the control was being asked to render a value outside
-- its own option set the moment that happened (edit one colour swatch,
-- leave the Theme section, come back). CUSTOM_PRESET_VALUE is the
-- sentinel option nil now maps to; selecting it back is a no-op (it names
-- a state, not an action).
local CUSTOM_PRESET_VALUE = "custom"
Settings_.CUSTOM_PRESET_VALUE = CUSTOM_PRESET_VALUE

-- Pure: the exact nil -> sentinel mapping, exposed so
-- tests/settings_spec.lua can pin it without the real Settings API.
function Settings_.ResolvePresetDropdownValue(detectedName)
    return detectedName or CUSTOM_PRESET_VALUE
end

local function RegisterPresetDropdown(category)
    -- Derived fresh every call from the live token values
    -- (DetectPresetName, above) rather than a separately-tracked name --
    -- see that function's own comment for why a cache went stale across
    -- a relog. ResolvePresetDropdownValue maps DetectPresetName's own nil
    -- (no claimed selection) to CUSTOM_PRESET_VALUE, so this always
    -- returns a value with a matching option (see GetOptions below).
    local function getValue()
        local detected = Settings_.DetectPresetName(ns.Themes.Current(), ns.Themes.presets)
        return Settings_.ResolvePresetDropdownValue(detected)
    end

    local function setValue(name)
        -- Selecting "Custom" is a no-op: it is never a real preset to
        -- apply, only the honest label for "nothing matches right now."
        if name == CUSTOM_PRESET_VALUE then
            return
        end
        if ns.Themes.Apply(name) then
            PersistTheme()
        end
    end

    local setting = Settings.RegisterProxySetting(
        category, "WOWIFY_THEME_PRESET", Settings.VarType.String,
        ns.L.WOWIFY_SETTINGS_THEME_PRESET, "azeroth", getValue, setValue)

    local function GetOptions()
        local container = Settings.CreateControlTextContainer()
        for _, name in ipairs(PRESET_NAMES) do
            container:Add(name, ns.L[PRESET_LABEL_KEYS[name]])
        end
        -- The sentinel option getValue() can now return -- without this,
        -- the control's rendered value could fall outside its own option set.
        container:Add(CUSTOM_PRESET_VALUE, ns.L.WOWIFY_SETTINGS_PRESET_CUSTOM)
        return container:GetData()
    end

    Settings.CreateDropdown(category, setting, GetOptions, ns.L.WOWIFY_SETTINGS_THEME_PRESET_TOOLTIP)
end

local IMPORT_EXPORT_BOX_HEIGHT = 120

-- A plain multi-line EditBox inside its own canvas subcategory
-- (Settings.RegisterCanvasLayoutSubcategory). No native Settings control for free text exists in
-- the verified surface (CLAUDE.md: never guess one), so import/export
-- gets its own small canvas frame instead of fighting the vertical-layout
-- controls for a shape they don't have. EditBox:SetMultiLine/:SetAutoFocus
-- are core Frame-API methods on every EditBox, not a template -- nothing
-- here beyond CreateFrame("EditBox", ...) + a themed-enough plain look
-- and a status line, so this stays inside the same safe, ubiquitous
-- primitives UI/Widgets.lua itself builds on.
local function BuildImportExportCanvas()
    local canvas = CreateFrame("Frame", nil, UIParent)
    canvas.name = ns.L.WOWIFY_SETTINGS_IMPORT_EXPORT_SUBCATEGORY

    local hint = canvas:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    hint:SetPoint("TOPLEFT", canvas, "TOPLEFT", 16, -16)
    hint:SetPoint("TOPRIGHT", canvas, "TOPRIGHT", -16, -16)
    hint:SetJustifyH("LEFT")
    hint:SetWordWrap(true)
    hint:SetText(ns.L.WOWIFY_SETTINGS_IMPORT_EXPORT_HINT)

    local editBox = CreateFrame("EditBox", nil, canvas, "BackdropTemplate")
    editBox:SetMultiLine(true)
    editBox:SetAutoFocus(false)
    if ChatFontNormal then
        editBox:SetFontObject(ChatFontNormal)
    end
    editBox:SetPoint("TOPLEFT", hint, "BOTTOMLEFT", 0, -10)
    editBox:SetPoint("TOPRIGHT", hint, "BOTTOMRIGHT", 0, -10)
    editBox:SetHeight(IMPORT_EXPORT_BOX_HEIGHT)
    editBox:SetBackdrop({
        bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 1,
        insets = { left = 1, right = 1, top = 1, bottom = 1 },
    })
    editBox:SetBackdropColor(0, 0, 0, 0.6)

    local status = canvas:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    status:SetPoint("TOPLEFT", editBox, "BOTTOMLEFT", 0, -8)
    status:SetPoint("TOPRIGHT", editBox, "BOTTOMRIGHT", 0, -8)
    status:SetJustifyH("LEFT")
    status:SetWordWrap(true)

    local importButton = CreateFrame("Button", nil, canvas, "UIPanelButtonTemplate")
    importButton:SetSize(120, 22)
    importButton:SetPoint("TOPLEFT", status, "BOTTOMLEFT", 0, -10)
    importButton:SetText(ns.L.WOWIFY_SETTINGS_IMPORT_BUTTON)
    importButton:SetScript("OnClick", function()
        local text = editBox:GetText()
        local ok, result = ns.Themes.Deserialize(text)
        if ok then
            PersistTheme()
            status:SetTextColor(0.4, 1, 0.4)
            status:SetText(ns.L.WOWIFY_SETTINGS_IMPORT_SUCCESS)
        else
            -- Surfaced verbatim: never fail silently.
            status:SetTextColor(1, 0.4, 0.4)
            status:SetText(result)
        end
    end)

    -- Re-fills the box with the live current theme string every time this
    -- subcategory is shown -- the "export" half: open it, the string is
    -- already there to select and copy.
    canvas:SetScript("OnShow", function()
        editBox:SetText(ns.Themes.Serialize())
        status:SetText("")
    end)

    return canvas
end

-- ============================================================================
-- General / Lyrics / Advanced sections.
-- ============================================================================

local LAYOUT_NAMES = { "compact", "standard", "expanded" }
local LAYOUT_LABEL_KEYS = {
    compact = "WOWIFY_SETTINGS_LAYOUT_COMPACT",
    standard = "WOWIFY_SETTINGS_LAYOUT_STANDARD",
    expanded = "WOWIFY_SETTINGS_LAYOUT_EXPANDED",
}

local function RegisterGeneralSection(category)
    -- Layout -- ns.Player.GetLayout/SetLayout are both public,
    -- plain functions (not `:`-methods), so they can be passed straight
    -- through as getValue/setValue.
    local layoutSetting = Settings.RegisterProxySetting(
        category, "WOWIFY_LAYOUT", Settings.VarType.String, ns.L.WOWIFY_SETTINGS_GENERAL_LAYOUT,
        "standard", ns.Player.GetLayout, ns.Player.SetLayout)
    local function GetLayoutOptions()
        local container = Settings.CreateControlTextContainer()
        for _, name in ipairs(LAYOUT_NAMES) do
            container:Add(name, ns.L[LAYOUT_LABEL_KEYS[name]])
        end
        return container:GetData()
    end
    Settings.CreateDropdown(category, layoutSetting, GetLayoutOptions, ns.L.WOWIFY_SETTINGS_GENERAL_LAYOUT_TOOLTIP)

    -- Lock -- ns.Player.IsLocked/Lock, same "public, plain function" fit.
    local lockSetting = Settings.RegisterProxySetting(
        category, "WOWIFY_LOCKED", Settings.VarType.Boolean, ns.L.WOWIFY_SETTINGS_GENERAL_LOCK,
        false, ns.Player.IsLocked, ns.Player.Lock)
    Settings.CreateCheckbox(category, lockSetting, ns.L.WOWIFY_SETTINGS_GENERAL_LOCK_TOOLTIP)

    -- Scale -- UI/Player.lua exposes ns.Player.GetScale/SetScale,
    -- same "public, plain function" fit as Layout/Lock immediately above --
    -- this slider now applies live via Frame:SetScale, not just persists.
    local scaleSetting = Settings.RegisterProxySetting(
        category, "WOWIFY_SCALE", Settings.VarType.Number, ns.L.WOWIFY_SETTINGS_GENERAL_SCALE,
        ns.Player.DEFAULT_SCALE, ns.Player.GetScale, ns.Player.SetScale)
    local scaleOptions = Settings.CreateSliderOptions(ns.Player.MIN_SCALE, ns.Player.MAX_SCALE, 0.05)
    Settings.CreateSlider(category, scaleSetting, scaleOptions, ns.L.WOWIFY_SETTINGS_GENERAL_SCALE_TOOLTIP)

    -- Show when disconnected -- real behaviour, wired from Core.lua via an ns.State.Subscribe("connected", ...) hook:
    -- when this is OFF and the connection drops while the player is
    -- shown, Core.lua calls the public ns.Player.Hide(). Persisted here;
    -- behaviour lives in Core.lua, not duplicated.
    local function getShowDisconnected()
        return (ns.db == nil) or (ns.db.showWhenDisconnected ~= false)
    end
    local function setShowDisconnected(value)
        if ns.db then
            ns.db.showWhenDisconnected = value and true or false
        end
    end
    local showDisconnectedSetting = Settings.RegisterProxySetting(
        category, "WOWIFY_SHOW_DISCONNECTED", Settings.VarType.Boolean,
        ns.L.WOWIFY_SETTINGS_GENERAL_SHOW_DISCONNECTED, true, getShowDisconnected, setShowDisconnected)
    Settings.CreateCheckbox(category, showDisconnectedSetting, ns.L.WOWIFY_SETTINGS_GENERAL_SHOW_DISCONNECTED_TOOLTIP)

    -- Companion alert -- read by Link/Presence.lua when its login timer fires.
    local function getAlertNoCompanion()
        return (ns.db == nil) or (ns.db.alertNoCompanion ~= false)
    end
    local function setAlertNoCompanion(value)
        if ns.db then
            ns.db.alertNoCompanion = value and true or false
        end
    end
    local alertSetting = Settings.RegisterProxySetting(
        category, "WOWIFY_ALERT_NO_COMPANION", Settings.VarType.Boolean,
        ns.L.WOWIFY_SETTINGS_GENERAL_ALERT_NO_COMPANION, true, getAlertNoCompanion, setAlertNoCompanion)
    Settings.CreateCheckbox(category, alertSetting, ns.L.WOWIFY_SETTINGS_GENERAL_ALERT_NO_COMPANION_TOOLTIP)

    -- Scrolling title in the compact layout -- read by UI/Player.lua when it
    -- draws the title. Off unless the user turns it on.
    local function getCompactScrollTitle()
        return ns.db ~= nil and ns.db.compactScrollTitle == true
    end
    local function setCompactScrollTitle(value)
        if ns.db then
            ns.db.compactScrollTitle = value and true or nil
        end
        if ns.Player and ns.Player.Refresh then
            ns.Player.Refresh()
        end
        if ns.Views and ns.Views.Refresh then ns.Views.Refresh() end
    end
    local scrollTitleSetting = Settings.RegisterProxySetting(
        category, "WOWIFY_COMPACT_SCROLL_TITLE", Settings.VarType.Boolean,
        ns.L.WOWIFY_SETTINGS_GENERAL_COMPACT_SCROLL_TITLE, false, getCompactScrollTitle, setCompactScrollTitle)
    Settings.CreateCheckbox(category, scrollTitleSetting, ns.L.WOWIFY_SETTINGS_GENERAL_COMPACT_SCROLL_TITLE_TOOLTIP)

    -- Loading the playlist index before the Playlists window is opened -- read by
    -- Link/Session.lua. On unless the user turns it off.
    local function getPreloadPlaylists()
        return (ns.db == nil) or (ns.db.preloadPlaylists ~= false)
    end
    local function setPreloadPlaylists(value)
        if ns.db then
            ns.db.preloadPlaylists = value and true or false
        end
    end
    local preloadSetting = Settings.RegisterProxySetting(
        category, "WOWIFY_PRELOAD_PLAYLISTS", Settings.VarType.Boolean,
        ns.L.WOWIFY_SETTINGS_GENERAL_PRELOAD_PLAYLISTS, true, getPreloadPlaylists, setPreloadPlaylists)
    Settings.CreateCheckbox(category, preloadSetting, ns.L.WOWIFY_SETTINGS_GENERAL_PRELOAD_PLAYLISTS_TOOLTIP)

    -- Searching while typing -- read by UI/Search.lua and the Full Player. On unless
    -- turned off: only an explicit false is off.
    local function getSearchAsYouType()
        return ns.Link.Search.AsYouTypeOn(ns.db)
    end
    local function setSearchAsYouType(value)
        if ns.db then
            ns.db.searchAsYouType = Settings_.SearchAsYouTypeValue(value)
        end
    end
    local searchTypeSetting = Settings.RegisterProxySetting(
        category, "WOWIFY_SEARCH_AS_YOU_TYPE", Settings.VarType.Boolean,
        ns.L.WOWIFY_SETTINGS_GENERAL_SEARCH_AS_TYPE, true, getSearchAsYouType, setSearchAsYouType)
    Settings.CreateCheckbox(category, searchTypeSetting, ns.L.WOWIFY_SETTINGS_GENERAL_SEARCH_AS_TYPE_TOOLTIP)

    -- Listen Along invites -- read by Link/TogetherWire.lua. On unless turned off.
    local function getTogetherInvites()
        return (ns.db == nil) or (ns.db.togetherInvites ~= false)
    end
    local function setTogetherInvites(value)
        if ns.db then
            ns.db.togetherInvites = value and true or false
        end
    end
    local togetherSetting = Settings.RegisterProxySetting(
        category, "WOWIFY_TOGETHER_INVITES", Settings.VarType.Boolean,
        ns.L.WOWIFY_SETTINGS_GENERAL_TOGETHER_INVITES, true, getTogetherInvites, setTogetherInvites)
    Settings.CreateCheckbox(category, togetherSetting, ns.L.WOWIFY_SETTINGS_GENERAL_TOGETHER_INVITES_TOOLTIP)

    -- Read-only status line: a section-header row whose `name` is looked up each
    -- time the row is initialised, so it is current whenever the panel is opened.
    -- UNVERIFIED: that "SettingsListSectionHeaderTemplate" exists on Forever and
    -- reads data.name when initialised (not copied at creation); that the panel
    -- re-initialises rows on open. There is no verified live refresh while open.
    if Settings.CreateElementInitializer and Settings.RegisterInitializer
        and ns.Link and ns.Link.Presence then
        local Presence = ns.Link.Presence
        local data = setmetatable({}, { __index = function(_, key)
            if key == "name" then return ns.L[Presence.StatusKey(Presence.CurrentStatus())] end
        end })
        local ok, initializer = pcall(Settings.CreateElementInitializer, "SettingsListSectionHeaderTemplate", data)
        if ok and initializer then
            Settings.RegisterInitializer(category, initializer)
        end
    end
end

Settings_._internal.RegisterGeneralSection = RegisterGeneralSection

-- Lyrics section: persists ns.db.lyricsEnabled. UI/Panes/Lyrics.lua
-- reads this field itself (LyricsEnabled(), gating both its
-- EmptyMessageKey/ShouldTick pure decisions) -- this control's own
-- getValue/setValue stay a direct ns.db read/write (not a ns.Panes.Lyrics
-- accessor) because that pane is one of several lazily-built children of
-- Player.lua's tab strip, not a singleton Player.lua itself exposes, the
-- same reason Lyrics.lua's own LyricsEnabled() reads ns.db directly too
-- rather than this file calling into it.
local function RegisterLyricsSection(subcategory)
    local function getValue()
        return (ns.db == nil) or (ns.db.lyricsEnabled ~= false)
    end
    local function setValue(value)
        if ns.db then
            ns.db.lyricsEnabled = value and true or false
        end
    end
    local setting = Settings.RegisterProxySetting(
        subcategory, "WOWIFY_LYRICS_ENABLED", Settings.VarType.Boolean,
        ns.L.WOWIFY_SETTINGS_LYRICS_ENABLED, true, getValue, setValue)
    Settings.CreateCheckbox(subcategory, setting, ns.L.WOWIFY_SETTINGS_LYRICS_ENABLED_TOOLTIP)
end

-- Advanced section: debug print toggle (real: Core.lua checks ns.db.debug
-- on login and, when on, prints the same version/build line /wowify
-- version already prints) + a reset button.
--
-- The reset button goes beyond the plain Settings.Create* helpers (no
-- bare Settings.CreateButton exists at this pin -- verified by a
-- complete `^function Settings\.` grep of Blizzard_Settings.lua): built from
-- Settings.CreateElementInitializer("SettingButtonControlTemplate", data)
-- + Settings.RegisterInitializer(category, initializer) (neither is a
-- plain helper either, verified the same way) -- with `data` shaped exactly how
-- Blizzard_SettingControls.lua's own (file-local, unreachable)
-- CreateSettingsButtonInitializer builds it, confirmed by reading
-- SettingsButtonControlMixin:Init directly: {name, buttonText,
-- buttonClick, tooltip} is all it reads (gameDataFunc/gameDataEvent/
-- newTagID left nil -- all three are explicitly optional, each gated
-- behind its own `if self.data.X then` / `self:IsNewTagShown()` check).
local function RegisterAdvancedSection(subcategory)
    local function getValue()
        return (ns.db ~= nil) and ns.db.debug == true
    end
    local function setValue(value)
        if ns.db then
            ns.db.debug = value and true or false
        end
    end
    local debugSetting = Settings.RegisterProxySetting(
        subcategory, "WOWIFY_DEBUG", Settings.VarType.Boolean,
        ns.L.WOWIFY_SETTINGS_ADVANCED_DEBUG, false, getValue, setValue)
    Settings.CreateCheckbox(subcategory, debugSetting, ns.L.WOWIFY_SETTINGS_ADVANCED_DEBUG_TOOLTIP)

    if Settings.CreateElementInitializer and Settings.RegisterInitializer then
        local data = {
            name = ns.L.WOWIFY_SETTINGS_RESET_NAME,
            buttonText = ns.L.WOWIFY_SETTINGS_RESET_BUTTON,
            tooltip = ns.L.WOWIFY_SETTINGS_RESET_TOOLTIP,
            buttonClick = function()
                -- No separate preset-name cache to update any more --
                -- Apply("azeroth") alone makes the dropdown's own
                -- DetectPresetName derivation report "azeroth" on its
                -- next read, since Current() then exactly matches the
                -- preset with no overrides.
                ns.Themes.Apply("azeroth")
                PersistTheme()
                ns.Player.SetLayout("standard")
                ns.Player.Lock(false)
                -- SetScale(nil) resolves to its own DEFAULT_SCALE
                -- and reapplies it live via Frame:SetScale if the panel
                -- already exists, rather than only clearing ns.db.scale
                -- and leaving a currently-open player at its old size
                -- until the next build.
                ns.Player.SetScale(nil)
                -- The Playlists window forgets where it was dragged to.
                if ns.Browser then
                    ns.Browser.ResetPosition()
                end
                -- ... and so does the Listen Along window.
                if ns.Together then
                    ns.Together.ResetPosition()
                end
                -- ... and the Search window.
                if ns.Search then
                    ns.Search.ResetPosition()
                end
                if ns.db then
                    ns.db.searchAsYouType = nil
                    ns.db.showWhenDisconnected = nil
                    ns.db.alertNoCompanion = nil
                    ns.db.compactScrollTitle = nil
                    ns.db.preloadPlaylists = nil
                    ns.db.togetherInvites = nil
                    ns.db.lyricsEnabled = nil
                end
            end,
        }
        local initializer = Settings.CreateElementInitializer("SettingButtonControlTemplate", data)
        Settings.RegisterInitializer(subcategory, initializer)
    end
end

-- ============================================================================
-- Public API
-- ============================================================================

local registered = false

-- Guarded: every function this needs, by name, before touching any of
-- them -- CLAUDE.md: "never guess an
-- older API when a modern one is absent, degrade visibly instead."
local function HasModernSettingsAPI()
    return Settings ~= nil
        and Settings.RegisterVerticalLayoutCategory ~= nil
        and Settings.RegisterVerticalLayoutSubcategory ~= nil
        and Settings.RegisterProxySetting ~= nil
        and Settings.RegisterAddOnCategory ~= nil
        and Settings.CreateCheckbox ~= nil
        and Settings.CreateSlider ~= nil
        and Settings.CreateSliderOptions ~= nil
        and Settings.CreateDropdown ~= nil
        and Settings.CreateControlTextContainer ~= nil
        and Settings.CreateColorSwatch ~= nil
        and Settings.OpenToCategory ~= nil
end

-- ns.Settings.Register() -- called once from Core.lua's ADDON_LOADED
-- handler. Restores the saved theme unconditionally (that has nothing to
-- do with whether the options panel itself can be built), then registers
-- the panel behind the feature test above.
function Settings_.Register()
    RestoreSavedTheme()

    if registered then
        return true
    end

    if not HasModernSettingsAPI() then
        print(ns.L.WOWIFY_SETTINGS_UNAVAILABLE)
        return false
    end

    HookSettingsVisibility()

    local category = Settings.RegisterVerticalLayoutCategory(ns.L.WOWIFY_SETTINGS_CATEGORY)
    RegisterGeneralSection(category)

    local themeSubcategory = Settings.RegisterVerticalLayoutSubcategory(
        category, ns.L.WOWIFY_SETTINGS_THEME_SUBCATEGORY)
    RegisterPresetDropdown(themeSubcategory)
    RegisterThemeEditor(themeSubcategory)

    if Settings.RegisterCanvasLayoutSubcategory then
        Settings.RegisterCanvasLayoutSubcategory(
            category, BuildImportExportCanvas(), ns.L.WOWIFY_SETTINGS_IMPORT_EXPORT_SUBCATEGORY)
    end

    local lyricsSubcategory = Settings.RegisterVerticalLayoutSubcategory(
        category, ns.L.WOWIFY_SETTINGS_LYRICS_SUBCATEGORY)
    RegisterLyricsSection(lyricsSubcategory)

    local advancedSubcategory = Settings.RegisterVerticalLayoutSubcategory(
        category, ns.L.WOWIFY_SETTINGS_ADVANCED_SUBCATEGORY)
    RegisterAdvancedSection(advancedSubcategory)

    Settings.RegisterAddOnCategory(category)

    Settings_.category = category
    registered = true
    return true
end

-- ns.Settings.Open() -- never caches the numeric category id; reads
-- category:GetID() fresh every call.
function Settings_.Open()
    if not (registered and Settings_.category and Settings.OpenToCategory) then
        print(ns.L.WOWIFY_SETTINGS_UNAVAILABLE)
        return false
    end

    Settings.OpenToCategory(Settings_.category:GetID())
    return true
end
