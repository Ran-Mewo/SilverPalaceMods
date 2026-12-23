-- MoreLikeAAA fallen party members: someone who dies in a fight drops as a ragdoll and stays lying
-- on the field when the next one takes over, until they are back or you are far away.
-- Settings: RagdollParty (RagdollForce, RagdollRecoverDistance). Debug log (off unless LOGGING is
-- set in MoreLikeAAA_Config): Fallen.txt.
--
-- The body is a copy: the game hides the real character as it switches to the next and needs it
-- intact to revive it, so that one is only made invisible while its copy falls. The copy plays the
-- same death animation from the same moment for two frames, to be in the same pose, and then goes
-- limp. Once the next one takes over it can be pushed around like any body on the ground; attacks and
-- the camera pass through it.
-- Heroes' own physics assets are six loose parts for cloth and hair; the copy gets the one of the
-- game's basic bodies (same bones) that is closest in size.
local Config = require("MoreLikeAAA_Config")
local Ragdoll = require("MoreLikeAAA_Ragdoll")
local F = {}

local LOG = "Fallen.txt"
local WAIT = 1.5       -- s after a death in which its animation must have started
local POSE = 2         -- frames the copy plays along before it goes limp
local PUSH = 250       -- cm/s: how fast they are thrown back, if they weren't faster anyway
local MIN_DOWN = 3     -- s a body lies there at least
local LOOK = 0.5       -- s between looks at which bodies go
-- The basic bodies: thigh length and distance between the shoulders, cm.
local BODIES = {
  Child = {27, 13}, Girl = {37, 17}, Boy = {41, 25}, MaidenL = {44, 18}, Maiden = {45, 18}, Man = {48, 37}, Lady = {48, 23},
}
local PHYSICS = "/Game/ArtRes/ExperimentBody/CharRes/Hero/%s/Default/Role/Meshes/Combat/SK_%sDefault_C_Body01_PhysicsAsset.SK_%sDefault_C_Body01_PhysicsAsset"

local clock, nextLook, pause = 0, 0, 0
local roles            -- the game's role manager
local alive = false    -- was the character you play alive last frame?
local dying            -- {pawn, id, t}: just died, no copy yet
local bodies = {}      -- {id, pawn, t, actors, mesh, hidden, pose}

local function Log(format, ...)
  if Config.LOGGING then
    Config.Log(LOG, string.format("[%7.1f s] " .. format, clock, ...))
  end
end

local function Valid(o)
  return o ~= nil and o:IsValid()
end

local function Distance(a, b)
  return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2)
end

-- The physics asset of the basic body closest in size to this one.
local function Physics(mesh)
  local thigh = Distance(mesh:GetSocketLocation("thigh_l"), mesh:GetSocketLocation("calf_l"))
  local shoulders = Distance(mesh:GetSocketLocation("upperarm_l"), mesh:GetSocketLocation("upperarm_r"))
  local best, least
  for name, size in pairs(BODIES) do
    local off = (size[1] - thigh) ^ 2 + (size[2] - shoulders) ^ 2
    if not least or off < least then best, least = name, off end
  end
  Log("thigh %.0f, shoulders %.0f cm: body %s", thigh, shoulders, best)
  return UE.LoadObject(PHYSICS:format(best, best, best))
end

local function Remove(body, why)
  Log("%d removed: %s", body.id, why)
  for _, mesh in ipairs(body.hidden) do
    if Valid(mesh) then mesh:SetHiddenInGame(false, false) end
  end
  for _, actor in ipairs(body.actors) do
    if Valid(actor) then actor:K2_DestroyActor() end
  end
end

