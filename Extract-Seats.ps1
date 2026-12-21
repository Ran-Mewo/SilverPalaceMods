# Finds every bench, chair, stool and sofa placed in the game's open world and writes them to
# MoreLikeAAA\src\MoreLikeAAA_SeatData.lua (the seats MoreLikeAAA makes sittable). Run it after a
# game update that changes the map, then rebuild MoreLikeAAA.
#   powershell -ExecutionPolicy Bypass -File Extract-Seats.ps1
# The map cells are in the game's "Maps" IoStore containers, each encrypted with its own key: the
# community key list (https://github.com/formagGinoo/silverpalace-keys) is downloaded to
# common\keys.json if missing. Containers are unpacked oldest first, patches over them, so each
# cell is read as the game loads it; work files go to decompiled\ and are removed afterwards.
# Needs retoc (cargo install --git https://github.com/trumank/retoc retoc_cli) and the Lua runner
# in common\tools\luarun (cargo build --release there).
param(
    [string]$GameDir = $(if ($env:SILVERPALACE_DIR) { $env:SILVERPALACE_DIR } else { "D:\Games\SilverPalaceLauncherGlobal\Silver Palace\SilverPalace" }),
    [string]$KeysUrl = "https://raw.githubusercontent.com/formagGinoo/silverpalace-keys/main/global/keys.json"
)
$ErrorActionPreference = "Stop"
. "$PSScriptRoot\common\Tools.ps1"
$Retoc = Find-Tool "retoc.exe"
if (-not $Retoc) { throw "retoc.exe not found: cargo install --git https://github.com/trumank/retoc retoc_cli" }
$LuaRun = Find-Tool "luarun.exe"
if (-not $LuaRun) { throw "luarun.exe not found: cargo build --release in common\tools\luarun" }

# Every container key, by the key GUID in the container header (all zeros: the main key).
$KeysFile = Join-Path $PSScriptRoot "common\keys.json"
if (-not (Test-Path $KeysFile)) {
    Write-Host "Downloading the key list from $KeysUrl"
    curl.exe -sSfL -o $KeysFile $KeysUrl
    if ($LASTEXITCODE) { throw "Could not download $KeysUrl" }
}
$json = Get-Content $KeysFile -Raw | ConvertFrom-Json
$Keys = @{ ("0" * 32) = $json.mainKey }
foreach ($k in $json.dynamicKeys) { $Keys[$k.guid.ToUpper()] = $k.key }

# retoc takes one key, for containers without a key GUID: it reads a copy of each index with
# the GUID cleared, next to a link to (or a copy of) the data.
$Work = Join-Path $PSScriptRoot "decompiled\.seats"
$Cells = Join-Path $Work "cells"
if (Test-Path $Work) { Remove-Item -Recurse -Force $Work }
New-Item -ItemType Directory -Force $Cells | Out-Null
$SameDrive = (Split-Path -Qualifier $Work) -eq (Split-Path -Qualifier $GameDir)
$Tocs = @(Get-ChildItem "$GameDir\Saved\PersistentDownloadDir\Paks" -Recurse -Filter "*Maps*.utoc") + @(Get-ChildItem "$GameDir\Content\Paks" -Filter "*Maps*.utoc") |
    Sort-Object { if ($_.Name -match '_(\d+)_P\.utoc$') { [int]$Matches[1] } else { 0 } }, Name
$skipped = 0
foreach ($t in $Tocs) {
    $bytes = [IO.File]::ReadAllBytes($t.FullName)
    $guid = (0..3 | ForEach-Object { [BitConverter]::ToUInt32($bytes, 0x40 + 4 * $_).ToString("X8") }) -join ""
    if (-not $Keys.ContainsKey($guid)) { Write-Warning "No key for $($t.Name) ($guid)"; continue }
    for ($i = 0x40; $i -lt 0x50; $i++) { $bytes[$i] = 0 }
    [IO.File]::WriteAllBytes("$Work\c.utoc", $bytes)
    $data = $t.FullName -replace '\.utoc$', '.ucas'
    if ($SameDrive) { New-Item -ItemType HardLink -Path "$Work\c.ucas" -Target $data | Out-Null } else { Copy-Item $data "$Work\c.ucas" }
    $ErrorActionPreference = "Continue" # retoc fails on newer patches that only hold empty placeholders
    & $Retoc -a $Keys[$guid] unpack "$Work\c.utoc" $Cells 2>&1 | Out-Null
    if ($LASTEXITCODE) { $skipped++ }
    $ErrorActionPreference = "Stop"
    Remove-Item "$Work\c.utoc", "$Work\c.ucas"
    Get-ChildItem $Cells -Recurse -Filter *.ubulk | Remove-Item
}
$List = Join-Path $Work "cells.txt"
Get-ChildItem $Cells -Recurse -Filter *.umap | ForEach-Object { $_.FullName } | Set-Content -Encoding ASCII $List
Write-Host "$($Tocs.Count) map containers ($skipped without readable cells)"
& $LuaRun (Join-Path $PSScriptRoot "common\tools\seats\extract.lua") $List (Join-Path $PSScriptRoot "MoreLikeAAA\src\MoreLikeAAA_SeatData.lua")
if ($LASTEXITCODE) { throw "Seat extraction failed" }
Remove-Item -Recurse -Force $Work
