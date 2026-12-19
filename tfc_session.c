// tfc_session.c: co-op session control channel (proxy v10). #included by tfcoop.c (one translation unit).
//
// Thief has no "host tells the clients what to load" message (System Shock 2's StartGame/LoadGame/NetSaveData
// are missing), and the menu's Lua has no network API. So the proxy runs a small TCP channel of its own on
// TFC_PORT (the game's UDP traffic uses the same port number, so one router rule covers both):
//   - handshake: protocol, game build and mod list must match, or both sides are told why not; player names;
//   - start: the host sends the chosen save; the client stores it in the hidden co-op slot 20
//     (saves\game0020.sav, outside the 16 slots the menu lists) and answers READY, then both menus load.
//     A fresh mission start on the host is saved to slot 21 and relayed the same way (tfcoop.c);
//   - ping/pong (latency), each side's state (in a mission / in the game menu / Co-op page open), what is being
//     played, the host's death settings, mission end;
//   - partner left: BYE, a closed connection or 15 s of silence.
// LAN search: hosts answer "TFCOOP?" broadcasts on UDP TFC_LAN_PORT.
// v18 internet play (tfc_tunnel.c): Host also makes a Steam lobby (invites, friends' "Join Game", a join code);
// a partner who joins that way reaches us through Steam's networking, and the tunnel hands this thread an
// ordinary loopback socket for the same control channel.
//
// The menu talks to us with Kex console commands (registered in tfcoop.c):
//   tfcoop_ui <key>      the co-op page's id; we write our state to tfengine\tfcoop\state_<key>.lua, which the
//                        page reads with dofile about four times a second
//   tfcoop_page 0|1      the page was hidden / shown (the partner sees "on the Co-op page")
//   tfcoop_host          listen for a partner
//   tfcoop_join <addr>   connect to a host (name or IP, optional :port; a join code; steam:<lobby id>)
//   tfcoop_invite        host: the Steam overlay's invite list for our lobby
//   tfcoop_start <spec>  host: "save:<slot>", "fresh" (it starts a new mission itself)
//   tfcoop_info <text>   host: what is being played, shown on both pages
//   tfcoop_set <k>=<v>   death settings (Saved Games\...\tp_coop.json)
//   tfcoop_copy [code]   host: the address (or the join code) to the clipboard
//   tfcoop_scan 0|1      look for hosts on the local network and Steam friends hosting
//   tfcoop_leave         end the session (the page also runs net_leave)
// The mission script reports the mission it is in with Debug.Command("tfcoop_mission", text) (Dark command).
// The page itself runs the game's own net_host / net_client / load_game / start_game.

#include <winsock2.h>
#include <ws2tcpip.h>
#include <shlobj.h>
#include <knownfolders.h>
#include <time.h>
#include <bcrypt.h>
#pragma comment(lib, "bcrypt.lib")   // v40: the join key
#pragma comment(lib, "ws2_32.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "user32.lib")

#define TFC_PROTO       12   // v58: the hello's plugins / plugsend, want=plugins:..., M_PLUG (Taffer's Engine plugins, tfc_plugget.c); v45: M_VO (Garrett's lines sent as lines, not as sound); v44: the host's mods (hello modsend, want=mods:..., tfc_modget.c); v43: M_READYME/M_READYALL (lobby ready check), the LAN answer's players + info fields; phase 2 (4 players): M_SEAT, M_ME, M_ROSTER, M_LOOT with a count; v27: M_CFG; v28: its 0xFFFF "not shared" count; v37: M_RELOAD; v40: the join key (hello, tunnel HELLO, codes, LAN answer); v42: M_NETGO (joining a running mission)
#define TFC_PORT         5069
#define TFC_LAN_PORT     5070
#define TFC_COOP_SLOT    20
#define TFC_RELAY_SLOT   21   // host: a freshly started co-op mission, saved for the client (saves\game0021.sav)
#define TFC_MAX_MSG      (64u << 20)   // a save is about 2.5 MB; refuse anything absurd
#define TFC_RECENT       5
#define TFC_LAN_MAX      8
#define TFC_KEY_LEN      5    // v40: the host's join key, base32 (25 bits; a wrong guess costs a second, see KeyFailRecent / g_keyFailAt)
#define TFC_LOOT_MAX     100000   // v40: a partner's loot figure above this (or below 0) is refused

enum { M_HELLO = 1, M_START_SAVE = 2, /* 3 was M_START_MISSION, never sent (v40: removed) */ M_READY = 4, M_BYE = 5, M_PING = 6, M_END = 7,
       M_STATE = 8, M_NOTE = 9, M_PONG = 10, M_INFO = 11, M_SETTINGS = 12, M_LOOT = 13,
       M_LOOTLIVE = 14, M_FRESH = 15, M_GEAR = 16, M_GEARLOAD = 17, M_SHOP = 18, M_STATS = 19,
       M_STIM = 20, M_CREDIT = 21,
       M_BUSY = 22,       // v19 host -> a second joiner: already playing with someone (text); v40: or a wrong key
       M_LOADFAIL = 23,   // v19 client -> host: the save couldn't be stored or loaded (text)
       M_CFG = 24,        // v27 host -> client: the host's tp_*.json settings files (see CfgSend)
       M_RELOAD = 25,     // v37 host -> client: int 1 = the host loads a save, 2 = restarts the mission, during a co-op mission
       M_NETGO = 26,      // v42 host -> client: join the game's own session now (net_client). In a running mission only once the host lets them in
       M_SEAT = 27,       // phase 2 host -> client: int seat (2-4), names the client's files (tfcoop_link_p<seat>.txt, ...)
       M_ME = 28,         // phase 2 client -> host: int, our engine player number (net+0x200), once the game's session has one
       M_ROSTER = 29,     // phase 2 host -> clients: "<num> <seat> <name>\n" per player (the host first): names for the scripts
       M_PSTATS = 30,
       M_LJOPEN = 31,
       M_FMINFO = 32,     // fan mission download (tfc_fmget.c), host -> client: "<bytes>\n<file>\n"
       M_FMDATA = 33,     // host -> client: the next piece of the file
       M_FMEND = 34,      // host -> client: uint32 CRC-32 of the whole file
       M_FMACK = 35,      // client -> host: uint64 bytes written so far
       M_READYME = 36,    // v43 client -> host: int 1 = ready in the lobby, 0 = not
       M_READYALL = 37,   // v43 host -> clients: "<seat>:<0|1>," per client (S.ready); the host itself needs no flag
       M_VO = 38,
       M_PLUG = 39 };     // v58 both ways: a message of another plugin's (tfcoop_api.h; tfc_plugget.c): to, from, channel, data       // v45 both ways: int schema - one of Garrett's lines played here; the others play it through their
                          // own voice-over system (the host passes a client's on to the other clients)
       // M_LJOPEN: 4-player batch, host -> the clients already in the game: a player joins our running mission -
                          // their game lets new players in too (each copy's synch closed it, net+1C8; otherwise a client's
                          // game ignores the newcomer and the reloaded mission's synch waits for them for good, run b1)
                          // M_PSTATS: phase 2b host -> clients: another client's mission stats, "<seat>\n<name>\n<stats>" (the stats page)
#define TFC_MAX_PEERS    3   // phase 2: clients on the host (4 players); a client has one peer, the host
enum { R_NONE = 0, R_HOST = 1, R_CLIENT = 2 };
#define TFC_PRE_HELLO_MAX  49152   // v19: before the handshake passes, nothing bigger than a hello is taken (v44: a hello with modsend and want)
#define TFC_MODPATH_MAX    8192    // v26: the mod_path line (the game takes up to 63 paths since the 12 Dec 2026 update)
#define TFC_MODS_MAX       6144    // v26: the hello's mod list, name:bytes for each of up to 63 mods
#define TFC_VERS_MAX       4096    // v33: the hello's modver list, name:version for the mods that have one
#define TFC_HANDSHAKE_MS   20000   // v19: a connection that hasn't passed the handshake by then is dropped
#define TFC_READY_MS       90000   // v19: host: the client confirms a save it was sent within this
#define TFC_SEND_TIMEOUT   15000   // v19: a blocked send (partner's PC vanished) gives up after this
static volatile int g_sesBusy;     // v19: a partner connection exists (the tunnel answers BUSY to Steam joiners)

static CRITICAL_SECTION g_sesCs;
static volatile int g_sesStarted;
static struct {
    // shown to the page
    int role;
    char phase[24];      // idle listening connecting handshake ready mismatch sending waiting loading playing left failed
    char msg[300];
    char addrs[256];     // host: this PC's IPv4 addresses
    char myName[64], peerName[64], peerAddr[64];
    char via[8];         // v18: how the partner is linked: direct / steam / test
    char hostKey[8];     // v40 host: this session's join key (new at every Host; the end of the code)
    char joinKey[8];     // v40 client: the key we join with (from the code, an invite or the code field)
    int peer;            // phase 2: how many peers have passed the handshake (a client: 0 or 1, the host)
    int seat;            // phase 2: our seat (1 host, 2-4 client: from the host's M_SEAT); names our files
    int maxPlayers;      // phase 2 host: 2-4 players in all (tp_coop.json maxPlayers, default 4)
    int myNum, myNumSent;   // phase 2 client: our engine player number, and what the host was told
    char roster[400];    // phase 2: "<num> <seat> <name>\n" for every player (the host's M_ROSTER; the host's own)
    int lootCount;       // phase 2: how many other players partnerLoot adds up (split gold divides by this + 1)
    int pingMs;          // -1 unknown
    int pingLow[3];      // v22: the last three round trips (the resend timer takes the lowest: a stall isn't the line)
    int cmdSeq;          // bumped for every new command for the page
    char cmd[12];        // "load" (slot) or "start" (mission diff loot) - the page runs it once per cmdSeq
    int slot, mission, diff, loot;
    int players;         // netman player count (the game's own session)
    int ingame;          // in a co-op mission (synched, not ended)
    int myState, partnerState;   // 0 no mission, 1 playing, 2 in the game's menu during a mission (M_STATE)
    int myPage, partnerPage, myPageSent;   // Co-op page open
    int xferDir;         // 0 none, 1 sending the save, 2 receiving it
    unsigned xferDone, xferTotal;
    char info[200];      // what is being played ("Lord Bafford's Manor, Expert")
    char modsMine[TFC_MODS_MAX], modsPeer[TFC_MODS_MAX];   // name:bytes,... (shown side by side on a mismatch)
    char versMine[TFC_VERS_MAX], versPeer[TFC_VERS_MAX];   // v33: name:version,... (modinfo.json versions, for the same table)
    int modCount;
    // death settings (host's apply to both; watchView is each player's own)
    char onDeath[16], respawnAt[16], watchView[16];
    char marker[8];          // v14: partnerMarker both / tag / arrow / none (each player's own)
    char dist[4];            // partnerDistance on / off (each player's own)
    char skin[24];           // v17: how this player looks to the other one: the outfit (zz_coop_skins.nut; each player's own)
    char colour[16];         // v17: the outfit's colour ("original", "red", ...; each player's own)
    int respawnDelay;
    double watchDistance, watchHeight; int haveDistance, haveHeight;
    char hostSettings[64];   // client: the host's "onDeath|delay|at|gold"
    char upnp[4];            // v18: on / off - the host asks the router to forward port 5069 (UPnP)
    char share[4];           // v28: on / off - the client uses the host's settings files (host's choice)
    char listing[12];        // v29: listed / unlisted - the host's game shows in everyone's open games list
    char confirm[4];         // v37: confirmLoad on / off - the host is asked before a load during a co-op mission (file only)
    char lateJoin[8];        // v42: ask / yes / no - a player may join while the host is in a mission (host's choice, Settings page)
    int joinAsk;             // v42 host: a joiner waits for our answer (the request's number; 0 = none)
    int netGo;               // v42 client: the host said we may join the game's own session now
    int reqJoinAnswer;       // v42 host: the menu's answer (1 let them in, 2 not now)
    int reqLjFail; char ljFailWhy[120];   // v42 host: the game thread gave up on a late join (why)
    int reloadFail;          // v37 host: co-op reloads that didn't happen (the menu's wait dialog shows why)
    int reloadReady;         // v37 host: the partner has the save (the menu's wait dialog loads it)
    char reloadWhy[120];     // v37 host: why the last one didn't happen
    int synching;            // v37: in a mission that waits for the partner's load (no load or restart then)
    int hostRestart;         // v38 client: the host restarted the mission while we were out of it (fail screen)
    char gold[12];           // v11: own / shared / split - whose loot pays for each player's next shop (host's applies)
    int partnerLoot;         // v11: the partner's loot in the last mission (M_LOOT at their mission end)
    int relayReady;          // v11 client: the host's new mission (relay) is stored in slot 20, not loaded yet
    int saveWaiting;         // v11 client: a save the host chose is stored in slot 20, not loaded yet
    int lastEnd;             // v11 client: how the host's last mission ended (1 failed, 2 complete), until the next one
    int reqLoot, lootToSend;
    int liveOut[3], reqLive, pLive[3];   // v12: our / the partner's loot so far this mission (gold, gems, goods)
    char myStats[800], pStats[800];      // v15: mission stats "key=value;..." (ours, the partner's), for the stats page
    int reqStats;
    struct { int obj, stim, num; float inten; } stimOut[16], stimIn[16];   // v16: knockouts for the owner to run (phase 2: num = whose)
    int nStimOut, nStimIn;
    int voOut[8], nVoOut, voIn[8], nVoIn;   // v45: Garrett's lines (schema ids) to send / to play here (M_VO)
    struct { char name[40]; int amount, num; } creditOut[32], creditIn[32];   // v16: stats the partner earned here (40: DrAchStealHammerDetected); phase 2: num = for whom (0 all)
    int nCreditOut, nCreditIn;
    char shop[12];                        // v12: separate / shared - one shop stock for both (host's applies)
    int shopSeq; char shopLog[100][120]; int nShop;   // v12: the partner's shop moves ("+1|name|price")
    char shopOut[4096]; int reqShop;   // batch D: a queue of lines (one buy or sell-back each)
    char *gearOut; int reqGear;           // v12 client: our gear for the host's saves
    // (phase 2: the clients' gear is in g_gear, by name)
    int myWhere;                          // v13: 3 = in our own briefing/shop (reported as state 3); 4 = watching the campaign ending (state 6)
    int finalMission;                     // the mission being played ends the campaign (its MISSFLAG.STR flags hold "end")
    char partnerFile[96];                 // v13: what tfcoop_partner_p<N>.txt last said
    struct { char addr[128]; char name[64]; } recent[TFC_RECENT];
    int nRecent;
    struct { char addr[64]; char name[64]; char camp[130]; char pl[8]; char info[200]; int port, busy, open, campDiff; ULONGLONG seen; } lan[TFC_LAN_MAX];   // v40 open: listed, no code needed; camp, campDiff: as in the open games list; v43 pl ("2/4"), info (what is played)
    int nLan, scanning;
    int stateSeq;
    // requests from the game thread (console commands)
    char key[40];
    int reqHost, reqJoin, reqLeave, reqStart, reqEnd, reqInfo, reqSettings;   // reqEnd: 1 mission failed, 2 complete
    int reqLoadFail;   // v19 client: the menu couldn't load the host's save
    int reqDrop;       // v20: the game thread gave up on a partner whose load never finished
    char joinAddr[160];   // v41: "<address up to 100> <code up to 40>" from the menu
    char startSpec[64];
    // fan mission downloads (tfc_fmget.c), client: the page's offer after a failed handshake, and the last download
    char fmOffer[8], fmLabel[300], fmFile[128], fmSize[24], fmDoneFile[128];
    unsigned long long fmBytes;
    int fmOfferSeq, fmDoneSeq;
    int fmWs;   // the download under way comes from the Steam Workshop
    // the host's mods (tfc_modget.c), client: the offer "mods" (in fmOffer) - modGet the files to download, modSwap the mods
    // whose file changes here (from the download or the cache), modTarget the host's list in order (name,name,...);
    // modFlow: the offer/download on the page is about mods; modDoneSeq: the files are here, the page switches
    char modGet[2048], modSwap[2048], modTarget[2048];
    char modWs[1024];   // v57 (0.22.0): the host's Steam Workshop mods to get from Steam first ("<id>,<id>")
    char modSum[600];   // what the fix does, a sentence for the mismatch box
    int modFlow, modDoneSeq;
    char shareMods[4];   // host's choice: on = every mod it can send, off = only Taffer's packs (tp_coop.json shareMods)
    // v58 Taffer's Engine plugins (tfc_plugget.c), client: the offer "plugins" (in fmOffer) - plugGet the files to download
    // (name:sha256:bytes,...), plugPlan the next start's choices ("on <name> installed|<sha256>" / "off <name>" lines),
    // plugAsk the files the player is asked about (name|version|bytes|sha256;...), plugFrom the host's name; plugReadySeq:
    // set up, the page asks for the restart. acceptPlugins: this player's choice (default off). rejoin: after such a
    // restart, the game to join (rejoinSeq counts them)
    char plugGet[2048], plugPlan[2048], plugAsk[2048], plugFrom[64];
    int plugReadySeq;
    char acceptPlugins[4];
    char rejoin[200];
    int rejoinSeq;
    // v43 lobby: ready = "<seat>:<0|1>," per client (host: built from its peers; client: the host's M_READYALL);
    // pl = "<players>/<max>" (host, for the open games list and the LAN answer); readyReq/readyWant: tfcoop_ready
    char ready[64], pl[8];
    int readyReq, readyWant;
    int readyGen;      // v43 host: counts ReadyResetAll (the page's Start waits until its own reset has gone through)
    int handshaking;   // v43 host: connections whose hello hasn't passed yet, and Steam links not taken yet (Start waits)
    int dirty;
} S;

static char g_savedGames[MAX_PATH];   // ...\Saved Games\Nightdive Studios\Thief Remastered
// (the game folder is g_gameDir, set from the engine's interface at load (tfc_engine.c) before any co-op thread starts; v46: co-op
// had a second definition here, the same object in this one-file build, and rewrote it from the session thread)

static void SesLock(void) { EnterCriticalSection(&g_sesCs); }
static void SesUnlock(void) { LeaveCriticalSection(&g_sesCs); }

static void SesSet(const char *phase, const char *fmt, ...)   // call with the lock held
{
    if (phase) strncpy_s(S.phase, sizeof S.phase, phase, _TRUNCATE);
    if (fmt) {
        va_list ap; va_start(ap, fmt);
        _vsnprintf_s(S.msg, sizeof S.msg, _TRUNCATE, fmt, ap);
        va_end(ap);
    }
    S.dirty = 1;
    Log("session: %s - %s", S.phase, S.msg);
}

// keep printable characters only (names and texts that come over the network)
static void CleanText(char *s)
{
    for (char *p = s; *p; p++) if ((unsigned char)*p < 32) *p = ' ';
}

// --- the mission script's link file ---------------------------------------------------------------------
// Saved Games\...\tfcoop_link_p<seat>.txt (phase 2: the seat, 1 host, 2-4 a client, M_SEAT; two clients on one PC
// have their own): "<seq> <state>". zz_coop_net.nut reads it every second (scripts can read Saved Games files) and
// acts once per new seq. States: ok, gone (partner's game lost), out (partner left the mission),
// end success / end fail (the host's mission ended), hostmenu / hostback, nosave / noload.
static volatile LONG g_linkSeq;
static volatile int g_hostEnd;   // client: the host ended its mission (1 fail, 2 complete) - lets EndMission through
static int WriteWholeFile(const char *path, const char *data, DWORD size);
static char g_linkLast[32];
static ULONGLONG g_linkLastAt;
static SRWLOCK g_linkLock = SRWLOCK_INIT;   // v19: the game thread and the session thread both write the link file
static void LinkWriteLocked(const char *state, int seat, const char *name);
static int SeatOf(int role, int seat) { return role == R_HOST ? 1 : (seat >= 2 && seat <= 4) ? seat : 2; }   // a client before M_SEAT: 2
static void LinkWriteAs(const char *state, const char *who)   // who: the player the state is about (NULL: everyone else)
{
    int role, seat; char name[64]; SesLock(); role = S.role; seat = S.seat; strcpy_s(name, sizeof name, who ? who : S.peerName); SesUnlock();
    if (role == R_NONE || !g_savedGames[0]) return;
    AcquireSRWLockExclusive(&g_linkLock);
    LinkWriteLocked(state, SeatOf(role, seat), name);
    ReleaseSRWLockExclusive(&g_linkLock);
}
static void LinkWrite(const char *state) { LinkWriteAs(state, NULL); }
// "<seq> <state>\n<partner name>\n" (v20: the name too - the partner file is empty once they are gone)
static void LinkWriteLocked(const char *state, int seat, const char *name)
{
    if (strcmp(state, "start") == 0) { g_linkLast[0] = 0; goto write; }   // v20: a new mission: nothing earlier counts
    // the script reads only the newest line (once a second): a note must not hide a recent end/gone/out
    int major = strncmp(state, "end", 3) == 0 || strncmp(state, "gone", 4) == 0 || strncmp(state, "out", 3) == 0;   // phase 2: "gone <num>"
    int lastMajor = strncmp(g_linkLast, "end", 3) == 0 || strncmp(g_linkLast, "gone", 4) == 0 || strncmp(g_linkLast, "out", 3) == 0;
    if (!major && lastMajor && GetTickCount64() - g_linkLastAt < 3000) { Log("link: %s skipped (keeps %s)", state, g_linkLast); return; }
    // v18: the host's mission end, then the host leaving soon after (its game goes back to the menu, or the link
    // drops): the end must stay, or the client fails a mission the host completed (the script reads once a second)
    if ((strncmp(state, "gone", 4) == 0 || strncmp(state, "out", 3) == 0) && strncmp(g_linkLast, "end", 3) == 0 && GetTickCount64() - g_linkLastAt < 15000) {
        Log("link: %s skipped (keeps %s)", state, g_linkLast); return;
    }
write:;
    char path[MAX_PATH], body[160];
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\tfcoop_link_p%d.txt", g_savedGames, seat);
    _snprintf_s(body, sizeof body, _TRUNCATE, "%ld %s\n%s\n", InterlockedIncrement(&g_linkSeq), state, name);
    // v19: the script may have the file open for its once-a-second read: try a few times, and only count a
    // state as written (it then outranks later notes) when it really is on disk
    int ok = 0;
    for (int i = 0; i < 5 && !ok; i++) { ok = WriteWholeFile(path, body, (DWORD)strlen(body)); if (!ok) Sleep(15); }
    if (!ok) { Log("link: %s NOT WRITTEN (%lu)", state, GetLastError()); return; }
    strncpy_s(g_linkLast, sizeof g_linkLast, state, _TRUNCATE);
    g_linkLastAt = GetTickCount64();
    Log("link: %s", body);
}
static void LinkClear(int seat)   // phase 2: this copy's link, partner and players files
{
    static const char *const kinds[] = { "link", "partner", "players" };
    for (int i = 0; i < 3; i++) {
        char path[MAX_PATH];
        _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\tfcoop_%s_p%d.txt", g_savedGames, kinds[i], seat);
        DeleteFileA(path);
    }
}
static int SesRole(void) { int r; SesLock(); r = S.role; SesUnlock(); return r; }
static int SesPeer(void) { int r; SesLock(); r = S.peer; SesUnlock(); return r; }
static int SesJoining(void) { int r; SesLock(); r = S.joinAsk != 0; SesUnlock(); return r || g_lj; }   // v42: a player is joining our running mission
// v21: requests from the game thread (knockouts, stats, the mission's end, a leave) went out at the session
// thread's next pass, up to 100 ms later. A loopback UDP socket in its select set wakes it at once.
static SOCKET g_wake = INVALID_SOCKET;
static struct sockaddr_in g_wakeAddr;
static void SesWake(void)
{
    if (g_wake != INVALID_SOCKET) sendto(g_wake, "w", 1, 0, (struct sockaddr *)&g_wakeAddr, sizeof g_wakeAddr);
}
static void WakeOpen(void)   // session thread, at start
{
    SOCKET w = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (w == INVALID_SOCKET) return;
    struct sockaddr_in a = { 0 }; int al = sizeof a;
    a.sin_family = AF_INET; a.sin_addr.s_addr = htonl(INADDR_LOOPBACK); a.sin_port = 0;
    u_long nb = 1;
    if (bind(w, (struct sockaddr *)&a, sizeof a) != 0 || getsockname(w, (struct sockaddr *)&a, &al) != 0 || ioctlsocket(w, FIONBIO, &nb) != 0) {
        Log("session: no wake socket (error %d) - requests go out within 100 ms", WSAGetLastError()); closesocket(w); return;
    }
    g_wakeAddr = a;
    g_wake = w;
}
static void WakeDrain(void) { char b[64]; while (recv(g_wake, b, sizeof b, 0) > 0) { } }
// host: tell the client how our mission ended; batch D: also kept for our own menu (hostend: a failed mission's
// Restart is relayed as a new start)
static void SesRequestEnd(int how) { SesLock(); S.reqEnd = how; S.lastEnd = how; S.dirty = 1; SesUnlock(); SesWake(); }

// Batch D: the black market's seed for a co-op New Game (tfcoop_bmseed.txt in Saved Games, read by
// tp_blackmarket.nut when a new campaign has no seed yet). Both players start that campaign on their own copies
// before the network game runs, so the host picks the seed and sends it with M_FRESH. 0 removes the file.
// v27: the host's settings files. Each mod reads config/<name> from its .kpf with the player's own Saved Games
// <name> laid over it; in a session the client must use the HOST's overrides, or the two shops (matched row by
// row on name and price) and the items' behaviour differ. The host sends every tp_*.json it has (M_CFG: u16 count,
// then per file u8 name length, name, u32 size, bytes) before each mission start and at the handshake; the client
// keeps them as tfcoop_cfg_<name> beside its own (never touching those) and lists them in tfcoop_cfg.txt (line 1:
// the time, then the names). tp_config.nut reads that set instead of the player's own files while the list's time
// is fresh: the client rewrites it every minute while connected, so a set left by a crash goes stale by itself.
#define CFG_MAX_FILES   64
#define CFG_MAX_FILE    (256u << 10)
#define CFG_MAX_TOTAL   (1u << 20)
#define CFG_WINDOW_S    150   // the scripts take a set whose list is at most this old (tp_config.nut CoopSet)
static char g_cfgNames[CFG_MAX_FILES * 50];   // client: the names in the current set ("" = none)
static int g_cfgActive;                       // client: a set is in place (it may hold no files: the host has none)
static ULONGLONG g_cfgBeat;

// v40: name is one whole line of the "\n"-separated list (a substring match let "tp_x.json" keep "tp_tp_x.json")
static int ListHasLine(const char *list, const char *name)
{
    size_t k = strlen(name);
    for (const char *p = list; p && *p; ) {
        const char *e = strchr(p, '\n');
        size_t len = e ? (size_t)(e - p) : strlen(p);
        if (len == k && strncmp(p, name, k) == 0) return 1;
        p = e ? e + 1 : NULL;
    }
    return 0;
}

// keep: a "\n"-separated list of names whose tfcoop_cfg_<name> stays (NULL: remove the whole set, list too)
static void CfgClearExcept(const char *keep)
{
    if (!g_savedGames[0]) return;
    char pat[MAX_PATH]; WIN32_FIND_DATAA fd;
    _snprintf_s(pat, sizeof pat, _TRUNCATE, "%s\\tfcoop_cfg*", g_savedGames);
    HANDLE fh = FindFirstFileA(pat, &fd);
    if (fh != INVALID_HANDLE_VALUE) {
        do {
            if (keep) {
                if (_stricmp(fd.cFileName, "tfcoop_cfg.txt") == 0) continue;
                if (strncmp(fd.cFileName, "tfcoop_cfg_", 11) == 0 && ListHasLine(keep, fd.cFileName + 11)) continue;   // after "tfcoop_cfg_"
            }
            char f[MAX_PATH]; _snprintf_s(f, sizeof f, _TRUNCATE, "%s\\%s", g_savedGames, fd.cFileName); DeleteFileA(f);
        } while (FindNextFileA(fh, &fd));
        FindClose(fh);
    }
}
static void CfgClear(void) { CfgClearExcept(NULL); g_cfgNames[0] = 0; g_cfgActive = 0; }

static int CfgNameOk(const char *n)   // tp_[a-z0-9_]+.json: the host chooses names written into our folder
{
    size_t l = strlen(n);
    if (l < 9 || l > 48 || strncmp(n, "tp_", 3) != 0 || strcmp(n + l - 5, ".json") != 0) return 0;
    for (size_t i = 3; i < l - 5; i++) if (!((n[i] >= 'a' && n[i] <= 'z') || (n[i] >= '0' && n[i] <= '9') || n[i] == '_')) return 0;
    return 1;
}

static void CfgWriteList(void)   // client: the list with the current time (also the heartbeat)
{
    char path[MAX_PATH], body[CFG_MAX_FILES * 50 + 32];
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\tfcoop_cfg.txt", g_savedGames);
    _snprintf_s(body, sizeof body, _TRUNCATE, "%lld\n%s", (long long)_time64(NULL), g_cfgNames);
    WriteWholeFile(path, body, (DWORD)strlen(body));
    g_cfgBeat = GetTickCount64();
}

static int SendMsg(int type, const void *data, unsigned len);
static int SendAllMsg(int type, const void *data, unsigned len);   // phase 2
static int ReadWholeFile(const char *path, char **data, DWORD *size);
static void ShareReread(void);
static void CfgSend(void)   // host
{
    if (!g_savedGames[0]) return;
    char share[4]; SesLock(); ShareReread(); strcpy_s(share, sizeof share, S.share); SesUnlock();
    if (strcmp(share, "off") == 0) {   // the host keeps them to itself: count 0xFFFF = "use your own"
        unsigned short none = 0xFFFF;
        SendMsg(M_CFG, &none, 2);
        Log("session: our settings files are not shared (shareSettings off)");
        return;
    }
    char *buf = (char *)malloc(CFG_MAX_TOTAL + 4096);
    if (!buf) return;
    unsigned pos = 2, count = 0;
    char pat[MAX_PATH]; WIN32_FIND_DATAA fd;
    _snprintf_s(pat, sizeof pat, _TRUNCATE, "%s\\tp_*.json", g_savedGames);
    HANDLE fh = FindFirstFileA(pat, &fd);
    if (fh != INVALID_HANDLE_VALUE) {
        do {
            if (strlen(fd.cFileName) > 48) { Log("session: settings: %s skipped (name too long)", fd.cFileName); continue; }
            char name[64]; strcpy_s(name, sizeof name, fd.cFileName); _strlwr_s(name, sizeof name);
            if (!CfgNameOk(name)) { Log("session: settings: %s skipped (name)", fd.cFileName); continue; }
            if (count >= CFG_MAX_FILES || fd.nFileSizeHigh || fd.nFileSizeLow > CFG_MAX_FILE || pos + fd.nFileSizeLow + 64 > CFG_MAX_TOTAL) {
                Log("session: settings: %s not sent (too big, or too many files)", fd.cFileName); continue;
            }
            char path[MAX_PATH], *data = NULL; DWORD size = 0;
            _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\%s", g_savedGames, fd.cFileName);
            if (!ReadWholeFile(path, &data, &size)) continue;
            if (size > CFG_MAX_FILE || pos + size + 64 > CFG_MAX_TOTAL) { free(data); Log("session: settings: %s not sent (it grew)", fd.cFileName); continue; }
            unsigned char nl = (unsigned char)strlen(name);
            buf[pos++] = (char)nl; memcpy(buf + pos, name, nl); pos += nl;
            memcpy(buf + pos, &size, 4); pos += 4; memcpy(buf + pos, data, size); pos += size;
            free(data); count++;
        } while (FindNextFileA(fh, &fd));
        FindClose(fh);
    }
    unsigned short c16 = (unsigned short)count; memcpy(buf, &c16, 2);
    SendMsg(M_CFG, buf, pos);
    Log("session: sent our settings files (%u, %u bytes)", count, pos);
    free(buf);
}

