# ClarityFix

Sharper image for Silver Palace as a pak mod (no Engine.ini edits). Re-applies a list of console
variables whenever the game applies its graphics settings: at start-up, after any change in the
settings menu, and after every map load (when the game applies its own per-map cvars).

Defaults (in `<game>\SilverPalace\Saved\ClarityFix.txt`, created on first start):

| cvar | why |
|---|---|
| `r.DepthOfFieldQuality 0` | no depth-of-field blur on distant scenery (cutscenes lose it too; photo mode keeps its own) |
| `r.SceneColorFringeQuality 0` | no chromatic aberration |
| `r.FilmGrain 0` | no film grain |
| `r.NGX.DLSS.DenoiserMode 1` | DLSS Ray Reconstruction, built into the game but with no option for it: cleaner ray traced lighting and reflections. Needs an NVIDIA RTX card and DLSS; costs some FPS (`0` = off) |
| `r.NGX.DLSSRR.Preset 5` | its AI model, which then also does DLSS's upscaling and anti-aliasing: preset E, the one that flickered least |

Optional (commented out in the file): `r.Tonemapper.Sharpen 0.3`, `r.ViewTextureMipBias.Offset -0.3`, `r.MotionBlurQuality 0`,
`r.VolumetricFog.GridPixelSize 8`. Anisotropic filtering and mesh LOD distance are left to the game.

Edit the file to tune (one command per line, `#` comments), then change any graphics setting,
travel to another map, or restart. A `#` in front of a line leaves that setting to the game (after a
restart). Defaults added by a newer version are added to an existing file. Delete the file to restore
the defaults.

## Fewer stutters

Also defaults in `ClarityFix.txt`. The mod sets them from inside, before the world loads, with the game's own
`SetCVar_CPP`, which also reaches the ones the console may not change; no .ini is involved.

| cvar | why |
|---|---|
| `r.PSOPrecaching 1` | prepares shaders while things load, not when they are first drawn (the game ships with this off) |
| `r.PSOPrecache.KeepInMemoryUntilUsed 1` | keeps them ready until then |
| `r.pso.evictiontime 1800` | throws unused ones away after 30 minutes, not 1 |

Tried without success: `r.pso.CreateOnRHIThread 1` (the game hung while loading), a `DeviceProfiles.ini` in `Saved` (the game
ignores it), other times between memory cleanups (no effect on stutters).

To measure: build with `LOGGING` on, start the game, run `Measure-Stutter.ps1 -Minutes 10` and play without switching
windows. It lists every stutter from `%TEMP%\ClarityFix_Stutter.txt` with what the disks, CPU, main thread, memory and
graphics card did at that moment, and marks those caused by switching windows.

## Newer DLSS than the game's

The game's Ray Reconstruction file is 310.6, which has models A to E; asking it for F (`r.NGX.DLSSRR.Preset 6`) crashes the
game. `Latest-DLSS.ps1` makes the NVIDIA driver give this game the newest DLSS it has downloaded instead, with model F
(DLSS 4.5). It sets the driver's own per-game DLSS override, the same as in the NVIDIA app, which isn't needed; no game file
changes. A pak mod can't do this, so it is run once, with the game closed:

`powershell -ExecutionPolicy Bypass -File Latest-DLSS.ps1 [-Preset D|E|F] [-Undo]`

With `-Check` (game running, in the world) it only shows which DLSS files the game has loaded: its own or the driver's.

The driver's model takes priority over the one in `ClarityFix.txt`; leave that at 5.

## Install

Build the pak (see Build), close the game, copy `dist\ClarityFix_99_P.pak` into
`<game>\SilverPalace\Mods\SpLocalContent\Content\Paks\WindowsClient`. Uninstall: delete it.

## Build

`powershell -ExecutionPolicy Bypass -File build.ps1 [-Install]` — see `..\common\Build-LuaWrapperPak.ps1`.
The pak replaces `g_GraphicsSettingSystem.luac` with `src\g_GraphicsSettingSystem.lua`, which loads
the untouched original (`ClarityFix_GraphicsSettingSystem_Orig.luac`). Rebuild after game updates.
