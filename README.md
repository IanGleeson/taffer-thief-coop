![Taffer's Co-op: in Lord Bafford's street a hooded thief holds his sword ready while Garrett draws his bow at a guard running at them](docs/banner.png)

# Taffer's Co-op

Two to four players play the campaign of Thief: The Dark Project Remastered together, each on their own PC, from one mission to the next. One player hosts and loads a save or starts a new game; the others join through a Steam invite, the lobby code, the list of public games or the host's address.

Experimental. The current version is 0.24.0. Everything has been tested with two, three and four copies of the game on one PC; playing over the internet hasn't been tested yet.

**[Download the latest release](https://github.com/IanGleeson/taffer-thief-coop/releases)**

## What it does

- All players see each other, and the guards chase whoever they notice. Everyone can knock out and fight them, and the mission stats count it for the player who did it. Pickpocketing works for everyone.
- Doors, levers, pickups, crystals, footlockers, locks and keys work for everyone: what one player opens, takes or unlocks is opened, gone or unlocked for the others.
- Arrows, flash bombs and mines thrown by one player land in the other players' games where the thrower saw them land. The thrown tools from [Taffer's Tools](https://github.com/IanGleeson/taffer-thief-mods) do the same.
- Each player has their own gold, equipment, briefing and shop before every mission. The host sets how the loot is shared out and can share the shop's stock.
- Each other player's figure looks the way they chose (Garrett, a hooded thief, the City watch, Bafford's guard, a mage tower guard or a Hammerite, in crimson, midnight blue, forest green, ash grey or their own colours) and shows what they're doing: holding their sword, blackjack or bow, swinging and drawing it, carrying a body over the shoulder, climbing ladders and ropes, swimming, picking a lock, reaching for a door or a lever.
- A name over each other player shows who they are, and an arrow by the light gem points to the nearest of them.
- The host's saves hold the campaign for every player, including what each of the others carries, their loot and their shop money.
- After a mission, View Stats shows every player side by side with a Together column.
- The host decides what happens when a player dies: the mission fails for everyone (as in the original game), the dead player comes back after a while, or they watch another player until the mission ends.

## What you need

- Thief: The Dark Project Remastered on Steam, the same game version on every PC.
- The same plugins on every PC (DLLs in `tfengine\plugins`) where a plugin changes the game; one that only changes looks or controls is each player's own. When only the plugins differ, the next start can run the host's set: a player's own copies are switched on for it, and a missing plugin can come from the host in a game hosted by a Steam friend, if the player turned Accept plugins on and says yes to the list of files. The game then restarts and joins again by itself.
- The same mods on every PC, in the same order. If anything differs, the lobby and Join Game say which mods differ. When only the mods differ, a joining player can download the missing ones from the host (the host's Share mods setting decides which: any mod, or only Taffer's packs; never the game's own or Taffer's Co-op itself) and switch to the host's list without a restart. A Steam Workshop mod comes from Steam instead: the fix subscribes them to it, and they keep it afterwards. Their own mods come back when they leave.
- The same campaign on every PC: the original one, or the same fan mission (Campaign on the main menu). A player who loads another campaign while the others are connected leaves the co-op game. When only the campaign differs, the box that says so loads the host's campaign if you have it, downloads it from the host (asking first for a public game), or subscribes you on the Steam Workshop for a Workshop one, then joins again. The Public and Local Network tabs show which fan mission each game plays.
- Steam running makes joining easiest. Without it, players on the same network find each other by themselves, and over the internet the host forwards port 5069 (the game can ask the router itself: UPnP in Settings, off at first) or both use a virtual network such as Tailscale or ZeroTier.

## Installing

