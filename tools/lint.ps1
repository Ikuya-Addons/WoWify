# tools/lint.ps1 -- Lua syntax check for every *.lua file under addon/ and, when
# present, a local scratch folder.
#
# Runs `luac5.1.exe -p <file>` on each one. Prints "OK <file>" on success or the
# luac error on failure, and exits non-zero on the first failure encountered.

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$luac = "C:\lua\luac5.1.exe"

$searchDirs = @("addon", "spike") | ForEach-Object {
    Join-Path $repoRoot $_
} | Where-Object { Test-Path $_ }

$files = @()
foreach ($dir in $searchDirs) {
    $files += Get-ChildItem -Path $dir -Recurse -Filter "*.lua" -File
}

if ($files.Count -eq 0) {
    Write-Output "No .lua files found under addon/ or spike/."
    exit 0
}

foreach ($file in $files) {
    $output = & $luac -p $file.FullName 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Output $output
        exit 1
    }
    Write-Output "OK $($file.FullName)"
}

exit 0
