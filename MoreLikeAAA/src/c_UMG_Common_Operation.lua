-- MoreLikeAAA: hides the always-available control hints (bottom-right corner) listed in
-- HideHints in MoreLikeAAA.txt. Context hints (vault, dismount, drift, exit inspect...) stay.
--
-- The hint column shows, per movement state, a list of entry IDs from the game's
-- OperationTable; some list items are "check functions" that return entry IDs on the fly
-- (jump vs vault, dash, walk vs run). Both are filtered here, so the game's own layout code
-- still sees a gap-free list.
--
-- This widget is also the mod's clock: it runs every frame and knows whether you ride, so it
-- ticks the ragdolls, the seats, the tram doors and the debug-log writer, and it tells the interaction
-- prompt (which sits above the hints) how many hint rows show.
local C = require("MoreLikeAAA_Operation_Orig")
local Config = require("MoreLikeAAA_Config")
local Prompt = require("MoreLikeAAA_Prompt")
local Ragdoll = require("MoreLikeAAA_Ragdoll")
local Fallen = require("MoreLikeAAA_Fallen")
local Seats = require("MoreLikeAAA_Seats")
local Trams = require("MoreLikeAAA_Trams")

local MORGANE = 1507 -- character ID: she can't ride, her wheelchair is her horse

-- Hint name -> OperationEntryTable IDs (on foot; riding/flying hints are separate entries).
local HINTS = {
  Jump = {19},          -- 32 CheckJumpType gives 19 Jump, or 31 Vault/Climb (kept)
  Dash = {7},           -- 30 CheckCanSprint
  WalkRun = {8, 9},     -- 23 CheckWalkOrRun
  FunctionWheel = {12},
  SummonMount = {5},
  Grab = {6},
  Inspect = {4},
}

local hidden -- entry ID -> true, from HideHints on first use

-- The list without the hidden entries: the list itself when none of them is in it.
local function Without(list)
  if not hidden then
    hidden = {}
    for _, name in ipairs(Config.List("HideHints")) do
      for _, id in ipairs(HINTS[name] or {}) do
        hidden[id] = true
      end
    end
  end
  local kept
  for i, id in ipairs(list) do
    if hidden[id] then
      kept = kept or {table.unpack(list, 1, i - 1)}
    elseif kept then
      kept[#kept + 1] = id
    end
  end
  return kept or list
end

-- Fixed lists: after the game reads its tables, keep filtered copies (the tables are shared).
Config.After(C, "InitConfig", function(self)
  for operationType, list in pairs(self.OperationTypeMap) do
    self.OperationTypeMap[operationType] = Without(list)
  end
end)

-- Check functions (CheckJumpType, CheckCanSprint, CheckWalkOrRun...) return entry ID lists; the
-- game calls them every frame.
local function Filter(list, ...)
  if type(list) == "table" then
    list = Without(list)
  end
  return list, ...
end
for name, check in pairs(C) do
  if type(name) == "string" and name:find("^Check") and name ~= "CheckOperationType" and type(check) == "function" then
    C[name] = function(self, ...)
      return Filter(check(self, ...))
    end
  end
end

-- The interaction prompt follows the hint rows.
local function Rows(shown)
  return function(self)
    Prompt.Hints(self.WidgetBP, math.min(#(self.CurOperationList or {}), self.MaxOperationCount or 7), shown)
  end
end
Config.After(C, "UpdateOperation", Rows())
Config.After(C, "OnShow", Rows(true))
Config.After(C, "OnHidden", Rows(false))

Config.After(C, "OnCoreTick", function(self, DeltaTime)
  local roles = self.RoleManagerModule
  Ragdoll.Tick(DeltaTime, self.bInRide and "horse" or roles and roles:GetCurrentCharacterID() == MORGANE and "wheelchair" or nil)
  Fallen.Tick(DeltaTime)
  Prompt.Tick()
  Seats.Tick(DeltaTime)
  Trams.Tick(DeltaTime)
  if Config.LOGGING then
    Config.Flush()
  end
end)

return C