1. Download `tfcoop-<version>.zip` from the [releases](https://github.com/IanGleeson/taffer-thief-coop/releases).
2. Unpack it into the game folder, e.g. `...\steamapps\common\Thief The Dark Project Remastered\`. It adds `dxgi.dll` (Taffer's Engine) and `tfengine\plugins\tfcoop.dll` (co-op) next to `Thief1Remastered.exe`, and `tfcoop.kpf` (with the Co-op page) and `tfengine.kpf` to the `mods` folder. The `local` folder that versions before 0.17.0 added can be deleted.
3. Start the game, open Extras > Mods, select TFCOOP under Available Mods, click Add, do the same for TFENGINE (Taffer's Engine's settings page, and what other mods add to the menus through it; co-op works without it), then Apply, and restart the game.

To remove co-op only, delete `tfengine\plugins\tfcoop.dll`, `tfengine\tfcoop` and `mods\tfcoop.kpf`. To remove Taffer's Engine too, delete `dxgi.dll`, the `tfengine` folder and `mods\tfengine.kpf`.

## Playing

Every player opens main menu > Co-op.

- **The host** picks Host Game, which opens the lobby. With Steam running, Invite Friend opens Steam's friends list, and the lobby shows a lobby code to pass on. The host chooses a save with Load Game or starts with New Game, as usual; once every other player has pressed Ready, the host presses Start.
- **The other players** each accept the Steam invite, or pick Join Game and enter the code (Direct Connect takes the host's address, only to join without Steam), or pick the host from the Friends, Public, Local Network or Recent tabs, which show the mission, how many are playing, the difficulty and the delay. The code ends in a secret that is new each time the host picks Host Game, so only invited players, the host's Steam friends and players with the code get in, unless the host makes the game Public. In the lobby they press Ready; their games then load whatever the host starts.

The host's Settings (Max players) set how many players a game takes, the host included: 2, 3 or 4 (4 at first). During a mission the host can also load a save, quick load or restart, and the other players' games follow. A player can also join a mission that is already running, for example after their game crashed: the host is asked first (Esc opens the question), then the host's game saves the mission and loads it again for everyone, and the new player starts next to the host. The host can change this in Settings to let players straight in, or to keep them out until the mission is over. Only the host can save. To carry on another day, the host opens the lobby, the others join, and the host loads the last save and presses Start. The player README in the download ([tfcoop/README.txt](tfcoop/README.txt)) has the details: the settings, connecting without Steam, and what happens when someone leaves.

## About dxgi.dll and tfcoop.dll

The download puts a file called `dxgi.dll` in the game folder, which Windows loads into the game in place of its own `dxgi.dll`. That is [Taffer's Engine](https://github.com/IanGleeson/taffer-thief-engine), and it loads co-op's own program, `tfcoop.dll`, from `tfengine\plugins`. It's worth knowing what they do before you install them.

- The Remastered game still contains the original engine's network code, switched off. `tfcoop.dll` switches it back on and adds what Thief never had: starting a session from the menu, sending the host's save to the other players, and keeping the games running when one player opens a menu or leaves.
- `dxgi.dll` passes everything Windows expects from it on to the system's own copy, so the game's graphics work as before.
- They change the game only in memory while the game runs, never the game's files. They write their own files only: logs (`tfcoop_<number>.log`, `tfengine_<number>.log`), settings (`tfengine.txt` among them) and other working files, and the received copy of the host's save (a hidden save slot, `saves\game0020.sav`) in the game's Saved Games folder, and the Co-op page's and the engine settings page's state in `tfengine`.
- With co-op enabled or not, Taffer's Engine also fixes some of the game's own problems and adds a few things every player gets:
  - Extras > Mods shows each mod's picture (the game shows its default picture for every mod in the mods folder).
  - Removing a script overlay item, such as a mod's HUD icon, no longer blanks or swaps the picture of another. Mods' scripts can have 256 overlay items instead of 64 and load 1024 pictures for them instead of 128, all of them get their pictures even when many are made at once, and an item keeps its picture when a mod skips drawing it for a while or the pause menu opens. Items made from pictures with soft edges or shadows keep them (the game kept little more than the fully opaque pixels), and a mod can take one of its overlay handlers away at any time (the game could crash).
  - Uncompressed 32-bit `.dds` textures (used by some texture packs and Thief II material) load with their own colours; the game swapped red and blue in them and could crash.
  - Shop rows scrolled into view with the mouse wheel get their item pictures.
  - Mods can add their own actions to Options > Controls > Keyboard Bindings (saved with the game's keys), put map pages anywhere among a mission's pages, and their scripts can ask the engine for its version and settings. They can add tabs to the pause menu and Options, add buttons to the main menu, Extras and the pause menu, and bring their own text in every language. Their page additions hear when a page is hidden or closed, a setting or the language changes, a key is pressed or something is bought in the shop, and their scripts hear when a mission starts, is loaded from a saved game or ends, when an objective changes and what was bought in the shop.
  - With the small mod Taffer's Engine (`tfengine.kpf`) enabled: a settings page under Extras > Taffer's Engine, where other mods' settings appear, and other mods can add to the menus and the shop (Taffer's Tweaks sorts the shop and fits more rows on screen, Taffer's Economy shows its saved gold and the fence's cuts beside Cash). Without it, the settings are in `tfengine.txt`.
- With a game version it doesn't recognise, co-op stays off, and so does each of those fixes whose code has moved; the settings page's Engine tab shows which ones are on.
- A plugin that another player's game sends (0.23.0, only when you allow it; see What you need) is a DLL too. It is checked against the SHA-256 the host named, kept in `tfengine\plugins_downloaded` switched off, and runs for the one start that joins their game; the engine's Plugins tab can switch it on for good or remove it.
- All of the source is open, and you can build both yourself; see [Building](#building). Taffer's Engine is in its own repository (the `engine/` folder here); co-op's own code is `tfcoop.c` and the `tfc_*.c` files.

## Known limitations

- Four players at most.
- Everything the other players' games send each other goes through the host's game, so over the internet the host's connection carries more with every player.
- A player who joins a running mission while their old game is still listed on the host's side (up to about a minute after it was lost) waits until the host's game lets go of the old one.
- The game pauses until every player is in the mission.
- Not tested yet: playing over the internet (with two players or more), a fan mission's own maps in co-op, gongs, and a few mission-specific achievements for the other players.
- Windows 11's Smart App Control blocks DLLs that aren't signed, and neither `dxgi.dll` nor `tfcoop.dll` is. With it on, Windows may refuse to load them, and co-op is missing from the main menu. See [Taffer's Engine's README](https://github.com/IanGleeson/taffer-thief-engine#smart-app-control).
- Another mod that is also a `dxgi.dll`, such as ReShade, can be used beside co-op: rename it `dxgi_chain.dll`. Which ones have been tried, and how they did, is in [Taffer's Engine's README](https://github.com/IanGleeson/taffer-thief-engine#other-dxgidll-mods).

## Building

- Clone with `git clone --recurse-submodules` (or run `git submodule update --init` after cloning): the engine is the submodule `engine/`.
- In a Visual Studio 2022 x64 prompt (`vcvars64.bat`):
  - co-op: `ml64 /nologo /c /Fo tfc_stub.obj tfc_stub.asm`, then
    `cl /nologo /O2 /W3 /LD /I engine tfcoop.c tfc_stub.obj /Fe:tfcoop.dll /link /NOLOGO`
  - the engine: `cl /nologo /O2 /W3 /LD engine\tfe_main.c /Fe:dxgi.dll /link /NOLOGO`
- Co-op is a plugin of Taffer's Engine (`engine/tfe_api.h`, `engine/docs/plugins.md`): `tfc_engine.c` maps the engine's interface onto the names co-op's code calls.
- Other plugins reach co-op through the engine: `api->Find("tfcoop")` gives the interface in `tfcoop_api.h` (who is in the game, messages between the players' copies of a plugin). `examples/coop_ping` is a working example: `cl /nologo /O2 /W3 /LD /I engine /I . examples\coop_ping\coop_ping.c /Fe:coop_ping.dll`.
- Test runs from another checkout (a git worktree): `TFCOOP_SRC=<checkout>` (its package, kpf and tests) and `TFCOOP_DLLS=<folder>` (the DLLs to install) for `coop_run.ps1`; `package.py` needs `TFCOOP_MODS_SRC=<mods-src>` there.
- The download: `python -I package.py` writes `dist/tfcoop-<version>.zip` (it uses `build.py` from [taffer-thief-mods](https://github.com/IanGleeson/taffer-thief-mods)).
- After a game update: the engine's addresses are remade in its repository; co-op's with the same tool and its own list: `python -I engine/sigs/make_sigs.py <old build dir> <new build dir> --write --list <full path of sigs/sigs.txt> --out tfc_sigs.h --prefix SIG`. `sigs/test_sigs.c` checks both tables against a build offline.

## Development

- [docs/devlog.md](docs/devlog.md): the development log. Every version, how it was tested, what was found on the way, the files in this repository, and the lessons learned.
- [engine/](https://github.com/IanGleeson/taffer-thief-engine): Taffer's Engine (submodule): the engine's code and plugin interface, its address table, and its mod `tfengine.kpf` (the settings page, the shop page other mods add to, the Extras link).
- [analysis/](analysis/): notes on single topics (the network timing, pickups, the other players' animations, climbing, the menu, four players).
- `coop_run.ps1` (two copies) and `mpn_run.ps1` (three or four) with `tools/tg.ps1`: the test runs, copies of the game on one PC driven by script.

The other mods in the set are in [taffer-thief-mods](https://github.com/IanGleeson/taffer-thief-mods).
