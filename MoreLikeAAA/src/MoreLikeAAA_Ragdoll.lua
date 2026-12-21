-- MoreLikeAAA NPC knockdown: ride into a town NPC at speed and they are thrown and fall (ragdoll);
-- they get back up once you are out of sight (RagdollRecoverDistance away) or, as a backup, after
-- 2 minutes. No limit on how many lie there.
-- Settings: Ragdolls, RagdollWho, RagdollMinSpeed, RagdollRecoverDistance.
-- Debug log (off unless LOGGING is set in MoreLikeAAA_Config): Ragdoll.txt.
--
-- Who can fall (seen in game, Dec 2026; all handled by this client, not the server):
--  * SceneNPCActor: townspeople placed in the scene (standing around, chatting). No collision; a
--    "LeaderMesh" drives the pose without a physics asset, follower meshes (body, head) copy it.
--    The body mesh usually has a physics asset, which is lent to the leader mesh; if not, one
--    seen on another townsperson is (physics assets match bodies to bones by name).
--  * PatrolNPC: characters walking fixed routes (maids, enforcers): a collision capsule plus a
--    body mesh with its own physics asset.
-- Who can't: the walking crowd. Those pedestrians are vertex-animated meshes (the game's "VAT"
-- crowd) without a skeleton, so there is nothing to ragdoll. Named characters (placed NPCs with
-- their own model instead of the shared SK_D_ townsfolk ones, e.g. MyBarley) are left standing.
--
-- A knockdown detaches the posing mesh from its actor (so a route can't drag it along), lets the
-- horse through the actor's capsule and simulates the mesh; getting up undoes every change.
-- Ticked every frame by the control-hint widget, which knows whether you ride. Cost: nothing on
-- foot; riding, a look at the actors around every SCAN seconds and plain arithmetic per frame.
-- With logs on, the log says now and then what that came to.
local Config = require("MoreLikeAAA_Config")

local R = {}
local LOG = "Ragdoll.txt"
local SCAN = 0.5          -- s between looks at who is around
local NEAR = 2500         -- cm: NPCs this close are watched
local CLOSE = 600         -- cm: watched NPCs this close (at the last look) are checked exactly
local HIT_RADIUS = 140    -- cm, horizontal, around the horse's body: half its width + an NPC
local HIT_NOSE = 150      -- cm: its body reaches this far ahead of its middle (chest and head)...
local HIT_BACK = 30       -- cm: ...and this far behind it: someone already behind you is not hit
local HIT_HEIGHT = 250    -- cm
local MIN_DOWN = 3        -- s down at least
local MAX_DOWN_TIME = 120 -- s down at most, counted from the last time the body was moved
local MOVED = 50          -- cm a body moves between two looks to count as pushed around
local HORSE_MASS = 500    -- kg
local CHEST_LOW, CHEST_MID, CHEST_TOP = 60, 120, 170 -- cm above the ground: the horse's chest (its legs below hit by collision)
local FAST_MEMORY = 0.3   -- s the horse's top speed counts for
local GENERIC = "^SK_D_"  -- the shared townsfolk models

local clock, nextScan = 0, 0
local px, py                             -- the horse last frame
local fastX, fastY, fast2, fastAt = 0, 0, 0, 0 -- its top speed of the last moment
local near = {}                          -- NPCs around that can fall: {actor, rig, x, y}
local down, downCount = {}, 0            -- actor -> what to undo when they get up
local who                                -- RagdollWho as a set
local looked = 0                         -- actors gone through at the last look (for the log)
local known = setmetatable({}, {__mode = "k"}) -- actor -> false (never falls), its class, or its rig
local kinds = setmetatable({}, {__mode = "k"}) -- class -> its name if in RagdollWho, else false
local learned = {}                       -- physics assets seen: by skeleton, and "any"
local bones = {}                         -- skeleton -> its bone names
local said = {}                          -- things logged once
local pause = 0                          -- after an error: nothing happens until then
local Clock = os.clock or function() return 0 end
local frames, spent, worst, report = 0, 0, 0, 1000 -- own cost: frames ticked, s in all and at worst; frames until it is logged

local function Get(o, key) return o[key] end
local function Call(o, method, ...) return o[method](o, ...) end

local function Try(f, ...)
  local ok, value = pcall(f, ...)
  if ok then
    return value
  end
end

local function Name(o)
  return o and Try(Call, o, "GetName") or "?"
end

local function Valid(o)
  return o ~= nil and Try(Call, o, "IsValid") == true
end

-- Log lines: string.format, with engine objects given by name. Nothing is put together, looked
-- up or written unless logs are on.
local function Text(format, ...)
  local args = table.pack(...)
  for i = 1, args.n do
    local kind = type(args[i])
    if kind == "userdata" or kind == "table" then
      args[i] = Name(args[i])
    end
  end
  return string.format(format, table.unpack(args, 1, args.n))
end

local function Log(format, ...)
  if Config.LOGGING then
    Config.Log(LOG, string.format("[%7.1f s] ", clock) .. Text(format, ...))
  end
end

local function LogOnce(format, ...)
  if Config.LOGGING then
    local text = Text(format, ...)
    if not said[text] then
      said[text] = true
      Log("%s", text)
    end
  end
end

local function Rand(a, b)
  return a + (b - a) * math.random()
end

-- What to ragdoll: the mesh that drives the NPC's pose, and the physics asset to give it (its
-- own, else the one of the NPC's body mesh; none is fine, one seen elsewhere is lent later).
-- false for a named character, nil while the models are still loading.
local function Rig(actor, class)
  local comps = actor:K2_GetComponentsByClass(UE.USkeletalMeshComponent.StaticClass())
  local leader = Try(Get, actor, "Mesh") -- a character's body
  local generic, parts = class ~= "SceneNPCActor", {}
  for i = 1, comps:Num() do
    local m = comps:Get(i)
    local asset = m:GetSkeletalMeshAsset()
    local name = asset and asset:GetName() or ""
    generic = generic or name:find(GENERIC) ~= nil
    if not leader and m:GetName() == "LeaderMesh" then
      leader = m
    end
    parts[i] = {mesh = m, name = name, pa = Try(Get, m, "PhysicsAssetOverride") or asset and Try(Call, asset, "GetPhysicsAsset")}
  end
  local skeleton
  for _, p in ipairs(parts) do
    if p.mesh == leader then skeleton = p.name end
  end
  if not skeleton or skeleton == "" then
    return nil
  elseif not generic then
    return false
  end
  -- The leader's own asset, else the best of the others: same bone count, then a "Body" mesh.
  local bones, pa, own, score = leader:GetNumBones(), nil, false, -1
  for _, p in ipairs(parts) do
    if p.pa and p.mesh == leader then
      pa, own, score = p.pa, true, math.huge
    elseif p.pa then
      local s = (p.mesh:GetNumBones() == bones and 2 or 0) + (p.name:find("Body") and 1 or 0)
      if s > score then pa, score = p.pa, s end
    end
  end
  if pa then
    learned[skeleton] = learned[skeleton] or pa
    learned.any = learned.any or pa
  end
  return {mesh = leader, class = class, skeleton = skeleton, kind = class .. " " .. skeleton, pa = pa, own = own}
end

-- One actor of the world: remembers what it is, and watches it if it is an NPC nearby that can fall.
local function Look(actor, here)
  local rig = known[actor]
  if rig == nil then
    local class = actor:GetClass()
    rig = kinds[class]
    if rig == nil then
      local name = class:GetName()
      rig = who[name] and name or false
      kinds[class] = rig
    end
    known[actor] = rig
  end
  if not rig then
    return
  end
  local at = actor:K2_GetActorLocation()
  local dx, dy = at.X - here.X, at.Y - here.Y
  if dx * dx + dy * dy > NEAR * NEAR or Try(Get, actor, "bHidden") then
    return
  end
  if type(rig) == "string" then
    rig = Rig(actor, rig)
    if rig == nil then
      return
    end
    known[actor] = rig
    if not rig then
      return
    end
  end
  if not Valid(rig.mesh) then
    known[actor] = rig.class -- its meshes were replaced: look again next time
    return
  end
  at = rig.mesh:K2_GetComponentLocation() -- the body: the actor itself can be elsewhere
  near[#near + 1] = {actor = actor, rig = rig, x = at.X, y = at.Y}
end

local function Scan(here, pawn)
  near, looked = {}, 0
  if not who then
    who = {}
    for _, name in ipairs(Config.List("RagdollWho")) do
      who[name] = true
    end
  end
  -- Every pawn (people walking routes) and every placed actor (townspeople).
  local world = _SP.GetWorld()
  for _, base in ipairs({UE.APawn, UE.APlotActorBase}) do
    local found = UE.TArray(UE.AActor)
    UE.UGameplayStatics.GetAllActorsOfClass(world, base.StaticClass(), found)
    local count = found:Num()
    looked = looked + count
    for i = 1, count do
      local actor = found:Get(i)
      if known[actor] ~= false and actor ~= pawn and not down[actor] then
        local ok, err = pcall(Look, actor, here)
        if not ok then
          known[actor] = false -- can't be read: left alone
          LogOnce("can't read an NPC: %s", err)
        end
      end
    end
  end
end

-- The horse's chest striking a body, as a rigid contact. Every body part it reaches (CHEST_LOW to
-- CHEST_TOP above the feet) is pushed out along the chest's surface where it touches (the hit zone
-- of InReach, rounded top to bottom) by the closing speed there: bouncing off by restitution e,
-- weighed by horse against body mass, and dragged along the surface by friction mu. Everything
-- after that is the engine's simulation. Returns how many parts were struck.
local function Impact(m, rig, actor, here, vx, vy)
  local speed = math.sqrt(vx * vx + vy * vy)
  local fx, fy = vx / speed, vy / speed
  local mass = Try(Call, m, "GetMass") or 0
  local share = HORSE_MASS / (HORSE_MASS + (mass > 0 and mass or 70))
  local e, mu = Rand(0.1, 0.4), Rand(0.3, 0.7) -- soft body, clothes, angle: no two hits alike
  local walk = Try(Call, actor, "GetVelocity") -- an NPC walking on keeps their motion
  local wx, wy = walk and walk.X or 0, walk and walk.Y or 0
  if wx ~= 0 or wy ~= 0 then
    m:SetAllPhysicsLinearVelocity(UE.FVector(wx, wy, 0), false)
  end
  Try(Call, m, "SetAllUseCCD", true) -- fast bodies don't pass through walls
  local names = bones[rig.skeleton]
  if not names then
    names = {}
    for i = 1, m:GetNumBones() do
      names[i] = m:GetBoneName(i - 1)
    end
    bones[rig.skeleton] = names
  end
  local at, ground = {}, math.huge
  for i, bone in ipairs(names) do
    at[i] = m:GetSocketLocation(bone)
    ground = math.min(ground, at[i].Z)
  end
  local rx, ry, struck = vx - wx, vy - wy, 0 -- the horse's speed against the body's
  for i, bone in ipairs(names) do
    local p = at[i]
    local h = p.Z - ground
    if h >= CHEST_LOW and h <= CHEST_TOP then
      local dx, dy = p.X - here.X, p.Y - here.Y
      local a = math.max(-HIT_BACK, math.min(dx * fx + dy * fy, HIT_NOSE)) -- nearest point of the horse's line
      local nx, ny = dx - a * fx, dy - a * fy
      local out = math.sqrt(nx * nx + ny * ny)
      if out < 1 then
        nx, ny, out = fx, fy, 1
      end
      local k = (h - CHEST_MID) / (CHEST_TOP - CHEST_LOW) -- the chest's slope: up above its middle, down below
      local l = out * math.sqrt(1 + k * k)
      local nz = k * out / l
      nx, ny = nx / l, ny / l
      local closing = rx * nx + ry * ny
      if closing > 0 then
        local push = (1 + e) * share * closing
        local tx, ty, tz = rx - closing * nx, ry - closing * ny, -closing * nz -- the surface sliding past
        local slide = math.sqrt(tx * tx + ty * ty + tz * tz)
        local drag = slide > 0 and math.min(share * slide, mu * push) / slide or 0
        m:AddImpulse(UE.FVector(push * nx + drag * tx, push * ny + drag * ty, push * nz + drag * tz), bone, true)
        struck = struck + 1
      end
    end
  end
  return struck
