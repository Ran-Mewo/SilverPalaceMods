-- Offline test: runs the game's real (compiled) GraphicsSettingSystem through the wrapper against
-- stand-ins for the engine, and checks which console commands reach the engine and when.
--   luarun test.lua <dir holding g_GraphicsSettingSystem.luac + ClarityFix_GraphicsSettingSystem_Orig.luac>
local dir = assert(arg[1], "usage: test.lua <script dir>")
package.path = dir .. "/?.luac"

-- Modules the game script requires by path.
package.preload["Global/GlobalSystem/GameSettingSystem/GraphicsSettingConst"] = function()
  return {GPU_TIER_ROW_ID = {}, ScalabilityCommands = {"r.MotionBlurQuality", "r.Lumen.Reflections.HardwareRayTracing"}}
end
for _, name in ipairs({"Global/GlobalSystem/GameSettingSystem/GraphicsRayTracingUtil",
  "Global/GlobalSystem/GameSettingSystem/GraphicsHTTPDeviceUtil",
  "Global/GlobalSystem/GameSettingSystem/GraphicsTrackUtil", "Util/Json/dkjson"}) do
  package.preload[name] = function() return {} end
end

local Exec, SetCVar, Saved = {}, {}, {}
local FileText = ""
local function noop() end
UE = {
  UKismetSystemLibrary = {ExecuteConsoleCommand = function(world, cmd) Exec[#Exec + 1] = cmd end},
  USPFunctionLibrary = {SetCVar_CPP = function(cmd) SetCVar[#SetCVar + 1] = cmd end},
}
_SP = {
  MakeClass = function() return {} end,
  DataManager = {DataEnumTypeConfig = {ESettingID = {}, ESubSystemType = {}}},
  Logger = {Log = noop, LogWarn = noop, LogError = noop},
  GetWorld = function() return "world" end,
  PathUtil = {DirectoryType = {Saved = 2}},
  LoadManager = {
    LoadFileToString = function(_, path, tag, where) assert(path == "ClarityFix.txt" and where == 2) return FileText end,
    SaveStringToFile = function(_, path, text, where)
      assert(path == "ClarityFix.txt" and where == 2)
      Saved[#Saved + 1] = text
      FileText = text
    end,
  },
  GameSettingSystem = {
    RegisterGameSettingCalOptionDelegate = noop, RegisterGameSettingChangedDelegate = noop,
    GetSettingSubVersion = noop, HasInitialized = function() return false end,
  },
  VersionUpdateManager = {RegisterOnVersionUpdateFinished = noop},
  SceneManager = {OnMainLevelSwitchStateChange = {Register = noop}, CurrentSwitcher = {LoadingInfo = {}}},
}

local C = require("g_GraphicsSettingSystem")
local S = setmetatable({}, {__index = C})
local function check(label, want)
  local got = table.concat(Exec, "|")
  assert(got == table.concat(want, "|"), label .. ": got " .. got)
  Exec = {}
end

local DEFAULTS = {"r.DepthOfFieldQuality 0", "r.SceneColorFringeQuality 0", "r.FilmGrain 0"}

-- 1. Start-up without a file: writes the default file, applies the defaults.
S:OnPostInitialize()
assert(#Saved == 1, "default file not written")
check("start-up", DEFAULTS)

-- 2. Settings menu: the game's own work runs (here: settings disabled, it returns early), then ours.
S.DisableSetting = true
S:OnSettingChanged({})
check("setting change", DEFAULTS)

-- 3. Edited file: comments, blanks, CRLF and inline comments; scalability commands use SetCVar_CPP.
FileText = "# mine\r\n\r\n  r.Tonemapper.Sharpen 0.8   # stronger\r\nr.MotionBlurQuality 0\r\n"
S:OnEnterMainLevel()
check("map load", {"r.Tonemapper.Sharpen 0.8"})
assert(SetCVar[1] == "r.MotionBlurQuality 0", "scalability command not routed through SetCVar_CPP")
assert(#Saved == 1, "an existing file must not be overwritten")

-- 4. A failing file read never stops the defaults.
_SP.LoadManager.LoadFileToString = function() error("io") end
S:OnEnterMainLevel()
check("read error", DEFAULTS)

print("OK: ClarityFix applies " .. #DEFAULTS .. " default commands at start-up, on setting changes and map loads")
