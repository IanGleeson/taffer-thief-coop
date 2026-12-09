// tfc_session.c: co-op session control channel (proxy v9). #included by dxgi_proxy.c (one translation unit).
//
// Thief has no "host tells the clients what to load" message (System Shock 2's StartGame/LoadGame/NetSaveData
// are missing), and the menu's Lua has no network API. So the proxy runs a small TCP channel of its own on
// TFC_PORT (the game's UDP traffic uses the same port number, so one router rule covers both):
//   - handshake: protocol, game build and mod list must match, or both sides are told why not;
//   - start: the host sends the chosen save (or mission + difficulty); the client stores a save in the hidden
//     co-op slot 20 (saves\game0020.sav, outside the 16 slots the menu lists) and answers READY, then both
//     menus load;
//   - partner left: BYE, a closed connection or 15 s of silence.
//
// The menu talks to us with console commands (kex.execute), registered with the others in dxgi_proxy.c:
//   tfcoop_ui <key>      the co-op page's id; we write our state to local\tfcoop\state_<key>.lua, which the
//                        page reads with dofile about four times a second
//   tfcoop_host          listen for a partner
//   tfcoop_join <addr>   connect to a host (name or IP, optional :port)
//   tfcoop_start <spec>  host: "save:<slot>" or "mission:<mission>:<difficulty>:<loot>"
//   tfcoop_leave         end the session (the page also runs net_leave)
// The page itself runs the game's own net_host / net_client / load_game / start_game.

#include <winsock2.h>
#include <ws2tcpip.h>
#include <shlobj.h>
#include <knownfolders.h>
#pragma comment(lib, "ws2_32.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "ole32.lib")

#define TFC_PROTO        1
#define TFC_PORT         5069
#define TFC_COOP_SLOT    20
#define TFC_MAX_MSG      (64u << 20)   // a save is about 2.5 MB; refuse anything absurd

enum { M_HELLO = 1, M_START_SAVE = 2, M_START_MISSION = 3, M_READY = 4, M_BYE = 5, M_PING = 6, M_END = 7, M_STATE = 8, M_NOTE = 9 };
#define TFC_RELAY_SLOT 21   // host: a freshly started co-op mission, saved for the client (saves\game0021.sav)
enum { R_NONE = 0, R_HOST = 1, R_CLIENT = 2 };

static CRITICAL_SECTION g_sesCs;
static volatile int g_sesStarted;
static struct {
    // shown to the page
    int role;
    char phase[24];      // idle listening connecting handshake ready mismatch sending waiting loading left failed
    char msg[300];
    char addrs[256];     // host: this PC's IPv4 addresses
    char lastAddr[128];  // the last address joined (remembered in Saved Games\tfcoop_last.txt)
    int peer;            // TCP partner connected and handshake passed
    int cmdSeq;          // bumped for every new command for the page
    char cmd[12];        // "load" (slot) or "start" (mission diff loot) - the page runs it once per cmdSeq
    int slot, mission, diff, loot;
    int players;         // netman player count (the game's own session)
    int ingame;          // a mission is loaded (player object exists)
    int myState, partnerState;   // 0 no mission, 1 playing, 2 in the game's menu during a mission (M_STATE)
    int stateSeq;
    // requests from the game thread (console commands)
    char key[40];
    int reqHost, reqJoin, reqLeave, reqStart, reqEnd;   // reqEnd: 1 mission failed, 2 mission complete
    char joinAddr[128];
    char startSpec[64];
    int dirty;
} S;

static char g_savedGames[MAX_PATH];   // ...\Saved Games\Nightdive Studios\Thief Remastered
static char g_gameDir[MAX_PATH];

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