end

local function Knock(actor, rig, pa, at, here, vx, vy)
  local Channel, Response = UE.ECollisionChannel, UE.ECollisionResponse
  local m = rig.mesh
  local rec = {
    mesh = m, t = clock, x = at.X, y = at.Y, responses = {},
    rel = m:GetRelativeTransform(),
    parent = Try(Call, m, "GetAttachParent"),
    socket = Try(Call, m, "GetAttachSocketName") or "",
    profile = Try(Call, m, "GetCollisionProfileName"),
    collision = m:GetCollisionEnabled(),
  }
  -- A character's capsule stays where they stood (it keeps standing on the ground) but lets
  -- everyone and every body through while the body lies elsewhere: no invisible pillar left.
  local root = Try(Call, actor, "K2_GetRootComponent")
  if root and root ~= m and Try(Call, root, "GetCollisionEnabled") then
    rec.capsule = root
    for _, channel in ipairs({Channel.ECC_Pawn, Channel.ECC_Vehicle, Channel.ECC_PhysicsBody}) do
      rec.responses[channel] = Try(Call, root, "GetCollisionResponseToChannel", channel)
    end
  end
  down[actor] = rec
  downCount = downCount + 1
  for channel in pairs(rec.responses) do
    root:SetCollisionResponseToChannel(channel, Response.ECR_Ignore)
  end
  if rec.parent then
    local keep = UE.EDetachmentRule.KeepWorld
    m:K2_DetachFromComponent(keep, keep, keep, true) -- a route can't drag the body along
  end
  if not rig.own then
    m:SetPhysicsAsset(pa, true)
  end
  m:SetCollisionObjectType(Channel.ECC_PhysicsBody)
  m:SetCollisionResponseToAllChannels(Response.ECR_Block) -- a body like any other: everyone and everything collides with it
  m:SetCollisionEnabled(UE.ECollisionEnabled.QueryAndPhysics)
  m:SetAllBodiesSimulatePhysics(true)
  m:SetSimulatePhysics(true)
  if Try(Call, m, "IsSimulatingPhysics") == false then
    error("physics asset " .. Name(pa) .. " makes no ragdoll for " .. rig.skeleton)
  end
  m:WakeAllRigidBodies()
  local struck = Impact(m, rig, actor, here, vx, vy)
  Log("knocked down %s (%s, physics %s) at %.0f km/h: %d body parts struck", actor, rig.kind, rig.own and "own" or pa,
    math.sqrt(vx * vx + vy * vy) * 0.036, struck)
