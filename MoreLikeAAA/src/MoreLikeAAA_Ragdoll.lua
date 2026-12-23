-- MoreLikeAAA NPC knockdown: ride into a town NPC at speed, on a horse or in Morgane's wheelchair
-- (called "the horse" below too), and they are thrown and fall (ragdoll);
-- they get back up once you are out of sight (RagdollRecoverDistance away) or, as a backup, after
-- 2 minutes. No limit on how many lie there.
-- Settings: Ragdolls, RagdollWho, RagdollMinSpeed, RagdollForce, RagdollRecoverDistance.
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
local KICK = 800          -- cm: the same for bodies on the ground, which move more
-- What hits: radius = cm, horizontal, around its body: half its width + an NPC; nose = cm its body
-- reaches ahead of its middle (a horse's chest and head, a wheelchair's footrest)...
local HITS = {horse = {radius = 140, nose = 150}, wheelchair = {radius = 90, nose = 60}}
local HIT_BACK = 30       -- cm: ...and this far behind it: someone already behind you is not hit
local HIT_HEIGHT = 250    -- cm
local MIN_DOWN = 3        -- s down at least
local MAX_DOWN_TIME = 120 -- s down at most, counted from the last time the body was moved
local MOVED = 50          -- cm a body moves between two looks to count as pushed around
local KICK_AGAIN = 0.8    -- s before a body on the ground can be kicked along again
local KICK_STRENGTH = 0.6 -- of a first hit
local FAST_MEMORY = 0.3   -- s the horse's top speed counts for
R.GENERIC = "^SK_D_"      -- the shared townsfolk models

local clock, nextScan = 0, 0
local hit = HITS.horse                   -- what you ride now
local px, py                             -- the horse last frame
local fastX, fastY, fast2, fastAt = 0, 0, 0, 0 -- its top speed of the last moment
local near = {}                          -- NPCs around that can fall: {actor, rig, x, y}
local down, downCount = {}, 0            -- actor -> what to undo when they get up
local who                                -- RagdollWho as a set
local looked = 0                         -- actors gone through at the last look (for the log)
local known = setmetatable({}, {__mode = "k"}) -- actor -> false (never falls), its class, or its rig
local kinds = setmetatable({}, {__mode = "k"}) -- class -> its name if in RagdollWho, else false
local learned = {}                       -- physics assets seen: by skeleton, and "any"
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
    generic = generic or name:find(R.GENERIC) ~= nil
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

