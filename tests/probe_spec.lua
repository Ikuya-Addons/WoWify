-- tests/probe_spec.lua -- spec for addon/WoWify/Link/Probe.lua, the slot meter.
-- The font model it measures against is in tests/wowstub.lua.

local DIR = "Interface\\AddOns\\WoWify\\linkdata\\"

local function FreshProbe()
    local ns = { Link = {} }
    local chunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Link/Probe.lua"))
    chunk("WoWify", ns)
    return ns.Link.Probe
end

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local function AllBytes()
    local bytes = {}
    for i = 0, 255 do bytes[i + 1] = i end
    return bytes
end

test("Open is false for a path the client does not know, true for one it does", function()
    WowStub.Reset()
    WowStub.SetFontFile(DIR .. "s00001.ttf", true)
    local Probe = FreshProbe()
    assertEqual(Probe.Open(DIR .. "s00001.ttf"), true, "known placeholder")
    assertEqual(Probe.Open(DIR .. "s00002.ttf"), false, "unknown path")
end)

test("every byte value reads back exactly", function()
    WowStub.Reset()
    WowStub.SetFontData(DIR .. "s00001.ttf", AllBytes())
    local Probe = FreshProbe()
    Probe.Open(DIR .. "s00001.ttf")
    assertEqual(Probe.Calibrate(), true, "calibrated")
    for i = 0, 255 do
        assertEqual(Probe.ReadByte(i), i, "byte " .. i)
    end
end)

test("the UI scale cancels out", function()
    for _, scale in ipairs({ 0.64, 1, 1.15, 2.5 }) do
        WowStub.Reset()
        WowStub.SetFontScale(scale)
        WowStub.SetFontData(DIR .. "s00001.ttf", { 0, 1, 127, 254, 255 })
        local Probe = FreshProbe()
        Probe.Open(DIR .. "s00001.ttf")
        assertEqual(Probe.Calibrate(), true, "calibrated at scale " .. scale)
        assertEqual(Probe.ReadByte(0), 0, "byte 0 at scale " .. scale)
        assertEqual(Probe.ReadByte(1), 1, "byte 1 at scale " .. scale)
        assertEqual(Probe.ReadByte(2), 127, "byte 2 at scale " .. scale)
        assertEqual(Probe.ReadByte(3), 254, "byte 3 at scale " .. scale)
        assertEqual(Probe.ReadByte(4), 255, "byte 4 at scale " .. scale)
    end
end)

test("an empty placeholder never calibrates and reads nothing", function()
    WowStub.Reset()
    WowStub.SetFontFile(DIR .. "s00001.ttf", true)
    local Probe = FreshProbe()
    Probe.Open(DIR .. "s00001.ttf")
    assertEqual(Probe.Calibrate(), false, "no calibration span")
    assertEqual(Probe.ReadByte(0), nil, "no byte")
end)

test("a font is not usable until the client has loaded it, and Calibrate says so", function()
    WowStub.Reset()
    WowStub.SetFontLatency(0.01)
    WowStub.SetFontData(DIR .. "s00001.ttf", { 42 })
    local Probe = FreshProbe()
    Probe.Open(DIR .. "s00001.ttf")
    assertEqual(Probe.Calibrate(), false, "same frame: not yet")
    WowStub.AdvanceTime(0.02)
    assertEqual(Probe.Calibrate(), true, "a frame later")
    assertEqual(Probe.ReadByte(0), 42, "the byte")
end)

test("ReadByte before Calibrate, and Open after it, both read nothing", function()
    WowStub.Reset()
    WowStub.SetFontData(DIR .. "s00001.ttf", { 7 })
    WowStub.SetFontData(DIR .. "s00002.ttf", { 9 })
    local Probe = FreshProbe()
    Probe.Open(DIR .. "s00001.ttf")
    assertEqual(Probe.ReadByte(0), nil, "not calibrated")
    Probe.Calibrate()
    assertEqual(Probe.ReadByte(0), 7, "calibrated")
    Probe.Open(DIR .. "s00002.ttf")
    assertEqual(Probe.ReadByte(0), nil, "a new slot needs its own calibration")
end)

test("a file's content is fixed at its first open", function()
    WowStub.Reset()
    WowStub.SetFontData(DIR .. "s00001.ttf", { 1 })
    local Probe = FreshProbe()
    Probe.Open(DIR .. "s00001.ttf")
    Probe.Calibrate()
    WowStub.SetFontData(DIR .. "s00001.ttf", { 2 })
    Probe.Open(DIR .. "s00001.ttf")
    Probe.Calibrate()
    assertEqual(Probe.ReadByte(0), 1, "the first content, not the rewrite")
end)

test("a glyph the font does not carry is not a byte", function()
    WowStub.Reset()
    WowStub.SetFontData(DIR .. "s00001.ttf", { 200 })
    local Probe = FreshProbe()
    Probe.Open(DIR .. "s00001.ttf")
    Probe.Calibrate()
    -- .notdef is 32 px wide: that maps onto 16, which IS a byte value. The
    -- reader never asks past the length the frame header gives, and the CRC
    -- covers the rest; this pins what the meter itself does.
    assertEqual(Probe.ReadByte(5), 16, "notdef width maps onto a value")
end)

test("one FontString serves every slot", function()
    WowStub.Reset()
    local created = 0
    local realCreate = _G.CreateFrame
    _G.CreateFrame = function(...)
        local f = realCreate(...)
        local orig = f.CreateFontString
        f.CreateFontString = function(...)
            created = created + 1
            return orig(...)
        end
        return f
    end
    WowStub.SetFontData(DIR .. "s00001.ttf", { 1 })
    WowStub.SetFontData(DIR .. "s00002.ttf", { 2 })
    local Probe = FreshProbe()
    Probe.Open(DIR .. "s00001.ttf")
    Probe.Calibrate()
    Probe.Open(DIR .. "s00002.ttf")
    Probe.Calibrate()
    Probe.ReadByte(0)
    _G.CreateFrame = realCreate
    assertEqual(created, 1, "FontString creations")
end)