static void CfgReceive(const char *p, unsigned len)   // client
{
    if (len < 2) return;
    unsigned short count; memcpy(&count, p, 2);
    if (count == 0xFFFF) { CfgClear(); Log("session: the host doesn't share its settings files: ours apply"); return; }
    unsigned pos = 2, i;
    g_cfgNames[0] = 0;   // the new set: its files are written over the old ones, then the list, then the rest go
    for (i = 0; i < count && i < CFG_MAX_FILES; i++) {
        if (pos + 1 > len) break;
        unsigned nl = (unsigned char)p[pos++];
        if (nl == 0 || nl > 48 || pos + nl + 4 > len) break;
        char name[64]; memcpy(name, p + pos, nl); name[nl] = 0; pos += nl;
        unsigned size; memcpy(&size, p + pos, 4); pos += 4;
        if (size > CFG_MAX_FILE || pos + size > len) break;
        if (!CfgNameOk(name)) { Log("session: settings: refused the name %s", name); pos += size; continue; }
        char path[MAX_PATH]; _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\tfcoop_cfg_%s", g_savedGames, name);
        if (WriteWholeFile(path, p + pos, size)) { strcat_s(g_cfgNames, sizeof g_cfgNames, name); strcat_s(g_cfgNames, sizeof g_cfgNames, "\n"); }
        pos += size;
    }
    if (i != count) {   // v40: a broken set is not used at all (half of the host's files would mix with ours)
        Log("session: ERROR the host's settings files arrived broken (%u of %u read) - ours apply", i, (unsigned)count);
        CfgClear();
        return;
    }
    g_cfgActive = 1;
    CfgWriteList();
    CfgClearExcept(g_cfgNames);
    Log("session: the host's settings files: %u", (unsigned)count);
}

static void BmSeedWrite(unsigned seed)
{
    if (!g_savedGames[0]) return;
    char path[MAX_PATH], t[24];
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\tfcoop_bmseed.txt", g_savedGames);
    if (!seed) { DeleteFileA(path); return; }
    _snprintf_s(t, sizeof t, _TRUNCATE, "%u\n", seed);
    WriteWholeFile(path, t, (DWORD)strlen(t));
}

// --- paths and files ---------------------------------------------------------------------------------
static void SesPaths(void)
{
    strcpy_s(g_savedGames, sizeof g_savedGames, SaveDir());   // v21: the folder Windows reports (the engine's api->saveDir)
}

static int ReadWholeFile(const char *path, char **data, DWORD *size)
{
    HANDLE h = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) return 0;
    DWORD n = GetFileSize(h, NULL), got = 0;
    char *buf = (char *)malloc(n + 1);
    int ok = buf && n != INVALID_FILE_SIZE && ReadFile(h, buf, n, &got, NULL) && got == n;
    CloseHandle(h);
    if (!ok) { free(buf); return 0; }
    buf[n] = 0; *data = buf; *size = n;
    return 1;
}

static int WriteWholeFile(const char *path, const char *data, DWORD size)   // tmp + replace: readers never see half a file
{
    char tmp[MAX_PATH];
    // v19: a tmp name per thread (the game thread and the session thread can write the same file at once)
    _snprintf_s(tmp, sizeof tmp, _TRUNCATE, "%s.%lu.tmp", path, GetCurrentThreadId());
    HANDLE h = CreateFileA(tmp, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) return 0;
    DWORD put = 0;
    int ok = WriteFile(h, data, size, &put, NULL) && put == size;
    CloseHandle(h);
    if (ok) {   // a reader holding the file open makes the replace fail for a moment
        ok = MoveFileExA(tmp, path, MOVEFILE_REPLACE_EXISTING);
        for (int i = 0; i < 3 && !ok; i++) { Sleep(10); ok = MoveFileExA(tmp, path, MOVEFILE_REPLACE_EXISTING); }
    }
    if (!ok) DeleteFileA(tmp);
    return ok;
}

// The enabled mod list: the mod_path line of cam_mod.ini (whole: the game no longer cuts it at 255 characters).
static int ModPathLine(const char *ini, char *out, size_t n)
{
    out[0] = 0;
    for (const char *p = ini; p && *p; ) {
        const char *e = strchr(p, '\n');
        size_t len = e ? (size_t)(e - p) : strlen(p);
        const char *q = p;
        while (q < p + len && (*q == ' ' || *q == '\t')) q++;
        if ((size_t)(p + len - q) > 9 && _strnicmp(q, "mod_path", 8) == 0 && (q[8] == ' ' || q[8] == '\t')) {
            q += 8;
            while (q < p + len && (*q == ' ' || *q == '\t')) q++;
            size_t m = (size_t)(p + len - q);
            while (m && (q[m - 1] == '\r' || q[m - 1] == ' ' || q[m - 1] == '\t')) m--;
            if (m >= n) m = n - 1;
            memcpy(out, q, m); out[m] = 0;
            return 1;
        }
        p = e ? e + 1 : NULL;
    }
    return 0;
}

