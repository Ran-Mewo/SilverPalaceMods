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

Optional (commented out in the file): `r.Tonemapper.Sharpen 0.3`, `r.MotionBlurQuality 0`,
`r.VolumetricFog.GridPixelSize 8`. Anisotropic filtering and mesh LOD distance are left to the game.

Edit the file to tune (one command per line, `#` comments), then change any graphics setting,
travel to another map, or restart. Delete the file to restore the defaults.

## Install

Build the pak (see Build), close the game, copy `dist\ClarityFix_99_P.pak` into
`<game>\SilverPalace\Mods\SpLocalContent\Content\Paks\WindowsClient`. Uninstall: delete it.

## Build

`powershell -ExecutionPolicy Bypass -File build.ps1 [-Install]` — see `..\common\Build-LuaWrapperPak.ps1`.
The pak replaces `g_GraphicsSettingSystem.luac` with `src\g_GraphicsSettingSystem.lua`, which loads
the untouched original (`ClarityFix_GraphicsSettingSystem_Orig.luac`). Rebuild after game updates.
