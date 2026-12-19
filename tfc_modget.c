// tfc_modget.c: the host's mods (downloads, stage 2). #included by tfc_session.c after tfc_fmget.c.
//
// A join refused only over the mod list (same co-op release, game build and campaign) gets an offer when every difference
// can be fixed on this PC: the page's "mods" offer (S.fmOffer, the field a fan mission's offer uses). Each of the host's mods
// is (a) here already in the host's version (mods\<name>.kpf the same size), (b) in the cache (Saved Games\tfcoop_mods\
// <name>-<bytes>.kpf: a version swapped out or downloaded earlier), or (c) sent by the host. The host sends a mod only when it
// is one file in its mods folder, isn't one of the game's own (thiefee, t1rsfx, t1fixed, ttm_hd) or Taffer's Co-op itself,
// and its shareMods setting allows it (on: any mod; off: Taffer's packs only). Mods enabled here and not at the host are
// switched off (their files stay).
//
// The download is the fan mission's (tfc_fmget.c) with a list: hello want=mods:<a>,<b>; for each file M_FMINFO
// "<bytes>\n<name>.kpf\n", its M_FMDATA pieces and M_FMEND with its CRC, then the next file. fmSize/fmPos/fmAck count all
// the files' bytes together (the acknowledgements and the window don't restart per file). Files go to the cache.
//
// Then the page switches (tfcoop.mods_use in modscript.lua). It runs the console commands this file writes to
// tfengine\tfcoop\modplan.lua, in two steps, because the game holds a mounted mod's file open:
//   use1: mod_remove for each mod whose file changes, then mod_apply (the game lets go of those files);
//   use2: the files swapped (the one in mods\ goes to the cache under its own size, the host's version comes in), every
//         entry of the list removed and the host's added in reverse order (mod_add puts a mod at the top), then mod_apply
//         (remounts everything and writes cam_mod.ini; mod_apply = the remount a campaign load runs, 0x4A6440).
// Before the first change the player's own list is kept in Saved Games\tfcoop_mods\own.txt (format at MgOwnRead). Leaving
// co-op puts it back the same way (back1/back2, then back3 deletes own.txt: on Leave on the Co-op page, and on the main
// menu outside a session - also retried each second there until the proxy answers, for a restart after a crash).

#define MG_DIR      "tfcoop_mods"
#define MG_PLAN     "tfengine\\tfcoop\\modplan.lua"
#define MG_PLAN_MAX 65536

static const char *const MG_GAME[] = { "thiefee", "t1rsfx", "t1fixed", "ttm_hd", "tfcoop", NULL };   // never sent
static const char *const MG_OURS[] = { "tftools", "tfecon", "tfmusic", "tfmaps", "tfwheel", "tfvis", "tfroutes", "tfupgr", "tfengine", "tftweaks", NULL };   // (tftweaks since 0.22.0: its size differs with the light gem built)

static int MgIn(const char *const *l, const char *n) { for (; *l; l++) if (!_stricmp(*l, n)) return 1; return 0; }

// A mod name this file deals with: mods\<name>.kpf, in a console command between quotes, in a hello list (, and :) and in
// a mod_path line (+): plain characters only
static int ModNameOk(const char *n)
{
    if (WsId(n)) { for (const char *c = n + 9; *c; c++) if (!isdigit((unsigned char)*c)) return 0; return 1; }   // v57: "workshop:<id>"
    size_t k = strlen(n);
    if (!k || k > 80 || strstr(n, "..")) return 0;
    for (const char *c = n; *c; c++) if (!(isalnum((unsigned char)*c) || strchr(" _-.()'", *c))) return 0;
    return n[0] != ' ' && n[k - 1] != ' ' && n[k - 1] != '.';
}

