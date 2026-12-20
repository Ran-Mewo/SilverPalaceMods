# Rebuilds and reinstalls every mod against the game as it is now. Run after each game update
# (close the game first):
#   powershell -ExecutionPolicy Bypass -File Update-Mods.ps1
#
# Each mod's pak carries a copy of the game scripts it wraps. After an update that copy is stale
# (old game code would run), so every pak is rebuilt from the current scripts, tested, and
# reinstalled. A mod whose game functions changed is skipped with the reason; its old pak is
# then taken out of the game so it can't run stale code.
param([string]$GameDir = $(if ($env:SILVERPALACE_DIR) { $env:SILVERPALACE_DIR } else { "D:\Games\SilverPalaceLauncherGlobal\Silver Palace\SilverPalace" }))
$ErrorActionPreference = "Stop"

$Mods = Join-Path $GameDir "Mods\SpLocalContent\Content\Paks\WindowsClient"
$Results = @()
foreach ($Build in Get-ChildItem $PSScriptRoot -Directory | ForEach-Object { Join-Path $_.FullName "build.ps1" } | Where-Object { Test-Path $_ }) {
    $Mod = Split-Path (Split-Path $Build) -Leaf
    Write-Host "`n=== $Mod ===" -ForegroundColor Cyan
    try {
        & $Build -Install
        $Results += [pscustomobject]@{ Mod = $Mod; Result = "updated" }
    } catch {
        $Results += [pscustomobject]@{ Mod = $Mod; Result = "FAILED: $($_.Exception.Message)" }
        Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
        foreach ($Pak in Get-ChildItem (Join-Path (Split-Path $Build) "dist") -Filter "*.pak" -ErrorAction SilentlyContinue) {
            $Installed = Join-Path $Mods $Pak.Name
            if (Test-Path $Installed) {
                Remove-Item $Installed
                Write-Host "Took $($Pak.Name) out of the game until the mod is fixed." -ForegroundColor Yellow
            }
        }
    }
}
Write-Host ""
$Results | Format-Table -AutoSize
if ($Results.Result -match "FAILED") {
    Write-Host "Some mods need updating for this game version; the rest are installed." -ForegroundColor Yellow
    exit 1
}
