-- MoreLikeAAA seats: every bench, chair, stool and sofa in the open world can be sat on, the
-- same way as the game's own sittable benches (its prompt, its animations, stand up by moving).
-- Settings: Seats. Debug log (off unless LOGGING is set in MoreLikeAAA_Config): Seats.txt.
--
-- The game's sittable seats are "claims" (s_Common_Claim): rows of its C_Claim table, each a
-- position and rotation, up to 3 places to sit (slots, on the ground in front of the seat, where
-- the character stands while seated) and an interaction entity whose prop it spawns. Town props
-- are not objects scripts can find at runtime (the game draws them through FastGeo), so every
-- placed seat comes from the map files, extracted by Extract-Seats.ps1 into MoreLikeAAA_SeatData.
-- Near the player this adds a claim for each, with the game's chair entity, hides the bench prop
-- that entity brings (the real seat is already there) and leaves out what the game's chairs do
-- besides sitting: healing the party and reporting the sit. On any seat, the game's own too, the
-- menu and photo mode open as usual, and photo mode keeps the character sitting.
local Config = require("MoreLikeAAA_Config")
local S = {}

local LOG = "Seats.txt"
local LOOK = 1          -- s between looks at which seats are near
local ADD = 1200          -- cm: on foot, seats this close get a claim (each is an actor of the game, so no more than needed)
local DROP = 2400         -- cm: claims this far away are removed again
local CELL = 2000       -- cm: grid cell of the seat lookup
local SAME = 50         -- cm: a placed seat this close to one of the game's own is that seat
local REACH = 60        -- cm around a seat from which it can be sat on (any side: chairs stand at tables)
local FIRST_ID = 2000000000 -- claim IDs from here on are this mod's (the game's are 9-digit)
-- Chairs in a tram, from the chair's own place on it: where one stands when seated (as far in front of
-- the cushion and below it as on the game's bench), and the box around it the prompt shows in.
local STAND = {x = 71, y = 0, z = 0.5}
local BOX = {x = 26, z = 110, dx = 71, dy = 96, dz = 150}
local EASE = 0.4         -- s to get to one's place in front of the chair, and from there to the aisle
local HALF = 36          -- cm: half a chair's width (between the chairs one would be stuck: 60 cm of room)
local CHAIR = "Module/CommonSubModule/SubModule_Claim/ModuleSystem/Instances/Behaviors/lt_Common_Claim_Behavior_Chair"
local PHOTO = "/Module/CommonSubModule/SubModule_Photo/ModuleSystem/s_CSM_P_PhotoSystem" -- (written as the game requires it)
local SCREENS = {LK_Key_Escape = 11801, LK_Key_F6 = 12901} -- keys and the screens they open: menu, photo mode

local system, map, template, grid, seats, meshes -- the claim system, the map and its seats (grid nil: none)
local official = {}                         -- seat index -> the game's own claim for that very seat
local active, fresh = {}, {}                -- claim ID -> seat index while this mod's claim exists; those whose prop may still show
local hidden = setmetatable({}, {__mode = "k"}) -- interaction handles whose prop is hidden
local aboard, body = {}, nil                -- claim ID -> its chair's place on the tram you are in; the tram's body
local lastID = FIRST_ID + 100000000         -- of a tram chair's claim: new ones each time you get in
local rider, place, aisle                   -- the character sitting in a tram, where on it, and where they step out to
local holding, glide, held                  -- the timer that keeps them there, what it does each frame, and where that was last
local leaving                               -- the animation of them standing up, once the chair is done with them
local coming = {}                           -- claims to be added, one a frame (the game makes an actor for each)
local nextLook, hooked, pause = 0, false, 0

local function Log(format, ...)
  if Config.LOGGING then
    Config.Log(LOG, os.date("%H:%M:%S ") .. string.format(format, ...))
  end
end

local function Ours(id)
  return type(id) == "number" and id >= FIRST_ID
end

-- Hands one of this mod's claims back to the claim system to remove.
local function Drop(id)
  local record = system.ClaimRecords[id]
  if record then
    record.InstanceState = UE.ESPLEInstancesState.Unload
    system.PendingList[id] = true
  end
