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
    [switch]$Install
)
$ErrorActionPreference = "Stop"
. "$PSScriptRoot\Tools.ps1"
$Repak, $AesKey = (Get-Repak), (Get-AesKey)
$ScriptDir = "SilverPalace/Content/ScriptBytecode/PC"

$Work = Join-Path $ModDir "build"
if (Test-Path $Work) { Remove-Item -Recurse -Force $Work }
$Extract = Join-Path $Work "extract"
$StageScripts = Join-Path $Work "stage\$ScriptDir"
New-Item -ItemType Directory -Force $StageScripts | Out-Null

# The script paks, newest first, with what each holds (the game loads a script from the newest that has it).
$Paks = @(Get-ScriptPaks $GameDir | ForEach-Object { @{ Path = $_; Files = @(& $Repak --aes-key $AesKey list $_ 2>$null) } })

foreach ($t in $Targets) {
    # 1. The game's own script, untouched, from wherever the game really loads it.
    $Entry = "$ScriptDir/$($t.Target).luac"
    $SourcePak = ($Paks | Where-Object { $_.Files -contains $Entry } | Select-Object -First 1).Path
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
