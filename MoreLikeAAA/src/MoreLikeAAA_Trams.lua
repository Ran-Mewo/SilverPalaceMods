-- MoreLikeAAA trams: the doors open at stations, and there are seats inside.
-- Settings: TramDoors, TramSeats. Debug log (off unless LOGGING is set in MoreLikeAAA_Config): Trams.txt.
--
-- The game has it all, only not connected: its tram (BP_TramBase) has doors and steps that fold out
-- while CanOpenTheDoor is set, and counts StopTime down to close them again just before it leaves;
-- its stations announce every arrival to the arrival signs (OnStationPuzzleEvent). This passes the
-- arrival on to the tram. Two things its doors can't do:
--  * only those on the right are animated. All four doorways are alike, so at a platform on the left
--    (where the station's sign hangs) the part with the doors is turned around first;
--  * nobody fits through: each open leaf collides as a 72 cm thick capsule, and the floor is 76 cm
--    above the platform. Until the tram departs the doors don't collide, and there are invisible
--    ramps in front of the doorways.
--
-- Its interior was left unfinished as well: the tram has mounts for chairs along its walls but no
-- chairs. This puts the cable car's there (whose mounts are laid out alike); MoreLikeAAA_Seats makes
-- them sittable while you are on board, which the game announces too.
local Config = require("MoreLikeAAA_Config")
local Seats = require("MoreLikeAAA_Seats")
local T = {}

local LOG = "Trams.txt"
local STOP = 5     -- s a tram stands at a station (every stop in the game's DT_TramRouteInfo)
local NEAR = 3000  -- cm: the tram is this close to the station's sign (it is 14 m long)
local SLOW = 100   -- cm/s: the one that arrived, not one passing by
local DOORS = "SK_Railtrain_RailwayBus01_Door_A01" -- the tram's part with the doors and steps
local CUBE = "/Engine/BasicShapes/Cube.Cube" -- 1 m
-- A ramp, on the doors' part: from the edge of the floor (116 cm from the middle, 76 cm up) down to
-- the platform 120 cm further out.
local RAMP = {x = 355, y = 173, z = 30, roll = 35, size = {1.2, 1.46, 0.1}}

local LOOK = 1      -- s between looks for trams without chairs (the game has no event for new ones; they show from 50 m)
local LONG = 1000   -- cm: you are on board of the tram this close
local CHAIR = "/Game/ArtRes/VehRes/SkyRail/Airbus/Default/Meshes/SM_SkyRail_Airbus_Chair_A01.SM_SkyRail_Airbus_Chair_A01"

local ramps = {}   -- tram -> its ramps
local standing = {} -- station -> the tram there
local center       -- the event center this mod listens to
local wait = 0
local chairs = {}  -- tram -> where its chairs are, on its body

local function Log(format, ...)
  if Config.LOGGING then
    Config.Log(LOG, os.date("%H:%M:%S ") .. string.format(format, ...))
  end
end

local function Valid(o)
  return o ~= nil and o:IsValid()
end

local function All(class)
  local found = UE.TArray(UE.AActor)
  UE.UGameplayStatics.GetAllActorsOfClass(_SP.GetWorld(), class.StaticClass(), found)
  return found
end

-- While its doors are open one can walk through them, up and down the ramps.
local function Passable(tram, open)
  local On, Off = UE.ECollisionEnabled.QueryAndPhysics, UE.ECollisionEnabled.NoCollision
  local doors = tram[DOORS]
  if not ramps[tram] then
    for old in pairs(ramps) do
      if not Valid(old) then ramps[old] = nil end
    end
    ramps[tram] = {}
    local cube, snap = UE.LoadObject(CUBE), UE.EAttachmentRule.SnapToTarget
    for i, x in ipairs({RAMP.x, -RAMP.x}) do
      local ramp = tram:AddComponentByClass(UE.UStaticMeshComponent.StaticClass(), false, UE.FTransform(), false)
      ramps[tram][i] = ramp
      ramp:SetMobility(UE.EComponentMobility.Movable)
      ramp:SetStaticMesh(cube)
      ramp:SetHiddenInGame(true, false)
      ramp:SetCollisionProfileName(tram.BodyMesh:GetCollisionProfileName())
      ramp:K2_AttachToComponent(doors, "None", snap, snap, snap, false)
      ramp:K2_SetRelativeLocationAndRotation(UE.FVector(x, RAMP.y, RAMP.z), UE.FRotator(0, 0, RAMP.roll), false, UE.FHitResult(), true)
      ramp:SetRelativeScale3D(UE.FVector(table.unpack(RAMP.size)))
    end
  end
  doors:SetCollisionEnabled(open and Off or On)
  for _, ramp in ipairs(ramps[tram]) do
    ramp:SetCollisionEnabled(open and On or Off)
  end
end

local function Arrived(station)
  local puzzle = _SP.ModuleManager:GetSubModule("PuzzleModule"):GetPuzzleInstance(station)
  local sign = puzzle and puzzle:GetFirstPuzzleObjectLocation()
  if not sign then
    return -- far away: no sign there, and no tram to be seen
  end
  local found = All(UE.APublicTransitActorBase)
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
    local side = UE.UKismetMathLibrary.InverseTransformLocation(tram:GetTransform(), UE.FVector(sign.x, sign.y, sign.z)).Y
    tram[DOORS]:K2_SetRelativeRotation(UE.FRotator(0, side < 0 and 180 or 0, 0), false, UE.FHitResult(), true)
    standing[station] = tram
    Passable(tram, true)
    tram.StopTime = STOP
    tram.CanOpenTheDoor = true
    Log("arrival at station %d: doors open, sign %.0f cm to the right", station, side)
  else
    Log("arrival at station %d: no tram seen", station)
  end
end

local function Departed(station)
  local tram = standing[station]
  standing[station] = nil
  if Valid(tram) then
    Passable(tram, false)
  end
end

local function Do(what, ...)
  local ok, err = pcall(what, ...)
  if not ok then
    Log("%s", tostring(err))
  end
end

local function OnStation(_, event) -- station ID * 100 + what happens there
  local Type, what = UE.ETransitStationPuzzleEventType, event % 100
  if what == Type.Arrive then
    Do(Arrived, event // 100)
  elseif what == Type.Depart then
    Do(Departed, event // 100)
  end
end

-- Puts a chair on each of the tram's mounts, facing forward beside the wall; seats = where they are.
local function Chairs(tram, seats)
  local hull, chair = tram.BodyMesh, UE.LoadObject(CHAIR)
  local half = chair:GetBoundingBox().Max.Y
  local snap = UE.EAttachmentRule.SnapToTarget
  while hull:DoesSocketExist("Chair_0" .. #seats + 1) do
    local at = hull:GetSocketTransform("Chair_0" .. #seats + 1, UE.ERelativeTransformSpace.RTS_Component).Translation
    local seat = UE.FVector(at.X, at.Y - (at.Y > 0 and half or -half), at.Z)
    local c = tram:AddComponentByClass(UE.UStaticMeshComponent.StaticClass(), false, UE.FTransform(), false)
    c:SetMobility(UE.EComponentMobility.Movable)
    c:SetStaticMesh(chair)
    c:SetCollisionProfileName(hull:GetCollisionProfileName())
    c:K2_AttachToComponent(hull, "None", snap, snap, snap, false)
    c:K2_SetRelativeLocation(seat, false, UE.FHitResult(), true)
    seats[#seats + 1] = seat
  end
  Log("%d chairs put in", #seats)
end

-- Chairs for the trams around that have none yet.
local function Furnish()
  for tram in pairs(chairs) do
    if not Valid(tram) then chairs[tram] = nil end
  end
  local trams = All(UE.APublicTransitActorBase)
  for i = 1, trams:Num() do
    local tram = trams:Get(i)
    if tram.CanOpenTheDoor ~= nil and not chairs[tram] then
      chairs[tram] = {} -- (once, whatever happens)
      Chairs(tram, chairs[tram])
    end
  end
end

local function Boarded(entered)
  Log("got %s%s", entered and "in" or "out", Seats.Riding() and ", while seated: ignored" or "")
  if Seats.Riding() then
    return -- the game loses track of a seated character, who can't get out
  end
  Seats.Ashore()
  if not entered then
    return
  end
  Furnish()
  local here = UE.UGameplayStatics.GetPlayerPawn(_SP.GetWorld(), 0):K2_GetActorLocation()
  for tram, places in pairs(chairs) do
    local at = tram:K2_GetActorLocation()
    if (at.X - here.X) ^ 2 + (at.Y - here.Y) ^ 2 < LONG * LONG then
      Seats.Aboard(tram.BodyMesh, places)
      Log("on board: %d seats", #places)
      return
    end
  end
end

local function OnBoard(_, event) -- kind of vehicle * 100 + (1 = got in, 0 = got out)
  Do(Boarded, event % 100 == 1)
end

function T.Tick(dt)
  local doors, seats = Config.Flag("TramDoors"), Config.Flag("TramSeats")
  wait = wait - (dt or 0)
  if wait <= 0 and seats then
    wait = LOOK
    Do(Furnish)
  end
  -- Listens to the game's events (again, should it have started a new event center).
  if _SP.CppEventCenter ~= center then
    center = _SP.CppEventCenter
    if doors then
      center:RegisterCppEvent(UE.ESPGameLuaEvent.OnStationPuzzleEvent, T, OnStation)
    end
    if seats then
      center:RegisterCppEvent(UE.ESPGameLuaEvent.OnPublicTransitPlayerVehicleStateChanged, T, OnBoard)
    end
  end
end

return T
