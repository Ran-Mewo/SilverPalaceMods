# Decompiles the game's Lua scripts (UnLua, Lua 5.4 bytecode) into readable Lua, to study how the
# game works before modding it. Takes each script from where the game loads it: the newest script
# patch that has it, else the installed base pak.
#   powershell -ExecutionPolicy Bypass -File Decompile-Scripts.ps1 [-Filter "*Sit*"]
# Writes decompiled\<script>.lua (not part of the repository). Needs repak and the pak key (see
# README); the decompiler (unluac) and, unless Java is installed, a Java runtime are downloaded
# into common\tools on first use and checked against pinned checksums.
param(
    [string]$Filter = "*",
    [string]$Out = (Join-Path $PSScriptRoot "decompiled"),
    [string]$GameDir = $(if ($env:SILVERPALACE_DIR) { $env:SILVERPALACE_DIR } else { "D:\Games\SilverPalaceLauncherGlobal\Silver Palace\SilverPalace" }),
    [int]$Jobs = [Environment]::ProcessorCount
)
$ErrorActionPreference = "Stop"
. "$PSScriptRoot\common\Tools.ps1"
$Repak, $AesKey = (Get-Repak), (Get-AesKey)
$Tools = Join-Path $PSScriptRoot "common\tools"

function Get-Pinned($url, $file, $sha256) {
    if ((Test-Path $file) -and (Get-FileHash $file).Hash -eq $sha256) { return }
    Write-Host "Downloading $url"
    curl.exe -sSfL -o $file $url
    if ($LASTEXITCODE -or (Get-FileHash $file).Hash -ne $sha256) { Remove-Item $file -ErrorAction SilentlyContinue; throw "Download failed or changed: $url" }
}
$Unluac = Join-Path $Tools "unluac_2025_12_23.jar"
Get-Pinned "https://sourceforge.net/projects/unluac/files/Unstable/unluac_2025_12_23.jar/download" $Unluac "98BE0FA84AC73CA66DCE2842A2E4512226F4C611B6500DC96415571FC5538FCC"
$Java = (Get-Command java.exe -ErrorAction SilentlyContinue).Source
if (-not $Java) {
    $Jre = Join-Path $Tools "jre"
    if (-not (Test-Path $Jre)) {
        $Zip = "$Jre.zip"
        Get-Pinned "https://github.com/adoptium/temurin21-binaries/releases/download/jdk-21.0.13.1%2B2/OpenJDK21U-jre_x64_windows_hotspot_21.0.13.1_2.zip" $Zip "E15EE1E54A5A3B38027A09CEDFA87BC3348D7DD3CE50866DD3D9671D7FFFC6C1"
        Expand-Archive $Zip $Jre
        Remove-Item $Zip
    }
    $Java = (Get-ChildItem $Jre -Recurse -Filter java.exe | Select-Object -First 1).FullName
}

# Every script as the game loads it: unpack the oldest pak first, newer ones over it.
$Bytecode = Join-Path $Out ".bytecode"
New-Item -ItemType Directory -Force $Bytecode | Out-Null
$Paks = @(Get-ScriptPaks $GameDir)
[array]::Reverse($Paks)
foreach ($pak in $Paks) {
    & $Repak --aes-key $AesKey unpack -q -f -o $Bytecode $pak
    if ($LASTEXITCODE) { throw "Could not unpack $pak (wrong pak key after an update?)" }
}
$Scripts = @(Get-ChildItem (Join-Path $Bytecode "SilverPalace\Content\ScriptBytecode\PC") -Filter "$Filter.luac")

# Decompile, $Jobs at a time (unluac takes one file per run).
$Running, $Failed = @(), @()
foreach ($s in $Scripts + @($null)) {
    while ($Running.Count -ge $Jobs -or (-not $s -and $Running.Count)) {
        Start-Sleep -Milliseconds 20
        foreach ($r in @($Running | Where-Object { $_.Process.HasExited })) {
            if ($r.Process.ExitCode) { $Failed += $r.Name }
            $Running = @($Running | Where-Object { $_ -ne $r })
        }
    }
    if ($s) {
        $target = Join-Path $Out "$($s.BaseName).lua"
        $p = Start-Process $Java -ArgumentList "-XX:TieredStopAtLevel=1", "-jar", "`"$Unluac`"", "--output", "`"$target`"", "`"$($s.FullName)`"" -NoNewWindow -PassThru
        $null = $p.Handle # keeps the exit code readable
        $Running += @{ Process = $p; Name = $s.BaseName }
    }
}
Write-Host "Decompiled $($Scripts.Count - $Failed.Count) of $($Scripts.Count) scripts into $Out"
if ($Failed) { Write-Warning "unluac failed on: $($Failed -join ', ')" }