// --- the mission script's link file ---------------------------------------------------------------------
// Saved Games\...	fcoop_link_p<N>.txt (N = 1 host, 2 client, as Networking.MyPlayerNum() reports with two
// players): "<seq> <state>". zz_coop_net.nut reads it every second (scripts can read Saved Games files) and
// acts once per new seq. States: ok, gone (partner's game lost), out (partner left the mission),
// end success / end fail (the host's mission ended), nosave (a save or load was refused).
static volatile LONG g_linkSeq;
static volatile int g_hostEnd;   // client: the host ended its mission (1 fail, 2 complete) - lets EndMission through
static void WriteWholeFileA(const char *path, const char *data, DWORD size);
static char g_linkLast[32];
static ULONGLONG g_linkLastAt;
static void LinkWrite(const char *state)
{
    int role; SesLock(); role = S.role; SesUnlock();
    if (role == R_NONE || !g_savedGames[0]) return;
    // the script reads only the newest line (once a second): a note must not hide a recent end/gone/out
    int major = strncmp(state, "end", 3) == 0 || strcmp(state, "gone") == 0 || strcmp(state, "out") == 0;
    int lastMajor = strncmp(g_linkLast, "end", 3) == 0 || strcmp(g_linkLast, "gone") == 0 || strcmp(g_linkLast, "out") == 0;
    if (!major && lastMajor && GetTickCount64() - g_linkLastAt < 3000) { Log("link: %s skipped (keeps %s)", state, g_linkLast); return; }
    strncpy_s(g_linkLast, sizeof g_linkLast, state, _TRUNCATE);
    g_linkLastAt = GetTickCount64();
    char path[MAX_PATH], body[64];
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\tfcoop_link_p%d.txt", g_savedGames, role == R_HOST ? 1 : 2);
    _snprintf_s(body, sizeof body, _TRUNCATE, "%ld %s\n", InterlockedIncrement(&g_linkSeq), state);
    WriteWholeFileA(path, body, (DWORD)strlen(body));
    Log("link: %s", body);
}
static void LinkClear(int role)
{
    char path[MAX_PATH];
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\tfcoop_link_p%d.txt", g_savedGames, role == R_HOST ? 1 : 2);
    DeleteFileA(path);
}
static int SesRole(void) { int r; SesLock(); r = S.role; SesUnlock(); return r; }
static int SesPeer(void) { int r; SesLock(); r = S.peer; SesUnlock(); return r; }
static void SesRequestEnd(int how) { SesLock(); S.reqEnd = how; SesUnlock(); }

// --- paths -----------------------------------------------------------------------------------------
static void SesPaths(void)
{
    PWSTR w = NULL;
    char sg[MAX_PATH] = "";
    if (SUCCEEDED(SHGetKnownFolderPath(&FOLDERID_SavedGames, 0, NULL, &w)) && w) {
        WideCharToMultiByte(CP_ACP, 0, w, -1, sg, sizeof sg, NULL, NULL);
        CoTaskMemFree(w);
    } else {
        char up[MAX_PATH];
        if (GetEnvironmentVariableA("USERPROFILE", up, sizeof up)) _snprintf_s(sg, sizeof sg, _TRUNCATE, "%s\\Saved Games", up);
    }
    _snprintf_s(g_savedGames, sizeof g_savedGames, _TRUNCATE, "%s\\Nightdive Studios\\Thief Remastered", sg);
    GetModuleFileNameA(NULL, g_gameDir, sizeof g_gameDir);
    char *slash = strrchr(g_gameDir, '\\');
    if (slash) *slash = 0;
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
    _snprintf_s(tmp, sizeof tmp, _TRUNCATE, "%s.tmp", path);
    HANDLE h = CreateFileA(tmp, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) return 0;
    DWORD put = 0;
    int ok = WriteFile(h, data, size, &put, NULL) && put == size;
    CloseHandle(h);
    if (ok) ok = MoveFileExA(tmp, path, MOVEFILE_REPLACE_EXISTING);
    if (!ok) DeleteFileA(tmp);
    return ok;
}

static void WriteWholeFileA(const char *path, const char *data, DWORD size) { WriteWholeFile(path, data, size); }

// The enabled mod list: the mod_path line of cam_mod.ini (the game only keeps its first 255 characters).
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
            if (m > 255) m = 255;
            if (m >= n) m = n - 1;
            memcpy(out, q, m); out[m] = 0;
            return 1;
        }
        p = e ? e + 1 : NULL;
    }
    return 0;
}

