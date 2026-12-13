-- Compat.lua -- flavor detection and cross-flavor helpers, resolved once here so
-- the rest of the addon uses stable names instead of branching at every call site.

local addonName, ns = ...

local _, build, _, iface = GetBuildInfo()
ns.build = build
ns.iface = iface

-- Three-way Forever detection, combined so no single signal breaking us breaks the
-- addon. WOW_PROJECT_CAMELOT did not exist before build 70170 (2026-10-01), so the
-- constant itself must be guarded before comparing against it -- an addon that just
-- wrote `if WOW_PROJECT_ID == WOW_PROJECT_CAMELOT` would throw on older builds where
-- the global is nil. The interface band test survives that, and the X-Flavor test
-- survives the interface number changing next patch (see flavors.md).
ns.isForever =
       (WOW_PROJECT_CAMELOT ~= nil and WOW_PROJECT_ID == WOW_PROJECT_CAMELOT)
    or (iface ~= nil and iface >= 16000 and iface < 17000)
    or (C_AddOns.GetAddOnMetadata(addonName, "X-Flavor") == "forever")

-- Registers every key of `handlers` as an event on `frame`, one at a time, via
-- pcall. RegisterEvent THROWS on an event the running client does not know, and the
-- event list differs per flavor -- without pcall, one unsupported event aborts the
-- whole file load and takes the addon down on a flavor nobody tested.
function ns.RegisterEvents(frame, handlers)
    for event in pairs(handlers) do
        pcall(frame.RegisterEvent, frame, event)
    end
end
