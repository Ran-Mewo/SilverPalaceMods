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
-- (whose mounts are laid out alike). The passengers are random ordinary townspeople, made,
-- seated and taken away again by the game's own manager of them (USPPlotActorManagerSystem).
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
local TRIES = 50    -- looks after which someone who still isn't there is given up
local NAME = "MoreLikeAAA" -- what the game's manager knows this mod by
local PEOPLE = "/Game/LogicRes/DevelopGame/Plot/DT_PlotAvatar_SceneNPC.DT_PlotAvatar_SceneNPC"
-- Their looks are named by who they are and their number, which is also their kind: Man_93200005.
-- 931..937: men, women, boys... all with a sitting pose (the simpler ones, 951..957, only stand).
local LOOK_OF = "PDA_PlotActor_Avatar_(%a+)_(93[1-7]00%d%d%d)"
local ORDINARY = {Man = true, Woman = true, YoungMan = true, YoungWoman = true, Boy = true, Girl = true, Child = true}
local VEHICLE = "/Game/LogicRes/DevelopGame/PublicTransit/Tram/DT_TramVehicle.DT_TramVehicle"

local ramps = {}   -- tram -> its ramps
local standing = {} -- station -> the tram there
local center       -- the event center this mod listens to
local manager      -- the game's manager of townspeople
local wait = 0
local inside = {}  -- tram -> {seats, people, boarded, waiting = how many aren't seated yet}
local kinds        -- the kinds of townspeople that ride trams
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

-- The kinds of ordinary townspeople, from the game's table of them, and how many ride a tram, from
-- its table of vehicles.
local function Read()
  local Table = UE.UDataTableFunctionLibrary
  kinds = {}
  for _, look in ipairs(Table.GetDataTableColumnAsString(UE.LoadObject(PEOPLE), "AvatarMeshAsset"):ToTable()) do
    local who, kind = look:match(LOOK_OF)
    if ORDINARY[who] then
      kinds[#kinds + 1] = tonumber(kind)
    end
  end
  local vehicles = UE.LoadObject(VEHICLE)
  local row = vehicles.RowStruct()
  Table.GetDataTableRowFromName(vehicles, Table.GetDataTableRowNames(vehicles, nil):ToTable()[1], row)
  fewest, most = row.MinPassengerCount, row.MaxPassengerCount
  Log("%d kinds of townspeople, %d to %d passengers", #kinds, fewest, most)
end

local function Leave(person)
  local System = UE.EPlotActorCallerType.System
  if Valid(person.actor) then
    local keep = UE.EDetachmentRule.KeepWorld
    person.actor:K2_DetachFromActor(keep, keep, keep) -- (the game uses them again elsewhere)
    person.actor.MovementComponent:SetComponentTickEnabled(true)
    Ragdoll.Spare(person.actor, nil)
  end
  if person.handle then
    if person.handle >= 0 then
      manager:CallRecycleSceneNPC(person.handle, System)
    end
    manager:TryAbandonSceneNPC(person.kind, NAME, System)
  end
end

local function Empty(rec)
  for k = #rec.people, 1, -1 do
    Leave(table.remove(rec.people, k))
  end
  rec.boarded = false
end

-- As many random people as the game's settings say, on random seats.
local function Board(rec)
  local free = {table.unpack(rec.seats)}
  for _ = 1, math.min(math.random(fewest, most), #free) do
    rec.people[#rec.people + 1] = {kind = kinds[math.random(#kinds)], looks = 0, seat = table.remove(free, math.random(#free))}
  end
  rec.boarded, rec.waiting = true, #rec.people
end

local function Actor(handle)
  local townspeople = All(UE.APlotActorBase)
  for i = 1, townspeople:Num() do
    if townspeople:Get(i).PlotHandle == handle then
      return townspeople:Get(i)
    end
  end
end

-- One step of taking a seat: true when seated, false if it doesn't work out, nil to be continued.
local function Sit(person, tram)
  local hull, actor = tram.BodyMesh, person.actor
  if not person.handle then -- the game only makes people whose looks and poses are ordered first
    local order = UE.FPreOrderPlotActorHandle()
    order.PlotTypeID, order.bLoadAll = person.kind, true
    manager:PreOrderSceneNPCWithOption(NAME, order, UE.EPlotActorCallerType.System)
    person.handle = -1
  elseif person.handle < 0 then
    local param = UE.FPlotActorInitParam()
    param.PlotLabel, param.bSpawnInvisible = NAME, true -- (seen once on the tram, not standing on the tracks)
    person.handle = manager:AsyncSpawnSceneNPC(person.kind, tram:GetTransform(), UE.EPlotActorCallerType.System, param)
  elseif not actor then
    actor = Actor(person.handle)
    if actor then
      person.actor = actor
      Ragdoll.Spare(actor, false) -- (nobody is knocked out of a tram)
      actor.MovementComponent:SetComponentTickEnabled(false) -- (it would keep them on the ground)
      local snap = UE.EAttachmentRule.SnapToTarget
      local on = actor:K2_AttachToComponent(hull, "None", snap, snap, UE.EAttachmentRule.KeepRelative, false)
      actor:K2_SetActorRelativeLocation(person.seat, false, UE.FHitResult(), true)
      Log("kind %d made (handle %d), on the tram: %s", person.kind, person.handle, tostring(on))
    end
  elseif not person.sits then
    local pose, play = UE.FPlotActorBodyStateType(), UE.FPlotAnimPlayBasicParam()
    pose.ID, play.PlayRate = "Sit", 1
    person.sits = manager:PlotAnim_BodyState(person.handle, pose, play)
    if person.sits then
      manager:SetPlotActorVisibility(person.handle, true)
    end
  elseif actor:WasRecentlyRendered(0.1) then
    -- Everyone sits differently: moved so that their hips are on the seat. (Unseen, they aren't animated.)
    local hips = UE.UKismetMathLibrary.InverseTransformLocation(hull:K2_GetComponentToWorld(), actor.LeaderMesh:GetSocketLocation("pelvis"))
    local s = person.seat
    actor:K2_SetActorRelativeLocation(UE.FVector(2 * s.X + HIP.X - hips.X, 2 * s.Y - hips.Y, 2 * s.Z + HIP.Z - hips.Z), false, UE.FHitResult(), true)
    Log("kind %d seated, moved by (%.0f %.0f %.0f)", person.kind, s.X + HIP.X - hips.X, s.Y - hips.Y, s.Z + HIP.Z - hips.Z)
    return true
  end
  person.looks = person.looks + (person.sits and 0 or 1)
  if person.looks > TRIES then
    Log("kind %d given up (handle %d): %s", person.kind, person.handle, actor and "doesn't sit" or "not made")
    return false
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
  if not kinds then
    Read()
  end
  local seating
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
          if not rec.boarded then
            Board(rec)
          end
          for k = #rec.people, 1, -1 do
            local person = rec.people[k]
            if not person.seated then
              person.seated = Sit(person, tram)
              if person.seated ~= nil then
                rec.waiting = rec.waiting - 1
              end
              if person.seated == false then
                Leave(table.remove(rec.people, k))
              end
              break -- one after the other: making someone takes the game a moment
            end
          end
          seating = seating or rec.waiting > 0
        end
      end
    end
  end
  return seating
end

function T.Tick(dt)
  wait = wait - (dt or 0)
  if wait <= 0 and Config.Flag("TramPassengers") then
    local ok, seating = pcall(Interiors)
    wait = not ok and 2 or seating and SEATING or LOOK
    if not ok then -- something unexpected (a map loading...): wait a moment, then carry on
      Log("paused for 2 s: %s", tostring(seating))
    end
  end
  -- Listens to the stations (again, should the game have started a new event center).
  if _SP.CppEventCenter ~= center and Config.Flag("TramDoors") then
    center = _SP.CppEventCenter
    center:RegisterCppEvent(UE.ESPGameLuaEvent.OnStationPuzzleEvent, T, OnStation)
  end
end

return T