// --- handshake --------------------------------------------------------------------------------------
// "proto=1\nexe=<stamp>-<size>\nmods=name:bytes,name:bytes\n"
static void BuildHello(char *out, size_t n)
{
    unsigned char *img = (unsigned char *)GetModuleHandleW(NULL);
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(img + ((IMAGE_DOS_HEADER *)img)->e_lfanew);
    char mods[1024] = "", line[300] = "", ini[MAX_PATH];
    char *text = NULL; DWORD size = 0;
    _snprintf_s(ini, sizeof ini, _TRUNCATE, "%s\\cam_mod.ini", g_savedGames);
    if (ReadWholeFile(ini, &text, &size)) { ModPathLine(text, line, sizeof line); free(text); }
    for (char *ctx = NULL, *tok = strtok_s(line, "+", &ctx); tok; tok = strtok_s(NULL, "+", &ctx)) {
        const char *name = tok;
        if (_strnicmp(name, "kpf:/mods/", 10) == 0) name += 10;
        char kpf[MAX_PATH]; WIN32_FILE_ATTRIBUTE_DATA fa;
        _snprintf_s(kpf, sizeof kpf, _TRUNCATE, "%s\\mods\\%s.kpf", g_gameDir, name);
        unsigned long long bytes = 0;
        if (GetFileAttributesExA(kpf, GetFileExInfoStandard, &fa)) bytes = ((unsigned long long)fa.nFileSizeHigh << 32) | fa.nFileSizeLow;
        size_t at = strlen(mods);
        _snprintf_s(mods + at, sizeof mods - at, _TRUNCATE, "%s%s:%llu", at ? "," : "", name, bytes);
    }
    {   // test only: TFCOOP_FAKEMODS=1 in the environment adds a mod the partner doesn't have (mismatch test)
        char fake[8];
        if (GetEnvironmentVariableA("TFCOOP_FAKEMODS", fake, sizeof fake)) {
            size_t at = strlen(mods);
            _snprintf_s(mods + at, sizeof mods - at, _TRUNCATE, "%stestmod:1", at ? "," : "");
        }
    }
    _snprintf_s(out, n, _TRUNCATE, "proto=%d\nexe=%08lX-%08lX\nmods=%s\n", TFC_PROTO,
                (unsigned long)nt->FileHeader.TimeDateStamp, (unsigned long)nt->OptionalHeader.SizeOfImage, mods);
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

// Returns 1 when compatible; otherwise writes a reason for the page.
static int CompareHello(const char *mine, const char *theirs, char *why, size_t n)
{
    char a[1024], b[1024];
    HelloField(mine, "proto", a, sizeof a); HelloField(theirs, "proto", b, sizeof b);
    if (strcmp(a, b)) { _snprintf_s(why, n, _TRUNCATE, "Different co-op versions (yours %s, theirs %s). Both players need the same tfcoop release.", a, b); return 0; }
    HelloField(mine, "exe", a, sizeof a); HelloField(theirs, "exe", b, sizeof b);
    if (strcmp(a, b)) { _snprintf_s(why, n, _TRUNCATE, "Different game versions. Both players need the same Thief update."); return 0; }
    HelloField(mine, "mods", a, sizeof a); HelloField(theirs, "mods", b, sizeof b);
    if (strcmp(a, b)) {
        // name the first mod that differs (missing on one side, or a different file size)
        char diff[200] = "";
        for (int pass = 0; pass < 2 && !diff[0]; pass++) {
            char list[1024]; strcpy_s(list, sizeof list, pass ? b : a);
            const char *other = pass ? a : b;
            for (char *ctx = NULL, *tok = strtok_s(list, ",", &ctx); tok; tok = strtok_s(NULL, ",", &ctx)) {
                char name[128]; const char *colon = strchr(tok, ':');
                size_t m = colon ? (size_t)(colon - tok) : strlen(tok); if (m >= sizeof name) m = sizeof name - 1;
                memcpy(name, tok, m); name[m] = 0;
                // exact entry present on the other side?
                const char *hit = strstr(other, tok);
                int exact = hit && (hit == other || hit[-1] == ',') && (hit[strlen(tok)] == ',' || hit[strlen(tok)] == 0);
                if (!exact) {
                    char needle[140]; _snprintf_s(needle, sizeof needle, _TRUNCATE, "%s:", name);
                    const char *h2 = strstr(other, needle);
                    int named = h2 && (h2 == other || h2[-1] == ',');
                    _snprintf_s(diff, sizeof diff, _TRUNCATE, named ? "%s is a different version" : "%s is only enabled %s",
                                name, pass ? "on the other PC" : "here");
                    break;
                }
            }
        }
        if (!diff[0]) strcpy_s(diff, sizeof diff, "the mods are in a different order");
        _snprintf_s(why, n, _TRUNCATE, "Mod lists differ: %s. Both players need the same mods, in the same order (Extras > Mods).", diff);
        return 0;
    }
    return 1;
}

// --- socket helpers ------------------------------------------------------------------------------------
static SOCKET g_listen = INVALID_SOCKET, g_conn = INVALID_SOCKET;
static char *g_rx; static size_t g_rxLen, g_rxCap;
static ULONGLONG g_lastRx, g_lastTx;
static char g_myHello[1400];
static int g_sentKind;   // host: what the last start was (1 save, 2 mission, 3 relay of a fresh mission)
static volatile int g_expectSaveLoad;   // host: the next mission start is a co-op save load (no relay)
static int g_goSlot, g_goMission, g_goDiff, g_goLoot;

static int SendAll(SOCKET s, const char *p, int n)
{
    while (n > 0) {
        int k = send(s, p, n, 0);
        if (k <= 0) return 0;
        p += k; n -= k;
    }
    return 1;
}

static int SendMsg(int type, const void *data, unsigned len)
{
    if (g_conn == INVALID_SOCKET) return 0;
    unsigned char head[5];
    unsigned total = len + 1;
    memcpy(head, &total, 4); head[4] = (unsigned char)type;
    int ok = SendAll(g_conn, (const char *)head, 5) && (len == 0 || SendAll(g_conn, (const char *)data, (int)len));
    g_lastTx = GetTickCount64();
    return ok;
}

static void CloseConn(void)
{
    if (g_conn != INVALID_SOCKET) { closesocket(g_conn); g_conn = INVALID_SOCKET; }
    g_rxLen = 0;
}

static void CloseAll(void)
{
    CloseConn();
    if (g_listen != INVALID_SOCKET) { closesocket(g_listen); g_listen = INVALID_SOCKET; }
}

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
    return 1;
}