static unsigned long long MgSize(const char *path)   // a file's size, 0 when there is none
{
    WIN32_FILE_ATTRIBUTE_DATA fa;
    if (!GetFileAttributesExA(path, GetFileExInfoStandard, &fa) || (fa.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) return 0;
    return ((unsigned long long)fa.nFileSizeHigh << 32) | fa.nFileSizeLow;
}
static void MgModPath(const char *name, char *out, size_t n) { _snprintf_s(out, n, _TRUNCATE, "%s\\mods\\%s.kpf", g_gameDir, name); }
static void MgCachePath(const char *name, unsigned long long b, char *out, size_t n) { _snprintf_s(out, n, _TRUNCATE, "%s\\" MG_DIR "\\%s-%llu.kpf", g_savedGames, name, b); }
static void MgOwnPath(char *out, size_t n) { _snprintf_s(out, n, _TRUNCATE, "%s\\" MG_DIR "\\own.txt", g_savedGames); }
static void MgDirMake(void) { char d[MAX_PATH]; _snprintf_s(d, sizeof d, _TRUNCATE, "%s\\" MG_DIR, g_savedGames); CreateDirectoryA(d, NULL); }

// name in a "a,b,c" or "a:1,b:2" list
static int MgListHas(const char *list, const char *name)
{
    size_t k = strlen(name);
    for (const char *p = list; p && *p; ) {
        const char *e = strchr(p, ',');
        size_t len = e ? (size_t)(e - p) : strlen(p);
        if (len >= k && !_strnicmp(p, name, k) && (len == k || p[k] == ':')) return 1;
        p = e ? e + 1 : NULL;
    }
    return 0;
}
static void MgAppend(char *list, size_t n, const char *item)
{
    size_t at = strlen(list);
    _snprintf_s(list + at, n - at, _TRUNCATE, "%s%s", at ? "," : "", item);
}

// Host (and BuildHello for every hello): 1 when this copy sends the mod to a joiner that lacks it
static int MgSendable(const char *name, unsigned long long *bytes, int shareAll)
{
    if (!ModNameOk(name) || MgIn(MG_GAME, name)) return 0;
    if (!shareAll && !MgIn(MG_OURS, name)) return 0;
    char p[MAX_PATH]; MgModPath(name, p, sizeof p);
    unsigned long long b = MgSize(p);
    if (!b || b > TFC_FM_MAX) return 0;
    if (bytes) *bytes = b;
    return 1;
}

// BuildHello, a mods download: "want=mods:<a>,<b>\n" (the names in S.modGet, without their sizes)
static void MgWantLine(char *out, size_t n)
{
    static char get[sizeof S.modGet];
    SesLock(); strcpy_s(get, sizeof get, S.modGet); SesUnlock();
    _snprintf_s(out, n, _TRUNCATE, "want=mods:");
    for (char *ctx = NULL, *tok = strtok_s(get, ",", &ctx); tok; tok = strtok_s(NULL, ",", &ctx)) {
        char *colon = strrchr(tok, ':'); if (colon) *colon = 0;
        size_t at = strlen(out);
        _snprintf_s(out + at, n - at, _TRUNCATE, "%s%s", out[at - 1] == ':' ? "" : ",", tok);
    }
    size_t at = strlen(out);
    _snprintf_s(out + at, n - at, _TRUNCATE, "\n");
}

// --- client: the offer ------------------------------------------------------------------------------------------------

// One name more in a list for a sentence ("a, b"; bytes > 0 adds its size: "a (15 MB)")
static void MgSayAdd(char *list, size_t n, const char *name, unsigned long long bytes)
{
    char item[160], sz[24] = "";
    if (bytes) { FmSizeText(bytes, sz, sizeof sz); _snprintf_s(item, sizeof item, _TRUNCATE, "%s (%s)", name, sz); }
    else strncpy_s(item, sizeof item, name, _TRUNCATE);
    size_t at = strlen(list);
    _snprintf_s(list + at, n - at, _TRUNCATE, "%s%s", at ? ", " : "", item);
}

static int MgOwnRead(char **text);   // (own.txt, below)
static int MgOwnLine(const char *own, const char *prefix, const char *name, unsigned long long *bytes);

// Start-up: versions left in the cache for 30 days go (a file's time is set when it goes there: MgSwap, ModFileEnd). The
// player's own files a switch moved there (own.txt "moved") always stay.
static void ModCachePrune(void)
{
    char pat[MAX_PATH], *own = NULL; WIN32_FIND_DATAA fd;
    _snprintf_s(pat, sizeof pat, _TRUNCATE, "%s\\" MG_DIR "\\*.kpf", g_savedGames);
    HANDLE h = FindFirstFileA(pat, &fd);
    if (h == INVALID_HANDLE_VALUE) return;
    MgOwnRead(&own);
    FILETIME now; GetSystemTimeAsFileTime(&now);
    ULARGE_INTEGER n, w; n.LowPart = now.dwLowDateTime; n.HighPart = now.dwHighDateTime;
    int gone = 0; unsigned long long freed = 0;
    do {
        if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
        w.LowPart = fd.ftLastWriteTime.dwLowDateTime; w.HighPart = fd.ftLastWriteTime.dwHighDateTime;
        if (n.QuadPart < w.QuadPart || n.QuadPart - w.QuadPart < 30ull * 24 * 3600 * 10000000ull) continue;
        char name[MAX_PATH]; strcpy_s(name, sizeof name, fd.cFileName);   // "<name>-<bytes>.kpf"
        char *dash = strrchr(name, '-'); if (!dash) continue;
        unsigned long long b = _strtoui64(dash + 1, NULL, 10), mine = 0; *dash = 0;
        if (own && MgOwnLine(own, "moved ", name, &mine) && mine == b) continue;   // the player's own: kept
        char path[MAX_PATH]; _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\" MG_DIR "\\%s", g_savedGames, fd.cFileName);
        if (DeleteFileA(path)) { gone++; freed += ((unsigned long long)fd.nFileSizeHigh << 32) | fd.nFileSizeLow; }
    } while (FindNextFileA(h, &fd));
    FindClose(h);
    free(own);
    if (gone) Log("mods: %d version(s) left in tfcoop_mods for 30 days removed (%llu MB)", gone, freed >> 20);
}

static void MgTouch(const char *path)   // the file's time = now (how long it has been in the cache)
{
    HANDLE h = CreateFileA(path, FILE_WRITE_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) return;
    FILETIME ft; GetSystemTimeAsFileTime(&ft);
    SetFileTime(h, NULL, NULL, &ft);
    CloseHandle(h);
}

// Test only (coop_run modmiss=<name> modget): the client treats that mod as missing here and downloads it (both copies of
// the game on one PC share the mods folder, so the file then only goes to the cache and the switch finds it in place)
static int MgMissTest(const char *name)
{
    char v[400];
    return GetEnvironmentVariableA("TFCOOP_MODGET_MISS", v, sizeof v) > 0 && MgListHas(v, name);   // (a comma list)
}

// A failed handshake (lock not held), after FmOfferSet: the "mods" offer when the mod list is all that differs and
// everything that differs can be fixed here. When something can't be, the refusal says why (no offer).
static void ModOfferSet(const char *mine, const char *theirs)
{
    static char a[TFC_MODS_MAX], b[TFC_MODS_MAX], send[TFC_MODS_MAX];   // session thread only
    static char get[sizeof S.modGet], swap[sizeof S.modSwap], target[sizeof S.modTarget];
    SesLock(); int taken = S.fmOffer[0] != 0; SesUnlock();
    if (taken) return;   // the campaign's offer first (FmOfferSet doesn't look at the mods); the mods' comes on the next join
    static const char *const keys[] = { "proto", "exe" };
    for (int i = 0; i < 2; i++) { HelloField(mine, keys[i], a, sizeof a); HelloField(theirs, keys[i], b, sizeof b); if (strcmp(a, b)) return; }
    {
        char fa[300], fb[300], why[300];
        HelloField(mine, "fm", fa, sizeof fa); HelloField(theirs, "fm", fb, sizeof fb);
        if (!FmSame(fa, fb, why, sizeof why)) return;
    }
    HelloField(mine, "mods", a, sizeof a); HelloField(theirs, "mods", b, sizeof b);
    if (!strcmp(a, b)) return;
    HelloField(theirs, "modsend", send, sizeof send);
    get[0] = swap[0] = target[0] = 0;
    static char ws[sizeof S.modWs];
    ws[0] = 0;
    static char sGet[600], sOn[600], sOff[600], sWs[600];   // what the fix does, by kind (names; downloads with their size)
    sGet[0] = sOn[0] = sOff[0] = sWs[0] = 0;
    unsigned long long total = 0;
    int nGet = 0, nCache = 0, nWs = 0;
    char bad[220] = "";
    for (char *ctx = NULL, *tok = strtok_s(b, ",", &ctx); tok && !bad[0]; tok = strtok_s(NULL, ",", &ctx)) {
        char *colon = strrchr(tok, ':');
        if (!colon) continue;
        *colon = 0;
        unsigned long long bytes = _strtoui64(colon + 1, NULL, 10);
        const char *name = tok;
        if (!ModNameOk(name)) { _snprintf_s(bad, sizeof bad, _TRUNCATE, "the host's mod \"%s\" can't be switched on from here", name); break; }
        if (strlen(target) + strlen(name) + 2 >= sizeof target) { strcpy_s(bad, sizeof bad, "the host's mod list is too long to copy"); break; }
        MgAppend(target, sizeof target, name);
        if (WsId(name)) {   // v57: a Steam Workshop mod: the same version here, or Steam brings it (the host never sends one)
            uint64_t id = WsId(name);
            unsigned here = WsInstalled(id, NULL, 0);
            if (here && here == bytes) { if (!MgListHas(a, name)) MgSayAdd(sOn, sizeof sOn, name, 0); continue; }
            if (!WsLoad()) { _snprintf_s(bad, sizeof bad, _TRUNCATE, "the host's mod %s comes from the Steam Workshop, and Steam isn't answering here", name); break; }
            char idt[24]; _snprintf_s(idt, sizeof idt, _TRUNCATE, "%llu", (unsigned long long)id);
            if (strlen(ws) + strlen(idt) + 2 >= sizeof ws) { strcpy_s(bad, sizeof bad, "too many Workshop mods to get at once"); break; }
            MgAppend(ws, sizeof ws, idt); nWs++;
            char t[130]; WsInfo(id, t, sizeof t, NULL);
            char item[200]; _snprintf_s(item, sizeof item, _TRUNCATE, "%s%s", t[0] ? t : name, here ? " (an update)" : "");
            MgSayAdd(sWs, sizeof sWs, item, 0);
            continue;
        }
        char p[MAX_PATH]; MgModPath(name, p, sizeof p);
        unsigned long long here = MgSize(p);
        int missTest = MgMissTest(name);   // test only: as if this PC had no file for it
        if (missTest) here = 0;
        if (bytes == 0) {   // not one .kpf file at the host (a folder): only the same folder here will do
            char d[MAX_PATH]; _snprintf_s(d, sizeof d, _TRUNCATE, "%s\\mods\\%s", g_gameDir, name);
            DWORD at = GetFileAttributesA(d);
            if (here || at == INVALID_FILE_ATTRIBUTES || !(at & FILE_ATTRIBUTE_DIRECTORY))
                _snprintf_s(bad, sizeof bad, _TRUNCATE, "%s is a folder in the host's mods folder, so it can't be sent. Copy it from them by hand", name);
            continue;
        }
        if (here == bytes) { if (!MgListHas(a, name)) MgSayAdd(sOn, sizeof sOn, name, 0); continue; }   // the same file here: only switched on
        char item[120]; _snprintf_s(item, sizeof item, _TRUNCATE, "%s:%llu", name, bytes);
        if (MgIn(MG_GAME, name)) {
            if (!_stricmp(name, "tfcoop")) strcpy_s(bad, sizeof bad, "Taffer's Co-op itself is a different version. Both players need the same release");
            else _snprintf_s(bad, sizeof bad, _TRUNCATE, "%s comes with the game, in a different version here. Both players need the same Thief update", name);
            break;
        }
        char c[MAX_PATH]; MgCachePath(name, bytes, c, sizeof c);
        if (!missTest && MgSize(c) == bytes) { MgAppend(swap, sizeof swap, item); nCache++; MgSayAdd(sOn, sizeof sOn, name, 0); continue; }   // swapped out here before
        if (!MgListHas(send, name)) {
            _snprintf_s(bad, sizeof bad, _TRUNCATE, "the host doesn't share %s (Share mods in their Settings)", name);
            break;
        }
        if (strlen(get) + strlen(item) + 2 >= sizeof get) { strcpy_s(bad, sizeof bad, "too many mods to download at once"); break; }
        MgAppend(get, sizeof get, item); MgAppend(swap, sizeof swap, item);
        total += bytes; nGet++;
        MgSayAdd(sGet, sizeof sGet, name, bytes);
    }
    {   // the mods only this PC has enabled are switched off
        static char mine2[TFC_MODS_MAX]; strcpy_s(mine2, sizeof mine2, a);
        for (char *ctx = NULL, *tok = strtok_s(mine2, ",", &ctx); tok; tok = strtok_s(NULL, ",", &ctx)) {
            char *colon = strrchr(tok, ':'); if (colon) *colon = 0;
            if (!MgListHas(target, tok)) MgSayAdd(sOff, sizeof sOff, tok, 0);
        }
    }
    if (!bad[0] && !MgListHas(target, "tfcoop"))   // the switch would turn co-op itself off here
        strcpy_s(bad, sizeof bad, "Taffer's Co-op isn't in the host's mod list");
    if (bad[0]) {
        Log("modget: no offer - %s", bad);
        SesLock();
        if (!strcmp(S.phase, "mismatch")) { size_t at = strlen(S.msg); _snprintf_s(S.msg + at, sizeof S.msg - at, _TRUNCATE, " It can't be fixed from here: %s.", bad); S.dirty = 1; }
        SesUnlock();
        return;
    }
    char size[24] = "";
    if (nGet) FmSizeText(total, size, sizeof size);
    char sum[600] = "", part[4][620]; int np = 0;   // "The fix downloads a (15 MB), gets b from the Steam Workshop, switches on c and switches off d."
    if (sGet[0]) _snprintf_s(part[np++], sizeof part[0], _TRUNCATE, "downloads %s", sGet);
    if (sWs[0]) _snprintf_s(part[np++], sizeof part[0], _TRUNCATE, "subscribes you to %s on the Steam Workshop", sWs);
    if (sOn[0]) _snprintf_s(part[np++], sizeof part[0], _TRUNCATE, "switches on %s", sOn);
    if (sOff[0]) _snprintf_s(part[np++], sizeof part[0], _TRUNCATE, "switches off %s", sOff);
    if (np) {
        char list[1300] = "";
        for (int i = 0; i < np; i++) {
            if (i) strncat_s(list, sizeof list, i == np - 1 ? " and " : ", ", _TRUNCATE);
            strncat_s(list, sizeof list, part[i], _TRUNCATE);
        }
        _snprintf_s(sum, sizeof sum, _TRUNCATE, "The fix %s. Your own mods come back when you leave%s.", list, nWs ? "; Workshop mods stay subscribed" : "");
    } else strcpy_s(sum, sizeof sum, "The fix puts your mods in the host's order. Your own order comes back when you leave.");
    SesLock();
    strcpy_s(S.modSum, sizeof S.modSum, sum);
    strcpy_s(S.fmOffer, sizeof S.fmOffer, "mods");
    strcpy_s(S.fmLabel, sizeof S.fmLabel, "the host's mods");
    S.fmFile[0] = 0; strcpy_s(S.fmSize, sizeof S.fmSize, size); S.fmBytes = total;
    strcpy_s(S.modGet, sizeof S.modGet, get); strcpy_s(S.modSwap, sizeof S.modSwap, swap); strcpy_s(S.modTarget, sizeof S.modTarget, target);
    strcpy_s(S.modWs, sizeof S.modWs, ws);
    S.modFlow = 1; S.fmOfferSeq++; S.dirty = 1;
    SesUnlock();
    Log("modget: offer - %d to download (%s), %d from the cache, %d from the Steam Workshop (%s); the host's list: %s", nGet, nGet ? size : "nothing", nCache, nWs, nWs ? ws : "none", target);
}

static void WsModsBegin(void);   // tfc_fmget.c: the host's Workshop mods from Steam, one after another
// The host's files are here (or none were needed): the Workshop mods from Steam next, or the switch
static void ModAfterFiles(void)
{
    SesLock(); int ws = S.modWs[0] != 0; SesUnlock();
    if (ws) { WsModsBegin(); return; }
    ModReady("Downloaded the host's mods. Switching to them, then joining again...");
}

// The page has what it needs: switch (modscript.lua tfcoop.mods_use), then join again
static void ModReady(const char *msg)
{
    SesLock();
    S.xferDir = 0; S.fmOffer[0] = 0; S.modFlow = 1; S.modDoneSeq++;
    SesSet("fmready", "%s", msg);
    SesUnlock();
    InterlockedExchange(&g_fmWant, 0);
}

// --- host ---------------------------------------------------------------------------------------------------------------

// The next file of the current peer's list: opened and announced. 0 = it failed (the connection is closed).
static int ModServeNext(void)
{
    char name[128] = "";
    {   // the first name off the queue
        char *c = strchr(CUR.fmQ, ',');
        size_t k = c ? (size_t)(c - CUR.fmQ) : strlen(CUR.fmQ);
        if (k >= sizeof name) k = sizeof name - 1;
        memcpy(name, CUR.fmQ, k); name[k] = 0;
        memmove(CUR.fmQ, c ? c + 1 : CUR.fmQ + strlen(CUR.fmQ), strlen(c ? c + 1 : CUR.fmQ + strlen(CUR.fmQ)) + 1);
    }
    char path[MAX_PATH]; MgModPath(name, path, sizeof path);
    HANDLE h = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, NULL);
    LARGE_INTEGER sz; sz.QuadPart = 0;
    if (h == INVALID_HANDLE_VALUE || !GetFileSizeEx(h, &sz) || sz.QuadPart <= 0) {
        Log("modget: ERROR %s can't be opened (%lu)", path, GetLastError());
        if (h != INVALID_HANDLE_VALUE) CloseHandle(h);
        char t[200]; _snprintf_s(t, sizeof t, _TRUNCATE, "The host's game couldn't open its mod %s.", name);
        SendMsg(M_BUSY, t, (unsigned)strlen(t));
        CloseConn();
        return 0;
    }
    if (CUR.fmHandle && CUR.fmHandle != INVALID_HANDLE_VALUE) CloseHandle(CUR.fmHandle);
    CUR.fmHandle = h; CUR.fmCrc = 0; CUR.fmIdx++;
    CUR.fmFileEnd = CUR.fmPos + (unsigned long long)sz.QuadPart;
    _snprintf_s(CUR.fmName, sizeof CUR.fmName, _TRUNCATE, "%s.kpf", name);
    char info[200]; _snprintf_s(info, sizeof info, _TRUNCATE, "%llu\n%s\n", (unsigned long long)sz.QuadPart, CUR.fmName);
    SendMsg(M_FMINFO, info, (unsigned)strlen(info));
    Log("modget: sending %s (%lld bytes) to %s", CUR.fmName, sz.QuadPart, CUR.name);
    return 1;
}

