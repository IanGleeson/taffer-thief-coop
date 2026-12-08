# Co-op experiment (Thief: The Dark Project Remastered 1.1.7314)

Research only, not a mod. Nothing here is packaged by `build.py`, and nothing is installed in the game folder except during a test run.

## Status (8 December 2026)

| Step | State |
|---|---|
| Host a LAN session | Works with launch options `-multiplayer -lg-unset no_network -lg-set net_media=lan`, then console `net_host`. Listens on UDP 5069. |
| Second copy joins | Works with the proxy DLL (it sets the network player limit, which Thief leaves at 0). Client console: `net_client 127.0.0.1:5069`. |
| Both copies in the same mission | Each copy loads the same save itself (Thief has no "host tells clients what to load" message). |
| Network sync handshake | Thief never starts it. The proxy hooks the game's per-frame network code and calls StartSynch once per mission load. With that, both copies unpause. |
| Avatar for the other player | Created once `Default Avatar 1..4` archetypes exist (`probe/dbmods/zz_coop_avatars.dml`). Shown as a Hammerite statue for now. |
| Messages after the sync | Thief never sends loop message 0x400, which flushes the per-player message queues, so everything sent after the sync piled up. The proxy hook now flushes them every frame. |
| Avatar follows the other player | Works (8 December 2026, `milestone_2026-12-08_client_sees_host.png`). Each Garrett broadcasts its position 5 times a second (`Networking.Broadcast`, needs `NetworkCategory` = Hosted on Garrett and the avatar), and a script on the avatar teleports it. The avatar has no physics model on purpose: with one, the engine's own ghost updates also move it and put it at 0,0,0. |

| Ownership of mission objects | With `NetworkCategory` = Hosted on `Door`, `IsLoot` and `Creature` (test DML), the host owns them and on the client they become proxies owned by the host. In that run one copy crashed (null read at RVA 0x3D4FE8). |
| Guard crash (analysed 8 December 2026) | Caused by AI conversations, not by general AI. The client's guards are proxies (`cAINetProxyBehaviorSet`), which have no conversation component. The mission still starts conversations on the client, `cAIConversation` stores a null component for each proxy actor (AddActor 0x3D4990), and the first call through it crashes. That happens at conversation end (0x3D4FC0, the crash seen) or at a step (0x3D5100, 0x3D5190). Proxy v4 detours `cAIConversationManager::Start` (0x3D3CB0) so a client (netman MyPlayerNum > 1) refuses to start conversations; the host runs them. **Tested 8 December 2026 (3 runs, about 70 s each):** the host starts conversation 258, the client blocks it seven seconds later, and neither copy crashes. |
| Doors | **Work both ways (8 December 2026, play sessions m1 and m2).** Real frobs in either window: about 90 open/close changes on doors 373, 374, 375, 379, 973, 998 and 1379 were mirrored on the other copy within about a second. (A scripted `Door.OpenDoor` on the client only opened its local copy, because it bypasses the frob request path.) |
| Pickups, crystals and arrows | **Work (8 December 2026, proxy v7 + `probe/*/zz_coop_net.*`, user play sessions m3-m12).** At load both copies mark every loose pickup (FrobInfo World Action Move), including items in chests and on guards, as Hosted (metaprop `TFC_NetHosted`). Items carried by a player, and a mod's hidden storage container, are skipped. Pickups by either player remove the item on the other copy (broadheads both ways, loot). Crystals are scripted pickups (World Action Script+Delete, script `Crystal`). They get `TFC_NetHostedLocalFrob` (Hosted + FrobHandler "Local Only"), so the frob runs on the frobber's machine and the delete reaches both copies. The proxy's 2-byte pickup-gate patch lets Local Only items be picked up again. Shots: `ZZShotWatch` on every projectile reports the player's own shot, and the other machine fires a local copy with the same flight (water arrows tested both ways). Still open: levers/buttons/containers run only where frobbed; objects created at runtime can get different ids on the two copies. |
| Guards driven by the host | **Works, with animation (8 December 2026, runs g6 and g7, proxy v6).** v6 sends loop message 0x400 from the main loop the way System Shock 2 does, so the ghost system and netman run as designed. In g7 the client followed guard 252 (`milestone_2026-12-08_client_follows_guard.png`) and the user, watching the client window, saw it walk with its normal animation. |
| Guards, first fix (v5) | **Positions work (8 December 2026, run g5).** The ghost system's loop handler (0x18FDD0) sends heartbeats for local ghosts only on loop message 0x400, which Thief never sends (the same message that flushes the net queues). The proxy now runs that branch every frame before its queue flush. Result: the client's received positions match the host's, and on the client guard 252 walks the same patrol as on the host, about 2 s behind. The ghost tables also showed the earlier guess was wrong: AIs *are* registered as ghosts at load (23 on the host, 22 plus the avatar on the client). The `aighost` option is therefore not needed. Still unchecked: whether proxy guards animate or slide, and how native avatar updates interact with the script puppet. |
| Guards (history) | Before the fix: On the client all six proxy guards checked sit at exactly 0,0,0 from the first second and never move, while on the host guard 252 patrols normally (probe `AI:` line, positions per second on both copies). This matches the avatar-with-physics symptom: whatever the engine's ghost system writes for these objects lands at the origin. Static analysis (8 December 2026): the engine registers an AI with the ghost system only when the AI is created, and only if the network game is already synched. Thief creates its AIs when the save loads, before the proxy's synch, so no AI is ever ghosted. A remote ghost starts zero-filled, and positions are only sent when they change. Proxy v5 logs both ghost tables every 2 s, and with the `aighost` run option it registers every AI after the synch the way `CreateAI` would. **Not yet tested.** |

