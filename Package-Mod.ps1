# Makes a mod's release zips from its built pak (<Mod>\dist\<Mod>_99_P.pak), for GameBanana:
#   <Mod>_v<version>.zip: mod.json, the pak and LICENSE.md. For mod managers that install from
#     an archive (Aurora reads mod.json), or for copying the pak by hand.
#   <Mod>_v<version>_FirstMod_WithSpLocalContent.zip: the Mods\SpLocalContent folder with the
#     plugin file the game needs to load mods and the pak, to extract into the game's SilverPalace
#     folder. No mod.json: it would land loose in the game folder.
#   powershell -ExecutionPolicy Bypass -File Package-Mod.ps1 -Mod MoreLikeAAA -Version 1.1.1
param(
    [Parameter(Mandatory)] [string]$Mod,
    [Parameter(Mandatory)] [string]$Version,
    [string]$Author = "Ran-Mewo"
)
$ErrorActionPreference = "Stop"
$Dist = Join-Path $PSScriptRoot "$Mod\dist"
$Pak = Join-Path $Dist "${Mod}_99_P.pak"
if (-not (Test-Path $Pak)) { throw "No ${Pak}: build the mod first ($Mod\build.ps1)" }
$License = Join-Path $PSScriptRoot "LICENSE.md"
$Name = "${Mod}_v$($Version -replace '\.', '_')"

$ModJson = "{`r`n  `"Name`": `"$Mod`",`r`n  `"Version`": `"$Version`",`r`n  `"Author`": `"$Author`"`r`n}`r`n"
$Plugin = "{`r`n    `"FileVersion`": 3,`r`n    `"Version`": 1,`r`n    `"VersionName`": `"1.0.0.31`",`r`n    `"FriendlyName`": `"Silver Palace Local Content`",`r`n    `"EnabledByDefault`": true,`r`n    `"CanContainContent`": true`r`n}`r`n"

Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
function New-Zip($path, $files, $texts) {
    if (Test-Path $path) { Remove-Item $path }
    $zip = [IO.Compression.ZipFile]::Open($path, "Create")
    try {
        foreach ($entry in $texts.Keys) {
            $w = New-Object IO.StreamWriter($zip.CreateEntry($entry).Open(), (New-Object Text.UTF8Encoding $false))
            $w.Write($texts[$entry]); $w.Dispose()
        }
        foreach ($entry in $files.Keys) { [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $files[$entry], $entry) | Out-Null }
    } finally { $zip.Dispose() }
    Write-Host "$path"
}
New-Zip (Join-Path $Dist "$Name.zip") ([ordered]@{ "${Mod}_99_P.pak" = $Pak; "LICENSE.md" = $License }) ([ordered]@{ "mod.json" = $ModJson })
New-Zip (Join-Path $Dist "${Name}_FirstMod_WithSpLocalContent.zip") ([ordered]@{
    "Mods/SpLocalContent/Content/Paks/WindowsClient/${Mod}_99_P.pak" = $Pak; "LICENSE.md" = $License
}) ([ordered]@{ "Mods/SpLocalContent/SpLocalContent.uplugin" = $Plugin })