// A hello with want=mods:<a>,<b> (key checked): send them, or say why not
static void ModServeBegin(const char *who, const char *list)
{
    static char q[sizeof ((Peer *)0)->fmQ], l[TFC_MODS_MAX], mine[TFC_MODS_MAX];   // session thread only
    char why[220] = ""; unsigned long long total = 0; int n = 0;
    int all; SesLock(); all = strcmp(S.shareMods, "off") != 0; SesUnlock();
    HelloField(g_myHello, "mods", mine, sizeof mine);   // only what we have enabled
    q[0] = 0;
    strncpy_s(l, sizeof l, list, _TRUNCATE);
    for (char *ctx = NULL, *tok = strtok_s(l, ",", &ctx); tok && !why[0]; tok = strtok_s(NULL, ",", &ctx)) {
        unsigned long long b = 0;
        if (!MgListHas(mine, tok) || !MgSendable(tok, &b, all)) {
            _snprintf_s(why, sizeof why, _TRUNCATE, "The host can't send %s. It may have changed since you joined; join again.", ModNameOk(tok) ? tok : "a mod");
            break;
        }
        if (strlen(q) + strlen(tok) + 2 >= sizeof q) { strcpy_s(why, sizeof why, "Too many mods asked for at once."); break; }
        MgAppend(q, sizeof q, tok);
        total += b; n++;
    }
    if (!why[0] && !n) strcpy_s(why, sizeof why, "No mods were asked for.");
    if (why[0]) {
        Log("modget: %s asked for our mods - refused (%s)", who, why);
        SendMsg(M_BUSY, why, (unsigned)strlen(why));
        CloseConnGently();
        return;
    }
    CUR.fm = 1; CUR.fmKind = 1; CUR.fmSize = total; CUR.fmPos = CUR.fmAck = 0; CUR.fmFileEnd = 0; CUR.fmIdx = 0;
    strcpy_s(CUR.fmQ, sizeof CUR.fmQ, q);
    strcpy_s(CUR.name, sizeof CUR.name, who);
    Log("modget: %s downloads %d of our mods (%llu bytes): %s", who, n, total, q);
    if (!ModServeNext()) return;
    char sz[24]; FmSizeText(total, sz, sizeof sz);
    SesLock(); SesSet(S.peer ? NULL : "listening", n == 1 ? "%s is downloading %d mod (%s) from you." : "%s is downloading %d mods (%s) from you.", who, n, sz); SesUnlock();
}

