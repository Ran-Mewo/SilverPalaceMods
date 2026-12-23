-- MoreLikeAAA trams: the doors open at stations, and there are seats and passengers inside.
-- Settings: TramDoors, TramPassengers. Debug log (off unless LOGGING is set in MoreLikeAAA_Config): Trams.txt.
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
-- chairs, and settings for 2-5 passengers but nobody to be one. The chairs are the cable car's
-- (whose mounts are laid out alike). The passengers are townspeople of the kinds standing around,
-- made, seated and taken away again by the game's own manager of them (USPPlotActorManagerSystem).
local Config = require("MoreLikeAAA_Config")
local Ragdoll = require("MoreLikeAAA_Ragdoll")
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

local LOOK = 1      -- s between looks for trams that came or went (the game has no event for it; they show from 50 m)...
local SEATING = 0.2 -- s: ...and while passengers are taking their seats
local FAR = 8000    -- cm: passengers of trams further away than this are taken away (they are shown up to 50 m)
local HIP = {X = 22, Z = 57} -- cm: where the hips of someone sitting are, from the chair's origin
local CHAIR = "/Game/ArtRes/VehRes/SkyRail/Airbus/Default/Meshes/SM_SkyRail_Airbus_Chair_A01.SM_SkyRail_Airbus_Chair_A01"
local PEOPLE = "^SK_[BD]_%a+_Master$" -- the skeletons ordinary townspeople share (named characters have their own)
local VEHICLE = "/Game/LogicRes/DevelopGame/PublicTransit/Tram/DT_TramVehicle.DT_TramVehicle"