// host[:port] -> connected socket (5 s timeout) or INVALID_SOCKET
static SOCKET ConnectTo(const char *addr, char *why, size_t n)
{
    char host[128], port[16];
    _snprintf_s(port, sizeof port, _TRUNCATE, "%d", TFC_PORT);
    strncpy_s(host, sizeof host, addr, _TRUNCATE);
    char *colon = strrchr(host, ':');
    if (colon && strchr(host, ':') == colon) { *colon = 0; strncpy_s(port, sizeof port, colon + 1, _TRUNCATE); }
    struct addrinfo hints = {0}, *res = NULL;
    hints.ai_family = AF_INET; hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(host, port, &hints, &res) != 0 || !res) { _snprintf_s(why, n, _TRUNCATE, "Can't find \"%s\". Check the address.", host); return INVALID_SOCKET; }
    SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    u_long nb = 1; ioctlsocket(s, FIONBIO, &nb);
    connect(s, res->ai_addr, (int)res->ai_addrlen);
    freeaddrinfo(res);
    fd_set w, e; FD_ZERO(&w); FD_ZERO(&e); FD_SET(s, &w); FD_SET(s, &e);
    struct timeval tv = { 5, 0 };
    int r = select(0, NULL, &w, &e, &tv);
    if (r <= 0 || FD_ISSET(s, &e)) {
        _snprintf_s(why, n, _TRUNCATE, "No host answered at %s:%s. Is the host on the Co-op page, and is the port open?", host, port);
        closesocket(s); return INVALID_SOCKET;
    }
    nb = 0; ioctlsocket(s, FIONBIO, &nb);
    return s;
}

// --- the page's state file -----------------------------------------------------------------------------
static void LuaStr(char *out, size_t n, const char *s)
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
}

static void WriteState(void)   // session thread; takes the lock itself
{
    char key[40], body[2048], phase[64], msg[700], addrs[600], last[300];
    SesLock();
    strcpy_s(key, sizeof key, S.key);
    S.stateSeq++;
    LuaStr(phase, sizeof phase, S.phase); LuaStr(msg, sizeof msg, S.msg);
    LuaStr(addrs, sizeof addrs, S.addrs); LuaStr(last, sizeof last, S.lastAddr);
    _snprintf_s(body, sizeof body, _TRUNCATE,
        "tfc_state = { v = 1, seq = %d, role = %d, phase = %s, msg = %s, addrs = %s, last = %s, peer = %s, "
        "players = %d, ingame = %s, cmdseq = %d, cmd = \"%s\", slot = %d, mission = %d, diff = %d, loot = %d, port = %d }\n",
        S.stateSeq, S.role, phase, msg, addrs, last, S.peer ? "true" : "false",
        S.players, S.ingame ? "true" : "false", S.cmdSeq, S.cmd, S.slot, S.mission, S.diff, S.loot, TFC_PORT);
    S.dirty = 0;
    SesUnlock();
    if (!key[0]) return;
    CreateDirectoryA("local", NULL);
    CreateDirectoryA("local\\tfcoop", NULL);
    char path[MAX_PATH];
    _snprintf_s(path, sizeof path, _TRUNCATE, "local\\tfcoop\\state_%s.lua", key);
    if (!WriteWholeFile(path, body, (DWORD)strlen(body))) Log("session: could not write %s (%lu)", path, GetLastError());
}

static void CleanOldStateFiles(void)   // leftovers of earlier runs (the page key changes every start)
{
    WIN32_FIND_DATAA fd;
    HANDLE h = FindFirstFileA("local\\tfcoop\\state_*", &fd);
    if (h == INVALID_HANDLE_VALUE) return;
    FILETIME now; GetSystemTimeAsFileTime(&now);
    ULONGLONG n = ((ULONGLONG)now.dwHighDateTime << 32) | now.dwLowDateTime;
    do {
        ULONGLONG t = ((ULONGLONG)fd.ftLastWriteTime.dwHighDateTime << 32) | fd.ftLastWriteTime.dwLowDateTime;
        if (n > t && n - t > 10ull * 60 * 10000000) {   // 10 minutes without an update
            char p[MAX_PATH]; _snprintf_s(p, sizeof p, _TRUNCATE, "local\\tfcoop\\%s", fd.cFileName);
            DeleteFileA(p);
        }
    } while (FindNextFileA(h, &fd));
    FindClose(h);
}

