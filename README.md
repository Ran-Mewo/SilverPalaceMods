# Silver Palace mods

Pak mods for Silver Palace (global PC client), installed by hand: no mod loader needed.

| Mod | What it does |
|---|---|
| [MoreLikeAAA](MoreLikeAAA/README.md) | A HUD that stays out of the way, more like RDR2: no floating objective markers, the interaction prompt in the bottom-right corner above the control hints, generic control hints hidden. Ride your horse into town NPCs and they are thrown and fall (ragdoll). Every bench, chair, stool and sofa can be sat on, tram doors open at stops, and party members who fall in a fight stay on the field. |
| [ClarityFix](ClarityFix/README.md) | Sharper image without editing Engine.ini: no depth-of-field blur on distant scenery, no chromatic aberration, no film grain, DLSS Ray Reconstruction on (less flicker), fewer stutters. |

Each mod has a settings file in `<game>\SilverPalace\Saved`, created on first start.

## Getting the paks

The paks are not in this repository: each one carries a copy of the game scripts it wraps, taken
from your own install when you build it. That also means a pak must be rebuilt after every game
update, or old game code would run.

1. Install Rust, then `cargo install --git https://github.com/trumank/repak repak_cli`, and run
   `cargo build --release` in `common\tools\luarun` (a small Lua 5.4 runner for the tests).
2. Put the game's main pak key (`0x` + 64 hex digits) in `common\aes-key.txt`. The community lists
   it at https://github.com/formagGinoo/silverpalace-keys.
3. Close the game and run:

   ```powershell
   powershell -ExecutionPolicy Bypass -File Update-Mods.ps1
   ```

   It rebuilds every mod from the game's current scripts, tests it against them, and installs it
   into `<game>\SilverPalace\Mods\SpLocalContent\Content\Paks\WindowsClient`. A mod that no longer
   fits the game is skipped with the reason and taken out of the game.

If your game is not in `D:\Games\SilverPalaceLauncherGlobal\Silver Palace\SilverPalace`, set the
environment variable `SILVERPALACE_DIR` to your `...\SilverPalace` folder first.

Run step 3 again after every game update. To uninstall, delete the mod's pak from that folder.

## How they work

The game's UI and gameplay glue is Lua. A mod replaces a game script with a plain-Lua wrapper that
loads the untouched original (shipped under another name) and adjusts one thing after it. The
build checks that the functions a wrapper hooks still exist, so a game update that changes them
fails the build instead of breaking the game. `common\Build-LuaWrapperPak.ps1` does the work for
every mod.

## Reading the game's scripts

To see how the game does something before modding it, decompile its scripts into readable Lua:

```powershell
powershell -ExecutionPolicy Bypass -File Decompile-Scripts.ps1              # all ~7,300 scripts
powershell -ExecutionPolicy Bypass -File Decompile-Scripts.ps1 -Filter "*Chair*"   # just some
```

The scripts land in `decompiled\` (not part of the repository), each taken from where the game
loads it: the newest script patch that has it, else the installed base pak. The script needs repak
and the pak key (steps 1 and 2 above). It downloads the decompiler,
[unluac](https://sourceforge.net/projects/unluac/), and, unless Java is installed, a Java runtime
([Eclipse Temurin](https://adoptium.net/)) into `common\tools` on first use, and checks both
against pinned checksums.

## The seat list

MoreLikeAAA makes every placed seat sittable from a list taken from the installed game's map files
(`MoreLikeAAA\src\MoreLikeAAA_SeatData.lua`). Its build makes the list again whenever those files
changed (the list carries their fingerprint), so after a map update `Update-Mods.ps1` picks up
moved, new and removed seats by itself. By hand:

```powershell
powershell -ExecutionPolicy Bypass -File Extract-Seats.ps1
```

It reads the open world's map cells from the game's "Maps" containers and the building interiors
placed in them from those of the game's props, each with its own key from the community key list
(downloaded to `common\keys.json`, again when a key is missing), measures where to sit on each kind
of seat on its mesh, and needs retoc
(`cargo install --git https://github.com/trumank/retoc retoc_cli`). Work files go to `decompiled\`
and are removed afterwards; the output is sorted, so a rerun only changes what the game changed.

## Releasing

After building a mod, make its GameBanana zips:

```powershell
powershell -ExecutionPolicy Bypass -File Package-Mod.ps1 -Mod MoreLikeAAA -Version 1.1
```

This writes two zips to the mod's `dist\` folder: `<Mod>_v<version>.zip` (a `mod.json` for mod
managers that install from an archive, such as Aurora, plus the pak and the license), and
`<Mod>_v<version>_FirstMod_WithSpLocalContent.zip` (the `Mods\SpLocalContent` folder with the
plugin file the game needs to load mods, the pak and the license, to extract into the game's
`SilverPalace` folder).

## License

[PolyForm Shield License 1.0.0](LICENSE.md) (<https://polyformproject.org/licenses/shield/1.0.0>), for this
repository and every earlier commit of it. You may use, change and share this work, but not to
make a product that competes with it. Anyone you pass it on to must get the license terms and the
`Required Notice:` line in [LICENSE.md](LICENSE.md). The game's own files that a build copies into
the paks are not covered.

## Use at your own risk

Silver Palace is an online game. These mods only change what your own client shows (HUD, graphics
settings, NPC ragdolls on your screen), but modifying the game may be against its terms of service.
