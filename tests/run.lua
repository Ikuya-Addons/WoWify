-- tests/run.lua -- headless Lua 5.1 test runner for addon/WoWify's
-- pure-logic files. Invoked by tools/test.ps1, never directly: the first
-- argument is the repo root (so specs can loadfile() addon sources by an
-- absolute path regardless of the caller's working directory), and every
-- remaining argument is one discovered tests/*_spec.lua file.
--
-- Loads tests/wowstub.lua first, then dofiles every spec in order. Each
-- spec calls the global `test(name, fn)` this file defines; fn runs under
-- pcall so one failing assertion doesn't abort the rest of the suite. Exits
-- 0 only if every test across every spec passed.

local repoRoot = arg[1]
if not repoRoot then
    io.stderr:write("usage: lua5.1 run.lua <repoRoot> <spec1.lua> [spec2.lua ...]\n")
    os.exit(1)
end

-- Specs resolve addon/test paths off this instead of assuming a working
-- directory, since tools/test.ps1 may be invoked from anywhere.
_G.WOWIFY_REPO_ROOT = repoRoot

dofile(repoRoot .. "/tests/wowstub.lua")

local passed, failed = 0, 0

-- Global on purpose: spec files are plain dofile'd scripts, not modules, so
-- they see whatever this runner puts in _G.
function _G.test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print(("  PASS  %s"):format(name))
    else
        failed = failed + 1
        print(("  FAIL  %s -- %s"):format(name, tostring(err)))
    end
end

if #arg < 2 then
    print("No spec files given.")
end

for i = 2, #arg do
    local specPath = arg[i]

    -- WowStub's fake clock and its pending C_Timer.After/NewTicker callbacks are shared,
    -- global state across every spec file in this one process -- never reset otherwise.
    -- Without this, a ticker a previous spec forgot to cancel (or one a bug leaked, e.g.
    -- a Fixture.Start() that failed to no-op on a redundant call) would still be sitting
    -- in WowStub's registry and could fire during a LATER, unrelated spec's own
    -- WowStub.AdvanceTime calls, corrupting its state in a way that looks like a bug in
    -- that spec rather than the real culprit several spec files back.
    WowStub.Reset()

    print(("-- %s"):format(specPath))
    local ok, err = pcall(dofile, specPath)
    if not ok then
        failed = failed + 1
        print(("  FAIL  (error loading spec) -- %s"):format(tostring(err)))
    end
end

print(("%d passed, %d failed"):format(passed, failed))

os.exit(failed == 0 and 0 or 1)