// --- player name ----------------------------------------------------------------------------------------
// v29: ISteamFriends. SteamAPI_SteamFriends_v018 gave NULL in a copy started from the exe (D:\ThiefTest,
// 14 Dec 2026) while the other interfaces came; then Steam is asked for "SteamFriends018" directly.
static void *SteamFriendsIface(HMODULE st)
{
    void *f = NULL;
    __try {
        void *(*acc)(void) = (void *(*)(void))GetProcAddress(st, "SteamAPI_SteamFriends_v018");
        f = acc ? acc() : NULL;
        if (!f) {
            int (*user)(void) = (int (*)(void))GetProcAddress(st, "SteamAPI_GetHSteamUser");
            void *(*find)(int, const char *) = (void *(*)(int, const char *))GetProcAddress(st, "SteamInternal_FindOrCreateUserInterface");
            int u = user ? user() : 0;
            if (u && find) f = find(u, "SteamFriends018");
            static int told;   // before Steam is up both give nothing: only worth a line once there is a user
            if (u && !told++) Log("steam: SteamFriends_v018 gave nothing; asked Steam directly: %p", f);
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { f = NULL; }
    return f;
}

// The Steam persona name (steam_api64.dll is already loaded by the game); "Player" without Steam.
static void SteamName(char *out, size_t n)
{
    strcpy_s(out, n, "Player");
    HMODULE st = GetModuleHandleA("steam_api64.dll");
    if (!st) return;
    const char *(*persona)(void *) = (const char *(*)(void *))GetProcAddress(st, "SteamAPI_ISteamFriends_GetPersonaName");
    if (!persona) return;
    __try {
        void *f = SteamFriendsIface(st);
        const char *name = f ? persona(f) : NULL;
        if (name && *name) { strncpy_s(out, n, name, _TRUNCATE); CleanText(out); }
    } __except (EXCEPTION_EXECUTE_HANDLER) { strcpy_s(out, n, "Player"); }
}

// --- death settings (Saved Games\...\tp_coop.json, read by tp_config.nut over the mod's own copy) ---------
static void SettingsPath(char *out, size_t n) { _snprintf_s(out, n, _TRUNCATE, "%s\\tp_coop.json", g_savedGames); }

static int JsonStr(const char *t, const char *key, char *out, size_t n)   // "key": "value"
{
    char k[40]; _snprintf_s(k, sizeof k, _TRUNCATE, "\"%s\"", key);
    const char *p = strstr(t, k); if (!p) return 0;
    p = strchr(p + strlen(k), ':'); if (!p) return 0;
    p = strchr(p, '"'); if (!p) return 0;
    const char *e = strchr(p + 1, '"'); if (!e) return 0;
    size_t m = (size_t)(e - p - 1); if (m >= n) m = n - 1;
    memcpy(out, p + 1, m); out[m] = 0;
    return 1;
}
static int JsonNum(const char *t, const char *key, double *v)   // "key": 12.5
{
    char k[40]; _snprintf_s(k, sizeof k, _TRUNCATE, "\"%s\"", key);
    const char *p = strstr(t, k); if (!p) return 0;
    p = strchr(p + strlen(k), ':'); if (!p) return 0;
    return sscanf_s(p + 1, " %lf", v) == 1;
}

static int MarkerOk(const char *s) { return !strcmp(s, "both") || !strcmp(s, "tag") || !strcmp(s, "arrow") || !strcmp(s, "none"); }
static int SkinOk(const char *s)   // a skin key: lower-case letters and '_' (the script checks it against its table)
{
    size_t n = strlen(s);
    if (n < 1 || n > 23) return 0;
    for (size_t i = 0; i < n; i++) if (!((s[i] >= 'a' && s[i] <= 'z') || s[i] == '_')) return 0;
    return 1;
}

static int LateJoinOk(const char *v) { return !strcmp(v, "ask") || !strcmp(v, "yes") || !strcmp(v, "no"); }   // v42
static void SettingsLoad(void)   // session thread, at start
{
    strcpy_s(S.onDeath, sizeof S.onDeath, "endMission"); S.respawnDelay = 10;   // v32: the original game's rule by default
    strcpy_s(S.respawnAt, sizeof S.respawnAt, "partner"); strcpy_s(S.watchView, sizeof S.watchView, "thirdPerson");
    strcpy_s(S.gold, sizeof S.gold, "own");
    strcpy_s(S.shop, sizeof S.shop, "separate");
    strcpy_s(S.marker, sizeof S.marker, "both");
    strcpy_s(S.dist, sizeof S.dist, "on");
    strcpy_s(S.skin, sizeof S.skin, "garrett");
    strcpy_s(S.colour, sizeof S.colour, "original");
    strcpy_s(S.upnp, sizeof S.upnp, "off");   // v40: off unless the host turns it on (the code and invites need no open port)
    strcpy_s(S.share, sizeof S.share, "on");
    strcpy_s(S.listing, sizeof S.listing, "unlisted");   // v29: code and invites only, unless the host lists it
    strcpy_s(S.confirm, sizeof S.confirm, "off");        // v37: a host's load during a mission goes ahead without asking
    strcpy_s(S.lateJoin, sizeof S.lateJoin, "ask");      // v42: the host is asked before anyone joins a running mission
    strcpy_s(S.shareMods, sizeof S.shareMods, "on");     // the host sends a joiner any mod it lacks (tfc_modget.c)
    strcpy_s(S.acceptPlugins, sizeof S.acceptPlugins, "off");   // v58: no plugin comes from a host unless this player says so
    S.maxPlayers = 4;                                    // phase 2: the host and up to three clients
    char path[MAX_PATH], *t = NULL; DWORD n = 0; double v;
    SettingsPath(path, sizeof path);
    if (!ReadWholeFile(path, &t, &n)) return;
    char s[24];
    // v19: only known values (a hand-edited 16+ character value ended the game: strcpy_s into a 16-byte field)
    if (JsonStr(t, "onDeath", s, sizeof s) && (!strcmp(s, "respawn") || !strcmp(s, "watch") || !strcmp(s, "endMission"))) strcpy_s(S.onDeath, sizeof S.onDeath, s);
    if (JsonStr(t, "respawnAt", s, sizeof s) && (!strcmp(s, "partner") || !strcmp(s, "start") || !strcmp(s, "deathSpot"))) strcpy_s(S.respawnAt, sizeof S.respawnAt, s);
    if (JsonStr(t, "watchView", s, sizeof s) && (!strcmp(s, "thirdPerson") || !strcmp(s, "firstPerson"))) strcpy_s(S.watchView, sizeof S.watchView, s);
    if (JsonStr(t, "gold", s, sizeof s) && (!strcmp(s, "own") || !strcmp(s, "shared") || !strcmp(s, "split"))) strcpy_s(S.gold, sizeof S.gold, s);
    if (JsonStr(t, "shop", s, sizeof s) && (!strcmp(s, "separate") || !strcmp(s, "shared"))) strcpy_s(S.shop, sizeof S.shop, s);
    if (JsonStr(t, "partnerMarker", s, sizeof s) && MarkerOk(s)) strcpy_s(S.marker, sizeof S.marker, s);
    if (JsonStr(t, "partnerDistance", s, sizeof s) && (!strcmp(s, "on") || !strcmp(s, "off"))) strcpy_s(S.dist, sizeof S.dist, s);
    if (JsonStr(t, "skin", s, sizeof s) && SkinOk(s)) strcpy_s(S.skin, sizeof S.skin, s);
    if (JsonStr(t, "colour", s, sizeof s) && SkinOk(s) && strlen(s) < sizeof S.colour) strcpy_s(S.colour, sizeof S.colour, s);
    if (JsonStr(t, "upnp", s, sizeof s) && (!strcmp(s, "on") || !strcmp(s, "off"))) strcpy_s(S.upnp, sizeof S.upnp, s);
    if (JsonStr(t, "shareSettings", s, sizeof s) && (!strcmp(s, "on") || !strcmp(s, "off"))) strcpy_s(S.share, sizeof S.share, s);
    if (JsonStr(t, "listing", s, sizeof s) && (!strcmp(s, "listed") || !strcmp(s, "unlisted"))) strcpy_s(S.listing, sizeof S.listing, s);
    if (JsonStr(t, "confirmLoad", s, sizeof s) && (!strcmp(s, "on") || !strcmp(s, "off"))) strcpy_s(S.confirm, sizeof S.confirm, s);
    if (JsonStr(t, "lateJoin", s, sizeof s) && LateJoinOk(s)) strcpy_s(S.lateJoin, sizeof S.lateJoin, s);   // v42
    if (JsonStr(t, "shareMods", s, sizeof s) && (!strcmp(s, "on") || !strcmp(s, "off"))) strcpy_s(S.shareMods, sizeof S.shareMods, s);
    if (JsonStr(t, "acceptPlugins", s, sizeof s) && (!strcmp(s, "on") || !strcmp(s, "off"))) strcpy_s(S.acceptPlugins, sizeof S.acceptPlugins, s);   // v58
    if (JsonNum(t, "respawnDelay", &v) && v >= 3 && v <= 300) S.respawnDelay = (int)v;   // the range the Settings page offers
    if (JsonNum(t, "maxPlayers", &v) && v >= 2 && v <= 4) S.maxPlayers = (int)v;          // phase 2
    if (JsonNum(t, "watchDistance", &v) && v >= 1 && v <= 50) { S.watchDistance = v; S.haveDistance = 1; }
    if (JsonNum(t, "watchHeight", &v) && v >= -10 && v <= 20) { S.watchHeight = v; S.haveHeight = 1; }
    free(t);
}

// shareSettings and confirmLoad (v37) aren't on the Co-op page: they are set in the file by hand, so they are read
// again where they're used (a change counts from the next start or join, or the next mission) and before the page
// writes the file (kept, not lost).
static void ShareReread(void)   // lock held
{
    char path[MAX_PATH], *t = NULL, s[24] = "on"; DWORD n = 0;
    SettingsPath(path, sizeof path);
    if (!ReadWholeFile(path, &t, &n)) return;
    if (!JsonStr(t, "shareSettings", s, sizeof s) || (strcmp(s, "on") && strcmp(s, "off"))) strcpy_s(s, sizeof s, "on");
    strcpy_s(S.share, sizeof S.share, s);
    if (!JsonStr(t, "confirmLoad", s, sizeof s) || (strcmp(s, "on") && strcmp(s, "off"))) strcpy_s(s, sizeof s, "off");
    strcpy_s(S.confirm, sizeof S.confirm, s);
    free(t);
}

static void SettingsSave(void)   // lock held
{
    ShareReread();
    char body[1200], path[MAX_PATH], extra[120] = "";
    if (S.haveDistance) _snprintf_s(extra, sizeof extra, _TRUNCATE, ",\n    \"watchDistance\": %g", S.watchDistance);
    if (S.haveHeight) { size_t at = strlen(extra); _snprintf_s(extra + at, sizeof extra - at, _TRUNCATE, ",\n    \"watchHeight\": %g", S.watchHeight); }
    _snprintf_s(body, sizeof body, _TRUNCATE,
        "{\n  \"_about\": \"Written by the Co-op page (Settings). Values here are laid over the mod's own config/tp_coop.json.\",\n"
        "  \"settings\": {\n    \"onDeath\": \"%s\",\n    \"respawnDelay\": %d,\n    \"respawnAt\": \"%s\",\n    \"watchView\": \"%s\",\n    \"gold\": \"%s\",\n    \"shop\": \"%s\",\n    \"partnerMarker\": \"%s\",\n    \"partnerDistance\": \"%s\",\n    \"skin\": \"%s\",\n    \"colour\": \"%s\",\n    \"upnp\": \"%s\",\n    \"listing\": \"%s\",\n    \"shareSettings\": \"%s\",\n    \"confirmLoad\": \"%s\",\n    \"lateJoin\": \"%s\",\n    \"shareMods\": \"%s\",\n    \"acceptPlugins\": \"%s\",\n    \"maxPlayers\": %d%s\n  }\n}\n",
        S.onDeath, S.respawnDelay, S.respawnAt, S.watchView, S.gold, S.shop, S.marker, S.dist, S.skin, S.colour, S.upnp, S.listing, S.share, S.confirm, S.lateJoin, S.shareMods, S.acceptPlugins, S.maxPlayers, extra);
    SettingsPath(path, sizeof path);
    if (!WriteWholeFile(path, body, (DWORD)strlen(body))) Log("settings: could not write %s", path);
    else Log("settings: %s %d %s %s, gold %s, shop %s", S.onDeath, S.respawnDelay, S.respawnAt, S.watchView, S.gold, S.shop);
}

// --- recent hosts (Saved Games\...\tfcoop_recent.txt: "address<TAB>name" per line) ------------------------
static void RecentLoad(void)
{
    char path[MAX_PATH], *t = NULL; DWORD n = 0;
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\tfcoop_recent.txt", g_savedGames);
    S.nRecent = 0;
    if (ReadWholeFile(path, &t, &n)) {
        for (char *ctx = NULL, *line = strtok_s(t, "\r\n", &ctx); line && S.nRecent < TFC_RECENT; line = strtok_s(NULL, "\r\n", &ctx)) {
            char *tab = strchr(line, '\t');
            if (tab) *tab = 0;
            if (!*line) continue;
            strncpy_s(S.recent[S.nRecent].addr, sizeof S.recent[0].addr, line, _TRUNCATE);
            strncpy_s(S.recent[S.nRecent].name, sizeof S.recent[0].name, tab ? tab + 1 : "", _TRUNCATE);
            S.nRecent++;
        }
        free(t);
    }
}

static void RecentAdd(const char *addr, const char *name)   // lock held
{
    int i, at = -1;
    for (i = 0; i < S.nRecent; i++) if (_stricmp(S.recent[i].addr, addr) == 0) { at = i; break; }
    if (at < 0) at = S.nRecent < TFC_RECENT ? S.nRecent++ : TFC_RECENT - 1;
    for (i = at; i > 0; i--) S.recent[i] = S.recent[i - 1];
    strncpy_s(S.recent[0].addr, sizeof S.recent[0].addr, addr, _TRUNCATE);
    strncpy_s(S.recent[0].name, sizeof S.recent[0].name, name, _TRUNCATE);
    char body[1200] = "", path[MAX_PATH];
    for (i = 0; i < S.nRecent; i++) {
        size_t o = strlen(body);
        _snprintf_s(body + o, sizeof body - o, _TRUNCATE, "%s\t%s\r\n", S.recent[i].addr, S.recent[i].name);
    }
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\tfcoop_recent.txt", g_savedGames);
    WriteWholeFile(path, body, (DWORD)strlen(body));
}

// --- handshake --------------------------------------------------------------------------------------
// "proto=2\nexe=<stamp>-<size>\nmods=name:bytes,name:bytes\nname=<player>\n"
// the game build as the hello gives it ("6B1C7F6F-0F8C8000": exe time stamp, image size); v29: also in the lobby data
static void ExeStamp(char *out, size_t n)
{
    unsigned char *img = (unsigned char *)GetModuleHandleW(NULL);
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(img + ((IMAGE_DOS_HEADER *)img)->e_lfanew);
    _snprintf_s(out, n, _TRUNCATE, "%08lX-%08lX", (unsigned long)nt->FileHeader.TimeDateStamp, (unsigned long)nt->OptionalHeader.SizeOfImage);
}

// v33: a mod's version for the mismatch table: "version" in its modinfo.json (what Extras > Mods shows), from
// mods\<name>.kpf (a zip: only a stored entry is read - every mod seen so far stores modinfo.json) or from a
// mods\<name>\ folder. Only the characters a version uses are kept. "" when there is none.
#define TFC_VER_LEN 16
static void VersionFromJson(const char *t, size_t len, char *out, size_t n)
{
    out[0] = 0;
    const char *end = t + len;
    for (const char *p = t; p + 9 <= end; p++) {
        if (memcmp(p, "\"version\"", 9) != 0) continue;
        const char *q = p + 9;
        while (q < end && (*q == ' ' || *q == '\t' || *q == '\r' || *q == '\n')) q++;
        if (q >= end || *q != ':') continue;
        q++;
        while (q < end && (*q == ' ' || *q == '\t' || *q == '\r' || *q == '\n')) q++;
        if (q >= end || *q != '"') return;
        size_t m = 0;
        for (q++; q < end && *q != '"' && m + 1 < n; q++) {
            char c = *q;
            if ((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '.' || c == '-' || c == '+' || c == '_') out[m++] = c;
        }
        out[m] = 0;
        return;
    }
}
static int ReadAt(HANDLE h, unsigned long long off, void *buf, DWORD len)
{
    LARGE_INTEGER li; li.QuadPart = (LONGLONG)off;
    DWORD got = 0;
    return SetFilePointerEx(h, li, NULL, FILE_BEGIN) && ReadFile(h, buf, len, &got, NULL) && got == len;
}
// One file from a .kpf/.zip (a stored entry: the game's kpfs and ours are stored): 1 and *data (malloc'd) and *size; -1 the
// entry is there but compressed; 0 not there (or not a zip). entry: the path inside, forward slashes, any case.
static int ZipReadStored(const char *path, const char *entry, char **data, DWORD *size, DWORD maxSize)
{
    *data = NULL; *size = 0;
    HANDLE h = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) return 0;
    unsigned char *tail = NULL, *cd = NULL;
    int r = 0;
    size_t en = strlen(entry);
    do {
        LARGE_INTEGER sz;
        if (!GetFileSizeEx(h, &sz) || sz.QuadPart < 22) break;
        DWORD tl = (DWORD)(sz.QuadPart < 22 + 65535 ? sz.QuadPart : 22 + 65535);   // the end record, after a comment of up to 64 KB
        tail = (unsigned char *)malloc(tl);
        if (!tail || !ReadAt(h, (unsigned long long)sz.QuadPart - tl, tail, tl)) break;
        int e = -1;
        for (int i = (int)tl - 22; i >= 0; i--) if (memcmp(tail + i, "PK\5\6", 4) == 0) { e = i; break; }
        if (e < 0) break;
        DWORD cdSize, cdOff; memcpy(&cdSize, tail + e + 12, 4); memcpy(&cdOff, tail + e + 16, 4);
        if (cdSize == 0 || cdSize > (32u << 20) || (unsigned long long)cdOff + cdSize > (unsigned long long)sz.QuadPart) break;   // (zip64: not read)
        cd = (unsigned char *)malloc(cdSize);
        if (!cd || !ReadAt(h, cdOff, cd, cdSize)) break;
        for (DWORD p = 0; p + 46 <= cdSize; ) {
            if (memcmp(cd + p, "PK\1\2", 4) != 0) break;
            WORD method, nl, xl, cl; DWORD csize, usize, lho;
            memcpy(&method, cd + p + 10, 2); memcpy(&csize, cd + p + 20, 4); memcpy(&usize, cd + p + 24, 4);
            memcpy(&nl, cd + p + 28, 2); memcpy(&xl, cd + p + 30, 2); memcpy(&cl, cd + p + 32, 2); memcpy(&lho, cd + p + 42, 4);
            if (p + 46 + nl > cdSize) break;
            if (nl == en && _strnicmp((const char *)cd + p + 46, entry, en) == 0) {
                unsigned char lh[30];
                if (method != 0 || csize != usize) { r = -1; break; }
                if (csize > maxSize || !ReadAt(h, lho, lh, 30) || memcmp(lh, "PK\3\4", 4) != 0) break;
                WORD lnl, lxl; memcpy(&lnl, lh + 26, 2); memcpy(&lxl, lh + 28, 2);
                char *d = (char *)malloc(csize + 1);
                if (d && (csize == 0 || ReadAt(h, (unsigned long long)lho + 30 + lnl + lxl, d, csize))) { d[csize] = 0; *data = d; *size = csize; r = 1; }
                else free(d);
                break;
            }
            p += 46 + nl + xl + cl;
        }
    } while (0);
    free(tail); free(cd);
    CloseHandle(h);
    return r;
}

static void KpfVersion(const char *path, char *out, size_t n)
{
    out[0] = 0;
    char *data; DWORD size;
    if (ZipReadStored(path, "modinfo.json", &data, &size, 65536) == 1) { if (size) VersionFromJson(data, size, out, n); free(data); }
}
static void ModVersion(const char *name, char *out, size_t n)
{
    char path[MAX_PATH];
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\mods\\%s.kpf", g_gameDir, name);
    KpfVersion(path, out, n);
    if (out[0]) return;
    char *text = NULL; DWORD size = 0;
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\mods\\%s\\modinfo.json", g_gameDir, name);
    if (ReadWholeFile(path, &text, &size)) { VersionFromJson(text, size, out, n); free(text); }
}

#include "tfc_workshop.c"   // campaign check: Steam Workshop fan missions
static void FmField(char *out, size_t n);   // campaign check (below, with the other campaign helpers)
static volatile LONG g_fmWant;   // client: the next join asks for the host's fan mission (1, tfcoop_fmget, tfc_fmget.c) or mods (2, tfc_modget.c)
static int MgSendable(const char *name, unsigned long long *bytes, int shareAll);   // tfc_modget.c
static void MgWantLine(char *out, size_t n);                                         // tfc_modget.c
static void PgWantLine(char *out, size_t n);                                         // tfc_plugget.c (v58)
static void PgHelloLists(char *list, size_t ln, char *send, size_t sn);              // tfc_plugget.c (v58)

static char g_helloShare[4];   // v44: the shareMods the last hello was built with (a host rebuilds it for a joiner when it changed)
// keepMods (v44): the mods and versions of the last hello (S.modsMine / S.versMine) instead of cam_mod.ini, which says what
// the game mounts at its next start or mod_apply, not what it has now (a host whose shareMods changed)
static void BuildHelloEx(char *out, size_t n, const char *key, int keepMods)   // v40: key: the client's join key ("" for a host)
{
    static char mods[TFC_MODS_MAX], vers[TFC_VERS_MAX], line[TFC_MODPATH_MAX], send[TFC_MODS_MAX], want[TFC_MODS_MAX + 16];
    char ini[MAX_PATH];
    mods[0] = vers[0] = line[0] = send[0] = want[0] = 0;
    SesLock(); strcpy_s(g_helloShare, sizeof g_helloShare, S.shareMods); SesUnlock();
    int shareAll = strcmp(g_helloShare, "off") != 0;
    if (keepMods) {   // the names of the last hello's list, as the loop below takes them ("kpf:/mods/" is optional there)
        SesLock(); strcpy_s(mods, sizeof mods, S.modsMine); strcpy_s(vers, sizeof vers, S.versMine); SesUnlock();
        static char m2[TFC_MODS_MAX]; strcpy_s(m2, sizeof m2, mods);
        for (char *ctx = NULL, *tok = strtok_s(m2, ",", &ctx); tok; tok = strtok_s(NULL, ",", &ctx)) {
            char *colon = strrchr(tok, ':'); if (colon) *colon = 0;
            size_t at = strlen(line); _snprintf_s(line + at, sizeof line - at, _TRUNCATE, "%s%s", at ? "+" : "", tok);
        }
    } else {
        char *text = NULL; DWORD size = 0;
        _snprintf_s(ini, sizeof ini, _TRUNCATE, "%s\\cam_mod.ini", g_savedGames);
        if (ReadWholeFile(ini, &text, &size)) { ModPathLine(text, line, sizeof line); free(text); }
    }
    for (char *ctx = NULL, *tok = strtok_s(line, "+", &ctx); tok; tok = strtok_s(NULL, "+", &ctx)) {
        const char *name = tok;
        if (_strnicmp(name, "kpf:/mods/", 10) == 0) name += 10;
        char kpf[MAX_PATH]; WIN32_FILE_ATTRIBUTE_DATA fa;
        _snprintf_s(kpf, sizeof kpf, _TRUNCATE, "%s\\mods\\%s.kpf", g_gameDir, name);
        unsigned long long bytes = 0;
        if (WsId(name)) bytes = WsInstalled(WsId(name), NULL, 0);   // v57: a Steam Workshop mod: the installed version's timestamp
        else if (GetFileAttributesExA(kpf, GetFileExInfoStandard, &fa)) bytes = ((unsigned long long)fa.nFileSizeHigh << 32) | fa.nFileSizeLow;
        size_t at;
        if (!keepMods) {
            at = strlen(mods);
            _snprintf_s(mods + at, sizeof mods - at, _TRUNCATE, "%s%s:%llu", at ? "," : "", name, bytes);
            char ver[TFC_VER_LEN]; ModVersion(name, ver, sizeof ver);
            if (ver[0]) { at = strlen(vers); _snprintf_s(vers + at, sizeof vers - at, _TRUNCATE, "%s%s:%s", at ? "," : "", name, ver); }
        }
        if (MgSendable(name, NULL, shareAll)) { at = strlen(send); _snprintf_s(send + at, sizeof send - at, _TRUNCATE, "%s%s", at ? "," : "", name); }
    }
    {   // test only: TFCOOP_FAKEMODS in the environment adds "testmod" (mismatch tests): "1" with no version, or
        // a version ("1.0", "2.0": v33, the same mod in another version on each copy; the size follows the text)
        char fake[TFC_VER_LEN];
        if (!keepMods && GetEnvironmentVariableA("TFCOOP_FAKEMODS", fake, sizeof fake)) {   // (keepMods: already in)
            size_t at = strlen(mods);
            int versioned = strchr(fake, '.') != NULL;
            unsigned size = 1; if (versioned) for (const char *c = fake; *c; c++) size = size * 31 + (unsigned char)*c;
            _snprintf_s(mods + at, sizeof mods - at, _TRUNCATE, "%stestmod:%u", at ? "," : "", size);
            if (versioned) { at = strlen(vers); _snprintf_s(vers + at, sizeof vers - at, _TRUNCATE, "%stestmod:%s", at ? "," : "", fake); }
        }
    }
    {   // test only: TFCOOP_NAME overrides the player name (two copies on one PC share a Steam account)
        char nm[64];
        if (GetEnvironmentVariableA("TFCOOP_NAME", nm, sizeof nm)) strcpy_s(S.myName, sizeof S.myName, nm);
    }
    strcpy_s(S.modsMine, sizeof S.modsMine, mods);
    strcpy_s(S.versMine, sizeof S.versMine, vers);
    char exe[24]; ExeStamp(exe, sizeof exe);
    char fm[300]; FmField(fm, sizeof fm);   // campaign check: "" = the original campaign
    // v40: key = the key a client joins with (a host's hello has none: it goes out only after the client's passed)
    if (g_fmWant == 1) strcpy_s(want, sizeof want, "want=fm\n");   // no session, the host's fan mission (tfc_fmget.c)
    else if (g_fmWant == 2) MgWantLine(want, sizeof want);          // no session, some of the host's mods (tfc_modget.c)
    else if (g_fmWant == 3) PgWantLine(want, sizeof want);          // v58: no session, some of the host's plugins (tfc_plugget.c)
    static char plugs[TFC_MODS_MAX], psend[TFC_MODS_MAX];
    PgHelloLists(plugs, sizeof plugs, psend, sizeof psend);
    // modsend: the mods this copy sends a joiner that lacks them (a host's hello; tfc_modget.c)
    _snprintf_s(out, n, _TRUNCATE, "proto=%d\nexe=%s\nfm=%s\nmods=%s\nname=%s\nmodver=%s\nkey=%s\nmodsend=%s\nplugins=%s\nplugsend=%s\n%s", TFC_PROTO, exe, fm, mods, S.myName, vers, key,
                send, plugs, psend, want);
}
static void BuildHello(char *out, size_t n, const char *key) { BuildHelloEx(out, n, key, 0); }

// v33: a mod's version in a "name:ver,name:ver" list ("" when it isn't listed)
static void VersionOf(const char *list, const char *name, char *out, size_t n)
{
    out[0] = 0;
    size_t k = strlen(name);
    for (const char *p = list; p && *p; ) {
        const char *e = strchr(p, ',');
        size_t len = e ? (size_t)(e - p) : strlen(p);
        if (len > k && strncmp(p, name, k) == 0 && p[k] == ':') {
            size_t m = len - k - 1; if (m >= n) m = n - 1;
            memcpy(out, p + k + 1, m); out[m] = 0;
            return;
        }
        p = e ? e + 1 : NULL;
    }
}

static void HelloField(const char *hello, const char *key, char *out, size_t n)
{
    out[0] = 0;
    size_t k = strlen(key);
    for (const char *p = hello; p && *p; ) {
        const char *e = strchr(p, '\n');
        size_t len = e ? (size_t)(e - p) : strlen(p);
        if (len > k && strncmp(p, key, k) == 0 && p[k] == '=') {
            size_t m = len - k - 1; if (m >= n) m = n - 1;
            memcpy(out, p + k + 1, m); out[m] = 0;
            return;
        }
        p = e ? e + 1 : NULL;
    }
}

// Campaign check: the campaign this copy plays, as "name:bytes" (a Workshop one: "workshop:<id>:<installed timestamp>"): the game's active fan mission (RVA_CURRENT_FM, set when a
// campaign loads from the main menu's Campaign list) and the size of its file in fms\, so two versions of one fan
// mission differ too. "" = the original campaign. A Workshop one ("workshop:<id>") has no file there: size 0.
// The game changes the name only while a campaign loads; a read in the middle of that is corrected by the next.
static void FmName(char *name, size_t n)   // the game's own name for it ("" = the original campaign)
{
    name[0] = 0;
    if (!g_img || n == 0) return;
    const volatile char *src = (const volatile char *)(g_img + RVA_CURRENT_FM);
    size_t k = 0;
    for (; k < n - 1 && k < 255 && src[k]; k++) name[k] = src[k];
    name[k] = 0;
    CleanText(name);   // one hello line, one lobby value
}
static void FmField(char *out, size_t n)
{
    char name[256];
    out[0] = 0;
    if (GetEnvironmentVariableA("TFCOOP_FAKEFM", name, sizeof name)) {   // test only: a fan mission without one (coop_run fakefm)
        CleanText(name);
        _snprintf_s(out, n, _TRUNCATE, "%s:1", name);
        return;
    }
    FmName(name, sizeof name);
    if (!name[0]) return;
    unsigned long long bytes = 0;
    if (WsId(name)) bytes = WsInstalled(WsId(name), NULL, 0);   // a Workshop one: the installed version's Steam timestamp
    else {
        static const char *const forms[] = { "%s\\fms\\%s", "%s\\fms\\%s.kpf", "%s\\fms\\%s.zip" };
        for (int i = 0; i < 3 && !bytes; i++) {
            char path[MAX_PATH]; WIN32_FILE_ATTRIBUTE_DATA fa;
            _snprintf_s(path, sizeof path, _TRUNCATE, forms[i], g_gameDir, name);
            if (GetFileAttributesExA(path, GetFileExInfoStandard, &fa) && !(fa.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY))
                bytes = ((unsigned long long)fa.nFileSizeHigh << 32) | fa.nFileSizeLow;
        }
    }
    size_t k = strlen(name);   // the menu loads "thief-ttm", -fm=thief-ttm.kpf keeps the extension: compared without it
    if (k > 4 && (_stricmp(name + k - 4, ".kpf") == 0 || _stricmp(name + k - 4, ".zip") == 0)) name[k - 4] = 0;
    _snprintf_s(out, n, _TRUNCATE, "%s:%llu", name, bytes);
}

// Campaign check: an FmField value as players read it: "the original campaign", "the fan mission thief-ttm" (without .kpf),
// "the Workshop fan mission <id>"
static void FmLabel(const char *field, char *out, size_t n)
{
    char name[300];
    strncpy_s(name, sizeof name, field, _TRUNCATE);
    char *colon = strrchr(name, ':');   // the size (a Workshop name has a colon of its own)
    if (colon) *colon = 0;
    if (!name[0]) { strncpy_s(out, n, "the original campaign", _TRUNCATE); return; }
    if (WsId(name)) {   // its title once Steam has told us (WsInfo asks the first time)
        char title[130]; WsInfo(WsId(name), title, sizeof title, NULL);
        if (title[0]) _snprintf_s(out, n, _TRUNCATE, "the Workshop fan mission \"%s\"", title);
        else _snprintf_s(out, n, _TRUNCATE, "the Workshop fan mission %s", name + 9);
        return;
    }
    size_t k = strlen(name);
    if (k > 4 && _stricmp(name + k - 4, ".kpf") == 0) name[k - 4] = 0;
    _snprintf_s(out, n, _TRUNCATE, "the fan mission %s", name);
}

// Campaign check: an FmField value for a row of the open games or LAN list: "" (the original campaign), "thief-ttm",
// a Workshop item's title ("Workshop item <id>" until Steam has said it)
static void FmShort(const char *field, char *out, size_t n)
{
    char name[300];
    strncpy_s(name, sizeof name, field, _TRUNCATE);
    char *colon = strrchr(name, ':');
    if (colon) *colon = 0;
    out[0] = 0;
    if (!name[0]) return;
    if (WsId(name)) {
        char title[130]; WsInfo(WsId(name), title, sizeof title, NULL);
        if (title[0]) strncpy_s(out, n, title, _TRUNCATE);
        else _snprintf_s(out, n, _TRUNCATE, "Workshop item %s", name + 9);
        return;
    }
    strncpy_s(out, n, name, _TRUNCATE);
}

// Campaign check: 1 when both copies play the same campaign; otherwise writes why (the handshake and the open games list).
// The saves and mission starts the host sends belong to its campaign: another one here would load the wrong maps.
static int FmSame(const char *mine, const char *theirs, char *why, size_t n)
{
    if (!strcmp(mine, theirs)) return 1;
    char a[300], b[300];
    FmLabel(mine, a, sizeof a); FmLabel(theirs, b, sizeof b);
    if (!strcmp(a, b) && WsId(mine))   // a Workshop one in two versions (Steam's timestamps)
        _snprintf_s(why, n, _TRUNCATE, "Different versions of %s. Steam brings each PC up to date with the Workshop: join again once it has.", a);
    else if (!strcmp(a, b))   // the same name in another file
        _snprintf_s(why, n, _TRUNCATE, "Different copies of %s (the files differ). Both players need the same version of it.", a);
    else
        _snprintf_s(why, n, _TRUNCATE, "Different campaigns: this PC has %s loaded, the other PC %s. Both players need the same one (main menu > Campaign).", a, b);
    return 0;
}

// Returns 1 when compatible; otherwise writes a reason for the page.
static int PgSame(const char *mine, const char *theirs, char *diff, size_t n);   // tfc_plugget.c (v58)
static int CompareHello(const char *mine, const char *theirs, char *why, size_t n)
{
    static char a[TFC_MODS_MAX], b[TFC_MODS_MAX];   // session thread only
    HelloField(mine, "proto", a, sizeof a); HelloField(theirs, "proto", b, sizeof b);
    if (strcmp(a, b)) { _snprintf_s(why, n, _TRUNCATE, "Different co-op versions (yours %s, theirs %s). Both players need the same tfcoop release.", a, b); return 0; }
    HelloField(mine, "exe", a, sizeof a); HelloField(theirs, "exe", b, sizeof b);
    if (strcmp(a, b)) { _snprintf_s(why, n, _TRUNCATE, "Different game versions. Both players need the same Thief update."); return 0; }
    HelloField(mine, "fm", a, sizeof a); HelloField(theirs, "fm", b, sizeof b);   // campaign check
    if (!FmSame(a, b, why, n)) return 0;
    HelloField(mine, "mods", a, sizeof a); HelloField(theirs, "mods", b, sizeof b);
    if (strcmp(a, b)) {
        // name the first mod that differs (missing on one side, or a different file size)
        char diff[200] = "";
        for (int pass = 0; pass < 2 && !diff[0]; pass++) {
            static char list[TFC_MODS_MAX]; strcpy_s(list, sizeof list, pass ? b : a);
            const char *other = pass ? a : b;
            for (char *ctx = NULL, *tok = strtok_s(list, ",", &ctx); tok; tok = strtok_s(NULL, ",", &ctx)) {
                char name[128]; const char *colon = strchr(tok, ':');
                size_t m = colon ? (size_t)(colon - tok) : strlen(tok); if (m >= sizeof name) m = sizeof name - 1;
                memcpy(name, tok, m); name[m] = 0;
                const char *hit = strstr(other, tok);
                int exact = hit && (hit == other || hit[-1] == ',') && (hit[strlen(tok)] == ',' || hit[strlen(tok)] == 0);
                if (!exact) {
                    char needle[140]; _snprintf_s(needle, sizeof needle, _TRUNCATE, "%s:", name);
                    const char *h2 = strstr(other, needle);
                    int named = h2 && (h2 == other || h2[-1] == ',');
                    if (named) {   // v33: with both versions when both copies know them and they differ
                        static char va[TFC_VERS_MAX], vb[TFC_VERS_MAX];
                        char mv[TFC_VER_LEN], tv[TFC_VER_LEN];
                        HelloField(mine, "modver", va, sizeof va); HelloField(theirs, "modver", vb, sizeof vb);
                        VersionOf(va, name, mv, sizeof mv); VersionOf(vb, name, tv, sizeof tv);
                        if (mv[0] && tv[0] && strcmp(mv, tv))
                            _snprintf_s(diff, sizeof diff, _TRUNCATE, "%s is a different version (here %s, on the other PC %s)", name, mv, tv);
                        else
                            _snprintf_s(diff, sizeof diff, _TRUNCATE, "%s is a different version", name);
                    } else
                        _snprintf_s(diff, sizeof diff, _TRUNCATE, "%s is only enabled %s", name, pass ? "on the other PC" : "here");
                    break;
                }
            }
        }
        if (!diff[0]) strcpy_s(diff, sizeof diff, "the mods are in a different order");
        _snprintf_s(why, n, _TRUNCATE, "Mod lists differ: %s. Both players need the same mods, in the same order (Extras > Mods).", diff);
        return 0;
    }
    {   // v58: the plugins every player needs (tfc_plugget.c)
        char diff[200];
        HelloField(mine, "plugins", a, sizeof a); HelloField(theirs, "plugins", b, sizeof b);
        if (!PgSame(a, b, diff, sizeof diff)) {
            _snprintf_s(why, n, _TRUNCATE, "Plugins differ: %s. Both players need the same plugins (Extras > Taffer's Engine > Plugins).", diff);
            return 0;
        }
    }
    return 1;
}

#include "tfc_tunnel.c"   // v18: internet play through Steam
#include "tfc_upnp.c"     // v18: router port forward for address joins

// --- socket helpers ------------------------------------------------------------------------------------
static SOCKET g_listen = INVALID_SOCKET;
static SOCKET g_lanHost = INVALID_SOCKET, g_lanScan = INVALID_SOCKET;
static ULONGLONG g_lastTx, g_lastPing, g_lastScan;
static char g_myHello[TFC_MODS_MAX * 5 + TFC_VERS_MAX + 1024];   // v44: mods, modsend, want; v58: plugins, plugsend
static int g_sentKind;   // host: what the last start was (1 save, 3 relay of a fresh mission, 4 a load for both)
static volatile int g_expectSaveLoad;   // host: the next mission start is a co-op save load (no relay)
static int g_goSlot;
static ULONGLONG g_keyFailAt;       // v40 host: a direct join with a wrong key: no new connection taken for a second
static SOCKET g_reject = INVALID_SOCKET;   // v19: a second joiner being told BUSY (closed shortly after)
static ULONGLONG g_rejectAt;
static volatile LONG g_leaveCount;  // v19: Leave requests handled (tfcoop_quit waits for the next one)
static void WriteState(void);
static void GearLoadFor(int slot);
static void KitFromText(const char *t);

// --- phase 2 (4 players): one connection per other player ----------------------------------------------------
// The host has up to TFC_MAX_PEERS clients; a client has one peer, the host (slot 0). g_cur is the peer the session
// thread is dealing with: the message being handled came from it, and SendMsg answers it. FOR_PEERS runs a statement for
// every peer past the handshake (g_cur set to each). Everything about one partner that the session kept (its socket,
// receive buffer, ping, state, name, loot, stats) is per peer here; S keeps the summaries the page and the game thread
// read (S.peer = how many, S.peerName = their names, S.partnerState / pingMs / pLive / partnerLoot as described there).
typedef struct {
    SOCKET s;
    char *rx; size_t rxLen, rxCap;
    ULONGLONG lastRx, connAt, waitReadyAt;   // waitReadyAt: a save went out to it at this time (0: no READY awaited)
    int sendFailed;
    int hello;                // its hello passed
    int ready;                // v43 host: it pressed Ready in the lobby (cleared by ReadyResetAll)
    int num, seat;            // its engine player number (M_ME; 0 = not known yet); the host: the seat we gave it
    char name[64], addr[64], via[8];
    int pingMs, pingLow[3];   // -1 unknown; the last three round trips + 1
    int state, page;          // M_STATE
    int loot, live[3];        // M_LOOT (its loot in the mission that ended), M_LOOTLIVE (so far)
    int lootSet;              // review: it sent M_LOOT for this mission (split gold divides among those who played it)
    char stats[800];          // M_STATS
    // review 2: inStart = the start's save went to it; readyOk = it confirmed that save (READY). A start goes on only
    // when someone it went to has it. outPre = back in the menus (End Game) while our mission waited to start, counted
    // out (after 10 s, or its load failed); outPreSince = when it went there (0 none). The lock guards outPre*.
    int inStart, readyOk, outPre;
    ULONGLONG outPreSince;
    // fan mission download (tfc_fmget.c): fm 1 = we send ours to it (host), 2 = we get the host's (client); not a session
    int fm, fmDone;
    HANDLE fmHandle;
    unsigned long long fmSize, fmPos, fmAck;
    unsigned fmCrc;
    char fmName[128];   // its file name in the fms folder
    // the host's mods (tfc_modget.c): fmKind 1 = a list of mods instead of a fan mission; fmSize/fmPos/fmAck then count
    // all the files together, fmFileEnd is where the current one ends; fmQ the names still to send (host), fmIdx the files
    // announced so far; fmPart the .part being written (client; "" once it has its place)
    int fmKind, fmIdx;
    unsigned long long fmFileEnd;
    char fmQ[2048];
    char fmPart[MAX_PATH];
} Peer;
static void FmPeerEnd(Peer *p);
static Peer g_peers[TFC_MAX_PEERS];
// phase 2b client: the other clients' mission stats, as the host passes them on (M_PSTATS), by seat (2-4)
static struct { char name[64]; char stats[800]; } g_ostats[5];
// review (host): clients who left this mission - their numbers stay on the stats page until the next mission starts
static struct { char name[64]; char stats[800]; int live[3]; } g_left[TFC_MAX_PEERS];
static int g_cur;
static int g_ljPeer = -1;   // phase 2: the peer joining our running mission (one at a time; -1 none)
#define CUR (g_peers[g_cur])
#define FOR_PEERS(stmt) do { int sv_ = g_cur; for (g_cur = 0; g_cur < TFC_MAX_PEERS; g_cur++) if (CUR.s != INVALID_SOCKET && CUR.hello) { stmt; } g_cur = sv_; } while (0)
static void PeerClear(Peer *p)
{
    FmPeerEnd(p);   // fan mission download: its file closed, an unfinished .part deleted
    free(p->rx);
    memset(p, 0, sizeof *p);
    p->s = INVALID_SOCKET; p->pingMs = -1;
}
static const char *AcceptRefusal(void);
static int PeersOpen(void) { int n = 0; for (int i = 0; i < TFC_MAX_PEERS; i++) if (g_peers[i].s != INVALID_SOCKET) n++; return n; }
static int PeerFree(void) { for (int i = 0; i < TFC_MAX_PEERS; i++) if (g_peers[i].s == INVALID_SOCKET) return i; return -1; }
static int PeerByNum(int num) { for (int i = 0; i < TFC_MAX_PEERS; i++) if (g_peers[i].s != INVALID_SOCKET && g_peers[i].hello && g_peers[i].num == num) return i; return -1; }
// S's summaries of the peers (lock held): how many passed the handshake, their names for messages ("Ann", "Ann and Bob",
// "Ann, Bob and Cid"), the first one's address and link, the slowest round trip, live loot added up
static void PeersSummary(void)
{
    int n = 0, slow = -1, liv[3] = { 0, 0, 0 };
    char names[200] = "";
    const Peer *first = NULL;
    for (int i = 0; i < TFC_MAX_PEERS; i++) if (g_peers[i].s != INVALID_SOCKET && g_peers[i].hello) n++;
    int k = 0;
    for (int i = 0; i < TFC_MAX_PEERS; i++) {
        const Peer *p = &g_peers[i];
        if (p->s == INVALID_SOCKET || !p->hello) continue;
        if (!first) first = p;
        k++;
        size_t at = strlen(names);
        _snprintf_s(names + at, sizeof names - at, _TRUNCATE, "%s%s", k == 1 ? "" : (k == n ? " and " : ", "), p->name);
        if (p->pingMs > slow) slow = p->pingMs;
        for (int j = 0; j < 3; j++) liv[j] += p->live[j];
    }
    // review 2: and what clients who left this mission had picked up: the script's loot-goal stand-ins only ever add
    // (a leaver's share dropping out of the sum held back the next pickups of everyone else until it was made up)
    for (int i = 0; i < TFC_MAX_PEERS; i++) if (g_left[i].name[0]) for (int j = 0; j < 3; j++) liv[j] += g_left[i].live[j];
    if (n != S.peer) S.dirty = 1;
    S.peer = n;
    // review: S.peerName is 64 bytes (strcpy_s of a longer text ended the game): "Ann and 2 others" when they don't fit
    if (n && strlen(names) >= sizeof S.peerName) _snprintf_s(names, sizeof names, _TRUNCATE, "%.40s and %d other%s", first ? first->name : "A player", n - 1, n - 1 == 1 ? "" : "s");
    if (n) strncpy_s(S.peerName, sizeof S.peerName, names, _TRUNCATE);
    if (first) { strcpy_s(S.peerAddr, sizeof S.peerAddr, first->addr); strcpy_s(S.via, sizeof S.via, first->via); }
    if (slow != S.pingMs) { S.pingMs = slow; S.dirty = 1; }
    memcpy(S.pLive, liv, sizeof liv);
}
// S.partnerState (lock held), for the partner file ("waiting for X, still in the briefing or shop") and the game
// thread's start-up checks: a client's is the host's; the host's is the first client still outside the mission
// (not 1 playing / 2 game menu / 4 loading), else the first one's
static void PartnerStateSum(void)
{
    int st = 0, pg = 0, have = 0;
    for (int i = 0; i < TFC_MAX_PEERS; i++) {
        const Peer *p = &g_peers[i];
        if (p->s == INVALID_SOCKET || !p->hello) continue;
        if (!have) { st = p->state; pg = p->page; have = 1; }
        if (p->state != 1 && p->state != 2 && p->state != 4) { st = p->state; pg = p->page; break; }
    }
    S.partnerState = st; S.partnerPage = pg;
}
static char g_seatName[5][64];   // phase 2 host: who had each seat (2-4) this session: a returning name gets it back
// phase 2 host: every player's engine number, seat and name to every client (the scripts name the other players by it);
// our own roster is the same text
static void RosterSend(void)
{
    char t[400], me[64];
    SesLock(); strcpy_s(me, sizeof me, S.myName[0] ? S.myName : "Host"); SesUnlock();
    _snprintf_s(t, sizeof t, _TRUNCATE, "1 1 %s\n", me);
    for (int i = 0; i < TFC_MAX_PEERS; i++) {
        const Peer *p = &g_peers[i];
        if (p->s == INVALID_SOCKET || !p->hello) continue;
        size_t at = strlen(t);
        _snprintf_s(t + at, sizeof t - at, _TRUNCATE, "%d %d %s\n", p->num, p->seat, p->name);
    }
    SesLock(); if (strcmp(S.roster, t)) { strcpy_s(S.roster, sizeof S.roster, t); S.dirty = 1; } SesUnlock();
    SendAllMsg(M_ROSTER, t, (unsigned)strlen(t));
}
// v43 host: the lobby's ready flags, "<seat>:<0|1>," per client, to our own page (S.ready) and to every client
static void ReadySend(void)
{
    char t[64] = "";
    for (int i = 0; i < TFC_MAX_PEERS; i++) {
        const Peer *p = &g_peers[i];
        if (p->s == INVALID_SOCKET || !p->hello) continue;
        size_t at = strlen(t);
        _snprintf_s(t + at, sizeof t - at, _TRUNCATE, "%d:%d,", p->seat, p->ready ? 1 : 0);
    }
    SesLock(); if (strcmp(S.ready, t)) { strcpy_s(S.ready, sizeof S.ready, t); S.dirty = 1; } SesUnlock();
    SendAllMsg(M_READYALL, t, (unsigned)strlen(t));
}
// v43 host: everyone not ready again (another save chosen, a player came or went, a start went out)
static void ReadyResetAll(const char *why)
{
    int any = 0;
    for (int i = 0; i < TFC_MAX_PEERS; i++) { if (g_peers[i].ready) any = 1; g_peers[i].ready = 0; }
    if (any) Log("lobby: ready flags cleared (%s)", why);
    SesLock(); S.readyGen++; S.dirty = 1; SesUnlock();
    ReadySend();
}
// phase 2 host: the loot of the mission that ended. Each client gets everyone else's added up (ours and the other
// clients'), with how many they are (shared / split gold); ours is the clients' added up.
static void LootFanOut(void)
{
    int mine, sum = 0, n = 0;
    SesLock(); mine = S.lootToSend; SesUnlock();
    // review: only clients who played the mission (M_LOOT for it) count; a newcomer between missions changes nothing
    for (int i = 0; i < TFC_MAX_PEERS; i++) if (g_peers[i].s != INVALID_SOCKET && g_peers[i].hello && g_peers[i].lootSet) { sum += g_peers[i].loot; n++; }
    SesLock(); S.partnerLoot = sum; S.lootCount = n; S.dirty = 1; SesUnlock();
    int sv = g_cur;
    for (g_cur = 0; g_cur < TFC_MAX_PEERS; g_cur++) {
        if (CUR.s == INVALID_SOCKET || !CUR.hello || !CUR.lootSet) continue;
        int v[2] = { mine + sum - CUR.loot, n };   // n: the host and the other clients who played it
        SendMsg(M_LOOT, v, sizeof v);
    }
    g_cur = sv;
}

static int SendAll(SOCKET s, const char *p, int n)
{
    while (n > 0) {
        int k = send(s, p, n, 0);
        if (k <= 0) return 0;
        p += k; n -= k;
    }
    return 1;
}

static int SendMsg(int type, const void *data, unsigned len)   // to the current peer (g_cur)
{
    if (CUR.s == INVALID_SOCKET) return 0;
    unsigned char head[5];
    unsigned total = len + 1;
    memcpy(head, &total, 4); head[4] = (unsigned char)type;
    int ok;
    if (len <= 4096) {   // v22: header and body in one send (a small message is one segment)
        char one[5 + 4096];
        memcpy(one, head, 5); if (len) memcpy(one + 5, data, len);
        ok = SendAll(CUR.s, one, (int)(5 + len));
    } else ok = SendAll(CUR.s, (const char *)head, 5) && SendAll(CUR.s, (const char *)data, (int)len);
    g_lastTx = GetTickCount64();
    if (!ok && !CUR.sendFailed) { CUR.sendFailed = 1; Log("session: send of message %d to %s failed (%d)", type, CUR.name[0] ? CUR.name : "a peer", WSAGetLastError()); }
    return ok;
}
// phase 2: to every peer past the handshake (the host's word to all its clients; a client's to the host)
static int SendAllMsg(int type, const void *data, unsigned len)
{
    int ok = 0;
    FOR_PEERS(ok |= SendMsg(type, data, len));
    return ok;
}

// v19: every partner connection is taken on here: time limits, and the tunnel learns we're busy
static int ConnTake(SOCKET s)   // phase 2: into a free peer slot, which becomes g_cur; -1 = none free
{
    int i = PeerFree();
    if (i < 0) return -1;
    DWORD ms = TFC_SEND_TIMEOUT;   // a partner whose PC vanished mid-send can't hold this thread for minutes
    setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, (const char *)&ms, sizeof ms);
    // v22 (network audit): no Nagle. Knockouts, credits and loot are small messages; with Nagle on a direct
    // connection one could wait for the partner's delayed ACK (up to ~200 ms). The tunnel's socket pair already had it.
    BOOL nd = TRUE; setsockopt(s, IPPROTO_TCP, TCP_NODELAY, (const char *)&nd, sizeof nd);
    PeerClear(&g_peers[i]);
    if (i == g_ljPeer && !S.joinAsk && !g_lj) g_ljPeer = -1;   // review: an earlier joiner's slot, now someone else's
    g_peers[i].s = s; g_peers[i].lastRx = g_peers[i].connAt = GetTickCount64();
    g_cur = i;
    g_sesBusy = 1;
    return i;
}

// v19: a joiner the host can't take hears why before the connection closes (phase 2: the game is full, or another player
// is joining the running mission; why = NULL: full)
static void RejectBusy(SOCKET c, const char *why)
{
    char t[160], one[5 + 160];
    SesLock();
    if (why) strncpy_s(t, sizeof t, why, _TRUNCATE);
    else _snprintf_s(t, sizeof t, _TRUNCATE, "%s's game is full (%d players).", S.myName[0] ? S.myName : "That host", S.maxPlayers);
    SesUnlock();
    unsigned total = (unsigned)strlen(t) + 1;
    memcpy(one, &total, 4); one[4] = M_BUSY; memcpy(one + 5, t, strlen(t));
    // v40: non-blocking, one send: a fresh connection's buffer takes 120 bytes at once, and a joiner that doesn't
    // read can't hold this thread (it waited up to 2 s per piece)
    u_long nb = 1; ioctlsocket(c, FIONBIO, &nb);
    send(c, one, (int)(5 + strlen(t)), 0);
    shutdown(c, SD_SEND);
    // closing now with their hello unread would reset the connection and could lose the text: keep it a moment
    if (g_reject != INVALID_SOCKET) closesocket(g_reject);
    g_reject = c; g_rejectAt = GetTickCount64();
}
static void RejectPump(void)
{
    if (g_reject == INVALID_SOCKET) return;
    char buf[2048]; int k;
    while ((k = recv(g_reject, buf, sizeof buf, 0)) > 0) {}
    if (k == 0 || (k < 0 && WSAGetLastError() != WSAEWOULDBLOCK) || GetTickCount64() - g_rejectAt > 3000) {
        closesocket(g_reject); g_reject = INVALID_SOCKET;
    }
}

// A big message (a save) in 64 KB pieces, with progress for the page.
static int SendBig(int type, const char *data, unsigned len)   // to the current peer
{
    if (CUR.s == INVALID_SOCKET) return 0;
    unsigned char head[5];
    unsigned total = len + 1;
    memcpy(head, &total, 4); head[4] = (unsigned char)type;
    if (!SendAll(CUR.s, (const char *)head, 5)) return 0;
    SesLock(); S.xferDir = 1; S.xferDone = 0; S.xferTotal = len; S.dirty = 1; SesUnlock();
    ULONGLONG lastWrite = 0;
    int slow = FlagFile("tfcoop_slowsend.txt");   // test only: makes the progress bar visible on one PC
    for (unsigned off = 0; off < len; ) {
        if (slow) Sleep(80);
        unsigned k = len - off > 65536 ? 65536 : len - off;
        if (!SendAll(CUR.s, data + off, (int)k)) { SesLock(); S.xferDir = 0; SesUnlock(); return 0; }
        off += k;
        SesLock(); S.xferDone = off; S.dirty = 1; SesUnlock();
        if (GetTickCount64() - lastWrite > 100) { WriteState(); lastWrite = GetTickCount64(); }
    }
    g_lastTx = GetTickCount64();
    for (int i = 0; i < TFC_MAX_PEERS; i++) g_peers[i].lastRx = g_lastTx;   // v18: we weren't reading while it went (phase 2: from anyone)
    SesLock(); S.xferDir = 0; S.dirty = 1; SesUnlock();
    return 1;
}

// Gear (v12, v41): the host keeps each client's latest gear under the client's name (g_gear), over a disconnect: a
// player who crashes and joins again keeps their gear in the host's saves made meanwhile. GearSaveFor writes every
// name's into the save's gear file; GearLoadFor gives each client its own. It goes when we host again or on Leave.
#define TFC_GEAR_MAX 8
static struct { char name[64]; char *gear; } g_gear[TFC_GEAR_MAX];
static void GearDropAll(const char *why)   // SesLock held
{
    for (int i = 0; i < TFC_GEAR_MAX; i++) if (g_gear[i].gear) { Log("gear: %s's gear dropped (%s)", g_gear[i].name, why); free(g_gear[i].gear); g_gear[i].gear = NULL; g_gear[i].name[0] = 0; }
}
static void GearKeep(const char *name, char *gear)   // SesLock held; takes gear
{
    int at = -1;
    for (int i = 0; i < TFC_GEAR_MAX && at < 0; i++) if (g_gear[i].gear && strcmp(g_gear[i].name, name) == 0) at = i;
    for (int i = 0; i < TFC_GEAR_MAX && at < 0; i++) if (!g_gear[i].gear) at = i;
    if (at < 0) { Log("gear: no room for %s's gear", name); free(gear); return; }
    free(g_gear[at].gear); g_gear[at].gear = gear; strcpy_s(g_gear[at].name, sizeof g_gear[at].name, name);
}
// v40 (audit 2.7): what one game's players left behind must not reach the next. Phase 2: the session-wide part (when
// the last peer goes); a peer's own state goes with its slot (PeerClear).
static void PgReset(void);   // tfc_plugget.c (v58)
static void PartnerStateReset(void)
{
    g_sentKind = 0; g_goSlot = 0;
    SesLock();
    S.partnerLoot = 0; S.lootCount = 0; memset(S.pLive, 0, sizeof S.pLive);
    S.nShop = 0; S.shopSeq++;   // shopSeq: the page sees the log change
    S.nStimIn = 0; S.nCreditIn = 0; S.nStimOut = 0; S.nCreditOut = 0; S.nVoIn = 0; S.nVoOut = 0;   // knockouts and credits for the old partner's copy
    S.netGo = 0; S.joinAsk = 0; S.reqJoinAnswer = 0;   // v42
    S.roster[0] = 0; S.myNumSent = 0;
    S.dirty = 1;
    SesUnlock();
    PgReset();   // v58: plugin messages waiting go nowhere now
}

static void CloseConn(void)   // the current peer's connection
{
    if (CUR.s != INVALID_SOCKET) closesocket(CUR.s);
    PeerClear(&CUR);
    int left = PeersOpen();
    g_sesBusy = left > 0;
    SesLock(); PeersSummary(); if (!left) { S.pingMs = -1; S.xferDir = 0; S.partnerState = 0; S.partnerPage = 0; } S.dirty = 1; SesUnlock();
    if (!left) PartnerStateReset();
}

// v32: a failed handshake (mismatch) closes gently. A plain close with something unread (the host's first ping)
// sends a reset, and on a reset Windows throws away what the other side hasn't read yet: the host lost our hello,
// never ran its own check and only said "lost connection" (runs ui2, ui5). So: tell the other side we're done
// sending, read what it still sends until it closes too (at most a second), then close.
static void CloseConnGently(void)
{
    if (CUR.s != INVALID_SOCKET) {
        // v40: non-blocking first (ConnectTo left the socket blocking: a peer that went silent held this thread for good)
        u_long nb = 1; ioctlsocket(CUR.s, FIONBIO, &nb);
        shutdown(CUR.s, SD_SEND);
        ULONGLONG t0 = GetTickCount64(); char b[4096];
        while (GetTickCount64() - t0 < 1000) {
            int k = recv(CUR.s, b, sizeof b, 0);
            if (k == 0) break;
            if (k < 0) { if (WSAGetLastError() != WSAEWOULDBLOCK) break; Sleep(20); }
        }
    }
    CloseConn();
}

static void LanHostClose(void)
{
    if (g_lanHost != INVALID_SOCKET) { closesocket(g_lanHost); g_lanHost = INVALID_SOCKET; }
}

static void CloseAll(void)
{
    for (g_cur = 0; g_cur < TFC_MAX_PEERS; g_cur++) if (CUR.s != INVALID_SOCKET) CloseConn();
    g_cur = 0; g_ljPeer = -1;
    memset(g_ostats, 0, sizeof g_ostats); memset(g_left, 0, sizeof g_left);   // review: the last session's players' stats
    if (g_listen != INVALID_SOCKET) { closesocket(g_listen); g_listen = INVALID_SOCKET; }
    LanHostClose();
}

#include "tfc_fmget.c"   // fan mission downloads
#include "tfc_modget.c"  // the host's mods
#include "tfc_plugget.c" // v58: Taffer's Engine plugins (the join check, downloads from a friend's game, the restart, messages)

static void LocalAddrs(char *out, size_t n)
{
    char host[256]; out[0] = 0;
    if (gethostname(host, sizeof host) != 0) return;
    struct addrinfo hints = {0}, *res = NULL;
    hints.ai_family = AF_INET; hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(host, NULL, &hints, &res) != 0) return;
    for (struct addrinfo *a = res; a; a = a->ai_next) {
        char ip[64];
        inet_ntop(AF_INET, &((struct sockaddr_in *)a->ai_addr)->sin_addr, ip, sizeof ip);
        if (strstr(out, ip)) continue;
        size_t at = strlen(out);
        _snprintf_s(out + at, n - at, _TRUNCATE, "%s%s", at ? ", " : "", ip);
    }
    freeaddrinfo(res);
}

