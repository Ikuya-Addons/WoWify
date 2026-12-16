-- UI/Widgets.lua -- themed widget primitives built on Blizzard's native
-- templates. Every construction detail in this file was researched
-- against the real Forever source tree rather than guessed, and that includes
-- the finding that UIPanelSquareButton and
-- SharedButtonSmallTemplate do NOT exist on this client; every "native"
-- button below uses the real name, SquareIconButtonTemplate.
--
-- Nothing in this file runs at module-load time beyond defining functions --
-- every WoW API call (CreateFrame templates, NineSliceUtil, GameTooltip, the
-- rest) lives inside a CreateXxx function body, so this file loads cleanly
-- under the headless Lua 5.1 harness (tests/widgets_spec.lua dofiles it to
-- reach the one pure helper, Truncate, without ever calling a constructor).
--
-- Theme discipline (CLAUDE.md: "Theme values are tokens read from
-- UI/Themes.lua, never literals in widget code"): every colour, font,
-- texture path and the three inset tokens (panelInset/spacing/padding) come
-- from ns.Themes.Current() inside each ApplyStyle closure below, never as a
-- literal. Plain structural pixel sizes that are not part of the token
-- schema at all -- a header's own height, an icon's own size, a divider's
-- own thickness -- are ordinary named constants, the same way a native
-- template's own fixed dimensions (SquareIconButtonTemplate's 32x32) are not
-- theme-configurable either.
--
-- Every constructor re-styles itself on a theme change by subscribing to
-- ns.Themes in OnShow and unsubscribing in OnHide (restated
-- per-widget below) via AttachThemeAutoRestyle, which also handles
-- a WoW quirk worth stating once here: OnShow does NOT fire for a frame
-- that is already shown at the moment its script is attached -- only on a
-- later Hide->Show transition. Every widget below is created already shown
-- (CreateFrame's default), so without this, a widget left in that default
-- state would paint once correctly and then never re-subscribe, silently
-- missing every future theme change. AttachThemeAutoRestyle treats "already
-- shown when attached" as equivalent to an OnShow and subscribes
-- immediately in that case too.

local _, ns = ...

local Widgets = {}
ns.Widgets = Widgets

-- ============================================================================
-- Pure helpers (headlessly tested -- tests/widgets_spec.lua)
-- ============================================================================

-- ASCII ellipsis, not the single "…" glyph: guaranteed glyph coverage on
-- every font this addon ships, including a non-Latin locale's fallback font
-- (see UI/Themes.lua's own ResolveFontFace comment on why this addon never
-- assumes a Latin-only font has every glyph).
local ELLIPSIS = "..."

-- Number of continuation bytes following a UTF-8 lead byte (0 for a plain
-- ASCII byte). Used only to find safe cut points -- this file never
-- validates UTF-8 correctness of its input, only avoids splitting it.
local function Utf8ExtraBytes(byte)
    if byte >= 0xF0 then
        return 3
    elseif byte >= 0xE0 then
        return 2
    elseif byte >= 0xC0 then
        return 1
    else
        return 0
    end
end

-- Returns an array of byte offsets where each UTF-8 codepoint begins, plus a
-- trailing sentinel equal to #s + 1. (#boundaries - 1) is the codepoint
-- count; text:sub(1, boundaries[k + 1] - 1) is always exactly the first k
-- whole codepoints, never a partial one (CJK text must
-- never be cut mid-character).
local function Utf8Boundaries(s)
    local boundaries = { 1 }
    local i = 1
    local len = #s

    while i <= len do
        i = i + 1 + Utf8ExtraBytes(s:byte(i))
        boundaries[#boundaries + 1] = i
    end

    return boundaries
end

-- ns.Widgets.Truncate(text, maxWidth, fontString) -> truncated, wasTruncated
--
-- Ellipsises `text` to fit `maxWidth`, measured with the client's own
-- fontString:GetStringWidth() (rather than
-- counting characters) --
-- never splitting a multi-byte UTF-8 character. `fontString` only needs to
-- duck-type :SetText(text) and :GetStringWidth() -> number; in production
-- this is always the label's own FontString (CreateLabel below), in tests
-- it is a lightweight fake (tests/widgets_spec.lua's FakeFontString).
--
-- A nil/zero/negative maxWidth, or a fontString missing either method,
-- returns the input completely unchanged and never touches fontString at
-- all -- a disconnected/unsized label must never error just because no
-- layout pass has given it a real width yet (no data source and
-- not-yet-laid-out widgets are the normal case here, not an edge case).
function Widgets.Truncate(text, maxWidth, fontString)
    if type(text) ~= "string" then
        return text, false
    end

    if maxWidth == nil or maxWidth <= 0 then
        return text, false
    end

    if type(fontString) ~= "table"
        or type(fontString.SetText) ~= "function"
        or type(fontString.GetStringWidth) ~= "function"
    then
        return text, false
    end

    fontString:SetText(text)
    if fontString:GetStringWidth() <= maxWidth then
        return text, false
    end

    local boundaries = Utf8Boundaries(text)
    local charCount = #boundaries - 1

    -- Walk backward one whole codepoint at a time -- the first (and
    -- therefore longest) "<prefix>..." that fits wins. k = 0 tries just the
    -- ellipsis alone with no characters of the original text at all.
    for k = charCount - 1, 0, -1 do
        local prefix = text:sub(1, boundaries[k + 1] - 1)
        local candidate = prefix .. ELLIPSIS
        fontString:SetText(candidate)
        if fontString:GetStringWidth() <= maxWidth then
            return candidate, true
        end
    end

    -- Nothing fit, not even the bare ellipsis. There is nothing smaller to
    -- try; report truncated and hand back the ellipsis rather than "".
    fontString:SetText(ELLIPSIS)
    return ELLIPSIS, true
end

-- ns.Widgets.ResolveIndeterminateAction(wasIndeterminate, wasStatic,
-- isIndeterminate, isStatic) -> "none" | "determinate" | "static" | "animate"
--
-- The actual lifecycle decision of
-- CreateStatusBar's bar:SetIndeterminate, pulled out into a pure function,
-- same split every other UI file already uses
-- (Player.ComputeControlState, Panes.List.ShouldRebuild, etc.) --
-- CreateStatusBar's own closure just executes whatever this says, it
-- decides nothing itself. Two bugs lived in this one decision:
--   1. SetIndeterminate used to unconditionally call
--      StartIndeterminateAnimation on every call, even with the exact same
--      value as before -- RenderSnapshot calls bar:SetProgress(nil) (->
--      SetIndeterminate(true)) on every state tick for an unknown-duration
--      source, so a live stream's bounce animation reset to offset 0 and
--      restarted once a second instead of continuing to bounce. "none"
--      covers this: no change at all means touch nothing.
--   2. There was only one indeterminate look (an animated bounce), used
--      even while disconnected -- the NORMAL state today, not a
--      brief "still loading" moment -- which meant a 20Hz ticker ran the
--      entire time the player sat open with no data source, animating
--      "still working" while nothing was. "static" is the second
--      indeterminate look this introduces for exactly that case: dimmed,
--      parked, no ticker.
function Widgets.ResolveIndeterminateAction(wasIndeterminate, wasStatic, isIndeterminate, isStatic)
    wasIndeterminate = wasIndeterminate and true or false
    wasStatic = wasStatic and true or false
    isIndeterminate = isIndeterminate and true or false
    isStatic = isStatic and true or false

    if wasIndeterminate == isIndeterminate and wasStatic == isStatic then
        return "none"
    end
    if not isIndeterminate then
        return "determinate"
    end
    if isStatic then
        return "static"
    end
    return "animate"
end

-- ns.Widgets.NewSeekPress() -- the status bar's press state, pure so it can be
-- tested: Begin() on mouse down, Move() while dragging (true only during a
-- press, so a stray OnUpdate after a hide changes nothing), End() on release
-- (true exactly once per press: that is when onSeekRelease fires), Abort()
-- when the bar is hidden or stops being seekable (ends the press silently).
function Widgets.NewSeekPress()
    local active = false
    local press = {}
    function press.Begin() active = true end
    function press.IsActive() return active end
    function press.Move() return active end
    function press.Abort() active = false end
    function press.End()
        local was = active
        active = false
        return was
    end
    return press
end

-- ============================================================================
-- Shared internals (frame assembly -- never exercised by the headless
-- harness; verified in the UIForever simulator)
-- ============================================================================

-- Paints `texture` top-to-bottom with a {from, to} gradient token, matching
-- CSS linear-gradient(180deg, ...) direction and UI/Themes.lua's
-- own Gradient() helper convention ("top colour -> bottom colour").
-- Texture:SetGradient(orientation, minColor, maxColor) is verified present
-- on Forever (SimpleTextureBaseAPIDocumentation.lua).
--
-- THE SetColorTexture CALL BELOW IS LOAD-BEARING -- do not remove it.
-- SetGradient does not fill anything by itself: it modulates whatever the
-- texture already draws. A Texture that was never given a file, an atlas
-- or a colour draws nothing, so SetGradient on a bare CreateTexture()
-- result is a silent no-op -- no Lua error, no "missing texture" square,
-- just a fully transparent region.
--
-- That one missing line was the single biggest visual defect in the first
-- in-game build (user screenshots, 2026-11-23): EVERY panelBg, headerBg
-- and buttonBg in every theme was a no-op, so the player window, its
-- title plate and its flat buttons were all transparent and the game
-- world showed through them. Parchment was the worst casualty -- its
-- dark-red-on-cream text was being drawn over dark terrain rather than
-- over its own parchment fill, which is exactly the "hard to read" the
-- user reported. Everything painted through PaintColor (SetColorTexture,
-- below) rendered correctly throughout, which is why the progress and
-- volume TRACKS were visible while the panel containing them was not.
--
-- Orientation: for "VERTICAL", minColor is the BOTTOM stop and maxColor
-- the TOP one, so the token's `from` (top, per the Gradient() convention
-- above) is passed as maxColor. Confirmed in the UIForever simulator with
-- a deliberately asymmetric test gradient, not inferred from the names.
local function PaintGradient(texture, gradientToken)
    texture:SetColorTexture(1, 1, 1, 1)
    texture:SetGradient("VERTICAL", gradientToken.to, gradientToken.from)
end

-- ============================================================================
-- Hairlines -- lines whose thickness is a whole number of SCREEN pixels.
--
-- A border set to "1" is one UI unit, and a UI unit is only a screen pixel
-- at an effective scale of exactly 768 / screen height. At any other UI
-- scale, or once the player is scaled, one unit is a fraction of a pixel and
-- the client draws some edges and drops others (in-game, 2026-12-12: button
-- and cover-art outlines cut off). A hairline's thickness is instead
-- recomputed from its own effective scale, so it is always at least one
-- whole pixel. Widgets.RefreshHairlines() must run whenever that scale can
-- have changed (the player's scale, the UI scale, the display size).
-- ============================================================================

-- Pure: `units` wide at 1:1, as UI units for a region at `effectiveScale` on
-- a screen `screenHeight` pixels tall. Rounds to whole pixels, never below
-- one. Returns `units` unchanged when either input is unusable.
function Widgets.HairlineSize(units, effectiveScale, screenHeight)
    if type(effectiveScale) ~= "number" or type(screenHeight) ~= "number"
        or effectiveScale <= 0 or screenHeight <= 0 then
        return units
    end
    local pixel = (768 / screenHeight) / effectiveScale -- one screen pixel, in UI units
    local pixels = math.floor(units / pixel + 0.5)
    if pixels < 1 then pixels = 1 end
    return pixels * pixel
end

local hairlines = setmetatable({}, { __mode = "k" }) -- texture -> { axis, units }

local function ApplyHairline(texture, spec)
    local height
    if GetPhysicalScreenSize then
        local _, h = GetPhysicalScreenSize()
        height = h
    end
    local scale = texture.GetEffectiveScale and texture:GetEffectiveScale() or nil
    local size = Widgets.HairlineSize(spec.units, scale, height)
    if spec.axis == "h" then texture:SetHeight(size) else texture:SetWidth(size) end
end

-- axis "h": a horizontal line (its height is the thickness); "w": vertical.
function Widgets.SetHairline(texture, axis, units)
    local spec = { axis = axis, units = units or 1 }
    hairlines[texture] = spec
    ApplyHairline(texture, spec)
end

function Widgets.RefreshHairlines()
    for texture, spec in pairs(hairlines) do
        ApplyHairline(texture, spec)
    end
end

-- The width of a font string's whole text on one line. Clears any width set on
-- it first, so the measure is of the text and not of the old box.
function Widgets.NaturalTextWidth(fontString)
    fontString:SetWidth(0)
    local measure = fontString.GetUnboundedStringWidth or fontString.GetStringWidth
    local width = measure(fontString)
    return type(width) == "number" and width or 0
end


-- Flat colour fill/line -- SetColorTexture needs no file at all, so there
-- is nothing here to get wrong about a guessed texture path (the facts
-- sheet deliberately avoided guessing e.g. a plain WHITE8X8 divider for
-- exactly this reason; this file follows that same caution for every
-- hand-drawn line/border it needs).
local function PaintColor(texture, colorToken)
    texture:SetColorTexture(colorToken.r, colorToken.g, colorToken.b, colorToken.a)
end

-- A freshly created FontString has no font at all -- calling :SetText() before any
-- :SetFont() throws "FontString:SetText(): Font not set" (found live in the UIForever
-- simulator). Every FontString below gets this placeholder font immediately on creation, before anything else
-- touches it, using whatever theme is current -- ApplyStyle then re-confirms or
-- replaces it on every real style pass. This also covers the case where the active
-- theme's headerStyle/etc. makes a widget start invisible: ApplyStyle's own font-
-- setting line can be skipped in that branch, so the font must already be safe before
-- ApplyStyle ever runs at all.
local function SetPlaceholderFont(fontString)
    local theme = ns.Themes.Current()
    ns.Themes.SetFont(fontString, theme, theme.fontSizeSmall, "")
end

-- Wires `frame` to re-run `applyStyle(theme)` on every theme change while
-- shown, and to stop while hidden (each widget
-- re-styles itself on a theme change by subscribing in OnShow and
-- unsubscribing in OnHide), plus the "already shown at attach time" fix
-- explained in this file's header comment. `extraOnShow`/`extraOnHide`, if
-- given, run alongside the subscribe/unsubscribe for widgets that also own
-- a ticker or other per-visibility resource (CreateStatusBar's
-- indeterminate animation).
--
-- The bootstrap check below reads
-- frame:IsVisible() (effective, ancestor-aware), not frame:IsShown() (the
-- frame's own flag only, true by default regardless of any hidden parent).
-- UI/Player.lua builds the player window's children while the window itself is
-- still hidden -- IsShown() is true for every one of those children the
-- instant they're created (CreateFrame's own default), no OnShow ever
-- fires to correct that because the child was never itself Hidden, and the
-- widget would hold a live theme subscription against a window nobody can
-- see -- exactly the "a hidden widget must not hold a live subscription"
-- rule this file otherwise upholds. IsVisible() reports false for a
-- not-yet-shown child of a hidden window, matching this file's intent;
-- WoW's own engine later fires that child's OnShow once the window
-- actually becomes effectively visible (showing an ancestor fires OnShow
-- on every effectively-now-visible descendant, not just the frame Show()
-- was called on), so Subscribe() still runs at exactly the right moment.
local function AttachThemeAutoRestyle(frame, applyStyle, extraOnShow, extraOnHide)
    local unsubscribe

    local function Subscribe()
        if not unsubscribe then
            applyStyle(ns.Themes.Current())
            unsubscribe = ns.Themes.Subscribe(applyStyle)
        end
    end

    local function Unsubscribe()
        if unsubscribe then
            unsubscribe()
            unsubscribe = nil
        end
    end

    frame:SetScript("OnShow", function(self)
        Subscribe()
        if extraOnShow then extraOnShow(self) end
    end)

    frame:SetScript("OnHide", function(self)
        Unsubscribe()
        if extraOnHide then extraOnHide(self) end
    end)

    if frame:IsVisible() then
        Subscribe()
    end
end

-- Exported for UI/Tabs.lua, UI/Panes/List.lua and UI/Panes/Lyrics.lua: those files
-- build their own composite widgets (a tab strip, a scrolling list, a lyrics display) with
-- custom ApplyStyle logic that does not fit any single CreateXxx constructor here, but they
-- still need this exact "subscribe on OnShow, unsubscribe on OnHide, and treat a frame that is
-- ALREADY effectively visible at attach time as an immediate OnShow" behaviour -- getting the
-- IsVisible()-vs-IsShown() distinction right (see this function's own header comment) is easy
-- to get wrong a second time, so it is exposed here as the one source of truth rather than
-- re-derived per file. Every CreateXxx constructor above still calls the local upvalue
-- directly; this is purely an additional, read-only export, not a behaviour change.
Widgets.AttachThemeAutoRestyle = AttachThemeAutoRestyle

-- ============================================================================
-- CreatePanel
-- ============================================================================

-- Thickness of the panel's own drawn border, used by the "flat"/"backdrop"
-- styles (the two nineslice styles draw Blizzard's real border art
-- instead). 1px matches the Minimal theme's design ("1px black
-- border") and reads crisply at every UI scale.
--
-- This replaces the previous BackdropTemplate border, which was invisible
-- in game (user screenshot, 2026-11-23: "minimal is missing the box border
-- around the player"): it asked for edgeFile "Interface\Tooltips\
-- UI-Tooltip-Border" -- a ~16px-wide tiled border ARTWORK strip -- at
-- edgeSize = 1, which squeezes that artwork down to a single pixel row of
-- near-transparent glow. The legitimate fix for a backdrop would have been
-- edgeSize = 16, but that draws the soft tooltip glow, not the crisp 1px
-- line the Minimal theme specifies; four plain colour textures give
-- exactly that line AND make panelBorder a real, readable token
-- (it previously had no reader anywhere in this file for any style -- the
-- same class of dead-token bug as barBorder).
local PANEL_BORDER_THICKNESS = 1

-- How far the panel's background fill is inset from the panel's own edges.
-- Not a theme token: this is a property of the BORDER ART, not of the
-- theme, exactly like panelInset is.
--
-- A nine-slice layout draws its artwork inset from the container's rect
-- rather than flush to it, so a background anchored with
-- SetAllPoints(frame) sticks out past the border as a coloured margin --
-- a backing plate poking out from behind the frame. That stayed invisible
-- for as long as PaintGradient was a no-op and appeared the moment the
-- fill started rendering.
--
-- Only "nineslice-dialog" needs a number here, and it is measured rather
-- than guessed: in the UIForever simulator the 320-unit-wide panel spanned
-- 543 screen px at 3.4x zoom (~0.59 units per px) and the overhang measured
-- ~17 px, i.e. ~10 units. "nineslice-tooltip" needs no constant at all --
-- that layout builds its own "Center" fill piece, which Blizzard positions
-- exactly inside its border, so the fill is anchored to THAT instead (see
-- ApplyStyle) and stays correct whatever the atlas does. The flat/backdrop
-- styles draw their 1px border flush to the edge, so their fill runs to
-- the edge too.
local PANEL_BG_INSET_DIALOG = 10

-- Texture-region keys NineSliceUtil.ApplyLayout(ByName) creates on a
-- container the first time it runs ("GetNineSlicePiece creates
-- a texture with container:CreateTexture() and stores it as e.g.
-- container.TopLeftCorner"). Hidden rather than recreated when a theme
-- switch moves a panel away from a nineslice panelStyle -- there is no
-- documented "remove nine-slice" call, and Hide() is a universal, always-
-- safe Region method.
-- The eight BORDER pieces only. "Center" is deliberately not in this list
-- and is never iterated with them: it is a fill, not a border, and this
-- addon always paints its own panelBg instead -- so it is hidden
-- unconditionally in ApplyStyle, for every style, forever.
--
-- Keeping Center in a shared "all pieces" list was a real bug (user report,
-- 2026-11-23: Azeroth came back grey after switching to another theme and
-- back). Only TooltipDefaultLayout creates a Center piece, so a session that
-- started on Azeroth had none and looked correct; visiting Parchment -- or
-- just switching to the compact layout, which maps Dialog onto the tooltip
-- art -- created one, and the dialog branch's "re-Show every piece" then
-- made that grey tooltip fill visible on top of the panel's real background.
local NINESLICE_BORDER_PIECE_KEYS = {
    "TopLeftCorner", "TopRightCorner", "BottomLeftCorner", "BottomRightCorner",
    "TopEdge", "BottomEdge", "LeftEdge", "RightEdge",
}

local function ForEachNineSliceBorderPiece(frame, fn)
    for _, key in ipairs(NINESLICE_BORDER_PIECE_KEYS) do
        local piece = frame[key]
        if piece then
            fn(piece)
        end
    end
end

-- Four plain colour textures forming a 1px rectangle just inside `frame`'s
-- own edges -- the same technique CreateThinPlate (below) uses for the
-- header plate's rim, lifted to the panel. Created once; shown/hidden and
-- recoloured per theme by ApplyStyle.
local function CreatePanelBorder(frame)
    local function Edge()
        return frame:CreateTexture(nil, "BORDER")
    end

    local border = {}

    border.Top = Edge()
    Widgets.SetHairline(border.Top, "h", PANEL_BORDER_THICKNESS)
    border.Top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    border.Top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)

    border.Bottom = Edge()
    Widgets.SetHairline(border.Bottom, "h", PANEL_BORDER_THICKNESS)
    border.Bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
    border.Bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)

    border.Left = Edge()
    Widgets.SetHairline(border.Left, "w", PANEL_BORDER_THICKNESS)
    border.Left:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    border.Left:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)

    border.Right = Edge()
    Widgets.SetHairline(border.Right, "w", PANEL_BORDER_THICKNESS)
    border.Right:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    border.Right:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)

    return border
end

-- CreatePanel(parent, opts) -- opts: { width, height }.
--
-- panelStyle picks one of four real Forever panel treatments:
--   "nineslice-dialog"  -> NineSliceUtil.ApplyLayoutByName(frame, "Dialog") --
--                          Forever's native gold dialog corners (Azeroth).
--   "nineslice-tooltip" -> ApplyLayoutByName(frame, "TooltipDefaultLayout") --
--                          the same thin corner/edge atlas set GameTooltip
--                          itself uses (Parchment).
--   "backdrop"/"flat"   -> this file's own 1px panelBorder rectangle over
--                          the panelBg fill (Minimal).
--
-- NineSliceUtil only ever draws border artwork, never a fill, so EVERY
-- style gets its background from this file's own frame.Bg texture,
-- gradient-painted from panelBg. That one shared fill (rather than a
-- per-style backdrop) is what lets panelBg's two stops render as a true
-- gradient in all four styles; SetBackdropColor could only ever have
-- tinted a flat colour.
--
-- Player content used to anchor
-- straight to `frame` (the panel itself), with Player.lua hand-rolling a
-- border inset via theme.padding in six different, inconsistent places --
-- one of them (the progress bar's TOPRIGHT) didn't inset AT ALL (y offset
-- 0, i.e. the panel's literal top-outer-edge), which combined with a
-- second, differently-sourced TOP anchor (TOPLEFT from the art frame) and
-- an explicit SetHeight produced an undefined rectangle -- two anchors
-- both claiming "this is the top edge" at two different Y values is not a
-- supported WoW anchoring pattern once a plain SetHeight call is also
-- fighting for the same dimension, and is exactly what let the elapsed/
-- total time labels (anchored off the BAR's own corners) end up hanging in
-- space outside the frame. `frame.Content` is the real fix:
-- one child frame, inset from the panel by theme.panelInset on
-- every side, that every piece of player content anchors into instead --
-- Player.lua no longer touches `panel` directly for ANY content position.
-- panelInset already existed in the token schema (UI/Themes.lua, Settings.lua's
-- TOKEN_KINDS/SIZE_SLIDER_RANGES) but had no reader anywhere in this file
-- until now -- this is that reader, not a new token.
--
-- The compact layout's 42-unit bar is shorter than the
-- "nineslice-dialog" style's own corner art (Forever's native gold Dialog
-- corners), so those corners stick out above/below the bar like fence
-- posts at that height. frame:SetCompact(true) (called from Player.lua's
-- ApplyLayout, which already knows which layout is active) swaps ONLY
-- "nineslice-dialog" for the thinner "nineslice-tooltip" look while
-- compact; "nineslice-tooltip"/"backdrop"/"flat" are already thin enough
-- at 42 units and pass through unchanged. This is the "pick a
-- thinner border below a height threshold" option, implemented as an
-- explicit setter driven by the known layout rather than frame height
-- introspection -- Player.lua already knows definitively which layout is
-- current, so there is nothing to detect.
local function EffectivePanelStyle(theme, isCompact)
    if isCompact and theme.panelStyle == "nineslice-dialog" then
        return "nineslice-tooltip"
    end
    return theme.panelStyle
end

-- The compact bar is 42 units high: an inset sized for the wide gold dialog
-- border (24 on each side) would leave its content no height at all. While
-- compact the border is the thin one whatever the theme, so the inset is at most
-- what that border needs.
local COMPACT_INSET_MAX = 10

-- Widgets.PanelInset(theme, isCompact) -> the distance from a panel's edge to its
-- content. Pure.
function Widgets.PanelInset(theme, isCompact)
    if isCompact then return math.min(theme.panelInset, COMPACT_INSET_MAX) end
    return theme.panelInset
end

function Widgets.CreatePanel(parent, opts)
    opts = opts or {}

    local frame = CreateFrame("Frame", nil, parent)
    if opts.width then frame:SetWidth(opts.width) end
    if opts.height then frame:SetHeight(opts.height) end

    frame.Bg = frame:CreateTexture(nil, "BACKGROUND")

    frame.Border = CreatePanelBorder(frame)
    frame.Content = CreateFrame("Frame", nil, frame)

    local isCompact = false

    -- A panel keeps ONE set of nine-slice piece textures for its whole
    -- life (NineSliceUtil creates them on the container the first time a
    -- layout is applied and reuses them after), so every branch below has
    -- to leave them in a state the OTHER branches can live with -- a theme
    -- switch runs this function again on the same frame. Concretely: the
    -- flat branch hides them, so the nine-slice branches must Show() them
    -- again rather than assuming ApplyLayoutByName does; and the tooltip
    -- branch tints them, so the dialog branch must reset the tint. Both
    -- were latent bugs in the previous version -- unreachable only because
    -- nobody had switched Minimal -> Azeroth at the time.
    local function ApplyStyle(theme)
        local effectiveStyle = EffectivePanelStyle(theme, isCompact)
        local isNineSlice = effectiveStyle == "nineslice-dialog" or effectiveStyle == "nineslice-tooltip"

        if effectiveStyle == "nineslice-dialog" then
            NineSliceUtil.ApplyLayoutByName(frame, "Dialog")
            -- Forever's gold DiamondMetal dialog art IS the accepted
            -- Azeroth look, so it is shown at its own
            -- native colour -- panelBorder is deliberately not applied as a
            -- tint here, because vertex-colouring gold art with a gold
            -- token only ever darkens it. Reset to white in case a previous
            -- theme left the shared pieces tinted.
            ForEachNineSliceBorderPiece(frame, function(piece)
                piece:SetVertexColor(1, 1, 1, 1)
                piece:Show()
            end)
        elseif effectiveStyle == "nineslice-tooltip" then
            NineSliceUtil.ApplyLayoutByName(frame, "TooltipDefaultLayout")
            -- Blizzard's tooltip border art is a neutral grey-brown, which
            -- is why Parchment's border read as "missing" in game against a
            -- dark background. Tinting the pieces with panelBorder makes
            -- the token real for this style and lands Parchment on the
            -- brown rim its design specifies -- and, as a bonus, paints
            -- compact Azeroth's thinner border gold rather than tooltip-grey.
            ForEachNineSliceBorderPiece(frame, function(piece)
                piece:SetVertexColor(
                    theme.panelBorder.r, theme.panelBorder.g, theme.panelBorder.b, theme.panelBorder.a)
                piece:Show()
            end)
        else -- "backdrop" / "flat"
            ForEachNineSliceBorderPiece(frame, function(piece)
                piece:Hide()
            end)
        end

        -- Unconditional, every style, every pass. TooltipDefaultLayout is
        -- the one layout that brings its own centre fill, and this addon
        -- never wants it -- panelBg is painted below. Once that piece
        -- exists on this frame it exists for the frame's whole life, so
        -- hiding it only inside the branch that creates it leaves every
        -- other branch free to resurrect it.
        if frame.Center then
            frame.Center:Hide()
        end

        for _, edge in pairs(frame.Border) do
            edge:SetShown(not isNineSlice)
            if not isNineSlice then
                PaintColor(edge, theme.panelBorder)
            end
        end

        frame.Bg:ClearAllPoints()
        if effectiveStyle == "nineslice-tooltip" and frame.Center then
            -- Exact: Blizzard's own centre piece is already positioned
            -- inside this layout's border.
            frame.Bg:SetAllPoints(frame.Center)
        else
            local bgInset = effectiveStyle == "nineslice-dialog" and PANEL_BG_INSET_DIALOG or 0
            frame.Bg:SetPoint("TOPLEFT", frame, "TOPLEFT", bgInset, -bgInset)
            frame.Bg:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -bgInset, bgInset)
        end
        PaintGradient(frame.Bg, theme.panelBg)

        frame.Content:ClearAllPoints()
        local inset = Widgets.PanelInset(theme, isCompact)
        frame.Content:SetPoint("TOPLEFT", frame, "TOPLEFT", inset, -inset)
        frame.Content:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -inset, inset)
    end

    AttachThemeAutoRestyle(frame, ApplyStyle)

    -- See this function's own header comment. Re-applies the CURRENT
    -- theme immediately, same "post-construction updater" shape as
    -- CreateIconButton's own SetActive/SetButtonEnabled.
    function frame:SetCompact(compact)
        compact = compact and true or false
        if compact == isCompact then
            return
        end
        isCompact = compact
        ApplyStyle(ns.Themes.Current())
    end

    return frame
end

-- ============================================================================
-- CreateHeader
-- ============================================================================

local HEADER_HEIGHT_PLATE = 22 -- matches the accepted design's header height.
local HEADER_HEIGHT_HANDLE = 10 -- headerStyle "none"/"bar": still a drag strip, invisible.
local HEADER_SIDE_BAR_HEIGHT = 2

-- 24, up from 18 (user, 2026-11-23: "the x button is too small"). The
-- transport controls next to it are 26, so 18 read as a stray afterthought
-- rather than a control; 24 sits in the same size family while staying
-- under the plate-row height it shares.
local HEADER_CLOSE_SIZE = 24

-- The header band always has to be at least tall enough to hold the close
-- button, because the close button is now shown for EVERY headerStyle --
-- including "none", where there is no plate to sit beside. Without this,
-- a headerless theme reserved only the 10px invisible drag strip and the
-- 24px button overlapped the title text underneath it.
local function HeaderBandHeight(theme)
    local base = theme.headerStyle == "plate" and HEADER_HEIGHT_PLATE or HEADER_HEIGHT_HANDLE
    return math.max(base, HEADER_CLOSE_SIZE)
end
local HEADER_PLATE_HEIGHT = 15 -- header plate: 11px text + 2px top/bottom padding + ~1px rim.
local HEADER_PLATE_PAD_H = 11 -- header plate: "padding:2px 12px" -- horizontal half approximated.
local HEADER_PLATE_MIN_WIDTH = 56
local HEADER_PLATE_BORDER_THICKNESS = 1

-- The "plate" look used to be Forever's own
-- DialogHeaderTemplate -- which on this client renders as the big, heavy,
-- dark-red/gold DIALOG HEADER BAR seen in every Blizzard window that uses
-- it (Character Info, Quest Log, etc.), not a small pill: a large ornate
-- dark-red bar dominating the top. The accepted design's header is a tiny
-- centred pill sized to its own text, nothing
-- like that bar, and no parentKey or way
-- to shrink the template down to pill size was ever confirmed. CreateThinPlate below replaces
-- it with this file's own plain, themed construction -- the same
-- Bg-texture-plus-four-1px-border-textures technique CreateIconButton's
-- "flat" skin already uses, just sized to fit the title text rather than a
-- button -- using headerBg/headerBorder (already real schema tokens, never
-- consumed by this look until now) instead of guessing a smaller atlas.
local function CreateThinPlate(parent)
    local plate = CreateFrame("Frame", nil, parent)
    plate:SetHeight(HEADER_PLATE_HEIGHT)

    plate.Bg = plate:CreateTexture(nil, "BACKGROUND")
    plate.Bg:SetAllPoints(plate)

    plate.BorderTop = plate:CreateTexture(nil, "BORDER")
    Widgets.SetHairline(plate.BorderTop, "h", HEADER_PLATE_BORDER_THICKNESS)
    plate.BorderTop:SetPoint("TOPLEFT", plate, "TOPLEFT", 0, 0)
    plate.BorderTop:SetPoint("TOPRIGHT", plate, "TOPRIGHT", 0, 0)

    plate.BorderBottom = plate:CreateTexture(nil, "BORDER")
    Widgets.SetHairline(plate.BorderBottom, "h", HEADER_PLATE_BORDER_THICKNESS)
    plate.BorderBottom:SetPoint("BOTTOMLEFT", plate, "BOTTOMLEFT", 0, 0)
    plate.BorderBottom:SetPoint("BOTTOMRIGHT", plate, "BOTTOMRIGHT", 0, 0)

    plate.BorderLeft = plate:CreateTexture(nil, "BORDER")
    Widgets.SetHairline(plate.BorderLeft, "w", HEADER_PLATE_BORDER_THICKNESS)
    plate.BorderLeft:SetPoint("TOPLEFT", plate, "TOPLEFT", 0, 0)
    plate.BorderLeft:SetPoint("BOTTOMLEFT", plate, "BOTTOMLEFT", 0, 0)

    plate.BorderRight = plate:CreateTexture(nil, "BORDER")
    Widgets.SetHairline(plate.BorderRight, "w", HEADER_PLATE_BORDER_THICKNESS)
    plate.BorderRight:SetPoint("TOPRIGHT", plate, "TOPRIGHT", 0, 0)
    plate.BorderRight:SetPoint("BOTTOMRIGHT", plate, "BOTTOMRIGHT", 0, 0)

    plate.Text = plate:CreateFontString(nil, "OVERLAY")
    SetPlaceholderFont(plate.Text)
    plate.Text:SetPoint("CENTER")

    return plate
end

-- CreateHeader(panel, titleText).
--
-- headerStyle = "plate" reproduces the accepted Azeroth design: a centred title plate with gold bars
-- running out to each side and a close button at the right end.
--
-- The close button used to be a bare, untemplated
-- Button floating past the header's own right edge with just a text glyph
-- on it -- "a tiny dash off to the right of the header, outside the
-- plate." Now built by calling this file's OWN Widgets.CreateIconButton
-- (same "native" buttonStyle skin as every transport control -- a real
-- square icon button using
-- SquareIconButtonTemplate, which is exactly what CreateIconButton's
-- "native" branch already draws), anchored to the PANEL's own top-right
-- corner inset by theme.panelInset -- i.e. inside the border, not past it
-- -- instead of to the header. No bare "X" icon atlas was confirmed for
-- Forever in either source (see this function's own prior note, still
-- true), so the icon button's own glyph slot carries ns.L.WOWIFY_UI_CLOSE_GLYPH,
-- same as before. The "Close" tooltip is the button's own `tooltip` option
-- (this button is never disabled).
--
-- Doubles as the drag handle regardless of headerStyle, including "none" --
-- a header-less theme (Parchment, Minimal: their original
-- design has no header element at all) still reserves an invisible HEADER_HEIGHT_HANDLE
-- strip so the panel is still draggable without a visible header to grab.
-- SetDragEnabled(bool) exists so the lock/unlock feature
-- (ns.Player.Lock) can gate dragging without this file needing to know
-- anything about locking.
function Widgets.CreateHeader(panel, titleText)
    local header = CreateFrame("Frame", nil, panel)
    -- This used to anchor
    -- flush to panel's own raw TOPLEFT/TOPRIGHT at (0,0) -- i.e. UNDER the
    -- panel's own decorative border art, which occupies exactly that band
    -- (panelInset is tuned to its real thickness). The plate
    -- centred inside that header band then visually straddled the border
    -- line instead of sitting inside it. The real anchoring now happens in
    -- ApplyStyle below (theme.panelInset-aware, like panel.Content's own
    -- inset); these are placeholder points only so the frame has SOME
    -- position before the first ApplyStyle pass ever runs.
    header:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, 0)
    header:SetPoint("TOPRIGHT", panel, "TOPRIGHT", 0, 0)

    local dragEnabled = true

    panel:SetMovable(true)
    header:EnableMouse(true)
    header:RegisterForDrag("LeftButton")
    header:SetScript("OnDragStart", function()
        if dragEnabled then panel:StartMoving() end
    end)
    -- The header owns the drag for the standard and expanded layouts, but it
    -- cannot know what the owner wants done afterwards -- and silently doing
    -- nothing meant a drag by the header was NEVER persisted (user,
    -- 2026-11-23: "it resets the player's position to the center"). Only the
    -- compact bar, whose drag is wired in UI/Player.lua, ever saved. The
    -- first thing to re-apply a stored position after that -- the scale
    -- slider, a login, a resolution change -- put the panel back wherever it
    -- had last been saved, which for most users is where it started.
    --
    -- A seam between two files that neither side owned, exactly like the
    -- right-click quick-menu hook this project lost the same way. The owner
    -- now gets told, and UI/Player.lua sets this to its own SavePosition.
    header:SetScript("OnDragStop", function()
        panel:StopMovingOrSizing()
        if header.OnDragStopped then
            header.OnDragStopped()
        end
    end)

    function header:SetDragEnabled(enabled)
        dragEnabled = enabled and true or false
    end

    header.LeftBar = header:CreateTexture(nil, "ARTWORK")
    header.LeftBar:SetHeight(HEADER_SIDE_BAR_HEIGHT)
    header.RightBar = header:CreateTexture(nil, "ARTWORK")
    header.RightBar:SetHeight(HEADER_SIDE_BAR_HEIGHT)

    header.Plate = CreateThinPlate(header)
    header.Plate:SetPoint("CENTER", header, "CENTER", 0, 0)
    header.Plate.Text:SetText(titleText or "")

    -- Parented to `header`, NOT
    -- `panel` -- it is still POSITIONED against panel's own corner below
    -- ("inside the border" is a pure SetPoint
    -- concern, independent of frame parentage). Parenting it to `panel`
    -- directly first broke compact: Player.lua's ApplyLayout calls
    -- `header:Hide()` for the compact layout (compact has no header/plate
    -- at all, matching the design), and Hide() only cascades to actual
    -- children -- a panel-parented close button has no hidden ancestor in
    -- compact and renders as a stray square overlapping the transport row.
    -- Parenting to `header` restores the same "hidden whenever the header
    -- is" behavior the original DialogHeaderTemplate-based close button had.
    header.CloseButton = Widgets.CreateIconButton(header, {
        size = HEADER_CLOSE_SIZE,
        -- A capital letter is drawn above and left of the middle of its line.
        icon = { glyph = ns.L.WOWIFY_UI_CLOSE_GLYPH, offsetX = 1, offsetY = -1 },
        tooltip = ns.L.WOWIFY_UI_CLOSE,
        tooltipAnchor = "ANCHOR_LEFT",
        onClick = function() panel:Hide() end,
    })

    -- An optional second control left of the close button (the small
    -- player's "open the Full Player" button); the right bar ends at it.
    local rightButton

    local function ApplyStyle(theme)
        header:SetHeight(HeaderBandHeight(theme))

        -- The header band
        -- itself is now inset from the panel by theme.panelInset on the
        -- top/left/right -- the SAME inset panel.Content uses -- so the
        -- band sits entirely inside the border instead of starting flush
        -- with the panel's raw edge (which is exactly where the border art
        -- is drawn). Re-applied every theme change since panelInset can
        -- change live (a theme switch, a Settings-panel edit).
        header:ClearAllPoints()
        header:SetPoint("TOPLEFT", panel, "TOPLEFT", theme.panelInset, -theme.panelInset)
        header:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -theme.panelInset, -theme.panelInset)

        local visible = theme.headerStyle ~= "none"
        header.LeftBar:SetShown(visible)
        header.RightBar:SetShown(visible)
        header.Plate:SetShown(visible)

        -- NOT gated on `visible` (user, 2026-11-23: Parchment and Minimal
        -- are "missing ... the close buttons"). Both of those presets set
        -- headerStyle = "none", which used to hide the plate, the side bars
        -- AND the close button together -- leaving no on-frame way to close
        -- the player in two of the three shipped themes, exactly the
        -- compounding failure that was predicted. The
        -- plate and bars are a decorative header; the close button is a
        -- control, and a headerless theme still needs it. Compact still
        -- hides it, correctly, because ApplyLayout hides the whole header
        -- frame and Hide() cascades to children.
        header.CloseButton:Show()

        -- Anchored to the PANEL's corner (inset by panelInset, so
        -- it sits inside the border, never past it), not to the header --
        -- i.e. at the panel's top-right corner,
        -- inside the border. Re-anchored every ApplyStyle pass since
        -- panelInset is itself a theme token that can change live. Since
        -- the header band above is inset by the exact same amount, this
        -- stays flush with the header's own new right edge.
        header.CloseButton:ClearAllPoints()
        header.CloseButton:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -theme.panelInset, -theme.panelInset)
        if rightButton then
            rightButton:ClearAllPoints()
            rightButton:SetPoint("RIGHT", header.CloseButton, "LEFT", -theme.spacing, 0)
        end

        if visible then
            PaintColor(header.LeftBar, theme.headerBorder)
            PaintColor(header.RightBar, theme.headerBorder)

            PaintGradient(header.Plate.Bg, theme.headerBg)
            PaintColor(header.Plate.BorderTop, theme.headerBorder)
            PaintColor(header.Plate.BorderBottom, theme.headerBorder)
            PaintColor(header.Plate.BorderLeft, theme.headerBorder)
            PaintColor(header.Plate.BorderRight, theme.headerBorder)

            ns.Themes.SetFont(header.Plate.Text, theme, theme.fontSizeSmall, "")
            header.Plate.Text:SetTextColor(
                theme.textAccent.r, theme.textAccent.g, theme.textAccent.b, theme.textAccent.a)
            -- Sized to fit the (localized) title text rather than a fixed
            -- guess -- GetStringWidth() reads the font/text just set above.
            header.Plate:SetWidth(
                math.max(header.Plate.Text:GetStringWidth() + 2 * HEADER_PLATE_PAD_H, HEADER_PLATE_MIN_WIDTH))

            -- header's own box is now ALREADY inset to the content boundary
            -- (above), so the gold bars run from header's own edges (0, not
            -- a second panelInset -- that would double the inset).
            header.LeftBar:ClearAllPoints()
            header.LeftBar:SetPoint("LEFT", header, "LEFT", 0, 0)
            header.LeftBar:SetPoint("RIGHT", header.Plate, "LEFT", -theme.spacing, 0)

            header.RightBar:ClearAllPoints()
            header.RightBar:SetPoint("LEFT", header.Plate, "RIGHT", theme.spacing, 0)
            header.RightBar:SetPoint("RIGHT", rightButton or header.CloseButton, "LEFT", -theme.spacing, 0)
        end
    end

    AttachThemeAutoRestyle(header, ApplyStyle)

    -- header:SetRightButton(button) -- puts `button` (a child of the header)
    -- left of the close button and ends the right bar at it.
    function header:SetRightButton(button)
        rightButton = button
        if header:IsVisible() then
            ApplyStyle(ns.Themes.Current())
        end
    end

    return header
