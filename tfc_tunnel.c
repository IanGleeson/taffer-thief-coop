// tfc_tunnel.c: internet play without opening router ports (proxy v18). #included by tfc_session.c.
//
// The host makes a Steam lobby: Steam friends see "Join Game", the Steam overlay sends invites, and a short
// code (the lobby id) lets anyone with the game join. Both copies then talk through Steam's networking
// (SteamNetworkingMessages: a direct path when NAT allows it, Valve's relays otherwise), so nobody forwards
// ports or knows an IP address.
//
// The rest of the proxy doesn't know about any of this:
//   - the session thread gets an ordinary loopback TCP connection for its control channel (a socket pair:
//     the tunnel thread moves the bytes between its end and the link);
//   - the game's own UDP traffic goes through a loopback UDP bridge: the client's game runs
//     net_client 127.0.0.1:<bridge port>; the host's bridge sends to the game's UDP port 5069.
// Link channels: 0 game datagrams (unreliable), 1 control stream (reliable, in order), 2 link messages
// ("HELLO <proto> <key>", "WELCOME", "BUSY", "BADKEY", "NEEDKEY", "BYE"). The game's UDP layer has its own acks,
// in-order reliable packets and a resend every 0.5 s (static analysis, 9 December 2026), so its datagrams go
// unreliably - a second reliability layer would only hold packets back.
// v40: the join secret. A public Steam lobby can be found by anyone (the code is only its id), so the host makes a
// random 5-character key each time it hosts; it rides at the end of the join code and in Steam invites. The host
// takes a HELLO only with that key, from one of its Steam friends, or while the game is listed (open to anyone).
//
// Test link (Saved Games\...\tfcoop_testlink.txt exists): the same tunnel between two copies on one PC over
// loopback TCP + UDP port 5075 instead of Steam. (One Steam account can't reach itself: a message to your
// own SteamID loops back inside the sending process - tested 9 December 2026.)
// Network simulation (Saved Games\...\tfcoop_netsim.txt, "lag=<ms> jitter=<ms> loss=<percent>"): delay and
// loss on the sending side of either link, read when a link comes up.

#include <stdint.h>
#include <mmsystem.h>
#pragma comment(lib, "winmm.lib")

#define TUN_TEST_PORT   5075
#define TUN_LOBBY_HIGH  0x01860000u   // the upper half of a Steam lobby id (universe 1, chat, lobby + MMS flags)
#define TUN_CTL_CHUNK   16384
#define TUN_MAX_QUEUED  (256 * 1024)  // control bytes waiting for the link before we stop reading the session's
#define TUN_TEST_CODE   "TEST-1234-5678"   // v40: a code's length (12); the test link needs no key
#define TUN_FRIENDS_MAX 16
#define TUN_OPEN_MAX    24            // v29: open games kept from one search
#define TUN_OPEN_EVERY  10000         // v29: ms between searches while the Join page is open

// v29: one open game from the lobby search, as the Join page shows it
typedef struct {
    uint64_t lobby;
    char name[64], info[200];
    char pl[8];      // v43: "<players>/<max>" (absent: "")
    char why[200];   // empty = can join; otherwise why not (different mods, game version, ...)
    char camp[130];  // campaign check: the host's campaign for the row (FmShort: "" = the original one)
    int campDiff;    // ... and it isn't the one loaded here: joining says so and offers what fixes it (tfc_fmget.c)
    int ping;        // estimated round trip in ms, -1 unknown
    int own;         // a game hosted by this Steam account (two copies on one PC)
} TunOpenGame;

enum { TK_NONE = 0, TK_STEAM = 1, TK_TEST = 2 };

// --- Steam (flat API of the game's own steam_api64.dll) -----------------------------------------------------
typedef struct { int type; int size; union { uint64_t sid; unsigned char raw[128]; } u; } TunIdent;   // SteamNetworkingIdentity
typedef struct {   // SteamNetworkingMessage_t
    void *data; int size; unsigned conn; TunIdent peer; int64_t connUser; int64_t usec; int64_t num;
    void *freeFn; void *releaseFn; int channel; int flags; int64_t user; unsigned short lane;
} TunMsg;
typedef struct { uint64_t gameId; unsigned ip; unsigned short port, qport; uint64_t lobby; } TunFriendGame;   // FriendGameInfo_t

static struct {
    int ok;
    void *mm, *nm, *nu, *ut, *fr;
    uint64_t me; unsigned appid;
    uint64_t (*CreateLobby)(void *, int, int);
    uint64_t (*JoinLobby)(void *, uint64_t);
    void (*LeaveLobby)(void *, uint64_t);
    unsigned char (*SetLobbyData)(void *, uint64_t, const char *, const char *);
    const char *(*GetLobbyData)(void *, uint64_t, const char *);
    uint64_t (*GetLobbyOwner)(void *, uint64_t);
    int (*NumMembers)(void *, uint64_t);
    uint64_t (*MemberAt)(void *, uint64_t, int);
    unsigned char (*RequestLobbyData)(void *, uint64_t);
    unsigned char (*CallDone)(void *, uint64_t, unsigned char *);
    unsigned char (*CallResult)(void *, uint64_t, void *, int, int, unsigned char *);
    int (*Send)(void *, const TunIdent *, const void *, unsigned, int, int);
    int (*Recv)(void *, int, TunMsg **, int);
    unsigned char (*Accept)(void *, const TunIdent *);
    unsigned char (*CloseSess)(void *, const TunIdent *);
    int (*SessInfo)(void *, const TunIdent *, void *, void *);
    void (*Release)(TunMsg *);
    unsigned char (*SetRP)(void *, const char *, const char *);
    void (*ClearRP)(void *);
    void (*InviteDialog)(void *, uint64_t);
    unsigned char (*OverlayOn)(void *);
    int (*FriendCount)(void *, int);
    uint64_t (*FriendAt)(void *, int, int);
    unsigned char (*FriendGame)(void *, uint64_t, TunFriendGame *);
    const char *(*FriendName)(void *, uint64_t);
    void (*InitRelay)(void *);
    // v29: the open games list (optional: without them there is no list, the rest works)
    uint64_t (*ListRequest)(void *);
    void (*ListStr)(void *, const char *, const char *, int);
    void (*ListSlots)(void *, int);
    void (*ListDist)(void *, int);
    void (*ListCount)(void *, int);
    uint64_t (*LobbyAt)(void *, int);
    // v29: ping estimates (the host's location in its lobby data)
    float (*PingLoc)(void *, void *);
    void (*PingLocStr)(void *, const void *, char *, int);
    unsigned char (*PingLocParse)(void *, const char *, void *);
    int (*PingEst)(void *, const void *);
    int haveList, havePing;
    int (*FriendRel)(void *, uint64_t);                       // v40: a Steam friend of the host joins without the key
    void (*InviteConnect)(void *, const char *);              // v40: invites that carry the key (optional)
} ST;

// v29 (review): Steam Friends can be missing when SteamLoad first succeeds (the interface wasn't up yet): look it up
// again whenever it is needed, instead of going without invites and the friends list until the game restarts
static void *SteamFriendsIface(HMODULE st);
static void *StFriends(void)
{
    if (!ST.fr) { HMODULE m = GetModuleHandleA("steam_api64.dll"); if (m) ST.fr = SteamFriendsIface(m); }
    return ST.fr;
}

