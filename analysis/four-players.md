# Four players: research (phase 0, 15 December 2026)

Goal set by the user: co-op for up to 4 players (host + 3). This file holds what phase 0 found: what the engine allows, how its traffic flows, and two test runs. The work plan follows at the end.

## Engine limits (static, Ghidra on 1.1.7314; patterns checked in 6B1C7F6F)

All addresses are 1.1.7314 RVAs unless marked.

- **DPlay session slot table (0x14AA870) grows.** Layout: +0 pointer, +8 capacity, +0xC count, +0x10 grow step; it grows in 0x168930 / 0x161F30. The slot index is the DPID. Slots 0 and 1 are reserved, so the host is DPID 2. 0x168930 gives out the lowest free slot from 2 up, so numbers are reused.
- **Join check 0x169213:** live slots from 2 up (host included, joiner not) must be below the limit byte session+0x54. The proxy patches it to the constant MAX_PLAYERS.
- **Lobby (lanLobbyDriver):** a growable member array. Its limit (+0xC0) comes from kexMultiplayerManager+0x40, which the constructor 0x0A3E20 sets to 8.
- **Netman limit net+0x250 = 4.** The constructor 0x4AC0A0 writes `C7 86 50 02 00 00 04 00 00 00` at 0x4AC139 (installed build: RVA 0x4AD559, file offset 0x4AC959; the pattern is unique in both exes). The setter 0x4B0080 (netman vt+0x188) has no callers.
  - The new-player handler 0x4AA1D0 accepts only if `net+0x1C8 == 0 && net+0x1CC < net+0x250`. Otherwise it kicks: reason 0xFC means full, 0xFE means closed.
  - 4 players fit (the 4th joins at count 3). A rejoin while a dead player is still counted needs 5.
- **Player number = DPID - 1.** Numbers are reused, carried as bytes. There are no player bitmasks and no `num-1` index into a small fixed array.
- **Per-player netman data all grows or is a list:**
  - avatar table net+0x230 (count +0x238);
  - number -> object cache net+0x23C;
  - the NetPlayer property;
  - send queues +0x2E0 / +0x2F0;
  - the ghost hashes.
- **Smallest fixed cap found:** the AI target candidate list (0x3F04A0), local player + 6 others.
- **Synch and pause compare counts only:**
  - StartSynch: `players <= startSynchs`;
  - synch done: `finishSynchs == players - 1`;
  - pause 0x4B3EC0: `NumPlayers <= remoteInGame + localInGame`.
- **Avatar archetype:** "Default Avatar <player number>" (0x4495E0). zz_coop_avatars.dml now has 1-6.

## Traffic: STAR (static)

- A client only knows the host. MoveToLobby 0x105090 makes one udpLobbyPlayer node, the host. Other players are plain lobbyPlayer_s entries with no address, and the DPlay type-3 table carries ids only.
- A client's send to another client or to everyone goes as ONE datagram to the host on channel 0x84 ("redirect", 0x105940: `[srcId, count, ids..., origChannel, flags, payload]`).
- The host's ProcessPlayerMessage 0x10EB40 case 0x84 delivers it locally and re-sends it to each other target, keeping the original sender. Reliability is handled per hop.
- Only the host accepts packets from unknown addresses (0x80 connect / 0x81). A client drops everything that isn't from the host.
- **For the Steam tunnel:** clients stay as they are (one peer, `net_client 127.0.0.1:<bridge>`). The host needs one loopback UDP socket per remote player (the engine tells peers apart by source port), all sending to 5069; replies coming back on a socket's port go to that player. The proxy relays nothing.
- **Cost:** client-to-client traffic takes two hops, and the host's upload grows with each player.

## Test runs (D:\ThiefTest, `mpn_run.ps1`, console session: net_host / net_client, each copy loads File 6)

The test is `test=nplayers` in tests/zz_coop_tests.nut: player 2 walks the 8 s cycle, player 3 steps aside, and every copy logs every player's object and position plus guards 252/286/302 every 2 s.

