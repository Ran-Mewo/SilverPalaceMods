# Shared by the mod builder and Decompile-Scripts.ps1: tools, the pak key, the game's script paks.
$Common = $PSScriptRoot

function Find-Tool($exe) {
    $cmd = Get-Command $exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($p in @("$env:USERPROFILE\.cargo\bin\$exe", "$Common\tools\luarun\target\release\$exe")) {
        if (Test-Path $p) { return $p }
    }
    return $null
}

function Get-Repak {
    $repak = Find-Tool "repak.exe"
    if (-not $repak) { throw "repak.exe not found: cargo install --git https://github.com/trumank/repak repak_cli" }
    return $repak
}

# The game's main pak key (0x + 64 hex digits; may change with updates). Not kept in this
# repository: set SILVERPALACE_AES_KEY, or put it in common\aes-key.txt.
function Get-AesKey {
    $key = $env:SILVERPALACE_AES_KEY
    $file = Join-Path $Common "aes-key.txt"
    if (-not $key -and (Test-Path $file)) { $key = (Get-Content $file -Raw).Trim() }
    if (-not $key) { throw "No pak key: put the game's main pak key (0x...) in $file. The community lists it at https://github.com/formagGinoo/silverpalace-keys" }
    return $key
}

# The game's script paks, newest first: the script patches it downloaded, then the installed base
# pak. The game loads a script from the newest one that has it.
function Get-ScriptPaks($GameDir) {
    $downloads = Join-Path $GameDir "Saved\PersistentDownloadDir\Paks"
    $patches = @(if (Test-Path $downloads) {
        Get-ChildItem $downloads -Recurse -Filter "*ScriptRelease*_P.pak" | Where-Object { $_.Name -match '_(\d+)_P\.pak$' } |
            Sort-Object { [int]($_.Name -replace '.*_(\d+)_P\.pak$', '$1') } -Descending | ForEach-Object { $_.FullName }
    })
    return $patches + @(Join-Path $GameDir "Content\Paks\pakchunk0_ScriptRelease-WindowsClient.pak")
}
