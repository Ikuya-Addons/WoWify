-- UI/Themes.lua -- the theme token model: every colour, font, texture
-- reference and inset the player UI renders with, resolved into one flat
-- table (ns.Themes.Current()) that UI/Widgets.lua reads tokens from.
-- Deliberately pure logic like State.lua: no frames, no WoW API beyond
-- what resolving a colour or a font path needs, so it loads and is fully
-- exercised in the headless Lua 5.1 harness under tests/ (CLAUDE.md
-- "Testing"). CLAUDE.md: "Theme values are tokens read from UI/Themes.lua,
-- never literals in widget code" -- this file is where those literals are
-- allowed to live, exactly once each.
--
-- Model: a preset (one of ns.Themes.presets.azeroth/parchment/minimal)
-- supplies every token's default value; ns.Themes.Set() layers a sparse
-- table of per-token overrides on top. Current() = override if present,
-- else the active preset's value, for every token in the schema. Apply()
-- switches the active preset AND clears overrides -- choosing a theme is
-- meant to start clean, not carry a previous theme's per-token tweaks.
--
-- The schema (see SCHEMA below) is the single source of truth for every
-- token's shape and is used for both directions: Set()/ResetToken()
-- validate a live Lua value against it, and Serialize()/Deserialize()
-- validate a value parsed back out of a theme string against the exact
-- same validators. Four token shapes:
--   "color"    {r, g, b, a}, each a number in 0..1.
--   "gradient" {from = color, to = color} -- a token that paints top to
--              bottom (CSS linear-gradient(180deg, from, to) direction).
--   "enum"     one of a fixed set of strings.
--   "size"     a positive number (a pixel inset/gap, never 0 or negative).
--   "string"   a non-empty resource-identifier string (a font or texture
--              path) restricted to a safe charset -- see SAFE_STRING_PATTERN.

local addonName, ns = ...

-- ============================================================================
-- Colour helpers -- used once, below, to build the preset tables from the
-- hex values. Full precision is kept (no rounding to two decimals):
-- dividing by 255 here
-- keeps every bit of float precision; nothing downstream rounds it either.
-- ============================================================================

local function HexComponent(hex, pos)
    return tonumber(hex:sub(pos, pos + 1), 16) / 255
end

