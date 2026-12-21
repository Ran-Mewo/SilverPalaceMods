-- MoreLikeAAA: no floating quest objective markers in the 3D view.
--
-- The game's NavigationUISystem turns every active navigation point into a floating widget
-- (icon + distance) on the screen. This wrapper loads the untouched original system and refuses
-- to create those widgets for quest objectives. The navigation points themselves stay, so the
-- minimap, the big map, the quest tracker and quest logic work as before.
-- Setting: HideMarkers (0 = every marker shows, as in the game).

local C = require("MoreLikeAAA_NavigationUISystem_Orig")
local Config = require("MoreLikeAAA_Config")

-- Objective markers only: NavType ids from DataEnumTypeConfig.NavType (who sets them in brackets).
local HIDDEN = {
  [1] = true,   -- Default: a tracked guide NPC's task location (s_CSM_FNPC_GuideNPC, its only user)
  [2] = true,   -- Task: main and side quest objectives (s_CSM_TN_TaskNavSystem)
  [6] = true,   -- WantedTask: wanted poster objectives
  [9] = true,   -- POITask: activity objectives (s_CSM_TN_TaskNavSystem_POI)
  [22] = true,  -- POIPoint: a tracked activity task (s_BW_POIT_POITask:AddPOITaskNavigationPoint)
  [28] = true,  -- HuntTask: hunt objectives (s_CSM_TN_TaskNavSystem_Hunt)
}
-- Everything else stays: e.g. 3 MapTag and the big map's "go track" pins, 4 NPC, 18 Teleport,
-- tracked collectibles, encounters, grapple points, aiming, enemy and stealth marks, puzzles.

local create = C.RequestCreateNavigationTrack

-- Called once per frame for each navigation point that has no widget yet. Returning nothing
-- means "no widget", which the game already handles: it simply asks again next frame.
function C:RequestCreateNavigationTrack(StyleTypeID, X, Y, Z, NavType, ...)
  if HIDDEN[NavType] and Config.Flag("HideMarkers") then -- (read once, then a table lookup)
    return nil
  end
  return create(self, StyleTypeID, X, Y, Z, NavType, ...)
end

return C