local ramps = {}   -- tram -> its ramps
local standing = {} -- station -> the tram there
local center       -- the event center this mod listens to
local manager      -- the game's manager of townspeople
local wait = 0
local inside = {}  -- tram -> {seats, people, boarded, waiting = how many aren't seated yet}
local kinds, known = {}, {} -- kinds of townspeople seen (a list, and as a set: false = can't sit)
local fewest, most  -- passengers of a tram
local logged       -- the last line of the log

local function Log(format, ...)
  if Config.LOGGING then
    local line = string.format(format, ...)
    if line ~= logged then
      logged = line
      Config.Log(LOG, line)
    end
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

local function OnStation(_, event) -- station ID * 100 + what happens there
  local Type, what = UE.ETransitStationPuzzleEventType, event % 100
  local happens = what == Type.Arrive and Arrived or what == Type.Depart and Departed
  if happens then
    local ok, err = pcall(happens, event // 100)
    if not ok then
      Log("%s", tostring(err))
    end
  end
end

-- Puts a chair on each of the tram's mounts, facing forward beside the wall; seats = where they are.
local function Furnish(tram, seats)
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

-- Kinds of townspeople standing around that could be passengers.
local function Learn(townspeople)
  local ordinary = 0
  for i = 1, townspeople:Num() do
    local actor = townspeople:Get(i)
    local model = actor.LeaderMesh and actor.LeaderMesh:GetSkeletalMeshAsset()
    if model and model:GetName():find(PEOPLE) then
      ordinary = ordinary + 1
      local kind = manager:GetObserveInfo(actor.PlotHandle).PlotTypeID
      if kind > 0 and known[kind] == nil then
        known[kind] = true
        kinds[#kinds + 1] = kind
      end
    end
  end
  Log("%d townspeople around, %d ordinary: %d kinds known", townspeople:Num(), ordinary, #kinds)
end

local function Leave(person)
  if Valid(person.actor) then
    local keep = UE.EDetachmentRule.KeepWorld
    person.actor:K2_DetachFromActor(keep, keep, keep) -- (the game uses them again elsewhere)
    Ragdoll.Spare(person.actor, nil)
  end
  manager:CallRecycleSceneNPC(person.handle, UE.EPlotActorCallerType.System)
end

local function Empty(rec)
  for k = #rec.people, 1, -1 do
    Leave(table.remove(rec.people, k))
  end
  rec.boarded = false
end

-- As many random people as the game's settings say, on random seats.
local function Board(tram, rec)
  if not fewest then
    local vehicles = UE.LoadObject(VEHICLE)
    local row = vehicles.RowStruct()
    UE.UDataTableFunctionLibrary.GetDataTableRowFromName(vehicles, UE.UDataTableFunctionLibrary.GetDataTableRowNames(vehicles, nil):ToTable()[1], row)
    fewest, most = row.MinPassengerCount, row.MaxPassengerCount
  end
  local free = {table.unpack(rec.seats)}
  for _ = 1, math.min(math.random(fewest, most), #free) do
    local kind = kinds[math.random(#kinds)]
    local handle = manager:AsyncSpawnSceneNPC(kind, tram:GetTransform(), UE.EPlotActorCallerType.System, UE.FPlotActorInitParam())
    rec.people[#rec.people + 1] = {handle = handle, kind = kind, seat = table.remove(free, math.random(#free))}
  end
  rec.boarded, rec.waiting = true, #rec.people
  Log("%d passengers, of %d kinds", #rec.people, #kinds)
end

-- One step of taking a seat, once the game has made the person: true when seated, false if they can't sit.
local function Sit(person, tram, townspeople)
  local hull = tram.BodyMesh
  if not person.actor then
    for i = 1, townspeople:Num() do
      if townspeople:Get(i).PlotHandle == person.handle then person.actor = townspeople:Get(i) end
    end
    if not person.actor or not manager:IsPlotActorActivated(person.handle) then
      person.looks = (person.looks or 0) + 1
      if person.looks == 25 then
        Log("kind %d (handle %s) still not made: %s, assets %s", person.kind, tostring(person.handle),
          person.actor and "inactive" or "no actor", tostring(manager:CheckPlotAssetPrepared(person.handle)))
      end
      person.actor = nil
      return nil -- still being made
    end
    local pose = UE.FPlotActorBodyStateType()
    pose.ID = "Sit"
    if not manager:CheckIfBodyStateConfigured(person.handle, pose) then
      known[person.kind] = false
      for i, kind in ipairs(kinds) do
        if kind == person.kind then table.remove(kinds, i) break end
      end
      return false
    end
    local play = UE.FPlotAnimPlayBasicParam()
    play.PlayRate = 1
    manager:PlotAnim_BodyState(person.handle, pose, play)
    Ragdoll.Spare(person.actor, false) -- (nobody is knocked out of a tram)
    local snap = UE.EAttachmentRule.SnapToTarget
    person.actor:K2_AttachToComponent(hull, "None", snap, snap, UE.EAttachmentRule.KeepRelative, false)
    person.actor:K2_SetActorRelativeLocation(person.seat, false, UE.FHitResult(), true)
  elseif person.actor:WasRecentlyRendered(0.1) then
    -- Everyone sits differently: moved so that their hips are on the seat. (Unseen, they aren't animated.)
    local hips = UE.UKismetMathLibrary.InverseTransformLocation(hull:K2_GetComponentToWorld(), person.actor.LeaderMesh:GetSocketLocation("pelvis"))
    local s = person.seat
    person.actor:K2_SetActorRelativeLocation(UE.FVector(2 * s.X + HIP.X - hips.X, 2 * s.Y - hips.Y, 2 * s.Z + HIP.Z - hips.Z), false, UE.FHitResult(), true)
    Log("kind %d seated, moved by (%.0f %.0f %.0f)", person.kind, s.X + HIP.X - hips.X, s.Y - hips.Y, s.Z + HIP.Z - hips.Z)
    return true
  end
end

-- Seats and passengers for the trams around. True while someone is still taking a seat.
local function Interiors()
  if not Valid(manager) then
    manager = UE.USPGameSystemManager.Get(_SP.OwningGameInstance):GetGameSystem(UE.USPPlotActorManagerSystem.StaticClass())
  end
  local pawn = UE.UGameplayStatics.GetPlayerPawn(_SP.GetWorld(), 0)
  local here = pawn and pawn:K2_GetActorLocation()
  if not here then
    return
  end
  for tram, rec in pairs(inside) do
    if not Valid(tram) then
      inside[tram] = nil
      Empty(rec)
    end
  end
  local townspeople, seating
  local trams = All(UE.APublicTransitActorBase)
  for i = 1, trams:Num() do
    local tram = trams:Get(i)
    if tram.CanOpenTheDoor ~= nil then
      local at = tram:K2_GetActorLocation()
      local rec = inside[tram]
      if tram.bHidden or (at.X - here.X) ^ 2 + (at.Y - here.Y) ^ 2 > FAR * FAR then
        if rec and rec.boarded then
          Empty(rec)
        end
      else
        if not rec then
          rec = {seats = {}, people = {}}
          inside[tram] = rec -- (once, whatever happens)
          Furnish(tram, rec.seats)
        end
        if not rec.boarded or rec.waiting > 0 then -- (once all are seated there is nothing more to do)
          townspeople = townspeople or All(UE.ASceneNPCActor)
          if not rec.boarded then
            Learn(townspeople)
            if #kinds > 0 then
              Board(tram, rec)
            end
          end
          for k = #rec.people, 1, -1 do
            local person = rec.people[k]
            if not person.seated then
              person.seated = Sit(person, tram, townspeople)
              if person.seated ~= nil then
                rec.waiting = rec.waiting - 1
              end
              if person.seated == false then
                Leave(table.remove(rec.people, k))
              end
            end
          end
          seating = seating or rec.boarded and rec.waiting > 0
        end
      end
    end
  end
  return seating
end

function T.Tick(dt)
  wait = wait - (dt or 0)
  if wait <= 0 and Config.Flag("TramPassengers") then
    local started = Config.LOGGING and os.clock()
    local ok, seating = pcall(Interiors)
    wait = not ok and 2 or seating and SEATING or LOOK
    if not ok then -- something unexpected (a map loading...): wait a moment, then carry on
      Log("paused for 2 s: %s", tostring(seating))
    elseif started and os.clock() - started > 0.005 then
      Log("a look took %.0f ms", (os.clock() - started) * 1000)
    end
  end
  -- Listens to the stations (again, should the game have started a new event center).
  if _SP.CppEventCenter ~= center and Config.Flag("TramDoors") then
    center = _SP.CppEventCenter
    center:RegisterCppEvent(UE.ESPGameLuaEvent.OnStationPuzzleEvent, T, OnStation)
  end
end

return T