end

-- Undoes a knockdown. Each step on its own: one failing engine call must not leave the rest undone.
local function GetUp(actor, rec, why)
  down[actor] = nil
  downCount = downCount - 1
  local m, failed = rec.mesh, nil
  local function Step(o, method, ...)
    local ok, err = pcall(Call, o, method, ...)
    failed = failed or not ok and method .. ": " .. tostring(err)
  end
  if Valid(m) then
    Step(m, "SetSimulatePhysics", false)
    Step(m, "SetAllBodiesSimulatePhysics", false)
    if rec.profile then
      Step(m, "SetCollisionProfileName", rec.profile)
    end
    Step(m, "SetCollisionEnabled", rec.collision)
    if Valid(rec.parent) then
      local keep = UE.EAttachmentRule.KeepRelative
      Step(m, "K2_AttachToComponent", rec.parent, rec.socket, keep, keep, keep, true)
    end
    Step(m, "K2_SetRelativeTransform", rec.rel, false, UE.FHitResult(), true)
  end
  for channel, response in pairs(rec.responses) do
    Step(rec.capsule, "SetCollisionResponseToChannel", channel, response)
  end
  Log("got up: %s (%s)%s", actor, why, failed and "; failed: " .. failed or "")
end

-- Is a body within reach of the horse: HIT_RADIUS around its body, the line from just behind its
-- middle to its nose, pointing where it runs? So people fall as the nose reaches them, not once
-- the horse is halfway through them, and nobody at its side slips through between two frames.
local function InReach(at, here, vx, vy)
  local dx, dy, speed = at.X - here.X, at.Y - here.Y, math.sqrt(vx * vx + vy * vy)
  local along, across = (dx * vx + dy * vy) / speed, (dx * vy - dy * vx) / speed
  local beyond = math.max(along - HIT_NOSE, 0) -- ahead of the nose
  return along > -HIT_BACK and across * across + beyond * beyond < HIT_RADIUS * HIT_RADIUS and math.abs(at.Z - here.Z) < HIT_HEIGHT