end

-- A chair of the tram is where the tram is now: its claim is told.
local function Place(id, data)
  local at = body:K2_GetComponentToWorld()
  local p = at:TransformPositionNoScale(aboard[id])
  data.Position.x, data.Position.y, data.Position.z = p.X, p.Y, p.Z
  data.Rotation.yaw = at.Rotation:ToRotator().Yaw
end

-- The game moves a character who sits down or stands up to where the seat was in the world, and the
-- tram drives on: each frame until that is over, they are put back in their place on it (gliding to
-- a new one). A timer of the engine does it: those run once everything has moved, right before the
-- frame is drawn.
local StandUp
local function Hold(to)
  local Math, root = UE.UKismetMathLibrary, rider:K2_GetRootComponent()
  local at, turned, ahead = holding and held or root.RelativeLocation, UE.FRotator(0, root.RelativeRotation.Yaw, 0), UE.FRotator(0, 0, 0)
  local from, time = UE.FVector(at.X, at.Y, at.Z), 0
  glide = function()
    time = time + UE.UGameplayStatics.GetWorldDeltaSeconds(rider)
    local part = math.min(time / EASE, 1)
    held = Math.VLerp(from, to, part)
    root:K2_SetRelativeLocationAndRotation(held, Math.RLerp(turned, ahead, part, true), false, UE.FHitResult(), true)
    return part == 1
  end
  holding = holding or UE.UKismetSystemLibrary.K2_SetTimerDelegate({rider, function()
    if glide() and leaving and rider:GetCurrentMontage() ~= leaving then
      StandUp()
    end
  end}, 0.001, true, true, 0, 0)
end

local function Release()
  if holding then
    UE.UKismetSystemLibrary.K2_ClearTimerHandle(_SP.GetWorld(), holding)
    holding = nil
  end
end

function StandUp()
  Release()
  local keep = UE.EDetachmentRule.KeepWorld
  rider:K2_DetachFromActor(keep, keep, keep)
  rider, leaving = nil, nil
  Log("stood up in the tram")
end

-- Sitting in a tram, the character is part of it: it drives on meanwhile.
local function SitDown(id)
  local chair = aboard[id]
  leaving = nil
  rider = UE.UGameplayStatics.GetPlayerPawn(_SP.GetWorld(), 0)
  place = UE.FVector(chair.X + STAND.x, chair.Y + STAND.y, chair.Z + STAND.z + rider.CapsuleComponent:GetScaledCapsuleHalfHeight())
  local side = math.abs(chair.Y) - HALF - rider.CapsuleComponent:GetScaledCapsuleRadius() - 5
  aisle = UE.FVector(place.X, chair.Y > 0 and side or -side, place.Z + 2)
  local keep = UE.EAttachmentRule.KeepWorld
  local on = rider:K2_AttachToComponent(body, "None", keep, keep, keep, false)
  Hold(place)
  Log("sat down in the tram: %s", tostring(on))
end