static int StartListening(void)
{
    if (g_listen != INVALID_SOCKET) return 1;
    SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (s == INVALID_SOCKET) return 0;
    BOOL excl = TRUE;
    setsockopt(s, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, (const char *)&excl, sizeof excl);
    struct sockaddr_in a = {0};
    a.sin_family = AF_INET; a.sin_port = htons(TFC_PORT); a.sin_addr.s_addr = htonl(INADDR_ANY);
    if (bind(s, (struct sockaddr *)&a, sizeof a) != 0 || listen(s, 2) != 0) {
        Log("session: listen on TCP %d failed (%d)", TFC_PORT, WSAGetLastError());
        closesocket(s); return 0;
    }
    g_listen = s;
    // LAN search: answer "TFCOOP?" broadcasts
    if (g_lanHost == INVALID_SOCKET) {
        SOCKET u = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        BOOL re = TRUE;
        setsockopt(u, SOL_SOCKET, SO_REUSEADDR, (const char *)&re, sizeof re);
        struct sockaddr_in b = {0};
        b.sin_family = AF_INET; b.sin_port = htons(TFC_LAN_PORT); b.sin_addr.s_addr = htonl(INADDR_ANY);
        if (u != INVALID_SOCKET && bind(u, (struct sockaddr *)&b, sizeof b) == 0) g_lanHost = u;
        else { Log("session: LAN answer socket on UDP %d failed (%d)", TFC_LAN_PORT, WSAGetLastError()); if (u != INVALID_SOCKET) closesocket(u); }
    }
    return 1;
}

// host[:port] -> connected socket (8 s timeout; v40: Leave ends the wait) or INVALID_SOCKET
static SOCKET ConnectTo(const char *addr, char *why, size_t n, char *peerIp, size_t pn)
{
    char host[128], port[16];
    _snprintf_s(port, sizeof port, _TRUNCATE, "%d", TFC_PORT);
    strncpy_s(host, sizeof host, addr, _TRUNCATE);
    char *colon = strrchr(host, ':');
    if (colon && strchr(host, ':') == colon) { *colon = 0; strncpy_s(port, sizeof port, colon + 1, _TRUNCATE); }
    struct addrinfo hints = {0}, *res = NULL;
    hints.ai_family = AF_INET; hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(host, port, &hints, &res) != 0 || !res) { _snprintf_s(why, n, _TRUNCATE, "Can't find \"%s\". Check the address.", host); return INVALID_SOCKET; }
    inet_ntop(AF_INET, &((struct sockaddr_in *)res->ai_addr)->sin_addr, peerIp, pn);
    SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (s == INVALID_SOCKET) {
        freeaddrinfo(res);
        _snprintf_s(why, n, _TRUNCATE, "Windows couldn't open a network connection (error %d).", WSAGetLastError());
        return INVALID_SOCKET;
    }
    u_long nb = 1; ioctlsocket(s, FIONBIO, &nb);
    connect(s, res->ai_addr, (int)res->ai_addrlen);
    freeaddrinfo(res);
    // v40: in quarter seconds, so a Leave meanwhile isn't kept waiting for the whole 8 s
    fd_set w, e; int r = 0;
    for (int slice = 0; slice < 32 && r == 0; slice++) {
        FD_ZERO(&w); FD_ZERO(&e); FD_SET(s, &w); FD_SET(s, &e);
        struct timeval tv = { 0, 250000 };
        r = select(0, NULL, &w, &e, &tv);
        int leaving; SesLock(); leaving = S.reqLeave; SesUnlock();
        if (r == 0 && leaving) { Log("session: connect to %s:%s stopped (Leave)", host, port); closesocket(s); strcpy_s(why, n, "Stopped."); return INVALID_SOCKET; }
    }
    if (r <= 0 || FD_ISSET(s, &e)) {
        // v19: say which: nobody listening there (refused) or nothing came back at all (router / firewall)
        int err = 0, el = sizeof err;
        if (r > 0) getsockopt(s, SOL_SOCKET, SO_ERROR, (char *)&err, &el);
        if (r > 0 && err == WSAECONNREFUSED)
            _snprintf_s(why, n, _TRUNCATE, "Nobody is hosting at %s:%s.", host, port);   // the page's help line says what to check
        else if (r > 0 && (err == WSAENETUNREACH || err == WSAEHOSTUNREACH))
            _snprintf_s(why, n, _TRUNCATE, "This PC can't reach %s. Check the address and your network connection.", host);
        else
            _snprintf_s(why, n, _TRUNCATE, "No answer from %s:%s.", host, port);   // router / code advice: the page's help line
        Log("session: ERROR connect to %s:%s failed (select %d, error %d)", host, port, r, err);
        closesocket(s); return INVALID_SOCKET;
    }
    nb = 0; ioctlsocket(s, FIONBIO, &nb);
    return s;
}

// --- LAN search ----------------------------------------------------------------------------------------
// v40: only a local asker gets an answer (private, link-local or loopback, or on one of this PC's subnets): UDP
// 5070 is reachable from the internet when a router forwards it, and the answer is a free reflector otherwise
static int LanSourceOk(const struct sockaddr_in *from)
{
    unsigned a = ntohl(from->sin_addr.s_addr);
    if ((a >> 24) == 10 || (a >> 24) == 127 || (a >> 20) == 0xAC1 || (a >> 16) == 0xC0A8 || (a >> 16) == 0xA9FE) return 1;   // 10/8 127/8 172.16/12 192.168/16 169.254/16
    INTERFACE_INFO ifs[16]; DWORD got = 0; int ok = 0;
    SOCKET s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (s != INVALID_SOCKET && WSAIoctl(s, SIO_GET_INTERFACE_LIST, NULL, 0, ifs, sizeof ifs, &got, NULL, NULL) == 0) {
        for (DWORD i = 0; i < got / sizeof ifs[0]; i++) {
            unsigned me = ntohl(ifs[i].iiAddress.AddressIn.sin_addr.s_addr), mask = ntohl(ifs[i].iiNetmask.AddressIn.sin_addr.s_addr);
            if (mask && me && (me & mask) == (a & mask)) { ok = 1; break; }
        }
    }
    if (s != INVALID_SOCKET) closesocket(s);
    return ok;
}

static void LanAnswer(void)   // host: someone asked "TFCOOP?"
{
    char buf[64]; struct sockaddr_in from; int fl = sizeof from;
    int k = recvfrom(g_lanHost, buf, sizeof buf - 1, 0, (struct sockaddr *)&from, &fl);
    if (k <= 0) return;
    buf[k] = 0;
    if (strncmp(buf, "TFCOOP?", 7) != 0) return;
    if (!LanSourceOk(&from)) {
        static int told;
        if (told++ < 5) { char ip[64]; inet_ntop(AF_INET, &from.sin_addr, ip, sizeof ip); Log("session: LAN search from %s (not this network) - not answered", ip); }
        return;
    }
    char reply[800], fm[300]; int busy = AcceptRefusal() != NULL, open;   // phase 2: full, or another player is joining
    FmField(fm, sizeof fm);   // campaign check: the asker's list names it
    SesLock(); open = strcmp(S.listing, "listed") == 0;
    // v40: open = listed (joins without the code); the key itself is never in the answer. v43: then how full it is and
    // what is being played (CleanText keeps tabs out of both)
    _snprintf_s(reply, sizeof reply, _TRUNCATE, "TFCOOP!%d\t%s\t%d\t%d\t%d\t%s\t%s\t%s", TFC_PROTO, S.myName, TFC_PORT, busy, open, fm, S.pl, S.info);
    SesUnlock();
    sendto(g_lanHost, reply, (int)strlen(reply), 0, (struct sockaddr *)&from, fl);
}

static void LanScanSend(void)   // client on the join form: ask the network every 1.5 s
{
    if (g_lanScan == INVALID_SOCKET) {
        g_lanScan = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        BOOL on = TRUE;
        setsockopt(g_lanScan, SOL_SOCKET, SO_BROADCAST, (const char *)&on, sizeof on);
    }
    if (g_lanScan == INVALID_SOCKET) return;
    struct sockaddr_in to = {0};
    to.sin_family = AF_INET; to.sin_port = htons(TFC_LAN_PORT);
    const char *q = "TFCOOP?2";
    to.sin_addr.s_addr = htonl(INADDR_BROADCAST);
    sendto(g_lanScan, q, (int)strlen(q), 0, (struct sockaddr *)&to, sizeof to);
    to.sin_addr.s_addr = htonl(INADDR_LOOPBACK);   // a host on this PC (two copies) doesn't always see the broadcast
    sendto(g_lanScan, q, (int)strlen(q), 0, (struct sockaddr *)&to, sizeof to);
}

static void LanScanRecv(void)
{
    char buf[900]; struct sockaddr_in from; int fl = sizeof from;
    int k = recvfrom(g_lanScan, buf, sizeof buf - 1, 0, (struct sockaddr *)&from, &fl);
    if (k <= 0) return;
    buf[k] = 0;
    if (strncmp(buf, "TFCOOP!", 7) != 0) return;
    char *f[8] = { buf + 7, NULL, NULL, NULL, NULL, NULL, NULL, NULL };
    for (int i = 1; i < 8; i++) { f[i] = f[i - 1] ? strchr(f[i - 1], '\t') : NULL; if (f[i]) *f[i]++ = 0; }
    if (!f[1] || !f[2] || !f[3] || !f[4] || !f[5] || !f[6] || !f[7] || atoi(f[0]) != TFC_PROTO) return;   // v40: another co-op version can't be joined
    char fm[300], myFm[300], camp[130], scratch[400];   // campaign check: the host's campaign, and whether it is ours
    strncpy_s(fm, sizeof fm, f[5], _TRUNCATE); CleanText(fm);
    FmField(myFm, sizeof myFm);
    FmShort(fm, camp, sizeof camp);
    int campDiff = !FmSame(myFm, fm, scratch, sizeof scratch);
    char ip[64]; inet_ntop(AF_INET, &from.sin_addr, ip, sizeof ip);
    int loop = strncmp(ip, "127.", 4) == 0;
    SesLock();
    int at = -1;
    for (int i = 0; i < S.nLan; i++) {
        // the same host seen twice (broadcast + loopback): keep the network address
        if (strcmp(S.lan[i].name, f[1]) == 0 && S.lan[i].port == atoi(f[2])) { at = i; if (loop && strncmp(S.lan[i].addr, "127.", 4) != 0) { S.lan[i].seen = GetTickCount64(); SesUnlock(); return; } break; }
    }
    if (at < 0 && S.nLan < TFC_LAN_MAX) at = S.nLan++;
    if (at >= 0) {
        strncpy_s(S.lan[at].addr, sizeof S.lan[at].addr, ip, _TRUNCATE);
        strncpy_s(S.lan[at].name, sizeof S.lan[at].name, f[1], _TRUNCATE); CleanText(S.lan[at].name);
        S.lan[at].port = atoi(f[2]); S.lan[at].busy = atoi(f[3]); S.lan[at].open = atoi(f[4]); S.lan[at].seen = GetTickCount64();
        strcpy_s(S.lan[at].camp, sizeof S.lan[at].camp, camp); S.lan[at].campDiff = campDiff;
        strncpy_s(S.lan[at].pl, sizeof S.lan[at].pl, f[6], _TRUNCATE); CleanText(S.lan[at].pl);       // v43
        strncpy_s(S.lan[at].info, sizeof S.lan[at].info, f[7], _TRUNCATE); CleanText(S.lan[at].info);
        S.dirty = 1;
    }
    SesUnlock();
}

static void LanExpire(void)   // lock held
{
    ULONGLONG now = GetTickCount64();
    for (int i = 0; i < S.nLan; ) {
        if (now - S.lan[i].seen > 5000) { S.lan[i] = S.lan[--S.nLan]; S.dirty = 1; }
        else i++;
    }
}

// --- the page's state file -----------------------------------------------------------------------------
static size_t LuaStr(char *out, size_t n, const char *s)   // writes a quoted Lua string; returns its length
{
    size_t o = 0;
    if (o < n) out[o++] = '"';
    for (; *s && o + 4 < n; s++) {
        if (*s == '"' || *s == '\\') { out[o++] = '\\'; out[o++] = *s; }
        else if (*s == '\n') { out[o++] = '\\'; out[o++] = 'n'; }
        else if ((unsigned char)*s >= 32) out[o++] = *s;
    }
    if (o < n) out[o++] = '"';
    out[o < n ? o : n - 1] = 0;
    return o < n ? o : n - 1;
}

// append helpers for the state text
static void Put(char *b, size_t n, const char *fmt, ...)
{
    size_t o = strlen(b);
    va_list ap; va_start(ap, fmt); _vsnprintf_s(b + o, n - o, _TRUNCATE, fmt, ap); va_end(ap);
}
static void PutStr(char *b, size_t n, const char *key, const char *val)
{
    char q[2 * TFC_MODS_MAX + 16]; LuaStr(q, sizeof q, val);   // v26: a mod list can be ~6000 characters
    Put(b, n, "%s = %s, ", key, q);
}

static void WriteState(void)   // session thread; takes the lock itself
{
    static char body[72000];   // v19: was 12000 - a full shop log plus stats and mod lists could cut the Lua table off
    char key[40];
    body[0] = 0;
    // v43: players still joining (hello not passed; a fan mission download connection isn't one), and Steam links the
    // session hasn't taken yet - counted before the lock (TunPending takes the tunnel's own)
    int hs = TunPending();
    for (int i = 0; i < TFC_MAX_PEERS; i++) if (g_peers[i].s != INVALID_SOCKET && !g_peers[i].hello && !g_peers[i].fm) hs++;
    SesLock();
    S.handshaking = S.role == R_HOST ? hs : 0;
    strcpy_s(key, sizeof key, S.key);
    S.stateSeq++;
    if (S.role == R_HOST) {   // v43: how full the game is, for the open games list and the LAN answer
        int n = 1;
        for (int i = 0; i < TFC_MAX_PEERS; i++) if (g_peers[i].s != INVALID_SOCKET && g_peers[i].hello) n++;
        _snprintf_s(S.pl, sizeof S.pl, _TRUNCATE, "%d/%d", n, S.maxPlayers);
    } else {
        S.pl[0] = 0;
    }
    Put(body, sizeof body, "tfc_state = { v = 2, seq = %d, role = %d, ", S.stateSeq, S.role);
    PutStr(body, sizeof body, "phase", S.phase); PutStr(body, sizeof body, "msg", S.msg);
    PutStr(body, sizeof body, "addrs", S.addrs);
    PutStr(body, sizeof body, "myname", S.myName); PutStr(body, sizeof body, "peername", S.peerName);
    PutStr(body, sizeof body, "peeraddr", S.peerAddr);
    PutStr(body, sizeof body, "via", S.peer ? S.via : "");
    {   // v18: the Steam link
        TunView tv; TunGetView(&tv);
        PutStr(body, sizeof body, "code", tv.lobbyState == 2 ? tv.code : "");
        Put(body, sizeof body, "steam = %s, lobby = %d, tport = %d, relayed = %d, inviteseq = %d, ",
            tv.kind != TK_NONE && tv.lobbyState != 3 ? "true" : "false", tv.lobbyState, S.role == R_CLIENT && tv.up ? tv.bridgePort : 0, tv.relayed, tv.inviteSeq);
        char il[48]; _snprintf_s(il, sizeof il, _TRUNCATE, "steam:%llu%s%s", (unsigned long long)tv.inviteLobby, tv.inviteKey[0] ? " " : "", tv.inviteKey);   // v40: with the key
        PutStr(body, sizeof body, "invite", tv.inviteSeq ? il : "");
        Put(body, sizeof body, "simlag = %d, simloss = %d, ", tv.up ? tv.lag : 0, tv.up ? tv.loss : 0);
        static char fi[TUN_FRIENDS_MAX][200]; char fn[TUN_FRIENDS_MAX][64], fp[TUN_FRIENDS_MAX][8], fpl[TUN_FRIENDS_MAX][8]; uint64_t fl[TUN_FRIENDS_MAX];
        int nf = TunFriends(fn, fl, fp, fi, fpl, TUN_FRIENDS_MAX);
        Put(body, sizeof body, "friends = { ");
        for (int i = 0; i < nf; i++) {
            char a[40]; _snprintf_s(a, sizeof a, _TRUNCATE, "steam:%llu", (unsigned long long)fl[i]);
            Put(body, sizeof body, "{ "); PutStr(body, sizeof body, "n", fn[i]); PutStr(body, sizeof body, "a", a); PutStr(body, sizeof body, "p", fp[i]); PutStr(body, sizeof body, "i", fi[i]); PutStr(body, sizeof body, "pl", fpl[i]); Put(body, sizeof body, "}, ");
        }
        Put(body, sizeof body, "}, ");
        // v29: open games (hosts that let anyone find them)
        static TunOpenGame og[TUN_OPEN_MAX];
        int ostate, no = TunOpenGames(og, TUN_OPEN_MAX, &ostate);
        Put(body, sizeof body, "opensearch = %d, open = { ", ostate);
        for (int i = 0; i < no; i++) {
            char a[40]; _snprintf_s(a, sizeof a, _TRUNCATE, "steam:%llu", (unsigned long long)og[i].lobby);
            Put(body, sizeof body, "{ "); PutStr(body, sizeof body, "n", og[i].name); PutStr(body, sizeof body, "a", a);
            PutStr(body, sizeof body, "i", og[i].info); PutStr(body, sizeof body, "why", og[i].why); PutStr(body, sizeof body, "pl", og[i].pl);   // v43
            PutStr(body, sizeof body, "c", og[i].camp);   // campaign check
            Put(body, sizeof body, "cd = %s, ping = %d, own = %s }, ", og[i].campDiff ? "true" : "false", og[i].ping, og[i].own ? "true" : "false");
        }
        Put(body, sizeof body, "}, ");
    }
    PutStr(body, sizeof body, "listing", S.listing);
    PutStr(body, sizeof body, "key", S.role == R_HOST ? S.hostKey : "");   // v40: the code without Steam (address joins)
    PutStr(body, sizeof body, "last", S.nRecent ? S.recent[0].addr : "");
    Put(body, sizeof body, "peer = %s, ping = %d, players = %d, ingame = %s, ", S.peer ? "true" : "false", S.pingMs, S.players, S.ingame ? "true" : "false");
    Put(body, sizeof body, "pstate = %d, ppage = %s, ", S.partnerState, S.partnerPage ? "true" : "false");
    Put(body, sizeof body, "xfer = %d, xdone = %u, xtotal = %u, ", S.xferDir, S.xferDone, S.xferTotal);
    PutStr(body, sizeof body, "fmoffer", S.fmOffer); PutStr(body, sizeof body, "fmlabel", S.fmLabel);   // fan mission downloads
    PutStr(body, sizeof body, "fmfile", S.fmFile); PutStr(body, sizeof body, "fmsize", S.fmSize); PutStr(body, sizeof body, "fmdonefile", S.fmDoneFile);
    Put(body, sizeof body, "fmofferseq = %d, fmdone = %d, fmauto = %s, fmtestopen = %s, fmws = %s, ", S.fmOfferSeq, S.fmDoneSeq, FmAutoTest() ? "true" : "false", FmOpenTest() ? "true" : "false", S.fmWs ? "true" : "false");
    PutStr(body, sizeof body, "info", S.info);
    PutStr(body, sizeof body, "ready", S.role == R_NONE ? "" : S.ready);   // v43 lobby
    PutStr(body, sizeof body, "pl", S.pl);
    Put(body, sizeof body, "readygen = %d, handshaking = %d, ", S.readyGen, S.handshaking);
    PutStr(body, sizeof body, "mods", S.modsMine); PutStr(body, sizeof body, "peermods", S.modsPeer);
    PutStr(body, sizeof body, "modver", S.versMine); PutStr(body, sizeof body, "peermodver", S.versPeer);   // v33
    Put(body, sizeof body, "modcount = %d, ", S.modCount);
    PutStr(body, sizeof body, "onDeath", S.onDeath); Put(body, sizeof body, "respawnDelay = %d, ", S.respawnDelay);
    PutStr(body, sizeof body, "respawnAt", S.respawnAt); PutStr(body, sizeof body, "watchView", S.watchView);
    PutStr(body, sizeof body, "hostsettings", S.hostSettings);
    PutStr(body, sizeof body, "gold", S.gold);
    PutStr(body, sizeof body, "shop", S.shop);
    PutStr(body, sizeof body, "partnerMarker", S.marker);
    PutStr(body, sizeof body, "partnerDistance", S.dist);
    PutStr(body, sizeof body, "skin", S.skin);
    PutStr(body, sizeof body, "colour", S.colour);
    PutStr(body, sizeof body, "upnp", S.upnp);
    PutStr(body, sizeof body, "confirmLoad", S.confirm);   // v37
    PutStr(body, sizeof body, "lateJoin", S.lateJoin);     // v42
    PutStr(body, sizeof body, "shareMods", S.shareMods);   // the host's mods (tfc_modget.c)
    PutStr(body, sizeof body, "acceptPlugins", S.acceptPlugins);   // v58: plugins (tfc_plugget.c)
    PutStr(body, sizeof body, "plugask", S.plugAsk); PutStr(body, sizeof body, "plugget", S.plugGet); PutStr(body, sizeof body, "plugfrom", S.plugFrom);
    Put(body, sizeof body, "plugready = %d, rejoinseq = %d, ", S.plugReadySeq, S.rejoinSeq);
    PutStr(body, sizeof body, "rejoin", S.rejoin);
    Put(body, sizeof body, "modflow = %s, moddone = %d, ", S.modFlow ? "true" : "false", S.modDoneSeq);
    PutStr(body, sizeof body, "modget", S.modGet);
    PutStr(body, sizeof body, "modsum", S.modSum);
    {   // host: a download from us under way (fan mission or mods): the first one's name and progress, how many in all
        const Peer *u = NULL; int n = 0;
        for (int i = 0; i < TFC_MAX_PEERS; i++) if (g_peers[i].s != INVALID_SOCKET && g_peers[i].fm == 1) { if (!u) u = &g_peers[i]; n++; }
        PutStr(body, sizeof body, "upname", u ? u->name : "");
        Put(body, sizeof body, "updone = %llu, uptotal = %llu, upmods = %s, upcount = %d, ", u ? u->fmAck : 0ull, u ? u->fmSize : 0ull, u && u->fmKind ? "true" : "false", n);
    }
    Put(body, sizeof body, "joinask = %d, netgo = %s, joining = %s, ", S.joinAsk, S.netGo ? "true" : "false", (S.joinAsk || g_lj) ? "true" : "false");   // v42
    Put(body, sizeof body, "reloading = %s, reloadfail = %d, reloadready = %d, reloadslot = %d, synching = %s, ", g_reload ? "true" : "false",
        S.reloadFail, S.reloadReady, g_reload == 1 ? g_reloadSlot : -1, S.synching ? "true" : "false");   // v37
    PutStr(body, sizeof body, "reloadwhy", S.reloadWhy);
    Put(body, sizeof body, "hostrestart = %s, ", S.hostRestart ? "true" : "false");   // v38
    Put(body, sizeof body, "upnpstate = %ld, upnpfail = %ld, ", (long)g_upnpState, (long)g_upnpFail);
    PutStr(body, sizeof body, "extip", g_upnpExt);
    PutStr(body, sizeof body, "mystats", S.myStats); PutStr(body, sizeof body, "pstats", S.pStats);
    // phase 2b: every other player - the connections (host: each client; client: the host) with what they are doing,
    // the host's roster (every player's engine number, seat, name), and every other player's mission stats
    Put(body, sizeof body, "maxPlayers = %d, seat = %d, peers = { ", S.maxPlayers, S.role == R_NONE ? 0 : SeatOf(S.role, S.seat));
    for (int i = 0; i < TFC_MAX_PEERS; i++) {
        const Peer *q = &g_peers[i];
        if (q->s == INVALID_SOCKET || !q->hello) continue;
        Put(body, sizeof body, "{ "); PutStr(body, sizeof body, "n", q->name);
        Put(body, sizeof body, "st = %d, pg = %s, ping = %d, seat = %d }, ", q->state, q->page ? "true" : "false", q->pingMs, S.role == R_HOST ? q->seat : 1);
    }
    Put(body, sizeof body, "}, roster = { ");
    for (const char *ln = S.roster; ln && *ln; ) {
        const char *e = strchr(ln, '\n'); size_t m = e ? (size_t)(e - ln) : strlen(ln);
        char line[100]; if (m >= sizeof line) m = sizeof line - 1; memcpy(line, ln, m); line[m] = 0;
        int num = 0, seat = 0, at = 0;
        if (sscanf_s(line, "%d %d %n", &num, &seat, &at) >= 2 && at > 0) { Put(body, sizeof body, "{ num = %d, seat = %d, ", num, seat); PutStr(body, sizeof body, "n", line + at); Put(body, sizeof body, "}, "); }
        ln = e ? e + 1 : NULL;
    }
    Put(body, sizeof body, "}, others = { ");
    if (S.role == R_HOST) {
        for (int i = 0; i < TFC_MAX_PEERS; i++) {
            const Peer *q = &g_peers[i];
            if (q->s == INVALID_SOCKET || !q->hello) continue;
            Put(body, sizeof body, "{ "); PutStr(body, sizeof body, "n", q->name); PutStr(body, sizeof body, "s", q->stats);
            Put(body, sizeof body, "live = { %d, %d, %d } }, ", q->live[0], q->live[1], q->live[2]);
        }
        for (int i = 0; i < TFC_MAX_PEERS; i++) if (g_left[i].name[0]) {   // review: clients who left (the page marks them so)
            Put(body, sizeof body, "{ "); PutStr(body, sizeof body, "n", g_left[i].name); PutStr(body, sizeof body, "s", g_left[i].stats);
            Put(body, sizeof body, "live = { %d, %d, %d }, gone = true }, ", g_left[i].live[0], g_left[i].live[1], g_left[i].live[2]);
        }
    } else if (S.role == R_CLIENT && S.peer) {
        Put(body, sizeof body, "{ "); PutStr(body, sizeof body, "n", S.peerName); PutStr(body, sizeof body, "s", S.pStats); Put(body, sizeof body, "live = { 0, 0, 0 } }, ");
        for (int k = 2; k <= 4; k++) {
            if (!g_ostats[k].name[0] || k == S.seat) continue;
            Put(body, sizeof body, "{ "); PutStr(body, sizeof body, "n", g_ostats[k].name); PutStr(body, sizeof body, "s", g_ostats[k].stats); Put(body, sizeof body, "live = { 0, 0, 0 } }, ");
        }
    }
    Put(body, sizeof body, "}, ");
    Put(body, sizeof body, "plive = { %d, %d, %d }, ", S.pLive[0], S.pLive[1], S.pLive[2]);
    Put(body, sizeof body, "shopseq = %d, shoplog = { ", S.shopSeq);
    for (int i = 0; i < S.nShop; i++) { char q[300]; LuaStr(q, sizeof q, S.shopLog[i]); Put(body, sizeof body, "%s, ", q); }
    Put(body, sizeof body, "}, ");
    Put(body, sizeof body, "kitready = %s, savewaiting = %s, hostend = %d, final = %s, ", S.relayReady ? "true" : "false", S.saveWaiting ? "true" : "false", S.lastEnd,
        S.finalMission ? "true" : "false");
    Put(body, sizeof body, "recent = { ");
    for (int i = 0; i < S.nRecent; i++) {
        Put(body, sizeof body, "{ "); PutStr(body, sizeof body, "a", S.recent[i].addr); PutStr(body, sizeof body, "n", S.recent[i].name); Put(body, sizeof body, "}, ");
    }
    Put(body, sizeof body, "}, scanning = %s, lan = { ", S.scanning ? "true" : "false");
    for (int i = 0; i < S.nLan; i++) {
        Put(body, sizeof body, "{ "); PutStr(body, sizeof body, "a", S.lan[i].addr); PutStr(body, sizeof body, "n", S.lan[i].name);
        PutStr(body, sizeof body, "c", S.lan[i].camp);
        PutStr(body, sizeof body, "pl", S.lan[i].pl); PutStr(body, sizeof body, "i", S.lan[i].info);   // v43
        Put(body, sizeof body, "cd = %s, p = %d, busy = %s, open = %s }, ", S.lan[i].campDiff ? "true" : "false", S.lan[i].port, S.lan[i].busy ? "true" : "false", S.lan[i].open ? "true" : "false");
    }
    Put(body, sizeof body, "}, cmdseq = %d, cmd = \"%s\", slot = %d, mission = %d, diff = %d, loot = %d, port = %d }\n",
        S.cmdSeq, S.cmd, S.slot, S.mission, S.diff, S.loot, TFC_PORT);
    S.dirty = 0;
    SesUnlock();
    if (strlen(body) >= sizeof body - 2) {   // cut off: dofile would fail and the page would keep the old state
        static int warned; if (!warned++) Log("session: state text too long (%zu bytes) - not written", strlen(body));
        return;
    }
    if (!key[0]) return;
    CreateDirectoryA("tfengine", NULL);   // v55: the co-op page's files (was local\tfcoop)
    CreateDirectoryA("tfengine\\tfcoop", NULL);
    char path[MAX_PATH];
    _snprintf_s(path, sizeof path, _TRUNCATE, "tfengine\\tfcoop\\state_%s.lua", key);
    if (!WriteWholeFile(path, body, (DWORD)strlen(body))) Log("session: could not write %s (%lu)", path, GetLastError());
}

