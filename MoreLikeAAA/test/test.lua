-- Offline test: runs the game's real (compiled) scripts through the MoreLikeAAA wrappers against
-- stand-ins for the engine.
--   luarun test.lua <dir holding the staged .luac files>
local dir = assert(arg[1], "usage: test.lua <script dir>")
package.path = dir .. "/?.luac"

-- Files. The settings file goes through the game's own file functions into its Saved folder
-- (Saved = its text). The mod itself opens files only for its debug logs. The test runs the mod
-- with them off (Logging = false; any file opened is a fault) and with them on: then a file must
-- be %TEMP%\MoreLikeAAA_<name>, written whole and small (Logs[name] = its text; Writes counts
-- them). Faults are listed and checked at the end: the mod swallows errors raised in here.
local Saved
local Logging, Logs, Writes, Faults = false, {}, 0, {}
local Shipped -- whether the build under test has its logs on (LOGGING in MoreLikeAAA_Config)
local Temp = (os.getenv("TEMP") or os.getenv("TMP")):gsub("\\", "/"):gsub("/+$", "")
local PathUtil = {DirectoryType = {Saved = 2}}
local function Files(config)
  Saved = config
  return {
    LoadFileToString = function(_, name) return Saved or "" end,
    SaveStringToFile = function(_, name, text, where)
      assert(name == "MoreLikeAAA.txt" and where == PathUtil.DirectoryType.Saved, "unexpected file in the game folder: " .. name)
      Saved = text
    end,
  }