static int SteamLoad(void)   // tunnel thread; retried until Steam is up
{
    if (ST.ok) return 1;
    HMODULE m = GetModuleHandleA("steam_api64.dll");
    if (!m) { static int told; if (!told++) Log("tunnel: steam_api64.dll isn't loaded"); return 0; }
#define SP(field, name) *(FARPROC *)&ST.field = GetProcAddress(m, name); if (!ST.field) { Log("tunnel: steam_api64 lacks %s", name); return 0; }
    void *(*acc)(void);
    __try {
        acc = (void *(*)(void))GetProcAddress(m, "SteamAPI_SteamMatchmaking_v009"); ST.mm = acc ? acc() : NULL;
        acc = (void *(*)(void))GetProcAddress(m, "SteamAPI_SteamNetworkingMessages_SteamAPI_v002"); ST.nm = acc ? acc() : NULL;
        acc = (void *(*)(void))GetProcAddress(m, "SteamAPI_SteamNetworkingUtils_SteamAPI_v004"); ST.nu = acc ? acc() : NULL;
        acc = (void *(*)(void))GetProcAddress(m, "SteamAPI_SteamUtils_v010"); ST.ut = acc ? acc() : NULL;
        ST.fr = SteamFriendsIface(m);   // v29: may be NULL: then no invites, rich presence or friends list, the rest works
        acc = (void *(*)(void))GetProcAddress(m, "SteamAPI_SteamUser_v023"); void *us = acc ? acc() : NULL;
        static int told;   // v29: say once why Steam isn't usable (it was silent)
        if (!ST.mm || !ST.nm || !ST.nu || !ST.ut || !us) {
            if (!told++) Log("tunnel: Steam interfaces missing: matchmaking %p, messages %p, utils %p/%p, friends %p, user %p", ST.mm, ST.nm, ST.nu, ST.ut, ST.fr, us);
            return 0;
        }
        uint64_t (*sid)(void *) = (uint64_t (*)(void *))GetProcAddress(m, "SteamAPI_ISteamUser_GetSteamID");
        unsigned (*app)(void *) = (unsigned (*)(void *))GetProcAddress(m, "SteamAPI_ISteamUtils_GetAppID");
        if (!sid || !app) { if (!told++) Log("tunnel: steam_api64 lacks GetSteamID / GetAppID"); return 0; }
        ST.me = sid(us); ST.appid = app(ST.ut);
        if (!ST.me) { if (!told++) Log("tunnel: Steam has no user yet"); return 0; }
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("tunnel: Steam start faulted"); return 0; }
    SP(CreateLobby, "SteamAPI_ISteamMatchmaking_CreateLobby");
    SP(JoinLobby, "SteamAPI_ISteamMatchmaking_JoinLobby");
    SP(LeaveLobby, "SteamAPI_ISteamMatchmaking_LeaveLobby");
    SP(SetLobbyData, "SteamAPI_ISteamMatchmaking_SetLobbyData");
    SP(GetLobbyData, "SteamAPI_ISteamMatchmaking_GetLobbyData");
    SP(GetLobbyOwner, "SteamAPI_ISteamMatchmaking_GetLobbyOwner");
    SP(NumMembers, "SteamAPI_ISteamMatchmaking_GetNumLobbyMembers");
    SP(MemberAt, "SteamAPI_ISteamMatchmaking_GetLobbyMemberByIndex");
    SP(RequestLobbyData, "SteamAPI_ISteamMatchmaking_RequestLobbyData");
    SP(CallDone, "SteamAPI_ISteamUtils_IsAPICallCompleted");
    SP(CallResult, "SteamAPI_ISteamUtils_GetAPICallResult");
    SP(Send, "SteamAPI_ISteamNetworkingMessages_SendMessageToUser");
    SP(Recv, "SteamAPI_ISteamNetworkingMessages_ReceiveMessagesOnChannel");
    SP(Accept, "SteamAPI_ISteamNetworkingMessages_AcceptSessionWithUser");
    SP(CloseSess, "SteamAPI_ISteamNetworkingMessages_CloseSessionWithUser");
    SP(SessInfo, "SteamAPI_ISteamNetworkingMessages_GetSessionConnectionInfo");
    SP(Release, "SteamAPI_SteamNetworkingMessage_t_Release");
    SP(SetRP, "SteamAPI_ISteamFriends_SetRichPresence");
    SP(ClearRP, "SteamAPI_ISteamFriends_ClearRichPresence");
    SP(InviteDialog, "SteamAPI_ISteamFriends_ActivateGameOverlayInviteDialog");
    SP(OverlayOn, "SteamAPI_ISteamUtils_IsOverlayEnabled");
    SP(FriendCount, "SteamAPI_ISteamFriends_GetFriendCount");
    SP(FriendAt, "SteamAPI_ISteamFriends_GetFriendByIndex");
    SP(FriendGame, "SteamAPI_ISteamFriends_GetFriendGamePlayed");
    SP(FriendName, "SteamAPI_ISteamFriends_GetFriendPersonaName");
    SP(InitRelay, "SteamAPI_ISteamNetworkingUtils_InitRelayNetworkAccess");
    SP(FriendRel, "SteamAPI_ISteamFriends_GetFriendRelationship");
#undef SP
#define SPO(field, name) *(FARPROC *)&ST.field = GetProcAddress(m, name)
    SPO(ListRequest, "SteamAPI_ISteamMatchmaking_RequestLobbyList");
    SPO(ListStr, "SteamAPI_ISteamMatchmaking_AddRequestLobbyListStringFilter");
    SPO(ListSlots, "SteamAPI_ISteamMatchmaking_AddRequestLobbyListFilterSlotsAvailable");
    SPO(ListDist, "SteamAPI_ISteamMatchmaking_AddRequestLobbyListDistanceFilter");
    SPO(ListCount, "SteamAPI_ISteamMatchmaking_AddRequestLobbyListResultCountFilter");
    SPO(LobbyAt, "SteamAPI_ISteamMatchmaking_GetLobbyByIndex");
    SPO(PingLoc, "SteamAPI_ISteamNetworkingUtils_GetLocalPingLocation");
    SPO(PingLocStr, "SteamAPI_ISteamNetworkingUtils_ConvertPingLocationToString");
    SPO(PingLocParse, "SteamAPI_ISteamNetworkingUtils_ParsePingLocationString");
    SPO(PingEst, "SteamAPI_ISteamNetworkingUtils_EstimatePingTimeFromLocalHost");
    SPO(InviteConnect, "SteamAPI_ISteamFriends_ActivateGameOverlayInviteDialogConnectString");
#undef SPO
    ST.haveList = ST.ListRequest && ST.ListStr && ST.ListSlots && ST.ListDist && ST.ListCount && ST.LobbyAt;
    ST.havePing = ST.PingLoc && ST.PingLocStr && ST.PingLocParse && ST.PingEst;
    if (!ST.haveList) Log("tunnel: steam_api64 has no lobby search - no open games list");
    __try {
        ST.InitRelay(ST.nu);
        // Steam's default send rate is low for a 2.5 MB save: 256 KB/s at least, up to 4 MB/s; 2 MB send buffer
        unsigned char (*cfg)(void *, int, int) = (unsigned char (*)(void *, int, int))GetProcAddress(m, "SteamAPI_ISteamNetworkingUtils_SetGlobalConfigValueInt32");
        if (cfg) {
            int a = cfg(ST.nu, 10 /* SendRateMin */, 256 * 1024), b = cfg(ST.nu, 11 /* SendRateMax */, 4 * 1024 * 1024), c = cfg(ST.nu, 9 /* SendBufferSize */, 2 * 1024 * 1024);
            Log("tunnel: Steam send rate 256 KB/s - 4 MB/s, 2 MB buffer (%d %d %d)", a, b, c);
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { }
    ST.ok = 1;
    Log("tunnel: Steam ready (me %llu, app %u, friends %s)", (unsigned long long)ST.me, ST.appid, ST.fr ? "yes" : "NO - no invites or friends list");
    return 1;
}

static void IdentOf(TunIdent *id, uint64_t sid) { memset(id, 0, sizeof *id); id->type = 16; id->size = 8; id->u.sid = sid; }

// --- join codes: a lobby id's lower 32 bits, then the host's key, in Crockford base32 ("K7M2-QX9R-4TD5") ------
// v40: 7 characters of lobby id + 5 of key (TFC_KEY_LEN). Without a Steam lobby the key alone is the code.
static const char B32[] = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
static void CodeFromLobby(uint64_t id, const char *key, char *out, size_t n)
{
    char d[24]; int k;
    if ((unsigned)(id >> 32) == TUN_LOBBY_HIGH) {
        for (k = 6; k >= 0; k--) { d[k] = B32[id & 31]; id >>= 5; }
        memcpy(d + 7, key, TFC_KEY_LEN);
        _snprintf_s(out, n, _TRUNCATE, "%.4s-%.4s-%.4s", d, d + 4, d + 8);
    } else {   // an unexpected lobby id shape: all 64 bits (13 characters)
        for (k = 12; k >= 0; k--) { d[k] = B32[id & 31]; id >>= 5; }
        memcpy(d + 13, key, TFC_KEY_LEN);
        _snprintf_s(out, n, _TRUNCATE, "%.4s-%.4s-%.5s-%.5s", d, d + 4, d + 8, d + 13);
    }
}
static int B32Val(char c)
{
    if (c >= 'a' && c <= 'z') c -= 32;
    if (c == 'O') c = '0';
    if (c == 'I' || c == 'L') c = '1';
    const char *p = strchr(B32, c);
    return c && p ? (int)(p - B32) : -1;
}
// v40: the key in a code or key as typed: its last TFC_KEY_LEN base32 characters, normalised ("" if too short or
// anything but base32, dashes and spaces is in it)
static void KeyFromText(const char *s, char *key)
{
    char c[64]; int n = 0;
    key[0] = 0;
    for (const char *p = s ? s : ""; *p; p++) {
        if (*p == '-' || *p == ' ') continue;
        int v = B32Val(*p);
        if (v < 0 || n >= (int)sizeof c) return;
        c[n++] = B32[v];
    }
    if (n < TFC_KEY_LEN) return;
    memcpy(key, c + n - TFC_KEY_LEN, TFC_KEY_LEN); key[TFC_KEY_LEN] = 0;
}
// 1 when the text is a join code (12 or 18 base32 characters, dashes/spaces allowed, no '.' or ':');
// codes without a dash must mix letters and digits (so a plain PC name stays an address). key gets its key.
static int CodeToLobby(const char *s, uint64_t *id, char *key)
{
    if (strchr(s, '.') || strchr(s, ':')) return 0;
    char c[24]; int n = 0, dash = 0, digits = 0, letters = 0;
    for (const char *p = s; *p; p++) {
        if (*p == '-' ) { dash = 1; continue; }
        if (*p == ' ') continue;
        if (n >= 19) return 0;
        if (B32Val(*p) < 0) return 0;
        if (*p >= '0' && *p <= '9') digits++; else letters++;
        c[n++] = *p;
    }
    if (n != 7 + TFC_KEY_LEN && n != 13 + TFC_KEY_LEN) return 0;
    if (!dash && (!digits || !letters)) return 0;
    uint64_t v = 0;
    for (int i = 0; i < n - TFC_KEY_LEN; i++) v = (v << 5) | (uint64_t)B32Val(c[i]);
    *id = n == 7 + TFC_KEY_LEN ? (((uint64_t)TUN_LOBBY_HIGH << 32) | (v & 0xFFFFFFFFu)) : v;
    c[n] = 0;
    KeyFromText(c, key);
    return 1;
}
// "+connect_lobby <id> [+tfc_key <key>]" (command line, an invite's connect string, rich presence join) -> lobby id
// and key ("" when it has none: the rich presence string, which a stranger in the lobby can read, carries none)
static int ParseConnectLobby(const char *s, uint64_t *id, char *key)
{
    key[0] = 0;
    const char *p = s ? strstr(s, "+connect_lobby") : NULL;
    if (!p) return 0;
    p += 14;
    while (*p == ' ' || *p == '"') p++;
    uint64_t v = _strtoui64(p, NULL, 10);
    if (!v) return 0;
    *id = v;
    const char *k = strstr(p, "+tfc_key");
    if (k) {
        char t[16]; int n = 0;
        for (k += 8; *k == ' ' || *k == '"'; k++) {}
        while (*k && *k != ' ' && *k != '"' && n < (int)sizeof t - 1) t[n++] = *k++;
        t[n] = 0;
        KeyFromText(t, key);
    }
    return 1;
}

// --- tunnel state -----------------------------------------------------------------------------------------
typedef struct TunItem { struct TunItem *next; double due; int ch, len; char data[1]; } TunItem;
#define TUN_OUT_MAX     (TFC_MAX_MSG + (1u << 20))   // v40: link -> session bytes held: the biggest message and some
#define TUN_SESSREQ_MAX 8                             // v40: Steam session requests waiting for the tunnel thread

static CRITICAL_SECTION g_tunCs;
static INIT_ONCE g_tunOnce = INIT_ONCE_STATIC_INIT;   // v40: g_tunCs is ready before any Steam callback can run
static volatile LONG g_tunInit;      // v40: the tunnel thread is running (set after it started, never before the lock is ready)
static volatile LONG g_tunStarted;
static volatile LONG g_tunDownWhy;   // v21: why the last link went down: 1 nothing for 30 s (the session says "timed out")
static volatile LONG g_tunStops;   // v19: stops handled (tfcoop_quit waits for its own)
#define TUN_LINKS TFC_MAX_PEERS
typedef struct {
    int up;                // linked (WELCOME sent/received)
    uint64_t peer;         // the other player's Steam id (test link: 1 on a client, 1000 + slot on the host)
    // the session's end of the control socket pair, until the session thread takes it
    SOCKET sesSide; int sesReady;
    SOCKET mine;           // our end of the pair
    char *out; size_t outLen, outCap;   // link -> session bytes not yet written to `mine`
    // game bridge: a loopback UDP socket of its own (the host's game tells players apart by source port)
    SOCKET bridge; unsigned short bridgePort; struct sockaddr_in game; int haveGame;
    // test link: its TCP connection, the client's UDP address (host), TCP framing buffer
    SOCKET tt; struct sockaddr_in tuPeer; int haveTuPeer;
    char *tin; size_t tinLen, tinCap;
    // simulation queues ([0] unreliable, [1] reliable, in order each)
    TunItem *qh[2], *qt[2]; size_t qBytes; double qLastDue[2];
    unsigned long simDropped;
    double lastRx;
    unsigned long txGame, rxGame, txCtl, rxCtl;   // counters for the log
    int relayed;           // -1 unknown, 0 direct, 1 through a Valve relay
    int broken;            // Steam: the session to this player failed (checked by the tunnel loop)
} TunLink;
static struct {
    int kind;              // TK_*: what the current host/join uses
    int role;              // 0 idle, 1 host, 2 client
    // phase 3 (4 players): one link per other player - the host has up to TUN_LINKS, a client one (k[0], the host)
    TunLink k[TUN_LINKS];
    // host
    uint64_t lobby; uint64_t lobbyCall; int lobbyState;   // 0 none, 1 creating, 2 ready, 3 failed
    double lobbySince;     // v19: when the lobby was asked for (Steam may never answer)
    uint64_t lateCall; double lateSince;   // v40: a creation we gave up on: the lobby it makes after all is left
    char code[24];
    struct { uint64_t sid; double at; } keyFail[8];   // v40: senders of a wrong key: no check for 1 s (guessing)
    TunIdent sessReq[TUN_SESSREQ_MAX]; int nSessReq;   // v40: from the Steam callback, checked on the tunnel thread
    // client
    int joinState;         // 0 none, 1 joining lobby, 2 hello, 3 done ok, 4 failed
    uint64_t joinLobby, joinCall; double joinSince, lastHello;   // joinLobby: the lobby we are in (v40: ClientStop leaves it)
    uint64_t reqLobby; char reqKey[8], joinKey[8];   // v40: the requested lobby and key (TunJoin), the key we send
    char hostName[64];     // v40: the host's name from the lobby (the refusal texts)
    char why[200];         // failure text for the page
    char step[120];        // progress text for the page
    // test link (host: TCP listener and UDP socket; client: its UDP socket)
    SOCKET tl, tu;
    // simulation
    int lag, jitter, loss;
    // invites
    uint64_t inviteLobby; int inviteSeq, inviteWritten; char inviteKey[8];
    // Steam friends hosting a co-op game (join page)
    int scanFriends; double lastFriendScan;
    struct { char name[64]; uint64_t lobby; char proto[8]; char info[200]; char pl[8]; } friends[TUN_FRIENDS_MAX];   // v43 info, pl: from the lobby data
    int nFriends;
    // v29: open games (hosts that let anyone find them), searched while the Join page is open
    int openState;         // 0 not searched yet, 1 searching, 2 have a list, 3 the search failed
    uint64_t openCall; double openAsked, lastOpenScan;
    TunOpenGame open[TUN_OPEN_MAX];
    int nOpen;
    int serial;            // counts links (the reliable-sequence probe starts again with each)
    // requests (session thread)
    int reqHost, reqJoin, reqStop, reqInvite;
} T;

// v29: the lobby data last published (HostLobbyPublish)
static struct { char list[2], sid[24], exe[24], info[200], pl[8], mods[TFC_MODS_MAX], fm[300]; int loc; double last, lastLoc; } g_pub;   // v43 pl

static int g_tl;   // phase 3: the link being dealt with (TL)
#define TL (T.k[g_tl])
static const char *AcceptRefusal(void);   // tfc_session.c: why the host can't take another player (NULL: it can)
static void TunLinkReset(TunLink *l) { memset(l, 0, sizeof *l); l->mine = l->sesSide = l->bridge = l->tt = INVALID_SOCKET; l->relayed = -1; }
static int LinkOf(uint64_t peer) { for (int i = 0; i < TUN_LINKS; i++) if (T.k[i].peer == peer && peer) return i; return -1; }
static int LinkFree(void) { for (int i = 0; i < TUN_LINKS; i++) if (!T.k[i].up && !T.k[i].peer && T.k[i].tt == INVALID_SOCKET) return i; return -1; }
static int LinksUp(void) { int n = 0; for (int i = 0; i < TUN_LINKS; i++) if (T.k[i].up) n++; return n; }
static void TunLock(void) { EnterCriticalSection(&g_tunCs); }
static void TunUnlock(void) { LeaveCriticalSection(&g_tunCs); }
// review: links up whose session socket the session thread hasn't taken yet (AcceptRefusal counts them)
static int TunPending(void)
{
    int n = 0;
    if (!g_tunInit) return 0;
    TunLock(); for (int i = 0; i < TUN_LINKS; i++) if (T.k[i].up && T.k[i].sesReady) n++; TunUnlock();
    return n;
}

static double NowMs(void)
{
    static LARGE_INTEGER f; LARGE_INTEGER c;
    if (!f.QuadPart) QueryPerformanceFrequency(&f);
    QueryPerformanceCounter(&c);
    return (double)c.QuadPart * 1000.0 / (double)f.QuadPart;
}
static unsigned TunRand(void) { static unsigned s = 0x2545F491; s ^= s << 13; s ^= s >> 17; s ^= s << 5; return s; }

static int TestLinkWanted(void) { return FlagFile("tfcoop_testlink.txt"); }

static void SimLoad(void)
{
    T.lag = T.jitter = T.loss = 0;
    char path[MAX_PATH], *t = NULL; DWORD n = 0;
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\tfcoop_netsim.txt", g_savedGames);
    if (!ReadWholeFile(path, &t, &n)) return;
    const char *p;
    if ((p = strstr(t, "lag="))) T.lag = atoi(p + 4);
    if ((p = strstr(t, "jitter="))) T.jitter = atoi(p + 7);
    if ((p = strstr(t, "loss="))) T.loss = atoi(p + 5);
    free(t);
    if (T.lag < 0 || T.lag > 2000) T.lag = 0;
    if (T.jitter < 0 || T.jitter > 1000) T.jitter = 0;
    if (T.loss < 0 || T.loss > 50) T.loss = 0;
    Log("tunnel: network simulation: %d ms lag, %d ms jitter, %d%% loss (sending side)", T.lag, T.jitter, T.loss);
}

// --- sockets ---------------------------------------------------------------------------------------------
static void NonBlocking(SOCKET s) { u_long nb = 1; ioctlsocket(s, FIONBIO, &nb); }
static void CloseSock(SOCKET *s) { if (*s != INVALID_SOCKET) { closesocket(*s); *s = INVALID_SOCKET; } }

static void TestTcpOpts(SOCKET s)   // blocking (frames are written whole), no Nagle, big buffers
{
    u_long nb = 0; ioctlsocket(s, FIONBIO, &nb);
    BOOL nd = TRUE; setsockopt(s, IPPROTO_TCP, TCP_NODELAY, (const char *)&nd, sizeof nd);
    int big = 4 << 20;
    setsockopt(s, SOL_SOCKET, SO_SNDBUF, (const char *)&big, sizeof big);
    setsockopt(s, SOL_SOCKET, SO_RCVBUF, (const char *)&big, sizeof big);
}

static int MakePair(SOCKET *mine, SOCKET *theirs)   // a connected loopback TCP pair
{
    SOCKET l = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP), a = INVALID_SOCKET, b = INVALID_SOCKET;
    struct sockaddr_in addr = {0}; int al = sizeof addr;
    addr.sin_family = AF_INET; addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (l == INVALID_SOCKET || bind(l, (struct sockaddr *)&addr, sizeof addr) || listen(l, 1) || getsockname(l, (struct sockaddr *)&addr, &al)) goto fail;
    b = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (b == INVALID_SOCKET || connect(b, (struct sockaddr *)&addr, sizeof addr)) goto fail;
    a = accept(l, NULL, NULL);
    if (a == INVALID_SOCKET) goto fail;
    closesocket(l);
    BOOL nd = TRUE;
    setsockopt(a, IPPROTO_TCP, TCP_NODELAY, (const char *)&nd, sizeof nd);
    setsockopt(b, IPPROTO_TCP, TCP_NODELAY, (const char *)&nd, sizeof nd);
    NonBlocking(a);
    *mine = a; *theirs = b;
    return 1;
fail:
    Log("tunnel: socket pair failed (%d)", WSAGetLastError());
    CloseSock(&l); CloseSock(&a); CloseSock(&b);
    return 0;
}

static int MakeBridge(void)   // loopback UDP for the game's traffic
{
    SOCKET u = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    struct sockaddr_in a = {0}; int al = sizeof a;
    a.sin_family = AF_INET; a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (u == INVALID_SOCKET || bind(u, (struct sockaddr *)&a, sizeof a) || getsockname(u, (struct sockaddr *)&a, &al)) {
        Log("tunnel: bridge socket failed (%d)", WSAGetLastError());
        CloseSock(&u); return 0;
    }
    int big = 1 << 20;
    setsockopt(u, SOL_SOCKET, SO_RCVBUF, (const char *)&big, sizeof big);
    setsockopt(u, SOL_SOCKET, SO_SNDBUF, (const char *)&big, sizeof big);
    // a game socket that went away must not stop the bridge (ICMP port unreachable -> WSAECONNRESET on recv)
    BOOL off = FALSE; DWORD ret = 0;
    WSAIoctl(u, _WSAIOW(IOC_VENDOR, 12), &off, sizeof off, NULL, 0, &ret, NULL, NULL);   // SIO_UDP_CONNRESET
    NonBlocking(u);
    TL.bridge = u; TL.bridgePort = ntohs(a.sin_port);
    TL.haveGame = 0;
    if (T.role == 1) {   // host: the game listens on its UDP port
        memset(&TL.game, 0, sizeof TL.game);
        TL.game.sin_family = AF_INET; TL.game.sin_port = htons(TFC_PORT); TL.game.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        TL.haveGame = 1;
    }
    Log("tunnel: game bridge on 127.0.0.1:%u", TL.bridgePort);
    return 1;
}

// --- the link: raw send / delay queue ------------------------------------------------------------------------
static int TestSendFrame(int ch, const void *p, int len)   // TCP: [ch][len][data]
{
    if (TL.tt == INVALID_SOCKET) return -1;
    char head[5]; head[0] = (char)ch; memcpy(head + 1, &len, 4);
    // the test link's TCP socket is blocking (loopback; the receiver always drains it)
    if (send(TL.tt, head, 5, 0) != 5) return -1;
    for (const char *q = (const char *)p; len > 0; ) { int k = send(TL.tt, q, len, 0); if (k <= 0) return -1; q += k; len -= k; }
    return 1;
}

static int RawSend(int ch, const void *p, int len)   // 1 sent, 0 try again later, -1 dropped
{
    if (T.kind == TK_STEAM) {
        TunIdent id; IdentOf(&id, TL.peer);
        // unreliable (0) / reliable (1-2), no Nagle. No AutoRestartBrokenSession: a restarted session would have
        // lost reliable bytes in flight and the control stream's framing with them - a broken session is a link down
        int flags = ch == 0 ? 1 : (8 | 1);
        int r;
        __try { r = ST.Send(ST.nm, &id, p, (unsigned)len, flags, ch); } __except (EXCEPTION_EXECUTE_HANDLER) { r = -1; }
        if (r == 1) return 1;
        if (r == 25) return 0;   // k_EResultLimitExceeded: Steam's send buffer is full
        if (r == 3 && TL.up) TL.broken = 1;   // k_EResultNoConnection: the session is gone
        static double lastLog; double now = NowMs();
        if (now - lastLog > 2000) { lastLog = now; Log("tunnel: Steam send on channel %d failed (result %d)", ch, r); }
        return ch == 0 ? -1 : 0;
    }
    if (T.kind == TK_TEST) {
        if (ch == 0) {
            if (!TL.haveTuPeer || T.tu == INVALID_SOCKET) return -1;
            char buf[65536 + 1];
            if (len > 65536) return -1;
            buf[0] = 0; memcpy(buf + 1, p, (size_t)len);
            sendto(T.tu, buf, len + 1, 0, (struct sockaddr *)&TL.tuPeer, sizeof TL.tuPeer);
            return 1;
        }
        return TestSendFrame(ch, p, len);
    }
    return -1;
}

static void QueueFree(void)
{
    for (int q = 0; q < 2; q++) {
        while (TL.qh[q]) { TunItem *n = TL.qh[q]->next; free(TL.qh[q]); TL.qh[q] = n; }
        TL.qt[q] = NULL; TL.qLastDue[q] = 0;
    }
    TL.qBytes = 0;
}

// Simulation: unreliable packets are dropped at the loss rate; a "lost" reliable one arrives late, as when it
// is sent again (two trips plus Steam's minimum wait), holding back the ones behind it.
static void LinkSend(int ch, const void *p, int len)
{
    int q = ch != 0;
    double extra = 0;
    if (ch == 0) TL.txGame++;
    else if (ch == 1) TL.txCtl++;
    if (T.loss > 0 && (int)(TunRand() % 1000) < T.loss * 10) {
        TL.simDropped++;
        if (ch == 0) return;
        extra = 2.0 * T.lag + 100.0;
    }
    if (!T.lag && !T.jitter && !extra && !TL.qh[q]) {
        int r = RawSend(ch, p, len);
        if (r != 0 || ch == 0) return;   // sent, or an unreliable packet that couldn't go
    }
    TunItem *it = (TunItem *)malloc(sizeof *it + (size_t)len);
    if (!it) return;
    double due = NowMs() + T.lag + extra + (T.jitter ? (double)(TunRand() % (unsigned)(T.jitter + 1)) : 0.0);
    if (due < TL.qLastDue[q]) due = TL.qLastDue[q];   // in order: jitter only ever adds delay
    TL.qLastDue[q] = due;
    it->next = NULL; it->due = due; it->ch = ch; it->len = len; memcpy(it->data, p, (size_t)len);
    if (TL.qt[q]) TL.qt[q]->next = it; else TL.qh[q] = it;
    TL.qt[q] = it;
    if (q) TL.qBytes += (size_t)len;
}

static void QueuePump(void)
{
    double now = NowMs();
    for (int q = 0; q < 2; q++) {
        while (TL.qh[q] && TL.qh[q]->due <= now) {
            TunItem *it = TL.qh[q];
            int r = RawSend(it->ch, it->data, it->len);
            if (r == 0 && q) break;   // reliable: wait for room
            TL.qh[q] = it->next; if (!TL.qh[q]) TL.qt[q] = NULL;
            if (q) TL.qBytes -= (size_t)it->len;
            free(it);
        }
    }
}

static void QueueFlushNow(void)   // v19: on stop: whatever the simulation still holds goes now
{
    for (int q = 0; q < 2; q++) {
        while (TL.qh[q]) {
            TunItem *it = TL.qh[q];
            RawSend(it->ch, it->data, it->len);
            TL.qh[q] = it->next; if (!TL.qh[q]) TL.qt[q] = NULL;
            if (q) TL.qBytes -= (size_t)it->len;
            free(it);
        }
    }
}

static void LinkText(const char *t) { LinkSend(2, t, (int)strlen(t)); }
static void RawText(uint64_t to, const char *t)   // past the simulation queue (BUSY to a stranger, BYE before teardown)
{
    int li = LinkOf(to), sv = g_tl;
    if (T.kind == TK_TEST) {   // only over a test connection we have (a stranger there can't be told)
        if (li >= 0) { g_tl = li; TestSendFrame(2, t, (int)strlen(t)); g_tl = sv; }
        return;
    }
    if (T.kind != TK_STEAM) return;
    TunIdent id; IdentOf(&id, to);
    __try { ST.Send(ST.nm, &id, t, (unsigned)strlen(t), 8 | 1, 2); } __except (EXCEPTION_EXECUTE_HANDLER) { }
}

// --- link up / down --------------------------------------------------------------------------------------
static void OutFree(void) { free(TL.out); TL.out = NULL; TL.outLen = TL.outCap = 0; }

static void LinkDown(const char *why, int tellPeer)   // tunnel thread
{
    // v19: control bytes already here for the session (the partner's own BYE among them) go to it before the
    // socket closes: the partner's leave then reads "X left." instead of a lost connection
    if (TL.mine != INVALID_SOCKET && TL.outLen) {
        int k = send(TL.mine, TL.out, (int)(TL.outLen > 65536 ? 65536 : TL.outLen), 0);
        if (k > 0) Log("tunnel: %d control bytes handed to the session before closing", k);
    }
    if (tellPeer && TL.peer) {
        QueueFlushNow();
        if (T.kind == TK_STEAM) Sleep(150);   // v19: channels aren't ordered: our last control bytes (channel 1) first
        RawText(TL.peer, "BYE");
        if (T.kind == TK_STEAM) Sleep(150);   // v19: closing the session at once can drop what is still queued
    }
    if (TL.up || TL.peer) Log("tunnel: link down (%s); sent %lu game / %lu control, got %lu/%lu, simulated losses %lu",
                             why, TL.txGame, TL.txCtl, TL.rxGame, TL.rxCtl, TL.simDropped);
    if (T.kind == TK_STEAM && TL.peer && ST.ok) {
        TunIdent id; IdentOf(&id, TL.peer);
        __try { ST.CloseSess(ST.nm, &id); } __except (EXCEPTION_EXECUTE_HANDLER) { }
    }
    CloseSock(&TL.mine); OutFree();
    QueueFree();
    CloseSock(&TL.bridge); CloseSock(&TL.tt); free(TL.tin);
    TunLock();
    if (TL.sesReady) CloseSock(&TL.sesSide);   // never handed over
    TunLinkReset(&TL);   // phase 3: the slot is free for the next player
    TunUnlock();
    if (T.kind == TK_TEST && T.role == 2) CloseSock(&T.tu);
}

static int LinkUp(uint64_t peer)   // both sides: a player is there -> socket pair + bridge (phase 3: in its own slot, g_tl)
{
    int li = LinkOf(peer);   // the host's test link: its TCP connection already has the slot
    if (li < 0) li = (T.role == 2) ? 0 : LinkFree();
    if (li < 0) { Log("tunnel: no free link for %llu", (unsigned long long)peer); return 0; }
    g_tl = li;
    SOCKET mine, theirs;
    if (!MakePair(&mine, &theirs)) return 0;
    if (!MakeBridge()) { closesocket(mine); closesocket(theirs); return 0; }
    SimLoad();
    TL.mine = mine; TL.lastRx = NowMs(); T.serial++;
    InterlockedExchange(&g_tunDownWhy, 0);
    TunLock();
    TL.up = 1; TL.peer = peer; TL.sesSide = theirs; TL.sesReady = 1; TL.relayed = -1;
    TunUnlock();
    Log("tunnel: link up with %llu (%s)", (unsigned long long)peer, T.kind == TK_STEAM ? "Steam" : "test link");
    return 1;
}

static void Fail(const char *fmt, ...)   // client join failed
{
    va_list ap; va_start(ap, fmt);
    TunLock(); _vsnprintf_s(T.why, sizeof T.why, _TRUNCATE, fmt, ap); T.joinState = 4; TunUnlock();
    va_end(ap);
    Log("tunnel: join failed: %s", T.why);
}
static void Step(const char *t) { TunLock(); strncpy_s(T.step, sizeof T.step, t, _TRUNCATE); TunUnlock(); }

// --- host ------------------------------------------------------------------------------------------------
// v40: a lobby creation we stopped waiting for (15 s give-up, or Leave while Steam was still making it): if Steam
// makes it after all, we would sit in it for the rest of the run. Kept for 2 minutes, then forgotten.
static void LateLobbyPoll(void)
{
    if (!T.lateCall || !ST.ok) return;
    unsigned char failed = 0, done = 0;
    struct { int result; int pad; uint64_t lobby; } r = {0};   // LobbyCreated_t (513)
    __try {
        done = ST.CallDone(ST.ut, T.lateCall, &failed);
        if (done && !failed) done = ST.CallResult(ST.ut, T.lateCall, &r, sizeof r, 513, &failed) ? 1 : 0;
    } __except (EXCEPTION_EXECUTE_HANDLER) { failed = 1; done = 1; }
    if (done) {
        if (!failed && r.result == 1 && r.lobby) {
            __try { ST.LeaveLobby(ST.mm, r.lobby); } __except (EXCEPTION_EXECUTE_HANDLER) { }
            Log("tunnel: Steam made the lobby we gave up on (%llu) - left it", (unsigned long long)r.lobby);
        }
        T.lateCall = 0;
    } else if (NowMs() - T.lateSince > 120000) T.lateCall = 0;
}

static void HostStop(void)
{
    // review: every player's last control bytes, one wait, every BYE, one wait (LinkDown waited 300 ms per link, and
    // tfcoop_quit gives the leave about 1.2 s)
    int any = 0;
    for (g_tl = 0; g_tl < TUN_LINKS; g_tl++) if (TL.up && TL.peer) { QueueFlushNow(); any = 1; }
    if (any && T.kind == TK_STEAM) Sleep(150);
    for (g_tl = 0; g_tl < TUN_LINKS; g_tl++) if (TL.up && TL.peer) RawText(TL.peer, "BYE");
    if (any && T.kind == TK_STEAM) Sleep(150);
    for (g_tl = 0; g_tl < TUN_LINKS; g_tl++) if (TL.up || TL.peer || TL.tt != INVALID_SOCKET) LinkDown("host stopped", 0);
    g_tl = 0;
    if (T.kind == TK_STEAM && ST.ok) {
        __try {
            if (T.lobby) ST.LeaveLobby(ST.mm, T.lobby);
            if (ST.fr) ST.ClearRP(ST.fr);
        } __except (EXCEPTION_EXECUTE_HANDLER) { }
        if (T.lobbyState == 1 && T.lobbyCall) { T.lateCall = T.lobbyCall; T.lateSince = NowMs(); }   // v40
    }
    CloseSock(&T.tl); CloseSock(&T.tu);
    TunLock(); T.lobby = 0; T.lobbyCall = 0; T.lobbyState = 0; T.code[0] = 0; T.nSessReq = 0; TunUnlock();
    memset(T.keyFail, 0, sizeof T.keyFail);
}

static void HostStart(void)
{
    if (TestLinkWanted()) {
        T.kind = TK_TEST;
        SOCKET l = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP), u = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        struct sockaddr_in a = {0};
        a.sin_family = AF_INET; a.sin_port = htons(TUN_TEST_PORT); a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        BOOL excl = TRUE;
        setsockopt(l, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, (const char *)&excl, sizeof excl);
        if (l == INVALID_SOCKET || u == INVALID_SOCKET || bind(l, (struct sockaddr *)&a, sizeof a) || listen(l, 2) || bind(u, (struct sockaddr *)&a, sizeof a)) {
            Log("tunnel: test link can't listen on %d (%d)", TUN_TEST_PORT, WSAGetLastError());
            CloseSock(&l); CloseSock(&u);
            TunLock(); T.lobbyState = 3; TunUnlock();
            return;
        }
        NonBlocking(l); NonBlocking(u);
        T.tl = l; T.tu = u;
        TunLock(); T.lobbyState = 2; strcpy_s(T.code, sizeof T.code, TUN_TEST_CODE); TunUnlock();
        Log("tunnel: test link host on 127.0.0.1:%d, code %s", TUN_TEST_PORT, TUN_TEST_CODE);
        return;
    }
    if (!SteamLoad()) { T.kind = TK_NONE; TunLock(); T.lobbyState = 3; TunUnlock(); Log("tunnel: Steam not available - LAN / address only"); return; }
    T.kind = TK_STEAM;
    uint64_t call = 0;
    // public: a code is joined by the lobby id, which needs a public lobby; the open games list shows it only with
    // tfc_list "1" (v29). Anyone can find it, so the key (v40) is what keeps an unlisted game to the invited.
    // v40: places to spare: a stranger sitting in the lobby (never linked) doesn't make it "full" for a friend who has
    // the code; the session's limit (maxPlayers) decides who hears BUSY.
    __try { call = ST.CreateLobby(ST.mm, 2, 8); } __except (EXCEPTION_EXECUTE_HANDLER) { call = 0; }   // phase 3: room for 3 players and a stranger or two
    TunLock(); T.lobbyCall = call; T.lobbyState = call ? 1 : 3; TunUnlock();
    T.lobbySince = NowMs();
    Log("tunnel: creating the Steam lobby (call %llu)", (unsigned long long)call);
}