static void CleanOldStateFiles(void)   // leftovers of earlier runs (the page key changes every start)
{
    WIN32_FIND_DATAA fd;
    HANDLE h = FindFirstFileA("tfengine\\tfcoop\\state_*", &fd);
    if (h == INVALID_HANDLE_VALUE) return;
    FILETIME now; GetSystemTimeAsFileTime(&now);
    ULONGLONG n = ((ULONGLONG)now.dwHighDateTime << 32) | now.dwLowDateTime;
    do {
        ULONGLONG t = ((ULONGLONG)fd.ftLastWriteTime.dwHighDateTime << 32) | fd.ftLastWriteTime.dwLowDateTime;
        if (n > t && n - t > 10ull * 60 * 10000000) {   // 10 minutes without an update
            char p[MAX_PATH]; _snprintf_s(p, sizeof p, _TRUNCATE, "tfengine\\tfcoop\\%s", fd.cFileName);
            DeleteFileA(p);
        }
    } while (FindNextFileA(h, &fd));
    FindClose(h);
}

// Campaign check: the folder this campaign's saves are in. The original campaign: Saved Games\...\saves. A fan mission
// has its own, saves\<name> (0x4A2A10, "user:/saves/{}/", which every slot's path goes through, quick save too); a
// Workshop one's is named after the file Steam installed, without its extension (tfc_workshop.c). The fan mission's
// folder is made when missing (a player who never saved in it receives the host's save there). Returns 1 in a fan mission.
static int SaveFolder(char *out, size_t n)
{
    char name[256], folder[256] = "";
    _snprintf_s(out, n, _TRUNCATE, "%s\\saves", g_savedGames);
    FmName(name, sizeof name);
    if (!name[0]) return 0;
    if (WsId(name)) {   // a Workshop one: its file's name without the extension (0x4A2A10)
        char file[MAX_PATH]; WsInstalled(WsId(name), file, sizeof file);
        const char *b = strrchr(file, '\\'); b = b ? b + 1 : file;
        strncpy_s(folder, sizeof folder, b, _TRUNCATE);
        char *dot = strrchr(folder, '.'); if (dot) *dot = 0;
    } else strcpy_s(folder, sizeof folder, name);
    if (!folder[0] || strpbrk(folder, "\\/:*?\"<>|") || !strcmp(folder, ".") || !strcmp(folder, "..")) {
        static char warned[256];
        if (strcmp(warned, name)) { strcpy_s(warned, sizeof warned, name); Log("session: ERROR no saves folder known for the fan mission \"%s\" - using saves", name); }
        return 0;
    }
    size_t at = strlen(out);
    _snprintf_s(out + at, n - at, _TRUNCATE, "\\%s", folder);
    CreateDirectoryA(out, NULL);   // (already there: nothing happens)
    return 1;
}

static void SaveSlotPath(int slot, char *out, size_t n)
{
    char dir[MAX_PATH];
    SaveFolder(dir, sizeof dir);   // campaign check: a fan mission's own folder
    if (slot == 15) _snprintf_s(out, n, _TRUNCATE, "%s\\quick.sav", dir);
    else _snprintf_s(out, n, _TRUNCATE, "%s\\game%04d.sav", dir, slot);
}

// --- message handling ----------------------------------------------------------------------------------
static void SendSettings(void)   // host: its death settings, for the client's page
{
    char t[64];
    SesLock(); _snprintf_s(t, sizeof t, _TRUNCATE, "%s|%d|%s|%s|%s", S.onDeath, S.respawnDelay, S.respawnAt, S.gold, S.shop); SesUnlock();
    SendMsg(M_SETTINGS, t, (unsigned)strlen(t));
}

static void SendInfo(void)
{
    char t[200];
    SesLock(); strcpy_s(t, sizeof t, S.info); SesUnlock();
    if (t[0]) SendMsg(M_INFO, t, (unsigned)strlen(t));
}

static void ReloadGo(const char *why);   // v37
static void LateJoinBegin(void);   // v42
static void OutPreReset(void);   // review 2
static void LootFanOut(void);
static void RosterSend(void);
// review: a start goes on once nobody it went to still has to answer: after the last READY, and also when one it
// waited for drops, times out or can't load (the others may be loading it already). 1 if it went.
static int StartGoIfAllReady(void)
{
    int confirmed = 0;
    for (int i = 0; i < TFC_MAX_PEERS; i++) if (g_peers[i].s != INVALID_SOCKET) {
        if (g_peers[i].waitReadyAt) return 0;
        if (g_peers[i].readyOk) confirmed = 1;
    }
    if (g_sentKind == 4) { g_sentKind = 0; ReloadGo("every player still here has the save - loading it"); return 1; }
    if (g_sentKind != 1 && g_sentKind != 3) return 0;
    // review 2: nobody it went to has it (no READY in time, couldn't load, or left): the start is off, as with one
    // partner before (the host stayed put); the line already says why
    if (!confirmed) { g_sentKind = 0; Log("session: nobody confirmed the save - the start is off"); return 0; }
    SesLock();
    if (!S.peer) { SesUnlock(); g_sentKind = 0; return 0; }
    if (g_sentKind == 3) SesSet("loading", "%s %s loading the mission.", S.peerName, S.peer > 1 ? "are" : "is");   // relay: the host is in it already
    else {
        strcpy_s(S.cmd, sizeof S.cmd, "load"); S.slot = g_goSlot;
        S.cmdSeq++;
        SesSet("loading", "%s %s loading too.", S.peerName, S.peer > 1 ? "are" : "is");
    }
    SesUnlock();
    g_sentKind = 0;
    return 1;
}
// v19: `fmt` may hold one %s for the partner's name; short lines, as games say it ("Player Two has left the game.")
// Phase 2: the current peer (g_cur) leaves. On a client that is the host: the session is over. On the host the others
// play on: their scripts hide that player (link "gone <num>"), a load for everyone stops waiting for them.
static void PartnerGone(const char *fmt)
{
    int wasPeer = CUR.hello, num = CUR.num;
    char who[64]; strcpy_s(who, sizeof who, CUR.name[0] ? CUR.name : "The other player");
    SesLock();
    char why[200];
    _snprintf_s(why, sizeof why, _TRUNCATE, fmt, who);
    int ingame = S.ingame, client = S.role == R_CLIENT;
    int joining = !client && g_cur == g_ljPeer && (S.joinAsk || g_lj);   // v42: they were still joining our mission, never in it
    SesUnlock();
    if (CUR.s != INVALID_SOCKET) { closesocket(CUR.s); CUR.s = INVALID_SOCKET; }   // v40: the rest of CloseConn at the end
    int others = 0;   // the ones still here (this one's socket is closed already); review 2: past the handshake only
    for (int i = 0; i < TFC_MAX_PEERS; i++) if (g_peers[i].s != INVALID_SOCKET && g_peers[i].hello) others++;
    SesLock(); if (S.role != R_NONE) SesSet(others ? NULL : "left", "%s", why); SesUnlock();
    if (client) TunStop();   // v18: out of the host's Steam lobby (a host keeps its own for the next player)
    if (client) CfgClear();  // v27: back to our own settings files
    // v20: also while this mission loads (our synch started, not finished): the script reads it once it runs.
    // Phase 2: with the player's number when it is known; "gone" alone = the session's partner (the host, on a client;
    // everyone, on the host - only when nobody is left, or other players' scripts would hide them all)
    if (wasPeer && (ingame || (g_playerSince && !g_nudged))) {
        char st[24];
        if (joining) strcpy_s(st, sizeof st, "joinfail");
        else if (num > 0 && !client) _snprintf_s(st, sizeof st, _TRUNCATE, "gone %d", num);
        else strcpy_s(st, sizeof st, "gone");
        if (client || num > 0 || !others || joining) LinkWriteAs(st, who);
    }
    if (wasPeer && (client || !others)) g_kitAbort = 1;   // v19: a shop run / host's-save load under way is off (game thread clears it)
    SesLock(); if (client) S.hostRestart = 0; SesUnlock();   // v38
    if (!client && g_cur == g_ljPeer) GameReq(GR_LJ_STOP, 0);   // v42: a late join under way is over (the game thread lifts its pause)
    // v37: a load for everyone under way: the host loads once nobody else is waiting for it; a client's old mission ends
    // ("gone"). Nobody else is told anything now, so the flag goes (it would hide the next mission's end).
    if (ReloadSeen()) {   // v40: as it will be on the game thread
        int waitingOthers = 0;
        for (int i = 0; i < TFC_MAX_PEERS; i++) if (i != g_cur && g_peers[i].s != INVALID_SOCKET && g_peers[i].waitReadyAt) waitingOthers = 1;
        if (!client && g_sentKind == 4 && joining && !others) { g_sentKind = 0; GameReq(GR_RELOAD_CANCEL, 0); Log("latejoin: the joiner went before taking the save - our mission goes on"); }
        // review: with others the late join's save went to them too (they are loading it): go on without the joiner
        else if (!client && g_sentKind == 4 && !waitingOthers) { g_sentKind = 0; ReloadGo(others ? "the last player we waited for went - loading" : "the partner went - loading alone"); }
        if (client || !others) GameReq(GR_RELOAD_GONE, client);   // v40: the game thread drops it (a client's save isn't loaded after the session ended)
    }
    if (g_cur == g_ljPeer) g_ljPeer = -1;
    if (!client && wasPeer) {   // review: their stats stay on the host's stats page (a column "left before the mission ended")
        for (int i = 0; i < TFC_MAX_PEERS; i++) if (!g_left[i].name[0]) {
            strcpy_s(g_left[i].name, sizeof g_left[i].name, CUR.name); strcpy_s(g_left[i].stats, sizeof g_left[i].stats, CUR.stats);
            memcpy(g_left[i].live, CUR.live, sizeof g_left[i].live); break;
        }
    }
    CloseConn();   // v40: last: it clears g_sentKind (PartnerStateReset) when nobody is left
    if (!client && others) { RosterSend(); ReadyResetAll("a player left"); LootFanOut(); if (g_sentKind == 1 || g_sentKind == 3) StartGoIfAllReady(); }
}

// v42 late join: a player joining while the host plays a mission. Their game joins ours (M_NETGO -> net_client)
// once we let them in; the game thread (LateJoinTick) then pauses our mission, saves it and loads it for both. With
// lateJoin "ask" the host answers in the game menu first (dialog_coop_join.rml -> tfcoop_joinanswer), for a minute.
static ULONGLONG g_joinAskAt;
static int g_joinAskSeq;
static void LateJoinAccept(void)   // session thread; g_cur = the joiner
{
    char name[64], me[64], t[200];
    SesLock(); S.joinAsk = 0; S.dirty = 1; strcpy_s(name, sizeof name, CUR.name); strcpy_s(me, sizeof me, S.myName);
    SesSet("ready", "%s is joining your mission.", name); SesUnlock();
    GameReq(GR_LJ_OPEN, 1);
    LinkWriteAs("joining", name);
    {   // 4-player batch: the clients already in the game let the joiner's game in too - before the joiner hears "join now"
        int sv = g_cur, n = 0;
        for (g_cur = 0; g_cur < TFC_MAX_PEERS; g_cur++)
            if (g_cur != g_ljPeer && CUR.s != INVALID_SOCKET && CUR.hello) { SendMsg(M_LJOPEN, NULL, 0); n++; }
        g_cur = sv;
        if (n) Log("latejoin: %d other player(s) told to let them in too", n);
    }
    SendMsg(M_NETGO, NULL, 0);
    _snprintf_s(t, sizeof t, _TRUNCATE, "Joining %s's mission. Their game saves it and loads it for both of you.", me);
    SendMsg(M_NOTE, t, (unsigned)strlen(t));
    Log("latejoin: %s is let into our mission", name);
}
static void LateJoinBegin(void)   // session thread: the current peer's hello passed while we play a mission
{
    char lj[8], name[64], me[64], t[200];
    g_ljPeer = g_cur;
    SesLock(); strcpy_s(lj, sizeof lj, S.lateJoin); strcpy_s(name, sizeof name, CUR.name); strcpy_s(me, sizeof me, S.myName); SesUnlock();
    if (strcmp(lj, "yes") == 0) { LateJoinAccept(); return; }
    SesLock(); S.joinAsk = ++g_joinAskSeq; S.dirty = 1; SesSet("ready", "%s wants to join your mission. Open the game menu (Esc) to answer.", name); SesUnlock();
    g_joinAskAt = GetTickCount64();
    LinkWriteAs("joinask", name);
    _snprintf_s(t, sizeof t, _TRUNCATE, "%s is in a mission. Waiting for them to let you in.", me);
    SendMsg(M_NOTE, t, (unsigned)strlen(t));
    Log("latejoin: %s asks to join our mission - waiting for our answer", name);
}
// Not joining after all: they hear why (M_BUSY ends their side), our page says so, the HUD too (link).
static void LateJoinStop(const char *toThem, const char *forUs, const char *link)   // session thread; the joiner goes
{
    if (g_ljPeer < 0) return;
    int sv = g_cur; g_cur = g_ljPeer;
    char name[64]; strcpy_s(name, sizeof name, CUR.name);
    if (toThem && CUR.s != INVALID_SOCKET) SendMsg(M_BUSY, toThem, (unsigned)strlen(toThem));
    GameReq(GR_LJ_STOP, 0);
    if (link) LinkWriteAs(link, name);
    Log("latejoin: stopped - %s", forUs);
    g_ljPeer = -1;
    CloseConnGently();
    g_cur = sv;
    RosterSend();   // review: the others' rosters lose them
    ReadyResetAll("a join stopped");   // v43
    SesLock(); S.joinAsk = 0; S.dirty = 1; SesSet(S.peer ? "ready" : "listening", "%s", forUs); SesUnlock();
}
static void SesLateJoinFailed(const char *why)   // game thread
{
    SesLock(); strncpy_s(S.ljFailWhy, sizeof S.ljFailWhy, why, _TRUNCATE); S.reqLjFail = 1; SesUnlock();
    SesWake();
}
// tfcoop_joinanswer 1|0 (the host's game menu dialog): let the waiting player in, or not now
static void __cdecl CmdJoinAnswer(const char *arg)
{
    int a = (arg && arg[0] == '1') ? 1 : 2, asked;
    SesLock(); asked = S.joinAsk; if (asked) S.reqJoinAnswer = a; SesUnlock();
    Log("latejoin: the host answered %s%s", a == 1 ? "yes" : "not now", asked ? "" : " (nobody is asking now)");
    SesWake();
}

// v37: the host's load for both didn't happen (the save couldn't be read or sent, or the partner couldn't take it):
// both stay in the mission. The menu's wait dialog (reloadfail) or the HUD says so.
static void ReloadCancel(const char *why)
{
    GameReq(GR_RELOAD_CANCEL, 0);   // v40: g_reload / g_reloadNow change on the game thread
    SesLock(); S.reloadFail++; strncpy_s(S.reloadWhy, sizeof S.reloadWhy, why, _TRUNCATE); S.dirty = 1; SesUnlock();
    Log("reload: cancelled - %s", why);
    if (!g_lj) LinkWrite("reloadfail");   // the HUD too: the menu's wait dialog may have been closed (v42: a late join says joinfail)
}
// review: a load request the proxy didn't take (not hosting a co-op mission, no partner, a bad slot): the wait
// dialog says why instead of waiting. A load already under way is left as it is.
static void ReloadRefused(const char *why)
{
    SesLock(); S.reloadFail++; strncpy_s(S.reloadWhy, sizeof S.reloadWhy, why, _TRUNCATE); S.dirty = 1; SesUnlock();
    Log("reload: request refused - %s", why);
}
// v37 host: load now. From the menu, the wait dialog does it (the game's own load, its dialog closed first); the proxy
// only if the dialog hasn't within 3 s. From quick load, the game thread does it at once.
static void ReloadGo(const char *why)
{
    Log("reload: %s", why);
    if (g_reloadMenu) { SesLock(); S.reloadReady++; S.dirty = 1; SesUnlock(); g_reloadGoAt = GetTickCount64() + 3000; }
    else GameReq(GR_RELOAD_GO, 0);   // v40: in order with the other requests
}

// v19: who may send what. Before the handshake passes only hello/ping/busy count (a stranger reaching an open
// port 5069 could otherwise overwrite slot 20 or end the mission); after it, each side only takes the
// messages the other role sends.
static int MsgAllowed(int type, int peer, int role)
{
    if (type == M_PING || type == M_PONG) return 1;
    if (type == M_HELLO) return !peer;   // v40: once; a second one re-sent ~1 MB of settings or dropped the peer uncleaned
    if (type == M_BUSY) return role == R_CLIENT;   // v42: also after the hello (the host said no to joining its mission)
    if (type == M_FMINFO || type == M_FMDATA || type == M_FMEND) return role == R_CLIENT && CUR.fm == 2;   // a download connection only
    if (type == M_FMACK) return role == R_HOST && CUR.fm == 1;
    if (!peer) return 0;
    switch (type) {
    case M_START_SAVE: case M_NOTE: case M_INFO: case M_SETTINGS: case M_FRESH:
    case M_GEARLOAD: case M_END: case M_CFG: case M_RELOAD: case M_NETGO: case M_SEAT: case M_ROSTER: case M_PSTATS: case M_LJOPEN: case M_READYALL:
        return role == R_CLIENT;   // from the host
    case M_READY: case M_GEAR: case M_LOADFAIL: case M_ME: case M_READYME:
        return role == R_HOST;     // from the client
    case M_BYE: case M_STATE: case M_LOOT: case M_LOOTLIVE: case M_SHOP: case M_STATS: case M_STIM: case M_CREDIT: case M_VO: case M_PLUG:
        return 1;                  // both ways
    default:
        return 0;                  // v40: no such message (3, the old M_START_MISSION, among them)
    }
}