-- hex is "#rrggbb" or "rrggbb". alpha defaults to fully opaque (1).
local function Color(hex, alpha)
    hex = hex:gsub("^#", "")
    assert(#hex == 6, "Color() expects a 6-digit hex string, got: " .. tostring(hex))
    return {
        r = HexComponent(hex, 1),
        g = HexComponent(hex, 3),
        b = HexComponent(hex, 5),
        a = alpha == nil and 1 or alpha,
    }
end

-- "top colour -> bottom colour", matching CSS linear-gradient(180deg, ...) direction
-- and the "#1c2436 -> #0b0f18" notation.
local function Gradient(hexFrom, hexTo, alpha)
    return { from = Color(hexFrom, alpha), to = Color(hexTo, alpha) }
end

-- Minimal's single accent token defaults to the player's class colour (a single accent
-- token defaulting to the player's class colour) -- never
-- Spotify green, which CLAUDE.md "What not to do" rules out as a default
-- anywhere. UnitClass/RAID_CLASS_COLORS are real WoW globals this headless
-- harness does not stub, so the whole lookup runs under one pcall: on any
-- client (or test run) where they are not yet populated, this deterministically
-- falls back to FALLBACK_ACCENT rather than erroring.
local FALLBACK_ACCENT = Color("#6e9bd1")

local function ResolveClassAccent()
    local ok, color = pcall(function()
        local _, classFile = UnitClass("player")
        local info = RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile]
        if not info or type(info.r) ~= "number" then
            error("no class colour available", 0)
        end
        return { r = info.r, g = info.g, b = info.b, a = 1 }
    end)

    if ok and color then
        return color
    end

    return FALLBACK_ACCENT
end

-- Minimal's class accent is resolved once at file load and persisted
-- account-wide, so saving Minimal on one class and logging in another would
-- give the wrong colour. The file-load-time bake
-- above (PRESETS.minimal, further down) is actually fine on its own --
-- every login reloads this whole file fresh for whichever character just
-- logged in, so it always starts out resolved for the RIGHT class. The
-- real bug is downstream: Serialize() bakes Current()'s resolved colour
-- into the exported theme string as a plain literal, same as every other
-- token, and WoWifyThemes (the SavedVariable PersistTheme/RestoreSavedTheme
-- round-trip through) is account-wide, not per-character -- so persisting
-- Minimal on a Warrior bakes Warrior-red into the string, and restoring
-- that SAME string on a Mage paints the Mage's player window Warrior-red.
--
-- Fix (the "classcolor sentinel" option -- chosen over "resolve lazily in
-- Current()" because the lazy option alone does not help here: Current()
-- already prefers an override when one exists, and Deserialize's own job
-- IS to set one for every token the string carries, so a literal override
-- would still win over a merely-lazier preset fallback): these three
-- tokens, ONLY while the Minimal preset is active and ONLY when nothing
-- has explicitly overridden them, serialize as the literal string
-- "classcolor" instead of a baked colour (Serialize, below) and decode
-- back into CLASS_COLOR_OVERRIDE -- a private, distinct-identity marker
-- (same technique as State.lua's own CLEAR sentinel) -- rather than a
-- literal colour (DecodeValue, below). Current() then resolves THAT
-- marker fresh, every call, through ResolveClassAccent() -- so restoring
-- a Minimal theme string always paints with whoever is CURRENTLY logged
-- in, never whoever was logged in when the string was written. A
-- deliberate per-token edit (ns.Themes.Set("textAccent", ...) while on
-- Minimal) still overrides normally with a real colour -- the sentinel
-- only ever stands in for "this token was never specifically touched."
local CLASS_COLOR_SENTINEL_STRING = "classcolor"
local CLASS_COLOR_OVERRIDE = {}
local CLASS_DERIVED_MINIMAL_TOKENS = { textAccent = true, buttonIconOn = true, barFill = true }

-- The live, freshly-resolved value for a class-derived token of the given
-- schema kind -- color tokens (textAccent, buttonIconOn) get the accent
-- colour itself; the one gradient token (barFill) gets it as a flat
-- gradient, matching PRESETS.minimal's own `{ from = accent, to = accent }`
-- construction below.
local function ClassDerivedValue(desc)
    local accent = ResolveClassAccent()
    if desc.kind == "gradient" then
        return { from = accent, to = accent }
    end
    return accent
end

-- Safe, locale-correct font path for every preset (verified by direct
-- source read of GameFonts.xml): Blizzard
-- does not hardcode one font file -- it sets the global STANDARD_TEXT_FONT
-- per GetLocale() at load (Fonts\2002.TTF for koKR, Fonts\FRIZQT__.TTF for
-- enUS, etc). Hardcoding a Latin TTF path here would silently lose glyphs
-- for CJK/Cyrillic locales. STANDARD_TEXT_FONT is not
-- stubbed by tests/wowstub.lua, so it reads as nil (never an error) under
-- the headless harness and falls back to the literal enUS path below --
-- deterministic in tests, locale-correct in game.
local function ResolveFontFace()
    return _G.STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
end

-- Verified real statusbar fill texture: Interface\TargetingFrame\
-- UI-TargetingFrame-BarFill, the same file GameTooltip's own health bar
-- uses on Forever. Used for every preset's barTexture, tinted per-theme by
-- barFill -- deliberately not a guessed path like "WHITE8x8", which that
-- same research doc flags as never confirmed live in this client's tree.
local BAR_TEXTURE = "Interface\\TargetingFrame\\UI-TargetingFrame-BarFill"

-- ============================================================================
-- Schema
-- ============================================================================

local ENUM_PANEL_STYLE = { ["nineslice-dialog"] = true, ["nineslice-tooltip"] = true, backdrop = true, flat = true }
local ENUM_HEADER_STYLE = { plate = true, bar = true, none = true }
local ENUM_BUTTON_STYLE = { native = true, flat = true }
-- Divider rendering is binary for v1 -- every divider
-- (tab strip underline, list-row separator) is a plain 1px line in all
-- three themes; "none" is here for a future bare-bones theme. Widgets can
-- use Blizzard's verified "Options_HorizontalDivider" atlas when
-- dividerStyle == "line".
local ENUM_DIVIDER_STYLE = { line = true, none = true }

local SCHEMA = {
    panelStyle    = { kind = "enum", values = ENUM_PANEL_STYLE },
    panelBg       = { kind = "gradient" },
    panelBorder   = { kind = "color" },
    panelInset    = { kind = "size" },
    headerStyle   = { kind = "enum", values = ENUM_HEADER_STYLE },
    headerBg      = { kind = "gradient" },
    headerBorder  = { kind = "color" },
    textTitle     = { kind = "color" },
    textBody      = { kind = "color" },
    textMuted     = { kind = "color" },
    textAccent    = { kind = "color" },
    fontFace      = { kind = "string" },
    fontSizeTitle = { kind = "size" },
    fontSizeBody  = { kind = "size" },
    fontSizeSmall = { kind = "size" },
    buttonStyle   = { kind = "enum", values = ENUM_BUTTON_STYLE },
    buttonIcon    = { kind = "color" },
    buttonIconDim = { kind = "color" },
    buttonIconOn  = { kind = "color" },
    buttonBg      = { kind = "gradient" },
    buttonBorder  = { kind = "color" },
    barTexture    = { kind = "string" },
    barFill       = { kind = "gradient" },
    barBg         = { kind = "color" },
    barBorder     = { kind = "color" },
    artBorder     = { kind = "color" },
    rowHover      = { kind = "color" },
    rowDivider    = { kind = "color" },
    baseBg        = { kind = "color" },
    surfaceRaised = { kind = "color" },
    dividerStyle  = { kind = "enum", values = ENUM_DIVIDER_STYLE },
    spacing       = { kind = "size" },
    padding       = { kind = "size" },
}

-- Deterministic iteration order for serialisation, independent of Lua's
-- unspecified table/hash order -- alphabetical, built once from SCHEMA so
-- adding a token never requires remembering to update a second list.
local TOKEN_ORDER = {}
for token in pairs(SCHEMA) do
    table.insert(TOKEN_ORDER, token)
end
table.sort(TOKEN_ORDER)

-- Layout metrics (spacing/padding/font sizes) are deliberately the same
-- across all three presets: one set of layouts
-- (compact/standard/expanded) is shared across every theme, and only the skin
-- (colour, texture, panel/button/header style) changes between them. Px
-- values follow the standard layout (title 15px, artist/body 12px, times/labels
-- 10px).
--
-- panelInset is the ONE exception, deliberately NOT in this shared table:
-- UI/Widgets.lua's CreatePanel insets a content region by
-- exactly this many pixels on every side, and the inset differs per
-- panelStyle, so it belongs in the theme/widget
-- layer. A single shared value (6, the original guess here) visibly
-- undershot nineslice-dialog's real decorative border -- confirmed in the
-- UIForever simulator: with panelInset = 6, the volume row's
-- "Vol"/percentage text and the elapsed-time label rendered partly UNDER
-- Azeroth's gold corner/edge art. Each preset below now carries its own panelInset, sized to clear
-- that PRESET's own panelStyle's real border art (measured by increasing
-- the value and re-screenshotting until the border no longer overlapped
-- any content).
local LAYOUT = {
    spacing = 8,
    padding = 10,
    fontSizeTitle = 15,
    fontSizeBody = 12,
    fontSizeSmall = 10,
}

local FONT_FACE = ResolveFontFace()

-- ============================================================================
-- Presets
-- ============================================================================

local PRESETS = {}

-- Azeroth -- the accepted default (CLAUDE.md: "Azeroth v3 is the default
-- look"). Every colour below is the design's hex value verbatim, converted
-- with Color()/Gradient() to keep full float precision. panelStyle
-- "nineslice-dialog" matches Forever's native gold DialogTemplate corners
-- ("Dialog" /
-- UI-Frame-DiamondMetal-Corner* -- verified by source read, not guessed).
--
-- Tokens with no explicit design value (headerBorder,
-- buttonIconOn, barBorder) are derived from the ones that have one, documented
-- at each assignment below; this is a design-data call, not
-- a WoW API fact, so there is nothing to verify.
do
    local textAccent = Color("#ffd100")

    PRESETS.azeroth = {
        panelStyle = "nineslice-dialog",
        panelBg = Gradient("#121a2a", "#070910"),
        panelBorder = Color("#8f7640"),
        -- "Dialog"'s ornate gold CORNER art (the diamond-shaped corner
        -- ornaments) is visibly bigger than its plain edge strips --
        -- measured in the UIForever simulator across two
        -- rounds: 6px (this file's old shared LAYOUT.panelInset) left the
        -- volume row's "Vol"/percentage text sitting under the corner art;
        -- 16 cleared the plain left/right edges fine (the progress bar, well
        -- away from any corner, had a clean gap) but the volume row -- which
        -- sits right at the bottom-left/right CORNERS, not the plain edge --
        -- still touched them, because the corner ornament's footprint is
        -- bigger than the edge's. 24 clears the corners too.
        panelInset = 24,

        headerStyle = "plate",
        headerBg = Gradient("#1b2436", "#0d1220"),
        headerBorder = Color("#8f7640"), -- same gold rim as panelBorder; no separate value given.

        textTitle = textAccent, -- textAccent and textTitle are both #ffd100 -- the same colour.
        textBody = Color("#e4dcc6"),
        textMuted = Color("#9c9480"),
        textAccent = textAccent,

        fontFace = FONT_FACE,
        fontSizeTitle = LAYOUT.fontSizeTitle,
        fontSizeBody = LAYOUT.fontSizeBody,
        fontSizeSmall = LAYOUT.fontSizeSmall,

        buttonStyle = "native",
        buttonIcon = Color("#cdbf9a"),
        buttonIconDim = Color("#6f6855"),
        buttonIconOn = textAccent, -- toggle-on state (shuffle/repeat/like) highlights with the accent.
        buttonBg = Gradient("#1c2436", "#0b0f18"),
        buttonBorder = Color("#6f5a2a"),

        barTexture = BAR_TEXTURE,
        barFill = Gradient("#d8b45a", "#a07c2c"),
        barBg = Color("#07090e"),
        barBorder = Color("#6f5a2a"), -- same as buttonBorder; no separate value given.

        artBorder = Color("#7a6436"),
        -- List rows: the accent at a low alpha lifts a row under the cursor off
        -- the dark panel, and the panel's gold rim, thinned, divides the rows.
        rowHover = Color("#ffd100", 0.09),
        rowDivider = Color("#8f7640", 0.35),
        -- The large window's backdrop and the surface raised above it.
        baseBg = Color("#05070c"),
        surfaceRaised = Color("#1b2436"),
        dividerStyle = "line",
        spacing = LAYOUT.spacing,
        padding = LAYOUT.padding,
    }
end

-- Parchment -- quest-log paper with dark red accents. The original design
-- gives no explicit hex for this preset, unlike Azeroth, so the colours
-- below follow its look. panelStyle "nineslice-tooltip" is a design call: the
-- design's simple 2px border + flat fill (no corner ornaments) matches
-- Forever's real Tooltip-NineSlice layout far better than the ornate
-- Dialog corners Azeroth uses ("Tooltip-style thin
-- border"). Not given verbatim anywhere.
do
    local textAccent = Color("#6b1f0e")

    PRESETS.parchment = {
        panelStyle = "nineslice-tooltip",
        panelBg = Gradient("#efe2c2", "#dcc89a"),
        panelBorder = Color("#6f5222"),
        -- TooltipDefaultLayout's border art is much thinner than Dialog's
        -- (the whole reason the compact layout swaps to it) -- 10
        -- clears it with room matching the original 10/12px padding.
        panelInset = 10,

        -- DELIBERATE DEVIATION from the original design, which gives this
        -- theme no header element at all: the "Now playing" header
        -- is wanted on every theme, not just Azeroth. Do not "fix" this
        -- back to "none" to match the original design. A user who wants the
        -- headerless look still has it -- headerStyle is a user-editable
        -- enum token, and "none" is one of its values.
        headerStyle = "plate",
        -- The plate needs to read as its own surface rather than vanish
        -- into the panel, so it reuses the design's OWN button surface
        -- (the button's radial, approximated as a 2-stop gradient exactly as
        -- buttonBg below does) instead of mirroring panelBg. Nothing new is
        -- invented: the plate is simply the same material as the controls.
        headerBg = Gradient("#f3e6c5", "#c9ad73"),
        headerBorder = Color("#6f5222"), -- the same brown rim as panelBorder and .pa .btn.

        textTitle = textAccent, -- .pa .title { color: #6b1f0e }
        textBody = Color("#3a2a10"), -- .pa base colour
        textMuted = Color("#6a5630"), -- .pa .times
        textAccent = textAccent,

        fontFace = FONT_FACE,
        fontSizeTitle = LAYOUT.fontSizeTitle,
        fontSizeBody = LAYOUT.fontSizeBody,
        fontSizeSmall = LAYOUT.fontSizeSmall,

        buttonStyle = "native", -- .pa .btn is a rounded native-shaped button, same family as Azeroth's.
        buttonIcon = Color("#3a2a10"), -- .pa .btn { color: #3a2a10 }
        buttonIconDim = Color("#9a8660"), -- .pa .btn.dim
        buttonIconOn = textAccent,
        buttonBg = Gradient("#f3e6c5", "#c9ad73"), -- .pa .btn's radial approximated as a 2-stop gradient.
        buttonBorder = Color("#6f5222"), -- .pa .btn border, same as panelBorder.

        barTexture = BAR_TEXTURE,
        barFill = Gradient("#9a2a12", "#6b1a0a"), -- .pa .bar .fill
        barBg = Color("#c8b283"), -- .pa .bar background
        barBorder = Color("#6f5222"),

        artBorder = Color("#6f5222"),
        -- Dark red accent on paper: light tints would vanish on the parchment.
        rowHover = Color("#6b1f0e", 0.10),
        rowDivider = Color("#6f5222", 0.35),
        baseBg = Color("#c9ad73"),
        surfaceRaised = Color("#e6d5ab"),
        dividerStyle = "line",
        spacing = LAYOUT.spacing,
        padding = LAYOUT.padding,
    }
end

-- Minimal -- ElvUI-friendly flat dark backdrop, 1px black border, sans-
-- serif-leaning font, one accent colour. Colours come from the original
-- design, except the accent: the design's #1db954 is literally
-- Spotify green, which CLAUDE.md rules out as a default, so the accent
-- instead defaults to the player's class colour. flat
-- tokens (panelBg/buttonBg) are modelled as a gradient whose two stops are
-- the same colour, so every preset shares one shape per the schema.
do
    local accent = ResolveClassAccent()

    PRESETS.minimal = {
        panelStyle = "flat",
        panelBg = Gradient("#1a1a1a", "#1a1a1a"),
        panelBorder = Color("#000000"),
        -- "flat"'s border is a plain 1px line drawn from panelBorder (no
        -- ornate art to clear at all) -- this is just the design's own
        -- padding (9/10px), not a border-thickness measurement like the
        -- other two.
        panelInset = 9,

        -- Same deliberate deviation as Parchment above:
        -- the original design has no header here, and it now gets one
        -- anyway. "none" is still a value of this token for anyone who
        -- wants the bare look back.
        headerStyle = "plate",
        headerBg = Gradient("#242424", "#242424"), -- the button surface, flat like every Minimal fill.
        -- NOT #000000 like panelBorder: the side bars run across a #1a1a1a
        -- panel, and black-on-near-black reads as a gap rather than a line.
        -- #2a2a2a is the design's own subtle raised-edge colour (an
        -- "inset 0 0 0 1px #2a2a2a" in CSS terms), which is exactly this job.
        headerBorder = Color("#2a2a2a"),

        textTitle = Color("#ffffff"), -- .mn .title
        textBody = Color("#d5d5d5"), -- .mn base colour
        textMuted = Color("#7e7e7e"), -- .mn .times
        textAccent = accent,

        fontFace = FONT_FACE,
        fontSizeTitle = LAYOUT.fontSizeTitle,
        fontSizeBody = LAYOUT.fontSizeBody,
        fontSizeSmall = LAYOUT.fontSizeSmall,

        buttonStyle = "flat",
        buttonIcon = Color("#dddddd"), -- .mn .btn
        buttonIconDim = Color("#666666"), -- .mn .btn.dim
        buttonIconOn = accent,
        buttonBg = Gradient("#242424", "#242424"), -- .mn .btn background, flat
        buttonBorder = Color("#000000"),

        barTexture = BAR_TEXTURE,
        barFill = { from = accent, to = accent }, -- flat fill in the player's class colour.
        barBg = Color("#0c0c0c"), -- .mn .bar background
        barBorder = Color("#000000"),

        artBorder = Color("#000000"),
        -- Minimal's panel border is black on near-black, so white at a low
        -- alpha does both jobs here.
        rowHover = Color("#ffffff", 0.08),
        rowDivider = Color("#ffffff", 0.10),
        baseBg = Color("#000000"),
        surfaceRaised = Color("#242424"),
        dividerStyle = "line",
        spacing = LAYOUT.spacing,
        padding = LAYOUT.padding,
    }
end

-- ============================================================================
-- Validation -- the single source of truth both Set()/ResetToken() (a live
-- Lua value) and Deserialize() (a value parsed out of a theme string) check
-- a candidate against. "Validate before applying, always."
-- ============================================================================

local function IsFiniteNumber(n)
    return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge
end

local function IsUnitComponent(n)
    return IsFiniteNumber(n) and n >= 0 and n <= 1
end

local function ValidateColor(value)
    return type(value) == "table"
        and IsUnitComponent(value.r)
        and IsUnitComponent(value.g)
        and IsUnitComponent(value.b)
        and IsUnitComponent(value.a)
end

local function ValidateGradient(value)
    return type(value) == "table"
        and ValidateColor(value.from)
        and ValidateColor(value.to)
end

-- fontFace/barTexture are resource identifiers (a font or texture path),
-- not free user text -- restricted to a safe charset so a value can never
-- collide with one of the theme-string format's own delimiter characters
-- (";", "=", ":", ">", "|", all deliberately excluded here). See
-- Serialize()/Deserialize() below.
local SAFE_STRING_PATTERN = "^[%w_%-%.\\/]+$"

local function ValidateString(value)
    return type(value) == "string" and value ~= "" and value:match(SAFE_STRING_PATTERN) ~= nil
end

local function ValidateSize(value)
    return IsFiniteNumber(value) and value > 0
end

local function ValidateEnum(desc, value)
    return type(value) == "string" and desc.values[value] == true
end

local function ValidateValue(desc, value)
    if desc.kind == "color" then
        return ValidateColor(value)
    elseif desc.kind == "gradient" then
        return ValidateGradient(value)
    elseif desc.kind == "enum" then
        return ValidateEnum(desc, value)
    elseif desc.kind == "size" then
        return ValidateSize(value)
    elseif desc.kind == "string" then
        return ValidateString(value)
    end
    return false
end

-- ============================================================================
-- Theme-string format: "WoWify1:<base64 of a deterministic key=value;...
-- serialisation, with a trailing |<checksum>>". Colour components are
-- joined with ":" (never ","), and gradient halves with ">" -- not comma,
-- because string.format("%.6g", ...)'s decimal point character is
-- locale-dependent (some locales render it as ",") and a field separator
-- must never collide with a value it contains. "," is accordingly not a
-- reserved character and is free for any future token shape.
--
-- Never loadstring, never setfenv, never anything that executes content
-- from the string: Base64Decode below only ever produces a plain Lua
-- string (bytes), which is then split on plain delimiters and handed to
-- tonumber()/direct string comparison -- there is no path from this string
-- to Lua code running.
-- ============================================================================

local THEME_STRING_PREFIX = "WoWify1:"

-- "%.17g" (full double precision)
-- made a serialized Azeroth theme code 2204 bytes (measured); "%.6g" (6
-- significant digits) brings the same string down to 1360 bytes (measured,
-- ~38% smaller) -- still well over the 255-char chat paste cap even with
-- the channel this addon actually uses (the Settings panel's own EditBox,
-- not chat), but meaningfully more pasteable, and still lossless for what
-- this file ever stores here: colour components are bytes divided by 255
-- (needing roughly 1/255 ~= 0.0039 precision to round-trip to the exact
-- same byte -- 6 significant digits is ~4 orders of magnitude more precise
-- than that) and size tokens are small pixel integers (panelInset/spacing/
-- padding/fontSize* -- none anywhere near 6 significant digits). Pins to
-- the EXACT decimal string a float formats to, not its bit pattern, so a
-- round-tripped colour is no longer bit-identical to the original -- see
-- Settings.lua's own ColorValuesEqual (and this file's test-only
-- COLOR_EPSILON in tests/themes_spec.lua) for the tolerance-based
-- comparison that follows from this everywhere a restored colour is
-- compared against a literal preset value.
local function FormatNumber(n)
    return ("%.6g"):format(n)
end

local function EncodeColor(value)
    return table.concat({
        FormatNumber(value.r), FormatNumber(value.g),
        FormatNumber(value.b), FormatNumber(value.a),
    }, ":")
end

local function EncodeValue(desc, value)
    if desc.kind == "color" then
        return EncodeColor(value)
    elseif desc.kind == "gradient" then
        return EncodeColor(value.from) .. ">" .. EncodeColor(value.to)
    elseif desc.kind == "size" then
        return FormatNumber(value)
    else -- enum, string -- already restricted to a safe charset by ValidateValue.
        return value
    end
end

-- Splits `s` on single-character separator `sep` (not a Lua pattern magic
-- character -- only ";", "=", ":", ">" are ever used, none of which are),
-- including empty fields, so a malformed/truncated "a::b" or "a:" is
-- visible as a wrong field count rather than silently dropped.
local function SplitFields(s, sep)
    local fields = {}
    for field in (s .. sep):gmatch("([^" .. sep .. "]*)" .. sep) do
        table.insert(fields, field)
    end
    return fields
end

local function DecodeColor(str)
    local fields = SplitFields(str, ":")
    if #fields ~= 4 then
        return nil
    end

    local r, g, b, a = tonumber(fields[1]), tonumber(fields[2]), tonumber(fields[3]), tonumber(fields[4])
    if r == nil or g == nil or b == nil or a == nil then
        return nil
    end

    return { r = r, g = g, b = b, a = a }
end

-- Parses `str` into a kind-shaped Lua value (or nil on any structural
-- failure: wrong field count, non-numeric component, missing separator),
-- then validates it against the exact same schema validator Set() uses.
-- Returns ok, value -- value is only meaningful when ok is true.
local function DecodeValue(desc, str)
    -- Class-colour sentinel: recognised
    -- for color/gradient kinds only -- the only kinds a class-derived
    -- token can ever be (see CLASS_DERIVED_MINIMAL_TOKENS above) -- so an
    -- enum/size/string token whose literal text happens to read
    -- "classcolor" is never misread as this sentinel. Always valid when
    -- recognised: there is nothing to range-check about "resolve this
    -- live," so it skips ValidateValue below entirely rather than needing
    -- a schema-level carve-out for it.
    if str == CLASS_COLOR_SENTINEL_STRING and (desc.kind == "color" or desc.kind == "gradient") then
        return true, CLASS_COLOR_OVERRIDE
    end

    local candidate

    if desc.kind == "color" then
        candidate = DecodeColor(str)
    elseif desc.kind == "gradient" then
        local halves = SplitFields(str, ">")
        if #halves == 2 then
            local from, to = DecodeColor(halves[1]), DecodeColor(halves[2])
            if from and to then
                candidate = { from = from, to = to }
            end
        end
    elseif desc.kind == "size" then
        candidate = tonumber(str)
    else -- enum, string
        candidate = str
    end

    if candidate == nil then
        return false, nil
    end

    if not ValidateValue(desc, candidate) then
        return false, nil
    end

    return true, candidate
end

-- Plain additive/multiplicative hash (no bit library needed -- WoW's Lua
-- 5.1 build does not guarantee one is loaded, and this file deliberately
-- touches no WoW API beyond what a colour needs). Not cryptographic; its
-- only job is to make a truncated or edited payload fail to match so
-- Deserialize rejects it as damaged rather than silently applying half a
-- theme. `% 4294967296` (2^32) keeps every intermediate
-- value an exact integer well under Lua 5.1's 2^53 exact-double range.
local function Checksum(s)
    local h = 0
    for i = 1, #s do
        h = (h * 33 + s:byte(i)) % 4294967296
    end
    return ("%08x"):format(h)
end

-- ---- Base64 (RFC 4648, standard alphabet with "=" padding) -------------
-- Written out here rather than pulled from a library (CLAUDE.md "What not
-- to do": no Ace3/other libraries without a reason) -- base64 is small and
-- this is the only thing in the addon that needs it (a theme string is the
-- only user-pasteable blob WoWify has).

local B64_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local B64_INDEX = {}
for i = 1, #B64_CHARS do
    B64_INDEX[B64_CHARS:sub(i, i)] = i - 1
end

local function Base64Encode(data)
    local chunks = {}
    local len = #data
    local i = 1

    while i <= len do
        local b1, b2, b3 = data:byte(i), data:byte(i + 1), data:byte(i + 2)
        local n = b1 * 65536 + (b2 or 0) * 256 + (b3 or 0)

        local c1 = math.floor(n / 262144) % 64
        local c2 = math.floor(n / 4096) % 64
        local c3 = math.floor(n / 64) % 64
        local c4 = n % 64

        local chunk = B64_CHARS:sub(c1 + 1, c1 + 1) .. B64_CHARS:sub(c2 + 1, c2 + 1)
        chunk = chunk .. (b2 and B64_CHARS:sub(c3 + 1, c3 + 1) or "=")
        chunk = chunk .. (b3 and B64_CHARS:sub(c4 + 1, c4 + 1) or "=")

        table.insert(chunks, chunk)
        i = i + 3
    end

    return table.concat(chunks)
end

-- Returns the decoded byte string, or nil for anything that is not a
-- well-formed base64 blob: wrong length, a character outside the
-- alphabet, or "=" padding anywhere but the final group -- exactly the
-- shapes a truncated clipboard paste produces. Never raises an error, so
-- Deserialize can treat "nil" uniformly as "reject, Current() untouched".
local function Base64Decode(encoded)
    if type(encoded) ~= "string" or #encoded == 0 or (#encoded % 4) ~= 0 then
        return nil
    end

    local bytes = {}
    local i = 1

    while i <= #encoded do
        local c1, c2, c3, c4 = encoded:sub(i, i), encoded:sub(i + 1, i + 1),
            encoded:sub(i + 2, i + 2), encoded:sub(i + 3, i + 3)

        local n1, n2 = B64_INDEX[c1], B64_INDEX[c2]
        if n1 == nil or n2 == nil then
            return nil
        end

        local pad3 = c3 == "="
        local pad4 = c4 == "="
        if pad3 and not pad4 then
            return nil -- "=" can only ever be the last 1 or 2 characters of a group.
        end
        if (pad3 or pad4) and i + 3 ~= #encoded then
            return nil -- padding is only legal in the final group.
        end

        local n3 = pad3 and 0 or B64_INDEX[c3]
        local n4 = pad4 and 0 or B64_INDEX[c4]
        if n3 == nil or n4 == nil then
            return nil
        end

        local n = n1 * 262144 + n2 * 4096 + n3 * 64 + n4
        local b1 = math.floor(n / 65536) % 256
        local b2 = math.floor(n / 256) % 256
        local b3 = n % 256

        table.insert(bytes, string.char(b1))
        if not pad3 then table.insert(bytes, string.char(b2)) end
        if not pad4 then table.insert(bytes, string.char(b3)) end

        i = i + 4
    end

    return table.concat(bytes)
end

-- ============================================================================
-- Public API
-- ============================================================================

local Themes = {}
ns.Themes = Themes

Themes.presets = PRESETS

-- ============================================================================
-- Fonts for every script
-- ============================================================================
-- A single font file has the letters of one script, so a song title in
-- Korean, Chinese, Japanese or Russian drawn with the Latin face shows boxes.
-- The game's own text avoids that with font families: one font object holding
-- a file per alphabet, from which the text's script picks. Themes.SetFont
-- gives a text such a family, made from the theme's face for Latin text and,
-- for the other alphabets, the files the game's own chat font uses (asked of
-- the game, so no file name is assumed here). Where the client cannot do this
-- the theme's face is set alone, as before.

-- UNVERIFIED: the alphabet names, as mainline's font definitions spell them.
-- A name the client does not know is skipped (see MemberFile).
local ALPHABETS = { "roman", "korean", "simplifiedchinese", "traditionalchinese", "russian" }

local families = {} -- "face\nsize\nflags" -> font family, or false when it cannot be made
local familyCount = 0

-- The font file the game's own text uses for an alphabet, or nil.
local function MemberFile(alphabet)
    local base = _G.ChatFontNormal or _G.GameFontNormal
    if not base or type(base.GetFontObjectForAlphabet) ~= "function" then return nil end
    local ok, member = pcall(base.GetFontObjectForAlphabet, base, alphabet)
    if not ok or not member or type(member.GetFont) ~= "function" then return nil end
    local okFile, file = pcall(member.GetFont, member)
    if okFile and type(file) == "string" and file ~= "" then return file end
    return nil
end

-- The font family for a face, size and flags: made once, then reused. Nil
-- when the client has no font families or refuses this one.
local function Family(face, size, flags)
    local create = _G.CreateFontFamily
    if type(create) ~= "function" then return nil end
    local key = face .. "\n" .. tostring(size) .. "\n" .. flags
    local known = families[key]
    if known ~= nil then return known or nil end
    local members = {}
    for _, alphabet in ipairs(ALPHABETS) do
        local file = alphabet == "roman" and face or MemberFile(alphabet)
        if file then
            members[#members + 1] = { alphabet = alphabet, file = file, height = size, flags = flags }
        end
    end
    families[key] = false
    if #members < 2 then return nil end -- only the Latin face: a family adds nothing
    familyCount = familyCount + 1
    -- A font object needs a name of its own; the engine keeps it by that name.
    local ok, family = pcall(create, addonName .. "Font" .. familyCount, members)
    if ok and family then
        families[key] = family
        return family
    end
    return nil
end

-- Themes.SetFont(text, theme, size, flags): gives a FontString or EditBox the
-- theme's font at this size. The text's colour is kept: a font object brings
-- its own, and callers colour their text separately.
function Themes.SetFont(text, theme, size, flags)
    flags = flags or ""
    local family = Family(theme.fontFace, size, flags)
    if not family or type(text.SetFontObject) ~= "function" then
        text:SetFont(theme.fontFace, size, flags)
        return
    end
    local r, g, b, a
    if type(text.GetTextColor) == "function" then r, g, b, a = text:GetTextColor() end
    text:SetFontObject(family)
    if r then text:SetTextColor(r, g, b, a) end
end

local baseTokens = PRESETS.azeroth
local overrides = {}

local subscribers = {}
local nextSubscriberId = 0

-- Returns the resolved token table: every token in the schema, taking the
-- override when one exists, else the active preset's value. A fresh table
-- every call; immutable by convention (same contract as State.Get()) --
-- callers must treat it as read-only and go through Set()/Apply() to
-- change anything.
--
-- Class-colour sentinel: an override of
-- CLASS_COLOR_OVERRIDE (only ever produced by Deserialize decoding the
-- "classcolor" sentinel string -- see DecodeValue's own comment) resolves
-- to the LIVE class accent, recomputed fresh on every single call, rather
-- than a plain stored value -- this is what makes restoring a
-- Minimal-preset theme string always paint with whoever is CURRENTLY
-- logged in, regardless of which character's class was baked into the
-- string when it was written.
function Themes.Current()
    local resolved = {}
    for _, token in ipairs(TOKEN_ORDER) do
        local override = overrides[token]
        if override == CLASS_COLOR_OVERRIDE then
            resolved[token] = ClassDerivedValue(SCHEMA[token])
        elseif override ~= nil then
            resolved[token] = override
        else
            resolved[token] = baseTokens[token]
        end
    end
    return resolved
end

local function NotifySubscribers()
    local current = Themes.Current()
    for _, fn in pairs(subscribers) do
        fn(current)
    end
end

-- Subscribes `fn` to every Apply/Set/ResetToken/successful-Deserialize
-- call; `fn` is invoked with the new Current() table. Returns an
-- unsubscribe function; calling it more than once is harmless.
function Themes.Subscribe(fn)
    nextSubscriberId = nextSubscriberId + 1
    local id = nextSubscriberId
    subscribers[id] = fn

    local unsubscribed = false
    return function()
        if unsubscribed then return end
        unsubscribed = true
        subscribers[id] = nil
    end
end

-- Switches the active preset and clears every per-token override: picking
-- a theme is meant to start from that theme's defaults, not carry over
-- tweaks made to a different one. Returns false (Current() untouched) for
-- an unrecognised name.
function Themes.Apply(name)
    local preset = PRESETS[name]
    if not preset then
        return false
    end

    baseTokens = preset
    overrides = {}
    NotifySubscribers()
    return true
end

-- Validates `value` against token's schema entry before accepting it
-- ("Validate before applying, always") -- an unknown token or a value that
-- fails validation leaves Current() untouched and returns false.
function Themes.Set(token, value)
    local desc = SCHEMA[token]
    if not desc or not ValidateValue(desc, value) then
        return false
    end

    overrides[token] = value
    NotifySubscribers()
    return true
end

-- Clears a single token's override, reverting it to the active preset's
-- value. Returns false (no-op) if the token had no override.
function Themes.ResetToken(token)
    if overrides[token] == nil then
        return false
    end

    overrides[token] = nil
    NotifySubscribers()
    return true
end

function Themes.Serialize()
    local current = Themes.Current()
    local parts = {}
    for _, token in ipairs(TOKEN_ORDER) do
        local encoded
        -- Class-colour sentinel: write
        -- "classcolor" literally, instead of baking Current()'s resolved
        -- colour in, for a token that is (a) class-derived under the
        -- MINIMAL preset specifically and (b) not itself explicitly
        -- overridden -- the exact two conditions under which this value
        -- is "whoever is logged in right now," never a deliberate choice
        -- worth freezing into the string. baseTokens == PRESETS.minimal is
        -- a plain reference-identity check (Apply() always assigns one of
        -- the three PRESETS.* tables directly), the same technique this
        -- file already relies on elsewhere for preset identity.
        if overrides[token] == nil and baseTokens == PRESETS.minimal and CLASS_DERIVED_MINIMAL_TOKENS[token] then
            encoded = CLASS_COLOR_SENTINEL_STRING
        else
            encoded = EncodeValue(SCHEMA[token], current[token])
        end
        table.insert(parts, token .. "=" .. encoded)
    end

    local kv = table.concat(parts, ";")
    local payload = kv .. "|" .. Checksum(kv)
    return THEME_STRING_PREFIX .. Base64Encode(payload)
end

-- Parses `str` into a candidate table, validates every recognised key's
-- value wholly, and only then applies it (as overrides layered on the
-- current theme, matching what Serialize()/round-tripping expects: every
-- token comes back out, so every token ends up overridden). On any
-- failure -- wrong prefix, truncated/corrupt base64, a bad checksum, a
-- structurally malformed entry, or a single recognised key whose value
-- fails its schema check -- returns false, <error string>, and Current()
-- is byte-identical to what it was before the call. An unrecognised key is
-- silently ignored, never a failure (forward compatibility with a theme
-- string exported by a newer WoWify). On success returns true, Current().
function Themes.Deserialize(str)
    if type(str) ~= "string" then
        return false, "Theme codes must be text."
    end

    if str:sub(1, #THEME_STRING_PREFIX) ~= THEME_STRING_PREFIX then
        return false, "This isn't a WoWify theme code, or it's from a version of WoWify this addon doesn't understand."
    end

    local encoded = str:sub(#THEME_STRING_PREFIX + 1)
    local payload = encoded ~= "" and Base64Decode(encoded) or nil
    if not payload then
        return false, "This theme code is incomplete or damaged. Copy the whole code and try again."
    end

    local kv, checksum = payload:match("^(.*)|(%x+)$")
    if not kv or Checksum(kv) ~= checksum then
        return false, "This theme code is incomplete or damaged. Copy the whole code and try again."
    end

    local candidate = {}
    for _, entry in ipairs(SplitFields(kv, ";")) do
        if entry ~= "" then
            local key, valueStr = entry:match("^([^=]+)=(.*)$")
            if not key then
                return false, "This theme code is incomplete or damaged. Copy the whole code and try again."
            end

            local desc = SCHEMA[key]
            if desc then
                local ok, value = DecodeValue(desc, valueStr)
                if not ok then
                    return false, "This theme code contains a value WoWify doesn't recognise."
                end
                candidate[key] = value
            end
            -- else: unknown key, silently ignored.
        end
    end

    for key, value in pairs(candidate) do
        overrides[key] = value
    end

    NotifySubscribers()
    return true, Themes.Current()
end

-- Not part of the documented ns.Themes interface -- exposed solely so
-- tests/themes_spec.lua can construct hostile-but-structurally-valid
-- theme strings (an extra unknown key; a known key with an out-of-range
-- value) without reimplementing this file's base64/checksum format.
Themes._internal = {
    PREFIX = THEME_STRING_PREFIX,
    Base64Encode = Base64Encode,
    Base64Decode = Base64Decode,
    Checksum = Checksum,
}
