param([switch]$Install)
& "$PSScriptRoot\..\common\Build-LuaWrapperPak.ps1" -ModDir $PSScriptRoot -Install:$Install `
    -PakName "ClarityFix_99_P.pak" `
    -Targets @(
        @{ Target = "g_GraphicsSettingSystem"; OrigName = "ClarityFix_GraphicsSettingSystem_Orig"
           MustContain = @("ProcessCVarCommand", "OnSettingChanged", "OnEnterMainLevel", "OnPostInitialize") }
    )