static void SaveSlotPath(int slot, char *out, size_t n)
{
    if (slot == 15) _snprintf_s(out, n, _TRUNCATE, "%s\\saves\\quick.sav", g_savedGames);
    else _snprintf_s(out, n, _TRUNCATE, "%s\\saves\\game%04d.sav", g_savedGames, slot);
}

// --- message handling ----------------------------------------------------------------------------------
static void PartnerGone(const char *why)
{
    int wasPeer;
    SesLock();
    wasPeer = S.peer;
    S.peer = 0;
    if (S.role == R_HOST) SesSet("left", "%s Waiting for a player to join.", why);
    else if (S.role == R_CLIENT) SesSet("left", "%s", why);
    int ingame = S.ingame;
    SesUnlock();
    CloseConn();
    if (wasPeer && ingame) LinkWrite("gone");
}

static void HandleMsg(int type, const char *p, unsigned len)
{
    if (type == M_PING) return;
    if (type == M_HELLO) {
        char theirs[1400], why[300];
        unsigned m = len < sizeof theirs - 1 ? len : (unsigned)sizeof theirs - 1;
        memcpy(theirs, p, m); theirs[m] = 0;
        Log("session: partner hello: %s", theirs);
        int ok = CompareHello(g_myHello, theirs, why, sizeof why);
        SesLock();
        S.peer = ok;
        if (ok) SesSet("ready", S.role == R_HOST ? "A player joined." : "Connected to the host.");
        else if (S.role == R_HOST) SesSet("listening", "A player couldn't join. %s", why);   // free for a retry
        else SesSet("mismatch", "%s", why);
        SesUnlock();
        if (!ok) { CloseConn(); return; }
        g_hostEnd = 0;
        SesLock(); S.partnerState = 0; S.myState = -1; SesUnlock();   // -1: send ours on the next loop
        if (ok) LinkWrite("ok");
        return;
    }
    if (type == M_START_SAVE && len >= 4) {
        int hostSlot; memcpy(&hostSlot, p, 4);
        char path[MAX_PATH];
        SaveSlotPath(TFC_COOP_SLOT, path, sizeof path);
        int ok = WriteWholeFile(path, p + 4, len - 4);
        Log("session: received the host's save (slot %d, %u bytes) -> %s: %s", hostSlot, len - 4, path, ok ? "written" : "WRITE FAILED");
        SesLock();
        if (ok) {
            strcpy_s(S.cmd, sizeof S.cmd, "load"); S.slot = TFC_COOP_SLOT; S.cmdSeq++;
            SesSet("loading", "Loading the host's save...");
        } else SesSet("failed", "Couldn't store the host's save (%s).", path);
        SesUnlock();
        if (ok) SendMsg(M_READY, NULL, 0);
        return;
    }
    if (type == M_START_MISSION && len >= 12) {
        int v[3]; memcpy(v, p, 12);
        SesLock();
        strcpy_s(S.cmd, sizeof S.cmd, "start"); S.mission = v[0]; S.diff = v[1]; S.loot = v[2]; S.cmdSeq++;
        SesSet("loading", "Starting the host's mission...");
        SesUnlock();
        SendMsg(M_READY, NULL, 0);
        return;
    }
    if (type == M_READY) {
        SesLock();
        if (g_sentKind == 3) {   // relay: the host is already in the mission; the client is loading it
            SesSet("loading", "The other player is loading the mission.");
            SesUnlock();
            return;
        }
        if (g_sentKind == 1) { strcpy_s(S.cmd, sizeof S.cmd, "load"); S.slot = g_goSlot; }
        else { strcpy_s(S.cmd, sizeof S.cmd, "start"); S.mission = g_goMission; S.diff = g_goDiff; S.loot = g_goLoot; }
        S.cmdSeq++;
        SesSet("loading", "The other player is loading too.");
        SesUnlock();
        return;
    }
    if (type == M_BYE) { PartnerGone("The other player left."); return; }
    if (type == M_STATE && len >= 4) {
        int st; memcpy(&st, p, 4);
        int prev, role, ingame;
        SesLock(); prev = S.partnerState; S.partnerState = st; role = S.role; ingame = S.ingame; SesUnlock();
        Log("session: partner state %d -> %d", prev, st);
        if (!ingame) return;
        if (prev != 0 && st == 0) {   // the partner left the mission (End Game, debrief, ...)
            if (!(role == R_CLIENT && g_hostEnd)) LinkWrite("out");
        } else if (role == R_CLIENT && prev == 1 && st == 2) LinkWrite("hostmenu");
        else if (role == R_CLIENT && prev == 2 && st == 1) LinkWrite("hostback");
        return;
    }
    if (type == M_NOTE) {   // client: a status line from the host (e.g. it is starting a new mission)
        char t[200]; unsigned m = len < sizeof t - 1 ? len : (unsigned)sizeof t - 1;
        memcpy(t, p, m); t[m] = 0;
        SesLock(); SesSet("waiting", "%s", t); SesUnlock();
        return;
    }
    if (type == M_END && len >= 4) {   // client: the host's mission ended
        int how; memcpy(&how, p, 4);
        g_hostEnd = how;
        Log("session: the host's mission ended (%s)", how == 2 ? "complete" : "failed");
        LinkWrite(how == 2 ? "end success" : "end fail");
        return;
    }
}