-- Throws a simulating body the way the horse hit it. Every body part gets its own speed, as if
-- the whole body were flying and turning at once:
--  * flying on with the horse and out to the side it stood on;
--  * faster and higher the faster the horse (a trot topples them, a gallop launches them);
--  * tumbling head first or feet first (hit in the chest, or legs swept away), twisting around
--    when clipped on one side, rolling a little;
--  * with some chance in all of it, so no two falls look alike.
-- `at` is where the body is, `here` the horse, vx/vy its speed; strength 1 = a full hit.
function R.Throw(m, at, here, vx, vy, strength)
  local speed = math.sqrt(vx * vx + vy * vy)
  local fx, fy = vx / speed, vy / speed
  -- Where the body is across the horse's path: -1 (left edge) .. 1 (right edge).
  local side = math.max(-1, math.min(1, ((at.Y - here.Y) * fx - (at.X - here.X) * fy) / hit.radius))
  -- u: where it flies (level); s: to the right of that.
  local out = side * Rand(0.4, 1)
  local ux, uy = fx - fy * out, fy + fx * out
  local length = math.sqrt(ux * ux + uy * uy)
  ux, uy = ux / length, uy / length
  local sx, sy = -uy, ux
  local push = speed * Config.Number("RagdollForce") * strength * Rand(0.75, 1.1)
  local lift = math.min(push * Rand(0.15, 0.45), 450)
  -- Turning, in radians per second: grows with the push.
  local turn = push / 100
  local tumble = turn * Rand(0.25, 0.6) * (math.random() < 0.5 and 1 or -1) -- + head first, - feet first
  local twist = turn * (-side * Rand(0.3, 0.8) + Rand(-0.15, 0.15))
  local roll = turn * Rand(-0.3, 0.3)
  m:SetAllPhysicsLinearVelocity(UE.FVector(ux * push, uy * push, lift), false) -- all of it flies...
  -- ...and turns around its middle (the bones' average): each bone gets its own speed. (Should
  -- the engine refuse, it still flies as a whole.)
  local turning, why = pcall(function()
    local bones, cx, cy, cz = {}, 0, 0, 0
    for i = 0, m:GetNumBones() - 1 do
      local bone = m:GetBoneName(i)
      local p = m:GetSocketLocation(bone)
      bones[#bones + 1] = {bone, p.X, p.Y, p.Z}
      cx, cy, cz = cx + p.X, cy + p.Y, cz + p.Z
    end
    cx, cy, cz = cx / #bones, cy / #bones, cz / #bones
    for _, b in ipairs(bones) do
      local rx, ry, rz = b[2] - cx, b[3] - cy, b[4] - cz
      local along, across = rx * ux + ry * uy, rx * sx + ry * sy
      local forward = push + tumble * rz + twist * across
      local sideways = -twist * along - roll * rz
      m:SetPhysicsLinearVelocity(UE.FVector(ux * forward + sx * sideways, uy * forward + sy * sideways,
        lift - tumble * along + roll * across), false, b[1])
    end
    local degrees = 180 / math.pi
    m:SetAllPhysicsAngularVelocityInDegrees(UE.FVector((roll * ux + tumble * sx) * degrees, (roll * uy + tumble * sy) * degrees,
      -twist * degrees), false)
  end)
  -- For the log: how it was thrown.
  return Config.LOGGING and string.format("thrown %s, %s%s", math.abs(side) < 0.25 and "straight on" or (side > 0 and "to the right" or "to the left"),
    tumble > 0 and "head first" or "feet first", turning and "" or " (not turning: " .. tostring(why) .. ")")
end

local function Knock(actor, rig, pa, at, here, vx, vy)
  local Channel, Response = UE.ECollisionChannel, UE.ECollisionResponse
  local m = rig.mesh
  local rec = {
    mesh = m, t = clock, kicked = clock, x = at.X, y = at.Y, responses = {},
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
  local how = R.Throw(m, at, here, vx, vy, 1)
  Log("knocked down %s (%s, physics %s) at %.0f km/h: %s", actor, rig.kind, rig.own and "own" or pa,
    math.sqrt(vx * vx + vy * vy) * 0.036, how)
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

-- Is a body within reach of the horse: hit.radius around its body, the line from just behind its
-- middle to its nose, pointing where it runs? So people fall as the nose reaches them, not once
-- the horse is halfway through them, and nobody at its side slips through between two frames.
local function InReach(at, here, vx, vy)
  local dx, dy, speed = at.X - here.X, at.Y - here.Y, math.sqrt(vx * vx + vy * vy)
  local along, across = (dx * vx + dy * vy) / speed, (dx * vy - dy * vx) / speed
  local beyond = math.max(along - hit.nose, 0) -- ahead of the nose
  return along > -HIT_BACK and across * across + beyond * beyond < hit.radius * hit.radius and math.abs(at.Z - here.Z) < HIT_HEIGHT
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
          rec.t = clock -- pushed or kicked around: nobody gets up while being played with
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
  -- Riding over someone who is down already kicks them along.
  for _, rec in pairs(down) do
    local dx, dy = rec.x - x, rec.y - y
    if dx * dx + dy * dy < KICK * KICK and clock - rec.kicked >= KICK_AGAIN and Valid(rec.mesh) then
      local at = Try(Call, rec.mesh, "K2_GetComponentLocation")
      if at and InReach(at, here, fastX, fastY) then
        rec.kicked = clock
        pcall(R.Throw, rec.mesh, at, here, fastX, fastY, KICK_STRENGTH)
      end
    end
  end
end

-- An NPC the mod uses elsewhere: false = never falls, nil = like anyone again.
function R.Spare(actor, state)
  known[actor] = state
end

-- riding: "horse", "wheelchair" or nil.
function R.Tick(dt, riding)
  clock = clock + (dt or 0)
  hit = HITS[riding] or hit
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
