// tfc_workshop.c: Steam Workshop fan missions (campaign check). #included by tfc_session.c, before the campaign helpers.
//
// The game reads only what Steam has installed: it never subscribes or extracts (research 2026-12-15, docs/devlog.md).
// A Workshop fan mission is named "workshop:<id>"; the game mounts the one file in its install folder (Steam's
// GetItemInstallInfo folder, first entry) as fms/<file name without extension> and keeps its saves in saves\<that>\.
// Here: the same file and folder, the installed version (its timestamp), the item's title and size (a details query,
// cached per id), and subscribing plus a high-priority download. Through steam_api64's flat functions (ISteamUGC v021);
// they answer only once the game has started Steam, and every call is guarded.

#include <stdint.h>

#define WS_STATE_SUBSCRIBED   1
#define WS_STATE_INSTALLED    4
#define WS_STATE_NEEDSUPDATE  8
#define WS_STATE_DOWNLOADING  16
#define WS_STATE_PENDING      32
#define WS_DETAILS_SIZE       0x2638   // SteamUGCDetails_t (title +0x18, char[129]; m_nFileSize +0x2514)

static struct {
    int ok;
    void *ugc, *ut;
    unsigned (*State)(void *, uint64_t);
    unsigned char (*Install)(void *, uint64_t, uint64_t *, char *, unsigned, unsigned *);
    unsigned char (*DlInfo)(void *, uint64_t, uint64_t *, uint64_t *);
    uint64_t (*Subscribe)(void *, uint64_t);
    unsigned char (*Download)(void *, uint64_t, unsigned char);
    uint64_t (*CreateQ)(void *, uint64_t *, unsigned);
    uint64_t (*SendQ)(void *, uint64_t);
    unsigned char (*GetR)(void *, uint64_t, unsigned, void *);
    unsigned char (*Release)(void *, uint64_t);
    unsigned char (*Done)(void *, uint64_t, unsigned char *);
} WS;
static CRITICAL_SECTION g_wsLock;
static INIT_ONCE g_wsOnce = INIT_ONCE_STATIC_INIT;
// titles and sizes, per id (a details query each, the first time an id is seen)
#define WS_INFO_MAX 32   // the open games list can name many items
static struct { uint64_t id; char title[130]; uint64_t bytes; uint64_t handle, call; int state; } g_wsInfo[WS_INFO_MAX];   // state 0 none, 1 asked, 2 known, 3 failed

static BOOL CALLBACK WsLockInit(PINIT_ONCE once, PVOID p, PVOID *ctx) { (void)once; (void)p; (void)ctx; InitializeCriticalSection(&g_wsLock); return TRUE; }

static int WsLoad(void)
{
    if (WS.ok) return 1;
    HMODULE m = GetModuleHandleA("steam_api64.dll");
    if (!m) return 0;
    __try {
        void *(*acc)(void) = (void *(*)(void))GetProcAddress(m, "SteamAPI_SteamUGC_v021");
        void *(*accU)(void) = (void *(*)(void))GetProcAddress(m, "SteamAPI_SteamUtils_v010");
        WS.ugc = acc ? acc() : NULL; WS.ut = accU ? accU() : NULL;
        if (!WS.ugc || !WS.ut) return 0;   // Steam not up yet: asked again next time
#define WSP(field, name) *(FARPROC *)&WS.field = GetProcAddress(m, name); if (!WS.field) { static int told; if (!told++) Log("workshop: steam_api64 lacks %s", name); return 0; }
        WSP(State, "SteamAPI_ISteamUGC_GetItemState");
        WSP(Install, "SteamAPI_ISteamUGC_GetItemInstallInfo");
        WSP(DlInfo, "SteamAPI_ISteamUGC_GetItemDownloadInfo");
        WSP(Subscribe, "SteamAPI_ISteamUGC_SubscribeItem");
        WSP(Download, "SteamAPI_ISteamUGC_DownloadItem");
        WSP(CreateQ, "SteamAPI_ISteamUGC_CreateQueryUGCDetailsRequest");
        WSP(SendQ, "SteamAPI_ISteamUGC_SendQueryUGCRequest");
        WSP(GetR, "SteamAPI_ISteamUGC_GetQueryUGCResult");
        WSP(Release, "SteamAPI_ISteamUGC_ReleaseQueryUGCRequest");
        WSP(Done, "SteamAPI_ISteamUtils_IsAPICallCompleted");
#undef WSP
    } __except (EXCEPTION_EXECUTE_HANDLER) { return 0; }
    InitOnceExecuteOnce(&g_wsOnce, WsLockInit, NULL, NULL);
    WS.ok = 1;
    Log("workshop: Steam's Workshop functions ready");
    return 1;
}

static uint64_t WsId(const char *name)   // "workshop:<id>[:...]" -> id, 0 if not one
{
    if (_strnicmp(name, "workshop:", 9) != 0) return 0;
    return _strtoui64(name + 9, NULL, 10);
}