end

-- Widgets.HeaderHeight(theme) -- the one source of truth for how tall
-- CreateHeader's own frame actually is for a given theme, so UI/Player.lua
-- can compute the panel's total height (so
-- the panel hugs its content) without duplicating HEADER_HEIGHT_PLATE/
-- HANDLE as a second, driftable copy, and without reading header:GetHeight()
-- -- which can read back 0/stale before the header's own OnShow-triggered
-- ApplyStyle has ever run once (CreateHeader is built while `panel` is
-- still hidden; see UI/Player.lua's own EnsureBuilt comment on why).
function Widgets.HeaderHeight(theme)
    return HeaderBandHeight(theme)
end

-- StackWindow(window) -- for the windows that open beside the player and can
-- cover one another: the one opened or clicked last is drawn over the others.
-- Toplevel does that for a click anywhere in the window, its children
-- included; the hooks cover opening it and a click on its own background.
function Widgets.StackWindow(window)
    window:SetToplevel(true)
    window:HookScript("OnShow", function(self) self:Raise() end)
    window:HookScript("OnMouseDown", function(self) self:Raise() end)
    if window:IsShown() then
        window:Raise()
    end
end

-- ============================================================================
-- CreateIconButton
-- ============================================================================

local ICON_BUTTON_DEFAULT_SIZE = 26
local ICON_BUTTON_ICON_PADDING = 8
local ICON_BUTTON_FLAT_BORDER_THICKNESS = 1
local ICON_BUTTON_BADGE_INSET = 2
local ICON_BUTTON_FEEDBACK_LEVEL = 5 -- above the native skin child
local ICON_BUTTON_HOVER_ALPHA = 0.14 -- tint strength, of the icon colour
local ICON_BUTTON_PRESSED_ALPHA = 0.26
local ICON_BUTTON_PRESSED_OFFSET = 1
-- The native square button's picture is drawn smaller than its file: the frame
-- line sits this far in from each edge, as a share of the button's side
-- (measured on the 32-unit art). The hover tint fills the inside of that
-- frame, so it lines up with the outline at every button size.
local ICON_BUTTON_NATIVE_INSET = { left = 5 / 32, right = 6 / 32, top = 6 / 32, bottom = 6 / 32 }

-- CreateIconButton(parent, opts) -- opts:
--   size           pixel width/height (default 26; the "main"
--                  play/pause button passes 32).
--   icon           { atlas = "name" } or { texture = "path" } or
--                  { glyph = "text" } -- a plain text glyph, for a control
--                  with no suitable Blizzard icon (mirrors CreateHeader's
--                  own close-button glyph). Any of them may come with
--                  offsetX and offsetY, which move it right and up (or,
--                  negative, left and down) for a character that does not
--                  sit in the middle of its line or a picture that does not
--                  sit in the middle of its file.
--   iconSize       side of an atlas or texture icon (default: size less 8).
--   flat           true for a button that is wider than it is tall (a text
--                  label): it is painted from the theme's button colours in
--                  every theme, never with the native square art.
--   enabled        bool, default true.
--   active         nil | true | false. nil means "not a toggle" -- the icon
--                  always renders in buttonIcon. true/false means "this IS
--                  a toggle" (shuffle/repeat/like) -- true lights it with
--                  buttonIconOn, false dims it with buttonIconDim. This
--                  reading comes from the accepted design: plain prev/next
--                  buttons are always the same colour, but a toggle like
--                  shuffle is buttonIconDim when off, not buttonIcon.
--   disabledReason text shown in the tooltip while disabled -- a disabled
--                  control is
--                  visibly disabled (buttonIconDim) with a reason in its
--                  tooltip, never hidden.
--   tooltip        text shown on hover while enabled (optional);
--                  button:SetTooltip(text) changes it. tooltipAnchor picks
--                  the GameTooltip anchor (default "ANCHOR_RIGHT").
--   onClick        function(self), called only while enabled.
--
-- Hovering tints the button with its icon colour and pressing deepens the
-- tint and moves the icon down a unit, for both buttonStyle values; a
-- disabled button shows neither.
--
-- button:SetBadge(text) shows a short text in the button's bottom-right
-- corner, in the icon's own colour, or hides it for nil. The repeat button
-- uses it to tell "repeat one" from "repeat all".
--
-- buttonStyle = "native" shows Forever's real SquareIconButtonTemplate
-- (the ONLY two real small-icon-button template
-- names on this client are SquareIconButtonTemplate and
-- CommonSquareIconButtonTemplate; UIPanelSquareButton/SharedButtonSmallTemplate
-- do not exist here and are never used). It is created once as a purely
-- decorative child (EnableMouse(false) -- `button` itself, not this child,
-- owns clicks/enabled state) and shown/hidden on a theme switch rather than
-- recreated, since buttonStyle can change live but a frame's template
-- cannot. This file deliberately only uses the template's static normal-
-- state art, not its pushed/disabled auto-texture-swap: this file's own
-- icon vertex-colour (buttonIcon/Dim/On) is the one enabled/active/disabled
-- signal for both buttonStyle values, so "native" and "flat" controls look
-- consistent with each other and neither depends on an unverified
-- SquareIconButtonMixin icon-setting method.
--
-- buttonStyle = "flat" shows this file's own gradient-painted background
-- (buttonBg) plus a 1px buttonBorder-tinted edge on all four sides (a plain
-- frame with themed textures).
function Widgets.CreateIconButton(parent, opts)
    opts = opts or {}
    local size = opts.size or ICON_BUTTON_DEFAULT_SIZE

    local button = CreateFrame("Button", nil, parent)
    button:SetSize(size, size)

    button.NativeSkin = CreateFrame("Button", nil, button, "SquareIconButtonTemplate")
    button.NativeSkin:SetAllPoints(button)
    button.NativeSkin:EnableMouse(false)

    button.FlatBg = button:CreateTexture(nil, "BACKGROUND")
    button.FlatBg:SetAllPoints(button)

    button.FlatBorderTop = button:CreateTexture(nil, "BORDER")
    button.FlatBorderBottom = button:CreateTexture(nil, "BORDER")
    button.FlatBorderLeft = button:CreateTexture(nil, "BORDER")
    button.FlatBorderRight = button:CreateTexture(nil, "BORDER")

    Widgets.SetHairline(button.FlatBorderTop, "h", ICON_BUTTON_FLAT_BORDER_THICKNESS)
    button.FlatBorderTop:SetPoint("TOPLEFT", button, "TOPLEFT", 0, 0)
    button.FlatBorderTop:SetPoint("TOPRIGHT", button, "TOPRIGHT", 0, 0)

    Widgets.SetHairline(button.FlatBorderBottom, "h", ICON_BUTTON_FLAT_BORDER_THICKNESS)
    button.FlatBorderBottom:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", 0, 0)
    button.FlatBorderBottom:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", 0, 0)

    Widgets.SetHairline(button.FlatBorderLeft, "w", ICON_BUTTON_FLAT_BORDER_THICKNESS)
    button.FlatBorderLeft:SetPoint("TOPLEFT", button, "TOPLEFT", 0, 0)
    button.FlatBorderLeft:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", 0, 0)

    Widgets.SetHairline(button.FlatBorderRight, "w", ICON_BUTTON_FLAT_BORDER_THICKNESS)
    button.FlatBorderRight:SetPoint("TOPRIGHT", button, "TOPRIGHT", 0, 0)
    button.FlatBorderRight:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", 0, 0)

    local iconSize = opts.iconSize or math.max(size - ICON_BUTTON_ICON_PADDING, 8)
    button.Icon = button:CreateTexture(nil, "ARTWORK")
    button.Icon:SetSize(iconSize, iconSize)
    button.Icon:SetPoint("CENTER")
    button.Icon:Hide()

    button.Glyph = button:CreateFontString(nil, "ARTWORK")
    SetPlaceholderFont(button.Glyph)
    button.Glyph:SetPoint("CENTER")
    button.Glyph:Hide()

    button.Badge = button:CreateFontString(nil, "OVERLAY")
    SetPlaceholderFont(button.Badge)
    button.Badge:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -ICON_BUTTON_BADGE_INSET, ICON_BUTTON_BADGE_INSET)
    button.Badge:Hide()

    if opts.icon then
        if opts.icon.atlas then
            button.Icon:SetAtlas(opts.icon.atlas)
            button.Icon:Show()
        elseif opts.icon.texture then
            button.Icon:SetTexture(opts.icon.texture)
            button.Icon:Show()
        elseif opts.icon.glyph then
            button.Glyph:SetText(opts.icon.glyph)
            button.Glyph:Show()
        end
    end

    -- Hover and pressed feedback sits on a frame of its own above the native
    -- skin child (which would otherwise paint over anything on `button`),
    -- with the mouse off so `button` keeps every click. The tint is the
    -- button's own icon colour, so it reads on a dark and a light theme alike.
    button.Feedback = CreateFrame("Frame", nil, button)
    button.Feedback:SetAllPoints(button)
    button.Feedback:SetFrameLevel(button:GetFrameLevel() + ICON_BUTTON_FEEDBACK_LEVEL)
    button.Feedback:EnableMouse(false)
    button.Tint = button.Feedback:CreateTexture(nil, "OVERLAY")
    button.Tint:SetAllPoints(button.Feedback)
    button.Tint:Hide()

    button.tooltipText = opts.tooltip
    local tooltipAnchor = opts.tooltipAnchor or "ANCHOR_RIGHT"
    local hovered, pressed = false, false

    local glyphOffsetX = opts.icon and tonumber(opts.icon.offsetX) or 0
    local glyphOffsetY = opts.icon and tonumber(opts.icon.offsetY) or 0
    button.Icon:ClearAllPoints()
    button.Icon:SetPoint("CENTER", button, "CENTER", glyphOffsetX, glyphOffsetY)
    button.Glyph:ClearAllPoints()
    button.Glyph:SetPoint("CENTER", button, "CENTER", glyphOffsetX, glyphOffsetY)

    -- The icon and glyph step down one unit while pressed.
    local function ApplyFeedback()
        local live = button:IsEnabled() and true or false
        local theme = ns.Themes.Current()
        local c = theme.buttonIcon
        if live and (hovered or pressed) then
            button.Tint:SetColorTexture(c.r, c.g, c.b,
                pressed and ICON_BUTTON_PRESSED_ALPHA or ICON_BUTTON_HOVER_ALPHA)
            button.Tint:Show()
        else
            button.Tint:Hide()
        end
        local dy = (live and pressed) and -ICON_BUTTON_PRESSED_OFFSET or 0
        button.Icon:ClearAllPoints()
        button.Icon:SetPoint("CENTER", button, "CENTER", glyphOffsetX, dy + glyphOffsetY)
        button.Glyph:ClearAllPoints()
        button.Glyph:SetPoint("CENTER", button, "CENTER", glyphOffsetX, dy + glyphOffsetY)
    end

    local function ShowTooltip(self)
        local text = self.disabledReason
        if not text and self:IsEnabled() then
            text = self.tooltipText
        end
        if text and text ~= "" then
            GameTooltip:SetOwner(self, tooltipAnchor)
            GameTooltip:SetText(text, 1, 1, 1, 1, true)
            GameTooltip:Show()
        end
    end

    button:SetScript("OnEnter", function(self)
        hovered = true
        ApplyFeedback()
        ShowTooltip(self)
    end)
    button:SetScript("OnLeave", function()
        hovered, pressed = false, false
        ApplyFeedback()
        GameTooltip:Hide()
    end)
    button:SetScript("OnMouseDown", function()
        pressed = true
        ApplyFeedback()
    end)
    button:SetScript("OnMouseUp", function()
        pressed = false
        ApplyFeedback()
    end)

    if opts.onClick then
        button:SetScript("OnClick", function(self, ...)
            if self:IsEnabled() then
                opts.onClick(self, ...)
            end
        end)
    end

    local function ApplyStyle(theme)
        -- The native art is a square: stretched over a wide button its corners
        -- cover the label, so a button that asks for it (opts.flat) is painted
        -- from the theme's own button colours in every theme.
        local isNative = theme.buttonStyle == "native" and not opts.flat
        button.NativeSkin:SetShown(isNative)
        button.FlatBg:SetShown(not isNative)
        button.FlatBorderTop:SetShown(not isNative)
        button.FlatBorderBottom:SetShown(not isNative)
        button.FlatBorderLeft:SetShown(not isNative)
        button.FlatBorderRight:SetShown(not isNative)

        button.Tint:ClearAllPoints()
        if isNative then
            local side = button:GetWidth()
            local inset = ICON_BUTTON_NATIVE_INSET
            button.Tint:SetPoint("TOPLEFT", button.Feedback, "TOPLEFT", side * inset.left, -side * inset.top)
            button.Tint:SetPoint("BOTTOMRIGHT", button.Feedback, "BOTTOMRIGHT",
                -side * inset.right, side * inset.bottom)
        else
            button.Tint:SetAllPoints(button.Feedback)
        end

        if not isNative then
            PaintGradient(button.FlatBg, theme.buttonBg)
            PaintColor(button.FlatBorderTop, theme.buttonBorder)
            PaintColor(button.FlatBorderBottom, theme.buttonBorder)
            PaintColor(button.FlatBorderLeft, theme.buttonBorder)
            PaintColor(button.FlatBorderRight, theme.buttonBorder)
        end

        local color
        if not button:IsEnabled() then
            color = theme.buttonIconDim
        elseif opts.active == true then
            color = theme.buttonIconOn
        elseif opts.active == false then
            color = theme.buttonIconDim
        else
            color = theme.buttonIcon
        end

        button.Icon:SetVertexColor(color.r, color.g, color.b, color.a)
        ns.Themes.SetFont(button.Glyph, theme, theme.fontSizeBody, "")
        button.Glyph:SetTextColor(color.r, color.g, color.b, color.a)
        ns.Themes.SetFont(button.Badge, theme, theme.fontSizeSmall, "OUTLINE")
        button.Badge:SetTextColor(color.r, color.g, color.b, color.a)
        ApplyFeedback()
    end

    local enabled = opts.enabled
    if enabled == nil then enabled = true end
    button:SetEnabled(enabled)
    button.disabledReason = (not enabled) and opts.disabledReason or nil

    AttachThemeAutoRestyle(button, ApplyStyle)

    -- Post-construction updaters: Player.lua re-renders this same
    -- button every time State changes rather than recreating it. Each
    -- mutates the captured `opts`/enabled-state and immediately re-applies
    -- the current theme so the visual updates without waiting for an actual
    -- theme change.
    function button:SetActive(active)
        opts.active = active
        ApplyStyle(ns.Themes.Current())
    end

    function button:SetBadge(text)
        self.Badge:SetText(text or "")
        self.Badge:SetShown(text ~= nil)
    end

    function button:SetButtonEnabled(isEnabled, disabledReason)
        self:SetEnabled(isEnabled)
        self.disabledReason = (not isEnabled) and disabledReason or nil
        ApplyStyle(ns.Themes.Current())
    end

    -- Text shown on hover while the button is enabled (nil for none). The
    -- disabled reason still wins while the button is disabled.
    function button:SetTooltip(text)
        self.tooltipText = text
        if hovered then
            GameTooltip:Hide()
            ShowTooltip(self)
        end
    end

    return button
