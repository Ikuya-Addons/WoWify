local _, ns = ...

-- The uplink: a row of CELLS coloured squares, each one RGB byte triple, which
-- the companion reads by capturing this screen region. 24 cells = 72 bytes per
-- strip frame. The 263-byte protocol ceiling belongs to the DOWNLINK; anything
-- sent here must fit in 72 bytes and is REFUSED (never truncated, which would
-- fail CRC at the far end and look like a flaky channel) when it does not.
--
-- Byte i (0-based) is channel i%3 (0=R,1=G,2=B) of cell floor(i/3), per the
-- golden.json "strip" section that the companion's Go decoder is also pinned to.
--
-- Idle is all zero bytes. Every data frame starts with magic 0x57, so an idle
-- strip can never be mistaken for data. A short message is zero-padded; the
-- protocol header's length field tells the decoder where it ends.
--
-- Pure logic (encoding, nonce, announce loop) never touches a frame; only
-- Render does, so all of it is testable headless. No OnUpdate: the strip is
-- redrawn only when its contents change, and the announce loop is a C_Timer.

ns.Link = ns.Link or {}
local Strip = {}
ns.Link.Strip = Strip

local CELLS = 24
local CELL_PX = 2                  -- physical pixels per cell edge
local BYTES = CELLS * 3            -- 72
local HEADER, CRC = 7, 1
local MAX_PAYLOAD = BYTES - HEADER - CRC -- 64
local ANNOUNCE_SECONDS = 1

Strip.CELLS, Strip.BYTES, Strip.MAX_PAYLOAD = CELLS, BYTES, MAX_PAYLOAD

local current = {}                 -- BYTES integers, the frame on the strip
for i = 1, BYTES do current[i] = 0 end

local emits = 0
local seq = 0
local frame, textures
local shown = false
local announceBytes, announceTicker

local function ValidBytes(bytes)
    if type(bytes) ~= "table" then return false, "not a table" end
    for i = 1, #bytes do
        local v = bytes[i]
        if type(v) ~= "number" or v < 0 or v > 255 or v % 1 ~= 0 then
            return false, "bad byte at " .. i
        end
    end
    return true
end