// --- client: the files ------------------------------------------------------------------------------------------------

// The n-th (from 0) "name:bytes" of a list: 1 and its parts
static int MgNth(const char *list, int i, char *name, size_t nn, unsigned long long *bytes)
{
    for (const char *p = list; p && *p; i--) {
        const char *e = strchr(p, ',');
        size_t len = e ? (size_t)(e - p) : strlen(p);
        if (i == 0) {
            char item[160]; if (len >= sizeof item) return 0;
            memcpy(item, p, len); item[len] = 0;
            char *colon = strrchr(item, ':'); if (!colon) return 0;
            *colon = 0; *bytes = _strtoui64(colon + 1, NULL, 10);
            strncpy_s(name, nn, item, _TRUNCATE);
            return 1;
        }
        p = e ? e + 1 : NULL;
    }
    return 0;
}

static void ModInfo(const char *p, unsigned len)   // M_FMINFO on a mods download
{
    char t[300]; unsigned m = len < sizeof t - 1 ? len : (unsigned)sizeof t - 1;
    memcpy(t, p, m); t[m] = 0;
    char *nl = strchr(t, '\n'), file[128] = "";
    unsigned long long bytes = _strtoui64(t, NULL, 10);
    if (nl) { char *e = strchr(nl + 1, '\n'); if (e) *e = 0; strncpy_s(file, sizeof file, nl + 1, _TRUNCATE); }
    static char get[sizeof S.modGet];
    unsigned long long total;
    SesLock(); strcpy_s(get, sizeof get, S.modGet); total = S.fmBytes; SesUnlock();
    char name[128] = "", want[140]; unsigned long long expect = 0;
    int known = MgNth(get, CUR.fmIdx, name, sizeof name, &expect);
    _snprintf_s(want, sizeof want, _TRUNCATE, "%s.kpf", name);
    if (!known || _stricmp(file, want) || bytes != expect || !ModNameOk(name)) {
        Log("modget: ERROR the host offers \"%s\" (%llu bytes), expected %s (%llu bytes)", file, bytes, known ? want : "nothing", expect);
        FmFail("the host sent something other than the mods it named.");
        return;
    }
    MgDirMake();
    if (CUR.fmIdx == 0) {
        char dir[MAX_PATH]; _snprintf_s(dir, sizeof dir, _TRUNCATE, "%s\\" MG_DIR, g_savedGames);
        ULARGE_INTEGER freeB;
        if (GetDiskFreeSpaceExA(dir, &freeB, NULL, NULL) && freeB.QuadPart < total + (64ull << 20)) {
            char need[24]; FmSizeText(total, need, sizeof need);
            char why[160]; _snprintf_s(why, sizeof why, _TRUNCATE, "there isn't enough free space for them (they need %s).", need);
            FmFail(why);
            return;
        }
        CUR.fmSize = total; CUR.fmPos = CUR.fmAck = 0;
        char sz[24]; FmSizeText(total, sz, sizeof sz);
        SesLock(); S.xferDir = 2; S.xferDone = 0; S.xferTotal = (unsigned)total; SesSet("downloading", "Downloading the host's mods (%s)...", sz); SesUnlock();
    }
    char part[MAX_PATH]; MgCachePath(name, bytes, part, sizeof part);
    strcat_s(part, sizeof part, ".part");
    HANDLE h = CreateFileA(part, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_FLAG_SEQUENTIAL_SCAN, NULL);
    if (h == INVALID_HANDLE_VALUE) {
        char why[160]; _snprintf_s(why, sizeof why, _TRUNCATE, "%s couldn't be saved (Windows error %lu).", want, GetLastError());
        FmFail(why);
        return;
    }
    CUR.fmHandle = h; CUR.fmCrc = 0; CUR.fmIdx++;
    CUR.fmFileEnd = CUR.fmPos + bytes;
    strcpy_s(CUR.fmName, sizeof CUR.fmName, want); strcpy_s(CUR.fmPart, sizeof CUR.fmPart, part);
    Log("modget: downloading %s (%llu bytes) to %s", want, bytes, part);
}

