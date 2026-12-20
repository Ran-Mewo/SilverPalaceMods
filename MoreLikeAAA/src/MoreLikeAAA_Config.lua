-- MoreLikeAAA shared parts: settings and the hook the wrappers use.
-- Settings: <game>\SilverPalace\Saved\MoreLikeAAA.txt, created with the defaults below on first
-- start. Read once per game start.
local M = {}

M.FILE = "MoreLikeAAA.txt"
M.DEFAULTS = [[
# MoreLikeAAA settings. "Name value"; text after # is ignored. Restart the game after editing.
# Delete this file to get the defaults back on the next start.

# Interaction prompt ("F | Sit"): 1 = bottom-right corner, right above the control hints, moving
# up and down with them; 0 = where the game puts it (middle of the screen).
PromptInCorner 1
# Size of the prompt (1 = the game's size).
PromptScale 0.85
# Space between the prompt and the topmost hint below it, in UI units.
PromptGap 12
# Space between the prompt's frame and the right screen edge, in UI units. The frame fades out at
# that end; at 60 its visible end lines up with the hints. Smaller = further right.
PromptRight 60

# Control hints in the bottom-right corner to hide. Names you can use:
#   Jump Dash WalkRun FunctionWheel SummonMount Grab Inspect
# Context hints (vault, dismount, drift, exit inspect...) always stay.
HideHints Jump Dash WalkRun FunctionWheel SummonMount

# NPC knockdown: ride into a town NPC and they are thrown and fall over (ragdoll), then get back
# up once you are out of sight. 1 = on, 0 = off.
Ragdolls 1
# Which NPC kinds: SceneNPCActor = townspeople standing around, PatrolNPC = people walking routes
# (maids, enforcers). The walking crowd can't fall: those are not real characters.
RagdollWho PatrolNPC SceneNPCActor
# Slowest horse speed that knocks people down, in cm/s (a trot is roughly 400, a gallop 1000+).
RagdollMinSpeed 400
# How hard they are thrown: 1 = at the horse's speed.
RagdollForce 0.7
# They get up once you are this many meters away (or after 2 minutes). No limit on how many lie there.
RagdollRecoverDistance 25
]]

local function Parse(text)
  local values = {}
  for line in text:gmatch("[^\r\n]+") do
    local words = {}
    for word in line:gsub("#.*", ""):gmatch("%S+") do
      words[#words + 1] = word
    end
    if #words > 0 then
      values[table.remove(words, 1)] = words
    end
  end
  return values
end

local defaults = Parse(M.DEFAULTS)
local values       -- the file's settings, read (or the file created) on first use
local numbers = {} -- name -> number, once asked for

-- All words after the name: a list, possibly empty. Names missing in the file give the default.
function M.List(name)
  if not values then
    local ok, text = pcall(function()
      local Files, Saved = _SP.LoadManager, _SP.PathUtil.DirectoryType.Saved
      local text = Files:LoadFileToString(M.FILE, "MoreLikeAAA", Saved)
      if type(text) == "string" and text ~= "" then
        return text
      end
      Files:SaveStringToFile(M.FILE, M.DEFAULTS, Saved)
    end)
    values = setmetatable(Parse(ok and text or ""), {__index = defaults})
  end
  return values[name] or {}
end

function M.Number(name)
  local n = numbers[name]
  if not n then
    n = tonumber(M.List(name)[1]) or tonumber(defaults[name][1])
    numbers[name] = n
  end
  return n
end

function M.Flag(name)
  return M.Number(name) ~= 0
end

-- Hooks a game function: ours(self, firstArgument) runs after it and can never break it; the
-- game's results pass through untouched. (No tables or closures per call: hooks run every frame.)
local function Finish(ours, self, first, ...)
  pcall(ours, self, first)
  return ...
end

function M.After(C, name, ours)
  local original = C[name]
  C[name] = function(self, first, ...)
    return Finish(ours, self, first, original(self, first, ...))
  end
end

return M
