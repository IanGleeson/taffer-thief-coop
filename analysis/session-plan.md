# Starting a co-op session without the console: plan (9 December 2026)

Agreed with the user on 9 December 2026. Research behind it: `menu.md`.

## Problem

Today a session needs:
- launch options `-multiplayer -lg-unset no_network -lg-set net_media=lan` (`-multiplayer` is only the proxy's on-switch, `dxgi_proxy.c` DllMain);
- console `net_host` / `net_client ip:port`;
- both players loading the same save by hand. This only works in tests because both copies share one Saved Games folder.

Nothing in Thief tells a client what to load (System Shock 2's StartGame, LoadGame and NetSaveData messages are missing). No Squirrel runs at the menu, and the menu's Lua has no network API. So the proxy is the go-between. It gets a control channel of its own on **TCP 5069** (the game uses UDP 5069, so one router rule covers both) for the version check, "load this", the save transfer and "partner left". The same channel doubles as the test-driving pipe planned in the RE tooling notes.

## Player flow

1. Install once: `tfcoop.kpf` (avatar DML, net script, config), `dxgi.dll` in the game folder, the menu files. Enable TFCOOP in Mods (+17 characters, mod_path 192 of 255).
2. Main menu > Co-op > **Host**: choose a save or a new mission (mission + difficulty). The screen shows "Your address: 192.168.x.x:5069" and the player list. **Start** unlocks when the partner has joined and the checks pass.
3. Co-op > **Join**: an address field that remembers the last one, then Connect. It shows the host's choice and a status line ("Receiving save… 40%").
4. The host presses Start. The save goes into a **dedicated co-op slot** on the client, never over the client's own saves. Both copies load it, and the proxy's synch runs as now.

## Decisions (user, 9 December 2026)

| Question | Decision |
|---|---|
| What the host can start | A save and a new mission. The save is the main path, so a campaign can continue across sessions. |
| The client's gear | A copy of the host's Garrett (inventory, gold), since that's what loading the same save gives. Fine for v1. |
| Saving | Host only, into the co-op slot. The client's saves are blocked. |
| Partner drops | Prompt: wait, continue alone, or leave. |
| Reach | LAN and direct IP (port forward or VPN) for v1. UPnP later. |
| Distribution | Manual zip (kpf + dxgi.dll + menu files). The Workshop can't ship the DLL. |

## Must-have (v1)

1. **Always-on proxy.** Activates when `tfcoop` is in cam_mod.ini `mod_path`. Patches the `no_network` check (read once, in the cNetManager constructor FUN_1404ac0a0), the `net_media` default ("lan") and the player limit itself.
2. **Co-op screen.** RmlUi + Lua through `menu/lua/modscript.lua`: a Co-op link on the main menu, plus coop.rml/coop.lua. Lua calls the proxy with `kex.execute('tfcoop_… args')` (registered console commands) and reads its state with `kex.cvar_get`.
3. **Handshake** before Start: exe build, proxy version, mod list with versions. A mismatch means different object ids and a quiet desync.
4. **Start for both**: new mission (`thief.start_game`) and load save (transfer, then `thief.load_game`).
5. **"Waiting for partner…"** instead of the silent PAUSED while one copy is still loading. This covers the loadout screen between missions too.
6. **Partner leaves or crashes**: detect it, show a message, offer wait, continue alone, or leave. Today the remaining player is probably stuck in the network pause.
7. **Leave session**: both copies return to the menu cleanly, without restarting the game.
8. **Mission success and the next mission**: debrief → loadout → next mission. Only failure (`TfcEndNow`) is tested.
9. **Saving**: host only, into the co-op slot. Saving during a network game is untested.

## Polish (after v1)

- LAN discovery (the lan lobby driver probably searches), so no IP typing on a LAN.
- Ping in the player list (latency icons are in base.kpf).
- Death settings (`tp_coop.json`) on the Host screen. The host's values already reach the client.
- Partner marker: a name tag or off-screen arrow through DrawHUD.
- Internet play: UPnP from the proxy, plus a README section on port forwarding and Tailscale.
- Co-op autosave at mission start.
- A real avatar model instead of `thiefsw`.

Separate track, not blocking: gongs, rope arrows, runtime-created object ids.

## Order of work

0. **Live tests** (one session): the seven in menu.md, plus:
   - Does the proxy win the race against the `no_network` read (it waits for SteamStub to unpack)?
   - Does `res\menu\` override the menu without `-local`?
   - Can an RmlUi document poll something every frame?
   - Where do save slots live, and can the proxy write one?
   - Does saving in a network game work?
1. **Always-on proxy.** Testable at once with the console.
2. **Control channel** plus the client loading the save automatically. This removes the hand steps even before there's a UI.
3. **Co-op screen.**
4. **Robustness**: disconnects, leaving, mission changes, mismatches.
5. **Polish.**

Rough size: steps 1 and 2 are a few sessions, step 3 one or two, step 4 two or three.

## Step 0 results (9 December 2026, runs m1-m4, `menutest.ps1`)

| Question | Answer |
|---|---|
| Does `res\menu\` override the menu? | **No** (m1). The menu's file system is the Kex one, not Dark's `uber_mod_path`. (The older note that menu files load from res\ was wrong.) |
| Does `-local` mount `<game>\local`, and does `local\menu\lua\modscript.lua` override base.kpf's? | **Yes** (m2, m3). The extra main-menu link works (`main.on_load` wrapped). `doc:CreateElement` returns an owning pointer: use the element `InsertBefore`/`AppendChild` return. Lua errors appear in kexengine.log as `[rmlui] WARN` with a traceback. |
| Can the proxy force `-local` without the launch option? | Yes, statically: the only check is `je` at 0x15E45E (`0F 84 7D 01 00 00`) after `args->Check("-local")` in the mount function 0x15E3B0. The mount runs during engine start-up, after the proxy's DllMain. |
| Does `kex.execute` pass arguments? | **Yes** (m3): `set tfc_lua_test 42` logged "setting 'tfc_lua_test' to '42'". `echo` isn't a console command. |
| Proxy → Lua channel | **`dofile` on a Lua file the proxy writes** (m3). Absolute and relative paths both work (relative = the game folder, the process's working directory). A change made while the page was open showed up on the next poll. `io` and `os` are nil; `require`, `dofile` and `loadfile` exist. `kex.cvar_get` sees Kex cvars only (`net_media` → nil). |
| Can a page poll? | **Yes** (m3): two keyframe animations swapped on `onanimationend` give about 4 ticks a second (19 in ~4.6 s). |
| Save slots | Slot 15 = `saves\quick.sav`, any other slot N = `saves\gameNNNN.sav` (0x42DB00, no range check). **Slot 20 loads fine** (m4: `game0020.sav` = copy of quick.sav; a state-file change made the page call `thief.load_game(20)`; the mission started). So the client gets a **hidden co-op slot 20** outside the 16 the menu shows, and its own saves are never touched. |
| New mission | `thief.start_game(mission, difficulty, startingLoot)` (mission.lua, mission_new.rml attributes). |
| `no_network` | Two checks, both `je` (`74 1A`) after the config lookup: constructor 0x4AC28F and Init 0x4A9831. → `EB 1A`. |
| `net_media` | Init 0x4A9855: if the var isn't set, the default "internet" is copied from 0xCCFD38 (`movsd xmm0,[rip+82645B]` at 0x4A98D5). Patch the displacement to the exe's own "lan\0" at 0xC2A1BC (`F2 0F 10 05 DF 08 78 00`). The "internet" string itself stays (other code may compare against it). A user-set `net_media` still wins. |
| Proxy timing | The proxy's code check matches in the same millisecond it loads (logs), so the patches can go in DllMain, before any game code runs. |
| Saving during a network game | Not tested yet (needs the two-copy setup; step 2). |

## Progress (9 December 2026, same day)

Steps 0 to 4 are built and tested with two copies on one PC (runs c1-c27, k1-k3; details in `../docs/devlog.md`).

| Step | State |
|---|---|
| 1. Always-on proxy | Done. On with `kpf:/mods/tfcoop` in mod_path (k1-k3: no launch options at all). Single player unchanged (k2, k3: play, quick load). |
| 2. Control channel | Done. TCP 5069, handshake (protocol, exe stamp + size, mod list with kpf sizes), save transfer, READY, BYE, PING, mission END, partner STATE, NOTE. |
| 3. Co-op screen | Done. Host / Join / Connect, address field (remembers the last one), the host uses the game's own Load Game and New Game screens (wrapped `thief.load_game` / `start_game`). Refusals in a small dialog. |
| 4. Robustness | Done: mismatch (names the mod, frees the host), wrong address, partner menu (no pause), partner leaves (End Game) or is lost (kill), mission end decided by the host, client saves refused, no loads during a co-op mission, next mission and New Game by relay, client crash guard. |
| Package | `package.py` → `dist/tfcoop-0.1.0.zip` (dxgi.dll, local/menu, mods/tfcoop.kpf, README). Not published. |

### Changes to the plan

- **Fresh mission starts are relayed.** The plan had the client start a new mission itself (`thief.start_game`). Two copies that do that get different object ids and the client crashed, so the host starts it alone and the proxy sends it as a save (slot 21 on the host, slot 20 on the client). The client therefore skips the briefing and the shop; it plays the host's Garrett anyway.
- **"Partner drops" prompt (wait / continue alone / leave) became fixed behaviour.** The host carries on alone (it owns the world). The client can't: its guards only move on the host, so its mission ends with a message. Waiting for a reconnect would need a player to join a running mission, which isn't possible.
- **Menus no longer pause the partner.** Dark pauses everyone while anyone is in a menu; the proxy lifts that. The host's menu still stops the guards for the client (message shown).

### Still open

- Needs a second PC: a real LAN test, and internet play (port forward, Tailscale/ZeroTier).
- Object 0x43E in Cragscleft (the crash guard's case) is unidentified; the guard takes the other branch, effects unknown.
- Not tested: rope arrows by the other player, gongs; client's Restart on the failure screen (would start the mission alone); the host loading a save from the debrief between missions (client wouldn't follow).
- Polish list unchanged: LAN discovery, ping, death settings on the Host page, partner marker, UPnP, a co-op autosave, a real avatar model.
- The menu text is English only.

### Each player's gold and shop (v11, 9 December 2026)

User: "can we give the other player his own gold/shop/briefing page/bought equipment?", then "do all 3 as config options" (own / shared / split).

- Checks first (run e1, q1/q2): a client's loot pickup lands in its own Garrett (on the host it goes into the client's avatar); quest values sync both ways; `shock_quicksave_slot` doesn't exist; quick_load is `0x43FC00(path)`; the client can go through its own briefing and shop while connected.
- Built: quest-value filter (per-player names stay local), gold setting, loot exchange, the client's shop run and gear swap, `tfcoop_loadslot`, `tfcoop_slog` (script lines in the proxy log), local mount only when the folder exists. Runs e2-e6, k4.
- Fixed on the way: `g_hostEnd` was never reset after the first mission end (the client's "complete" hold and partner-left notes from the second mission on).
- Open: a session started from a save or New Game: the client's first mission is still a copy of the host's Garrett. Loot objectives ("steal 1000") are judged on the host's copy, which doesn't count the client's loot; not checked yet. The black market offers differ per copy (its seed is per-player now).

### Shop polish, loot goals, gear with saves, shared stock (v12, 9 December 2026)

User: hide the shop-run flash; "check and fix" the open items; "an option to share [the shop's] inventory".

- The flash: the shop run is black from its first frame and shorter; the host's mission fades in.
- First mission of a session: New Game gives the client its own briefing and shop; loading a save gives the client back the gear, loot and own values it had when the host made that save (kept per slot, matched by player name).
- Loot objectives: counted on the host from both players' loot (local stand-in purses for the client's, taken off before the next shop).
- Shop stock: the two shops were the same stock (logged per copy); only the screen order looked different. New host setting: shared stock, live both ways.
- Not handled: an item sold out on one copy can't come back when the partner sells theirs back; a sold-back single (non-stack) item doesn't return.

### Co-op HUD, partner marker, Mods-menu picture (v14, 9 December 2026)

User: "name tag or arrow for your partner - config setting for which/both/none", "a nicer message panel", "a Mods-menu picture".

- Messages: a see-through panel top left with a gold bar, up to three lines that fade out; it also draws while the game waits for the partner.
- Partner marker: each player's own setting (Settings page and `partnerMarker` in tp_coop.json): name over the partner's head (grey behind walls), an arrow at the screen edge when they are off screen, both, or none.
- Mods menu: the game never showed modimage.png for mods in the mods folder (its loader loses the name). The proxy fixes that whenever dxgi.dll is in the game folder, so the Co-op picture is there before the mod is enabled, and the other Taffer mods show theirs too.
- Known: turning instantly (a script teleport) can show the arrow for one frame before the name; with the mouse that frame doesn't happen.

### Mission stats for both players (v15, 9 December 2026)

User: "end-of-mission stats including your partner's loot - plan this out", then "do it, your choice but make it fully featured/nice".

- View Stats in a co-op session: You, the partner and Together side by side for every mission stat, a Gold / Gems / Goods row, the loot there was to find, bodies found (the host's copy), each player's shop money from the mission under the gold setting, and this player's campaign stats. The other player's numbers arrive from their debrief even if they never open View Stats.
- The host's numbers no longer include the partner's loot (the stand-in purses that make loot goals count): mission loot, loot to find, campaign loot and campaign loot to find.
- Found while testing: the client's blackjack does nothing to the host's guards. Client melee (and probably client arrows' damage) needs its own fix; until then the client's knockouts and kills stay 0.

### Client melee and arrows (v16, 9 December 2026)

User: "fix the client's melee (and checking the arrows) next"; during the arrow test: "the arrow require a held down press like the blackjack and the guard is behind a wall" (the test guard was placed along the client avatar's facing on the host, which isn't the client's view; the client now reports its real camera position and heading).

- The client's blackjack knocks guards out (the knockout runs on the host, where the guard's own awareness decides).
- Client arrows hit once (before: twice, once from the client's arrow, once from the host's copy of it). The same holds for the host's arrows on the client's copy.
- The guard turns on whoever hit him, and the stats credit the player who did it (knockouts, damage, kills, innocents).
- Not tested yet: the sword (same damage path as the blackjack's bash), kills, gas/water/fire arrows by the client (their effects come from the host's copy of the shot, as before). The host's copy of a client arrow did less damage than the client's own arrow would have in one shot (2 vs 5; same stimulus strength, probably a different hit spot).

### Combat checks (v16, same day)

User: "Untested - check this. try batch them and any other cheap tests together".

- One batched run (test=combat): host broadhead, client broadhead at a guard who can see and hear, client sword, fire arrow, gas arrow, water arrow at a torch.
- All work: sword hits and a sword kill (credited), fire arrow (one hit), gas arrow (knockout, credited), water arrow (torch out on both copies), guards turn on whoever hit them.
- Two fixes from it: a fire arrow's explosion was still applied twice (only the hand-held weapon's damage is sent now), and the host's copy of a client arrow was missing the sneak-attack bonus (now applied, so a client arrow hits as hard as a host arrow).
- Still untested: mines and flash bombs thrown by the client, and objects the client throws or knocks onto a guard (damage from those now stays on the client's copy).

### Polish batch (v16, same day)

User: "anything else to polish here?", then "yeah" to a batched run of the gaps.

- Work: noise arrows (the host's guards hear them), rope arrows (a rope on both copies), flash bombs and mines thrown by the client (now relayed; a mine lands where its thrower saw it land; an exploding mine no longer goes off twice), "Detected?" in the client's stats.
- Not verified, needs a person at the client: pickpocketing, carrying a body, lockpicking. Also check whether a body the host carries moves on the client's screen (in a test the client's copy of a knocked-out guard didn't follow the host).