static void HostLobbyPoll(void)   // Steam: the lobby's creation result
{
    if (T.lobbyState != 1) return;
    unsigned char failed = 0, done = 0;
    struct { int result; int pad; uint64_t lobby; } r = {0};   // LobbyCreated_t (513)
    __try {
        done = ST.CallDone(ST.ut, T.lobbyCall, &failed);
        if (done && !failed) done = ST.CallResult(ST.ut, T.lobbyCall, &r, sizeof r, 513, &failed) ? 1 : 0;
    } __except (EXCEPTION_EXECUTE_HANDLER) { failed = 1; done = 1; }
    if (!done) {
        if (NowMs() - T.lobbySince > 15000) {   // v19: Steam never answered
            Log("tunnel: ERROR Steam lobby not created after 15 s - giving up");
            T.lateCall = T.lobbyCall; T.lateSince = NowMs();   // v40: left if it comes after all
            TunLock(); T.lobbyState = 3; TunUnlock();
            SesLock(); if (!S.peer) SesSet(NULL, "Steam didn't set up the game, so there is no code this time. Joining by address still works; click Leave and Host again to retry Steam."); SesUnlock();
        }
        return;
    }
    if (failed || r.result != 1 || !r.lobby) {
        Log("tunnel: ERROR Steam lobby not created (result %d, failed %d)", r.result, failed);
        TunLock(); T.lobbyState = 3; TunUnlock();
        // v19: the page said nothing about it (the Invite button just never came)
        SesLock(); if (!S.peer) SesSet(NULL, "Steam couldn't set up the game (result %d), so there is no code this time. Joining by address still works; click Leave and Host again to retry Steam.", r.result); SesUnlock();
        return;
    }
    char code[24], proto[8], conn[64], name[64], key[8];
    SesLock(); strcpy_s(name, sizeof name, S.myName); strcpy_s(key, sizeof key, S.hostKey); SesUnlock();
    CodeFromLobby(r.lobby, key, code, sizeof code);
    _snprintf_s(proto, sizeof proto, _TRUNCATE, "%d", TFC_PROTO);
    // v40: no key here: rich presence can be read by anyone in the lobby. Friends join without it (TunKeyOk).
    _snprintf_s(conn, sizeof conn, _TRUNCATE, "+connect_lobby %llu", (unsigned long long)r.lobby);
    __try {
        ST.SetLobbyData(ST.mm, r.lobby, "tfcoop", proto);
        ST.SetLobbyData(ST.mm, r.lobby, "host", name);
        if (StFriends()) {
            ST.SetRP(ST.fr, "connect", conn);        // friends list "Join Game" -> +connect_lobby
            ST.SetRP(ST.fr, "status", "Hosting a co-op game");
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { }
    TunLock(); T.lobby = r.lobby; T.lobbyState = 2; strcpy_s(T.code, sizeof T.code, code); TunUnlock();
    memset(&g_pub, 0, sizeof g_pub);   // v29: everything else is published by HostLobbyPublish
    Log("tunnel: Steam lobby %llu ready, code %s", (unsigned long long)r.lobby, code);
}

// v29: what the open games list shows about this game, kept in the lobby's data (tunnel thread, once a second).
// Keys: tfc_list "1" = listed (the search asks for it), sid (owner), exe (game build), mods (name:bytes,...,
// compared as the handshake does), fm (the campaign, as the hello says it; absent = the original one), info (what
// is being played), loc (Steam ping location, for an estimate).
// A game is listed only while the host's setting says so and nobody is connected; tfc_list goes last, so a
// search never finds a listed game with half its data.
static void PubSet(const char *key, char *have, size_t n, const char *want)
{
    if (!strcmp(have, want)) return;
    unsigned char ok = 0;
    __try { ok = ST.SetLobbyData(ST.mm, T.lobby, key, want); } __except (EXCEPTION_EXECUTE_HANDLER) { ok = 0; }
    if (ok) strncpy_s(have, n, want, _TRUNCATE);
}
static void HostLobbyPublish(void)
{
    if (T.role != 1 || T.kind != TK_STEAM || T.lobbyState != 2 || !T.lobby) return;
    double now = NowMs();
    if (now - g_pub.last < 1000) return;
    g_pub.last = now;
    static char mods[TFC_MODS_MAX];
    char info[200], exe[24], sid[24], fm[300], pl[8];
    int listed;
    SesLock();
    listed = strcmp(S.listing, "listed") == 0;   // review: while there is room (it went once anyone was linked)
    strcpy_s(info, sizeof info, S.info);
    strcpy_s(pl, sizeof pl, S.pl);   // v43: how full (WriteState keeps it)
    strcpy_s(mods, sizeof mods, S.modsMine);
    SesUnlock();
    listed = listed && AcceptRefusal() == NULL;
    ExeStamp(exe, sizeof exe);
    FmField(fm, sizeof fm);   // campaign check: read each time (it can change while we host)
    _snprintf_s(sid, sizeof sid, _TRUNCATE, "%llu", (unsigned long long)ST.me);
    PubSet("sid", g_pub.sid, sizeof g_pub.sid, sid);
    PubSet("exe", g_pub.exe, sizeof g_pub.exe, exe);
    PubSet("mods", g_pub.mods, sizeof g_pub.mods, mods);
    PubSet("fm", g_pub.fm, sizeof g_pub.fm, fm);
    PubSet("info", g_pub.info, sizeof g_pub.info, info);
    PubSet("pl", g_pub.pl, sizeof g_pub.pl, pl);
    if (!g_pub.loc && ST.havePing && now - g_pub.lastLoc > 2000) {   // Steam needs a few seconds to measure it
        g_pub.lastLoc = now;
        unsigned char loc[512]; char s[1024] = "";   // SteamNetworkPingLocation_t; k_cchMaxSteamNetworkingPingLocationString
        __try { if (ST.PingLoc(ST.nu, loc) >= 0) { ST.PingLocStr(ST.nu, loc, s, (int)sizeof s); if (s[0] && ST.SetLobbyData(ST.mm, T.lobby, "loc", s)) g_pub.loc = 1; } }
        __except (EXCEPTION_EXECUTE_HANDLER) { g_pub.loc = 1; }
    }
    char want[2] = { listed ? '1' : '0', 0 };
    if (strcmp(g_pub.list, want)) {
        PubSet("tfc_list", g_pub.list, sizeof g_pub.list, want);
        Log("tunnel: game %s the open games list", listed ? "shown in" : "not in");
    }
}

static int IsLobbyMember(uint64_t who)
{
    if (!T.lobby) return 0;
    int n = 0, hit = 0;
    __try {
        n = ST.NumMembers(ST.mm, T.lobby);
        for (int i = 0; i < n && i < 8; i++) if (ST.MemberAt(ST.mm, T.lobby, i) == who) hit = 1;
    } __except (EXCEPTION_EXECUTE_HANDLER) { hit = 0; }
    return hit;
}

// v40: may this HELLO link? The test link (one PC) needs no key; a listed game is open to anyone; a Steam friend of
// the host comes in without one (invites and "Join Game" from the friends list); anyone else needs the code's key.
static int TunKeyOk(uint64_t from, const char *key)
{
    if (T.kind == TK_TEST) return 1;
    char mine[8]; int listed;
    SesLock(); strcpy_s(mine, sizeof mine, S.hostKey); listed = strcmp(S.listing, "listed") == 0; SesUnlock();
    if (listed) return 1;
    if (mine[0] && key[0] && strcmp(mine, key) == 0) return 1;
    int rel = 0;
    __try { rel = (ST.ok && StFriends()) ? ST.FriendRel(ST.fr, from) : 0; } __except (EXCEPTION_EXECUTE_HANDLER) { rel = 0; }
    return rel == 3;   // k_EFriendRelationshipFriend
}
// v58 (plugins, tfc_plugget.c): a client's host is on this player's Steam friends list, as Steam says (the test link counts
// as one). 0 for anyone else, and for an address join (no Steam identity there: the caller checks S.via too).
static int TunHostFriend(void)
{
    if (T.kind == TK_TEST) return 1;
    if (T.kind != TK_STEAM || !T.k[0].peer) return 0;
    int rel = 0;
    __try { rel = (ST.ok && StFriends()) ? ST.FriendRel(ST.fr, T.k[0].peer) : 0; } __except (EXCEPTION_EXECUTE_HANDLER) { rel = 0; }
    return rel == 3;   // k_EFriendRelationshipFriend
}
// v40: a sender whose key was wrong gets no answer for a second (one guess a second each)
static int KeyFailRecent(uint64_t from)
{
    double now = NowMs();
    for (int i = 0; i < 8; i++) if (T.keyFail[i].sid == from && now - T.keyFail[i].at < 1000) return 1;
    return 0;
}
static void KeyFailNote(uint64_t from)
{
    int at = 0;
    for (int i = 0; i < 8; i++) {
        if (T.keyFail[i].sid == from) { at = i; break; }
        if (T.keyFail[i].at < T.keyFail[at].at) at = i;
    }
    T.keyFail[at].sid = from; T.keyFail[at].at = NowMs();
}

// --- link messages (channel 2) -------------------------------------------------------------------------------
static void OnLinkText(uint64_t from, const char *t, int len)
{
    char m[64] = ""; int k = len < 63 ? len : 63; if (k > 0) memcpy(m, t, (size_t)k); m[k > 0 ? k : 0] = 0;
    if (T.role == 1) {
        if (strncmp(m, "HELLO", 5) == 0) {
            int li = LinkOf(from);
            if (li >= 0 && T.k[li].up) { g_tl = li; LinkText("WELCOME"); return; }   // a repeated hello
            // phase 3: as many as the session takes (maxPlayers; one joining a running mission at a time)
            if (AcceptRefusal() != NULL || (li < 0 && LinkFree() < 0)) {
                RawText(from, "BUSY");
                Log("tunnel: %llu turned away (the game is full, or another player is joining)", (unsigned long long)from);
                return;
            }
            if (T.kind == TK_STEAM && !IsLobbyMember(from)) { Log("tunnel: hello from %llu, not in our lobby - ignored", (unsigned long long)from); return; }
            if (KeyFailRecent(from)) return;
            // "HELLO <proto> <key>" (v40: zeroed and parsed by field: a bare "HELLO" read past the text)
            char proto[16] = "", keyText[24] = "", key[8];
            sscanf_s(m + 5, "%15s %23s", proto, (unsigned)sizeof proto, keyText, (unsigned)sizeof keyText);
            KeyFromText(keyText, key);
            if (!TunKeyOk(from, key)) {
                KeyFailNote(from);
                RawText(from, key[0] ? "BADKEY" : "NEEDKEY");
                Log("tunnel: hello from %llu %s - refused", (unsigned long long)from, key[0] ? "with a wrong key" : "without a key");
                SesLock(); if (!S.peer) SesSet(NULL, "Someone tried to join without the right code. Waiting for a player to join."); SesUnlock();
                return;
            }
            if (atoi(proto) != TFC_PROTO) Log("tunnel: hello from %llu with protocol %s (ours %d) - the handshake will say so", (unsigned long long)from, proto, TFC_PROTO);
            if (!LinkUp(from)) return;
            LinkText("WELCOME");
        } else if (strcmp(m, "BYE") == 0) { int li = LinkOf(from); if (li >= 0 && T.k[li].up) { g_tl = li; LinkDown("the player said bye", 0); } }
        return;
    }
    g_tl = 0;   // a client: the host's link
    if (T.role == 2 && from == TL.peer) {
        const char *host = T.hostName[0] ? T.hostName : "the host";
        if (strcmp(m, "WELCOME") == 0 && T.joinState == 2) {
            if (LinkUp(from)) { TunLock(); T.joinState = 3; TunUnlock(); }
            else Fail("Couldn't open the local connection for the game.");
        } else if (strcmp(m, "BUSY") == 0 && T.joinState == 2) Fail("That game is full, or another player is joining it. Try again in a minute.");
        else if (strcmp(m, "BADKEY") == 0 && T.joinState == 2) Fail("That code doesn't match %s's game. Check it with them.", host);
        else if (strcmp(m, "NEEDKEY") == 0 && T.joinState == 2) Fail("%s's game needs its code. Ask them for it, or for a Steam invite.", host);
        else if (strcmp(m, "BYE") == 0 && TL.up) LinkDown("host said bye", 0);
    }
}

static void OnLink(uint64_t from, int ch, const char *p, int len)
{
    if (ch == 2) { OnLinkText(from, p, len); return; }
    int li = LinkOf(from);
    if (li < 0 || !T.k[li].up) return;
    g_tl = li;
    TL.lastRx = NowMs();
    if (ch == 0) {
        TL.rxGame++;
        if (TL.haveGame && TL.bridge != INVALID_SOCKET) sendto(TL.bridge, p, len, 0, (struct sockaddr *)&TL.game, sizeof TL.game);
    } else if (ch == 1) {
        TL.rxCtl++;
        // v40: the session reads at most one 64 MB message at a time; more held here means it isn't reading
        if (TL.outLen + (size_t)len > TUN_OUT_MAX) { Log("tunnel: ERROR %zu control bytes waiting for the session - link closed", TL.outLen); LinkDown("the session stopped reading", 1); return; }
        if (TL.outLen + (size_t)len > TL.outCap) {
            size_t cap = TL.outCap ? TL.outCap : 65536;
            while (cap < TL.outLen + (size_t)len) cap *= 2;
            char *nb = (char *)realloc(TL.out, cap);
            if (!nb) { Log("tunnel: ERROR out of memory for control bytes"); LinkDown("out of memory", 1); return; }
            TL.out = nb; TL.outCap = cap;
        }
        memcpy(TL.out + TL.outLen, p, (size_t)len); TL.outLen += (size_t)len;
    }
}

static void SteamReceive(void)
{
    for (int ch = 0; ch < 3; ch++) {
        TunMsg *m[32]; int k;
        __try { k = ST.Recv(ST.nm, ch, m, 32); } __except (EXCEPTION_EXECUTE_HANDLER) { k = 0; }
        for (int i = 0; i < k; i++) {
            OnLink(m[i]->peer.type == 16 ? m[i]->peer.u.sid : 0, ch, (const char *)m[i]->data, m[i]->size);
            __try { ST.Release(m[i]); } __except (EXCEPTION_EXECUTE_HANDLER) { }
        }
    }
}

static void TestReceive(void)
{
    static char buf[65536 + 2];
    if (T.role == 1 && T.tl != INVALID_SOCKET) {   // a test client connects: it takes a slot (peer id 1000 + slot) until its HELLO
        for (;;) {   // review: every waiting connection (two at once: the second's UDP hello was dropped)
            int li = LinkFree();
            SOCKET c = (li >= 0) ? accept(T.tl, NULL, NULL) : INVALID_SOCKET;
            if (c == INVALID_SOCKET) break;
            TestTcpOpts(c); T.k[li].tt = c; T.k[li].peer = 1000 + (uint64_t)li;
            Log("tunnel: test link client connected (slot %d)", li);
        }
    }
    if (T.tu != INVALID_SOCKET) {
        for (int n = 0; n < 256; n++) {
            struct sockaddr_in from; int fl = sizeof from;
            int k = recvfrom(T.tu, buf, sizeof buf, 0, (struct sockaddr *)&from, &fl);
            if (k <= 0) break;
            if (T.role == 2) { if (buf[0] == 0 && k > 1) OnLink(1, 0, buf + 1, k - 1); continue; }
            if (buf[0] == 1 && k >= 3) {   // a client's hello datagram: its TCP port, so this address is that link's
                unsigned short tp; memcpy(&tp, buf + 1, 2);
                for (int i = 0; i < TUN_LINKS; i++) {
                    struct sockaddr_in a; int al = sizeof a;
                    if (T.k[i].tt != INVALID_SOCKET && !getpeername(T.k[i].tt, (struct sockaddr *)&a, &al) && a.sin_port == tp) { T.k[i].tuPeer = from; T.k[i].haveTuPeer = 1; }
                }
                continue;
            }
            if (buf[0] != 0 || k < 2) continue;
            for (int i = 0; i < TUN_LINKS; i++)
                if (T.k[i].haveTuPeer && T.k[i].tuPeer.sin_port == from.sin_port && T.k[i].tuPeer.sin_addr.s_addr == from.sin_addr.s_addr) { OnLink(T.k[i].peer, 0, buf + 1, k - 1); break; }
        }
    }
    for (int i = 0; i < TUN_LINKS; i++) {
        if (T.k[i].tt == INVALID_SOCKET) continue;
        g_tl = i;
        for (;;) {
            fd_set r; FD_ZERO(&r); FD_SET(TL.tt, &r);
            struct timeval tv = { 0, 0 };
            if (select(0, &r, NULL, NULL, &tv) <= 0) break;
            int k = recv(TL.tt, buf, sizeof buf, 0);
            if (k <= 0) {
                if (TL.up || T.role == 1) LinkDown("test link closed", 0);
                else { CloseSock(&TL.tt); if (T.role == 2 && T.joinState == 2) Fail("The test host closed the link."); }
                break;
            }
            if (TL.tinLen + (size_t)k > TL.tinCap) {
                size_t cap = TL.tinCap ? TL.tinCap : 65536;
                while (cap < TL.tinLen + (size_t)k) cap *= 2;
                char *nb = (char *)realloc(TL.tin, cap); if (!nb) return;
                TL.tin = nb; TL.tinCap = cap;
            }
            memcpy(TL.tin + TL.tinLen, buf, (size_t)k); TL.tinLen += (size_t)k;
            size_t at = 0;
            uint64_t from = TL.peer;
            while (TL.tinLen - at >= 5) {
                int len; memcpy(&len, TL.tin + at + 1, 4);
                if (len < 0 || (size_t)len > TL.tinLen - at - 5) break;
                OnLink(from, (unsigned char)TL.tin[at], TL.tin + at + 5, len);
                g_tl = i;
                if (TL.tt == INVALID_SOCKET) break;
                at += 5 + (size_t)len;
            }
            if (TL.tt == INVALID_SOCKET) break;
            if (at) { memmove(TL.tin, TL.tin + at, TL.tinLen - at); TL.tinLen -= at; }
        }
    }
}

// --- client ----------------------------------------------------------------------------------------------
// phase 3 test link: [1][our TCP port] to the host's UDP socket, so it knows which of its connections this address is
static void TestHi(void)
{
    struct sockaddr_in me; int ml = sizeof me;
    if (T.kind != TK_TEST || T.tu == INVALID_SOCKET || T.k[0].tt == INVALID_SOCKET || getsockname(T.k[0].tt, (struct sockaddr *)&me, &ml)) return;
    char hi[3]; hi[0] = 1; memcpy(hi + 1, &me.sin_port, 2);
    sendto(T.tu, hi, 3, 0, (struct sockaddr *)&T.k[0].tuPeer, sizeof T.k[0].tuPeer);
}
static void JoinStart(uint64_t lobby, const char *key)
{
    T.role = 2;
    g_tl = 0;
    TunLock(); T.why[0] = 0; T.joinState = 1; T.joinLobby = lobby; TunUnlock();
    strcpy_s(T.joinKey, sizeof T.joinKey, key); T.hostName[0] = 0;
    T.joinSince = NowMs(); T.lastHello = 0;
    if (TestLinkWanted()) {
        T.kind = TK_TEST;
        Step("Connecting over the test link...");
        SOCKET t = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP), u = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        struct sockaddr_in a = {0}, me = {0};
        a.sin_family = AF_INET; a.sin_port = htons(TUN_TEST_PORT); a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        me.sin_family = AF_INET; me.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        if (t == INVALID_SOCKET || u == INVALID_SOCKET || connect(t, (struct sockaddr *)&a, sizeof a) || bind(u, (struct sockaddr *)&me, sizeof me)) {
            CloseSock(&t); CloseSock(&u);
            Fail("No test host is listening (port %d).", TUN_TEST_PORT);
            return;
        }
        TestTcpOpts(t);
        NonBlocking(u);
        g_tl = 0;
        TL.tt = t; T.tu = u; TL.tuPeer = a; TL.haveTuPeer = 1;
        TestHi();   // the host learns our UDP address (again with every HELLO)
        TL.peer = 1;
        TunLock(); T.joinState = 2; TunUnlock();
        return;
    }
    if (!SteamLoad()) { Fail("Steam isn't running, so codes and invites can't work. Use the host's address instead."); return; }
    T.kind = TK_STEAM;
    Step("Finding the game on Steam...");
    uint64_t call = 0;
    __try { call = ST.JoinLobby(ST.mm, lobby); } __except (EXCEPTION_EXECUTE_HANDLER) { call = 0; }
    if (!call) { Fail("Steam didn't accept the request to join."); return; }
    T.joinCall = call;
    Log("tunnel: joining lobby %llu (call %llu)", (unsigned long long)lobby, (unsigned long long)call);
}

static void JoinPoll(void)
{
    if (T.joinState == 1 && T.kind == TK_STEAM) {
        unsigned char failed = 0, done = 0;
        struct { uint64_t lobby; unsigned perms; unsigned char locked; unsigned char pad[3]; unsigned response; unsigned pad2; } r = {0};   // LobbyEnter_t (504)
        __try {
            done = ST.CallDone(ST.ut, T.joinCall, &failed);
            if (done && !failed) done = ST.CallResult(ST.ut, T.joinCall, &r, sizeof r, 504, &failed) ? 1 : 0;
        } __except (EXCEPTION_EXECUTE_HANDLER) { failed = 1; done = 1; }
        if (!done) {
            if (NowMs() - T.joinSince > 15000) Fail("Steam didn't answer. Check that Steam is online.");
            return;
        }
        if (failed || r.response != 1) {
            Log("tunnel: lobby enter response %u (failed %d)", r.response, failed);
            // EChatRoomEnterResponse; v21: the ones a player can do something about get their own line
            Fail(r.response == 2 ? "No game with that code. Codes change every time the host clicks Host: check it with them."
                 : r.response == 4 ? "That game is full."
                 : r.response == 3 || r.response == 6 ? "Steam doesn't let you join that game."
                 : r.response == 7 ? "Steam doesn't let limited accounts join games this way. Join by address instead."
                 : r.response == 10 ? "Steam won't let you join: the host has blocked you."
                 : r.response == 11 ? "Steam won't let you join while you have the host blocked. Unblock them in Steam first."
                 : r.response >= 12 && r.response <= 15 ? "Steam is turning away joins for the moment. Wait a minute and try again."
                 : r.response == 5 ? "Steam had a problem joining that game. Try again in a moment."
                 : "Steam couldn't join that game (code %u).", r.response);
            return;
        }
        uint64_t owner = 0; char proto[16] = "", host[64] = "";
        __try {
            owner = ST.GetLobbyOwner(ST.mm, T.joinLobby);
            const char *v = ST.GetLobbyData(ST.mm, T.joinLobby, "tfcoop"); if (v) strncpy_s(proto, sizeof proto, v, _TRUNCATE);
            v = ST.GetLobbyData(ST.mm, T.joinLobby, "host"); if (v) strncpy_s(host, sizeof host, v, _TRUNCATE);
        } __except (EXCEPTION_EXECUTE_HANDLER) { owner = 0; }
        Log("tunnel: in lobby %llu, owner %llu, tfcoop=%s host=%s", (unsigned long long)T.joinLobby, (unsigned long long)owner, proto, host);
        CleanText(host); strcpy_s(T.hostName, sizeof T.hostName, host);   // v40: for the refusal texts
        if (!proto[0]) { __try { ST.LeaveLobby(ST.mm, T.joinLobby); } __except (EXCEPTION_EXECUTE_HANDLER) { } Fail("That code isn't a Taffer's Co-op game."); return; }
        if (atoi(proto) != TFC_PROTO) { __try { ST.LeaveLobby(ST.mm, T.joinLobby); } __except (EXCEPTION_EXECUTE_HANDLER) { }
                                         Fail("Different co-op versions (yours %d, the host's %s). Both players need the same tfcoop release.", TFC_PROTO, proto); return; }
        if (!owner || owner == ST.me) { __try { ST.LeaveLobby(ST.mm, T.joinLobby); } __except (EXCEPTION_EXECUTE_HANDLER) { }
                                        Fail("That's your own game: the code is shown on the host's page, for the other player."); return; }
        T.k[0].peer = owner;
        char t[120]; _snprintf_s(t, sizeof t, _TRUNCATE, "Connecting to %s through Steam...", host[0] ? host : "the host");
        Step(t);
        TunLock(); T.joinState = 2; TunUnlock();
        T.joinSince = NowMs();
    }
    if (T.joinState == 2) {
        double now = NowMs();
        if (now - T.lastHello > 500) {
            T.lastHello = now;
            char h[32]; _snprintf_s(h, sizeof h, _TRUNCATE, "HELLO %d %s", TFC_PROTO, T.joinKey[0] ? T.joinKey : "-");   // v40: the key
            g_tl = 0; TestHi();
            LinkText(h);
        }
        if (now - T.joinSince > 20000) {
            if (T.kind == TK_STEAM) { __try { ST.LeaveLobby(ST.mm, T.joinLobby); } __except (EXCEPTION_EXECUTE_HANDLER) { } }
            Fail("The host didn't answer through Steam. Ask them to check that their Co-op page still shows the code.");
        }
    }
}

static void ClientStop(void)
{
    g_tl = 0;
    if (TL.up || TL.peer || TL.tt != INVALID_SOCKET) LinkDown("left", 1);
    if (T.kind == TK_STEAM && T.joinLobby && ST.ok) { __try { ST.LeaveLobby(ST.mm, T.joinLobby); } __except (EXCEPTION_EXECUTE_HANDLER) { } }
    CloseSock(&TL.tt); CloseSock(&T.tu);
    TunLock(); T.joinState = 0; T.joinLobby = 0; T.step[0] = 0; TunUnlock();
}

// --- friends hosting (Join page) -------------------------------------------------------------------------------
static void FriendScan(void)
{
    if (!SteamLoad() || !StFriends()) return;
    int n = 0;
    struct { char name[64]; uint64_t lobby; char proto[8]; char info[200]; char pl[8]; } found[TUN_FRIENDS_MAX];
    __try {
        int count = ST.FriendCount(ST.fr, 4 /* k_EFriendFlagImmediate */);
        for (int i = 0; i < count && i < 500 && n < TUN_FRIENDS_MAX; i++) {
            uint64_t f = ST.FriendAt(ST.fr, i, 4);
            TunFriendGame g; memset(&g, 0, sizeof g);
            if (!ST.FriendGame(ST.fr, f, &g)) continue;
            if ((unsigned)(g.gameId & 0xFFFFFF) != ST.appid || !g.lobby) continue;   // in Thief and in a lobby = hosting co-op
            const char *nm = ST.FriendName(ST.fr, f);
            strncpy_s(found[n].name, sizeof found[n].name, nm ? nm : "?", _TRUNCATE); CleanText(found[n].name);
            found[n].lobby = g.lobby;
            const char *v = ST.GetLobbyData(ST.mm, g.lobby, "tfcoop");
            strncpy_s(found[n].proto, sizeof found[n].proto, v ? v : "", _TRUNCATE);
            if (!found[n].proto[0]) ST.RequestLobbyData(ST.mm, g.lobby);   // read again next scan
            v = ST.GetLobbyData(ST.mm, g.lobby, "info"); strncpy_s(found[n].info, sizeof found[n].info, v ? v : "", _TRUNCATE); CleanText(found[n].info);   // v43
            v = ST.GetLobbyData(ST.mm, g.lobby, "pl"); strncpy_s(found[n].pl, sizeof found[n].pl, v ? v : "", _TRUNCATE); CleanText(found[n].pl);
            n++;
        }
        static int logged = -1;
        if (logged != count) { logged = count; Log("tunnel: %d Steam friends, %d hosting", count, n); }
    } __except (EXCEPTION_EXECUTE_HANDLER) { n = 0; }
    TunLock();
    for (int i = 0; i < n; i++) { strcpy_s(T.friends[i].name, sizeof T.friends[i].name, found[i].name); T.friends[i].lobby = found[i].lobby; strcpy_s(T.friends[i].proto, sizeof T.friends[i].proto, found[i].proto);
                                  strcpy_s(T.friends[i].info, sizeof T.friends[i].info, found[i].info); strcpy_s(T.friends[i].pl, sizeof T.friends[i].pl, found[i].pl); }
    T.nFriends = n;
    TunUnlock();
    SesLock(); S.dirty = 1; SesUnlock();
}

// --- open games (Join page; v29) ---------------------------------------------------------------------------------
// "name:bytes,..." -> names and sizes (up to 64)
typedef struct { char name[48]; unsigned long long bytes; } TunMod;
static int ModsParse(const char *s, TunMod *out, int max)
{
    int n = 0;
    while (s && *s && n < max) {
        const char *e = strchr(s, ','), *c;
        size_t len = e ? (size_t)(e - s) : strlen(s);
        c = (const char *)memchr(s, ':', len);
        if (c) {
            size_t k = (size_t)(c - s); if (k >= sizeof out[n].name) k = sizeof out[n].name - 1;
            memcpy(out[n].name, s, k); out[n].name[k] = 0;
            out[n].bytes = _strtoui64(c + 1, NULL, 10);
            n++;
        }
        s = e ? e + 1 : NULL;
    }
    return n;
}
// up to three names, upper case like the Mods menu ("TFMAPS, TFVIS and 2 more")
static void ModNames(char *out, size_t n, const char *const *names, int count)
{
    out[0] = 0;
    for (int i = 0; i < count && i < 3; i++) {
        char up[48]; strncpy_s(up, sizeof up, names[i], _TRUNCATE); _strupr_s(up, sizeof up);
        size_t at = strlen(out);
        _snprintf_s(out + at, n - at, _TRUNCATE, "%s%s", i == 0 ? "" : (i == count - 1 && count <= 3) ? " and " : ", ", up);
    }
    if (count > 3) { size_t at = strlen(out); _snprintf_s(out + at, n - at, _TRUNCATE, " and %d more", count - 3); }
}
// Why two mod lists don't match, in a line (the handshake compares the whole text, order included)
static void ModDiff(const char *mine, const char *theirs, char *out, size_t n)
{
    static TunMod a[64], b[64];   // tunnel thread only
    const char *onlyThem[64], *onlyMe[64], *other[64];
    int na = ModsParse(mine, a, 64), nb = ModsParse(theirs, b, 64), nt = 0, nm = 0, no = 0;
    for (int i = 0; i < nb; i++) {
        int j; for (j = 0; j < na && _stricmp(a[j].name, b[i].name); j++) {}
        if (j == na) onlyThem[nt++] = b[i].name; else if (a[j].bytes != b[i].bytes) other[no++] = b[i].name;
    }
    for (int i = 0; i < na; i++) {
        int j; for (j = 0; j < nb && _stricmp(b[j].name, a[i].name); j++) {}
        if (j == nb) onlyMe[nm++] = a[i].name;
    }
    char t[120];
    out[0] = 0;
    if (nt) { ModNames(t, sizeof t, onlyThem, nt); _snprintf_s(out, n, _TRUNCATE, "The host has %s, which you don't.", t); }
    if (nm) { size_t at = strlen(out); ModNames(t, sizeof t, onlyMe, nm); _snprintf_s(out + at, n - at, _TRUNCATE, "%sYou have %s, which the host doesn't.", at ? " " : "", t); }
    if (no) { size_t at = strlen(out); ModNames(t, sizeof t, other, no); _snprintf_s(out + at, n - at, _TRUNCATE, "%sA different version of %s.", at ? " " : "", t); }
    if (!out[0]) strcpy_s(out, n, "The same mods in a different order (Extras > Mods).");
}

static void OpenAsk(void)
{
    uint64_t call = 0;
    __try {
        ST.ListStr(ST.mm, "tfc_list", "1", 0 /* k_ELobbyComparisonEqual */);
        ST.ListDist(ST.mm, 3 /* k_ELobbyDistanceFilterWorldwide: the default only looks nearby */);
        ST.ListSlots(ST.mm, 1);
        ST.ListCount(ST.mm, 50);
        call = ST.ListRequest(ST.mm);
    } __except (EXCEPTION_EXECUTE_HANDLER) { call = 0; }
    T.openCall = call; T.openAsked = NowMs();
    TunLock(); T.openState = call ? 1 : 3; TunUnlock();
    SesLock(); S.dirty = 1; SesUnlock();
}

static void OpenResult(int count)
{
    static char mine[TFC_MODS_MAX];
    static TunOpenGame got[TUN_OPEN_MAX];
    char myExe[24], myProto[8], myFm[300];
    int n = 0;
    SesLock(); strcpy_s(mine, sizeof mine, S.modsMine); SesUnlock();
    ExeStamp(myExe, sizeof myExe);
    FmField(myFm, sizeof myFm);   // campaign check
    _snprintf_s(myProto, sizeof myProto, _TRUNCATE, "%d", TFC_PROTO);
    __try {
        for (int i = 0; i < count && n < TUN_OPEN_MAX; i++) {
            uint64_t id = ST.LobbyAt(ST.mm, i);
            if (!id) continue;
            TunOpenGame *g = &got[n];
            memset(g, 0, sizeof *g);
            g->lobby = id; g->ping = -1;
            const char *v;
            char proto[16] = "", exe[24] = "";
            v = ST.GetLobbyData(ST.mm, id, "tfcoop"); if (v) strncpy_s(proto, sizeof proto, v, _TRUNCATE);
            if (!proto[0]) continue;   // not one of ours
            v = ST.GetLobbyData(ST.mm, id, "host"); strncpy_s(g->name, sizeof g->name, v && v[0] ? v : "?", _TRUNCATE); CleanText(g->name);
            v = ST.GetLobbyData(ST.mm, id, "info"); if (v) { strncpy_s(g->info, sizeof g->info, v, _TRUNCATE); CleanText(g->info); }
            v = ST.GetLobbyData(ST.mm, id, "pl"); if (v) { strncpy_s(g->pl, sizeof g->pl, v, _TRUNCATE); CleanText(g->pl); }   // v43
            v = ST.GetLobbyData(ST.mm, id, "sid"); g->own = v && _strtoui64(v, NULL, 10) == ST.me;
            v = ST.GetLobbyData(ST.mm, id, "exe"); if (v) strncpy_s(exe, sizeof exe, v, _TRUNCATE);
            if (ST.havePing) {
                v = ST.GetLobbyData(ST.mm, id, "loc");
                unsigned char loc[512];
                if (v && v[0] && ST.PingLocParse(ST.nu, v, loc)) { int ms = ST.PingEst(ST.nu, loc); g->ping = ms >= 0 ? ms : -1; }
            }
            if (g->own) strcpy_s(g->why, sizeof g->why, "Your own game: this Steam account is hosting it.");
            else if (strcmp(proto, myProto)) _snprintf_s(g->why, sizeof g->why, _TRUNCATE, "A different co-op version (the host's %s, yours %s). Both players need the same tfcoop release.", proto, myProto);
            else if (strcmp(exe, myExe)) strcpy_s(g->why, sizeof g->why, "A different game version. Both players need the same Thief update.");
            else {   // campaign check: a game on another campaign stays joinable when the mods match, since joining
                     // offers the download, the Workshop subscription or the load that fixes it
                v = ST.GetLobbyData(ST.mm, id, "mods");
                if (!v || strcmp(v, mine)) ModDiff(mine, v ? v : "", g->why, sizeof g->why);
            }
            {
                char fm[300], scratch[400];
                v = ST.GetLobbyData(ST.mm, id, "fm"); strncpy_s(fm, sizeof fm, v ? v : "", _TRUNCATE); CleanText(fm);
                FmShort(fm, g->camp, sizeof g->camp);
                g->campDiff = !FmSame(myFm, fm, scratch, sizeof scratch);
            }
            n++;
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("tunnel: reading the open games faulted"); }
    TunLock(); memcpy(T.open, got, sizeof(TunOpenGame) * (size_t)n); T.nOpen = n; T.openState = 2; TunUnlock();
    static int logged = -1;
    if (logged != n) { logged = n; Log("tunnel: open games search: %d found (%d matched)", n, count); }
    SesLock(); S.dirty = 1; SesUnlock();
}

static void OpenScan(void)   // tunnel thread, while the Join page searches
{
    if (!SteamLoad() || !ST.haveList) return;
    double now = NowMs();
    if (T.openState == 1) {
        unsigned char failed = 0, done = 0;
        struct { unsigned matching; } r = {0};   // LobbyMatchList_t (510)
        __try {
            done = ST.CallDone(ST.ut, T.openCall, &failed);
            if (done && !failed) done = ST.CallResult(ST.ut, T.openCall, &r, sizeof r, 510, &failed) ? 1 : 0;
        } __except (EXCEPTION_EXECUTE_HANDLER) { failed = 1; done = 1; }
        if (!done) {
            if (now - T.openAsked > 15000) { Log("tunnel: open games search: no answer from Steam"); TunLock(); T.openState = 3; TunUnlock(); SesLock(); S.dirty = 1; SesUnlock(); }
            return;
        }
        if (failed) { Log("tunnel: open games search failed"); TunLock(); T.openState = 3; TunUnlock(); SesLock(); S.dirty = 1; SesUnlock(); return; }
        OpenResult((int)r.matching);
        return;
    }
    if (now - T.lastOpenScan < TUN_OPEN_EVERY) return;
    T.lastOpenScan = now;
    OpenAsk();
}

// --- invites (Steam callbacks run on the game thread) ---------------------------------------------------------
static void InviteFileWrite(void)   // tfengine\tfcoop\invite.lua, read by the main menu (tunnel thread)
{
    int seq; uint64_t lobby; char key[8];
    TunLock(); seq = T.inviteSeq; lobby = T.inviteLobby; strcpy_s(key, sizeof key, T.inviteKey); T.inviteWritten = seq; TunUnlock();
    char body[140];   // v40: "steam:<lobby> <key>" (tfcoop_join takes the key as its second word)
    _snprintf_s(body, sizeof body, _TRUNCATE, "tfc_invite = { seq = %d, pid = %lu, lobby = \"steam:%llu%s%s\" }\n", seq, GetCurrentProcessId(), (unsigned long long)lobby,
                key[0] ? " " : "", key);
    CreateDirectoryA("tfengine", NULL); CreateDirectoryA("tfengine\\tfcoop", NULL);
    WriteWholeFile("tfengine\\tfcoop\\invite.lua", body, (DWORD)strlen(body));
    SesLock(); S.dirty = 1; SesUnlock();
}

static void TunInvite(uint64_t lobby, const char *key, const char *how)
{
    TunLock(); T.inviteLobby = lobby; strcpy_s(T.inviteKey, sizeof T.inviteKey, key); T.inviteSeq++; TunUnlock();
    Log("tunnel: Steam %s for lobby %llu (%s)", how, (unsigned long long)lobby, key[0] ? "with the key" : "no key");
}

typedef struct TunCb { void **vt; unsigned char flags; int id; int size; } TunCb;   // CCallbackBase
static void TunCbRun(TunCb *self, void *param)   // both Run() slots (MSVC orders the overloads in reverse)
{
    __try {
        if (self->id == 333) {   // GameLobbyJoinRequested_t: an invite accepted, or "Join Game" on a friend in a lobby
            uint64_t lobby; memcpy(&lobby, param, 8);
            TunInvite(lobby, "", "invite accepted");
        } else if (self->id == 337) {   // GameRichPresenceJoinRequested_t: "Join Game", or an invite with our connect string
            uint64_t lobby; char key[8], conn[257];
            memcpy(conn, (const char *)param + 8, 256); conn[256] = 0;
            if (ParseConnectLobby(conn, &lobby, key)) TunInvite(lobby, key, "Join Game / invite");
        } else if (self->id == 1251) {   // SteamNetworkingMessagesSessionRequest_t
            // v40: only queued here (the game thread); the tunnel thread checks it against the lobby (SessReqPump)
            TunIdent id; memcpy(&id, param, sizeof id);
            int queued = 0;
            TunLock();
            if (T.kind == TK_STEAM && T.role != 0 && T.nSessReq < TUN_SESSREQ_MAX) { T.sessReq[T.nSessReq++] = id; queued = 1; }
            TunUnlock();
            if (!queued) Log("tunnel: Steam session request from %llu ignored (not hosting or joining)", (unsigned long long)id.u.sid);
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { }
}
static int TunCbSize(TunCb *self) { return self->size; }
static void *g_tunCbVt[3] = { (void *)TunCbRun, (void *)TunCbRun, (void *)TunCbSize };
static TunCb g_tunCbs[3] = { { g_tunCbVt, 0, 333, 16 }, { g_tunCbVt, 0, 337, 264 }, { g_tunCbVt, 0, 1251, 136 } };

// v40: the lock and the socket fields, once, before anything can use them: the Steam callbacks above take the
// lock and are registered on the game thread, possibly before the session thread starts the tunnel thread
static BOOL CALLBACK TunInitCb(PINIT_ONCE once, PVOID param, PVOID *ctx)
{
    for (int i = 0; i < TUN_LINKS; i++) TunLinkReset(&T.k[i]);   // phase 3: every link slot empty
    (void)once; (void)param; (void)ctx;
    InitializeCriticalSection(&g_tunCs);
    TL.mine = TL.sesSide = TL.bridge = T.tl = T.tu = TL.tt = INVALID_SOCKET;
    TL.relayed = -1;
    return TRUE;
}
static void TunInitOnce(void) { InitOnceExecuteOnce(&g_tunOnce, TunInitCb, NULL, NULL); }

static void TunRegisterCallbacks(void)   // game thread, once
{
    TunInitOnce();   // v40: before the first callback can run
    HMODULE m = GetModuleHandleA("steam_api64.dll");
    void (*reg)(void *, int) = m ? (void (*)(void *, int))GetProcAddress(m, "SteamAPI_RegisterCallback") : NULL;
    if (!reg) { Log("tunnel: no SteamAPI_RegisterCallback - Steam invites won't arrive while the game runs"); return; }
    __try { for (int i = 0; i < 3; i++) reg(&g_tunCbs[i], g_tunCbs[i].id); } __except (EXCEPTION_EXECUTE_HANDLER) { Log("tunnel: registering Steam callbacks faulted"); return; }
    Log("tunnel: Steam callbacks registered (invites, Join Game, session requests)");
}

// --- the tunnel thread -------------------------------------------------------------------------------------
static void ControlPump(void)   // session <-> link control bytes
{
    if (!TL.up || TL.mine == INVALID_SOCKET) return;
    while (TL.outLen) {   // link -> session
        int k = send(TL.mine, TL.out, (int)(TL.outLen > 65536 ? 65536 : TL.outLen), 0);
        if (k <= 0) { if (WSAGetLastError() == WSAEWOULDBLOCK) break; LinkDown("session socket closed", 1); return; }
        memmove(TL.out, TL.out + k, TL.outLen - (size_t)k); TL.outLen -= (size_t)k;
    }
    if (!TL.outLen && TL.outCap > (1u << 20)) OutFree();   // v40: a save went through: give the memory back
    while (TL.qBytes < TUN_MAX_QUEUED) {   // session -> link
        char buf[TUN_CTL_CHUNK];
        int k = recv(TL.mine, buf, sizeof buf, 0);
        if (k == 0) { LinkDown("the session ended the connection", 1); return; }
        if (k < 0) { if (WSAGetLastError() != WSAEWOULDBLOCK) LinkDown("session socket error", 1); return; }
        LinkSend(1, buf, k);
    }
}

// The game's reliable sequence number (u16) in our outgoing game datagrams, unwrapped and logged once a minute:
// the engine may mishandle its wrap after 65536 reliable packets to one peer (static analysis), so this tells how
// long a session takes to get there. v40: test runs only (g_verbose): it parsed every datagram in every game. Packet: u16 BE (len << 4 | flags); flags & 2: u16 sseq, u16 rseq; flags & 8
// (continuation) has no channel byte; then len bytes. Reliable = flags 1 + 2 (packet builder 0x106900).
static struct { int have, serial; unsigned last; unsigned long long total; double since, lastLog; } g_rseq;
static void RelSeqCount(const unsigned char *b, int k)
{
    if (g_rseq.serial != T.serial) { memset(&g_rseq, 0, sizeof g_rseq); g_rseq.serial = T.serial; }
    for (int at = 0; at + 2 <= k; ) {
        unsigned h = ((unsigned)b[at] << 8) | b[at + 1], len = h >> 4, fl = h & 15;
        int hdr = 2 + ((fl & 2) ? 4 : 0) + ((fl & 8) ? 0 : 1);
        if (at + hdr + (int)len > k) break;
        if ((fl & 3) == 3) {
            unsigned r = ((unsigned)b[at + 4] << 8) | b[at + 5];
            if (!g_rseq.have) { g_rseq.have = 1; g_rseq.last = r; g_rseq.since = NowMs(); g_rseq.lastLog = g_rseq.since; }
            else {
                unsigned d = (r - g_rseq.last) & 0xFFFF;
                if (d > 64 && d < 0xFF00) {   // not a plausible step: show the packet (parser check), don't count it
                    static int shown;
                    if (shown++ < 12) Log("tunnel: rseq probe: odd step %u -> %u at byte %d of %d: %02X %02X %02X %02X %02X %02X %02X %02X",
                                          g_rseq.last, r, at, k, b[at], b[at + 1], b[at + 2], b[at + 3], b[at + 4], b[at + 5], at + 6 < k ? b[at + 6] : 0, at + 7 < k ? b[at + 7] : 0);
                } else if (d && d < 0x8000) { g_rseq.total += d; g_rseq.last = r; }
            }
        }
        at += hdr + (int)len;
    }
    double now = NowMs();
    if (g_rseq.have && now - g_rseq.lastLog > 60000) {
        g_rseq.lastLog = now;
        double mins = (now - g_rseq.since) / 60000.0, rate = mins > 0 ? (double)g_rseq.total / mins : 0;
        Log("tunnel: game reliable packets sent: %llu in %.1f min (%.0f/min; 65536 after %.0f min), seq now %u",
            g_rseq.total, mins, rate, rate > 0 ? 65536.0 / rate : 0.0, g_rseq.last);
    }
}

static void BridgePump(void)   // game -> link
{
    if (!TL.up || TL.bridge == INVALID_SOCKET) return;
    char buf[65536];
    for (int n = 0; n < 256; n++) {
        struct sockaddr_in from; int fl = sizeof from;
        int k = recvfrom(TL.bridge, buf, sizeof buf, 0, (struct sockaddr *)&from, &fl);
        if (k <= 0) break;
        if (T.role == 2 && (!TL.haveGame || memcmp(&from, &TL.game, sizeof from))) {   // client: the game's socket
            if (TL.haveGame) Log("tunnel: the game's UDP address changed");
            TL.game = from; TL.haveGame = 1;
        }
        if (g_verbose) RelSeqCount((const unsigned char *)buf, k);
        LinkSend(0, buf, k);
    }
}

static void RelayCheck(void)   // Steam: is the link direct or through a relay (for the page); each link once a second
{
    static double last[TUN_LINKS];
    double now = NowMs();
    if (T.kind != TK_STEAM || !TL.up || now - last[g_tl] < 1000) return;
    last[g_tl] = now;
    unsigned char info[1024];   // SteamNetConnectionInfo_t is 696 bytes
    TunIdent id; IdentOf(&id, TL.peer);
    int st = 0;
    __try { st = ST.SessInfo(ST.nm, &id, info, NULL); } __except (EXCEPTION_EXECUTE_HANDLER) { st = 0; }
    if (st == 4 || st == 5) { TL.broken = 1; return; }   // closed by the partner / problem detected locally
    if (st != 3) return;   // connected
    unsigned relay; memcpy(&relay, info + 172, 4);   // SteamNetConnectionInfo_t.m_idPOPRelay
    int r = relay != 0;
    if (r != TL.relayed) { Log("tunnel: Steam link is %s", r ? "relayed by Valve" : "direct"); TunLock(); TL.relayed = r; TunUnlock(); SesLock(); S.dirty = 1; SesUnlock(); }
}

// v40: Steam session requests the callback queued. Hosting: only from an individual account in our lobby (the
// HELLO is checked again, with the key); joining: only from the host we are joining.
static void SessReqPump(void)
{
    TunIdent q[TUN_SESSREQ_MAX]; int n;
    TunLock(); n = T.nSessReq; memcpy(q, T.sessReq, sizeof q[0] * (size_t)n); T.nSessReq = 0; TunUnlock();
    for (int i = 0; i < n; i++) {
        uint64_t sid = q[i].u.sid;
        int individual = q[i].type == 16 && ((sid >> 52) & 0xF) == 1;   // k_ESteamNetworkingIdentityType_SteamID, k_EAccountTypeIndividual
        int ok = individual && T.kind == TK_STEAM && ST.ok &&
                 ((T.role == 1 && T.lobbyState == 2 && IsLobbyMember(sid)) || (T.role == 2 && sid == T.k[0].peer));
        Log("tunnel: Steam session request from %llu: %s", (unsigned long long)sid, ok ? "accepted" : "ignored");
        if (ok) { __try { ST.Accept(ST.nm, &q[i]); } __except (EXCEPTION_EXECUTE_HANDLER) { Log("tunnel: ERROR accepting a Steam session faulted"); } }
    }
}

static DWORD WINAPI TunnelThread(LPVOID unused)
{
    (void)unused;
    // v40: a 1 ms timer only while linked (the 2 ms wait below needs it); given back when the link goes
    int hiRes = 0;
    {   // launched by Steam for an invite: "+connect_lobby <id> [+tfc_key <key>]" on the command line
        uint64_t lobby; char key[8];
        if (ParseConnectLobby(GetCommandLineA(), &lobby, key)) TunInvite(lobby, key, "command line +connect_lobby");
    }
    for (;;) {
        int host, join, stop, invite, scan; uint64_t jl; char jk[8];
        TunLock();
        host = T.reqHost; join = T.reqJoin; stop = T.reqStop; invite = T.reqInvite; jl = T.reqLobby; scan = T.scanFriends;
        strcpy_s(jk, sizeof jk, T.reqKey);
        T.reqHost = T.reqJoin = T.reqStop = T.reqInvite = 0;
        TunUnlock();
        if (stop || host || join) {
            // v19: what the session wrote last (its BYE on Leave) goes out before the link closes
            for (g_tl = 0; g_tl < TUN_LINKS; g_tl++) if (TL.up) { ControlPump(); QueueFlushNow(); }
            g_tl = 0;
            if (T.role == 1) HostStop(); else if (T.role == 2) ClientStop();
            T.role = 0; T.kind = TK_NONE;
            if (stop) InterlockedIncrement(&g_tunStops);
        }
        if (host) { T.role = 1; HostStart(); }
        if (join) JoinStart(jl, jk);
        if (invite && T.role == 1 && T.kind == TK_STEAM && T.lobby) {
            int on = 0;
            // v40: the invite carries the key in its connect string (only the invited player sees it); without that
            // export a plain lobby invite: Steam invites go to friends, who join without the key anyway
            char conn[96], key[8]; SesLock(); strcpy_s(key, sizeof key, S.hostKey); SesUnlock();
            _snprintf_s(conn, sizeof conn, _TRUNCATE, "+connect_lobby %llu +tfc_key %s", (unsigned long long)T.lobby, key);
            __try {
                on = StFriends() && ST.OverlayOn(ST.ut);
                if (on && ST.InviteConnect) ST.InviteConnect(ST.fr, conn); else if (on) ST.InviteDialog(ST.fr, T.lobby);
            } __except (EXCEPTION_EXECUTE_HANDLER) { on = 0; }
            Log("tunnel: invite dialog %s", on ? (ST.InviteConnect ? "opened" : "opened (lobby invite, no key)") : "not available (Steam overlay off)");
            if (!on) { SesLock(); SesSet(NULL, "The Steam overlay is off, so Steam can't show the invite list. Give your friend the code instead."); SesUnlock(); }
        }
        { int seq, written; TunLock(); seq = T.inviteSeq; written = T.inviteWritten; TunUnlock(); if (seq != written) InviteFileWrite(); }
        if (scan && NowMs() - T.lastFriendScan > 3000) { T.lastFriendScan = NowMs(); FriendScan(); }
        if (scan) OpenScan();   // v29
        LateLobbyPoll();   // v40
        int anyUp = LinksUp() > 0;
        if (hiRes != anyUp) { if (anyUp) timeBeginPeriod(1); else timeEndPeriod(1); hiRes = anyUp; }

        if (T.role == 0) { Sleep(50); continue; }
        if (T.kind == TK_STEAM) {
            if (T.role == 1) { HostLobbyPoll(); HostLobbyPublish(); }
            SessReqPump();   // v40
            SteamReceive();
            for (g_tl = 0; g_tl < TUN_LINKS; g_tl++) if (TL.up) RelayCheck();
            g_tl = 0;
        } else if (T.kind == TK_TEST) TestReceive();
        if (T.role == 2 && T.joinState >= 1 && T.joinState <= 2) JoinPoll();
        for (g_tl = 0; g_tl < TUN_LINKS; g_tl++) {   // phase 3: each player's link
            // review: a link still joining has queued texts too (a HELLO held by the network simulation never went)
            if (!TL.up) { if (TL.peer && (TL.qh[0] || TL.qh[1])) QueuePump(); continue; }
            if (T.role == 2 && T.kind == TK_TEST && !TL.rxGame) {   // review: until the host's game answers, our UDP hello again
                static double lastHi;
                if (NowMs() - lastHi > 500) { lastHi = NowMs(); TestHi(); }
            }
            BridgePump();
            ControlPump();
            QueuePump();
            if (TL.up && TL.broken) LinkDown("the Steam session to the player failed", 0);
            if (TL.up && NowMs() - TL.lastRx > 30000) { InterlockedExchange(&g_tunDownWhy, 1); LinkDown("nothing from the player for 30 s", 1); }
        }
        g_tl = 0;
        // wait a little: for the bridge, the session's socket or the test link. Those wake the select at once, so the
        // game's and the session's outgoing bytes never wait for the timeout; only Steam's incoming messages (polled)
        // and the simulation queue do. v40: 2 ms while linked (was 1): at most 2 ms (1 on average) on a round trip
        // that is 20+ ms over the internet, for half the wake-ups.
        fd_set r; FD_ZERO(&r);
        for (int i = 0; i < TUN_LINKS; i++) {
            if (T.k[i].bridge != INVALID_SOCKET) FD_SET(T.k[i].bridge, &r);
            if (T.k[i].mine != INVALID_SOCKET) FD_SET(T.k[i].mine, &r);
            if (T.k[i].tt != INVALID_SOCKET) FD_SET(T.k[i].tt, &r);
        }
        if (T.tu != INVALID_SOCKET) FD_SET(T.tu, &r);
        if (T.tl != INVALID_SOCKET) FD_SET(T.tl, &r);
        struct timeval tv = { 0, anyUp ? 2000 : 20000 };
        if (r.fd_count) select(0, &r, NULL, NULL, &tv); else Sleep(anyUp ? 2 : 20);
    }
#pragma warning(suppress: 4702)
    return 0;
}

static void TunStartThread(void)
{
    TunInitOnce();   // v40: the lock first; g_tunInit only once the thread exists
    if (InterlockedCompareExchange(&g_tunStarted, 1, 0) != 0) return;
    HANDLE h = CreateThread(NULL, 0, TunnelThread, NULL, 0, NULL);
    if (!h) { Log("tunnel: ERROR the tunnel thread didn't start (%lu)", GetLastError()); InterlockedExchange(&g_tunStarted, 0); return; }
    CloseHandle(h);
    InterlockedExchange(&g_tunInit, 1);
}

// --- for the session thread --------------------------------------------------------------------------------
static void TunHost(void) { TunStartThread(); TunLock(); T.reqHost = 1; TunUnlock(); }
static void TunStop(void) { if (!g_tunInit) return; TunLock(); T.reqStop = 1; TunUnlock(); }
// v40: the requested lobby is kept apart from the one we are in (ClientStop left the new one before joining it)
static void TunJoin(uint64_t lobby, const char *key)
{
    TunStartThread();
    TunLock(); T.reqLobby = lobby; strcpy_s(T.reqKey, sizeof T.reqKey, key); T.joinState = 1; T.why[0] = 0; T.reqJoin = 1; TunUnlock();
}
static void TunOpenInvite(void) { if (!g_tunInit) return; TunLock(); T.reqInvite = 1; TunUnlock(); }
static void TunScanFriends(int on)   // v29: the open games search too; a fresh start searches at once
{
    if (on) TunStartThread();
    if (!g_tunInit) return;
    TunLock();
    if (on && !T.scanFriends) T.lastOpenScan = 0;
    T.scanFriends = on;
    if (!on) { T.nFriends = 0; T.nOpen = 0; if (T.openState != 1) T.openState = 0; }
    TunUnlock();
}
static void TunRefreshOpen(void) { if (!g_tunInit) return; TunLock(); if (T.openState != 1) T.lastOpenScan = 0; TunUnlock(); }   // the page's Refresh
// client: 0 still joining (step = progress text), 1 linked (*s = session socket), -1 failed (why)
static int TunJoinPoll(SOCKET *s, char *why, size_t wn, char *step, size_t sn)
{
    int r = 0;
    TunLock();
    if (step) strcpy_s(step, sn, T.step);
    if (T.joinState == 4) { strcpy_s(why, wn, T.why); r = -1; }
    else if (T.joinState == 3 && T.k[0].sesReady) { *s = T.k[0].sesSide; T.k[0].sesSide = INVALID_SOCKET; T.k[0].sesReady = 0; r = 1; }
    TunUnlock();
    return r;
}
// host: a partner linked through the tunnel since the last call
static SOCKET TunTakeAccepted(void)
{
    SOCKET s = INVALID_SOCKET;
    if (!g_tunInit) return s;
    TunLock();
    for (int i = 0; i < TUN_LINKS && s == INVALID_SOCKET; i++)   // phase 3: any player's link
        if (T.role == 1 && T.k[i].sesReady) { s = T.k[i].sesSide; T.k[i].sesSide = INVALID_SOCKET; T.k[i].sesReady = 0; }
    TunUnlock();
    return s;
}
// for the page: link kind, code, bridge port, relayed, invite
typedef struct { int kind, lobbyState, up, bridgePort, relayed, inviteSeq, overlay, lag, loss; char code[24], inviteKey[8]; uint64_t inviteLobby; } TunView;
static void TunGetView(TunView *v)
{
    memset(v, 0, sizeof *v); v->relayed = -1;
    if (!g_tunInit) return;
    TunLock();
    // phase 3: up = any link; the bridge port and relay are the client's one link (the host's first, for the page)
    v->kind = T.kind; v->lobbyState = T.lobbyState; v->up = LinksUp() > 0; v->bridgePort = T.k[0].bridgePort; v->relayed = -1;
    for (int i = 0; i < TUN_LINKS; i++) if (T.k[i].up && T.k[i].relayed > v->relayed) v->relayed = T.k[i].relayed;   // review: any player relayed
    v->inviteSeq = T.inviteSeq; v->inviteLobby = T.inviteLobby; v->lag = T.lag; v->loss = T.loss;
    strcpy_s(v->inviteKey, sizeof v->inviteKey, T.inviteKey);
    strcpy_s(v->code, sizeof v->code, T.code);
    TunUnlock();
}
// v29: the open games found (state: 0 not searched yet, 1 searching, 2 have a list, 3 failed; -1 no Steam lobby search)
static int TunOpenGames(TunOpenGame *out, int max, int *state)
{
    int n = 0;
    *state = 0;
    if (!g_tunInit) return 0;
    TunLock();
    *state = ST.ok && !ST.haveList ? -1 : T.openState;
    for (int i = 0; i < T.nOpen && i < max; i++) out[n++] = T.open[i];
    TunUnlock();
    return n;
}
static int TunFriends(char names[][64], uint64_t *lobbies, char protos[][8], char infos[][200], char pls[][8], int max)
{
    int n = 0;
    if (!g_tunInit) return 0;
    TunLock();
    for (int i = 0; i < T.nFriends && i < max; i++) { strcpy_s(names[i], 64, T.friends[i].name); lobbies[i] = T.friends[i].lobby; strcpy_s(protos[i], 8, T.friends[i].proto); strcpy_s(infos[i], 200, T.friends[i].info); strcpy_s(pls[i], 8, T.friends[i].pl); n++; }
    TunUnlock();
    return n;
}
