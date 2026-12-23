# Finds every bench, chair, stool and sofa placed in the game's open world and writes them to
# MoreLikeAAA\src\MoreLikeAAA_SeatData.lua (the seats MoreLikeAAA makes sittable).
#   powershell -ExecutionPolicy Bypass -File Extract-Seats.ps1 [-IfChanged]
# MoreLikeAAA's build runs it with -IfChanged: the list carries a fingerprint of the map files it
# came from (container names, sizes, dates), and is only made again when those changed, so a game
# update that moves, adds or removes seats is picked up by the next build (Update-Mods.ps1).
# The map cells are in the game's "Maps" IoStore containers; building interiors that load on their
# own and the seats' meshes (where to sit on each kind is measured on them) are in those of the
# game's props. Each is encrypted with its own key: the community key list
# (https://github.com/formagGinoo/silverpalace-keys) is downloaded to common\keys.json if missing,
# and again when it lacks a key. Containers are read oldest first, so the newest version of a cell
# counts, as in the game. Work files go to decompiled\ and are removed afterwards.
# Needs retoc (cargo install --git https://github.com/trumank/retoc retoc_cli) and the Lua runner
# in common\tools\luarun (cargo build --release there).
param(
    [string]$GameDir = $(if ($env:SILVERPALACE_DIR) { $env:SILVERPALACE_DIR } else { "D:\Games\SilverPalaceLauncherGlobal\Silver Palace\SilverPalace" }),
    [string]$KeysUrl = "https://raw.githubusercontent.com/formagGinoo/silverpalace-keys/main/global/keys.json",
    [switch]$IfChanged
)
$ErrorActionPreference = "Stop"
. "$PSScriptRoot\common\Tools.ps1"
$Output = Join-Path $PSScriptRoot "MoreLikeAAA\src\MoreLikeAAA_SeatData.lua"
$Tocs = @("$GameDir\Saved\PersistentDownloadDir\Paks", "$GameDir\Content\Paks" | ForEach-Object { Get-ChildItem $_ -Recurse -Filter *.utoc }) |
    Where-Object { $_.Name -match 'Maps|ArtResEnv|BaseExtern|BaseLogicRes' } |
    Sort-Object { if ($_.Name -match '_(\d+)_P\.utoc$') { [int]$Matches[1] } else { 0 } }, Name
# The fingerprint: the containers, and the extractor (a change to it makes the list again too).
$Extractor = Join-Path $PSScriptRoot "common\tools\seats\extract.lua"
$Stamp = (@($Tocs | ForEach-Object { "$($_.Name) $($_.Length) $($_.LastWriteTimeUtc.Ticks)" }) + (Get-FileHash "$PSScriptRoot\common\tools\seats\*.lua").Hash) -join "`n"
$Sha = [Security.Cryptography.SHA256]::Create()
$Fingerprint = ([BitConverter]::ToString($Sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Stamp))) -replace "-").Substring(0, 16)
if ($IfChanged -and (Test-Path $Output) -and (Select-String -Path $Output -Pattern "^-- Source: $Fingerprint$" -Quiet)) {
    Write-Host "Seat list matches the game's map files"
    return
}
$Retoc = Find-Tool "retoc.exe"
$LuaRun = Find-Tool "luarun.exe"
if (-not $Retoc -or -not $LuaRun) {
    $missing = if (-not $Retoc) { "retoc.exe (cargo install --git https://github.com/trumank/retoc retoc_cli)" } else { "luarun.exe (cargo build --release in common\tools\luarun)" }
    if ($IfChanged) { Write-Warning "The map files changed but $missing is missing: keeping the old seat list"; return }
    throw "Not found: $missing"
}
Write-Host "Reading the seats from the game's map files ($($Tocs.Count) containers)"

# Every container key, by the key GUID in the container header (all zeros: the main key).
$KeysFile = Join-Path $PSScriptRoot "common\keys.json"
function Save-Keys {
    Write-Host "Downloading the key list from $KeysUrl"
    curl.exe -sSfL -o "$KeysFile.new" $KeysUrl
    if ($LASTEXITCODE) { throw "Could not download $KeysUrl" }
    Move-Item -Force "$KeysFile.new" $KeysFile
}
function Read-Keys {
    $json = Get-Content $KeysFile -Raw | ConvertFrom-Json
    $keys = @{ ("0" * 32) = $json.mainKey }
    foreach ($k in $json.dynamicKeys) { $keys[$k.guid.ToUpper()] = $k.key }
    $keys
}
$Fresh = -not (Test-Path $KeysFile)
if ($Fresh) { Save-Keys }
$Keys = Read-Keys

