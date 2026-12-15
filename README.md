![Taffer's Co-op: in Lord Bafford's street a hooded thief holds his sword ready while Garrett draws his bow at a guard running at them](docs/banner.png)

# Taffer's Co-op

Two players play the campaign of Thief: The Dark Project Remastered together, each on their own PC, from one mission to the next. One player hosts and loads a save or starts a new game; the other joins through a Steam invite, a join code or the host's address.

Experimental. The current version is 0.11.0. Everything has been tested with two copies of the game on one PC; playing over the internet hasn't been tested yet.

**[Download the latest release](https://github.com/IanGleeson/taffer-thief-coop/releases)**

## What it does

- Both players see each other, and the guards chase whoever they notice. Both can knock out and fight them, and the mission stats count it for the player who did it. Pickpocketing works for both.
- Doors, levers, pickups, crystals, footlockers, locks and keys work for both: what one player opens, takes or unlocks is opened, gone or unlocked for the other.
- Arrows, flash bombs and mines thrown by one player land in the other player's game where the thrower saw them land. The thrown tools from [Taffer's Tools](https://github.com/IanGleeson/taffer-thief-mods) do the same.
- Each player has their own gold, equipment, briefing and shop before every mission. The host sets how the loot is shared out and can share the shop's stock.
- The other player's figure looks the way they chose (Garrett, a hooded thief, the City watch, Bafford's guard, a mage tower guard or a Hammerite, in crimson, midnight blue, forest green, ash grey or their own colours) and shows what they're doing: holding their sword, blackjack or bow, swinging and drawing it, carrying a body over the shoulder, climbing ladders and ropes, swimming, picking a lock, reaching for a door or a lever.
- A name over the other player and an arrow by the light gem show where they are.
- The host's saves hold the campaign for both players, including what the other player carries, their loot and their shop money.
- After a mission, View Stats shows both players side by side with a Together column.
- The host decides what happens when a player dies: the mission fails for both (as in the original game), the dead player comes back after a while, or they watch the other player until the mission ends.

## What you need

- Thief: The Dark Project Remastered on Steam, the same game version on both PCs.
- The same mods on both PCs, in the same order. If anything differs, both players' Co-op pages say which mods differ.
- Steam running makes joining easiest. Without it, players on the same network find each other by themselves, and over the internet the host forwards port 5069 (the game can ask the router itself: Settings, off at first) or both use a virtual network such as Tailscale or ZeroTier.

## Installing

1. Download `tfcoop-<version>.zip` from the [releases](https://github.com/IanGleeson/taffer-thief-coop/releases).
2. Unpack it into the game folder, e.g. `...\steamapps\common\Thief The Dark Project Remastered\`. It adds `dxgi.dll` and a `local` folder next to `Thief1Remastered.exe`, and `tfcoop.kpf` to the `mods` folder.
3. Start the game, open Extras > Mods, select TFCOOP under Available Mods, click Add, then Apply, and restart the game.

To remove it, delete `dxgi.dll`, the `local` folder and `mods\tfcoop.kpf`.

## Playing

Both players open main menu > Co-op.

- **The host** clicks Host. With Steam running, Invite Friend opens Steam's friends list, and the page shows a join code to pass on. Once the other player has joined, the host chooses a save with Load Game or starts with New Game, as usual.
- **The other player** accepts the Steam invite, or clicks Join and enters the code (plus the host's address only to join without Steam), or picks the host from the lists on the page. The code ends in a secret that is new each time the host clicks Host, so only invited players, the host's Steam friends and players with the code get in, unless the host lists the game for anyone. Their game then loads whatever the host loads.

During a mission the host can also load a save, quick load or restart, and the other player's game follows. A player can also join a mission that is already running, for example after their game crashed: the host is asked first (Esc opens the question), then the host's game saves the mission and loads it again for both, and the new player starts next to the host. The host can change this in Settings to let players straight in, or to keep them out until the mission is over. Only the host can save. To carry on another day, both open the Co-op page, the other player joins, and the host loads the last save. The player README in the download ([tfcoop/README.txt](tfcoop/README.txt)) has the details: the settings, connecting without Steam, and what happens when someone leaves.

## About dxgi.dll

The download puts a file called `dxgi.dll` in the game folder, which Windows loads into the game in place of its own `dxgi.dll`. It's worth knowing what it does before you install it.

- The Remastered game still contains the original engine's network code, switched off. `dxgi.dll` switches it back on and adds what Thief never had: starting a session from the menu, sending the host's save to the other player, and keeping both games running when one player opens a menu or leaves.
- It passes everything Windows expects from `dxgi.dll` on to the system's own copy, so the game's graphics work as before.
- It changes the game only in memory while the game runs, never the game's files. It writes its own files only: logs (`tfcoop_<number>.log`), settings and other working files, and the received copy of the host's save (a hidden save slot, `saves\game0020.sav`) in the game's Saved Games folder, and the Co-op page's state in `local\tfcoop`.
- While TFCOOP isn't enabled in Extras > Mods, it only fixes the mod pictures on that page. With a game version it doesn't recognise, it does nothing.
- All of its source is in this repository (`dxgi_proxy.c` and the files it includes), and you can build it yourself; see [Building](#building).

## Known limitations

- Two players.
- A player who joins a running mission while their old game is still listed on the host's side (up to about a minute after it was lost) waits until the host's game lets go of the old one.
- The game pauses until both players are in the mission.
- Not tested yet: playing over the internet, gongs, and a few mission-specific achievements for the other player.
- If both players trip one of Garrett's spoken lines at the same moment, each may hear it twice.

## Building

- The proxy, in a Visual Studio 2022 x64 prompt (`vcvars64.bat`):
  `ml64 /nologo /c /Fo tfc_stub.obj tfc_stub.asm`, then
  `cl /nologo /O2 /W3 /LD dxgi_proxy.c tfc_stub.obj /Fe:dxgi.dll /link /NOLOGO`
- The download: `python -I package.py` writes `dist/tfcoop-<version>.zip` (it uses `build.py` from [taffer-thief-mods](https://github.com/IanGleeson/taffer-thief-mods)).

## Development

- [docs/devlog.md](docs/devlog.md): the development log. Every version, how it was tested, what was found on the way, the files in this repository, and the lessons learned.
- [analysis/](analysis/): notes on single topics (the network timing, pickups, the partner's animations, climbing, the menu).
- `coop_run.ps1` with `tools/tg.ps1`: the test runs, two copies of the game on one PC driven by script.

The other mods in the set are in [taffer-thief-mods](https://github.com/IanGleeson/taffer-thief-mods).