Generic Dark network messages for doors, frob/pick-up, object create/destroy, sounds, physics, quest variables, torches and damage exist in Thief's exe and only act on Hosted objects, so doors and loot may sync once ownership is set up and Thief's scripts are kept from firing twice. The analysis estimates 1-2 weeks for doors and loot, 2-6+ weeks for guards driven by the host, and 1-2 months part-time for a rough single-mission demo. The biggest risks are the guards (AI proxies after an independent load), Thief's single-player scripts (loot totals, objectives), stealth rules that only know the local player, and save/load, which multiplayer doesn't support.

## Files

- `dxgi_proxy.c`, `tfc_stub.asm`: the proxy. Forwards all `dxgi.dll` exports to the system DLL, and only acts when the command line contains `-multiplayer`. It checks the game's code bytes before touching anything, so other exe builds are left alone. Logs to `Saved Games\Nightdive Studios\Thief Remastered\tfcoop_<pid>.log`.
  Build in a VS 2022 x64 prompt (`vcvars64.bat`):
  `ml64 /nologo /c /Fo tfc_stub.obj tfc_stub.asm`
  `cl /nologo /O2 /W3 /LD dxgi_proxy.c tfc_stub.obj /Fe:dxgi.dll /link /NOLOGO`
- `probe/`: test-only DML and Squirrel (avatar archetypes, an on-screen and log probe, puppet experiments). Copied to `res\` during a run.
- `coop_run.ps1 <tag> [probe]`: one full two-copy test on this PC. Starts the host through Steam, starts the client directly from the exe (needs a temporary `steam_appid.txt`), joins, loads the Quick Save on both (never File 1), walks each player, takes screenshots and prints both proxy logs. Removes `dxgi.dll`, `steam_appid.txt` and `res\` at the end.
- `coop_run.ps1 <tag> probe manual`: same setup, then hands both windows to the user; ends when both are closed. The probe logs every door and loot change (client lines are relayed into the host's darkscript.log as `[COOP][remote]`).
- `ghidra/`: headless Ghidra helpers (`gh.sh dec <exe> <out> <rva|name>...`, names file). Set `GH_PROJ` to use a project copy for parallel work.
- `mp2.ps1`: input and focus helper for two Thief windows (used by `coop_run.ps1`).

Screenshots go to `%TEMP%\tfcoop_runs\<tag>_*.png`.

## Things learned the hard way

- Scripts can't write files (`cannot open file` for `user:` paths). Use `print()` and `DarkUI.TextMessage`.
- The second copy's logs are lost because both copies share `kexengine.log` and `darkscript.log`. The probe shows its state on screen instead.
- `quick_load`, `zoominsome` and `dump_tagblocks_vals` are strings in the exe but not console commands.
- A console crash once sent typed keys to the browser. `mp2.ps1 cmd` checks that Thief is the foreground process before typing.
