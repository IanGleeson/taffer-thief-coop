# In-game co-op menu: options (read-only research, 2026-12-08)

Static research only: nothing was launched. Scratch evidence (decompiles, string dumps, extracted kpf text) went to the session scratchpad and may be gone.

## Recommendation
- **A. RmlUi/Lua co-op screen** loaded from `<game>\local\`, which the engine mounts when started with `-local`. FUN_14015e3b0 mounts base, thief, thiefee and t1vault kpfs, then `<basepath>/local` if `-local` is given.
  - Hook through `menu/lua/modscript.lua`. It is an empty file ("-- Mods can override this file") loaded by main.rml, main_extras.rml and tpl_dialog.rml. Wrap `main.on_load` and add a "Co-op" link to the main menu.
  - Our own coop.rml and coop.lua can reuse base.kpf's templates and rcss.
  - Plus proxy patches: force the `-local` mount, skip the `no_network` check, make the default `net_media` "lan", and switch co-op on when `kpf:/mods/tfcoop` is enabled in cam_mod.ini.
  - Effort: 1-2 days for the screen, 0.5-1 day for the proxy.
- **B. Squirrel in-mission panel** (players, host or client, Leave via `Debug.Command("net_leave")`). Effort: 1-2 days.
- **C. Fallback:** an ImGui overlay drawn by the proxy (hook Present). Effort: 3-5 days.
- **D. Stopgap:** auto host/join at startup. netman Init (FUN_1404a9770) reads the `net_host` and `net_client` config vars.
- Mod kpfs cannot override menu files: they are mounted under `kpf:/mods/<name>/`.

## Lua bindings (kexRmlContainer::OnInit FUN_1401ddc60)
- `kex.*` functions: swap_menu, open_dialog, swap_dialog, push_menu, pop_menu, close_menu, close_dialog, get_document_stack_depth, get_document_path, get_document_from_top, **execute** (dialog_quit.rml uses `kex.execute('quit')`), right_mouse_back, animate, reload_all_documents, **cvar_get**, **cvar_set** (KEX cvars only).
- RML events: ev_execute with a `kex-command` attribute, plus ev_menu, ev_dialog, ev_push_menu and so on.
- Dark config vars are set through console commands (`set`, `unset`, `get`, `ifdef`, `ifndef`, `eval`).
- `thief.load_game(slot)` and `thief.start_game(mission, diff, loot)` exist. `dofile`/`loadfile` are present; there is no io/os library.
- `no_network` is only read in the cNetManager constructor (FUN_1404ac0a0) at startup. `net_media` is copied once at Init. The menu cannot change either: the proxy or a user cam.cfg must.
- `-multiplayer` only feeds the `kexmultiplayer` command (FUN_1400ac320). Today it is just the proxy's on-switch.

## SS2R compared with T1R
- SS2R's flow: multi_driver, multi_main, host_config, create/load lobby, join lan/code/search, player_list, loading. It is driven by native code (ev_shock2_multi_driver, shock2_multi_session/roomcode/loading/driver data models, save transfer).
  - **Missing in T1R:** that native code and the StartGame, LoadGame and NetSaveData messages.
- **Present in T1R:**
  - kexMultiplayerManager with lan and local lobby drivers;
  - the player-slot module (`shock2_multi_players` data model, `<shock2_playerslot>`);
  - the kex_input text field;
  - the net_host, net_client and net_leave commands;
  - the net option cvars;
  - player-host.png and the latency icons in base.kpf.
- **Minimum T1R flow:**
  - host runs `net_host`, then `thief.load_game`;
  - client runs `net_client <ip>`, then loads the same save;
  - the proxy's synch waits for both;
  - optional Squirrel check that both loaded the same save.

## Live tests needed (in order)
1. Does `-local` mount `local\`, and does `local\menu\lua\modscript.lua` override base.kpf's copy?
2. Does `kex.execute` pass arguments (`net_client 127.0.0.1:5069`)?
3. Does a user cam.cfg replace the `-lg-unset`/`-lg-set` launch options, or are proxy patches needed?
4. Does hosting and joining work without `-multiplayer`?
5. Does `shock2_multi_players` fill with LAN players?
6. Can the client load a save right after `net_client`?
7. Can Squirrel read a config var set from Lua (`DarkGame.ConfigIsDefined`)?
