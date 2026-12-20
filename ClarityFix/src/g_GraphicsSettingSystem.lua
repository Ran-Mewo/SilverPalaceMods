-- ClarityFix: sharper image without editing Engine.ini.
--
-- Wraps the game's GraphicsSettingSystem. Every time the game applies graphics settings (start-up,
-- any change in the settings menu, every map load) it re-applies the console variables listed in
-- <game>\SilverPalace\Saved\ClarityFix.txt, through the game's own ProcessCVarCommand.
-- The file is created with the defaults below on first start; edit it to tune, then change any
-- graphics setting or travel to another map (or restart) to apply.

local C = require("ClarityFix_GraphicsSettingSystem_Orig")

local FILE = "ClarityFix.txt"
local DEFAULTS = [[
# ClarityFix: one console command per line; text after # is ignored.
# Applied at start-up, after any graphics setting change and after every map load.
# Delete this file to get the defaults back on the next start.

# No depth-of-field blur on distant scenery (also removes it from cutscenes; photo mode keeps its own).
r.DepthOfFieldQuality 0
# No chromatic aberration (colour fringing towards the screen edges).
r.SceneColorFringeQuality 0
# No film grain.
r.FilmGrain 0

# Optional extras, remove the # to use (a removed line keeps its value until the game restarts):
# Sharpening after DLSS/TAA. 0 = off, 0.3 subtle, 1 strong (too much gives halos).
# r.Tonemapper.Sharpen 0.3
# r.MotionBlurQuality 0
# r.VolumetricFog.GridPixelSize 8
]]

local function Commands(text)
  local list = {}
  for line in text:gmatch("[^\r\n]+") do
    local cmd = line:gsub("#.*", ""):match("^%s*(.-)%s*$")
    if cmd ~= "" then
      list[#list + 1] = cmd
    end
  end
  return list
end

-- The commands in the file; without a file, the defaults (and the file is created).
local function Load()
  local ok, text = pcall(function()
    local Files, Saved = _SP.LoadManager, _SP.PathUtil.DirectoryType.Saved
    local text = Files:LoadFileToString(FILE, "ClarityFix", Saved)
    if type(text) == "string" and text ~= "" then
      return text
    end
    Files:SaveStringToFile(FILE, DEFAULTS, Saved)
  end)
  return Commands(ok and text or DEFAULTS)
end

-- Runs after the game's function and can never break it; the game's results pass through.
local function Apply(self, ...)
  for _, cmd in ipairs(Load()) do
    pcall(self.ProcessCVarCommand, self, cmd)
  end
  return ...
end

for _, name in ipairs({
  "OnPostInitialize", -- start-up
  "OnSettingChanged", -- settings menu, and the saved settings replayed at start-up
  "OnEnterMainLevel", -- map loads (the game applies per-map cvars here)
}) do
  local original = C[name]
  C[name] = function(self, ...)
    return Apply(self, original(self, ...))
  end
end

return C