static void PumpRx(void)
{
    char buf[65536];
    int k = recv(g_conn, buf, sizeof buf, 0);
    if (k <= 0) { PartnerGone("The connection to the other player was lost."); return; }
    g_lastRx = GetTickCount64();
    if (g_rxLen + (size_t)k > g_rxCap) {
        size_t cap = g_rxCap ? g_rxCap : 65536;
        while (cap < g_rxLen + (size_t)k) cap *= 2;
        char *nb = (char *)realloc(g_rx, cap);
        if (!nb) { PartnerGone("Out of memory."); return; }
        g_rx = nb; g_rxCap = cap;
    }
    memcpy(g_rx + g_rxLen, buf, (size_t)k); g_rxLen += (size_t)k;
    while (g_rxLen >= 5) {
        unsigned total; memcpy(&total, g_rx, 4);
        if (total == 0 || total > TFC_MAX_MSG) { PartnerGone("The other player sent something unexpected."); return; }
        if (g_rxLen < 4 + (size_t)total) break;
        int type = (unsigned char)g_rx[4];
        HandleMsg(type, g_rx + 5, total - 1);
        if (g_conn == INVALID_SOCKET) return;
        memmove(g_rx, g_rx + 4 + total, g_rxLen - 4 - total);
        g_rxLen -= 4 + (size_t)total;
    }
}

static void DoStart(const char *spec)
{
    if (g_conn == INVALID_SOCKET || !S.peer) { SesLock(); SesSet(NULL, "Nobody has joined yet."); SesUnlock(); return; }
    int slot, m, d, l;
    if (sscanf_s(spec, "save:%d", &slot) == 1) {
        char path[MAX_PATH]; char *data = NULL; DWORD size = 0;
        SaveSlotPath(slot, path, sizeof path);
        if (!ReadWholeFile(path, &data, &size)) { SesLock(); SesSet("ready", "Couldn't read that save (%s).", path); SesUnlock(); return; }
        char *msg = (char *)malloc(size + 4);
        if (!msg) { free(data); return; }
        memcpy(msg, &slot, 4); memcpy(msg + 4, data, size); free(data);
        g_sentKind = 1; g_goSlot = slot; g_expectSaveLoad = 1;
        SesLock(); SesSet("sending", "Sending the save to the other player..."); SesUnlock();
        WriteState();
        int ok = SendMsg(M_START_SAVE, msg, size + 4);
        free(msg);
        Log("session: sent save slot %d (%lu bytes): %s", slot, size, ok ? "ok" : "FAILED");
        SesLock(); if (ok) SesSet("waiting", "Waiting for the other player..."); SesUnlock();
        if (!ok) PartnerGone("The connection to the other player was lost.");
    } else if (sscanf_s(spec, "mission:%d:%d:%d", &m, &d, &l) == 3) {
        int v[3] = { m, d, l };
        g_sentKind = 2; g_goMission = m; g_goDiff = d; g_goLoot = l;
        int ok = SendMsg(M_START_MISSION, v, sizeof v);
        Log("session: sent mission %d difficulty %d loot %d: %s", m, d, l, ok ? "ok" : "FAILED");
        SesLock(); if (ok) SesSet("waiting", "Waiting for the other player..."); SesUnlock();
        if (!ok) PartnerGone("The connection to the other player was lost.");
    } else if (strcmp(spec, "fresh") == 0) {   // the host starts a new mission itself; its start is relayed
        g_expectSaveLoad = 0;
        const char *note = "The host is starting a new mission. Stay on this page; it loads by itself.";
        SendMsg(M_NOTE, note, (unsigned)strlen(note));
        SesLock(); SesSet("ready", "Starting the mission. The other player joins when it begins."); SesUnlock();
    } else if (strcmp(spec, "relay") == 0) {   // the host's fresh mission was saved to the relay slot: send it
        char path[MAX_PATH]; char *data = NULL; DWORD size = 0;
        SaveSlotPath(TFC_RELAY_SLOT, path, sizeof path);
        if (!ReadWholeFile(path, &data, &size)) { Log("session: relay save missing (%s)", path); return; }
        char *msg = (char *)malloc(size + 4);
        if (!msg) { free(data); return; }
        int slot = TFC_RELAY_SLOT;
        memcpy(msg, &slot, 4); memcpy(msg + 4, data, size); free(data);
        g_sentKind = 3;
        int ok = SendMsg(M_START_SAVE, msg, size + 4);
        free(msg);
        Log("session: relayed the new mission (%lu bytes): %s", size, ok ? "ok" : "FAILED");
        SesLock(); if (ok) SesSet("waiting", "Waiting for the other player to load the mission..."); SesUnlock();
        if (!ok) PartnerGone("The connection to the other player was lost.");
    } else {
        Log("session: bad start spec \"%s\"", spec);
    }
}