static void ModFileEnd(unsigned crc)   // M_FMEND on a mods download, the file whole and closed (tfc_fmget.c FmEnd)
{
    char final[MAX_PATH]; size_t k = strlen(CUR.fmPart);
    strcpy_s(final, sizeof final, CUR.fmPart);
    if (k > 5) final[k - 5] = 0;   // without ".part"
    if (!MoveFileExA(CUR.fmPart, final, MOVEFILE_REPLACE_EXISTING)) {
        char why[160]; _snprintf_s(why, sizeof why, _TRUNCATE, "%s couldn't take its place (Windows error %lu).", CUR.fmName, GetLastError());
        FmFail(why);
        return;
    }
    CUR.fmPart[0] = 0;
    Log("modget: %s downloaded (CRC %08X)", final, crc);
    static char get[sizeof S.modGet];
    SesLock(); strcpy_s(get, sizeof get, S.modGet); SesUnlock();
    char name[128]; unsigned long long b;
    if (MgNth(get, CUR.fmIdx, name, sizeof name, &b)) return;   // the next one comes
    CUR.fmDone = 1;
    Log("modget: all %d mods downloaded", CUR.fmIdx);
    ModAfterFiles();
    CloseConnGently(); TunStop();
}

// --- the switch (game thread: the page's console commands) ------------------------------------------------------------