-- Same layout as companion protocol.Encode for one chunk (index 0, count 1).
-- Returns nil, reason if the payload will not fit one strip frame.
function Strip.EncodeFrame(msgType, frameSeq, payload)
    local ok, err = ValidBytes(payload)
    if not ok then return nil, err end
    if #payload > MAX_PAYLOAD then
        return nil, ("payload %d bytes exceeds the %d the strip carries"):format(#payload, MAX_PAYLOAD)
    end
    local P = ns.Link.Protocol
    local f = { P.MAGIC0, P.MAGIC1, msgType, frameSeq % 256, 0, 1, #payload }
    for i = 1, #payload do f[#f + 1] = payload[i] end
    f[#f + 1] = P.CRC8(f)
    return f
end

function Strip.CellColors()
    local cells = {}
    for c = 1, CELLS do
        local o = (c - 1) * 3
        cells[c] = { current[o + 1], current[o + 2], current[o + 3] }
    end
    return cells
end

-- Physical pixel in this frame's units. Guarded: headless / early load.
local function PixelSize()
    local scale = UIParent and UIParent.GetEffectiveScale and UIParent:GetEffectiveScale() or 1
    local physH = 768
    if GetPhysicalScreenSize then
        local _, h = GetPhysicalScreenSize()
        if h and h > 0 then physH = h end
    end
    if not scale or scale <= 0 then scale = 1 end
    return (768 / physH) / scale
end

local function Render()
    if not frame then return end
    for c = 1, CELLS do
        local o = (c - 1) * 3
        textures[c]:SetColorTexture(current[o + 1] / 255, current[o + 2] / 255, current[o + 3] / 255, 1)
    end
end

local function Layout()
    if not frame then return end
    local px = PixelSize()
    frame:SetSize(CELLS * CELL_PX * px, CELL_PX * px)
    for c = 1, CELLS do
        textures[c]:ClearAllPoints()
        textures[c]:SetSize(CELL_PX * px, CELL_PX * px)
        textures[c]:SetPoint("LEFT", frame, "LEFT", (c - 1) * CELL_PX * px, 0)
    end
end

function Strip.Show()
    shown = true
    if not frame then
        if not CreateFrame then return end
        frame = CreateFrame("Frame", nil, UIParent)
        frame:SetFrameStrata("TOOLTIP")
        frame:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", 0, 0)
        textures = {}
        for c = 1, CELLS do
            textures[c] = frame:CreateTexture(nil, "OVERLAY")
        end
        Layout()
        Render()
        -- A cell is a whole number of screen pixels only for the scale it was
        -- laid out at, so a new UI scale or window size lays the strip out again.
        frame:SetScript("OnEvent", Layout)
        pcall(frame.RegisterEvent, frame, "UI_SCALE_CHANGED")
        pcall(frame.RegisterEvent, frame, "DISPLAY_SIZE_CHANGED")
    end
    Layout() -- scale may have changed since last shown
    frame:Show()
end

function Strip.Hide()
    shown = false
    if frame then frame:Hide() end
end

function Strip.IsShown() return shown end

-- Puts up to 72 bytes on the strip, zero-padded. Returns true, or false and a
-- reason; on refusal the strip is left exactly as it was.
function Strip.SendBytes(bytes)
    local ok, err = ValidBytes(bytes)
    if not ok then return false, err end
    if #bytes > BYTES then
        return false, ("%d bytes exceeds the %d-byte strip"):format(#bytes, BYTES)
    end
    for i = 1, BYTES do current[i] = bytes[i] or 0 end
    emits = emits + 1
    Render()
    return true
end

function Strip.Idle()
    for i = 1, BYTES do current[i] = 0 end
    Render()
end

function Strip.GetEmitCount() return emits end

-- Builds a command frame without putting it on the strip. seq advances so the
-- companion can tell a repeat of the same command (the same frame, re-shown)
-- from a new one. A caller that repeats a command re-sends THESE bytes.
function Strip.BuildCommand(payload)
    local f, err = Strip.EncodeFrame(ns.Link.Protocol.MSG_COMMAND, seq + 1, payload)
    if not f then return nil, err end
    seq = (seq + 1) % 256
    return f
end

-- A command message, sent now.
function Strip.SendCommand(payload)
    local f, err = Strip.BuildCommand(payload)
    if not f then return false, err end
    return Strip.SendBytes(f)
end

-- nonce is a uint32, or Reader's 8-hex-digit rendering of one. Goes out as the
-- numeric value, 4 bytes big-endian (the companion's uint32), not as text.
local function NonceBytes(nonce)
    local v = nonce
    if type(nonce) == "string" then
        if not nonce:match("^%x%x%x%x%x%x%x%x$") then return nil, "nonce must be 8 hex digits" end
        v = tonumber(nonce, 16)
    end
    if type(v) ~= "number" or v < 0 or v >= 4294967296 or v % 1 ~= 0 then
        return nil, "nonce out of uint32 range"
    end
    return { math.floor(v / 16777216) % 256, math.floor(v / 65536) % 256,
             math.floor(v / 256) % 256, v % 256 }
end

-- The hello is the nonce then the session token this load read from the
-- sentinel (0: none read, or not read yet), 4 bytes each, big-endian. The
-- companion rotates the sentinel when it hears its current token reported.
local sessionToken = 0
local announceNonce

local function HelloFrame(nonce)
    local payload, err = NonceBytes(nonce)
    if not payload then return nil, err end
    local token = NonceBytes(sessionToken)
    for i = 1, 4 do payload[4 + i] = token[i] end
    return Strip.EncodeFrame(ns.Link.Protocol.MSG_HELLO, 0, payload)
end

-- The hello for `nonce` with the current session token, as bytes for
-- SendBytes, without putting anything on the strip. Session queues one to
-- re-introduce itself to a companion that has dropped it (the player was
-- hidden for long, or the game was minimised) while the link believes it is up.
function Strip.BuildHello(nonce)
    return HelloFrame(nonce)
end

function Strip.IsAnnouncing() return announceTicker ~= nil end

-- Sets the token carried by every later hello. The sentinel is read a frame
-- or so after the link starts, so the first hellos carry 0.
function Strip.SetSessionToken(token)
    if type(token) ~= "number" or token < 0 or token >= 4294967296 or token % 1 ~= 0 then token = 0 end
    sessionToken = token
    if announceTicker and announceNonce then
        announceBytes = HelloFrame(announceNonce) or announceBytes
    end
end

-- Emits MsgHello now and keeps re-emitting every second until StopAnnounce:
-- the companion may start after the game, so one announcement could go
-- unseen forever. Anything else put on the strip meanwhile is replaced.
-- `extra`, when given, is called on every second tick and may return one more
-- frame (a byte array) to show in place of the hello for that second, so a
-- disconnected addon can alternate "who I am" with "where to answer".
-- `extra` returning nil means "nothing to say on this tick": the strip is
-- left exactly as it is, NOT put back to the hello. Re-showing the hello
-- there would be harmless on the wire but it is a re-render, and the caller
-- that returns nil is the one telling us to go quiet (Session does it while
-- the player is hidden, where naming a generation would burn paths for the
-- rest of the client session). The hello still goes out on every tick where
-- `extra` is not consulted, so a companion can always learn the nonce.
function Strip.Announce(nonce, extra)
    local f, err = HelloFrame(nonce)
    if not f then return false, err end
    Strip.StopAnnounce()
    announceNonce = nonce
    announceBytes = f
    Strip.SendBytes(announceBytes)
    local tick = 0
    announceTicker = C_Timer.NewTicker(ANNOUNCE_SECONDS, function()
        tick = tick + 1
        local bytes = announceBytes
        if extra and tick % 2 == 1 then bytes = extra() end -- nil: show nothing
        if bytes then Strip.SendBytes(bytes) end
    end)
    return true
end

function Strip.StopAnnounce()
    if announceTicker then announceTicker:Cancel() end
    local was = announceTicker ~= nil
    announceTicker, announceBytes, announceNonce = nil, nil, nil
    if was then Strip.Idle() end
end

-- Self-driving announce: say hello while State.connected is false, go quiet
-- once it is true, and resume if it drops (a restarted companion has lost the
-- nonce and can only recover by hearing it again). Ingest sets connected on
-- every applied payload, so nobody else has to call StopAnnounce.
local unsubscribe

function Strip.Start(nonce, extra)
    Strip.Stop()
    local function Sync(_, state)
        if state.connected then
            Strip.StopAnnounce()
        elseif not Strip.IsAnnouncing() then
            Strip.Announce(nonce, extra)
        end
    end
    unsubscribe = ns.State.Subscribe("connected", Sync)
    Sync(nil, ns.State.Get())
end

function Strip.Stop()
    if unsubscribe then unsubscribe() end
    unsubscribe = nil
    Strip.StopAnnounce()
end
