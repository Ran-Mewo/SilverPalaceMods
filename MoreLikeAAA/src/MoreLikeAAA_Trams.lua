-- MoreLikeAAA trams: the doors open at stations.
-- Setting: TramDoors. Debug log (off unless LOGGING is set in MoreLikeAAA_Config): Trams.txt.
--
-- The game has it all, only not connected: its tram (BP_TramBase) has doors and steps that fold out
-- while CanOpenTheDoor is set, and counts StopTime down to close them again just before it leaves;
-- its stations announce every arrival to the arrival signs (OnStationPuzzleEvent). This passes the
-- arrival on to the tram.
local Config = require("MoreLikeAAA_Config")
local T = {}

local LOG = "Trams.txt"
local STOP = 5     -- s a tram stands at a station (every stop in the game's DT_TramRouteInfo)
local NEAR = 3000  -- cm: the tram is this close to the station's sign (it is 14 m long)
local SLOW = 100   -- cm/s: the one that arrived, not one passing by

local center       -- the event center this mod listens to

local function Arrived(station)
  local puzzle = _SP.ModuleManager:GetSubModule("PuzzleModule"):GetPuzzleInstance(station)
  local sign = puzzle and puzzle:GetFirstPuzzleObjectLocation()
  if not sign then
    return -- far away: no sign there, and no tram to be seen
  end
  local found = UE.TArray(UE.AActor)
  UE.UGameplayStatics.GetAllActorsOfClass(_SP.GetWorld(), UE.APublicTransitActorBase.StaticClass(), found)
  local tram, least = nil, NEAR * NEAR
  for i = 1, found:Num() do
    local t = found:Get(i)
    local at = t:K2_GetActorLocation()
    local d = (at.X - sign.x) ^ 2 + (at.Y - sign.y) ^ 2
    if d < least and t.CanOpenTheDoor ~= nil and math.abs(t:GetSpeed()) < SLOW then -- (cable cars have doors of their own)
      tram, least = t, d
    end
  end
  if tram then
    tram.StopTime = STOP
    tram.CanOpenTheDoor = true
  end
  if Config.LOGGING then
    Config.Log(LOG, string.format("arrival at station %d: %s", station, tram and "doors of " .. tram:GetName() .. " open" or "no tram seen"))
  end
end

local function OnStation(_, event) -- station ID * 100 + what happens there
  if event % 100 == UE.ETransitStationPuzzleEventType.Arrive then
    local ok, err = pcall(Arrived, event // 100)
    if not ok then
      Config.Log(LOG, tostring(err))
    end
  end
end

-- Listens to the stations (again, should the game have started a new event center).
function T.Tick()
  if _SP.CppEventCenter ~= center and Config.Flag("TramDoors") then
    center = _SP.CppEventCenter
    center:RegisterCppEvent(UE.ESPGameLuaEvent.OnStationPuzzleEvent, T, OnStation)
  end
end

return T