static int MgLineHas(const char *line, const char *entry)   // an entry of a '+' list, exactly (the game compares so)
{
    size_t k = strlen(entry);
    for (const char *p = line; p && *p; ) {
        const char *e = strchr(p, '+');
        size_t len = e ? (size_t)(e - p) : strlen(p);
        if (len == k && !strncmp(p, entry, k)) return 1;
        p = e ? e + 1 : NULL;
    }
    return 0;
}

static char g_mgPlan[MG_PLAN_MAX];   // game thread
static size_t g_mgAt;
static int MgSafe(const char *s) { return !strpbrk(s, "\"]\r\n"); }   // fits a console argument and a Lua [[ ]] string
static void MgCmd(const char *fmt, const char *arg)
{
    char c[400]; _snprintf_s(c, sizeof c, _TRUNCATE, fmt, arg);
    _snprintf_s(g_mgPlan + g_mgAt, sizeof g_mgPlan - g_mgAt, _TRUNCATE, "[[%s]], ", c);
    g_mgAt = strlen(g_mgPlan);
}
static void MgPlanOut(const char *nonce, const char *step, int active, const char *fail)
{
    static char out[MG_PLAN_MAX + 600];
    char f[300] = ""; if (fail) { strncpy_s(f, sizeof f, fail, _TRUNCATE); for (char *c = f; *c; c++) if (*c == '"' || *c == '\\' || *c == '\n') *c = '\''; }
    int n = _snprintf_s(out, sizeof out, _TRUNCATE, "tfc_modplan = { nonce = \"%s\", step = \"%s\", active = %s, fail = \"%s\", cmds = { %s} }\n",
                        nonce, step, active ? "true" : "false", f, g_mgPlan);
    if (n > 0) WriteWholeFile(MG_PLAN, out, (DWORD)n);
    if (fail) Log("mods: %s - %s", step, fail);
}

// own.txt: the player's own list and the files swapped since. Lines: "path <mod_path>"; "moved <name> <bytes>" = the size
// of the player's own file of that mod before the first swap (0: there was none), written BEFORE the swap; "in <name>
// <bytes>" = a version a swap put in mods\ (the last one counts). Names may hold spaces: the number is after the last.
static int MgOwnRead(char **text) { char p[MAX_PATH]; DWORD sz; MgOwnPath(p, sizeof p); return ReadWholeFile(p, text, &sz); }
static int MgOwnLine(const char *own, const char *prefix, const char *name, unsigned long long *bytes)   // the last such line
{
    int found = 0;
    size_t pl = strlen(prefix);
    for (const char *p = own; p && *p; ) {
        const char *e = strchr(p, '\n');
        size_t len = e ? (size_t)(e - p) : strlen(p);
        if (len > pl && len < 200 && !strncmp(p, prefix, pl)) {
            char l[200]; memcpy(l, p + pl, len - pl); l[len - pl] = 0;
            char *sp = strrchr(l, ' ');
            if (sp) { *sp = 0; if (!_stricmp(l, name)) { *bytes = _strtoui64(sp + 1, NULL, 10); found = 1; } }
        }
        p = e ? e + 1 : NULL;
    }
    return found;
}
static int MgOwnAppend(char **own, const char *line)   // to the text and the file; 0 = not written
{
    size_t ol = strlen(*own), al = strlen(line);
    char *all = (char *)malloc(ol + al + 1);
    if (!all) return 0;
    memcpy(all, *own, ol); memcpy(all + ol, line, al + 1);
    char p[MAX_PATH]; MgOwnPath(p, sizeof p);
    if (!WriteWholeFile(p, all, (DWORD)(ol + al))) { free(all); return 0; }
    free(*own); *own = all;
    return 1;
}

// Swap a mod's file: the one in mods\ (if any) to the cache under its size, then cache\<name>-<want>.kpf in (want 0: none
// comes in). When the second move fails the first is undone, so the player's file never ends up only in the cache.
// 1 = done; 0 = why says what failed.
static int MgSwap(const char *name, unsigned long long want, char *why, size_t wn)
{
    char mp[MAX_PATH], cp[MAX_PATH], back[MAX_PATH] = "";
    MgModPath(name, mp, sizeof mp);
    unsigned long long cur = MgSize(mp);
    if (cur == want) return 1;
    MgDirMake();
    if (cur) {
        MgCachePath(name, cur, back, sizeof back);
        if (!MoveFileExA(mp, back, MOVEFILE_REPLACE_EXISTING | MOVEFILE_COPY_ALLOWED)) {
            _snprintf_s(why, wn, _TRUNCATE, "%s.kpf couldn't be moved out of the mods folder (Windows error %lu)", name, GetLastError());
            return 0;
        }
        MgTouch(back);
        Log("mods: mods\\%s.kpf (%llu bytes) kept as %s", name, cur, back);
    }
    if (want) {
        MgCachePath(name, want, cp, sizeof cp);
        if (!MoveFileExA(cp, mp, MOVEFILE_COPY_ALLOWED)) {
            DWORD err = GetLastError();
            _snprintf_s(why, wn, _TRUNCATE, "%s.kpf couldn't be put in the mods folder (Windows error %lu)", name, err);
            if (back[0] && !MoveFileExA(back, mp, MOVEFILE_COPY_ALLOWED)) Log("mods: ERROR %s.kpf couldn't go back either - it is in %s", name, back);
            return 0;
        }
        Log("mods: mods\\%s.kpf is now the %llu-byte version", name, want);
    }
    return 1;
}

