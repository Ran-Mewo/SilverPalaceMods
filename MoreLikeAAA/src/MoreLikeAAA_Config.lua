-- MoreLikeAAA shared parts: settings, debug logs (off), and the hook the wrappers use.
-- Settings: <game>\SilverPalace\Saved\MoreLikeAAA.txt, created with the defaults below on first
-- start. Read once per game start.
local M = {}

M.FILE = "MoreLikeAAA.txt"
M.DEFAULTS = [[
# MoreLikeAAA settings. "Name value"; text after # is ignored. Restart the game after editing.
# Delete this file to get the defaults back on the next start.

# Floating quest and objective markers in the 3D view (icon + distance): 1 = hidden, 0 = shown,
# as in the game. The minimap, the big map and the quest tracker always show them.
HideMarkers 1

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
# 0 = hide none (all the game's hints show). Context hints (vault, dismount, drift, exit
# inspect...) always stay.
HideHints Jump Dash WalkRun FunctionWheel SummonMount

# NPC knockdown: ride into a town NPC, on a horse or in Morgane's wheelchair, and they are thrown
# and fall over (ragdoll), then get back up once you are out of sight. 1 = on, 0 = off.
Ragdolls 1
# Which NPC kinds: SceneNPCActor = townspeople standing around, PatrolNPC = people walking routes
# (maids, enforcers). The walking crowd can't fall: those are not real characters.
RagdollWho PatrolNPC SceneNPCActor
# Slowest speed that knocks people down, in cm/s (a trot is roughly 400, a gallop 1000+).
RagdollMinSpeed 400
# How hard they are thrown: 1 = at the horse's speed.
RagdollForce 0.7
# They get up once you are this many meters away (or after 2 minutes). No limit on how many lie there.
RagdollRecoverDistance 25

# Party members who fall in a fight drop as a ragdoll and stay on the field until they are back or
# you are RagdollRecoverDistance away. 1 = on, 0 = the game's death animation, then they vanish.
RagdollParty 1

# Benches, chairs, stools and sofas: 1 = all of them can be sat on, like the game's own benches;
# 0 = only the game's own.
Seats 1

# Tram and cable car doors: 1 = they open at stations, so you can get in and out; 0 = always closed, as in the game.
TramDoors 1

# Seats in trams and cable cars: 1 = chairs you can sit on while riding along (needs Seats 1 too); 0 = empty, as in
# the game.
TramSeats 1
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

-- Each setting's lines in DEFAULTS: the comment right above it and the setting itself.
local function Blocks(text)
  local blocks, pending = {}, {}
  for line in (text .. "\n"):gmatch("(.-)\r?\n") do
    local name = line:gsub("#.*", ""):match("^%s*(%S+)")
    if name then
      pending[#pending + 1] = line
      blocks[#blocks + 1] = {name = name, text = table.concat(pending, "\n")}
      pending = {}
    elseif line:match("^%s*$") then
      pending = {}
    else
      pending[#pending + 1] = line
    end
  end
  return blocks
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
        -- A file from an older version: settings added since then go at its end, with their
        -- comments, so they can be found; everything already in it stays as it is.
        local have, added = Parse(text), {}
        for _, block in ipairs(Blocks(M.DEFAULTS)) do
          if not have[block.name] then
            added[#added + 1] = block.text
          end
        end
        if #added > 0 then
          text = text:gsub("%s*$", "") .. "\n\n" .. table.concat(added, "\n\n") .. "\n"
          Files:SaveStringToFile(M.FILE, text, Saved)
        end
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

-- Debug logs. Off: nothing is written or measured. To turn them on, set LOGGING to true and
-- rebuild (build.ps1 -Install). They are then %TEMP%\MoreLikeAAA_<file>, one fixed file per
-- topic, holding its last LINES lines; a file is rewritten whole, so logs never pile up or grow.
-- (Plain Lua file writing: the game's own writer silently writes nothing outside the game
-- folder.) A write takes a third of a millisecond and now and then over ten, so lines are kept in
-- memory and written by M.Flush (called every frame while logs are on).
M.LOGGING = false
local LINES, WIDTH = 80, 400   -- 32 KB per log at most
local QUIET, LATEST = 60, 1200 -- frames without a new line before logs are written; frames a line waits at most
local logs = {}                -- file -> its lines
local unsaved = {}             -- files with lines not written yet
local quiet, waited = 0, 0     -- frames since the last line, and since the first one not written
local temp                     -- the OS temp folder; false = none found, nothing is written

local function Env(name)
  local ok, value = pcall(function() return os.getenv(name) end)
  return ok and type(value) == "string" and value ~= "" and value or nil
end

-- %TEMP%, else (the game's Lua may have no os.getenv) the Windows default below the user's
-- profile, taken from the Documents folder the engine reports.
local function TempFolder()
  local dir = Env("TEMP") or Env("TMP")
  if not dir then
    local docs = UE.UKismetSystemLibrary.GetPlatformUserDir()
    local profile = docs:gsub("\\", "/"):match("^(%a:/Users/[^/]+)/")
    dir = profile and profile .. "/AppData/Local/Temp"
  end
  return dir and dir:gsub("[/\\]+$", "")
end

-- Adds a line to a log, if logs are on.
function M.Log(file, line)
  if not M.LOGGING then
    return
  end
  local lines = logs[file] or {}
  logs[file] = lines
  lines[#lines + 1] = tostring(line):sub(1, WIDTH)
  if #lines > LINES then
    table.remove(lines, 1)
  end
  unsaved[file], quiet = true, 0
end

-- Writes the logs that changed once nothing was logged for a moment (so not in the frame
-- something happens, and a burst of lines is one write), or a line waited long enough. Never fails.
function M.Flush()
  if next(unsaved) == nil then
    return
  end
  quiet, waited = quiet + 1, waited + 1
  if quiet < QUIET and waited < LATEST then
    return
  end
  local files = unsaved
  unsaved, waited = {}, 0
  pcall(function()
    if temp == nil then
      local ok, dir = pcall(TempFolder)
      temp = ok and dir or false
    end
    for file in pairs(temp and files or {}) do
      local f = io.open(temp .. "/MoreLikeAAA_" .. file, "wb")
      if f then
        f:write(table.concat(logs[file], "\r\n"), "\r\n")
        f:close()
      end
    end
  end)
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