end

-- ============================================================================
-- CreateStatusBar
-- ============================================================================

local STATUSBAR_DEFAULT_HEIGHT = 7
local STATUSBAR_BORDER_THICKNESS = 1
local STATUSBAR_INDETERMINATE_BLOCK_RATIO = 0.22
local STATUSBAR_INDETERMINATE_TICK_SECONDS = 0.05
local STATUSBAR_INDETERMINATE_SPEED = 0.6 -- fraction of bar width crossed per second
-- The "static" indeterminate look's alpha --
-- not a schema token (no token for "this is a dimmed state" exists; same
-- class of plain structural constant as ICON_BUTTON_FLAT_BORDER_THICKNESS
-- above), applied to the SAME block/colour the animated look already uses
-- rather than inventing a second visual.
local STATUSBAR_INDETERMINATE_STATIC_ALPHA = 0.35
local STATUSBAR_INDETERMINATE_STATIC_OFFSET = 0.5 -- parked centred, not wherever the bounce last left it.

-- CreateStatusBar(parent, opts) -- opts:
--   width, height  optional; height defaults to 7 (the accepted design's
--                  standard-layout bar).
--   canSeek        bool, default false -- gates click/drag-to-seek.
--   disabledReason text shown in the tooltip while canSeek is false. Every
--                  OTHER control already explains itself on hover when
--                  disabled (CreateIconButton's own disabledReason), but
--                  the progress/volume bars showed nothing, a real gap
--                  given the disconnected state (every control visibly
--                  disabled with a reason) is what the user sees by
--                  default. Matches CreateIconButton's own
--                  enabled/disabledReason shape, just gated on canSeek
--                  instead of a separate enabled flag -- this bar has no
--                  independent "enabled" concept, canSeek already IS it.
--   indeterminate  bool, default false -- see below.
--   onSeek         function(ratio) called with a 0..1 position while
--                  seeking; never called when canSeek is false.
--   onSeekRelease  function() called once when the press that sent onSeek
--                  calls ends (mouse up or drag stop). A caller that wants
--                  one command per drag acts here, not in onSeek.
--
-- Indeterminate mode (a live stream/podcast/any source that
-- has not reported a duration yet must never divide by zero or render a
-- wrong progress ratio -- ns.State.Progress() already returns nil for
-- exactly this case). Two distinct looks, both sharing the same block --
-- which one is picked is bar:SetIndeterminate(value, static)'s second
-- argument, decided by Widgets.ResolveIndeterminateAction (pure helper,
-- above this constructor):
--   "animate" -- a small block (STATUSBAR_INDETERMINATE_BLOCK_RATIO of the
--     bar's width) bouncing back and forth, the "still working, length
--     unknown" idiom a native loading/buffering bar uses -- for a CONNECTED
--     source that genuinely hasn't reported a duration yet (a live
--     stream/podcast). Animated via a C_Timer.NewTicker (never OnUpdate,
--     per CLAUDE.md's performance budget), started only while the bar is
--     both shown AND indeterminate-and-not-static, stopped the moment any
--     of that stops being true.
--   "static" -- the same block, dimmed (STATUSBAR_INDETERMINATE_STATIC_ALPHA)
--     and parked at centre, no ticker at all -- for the DISCONNECTED case,
--     the normal state today (no data source exists yet), where
--     an animated "still working" bounce was actively misleading (nothing
--     is working) and its 20Hz ticker ran the whole time the player sat
--     open with nothing playing.
-- bar:SetIndeterminate early-returns ("none") when neither `value` nor
-- `static` actually changed from last time -- the OTHER half of this fix:
-- it used to unconditionally restart the animation (reset to offset 0, a
-- fresh ticker) on every single call, so a connected-but-unknown-duration
-- source's bar visibly reset and crawled rather than bounced, once a
-- second, because RenderSnapshot calls bar:SetProgress(nil) on every state
-- tick regardless of whether anything actually changed.
function Widgets.CreateStatusBar(parent, opts)
    opts = opts or {}

    local bar = CreateFrame("StatusBar", nil, parent)
    bar:SetHeight(opts.height or STATUSBAR_DEFAULT_HEIGHT)
    if opts.width then bar:SetWidth(opts.width) end
    bar:SetMinMaxValues(0, 1)
    bar:SetValue(0)

    bar.Bg = bar:CreateTexture(nil, "BACKGROUND")
    bar.Bg:SetAllPoints(bar)

    -- The schema's own barBorder token
    -- (UI/Themes.lua, present in every preset) had no reader anywhere in
    -- this file -- the bar rendered as a bare fill on the background with
    -- nothing to read as a groove, unlike the design's
    -- "inset 0 0 0 1px #000, inset 0 0 0 2px #2a2a2a" track border. Same
    -- four-texture technique CreateIconButton's "flat" skin and
    -- CreateArtFrame already use.
    bar.BorderTop = bar:CreateTexture(nil, "BORDER")
    Widgets.SetHairline(bar.BorderTop, "h", STATUSBAR_BORDER_THICKNESS)
    bar.BorderTop:SetPoint("TOPLEFT", bar, "TOPLEFT", 0, 0)
    bar.BorderTop:SetPoint("TOPRIGHT", bar, "TOPRIGHT", 0, 0)

    bar.BorderBottom = bar:CreateTexture(nil, "BORDER")
    Widgets.SetHairline(bar.BorderBottom, "h", STATUSBAR_BORDER_THICKNESS)
    bar.BorderBottom:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 0, 0)
    bar.BorderBottom:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 0, 0)

    bar.BorderLeft = bar:CreateTexture(nil, "BORDER")
    Widgets.SetHairline(bar.BorderLeft, "w", STATUSBAR_BORDER_THICKNESS)
    bar.BorderLeft:SetPoint("TOPLEFT", bar, "TOPLEFT", 0, 0)
    bar.BorderLeft:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 0, 0)

    bar.BorderRight = bar:CreateTexture(nil, "BORDER")
    Widgets.SetHairline(bar.BorderRight, "w", STATUSBAR_BORDER_THICKNESS)
    bar.BorderRight:SetPoint("TOPRIGHT", bar, "TOPRIGHT", 0, 0)
    bar.BorderRight:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 0, 0)

    bar.IndeterminateBlock = bar:CreateTexture(nil, "ARTWORK")
    bar.IndeterminateBlock:Hide()

    local canSeek = opts.canSeek or false
    local disabledReason = (not canSeek) and opts.disabledReason or nil
    local indeterminate = opts.indeterminate or false
    local indeterminateStatic = opts.indeterminateStatic or false
    local indeterminateTicker = nil
    local indeterminateOffset = 0
    local indeterminateDirection = 1

    local function StopIndeterminateAnimation()
        if indeterminateTicker then
            indeterminateTicker:Cancel()
            indeterminateTicker = nil
        end
    end

    local function PositionIndeterminateBlock()
        local width = bar:GetWidth() or 0
        local blockWidth = width * STATUSBAR_INDETERMINATE_BLOCK_RATIO
        local travel = math.max(width - blockWidth, 0)

        bar.IndeterminateBlock:ClearAllPoints()
        bar.IndeterminateBlock:SetWidth(blockWidth)
        bar.IndeterminateBlock:SetHeight(bar:GetHeight())
        bar.IndeterminateBlock:SetPoint("LEFT", bar, "LEFT", travel * indeterminateOffset, 0)
    end

    local function StartIndeterminateAnimation()
        StopIndeterminateAnimation()
        indeterminateOffset = 0
        indeterminateDirection = 1
        PositionIndeterminateBlock()

        indeterminateTicker = C_Timer.NewTicker(STATUSBAR_INDETERMINATE_TICK_SECONDS, function()
            -- Bounce 0..1..0 rather than wrapping: a wrap jump-cuts every
            -- loop, a bounce reads as "still working."
            indeterminateOffset = indeterminateOffset
                + STATUSBAR_INDETERMINATE_TICK_SECONDS * STATUSBAR_INDETERMINATE_SPEED * indeterminateDirection

            if indeterminateOffset >= 1 then
                indeterminateOffset = 1
                indeterminateDirection = -1
            elseif indeterminateOffset <= 0 then
                indeterminateOffset = 0
                indeterminateDirection = 1
            end

            PositionIndeterminateBlock()
        end)
    end

    -- Re-renders the CURRENT indeterminate/
    -- indeterminateStatic state (read as upvalues, not passed in -- this is
    -- also the ApplyStyle/AttachThemeAutoRestyle bootstrap's own entry
    -- point, which has no "action" to hand it). Picks between the two
    -- indeterminate looks this constructor's own header comment describes;
    -- bar:SetIndeterminate below is what decides WHETHER this needs to run
    -- at all (via Widgets.ResolveIndeterminateAction's "none" result).
    local function RefreshIndeterminateVisibility()
        local fillTexture = bar:GetStatusBarTexture()

        if indeterminate then
            if fillTexture then fillTexture:Hide() end
            bar.IndeterminateBlock:Show()

            if indeterminateStatic then
                StopIndeterminateAnimation()
                bar.IndeterminateBlock:SetAlpha(STATUSBAR_INDETERMINATE_STATIC_ALPHA)
                indeterminateOffset = STATUSBAR_INDETERMINATE_STATIC_OFFSET
                PositionIndeterminateBlock()
            else
                bar.IndeterminateBlock:SetAlpha(1)
                if bar:IsShown() then
                    StartIndeterminateAnimation()
                end
            end
        else
            if fillTexture then fillTexture:Show() end
            bar.IndeterminateBlock:Hide()
            bar.IndeterminateBlock:SetAlpha(1)
            StopIndeterminateAnimation()
        end
    end

    local function ComputeSeekRatio()
        local scale = bar:GetEffectiveScale()
        if not scale or scale == 0 then return nil end

        local cursorX = select(1, GetCursorPosition()) / scale
        local left = bar:GetLeft()
        local width = bar:GetWidth()
        if not left or not width or width <= 0 then return nil end

        local ratio = (cursorX - left) / width
        if ratio < 0 then
            ratio = 0
        elseif ratio > 1 then
            ratio = 1
        end
        return ratio
    end

    local press = Widgets.NewSeekPress()

    local function SeekToCursor()
        if not canSeek or not press.Move() then return end
        local ratio = ComputeSeekRatio()
        if ratio and opts.onSeek then opts.onSeek(ratio) end
    end

    -- The press that began a seek has ended (mouse up, or the drag's own stop).
    -- Fires opts.onSeekRelease once per press; the second of OnMouseUp and
    -- OnDragStop to arrive finds the press already over and does nothing.
    local function EndSeek()
        if press.End() and opts.onSeekRelease then opts.onSeekRelease() end
    end

    -- Ends a press with no release: the bar was hidden or stopped being
    -- seekable, so no seek must be sent.
    local function AbortSeek()
        press.Abort()
        bar:SetScript("OnUpdate", nil)
    end

    bar:EnableMouse(true)
    bar:RegisterForDrag("LeftButton")
    bar:SetScript("OnMouseDown", function(_, mouseButton)
        if mouseButton == "LeftButton" and canSeek then
            press.Begin()
            SeekToCursor()
        end
    end)
    bar:SetScript("OnMouseUp", function(self, mouseButton)
        if mouseButton == "LeftButton" then
            self:SetScript("OnUpdate", nil)
            EndSeek()
        end
    end)
    -- Drag-follow is bounded to the mouse-down duration only (removed the
    -- instant the drag ends), so there is zero idle OnUpdate cost -- the
    -- same "only while something is actually happening" reasoning as the
    -- indeterminate ticker above, just for a user-interaction-bound case
    -- rather than a time-bound one.
    --
    -- Deliberate: this is the
    -- one OnUpdate in the whole file, and CLAUDE.md's performance rule
    -- reads "use C_Timer.NewTicker, and only while something is actually
    -- animating" -- but a seek drag isn't animating on a schedule, it is
    -- tracking the mouse every single frame the game already renders
    -- regardless, which is exactly what OnUpdate is for and exactly what
    -- every native Blizzard slider/scrollbar drag-follow uses. A
    -- C_Timer.NewTicker here would sample the cursor on a fixed interval
    -- instead of every frame, and the seek handle would visibly lag behind
    -- the mouse during a drag. Do not "fix" this into a ticker.
    bar:SetScript("OnDragStart", function(self)
        if not canSeek then return end
        press.Begin()
        SeekToCursor()
        self:SetScript("OnUpdate", SeekToCursor)
    end)
    bar:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
        EndSeek()
    end)

    -- disabledReason takes priority over the indeterminate message: "why can't I
    -- interact with this at all" (not connected, source doesn't support seeking) is the
    -- more fundamental fact than "this track's length happens to be unknown" -- the same
    -- ordering CreateIconButton's disabled state already implies (disabled wins over any
    -- other hover state). A bar that is both disabled AND indeterminate (e.g. disconnected,
    -- where Progress() also returns nil) shows the disabled reason, not "Unknown length".
    -- opts.hoverText(ratio), when given, names the place under the pointer (a
    -- time, for the seek bar): shown in a tooltip that sits above the bar and
    -- moves along it with the pointer, while the bar can be seeked. A child
    -- frame's OnUpdate does the following, shown only while the pointer is
    -- over the bar; the bar's own OnUpdate belongs to dragging.
    local HOVER_TEXT_GAP = 4 -- between the bar's top and the tooltip
    local hoverTracker, hoverShown, hoverRatio
    local function UpdateHoverText()
        local ratio = canSeek and not indeterminate and ComputeSeekRatio() or nil
        local text = ratio and opts.hoverText(ratio) or nil
        if not text then
            if hoverShown and GameTooltip:GetOwner() == bar then
                GameTooltip:Hide()
            end
            hoverShown, hoverRatio = nil, nil
            return
        end
        -- Something else took the tooltip while it was ours: leave it be.
        if hoverShown and GameTooltip:GetOwner() ~= bar then
            if GameTooltip:IsShown() then
                return
            end
            hoverShown, hoverRatio = nil, nil -- it is free again: show ours anew
        end
        if text ~= hoverShown then
            if GameTooltip:GetOwner() ~= bar then
                GameTooltip:SetOwner(bar, "ANCHOR_NONE")
                hoverRatio = nil
            end
            GameTooltip:SetText(text, 1, 1, 1)
            GameTooltip:Show()
            hoverShown = text
        end
        if ratio ~= hoverRatio then
            hoverRatio = ratio
            GameTooltip:ClearAllPoints()
            GameTooltip:SetPoint("BOTTOM", bar, "TOPLEFT", ratio * bar:GetWidth(), HOVER_TEXT_GAP)
        end
    end
    local function StopHoverText()
        if hoverTracker then hoverTracker:Hide() end
        hoverShown, hoverRatio = nil, nil
    end

    bar:SetScript("OnEnter", function(self)
        if opts.hoverText and canSeek and not indeterminate then
            if not hoverTracker then
                hoverTracker = CreateFrame("Frame", nil, bar)
                hoverTracker:SetScript("OnUpdate", UpdateHoverText)
            end
            hoverShown, hoverRatio = nil, nil
            hoverTracker:Show()
            UpdateHoverText()
            return
        end
        if not canSeek and disabledReason then
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:SetText(disabledReason, 1, 1, 1, 1, true)
            GameTooltip:Show()
        elseif indeterminate then
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:SetText(ns.L.WOWIFY_UI_UNKNOWN_DURATION, 1, 1, 1)
            GameTooltip:Show()
        end
    end)
    bar:SetScript("OnLeave", function()
        StopHoverText()
        GameTooltip:Hide()
    end)

    local function ApplyStyle(theme)
        bar:SetStatusBarTexture(theme.barTexture)
        PaintColor(bar.Bg, theme.barBg)
        PaintColor(bar.BorderTop, theme.barBorder)
        PaintColor(bar.BorderBottom, theme.barBorder)
        PaintColor(bar.BorderLeft, theme.barBorder)
        PaintColor(bar.BorderRight, theme.barBorder)

        local fillTexture = bar:GetStatusBarTexture()
        if fillTexture then
            PaintGradient(fillTexture, theme.barFill)
        end

        PaintGradient(bar.IndeterminateBlock, theme.barFill)
        RefreshIndeterminateVisibility()
    end

    -- OnHide is claimed by AttachThemeAutoRestyle, so the seek abort rides on its
    -- extraOnHide: a bar hidden mid-drag must drop the drag without seeking.
    AttachThemeAutoRestyle(bar, ApplyStyle, RefreshIndeterminateVisibility, function()
        StopIndeterminateAnimation()
        AbortSeek()
        StopHoverText()
    end)

    -- `reason`, like opts.disabledReason, is only ever shown while `value` is false --
    -- stored as nil the instant canSeek becomes true, so a stale reason can never survive
    -- into the enabled state (same discipline as CreateIconButton:SetButtonEnabled).
    function bar:SetCanSeek(value, reason)
        canSeek = value and true or false
        disabledReason = (not canSeek) and reason or nil
        if not canSeek then AbortSeek() end
    end

    -- bar:SetIndeterminate(value, static) -- `static` (default false)
    -- picks the dimmed, parked, non-animated look over the bouncing one;
    -- see this constructor's own header comment for when each applies.
    --
    -- Early-returns via
    -- Widgets.ResolveIndeterminateAction's "none" result when NEITHER
    -- `value` nor `static` actually changed from last time -- this used to
    -- call RefreshIndeterminateVisibility (and therefore
    -- StartIndeterminateAnimation, which unconditionally resets
    -- indeterminateOffset to 0 and replaces the ticker) on every single
    -- call regardless, so a connected source with a still-unknown duration
    -- (RenderSnapshot calls bar:SetProgress(nil) on every state tick) saw
    -- its bounce reset and crawl once a second instead of actually
    -- bouncing.
    function bar:SetIndeterminate(value, static)
        value = value and true or false
        static = static and true or false

        local action = Widgets.ResolveIndeterminateAction(indeterminate, indeterminateStatic, value, static)
        indeterminate = value
        indeterminateStatic = static

        if action ~= "none" then
            RefreshIndeterminateVisibility()
        end
    end

    -- Convenience: mirrors ns.State.Progress()'s own nil-means-
    -- indeterminate contract, so a caller can do
    -- bar:SetProgress(ns.State.Progress()) without an extra branch. Always
    -- the ANIMATED indeterminate look (static=false) -- a nil ratio from a
    -- CONNECTED source (unknown duration) is the "genuinely still working"
    -- case; the disconnected/static case is deliberately NOT reachable
    -- through this convenience (UI/Player.lua calls bar:SetIndeterminate(true,
    -- true) directly for that one), so this function's own contract stays
    -- exactly what its name promises.
    function bar:SetProgress(ratio)
        if ratio == nil then
            bar:SetIndeterminate(true, false)
        else
            bar:SetIndeterminate(false, false)
            bar:SetValue(ratio)
        end
    end

    return bar