end
io.open = function(path, mode)
  local prefix = Temp .. "/MoreLikeAAA_"
  local name = tostring(path):gsub("\\", "/")
  if not Logging or mode ~= "wb" or name:sub(1, #prefix) ~= prefix or name:find("/", #prefix + 1, true) then
    Faults[#Faults + 1] = "opened " .. tostring(path) .. (Logging and "" or " with logs off")
    return nil
  end
  name = name:sub(#prefix + 1)
  local text = ""
  return {
    write = function(_, ...) text = text .. table.concat({...}) end,
    close = function()
      if #text > 64 * 1024 then Faults[#Faults + 1] = name .. " is over 64 KB" end
      Logs[name], Writes = text, Writes + 1
    end,
  }
end
-- A debug log once the mod has written it out: it does that when nothing was logged for 60 frames.
local function Log(name)
  for _ = 1, 60 do require("MoreLikeAAA_Config").Flush() end
  return Logs[name]
end

-- A fresh game: the mod's modules and the wrapped game scripts load again, with the debug logs
-- off or on as the test wants them, whatever the build ships with.
local function Fresh(globals)
  for name in pairs(package.loaded) do
    if name:match("^MoreLikeAAA_") or name:match("^[cs]_") then
      package.loaded[name] = nil
    end
  end
  UE, _SP, Logs = globals.UE, globals._SP, {}
  local Config = require("MoreLikeAAA_Config")
  if Shipped == nil then Shipped = Config.LOGGING end
  Config.LOGGING = Logging
end

---------------------------------------------------------------------------------------------
-- 1. World markers: only objective markers are hidden.
---------------------------------------------------------------------------------------------
do
  local function LinkedList()
    local order, vals = {}, {}
    return setmetatable({}, {__index = {
      add = function(self, k, v) if vals[k] == nil then order[#order + 1] = k end vals[k] = v end,
      remove = function(self, k)
        if vals[k] == nil then return end
        vals[k] = nil
        for i, o in ipairs(order) do if o == k then table.remove(order, i) break end end
      end,
      pop = function(self)
        local k = table.remove(order, 1)
        if k == nil then return nil end
        local v = vals[k]; vals[k] = nil
        return k, v
      end,
      count = function() return #order end,
    }})
  end
  local Pool = {}
  function Pool:new() return setmetatable({}, {__index = {PopObject = function() return {} end, PushObject = function() end}}) end

  local Created = {}
  local Manager = {TrackControllerIDToTrackIDMap = {}}
  function Manager:RequestCreateNavigationTrack(Style, X, Y, Z, NavType)
    Created[#Created + 1] = NavType
    return {1000 + NavType}
  end
  function Manager:RequestDestroyNavigationTrack() end

  local Points = {}
  for NavType = 1, 32 do
    Points[NavType] = {NavType = NavType, NavUniqueID = "p" .. NavType, PointID = NavType,
      UIWorldLocation = {X = 1, Y = 2, Z = 3}}
  end
  local NavSys = {SubModuleConfig = {NavUIDefaultType = 1}}
  function NavSys:GetNavTypeConfigByNavType(NavType) return {UIType = NavType} end
  function NavSys:RefreshNavPointsCurrentWorld(_, Out)
    for i = 1, #Points do Out[i] = Points[i] end
    return true
  end

  -- The game's navigation UI system through the wrapper, with these settings: the NavTypes it
  -- made widgets for.
  local S
  local function Run(config)
    Created = {}
    Fresh{
      UE = {USPUIFunctionLibrary = {}, EWorldState = {EWS_Fight = 2}},
      _SP = {
        MakeClass = function() return {} end,
        CommonDefine = {LuaFilePath = {}},
        SPUtil = {ResetTable = function(t) for k in pairs(t) do t[k] = nil end end},
        DeclarationUtil = {LuaDoublyLinkedList = LinkedList},
        BaseType = {SimpleObjectPool = Pool},
        Logger = {LogError = function(...) error(string.format(...)) end},
        LoadManager = Files(config), PathUtil = PathUtil,
      },
    }
    local C = require("s_CSM_NT_NavigationUISystem")
    S = setmetatable({}, {__index = C})
    function S:GetSubModuleOtherSystem(name) assert(name == "NavigationTrackManager") return Manager end
    S.ParentSubModule = {GetViewModel = function() return nil end}
    S:OnConstruct()
    S.NavSys = NavSys
    for _ = 1, 64 do S:OnFastCoreTick(0.016) end -- the game creates at most one widget per frame
    table.sort(Created)
    return table.concat(Created, ",")
  end

  local Hidden = {[1] = true, [2] = true, [6] = true, [9] = true, [22] = true, [28] = true}
  local Expected, All = {}, {}
  for NavType = 1, 32 do
    All[#All + 1] = NavType
    if not Hidden[NavType] then Expected[#Expected + 1] = NavType end
  end
  -- HideMarkers 0: every marker shows, as in the game.
  local all = Run("HideMarkers 0")
  assert(all == table.concat(All, ","), "HideMarkers 0 still hid markers: " .. all)
  local made = Run(nil)
  assert(made == table.concat(Expected, ","), "widgets created for: " .. made)
  S:PlayPointsAnim()  -- called by the quest systems; must cope with the hidden points
  print("OK markers: floating markers created only for NavTypes " .. table.concat(Created, ","))
end

---------------------------------------------------------------------------------------------
-- 2. Control hints: generic ones hidden, context ones kept.
---------------------------------------------------------------------------------------------
do
  -- The game's tables (decoded from c_operationtable / c_operationentrytable).
  local OperationTable = {
    {OperationType = 1, EntryList = {6, 4, 5, 32, 30, 23, 12}},   -- Normal (on foot)
    {OperationType = 2, EntryList = {29, 2, 28, 30, 23, 12, 26}}, -- Ride
    {OperationType = 14, EntryList = {16, 17, 2, 30, 12, 26}},    -- Falling
  }
  local Desc = {[4] = "Inspect", [5] = "SummonMount", [6] = "Grab", [7] = "Dash", [8] = "Walk", [9] = "Run",
    [12] = "FunctionWheel", [19] = "Jump", [31] = "Vault", [2] = "Dismount", [3] = "Drift", [29] = "InspectRide",
    [26] = "Camera", [16] = "FlyJump", [17] = "FlyRunWalk"}
  local Entries = {}
  for id, d in pairs(Desc) do Entries[id] = {ID = id, DescID = d, OperationText = "<key/>"} end
  Entries[4].SystemFunctionType, Entries[5].SystemFunctionType, Entries[6].SystemFunctionType = 2, 4, 1
  Entries[12].SystemFunctionType, Entries[29].SystemFunctionType = 60, 374
  Entries[23] = {ID = 23, CheckFunctionName = "CheckWalkOrRun", bNeedTickCheckFunction = 1}
  Entries[28] = {ID = 28, CheckFunctionName = "CheckCanHorseDrift", bNeedTickCheckFunction = 1}
  Entries[30] = {ID = 30, CheckFunctionName = "CheckCanSprint"}
  Entries[32] = {ID = 32, CheckFunctionName = "CheckJumpType", bNeedTickCheckFunction = 1}

  local SF = {BanSprint = 100, JustWalk = 101, JustRun = 102, Sprint = 400, Jump = 252}
  local Banned = {[100] = true, [101] = true, [102] = true}
  local CanVault = false

  local function Run(config, OperationType)
    Fresh{
      UE = {ESlateVisibility = {Collapsed = 1, SelfHitTestInvisible = 4}},
      _SP = {
        MakeClass = function() return {} end,
        CommonDefine = {LuaFilePath = {}},
        Logger = {Log = function() end, LogWarn = function(...) error(table.concat({...}, " ")) end},
        DataManager = {
          DBConfig = {TableType = {C_OperationTable = "op", C_OperationEntryTable = "entry"}},
          DataEnumTypeConfig = {OperationType = {Normal = 1}, SystemFunctionType = SF},
          GetTable = function(_, t) return t == "op" and OperationTable or Entries end,
        },
        SystemFunctionController = {
          IsSystemFunctionEnable = function(_, t) return not Banned[t] end,
          IsSystemFunctionUnlock = function() return true end,
          IsSystemFunctionValid = function() return true end,
        },
        GameSettingSystem = {GetCurrentInputDevice = function() return 1 end},
        RichTextUtil = {TryRichTextConversation = function() return "F" end},
        SPUtil = {clone = function(t) return t end, TableIsSame = function(a, b)
          return table.concat(a or {}, ",") == table.concat(b or {}, ",") end},
        LoadManager = Files(config),
        PathUtil = PathUtil,
      },
    }
    local C = require("c_UMG_Common_Operation")
    local S = setmetatable({}, {__index = C})
    S.OperationTypeMap, S.OperationEntryMap, S.DynamicalOperationMap = {}, {}, {}
    S.MaxOperationCount, S.OperationTextCacheMap = 7, {}
    S.CurOperationType = OperationType or 1
    S.SpecialMoveSystem_CPP = {IsVaultOrMantleManualValid = function() return CanVault end}
    S.CharacterInfoFacade = {GetCharacterWalkMode = function() return false end,
      GetRidingCanEnterDrift = function() return true, true end}
    local Shown, Vis = {}, {}
    function S:SetWidgetLuaBindingLocalizedText(name, desc) Shown[tonumber(name:match("%d+$"))] = desc end
    function S:SetWidgetLuaBindingValue(name, v)
      if name:match("^Vis_") then Vis[tonumber(name:match("%d+$"))] = v end
    end
    S:InitConfig()
    S:UpdateOperation()
    local list = {}
    for i = 7, 1, -1 do -- the game fills slot 7 first
      if Vis[i] == 4 then list[#list + 1] = Shown[i] end
    end
    return table.concat(list, " "), S
  end

  local function Expect(got, want, what)
    assert(got == want, what .. ": got '" .. got .. "', want '" .. want .. "'")
  end
  Expect(Run(nil), "Grab Inspect", "on foot, default settings")
  assert(Saved:match("HideHints Jump Dash WalkRun FunctionWheel SummonMount"), "default settings file not written")
  CanVault = true
  Expect(Run(nil), "Grab Inspect Vault", "on foot next to a ledge (vault is contextual)")
  CanVault = false
  Expect(Run(nil, 2), "InspectRide Dismount Drift Camera", "riding")
  Expect(Run(nil, 14), "FlyJump FlyRunWalk Dismount Camera", "falling")
  Expect(Run("HideHints\r\n"), "Grab Inspect SummonMount Jump Dash Walk FunctionWheel", "nothing hidden")
  Expect(Run("HideHints 0"), "Grab Inspect SummonMount Jump Dash Walk FunctionWheel", "HideHints 0: nothing hidden")
  Expect(Run("HideHints Grab Inspect Jump # comment\nPromptGap"), "SummonMount Dash Walk FunctionWheel", "own list")
  -- A settings file from an older version gets the settings added since, with their comments,
  -- at its end; what was in it stays as it was. A file with every setting is left alone.
  local old = "# my settings\nPromptScale 1\nHideHints 0\nRagdolls 0\n"
  Run(old)
  assert(Saved:sub(1, #old - 1) == old:sub(1, -2), "the old settings were changed:\n" .. Saved)
  assert(Saved:match("\n# Benches, chairs, stools and sofas[^\n]*\n[^\n]*\nSeats 1\n") and Saved:match("\nPromptGap 12\n")
    and select(2, Saved:gsub("\nPromptScale", "")) == 1 and select(2, Saved:gsub("\nRagdolls ", "")) == 1, "missing settings not added:\n" .. Saved)
  local complete = Saved
  Run(complete)
  assert(Saved == complete, "a complete settings file was rewritten")
  -- The per-frame check sees the same filtered lists, so it doesn't rebuild the hints every frame.
  local _, S = Run(nil)
  local rebuilt = false
  local update = S.UpdateOperation
  S.UpdateOperation = function(...) rebuilt = true return update(...) end
  S:DynamicalCheckFunction()
  assert(not rebuilt, "hints rebuilt every frame")
  -- A list with nothing to hide is passed on as it is (no copy per frame).
  local drift = S:CheckCanHorseDrift()
  assert(#drift > 0 and select("#", S:CheckCanHorseDrift()) == 1, "check function results changed")
  -- The interaction prompt is told how many hint rows show, and when the hints show at all.
  local told = {}
  require("MoreLikeAAA_Prompt").Hints = function(widget, count, shown) told[#told + 1] = count .. " " .. tostring(shown) end
  S.WidgetBP = {}
  S:OnShow()
  S:OnHidden()
  assert(table.concat(told, ", ") == "2 nil, 2 true, 2 false", "prompt told: " .. table.concat(told, ", "))
  print("OK hints: on foot only 'Grab Inspect' (+ Vault at ledges); riding/falling context hints kept")

  -------------------------------------------------------------------------------------------
  -- 3. NPC knockdown, ticked by the hint widget: riding into a town NPC throws them down; they
  --    get up out of sight.
  -------------------------------------------------------------------------------------------
  local Calls -- engine calls that change an NPC: {part name, function, arguments...}
  local Events, Tick -- who went down or got up in which frame: "down SceneNPCActor_1 @4"
  local function Record(o, ...)
    for _, k in ipairs({...}) do
      o[k] = function(self, ...) Calls[#Calls + 1] = {self.name, k, ...} end
    end
  end
  local function Arr(list)
    return {Num = function() return #list end, Get = function(_, i) return list[i] end, Add = function(_, v) list[#list + 1] = v end}
  end
  local Classes = {}
  local function Class(name)
    Classes[name] = Classes[name] or {GetName = function() return name end}
    return Classes[name]
  end
  local function PA(name) return {GetName = function() return name end, IsValid = function() return true end} end
  local function Asset(name, pa) return {GetName = function() return name end, GetPhysicsAsset = function() return pa end} end
  local BONES = {{"pelvis", 90}, {"head", 170}, {"foot", 10}} -- name, height: their middle is the pelvis
  local function Mesh(name, actor, asset)
    local m = {name = name, actor = actor, asset = asset, parent = actor.root, simulating = false}
    Record(m, "SetPhysicsAsset", "SetCollisionObjectType", "SetCollisionResponseToAllChannels", "SetCollisionResponseToChannel",
      "SetCollisionEnabled", "SetCollisionProfileName", "SetAllBodiesSimulatePhysics", "WakeAllRigidBodies",
      "SetAllPhysicsLinearVelocity", "SetPhysicsLinearVelocity", "SetAllPhysicsAngularVelocityInDegrees", "K2_SetRelativeTransform")
    function m:SetSimulatePhysics(on)
      Calls[#Calls + 1] = {self.name, "SetSimulatePhysics", on}
      Events[#Events + 1] = (on and "down " or "up ") .. self.actor.name .. " @" .. Tick
      self.simulating = on
      if on then self.at = self.lands end -- where the thrown body comes to rest
    end
    function m:K2_DetachFromComponent(...) Calls[#Calls + 1] = {self.name, "K2_DetachFromComponent", ...} self.parent = nil end
    function m:K2_AttachToComponent(p, ...) Calls[#Calls + 1] = {self.name, "K2_AttachToComponent", p, ...} self.parent = p end
    function m:GetName() return self.name end
    function m:IsValid() return true end
    function m:GetSkeletalMeshAsset() return self.asset end
    function m:GetNumBones() return #BONES end
    function m:GetBoneName(i) return BONES[i + 1][1] end
    function m:GetSocketLocation(bone)
      local l = self:K2_GetComponentLocation()
      for _, b in ipairs(BONES) do
        if b[1] == bone then return {X = l.X, Y = l.Y, Z = l.Z + b[2]} end
      end
    end
    function m:IsSimulatingPhysics() return self.simulating end
    function m:GetRelativeTransform() return "saved-transform" end
    function m:GetAttachParent() return self.parent end
    function m:GetAttachSocketName() return "None" end
    function m:GetCollisionProfileName() return "NoCollision" end
    function m:GetCollisionEnabled() return 0 end
    function m:K2_GetComponentLocation() return self.at or self.actor.loc end
    return m
  end
  local function Actor(name, class, x, y)
    local a = {name = name, loc = {X = x, Y = y or 0, Z = 0}}
    a.root = {name = "DefaultRoot", IsValid = function() return true end}
    function a:GetName() return self.name end
    function a:GetClass() return Class(class) end
    function a:IsValid() return true end
    function a:K2_GetActorLocation() return self.loc end
    function a:K2_GetRootComponent() return self.root end
    function a:K2_GetComponentsByClass() return Arr(self.meshes) end
    return a
  end
  -- A townsperson: a leader mesh without a physics asset, a body mesh with one (PA_Body11).
  local BodyPA = PA("PA_Body11")
  local function Townsperson(name, x, y, noPA)
    local a = Actor(name, "SceneNPCActor", x, y)
    a.meshes = {Mesh("LeaderMesh", a, Asset("SK_D_Man_Master")), Mesh("Body", a, Asset("SK_D_Man_Body11", not noPA and BodyPA or nil))}
    return a
  end
  -- Someone walking a route: a character with a capsule and a body mesh with its own physics asset.
  local function Patroller(name, x)
    local a = Actor(name, "PatrolNPC", x)
    a.pawn = true
    a.root = {name = "CollisionCylinder", responses = {[2] = 2, [6] = 2, [4] = 2}, IsValid = function() return true end,
      GetCollisionEnabled = function() return 3 end}
    function a.root:GetCollisionResponseToChannel(ch) return self.responses[ch] end
    function a.root:SetCollisionResponseToChannel(ch, r)
      Calls[#Calls + 1] = {self.name, "SetCollisionResponseToChannel", ch, r}
      self.responses[ch] = r
    end
    a.Mesh = Mesh("CharacterMesh0", a, Asset("SK_Maid01", PA("PA_Maid01")))
    a.meshes = {a.Mesh}
    return a
  end

  -- Rides the horse along +X from 0 at `speed` cm/s for `seconds`, past a townsperson at 5 m and
  -- a story NPC at 3 m (or whoever `setup` puts there), 10 frames a second. Returns the calls
  -- and the events, "; " between them.
  local PawnLookups, Asked
  local Playing = 1001 -- the character played
  local function Ride(config, speed, seconds, setup, riding)
    local _, S = Run(config, 2)
    require("MoreLikeAAA_Fallen").Tick, require("MoreLikeAAA_Trams").Tick = function() end, function() end -- (tested below)
    local horse = {loc = {X = 0, Y = 0, Z = 0}}
    function horse:K2_GetActorLocation() return {X = self.loc.X, Y = self.loc.Y, Z = self.loc.Z} end
    function horse:GetClass() return Class("SPCharacter_VehicleHorse") end
    local people = {Townsperson("SceneNPCActor_1", 500), Actor("StoryActor_1", "PlotActorStory", 300)}
    people[2].meshes = {}
    if setup then setup(people) end
    for _, k in ipairs({"APlotActorBase", "APawn", "USkeletalMeshComponent"}) do
      UE[k] = {StaticClass = function() return k end}
    end
    UE.AActor = {}
    UE.TArray = function() return Arr({}) end
    UE.UGameplayStatics = {
      GetAllActorsOfClass = function(_, c, out) -- all pawns, all placed actors, or one class
        Asked[#Asked + 1] = type(c) == "table" and c:GetName() or c
        if c == "APawn" then out:Add(horse) end
        for _, a in ipairs(people) do
          if c == a:GetClass() or c == (a.pawn and "APawn" or "APlotActorBase") then out:Add(a) end
        end
      end,
      GetPlayerPawn = function() PawnLookups = PawnLookups + 1 return horse end,
    }
    UE.ECollisionChannel = {ECC_Pawn = 2, ECC_Vehicle = 6, ECC_PhysicsBody = 4, ECC_Camera = 7}
    UE.ECollisionResponse = {ECR_Ignore = 0, ECR_Block = 2}
    UE.ECollisionEnabled = {NoCollision = 0, QueryAndPhysics = 3}
    UE.EAttachmentRule = {KeepRelative = 0}
    UE.EDetachmentRule = {KeepWorld = 1}
    UE.FVector = function(x, y, z) return {X = x, Y = y, Z = z} end
    UE.FHitResult = function() return {} end
    _SP.GetWorld = function() return {} end
    _SP.ModuleManager = {CurrentModuleType = 0}
    _SP.CommonDefine.ModuleType = {HorseRace = 99}
    local OT = _SP.DataManager.DataEnumTypeConfig.OperationType
    OT.Ride, OT.FlyingHorse, OT.FallingHorse, OT.Falling = 2, 4, 5, 14
    S.RoleManagerSystem = {Vr_IsFalling = function() return false end}
    S.RoleManagerModule = {GetRidingStateDetail = function() return riding ~= false, false, true end,
      GetCurrentCharacterID = function() return Playing end}
    Calls, Events, PawnLookups, Asked = {}, {}, 0, {}
    for tick = 1, math.floor(seconds * 10 + 0.5) do
      Tick = tick
      S:OnCoreTick(0.1)
      horse.loc.X = horse.loc.X + speed * 0.1
    end
    return Calls, table.concat(Events, "; ")
  end
  -- Was this call made? Table arguments match when they hold the given fields.
  local function Find(calls, ...)
    local want = table.pack(...)
    for _, c in ipairs(calls) do
      local same = true
      for i = 1, want.n do
        local a, b = c[i], want[i]
        if type(a) == "table" and type(b) == "table" then
          for k, v in pairs(b) do if a[k] ~= v then same = false end end
        elseif a ~= b then
          same = false
        end
      end
      if same then return c end
    end
  end
  local function Throws(calls)
    local list = {}
    for _, c in ipairs(calls) do
      if c[2] == "SetAllPhysicsLinearVelocity" then list[#list + 1] = c[3] end
    end
    return list
  end

  -- Galloping (10 m/s) through a townsperson and past a story NPC; then 30+ m on.
  local calls, events = Ride(nil, 1000, 6)
  assert(events:match("^down SceneNPCActor_1 @4; up SceneNPCActor_1 @%d+$"), "wrong knockdowns: " .. events)
  assert(Find(calls, "LeaderMesh", "SetPhysicsAsset", BodyPA, true), "body physics asset not lent to the leader mesh")
  assert(Find(calls, "LeaderMesh", "SetCollisionResponseToAllChannels", 2) and not Find(calls, "LeaderMesh", "SetCollisionResponseToChannel"),
    "the body ignores something")
  assert(Find(calls, "LeaderMesh", "K2_DetachFromComponent", 1, 1, 1, true), "body not detached from the NPC")
  -- Thrown on with the horse (hit dead centre), harder and higher within limits, and turning:
  -- the middle of the body moves like the whole, head and feet differ (head or feet first).
  local all = Throws(calls)[1]
  assert(all.X >= 525 and all.X <= 770 and all.Y == 0 and all.Z >= all.X * 0.15 and all.Z <= all.X * 0.45, "throw " .. all.X .. " " .. all.Y .. " " .. all.Z)
  local bone = {}
  for _, c in ipairs(calls) do
    if c[2] == "SetPhysicsLinearVelocity" then bone[c[5]] = c[3] end
  end
  assert(math.abs(bone.pelvis.X - all.X) < 1e-6 and math.abs(bone.pelvis.Z - all.Z) < 1e-6, "the body's middle is not thrown like the whole")
  assert(math.abs(bone.head.X - bone.foot.X) > 100, "not tumbling: head " .. bone.head.X .. ", foot " .. bone.foot.X)
  -- Got up once 25 m away: physics off, collision and attachment back as they were.
  assert(Find(calls, "LeaderMesh", "SetSimulatePhysics", false) and Find(calls, "LeaderMesh", "SetCollisionProfileName", "NoCollision")
    and Find(calls, "LeaderMesh", "SetCollisionEnabled", 0) and Find(calls, "LeaderMesh", "K2_SetRelativeTransform", "saved-transform")
    and Find(calls, "LeaderMesh", "K2_AttachToComponent", {name = "DefaultRoot"}, "None", 0, 0, 0, true), "not restored")
  for _, c in ipairs(calls) do
    assert(c[1] == "LeaderMesh", "touched " .. tostring(c[1]) .. " " .. tostring(c[2]))
  end
  -- The horse's whole front counts: they fall as its nose reaches them (2 m ahead of its middle),
  -- its shoulder clips someone 1.3 m off its path, someone 1.5 m off is missed.
  local _, nose = Ride(nil, 1000, 0.4)
  assert(nose == "down SceneNPCActor_1 @4", "not knocked down by the horse's nose: " .. nose)
  local _, clipped = Ride(nil, 1000, 1, function(p) p[1].loc.Y = 130 end)
  assert(clipped:match("^down SceneNPCActor_1 @%d$"), "someone at the horse's shoulder slipped through: " .. clipped)
  local _, missed = Ride(nil, 1000, 1, function(p) p[1].loc.Y = 150 end)
  assert(missed == "", "knocked down out of reach: " .. missed)
  -- Morgane in her wheelchair does the same on foot, from closer: it is smaller than a horse.
  Playing = 1507
  local _, chair = Ride(nil, 600, 3, nil, false)
  assert(chair == "down SceneNPCActor_1 @7", "wheelchair: " .. chair)
  local _, beside = Ride(nil, 600, 3, function(p) p[1].loc.Y = 100 end, false)
  Playing = 1001
  local _, onfoot = Ride(nil, 600, 3, nil, false)
  assert(beside == "" and onfoot == "", "knocked down out of the wheelchair's reach or on foot: " .. beside .. onfoot)
  -- A group reached in the same frame falls one per frame (making a ragdoll takes a moment).
  local _, group = Ride(nil, 1000, 1, function(p) p[2] = Townsperson("SceneNPCActor_2", 500, 50) end)
  assert(group == "down SceneNPCActor_1 @4; down SceneNPCActor_2 @5", "group not knocked down one per frame: " .. group)
  -- No limit on how many lie there: a row of 12 all fall and stay down. The backup: after 2
  -- minutes they get up even if you never got far enough away.
  local _, row = Ride(nil, 1000, 2, function(p)
    for i = 1, 12 do p[i] = Townsperson("SceneNPCActor_Row" .. i, 500 + i * 100) end
  end)
  assert(select(2, row:gsub("down", "")) == 12 and not row:match("up"), "not 12 down at once: " .. row)
  local _, long = Ride("RagdollRecoverDistance 100000", 1000, 130)
  assert(long:match("^down SceneNPCActor_1 @4; up SceneNPCActor_1 @12%d%d$"), "no getting up after 2 minutes: " .. long)
  -- A body pushed around (here moved 1 m every 10 s by something else) stays down: the 2 minutes
  -- count from the last push.
  local _, played = Ride("RagdollRecoverDistance 100000", 1000, 200, function(p)
    local m, looks = p[1].meshes[1], 0
    m.lands = {X = 1500, Y = 0, Z = 0}
    function m:K2_GetComponentLocation()
      looks = looks + 1
      return self.at and {X = self.at.X + math.floor(looks / 200) * 100, Y = 0, Z = 0} or self.actor.loc
    end
  end)
  assert(played == "down SceneNPCActor_1 @4", "got up while being pushed around: " .. played)
  -- No two falls alike; someone clipped on one side flies out to that side; a trot throws softer.
  local seen = {}
  for seed = 1, 6 do
    math.randomseed(seed)
    local v = Throws(Ride(nil, 1000, 1))[1]
    seen[string.format("%.0f %.0f", v.X, v.Z)] = true
  end
  assert(next(seen, next(seen, next(seen))), "falls look alike")
  for _, y in ipairs({60, -60}) do
    local v = Throws(Ride(nil, 1000, 1, function(p) p[1].loc.Y = y end))[1]
    assert(v.Y * y > 0, "not thrown to their side: " .. v.Y)
  end
  local trot = Throws(Ride(nil, 500, 2))[1]
  assert(trot.X >= 262 and trot.X <= 385, "a trot throws as hard as a gallop: " .. trot.X)
  -- Riding over the body again kicks it along, softer.
  local kicks = Throws(Ride(nil, 1000, 3, function(p) p[1].meshes[1].lands = {X = 1500, Y = 0, Z = 0} end))
  assert(#kicks == 2 and kicks[2].X >= 315 and kicks[2].X <= 462, "body not kicked along: " .. #kicks)
  -- Someone walking a route (a character): the capsule left where they stood lets everyone and the
  -- body through while down; own physics asset.
  local maid
  local maidCalls, maidEvents = Ride(nil, 1000, 6, function(p)
    maid = Patroller("PatrolNPC_7", 500)
    p[1], p[2] = maid, nil
  end)
  assert(maidEvents:match("^down PatrolNPC_7 @4; up PatrolNPC_7 @%d+$"), "patroller not knocked down and back up: " .. maidEvents)
  assert(Find(maidCalls, "CollisionCylinder", "SetCollisionResponseToChannel", 2, 0) and Find(maidCalls, "CollisionCylinder", "SetCollisionResponseToChannel", 6, 0)
    and Find(maidCalls, "CollisionCylinder", "SetCollisionResponseToChannel", 4, 0) and not Find(maidCalls, "CharacterMesh0", "SetCollisionResponseToChannel")
    and not Find(maidCalls, "CharacterMesh0", "SetPhysicsAsset"), "patroller ragdoll")
  assert(maid.root.responses[2] == 2 and maid.root.responses[6] == 2 and maid.root.responses[4] == 2 and maid.Mesh.parent == maid.root,
    "patroller not restored")
  -- A townsperson and a patroller both fall; every look goes through all pawns and placed actors.
  local _, both = Ride(nil, 1000, 2, function(p) p[2] = Patroller("PatrolNPC_7", 900) end)
  assert(both == "down SceneNPCActor_1 @4; down PatrolNPC_7 @8", "not both knocked down: " .. both)
  local asked = table.concat(Asked, " ")
  assert(asked == ("APawn APlotActorBase "):rep(4):sub(1, -2), "the world was asked for: " .. asked)
  -- Leaving a kind out of RagdollWho leaves it standing.
  local _, left = Ride("RagdollWho SceneNPCActor", 1000, 6, function(p) p[1], p[2] = Patroller("PatrolNPC_7", 500), nil end)
  assert(left == "", "RagdollWho ignored: " .. left)
  -- A townsperson without a physics asset borrows one seen on another nearby (off the path here).
  local borrowCalls, borrowed = Ride(nil, 1000, 2, function(p)
    p[1], p[2] = Townsperson("SceneNPCActor_Plain", 500, 0, true), Townsperson("SceneNPCActor_Far", 500, 1500)
  end)
  assert(borrowed == "down SceneNPCActor_Plain @4" and Find(borrowCalls, "LeaderMesh", "SetPhysicsAsset", BodyPA, true),
    "physics asset not borrowed: " .. borrowed)
  -- With nothing to borrow nobody falls.
  local _, none = Ride(nil, 1000, 2, function(p) p[1], p[2] = Townsperson("SceneNPCActor_Plain", 500, 0, true), nil end)
  assert(none == "", "ragdolled without a physics asset: " .. none)
  -- A named character (own model, not the shared SK_D_ townsfolk ones) is left standing, even with
  -- its body away from where the actor is; models still loading are looked at again later.
  local _, named = Ride(nil, 1000, 3, function(p)
    local barley = Actor("SceneNPCActor_Barley", "SceneNPCActor", 500, 900)
    barley.meshes = {Mesh("LeaderMesh", barley, Asset("SK_MyBarley")), Mesh("Body", barley, Asset("SK_MyBarley_Body01", BodyPA))}
    barley.meshes[1].at = {X = 500, Y = 0, Z = 0}
    local late = Townsperson("SceneNPCActor_Late", 1500)
    local leader, looks = late.meshes[1], 0
    function leader:GetSkeletalMeshAsset()
      looks = looks + 1
      return looks > 2 and self.asset or nil
    end
    p[1], p[2] = barley, late
  end)
  assert(named:match("^down SceneNPCActor_Late @%d+$"), "named character or late model: " .. named)
  -- A body that makes no ragdoll (sitting, mid-animation...): undone at once and that NPC left
  -- alone, while others with the same model still fall.
  local _, unfit = Ride(nil, 1000, 2, function(p)
    p[1].meshes[1].IsSimulatingPhysics = function() return false end
    p[2] = Townsperson("SceneNPCActor_2", 900)
  end)
  assert(unfit == "down SceneNPCActor_1 @4; up SceneNPCActor_1 @4; down SceneNPCActor_2 @8", "unfit ragdoll: " .. unfit)
  -- An engine error mid-knockdown: undone at once, the others still fall, nothing stops.
  local _, failed = Ride(nil, 1000, 3, function(p)
    p[1].meshes[1].SetAllBodiesSimulatePhysics = function() error("physics said no") end
    p[2] = Townsperson("SceneNPCActor_3", 900)
    p[2].meshes[1].asset = Asset("SK_D_Woman_Master")
  end)
  assert(failed == "up SceneNPCActor_1 @4; down SceneNPCActor_3 @8", "errors not handled: " .. failed)
  -- Something unexpected while looking around (here the world can't be read once): a 2 s pause,
  -- then knockdowns carry on.
  local _, resumed = Ride(nil, 1000, 4, function(p)
    local a = p[1]
    a.loc.X = 3000
    local get, n = a.GetClass, 0
    function a:GetClass()
      n = n + 1
      if n == 1 then error("world still loading") end
      return get(self)
    end
  end)
  assert(resumed:match("^down SceneNPCActor_1 @%d+$"), "knockdowns did not carry on after an error: " .. resumed)
  -- Still close by (1 s after the hit): stays down. Too slow, turned off, behind the horse: no hit.
  local _, close = Ride(nil, 1000, 1.5)
  assert(close == "down SceneNPCActor_1 @4", "got up while you were close: " .. close)
  assert(select(2, Ride(nil, 300, 6)) == "", "walking pace knocked someone down")
  assert(select(2, Ride("Ragdolls 0", 1000, 6)) == "", "knocked down although turned off")
  assert(select(2, Ride(nil, -1000, 3, function(p) p[1].loc.X = -50 end)) == "", "knocked down someone behind the horse")
  -- On foot the knockdown costs nothing: not even a look at where the player is.
  Ride(nil, 1000, 3, nil, false)
  assert(PawnLookups == 0 and #Calls == 0, "busy on foot: " .. PawnLookups .. " lookups")
  -- Debug logs off: a ride is not timed (and no file is opened: checked at the end).
  local clock, timed, now = os.clock, 0, 0
  os.clock = function() timed = timed + 1 return 0 end
  Ride(nil, 1000, 6)
  assert(timed == 0, "timed " .. timed .. " times although logs are off")
  -- Debug logs on: the same ride is told in Ragdoll.txt, written once, in a quiet moment (not in
  -- the frame someone is hit). It also says what the knockdown costs: here each frame takes 2 ms
  -- by a clock that the test steps.
  Logging = true
  os.clock = function() now = now + 0.002 return now end
  local before = Writes
  local _, told = Ride(nil, 1000, 6)
  local log = Log("Ragdoll.txt") or ""
  assert(told == events and Writes - before == 1, "with logs on: " .. told .. "; log written " .. Writes - before .. " times")
  assert(log:match("knocked down SceneNPCActor_1 %(SceneNPCActor SK_D_Man_Master, physics PA_Body11%) at 36 km/h: thrown straight on, %a+ first\r\n")
    and log:match("got up: SceneNPCActor_1 %(out of sight%)\r\n") and not log:match("StoryActor"), "wrong log:\n" .. log)
  Ride(nil, 1000, 100)
  local cost = Log("Ragdoll.txt") or ""
  assert(cost:match("cost of the last 1000 frames: 2.000 ms a frame, 2 ms at worst; 3 actors looked through at a time, 0 NPCs watched\r\n"),
    "cost not logged:\n" .. cost)
  os.clock, Logging = clock, false
  print("OK knockdown: townspeople and patrollers, thrown by where and how fast they are hit, kicked along, restored out of sight; errors undone")
end

---------------------------------------------------------------------------------------------
-- 5. Interaction prompt: bottom-right corner, right above the hints, following them.
---------------------------------------------------------------------------------------------
do
  local function V(x, y) return {X = x, Y = y} end
  -- Where a widget is drawn, given as the test reads it: gaps in UI units from its right, top and
  -- bottom edge to the screen's right / bottom edge. The screen is 3200x2000 units at 0.8 px each.
  local SCALE, W, H = 0.8, 3200, 2000
  local function Drawn(right, top, bottom)
    return {pos = V((W - right - 300) * SCALE, (H - top) * SCALE), size = V(300, top - bottom)}
  end
  local function Widget(name, parent, slot, geo)
    local w = {name = name, parent = parent, Slot = slot, geo = geo}
    function w:GetParent() return self.parent end
    function w:IsValid() return true end
    function w:GetCachedGeometry() return self.geo or {pos = V(0, 0), size = V(0, 0)} end
    function w:SetRenderTransformPivot(p) self.pivot = p end
    function w:SetRenderScale(s) self.scale = s end
    return w
  end
  local function Slot()
    local s = {HorizontalAlignment = 2, VerticalAlignment = 2, Padding = {Left = 300, Top = 40, Right = 0, Bottom = 0}, moves = 0}
    function s:SetHorizontalAlignment(h) self.HorizontalAlignment = h end
    function s:SetVerticalAlignment(v) self.VerticalAlignment = v end
    function s:SetPadding(m) self.Padding, self.moves = m, self.moves + 1 end
    return s
  end
  -- The game's layout: the list in the box SB_Root in the full-screen panel Overlay_0.
  local function Layout(drawn)
    local panel = Widget("Overlay_0", nil, nil, drawn and {pos = V(0, 0), size = V(W, H)})
    local box = Widget("SB_Root", panel, Slot())
    local view = Widget("UniFallView_Interacting", box, Slot())
    return box, view
  end

  local Prompt
  local function Open(config, box, view)
    Fresh{
      UE = {
        USlateBlueprintLibrary = {
          GetLocalSize = function(g) return g.size end,
          LocalToAbsolute = function(g, p) return V(g.pos.X + p.X * SCALE, g.pos.Y + p.Y * SCALE) end,
          AbsoluteToLocal = function(g, p) return V((p.X - g.pos.X) / SCALE, (p.Y - g.pos.Y) / SCALE) end,
        },
        EHorizontalAlignment = {HAlign_Right = 3},
        EVerticalAlignment = {VAlign_Bottom = 3},
        FMargin = function() return {Left = 0, Top = 0, Right = 0, Bottom = 0} end,
        FVector2D = V,
      },
      _SP = {
        MakeClass = function() return {} end,
        CommonDefine = {LuaFilePath = {}},
        Logger = {Log = function() end},
        GameSettingSystem = {GetCurrentInputDevice = function() return 1 end,
          RegisterInputDeviceChangedDelegate = function() return 1 end, UnRegisterInputDeviceChangedDelegate = function() end},
        LoadManager = Files(config),
        PathUtil = PathUtil,
      },
    }
    local C = require("c_UMG_BigWorld_InteractingObject_MultiList_K3")
    Prompt = require("MoreLikeAAA_Prompt")
    local S = setmetatable({}, {__index = C})
    S.WidgetBP = Widget("Prompt")
    S.WidgetBP.UniFallView_Interacting = view
    S.RemoveList, S.ItemCount, S.BindIndexMap = {}, 1, {}
    S.UIActionSystem = {GetShowDataList = function() return {} end, SelectUIActionByHandleID = function() end}
    function S:GetOtherSubModule() return nil end
    function S:ResetAllInteractingEntryWidgets() end
    function S:InvalidateDisplayPlayback() end
    function S:DeviceTypeChange() end
    S:OnShow()
    return S
  end
  local function At(slot) return string.format("%.2f right, %.2f bottom", slot.Padding.Right, slot.Padding.Bottom) end
  local function Expect(slot, want, what) assert(At(slot) == want, what .. ": list " .. At(slot) .. ", want " .. want) end
  local function Hints(row) return {UMG_CommonActionEntry_Operation1 = row} end

  -- a) Nothing drawn yet, no hints: on the hints' bottom line (40 from the screen's bottom), the
  --    frame's end 60 from the right; both from the estimated insets (0.85 x 71 and x 63).
  local box, view = Layout()
  local S = Open(nil, box, view)
  assert(view.Slot.HorizontalAlignment == 3 and view.Slot.VerticalAlignment == 3 and box.Slot.HorizontalAlignment == 3
    and box.Slot.VerticalAlignment == 3, "list not aligned to the bottom-right corner")
  assert(view.scale.X == 0.85 and view.pivot.X == 1 and view.pivot.Y == 1, "not shrunk toward the corner")
  Expect(box.Slot, "-0.35 right, -13.55 bottom", "no hints")
  -- It follows the hints at once: 2 rows (62 high, 8 apart) and the gap of 12 above them, 1 row,
  -- hints hidden. A row count that doesn't change moves nothing.
  Prompt.Hints(Hints(Widget("Row1")), 2, true)
  Expect(box.Slot, "-0.35 right, 130.45 bottom", "2 hints")
  local moves = box.Slot.moves
  Prompt.Hints(Hints(Widget("Row1")), 2)
  assert(box.Slot.moves == moves, "moved without a change")
  Prompt.Hints(Hints(Widget("Row1")), 1)
  Expect(box.Slot, "-0.35 right, 60.45 bottom", "1 hint")
  Prompt.Hints(Hints(Widget("Row1")), 1, false)
  Expect(box.Slot, "-0.35 right, -13.55 bottom", "hints hidden")
  -- Closed: the hints no longer move it; opened again, it is where the hints are by then.
  S:OnHidden()
  Prompt.Hints(Hints(Widget("Row1")), 3, true)
  Expect(box.Slot, "-0.35 right, -13.55 bottom", "moved while closed")
  S:OnShow()
  Expect(box.Slot, "-0.35 right, 200.45 bottom", "3 hints on opening")

  -- b) On screen: the hint rows are where they are drawn (here 50 from the bottom, 60 high), and
  --    after a moment the frame is measured inside the list (its end 60 before the list's right
  --    edge, its visible bottom line 70 above the list's bottom) and the list put exactly.
  box, view = Layout(true)
  S = Open("PromptGap 20\nPromptRight 30", box, view)
  local row = Hints(Widget("Row1", nil, nil, Drawn(77, 110, 50)))
  Prompt.Hints(row, 2, true)
  Expect(box.Slot, "-30.35 right, 144.45 bottom", "drawn hints") -- 50 + 2 x 68 - 8 + 20 = 198
  view.geo = Drawn(10, 400, 100)
  local frame = Widget("Image_Bg_Normal", nil, nil, Drawn(70, 258, 158)) -- 12% of its height is margin
  S.BindIndexMap[{GetWidgetFromName = function(_, name) return name == "Image_Bg_Normal" and frame or nil end}] = 0
  for _ = 1, 39 do Prompt.Tick() end
  Expect(box.Slot, "-30.35 right, 144.45 bottom", "measured before the prompt stood still")
  Prompt.Tick()
  Expect(box.Slot, "-30.00 right, 128.00 bottom", "measured")
  -- A second choice appears: other insets (estimated until measured), noticed without an event.
  S.ItemCount = 2
  Prompt.Tick()
  Expect(box.Slot, "-30.35 right, 144.45 bottom", "2 choices")
  S.ItemCount = 1
  Prompt.Tick()
  Expect(box.Slot, "-30.00 right, 128.00 bottom", "1 choice again")
  moves = box.Slot.moves
  for _ = 1, 200 do Prompt.Tick() end
  assert(box.Slot.moves == moves, "moved while nothing changed")
  -- An empty list (the game shows the prompt before it has choices) has no frame to measure:
  -- nothing is looked up while it stands there.
  local looks, geometry = 0, view.GetCachedGeometry
  function view:GetCachedGeometry() looks = looks + 1 return geometry(self) end
  S.ItemCount = 0
  for _ = 1, 200 do Prompt.Tick() end
  assert(looks == 0, "an empty prompt was measured " .. looks .. " times")

  -- c) Turned off, an unknown layout, and an engine error leave the prompt alone and never break
  --    the game's own functions.
  box, view = Layout()
  Open("PromptInCorner 0", box, view)
  assert(box.Slot.HorizontalAlignment == 2 and box.Slot.Padding.Left == 300 and view.scale == nil, "moved although turned off")
  box, view = Layout()
  box.parent = nil
  S = Open(nil, box, view)
  assert(view.Slot.HorizontalAlignment == 2 and box.Slot.moves == 0, "unknown layout touched")
  S:OnListInitFinished()
  S:OnHidden()
  box, view = Layout()
  local tries = 0
  function box.Slot:SetPadding() tries = tries + 1 error("engine said no") end
  S = Open(nil, box, view)
  S:OnShow()
  Prompt.Hints(Hints(Widget("Row1")), 2, true)
  Prompt.Tick()
  assert(tries == 1, "kept moving a prompt the engine refused: " .. tries .. " tries")
  -- Debug logs on: PromptLayout.txt says what was done, and why it stopped.
  Logging = true
  box, view = Layout()
  S = Open(nil, box, view)
  local log = Log("PromptLayout.txt") or ""
  assert(log:match("prompt list aligned to the bottom%-right corner of the screen\r\n") and log:match("%d hint rows, 1 choices: frame %d+ above the screen's bottom edge"),
    "placement not logged:\n" .. log)
  box, view = Layout()
  function box.Slot:SetPadding() error("engine said no") end
  S = Open(nil, box, view)
  log = Log("PromptLayout.txt") or ""
  assert(log:match("stopped moving the prompt: .*engine said no"), "error not logged:\n" .. log)
  Logging = false
  print("OK prompt: bottom-right above the hints, follows them, measured on screen; off switch, unknown layout, errors")
end

---------------------------------------------------------------------------------------------
-- 6. Seats: every bench, chair, stool and sofa from the map data becomes one of the game's
--    claims (its sittable seats) while the player is near.
---------------------------------------------------------------------------------------------
do
  local CHAIR = "Module/CommonSubModule/SubModule_Claim/ModuleSystem/Instances/Behaviors/lt_Common_Claim_Behavior_Chair"
  local PHOTO = "/Module/CommonSubModule/SubModule_Photo/ModuleSystem/s_CSM_P_PhotoSystem"
  local Input, bound -- the input system and its bindings: handle -> {state, key, callback}
  local function Vec(x, y, z) return {x = x, y = y, z = z} end
  local function Rot(p, y, r) return {pitch = p, yaw = y, roll = r} end
  local function Arr(list) return {Num = function() return #list end, Get = function(_, i) return list[i] end} end
  -- The map data: a bench 10 m away, one 500 m away, one standing 1 m from the game's own.
  local DATA = {
    meshes = {{"SM_Bench", {{-30, 39, 2}, {30, 39, 2}}, {0, 4, 80, 40}}},
    maps = {SP_OW_Main = {1, 1000, 0, 5, 90, 1, 1, 50000, 0, 5, 0, 1, 1, 100, 0, 5, 0, 1}},
  }
  local here, system, calls = {X = 0, Y = 0, Z = 0}, nil, {}
  local function Settle(S) for _ = 1, 3 do S.Tick(0) end end -- (one seat is added a frame)
  local function Start(config)
    calls, bound = {}, {}
    -- Like the game's: a key its tables don't list for the state gives handle 0 and no binding.
    local InputClass = {IsLuaLogicKeyAllowedAtState = function(_, state, key) return state == 19 and key == 1 end}
    InputClass.__index = InputClass
    function InputClass:BindLogicKeyClickEvent(state, key, trigger, obj, callback)
      if not self:IsLuaLogicKeyAllowedAtState(state, key) then return 0 end
      bound[#bound + 1] = {state, key, callback}
      return #bound
    end
    Input = setmetatable({}, InputClass)
    system = {
      ClaimRecords = {}, PendingList = {},
      RawClaimTable = {[900000634] = {ClaimType = 1, InteractingEntityID = 1408001, MapID = 3, SourceType = 1, Position = Vec(0, 0, 0)}},
      IsClaimVisible = function() return false end,
    }
    Fresh{
      UE = {
        UGameplayStatics = {
          GetCurrentLevelName = function() return "SP_OW_Main" end,
          GetPlayerPawn = function() return {K2_GetActorLocation = function() return here end} end,
        },
        ESPLEInstancesState = {Active = 2, Unload = 4},
        ESPInputTriggerType = {Pressed = 1}, ECharacterInteractionState = {SitChair = 7},
        UStaticMeshComponent = {StaticClass = function() return "UStaticMeshComponent" end},
        ECollisionEnabled = {NoCollision = 0},
      },
      _SP = {
        GetWorld = function() return {} end,
        LoadManager = Files(config), PathUtil = PathUtil,
        SystemFunctionController = {Config = {SwitchReason = {UserOperation = 3}}, ExecuteSystemJump = function(_, id, why) calls[#calls + 1] = "open " .. id .. " " .. why end},
        ModuleManager = {GetSubModule = function() return {SubSystems = {InputSystem = Input}, UnBindLogicKeyEvent = function(_, handle) bound[handle] = false end} end, CurrentModule = {GetSubModule = function(_, name)
          return name == "ClaimModule" and {SubSystems = {ClaimSystem = system}} or nil
        end}},
        DataManager = {DataEnumTypeConfig = {EClaimType = {Chair = 1}, InputState = {NPCInteractive = 19}, InputLogicKey = {LK_Key_Escape = 62, LK_Key_F6 = 93}}},
        BaseType = {FVector = {new = function(_, x, y, z) return Vec(x, y, z) end}, FRotator = {new = function(_, p, y, r) return Rot(p, y, r) end}},
      },
    }
    package.loaded["MoreLikeAAA_SeatData"] = DATA
    package.loaded[PHOTO] = {
      PhotoModeEnum = {Normal = 1, InConnection = 2},
      QueuePhotoMode = function(self, mode) self.PhotoMode = math.max(self.PhotoMode or 0, mode) end,
      CheckPhotoMode = function(self) self:QueuePhotoMode(self.PhotoModeEnum.Normal) end,
    }
    package.loaded[CHAIR] = {
      BindSeatedKey = function(self) self:UnbindSeatedKey() calls[#calls + 1] = "move " .. self.Owner.ID end,
      UnbindSeatedKey = function() end,
      OnInteractingObjectStateChange = function(self, last, now) calls[#calls + 1] = "state " .. self.Owner.ID .. " " .. last .. ">" .. now end,
      TrackDataReport_Interaction = function(self) calls[#calls + 1] = "report " .. self.Owner.ID end,
    }
    return require("MoreLikeAAA_Seats")
  end

  here.X = 0
  local Seats = Start(nil)
  Seats.Tick(1, true)
  Settle(Seats)
  assert(not next(system.ClaimRecords), "seats made while riding past")
  Seats.Tick(1)
  Settle(Seats)
  local ID = 2000000001
  local record = system.ClaimRecords[ID]
  assert(record and system.PendingList[ID] and record.InstanceState == 2, "the bench 10 m away has no claim")
  local c = record.ClaimData
  assert(c.ID == ID and c.InteractingEntityID == 1408001 and c.ClaimType == 1 and c.MapID == 3 and c.SlotCount == 2
    and c.Position.x == 1000 and c.Position.z == 5 and c.Rotation.yaw == 90, "claim data")
  assert(c.SlotPosition1.x == -30 and c.SlotPosition1.y == 39 and c.SlotPosition1.z == 2 and c.SlotRotation1.yaw == 90
    and c.SlotPosition2.x == 30 and c.SlotPosition3.x == 0 and c.SlotRotation3.yaw == 0, "slots")
  -- The prompt shows from any side: the trigger box is the seat's footprint and 60 cm around it.
  assert(c.TriggerBoxPosition.x == 0 and c.TriggerBoxPosition.y == 4 and c.TriggerBoxExtent.x == 140 and c.TriggerBoxExtent.y == 100, "trigger box")
  local n = 0
  for id in pairs(system.ClaimRecords) do n = n + 1 end
  assert(n == 2, "not a claim each for the near bench and the one beside the game's own, and none for the far one: " .. n)
  -- The game checks its own claims against level data; this mod's are always shown.
  assert(system:IsClaimVisible(ID) and not system:IsClaimVisible(900000634), "visibility")
  -- The prop the chair entity brings (the game's own bench) is hidden once it is made.
  local meshes = {}
  for k = 1, 2 do
    meshes[k] = {
      SetHiddenInGame = function(self, on) self.hidden = on end,
      SetCollisionEnabled = function(self, v) self.collision = v end,
    }
  end
  local actor = {IsValid = function() return true end, K2_GetComponentsByClass = function() return Arr(meshes) end}
  record.Instance = {InteractingObjectHandle = {GetInteractingObjectActor = function() return actor end}}
  Seats.Tick(0.016)
  assert(meshes[1].hidden and meshes[2].hidden and meshes[2].collision == 0, "the bench prop still shows")
  -- Sitting on it: no healing (the game's chairs heal once seated), no report; the game's own chairs unchanged.
  local B = package.loaded[CHAIR]
  local State = {SittingDown = 1, Seated = 2}
  local function Owner(id) return {ID = id, ParentSystem = {ParentSubModule = {SubModuleConfig = {ClaimState = State}}}} end
  B.OnInteractingObjectStateChange({Owner = Owner(ID)}, 0, 1)
  local sitter = setmetatable({Owner = Owner(ID)}, {__index = B})
  B.OnInteractingObjectStateChange(sitter, 1, 2)
  B.OnInteractingObjectStateChange({Owner = Owner(900000634)}, 1, 2)
  B.TrackDataReport_Interaction({Owner = Owner(ID)})
  B.TrackDataReport_Interaction({Owner = Owner(900000634)})
  local told = table.concat(calls, ", ")
  assert(told == "state " .. ID .. " 0>1, move " .. ID .. ", state 900000634 1>2, report 900000634", "chair behaviour: " .. told)
  -- Seated: Escape opens the menu and F6 photo mode, on the seated input state only, until standing up.
  calls = {}
  assert(#bound == 2 and bound[1][1] == 19 and bound[2][1] == 19, "screen keys not bound while seated")
  for _, b in ipairs({bound[1], bound[2]}) do
    b[3](sitter)
    assert(calls[#calls] == (b[2] == 62 and "open 11801 3" or b[2] == 93 and "open 12901 3"), "key " .. b[2] .. ": " .. tostring(calls[#calls]))
  end
  assert(not Input:IsLuaLogicKeyAllowedAtState(19, 62), "the input system's key check stayed off")
  sitter:UnbindSeatedKey()
  assert(bound[1] == false and bound[2] == false, "screen keys still bound after standing up")
  -- Photo mode keeps the seated character; standing it is the game's choice.
  local function Photo(state)
    local p = setmetatable({CharacterInfoFacade = {GetCharacterInteractionState = function() return state end}}, {__index = package.loaded[PHOTO]})
    p:CheckPhotoMode()
    return p.PhotoMode
  end
  assert(Photo(7) == 2 and Photo(0) == 1, "photo mode")
  -- A seat that is the game's own (same spot) is left to it only while the game offers it; one
  -- standing beside it is always this mod's.
  DATA.maps.SP_OW_Main = {1, 10, 0, 5, 0, 1, 1, 90, 0, 5, 0, 1}
  Seats = Start(nil)
  Seats.Tick(1)
  Settle(Seats)
  assert(system.ClaimRecords[ID] and system.ClaimRecords[ID + 6], "a bench is missing next to the game's own, or while the game doesn't offer it")
  system.ClaimRecords[900000634] = {ID = 900000634, InstanceState = 2}
  Seats.Tick(1)
  assert(system.ClaimRecords[ID].InstanceState == 4 and system.ClaimRecords[ID + 6].InstanceState == 2, "the game's own bench got a second claim")
  DATA.maps.SP_OW_Main = {1, 1000, 0, 5, 90, 1, 1, 50000, 0, 5, 0, 1, 1, 100, 0, 5, 0, 1}
  Seats = Start(nil)
  Seats.Tick(1)
  Settle(Seats)
  record = system.ClaimRecords[ID]
  -- In a tram at (100, 0, 50), turned by 90 degrees: a chair is a claim where the tram is, its prop
  -- and whoever sits down ride along.
  do
    local tramAt, pawn = {X = 100, Y = 0, Z = 50}, {at = {X = 0, Y = 0, Z = 0}}
    local function Rigid(at) return {Rotation = {ToRotator = function() return {Yaw = 90} end}, at = at,
      TransformPositionNoScale = function(_, p) return {X = at.X - p.Y, Y = at.Y + p.X, Z = at.Z + p.Z} end} end
    local hull = {IsValid = function() return true end, K2_GetComponentToWorld = function() return Rigid(tramAt) end}
    UE.UKismetMathLibrary = {InverseTransformLocation = function(t, p) return {X = p.Y - t.at.Y, Y = t.at.X - p.X, Z = p.Z - t.at.Z} end}
    UE.FVector = function(x, y, z) return {X = x, Y = y, Z = z} end
    UE.FRotator, UE.FHitResult = function() end, function() end
    UE.EAttachmentRule, UE.EDetachmentRule = {SnapToTarget = 2, KeepWorld = 1}, {KeepWorld = 1}
    local function Mover(o)
      o.IsValid = function() return true end
      o.K2_AttachToComponent = function(_, to) o.on = to return true end
      o.K2_DetachFromActor = function() o.on = nil end
      o.K2_SetActorRelativeLocation = function(_, p) o.place = p o.at = hull.K2_GetComponentToWorld():TransformPositionNoScale(p) end
      o.K2_GetRootComponent = function() return {RelativeLocation = o.place or {X = 300, Y = 0, Z = 160}, RelativeRotation = {Yaw = 90}, K2_SetRelativeLocationAndRotation = function(_, p) o:K2_SetActorRelativeLocation(p) end} end
      return o
    end
    Mover(pawn)
    local exit = {GetName = function() return "SitExit" end}
    pawn.GetCurrentMontage = function() return pawn.montage end
    local frame -- what runs every frame
    UE.UKismetSystemLibrary = {
      K2_SetTimerDelegate = function(d, _, loop, once) assert(d[1] == pawn and loop and once) frame = d[2] return 7 end,
      K2_ClearTimerHandle = function(_, h) assert(h == 7) frame = nil end,
    }
    UE.UGameplayStatics.GetWorldDeltaSeconds = function() return 0.2 end
    UE.UKismetMathLibrary.VLerp = function(a, b, t) return {X = a.X + (b.X - a.X) * t, Y = a.Y + (b.Y - a.Y) * t, Z = a.Z + (b.Z - a.Z) * t} end
    UE.UKismetMathLibrary.RLerp = function(_, b) return b end
    pawn.CapsuleComponent = {GetScaledCapsuleHalfHeight = function() return 90 end, GetScaledCapsuleRadius = function() return 35 end}
    pawn.K2_GetActorLocation = function() return pawn.at end
    UE.UGameplayStatics.GetPlayerPawn = function() return pawn end
    Seats.Aboard(hull, {{X = 200, Y = -100, Z = 74}, {X = 200, Y = 100, Z = 74}})
    Settle(Seats)
    local id = 2100000001
    local chair = system.ClaimRecords[id]
    assert(chair and system.ClaimRecords[id + 1] and chair.ClaimData.Position.x == 200 and chair.ClaimData.Position.y == 200
      and chair.ClaimData.Rotation.yaw == 90 and chair.ClaimData.SlotCount == 1, "no claim on the tram's chair")
    UE.EComponentMobility = {Movable = 2}
    local root = {mobility = 0, SetMobility = function(r, m) r.mobility = m end}
    local prop = Mover({K2_GetComponentsByClass = function() return Arr({}) end})
    prop.K2_GetRootComponent = function() return root end
    local attach = prop.K2_AttachToComponent
    prop.K2_AttachToComponent = function(o, to) return root.mobility == 2 and attach(o, to) end -- a static one stays behind
    chair.Instance = {InteractingObjectHandle = {GetInteractingObjectActor = function() return prop end}}
    Seats.Tick(0.016)
    assert(prop.on == hull and prop.place.X == 200, "the chair's interaction doesn't ride along")
    -- The tram drove on: sitting down happens where it is now.
    tramAt.Y = 500
    local B = package.loaded[CHAIR]
    local owner = {ID = id, InstanceData = chair.ClaimData, ParentSystem = {ParentSubModule = {SubModuleConfig = {ClaimState = {Standed = 0, SittingDown = 1, Seated = 2, StandingUp = 3}}}}}
    local seat = setmetatable({Owner = owner}, {__index = B})
    seat:OnInteractingObjectStateChange(0, 1)
    assert(chair.ClaimData.Position.y == 700, "sat down where the tram was")
    frame()
    assert(pawn.place.X < 299 and pawn.place.X > 272, "snapped onto the seat")
    frame()
    tramAt.Y = 900 -- the game puts the character where the seat was
    pawn.at = {X = 0, Y = 0, Z = 0}
    frame()
    assert(pawn.at.Y == 900 + 271, "left behind while sitting down")
    assert(pawn.on == hull and pawn.place.X == 271 and pawn.place.Y == -100 and pawn.place.Z == 74 + 0.5 + 90, "not on the seat")
    seat.BindSeatedKey = function() end
    seat:OnInteractingObjectStateChange(1, 2)
    assert(not frame, "still busy during the ride")
    -- Seats added along the way start as Standed: that isn't you standing up.
    local street = {ID = ID, InstanceData = {}, ParentSystem = owner.ParentSystem}
    setmetatable({Owner = street}, {__index = B}):OnInteractingObjectStateChange(-1, 0)
    assert(pawn.on == hull, "thrown off the seat by another seat")
    seat:OnInteractingObjectStateChange(2, 3)
    assert(pawn.on == hull and frame, "let go before standing")
    pawn.montage = exit
    frame()
    frame()
    pawn.place = {X = 1200, Y = -100, Z = 0} -- the game moved the character just now
    seat:OnInteractingObjectStateChange(3, 0)
    tramAt.Y = 1200
    pawn.at = {X = 0, Y = 0, Z = 0}
    frame()
    assert(pawn.on == hull and pawn.at.Y == 1200 + 271, "let go while still standing up")
    pawn.montage = nil
    frame()
    assert(pawn.place.X == 271 and pawn.place.Y == -24, "left between the chairs, where one is stuck")
    assert(not pawn.on and not frame, "still attached after standing up")
    -- Getting out removes the claims, and nothing holds on to the character.
    seat:OnInteractingObjectStateChange(0, 1)
    Seats.Ashore()
    assert(not pawn.on and not frame, "dragged along after getting out")
    assert(chair.InstanceState == 4 and system.ClaimRecords[id + 1].InstanceState == 4, "still on board after getting out")
    UE.UGameplayStatics.GetPlayerPawn = function() return {K2_GetActorLocation = function() return here end} end
  end
  -- 100 m away: the claim is handed back to the claim system to remove.
  here.X = 11000
  Seats.Tick(1)
  assert(record.InstanceState == 4 and system.PendingList[ID], "claim not removed when far away")
  -- Another map with the same claim system: the old map's claims go.
  here.X = 0
  Seats = Start(nil)
  Seats.Tick(1)
  Settle(Seats)
  UE.UGameplayStatics.GetCurrentLevelName = function() return "SP_OW_P" end
  Seats.Tick(1)
  assert(system.ClaimRecords[ID].InstanceState == 4 and system.PendingList[ID], "the old map's seats stayed")
  -- Seats 0: nothing is added.
  here.X = 0
  Seats = Start("Seats 0")
  Seats.Tick(1)
  Settle(Seats)
  assert(next(system.ClaimRecords) == nil, "claims added although turned off")
  package.loaded["MoreLikeAAA_SeatData"] = nil
  print("OK seats: map seats become the game's claims near the player, prop hidden, no healing or report, removed far away")
end

---------------------------------------------------------------------------------------------
-- 7. Trams: the game's arrival event opens the doors of the tram at that station.
---------------------------------------------------------------------------------------------
do
  local function Part()
    return setmetatable({}, {__index = function(t, k) return function(_, ...) t[k .. "_"] = {...} end end})
  end
  local function Tram(x, speed)
    local t = {ramps = {}, SK_Railtrain_RailwayBus01_Door_A01 = Part(), BodyMesh = {GetCollisionProfileName = function() return "LevelBuilding" end}}
    function t:IsValid() return true end
    function t:GetTransform() return self end
    function t:AddComponentByClass() self.ramps[#self.ramps + 1] = Part() return self.ramps[#self.ramps] end
    for k, v in pairs({CanOpenTheDoor = false, GetSpeed = function() return speed end, GetName = function() return "BP_TramBase_C" end,
      K2_GetActorLocation = function() return {X = x, Y = 0, Z = 0} end}) do t[k] = v end
    return t
  end
  local signY = 450 -- where the station's sign is: right of the track
  local ARRIVE, DEPART = 2, 3
  local trams, listeners
  local function Start(config)
    listeners = {}
    local car = Tram(0, 0) -- a cable car, right at the sign
    car.CanOpenTheDoor = nil
    trams = {car, Tram(500, 900), Tram(1000, 0), Tram(2000, 0)} -- one passing by, the one that arrived, one behind it
    Fresh{
      UE = {
        AActor = {}, APublicTransitActorBase = {StaticClass = function() return "Transit" end},
        ESPGameLuaEvent = {OnStationPuzzleEvent = 77}, ETransitStationPuzzleEventType = {Arrive = ARRIVE, Depart = DEPART},
        UKismetMathLibrary = {InverseTransformLocation = function(_, at) return at end}, UStaticMeshComponent = {StaticClass = function() end},
        ECollisionEnabled = {NoCollision = 0, QueryAndPhysics = 3}, EAttachmentRule = {SnapToTarget = 2}, EComponentMobility = {Movable = 2},
        LoadObject = function(path) return path end, FHitResult = function() end, FTransform = function() end,
        FVector = function(x, y, z) return {X = x, Y = y, Z = z} end, FRotator = function(p, y, r) return {Pitch = p, Yaw = y, Roll = r} end,
        TArray = function() local l = {} return {l = l, Num = function() return #l end, Get = function(_, i) return l[i] end} end,
        UGameplayStatics = {GetAllActorsOfClass = function(_, class, out) assert(class == "Transit") for i, t in ipairs(trams) do out.l[i] = t end end},
      },
      _SP = {
        GetWorld = function() return {} end, LoadManager = Files(config), PathUtil = PathUtil,
        CppEventCenter = {RegisterCppEvent = function(_, event, object, callback) assert(event == 77) listeners[#listeners + 1] = function(p) callback(object, p) end end},
        ModuleManager = {GetSubModule = function() return {GetPuzzleInstance = function(_, id)
          return id == 11113901 and {GetFirstPuzzleObjectLocation = function() return {x = 0, y = signY, z = 0} end} or nil
        end} end},
      },
    }
    local Trams = require("MoreLikeAAA_Trams")
    Trams.Tick()
    Trams.Tick()
  end
  Start("TramSeats 0")
  assert(#listeners == 1, "listening " .. #listeners .. " times")
  listeners[1](1111390100 + DEPART)
  listeners[1](1111390200 + ARRIVE) -- a station far away
  assert(not trams[3].CanOpenTheDoor, "doors opened without an arrival")
  listeners[1](1111390100 + ARRIVE)
  assert(trams[3].CanOpenTheDoor == true and trams[3].StopTime == 5, "doors closed at the station")
  assert(not trams[2].CanOpenTheDoor and not trams[4].CanOpenTheDoor and trams[1].CanOpenTheDoor == nil, "wrong tram opened")
  -- Walkable while open: the doors don't collide, the ramps (hidden, in front of both doorways) do.
  local tram = trams[3]
  local doors, ramps = tram.SK_Railtrain_RailwayBus01_Door_A01, tram.ramps
  assert(doors.K2_SetRelativeRotation_[1].Yaw == 0 and doors.SetCollisionEnabled_[1] == 0, "doors in the way")
  assert(#ramps == 2 and ramps[1].SetCollisionEnabled_[1] == 3 and ramps[2].SetHiddenInGame_[1] == true and ramps[1].K2_AttachToComponent_[1] == doors, "no ramps")
  local place, tilt = ramps[2].K2_SetRelativeLocationAndRotation_[1], ramps[2].K2_SetRelativeLocationAndRotation_[2]
  local s, c, half = math.sin(math.rad(tilt.Roll)), math.cos(math.rad(tilt.Roll)), ramps[2].SetRelativeScale3D_[1].Y * 50
  local edge = {y = place.Y - half * c + 5 * s, z = place.Z + half * s + 5 * c} -- the ramp's upper edge
  assert(place.X == -355 and math.abs(edge.y - 116) < 2 and math.abs(edge.z - 76) < 2, "ramp not at the floor's edge: " .. edge.y .. " " .. edge.z)
  listeners[1](1111390100 + DEPART)
  assert(doors.SetCollisionEnabled_[1] == 3 and ramps[1].SetCollisionEnabled_[1] == 0 and ramps[2].SetCollisionEnabled_[1] == 0, "open after leaving")
  -- A platform on the left: the doors' part is turned around, with its ramps; no new ones.
  signY = -450
  listeners[1](1111390100 + ARRIVE)
  assert(doors.K2_SetRelativeRotation_[1].Yaw == 180 and #tram.ramps == 2, "doors on the wrong side")
  Start("TramDoors 0\nTramSeats 0")
  assert(#listeners == 0, "listening although turned off")

  -- A cable car: the platform is on its right, 40 cm below the floor, and only reaches the front door.
  Start("TramSeats 0")
  local car, frame = Tram(100, 0), nil
  car.CanOpenTheDoor = nil
  local doors = Part()
  car.Sk_SkyRail_Airbus_Door_A01 = doors
  doors.GetSkeletalMeshAsset = function() return "doors" end
  car.BodyMesh.K2_GetComponentToWorld = function() return {TransformPositionNoScale = function(_, p) return p end} end
  local copy = Part()
  local yaw = {}
  copy.GetBoneRotationByName = function(_, bone) return {Pitch = 1, Yaw = 10, Roll = 2} end
  copy.SetBoneRotationByName = function(_, bone, r) assert(r.Pitch == 1 and r.Roll == 2) yaw[bone] = r.Yaw - 10 end
  function car:AddComponentByClass(class) local p = class == "Pose" and copy or Part() if p ~= copy then self.ramps[#self.ramps + 1] = p end return p end
  trams = {trams[2], car}
  UE.UPoseableMeshComponent = {StaticClass = function() return "Pose" end}
  UE.EBoneSpaces, UE.ECollisionChannel = {ComponentSpace = 1}, {ECC_WorldStatic = 0}
  UE.UGameplayStatics.GetWorldDeltaSeconds = function() return 0.5 end
  UE.UKismetSystemLibrary = {
    LineTraceSingle = function(_, from, to) assert(from.Z > -601 and to.Z < -601) return from.Y > 0 and from.X > 0, {Location = {Z = -641}} end,
    K2_SetTimerDelegate = function(d) assert(d[1] == car) frame = d[2] return 9 end,
    K2_ClearTimerHandle = function(_, h) assert(h == 9) frame = nil end,
  }
  for round = 1, 2 do
    listeners[1](1111390100 + ARRIVE)
    assert(frame and doors.SetHiddenInGame_[1] == true and doors.SetCollisionEnabled_[1] == 0 and copy.SetHiddenInGame_[1] == false, "the cable car stayed closed")
    assert(#car.ramps == 4, #car.ramps .. " blocks for four doorways")
    local function Wall(b, x, side) -- fills the doorway from the floor up, nothing of it in the aisle
      local p, size = b.K2_SetRelativeLocationAndRotation_[1], b.SetRelativeScale3D_[1]
      return p.X == x and p.Y * side - size.Y * 50 > 130 and p.Z - size.Z * 50 < -601 and size.X >= 1.39 and b.K2_SetRelativeLocationAndRotation_[2].Roll == 0
    end
    assert(Wall(car.ramps[2], 467, -1) and Wall(car.ramps[3], -418, 1) and Wall(car.ramps[4], -418, -1), "a closed doorway is open")
    local at, tilt, size = car.ramps[1].K2_SetRelativeLocationAndRotation_[1], car.ramps[1].K2_SetRelativeLocationAndRotation_[2], car.ramps[1].SetRelativeScale3D_[1]
    local s, c, half = math.sin(math.rad(tilt.Roll)), math.cos(math.rad(tilt.Roll)), size.Y * 50
    local function Near(a, b) return math.abs(a - b) < 3 end
    assert(at.X == 467 and Near(at.Y - half * c, 131) and Near(at.Z + half * s + 5 * c, -601), "ramp not at the floor")
    assert(Near(at.Y + half * c, 281) and Near(at.Z - half * s + 5 * c, -641), "ramp not on the platform")
    for _ = 1, 4 do frame() end
    assert(yaw.door1_01_l == -78 and yaw.door1_02_l == 78 and yaw.door1_03_l == -78 and yaw.door1_04_l == 78, "panels not folded")
    assert(not yaw.door2_01_l and not yaw.door1_01_r, "a door over the drop opened")
    for _ = 1, 6 do frame() end
    assert(not frame and yaw.door1_01_l == 0 and doors.SetHiddenInGame_[1] == false and doors.SetCollisionEnabled_[1] == 0
      and copy.SetHiddenInGame_[1] == true and Wall(car.ramps[1], 467, 1), "not closed when it leaves")
  end
  UE.UKismetSystemLibrary.LineTraceSingle = function() return false end
  doors.SetHiddenInGame_ = false
  listeners[1](1111390100 + ARRIVE)
  assert(not frame and not doors.SetHiddenInGame_, "opened without a platform")

  -- The interior: a chair on each mount, sittable while on board.
  local function V(x, y, z) return {X = x, Y = y, Z = z} end
  local tram, told, raise
  local function Interior(config)
    told, raise = {}, {}
    tram = {CanOpenTheDoor = false, chairs = {}, IsValid = function() return true end, K2_GetActorLocation = function() return V(1000, 0, 0) end}
    local mounts = {Chair_01 = V(-72, -136, 74), Chair_02 = V(72, -136, 74), Chair_03 = V(-72, 136, 74), Chair_04 = V(72, 136, 74)}
    tram.BodyMesh = {DoesSocketExist = function(_, n) return mounts[n] ~= nil end, GetSocketTransform = function(_, n) return {Translation = mounts[n]} end,
      GetCollisionProfileName = function() return "LevelBuilding" end}
    function tram:AddComponentByClass() self.chairs[#self.chairs + 1] = Part() return self.chairs[#self.chairs] end
    local class = function(name) return {StaticClass = function() return name end} end
    Fresh{
      UE = {
        AActor = {}, APublicTransitActorBase = class("Transit"), UStaticMeshComponent = class("Mesh"),
        TArray = function() local l = {} return {l = l, Num = function() return #l end, Get = function(_, i) return l[i] end} end,
        UGameplayStatics = {
          GetAllActorsOfClass = function(_, _, out) out.l[1] = tram end,
          GetPlayerPawn = function() return {K2_GetActorLocation = function() return V(1300, 0, 0) end} end,
        },
        LoadObject = function() return {GetBoundingBox = function() return {Max = V(67, 36, 108)} end} end,
        EAttachmentRule = {SnapToTarget = 2}, EComponentMobility = {Movable = 2}, ERelativeTransformSpace = {RTS_Component = 2},
        ESPGameLuaEvent = {OnStationPuzzleEvent = 77, OnPublicTransitPlayerVehicleStateChanged = 78},
        FVector = V, FTransform = function() end, FHitResult = function() end,
      },
      _SP = {GetWorld = function() return {} end, LoadManager = Files(config), PathUtil = PathUtil,
        CppEventCenter = {RegisterCppEvent = function(_, event, object, callback) raise[event] = function(p) callback(object, p) end end}},
    }
    package.loaded["MoreLikeAAA_Seats"] = {
      Aboard = function(hull, places) told[#told + 1] = (hull == tram.BodyMesh and "aboard " or "? ") .. #places end,
      Ashore = function() told[#told + 1] = "ashore" end,
    }
    return require("MoreLikeAAA_Trams")
  end
  local Trams = Interior("TramDoors 0")
  for _ = 1, 3 do Trams.Tick(1) end
  assert(#tram.chairs == 4, #tram.chairs .. " chairs on 4 mounts")
  local first, third = tram.chairs[1].K2_SetRelativeLocation_[1], tram.chairs[3].K2_SetRelativeLocation_[1]
  assert(first.X == -72 and first.Y == -100 and third.Y == 100 and first.Z == 74, "chairs in the wall")
  assert(not raise[77], "listening for arrivals although the doors are off")
  raise[78](101)
  raise[78](100)
  assert(table.concat(told, ", ") == "ashore, aboard 4, ashore", "getting in and out: " .. table.concat(told, ", "))
  -- A cable car: ten mounts, already where the chairs go.
  Trams = Interior("TramDoors 0")
  tram.CanOpenTheDoor, tram.Sk_SkyRail_Airbus_Door_A01 = nil, {}
  tram.BodyMesh.DoesSocketExist = function(_, n) local i = tonumber(n:match("^Chair0(%d+)$")) return i ~= nil and i >= 1 and i <= 10 end
  tram.BodyMesh.GetSocketTransform = function(_, n) return {Translation = V(0, n == "Chair010" and -100 or 100, -603)} end
  Trams.Tick(1)
  assert(#tram.chairs == 10 and tram.chairs[1].K2_SetRelativeLocation_[1].Y == 100 and tram.chairs[10].K2_SetRelativeLocation_[1].Y == -100, "cable car chairs")
  Trams = Interior("TramDoors 0\nTramSeats 0")
  Trams.Tick(1)
  assert(#tram.chairs == 0 and not raise[78], "furnished although turned off")
  package.loaded["MoreLikeAAA_Seats"] = nil
  print("OK trams: doors open on arrival, that tram's only; cable cars' where the platform is; chairs on the mounts, sittable while on board")
end

---------------------------------------------------------------------------------------------
-- 8. A party member who dies leaves a ragdoll copy; the real character is only hidden.
---------------------------------------------------------------------------------------------
do
  local healthy, id, montage, made, pawn, limp
  local function V(x, y, z) return {X = x, Y = y, Z = z} end
  local BONE = {thigh_l = V(0, 10, 90), calf_l = V(0, 10, 43), upperarm_l = V(0, 18, 140), upperarm_r = V(0, -18, 140)}
  local function Mesh(asset, bones)
    local m = {asset = asset, shown = true, at = V(0, 0, 0), calls = {}}
    return setmetatable(m, {__index = function(_, k)
      local own = ({
        IsValid = function() return not m.gone end, IsVisible = function() return true end,
        GetSkeletalMeshAsset = function() return m.asset and {GetName = function() return m.asset end} end,
        SetSkeletalMeshAsset = function(_, a) m.asset = a:GetName() end,
        GetBoneIndex = function() return bones and 1 or -1 end, GetAttachSocketName = function() return "hand" end,
        SetHiddenInGame = function(_, on) m.shown = not on end,
        K2_GetComponentToWorld = function() return "transform" end, K2_GetComponentLocation = function() return m.at end,
        GetSocketLocation = function(_, b) return BONE[b] or V(0, 0, 90) end,
        GetNumBones = function() return 1 end, GetBoneName = function() return "pelvis" end,
        IsSimulatingPhysics = function() return m.limp end, SetSimulatePhysics = function(_, on) m.limp = on limp = on and m or limp end,
        GetAnimInstance = function() return {GetCurrentActiveMontage = function() return montage end, Montage_GetPosition = function() return 0.4 end} end,
      })[k]
      return own or type(k) == "string" and k:find("^%u") and function(_, ...) m.calls[k] = {...} end or nil
    end})
  end
  local function Pawn()
    local p = {Mesh = Mesh("SK_Body", true), loc = V(0, 0, 0)}
    p.meshes = {p.Mesh, Mesh("SK_Face", true), Mesh("SK_Sword", false)}
    function p:IsValid() return true end
    function p:K2_GetActorLocation() return self.loc end
    function p:GetVelocity() return V(0, 0, 0) end
    function p:GetActorForwardVector() return V(1, 0, 0) end
    function p:K2_GetComponentsByClass() return {Num = function() return #p.meshes end, Get = function(_, i) return p.meshes[i] end} end
    return p
  end
  local function Start(config)
    healthy, id, montage, made, limp, pawn = true, 1501, nil, {}, nil, Pawn()
    Fresh{
      UE = {
        USkeletalMeshComponent = {StaticClass = function() end}, ASkeletalMeshActor = {StaticClass = function() end},
        USPRoleManagerSystem = {StaticClass = function() end},
        USPGameSystemManager = {Get = function() return {GetGameSystem = function() return {IsValid = function() return true end,
          Sq_IsCurrentCharacterHealthy = function() return healthy end, Ca_GetCurrentCharacterID = function() return id end} end} end},
        UGameplayStatics = {GetPlayerPawn = function() return pawn end},
        ESpawnActorCollisionHandlingMethod = {AlwaysSpawn = 1}, EVisibilityBasedAnimTickOption = {AlwaysTickPoseAndRefreshBones = 0},
        EAttachmentRule = {KeepWorld = 1}, ECollisionEnabled = {QueryAndPhysics = 3}, ECollisionResponse = {ECR_Ignore = 0, ECR_Block = 2},
        ECollisionChannel = {ECC_WorldStatic = 0, ECC_WorldDynamic = 1, ECC_Pawn = 2, ECC_Vehicle = 6, ECC_PhysicsBody = 4},
        FVector = V, LoadObject = function(path) return path end,
      },
      _SP = {
        GetWorld = function() return {SpawnActor = function()
          local a = {SkeletalMeshComponent = Mesh(nil, true), IsValid = function() return true end}
          function a:SetActorHiddenInGame(on) self.shown = not on end
          function a:K2_DestroyActor() self.gone, self.SkeletalMeshComponent.gone = true, true end
          made[#made + 1] = a
          return a
        end} end,
        LoadManager = Files(config), PathUtil = PathUtil,
      },
    }
    return require("MoreLikeAAA_Fallen")
  end
  local function Ticks(F, n) for _ = 1, n do F.Tick(0.1) end end
  local Death = {GetName = function() return "AN_Alf_ShotGun_C_H_NormalDeath_F_Montage" end}
  local function Die(F)
    Ticks(F, 3)
    healthy = false
    Ticks(F, 2) -- the animation starts a moment later
    assert(#made == 0, "copied before the death animation")
    montage = Death
    Ticks(F, 1)
  end
  local F = Start(nil)
  Die(F)
  -- Copies of body, face and sword, hidden at first, playing along.
  assert(#made == 3 and not made[1].shown and pawn.Mesh.shown, "no hidden copy")
  local body, face, sword = made[1].SkeletalMeshComponent, made[2].SkeletalMeshComponent, made[3].SkeletalMeshComponent
  assert(body.asset == "SK_Body" and body.calls.PlayAnimation[1] == Death and body.calls.SetPosition[1] == 0.4, "copy not in the same pose")
  assert(face.calls.SetLeaderPoseComponent[1] == body and face.calls.K2_AttachToComponent[2] == "None", "face doesn't follow")
  assert(not sword.calls.SetLeaderPoseComponent and sword.calls.K2_AttachToComponent[2] == "hand", "sword not in the hand")
  Ticks(F, 3)
  -- It takes the character's place and falls, on the joints of the body its size.
  assert(limp == body and made[1].shown and made[3].shown and not pawn.Mesh.shown and not pawn.meshes[2].shown, "didn't fall")
  assert(body.calls.SetPhysicsAsset[1]:find("/SK_ManDefault_C_Body01_PhysicsAsset%.SK_Man"), "wrong body: " .. body.calls.SetPhysicsAsset[1])
  assert(body.calls.SetCollisionResponseToAllChannels[1] == 0 and body.calls.SetCollisionEnabled[1] == 3
    and body.calls.SetCollisionResponseToChannel[1] == 4, "the body is in the way before the next one takes over")
  assert(body.calls.SetAllPhysicsLinearVelocity[1].X < -100, "not thrown back")
  -- The next one takes over: it stays there. The fallen one is back: it goes, and they show again.
  local fallen = pawn
  pawn, healthy, id, montage = Pawn(), true, 1502, nil
  Ticks(F, 60)
  assert(not made[1].gone, "the body vanished at the switch")
  assert(body.calls.SetCollisionResponseToChannel[1] == 6 and body.calls.SetCollisionResponseToChannel[2] == 2, "the body can't be pushed")
  pawn, id = fallen, 1501
  Ticks(F, 1)
  assert(made[1].gone and made[2].gone and made[3].gone and fallen.Mesh.shown and fallen.meshes[3].shown, "still lying there though back")
  -- Far away it goes too.
  F = Start(nil)
  Die(F)
  Ticks(F, 3)
  pawn, healthy, id = Pawn(), true, 1502
  Ticks(F, 40)
  pawn.loc = V(3000, 0, 0)
  Ticks(F, 6)
  assert(made[1].gone and #made == 3, "still there 30 m away")
  -- An error: the character shows again and the game's own death goes on.
  F = Start(nil)
  Die(F)
  UE.LoadObject = function() error("no asset") end
  Ticks(F, 3)
  assert(made[1].gone and pawn.Mesh.shown, "left invisible after an error")
  F = Start("RagdollParty 0")
  Ticks(F, 3)
  healthy, montage = false, Death
  Ticks(F, 5)
  assert(#made == 0, "ragdoll although turned off")
  print("OK fallen party members: a copy in the same pose falls and stays, out of the fight's way, until they are back or far away")
end

---------------------------------------------------------------------------------------------
-- 9. Debug logs: off, nothing is kept or written; on, one small file per topic in %TEMP%.
---------------------------------------------------------------------------------------------
do
  Fresh{UE = {}, _SP = {}}
  local Config = require("MoreLikeAAA_Config")
  Config.Log("Test.txt", "event")
  assert(Log("Test.txt") == nil, "a log was written although logs are off")
  Logging = true
  Fresh{UE = {}, _SP = {}}
  Config = require("MoreLikeAAA_Config")
  for i = 1, 500 do Config.Log("Test.txt", "event " .. i .. string.rep("x", i == 500 and 5000 or 0)) end
  local text = Log("Test.txt") or ""
  assert(text:match("^event 421\r\n") and text:match("event 500x+\r\n$") and #text < 2000, "log keeps more than its last 80 short lines: " .. #text)
  -- Lines that keep coming (one every 30 frames here) are still written, every 1200 frames.
  local before = Writes
  for frame = 1, 1250 do
    if frame % 30 == 0 then Config.Log("Test.txt", "busy") end
    Config.Flush()
  end
  assert(Writes - before == 1, "busy log written " .. Writes - before .. " times in 1250 frames")
  -- No os.getenv in the game's Lua: the temp folder comes from the user's profile instead.
  local getenv, profile = os.getenv, Temp:match("^(%a:/Users/[^/]+)/AppData/Local/Temp$")
  Fresh{UE = {UKismetSystemLibrary = {GetPlatformUserDir = function() return (profile or "C:/Users/x"):gsub("/", "\\") .. "\\Documents\\" end}}, _SP = {}}
  os.getenv = nil
  require("MoreLikeAAA_Config").Log("Fallback.txt", "x")
  local fallback = Log("Fallback.txt")
  os.getenv = getenv
  assert(not profile or fallback == "x\r\n", "no log without os.getenv")
  Logging = false
end
assert(#Faults == 0, "files the mod must not write: " .. table.concat(Faults, "; "))
print("OK debug logs: off, no file is opened and nothing is timed; on, %TEMP%\\MoreLikeAAA_<name>, last 80 lines, written in quiet moments")
print(Shipped and "NOTE: THIS BUILD HAS ITS DEBUG LOGS ON (LOGGING in src\\MoreLikeAAA_Config.lua)" or "OK this build has its debug logs off")
