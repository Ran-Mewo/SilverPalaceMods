-- ClarityFix: sharper image and fewer stutters without editing Engine.ini.
--
-- Wraps the game's GraphicsSettingSystem. Every time the game applies graphics settings (start-up,
-- any change in the settings menu, every map load) it re-applies the console variables listed in
-- <game>\SilverPalace\Saved\ClarityFix.txt, through the game's own ProcessCVarCommand.
-- The file is created with the defaults below on first start, and gets the ones added by later
-- versions (unless it names them, commented out or not); edit it to tune, then change any
-- graphics setting or travel to another map (or restart) to apply.

local C = require("ClarityFix_GraphicsSettingSystem_Orig")

local FILE = "ClarityFix.txt"
local DEFAULTS = [[
# ClarityFix: one console command per line; text after # is ignored.
# Applied at start-up, after any graphics setting change and after every map load.
# Put a # in front of a line to leave that setting to the game (a deleted line comes back).
# Delete this file to get the defaults back on the next start.

# No depth-of-field blur on distant scenery (also removes it from cutscenes; photo mode keeps its own).
r.DepthOfFieldQuality 0
# No chromatic aberration (colour fringing towards the screen edges).
r.SceneColorFringeQuality 0
# No film grain.
r.FilmGrain 0
# DLSS Ray Reconstruction (NVIDIA RTX with DLSS on): cleaner ray traced lighting and reflections. Costs some FPS; 0 = off.
r.NGX.DLSS.DenoiserMode 1
# Its AI model, which then also does the upscaling and anti-aliasing: 5 = preset E, least flicker; 4 = D; 0 = NVIDIA's default.
r.NGX.DLSSRR.Preset 5
# Fewer stutters: prepare shaders while things load, not when they are first drawn (0 = as in the game)...
r.PSOPrecaching 1
# ...keep them in memory until then...
r.PSOPrecache.KeepInMemoryUntilUsed 1
# ...and throw unused ones away after this many seconds (the game: 60).
r.pso.evictiontime 1800

# Optional extras, remove the # to use (a removed line keeps its value until the game restarts):
# Sharpening after DLSS/TAA. 0 = off, 0.3 subtle, 1 strong (too much gives halos).
# r.Tonemapper.Sharpen 0.3
# Texture sharpness with DLSS: -0.3 = the game's; lower = sharper but may shimmer, 0 = softer.
# r.ViewTextureMipBias.Offset -0.3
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

-- The commands in the file, with the defaults it doesn't name added to it; without a file, the
-- defaults (and the file is created).
local function Load()
  local ok, text = pcall(function()
    local Files, Saved = _SP.LoadManager, _SP.PathUtil.DirectoryType.Saved
    local text = Files:LoadFileToString(FILE, "ClarityFix", Saved)
    if type(text) == "string" and text ~= "" then
      local added = ""
      for block, name in DEFAULTS:gmatch("(#[^\n]*\n(%a%S+)[^\n]*\n)") do
        if not text:find(name, 1, true) then
          added = added .. block
        end
      end
      if added ~= "" then
        text = text:gsub("%s*$", "") .. "\n\n" .. added
        Files:SaveStringToFile(FILE, text, Saved)
      end
      return text
    end
    Files:SaveStringToFile(FILE, DEFAULTS, Saved)
  end)
  return Commands(ok and text or DEFAULTS)
end

-- Debug log, off by default: set LOGGING to true and rebuild (build.ps1 -Install). Each time the
-- commands are applied, %TEMP%\ClarityFix.txt is rewritten whole with every value before and after,
-- and whether Ray Reconstruction runs.
local LOGGING = false
local WATCH = {"r.NGX.DLSS.Enable", "r.NGX.DLSS.BuiltInDenoiserOverride", "r.NGX.DLSSRR.Preset", "r.ScreenPercentage", "r.AntiAliasingMethod",
  "r.RayTracing.EnableInGame", "r.Lumen.HardwareRayTracing", "r.Lumen.HardwareRayTracing.LightingMode", "r.Lumen.Reflections.HardwareRayTracing",
  "r.Lumen.Reflections.MaxRoughnessToTrace", "r.Lumen.Reflections.MaxRayIntensity", "r.Lumen.ScreenProbeGather.MaxRayIntensity",
  "r.Lumen.ScreenProbeGather.DownsampleFactor", "r.Lumen.ScreenProbeGather.Temporal", "r.Lumen.ReSTIRGather", "r.MegaLights.EnableForProject", "r.MegaLights.Allowed",
  "r.Shadow.Denoiser", "r.BloomQuality"}

local function Value(call, ...)
  local ok, value = pcall(call, ...)
  return ok and tostring(value) or "?"
end

local function CVar(name)
  return Value(function() return UE.USPFunctionLibrary.GetCVar_CPP(name) end)
end

local function Temp()
  local ok, temp = pcall(os.getenv, "TEMP")
  if not (ok and temp) then -- (the game's Lua may lack os.getenv: the Windows default)
    temp = UE.UKismetSystemLibrary.GetPlatformUserDir():gsub("\\", "/"):match("^(%a:/Users/[^/]+)/") .. "/AppData/Local/Temp"
  end
  return temp
end

local function WriteLog(lines)
  pcall(function()
    for _, name in ipairs({"IsDLSSRRSupported", "QueryDLSSRRSupport", "IsDLSSRREnabled", "IsDLSSEnabled"}) do
      lines[#lines + 1] = name .. " = " .. Value(function() return UE.UDLSSLibrary[name]() end)
    end
    for _, name in ipairs(WATCH) do
      lines[#lines + 1] = name .. " = " .. CVar(name)
    end
    local f = io.open(Temp() .. "/ClarityFix.txt", "wb")
    f:write(table.concat(lines, "\r\n"), "\r\n")
    f:close()
  end)
end

-- The stutter log, also only with LOGGING: %TEMP%\ClarityFix_Stutter.txt, new at each start. A line
-- for every long frame, and one a minute with the frame rate, the slowest 1% and the time lost.
-- Measure-Stutter.ps1 puts it next to what the PC did at those moments.
local function StartStutterLog()
  local path, lines, left, unsaved = Temp() .. "/ClarityFix_Stutter.txt", {}, 5000, 0
  local usual, times, long, lost, clock, last = 16, {}, 0, 0, 0, os.clock()
  local memory = collectgarbage("count")
  local mode = "wb"

  local function Add(text)
    if left > 0 then
      left = left - 1
      lines[#lines + 1] = os.date("%H:%M:%S ") .. text .. "\r\n"
    end
  end
  local function Shaders()
    local stats = UE.UPSOCompileExt.Get():GetPSOCompileStats()
    return stats.TotalActiveTasks + stats.TotalWaitingTasks
  end
  local function Where()
    local _, _, at, _, riding, fighting = _SP.PerfSightSystem:GetCharacterState()
    return string.format("%s at %.0f %.0f %.0f", fighting and "fighting" or riding and "riding" or "on foot", at.X, at.Y, at.Z)
  end

  _SP.LuaCoreTicker:RegisterLuaCoreTick_FastTick({}, function()
    local at, now = os.clock(), collectgarbage("count") -- (the game's own time step stops at 400 ms)
    local dt = at - last
    local ms = dt * 1000
    last = at
    times[#times + 1] = ms
    if ms > 40 and ms > 2 * usual then
      long, lost = long + 1, lost + ms - usual
      Add(string.format("STUTTER %.0f ms (usually %.0f), %s, scripts' memory %+.0f KB, shaders waiting %s",
        ms, usual, Value(Where), now - memory, Value(Shaders)))
    end
    usual, memory = usual + (math.min(ms, 2 * usual) - usual) * 0.05, now
    clock, unsaved = clock + dt, unsaved + dt
    if clock >= 60 then
      table.sort(times)
      Add(string.format("MINUTE %.0f fps, slowest 1%% %.0f fps, %d stutters, %.0f ms lost", #times / clock,
        1000 / times[math.ceil(#times * 0.99)], long, lost))
      times, long, lost, clock = {}, 0, 0, 0
    end
    if unsaved > 5 and #lines > 0 then
      local f = io.open(path, mode)
      mode = "ab"
      f:write(table.concat(lines))
      f:close()
      lines, unsaved = {}, 0
    end
  end)
end
if LOGGING then
  local original = C.OnPostInitialize
  C.OnPostInitialize = function(self, ...)
    pcall(StartStutterLog)
    return original(self, ...)
  end
end

-- Runs after the game's function and can never break it; the game's results pass through.
local function Apply(self, ...)
  local lines = LOGGING and {}
  for _, cmd in ipairs(Load()) do
    local name = cmd:match("^%S+")
    local before = lines and CVar(name)
    pcall(self.ProcessCVarCommand, self, cmd)
    pcall(UE.USPFunctionLibrary.SetCVar_CPP, cmd) -- (also sets those the console may not change)
    if lines then
      lines[#lines + 1] = cmd .. ": " .. before .. " -> " .. CVar(name)
    end
  end
  if lines then
    WriteLog(lines)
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