end

-- ============================================================================
-- CreateLabel
-- ============================================================================

-- role -> {colour token, size token}. The schema has two colour-ish text
-- tokens for body copy (textBody, textMuted) and three font sizes
-- (fontSizeTitle/Body/Small) for four roles -- this mapping is this file's
-- own design decision, read off the accepted design's actual usage:
-- title (textTitle @ title size), artist (textBody @ body size),
-- album/times (textMuted @ small size), with "small" added for a role
-- that wants the small size WITHOUT the muted dimming (e.g. a percentage
-- readout, a tab label).
local LABEL_ROLE_TOKENS = {
    title = { color = "textTitle", size = "fontSizeTitle" },
    body  = { color = "textBody",  size = "fontSizeBody" },
    muted = { color = "textMuted", size = "fontSizeSmall" },
    small = { color = "textBody",  size = "fontSizeSmall" },
}

-- CreateLabel(parent, role) -- role is "title"|"body"|"muted"|"small".
-- Returns a wrapper Frame (never a bare FontString -- see this file's
-- header comment on why every widget here is a real Frame-derived object)
-- with a :SetText(text) and a :SetTextTruncated(text):
-- ellipsises to the label's own current width (label:GetWidth(), which the
-- caller sets via :SetWidth() or a two-point anchor) using
-- ns.Widgets.Truncate, and attaches a tooltip carrying the full string only
-- when truncation actually happened.
-- A label too long for its width can scroll instead of being cut: it rests at
-- its start, slides left until its end shows, rests there, then slides back.
local MARQUEE_PAUSE_SECONDS = 2
local MARQUEE_SPEED = 25 -- UI units per second
local HOVER_SCROLL_DELAY = 0.4 -- before a text under the pointer starts to move

