# MoreLikeAAA

HUD changes that make Silver Palace feel less like a mobile gacha and more like RDR2:

- **No floating objective markers** in the 3D view (icon + "104 m"): main/side quests, tracked
  guide-NPC tasks, activities, hunts, wanted objectives. Other markers (map pins you track, NPCs,
  fast travel, collectibles, encounters) stay. Minimap, big map and quest tracker are unchanged.
- **Interaction prompt in the bottom-right corner** ("F | Talk", "F | Sit"...) instead of the
  middle of the screen: right above the control hints, a bit smaller. It moves up and down with
  them (down to their bottom line when no hints show) and keeps the game's look.
- **Generic control hints hidden** (bottom right): Jump, Dash, Walk/Run, Function Wheel, Summon
  Mount. Context hints stay: Grab, Inspect, vault/climb at ledges, riding, flying, exit inspect...
- **NPC knockdown**: ride into a town NPC at speed, on your horse or in Morgane's wheelchair, and they
  are thrown and fall (ragdoll); they get back up once you are out of sight. How they fall depends on the hit: where the horse caught them
  (thrown out to that side, twisting), how fast it was (a trot topples, a gallop launches), head or
  feet first, plus some chance. Bodies on the ground are real physics objects: you, your horse,
  other people and vehicles all bump into them and push them around, and riding over one kicks it
  along. Nobody gets up while being pushed around.
  Who falls: townspeople standing around and people walking fixed routes (maids, enforcers). Not
  the walking crowd (those are not real characters: nothing to ragdoll), named characters you can
  talk to, companions or enemies.
- **Fallen party members stay**: someone who dies in a fight drops as a ragdoll and stays lying on the
  field when the next one takes over, until they are back or you are far away. You can
  push the body around like any other; attacks pass through it.
- **Tram and cable car doors open** at stations and close just before they leave, so you can get in and out.
- **Seats in trams and cable cars**: chairs along the walls, which you can sit on during the ride.
- **Sit anywhere**: every bench, chair, stool and sofa in the open world (about 9,800, building interiors included) can be sat
  on, like the game's few sittable benches: walk up to one, "F | Sit", move to stand up. The
  menu (Escape) and photo mode (F6) open while seated, on the game's own benches too. Long benches
  and sofas have two or three places. Sitting on these does not heal your party (the game's own
  benches still do).

## Settings

`<game>\SilverPalace\Saved\MoreLikeAAA.txt`, created on first start. Restart the game after editing;
delete the file to get the defaults back.

