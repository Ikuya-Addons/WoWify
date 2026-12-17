-- tests/fullplayer_bridge_spec.lua -- spec for addon/WoWify/FullPlayerBridge.lua
-- and Api.lua, plus the ways in that depend on them: the /wowify full
-- command and the login reopen (both in Core.lua) and the quick-menu entry.
--
-- The C_AddOns calls the bridge makes are declared in the client's generated
-- documentation and not yet confirmed in game, so this spec drives them
-- through a stub whose answers the test chooses. Client globals are set with
-- rawset on _G and put back afterwards.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local function Load(path, ns)
    local chunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/" .. path))
    chunk("WoWify", ns)
end

-- Sets client globals for one test; the returned function restores them.
local function SetGlobals(values)
    local previous = {}
    for key, value in pairs(values) do
        previous[key] = { rawget(_G, key) }
        rawset(_G, key, value)
    end
    return function()
        for key, old in pairs(previous) do
            rawset(_G, key, old[1])
        end
    end
end

-- A C_AddOns stub. `options` picks the answers; `calls` counts LoadAddOn.
-- `onLoad` runs inside LoadAddOn, where the second addon would register.
local function FakeAddOns(options)
    options = options or {}
    local api = { calls = { load = 0 }, loaded = false }
    if not options.noExists then
        api.DoesAddOnExist = function() return options.exists ~= false end
    end
    if not options.noLoadable then
        api.IsAddOnLoadable = function(name, character, demandLoaded)
            api.loadableArgs = { name, character, demandLoaded }
            if options.loadable == false then return false, "DISABLED" end
            return true
        end
    end
    api.IsAddOnLoaded = function() return api.loaded, api.loaded end
    api.LoadAddOn = function()
        api.calls.load = api.calls.load + 1
        if options.loadResult == false then return false, options.loadReason end
        api.loaded = true
        if options.onLoad then options.onLoad() end
        return true
    end
    return api
end

