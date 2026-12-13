local _, ns = ...

-- Wire format shared with companion/internal/protocol/frame.go. The two must
-- behave identically; both run companion/internal/protocol/testdata/golden.json.
--
-- A frame is the bits of one generation packed into bytes:
--   magic(2) type(1) seq(1) index(1) count(1) length(1) payload(length) crc8(1)
-- The header is HEADER_BYTES (7, 56 bits), fixed. A reader fetches the header,
-- calls DecodeHeader to learn length, then fetches exactly length*8+8 more
-- bits (payload plus CRC). The CRC covers every byte before it. Indices are
-- 0-based. The addon only decodes frames; it never encodes them. Bytes are
-- plain Lua arrays of integers 0-255.
--
-- length is read before the CRC can be verified, so a corrupt length is only
-- caught by the CRC check one step later and the frame is then discarded.
-- Never trust length for anything but sizing the next read.

ns.Link = ns.Link or {}
local Protocol = {}
ns.Link.Protocol = Protocol

Protocol.HEADER_BYTES = 7
Protocol.HEADER_BITS = Protocol.HEADER_BYTES * 8 -- 56
Protocol.MAX_CHUNK_PAYLOAD = 255
Protocol.FRAME_BYTES = Protocol.HEADER_BYTES + Protocol.MAX_CHUNK_PAYLOAD + 1
-- A MAXIMUM, not a fixed size: most frames are far shorter. Encoders start
-- another generation rather than exceed it.
Protocol.BITS_PER_GENERATION = Protocol.FRAME_BYTES * 8
Protocol.MAGIC0 = 0x57
Protocol.MAGIC1 = 0x46

Protocol.MSG_HELLO = 0x01
Protocol.MSG_COMMAND = 0x02
Protocol.MSG_STATE = 0x03
-- addon to companion: "answer me in slot S", S a uint32 big-endian.
Protocol.MSG_REQUEST = 0x04

-- MSG_COMMAND payloads (companion/internal/protocol/command.go). play, pause,
-- next, prev = [id]; seek = [id, ms u32 BE]; shuffle = [id, 0|1];
-- repeat = [id, 0|1|2 (off, all, one)].
Protocol.CMD_PLAY = 0x01
Protocol.CMD_PAUSE = 0x02
Protocol.CMD_NEXT = 0x03
Protocol.CMD_PREV = 0x04
Protocol.CMD_SEEK = 0x05
Protocol.CMD_SHUFFLE = 0x06
Protocol.CMD_REPEAT = 0x07

-- EncodeCommand builds a command payload as a byte array. arg is ignored for
-- commands that carry none.
function Protocol.EncodeCommand(id, arg)
    arg = arg or 0
    if id == Protocol.CMD_SEEK then
        local ms = math.floor(arg)
        return { id, math.floor(ms / 16777216) % 256, math.floor(ms / 65536) % 256,
            math.floor(ms / 256) % 256, ms % 256 }
    elseif id == Protocol.CMD_SHUFFLE or id == Protocol.CMD_REPEAT then
        return { id, arg }
    end
    return { id }
end

-- CRC-8, polynomial 0x07, init 0x00, no reflection, no final XOR. Lua 5.1 has
-- no bitwise operators, so this is arithmetic. CRC8("123456789") == 0xF4.
function Protocol.CRC8(bytes, last)
    local crc = 0
    for i = 1, last or #bytes do
        -- XOR crc with the byte, bit by bit.
        local a, b, x, bitv = crc, bytes[i], 0, 1
        for _ = 1, 8 do
            if (a % 2) ~= (b % 2) then x = x + bitv end
            a, b, bitv = math.floor(a / 2), math.floor(b / 2), bitv * 2
        end
        crc = x
        for _ = 1, 8 do
            if crc >= 0x80 then
                -- (crc << 1) & 0xFF, then XOR 0x07 (low three bits).
                local s = (crc * 2) % 256
                local low = s % 8
                local hi = s - low
                -- 0x07 XOR low: complement of low within three bits.
                crc = hi + (7 - low)
            else
                crc = crc * 2
            end
        end
    end
    return crc
end

-- DecodeHeader parses the first HEADER_BYTES of a frame. Returns
-- msgType, seq, chunkIndex, chunkCount, length, or nil, reason. Checks magic
-- and chunk numbers only; length is unverified until DecodeFrame checks the CRC.
function Protocol.DecodeHeader(bytes)
    if type(bytes) ~= "table" or #bytes < Protocol.HEADER_BYTES then
        return nil, "short header"
    end
    if bytes[1] ~= Protocol.MAGIC0 or bytes[2] ~= Protocol.MAGIC1 then
        return nil, "bad magic"
    end
    local index, count = bytes[5], bytes[6]
    if count == 0 or index >= count then return nil, "bad chunk index" end
    return bytes[3], bytes[4], index, count, bytes[7]
end

-- DecodeFrame validates one whole frame: header, exact length, CRC. Returns a
-- table { msgType, seq, index, count, length, payload = {bytes} } or nil, reason.
function Protocol.DecodeFrame(bytes)
    if type(bytes) ~= "table" then return nil, "not a table" end
    local n = #bytes
    if n < Protocol.HEADER_BYTES + 1 or n > Protocol.FRAME_BYTES then
        return nil, "bad length"
    end
    for i = 1, n do
        local v = bytes[i]
        if type(v) ~= "number" or v < 0 or v > 255 or v % 1 ~= 0 then
            return nil, "bad byte"
        end
    end
    local msgType, seq, index, count, length = Protocol.DecodeHeader(bytes)
    if not msgType then return nil, seq end -- on failure the second return is the reason
    if n ~= Protocol.HEADER_BYTES + length + 1 then return nil, "length mismatch" end
    if Protocol.CRC8(bytes, n - 1) ~= bytes[n] then return nil, "bad crc" end
    local payload = {}
    for i = Protocol.HEADER_BYTES + 1, n - 1 do payload[#payload + 1] = bytes[i] end
    return { msgType = msgType, seq = seq, index = index, count = count,
             length = length, payload = payload }
end

-- The slot channel (docs/superpowers/specs/2026-12-12-wowify-slot-channel-design.md).
-- A slot's data bytes are a prefix, then (for KIND_FRAME) one frame as above:
--   kind(1) slot(2, big-endian) nonce(4, big-endian) crc8(1)
-- The CRC covers the seven bytes before it. Mirrors protocol.SlotBody; both
-- run golden.json "slots".
Protocol.POOL_SIZE = 16384
Protocol.SLOT_PREFIX_BYTES = 8
Protocol.SLOT_KIND_FRAME = 0x01
Protocol.SLOT_KIND_NO_CHANGE = 0x02
Protocol.SLOT_KIND_SESSION = 0x03

-- DecodeSlotPrefix parses the first SLOT_PREFIX_BYTES of a slot. Returns
-- kind, slot, nonce (a number), or nil, reason. It checks the CRC only; whether
-- the kind is known and the slot and nonce are the expected ones is the
-- reader's business.
function Protocol.DecodeSlotPrefix(bytes)
    if type(bytes) ~= "table" or #bytes < Protocol.SLOT_PREFIX_BYTES then
        return nil, "short prefix"
    end
    if Protocol.CRC8(bytes, Protocol.SLOT_PREFIX_BYTES - 1) ~= bytes[Protocol.SLOT_PREFIX_BYTES] then
        return nil, "bad crc"
    end
    local nonce = ((bytes[4] * 256 + bytes[5]) * 256 + bytes[6]) * 256 + bytes[7]
    return bytes[1], bytes[2] * 256 + bytes[3], nonce
end
