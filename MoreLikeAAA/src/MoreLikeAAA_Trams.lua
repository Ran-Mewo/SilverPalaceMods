-- MoreLikeAAA trams: the doors open whenever a tram stands still, and close when it moves off.
-- Setting: TramDoors. Debug log (off unless LOGGING is set in MoreLikeAAA_Config): Trams.txt.
--
-- The game's tram (BP_TramBase) has it all: doors and steps that fold out while its variable
-- CanOpenTheDoor is set, and a countdown (StopTime, in seconds) that clears it again. Only its
-- "stopped at a station" event does nothing, so nobody ever sets them. This does.
local Config = require("MoreLikeAAA_Config")
local T = {}

local LOG = "Trams.txt"
local LOOK = 0.25  -- s between looks at the trams
local STILL = 5    -- cm/s: slower than this is standing
local OPEN = 2     -- s the doors stay open after the last look that saw it standing

local wait = 0
local open = setmetatable({}, {__mode = "k"}) -- trams whose doors are open

local function Look()
  local found = UE.TArray(UE.AActor)
  UE.UGameplayStatics.GetAllActorsOfClass(_SP.GetWorld(), UE.APublicTransitActorBase.StaticClass(), found)
  for i = 1, found:Num() do
    local tram = found:Get(i)
    if tram.CanOpenTheDoor ~= nil then -- (cable cars have doors of their own)
      local stands = math.abs(tram:GetSpeed()) < STILL
      if stands then
        tram.StopTime = OPEN
      end
      if stands ~= (open[tram] or false) then
        tram.CanOpenTheDoor = stands
        open[tram] = stands
        if Config.LOGGING then
          Config.Log(LOG, tram:GetName() .. (stands and " stands: doors open" or " moves: doors close"))
        end
      end
    end
  end
end

function T.Tick(dt)
  wait = wait - (dt or 0)
  if wait > 0 or not Config.Flag("TramDoors") then
    return
  end
  wait = LOOK
  local ok, err = pcall(Look)
  if not ok then
    wait = 2 -- something unexpected (a map loading...): wait a moment, then carry on
    Config.Log(LOG, "paused for 2 s: " .. tostring(err))
  end
end

return T