| Setting | Default | |
|---|---|---|
| `HideMarkers` | `1` | floating quest and objective markers in the 3D view hidden; `0` = shown, as in the game |
| `PromptInCorner` | `1` | prompt in the bottom-right corner above the control hints; `0` = where the game puts it |
| `PromptScale` | `0.85` | prompt size (1 = the game's) |
| `PromptGap` | `12` | space between the prompt and the topmost hint below it (UI units) |
| `PromptRight` | `60` | space between the prompt's frame and the right screen edge (UI units). The frame fades out at that end; at 60 its visible end lines up with the hints. Smaller = further right |
| `HideHints` | `Jump Dash WalkRun FunctionWheel SummonMount` | also possible: `Grab Inspect`; `0` = hide none, all the game's hints show |
| `Ragdolls` | `1` | NPC knockdown on/off |
| `RagdollWho` | `PatrolNPC SceneNPCActor` | which NPC kinds fall: `SceneNPCActor` = townspeople standing around, `PatrolNPC` = people walking routes |
| `RagdollMinSpeed` | `400` | slowest horse speed that knocks people down (cm/s; gallop 1000+) |
| `RagdollForce` | `0.7` | how hard they are thrown (1 = at the horse's speed) |
| `RagdollRecoverDistance` | `25` | they get up once you are this many meters away (or after 2 min); no limit on how many lie there |
| `RagdollParty` | `1` | party members who fall in a fight stay on the field as a ragdoll; `0` = the game's death animation, then they vanish |
| `Seats` | `1` | every bench, chair, stool and sofa can be sat on; `0` = only the game's own |
| `TramDoors` | `1` | tram and cable car doors open at stops; `0` = always closed, as in the game |
| `TramSeats` | `1` | chairs in trams and cable cars, to sit on while riding along (sitting needs `Seats` `1` too); `0` = empty, as in the game |

## Debug logs

Off: the mod writes no file besides its settings file and measures nothing. To turn them on, set
`LOGGING = true` in `src\MoreLikeAAA_Config.lua` and rebuild (`build.ps1 -Install`; the build
says so when a pak has them on). The mod then keeps a few small files in the OS temp folder:
`%TEMP%\MoreLikeAAA_Ragdoll.txt` (who was knocked down or got up and why, and what the knockdown
costs per frame) and `%TEMP%\MoreLikeAAA_PromptLayout.txt` (where the prompt was put), and
`Seats.txt`, `Fallen.txt`, `Trams.txt` and `Stutter.txt` (long frames, and this mod's part in them)
named the same way. Each
holds its last 80 lines and is rewritten in place, so they never grow or pile up. Set it back to
`false` and rebuild when done.

## Install

Build the pak (see Rebuild), close the game, copy `dist\MoreLikeAAA_99_P.pak` into
`<game>\SilverPalace\Mods\SpLocalContent\Content\Paks\WindowsClient`, start the game.
Uninstall: delete that file.

## How it works

Plain-Lua wrappers (`src\`) replace three game scripts; each loads the untouched original
(shipped under a `MoreLikeAAA_*_Orig` name) and adjusts one thing:

| Game script | Change |
|---|---|
| `s_CSM_NT_NavigationUISystem` | `RequestCreateNavigationTrack` returns nothing for objective NavTypes (`HIDDEN`) |
| `c_UMG_BigWorld_InteractingObject_MultiList_K3` | after `OnShow` / `OnListInitFinished`, `MoreLikeAAA_Prompt` aligns the prompt list to the bottom-right and pads it to sit above the hints |
| `c_UMG_Common_Operation` | filters the hint lists from the game's OperationTable and the `Check*` functions; its per-frame tick drives `MoreLikeAAA_Ragdoll`, `MoreLikeAAA_Fallen`, `MoreLikeAAA_Seats` and `MoreLikeAAA_Trams`, and tells `MoreLikeAAA_Prompt` how many hint rows show |

Seats: the game's sittable benches are "claims" (rows of its claim table: a position, up to three
places to sit and a chair entity that brings the sit prompt and animations). Town props can't be
found at runtime (the game draws them through FastGeo, invisible to scripts), so
`MoreLikeAAA_SeatData.lua` lists every placed seat, extracted from the map files by
`..\Extract-Seats.ps1` (the build reruns it whenever the map files changed). On foot, within 12 m of the
player `MoreLikeAAA_Seats` adds a claim for each, built like the game's own (places at the
same distance and height from the seat as on the game's bench, measured on each seat's mesh), hides the bench prop the chair entity brings, and skips the healing and the
sit report the game's chairs do; claims 24 m away are removed again.

Trams: the game's tram blueprint has working doors, folding steps and a countdown that closes them, but
nothing opens them. `MoreLikeAAA_Trams` listens to the arrivals the game announces to its station
signs and opens the doors of the tram that arrived. The cable car's doors have bones but nothing that moves them, so a
poseable copy folds up during the stop, only at doorways with ground outside (a line trace). Inside, the tram has mounts for chairs but none were ever set up:
the mod puts the cable car's chairs there. While you are on board (the game announces that too) each is
a claim like the seats above, moving with the tram, and whoever sits down is attached to it.

`MoreLikeAAA_Config` holds the settings, the debug logs (off) and the hook helper. Cost per frame: a few
comparisons on foot (once a second, a look at the seats in the 3 x 3 grid cells around you); while riding, one look at the player's position plus arithmetic, and every
half second a look through all pawns and placed actors for NPCs of the kinds that can fall. Does
not conflict with mods that replace
`s_CSM_N_Navigation.luac` (DragoHorse, Solid Characters).

## Rebuild

After a game update run `..\Update-Mods.ps1` (rebuilds and reinstalls every mod). For this mod only:

```powershell
powershell -ExecutionPolicy Bypass -File build.ps1 -Install
```

Needs `repak` (`cargo install --git https://github.com/trumank/repak repak_cli`). The build
extracts the current originals from the game (newest downloaded script patch first), runs
`test\test.lua` against them with `..\common\tools\luarun` (Lua 5.4 runner: `cargo build --release`
there), and packs the result. The game's pak key goes in `..\common\aes-key.txt` (the community
lists it at github.com/formagGinoo/silverpalace-keys).