static void HandleMsg(int type, const char *p, unsigned len)
{
    {
        int peer = CUR.hello, role; SesLock(); role = S.role; SesUnlock();
        if (!MsgAllowed(type, peer, role)) {
            static int refused;
            if (++refused <= 10 || refused % 100 == 0) Log("session: message %d refused (handshake %s, role %d)", type, peer ? "passed" : "not passed", role);
            return;
        }
    }
    if (type == M_BUSY) {   // v19 client: the host already has a partner
        char t[160]; unsigned m = len < sizeof t - 1 ? len : (unsigned)sizeof t - 1;
        memcpy(t, p, m); t[m] = 0; CleanText(t);
        SesLock(); SesSet("failed", "%s", t[0] ? t : "That host's game is full."); SesUnlock();   // v42: peer too (phase 2: CloseConn)
        CloseConn(); TunStop(); CfgClear();   // v42: a refusal after the hello: the host's settings files go too
        return;
    }
    if (type == M_FMINFO) { FmInfo(p, len); return; }   // fan mission download (tfc_fmget.c)
    if (type == M_FMDATA) { FmData(p, len); return; }
    if (type == M_FMEND) { FmEnd(p, len); return; }
    if (type == M_FMACK && len >= 8) {
        unsigned long long a; memcpy(&a, p, 8);
        if (a >= CUR.fmAck && a <= CUR.fmPos) { CUR.fmAck = a; SesLock(); S.dirty = 1; SesUnlock(); }   // (the host's page shows it)
        return;
    }
    if (type == M_SEAT && len >= 4) {   // phase 2 client: our seat (names our files)
        int seat; memcpy(&seat, p, 4);
        if (seat < 2 || seat > 4) { Log("session: ERROR seat %d from the host refused", seat); return; }
        SesLock(); S.seat = seat; S.dirty = 1; SesUnlock();
        Log("session: our seat is %d", seat);
        return;
    }
    if (type == M_ME && len >= 4) {   // phase 2 host: the client's engine player number
        int num; memcpy(&num, p, 4);
        if (num < 2 || num > 16) { Log("session: ERROR player number %d from %s refused", num, CUR.name); return; }
        if (CUR.num != num) { Log("session: %s is engine player %d", CUR.name, num); CUR.num = num; RosterSend(); }
        return;
    }
    if (type == M_READYME && len >= 4) {   // v43 host: a client pressed Ready (1) or took it back (0) in the lobby
        if (SesRole() != R_HOST) return;
        int on; memcpy(&on, p, 4);
        if (CUR.ready != (on != 0)) { CUR.ready = on != 0; Log("lobby: %s is %s", CUR.name, CUR.ready ? "ready" : "not ready"); }
        ReadySend();
        return;
    }
    if (type == M_READYALL) {   // v43 client: the host's ready flags for every client
        if (SesRole() != R_CLIENT) return;
        char t[64]; unsigned m = len < sizeof t - 1 ? len : (unsigned)sizeof t - 1;
        memcpy(t, p, m); t[m] = 0;
        for (char *q = t; *q; q++) if (!((*q >= '0' && *q <= '9') || *q == ':' || *q == ',')) *q = ',';
        SesLock(); if (strcmp(S.ready, t)) { strcpy_s(S.ready, sizeof S.ready, t); S.dirty = 1; } SesUnlock();
        return;
    }
    if (type == M_ROSTER) {   // phase 2 client: every player's engine number, seat and name
        char t[400]; unsigned m = len < sizeof t - 1 ? len : (unsigned)sizeof t - 1;
        memcpy(t, p, m); t[m] = 0;
        for (char *q = t; *q; q++) if ((unsigned char)*q < 32 && *q != '\n') *q = ' ';
        SesLock(); if (strcmp(S.roster, t)) { strcpy_s(S.roster, sizeof S.roster, t); S.dirty = 1; } SesUnlock();
        return;
    }
    if (type == M_LJOPEN) {   // 4-player batch, client: another player joins the host's running mission
        GameReq(GR_LJ_OPEN, 0);   // the game thread clears net+1C8 (LateJoinTick); our next synch closes it again
        Log("latejoin: another player joins the host's mission - our game lets them in too");
        return;
    }
    if (type == M_NETGO) {   // v42 client: the game's own session may be joined now (the Co-op page runs net_client)
        SesLock(); if (!S.netGo) { S.netGo = 1; S.dirty = 1; } SesUnlock();
        Log("session: the host says join the game now");
        return;
    }
    if (type == M_LOADFAIL) {   // v19 host: the client couldn't store or load what we sent
        char t[200]; unsigned m = len < sizeof t - 1 ? len : (unsigned)sizeof t - 1;
        memcpy(t, p, m); t[m] = 0; CleanText(t);
        CUR.waitReadyAt = 0;
        int others = 0, sentOthers = 0;   // review 2: sentOthers = the others this save went to (not a joiner still asking)
        for (int i = 0; i < TFC_MAX_PEERS; i++) if (i != g_cur && g_peers[i].s != INVALID_SOCKET && g_peers[i].hello) { others++; if (g_peers[i].inStart) sentOthers++; }
        if (g_sentKind == 4 && !sentOthers) { g_sentKind = 0; ReloadCancel(t); return; }   // v37: we stay in the mission, and so do they
        if (g_sentKind == 4) {   // review: the others are loading it already: this one is left out, the load goes on
            Log("reload: %s couldn't load (%s) - left out, the others go on", CUR.name, t);
            PartnerGone("%s's game couldn't load the save.");
            StartGoIfAllReady();
            return;
        }
        if (!g_nudged) {   // v20: a mission of ours waits for nothing (review: only that player's "out" with several)
            SesLock(); CUR.outPre = 1; CUR.outPreSince = 0; SesUnlock();   // review 2: PreSynchWatch lifts the wait once the rest are in
            char o[16]; if (CUR.num > 0) _snprintf_s(o, sizeof o, _TRUNCATE, "out %d", CUR.num); else strcpy_s(o, sizeof o, "out");
            if (g_playerSince && (CUR.num > 0 || !others)) LinkWriteAs(o, CUR.name);
        }
        Log("session: the partner couldn't load: %s", t);
        SesLock(); SesSet("ready", "%s's game couldn't load the save (%s). Try again, or ask them to leave and join again.", CUR.name, t); SesUnlock();
        if (g_sentKind == 1 || g_sentKind == 3) StartGoIfAllReady();   // review 2: settled now (the others who have it go on, else it is off)
        return;
    }
    if (type == M_PING) {   // answer with the same timestamp
        if (len == 8) SendMsg(M_PONG, p, 8);
        return;
    }
    if (type == M_PONG && len == 8) {
        ULONGLONG sent, now = GetTickCount64(); memcpy(&sent, p, 8);
        if (sent > now || now - sent >= 60000) return;   // v40: only a time we could have sent (it is our own ping's)
        int ms = (int)(now - sent);
        CUR.pingMs = ms;
        CUR.pingLow[2] = CUR.pingLow[1]; CUR.pingLow[1] = CUR.pingLow[0]; CUR.pingLow[0] = ms + 1;   // +1: 0 = no reading
        SesLock(); PeersSummary(); SesUnlock();
        return;
    }
    if (type == M_HELLO) {
        static char theirs[TFC_MODS_MAX * 5 + TFC_VERS_MAX + 1024], mods[TFC_MODS_MAX], vers[TFC_VERS_MAX];   // session thread only
        char why[300], name[64];
        unsigned m = len < sizeof theirs - 1 ? len : (unsigned)sizeof theirs - 1;
        memcpy(theirs, p, m); theirs[m] = 0;
        Log("session: partner hello: %s", theirs);
        HelloField(theirs, "name", name, sizeof name); CleanText(name);
        HelloField(theirs, "mods", mods, sizeof mods);
        HelloField(theirs, "modver", vers, sizeof vers);   // v33
        if (SesRole() == R_HOST) {
            // v40: an address join needs this session's key unless the game is listed (the tunnel checked its own
            // joiners: key, Steam friend or listed). Nothing about this game goes to a joiner without it.
            char kt[24], key[8], mine[8], via[8], host[64], pr[16]; int listed;
            HelloField(theirs, "key", kt, sizeof kt); KeyFromText(kt, key);
            HelloField(theirs, "proto", pr, sizeof pr); CleanText(pr);
            SesLock(); strcpy_s(mine, sizeof mine, S.hostKey); strcpy_s(via, sizeof via, CUR.via); strcpy_s(host, sizeof host, S.myName);   // review 2: this joiner's link (S.via is the first peer's)
            listed = strcmp(S.listing, "listed") == 0; SesUnlock();
            if (strcmp(pr, "") == 0 || atoi(pr) != TFC_PROTO) {   // first, so another release hears why and not "code"
                char t[200];
                _snprintf_s(t, sizeof t, _TRUNCATE, "Different co-op versions (yours %s, the host's %d). Both players need the same tfcoop release.", pr, TFC_PROTO);
                SendMsg(M_BUSY, t, (unsigned)strlen(t));
                SesLock(); SesSet(S.peer ? NULL : "listening", "%s couldn't join. Different co-op versions (yours %d, theirs %s). Both players need the same tfcoop release.",
                                  name[0] ? name : "A player", TFC_PROTO, pr); SesUnlock();
                CloseConnGently();
                return;
            }
            if (strcmp(via, "direct") == 0 && !listed && !(key[0] && strcmp(key, mine) == 0)) {
                char t[160];
                if (key[0]) _snprintf_s(t, sizeof t, _TRUNCATE, "That code doesn't match %s's game. Check it with them.", host);
                else _snprintf_s(t, sizeof t, _TRUNCATE, "%s's game needs its code as well as the address. Ask them for it.", host);
                SendMsg(M_BUSY, t, (unsigned)strlen(t));
                Log("session: address join %s - refused", key[0] ? "with a wrong key" : "without a key");
                g_keyFailAt = GetTickCount64();   // no new connection for a second (guessing)
                CloseConnGently();
                SesLock(); SesSet(S.peer ? NULL : "listening", "Someone tried to join without the right code. Waiting for a player to join."); SesUnlock();
                return;
            }
            {   // a download, not a join: our fan mission (tfc_fmget.c) or some of our mods (tfc_modget.c) instead of a session
                static char want[TFC_MODS_MAX + 8]; HelloField(theirs, "want", want, sizeof want);
                if (!strcmp(want, "fm")) { FmServeBegin(name[0] ? name : "A player"); return; }
                if (!strncmp(want, "mods:", 5)) { ModServeBegin(name[0] ? name : "A player", want + 5); return; }
                if (!strncmp(want, "plugins:", 8)) { PlugServeBegin(name[0] ? name : "A player", want + 8); return; }   // v58 (tfc_plugget.c)
            }
            {   // v42: a player arriving while we play a mission joins it only if the setting allows
                int ing; char lj[8]; SesLock(); ing = S.ingame; strcpy_s(lj, sizeof lj, S.lateJoin); SesUnlock();
                if (ing && (!strcmp(lj, "no") || !g_leavePatched)) {
                    char t[200];
                    if (!g_leavePatched) _snprintf_s(t, sizeof t, _TRUNCATE, "%s is in a mission, and this game version can't take a player into a running mission. Try again when it's over.", host);
                    else _snprintf_s(t, sizeof t, _TRUNCATE, "%s is in a mission and isn't letting anyone join until it's over. Try again then.", host);
                    SendMsg(M_BUSY, t, (unsigned)strlen(t));
                    Log("session: %s tried to join our mission - refused (%s)", name[0] ? name : "a player", g_leavePatched ? "setting" : "no leave patch");
                    CloseConnGently();
                    SesLock(); SesSet(S.peer ? NULL : "listening", "%s tried to join your mission. Your settings don't let anyone join a running mission.", name[0] ? name : "A player"); SesUnlock();
                    return;
                }
            }
            {   // campaign check: it may have changed since Host was clicked (main menu > Campaign): say the one we play now
                char now[300], was[300];
                FmField(now, sizeof now); HelloField(g_myHello, "fm", was, sizeof was);
                // (v44: also when shareMods changed - the hello's modsend. The mods themselves only change at a restart or a
                // switch, so a hello isn't rebuilt for them: cam_mod.ini says what the game will mount next, not what it has.)
                if (strcmp(now, was)) Log("session: the campaign changed since Host (\"%s\" -> \"%s\")", was, now);
                char share[4]; SesLock(); strcpy_s(share, sizeof share, S.shareMods); SesUnlock();
                if (strcmp(now, was)) BuildHello(g_myHello, sizeof g_myHello, "");
                else if (strcmp(g_helloShare, share)) BuildHelloEx(g_myHello, sizeof g_myHello, "", 1);   // only modsend changes
            }
            SendMsg(M_HELLO, g_myHello, (unsigned)strlen(g_myHello));   // v40: ours only now (it went out at once before)
        }
        int ok = CompareHello(g_myHello, theirs, why, sizeof why);
        SesLock();
        CUR.hello = ok;
        strcpy_s(CUR.name, sizeof CUR.name, name[0] ? name : "Player");
        int lateJoin = ok && S.role == R_HOST && S.ingame;   // v42: they join the mission we are playing
        int ljBusy = lateJoin && g_ljPeer >= 0 && g_ljPeer != g_cur && (S.joinAsk || g_lj);   // review: one at a time (two hellos close together)
        if (ok && S.role == R_HOST && !ljBusy) {   // phase 2: a seat (2-4) - the one this name had before, else the first free one
            int used[5] = { 0 };
            for (int i = 0; i < TFC_MAX_PEERS; i++) if (i != g_cur && g_peers[i].s != INVALID_SOCKET && g_peers[i].hello && g_peers[i].seat >= 2 && g_peers[i].seat <= 4) used[g_peers[i].seat] = 1;
            int seat = 0;
            for (int k = 2; k <= 4 && !seat; k++) if (!used[k] && strcmp(g_seatName[k], CUR.name) == 0) seat = k;
            for (int k = 2; k <= 4 && !seat; k++) if (!used[k]) seat = k;
            CUR.seat = seat ? seat : 2;
            strcpy_s(g_seatName[CUR.seat], sizeof g_seatName[0], CUR.name);
            for (int i = 0; i < TFC_MAX_PEERS; i++) if (strcmp(g_left[i].name, CUR.name) == 0) memset(&g_left[i], 0, sizeof g_left[i]);   // review 2: back: one column, their loot counted once
        }
        PeersSummary();
        strcpy_s(S.modsPeer, sizeof S.modsPeer, mods);
        strcpy_s(S.versPeer, sizeof S.versPeer, vers);
        int count = 0; for (const char *q = S.modsMine; *q; q++) if (*q == ':') count++;
        S.modCount = count;
        if (ok && ljBusy) Log("latejoin: %s asked while another player joins", CUR.name);
        else if (ok) SesSet("ready", S.role == R_HOST ? (lateJoin ? "%s wants to join your mission." : "%s has joined the game.") : "Connected to %s.", CUR.name);
        else if (S.role == R_HOST) SesSet(S.peer ? NULL : "listening", "%s couldn't join. %s", CUR.name, why);   // free for a retry
        else SesSet("mismatch", "%s", why);
        if (ok && S.role == R_CLIENT && strcmp(S.via, "direct") == 0) {   // codes change every session
            char ra[160]; strcpy_s(ra, sizeof ra, S.joinAddr); char *sp = strchr(ra, ' '); if (sp) *sp = 0;   // v40: without the code
            RecentAdd(ra, CUR.name);
        }
        SesUnlock();
        if (!ok && SesRole() == R_CLIENT) { FmOfferSet(g_myHello, theirs); ModOfferSet(g_myHello, theirs); PlugOfferSet(g_myHello, theirs); }   // v58: plugins   // what the page can offer when only the campaign or only the mods differ
        if (!ok) { CloseConnGently(); return; }   // v32: gently, so the other side reads our hello and says why too
        if (ljBusy) {
            char t[200], me[64]; SesLock(); strcpy_s(me, sizeof me, S.myName); SesUnlock();
            _snprintf_s(t, sizeof t, _TRUNCATE, "Another player is joining %s's mission. Try again in a minute.", me);
            SendMsg(M_BUSY, t, (unsigned)strlen(t));
            Log("latejoin: %s refused - another player is joining", CUR.name);
            CloseConnGently();
            return;
        }
        g_hostEnd = 0; OutPreReset();   // v20
        InterlockedExchange(&g_gearResend, 1);      // v41: the client's gear goes to the host again, changed or not (CmdGear)
        InterlockedExchange(&g_koEarlyLogged, 0);   // v41: a new session's start-up knockout gets its one line again
        SesLock(); S.myState = -1; S.myPageSent = -1; SesUnlock();   // -1: send ours on the next loop
        if (SesRole() == R_HOST) { int seat = CUR.seat; SendMsg(M_SEAT, &seat, sizeof seat); SendSettings(); SendInfo(); CfgSend(); }
        LinkWriteAs("ok", CUR.name);
        if (SesRole() == R_HOST) {   // v42: their game joins ours now, or (in a running mission) once we let them in
            if (lateJoin) LateJoinBegin();
            else { GameReq(GR_LJ_OPEN, 0); SendMsg(M_NETGO, NULL, 0); }
            RosterSend();   // (review: no loot fan-out to a newcomer: they didn't play the mission that ended)
            ReadyResetAll("a player joined");   // v43
        }
        return;
    }
    if (type == M_START_SAVE && len >= 4) {
        int hostSlot; memcpy(&hostSlot, p, 4);
        OutPreReset(); SesLock(); if (S.myWhere < 0) S.myWhere = 0; SesUnlock();   // v20: coming along again
        char path[MAX_PATH];
        SaveSlotPath(TFC_COOP_SLOT, path, sizeof path);
        int ok = WriteWholeFile(path, p + 4, len - 4);
        DWORD err = ok ? 0 : GetLastError();
        Log("session: received the host's save (slot %d, %u bytes) -> %s: %s (%lu)", hostSlot, len - 4, path, ok ? "written" : "WRITE FAILED", err);
        SesLock();
        // v37: the host's load or restart during the mission we are still in: this copy loads it at once (the game
        // thread, LoopExtra). No command for the Co-op page, which would load it a second time when next opened.
        int seen = ReloadSeen();   // v40: M_RELOAD's request may not have run on the game thread yet
        int reload = seen && S.ingame;
        if (hostSlot != TFC_RELAY_SLOT) S.hostRestart = 0;   // v38: the host loaded a save instead of restarting
        if (seen && !reload) { Log("reload: we left the mission meanwhile - the save comes the usual way"); GameReq(GR_RELOAD_CLEAR, 0); }
        if (ok && reload) {
            S.relayReady = 0; S.saveWaiting = 0;
            SesSet("loading", "Loading the host's save...");
        } else if (ok) {
            strcpy_s(S.cmd, sizeof S.cmd, "load"); S.slot = TFC_COOP_SLOT; S.cmdSeq++;
            S.relayReady = hostSlot == TFC_RELAY_SLOT; S.saveWaiting = !S.relayReady;   // v11: see the shop screen's Play
            SesSet("loading", "Loading the host's save...");
        } else SesSet("ready", "Couldn't store the host's save in your saves folder (Windows error %lu). Check that the disk isn't full and that the saves folder isn't read-only, then ask the host to start again.", err);
        SesUnlock();
        if (ok) SendMsg(M_READY, NULL, 0);
        else { const char *t = "it couldn't be stored on their PC"; SendMsg(M_LOADFAIL, t, (unsigned)strlen(t)); }   // v19: the host isn't left waiting
        if (ok && reload) { Log("reload: the host's %s - loading it now", seen == 2 ? "restarted mission" : "save"); GameReq(GR_RELOAD_GO, 0); }
        else if (reload) GameReq(GR_RELOAD_DROP, 0);   // our old mission goes on (the host doesn't load either); v40: game thread
        return;
    }
    if (type == M_RELOAD && len >= 4) {   // v37 client: the host loads a save (1) or restarts the mission (2)
        int kind; memcpy(&kind, p, 4);
        int ingame; SesLock(); ingame = S.ingame; SesUnlock();
        if (!ingame) {
            // v38: on our fail-screen debrief our Restart now goes to our own briefing and shop (modscript.lua)
            if (kind == 2) { SesLock(); S.hostRestart = 1; S.dirty = 1; SesUnlock(); }
            Log("reload: the host's %s, but we aren't in the mission - it comes the usual way", kind == 2 ? "restart" : "load");
            return;
        }
        GameReq(GR_RELOAD_SET, kind == 2 ? 2 : 1);   // v40: the game thread sets it (and g_clientRestart for a restart)
        SesLock(); S.dirty = 1; SesUnlock();
        Log("reload: the host %s for both players", kind == 2 ? "restarts the mission" : "loads a save");
        // v38: a restart: our game restarts too (LoopExtra), to our own briefing and shop
        return;
    }
    if (type == M_READY) {
        // v40: only for a start we are waiting on (a late READY after the 90 s give-up started "mission 0")
        if (!CUR.waitReadyAt) { Log("session: READY from %s with no start waiting for it - ignored", CUR.name); return; }
        CUR.waitReadyAt = 0; CUR.readyOk = 1;
        // phase 2: the start goes on once every player it went to has it
        if (!StartGoIfAllReady()) Log("session: %s has the save - waiting for the others (start kind %d)", CUR.name, g_sentKind);
        return;
    }
    if (type == M_BYE) { PartnerGone("%s has left the game."); return; }
    if (type == M_STATE && len >= 4) {
        int st, page = -1; memcpy(&st, p, 4);
        if (len >= 8) memcpy(&page, p + 4, 4);
        int prev = CUR.state, role, ingame;
        CUR.state = st; if (page >= 0) CUR.page = page;
        SesLock(); PartnerStateSum(); S.dirty = 1; role = S.role; ingame = S.ingame; SesUnlock();
        if (prev != st) Log("session: %s's state %d -> %d (page %d)", CUR.name, prev, st, page);
        // v20: they went back to the menus (End Game: state 5) while our mission waits for them to load it
        // Only after 10 s there (PreSynchWatch): the Co-op page can load our mission for them right away (run e1:
        // End Game in their briefing, back in 2 s). Sticky until they come back.
        // review 2: per player (one shared timer was cleared by any other player's state)
        if (st == 5 && prev != 5 && !g_nudged) { SesLock(); CUR.outPreSince = GetTickCount64(); SesUnlock(); }
        else if (st >= 1 && st <= 4) {
            int still = 0;
            SesLock(); CUR.outPreSince = 0; CUR.outPre = 0;
            for (int i = 0; i < TFC_MAX_PEERS; i++) if (g_peers[i].s != INVALID_SOCKET && g_peers[i].outPre) still = 1;
            SesUnlock();
            if (!still) g_partnerOutPre = 0;
        }
        if (!ingame || prev == st) return;
        int seen = ReloadSeen();   // v40
        if (seen == 2 && role == R_CLIENT && st == 5) {   // review: the host gave up its restart (End Game): it left
            GameReq(GR_RELOAD_CLEAR2, 0);   // v40: game thread
            Log("reload: the host ended the game instead of restarting");
            LinkWrite("out");
            return;
        }
        if (seen) return;   // v37: both are on their way to the reloaded mission: nobody "left"
        if ((prev == 1 || prev == 2) && st != 1 && st != 2) {   // the partner left the mission (End Game, debrief, ...)
            if (!(role == R_CLIENT && g_hostEnd)) {
                char o[16]; if (role == R_HOST && CUR.num > 0) _snprintf_s(o, sizeof o, _TRUNCATE, "out %d", CUR.num); else strcpy_s(o, sizeof o, "out");
                if (role == R_CLIENT || CUR.num > 0 || S.peer <= 1) LinkWriteAs(o, CUR.name);   // phase 2: "out" alone would hide every client
            }
        } else if (role == R_CLIENT && prev == 1 && st == 2) LinkWrite("hostmenu");
        else if (role == R_CLIENT && prev == 2 && st == 1) LinkWrite("hostback");
        return;
    }
    if (type == M_NOTE) {   // client: a status line from the host (e.g. it is starting a new mission)
        char t[200]; unsigned m = len < sizeof t - 1 ? len : (unsigned)sizeof t - 1;
        memcpy(t, p, m); t[m] = 0; CleanText(t);
        SesLock(); SesSet("waiting", "%s", t); SesUnlock();
        return;
    }
    if (type == M_INFO) {   // what is being played
        char t[200]; unsigned m = len < sizeof t - 1 ? len : (unsigned)sizeof t - 1;
        memcpy(t, p, m); t[m] = 0; CleanText(t);
        SesLock(); strcpy_s(S.info, sizeof S.info, t); S.dirty = 1; SesUnlock();
        return;
    }
    if (type == M_CFG) { CfgReceive(p, len); return; }   // v27: before any start message (TCP order)
    if (type == M_SETTINGS) {   // client: the host's death settings
        char t[64]; unsigned m = len < sizeof t - 1 ? len : (unsigned)sizeof t - 1;
        memcpy(t, p, m); t[m] = 0; CleanText(t);
        SesLock(); strcpy_s(S.hostSettings, sizeof S.hostSettings, t); S.dirty = 1; SesUnlock();
        return;
    }
    if (type == M_LOOTLIVE && len >= 12) {   // v12: the partner's loot so far (host: loot goals count the team)
        int v[3]; memcpy(v, p, 12);
        for (int i = 0; i < 3; i++) if (v[i] < 0 || v[i] > TFC_LOOT_MAX) { Log("session: ERROR the partner's loot %d %d %d refused", v[0], v[1], v[2]); return; }   // v40
        memcpy(CUR.live, v, sizeof CUR.live);
        SesLock(); PeersSummary(); SesUnlock();
        Log("session: %s carries loot %d gold, %d gems, %d goods", CUR.name, v[0], v[1], v[2]);
        return;
    }
    if (type == M_FRESH && len >= 12) {   // v12 client: the host starts a new mission - our own briefing and shop first
        int v[3]; memcpy(v, p, 12);
        // v40: mission files are miss1..miss99 (17 in the campaign, fan missions may number more), difficulty 0-3,
        // starting loot 0..TFC_LOOT_MAX: the page passes them to the game's start_game as they are
        if (v[0] < 1 || v[0] > 99 || v[1] < 0 || v[1] > 3 || v[2] < 0 || v[2] > TFC_LOOT_MAX) {
            Log("session: ERROR the host's new mission %d (difficulty %d, loot %d) refused", v[0], v[1], v[2]);
            return;
        }
        if (len >= 16) { unsigned seed; memcpy(&seed, p + 12, 4); BmSeedWrite(seed); Log("session: black market seed %u from the host", seed); }   // batch D
        OutPreReset(); SesLock(); if (S.myWhere < 0) S.myWhere = 0; SesUnlock();   // v20
        SesLock();
        strcpy_s(S.cmd, sizeof S.cmd, "start"); S.mission = v[0]; S.diff = v[1]; S.loot = v[2]; S.cmdSeq++;
        SesSet("loading", "The host is starting a new mission. Your own briefing and shop open first.");
        SesUnlock();
        return;
    }
    if (type == M_GEAR) {   // v12 host: the client's gear, kept with the next save we make
        char *t = (char *)malloc(len + 1);
        if (!t) return;
        memcpy(t, p, len); t[len] = 0;
        SesLock(); GearKeep(CUR.name, t); SesUnlock();   // phase 2: by name
        return;
    }
    if (type == M_GEARLOAD) {   // v12 client: our gear as it was when the host made the save it is loading
        char *t = (char *)malloc(len + 1);
        if (!t) return;
        memcpy(t, p, len); t[len] = 0;
        KitFromText(t);
        free(t);
        return;
    }
    if (type == M_SHOP) {   // v12: the partner bought or sold back something in the shared shop
        char t[120]; unsigned m = len < sizeof t - 1 ? len : (unsigned)sizeof t - 1;
        memcpy(t, p, m); t[m] = 0; CleanText(t);
        SesLock();
        if (S.nShop < 100) { strcpy_s(S.shopLog[S.nShop], sizeof S.shopLog[0], t); S.nShop++; S.shopSeq++; S.dirty = 1; }
        int host = S.role == R_HOST;
        SesUnlock();
        Log("session: %s's shop: %s", CUR.name, t);
        if (host) { int from = g_cur; FOR_PEERS(if (g_cur != from) SendMsg(M_SHOP, t, (unsigned)strlen(t))); }   // phase 2: one stock for everyone
        return;
    }
    if (type == M_PLUG) { PgIncoming(p, len); return; }   // v58: another plugin's message (tfc_plugget.c)
    if (type == M_VO && len >= 4) {   // v45: one of Garrett's lines another player's game played: ours plays it too
        int schema; memcpy(&schema, p, 4);
        SesLock(); int host = S.role == R_HOST; if (S.nVoIn < 8) S.voIn[S.nVoIn++] = schema; SesUnlock();
        if (host) { int from = g_cur; FOR_PEERS(if (g_cur != from) SendMsg(M_VO, &schema, 4)); }   // the other clients too
        return;
    }
    if (type == M_STIM && len >= 12) {   // v16: the partner knocked out one of our objects
        int v[3]; memcpy(v, p, 12);
        SesLock();
        if (S.nStimIn < 16) { S.stimIn[S.nStimIn].obj = v[0]; S.stimIn[S.nStimIn].stim = v[1]; memcpy(&S.stimIn[S.nStimIn].inten, &v[2], 4); S.stimIn[S.nStimIn].num = (S.role == R_HOST) ? CUR.num : 1; S.nStimIn++; }
        SesUnlock();
        return;
    }
    if (type == M_CREDIT) {   // v16: a stat we earned on another player's copy ("name amount")
        char t[64]; unsigned m = len < sizeof t - 1 ? len : (unsigned)sizeof t - 1;
        memcpy(t, p, m); t[m] = 0; CleanText(t);
        char n[40]; int a = 0;
        if (sscanf_s(t, "%39s %d", n, (unsigned)sizeof n, &a) == 2) {
            SesLock();
            if (S.nCreditIn < 32) { strcpy_s(S.creditIn[S.nCreditIn].name, sizeof S.creditIn[0].name, n); S.creditIn[S.nCreditIn].amount = a; S.nCreditIn++; }
            SesUnlock();
        }
        return;
    }
    if (type == M_STATS) {   // v15: the partner's mission stats
        char t[800]; unsigned m = len < sizeof t - 1 ? len : (unsigned)sizeof t - 1;
        memcpy(t, p, m); t[m] = 0; CleanText(t);
        strcpy_s(CUR.stats, sizeof CUR.stats, t);
        int host; SesLock(); strcpy_s(S.pStats, sizeof S.pStats, t); S.dirty = 1; host = S.role == R_HOST; SesUnlock();
        Log("session: %s's mission stats: %s", CUR.name, t);
        if (host) {   // phase 2b: the other clients' stats pages show this player too
            char r[1000]; _snprintf_s(r, sizeof r, _TRUNCATE, "%d\n%s\n%s", CUR.seat, CUR.name, t);
            int from = g_cur; FOR_PEERS(if (g_cur != from) SendMsg(M_PSTATS, r, (unsigned)strlen(r)));
        }
        return;
    }
    if (type == M_PSTATS) {   // phase 2b client: another client's mission stats, from the host
        char t[1000]; unsigned m = len < sizeof t - 1 ? len : (unsigned)sizeof t - 1;
        memcpy(t, p, m); t[m] = 0;
        char *n1 = strchr(t, '\n'), *n2 = n1 ? strchr(n1 + 1, '\n') : NULL;
        int seat = atoi(t);
        if (!n2 || seat < 2 || seat > 4) { Log("session: ERROR another player's stats refused"); return; }
        *n1 = 0; *n2 = 0; CleanText(n1 + 1); CleanText(n2 + 1);
        SesLock();
        strncpy_s(g_ostats[seat].name, sizeof g_ostats[0].name, n1 + 1, _TRUNCATE);
        strncpy_s(g_ostats[seat].stats, sizeof g_ostats[0].stats, n2 + 1, _TRUNCATE);
        S.dirty = 1;
        SesUnlock();
        Log("session: %s's mission stats (passed on by the host)", n1 + 1);
        return;
    }
    if (type == M_LOOT && len >= 4) {   // v11: loot in the mission that just ended
        int v, count = 1; memcpy(&v, p, 4);
        if (len >= 8) memcpy(&count, p + 4, 4);
        int host = SesRole() == R_HOST;
        if (v < 0 || v > (host ? TFC_LOOT_MAX : TFC_LOOT_MAX * 4) || count < 1 || count > 3) { Log("session: ERROR loot %d (%d players) refused", v, count); return; }   // v40 (review: a client's own up to the cap)
        if (host) {   // phase 2: a client's own; the others' totals go out again
            CUR.loot = v; CUR.lootSet = 1;
            Log("session: %s's loot this mission: %d", CUR.name, v);
            LootFanOut();
        } else {   // the host's word: everyone else's loot added up, and how many they are
            SesLock(); S.partnerLoot = v; S.lootCount = count; S.dirty = 1; SesUnlock();
            Log("session: the other players' loot this mission: %d (%d players)", v, count);
        }
        return;
    }
    if (type == M_END && len >= 4) {   // client: the host's mission ended
        int how; memcpy(&how, p, 4);
        g_hostEnd = how;
        SesLock(); S.lastEnd = how; S.dirty = 1; SesUnlock();
        Log("session: the host's mission ended (%s)", how == 2 ? "complete" : "failed");
        LinkWrite(how == 2 ? "end success" : "end fail");
        return;
    }
}

static void PumpRx(void)   // the current peer (g_cur)
{
    static char buf[65536];   // session thread only
    int k = recv(CUR.s, buf, sizeof buf, 0);
    // v21: the Steam link dropped the partner after 30 s of silence: say so, like the direct connection does
    if (k <= 0) {
        if (CUR.fm) { FmConnLost(); return; }   // a download connection (tfc_fmget.c)
        PartnerGone(g_tunDownWhy == 1 ? "%s has timed out." : "%s has lost connection."); return;
    }
    CUR.lastRx = GetTickCount64();
    if (CUR.rxLen + (size_t)k > CUR.rxCap) {
        size_t cap = CUR.rxCap ? CUR.rxCap : 65536;
        while (cap < CUR.rxLen + (size_t)k) cap *= 2;
        char *nb = (char *)realloc(CUR.rx, cap);
        if (!nb) { PartnerGone("Out of memory."); return; }
        CUR.rx = nb; CUR.rxCap = cap;
    }
    memcpy(CUR.rx + CUR.rxLen, buf, (size_t)k); CUR.rxLen += (size_t)k;
    while (CUR.rxLen >= 5) {
        unsigned total; memcpy(&total, CUR.rx, 4);
        int peer = CUR.hello;
        if (total == 0 || total > TFC_MAX_MSG || (!peer && total > (CUR.fm ? TFC_FM_CHUNK + 16 : TFC_PRE_HELLO_MAX))) {
            Log("session: message of %u bytes refused (handshake %s)", total, peer ? "passed" : "not passed");
            PartnerGone(peer ? "The other player sent something unexpected." : "That connection wasn't a co-op game.");
            return;
        }
        if (CUR.rxLen < 4 + (size_t)total) {
            if (total > 200000) {   // a save on its way: progress for the page
                SesLock(); S.xferDir = 2; S.xferTotal = total - 1; S.xferDone = (unsigned)(CUR.rxLen - 5); S.dirty = 1; SesUnlock();
            }
            break;
        }
        int type = (unsigned char)CUR.rx[4];
        if (total > 200000) { SesLock(); S.xferDir = 0; S.dirty = 1; SesUnlock(); }
        int me = g_cur;
        HandleMsg(type, CUR.rx + 5, total - 1);
        g_cur = me;   // (a handler may have sent to the others)
        if (CUR.s == INVALID_SOCKET) return;
        memmove(CUR.rx, CUR.rx + 4 + total, CUR.rxLen - 4 - total);
        CUR.rxLen -= 4 + (size_t)total;
    }
    if (!CUR.rxLen && CUR.rxCap > (1u << 20)) { free(CUR.rx); CUR.rx = NULL; CUR.rxCap = 0; }   // v40: a save came: give the memory back
}

// phase 2: a save to every peer (g_cur each); each one that took it is waited for (READY). 1 if any took it.
static int SendSaveToAll(const char *msg, unsigned size, int slotForGear, int reloadFirst)
{
    int any = 0, sv = g_cur;
    for (g_cur = 0; g_cur < TFC_MAX_PEERS; g_cur++) {
        CUR.inStart = 0; CUR.readyOk = 0;   // review 2: this start's
        if (CUR.s == INVALID_SOCKET || !CUR.hello || (g_cur == g_ljPeer && S.joinAsk)) continue;   // a joiner not let in yet gets nothing (review: g_lj ends, g_ljPeer stayed)
        if (reloadFirst) { int kind = 1; SendMsg(M_RELOAD, &kind, sizeof kind); }   // first: the client then loads what follows at once
        if (slotForGear >= 0) GearLoadFor(slotForGear);   // its gear as it was when this save was made (or none)
        if (SendBig(M_START_SAVE, msg, size)) { CUR.waitReadyAt = GetTickCount64(); CUR.inStart = 1; any = 1; }
        else CUR.sendFailed = 1;   // the loop drops it (PartnerGone) on its next pass
    }
    g_cur = sv;
    return any;
}
static void DoStart(const char *spec)
{
    OutPreReset();   // v20: the partner is asked along again
    int slot;
    if (!PeersOpen() || !S.peer) {
        // v37: the partner went while a load for both was being asked for: we load alone
        if (sscanf_s(spec, "reload:%d", &slot) == 1) {
            if (g_lj) { GameReq(GR_RELOAD_CANCEL, 0); Log("latejoin: the joiner went before the save went out - our mission goes on"); return; }   // v42
            ReloadGo("nobody to send it to - loading alone"); return;
        }
        SesLock(); SesSet(NULL, "Nobody has joined yet."); SesUnlock(); return;
    }
    FOR_PEERS(CfgSend());   // v27: the host's settings, as they are now, ahead of the start message
    if (sscanf_s(spec, "reload:%d", &slot) == 1) {   // v37: the host's Load Game / quick load during a co-op mission
        char path[MAX_PATH]; char *data = NULL; DWORD size = 0;
        SaveSlotPath(slot, path, sizeof path);
        if (!ReadWholeFile(path, &data, &size)) { ReloadCancel("the save couldn't be read"); return; }
        char *msg = (char *)malloc(size + 4);
        if (!msg) { free(data); ReloadCancel("out of memory"); return; }
        memcpy(msg, &slot, 4); memcpy(msg + 4, data, size); free(data);
        g_sentKind = 4; g_expectSaveLoad = 1;
        int ok = SendSaveToAll(msg, size + 4, slot, 1);
        free(msg);
        Log("reload: sent save slot %d (%lu bytes): %s", slot, size, ok ? "ok" : "FAILED");
        if (!ok) { g_sentKind = 0; ReloadGo("nobody took the save - loading alone"); }
        return;
    }
    if (sscanf_s(spec, "save:%d", &slot) == 1) {
        char path[MAX_PATH]; char *data = NULL; DWORD size = 0;
        SaveSlotPath(slot, path, sizeof path);
        if (!ReadWholeFile(path, &data, &size)) { SesLock(); SesSet("ready", "Couldn't read that save (%s).", path); SesUnlock(); return; }
        char *msg = (char *)malloc(size + 4);
        if (!msg) { free(data); return; }
        memcpy(msg, &slot, 4); memcpy(msg + 4, data, size); free(data);
        g_sentKind = 1; g_goSlot = slot; g_expectSaveLoad = 1;
        FOR_PEERS(SendInfo());
        SesLock(); SesSet("sending", "Sending the save to %s...", S.peerName); SesUnlock();
        WriteState();
        int ok = SendSaveToAll(msg, size + 4, slot, 0);
        free(msg);
        Log("session: sent save slot %d (%lu bytes): %s", slot, size, ok ? "ok" : "FAILED");
        SesLock(); if (ok) SesSet("waiting", "Waiting for %s...", S.peerName); SesUnlock();
        ReadyResetAll("the mission started");   // v43: the next lobby asks again
    } else if (strcmp(spec, "restart") == 0) {   // batch D: Restart on a failed mission's debrief; relayed when it begins
        g_expectSaveLoad = 0;
        { int kind = 2; SendAllMsg(M_RELOAD, &kind, sizeof kind); }   // v38: the clients restart too (own briefing and shop)
        const char *note = "The host is restarting the mission. Stay on this page; it loads by itself.";
        SendAllMsg(M_NOTE, note, (unsigned)strlen(note));
        SesLock(); SesSet("ready", "Restarting the mission. %s %s when it begins.", S.peerName, S.peer > 1 ? "join" : "joins"); SesUnlock();
        Log("session: the host restarts the mission");
    } else if (strncmp(spec, "fresh", 5) == 0) {   // the host starts a new mission itself; its start is relayed
        g_expectSaveLoad = 0;
        FOR_PEERS(SendInfo());
        int v[4];
        if (sscanf_s(spec, "fresh:%d:%d:%d", &v[0], &v[1], &v[2]) == 3) {   // v12: the clients shop first
            // batch D: one black market seed for every new campaign (only used where the campaign has none yet)
            unsigned seed = (unsigned)((GetTickCount64() * 2654435761ull) ^ ((ULONGLONG)GetCurrentProcessId() << 7)) & 0x7FFFFFF0u;
            if (!seed) seed = 12345;
            v[3] = (int)seed;
            BmSeedWrite(seed);
            SendAllMsg(M_FRESH, v, sizeof v);
            Log("session: new mission %d sent, black market seed %u", v[0], seed);
            ReadyResetAll("the mission started");   // v43
        } else {
            const char *note = "The host is starting a new mission. Stay on this page; it loads by itself.";
            SendAllMsg(M_NOTE, note, (unsigned)strlen(note));
        }
        SesLock(); SesSet("ready", "Starting the mission. %s %s when it begins.", S.peerName, S.peer > 1 ? "join" : "joins"); SesUnlock();
    } else if (strcmp(spec, "relay") == 0) {   // the host's fresh mission was saved to the relay slot: send it
        char path[MAX_PATH]; char *data = NULL; DWORD size = 0;
        SaveSlotPath(TFC_RELAY_SLOT, path, sizeof path);
        if (!ReadWholeFile(path, &data, &size)) {
            Log("session: relay save missing (%s)", path);
            // v19: tell everyone instead of leaving them on "the host is starting a new mission"
            const char *note = "The host's new mission couldn't be sent. Ask the host to end the mission and start it again.";
            SendAllMsg(M_NOTE, note, (unsigned)strlen(note));
            SesLock(); SesSet("ready", "Your new mission couldn't be sent to %s (the relay save is missing). End the mission and start it again.", S.peerName); SesUnlock();
            return;
        }
        char *msg = (char *)malloc(size + 4);
        if (!msg) { free(data); return; }
        int rs = TFC_RELAY_SLOT;
        memcpy(msg, &rs, 4); memcpy(msg + 4, data, size); free(data);
        g_sentKind = 3;
        FOR_PEERS(SendInfo());
        int ok = SendSaveToAll(msg, size + 4, -1, 0);
        free(msg);
        Log("session: relayed the new mission (%lu bytes): %s", size, ok ? "ok" : "FAILED");
        SesLock(); if (ok) SesSet("waiting", "Waiting for %s to load the mission...", S.peerName); SesUnlock();
    } else {
        Log("session: bad start spec \"%s\"", spec);
    }
}

static char g_playersFile[400];   // phase 2: what tfcoop_players_p<seat>.txt last said
// phase 2 host: why a new connection can't be taken (NULL: it can; "" = the game is full)
// review: tunnel links already up whose socket the session hasn't taken yet count too (two joins at once both passed
// the limit), and the text buffer is per thread (the tunnel thread asks as well)
static const char *AcceptRefusal(void)
{
    __declspec(thread) static char why[200];
    int open = PeersOpen() + TunPending(), maxp, ask; char me[64];
    SesLock(); maxp = S.maxPlayers; ask = S.joinAsk; strcpy_s(me, sizeof me, S.myName[0] ? S.myName : "The host"); SesUnlock();
    if (open >= maxp - 1 || open >= TFC_MAX_PEERS) return "";
    if (g_ljPeer >= 0 && (ask || g_lj)) { _snprintf_s(why, sizeof why, _TRUNCATE, "Another player is joining %s's mission. Try again in a minute.", me); return why; }
    return NULL;
}
static void SesRequestRelay(void)   // game thread: the relay save is written
{
    SesLock(); strcpy_s(S.startSpec, sizeof S.startSpec, "relay"); S.reqStart = 1; SesUnlock(); SesWake();
}

