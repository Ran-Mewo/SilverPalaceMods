param([switch]$Install)
# The seats come from the installed game's map files: made again first if those changed.
& "$PSScriptRoot\..\Extract-Seats.ps1" -IfChanged
& "$PSScriptRoot\..\common\Build-LuaWrapperPak.ps1" -ModDir $PSScriptRoot -Install:$Install `
    -PakName "MoreLikeAAA_99_P.pak" `
    -Targets @(
        @{ Target = "s_CSM_NT_NavigationUISystem"; OrigName = "MoreLikeAAA_NavigationUISystem_Orig"
           MustContain = @("RequestCreateNavigationTrack", "OnFastCoreTick") },
        @{ Target = "c_UMG_BigWorld_InteractingObject_MultiList_K3"; OrigName = "MoreLikeAAA_InteractPrompt_Orig"
           MustContain = @("OnShow", "OnHidden", "OnListInitFinished", "UniFallView_Interacting", "ItemCount", "BindIndexMap") },
        @{ Target = "c_UMG_Common_Operation"; OrigName = "MoreLikeAAA_Operation_Orig"
           MustContain = @("InitConfig", "OperationTypeMap", "UpdateOperation", "CurOperationList", "CheckJumpType",
                           "OnShow", "OnHidden", "OnCoreTick", "bInRide") }
    )