static int MgSameVolume(const char *a, const char *b)
{
    char va[MAX_PATH], vb[MAX_PATH];
    return GetVolumePathNameA(a, va, sizeof va) && GetVolumePathNameA(b, vb, sizeof vb) && !_stricmp(va, vb);
}
static int MgRoomFor(const char *dir, unsigned long long bytes)   // free space for that much, and 64 MB more
{
    ULARGE_INTEGER f;
    return !bytes || !GetDiskFreeSpaceExA(dir, &f, NULL, NULL) || f.QuadPart >= bytes + (64ull << 20);
}

// The mod_path entries of cam_mod.ini as the game wrote them (mod_apply saves it): 1 a line, 0 none (no mods), -1 unreadable
static int MgCurrentLine(char *line, size_t n)
{
    char ini[MAX_PATH], *t = NULL; DWORD sz = 0;
    line[0] = 0;
    _snprintf_s(ini, sizeof ini, _TRUNCATE, "%s\\cam_mod.ini", g_savedGames);
    if (!ReadWholeFile(ini, &t, &sz)) return -1;
    int ok = ModPathLine(t, line, n);
    free(t);
    return ok;
}

// tfcoop_modplan <step> <nonce> (the page, modscript.lua tfcoop.mod_run): writes tfengine\tfcoop\modplan.lua - the console
// commands for the step, and whether anything was to be done (active) or what failed. Steps: use1, use2 (switch to the
// host's list), back1, back2 (the player's own again), back3 (own.txt goes, once back2's commands have run), done (logs).
static void __cdecl CmdModPlan(const char *arg)
{
    char step[16] = "", nonce[24] = "";
    if (arg) sscanf_s(arg, "%15s %23s", step, (unsigned)sizeof step, nonce, (unsigned)sizeof nonce);
    for (char *c = nonce; *c; c++) if (!isalnum((unsigned char)*c)) *c = '_';
    g_mgPlan[0] = 0; g_mgAt = 0;
    if (!g_savedGames[0] || !g_gameDir[0]) { MgPlanOut(nonce, step, 0, "the co-op files aren't ready yet"); return; }   // (the session thread sets g_savedGames; g_gameDir: at load, tfc_engine.c)
    static char line[TFC_MODPATH_MAX], swap[sizeof S.modSwap], target[sizeof S.modTarget], tl[TFC_MODPATH_MAX];
    int lineOk = MgCurrentLine(line, sizeof line);
    SesLock(); strcpy_s(swap, sizeof swap, S.modSwap); strcpy_s(target, sizeof target, S.modTarget); SesUnlock();
    char ownPath[MAX_PATH]; MgOwnPath(ownPath, sizeof ownPath);
    char *own = NULL; int haveOwn = MgOwnRead(&own);
    char why[300] = "";
    int active = 0;

    if (!strcmp(step, "use1") || !strcmp(step, "use2")) {
        if (!target[0]) { MgPlanOut(nonce, step, 0, "nothing to switch to"); free(own); return; }
        if (lineOk < 0) { MgPlanOut(nonce, step, 0, "your mod list (cam_mod.ini) couldn't be read"); free(own); return; }
        if (!haveOwn) {   // the player's own list, before the first change
            MgDirMake();
            static char body[TFC_MODPATH_MAX + 16];
            int n = _snprintf_s(body, sizeof body, _TRUNCATE, "path %s\n", line);
            if (n < 0 || !WriteWholeFile(ownPath, body, (DWORD)n)) { MgPlanOut(nonce, step, 0, "the list of your own mods couldn't be kept"); free(own); return; }
            Log("mods: your own list kept (%s)", line);
            own = _strdup(body); haveOwn = 1;
            if (!own) { MgPlanOut(nonce, step, 0, "out of memory"); return; }
        }
        active = 1;
        if (!strcmp(step, "use1")) {   // let go of the files that change
            int any = 0;
            for (char *ctx = NULL, *tok = strtok_s(swap, ",", &ctx); tok; tok = strtok_s(NULL, ",", &ctx)) {
                char *colon = strrchr(tok, ':'); if (colon) *colon = 0;
                char e[140]; _snprintf_s(e, sizeof e, _TRUNCATE, "kpf:/mods/%s", tok);
                if (MgLineHas(line, e)) { MgCmd("mod_remove \"%s\"", e); any = 1; }
            }
            if (any) MgCmd("%s", "mod_apply");
        } else {   // the files, then the host's list
            {   // room first: between two drives a move is a copy
                static char sw[sizeof S.modSwap]; strcpy_s(sw, sizeof sw, swap);
                unsigned long long in = 0, out = 0;
                for (char *ctx = NULL, *tok = strtok_s(sw, ",", &ctx); tok; tok = strtok_s(NULL, ",", &ctx)) {
                    char *colon = strrchr(tok, ':'); if (!colon) continue;
                    *colon = 0;
                    char mp[MAX_PATH]; MgModPath(tok, mp, sizeof mp);
                    unsigned long long want = _strtoui64(colon + 1, NULL, 10), cur = MgSize(mp);
                    if (cur != want) { in += want; out += cur; }
                }
                char mods[MAX_PATH], cache[MAX_PATH];
                _snprintf_s(mods, sizeof mods, _TRUNCATE, "%s\\mods\\", g_gameDir); _snprintf_s(cache, sizeof cache, _TRUNCATE, "%s\\" MG_DIR "\\", g_savedGames);
                if (!MgSameVolume(mods, cache) && (!MgRoomFor(mods, in) || !MgRoomFor(cache, out)))
                    strcpy_s(why, sizeof why, "there isn't enough free space to swap the mod files");
            }
            for (char *ctx = NULL, *tok = strtok_s(swap, ",", &ctx); tok && !why[0]; tok = strtok_s(NULL, ",", &ctx)) {
                char *colon = strrchr(tok, ':'); if (!colon) continue;
                *colon = 0;
                unsigned long long want = _strtoui64(colon + 1, NULL, 10), prev;
                if (!ModNameOk(tok)) continue;
                char mp[MAX_PATH], l[200]; MgModPath(tok, mp, sizeof mp);
                unsigned long long cur = MgSize(mp);
                if (cur == want) continue;
                if (!MgOwnLine(own, "moved ", tok, &prev)) {   // the first swap of this mod: its own file is remembered first
                    _snprintf_s(l, sizeof l, _TRUNCATE, "moved %s %llu\n", tok, cur);
                    if (!MgOwnAppend(&own, l)) { strcpy_s(why, sizeof why, "the list of your own mods couldn't be kept"); break; }
                }
                if (!MgSwap(tok, want, why, sizeof why)) break;
                _snprintf_s(l, sizeof l, _TRUNCATE, "in %s %llu\n", tok, want);
                if (!MgOwnAppend(&own, l)) Log("mods: ERROR own.txt not updated for %s", tok);   // (back2 then swaps it back anyway)
            }
            if (!why[0]) {
                strcpy_s(tl, sizeof tl, line);
                for (char *ctx = NULL, *tok = strtok_s(tl, "+", &ctx); tok; tok = strtok_s(NULL, "+", &ctx)) if (MgSafe(tok)) MgCmd("mod_remove \"%s\"", tok);
                // the host's list, last first: mod_add puts each at the top
                const char *names[80]; int n = 0;
                for (char *ctx = NULL, *tok = strtok_s(target, ",", &ctx); tok && n < 80; tok = strtok_s(NULL, ",", &ctx)) names[n++] = tok;
                for (int i = n - 1; i >= 0; i--) {   // v57: a Steam Workshop mod's entry is "workshop:<id>" as it is
                    char e[140]; _snprintf_s(e, sizeof e, _TRUNCATE, WsId(names[i]) ? "%s" : "kpf:/mods/%s", names[i]);
                    MgCmd("mod_add \"%s\"", e);
                }
                MgCmd("%s", "mod_apply");
            }
        }
    } else if (!strcmp(step, "back1") || !strcmp(step, "back2") || !strcmp(step, "back3")) {
        if (!haveOwn) { MgPlanOut(nonce, step, 0, NULL); return; }   // nothing was changed
        active = 1;
        static char ol[MG_PLAN_MAX]; strncpy_s(ol, sizeof ol, own, _TRUNCATE);
        char path[TFC_MODPATH_MAX] = "";
        if (!strncmp(own, "path ", 5)) { const char *e = strchr(own, '\n'); size_t k = e ? (size_t)(e - own - 5) : strlen(own + 5); if (k >= sizeof path) k = sizeof path - 1; memcpy(path, own + 5, k); path[k] = 0; }
        if (!strcmp(step, "back3")) {   // back2's commands have run: the record goes
            if (DeleteFileA(ownPath)) Log("mods: your own list is back (%s)", path);
            else _snprintf_s(why, sizeof why, _TRUNCATE, "own.txt couldn't be removed (Windows error %lu)", GetLastError());
        } else if (lineOk < 0) {
            strcpy_s(why, sizeof why, "your mod list (cam_mod.ini) couldn't be read");
        } else if (!strcmp(step, "back1")) {
            int any = 0;
            for (char *ctx = NULL, *l = strtok_s(ol, "\n", &ctx); l; l = strtok_s(NULL, "\n", &ctx)) {
                char name[128]; if (strncmp(l, "moved ", 6)) continue;
                strncpy_s(name, sizeof name, l + 6, _TRUNCATE); char *sp = strrchr(name, ' '); if (sp) *sp = 0;
                char e[140]; _snprintf_s(e, sizeof e, _TRUNCATE, "kpf:/mods/%s", name);
                if (ModNameOk(name) && MgLineHas(line, e)) { MgCmd("mod_remove \"%s\"", e); any = 1; }
            }
            if (any) MgCmd("%s", "mod_apply");
        } else {
            for (char *ctx = NULL, *l = strtok_s(ol, "\n", &ctx); l; l = strtok_s(NULL, "\n", &ctx)) {
                char name[128]; if (strncmp(l, "moved ", 6)) continue;
                strncpy_s(name, sizeof name, l + 6, _TRUNCATE); char *sp = strrchr(name, ' '); if (!sp) continue;
                *sp = 0; unsigned long long want = _strtoui64(sp + 1, NULL, 10), last = 0;
                if (!ModNameOk(name)) continue;
                char cp[MAX_PATH], mp[MAX_PATH]; MgCachePath(name, want, cp, sizeof cp); MgModPath(name, mp, sizeof mp);
                unsigned long long cur = MgSize(mp);
                if (cur == want) continue;
                if (MgOwnLine(own, "in ", name, &last) && cur != last) {   // changed while switched (a new version installed): theirs now
                    Log("mods: %s.kpf (%llu bytes) is neither your own nor the host's version - left as it is", name, cur);
                    continue;
                }
                if (want && MgSize(cp) != want) { Log("mods: ERROR your own %s.kpf (%llu bytes) isn't in %s any more - left as it is", name, want, cp); continue; }
                if (!MgSwap(name, want, why, sizeof why)) break;
            }
            if (!why[0]) {
                strcpy_s(tl, sizeof tl, line);
                for (char *ctx = NULL, *tok = strtok_s(tl, "+", &ctx); tok; tok = strtok_s(NULL, "+", &ctx)) if (MgSafe(tok)) MgCmd("mod_remove \"%s\"", tok);
                const char *ents[80]; int n = 0;
                for (char *ctx = NULL, *tok = strtok_s(path, "+", &ctx); tok && n < 80; tok = strtok_s(NULL, "+", &ctx)) if (MgSafe(tok)) ents[n++] = tok;
                for (int i = n - 1; i >= 0; i--) MgCmd("mod_add \"%s\"", ents[i]);
                MgCmd("%s", "mod_apply");
            }
        }
    } else if (!strcmp(step, "done")) {   // after a switch: what the game has now
        Log("mods: the game's list now: %s", line);
        SesLock(); S.dirty = 1; SesUnlock();
    } else { MgPlanOut(nonce, step, 0, "unknown step"); free(own); return; }
    free(own);
    MgPlanOut(nonce, step, active, why[0] ? why : NULL);
    if (!why[0] && g_mgPlan[0]) Log("mods: %s: %s", step, g_mgPlan);
}