-- MarqueeOffset(elapsed, overflow) returns how far left the text is shifted
-- `elapsed` seconds into scrolling, where `overflow` is how much wider the
-- text is than its label. Whole units, so the text never sits between pixels.
function Widgets.MarqueeOffset(elapsed, overflow)
    if not overflow or overflow <= 0 then
        return 0
    end
    local travel = overflow / MARQUEE_SPEED
    local half = MARQUEE_PAUSE_SECONDS + travel
    local t = (elapsed or 0) % (2 * half)
    local back = t >= half
    if back then
        t = t - half
    end
    -- Each half is a rest and then a slide; the second half runs the other way.
    local moved = 0
    if t > MARQUEE_PAUSE_SECONDS then
        moved = (t - MARQUEE_PAUSE_SECONDS) * MARQUEE_SPEED
    end
    if back then
        moved = overflow - moved
    end
    return math.floor(moved + 0.5)
end

function Widgets.CreateLabel(parent, role)
    local spec = LABEL_ROLE_TOKENS[role] or LABEL_ROLE_TOKENS.body

    local label = CreateFrame("Frame", nil, parent)
    label.Text = label:CreateFontString(nil, "OVERLAY")
    SetPlaceholderFont(label.Text)
    -- A single "LEFT" anchor (no width)
    -- made the FontString auto-size to its own text and sit flush against
    -- the label's left edge NO MATTER WHAT :SetJustifyH said -- justify only
    -- has anything to align WITHIN once the FontString's own box is wider
    -- than its text. This is what made totalLabel:SetJustifyH("RIGHT")
    -- (UI/Player.lua) a complete no-op: both elapsedLabel and totalLabel
    -- rendered flush-left, directly on top of each other, so only one was
    -- ever visible. Stretching the FontString to the label frame's full
    -- width (LEFT+RIGHT, matching the frame's own :SetWidth() from the
    -- caller) makes LEFT/RIGHT/CENTER justify all actually mean something,
    -- with no visible change for every existing LEFT-justified caller
    -- (flush-left text looks identical whether its box is exactly
    -- text-width or stretched wider).
    label.Text:SetPoint("LEFT", label, "LEFT", 0, 0)
    label.Text:SetPoint("RIGHT", label, "RIGHT", 0, 0)
    label.Text:SetJustifyH("LEFT")
    label.Text:SetWordWrap(false)

    label.fullText = nil
    label.wasTruncated = false
    label.truncateMode = false
    label.scrollMode = false

    -- Ends scrolling and puts the text back where a still label has it.
    local function StopScrolling()
        if not label.scrollMode then
            return
        end
        label.scrollMode = false
        label:SetScript("OnUpdate", nil)
        if label.SetClipsChildren then
            label:SetClipsChildren(false)
        end
        label.Text:ClearAllPoints()
        label.Text:SetPoint("LEFT", label, "LEFT", 0, 0)
        label.Text:SetPoint("RIGHT", label, "RIGHT", 0, 0)
    end

    -- OnUpdate rather than a C_Timer ticker: it only runs while the label is
    -- on screen, and it moves the text only when the whole-unit offset
    -- changes, so a resting title costs one comparison a frame.
    local function OnScrollUpdate(self, elapsed)
        self.scrollElapsed = self.scrollElapsed + elapsed
        local offset = Widgets.MarqueeOffset(self.scrollElapsed, self.scrollOverflow)
        if offset ~= self.scrollOffset then
            self.scrollOffset = offset
            self.Text:SetPoint("LEFT", self, "LEFT", -offset, 0)
        end
    end

    -- A text cut short scrolls to its end and back while the pointer is over
    -- it, and is cut short again when the pointer leaves.
    local function StopHoverScroll()
        if not label.hoverScroll then
            return
        end
        label.hoverScroll = false
        label:SetScript("OnUpdate", nil)
        if label.SetClipsChildren then
            label:SetClipsChildren(false)
        end
        label.Text:ClearAllPoints()
        label.Text:SetPoint("LEFT", label, "LEFT", 0, 0)
        label.Text:SetPoint("RIGHT", label, "RIGHT", 0, 0)
        if label.truncateMode and label.fullText ~= nil then
            label.Text:SetText((Widgets.Truncate(label.fullText, label:GetWidth(), label.Text)))
        end
    end

    local function StartHoverScroll()
        if label.hoverScroll or not label.truncateMode or not label.wasTruncated or label.fullText == nil then
            return
        end
        label.Text:SetText(label.fullText)
        local overflow = (label.Text:GetStringWidth() or 0) - label:GetWidth()
        if overflow <= 0 then
            label.Text:SetText((Widgets.Truncate(label.fullText, label:GetWidth(), label.Text)))
            return
        end
        label.hoverScroll = true
        -- Most of the opening pause is skipped: the pointer asked for it.
        label.scrollElapsed = MARQUEE_PAUSE_SECONDS - HOVER_SCROLL_DELAY
        label.scrollOverflow, label.scrollOffset = overflow, 0
        if label.SetClipsChildren then
            label:SetClipsChildren(true)
        end
        label.Text:ClearAllPoints()
        label.Text:SetPoint("LEFT", label, "LEFT", 0, 0)
        label:SetScript("OnUpdate", OnScrollUpdate)
    end

    -- Takes the mouse only while the text is cut short, so a label that fits
    -- lets clicks and the wheel through to what is behind it.
    function label:RefreshTooltip()
        if self.truncateMode and self.wasTruncated and self.fullText then
            self:EnableMouse(true)
            self:SetScript("OnEnter", StartHoverScroll)
            self:SetScript("OnLeave", StopHoverScroll)
            -- The text changed under the pointer (the next song): scroll on.
            if self.IsMouseOver and self:IsVisible() and self:IsMouseOver() then
                StartHoverScroll()
            end
        else
            StopHoverScroll()
            self:EnableMouse(false)
            self:SetScript("OnEnter", nil)
            self:SetScript("OnLeave", nil)
        end
    end

    function label:SetText(text)
        StopHoverScroll()
        StopScrolling()
        self.truncateMode = false
        self.fullText = text
        self.wasTruncated = false
        self.Text:SetText(text or "")
        self:RefreshTooltip()
    end

    function label:SetTextTruncated(text)
        local width = self:GetWidth()
        local theme = ns.Themes.Current()
        local fontFace = theme.fontFace
        local fontSize = theme[spec.size]

        -- Skip re-measuring/re-cutting when
        -- nothing that could change the result has changed since the last
        -- call. UI/Player.lua's state subscription calls this once per
        -- state tick (once a second during the fixture demo) even when the
        -- title/artist/album text hasn't changed at all, and
        -- Widgets.Truncate does a SetText + GetStringWidth PER CODEPOINT
        -- walked once truncation is actually needed -- a long CJK title
        -- cost roughly that many forced text measurements, every tick, for
        -- no reason. Width, text and the label's own font (face + size --
        -- a fontSize* theme edit can change the real cut point at the SAME
        -- pixel width) are the only three inputs Truncate's result can
        -- depend on; unchanged on all three guarantees the same output.
        if self.truncateMode
            and self.fullText == text
            and self.lastTruncateWidth == width
            and self.lastTruncateFontFace == fontFace
            and self.lastTruncateFontSize == fontSize
        then
            return
        end

        StopHoverScroll()
        StopScrolling()
        self.truncateMode = true
        self.fullText = text
        self.lastTruncateWidth = width
        self.lastTruncateFontFace = fontFace
        self.lastTruncateFontSize = fontSize

        local truncated, wasTruncated = Widgets.Truncate(text, width, self.Text)
        self.Text:SetText(truncated)
        self.wasTruncated = wasTruncated
        self:RefreshTooltip()
    end

    -- Shows the whole text: as it is when it fits, otherwise scrolling inside
    -- the label's width. The tooltip still gives the full text at once.
    function label:SetTextScrolling(text)
        local width = self:GetWidth()
        local theme = ns.Themes.Current()
        local fontFace = theme.fontFace
        local fontSize = theme[spec.size]

        -- Same reasoning as SetTextTruncated: called every state tick, so
        -- unchanged inputs must not restart the scroll.
        if self.scrollMode
            and self.fullText == text
            and self.lastTruncateWidth == width
            and self.lastTruncateFontFace == fontFace
            and self.lastTruncateFontSize == fontSize
        then
            return
        end

        StopHoverScroll()
        StopScrolling()
        self.Text:SetText(text or "")
        local overflow = (self.Text:GetStringWidth() or 0) - width
        if overflow <= 0 then
            self:SetTextTruncated(text) -- it fits: nothing to scroll
            return
        end

        self.scrollMode = true
        self.truncateMode = false
        self.fullText = text
        self.lastTruncateWidth = width
        self.lastTruncateFontFace = fontFace
        self.lastTruncateFontSize = fontSize
        self.wasTruncated = true
        self.scrollElapsed, self.scrollOverflow, self.scrollOffset = 0, overflow, 0

        -- UNVERIFIED: that Frame:SetClipsChildren exists on Forever and also
        -- clips the frame's own font strings, not only child frames.
        if self.SetClipsChildren then
            self:SetClipsChildren(true)
        end
        -- One anchor and no width: the font string takes its text's full
        -- width, and the anchor's x offset is what scrolls it.
        self.Text:ClearAllPoints()
        self.Text:SetPoint("LEFT", self, "LEFT", 0, 0)
        self:SetScript("OnUpdate", OnScrollUpdate)
        self:RefreshTooltip()
    end

    -- Callers used to reach into label.Text directly
    -- (label.Text:SetJustifyH/:SetWordWrap) to centre or wrap a label -- the exact "reaching
    -- past this file's documented constructors/setters" every other CreateXxx constructor in
    -- this file is careful never to require. These two delegate to the same internal
    -- FontString so a caller never needs to know label.Text exists at all.
    function label:SetJustifyH(justify)
        self.Text:SetJustifyH(justify)
    end

    function label:SetWordWrap(wrap)
        self.Text:SetWordWrap(wrap)
    end

    local function ApplyStyle(theme)
        local color = theme[spec.color]
        local size = theme[spec.size]
        ns.Themes.SetFont(label.Text, theme, size, "")
        label.Text:SetTextColor(color.r, color.g, color.b, color.a)

        -- A theme switch can change fontSize*, which moves the real cut
        -- point -- re-run truncation under the new font rather than
        -- leaving a stale cut (or a now-too-long un-cut string) in place.
        if label.truncateMode and label.fullText ~= nil then
            label:SetTextTruncated(label.fullText)
        elseif label.scrollMode then
            label:SetTextScrolling(label.fullText)
        end
    end

    AttachThemeAutoRestyle(label, ApplyStyle, nil, StopHoverScroll)

    return label
