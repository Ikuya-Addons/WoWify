# tools/test.ps1 -- headless Lua 5.1 test runner for addon/WoWify's
# pure-logic files (State, Fixture, locale, the link's protocol/reader/
# session, theme and formatting modules). Discovers every tests/*_spec.lua,
# hands the list to tests/run.lua, and propagates its exit code so CI and
# local runs fail the same way a failing test should: non-zero.
#
# CI runs tests/run.lua directly under Ubuntu's lua5.1 rather than through
# this script (see .github/workflows/ci.yml). The interpreter is therefore
# resolved the same way in both places, in this order:
#   1. $env:WOWIFY_LUA   -- an explicit override, for a Lua installed anywhere
#   2. C:\lua\lua5.1.exe -- where this project's Windows interpreter lives
#   3. lua5.1 on PATH    -- what a package manager installs (and what CI has)
# so that the two can never end up pinned to different interpreters by
# accident.

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$runner = Join-Path $repoRoot "tests\run.lua"
$testsDir = Join-Path $repoRoot "tests"

function Resolve-LuaInterpreter {
    if ($env:WOWIFY_LUA) {
        if (-not (Test-Path $env:WOWIFY_LUA)) {
            # An explicit override that does not exist is a mistake worth
            # reporting, not something to quietly fall back from.
            throw "WOWIFY_LUA is set to '$env:WOWIFY_LUA', which does not exist."
        }
        return $env:WOWIFY_LUA
    }
    if (Test-Path "C:\lua\lua5.1.exe") { return "C:\lua\lua5.1.exe" }
    $onPath = Get-Command "lua5.1" -ErrorAction SilentlyContinue
    if ($onPath) { return $onPath.Source }
    throw "No Lua 5.1 found. Set WOWIFY_LUA, install to C:\lua\lua5.1.exe, or put lua5.1 on PATH."
}

$lua = Resolve-LuaInterpreter

$specs = Get-ChildItem -Path $testsDir -Filter "*_spec.lua" -File | Sort-Object Name

if ($specs.Count -eq 0) {
    Write-Output "No tests/*_spec.lua files found."
    exit 0
}

$luaArgs = @($runner, $repoRoot) + ($specs | ForEach-Object { $_.FullName })

# The run is watched: a spec that loops for ever, or keeps allocating, is
# stopped instead of being left to fill the machine's memory. Both limits can
# be raised with an environment variable for a slow machine.
$limitSeconds = if ($env:WOWIFY_TEST_SECONDS) { [int]$env:WOWIFY_TEST_SECONDS } else { 120 }
$limitMB = if ($env:WOWIFY_TEST_MB) { [int]$env:WOWIFY_TEST_MB } else { 512 }

$info = New-Object System.Diagnostics.ProcessStartInfo
$info.FileName = $lua
$info.UseShellExecute = $false
$info.Arguments = ($luaArgs | ForEach-Object { '"' + $_ + '"' }) -join ' '
$proc = [System.Diagnostics.Process]::Start($info)
$deadline = (Get-Date).AddSeconds($limitSeconds)
$stopped = $null
while (-not $proc.WaitForExit(200)) {
    $proc.Refresh()
    if ($proc.WorkingSet64 -gt $limitMB * 1MB) { $stopped = "used more than $limitMB MB of memory" }
    elseif ((Get-Date) -gt $deadline) { $stopped = "ran longer than $limitSeconds seconds" }
    if ($stopped) {
        try { $proc.Kill() } catch { }
        Write-Output "STOPPED: the test run $stopped (a spec is probably looping)."
        exit 3
    }
}
exit $proc.ExitCode