static unsigned WsState(uint64_t id)
{
    unsigned s = 0;
    if (!WsLoad()) return 0;
    __try { s = WS.State(WS.ugc, id); } __except (EXCEPTION_EXECUTE_HANDLER) { s = 0; }
    return s;
}

// The installed version: Steam's timestamp of it (0 = not installed); file: the full path of the one file the game
// mounts (the install folder's first entry, as the game takes it), "" when unknown
static unsigned WsInstalled(uint64_t id, char *file, size_t fn)
{
    if (file && fn) file[0] = 0;
    if (!id || !WsLoad()) return 0;
    uint64_t size = 0; unsigned ts = 0; char folder[MAX_PATH] = ""; unsigned char ok = 0;
    __try { ok = WS.Install(WS.ugc, id, &size, folder, sizeof folder, &ts); } __except (EXCEPTION_EXECUTE_HANDLER) { ok = 0; }
    if (!ok) return 0;
    if (file && fn) {
        char pat[MAX_PATH]; WIN32_FIND_DATAA fd;
        _snprintf_s(pat, sizeof pat, _TRUNCATE, "%s\\*", folder);
        HANDLE h = FindFirstFileA(pat, &fd);
        if (h != INVALID_HANDLE_VALUE) {
            do {
                if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
                _snprintf_s(file, fn, _TRUNCATE, "%s\\%s", folder, fd.cFileName);
                break;
            } while (FindNextFileA(h, &fd));
            FindClose(h);
        }
    }
    return ts;
}

// Title and size from the details query (asked the first time; "" / 0 until Steam answers). Any thread.
static void WsInfo(uint64_t id, char *title, size_t tn, uint64_t *bytes)
{
    if (title && tn) title[0] = 0;
    if (bytes) *bytes = 0;
    if (!id || !WsLoad()) return;
    EnterCriticalSection(&g_wsLock);
    int i, free_ = -1;
    for (i = 0; i < WS_INFO_MAX; i++) { if (g_wsInfo[i].id == id) break; if (!g_wsInfo[i].id && free_ < 0) free_ = i; }
    if (i == WS_INFO_MAX) {   // first time: ask (all slots used: one not waiting for an answer, whose query is released)
        for (int k = 0; k < WS_INFO_MAX && free_ < 0; k++) if (g_wsInfo[k].state != 1) free_ = k;
        if (free_ < 0) { LeaveCriticalSection(&g_wsLock); return; }
        i = free_;
        memset(&g_wsInfo[i], 0, sizeof g_wsInfo[i]);
        g_wsInfo[i].id = id;
        __try {
            uint64_t ids[1] = { id };
            g_wsInfo[i].handle = WS.CreateQ(WS.ugc, ids, 1);
            g_wsInfo[i].call = g_wsInfo[i].handle ? WS.SendQ(WS.ugc, g_wsInfo[i].handle) : 0;
        } __except (EXCEPTION_EXECUTE_HANDLER) { g_wsInfo[i].call = 0; }
        g_wsInfo[i].state = g_wsInfo[i].call ? 1 : 3;
        if (g_wsInfo[i].state == 3) Log("workshop: details query for %llu couldn't be sent", (unsigned long long)id);
    }
    if (g_wsInfo[i].state == 1) {   // asked: answered yet?
        unsigned char failed = 0, done = 0;
        __try { done = WS.Done(WS.ut, g_wsInfo[i].call, &failed); } __except (EXCEPTION_EXECUTE_HANDLER) { done = 1; failed = 1; }
        if (done) {
            static unsigned char d[WS_DETAILS_SIZE + 0x200];
            memset(d, 0, sizeof d);
            unsigned char got = 0;
            __try { got = !failed && WS.GetR(WS.ugc, g_wsInfo[i].handle, 0, d); WS.Release(WS.ugc, g_wsInfo[i].handle); } __except (EXCEPTION_EXECUTE_HANDLER) { got = 0; }
            if (got) {
                memcpy(g_wsInfo[i].title, d + 0x18, 129); g_wsInfo[i].title[129] = 0; CleanText(g_wsInfo[i].title);
                int fsz; memcpy(&fsz, d + 0x2514, 4); g_wsInfo[i].bytes = fsz > 0 ? (uint64_t)fsz : 0;
                g_wsInfo[i].state = 2;
                Log("workshop: %llu is \"%s\" (%llu bytes)", (unsigned long long)id, g_wsInfo[i].title, (unsigned long long)g_wsInfo[i].bytes);
            } else { g_wsInfo[i].state = 3; Log("workshop: details query for %llu failed", (unsigned long long)id); }
        }
    }
    if (g_wsInfo[i].state == 2) {
        if (title && tn) strncpy_s(title, tn, g_wsInfo[i].title, _TRUNCATE);
        if (bytes) *bytes = g_wsInfo[i].bytes;
    }
    LeaveCriticalSection(&g_wsLock);
}