- **np1, 3 copies, proxy MAX_PLAYERS 3:** players=3 on all copies. Synch done on all at 14:42:22 (`remoteInGame 0 -> 2`). Unpaused. Every copy has all 3 player objects at matching positions, player 2's walk is seen by both others, and guard 252 matches within 0.2 ft. No crash, kick or assert. As expected, the 2-player script switched its one "partner" between the two others every second.
- **np2, 4 copies, MAX_PLAYERS 5, Default Avatar 5/6:** players=4. Synch done on all at 14:51:34 (`remoteInGame 0 -> 3`). 25-26 position ticks per copy over ~50 s. Positions match on all four (player 2's walk at t20: -11.1/-11.2 on every copy). Guard 252 matches over its whole patrol (t50: -2.4/-2.5, -45.0). No errors. One PC ran four copies at 1280x720.

## Plan (agreed 2026-12-15: target 4 players)

1. **Identity:** a stable seat 1-4 per player (host assigns it at the hello, keyed by name / Steam id; a rejoiner gets the same seat back). Seat -> avatar tables in proxy and script. "partner" becomes "others", with one code path for 2-4 players.
2. **Session (protocol 8):**
   - up to 3 client connections;
   - messages carry a seat; the host relays client-to-client events;
   - save relay and READY wait for all clients, with a timeout that drops the slow one;
   - late join for any seat;
   - a client leaving doesn't end the others' mission;
   - netman limit net+0x250 -> 5, by signature;
   - host setting for the most players allowed (2-4).
3. **Game rules:** death rule with N players, gold split by N, one stand-in purse per client, stats page for 4, credits and blame per seat.
4. **Menu and HUD:** players list, a name tag per player, compass, a different look per player by default.
5. **Steam tunnel:** a peer table, one game bridge socket per remote player on the host.
6. **Tests:** mpn_run.ps1 grows into the N-copy coop_run; the 2-player runs again as regression; a real test with 3-4 people.

Open user decisions: the death rule (fail when one player dies or when all are dead) and the compass (every player or the nearest).

## Phase 2 design (session layer, 15 December 2026)

Steps: **2a** connections (this round), **2b** relays and the menu (shop, stats, gold for N, players list), then phase 3 (Steam tunnel peers).

2a, tfc_session.c (protocol 8):
- `Peer g_peers[TFC_MAX_PEERS]` (3 on the host, slot 0 = the host on a client): socket, receive buffer, last rx, handshake time, send failure, READY wait, hello passed, engine number, seat, name / address / via, ping, state / page, loot, live loot, stats. `g_cur` = the peer whose message is being handled; replies go to it.
- `S.peer` becomes the number of peers past the handshake (truthy as before). `S.peerName` holds everyone's names for messages ("Ann", "Ann and Bob", ...).
- Host: accepts up to maxPlayers - 1 clients (host setting maxPlayers 2-4, default 4); refuses with "full" past that, and while another player is joining a running mission (one late join at a time).
- Host -> all: settings, info, cfg, notes, end, state, reload, fresh, netgo, start saves (sent to each, the start goes on when every peer answered READY; a peer that doesn't within 90 s is dropped for a load for everyone).
- **Seats:** the host gives each client a seat 2-4 (M_SEAT; a returning name gets its seat back). Each copy's link / partner / players files are named by seat (`tfcoop_link_p<seat>.txt`, two clients on one PC no longer share a file); the proxy puts the seat in quest value `tp_coop_seat` for the script.
- **Engine number:** each client sends its engine player number (M_ME) once the game's session has one. The host sends everyone the roster (M_ROSTER "num name;..."), written to `tfcoop_players_p<seat>.txt` for the script's names.
- Routing: credits go to the peer with that engine number (0 = all); a knockout (M_STIM) takes its sender's number, and the host uses that player's stand-in. Live loot on the host is the sum of the clients'.
- Gear: kept per player name (several sections in tfcoop_gear_<slot>.txt), each joiner gets its own.
- A peer leaving: link "gone <num>" (the script hides that player); the host goes on; a client whose host leaves ends as before.
- netman limit net+0x250 4 -> 5 (constructor immediate, found by a unique byte pattern).