local function Hook()
  -- The game's chairs heal the party once seated and report each sit; this mod's seats don't.
  local B = require(CHAIR)
  local change, report = B.OnInteractingObjectStateChange, B.TrackDataReport_Interaction
  B.OnInteractingObjectStateChange = function(self, LastState, CurrentState)
    local owner = self.Owner
    if owner and Ours(owner.ID) then
      local State = owner.ParentSystem.ParentSubModule.SubModuleConfig.ClaimState
      if rider and LastState == State.SittingDown then
        Release()
      elseif rider and CurrentState == State.StandingUp then
        Hold(place)
      end
      if LastState == State.SittingDown and CurrentState == State.Seated then
        return self:BindSeatedKey() -- (all else the game does here is heal)
      end
      if aboard[owner.ID] and CurrentState == State.SittingDown then
        Place(owner.ID, owner.InstanceData)
        change(self, LastState, CurrentState)
        return SitDown(owner.ID)
      elseif rider and LastState == State.StandingUp then -- (a seat just added starts as Standed too)
        leaving = rider:GetCurrentMontage() or true -- (goes on for 1.6 s more, in which the tram wouldn't carry them)
        Hold(aisle)
      end
    end
    return change(self, LastState, CurrentState)
  end
  B.TrackDataReport_Interaction = function(self, ...)
    if not (self.Owner and Ours(self.Owner.ID)) then
      return report(self, ...)
    end
  end

  -- While seated the game listens only to the keys that stand up: open the menu and photo mode too.
  -- (Its input system refuses keys its tables don't list for a state, so that check is off meanwhile.)
  local bind, unbind = B.BindSeatedKey, B.UnbindSeatedKey
  B.BindSeatedKey = function(self)
    bind(self)
    local Types, Screens = _SP.DataManager.DataEnumTypeConfig, _SP.SystemFunctionController
    local Input = _SP.ModuleManager:GetSubModule("InputSystem").SubSystems.InputSystem
    self.ScreenKeys = {}
    Input.IsLuaLogicKeyAllowedAtState = function() return true end
    for key, screen in pairs(SCREENS) do
      table.insert(self.ScreenKeys, Input:BindLogicKeyClickEvent(Types.InputState.NPCInteractive, Types.InputLogicKey[key],
        UE.ESPInputTriggerType.Pressed, self, function()
          Log("open screen %d", screen)
          Screens:ExecuteSystemJump(screen, Screens.Config.SwitchReason.UserOperation)
        end))
    end
    Input.IsLuaLogicKeyAllowedAtState = nil -- (the class's own again)
    Log("seated: screen keys bound as %s", table.concat(self.ScreenKeys, ", "))
  end
  B.UnbindSeatedKey = function(self)
    unbind(self)
    for _, handle in ipairs(self.ScreenKeys or {}) do
      _SP.ModuleManager:GetSubModule("InputSystem"):UnBindLogicKeyEvent(handle)
    end
    self.ScreenKeys = nil
  end

  -- Photo mode normally swaps the team for standing stand-ins: seated, it keeps the real character,
  -- as it does on a horse.
  local P = require(PHOTO)
  local check = P.CheckPhotoMode
  P.CheckPhotoMode = function(self)
    if self.CharacterInfoFacade:GetCharacterInteractionState() == UE.ECharacterInteractionState.SitChair then
      self:QueuePhotoMode(self.PhotoModeEnum.InConnection)
    end
    check(self)
    Log("photo mode %s", tostring(self.PhotoMode))
  end
end

-- The claim system of the world now loaded, the seats of its map, and a chair row to copy.
-- Rebuilt when either changes. True when there are seats to look at.
local function Setup()
  local module = _SP.ModuleManager.CurrentModule
  local claims = module and module:GetSubModule("ClaimModule")
  local sys = claims and claims.SubSystems and claims.SubSystems.ClaimSystem
  local level = sys and UE.UGameplayStatics.GetCurrentLevelName(_SP.GetWorld(), true)
  if sys == system and level == map then
    return grid ~= nil
  end
  if sys ~= system and sys then
    -- This mod's claims are always "visible" (the game checks its own against level data).
    local visible = sys.IsClaimVisible
    sys.IsClaimVisible = function(self, id, ...)
      return Ours(id) or visible(self, id, ...)
    end
  end
  if sys == system and sys then
    for id in pairs(active) do -- another map, same claim system: the old map's seats go
      Drop(id)
    end
  end
  Release()
  system, map, grid, active, fresh, coming, aboard, rider, leaving = sys, level, nil, {}, {}, {}, {}, nil, nil
  if not sys then
    return false
  end
  if not hooked then
    hooked = true
    Hook()
  end
  local Chair = _SP.DataManager.DataEnumTypeConfig.EClaimType.Chair
  local claimed = {} -- the game's own claims by grid cell
  for id, c in pairs(sys.RawClaimTable) do
    if (c.ClaimType or Chair) == Chair and not template then
      template = c
    end
    local p = c.Position
    if p then
      local key = math.floor(p.x / CELL) * 100000 + math.floor(p.y / CELL)
      claimed[key] = claimed[key] or {}
      table.insert(claimed[key], {id = id, x = p.x, y = p.y, z = p.z})
    end
  end
  local data = require("MoreLikeAAA_SeatData")
  seats, meshes = data.maps[map], data.meshes
  Log("map %s: %d seats, game chair entity %s", tostring(map), seats and #seats // 6 or 0, template and tostring(template.InteractingEntityID) or "none")
  if not (seats and template) then
    return false
  end
  -- Seats by grid cell, and which of them the game has a claim of its own for.
  grid, official = {}, {}
  for i = 1, #seats, 6 do
    local x, y = seats[i + 1], seats[i + 2]
    local cx, cy = math.floor(x / CELL), math.floor(y / CELL)
    for gx = cx - 1, cx + 1 do
      for gy = cy - 1, cy + 1 do
        for _, c in ipairs(claimed[gx * 100000 + gy] or {}) do
          if (c.x - x) ^ 2 + (c.y - y) ^ 2 + (c.z - seats[i + 3]) ^ 2 < SAME * SAME then
            official[i] = c.id
          end
        end
      end
    end
    local key = cx * 100000 + cy
    grid[key] = grid[key] or {}
    table.insert(grid[key], i)
  end
  return true
end

-- A claim row for seat i of the map's list, like the game's own rows.
local function Claim(i)
  local V, Rot = _SP.BaseType.FVector, _SP.BaseType.FRotator
  local mesh = meshes[seats[i]]
  local scale = seats[i + 5]
  local slots, foot = mesh[2], mesh[3]
  local data = {
    ID = FIRST_ID + i, MapID = template.MapID, SourceType = template.SourceType,
    ClaimType = template.ClaimType, InteractingEntityID = template.InteractingEntityID,
    Position = V:new(seats[i + 1], seats[i + 2], seats[i + 3]), Rotation = Rot:new(0, seats[i + 4], 0),
    SlotCount = #slots,
    -- The prompt shows anywhere around the seat, not only in front (the game's benches stand free).
    TriggerBoxPosition = V:new(foot[1] * scale, foot[2] * scale, 110), TriggerBoxRotation = Rot:new(0, 0, 0),
    TriggerBoxExtent = V:new(foot[3] * scale + REACH, foot[4] * scale + REACH, 150),
  }
  for n = 1, 3 do
    local s = slots[n]
    data["SlotPosition" .. n] = s and V:new(s[1] * scale, s[2] * scale, s[3] * scale) or V:new(0, 0, 0)
    data["SlotRotation" .. n] = Rot:new(0, s and 90 or 0, 0) -- seated facing the seat's front
  end
  return data
end

-- A claim row for a chair of the tram you are in.
local function TramClaim(id)
  local V, Rot = _SP.BaseType.FVector, _SP.BaseType.FRotator
  local data = {
    ID = id, MapID = template.MapID, SourceType = template.SourceType, ClaimType = template.ClaimType,
    InteractingEntityID = template.InteractingEntityID, Position = V:new(0, 0, 0), Rotation = Rot:new(0, 0, 0),
    SlotCount = 1, SlotPosition1 = V:new(STAND.x, STAND.y, STAND.z), SlotRotation1 = Rot:new(0, 0, 0),
    TriggerBoxPosition = V:new(BOX.x, 0, BOX.z), TriggerBoxRotation = Rot:new(0, 0, 0), TriggerBoxExtent = V:new(BOX.dx, BOX.dy, BOX.dz),
  }
  Place(id, data)
  return data
end

-- The prop the chair entity spawns (the game's own bench) would stand in the real seat: hide it.
-- True once it is hidden (or there is none to hide).
local function Hide(id)
  local record = system.ClaimRecords[id]
  local handle = record and record.Instance and record.Instance.InteractingObjectHandle
  if not handle then
    return not record
  end
  if hidden[handle] then
    return true
  end
  local actor = handle:GetInteractingObjectActor()
  if actor and actor:IsValid() then
    local meshes = actor:K2_GetComponentsByClass(UE.UStaticMeshComponent.StaticClass())
    for k = 1, meshes:Num() do
      local m = meshes:Get(k)
      m:SetHiddenInGame(true, false)
      m:SetCollisionEnabled(UE.ECollisionEnabled.NoCollision)
    end
    if aboard[id] then -- it rides along
      local snap = UE.EAttachmentRule.SnapToTarget
      actor:K2_GetRootComponent():SetMobility(UE.EComponentMobility.Movable) -- (the game's bench is static)
      local on = actor:K2_AttachToComponent(body, "None", snap, snap, UE.EAttachmentRule.KeepWorld, false)
      Log("chair %d rides along: %s", id, tostring(on))
      actor:K2_SetActorRelativeLocation(aboard[id], false, UE.FHitResult(), true)
    end
    hidden[handle] = true
    return true
  end
end

-- Does the game itself offer seat i right now? (Some of its own seats only at times.)
local function Offered(i)
  local record = official[i] and system.ClaimRecords[official[i]]
  return record and record.InstanceState == UE.ESPLEInstancesState.Active
end

local function Add(id)
  if active[id] or aboard[id] then -- (not dropped meanwhile)
    fresh[id] = true
    system.ClaimRecords[id] = {ID = id, ClaimData = aboard[id] and TramClaim(id) or Claim(active[id]), InstanceState = UE.ESPLEInstancesState.Active, bDistanceCulled = false, Instance = nil}
    system.PendingList[id] = true
  end
end

local function Look(here, riding)
  local added, dropped = 0, 0
  if not riding and not next(aboard) then -- (from a horse or a tram none can be reached)
    local cx, cy = math.floor(here.X / CELL), math.floor(here.Y / CELL)
    for gx = cx - 1, cx + 1 do
      for gy = cy - 1, cy + 1 do
        for _, i in ipairs(grid[gx * 100000 + gy] or {}) do
          local id = FIRST_ID + i
          if not active[id] and (seats[i + 1] - here.X) ^ 2 + (seats[i + 2] - here.Y) ^ 2 < ADD * ADD and not Offered(i) then
            active[id] = i
            coming[#coming + 1] = id
            added = added + 1
          end
        end
      end
    end
  end
  for id, i in pairs(active) do
    fresh[id] = true -- the game may have culled and remade its prop meanwhile: look again
    if (seats[i + 1] - here.X) ^ 2 + (seats[i + 2] - here.Y) ^ 2 > DROP * DROP or Offered(i) then
      active[id], fresh[id] = nil, nil
      Drop(id)
      dropped = dropped + 1
    end
  end
  for id in pairs(aboard) do
    fresh[id] = true
    local record = system.ClaimRecords[id]
    if record then
      Place(id, record.ClaimData) -- (the game removes claims far from you)
    end
  end
  if added + dropped > 0 then
    Log("at (%.0f %.0f): %d seats added, %d removed", here.X, here.Y, added, dropped)
  end
end

-- In a tram: its chairs (their places on its body) can be sat on until you get out.
function S.Aboard(hull, places)
  if not (grid and Config.Flag("Seats")) then
    return
  end
  body = hull
  for _, place in ipairs(places) do
    lastID = lastID + 1
    aboard[lastID] = place
    coming[#coming + 1] = lastID
  end
end

function S.Ashore()
  if rider then
    StandUp()
  end
  for id in pairs(aboard) do
    aboard[id], fresh[id] = nil, nil
    Drop(id)
  end
end

function S.Tick(dt, riding)
  if (pause > 0 and pause - (dt or 0) > 0) or not Config.Flag("Seats") then
    pause = pause - (dt or 0)
    return
  end
  pause = 0
  local ok, err = pcall(function()
    nextLook = nextLook - (dt or 0)
    if nextLook <= 0 then
      nextLook = LOOK
      if not Setup() then
        return
      end
      local pawn = UE.UGameplayStatics.GetPlayerPawn(_SP.GetWorld(), 0)
      local here = pawn and pawn:K2_GetActorLocation()
      if here then
        Look(here, riding)
      end
    end
    if coming[1] then
      Add(table.remove(coming))
    end
    if system and next(fresh) then
      for id in pairs(fresh) do
        if Hide(id) then
          fresh[id] = nil
        end
      end
    end
  end)
  if not ok then
    pause = 2 -- something unexpected (a map loading...): wait a moment, then carry on
    Log("paused for 2 s: %s", tostring(err))
  end
end

return S