static DWORD WINAPI SessionThread(LPVOID unused)
{
    (void)unused;
    WSADATA wd;
    if (WSAStartup(MAKEWORD(2, 2), &wd) != 0) { Log("session: WSAStartup failed"); return 0; }
    CoInitializeEx(NULL, COINIT_MULTITHREADED);
    WakeOpen();   // v21
    SesPaths();
    CleanOldStateFiles();
    FmPartsClean();
    ModCachePrune();   // the host's mods: old versions in Saved Games\tfcoop_mods (tfc_modget.c)
    for (int i = 0; i < TFC_MAX_PEERS; i++) { g_peers[i].rx = NULL; PeerClear(&g_peers[i]); }   // phase 2: every slot free
    g_cur = 0;
    SesLock();
    S.pingMs = -1; memset(S.pingLow, 0, sizeof S.pingLow);
    SteamName(S.myName, sizeof S.myName);
    SettingsLoad();
    RecentLoad();
    SesUnlock();
    BuildHello(g_myHello, sizeof g_myHello, "");
    Log("session: ready (saved games %s, game %s); my hello: %s", g_savedGames, g_gameDir, g_myHello);
    DeleteFileA("tfengine\\tfcoop\\invite.lua");   // v18: an old run's invite
    {   // v19: link/partner files a crashed or closed game left (two copies on one PC: only ones idle for 2 minutes)
        static const char *const pats[] = { "tfcoop_link_p*.txt", "tfcoop_partner_p*.txt", "tfcoop_link_p*.txt.*.tmp", "tfcoop_partner_p*.txt.*.tmp",
                                            "tfcoop_players_p*.txt", "tfcoop_kit_p*.txt", "tfcoop_bmseed.txt" };   // batch D; phase 2
        FILETIME nowFt; GetSystemTimeAsFileTime(&nowFt);
        ULONGLONG nowT = ((ULONGLONG)nowFt.dwHighDateTime << 32) | nowFt.dwLowDateTime;
        for (int i = 0; i < (int)(sizeof pats / sizeof pats[0]); i++) {
            char pat[MAX_PATH]; WIN32_FIND_DATAA fd;
            _snprintf_s(pat, sizeof pat, _TRUNCATE, "%s\\%s", g_savedGames, pats[i]);
            HANDLE fh = FindFirstFileA(pat, &fd);
            if (fh == INVALID_HANDLE_VALUE) continue;
            do {
                ULONGLONG t = ((ULONGLONG)fd.ftLastWriteTime.dwHighDateTime << 32) | fd.ftLastWriteTime.dwLowDateTime;
                if (nowT > t && nowT - t > 120ull * 10000000) {
                    char old[MAX_PATH]; _snprintf_s(old, sizeof old, _TRUNCATE, "%s\\%s", g_savedGames, fd.cFileName);
                    if (DeleteFileA(old)) Log("session: removed a stale %s", fd.cFileName);
                }
            } while (FindNextFileA(fh, &fd));
            FindClose(fh);
        }
    }
    {   // v27: a settings set whose list is older than the scripts' window is over (a crash or a quit left it)
        char lp[MAX_PATH]; WIN32_FILE_ATTRIBUTE_DATA a;
        _snprintf_s(lp, sizeof lp, _TRUNCATE, "%s\\tfcoop_cfg.txt", g_savedGames);
        FILETIME nowFt; GetSystemTimeAsFileTime(&nowFt);
        ULONGLONG nowT = ((ULONGLONG)nowFt.dwHighDateTime << 32) | nowFt.dwLowDateTime;
        int stale = 1;
        if (GetFileAttributesExA(lp, GetFileExInfoStandard, &a)) {
            ULONGLONG t = ((ULONGLONG)a.ftLastWriteTime.dwHighDateTime << 32) | a.ftLastWriteTime.dwLowDateTime;
            stale = !(nowT > t && nowT - t <= (ULONGLONG)CFG_WINDOW_S * 10000000);
        }
        if (stale) CfgClear();   // (a live one belongs to another copy on this PC)
    }
    TunStartThread();   // v18: catches "+connect_lobby" on the command line (launched for a Steam invite)
    UpnpStartupCleanup();
    PgRejoinRead();   // v58: back after a restart for a host's plugins: the menu joins that game
    ULONGLONG lastWrite = 0;
    for (;;) {
        // requests from the console commands
        int host, join, leave, start, endHow, info, settings; char addr[160], spec[64];   // v41: as S.joinAddr
        SesLock();
        host = S.reqHost; join = S.reqJoin; leave = S.reqLeave; start = S.reqStart; endHow = S.reqEnd; info = S.reqInfo; settings = S.reqSettings;
        S.reqEnd = 0; S.reqInfo = 0; S.reqSettings = 0;
        strcpy_s(addr, sizeof addr, S.joinAddr); strcpy_s(spec, sizeof spec, S.startSpec);
        S.reqHost = S.reqJoin = S.reqLeave = S.reqStart = 0;
        SesUnlock();
        int peersUp = PeersOpen();
        if (peersUp) PgPump();   // v58: other plugins' messages (tfc_plugget.c)
        if (g_cfgActive && SesRole() == R_CLIENT && peersUp && GetTickCount64() - g_cfgBeat > 60000) CfgWriteList();   // v27 heartbeat
        if (endHow && peersUp) {
            SendAllMsg(M_END, &endHow, sizeof endHow);
            Log("session: told the clients the mission ended (%s)", endHow == 2 ? "complete" : "failed");
        }
        if (info && peersUp && SesRole() == R_HOST) FOR_PEERS(SendInfo());
        {
            int lootReq, loot; SesLock(); lootReq = S.reqLoot; loot = S.lootToSend; S.reqLoot = 0; SesUnlock();
            if (lootReq && peersUp) {
                if (SesRole() == R_HOST) LootFanOut();   // phase 2: each client gets everyone else's
                else SendAllMsg(M_LOOT, &loot, sizeof loot);
                Log("session: our loot this mission: %d (sent)", loot);
            }
            int liveReq, live[3], shopReq, gearReq; char shopMsg[4096] = ""; char *gear = NULL;
            SesLock();
            liveReq = S.reqLive; memcpy(live, S.liveOut, sizeof live); S.reqLive = 0;
            shopReq = S.reqShop; strcpy_s(shopMsg, sizeof shopMsg, S.shopOut); S.shopOut[0] = 0; S.reqShop = 0;
            gearReq = S.reqGear; gear = S.gearOut; S.gearOut = NULL; S.reqGear = 0;
            SesUnlock();
            if (liveReq && peersUp) SendAllMsg(M_LOOTLIVE, live, sizeof live);
            if (shopReq && peersUp) {   // batch D: every queued line (a cleared cart sends several at once)
                char *ctx = NULL;
                for (char *ln = strtok_s(shopMsg, "\n", &ctx); ln; ln = strtok_s(NULL, "\n", &ctx)) {
                    SendAllMsg(M_SHOP, ln, (unsigned)strlen(ln)); Log("session: our shop: %s (sent)", ln);
                }
            }
            if (gearReq && gear && peersUp) SendAllMsg(M_GEAR, gear, (unsigned)strlen(gear));
            free(gear);
            int statsReq; char stats[800];
            SesLock(); statsReq = S.reqStats; strcpy_s(stats, sizeof stats, S.myStats); S.reqStats = 0; SesUnlock();
            if (statsReq && peersUp) { SendAllMsg(M_STATS, stats, (unsigned)strlen(stats)); Log("session: our mission stats: %s (sent)", stats); }
            int nStim, nCred; int stimMsg[16][3]; char credMsg[32][64]; int credNum[32];
            SesLock();
            nStim = S.nStimOut; nCred = S.nCreditOut;
            for (int i = 0; i < nStim; i++) { stimMsg[i][0] = S.stimOut[i].obj; stimMsg[i][1] = S.stimOut[i].stim; memcpy(&stimMsg[i][2], &S.stimOut[i].inten, 4); }
            for (int i = 0; i < nCred; i++) { _snprintf_s(credMsg[i], sizeof credMsg[i], _TRUNCATE, "%s %d", S.creditOut[i].name, S.creditOut[i].amount); credNum[i] = S.creditOut[i].num; }
            S.nStimOut = 0; S.nCreditOut = 0;
            int host = S.role == R_HOST;
            SesUnlock();
            for (int i = 0; i < nStim && peersUp; i++) SendAllMsg(M_STIM, stimMsg[i], 12);
            {   // v45: Garrett's lines played here
                int vo[8], nVo; SesLock(); nVo = S.nVoOut; memcpy(vo, S.voOut, sizeof vo); S.nVoOut = 0; SesUnlock();
                for (int i = 0; i < nVo && peersUp; i++) SendAllMsg(M_VO, &vo[i], 4);
            }
            for (int i = 0; i < nCred && peersUp; i++) {   // phase 2: the host's credit goes to the player it is for (0: everyone)
                int to = (host && credNum[i] > 0) ? PeerByNum(credNum[i]) : -1;
                if (host && credNum[i] > 0 && to < 0) { Log("session: credit %s for player %d - nobody with that number", credMsg[i], credNum[i]); continue; }
                if (to >= 0) { int sv = g_cur; g_cur = to; SendMsg(M_CREDIT, credMsg[i], (unsigned)strlen(credMsg[i])); g_cur = sv; }
                else SendAllMsg(M_CREDIT, credMsg[i], (unsigned)strlen(credMsg[i]));
            }
        }
        if (settings && peersUp && SesRole() == R_HOST) FOR_PEERS(SendSettings());
        if (leave) {
            for (g_cur = 0; g_cur < TFC_MAX_PEERS; g_cur++) {
                if (CUR.s == INVALID_SOCKET) continue;
                SendMsg(M_BYE, NULL, 0);
                // v19: a clean close, so the others read "X left." and not a reset connection
                shutdown(CUR.s, SD_SEND);
                u_long nb = 1; ioctlsocket(CUR.s, FIONBIO, &nb);
                char junk[4096]; ULONGLONG t0 = GetTickCount64();
                for (;;) {
                    int k = recv(CUR.s, junk, sizeof junk, 0);
                    if (k == 0 || (k < 0 && WSAGetLastError() != WSAEWOULDBLOCK) || GetTickCount64() - t0 > 250) break;
                    if (k < 0) Sleep(10);
                }
            }
            g_cur = 0;
            int oldRole = SesRole(), oldSeat; SesLock(); oldSeat = SeatOf(oldRole, S.seat); SesUnlock();
            if (ReloadSeen()) { Log("reload: the session ended - none for everyone now"); GameReq(GR_RELOAD_CLEAR, 0); g_sentKind = 0; }   // v37; v40: game thread
            if (oldRole != R_NONE) LinkClear(oldSeat);   // phase 2: link, partner and players files
            if (oldRole != R_NONE) BmSeedWrite(0);   // batch D: single player rolls its own again
            if (oldRole == R_CLIENT) CfgClear();     // v27: our own settings files again
            CloseAll();
            TunStop();
            WsGetStop();   // a Workshop download: no longer waited for here (Steam carries on)
            // v18: take the router forward away again (v19: also after a half-done open - TCP forwarded, UDP refused)
            if (g_upnpState != 0) UpnpRun(0);
            g_kitAbort = 1;   // v19: a shop run or a load for this session must not carry over into a solo game
            SesLock(); GearDropAll("left the session"); S.role = R_NONE; S.peer = 0; S.seat = 0; S.info[0] = 0; S.hostSettings[0] = 0; S.peerName[0] = 0; S.peerAddr[0] = 0; S.partnerFile[0] = 0; S.roster[0] = 0; S.ready[0] = 0; g_playersFile[0] = 0; SesSet("idle", ""); SesUnlock();
            InterlockedIncrement(&g_leaveCount);
        }
        char joinKey[8] = "";
        if (join) {   // v40: "<code | steam:<lobby> | address> [code]": the key from the code, or from the second word
            char *sp = strchr(addr, ' ');
            if (sp) { *sp = 0; KeyFromText(sp + 1, joinKey); }
            uint64_t dummy;
            if (!joinKey[0] && strncmp(addr, "steam:", 6) != 0) CodeToLobby(addr, &dummy, joinKey);
        }
        if (host || join) {   // Steam is only up once the game has started: ask for the name now, not at start-up
            SesLock(); SteamName(S.myName, sizeof S.myName); SesUnlock();
            BuildHello(g_myHello, sizeof g_myHello, joinKey);
        }
        if (host) {
            CloseAll();   // phase 2: (the listening socket goes too; StartListening below opens it again)
            for (int k = 2; k <= 4; k++) g_seatName[k][0] = 0;
            {   // v40: a new key every time we host (the code changes with it)
                unsigned char rnd[TFC_KEY_LEN]; char key[8];
                if (BCryptGenRandom(NULL, rnd, sizeof rnd, BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0) {
                    Log("session: ERROR no random numbers from Windows - the key comes from the clock");
                    ULONGLONG c = GetTickCount64() * 2654435761ull ^ GetCurrentProcessId();
                    for (int i = 0; i < TFC_KEY_LEN; i++) { rnd[i] = (unsigned char)c; c >>= 7; }
                }
                for (int i = 0; i < TFC_KEY_LEN; i++) key[i] = B32[rnd[i] & 31];
                key[TFC_KEY_LEN] = 0;
                SesLock(); strcpy_s(S.hostKey, sizeof S.hostKey, key); S.joinKey[0] = 0; SesUnlock();
                Log("session: hosting, join key %s", key);   // (coop_run.ps1 reads it for address joins)
            }
            int ok = StartListening();
            char addrs[256]; LocalAddrs(addrs, sizeof addrs);
            TunHost();   // v18: a Steam lobby as well (invites, Join Game, the code)
            { char up[4]; SesLock(); strcpy_s(up, sizeof up, S.upnp); SesUnlock(); if (strcmp(up, "on") == 0 && ok) UpnpRun(1); }
            SesLock();
            S.role = R_HOST; S.peer = 0; S.peerName[0] = 0; S.seat = 1;
            GearDropAll("a new session");   // v41: a partner's gear doesn't carry into the next hosting
            strcpy_s(S.addrs, sizeof S.addrs, addrs);
            if (ok) SesSet("listening", "Waiting for a player to join.");
            // v19: the Steam lobby (code, invites) works without the port, so this isn't the end of hosting
            else SesSet("listening", "Port %d is already in use on this PC (another copy of the game hosting?), so joining by address won't work. The code and Steam invites still do.", TFC_PORT);
            SesUnlock();
        }
        if (join) {
            CloseAll();
            uint64_t lobby = 0;
            char unused[8];
            int viaTun = strncmp(addr, "steam:", 6) == 0 ? (lobby = _strtoui64(addr + 6, NULL, 10)) != 0 : CodeToLobby(addr, &lobby, unused);
            SesLock(); S.role = R_CLIENT; S.peer = 0; S.seat = 0; S.myNum = 0; S.myNumSent = 0; S.peerName[0] = 0; S.info[0] = 0; S.ready[0] = 0; S.hostKey[0] = 0; strcpy_s(S.joinKey, sizeof S.joinKey, joinKey);
            SesSet("connecting", viaTun ? "Finding the game..." : "Connecting to %s...", addr); SesUnlock();
            WriteState();
            if (viaTun) {   // v18: a join code or a Steam invite: through the tunnel
                TunJoin(lobby, joinKey);
                SOCKET s = INVALID_SOCKET; char why[300] = "", step[120] = "", shown[120] = "";
                ULONGLONG t0 = GetTickCount64();
                int r = 0;
                while (r == 0) {
                    r = TunJoinPoll(&s, why, sizeof why, step, sizeof step);
                    if (r) break;
                    if (step[0] && strcmp(step, shown)) { strcpy_s(shown, sizeof shown, step); SesLock(); SesSet("connecting", "%s", step); SesUnlock(); WriteState(); }
                    int leaving; SesLock(); leaving = S.reqLeave; SesUnlock();
                    if (leaving) { r = -2; break; }   // the loop's next pass leaves
                    if (GetTickCount64() - t0 > 45000) { strcpy_s(why, sizeof why, "Timed out joining the game."); r = -1; break; }
                    Sleep(50);
                }
                if (r == 1) {
                    TunView tv; TunGetView(&tv);
                    ConnTake(s);
                    if (g_fmWant) { CUR.fm = 2; CUR.fmKind = g_fmWant == 2 ? 1 : g_fmWant == 3 ? 2 : 0; }   // a download (tfc_fmget.c, tfc_modget.c, v58 tfc_plugget.c)
                    SendMsg(M_HELLO, g_myHello, (unsigned)strlen(g_myHello));
                    strcpy_s(CUR.via, sizeof CUR.via, tv.kind == TK_TEST ? "test" : "steam");
                    strcpy_s(CUR.addr, sizeof CUR.addr, tv.kind == TK_TEST ? "test link" : "Steam");
                    SesLock();
                    strcpy_s(S.via, sizeof S.via, CUR.via);
                    strcpy_s(S.peerAddr, sizeof S.peerAddr, CUR.addr);
                    SesSet("handshake", "Linked, checking versions...");
                    SesUnlock();
                } else if (r == -1) { TunStop(); SesLock(); SesSet("failed", "%s", why); SesUnlock(); }
            } else {
            char why[300] = "", ip[64] = "";
            SOCKET s = ConnectTo(addr, why, sizeof why, ip, sizeof ip);
            if (s == INVALID_SOCKET) { SesLock(); SesSet("failed", "%s", why); SesUnlock(); }
            else {
                ConnTake(s);
                if (g_fmWant) { CUR.fm = 2; CUR.fmKind = g_fmWant == 2 ? 1 : g_fmWant == 3 ? 2 : 0; }   // a download (tfc_fmget.c, tfc_modget.c, v58 tfc_plugget.c)
                SendMsg(M_HELLO, g_myHello, (unsigned)strlen(g_myHello));
                strcpy_s(CUR.addr, sizeof CUR.addr, ip); strcpy_s(CUR.via, sizeof CUR.via, "direct");
                SesLock(); SesSet("handshake", "Connected, checking versions..."); strcpy_s(S.peerAddr, sizeof S.peerAddr, ip); strcpy_s(S.via, sizeof S.via, "direct"); SesUnlock();
            }
            }
        }
        if (start) DoStart(spec);
        {   // v43 lobby: tfcoop_ready (client: tell the host; host: "reset" after another save was chosen)
            int rq, want; SesLock(); rq = S.readyReq; want = S.readyWant; S.readyReq = 0; SesUnlock();
            if (rq && peersUp) {
                if (SesRole() == R_HOST) { if (want == 2) ReadyResetAll("the host chose another save"); }
                else if (want == 0 || want == 1) { SendAllMsg(M_READYME, &want, sizeof want); Log("lobby: we are %s", want ? "ready" : "not ready"); }
            }
        }

        // sockets
        fd_set r; FD_ZERO(&r);
        // v40: after a wrong key no new connection is taken for a second (they wait in the backlog): one guess a second
        if (g_listen != INVALID_SOCKET && GetTickCount64() - g_keyFailAt >= 1000) FD_SET(g_listen, &r);
        for (int i = 0; i < TFC_MAX_PEERS; i++) if (g_peers[i].s != INVALID_SOCKET) FD_SET(g_peers[i].s, &r);
        if (g_lanHost != INVALID_SOCKET) FD_SET(g_lanHost, &r);
        if (g_lanScan != INVALID_SOCKET) FD_SET(g_lanScan, &r);
        if (g_wake != INVALID_SOCKET) FD_SET(g_wake, &r);   // v21
        struct timeval tv = { 0, FmServeWants() ? 2000 : 100000 };   // a fan mission going out: no 100 ms waits
        if (r.fd_count) {
            if (select(0, &r, NULL, NULL, &tv) > 0) {
                if (g_wake != INVALID_SOCKET && FD_ISSET(g_wake, &r)) WakeDrain();
                if (g_listen != INVALID_SOCKET && FD_ISSET(g_listen, &r)) {
                    struct sockaddr_in from; int fl = sizeof from;
                    SOCKET c = accept(g_listen, (struct sockaddr *)&from, &fl);
                    if (c != INVALID_SOCKET) {
                        const char *no = AcceptRefusal();
                        if (no) { Log("session: a joiner refused (%s)", no[0] ? no : "full"); RejectBusy(c, no[0] ? no : NULL); }
                        else if (ConnTake(c) < 0) { Log("session: a joiner refused (no free slot)"); RejectBusy(c, NULL); }
                        else {   // v40: our hello waits for theirs (and its key): HandleMsg M_HELLO
                            inet_ntop(AF_INET, &from.sin_addr, CUR.addr, sizeof CUR.addr); strcpy_s(CUR.via, sizeof CUR.via, "direct");
                            SesLock(); SesSet(S.peer ? NULL : "handshake", "A player is connecting..."); SesUnlock();
                        }
                    }
                }
                for (g_cur = 0; g_cur < TFC_MAX_PEERS; g_cur++) if (CUR.s != INVALID_SOCKET && FD_ISSET(CUR.s, &r)) PumpRx();
                g_cur = 0;
                if (g_lanHost != INVALID_SOCKET && FD_ISSET(g_lanHost, &r)) LanAnswer();
                if (g_lanScan != INVALID_SOCKET && FD_ISSET(g_lanScan, &r)) LanScanRecv();
            }
        } else Sleep(100);
        // fan mission downloads (tfc_fmget.c): every pass, not only when a socket had something to read (a Workshop
        // download has no connection at all; run fs2 waited for it for good)
        for (g_cur = 0; g_cur < TFC_MAX_PEERS; g_cur++) if (CUR.s != INVALID_SOCKET && CUR.fm == 1) FmServePump();
        g_cur = 0;
        WsPump();

        {   // v18: a partner who came through Steam (or the test link)
            SOCKET ts = TunTakeAccepted();
            if (ts != INVALID_SOCKET) {
                if (SesRole() != R_HOST || AcceptRefusal()) { Log("session: a joiner through the tunnel refused"); closesocket(ts); }
                else if (ConnTake(ts) < 0) { Log("session: a joiner through the tunnel refused (no free slot)"); closesocket(ts); }
                else {   // v40: our hello answers theirs (HandleMsg M_HELLO)
                    TunView tv; TunGetView(&tv);
                    strcpy_s(CUR.via, sizeof CUR.via, tv.kind == TK_TEST ? "test" : "steam");
                    strcpy_s(CUR.addr, sizeof CUR.addr, tv.kind == TK_TEST ? "test link" : "Steam");
                    SesLock(); SesSet(S.peer ? NULL : "handshake", "A player is connecting through %s...", tv.kind == TK_TEST ? "the test link" : "Steam"); SesUnlock();
                }
            }
        }
        RejectPump();
        {   // v20: the game thread gave up waiting for the partner's load
            int dr; SesLock(); dr = S.reqDrop; S.reqDrop = 0; SesUnlock();
            if (dr && PeersOpen()) {   // phase 2: the ones not in the mission (all, if every one says it is)
                int any = 0;
                for (int i = 0; i < TFC_MAX_PEERS; i++) { const Peer *p = &g_peers[i]; if (p->s != INVALID_SOCKET && p->hello && p->state != 1 && p->state != 2 && p->state != 4) any = 1; }   // review 2: hello
                for (g_cur = 0; g_cur < TFC_MAX_PEERS; g_cur++)
                    if (CUR.s != INVALID_SOCKET && CUR.hello && (!any || (CUR.state != 1 && CUR.state != 2 && CUR.state != 4)))
                        PartnerGone("The mission didn't start for everyone, so %s was disconnected.");
                g_cur = 0;
            }
        }
        {   // v42: late join - the host's answer, a minute to give it, the game thread giving up, our mission ending
            int ans, ask, fail, ing; char why[120], name[64], me[64], t1[240], t2[240];
            SesLock(); ans = S.reqJoinAnswer; S.reqJoinAnswer = 0; ask = S.joinAsk; fail = S.reqLjFail; S.reqLjFail = 0;
            strcpy_s(why, sizeof why, S.ljFailWhy); strcpy_s(me, sizeof me, S.myName); ing = S.ingame; SesUnlock();
            int ljUp = g_ljPeer >= 0 && g_peers[g_ljPeer].s != INVALID_SOCKET;
            if (ljUp) { g_cur = g_ljPeer; strcpy_s(name, sizeof name, CUR.name); } else name[0] = 0;
            if (ljUp && ask) {
                if (!ing) {   // our mission ended meanwhile (checked first: an answer in the same pass comes too late): they come along as between missions
                    SesLock(); S.joinAsk = 0; S.dirty = 1; SesSet("ready", "%s has joined the game.", name); SesUnlock();
                    GameReq(GR_LJ_OPEN, 0); SendMsg(M_NETGO, NULL, 0); g_ljPeer = -1;
                    _snprintf_s(t1, sizeof t1, _TRUNCATE, "%s's mission ended. You join their next one.", me);
                    SendMsg(M_NOTE, t1, (unsigned)strlen(t1));
                    Log("latejoin: our mission ended while %s waited - joined as between missions", name);
                } else if (ans == 1) LateJoinAccept();
                else if (ans == 2) {
                    _snprintf_s(t1, sizeof t1, _TRUNCATE, "%s said not now. Try again later.", me);
                    _snprintf_s(t2, sizeof t2, _TRUNCATE, "You didn't let %s in.", name);
                    LateJoinStop(t1, t2, "joinno");
                } else if (GetTickCount64() - g_joinAskAt > 60000) {
                    _snprintf_s(t1, sizeof t1, _TRUNCATE, "%s didn't answer. Try again later.", me);
                    _snprintf_s(t2, sizeof t2, _TRUNCATE, "%s wasn't let in (no answer for a minute).", name);
                    LateJoinStop(t1, t2, "joinno");
                }
            }
            if (fail && ljUp && !ReloadSeen()) {
                _snprintf_s(t1, sizeof t1, _TRUNCATE, "Couldn't join %s's mission: %s.", me, why);
                _snprintf_s(t2, sizeof t2, _TRUNCATE, "%s couldn't join: %s.", name, why);
                LateJoinStop(t1, t2, "joinfail");
            }
        }
        {   // v19: the client's "couldn't load" from the menu (tfcoop_note loadfail)
            int lf; SesLock(); lf = S.reqLoadFail; S.reqLoadFail = 0; SesUnlock();
            if (lf && PeersOpen()) { const char *t = "the game refused to load it"; SendAllMsg(M_LOADFAIL, t, (unsigned)strlen(t)); }
        }
        g_cur = 0;
        ULONGLONG now = GetTickCount64();
        if (now - g_lastPing > 2000) { g_lastPing = now; SendAllMsg(M_PING, &now, sizeof now); }
        for (g_cur = 0; g_cur < TFC_MAX_PEERS; g_cur++) {   // phase 2: each connection's limits
            if (CUR.s == INVALID_SOCKET) continue;
            if (CUR.fm && (CUR.sendFailed || now - CUR.lastRx > 30000)) FmConnLost();   // a download connection (tfc_fmget.c)
            else if (CUR.fm) continue;   // (no handshake to wait for)
            else if (CUR.sendFailed) PartnerGone("%s has lost connection.");   // v19: a send failed or timed out
            else if (now - CUR.lastRx > 30000) PartnerGone("%s has timed out.");   // v18: 30 s like the tunnel (internet hiccups)
            else if (!CUR.hello && now - CUR.connAt > TFC_HANDSHAKE_MS) {   // v19: connected, but no co-op hello came back
                Log("session: no handshake after %d s - closing", TFC_HANDSHAKE_MS / 1000);
                if (SesRole() == R_CLIENT) {
                    CloseConn(); TunStop();
                    SesLock(); SesSet("failed", "Something answered at that address, but it isn't a co-op host (or it stopped answering). Check the address with the host."); SesUnlock();
                } else {
                    CloseConn();
                    SesLock(); SesSet(S.peer ? NULL : "listening", S.peer ? NULL : "A player started to connect but didn't finish. Waiting for a player to join."); SesUnlock();
                }
            } else if (CUR.waitReadyAt && now - CUR.waitReadyAt > TFC_READY_MS && g_sentKind == 4) {   // v37: the host's load goes ahead without them
                Log("reload: no READY from %s - they are left out", CUR.name);
                PartnerGone("%s didn't take the save in time.");
                int waiting = 0; for (int i = 0; i < TFC_MAX_PEERS; i++) if (g_peers[i].s != INVALID_SOCKET && g_peers[i].waitReadyAt) waiting = 1;
                if (!waiting && g_sentKind == 4) { g_sentKind = 0; ReloadGo("no READY after the save went out - loading anyway"); }
            } else if (CUR.waitReadyAt && now - CUR.waitReadyAt > TFC_READY_MS) {   // v19: the host isn't left waiting forever
                CUR.waitReadyAt = 0;
                Log("session: no READY from %s %d s after the save went out", CUR.name, TFC_READY_MS / 1000);
                SesLock(); SesSet("ready", "%s hasn't confirmed the save. Try starting again, or ask them to leave and join again.", CUR.name); SesUnlock();
                StartGoIfAllReady();   // review: the others who have it go on
            }
        }
        g_cur = 0;
        {   // phase 2 client: our engine player number for the host (it names us to the other players)
            int num = 0, hello = 0;
            __try {
                unsigned char *net = g_img ? *(unsigned char * volatile *)(g_img + RVA_NETMAN_PTR) : NULL;
                if (net && *(volatile int *)(g_img + RVA_NET_ACTIVE) && *(volatile int *)(net + OFF_NET_PLAYERS) >= 2) num = *(volatile int *)(net + OFF_NET_MYNUM);
            } __except (EXCEPTION_EXECUTE_HANDLER) { num = 0; }
            int role, sent; SesLock(); role = S.role; sent = S.myNumSent; if (num >= 2) S.myNum = num; SesUnlock();
            hello = g_peers[0].s != INVALID_SOCKET && g_peers[0].hello;
            if (role == R_CLIENT && hello && num >= 2 && num != sent) {
                g_cur = 0; SendMsg(M_ME, &num, sizeof num);
                SesLock(); S.myNumSent = num; SesUnlock();
                Log("session: told the host we are engine player %d", num);
            }
        }
        int scanning; SesLock(); scanning = S.scanning; LanExpire(); SesUnlock();
        if (scanning && now - g_lastScan > 1500) { g_lastScan = now; LanScanSend(); }
        if (!scanning && g_lanScan != INVALID_SOCKET) {
            closesocket(g_lanScan); g_lanScan = INVALID_SOCKET;
            SesLock(); S.nLan = 0; S.dirty = 1; SesUnlock();
        }
        // the game's own session: player count
        int players = 0, ingame = 0;
        __try {
            // in a co-op mission = this mission's synch is done and it hasn't ended (while a save loads the
            // player object appears before the load's own EndMission: a false "left" in run c13)
            ingame = g_img && *(volatile int *)(g_img + RVA_PLAYER_OBJ) != 0 && !g_missionEnded && g_nudged;
            unsigned char *net = g_img ? *(unsigned char * volatile *)(g_img + RVA_NETMAN_PTR) : NULL;
            if (net && *(volatile int *)(g_img + RVA_NET_ACTIVE)) players = *(volatile int *)(net + OFF_NET_PLAYERS);   // v41: the found offset, as everywhere else
        } __except (EXCEPTION_EXECUTE_HANDLER) { players = 0; }
        int gameMode = 0, loading = 0;
        __try {
            gameMode = g_img && *(volatile int *)(g_img + RVA_LOCAL_INGAME) != 0;
            loading = gameMode && *(volatile int *)(g_img + RVA_PLAYER_OBJ) != 0 && !g_armed && !g_nudged;   // v20: synching
        } __except (EXCEPTION_EXECUTE_HANDLER) { gameMode = 0; }
        int mine = ingame ? (gameMode ? 1 : 2) : loading ? 4 : 0, sendState = 0, page;
        SesLock();
        // v13: in our own briefing or shop (3); v20: back in the menus by End Game (5)
        // the campaign ending (movie and credits) after the last mission: 6
        if (!ingame && !loading && S.myWhere) mine = (S.myWhere < 0) ? 5 : (S.myWhere == 4) ? 6 : 3;
        page = S.myPage;
        if (S.peer && (mine != S.myState || page != S.myPageSent)) { S.myState = mine; S.myPageSent = page; sendState = 1; }
        SesUnlock();
        if (sendState && PeersOpen()) {
            // a mission end requested in the same moment goes first: the client must see "end ..." before
            // the host's "left the mission" (run c14: state arrived 1 ms before the end)
            int e2; SesLock(); e2 = S.reqEnd; S.reqEnd = 0; SesUnlock();
            if (e2) { SendAllMsg(M_END, &e2, sizeof e2); Log("session: told the clients the mission ended (%s)", e2 == 2 ? "complete" : "failed"); }
            int st[2] = { mine, page };
            SendAllMsg(M_STATE, st, sizeof st);
        }
        SesLock();
        if (players != S.players) { S.players = players; S.dirty = 1; }
        {   // v37: the menu refuses a load or restart while our mission waits for the partner; it reads g_reload too
            static int lastReload = -1;
            int syn = !ingame && g_img && *(volatile int *)(g_img + RVA_PLAYER_OBJ) != 0 && !g_missionEnded && !g_nudged && g_playerSince != 0;
            if (syn != S.synching) { S.synching = syn; S.dirty = 1; }
            if (g_reload != lastReload) { lastReload = g_reload; S.dirty = 1; }
        }
        if (ingame != S.ingame) {
            S.ingame = ingame; S.dirty = 1;
            if (ingame) { S.relayReady = 0; S.saveWaiting = 0; S.lastEnd = 0; S.nShop = 0; S.pLive[0] = S.pLive[1] = S.pLive[2] = 0; S.myWhere = 0;
                          S.myStats[0] = 0; S.pStats[0] = 0;
                          S.partnerLoot = 0; S.lootToSend = 0;   // v18: the last mission's loot is spent; a late M_LOOT mustn't count twice
                          for (int i = 0; i < TFC_MAX_PEERS; i++) { g_peers[i].loot = 0; g_peers[i].lootSet = 0; memset(g_peers[i].live, 0, sizeof g_peers[i].live); g_peers[i].stats[0] = 0; }
                          memset(g_ostats, 0, sizeof g_ostats); memset(g_left, 0, sizeof g_left);   // phase 2b
                          ShareReread();         // v37: confirmLoad as the file says now (set by hand)
                          S.hostRestart = 0; }   // v38: the restart has happened
            if (S.peer && ingame) SesSet("playing", "In a co-op mission.");
            else if (S.peer && !ingame && strcmp(S.phase, "playing") == 0)
                SesSet("ready", S.finalMission && S.lastEnd == 2
                                    ? (S.role == R_HOST ? "The campaign is complete. Start a mission or load a save to play on together."
                                                        : "The campaign is complete. The host can start another mission or load a save.")
                                    : S.role == R_HOST ? "Back from the mission." : "Waiting for the host to start the next mission.");
        }
        int dirty = S.dirty;
        char pf[sizeof S.partnerFile] = ""; int role = S.role, seat = SeatOf(S.role, S.seat);
        PartnerStateSum();
        // v18: third line = round trip in ms (to 20 ms, so the file isn't rewritten for every ping): shot twins start ahead
        if (S.peer && role != R_NONE) _snprintf_s(pf, sizeof pf, _TRUNCATE, "%s\n%d\n%d\n", S.peerName, S.partnerState, S.pingMs > 0 ? (S.pingMs + 10) / 20 * 20 : 0);
        int pfChanged = strcmp(pf, S.partnerFile) != 0;
        if (pfChanged) strcpy_s(S.partnerFile, sizeof S.partnerFile, pf);
        char rost[sizeof S.roster]; strcpy_s(rost, sizeof rost, S.roster);
        int rChanged = role != R_NONE && strcmp(rost, g_playersFile) != 0;
        if (rChanged) strcpy_s(g_playersFile, sizeof g_playersFile, rost);
        SesUnlock();
        if (pfChanged && role != R_NONE && g_savedGames[0]) {   // v13: tfcoop_partner_p<seat>.txt, "name\nstate\n" (empty: nobody)
            char path[MAX_PATH];
            _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\tfcoop_partner_p%d.txt", g_savedGames, seat);
            WriteWholeFile(path, pf, (DWORD)strlen(pf));
        }
        if (rChanged && g_savedGames[0]) {   // phase 2: tfcoop_players_p<seat>.txt, "<num> <seat> <name>" per player (the scripts' names)
            char path[MAX_PATH];
            _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\tfcoop_players_p%d.txt", g_savedGames, seat);
            WriteWholeFile(path, rost, (DWORD)strlen(rost));
        }
        // the page also sees we're alive; v19: at most every 100 ms (a save arriving made every chunk rewrite it)
        if ((dirty && now - lastWrite >= 100) || now - lastWrite > 1000) { WriteState(); lastWrite = now; }
    }
}

// --- console commands (game thread) -----------------------------------------------------------------------
static void SesStartThread(void)
{
    if (g_sesStarted) return;
    g_sesStarted = 1;
    HANDLE h = CreateThread(NULL, 0, SessionThread, NULL, 0, NULL);
    if (h) CloseHandle(h);
}

static void __cdecl CmdUi(const char *arg)
{
    char k[40] = ""; size_t o = 0;
    for (const char *p = arg ? arg : ""; *p && o < sizeof k - 1; p++)
        if ((*p >= '0' && *p <= '9') || (*p >= 'a' && *p <= 'z') || (*p >= 'A' && *p <= 'Z')) k[o++] = *p;
    SesLock(); strcpy_s(S.key, sizeof S.key, k); S.myPage = 1; S.dirty = 1; SesUnlock();
    Log("session: page key %s", k);
}
static void __cdecl CmdPage(const char *arg) { SesLock(); S.myPage = arg && arg[0] == '1'; SesUnlock(); }
static void __cdecl CmdHost(void) { SesLock(); S.reqHost = 1; SesUnlock(); SesWake(); }
static void __cdecl CmdJoin(const char *arg)
{
    SesLock();
    strncpy_s(S.joinAddr, sizeof S.joinAddr, arg ? arg : "", _TRUNCATE);
    char *p = S.joinAddr; while (*p == ' ') memmove(p, p + 1, strlen(p));
    for (size_t n = strlen(p); n && p[n - 1] == ' '; n--) p[n - 1] = 0;
    S.reqJoin = 1;
    S.fmOffer[0] = 0; S.fmWs = 0; S.modFlow = 0;   // a join from the page: no download offer until its handshake says so
    S.modGet[0] = S.modSwap[0] = S.modTarget[0] = S.modSum[0] = S.modWs[0] = 0;   // (v44: nor an old host's list to switch to)
    S.plugGet[0] = S.plugPlan[0] = S.plugAsk[0] = 0;   // v58: nor an old host's plugins
    SesUnlock();
    InterlockedExchange(&g_joinOpen, InterlockedExchange(&g_joinOpenNext, 0));   // v58: the page said whether it is from the public list
    InterlockedExchange(&g_fmWant, 0);
    SesWake();
}
static void __cdecl CmdStart(const char *arg)
{
    SesLock(); strncpy_s(S.startSpec, sizeof S.startSpec, arg ? arg : "", _TRUNCATE); S.reqStart = 1; SesUnlock(); SesWake();
}
static void __cdecl CmdLeave(void) { SesLock(); S.reqLeave = 1; SesUnlock(); SesWake(); }
// v43 lobby: tfcoop_ready 1 | 0 (a client's Ready button) | reset (the host chose another save: everyone again)
static void __cdecl CmdReady(const char *arg)
{
    int want = -1;
    if (arg && !strcmp(arg, "1")) want = 1; else if (arg && !strcmp(arg, "0")) want = 0; else if (arg && !strcmp(arg, "reset")) want = 2;
    if (want < 0) { Log("lobby: tfcoop_ready needs 1, 0 or reset (got \"%s\")", arg ? arg : ""); return; }
    SesLock(); S.readyReq = 1; S.readyWant = want; SesUnlock(); SesWake();
}

// v37: the host loads a save during a co-op mission (Load Game, quick load): the partner gets it first (DoStart
// "reload:<slot>"), then both load (LoopExtra, on READY). Game thread. 0 = no such save (nothing asked).
static int SesReload(int slot)
{
    char path[MAX_PATH];
    SaveSlotPath(slot, path, sizeof path);
    if (GetFileAttributesA(path) == INVALID_FILE_ATTRIBUTES) { Log("reload: slot %d has no save (%s)", slot, path); return 0; }
    g_reloadSlot = slot; g_reload = 1;
    Log("reload: the host loads slot %d for both players", slot);
    SesLock(); _snprintf_s(S.startSpec, sizeof S.startSpec, _TRUNCATE, "reload:%d", slot); S.reqStart = 1; S.dirty = 1; SesUnlock();
    SesWake();
    return 1;
}
static int SesConfirmLoad(void) { int c; SesLock(); c = strcmp(S.confirm, "on") == 0; SesUnlock(); return c; }
// tfcoop_reload <slot>|restart (menu, the host in a co-op mission). A restart goes on as on the fail screen ("restart"):
// the client waits in its mission (M_RELOAD 2) until the host's new start is relayed, then loads it.
static void __cdecl CmdReload(const char *arg)
{
    if (arg && strcmp(arg, "started") == 0) {   // the wait dialog ran the game's load
        g_reloadGoAt = 0; g_reloadNow = 1; g_reloadNowAt = GetTickCount64();
        Log("reload: the menu started the load"); return;
    }
    int role, peer, ingame; SesLock(); role = S.role; peer = S.peer; ingame = S.ingame; SesUnlock();
    if (!arg || role != R_HOST || !ingame) { ReloadRefused("this game isn't hosting a co-op mission now"); return; }
    if (!peer) { ReloadRefused("the other player has left"); return; }
    if (SesJoining()) { ReloadRefused("a player is joining the mission"); return; }   // v42
    if (g_reload) { Log("reload: \"%s\" ignored - one is already under way", arg); return; }
    if (strcmp(arg, "restart") == 0) {
        g_reload = 2; g_reloadNow = 1; g_reloadNowAt = GetTickCount64();
        Log("reload: the host restarts the mission for both players");
        CmdStart("restart");
        return;
    }
    int slot = atoi(arg);
    if (arg[0] < '0' || arg[0] > '9' || slot < 0 || slot >= TFC_COOP_SLOT) { ReloadRefused("that save slot can't be sent"); return; }
    g_reloadMenu = 1;
    if (!SesReload(slot)) ReloadCancel("there is no save in that slot");
}
// v19: tfcoop_quit (menu, just before the game's own "quit"): leave properly, so the partner reads "X left."
// at once instead of waiting for a timeout, and the router forward comes off. Waits up to about a second on
// the game thread; nothing to wait for outside a session.
static void __cdecl CmdQuit(void)
{
    int role; SesLock(); role = S.role; SesUnlock();
    if (role == R_NONE || !g_sesStarted) return;
    LONG before = g_leaveCount, tunBefore = g_tunStops;
    int tun = g_tunInit != 0;
    Log("session: quitting the game - leaving the session first");
    CmdLeave();
    ULONGLONG t0 = GetTickCount64();
    while (GetTickCount64() - t0 < 1200) {
        if (g_leaveCount != before && (!tun || g_tunStops != tunBefore)) break;
        Sleep(10);
    }
    Log("session: left for quit in %llu ms%s", GetTickCount64() - t0, g_leaveCount == before ? " (timed out)" : "");
}
// v19: tfcoop_note loadfail (menu, client): the host's save didn't load here; the host is told
static void SesLoadFail(void) { SesLock(); if (S.role == R_CLIENT) S.reqLoadFail = 1; SesUnlock(); SesWake(); }
static void __cdecl CmdInfo(const char *arg)   // menu (tfcoop_info) or mission script (tfcoop_mission)
{
    if (!arg) return;
    Log("session: playing \"%s\"", arg);
    SesLock(); strncpy_s(S.info, sizeof S.info, arg, _TRUNCATE); CleanText(S.info); S.reqInfo = 1; S.dirty = 1; SesUnlock(); SesWake();
}
// tfcoop_final 0|1 (mission script, both copies): this mission ends the campaign when completed
static void __cdecl CmdFinal(const char *arg)
{
    int f = arg && arg[0] == '1';
    SesLock(); if (S.finalMission != f) Log("session: %s", f ? "this mission ends the campaign" : "a campaign mission (not the last)");
    S.finalMission = f; S.dirty = 1; SesUnlock();
}
static void __cdecl CmdScan(const char *arg)
{
    if (arg && arg[0] == 'r') { TunRefreshOpen(); return; }   // v29: tfcoop_scan r = search the open games again now
    int on = arg && arg[0] == '1';
    SesLock(); S.scanning = on; S.dirty = 1; SesUnlock();
    TunScanFriends(on);   // v18: Steam friends hosting
}
static void __cdecl CmdInvite(void) { TunOpenInvite(); }
static void __cdecl CmdSet(const char *arg)   // key=value, checked
{
    char k[32] = "", v[32] = "";
    if (!arg || sscanf_s(arg, "%31[^=]=%31s", k, (unsigned)sizeof k, v, (unsigned)sizeof v) != 2) return;
    SesLock();
    int ok = 1;
    if (!strcmp(k, "onDeath") && (!strcmp(v, "respawn") || !strcmp(v, "watch") || !strcmp(v, "endMission"))) strcpy_s(S.onDeath, sizeof S.onDeath, v);
    else if (!strcmp(k, "respawnAt") && (!strcmp(v, "partner") || !strcmp(v, "start") || !strcmp(v, "deathSpot"))) strcpy_s(S.respawnAt, sizeof S.respawnAt, v);
    else if (!strcmp(k, "watchView") && (!strcmp(v, "thirdPerson") || !strcmp(v, "firstPerson"))) strcpy_s(S.watchView, sizeof S.watchView, v);
    else if (!strcmp(k, "respawnDelay") && atoi(v) >= 3 && atoi(v) <= 300) S.respawnDelay = atoi(v);
    else if (!strcmp(k, "gold") && (!strcmp(v, "own") || !strcmp(v, "shared") || !strcmp(v, "split"))) strcpy_s(S.gold, sizeof S.gold, v);
    else if (!strcmp(k, "shop") && (!strcmp(v, "separate") || !strcmp(v, "shared"))) strcpy_s(S.shop, sizeof S.shop, v);
    else if (!strcmp(k, "partnerMarker") && MarkerOk(v)) strcpy_s(S.marker, sizeof S.marker, v);
    else if (!strcmp(k, "partnerDistance") && (!strcmp(v, "on") || !strcmp(v, "off"))) strcpy_s(S.dist, sizeof S.dist, v);
    else if (!strcmp(k, "skin") && SkinOk(v)) strcpy_s(S.skin, sizeof S.skin, v);
    else if (!strcmp(k, "colour") && SkinOk(v) && strlen(v) < sizeof S.colour) strcpy_s(S.colour, sizeof S.colour, v);
    else if (!strcmp(k, "upnp") && (!strcmp(v, "on") || !strcmp(v, "off"))) {
        strcpy_s(S.upnp, sizeof S.upnp, v);
        if (S.role == R_HOST) UpnpRun(v[1] == 'n');   // hosting now: open / close straight away
    }
    else if (!strcmp(k, "listing") && (!strcmp(v, "listed") || !strcmp(v, "unlisted"))) strcpy_s(S.listing, sizeof S.listing, v);   // v29: the lobby follows within a second
    else if (!strcmp(k, "lateJoin") && LateJoinOk(v)) strcpy_s(S.lateJoin, sizeof S.lateJoin, v);   // v42
    else if (!strcmp(k, "shareMods") && (!strcmp(v, "on") || !strcmp(v, "off"))) strcpy_s(S.shareMods, sizeof S.shareMods, v);
    else if (!strcmp(k, "acceptPlugins") && (!strcmp(v, "on") || !strcmp(v, "off"))) strcpy_s(S.acceptPlugins, sizeof S.acceptPlugins, v);   // v58: the next join's offer   // the next joiner's hello says it
    else if (!strcmp(k, "maxPlayers") && atoi(v) >= 2 && atoi(v) <= 4) S.maxPlayers = atoi(v);   // phase 2 (those already in stay)
    else ok = 0;
    if (ok) { SettingsSave(); S.reqSettings = 1; S.dirty = 1; }
    SesUnlock();
}
static BOOL CALLBACK FindOwnWindow(HWND h, LPARAM lp)
{
    DWORD pid; GetWindowThreadProcessId(h, &pid);
    if (pid == GetCurrentProcessId() && IsWindowVisible(h) && !GetWindow(h, GW_OWNER)) { *(HWND *)lp = h; return FALSE; }
    return TRUE;
}
// host: "<first address>:<port> <key>" (v40: the key unless listed; or "code": the join code) to the clipboard
static void __cdecl CmdCopy(const char *arg)
{
    char t[96], a[64], key[8]; int listed;
    if (arg && strcmp(arg, "code") == 0) {
        TunView tv; TunGetView(&tv);
        if (tv.lobbyState != 2 || !tv.code[0]) return;
        strcpy_s(t, sizeof t, tv.code);
    } else {
    SesLock(); strncpy_s(a, sizeof a, S.addrs, _TRUNCATE); strcpy_s(key, sizeof key, S.hostKey); listed = strcmp(S.listing, "listed") == 0; SesUnlock();
    char *comma = strchr(a, ','); if (comma) *comma = 0;
    if (!a[0]) return;
    _snprintf_s(t, sizeof t, _TRUNCATE, "%s:%d%s%s", a, TFC_PORT, key[0] && !listed ? " " : "", listed ? "" : key);
    }
    HWND w = NULL; EnumWindows(FindOwnWindow, (LPARAM)&w);
    if (!OpenClipboard(w)) { Log("copy: ERROR the clipboard is busy"); return; }
    EmptyClipboard();
    HGLOBAL g = GlobalAlloc(GMEM_MOVEABLE, strlen(t) + 1);
    void *gp = g ? GlobalLock(g) : NULL;   // v40: checked
    if (gp) {
        memcpy(gp, t, strlen(t) + 1); GlobalUnlock(g);
        if (!SetClipboardData(CF_TEXT, g)) { GlobalFree(g); Log("copy: ERROR the clipboard refused the text"); }
    } else { if (g) GlobalFree(g); Log("copy: ERROR no memory for the clipboard"); }
    CloseClipboard();
    Log("copy: %s", t);
}

// --- v11: each player's own shop (called on the game thread) ----------------------------------------------
static void SesKitArmed(void)   // the client pressed Play on its own shop screen: the relay is used for the shop run
{
    SesLock();
    S.relayReady = 0;
    strcpy_s(S.cmd, sizeof S.cmd, "none"); S.cmdSeq++;   // the Co-op page must not load slot 20 again later
    SesSet("loading", "Loading the host's mission...");
    SesUnlock();
}
static void SesLootFinal(int loot) { SesLock(); S.reqLoot = 1; S.lootToSend = loot; SesUnlock(); SesWake(); }
static int GoldCode(const char *g) { return !strcmp(g, "shared") ? 1 : !strcmp(g, "split") ? 2 : 0; }
static int SesGoldMode(void)   // the host's setting applies to both
{
    char g[16] = "own";
    SesLock();
    if (S.role == R_HOST) strcpy_s(g, sizeof g, S.gold);
    else {   // "onDeath|delay|at|gold|shop": the fourth field
        const char *c = S.hostSettings; int bars = 0;
        while (*c && bars < 3) { if (*c == '|') bars++; c++; }
        if (bars == 3) { size_t m = strcspn(c, "|"); if (m >= sizeof g) m = sizeof g - 1; memcpy(g, c, m); g[m] = 0; }
    }
    SesUnlock();
    return GoldCode(g);
}
static int SesPartnerLoot(void) { int v; SesLock(); v = S.partnerLoot; SesUnlock(); return v; }
static int SesLootCount(void) { int v; SesLock(); v = S.lootCount; SesUnlock(); return v; }   // phase 2: how many players partnerLoot adds up
static int SesSeat(void) { int v; SesLock(); v = S.role == R_NONE ? 0 : SeatOf(S.role, S.seat); SesUnlock(); return v; }   // phase 2: names this copy's files
// phase 2: per seat (two clients on one PC each have their own); the script reads user:tfcoop_kit_p<seat>.txt
static void KitFilePath(char *out, size_t n) { _snprintf_s(out, n, _TRUNCATE, "%s\\tfcoop_kit_p%d.txt", g_savedGames, SesSeat() ? SesSeat() : 2); }

// --- v12 -------------------------------------------------------------------------------------------------
static void SesLootLive(int gold, int gems, int art)
{
    SesLock(); S.liveOut[0] = gold; S.liveOut[1] = gems; S.liveOut[2] = art; S.reqLive = 1; SesUnlock(); SesWake();
}
static void SesPartnerLive(int *v3) { SesLock(); v3[0] = S.pLive[0]; v3[1] = S.pLive[1]; v3[2] = S.pLive[2]; SesUnlock(); }
static void SesLootMine(int *v3) { SesLock(); v3[0] = S.liveOut[0]; v3[1] = S.liveOut[1]; v3[2] = S.liveOut[2]; SesUnlock(); }
// v16 (game thread): knockouts for the owner, stats for the partner, and what the partner sent us
static void SesStimSend(int obj, int stim, float inten)
{
    SesLock();
    if (S.nStimOut < 16) { S.stimOut[S.nStimOut].obj = obj; S.stimOut[S.nStimOut].stim = stim; S.stimOut[S.nStimOut].inten = inten; S.nStimOut++; }
    SesUnlock();
    SesWake();
}
// v45 (game thread): one of Garrett's lines played here goes to the others; one they played, to play here
static void SesVoSend(int schema) { SesLock(); if (S.nVoOut < 8) S.voOut[S.nVoOut++] = schema; SesUnlock(); SesWake(); }
static int SesVoTake(int *schema)
{
    int got = 0;
    SesLock();
    if (S.nVoIn > 0) { *schema = S.voIn[0]; memmove(&S.voIn[0], &S.voIn[1], sizeof S.voIn[0] * (size_t)(S.nVoIn - 1)); S.nVoIn--; got = 1; }
    SesUnlock();
    return got;
}
static int SesStimTake(int *obj, int *stim, float *inten, int *num)   // phase 2: num = whose knockout (engine number)
{
    int got = 0;
    SesLock();
    if (S.nStimIn > 0) {
        *obj = S.stimIn[0].obj; *stim = S.stimIn[0].stim; *inten = S.stimIn[0].inten; *num = S.stimIn[0].num; got = 1;
        memmove(&S.stimIn[0], &S.stimIn[1], sizeof S.stimIn[0] * (size_t)(S.nStimIn - 1)); S.nStimIn--;
    }
    SesUnlock();
    return got;
}
// num: the engine player number the credit is for (0 = every client); the host sends it to that player's connection
static void SesCreditSend(int num, const char *name, int amount)
{
    SesLock();
    if (S.nCreditOut < 32 && strlen(name) < sizeof S.creditOut[0].name) { strcpy_s(S.creditOut[S.nCreditOut].name, sizeof S.creditOut[0].name, name); S.creditOut[S.nCreditOut].amount = amount; S.creditOut[S.nCreditOut].num = num; S.nCreditOut++; }
    SesUnlock();
    SesWake();
}
static int SesCreditTake(char *name, size_t n, int *amount)
{
    int got = 0;
    SesLock();
    if (S.nCreditIn > 0) {
        strcpy_s(name, n, S.creditIn[0].name); *amount = S.creditIn[0].amount; got = 1;
        memmove(&S.creditIn[0], &S.creditIn[1], sizeof S.creditIn[0] * (size_t)(S.nCreditIn - 1)); S.nCreditIn--;
    }
    SesUnlock();
    return got;
}

static void SesStatsMine(const char *text)   // v15 (game thread): our stats changed -> partner + state file
{
    SesLock();
    int changed = strcmp(S.myStats, text) != 0;
    if (changed) { strcpy_s(S.myStats, sizeof S.myStats, text); S.reqStats = 1; S.dirty = 1; }
    SesUnlock();
    if (changed) SesWake();
}
// batch D: queued - several in one frame (a cleared cart) used to overwrite each other before the session thread
// sent them (run d10: of three sell-backs, the Tip's was lost)
static void SesShopSend(const char *text)
{
    SesLock();
    size_t have = strlen(S.shopOut), n = strlen(text);
    if (have + n + 2 <= sizeof S.shopOut) { memcpy(S.shopOut + have, text, n); S.shopOut[have + n] = '\n'; S.shopOut[have + n + 1] = 0; }
    else Log("shop: queue full, dropped: %s", text);
    S.reqShop = 1;
    SesUnlock(); SesWake();
}
static void SesGearSend(const char *text)
{
    size_t n = strlen(text) + 1;
    char *c = (char *)malloc(n);
    if (!c) return;
    memcpy(c, text, n);
    SesLock(); free(S.gearOut); S.gearOut = c; S.reqGear = 1; SesUnlock(); SesWake();
}
// Campaign check: a fan mission's slots are other saves than the original campaign's: their gear goes in its saves folder
static void GearPath(int slot, char *out, size_t n)
{
    char dir[MAX_PATH];
    if (SaveFolder(dir, sizeof dir)) _snprintf_s(out, n, _TRUNCATE, "%s\\tfcoop_gear_%d.txt", dir, slot);
    else _snprintf_s(out, n, _TRUNCATE, "%s\\tfcoop_gear_%d.txt", g_savedGames, slot);
}
// host: every client's latest gear with this save, each under its owner's name (phase 2: several "name=" sections)
static void GearSaveFor(int slot)
{
    char path[MAX_PATH]; GearPath(slot, path, sizeof path);
    size_t n = 16; int k = 0;
    SesLock();
    for (int i = 0; i < TFC_GEAR_MAX; i++) if (g_gear[i].gear) n += strlen(g_gear[i].gear) + strlen(g_gear[i].name) + 16;
    char *g = (char *)malloc(n);
    if (g) {
        g[0] = 0;
        for (int i = 0; i < TFC_GEAR_MAX; i++) if (g_gear[i].gear) {   // v41: under its owner's name, who may be away (crashed) or replaced since
            size_t at = strlen(g);
            _snprintf_s(g + at, n - at, _TRUNCATE, "name=%s\n%s%s", g_gear[i].name, g_gear[i].gear, g_gear[i].gear[0] && g_gear[i].gear[strlen(g_gear[i].gear) - 1] != '\n' ? "\n" : "");
            k++;
        }
    }
    SesUnlock();
    if (!g || !k) { free(g); DeleteFileA(path); Log("gear: save %d made - no gear from the clients yet", slot); return; }
    WriteWholeFile(path, g, (DWORD)strlen(g));
    Log("gear: %d players' gear kept with save %d", k, slot);
    free(g);
}
static void GearLoadFor(int slot)   // host, session thread: before the save goes out to the current peer, its own gear
{
    char path[MAX_PATH], *t = NULL; DWORD n = 0; char peer[64];
    GearPath(slot, path, sizeof path);
    strcpy_s(peer, sizeof peer, CUR.name);
    char *body = NULL; int other = 0;
    if (ReadWholeFile(path, &t, &n)) {
        for (char *sec = strstr(t, "name="); sec; ) {   // sections: "name=<who>\n<lines>" up to the next "\nname="
            char *nl = strchr(sec, '\n');
            if (!nl) break;
            char *next = strstr(nl, "\nname=");
            size_t nm = (size_t)(nl - sec - 5);
            if (nm == strlen(peer) && strncmp(sec + 5, peer, nm) == 0) {
                size_t len = next ? (size_t)(next + 1 - (nl + 1)) : strlen(nl + 1);
                body = (char *)malloc(len + 1);
                if (body) { memcpy(body, nl + 1, len); body[len] = 0; }
                break;
            }
            other = 1;
            sec = next ? next + 1 : NULL;
        }
    }
    SendMsg(M_GEARLOAD, body ? body : "", body ? (unsigned)strlen(body) : 0);
    Log("gear: save %d goes to %s %s", slot, peer, body && body[0] ? "with their gear" : other ? "without gear (made without them)" : "without gear (none kept)");
    free(body); free(t);
}
static void KitFromText(const char *t)   // client, session thread: gear for the save that is about to load
{
    static KitQ parsed[KIT_MAXQ];   // session thread only; goes into g_kitQ under its lock (v21)
    char gear[4096] = "", loot[64] = "0,0,0";
    int nq = 0, badType = 0;
    for (const char *ln = t; ln && *ln; ) {
        const char *e = strchr(ln, '\n');
        size_t m = e ? (size_t)(e - ln) : strlen(ln);
        char line[4200]; if (m >= sizeof line) m = sizeof line - 1;
        memcpy(line, ln, m); line[m] = 0;
        if (strncmp(line, "gear=", 5) == 0) strncpy_s(gear, sizeof gear, line + 5, _TRUNCATE);
        else if (strncmp(line, "loot=", 5) == 0) strncpy_s(loot, sizeof loot, line + 5, _TRUNCATE);
        else if (line[0] == 'q' && nq < KIT_MAXQ) {
            int ty, v; char nm[48];
            if (sscanf_s(line, "q %d %d %47s", &ty, &v, nm, (unsigned)sizeof nm) == 3) {
                if (ty != 0 && ty != 1) {   // v41 (review): campaign (1) or mission (0) only; KitRestore checks again
                    if (++badType <= 3) Log("ERROR gear: value %s from the host has type %d (only 0 or 1) - refused", nm, ty);
                } else { strcpy_s(parsed[nq].name, sizeof parsed[0].name, nm); parsed[nq].value = v; parsed[nq].type = ty; nq++; }
            }
        }
        ln = e ? e + 1 : NULL;
    }
    if (badType > 3) Log("ERROR gear: %d values from the host had a wrong type - refused", badType);
    KitQSet(parsed, nq);
    char path[MAX_PATH]; KitFilePath(path, sizeof path);
    char body[4300]; _snprintf_s(body, sizeof body, _TRUNCATE, "gear=%s\nloot=%s\n", gear, loot);
    WriteWholeFile(path, body, (DWORD)strlen(body));
    GameReq(GR_KIT_LOAD, 0);   // v40 (game thread): TfcHook restores the values once the save is playing; the script swaps the gear
    Log("gear: our gear for the host's save: %s, loot %s, %d own values", gear[0] ? gear : "(none kept - the host's gear stays)", loot, nq);
}

// v13: tfcoop_where 3|4|0 (menu): we are in our own briefing/shop (3), watching the campaign ending (4), or neither (0)
static void SesWhere(int w)
{
    SesLock(); S.myWhere = w; S.dirty = 1; SesUnlock();
    // review: End Game in the briefing of a restart for both: the restart is off (the client is told by our state 5)
    if (w < 0 && g_reload == 2 && SesRole() == R_HOST) { Log("reload: the restart was left by End Game"); g_reload = 0; g_reloadNow = 0; }
}   // 3 briefing/shop, 4 ending, 0 none, -1 End Game (v20)
static int SesPartnerState(void) { int s; SesLock(); PartnerStateSum(); s = S.peer ? S.partnerState : 0; SesUnlock(); return s; }   // v20; phase 2: see PartnerStateSum
// review 2: every player is asked along again (a start, a new connection, the host's save arriving)
static void OutPreReset(void)
{
    SesLock(); for (int i = 0; i < TFC_MAX_PEERS; i++) { g_peers[i].outPre = 0; g_peers[i].outPreSince = 0; } SesUnlock();
    g_partnerOutPre = 0;
}
// review 2 (game thread, PreSynchWatch): a player back in the menus (state 5) for 10 s while our mission waits to start
// is counted out now (the script hides them: "out <num>", "out" when they are the only one). 1 once every other player
// is out or in the mission (1/2): the wait for the synch is over.
static int SesOutPre(ULONGLONG now)
{
    int any = 0, rest = 1, n = 0, outNum = -1;
    char who[64] = "";
    SesLock();
    for (int i = 0; i < TFC_MAX_PEERS; i++) {
        Peer *p = &g_peers[i];
        if (p->s == INVALID_SOCKET || !p->hello) continue;
        n++;
        if (!p->outPre && p->outPreSince && p->state == 5 && now - p->outPreSince > 10000 && outNum < 0) {
            p->outPre = 1; p->outPreSince = 0; outNum = p->num; strcpy_s(who, sizeof who, p->name);
        }
        if (p->outPre) any = 1; else if (p->state != 1 && p->state != 2) rest = 0;
    }
    int role = S.role;
    SesUnlock();
    if (outNum >= 0) {
        Log("synch: %s has been in the menus for 10 s - not waiting for them", who);
        char o[16];
        if (role == R_HOST && n > 1 && outNum > 0) _snprintf_s(o, sizeof o, _TRUNCATE, "out %d", outNum); else strcpy_s(o, sizeof o, "out");
        LinkWriteAs(o, who);
    }
    return any && rest;
}
// review 2: the link line for this mission's start: every player counted out before it began
static int SesOutPreLink(void)   // 1 if it wrote any
{
    int nums[TFC_MAX_PEERS], k = 0, n = 0, role;
    SesLock();
    for (int i = 0; i < TFC_MAX_PEERS; i++) {
        if (g_peers[i].s == INVALID_SOCKET || !g_peers[i].hello) continue;
        n++;
        if (g_peers[i].outPre) nums[k++] = g_peers[i].num;
    }
    role = S.role;
    SesUnlock();
    if (!k) return 0;
    if (role != R_HOST || n <= 1) { LinkWrite("out"); return 1; }
    for (int i = 0; i < k; i++) if (nums[i] > 0) { char o[16]; _snprintf_s(o, sizeof o, _TRUNCATE, "out %d", nums[i]); LinkWrite(o); }
    return 1;
}
static int SesPingMs(void)   // v22: the lowest of the last three round trips (ms), -1 unknown
{
    int p = -1;
    SesLock();
    // phase 2: the slowest connection's lowest round trip (the resend timer must suit every player)
    for (int k = 0; k < TFC_MAX_PEERS; k++) {
        const Peer *q = &g_peers[k];
        if (q->s == INVALID_SOCKET || !q->hello) continue;
        int low = -1;
        for (int i = 0; i < 3; i++) if (q->pingLow[i] > 0 && (low < 0 || q->pingLow[i] - 1 < low)) low = q->pingLow[i] - 1;
        if (low > p) p = low;
    }
    SesUnlock();
    return p;
}
static void SesRequestDrop(void) { SesLock(); S.reqDrop = 1; SesUnlock(); SesWake(); }   // v20