-- Copies what is seen of a dying character, still hidden. False while the death animation hasn't started.
local function Copy(pawn, id)
  local main = pawn.Mesh
  local anim = main:GetAnimInstance()
  local montage = anim and anim:GetCurrentActiveMontage()
  if not (montage and montage:GetName():find("Death")) then
    return false
  end
  local body = {id = id, pawn = pawn, t = clock, actors = {}, hidden = {}, originals = {}, pose = POSE}
  bodies[#bodies + 1] = body
  local function Add(mesh)
    local actor = _SP.GetWorld():SpawnActor(UE.ASkeletalMeshActor.StaticClass(), mesh:K2_GetComponentToWorld(), UE.ESpawnActorCollisionHandlingMethod.AlwaysSpawn)
    actor:SetActorHiddenInGame(true)
    body.actors[#body.actors + 1] = actor
    body.originals[#body.originals + 1] = mesh
    local copy = actor.SkeletalMeshComponent
    copy:SetSkeletalMeshAsset(mesh:GetSkeletalMeshAsset())
    return copy
  end
  body.mesh = Add(main)
  body.mesh.VisibilityBasedAnimTickOption = UE.EVisibilityBasedAnimTickOption.AlwaysTickPoseAndRefreshBones
  body.mesh:PlayAnimation(montage, false)
  body.mesh:SetPosition(anim:Montage_GetPosition(montage), false)
  local meshes, keep = pawn:K2_GetComponentsByClass(UE.USkeletalMeshComponent.StaticClass()), UE.EAttachmentRule.KeepWorld
  for i = 1, meshes:Num() do
    local mesh = meshes:Get(i)
    if mesh ~= main and mesh:GetSkeletalMeshAsset() and mesh:IsVisible() then
      -- Face, hair and clothes have the body's bones and move with them; a weapon hangs on one.
      local part = mesh:GetBoneIndex("pelvis") >= 0
      local copy = Add(mesh)
      copy:K2_AttachToComponent(body.mesh, part and "None" or mesh:GetAttachSocketName(), keep, keep, keep, false)
      if part then
        copy:SetLeaderPoseComponent(body.mesh, true, false)
      end
      Log("  %s %s", mesh:GetSkeletalMeshAsset():GetName(), part and "moves with the body" or "hangs on " .. tostring(mesh:GetAttachSocketName()))
    end
  end
  Log("%d died: %s at %.2f s, %d parts", id, montage:GetName(), anim:Montage_GetPosition(montage), #body.actors)
  return true
end

-- The copy takes the character's place and goes limp.
local function Fall(body)
  local Channel, Response, m = UE.ECollisionChannel, UE.ECollisionResponse, body.mesh
  for _, actor in ipairs(body.actors) do
    actor:SetActorHiddenInGame(false)
  end
  for _, mesh in ipairs(body.originals) do
    mesh:SetHiddenInGame(true, false)
    body.hidden[#body.hidden + 1] = mesh
  end
  m:SetPhysicsAsset(Physics(m), true)
  m:SetCollisionObjectType(Channel.ECC_PhysicsBody)
  m:SetCollisionResponseToAllChannels(Response.ECR_Ignore)
  for _, channel in ipairs({Channel.ECC_WorldStatic, Channel.ECC_WorldDynamic, Channel.ECC_PhysicsBody}) do
    m:SetCollisionResponseToChannel(channel, Response.ECR_Block)
  end
  m:SetCollisionEnabled(UE.ECollisionEnabled.QueryAndPhysics)
  m:SetAllBodiesSimulatePhysics(true)
  m:SetSimulatePhysics(true)
  m:WakeAllRigidBodies()
  -- Thrown on the way they were going, or back.
  local v, at = body.pawn:GetVelocity(), m:K2_GetComponentLocation()
  if v.X * v.X + v.Y * v.Y < PUSH * PUSH then
    local forward = body.pawn:GetActorForwardVector()
    v = {X = -forward.X * PUSH, Y = -forward.Y * PUSH}
  end
  local how = Ragdoll.Throw(m, at, at, v.X, v.Y, 1)
  Log("%d fell, limp %s: %s", body.id, tostring(m:IsSimulatingPhysics()), tostring(how))
end

local function Step()
  if not Valid(roles) then
    roles = UE.USPGameSystemManager.Get(_SP.OwningGameInstance):GetGameSystem(UE.USPRoleManagerSystem.StaticClass())
  end
  if roles:Sq_IsCurrentCharacterHealthy() then
    alive = true
  elseif alive then
    alive, dying = false, {pawn = UE.UGameplayStatics.GetPlayerPawn(_SP.GetWorld(), 0), id = roles:Ca_GetCurrentCharacterID(), t = clock}
  end
  if dying and (not Valid(dying.pawn) or clock - dying.t > WAIT or Copy(dying.pawn, dying.id)) then
    if clock - dying.t > WAIT then
      Log("%d died, but no death animation was seen", dying.id)
    end
    dying = nil
  end
  if #bodies == 0 then
    return -- (while nobody has fallen, one question to the game a frame is all this costs)
  end
  local back = alive and roles:Ca_GetCurrentCharacterID() -- who plays now: back on their feet if they had fallen
  local look = clock >= nextLook
  if look then nextLook = clock + LOOK end
  local pawn = look and UE.UGameplayStatics.GetPlayerPawn(_SP.GetWorld(), 0)
  local here, far = pawn and pawn:K2_GetActorLocation(), Config.Number("RagdollRecoverDistance") * 100
  for i = #bodies, 1, -1 do
    local body = bodies[i]
    local why
    if not Valid(body.mesh) then
      why = "gone"
    elseif body.id == back then
      why = "back"
    elseif here and clock - body.t > MIN_DOWN and Distance(body.mesh:K2_GetComponentLocation(), here) > far then
      why = "out of sight"
    end
    if why then
      table.remove(bodies, i)
      Remove(body, why)
    elseif body.pose then
      body.pose = body.pose > 0 and body.pose - 1 or nil
      if not body.pose then Fall(body) end
    elseif back and not body.solid then -- (not before: the one who died still stands in it)
      body.solid = true
      for _, channel in ipairs({UE.ECollisionChannel.ECC_Pawn, UE.ECollisionChannel.ECC_Vehicle}) do
        body.mesh:SetCollisionResponseToChannel(channel, UE.ECollisionResponse.ECR_Block)
      end
    end
  end
end

function F.Tick(dt)
  clock = clock + (dt or 0)
  if clock < pause or not Config.Flag("RagdollParty") then
    return
  end
  local ok, err = pcall(Step)
  if not ok then
    -- Something unexpected: the character is shown again, and the game's own death goes on.
    pause, dying = clock + 2, nil
    Log("paused for 2 s: %s", tostring(err))
    for _, body in ipairs(bodies) do
      pcall(Remove, body, "error")
    end
    bodies = {}
  end
end

return F
