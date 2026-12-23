-- MoreLikeAAA trams and cable cars: the doors open at stations, and there are seats inside.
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
-- The cable car stops and is announced alike, but its doors have bones and nothing that moves them:
-- a copy that can be posed takes their place during the stop and folds up. Only doorways with ground
-- outside open. The doors' collision includes a capsule that fills the aisle, so it stays off and each
-- doorway gets an invisible block instead: a wall while closed, the ramp to the ground while open.
--
-- The interiors were left unfinished as well: both have mounts for chairs along the walls but no
-- chairs. This puts the cable car's there; MoreLikeAAA_Seats makes them sittable while you are on
-- board, which the game announces too.
local Config = require("MoreLikeAAA_Config")
local Seats = require("MoreLikeAAA_Seats")
local T = {}

local LOG = "Trams.txt"
local STOP = 5     -- s they stand at a station (every stop in the game's DT_TramRouteInfo and DT_CableCarRouteInfo)
local NEAR = 5000  -- cm: the one that arrived is this close to the station's sign (they are 14 m long)
local SLOW = 100   -- cm/s: the one that arrived, not one passing by
local DOORS = "SK_Railtrain_RailwayBus01_Door_A01" -- the tram's part with the doors and steps
local CUBE = "/Engine/BasicShapes/Cube.Cube" -- 1 m
-- A ramp, on the doors' part: from the edge of the floor (116 cm from the middle, 76 cm up) down to
-- the platform 120 cm further out.
local RAMP = {x = 355, y = 173, z = 30, roll = 35, size = {1.2, 1.46, 0.1}}

-- The cable car, on its body: the floor's edge at the doorways, and the doorways: middle, the bones
-- of the door's four panels ("%d" = 1..4) and which way the first one folds outwards.
local CABLE_DOORS = "Sk_SkyRail_Airbus_Door_A01"
local SILL = {y = 131, z = -601}
local DOORWAYS = {
  {x = 467, side = 1, bones = "door1_0%d_l", turn = -1}, {x = 467, side = -1, bones = "door2_0%d_l", turn = 1},
  {x = -418, side = 1, bones = "door1_0%d_r", turn = 1}, {x = -418, side = -1, bones = "door2_0%d_r", turn = -1},
}
local WALL = {y = 141, z = -486, size = {1.5, 0.16, 2.4}} -- a closed doorway
local OUT, UP, DOWN = 150, 60, 130 -- cm: ground is looked for this far outside, from so far above the floor to so far below
local FOLD, FOLDING = 78, 0.8 -- degrees the panels turn, and the s it takes them

local LOOK = 1      -- s between looks for trams without chairs (the game has no event for new ones; they show from 50 m)
local LONG = 1000   -- cm: you are on board of the tram this close
local CHAIR = "/Game/ArtRes/VehRes/SkyRail/Airbus/Default/Meshes/SM_SkyRail_Airbus_Chair_A01.SM_SkyRail_Airbus_Chair_A01"

local ramps = {}   -- tram -> its ramps
local folding = {} -- cable car -> {mesh = the doors' copy, [i] = doorway i: {bones, their rotations closed, block}}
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

-- An invisible ramp (or wall), not placed yet, on a part of a tram or cable car.
local function Ramp(car, parent)
  local ramp, snap = car:AddComponentByClass(UE.UStaticMeshComponent.StaticClass(), false, UE.FTransform(), false), UE.EAttachmentRule.SnapToTarget
  ramp:SetMobility(UE.EComponentMobility.Movable)
  ramp:SetStaticMesh(UE.LoadObject(CUBE))
  ramp:SetHiddenInGame(true, false)
  ramp:SetCollisionProfileName(car.BodyMesh:GetCollisionProfileName())
  ramp:K2_AttachToComponent(parent, "None", snap, snap, snap, false)
  return ramp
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
    for i, x in ipairs({RAMP.x, -RAMP.x}) do
      local ramp = Ramp(tram, doors)
      ramps[tram][i] = ramp
      ramp:K2_SetRelativeLocationAndRotation(UE.FVector(x, RAMP.y, RAMP.z), UE.FRotator(0, 0, RAMP.roll), false, UE.FHitResult(), true)
      ramp:SetRelativeScale3D(UE.FVector(table.unpack(RAMP.size)))
    end
  end
  doors:SetCollisionEnabled(open and Off or On)
  for _, ramp in ipairs(ramps[tram]) do
    ramp:SetCollisionEnabled(open and On or Off)
  end
end

-- How far below (+) or above (-) a cable car's floor the ground outside a doorway is; nil: none there.
local function Ground(car, way)
  local y, at = way.side * (SILL.y + OUT), car.BodyMesh:K2_GetComponentToWorld()
  local from = at:TransformPositionNoScale(UE.FVector(way.x, y, SILL.z + UP))
  local to = at:TransformPositionNoScale(UE.FVector(way.x, y, SILL.z - DOWN))
  local found, hit = UE.UKismetSystemLibrary.LineTraceSingle(_SP.GetWorld(), from, to, UE.ECollisionChannel.ECC_WorldStatic, false)
  return found and from.Z - UP - hit.Location.Z or nil
end

-- Closes a doorway (below = nil), or lays its block as a ramp to the ground that far below the floor.
local function Block(way, block, below)
  local place, roll, size = UE.FVector(way.x, way.side * WALL.y, WALL.z), 0, WALL.size
  if below then
    place = UE.FVector(way.x, way.side * (SILL.y + OUT / 2), SILL.z - below / 2 - 5)
    roll, size = way.side * math.deg(math.atan(below, OUT)), {1.2, math.sqrt(OUT * OUT + below * below) / 100, 0.1}
  end
  block:K2_SetRelativeLocationAndRotation(place, UE.FRotator(0, 0, roll), false, UE.FHitResult(), true)
  block:SetRelativeScale3D(UE.FVector(table.unpack(size)))
end

-- The cable car's doors, once: the copy that can be posed, with its panels' rotations, and the blocks.
local function Foldable(car)
  for old in pairs(folding) do
    if not Valid(old) then folding[old] = nil end
  end
  local f, snap = folding[car], UE.EAttachmentRule.SnapToTarget
  if not f then
    f = {mesh = car:AddComponentByClass(UE.UPoseableMeshComponent.StaticClass(), false, UE.FTransform(), false)}
    f.mesh:SetSkinnedAssetAndUpdate(car[CABLE_DOORS]:GetSkeletalMeshAsset(), true)
    f.mesh:SetCollisionEnabled(UE.ECollisionEnabled.NoCollision)
    f.mesh:K2_AttachToComponent(car.BodyMesh, "None", snap, snap, snap, false)
    car[CABLE_DOORS]:SetCollisionEnabled(UE.ECollisionEnabled.NoCollision)
    for i, way in ipairs(DOORWAYS) do
      f[i] = {block = Ramp(car, car.BodyMesh)}
      Block(way, f[i].block)
      for k = 1, 4 do
        local bone = way.bones:format(k)
        f[i][k] = {bone, f.mesh:GetBoneRotationByName(bone, UE.EBoneSpaces.ComponentSpace)}
      end
    end
    folding[car] = f
  end
  return f
end

-- Opens a cable car's doors where there is ground outside, and closes them just before it leaves.
local function OpenCableCar(car)
  local open = {}
  for i, way in ipairs(DOORWAYS) do
    open[i] = Ground(car, way)
    Log("  doorway %d: ground %s", i, open[i] and string.format("%.0f cm below the floor", open[i]) or "not found")
  end
  if not next(open) then
    return
  end
  local f, doors = Foldable(car), car[CABLE_DOORS]
  for i, below in pairs(open) do
    Block(DOORWAYS[i], f[i].block, below)
  end
  local function Swap(standing)
    doors:SetHiddenInGame(standing, false)
    f.mesh:SetHiddenInGame(not standing, false)
  end
  Swap(true)
  local System, t, shown, timer = UE.UKismetSystemLibrary, 0, nil, nil
  timer = System.K2_SetTimerDelegate({car, function() -- each frame of the stop
    t = t + UE.UGameplayStatics.GetWorldDeltaSeconds(_SP.GetWorld())
    local share = math.max(0, math.min(1, t / FOLDING, (STOP - t) / FOLDING))
    if share ~= shown then
      shown = share
      for i in pairs(open) do
        for k, panel in ipairs(f[i]) do
          local bone, closed = panel[1], panel[2]
          local turn = DOORWAYS[i].turn * (k % 2 == 1 and 1 or -1) * FOLD * share
          f.mesh:SetBoneRotationByName(bone, UE.FRotator(closed.Pitch, closed.Yaw + turn, closed.Roll), UE.EBoneSpaces.ComponentSpace)
        end
      end
    end
    if t >= STOP then
      System.K2_ClearTimerHandle(_SP.GetWorld(), timer)
      Swap(false)
      for i in pairs(open) do
        Block(DOORWAYS[i], f[i].block)
      end
    end
  end}, 0.001, true, true, 0, 0)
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
    local d = (at.X - sign.x) ^ 2 + (at.Y - sign.y) ^ 2 + (at.Z - sign.z) ^ 2 -- (cable cars pass over trams)
    if d < least and (t.CanOpenTheDoor ~= nil or t[CABLE_DOORS]) and math.abs(t:GetSpeed()) < SLOW then
      tram, least = t, d
    end
  end
  if tram and tram.CanOpenTheDoor == nil then
    Log("arrival at station %d: cable car, %.0f m from the sign", station, math.sqrt(least) / 100)
    OpenCableCar(tram)
  elseif tram then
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

-- Puts a chair on each mount, facing forward beside the wall; seats = where they are. The tram's
-- mounts are at the wall, the cable car's where the chairs' middle goes.
local function Chairs(tram, seats)
  local hull, chair = tram.BodyMesh, UE.LoadObject(CHAIR)
  local mount = tram.CanOpenTheDoor ~= nil and "Chair_0" or "Chair0"
  local half = mount == "Chair_0" and chair:GetBoundingBox().Max.Y or 0
  local snap = UE.EAttachmentRule.SnapToTarget
  while hull:DoesSocketExist(mount .. #seats + 1) do
    local at = hull:GetSocketTransform(mount .. #seats + 1, UE.ERelativeTransformSpace.RTS_Component).Translation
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
    if not chairs[tram] and (tram.CanOpenTheDoor ~= nil or tram[CABLE_DOORS]) then
      chairs[tram] = {} -- (once, whatever happens)
      Chairs(tram, chairs[tram])
    end
  end
end

local function Boarded(entered)
  Log("got %s", entered and "in" or "out")
  Seats.Ashore()
  if not entered then
    return
  end
  Furnish()
  local here = UE.UGameplayStatics.GetPlayerPawn(_SP.GetWorld(), 0):K2_GetActorLocation()
  for tram, places in pairs(chairs) do
    local at = tram:K2_GetActorLocation()
    if (at.X - here.X) ^ 2 + (at.Y - here.Y) ^ 2 + (at.Z - here.Z) ^ 2 < LONG * LONG then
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