# retoc takes one key, for containers without a key GUID: it reads a copy of each index with
# the GUID cleared, next to a link to (or a copy of) the data.
$Work = Join-Path $PSScriptRoot "decompiled\.seats"
$Cells = Join-Path $Work "cells"
$Meshes = Join-Path $Work "meshes"
if (Test-Path $Work) { Remove-Item -Recurse -Force $Work }
New-Item -ItemType Directory -Force $Cells, $Meshes | Out-Null
$SameDrive = (Split-Path -Qualifier $Work) -eq (Split-Path -Qualifier $GameDir)
$skipped = $number = 0
foreach ($t in $Tocs) {
    $bytes = [IO.File]::ReadAllBytes($t.FullName)
    $guid = (0..3 | ForEach-Object { [BitConverter]::ToUInt32($bytes, 0x40 + 4 * $_).ToString("X8") }) -join ""
    if (-not $Keys.ContainsKey($guid) -and -not $Fresh) { # a game update can bring new keys
        $Fresh = $true
        try { Save-Keys; $Keys = Read-Keys } catch { Write-Warning $_ }
    }
    if (-not $Keys.ContainsKey($guid)) {
        Write-Warning "No key for $($t.Name) ($guid): its seats are missing until the key list has it"
        $Fingerprint = "incomplete" # the next build tries again
        continue
    }
    for ($i = 0x40; $i -lt 0x50; $i++) { $bytes[$i] = 0 }
    [IO.File]::WriteAllBytes("$Work\c.utoc", $bytes)
    $data = $t.FullName -replace '\.utoc$', '.ucas'
    if ($SameDrive) { New-Item -ItemType HardLink -Path "$Work\c.ucas" -Target $data | Out-Null } else { Copy-Item $data "$Work\c.ucas" }
    $ErrorActionPreference = "Continue" # retoc fails on newer patches that only hold empty placeholders
    $Out = "$Cells\{0:d4}" -f $number++ # (the list below is in this order)
    if ($t.Name -match 'Maps') {
        & $Retoc -a $Keys[$guid] unpack "$Work\c.utoc" $Out 2>&1 | Out-Null
        if ($LASTEXITCODE) { $skipped++ }
    } else {
        foreach ($line in & $Retoc -a $Keys[$guid] list --path "$Work\c.utoc" 2>$null) {
            if ($line -notmatch '(\S+)\s+ExportBundleData\s.*/(SM_\w*(Chair|Sofa|Bench|Stool|Ottoman)\w*\.uasset|(?<=/OpenWorld/.*/)LI_\w+\.umap)\s*$') { continue }
            $id, $file = $Matches[1], $Matches[2]
            & $Retoc -a $Keys[$guid] get "$Work\c.utoc" $id "$Work\file" 2>&1 | Out-Null
            if ((Test-Path "$Work\file") -and (Get-Item "$Work\file").Length) { # (empty: a placeholder in a patch)
                $to = if ($file -like "*.umap") { New-Item -ItemType Directory -Force $Out | Out-Null; $Out } else { $Meshes }
                Move-Item -Force "$Work\file" "$to\$file"
            }
        }
    }
    $ErrorActionPreference = "Stop"
    Remove-Item "$Work\c.utoc", "$Work\c.ucas"
    if (Test-Path $Out) { Get-ChildItem $Out -Recurse -Filter *.ubulk | Remove-Item }
}
$List = Join-Path $Work "cells.txt"
Get-ChildItem $Cells | Sort-Object Name | Get-ChildItem -Recurse -Filter *.umap | ForEach-Object { $_.FullName } | Set-Content -Encoding ASCII $List
Write-Host "$($Tocs.Count) containers ($skipped without readable cells)"
& $LuaRun $Extractor $List $Meshes $Output $Fingerprint
if ($LASTEXITCODE) { throw "Seat extraction failed" }
Remove-Item -Recurse -Force $Work