end

-- The horse is close to a standing NPC: knock them down if it really reaches them.
local function Hit(actor, rig, here, vx, vy)
  local m = rig.mesh
  local at = Valid(actor) and Valid(m) and Try(Call, m, "K2_GetComponentLocation")
  if not at or not InReach(at, here, vx, vy) then
    return
  end
  local pa = rig.pa
  if not Valid(pa) then pa = learned[rig.skeleton] end
  if not Valid(pa) then pa = learned.any end
  if not Valid(pa) then
    LogOnce("can't knock down %s: no physics asset seen for it or anyone else yet", rig.kind)
    return
  end
  local ok, err = pcall(Knock, actor, rig, pa, at, here, vx, vy)
  if not ok then
    -- Undo it and leave that one NPC alone (sitting, mid-animation...); everyone else still falls.
    known[actor] = false
    Log("knockdown failed for %s (%s): %s; leaving them alone", actor, rig.kind, err)
    if down[actor] then
      GetUp(actor, down[actor], "undone")
    end
  end
end

local function Step(dt, riding)
  local pawn = UE.UGameplayStatics.GetPlayerPawn(_SP.GetWorld(), 0)
  local here = pawn and pawn:K2_GetActorLocation()
  if not here then
    px = nil
    return
  end
  if clock >= nextScan then
    nextScan = clock + SCAN
    -- Who gets up: out of sight, after a while, or when the NPC is gone.
    local far = Config.Number("RagdollRecoverDistance") * 100
    for actor, rec in pairs(down) do
      local at = Valid(actor) and Valid(rec.mesh) and Try(Call, rec.mesh, "K2_GetComponentLocation")
      if at then
        local mx, my = at.X - rec.x, at.Y - rec.y
        if mx * mx + my * my > MOVED * MOVED then
          rec.t = clock -- pushed around: nobody gets up while being played with
        end
        rec.x, rec.y = at.X, at.Y
      end
      local age, dx, dy = clock - rec.t, rec.x - here.X, rec.y - here.Y
      if not at or age > MAX_DOWN_TIME or age >= MIN_DOWN and dx * dx + dy * dy > far * far then
        GetUp(actor, rec, not at and "gone" or age > MAX_DOWN_TIME and "time limit" or "out of sight")
      end
    end
    if riding then
      Scan(here, pawn)
    end
  end
  if not riding then
    return
  end
  -- The horse's speed, from how far it moved. Teleports and map loads are not riding speed.
  local x, y, vx, vy = here.X, here.Y, 0, 0
  if px and dt > 0 then
    vx, vy = (x - px) / dt, (y - py) / dt
    if vx * vx + vy * vy > 6000 * 6000 then
      vx, vy = 0, 0
    end
  end
  px, py = x, y
  -- The top speed of the last moment counts: bumping into a character's capsule slows the horse
  -- before it reaches them.
  local v2 = vx * vx + vy * vy
  if v2 >= fast2 or clock - fastAt > FAST_MEMORY then
    fastX, fastY, fast2, fastAt = vx, vy, v2, clock
  end
  local min = Config.Number("RagdollMinSpeed")
  if fast2 < min * min or fast2 < 1 then
    return
  end
  for _, e in ipairs(near) do
    local dx, dy = e.x - x, e.y - y
    if dx * dx + dy * dy < CLOSE * CLOSE and not down[e.actor] and known[e.actor] then
      Hit(e.actor, e.rig, here, fastX, fastY)
      if down[e.actor] then
        break -- one a frame: making a ragdoll takes a moment, a group falling at once would stall the frame
      end
    end
  end
end

function R.Tick(dt, riding)
  clock = clock + (dt or 0)
  if clock < pause or not Config.Flag("Ragdolls") then
    return
  end
  if not riding then
    if px then
      px, near = nil, {} -- dismounted: forget the horse's speed and who was around
    end
    if downCount == 0 then
      return -- on foot with nobody down: nothing to do
    end
  end
  local started = Config.LOGGING and Clock()
  local ok, err = pcall(Step, dt, riding)
  if started then -- for the log: what this costs
    local took = Clock() - started
    frames, spent, worst = frames + 1, spent + took, math.max(worst, took)
    if frames >= report then -- ever more rarely, so it never crowds the log
      Log("cost of the last %d frames: %.3f ms a frame, %.0f ms at worst; %d actors looked through at a time, %d NPCs watched",
        frames, spent / frames * 1000, worst * 1000, looked, #near)
      frames, spent, worst, report = 0, 0, 0, report * 2
    end
  end
  if not ok then
    -- Something unexpected (a map loading...): wait a moment, then carry on. Bodies stay down
    -- until then and get up as usual.
    pause = clock + 2
    Log("paused for 2 s: %s", err)
  end
end

return R