end

-- ============================================================================
-- CreateDivider
-- ============================================================================

local DIVIDER_HEIGHT = 1

-- CreateDivider(parent). dividerStyle == "none" hides it entirely.
-- dividerStyle == "line" picks the atlas vs. plain-colour-line look based on
-- buttonStyle (reusing that same native-vs-flat axis, since the schema has
-- no separate "divider is flat" flag of its own): "native"-family themes
-- (Azeroth, Parchment) get Blizzard's real Options_HorizontalDivider atlas
-- (used live by Blizzard's own Settings list
-- rows); "flat" (Minimal) gets a plain 1px line tinted with panelBorder --
-- the schema has no dedicated "divider colour" token, and panelBorder is
-- the same rim colour every flat theme already uses for everything else.
function Widgets.CreateDivider(parent)
    local divider = CreateFrame("Frame", nil, parent)
    divider:SetHeight(DIVIDER_HEIGHT)

    divider.Atlas = divider:CreateTexture(nil, "ARTWORK")
    divider.Atlas:SetAllPoints(divider)
    divider.Line = divider:CreateTexture(nil, "ARTWORK")
    divider.Line:SetAllPoints(divider)

    local function ApplyStyle(theme)
        if theme.dividerStyle == "none" then
            divider.Atlas:Hide()
            divider.Line:Hide()
            return
        end

        local isNative = theme.buttonStyle == "native"
        divider.Atlas:SetShown(isNative)
        divider.Line:SetShown(not isNative)

        if isNative then
            divider.Atlas:SetAtlas("Options_HorizontalDivider")
        else
            PaintColor(divider.Line, theme.panelBorder)
        end
    end

    AttachThemeAutoRestyle(divider, ApplyStyle)

    return divider
