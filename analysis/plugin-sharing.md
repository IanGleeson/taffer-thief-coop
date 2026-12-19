# Engine plugins in co-op: plan (19 December 2026)

Built for Taffer's Co-op 0.23.0 and Taffer's Engine 1.10.0 (19 December 2026; devlog "0.23.0: plugins in co-op"), not run
in the game yet. How co-op handles Taffer's Engine plugins (DLLs in `<game>\tfengine\plugins`), ours and other modders'.

Choices made while building it:
- The session's plugin set is for one start only (the engine's `plugins_once.txt`): the player's own Plugins tab settings
  are never changed, so leaving, quitting or a crash needs nothing put back. "Their own set comes back" below holds that way.
- "A friend game" is checked as Steam sees it: the host's Steam id is on the player's friends list and the join went
  through Steam. A friend's join code counts (the host is still a friend); the public list and joins by address never do.
- The declaration is a call on the plugin interface, `SetCoop` (open question 1).
- No restart when the joiner already runs the host's set: then nothing differs and the join goes through (open question 2).

## Today

- The hello compares the game build, the campaign and every kpf with its version (`BuildHelloEx` in tfc_session.c). Plugins aren't in it, so a player who lacks one, or has another version, joins without a word.
- Mod downloads send kpfs only. A DLL is never sent.
- Co-op syncs what it already relays (AI on the host, doors, pickups, bodies and so on). A plugin's own state stays on each PC. Squirrel mods can message each other through the shared scripts; native plugins have no co-op API.

## Decided (user, 19 December 2026)

- Plugins may be sent from the host in games that aren't public: friend games only.

## Plan

### 1. Plugins in the join check

- The hello lists each plugin: file name, the version it gives the engine (`SetInfo`) and a hash of the DLL.
- A plugin declares how co-op treats it:
  - `local`: each player's own (looks, controls). Listed, never blocks a join. Our `tftweaks.dll` is one.
  - `match`: every player needs the same build.
  - A plugin that declares nothing counts as `match`.
- A difference shows in the existing mismatch box beside the mods. Without sharing (below) the row tells the player what to install themselves.

### 2. A co-op service for plugins

An engine service other plugins can ask for: whether this copy is the host, the player list, send a message, a callback for messages received. A plugin can then sync its own state the way our scripts do.

### 3. Sending plugins in friend games

The host's plugins can go to a joiner when all of these hold:

1. **The joiner turned it on.** A setting, "Accept plugins from the host", default off. The host can't push anything.
2. **It's a friend game.** A Steam friend invite or a friend join. Not a join code (codes get posted in public places) and not the public list.
3. **The joiner said yes to that file.** Before the download the joiner sees the plugin's name, version, size and hash, with a plain line saying it runs with the game's full rights on their PC. A file once accepted is remembered by its hash. A new build asks again.
4. **Our own releases skip the question.** tfcoop carries the hashes of the plugins we've released. The joiner checks a file against its own list, never one the host supplies. Any other file always asks.

Downloaded plugins stay, and can be switched on and off like mods (user, 19 December 2026):

- They go to a folder of their own (for example `tfengine\plugins_downloaded`), kept apart from the ones the player installed, so it's always clear where a plugin came from.
- The settings page's Plugins tab gets an on/off switch for every plugin, installed or downloaded, applied at the next start. Today it only lists them, and the only way to remove one is to delete its DLL. Each downloaded plugin's row says it was downloaded and from whose game, and has a button to delete it.
- A session switches on what the host's game needs (then the restart and rejoin). On leaving, every plugin goes back to the on/off state it had before the session, as the mods fix does for mods; the files stay.
- A downloaded plugin can also be switched on outside co-op, for playing alone. It was accepted when it came, so this asks nothing more.
- The engine loads a downloaded plugin only if its file still has the hash it was accepted with.

### Why friend games only

- Trusting a friend isn't trusting the DLL's author: the friend may have got it from anywhere.
- Stolen Steam accounts sending invites are a common scam, so a friend invite is a good sign, not proof.
- A plugin is native code with the player's rights. A bad one can read or encrypt any of their files. Mods carry scripts too, but those run inside the game's sandbox (the menu's Lua has no `io` or `os`, Squirrel only has the game's API).

## Work needed

1. Hello fields, mismatch rows and the `local` / `match` declaration (plugin interface, engine).
2. The co-op service (tfcoop, plugin interface).
3. Engine: an on/off switch per plugin on the Plugins tab (applied at the next start), the downloaded-plugins folder with its hash check, and a delete button for downloaded ones.
4. Restart and rejoin without the player's help: a DLL loads only when the game starts. This is the "own packs with restart + rejoin" stage parked in the mod-downloads work, and the biggest part.
5. Transfer over the mod-download path (tfc_modget.c), the consent dialog, the accepted-hashes file, the hash list of our releases, and putting every plugin's on/off state back on leaving.

## Open

- Where a plugin's `local` / `match` declaration lives: a call on the plugin interface, or a field in its settings JSON.
- Whether to skip the restart when the joiner already has the same build installed.
- Smart App Control blocks unsigned DLLs on PCs where it's on, whoever sends them. The consent dialog could say so.
