# tools/sync-extension.ps1 -- copies the Spicetify extension into the Go
# package that embeds it. spicetify/wowify.js is the source; run this after
# editing it. Writes LF line endings so the two copies compare byte for byte.

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$source = Join-Path $repoRoot "spicetify\wowify.js"
$target = Join-Path $repoRoot "companion\internal\spicetify\extension\wowify.js"

$text = [System.IO.File]::ReadAllText($source).Replace("`r`n", "`n")
[System.IO.File]::WriteAllText($target, $text, (New-Object System.Text.UTF8Encoding($false)))
Write-Host "synced spicetify/wowify.js -> companion/internal/spicetify/extension/wowify.js"
