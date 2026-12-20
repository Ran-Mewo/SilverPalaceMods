# Shared builder for Lua-wrapper pak mods.
#
# A mod replaces game scripts (<Target>.luac) with plain-Lua wrappers (<ModDir>\src\<Target>.lua)
# that require() the untouched originals, shipped under new names (<OrigName>.luac).
# Every other plain-Lua module in <ModDir>\src (helpers) is shipped as <Name>.luac.
# Steps: extract each current original from wherever the game loads it, check it, stage,
# run <ModDir>\test\test.lua against the real scripts, pack (V11, mount ../../../, uncompressed),
# optionally install.
param(
    [Parameter(Mandatory)] [string]$ModDir,
    [Parameter(Mandatory)] [string]$PakName,
    # Each: @{ Target = "<game script>"; OrigName = "<new name>"; MustContain = @("<name>", ...) }
    [Parameter(Mandatory)] [object[]]$Targets,
    # The game's SilverPalace folder (the one holding Content\Paks). Set SILVERPALACE_DIR if yours is elsewhere.
    [string]$GameDir = $(if ($env:SILVERPALACE_DIR) { $env:SILVERPALACE_DIR } else { "D:\Games\SilverPalaceLauncherGlobal\Silver Palace\SilverPalace" }),
    # The game's main pak key (0x + 64 hex digits; may change with updates). Not kept in this
    # repository: put it in aes-key.txt next to this script, or set SILVERPALACE_AES_KEY.
    [string]$AesKey = $env:SILVERPALACE_AES_KEY,
    [switch]$Install
)
$ErrorActionPreference = "Stop"
$KeyFile = Join-Path $PSScriptRoot "aes-key.txt"
if (-not $AesKey -and (Test-Path $KeyFile)) { $AesKey = (Get-Content $KeyFile -Raw).Trim() }
if (-not $AesKey) { throw "No pak key: put the game's main pak key (0x...) in $KeyFile. The community lists it at https://github.com/formagGinoo/silverpalace-keys" }
$ScriptDir = "SilverPalace/Content/ScriptBytecode/PC"

function Find-Tool($exe) {
    $cmd = Get-Command $exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($p in @("$env:USERPROFILE\.cargo\bin\$exe", "$PSScriptRoot\tools\luarun\target\release\$exe")) {
        if (Test-Path $p) { return $p }
    }
    return $null
}
$Repak = Find-Tool "repak.exe"
if (-not $Repak) { throw "repak.exe not found: cargo install --git https://github.com/trumank/repak repak_cli" }

$Work = Join-Path $ModDir "build"
if (Test-Path $Work) { Remove-Item -Recurse -Force $Work }
$Extract = Join-Path $Work "extract"
$StageScripts = Join-Path $Work "stage\$ScriptDir"
New-Item -ItemType Directory -Force $StageScripts | Out-Null

# Script patches the game downloaded, newest first. The game loads a script from the newest
# patch that contains it, else from the installed base pak.
$Patches = @()
$Downloads = Join-Path $GameDir "Saved\PersistentDownloadDir\Paks"
if (Test-Path $Downloads) {
    $Patches = @(Get-ChildItem $Downloads -Recurse -Filter "*ScriptRelease*_P.pak" |
        Where-Object { $_.Name -match '_(\d+)_P\.pak$' } |
        Sort-Object { [int]($_.Name -replace '.*_(\d+)_P\.pak$', '$1') } -Descending |
        ForEach-Object { @{ Path = $_.FullName; Files = @(& $Repak --aes-key $AesKey list $_.FullName 2>$null) } })
}
$BasePak = Join-Path $GameDir "Content\Paks\pakchunk0_ScriptRelease-WindowsClient.pak"

foreach ($t in $Targets) {
    # 1. The game's own script, untouched, from wherever the game really loads it.
    $Entry = "$ScriptDir/$($t.Target).luac"
    $SourcePak = $BasePak
    foreach ($Patch in $Patches) { if ($Patch.Files -contains $Entry) { $SourcePak = $Patch.Path; break } }
    Write-Host "Original $($t.Target).luac from $(Split-Path $SourcePak -Leaf)"
    & $Repak --aes-key $AesKey unpack -q -f -o $Extract -i $Entry $SourcePak
    if ($LASTEXITCODE) { throw "Could not read $($t.Target).luac from $SourcePak (wrong AES key after an update?)" }
    $Original = Join-Path $Extract "$ScriptDir\$($t.Target).luac"
    $Bytes = [IO.File]::ReadAllBytes($Original)
    if ($Bytes[0] -ne 0x1B -or $Bytes[4] -ne 0x54) { throw "$($t.Target).luac is not Lua 5.4 bytecode any more" }
    $Text = [Text.Encoding]::ASCII.GetString($Bytes)
    foreach ($name in @($t.MustContain)) {
        if ($name -and -not $Text.Contains($name)) { throw "The game's $($t.Target) no longer has '$name'; the mod needs updating" }
    }
    # 2. Stage: the original under a new name + the wrapper under the original's name.
    Copy-Item $Original (Join-Path $StageScripts "$($t.OrigName).luac")
    Copy-Item (Join-Path $ModDir "src\$($t.Target).lua") (Join-Path $StageScripts "$($t.Target).luac")
}
# Every other module in src\ ships too (helpers the wrappers require).
$TargetNames = @($Targets | ForEach-Object { $_.Target })
foreach ($file in Get-ChildItem (Join-Path $ModDir "src") -Filter "*.lua") {
    if ($TargetNames -notcontains $file.BaseName) {
        Copy-Item $file.FullName (Join-Path $StageScripts "$($file.BaseName).luac")
    }
}

# 3. Offline test against the real game scripts.
$LuaRun = Find-Tool "luarun.exe"
if ($LuaRun) {
    & $LuaRun (Join-Path $ModDir "test\test.lua") $StageScripts
    if ($LASTEXITCODE) { throw "Test failed" }
} else {
    Write-Warning "luarun.exe not found (cargo build --release in common\tools\luarun): skipping the offline test"
}

# 4. Pack like the game's own script pak.
$Dist = Join-Path $ModDir "dist"
New-Item -ItemType Directory -Force $Dist | Out-Null
$Pak = Join-Path $Dist $PakName
& $Repak pack -q --version V11 (Join-Path $Work "stage") $Pak
if ($LASTEXITCODE) { throw "repak pack failed" }
Write-Host "Built $Pak"
& $Repak list $Pak | ForEach-Object { Write-Host "  $_" }

if ($Install) {
    $Mods = Join-Path $GameDir "Mods\SpLocalContent\Content\Paks\WindowsClient"
    # Paks are only read at start-up, so copying while a game process lingers is harmless;
    # if the file is really in use (an older copy mounted by the running game), Copy-Item fails.
    Copy-Item $Pak $Mods -Force
    Write-Host "Installed to $Mods"
    if (Get-Process -Name "SilverPalaceClient-Win64-Shipping" -ErrorAction SilentlyContinue) {
        Write-Warning "A SilverPalaceClient process is still running (maybe without a window). The mod loads on the next start; end that process in Task Manager first."
    }
}