local function FakeImpl()
    local impl = { open = false, log = {} }
    impl.Open = function(instant) impl.open = true; impl.log[#impl.log + 1] = "open:" .. tostring(instant) end
    impl.Close = function(instant) impl.open = false; impl.log[#impl.log + 1] = "close:" .. tostring(instant) end
    impl.IsOpen = function() return impl.open end
    return impl
end

-- A fresh namespace with the locale and the bridge loaded.
local function Fresh(options)
    local ns = {}
    Load("Locales/enUS.lua", ns)
    local restore = SetGlobals({
        C_AddOns = options and options.addons or FakeAddOns(),
        UnitName = function() return "Tester" end,
    })
    Load("FullPlayerBridge.lua", ns)
    return ns, restore
end

-- A Fresh whose fake addon registers `impl` while it loads.
local function FreshWithImpl(impl, options)
    local ns, restore
    options = options or {}
    options.onLoad = function() ns.FullPlayer.Register(impl) end
    ns, restore = Fresh({ addons = FakeAddOns(options) })
    return ns, restore
end

local function CapturePrint()
    local lines = {}
    local restore = SetGlobals({ print = function(text) lines[#lines + 1] = text end })
    return lines, restore
end

test("IsAvailable is true when the addon exists and is loadable on demand", function()
    local addons = FakeAddOns()
    local ns, restore = Fresh({ addons = addons })
    assertEqual(ns.FullPlayer.IsAvailable(), true, "available")
    assertEqual(addons.loadableArgs[1], "WoWify_FullPlayer", "addon name")
    assertEqual(addons.loadableArgs[2], "Tester", "character name")
    assertEqual(addons.loadableArgs[3], true, "demandLoaded")
    restore()
end)

test("IsAvailable is false when the addon does not exist", function()
    local ns, restore = Fresh({ addons = FakeAddOns({ exists = false }) })
    assertEqual(ns.FullPlayer.IsAvailable(), false, "missing addon")
    restore()
end)

test("IsAvailable is false when the addon is not loadable", function()
    local ns, restore = Fresh({ addons = FakeAddOns({ loadable = false }) })
    assertEqual(ns.FullPlayer.IsAvailable(), false, "disabled addon")
    restore()
end)

test("IsAvailable is false when C_AddOns or either function is missing", function()
    local ns, restore = Fresh({ addons = FakeAddOns({ noExists = true }) })
    assertEqual(ns.FullPlayer.IsAvailable(), false, "no DoesAddOnExist")
    restore()

    ns, restore = Fresh({ addons = FakeAddOns({ noLoadable = true }) })
    assertEqual(ns.FullPlayer.IsAvailable(), false, "no IsAddOnLoadable")
    restore()

    ns, restore = Fresh()
    rawset(_G, "C_AddOns", nil)
    assertEqual(ns.FullPlayer.IsAvailable(), false, "no C_AddOns")
    restore()
end)

test("IsAvailable is false, not an error, when a call throws", function()
    local addons = FakeAddOns()
    addons.DoesAddOnExist = function() error("bad argument") end
    local ns, restore = Fresh({ addons = addons })
    assertEqual(ns.FullPlayer.IsAvailable(), false, "a throwing client")
    restore()
end)

test("Open loads the addon once across two opens and opens the registered window", function()
    local impl = FakeImpl()
    local ns, restore = FreshWithImpl(impl)
    local addons = rawget(_G, "C_AddOns")

    assertEqual(ns.FullPlayer.Open(true), true, "first open")
    assertEqual(ns.FullPlayer.Open(false), true, "second open")
    assertEqual(addons.calls.load, 1, "LoadAddOn calls")
    assertEqual(impl.log[1], "open:true", "instant flag passed through")
    assertEqual(impl.log[2], "open:false", "second call reaches the window")
    restore()
end)

test("Open returns false and prints once when LoadAddOn refuses", function()
    local ns, restore = Fresh({ addons = FakeAddOns({ loadResult = false, loadReason = "DISABLED" }) })
    local lines, restorePrint = CapturePrint()

    local ok, reason = ns.FullPlayer.Open()

    restorePrint()
    assertEqual(ok, false, "open result")
    assertEqual(reason, "DISABLED", "reason returned")
    assertEqual(#lines, 1, "one printed line")
    assert(lines[1]:find("DISABLED", 1, true), "the line names the reason: " .. tostring(lines[1]))
    restore()
end)

test("Open prints a plain line when the load fails without a reason", function()
    local ns, restore = Fresh({ addons = FakeAddOns({ loadResult = false }) })
    local lines, restorePrint = CapturePrint()

    assertEqual(ns.FullPlayer.Open(), false, "open result")

    restorePrint()
    assertEqual(#lines, 1, "one printed line")
    assertEqual(lines[1], ns.L.WOWIFY_FULLPLAYER_LOAD_FAILED_NOREASON, "plain variant")
    restore()
end)

test("Open returns false when the addon loads but never registers", function()
    local ns, restore = Fresh({ addons = FakeAddOns() })
    local lines, restorePrint = CapturePrint()

    assertEqual(ns.FullPlayer.Open(), false, "open result")
    restorePrint()
    assertEqual(#lines, 0, "no second line: the addon that declined already said why")
    lines, restorePrint = CapturePrint()
    assertEqual(ns.FullPlayer.Open(), false, "asked again")
    restorePrint()
    assertEqual(#lines > 0, true, "a later attempt is answered")
    restore()
end)

test("Close, IsOpen and Toggle follow the registered window", function()
    local impl = FakeImpl()
    local ns, restore = FreshWithImpl(impl)

    assertEqual(ns.FullPlayer.IsOpen(), false, "closed before anything loads")
    ns.FullPlayer.Close(true) -- nothing registered: no error, no effect

    ns.FullPlayer.Toggle()
    assertEqual(ns.FullPlayer.IsOpen(), true, "toggle opens")
    ns.FullPlayer.Toggle()
    assertEqual(ns.FullPlayer.IsOpen(), false, "toggle closes")

    ns.FullPlayer.Close(true) -- already closed: does nothing
    assertEqual(impl.log[#impl.log], "close:nil", "the second toggle closed, the third call did not")
    restore()
end)

test("NoteOpen stores and clears the account-wide flag", function()
    local ns, restore = Fresh()
    ns.FullPlayer.NoteOpen(true) -- before the saved variables exist: no error
    ns.db = {}

    ns.FullPlayer.NoteOpen(true)
    assertEqual(ns.db.fullPlayerOpen, true, "flag set")
    ns.FullPlayer.NoteOpen(false)
    assertEqual(ns.db.fullPlayerOpen, nil, "flag cleared")
    restore()
end)

test("RestoreOnLogin opens instantly when the flag is set and the addon is available", function()
    local impl = FakeImpl()
    local ns, restore = FreshWithImpl(impl)
    ns.db = { fullPlayerOpen = true }

    ns.FullPlayer.RestoreOnLogin()

    assertEqual(impl.log[1], "open:true", "opened with instant = true")
    restore()
end)

test("RestoreOnLogin clears the flag and loads nothing when the addon is gone", function()
    local addons = FakeAddOns({ exists = false })
    local ns, restore = Fresh({ addons = addons })
    ns.db = { fullPlayerOpen = true }

    ns.FullPlayer.RestoreOnLogin()

    assertEqual(ns.db.fullPlayerOpen, nil, "flag cleared")
    assertEqual(addons.calls.load, 0, "nothing loaded")
    restore()
end)

test("RestoreOnLogin does nothing without the flag", function()
    local addons = FakeAddOns()
    local ns, restore = Fresh({ addons = addons })
    ns.db = {}

    ns.FullPlayer.RestoreOnLogin()

    assertEqual(addons.calls.load, 0, "nothing loaded")
    restore()
end)

test("RestoreOnLogin never throws and un-suppresses the small player when the open fails", function()
    local impl = FakeImpl()
    impl.Open = function() error("boom") end
    local ns, restore = FreshWithImpl(impl)
    ns.db = { fullPlayerOpen = true }
    local suppressed = "untouched"
    ns.Player = { SetSuppressed = function(on) suppressed = on end }

    local ok = pcall(ns.FullPlayer.RestoreOnLogin)

    assertEqual(ok, true, "no error escapes")
    assertEqual(suppressed, false, "small player released")
    restore()
end)

test("RestoreOnLogin un-suppresses the small player when the addon never registers", function()
    local ns, restore = Fresh({ addons = FakeAddOns() })
    ns.db = { fullPlayerOpen = true }
    local suppressed = "untouched"
    ns.Player = { SetSuppressed = function(on) suppressed = on end }
    local _, restorePrint = CapturePrint()

    ns.FullPlayer.RestoreOnLogin()

    restorePrint()
    assertEqual(suppressed, false, "small player released")
    assertEqual(ns.db.fullPlayerOpen, nil, "not retried at the next login")
    restore()
end)

-- Core.lua, loaded the way the client would: the login handler and /wowify.
local function FreshCore(addons, withBridge)
    local ns = {}
    Load("Locales/enUS.lua", ns)
    local restore = SetGlobals({
        C_AddOns = addons,
        UnitName = function() return "Tester" end,
        SlashCmdList = {},
        strtrim = function(text) return (text:gsub("^%s+", ""):gsub("%s+$", "")) end,
    })
    if withBridge then Load("FullPlayerBridge.lua", ns) end
    addons.GetAddOnMetadata = function() return "0.0.0" end
    ns.RegisterEvents = function() end
    ns.Player = { Toggle = function() end, SetSuppressed = function() end }
    Load("Core.lua", ns)
    return ns, restore
end

local function Slash(text)
    rawget(_G, "SlashCmdList").WOWIFY(text)
end

test("/wowify full toggles the window when available", function()
    local impl = FakeImpl()
    local ns, restore
    local addons = FakeAddOns({ onLoad = function() ns.FullPlayer.Register(impl) end })
    ns, restore = FreshCore(addons, true)

    Slash("full")
    assertEqual(impl.open, true, "first call opens")
    Slash("full")
    assertEqual(impl.open, false, "second call closes")
    restore()
end)

test("/wowify full without the addon prints the usage text like any unknown word", function()
    local ns, restore = FreshCore(FakeAddOns({ exists = false }), true)
    local lines, restorePrint = CapturePrint()

    Slash("full")

    restorePrint()
    assertEqual(lines[1], ns.L.WOWIFY_CMD_USAGE, "usage printed")
    restore()
end)

test("/wowify full prints the usage text when the bridge is not loaded at all", function()
    local ns, restore = FreshCore(FakeAddOns(), false)
    local lines, restorePrint = CapturePrint()

    Slash("full")

    restorePrint()
    assertEqual(lines[1], ns.L.WOWIFY_CMD_USAGE, "usage printed")
    restore()
end)

test("the login handler reopens the window after the link has started", function()
    local impl = FakeImpl()
    local ns, restore
    local addons = FakeAddOns({ onLoad = function() ns.FullPlayer.Register(impl) end })
    ns, restore = FreshCore(addons, true)
    local order = {}
    ns.Link = { Session = { Start = function() order[#order + 1] = "link" end } }
    impl.Open = function() order[#order + 1] = "open" end
    ns.db = { fullPlayerOpen = true }

    ns.eventFrame:GetScript("OnEvent")(nil, "PLAYER_LOGIN")

    assertEqual(order[1], "link", "link first")
    assertEqual(order[2], "open", "then the window")
    restore()
end)

-- The quick menu.
local function QuickMenuEntries(ns)
    local items = {}
    local restore = SetGlobals({
        MenuUtil = {
            CreateButton = function(text, callback) return { kind = "button", text = text, callback = callback } end,
            CreateRadio = function(text) return { kind = "radio", text = text } end,
            CreateCheckbox = function(text) return { kind = "checkbox", text = text } end,
        },
    })
    ns.Player = {
        GetLayout = function() return "standard" end, SetLayout = function() end,
        IsLocked = function() return false end, Lock = function() end, Hide = function() end,
    }
    ns.themes = {}
    Load("UI/Themes.lua", ns)
    Load("UI/QuickMenu.lua", ns)
    local root = { Insert = function(_, item) items[#items + 1] = item end }
    ns.QuickMenu._internal.Generator(nil, root)
    restore()
    return items
end

local function FindText(items, text)
    for _, item in ipairs(items) do
        if item.text == text then return item end
    end
end

test("the quick menu lists Open Full Player only when it is available", function()
    local impl = FakeImpl()
    local ns, restore = FreshWithImpl(impl)
    local entry = FindText(QuickMenuEntries(ns), ns.L.WOWIFY_QUICKMENU_OPEN_FULLPLAYER)
    assert(entry, "the entry is present when available")
    entry.callback()
    assertEqual(impl.open, true, "the entry opens the window")
    restore()

    ns, restore = Fresh({ addons = FakeAddOns({ exists = false }) })
    assertEqual(FindText(QuickMenuEntries(ns), ns.L.WOWIFY_QUICKMENU_OPEN_FULLPLAYER), nil, "absent when missing")
    restore()
end)

-- Api.lua: the one published global.
test("Api.lua publishes the table the second addon reads and nothing else", function()
    local ns = { State = {}, Link = {}, Themes = {}, Widgets = {}, Panes = {}, Player = {}, Browser = {},
        Suggest = {}, Views = {}, FullPlayer = {}, Settings = {}, L = {}, db = { marker = 1 }, secret = {} }
    local restore = SetGlobals({ WoWify = false })
    rawset(_G, "WoWify", nil)

    Load("Api.lua", ns)

    local api = rawget(_G, "WoWify")
    assertEqual(api.apiVersion, 5, "apiVersion")
    for _, key in ipairs({ "State", "Link", "Themes", "Widgets", "Panes", "Player", "Browser", "Suggest", "Views",
        "FullPlayer", "Settings", "L" }) do
        assertEqual(api[key], ns[key], key)
    end
    assertEqual(api.GetDB().marker, 1, "GetDB returns ns.db")
    ns.db = nil
    assertEqual(api.GetDB(), nil, "GetDB is nil before the saved variables exist")
    local count = 0
    for _ in pairs(api) do count = count + 1 end
    assertEqual(count, 14, "no other field, and ns itself is not exposed")
    restore()
end)

test("a window that throws on open leaves the small player in place and the flag clear", function()
    local ns, restore = Fresh()
    local _, restorePrint = CapturePrint()
    local unsuppressed = false
    ns.Player = ns.Player or {}
    ns.Player.SetSuppressed = function(on) if on == false then unsuppressed = true end end
    ns.db = { fullPlayerOpen = true }
    ns.FullPlayer.Register({
        Open = function() error("boom") end,
        Close = function() end,
        IsOpen = function() return false end,
    })
    local ok = ns.FullPlayer.Open()
    assert(ok == false, "Open reports the failure")
    assert(unsuppressed, "the small player is brought back")
    assert(ns.db.fullPlayerOpen == nil, "the reopen flag is cleared")
    restorePrint()
    restore()
end)