static void SesRequestRelay(void)   // game thread: the relay save is written
{
    SesLock(); strcpy_s(S.startSpec, sizeof S.startSpec, "relay"); S.reqStart = 1; SesUnlock();
}

static DWORD WINAPI SessionThread(LPVOID unused)
{
    (void)unused;
    WSADATA wd;
    if (WSAStartup(MAKEWORD(2, 2), &wd) != 0) { Log("session: WSAStartup failed"); return 0; }
    CoInitializeEx(NULL, COINIT_MULTITHREADED);
    SesPaths();
    CleanOldStateFiles();
    {
        char p[MAX_PATH], *t = NULL; DWORD n = 0;
        _snprintf_s(p, sizeof p, _TRUNCATE, "%s\\tfcoop_last.txt", g_savedGames);
        if (ReadWholeFile(p, &t, &n)) {
            char *e = t + strcspn(t, "\r\n"); *e = 0;
            SesLock(); strncpy_s(S.lastAddr, sizeof S.lastAddr, t, _TRUNCATE); SesUnlock();
            free(t);
        }
    }
    BuildHello(g_myHello, sizeof g_myHello);
    Log("session: ready (saved games %s, game %s); my hello: %s", g_savedGames, g_gameDir, g_myHello);
    ULONGLONG lastWrite = 0;
    for (;;) {
        // requests from the console commands
        int host, join, leave, start, endHow; char addr[128], spec[64];
        SesLock();
        host = S.reqHost; join = S.reqJoin; leave = S.reqLeave; start = S.reqStart; endHow = S.reqEnd; S.reqEnd = 0;
        strcpy_s(addr, sizeof addr, S.joinAddr); strcpy_s(spec, sizeof spec, S.startSpec);
        S.reqHost = S.reqJoin = S.reqLeave = S.reqStart = 0;
        SesUnlock();
        if (endHow && g_conn != INVALID_SOCKET) {
            SendMsg(M_END, &endHow, sizeof endHow);
            Log("session: told the client the mission ended (%s)", endHow == 2 ? "complete" : "failed");
        }
        if (leave) {
            if (g_conn != INVALID_SOCKET) SendMsg(M_BYE, NULL, 0);
            int oldRole = SesRole();
            if (oldRole != R_NONE) LinkClear(oldRole);
            CloseAll();
            SesLock(); S.role = R_NONE; S.peer = 0; SesSet("idle", ""); SesUnlock();
        }
        if (host) {
            CloseConn();
            int ok = StartListening();
            char addrs[256]; LocalAddrs(addrs, sizeof addrs);
            SesLock();
            S.role = R_HOST; S.peer = 0;
            strcpy_s(S.addrs, sizeof S.addrs, addrs);
            if (ok) SesSet("listening", "Waiting for a player to join.");
            else SesSet("failed", "Couldn't open TCP port %d (is another copy hosting?).", TFC_PORT);
            SesUnlock();
        }
        if (join) {
            CloseAll();
            SesLock(); S.role = R_CLIENT; S.peer = 0; SesSet("connecting", "Connecting to %s...", addr); SesUnlock();
            WriteState();
            char why[300] = "";
            SOCKET s = ConnectTo(addr, why, sizeof why);
            if (s == INVALID_SOCKET) { SesLock(); SesSet("failed", "%s", why); SesUnlock(); }
            else {
                g_conn = s; g_lastRx = GetTickCount64(); g_rxLen = 0;
                SendMsg(M_HELLO, g_myHello, (unsigned)strlen(g_myHello));
                SesLock(); SesSet("handshake", "Connected, checking versions..."); strncpy_s(S.lastAddr, sizeof S.lastAddr, addr, _TRUNCATE); SesUnlock();
                char p[MAX_PATH]; _snprintf_s(p, sizeof p, _TRUNCATE, "%s\\tfcoop_last.txt", g_savedGames);
                WriteWholeFile(p, addr, (DWORD)strlen(addr));
            }
        }
        if (start) DoStart(spec);

        // sockets
        fd_set r; FD_ZERO(&r);
        if (g_listen != INVALID_SOCKET) FD_SET(g_listen, &r);
        if (g_conn != INVALID_SOCKET) FD_SET(g_conn, &r);
        struct timeval tv = { 0, 100000 };
        if (r.fd_count) {
            if (select(0, &r, NULL, NULL, &tv) > 0) {
                if (g_listen != INVALID_SOCKET && FD_ISSET(g_listen, &r)) {
                    SOCKET c = accept(g_listen, NULL, NULL);
                    if (c != INVALID_SOCKET) {
                        if (g_conn != INVALID_SOCKET) { Log("session: second partner refused (one at a time)"); closesocket(c); }
                        else {
                            g_conn = c; g_lastRx = GetTickCount64(); g_rxLen = 0;
                            SendMsg(M_HELLO, g_myHello, (unsigned)strlen(g_myHello));
                            SesLock(); SesSet("handshake", "A player is connecting..."); SesUnlock();
                        }
                    }
                }
                if (g_conn != INVALID_SOCKET && FD_ISSET(g_conn, &r)) PumpRx();
            }
        } else Sleep(100);

        ULONGLONG now = GetTickCount64();
        if (g_conn != INVALID_SOCKET) {
            if (now - g_lastTx > 2000) SendMsg(M_PING, NULL, 0);
            if (now - g_lastRx > 15000) PartnerGone("The other player stopped answering.");
        }
        // the game's own session: player count
        int players = 0, ingame = 0;
        __try {
            // in a co-op mission = this mission's synch is done and it hasn't ended (while a save loads the
            // player object appears before the load's own EndMission: a false "left" in run c13)
            ingame = g_img && *(volatile int *)(g_img + RVA_PLAYER_OBJ) != 0 && !g_missionEnded && g_nudged;
            unsigned char *net = g_img ? *(unsigned char * volatile *)(g_img + RVA_NETMAN_PTR) : NULL;
            if (net && *(volatile int *)(g_img + RVA_NET_ACTIVE)) players = *(volatile int *)(net + 0x1CC);
        } __except (EXCEPTION_EXECUTE_HANDLER) { players = 0; }
        int gameMode = 0;
        __try { gameMode = g_img && *(volatile int *)(g_img + RVA_LOCAL_INGAME) != 0; } __except (EXCEPTION_EXECUTE_HANDLER) { gameMode = 0; }
        int mine = ingame ? (gameMode ? 1 : 2) : 0, sendState = 0;
        SesLock();
        if (S.peer && mine != S.myState) { S.myState = mine; sendState = 1; }
        SesUnlock();
        if (sendState && g_conn != INVALID_SOCKET) {
            // a mission end requested in the same moment goes first: the client must see "end ..." before
            // the host's "left the mission" (run c14: state arrived 1 ms before the end)
            int e2; SesLock(); e2 = S.reqEnd; S.reqEnd = 0; SesUnlock();
            if (e2) { SendMsg(M_END, &e2, sizeof e2); Log("session: told the client the mission ended (%s)", e2 == 2 ? "complete" : "failed"); }
            SendMsg(M_STATE, &mine, sizeof mine);
        }
        SesLock();
        if (players != S.players) { S.players = players; S.dirty = 1; }
        if (ingame != S.ingame) {
            S.ingame = ingame; S.dirty = 1;
            if (S.peer && ingame) SesSet("playing", "In a co-op mission.");
            else if (S.peer && !ingame && strcmp(S.phase, "playing") == 0)
                SesSet("ready", S.role == R_HOST ? "Back from the mission." : "Waiting for the host to start the next mission.");
        }
        int dirty = S.dirty;
        SesUnlock();
        if (dirty || now - lastWrite > 1000) { WriteState(); lastWrite = now; }   // the page also sees we're alive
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
    SesLock(); strcpy_s(S.key, sizeof S.key, k); S.dirty = 1; SesUnlock();
    Log("session: page key %s", k);
}
static void __cdecl CmdHost(void) { SesLock(); S.reqHost = 1; SesUnlock(); }
static void __cdecl CmdJoin(const char *arg)
{
    SesLock();
    strncpy_s(S.joinAddr, sizeof S.joinAddr, arg ? arg : "", _TRUNCATE);
    // trim spaces
    char *p = S.joinAddr; while (*p == ' ') memmove(p, p + 1, strlen(p));
    for (size_t n = strlen(p); n && p[n - 1] == ' '; n--) p[n - 1] = 0;
    S.reqJoin = 1;
    SesUnlock();
}
static void __cdecl CmdStart(const char *arg)
{
    SesLock(); strncpy_s(S.startSpec, sizeof S.startSpec, arg ? arg : "", _TRUNCATE); S.reqStart = 1; SesUnlock();
}
static void __cdecl CmdLeave(void) { SesLock(); S.reqLeave = 1; SesUnlock(); }
