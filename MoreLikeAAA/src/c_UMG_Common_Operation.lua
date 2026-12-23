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

-- Runs a module's tick. With logs on, frames that take much longer than those before are logged in
-- Stutter.txt, with what each module took of them.
local Run = function(_, tick, ...) tick(...) end
local Stutter = function() end
if Config.LOGGING then
  local usual, took = nil, {}
  Run = function(name, tick, ...)
    local started = os.clock()
    tick(...)
    local ms = math.floor((os.clock() - started) * 1000 + 0.5)
    if ms > 0 then
      took[#took + 1] = name .. " " .. ms
    end
  end
  Stutter = function(dt) -- dt = since the last tick (the game ticks its scripts every few frames)
    usual = usual or dt
    if dt > 0.03 and dt > 2 * usual then
      Config.Log("Stutter.txt", string.format("%s: %.0f ms between two ticks (usually %.0f), this mod's scripts: %s", os.date("%H:%M:%S"), dt * 1000,
        usual * 1000, #took > 0 and table.concat(took, ", ") or "nothing"))
    end
    usual, took = usual + (dt - usual) * 0.05, {}
  end
end

Config.After(C, "OnCoreTick", function(self, DeltaTime)
  Stutter(DeltaTime)
  local roles = self.RoleManagerModule
  Run("Ragdoll", Ragdoll.Tick, DeltaTime, self.bInRide and "horse" or roles and roles:GetCurrentCharacterID() == MORGANE and "wheelchair" or nil)
  Run("Fallen", Fallen.Tick, DeltaTime)
  Run("Prompt", Prompt.Tick)
  Run("Seats", Seats.Tick, DeltaTime, self.bInRide)
  Run("Trams", Trams.Tick, DeltaTime)
  if Config.LOGGING then
    Run("writing logs", Config.Flush)
  end
end)

return C
