local _, ns = ...

-- The slot meter: the addon has no file I/O, so the companion answers by
-- replacing a placeholder file with a real font whose glyph ADVANCE WIDTHS are
-- the bytes of the message, and this reads them back by measuring text.
-- Design: docs/superpowers/specs/2026-12-12-wowify-slot-channel-design.md.
-- Evidence (live client 1.60.1 build 71346): spike/WoWifyProbe/README.md.
--
-- What the client does, and what callers must therefore honour:
--   * SetFont THROWS for a path that was not on disk when the UI loaded. A file
--     created later does not exist as far as the client is concerned.
--   * SetFont RETURNS FALSE the first time for an addon font and the font is
--     usable a frame later. The return value is not "is this a font" and is
--     ignored here; Calibrate is the only test of usability.
--   * A path's content is read at its first SetFont and fixed from then on, so
--     a slot may be opened once per client session. Opening one the companion
--     has not answered yet spends it.
--   * Until the new font arrives the widget still measures with whatever font
--     it had before. Nothing here can tell those apart: the reader verifies
--     the slot number and nonce carried in the data, which is what makes a
--     stale font harmless.
--
-- Byte i is the glyph at U+E000+i. '!' is a glyph as wide as byte 0 and '"'
-- one as wide as byte 255; every width is mapped onto that span, so the UI
-- scale cancels. '~' trails every measured string because a lone glyph's
-- width is its ink, not its advance.

ns.Link = ns.Link or {}
local Probe = {}
ns.Link.Probe = Probe

local FONT_SIZE = 64
local DATA_BASE = 0xE000
local CAL_LOW, CAL_HIGH, TRAILER = "!", '"', "~"
-- The companion builds its fonts from the same numbers (golden.json "slots").
Probe.FONT_SIZE, Probe.DATA_BASE = FONT_SIZE, DATA_BASE
Probe.CAL_LOW, Probe.CAL_HIGH, Probe.TRAILER = CAL_LOW, CAL_HIGH, TRAILER
-- Widths come back in whole pixels, so a correct read is an integer almost
-- exactly (worst error measured: 0.000). Anything further off is not data.
local TOLERANCE = 0.2

local floor, abs, char = math.floor, math.abs, string.char

-- WoW never garbage-collects a region, so one FontString serves every slot.
-- It sits on UIParent at alpha 0: that is the configuration measured in the
-- live client (a string on a hidden frame was not shown to work).
local meter
local low, range

local function Meter()
    if not meter then
        local parent = UIParent or CreateFrame("Frame")
        meter = parent:CreateFontString(nil, "BACKGROUND")
        if UIParent then meter:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0) end
        meter:SetAlpha(0)
        pcall(meter.SetWordWrap, meter, false)
    end
    return meter
end

-- UTF-8 for U+E000+i, memoised: three bytes for the whole Private Use Area.
local glyphs = {}
local function Glyph(i)
    local g = glyphs[i]
    if not g then
        local c = DATA_BASE + i
        g = char(0xE0 + floor(c / 4096), 0x80 + floor(c / 64) % 64, 0x80 + c % 64) .. TRAILER
        glyphs[i] = g
    end
    return g
end

local function Width(text)
    meter:SetText(text)
    return meter:GetStringWidth()
end

-- Points the meter at a slot file. Returns false when the client does not
-- know the path at all (the pool is not installed, or was created after this
-- UI load); true otherwise, which says nothing about whether it holds data.
function Probe.Open(path)
    local fontString = Meter()
    low, range = nil, nil
    return (pcall(fontString.SetFont, fontString, path, FONT_SIZE, ""))
end

-- True once the meter's current font carries the calibration span. Call it
-- again each frame until it does; ReadByte needs it to have succeeded.
function Probe.Calibrate()
    if not meter then return false end
    local ok, lo, hi = pcall(function() return Width(CAL_LOW .. TRAILER), Width(CAL_HIGH .. TRAILER) end)
    if not ok or type(lo) ~= "number" or type(hi) ~= "number" or lo <= 0 or hi - lo <= 0 then
        low, range = nil, nil
        return false
    end
    low, range = lo, hi - lo
    return true
end

-- The value of data byte i (0-based), or nil when the width is not a byte.
function Probe.ReadByte(i)
    if not range then return nil end
    local v = (Width(Glyph(i)) - low) * 255 / range
    local r = floor(v + 0.5)
    if r < 0 or r > 255 or abs(v - r) > TOLERANCE then return nil end
    return r
end