end

-- ============================================================================
-- CreateArtFrame
-- ============================================================================

local ART_FRAME_DEFAULT_SIZE = 64
local ART_FRAME_BORDER_THICKNESS = 1
local ART_FRAME_FADE_SECONDS = 0.2

-- CreateArtFrame(parent, size). Square art region with an artBorder-coloured
-- 1px edge; shows a themed flat placeholder fill (panelBg's top stop, no
-- separate token for this) rather than a blank hole when there is no art --
-- "no data source at all" is the normal state today, so the
-- placeholder has to look deliberate, not broken (same spirit as
-- CreateIconButton's disabled styling).
-- frame:SetArt({ atlas = ... } | { texture = ... } | nil) swaps between the
-- two; nil (or never calling it) is the placeholder state.
function Widgets.CreateArtFrame(parent, size)
    size = size or ART_FRAME_DEFAULT_SIZE

    local frame = CreateFrame("Frame", nil, parent)
    frame:SetSize(size, size)
    frame.hasArt = false

    frame.Placeholder = frame:CreateTexture(nil, "BACKGROUND")
    frame.Placeholder:SetAllPoints(frame)

    -- The previous image, held under Art while a new one fades in over it.
    frame.ArtBack = frame:CreateTexture(nil, "ARTWORK", nil, -1)
    frame.ArtBack:SetAllPoints(frame)
    frame.ArtBack:Hide()

    frame.Art = frame:CreateTexture(nil, "ARTWORK", nil, 0)
    frame.Art:SetAllPoints(frame)
    frame.Art:Hide()

    frame.Border = {}
    frame.Border.Top = frame:CreateTexture(nil, "BORDER")
    Widgets.SetHairline(frame.Border.Top, "h", ART_FRAME_BORDER_THICKNESS)
    frame.Border.Top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    frame.Border.Top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)

    frame.Border.Bottom = frame:CreateTexture(nil, "BORDER")
    Widgets.SetHairline(frame.Border.Bottom, "h", ART_FRAME_BORDER_THICKNESS)
    frame.Border.Bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
    frame.Border.Bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)

    frame.Border.Left = frame:CreateTexture(nil, "BORDER")
    Widgets.SetHairline(frame.Border.Left, "w", ART_FRAME_BORDER_THICKNESS)
    frame.Border.Left:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    frame.Border.Left:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)

    frame.Border.Right = frame:CreateTexture(nil, "BORDER")
    Widgets.SetHairline(frame.Border.Right, "w", ART_FRAME_BORDER_THICKNESS)
    frame.Border.Right:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    frame.Border.Right:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)

    frame:EnableMouse(true)
    frame:SetScript("OnEnter", function(self)
        if not self.hasArt then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(ns.L.WOWIFY_UI_NO_ART, 1, 1, 1)
            GameTooltip:Show()
        end
    end)
    frame:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    local function ApplyStyle(theme)
        PaintColor(frame.Placeholder, theme.panelBg.from)
        for _, edge in pairs(frame.Border) do
            PaintColor(edge, theme.artBorder)
        end
    end

    AttachThemeAutoRestyle(frame, ApplyStyle)

    -- One reusable fade-in on the Art texture; absent when the client (or the
    -- headless stub) has no animation API, in which case images cut in.
    local fade
    if frame.Art.CreateAnimationGroup then
        fade = frame.Art:CreateAnimationGroup()
        local alpha = fade:CreateAnimation("Alpha")
        alpha:SetFromAlpha(0)
        alpha:SetToAlpha(1)
        alpha:SetDuration(ART_FRAME_FADE_SECONDS)
        fade:SetToFinalAlpha(true)
        -- A Stop() also fires OnFinished (requested = true); only a fade that
        -- ran to its end releases the back image.
        fade:SetScript("OnFinished", function(_, requested)
            if not requested then
                frame.ArtBack:Hide()
            end
        end)
    end

    local function PaintImage(texture, image)
        if image.atlas then
            texture:SetAtlas(image.atlas)
        else
            texture:SetTexture(image.texture)
        end
    end

    -- The image last set on Art ({ atlas = ... } or { texture = ... }), and its
    -- identity key ("atlas:<name>" / "texture:<path>"); both nil with no image.
    local shownImage, shownKey

    function frame:SetArt(art)
        local key
        if art then
            if art.atlas then
                key = "atlas:" .. art.atlas
            elseif art.texture then
                key = "texture:" .. tostring(art.texture)
            end
        end

        -- Called on every render: the usual case is the image already shown.
        if key == shownKey then
            return
        end
        local image = key and { atlas = art.atlas, texture = art.texture } or nil
        local previous = shownImage
        shownImage, shownKey = image, key

        if fade then
            fade:Stop()
        end
        self.ArtBack:Hide()

        if not image then
            self.hasArt = false
            self.Art:Hide()
            self.Placeholder:Show()
            return
        end

        self.hasArt = true
        -- Image to image crossfades from the old one; from the placeholder the
        -- new image fades in over it, which stays shown underneath.
        if fade and previous then
            PaintImage(self.ArtBack, previous)
            self.ArtBack:Show()
        end
        PaintImage(self.Art, image)
        self.Art:Show()
        if fade then
            fade:Play()
        end
    end

    return frame
end
