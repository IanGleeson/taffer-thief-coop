// tfc_fmget.c: a fan mission from the host (campaign check, stage 1 of downloads). #included by tfc_session.c.
//
// After a handshake that failed only on the campaign, the client's page offers what fixes it (S.fmOffer):
//   "get"   the host plays a fan mission this PC doesn't have (or has in another version): download it;
//   "load"  this PC has that same file: load it (the page: mod_fm_list, thief.select_campaign, thief.load_campaign);
//   "reset" the host plays the original campaign: load it (the page: thief.select_campaign("The Dark Project"), the name
//           the game's Campaign list gives it; thief.load_campaign then runs mod_fm_reset, 0x2AADF0).
// A download is its own connection to the host: the join again (same code or address), with want=fm in our hello.
// The host doesn't open a session for it: it answers M_FMINFO ("<bytes>\n<file>\n"), then the file in M_FMDATA pieces,
// then M_FMEND (CRC-32), and the client closes. The client acknowledges what it has written (M_FMACK, every MB): the
// host keeps at most TFC_FM_WINDOW unacknowledged, and the acks keep its 30 s silence limit away. The file goes to
// fms\<file>.part and becomes fms\<file> once whole (an older copy of it is replaced). The page then loads it and joins
// again. Only a fan mission that is one file in the host's fms folder (.kpf or .zip) is sent; a Workshop one isn't.

#define TFC_FM_CHUNK   (128u * 1024)         // one M_FMDATA (under PumpRx's 200000-byte "a save on its way" bar)
#define TFC_FM_WINDOW  (8ull << 20)          // sent but not yet acknowledged
#define TFC_FM_ACK     (1u << 20)            // the client acknowledges every MB
#define TFC_FM_MAX     0xFFFF0000ull         // the page's progress fields are 32-bit: under 4 GB

static volatile LONG g_wsReq;     // a Workshop download asked by the page (game thread -> session thread, WsPump)
// the host's mods (tfc_modget.c, included after this file): the same connection carries a list of files
static int ModServeNext(void);
static void ModInfo(const char *p, unsigned len);
static void ModFileEnd(unsigned crc);
static void ModReady(const char *msg);

// test only (coop_run fmauto): the page acts on an offer by itself, once (no clicking on one PC)
static int g_fmAuto = -1;
static int FmAutoTest(void) { if (g_fmAuto < 0) { char v[8]; g_fmAuto = GetEnvironmentVariableA("TFCOOP_FMGET_AUTO", v, sizeof v) > 0; } return g_fmAuto; }
// test only (coop_run fmopen): the page treats the game as one from the open games list (the prompt before a download)
static int FmOpenTest(void) { char v[8]; return GetEnvironmentVariableA("TFCOOP_FMGET_OPEN", v, sizeof v) > 0; }

static unsigned Crc32(unsigned crc, const void *data, size_t n)
{
    static unsigned table[256];
    if (!table[1]) for (unsigned i = 0; i < 256; i++) { unsigned c = i; for (int k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320u ^ (c >> 1) : c >> 1; table[i] = c; }
    const unsigned char *p = (const unsigned char *)data;
    crc = ~crc;
    while (n--) crc = table[(crc ^ *p++) & 0xFF] ^ (crc >> 8);
    return ~crc;
}

// "1.2 GB", "45 MB", "300 KB"
static void FmSizeText(unsigned long long b, char *out, size_t n)
{
    if (b >= (1ull << 30)) _snprintf_s(out, n, _TRUNCATE, "%.1f GB", b / 1073741824.0);
    else if (b >= (1ull << 20)) _snprintf_s(out, n, _TRUNCATE, "%llu MB", (b + (1ull << 19)) >> 20);
    else _snprintf_s(out, n, _TRUNCATE, "%llu KB", (b + 512) >> 10);
}

// A file name we write into fms\: plain characters, .kpf or .zip, no path
static int FmFileNameOk(const char *f)
{
    size_t k = strlen(f);
    if (k < 5 || k > 120 || strstr(f, "..")) return 0;
    for (const char *c = f; *c; c++)
        if (!(isalnum((unsigned char)*c) || strchr(" _-.()'+[]", *c))) return 0;
    return _stricmp(f + k - 4, ".kpf") == 0 || _stricmp(f + k - 4, ".zip") == 0;
}

// The file in fms\ for a fan mission name as the game or a hello has it (with or without .kpf / .zip): 1 and its file
// name and size, or 0
static int FmFileFind(const char *name, char *file, size_t fn, unsigned long long *bytes)
{
    static const char *const ext[] = { "", ".kpf", ".zip" };
    for (int i = 0; i < 3; i++) {
        char f[256], path[MAX_PATH]; WIN32_FILE_ATTRIBUTE_DATA fa;
        _snprintf_s(f, sizeof f, _TRUNCATE, "%s%s", name, ext[i]);
        if (!FmFileNameOk(f)) continue;
        _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\fms\\%s", g_gameDir, f);
        if (GetFileAttributesExA(path, GetFileExInfoStandard, &fa) && !(fa.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) {
            strncpy_s(file, fn, f, _TRUNCATE);
            *bytes = ((unsigned long long)fa.nFileSizeHigh << 32) | fa.nFileSizeLow;
            return 1;
        }
    }
    return 0;
}

// Test only (coop_run fmgetas=<file>): the host's fan mission is called this here, so one PC (both copies share fms\)
// downloads it beside the host's own file
static int FmAlias(char *out, size_t n)
{
    char a[128];
    if (!GetEnvironmentVariableA("TFCOOP_FMGET_AS", a, sizeof a) || !FmFileNameOk(a)) return 0;
    strncpy_s(out, n, a, _TRUNCATE);
    return 1;
}

// A refusal over the campaign names a Workshop item by number until Steam's details query answers (a moment later):
// the session loop (WsPump) then writes the red sentence again with its title. Session thread only.
static char g_fmWhyMine[300], g_fmWhyTheirs[300];
static ULONGLONG g_fmWhyUntil;   // 0 = nothing waiting

static int FmTitleKnown(const char *field)   // 1 when the field isn't a Workshop item or Steam has given its title
{
    uint64_t id = WsId(field);
    if (!id) return 1;
    char t[130]; WsInfo(id, t, sizeof t, NULL);
    return t[0] != 0;
}

static void FmWhyPump(void)   // session thread, every pass
{
    if (!g_fmWhyUntil) return;
    if (GetTickCount64() > g_fmWhyUntil) { g_fmWhyUntil = 0; return; }
    if (!FmTitleKnown(g_fmWhyMine) || !FmTitleKnown(g_fmWhyTheirs)) return;
    g_fmWhyUntil = 0;
    char why[400];
    if (FmSame(g_fmWhyMine, g_fmWhyTheirs, why, sizeof why)) return;
    SesLock();
    if (!strcmp(S.phase, "mismatch") && strcmp(S.msg, why)) SesSet("mismatch", "%s", why);
    SesUnlock();
}

// Client, a failed handshake (lock not held): the offer for the page when the campaign is the only difference
static void FmOfferSet(const char *mine, const char *theirs)
{
    static char a[TFC_MODS_MAX], b[TFC_MODS_MAX];   // session thread only
    char kind[8] = "", label[300] = "", file[128] = "", size[24] = "";
    unsigned long long bytes = 0;
    int same = 1, fmChecked = 0;   // fmChecked: the refusal is about the campaign (CompareHello's order: proto, exe, fm, mods)
    // (v44: the mods aren't compared: when they differ too, the campaign is fixed first and the next join offers the mods)
    static const char *const keys[] = { "proto", "exe" };
    for (int i = 0; i < 2 && same; i++) { HelloField(mine, keys[i], a, sizeof a); HelloField(theirs, keys[i], b, sizeof b); same = !strcmp(a, b); }
    fmChecked = same;
    char fa[300], fb[300];
    HelloField(mine, "fm", fa, sizeof fa); HelloField(theirs, "fm", fb, sizeof fb);
    g_fmWhyUntil = 0;
    if (fmChecked && strcmp(fa, fb) && (!FmTitleKnown(fa) || !FmTitleKnown(fb))) {   // the sentence named an item by number
        strcpy_s(g_fmWhyMine, sizeof g_fmWhyMine, fa); strcpy_s(g_fmWhyTheirs, sizeof g_fmWhyTheirs, fb);
        g_fmWhyUntil = GetTickCount64() + 15000;
    }
    if (same && strcmp(fa, fb)) {
        FmLabel(fb, label, sizeof label);
        char name[300]; strncpy_s(name, sizeof name, fb, _TRUNCATE);
        char *colon = strrchr(name, ':');
        if (colon) { bytes = _strtoui64(colon + 1, NULL, 10); *colon = 0; }
        if (!name[0]) strcpy_s(kind, sizeof kind, "reset");
        else if (WsId(name)) {   // a Workshop one: Steam has it, not the host (bytes = the host's installed version)
            uint64_t id = WsId(name), wb = 0; unsigned st = WsState(id), here = WsInstalled(id, NULL, 0);
            char t[130]; WsInfo(id, t, sizeof t, &wb);   // (asks for its title and size the first time)
            strcpy_s(file, sizeof file, name);
            if (here && here == bytes && !(st & WS_STATE_NEEDSUPDATE)) strcpy_s(kind, sizeof kind, "load");
            else if (!here) strcpy_s(kind, sizeof kind, "wsget");   // subscribe, Steam downloads it
            else if (here < bytes || (st & WS_STATE_NEEDSUPDATE)) strcpy_s(kind, sizeof kind, "wsupd");   // Steam has a newer one
            else file[0] = 0;   // ours is newer than the host's: theirs updates when Steam gets to it
            if (wb) FmSizeText(wb, size, sizeof size);
            Log("fmget: Workshop item %llu: here state %u, version %u; the host's version %llu", (unsigned long long)id, st, here, bytes);
        }
        else if (bytes > 0 && bytes <= TFC_FM_MAX) {
            char have[128], alias[128]; unsigned long long hb = 0;
            int found = FmAlias(alias, sizeof alias) ? FmFileFind(alias, have, sizeof have, &hb) : FmFileFind(name, have, sizeof have, &hb);
            if (found && hb == bytes) { strcpy_s(kind, sizeof kind, "load"); strcpy_s(file, sizeof file, have); }
            else { strcpy_s(kind, sizeof kind, "get"); FmSizeText(bytes, size, sizeof size); }
        }
    }
    SesLock();
    strcpy_s(S.fmOffer, sizeof S.fmOffer, kind); strcpy_s(S.fmLabel, sizeof S.fmLabel, label);
    strcpy_s(S.fmFile, sizeof S.fmFile, file); strcpy_s(S.fmSize, sizeof S.fmSize, size);
    S.fmBytes = bytes; S.modFlow = 0;   // (ModOfferSet, next, may make it a mods offer)
    if (kind[0]) S.fmOfferSeq++;
    S.dirty = 1;
    SesUnlock();
    if (kind[0]) Log("fmget: offer \"%s\" for %s%s%s", kind, label, file[0] ? " - here as " : "", file);
}

static void FmPartPath(const char *file, char *out, size_t n) { _snprintf_s(out, n, _TRUNCATE, "%s\\fms\\%s.part", g_gameDir, file); }

// Start-up: .part files a crash or a killed game left in fms\ (a download still going in another copy of the game
// on this PC is open without sharing, so Windows keeps it)
static void FmPartsClean(void)
{
    char pat[MAX_PATH]; WIN32_FIND_DATAA fd;
    for (int k = 0; k < 2; k++) {   // fms\ and the mod cache (tfc_modget.c)
        char dir[MAX_PATH];
        if (k) _snprintf_s(dir, sizeof dir, _TRUNCATE, "%s\\tfcoop_mods", g_savedGames); else _snprintf_s(dir, sizeof dir, _TRUNCATE, "%s\\fms", g_gameDir);
        _snprintf_s(pat, sizeof pat, _TRUNCATE, "%s\\*.part", dir);
        HANDLE h = FindFirstFileA(pat, &fd);
        if (h == INVALID_HANDLE_VALUE) continue;
        do {
            if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
            char path[MAX_PATH]; _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\%s", dir, fd.cFileName);
            if (DeleteFileA(path)) Log("fmget: an unfinished download from an earlier run removed (%s)", path);
        } while (FindNextFileA(h, &fd));
        FindClose(h);
    }
}

// The current peer's download or upload ends (PeerClear): the file closed, an unfinished download's .part deleted
static void FmPeerEnd(Peer *p)
{
    if (p->fmHandle && p->fmHandle != INVALID_HANDLE_VALUE) CloseHandle(p->fmHandle);
    p->fmHandle = NULL;
    if (p->fm == 2 && p->fmPart[0]) {   // a file still being written (cleared once it has its place)
        if (DeleteFileA(p->fmPart)) Log("fmget: the unfinished download %s removed", p->fmPart);
        p->fmPart[0] = 0;
    }
}

// --- host ------------------------------------------------------------------------------------------------------------

// Host, a hello with want=fm (key checked): send our fan mission, or say why not
static void FmServeBegin(const char *who)
{
    char name[256], file[128], label[300], why[200] = ""; unsigned long long bytes = 0;
    FmName(name, sizeof name);
    if (!name[0]) strcpy_s(why, sizeof why, "The host is playing the original campaign now. Load it (main menu > Campaign), then join again.");
    else if (_strnicmp(name, "workshop:", 9) == 0) strcpy_s(why, sizeof why, "The host's fan mission comes from the Steam Workshop. Subscribe to it there, then join again.");
    else if (!FmFileFind(name, file, sizeof file, &bytes) || !bytes || bytes > TFC_FM_MAX) strcpy_s(why, sizeof why, "The host's fan mission isn't one file in their fms folder, so it can't be sent.");
    HANDLE h = INVALID_HANDLE_VALUE;
    if (!why[0]) {
        char path[MAX_PATH]; _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\fms\\%s", g_gameDir, file);
        h = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, NULL);
        if (h == INVALID_HANDLE_VALUE) _snprintf_s(why, sizeof why, _TRUNCATE, "The host's game couldn't open its fan mission (Windows error %lu).", GetLastError());
    }
    if (why[0]) {
        Log("fmget: %s asked for our fan mission - refused (%s)", who, why);
        SendMsg(M_BUSY, why, (unsigned)strlen(why));
        CloseConnGently();
        return;
    }
    char field[300]; _snprintf_s(field, sizeof field, _TRUNCATE, "%s:%llu", name, bytes);
    FmLabel(field, label, sizeof label);
    CUR.fm = 1; CUR.fmHandle = h; CUR.fmSize = CUR.fmFileEnd = bytes; CUR.fmPos = CUR.fmAck = 0; CUR.fmCrc = 0;
    strcpy_s(CUR.fmName, sizeof CUR.fmName, file);
    strcpy_s(CUR.name, sizeof CUR.name, who);
    char info[200]; _snprintf_s(info, sizeof info, _TRUNCATE, "%llu\n%s\n", bytes, file);
    SendMsg(M_FMINFO, info, (unsigned)strlen(info));
    char sz[24]; FmSizeText(bytes, sz, sizeof sz);
    Log("fmget: %s downloads %s (%llu bytes) from us", who, file, bytes);
    SesLock(); SesSet(S.peer ? NULL : "listening", "%s is downloading %s (%s) from you.", who, label, sz); SesUnlock();
}

static int FmServeWants(void)   // host: a download could go on now (the loop doesn't wait 100 ms then)
{
    for (int i = 0; i < TFC_MAX_PEERS; i++) {
        const Peer *p = &g_peers[i];
        if (p->s != INVALID_SOCKET && p->fm == 1 && !p->fmDone && p->fmPos - p->fmAck < TFC_FM_WINDOW) return 1;
    }
    return 0;
}

static void FmServePump(void)   // host, the current peer: pieces while the window and ~30 ms allow
{
    static char buf[TFC_FM_CHUNK];   // session thread only
    ULONGLONG t0 = GetTickCount64();
    while (!CUR.fmDone && CUR.fmPos < CUR.fmFileEnd && CUR.fmPos - CUR.fmAck < TFC_FM_WINDOW && GetTickCount64() - t0 < 30) {
        DWORD want = (DWORD)(CUR.fmFileEnd - CUR.fmPos > TFC_FM_CHUNK ? TFC_FM_CHUNK : CUR.fmFileEnd - CUR.fmPos), got = 0;
        if (!ReadFile(CUR.fmHandle, buf, want, &got, NULL) || got != want) {
            Log("fmget: ERROR reading %s at %llu (%lu)", CUR.fmName, CUR.fmPos, GetLastError());
            const char *t = CUR.fmKind ? "The host's game couldn't read one of its mods." : "The host's game couldn't read its fan mission.";
            SendMsg(M_BUSY, t, (unsigned)strlen(t));
            CloseConn();
            return;
        }
        CUR.fmCrc = Crc32(CUR.fmCrc, buf, got);
        if (!SendMsg(M_FMDATA, buf, got)) return;   // (the loop's sendFailed check closes it)
        CUR.fmPos += got;
    }
    if (!CUR.fmDone && CUR.fmPos >= CUR.fmFileEnd) {
        SendMsg(M_FMEND, &CUR.fmCrc, 4);
        if (CUR.fmKind && CUR.fmQ[0]) { Log("modget: %s sent to %s (CRC %08X)", CUR.fmName, CUR.name, CUR.fmCrc); ModServeNext(); return; }   // the next mod
        CUR.fmDone = 1;
        Log("fmget: all of %s sent to %s (CRC %08X) - waiting for them to close", CUR.fmName, CUR.name, CUR.fmCrc);
    }
}

// Host: the downloader closed (all sent: done) or the connection broke
static void FmServeEnd(void)
{
    char who[64], file[128]; int done = CUR.fmDone && CUR.fmAck >= CUR.fmSize;
    strcpy_s(who, sizeof who, CUR.name[0] ? CUR.name : "The other player"); strcpy_s(file, sizeof file, CUR.fmName);
    Log("fmget: %s %s (%llu of %llu bytes acknowledged)", who, done ? "has the whole file" : "stopped downloading", CUR.fmAck, CUR.fmSize);
    const char *what = CUR.fmKind ? "your mods" : "your fan mission";
    CloseConn();
    SesLock(); SesSet(S.peer ? NULL : "listening", done ? "%s has downloaded %s." : "%s stopped downloading %s.", who, what); SesUnlock();
}

// --- client ----------------------------------------------------------------------------------------------------------

static void FmFail(const char *why)   // client, the current (download) connection
{
    Log("fmget: download failed - %s", why);
    SesLock(); S.xferDir = 0; SesSet("failed", "The download stopped: %s Join again to retry.", why); SesUnlock();
    CloseConn(); TunStop();
}

static void FmInfo(const char *p, unsigned len)   // client: M_FMINFO
{
    if (CUR.fmKind) { ModInfo(p, len); return; }   // one of the host's mods (tfc_modget.c)
    char t[300]; unsigned m = len < sizeof t - 1 ? len : (unsigned)sizeof t - 1;
    memcpy(t, p, m); t[m] = 0;
    char *nl = strchr(t, '\n'), file[128] = "";
    unsigned long long bytes = _strtoui64(t, NULL, 10);
    if (nl) { char *e = strchr(nl + 1, '\n'); if (e) *e = 0; strncpy_s(file, sizeof file, nl + 1, _TRUNCATE); }
    unsigned long long expect; char label[300];
    SesLock(); expect = S.fmBytes; strcpy_s(label, sizeof label, S.fmLabel); SesUnlock();
    if (!FmFileNameOk(file) || !bytes || bytes > TFC_FM_MAX || bytes != expect) {
        Log("fmget: ERROR the host offers \"%s\" (%llu bytes), expected %llu bytes", file, bytes, expect);
        FmFail("the host sent something other than the fan mission it named.");
        return;
    }
    char target[128]; if (!FmAlias(target, sizeof target)) strcpy_s(target, sizeof target, file);
    char dir[MAX_PATH]; _snprintf_s(dir, sizeof dir, _TRUNCATE, "%s\\fms", g_gameDir);
    CreateDirectoryA(dir, NULL);
    ULARGE_INTEGER freeB;
    if (GetDiskFreeSpaceExA(dir, &freeB, NULL, NULL) && freeB.QuadPart < bytes + (64ull << 20)) {
        char need[24]; FmSizeText(bytes, need, sizeof need);
        char why[160]; _snprintf_s(why, sizeof why, _TRUNCATE, "there isn't enough free space on the game's drive (it needs %s).", need);
        FmFail(why);
        return;
    }
    char part[MAX_PATH]; FmPartPath(target, part, sizeof part);
    HANDLE h = CreateFileA(part, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_FLAG_SEQUENTIAL_SCAN, NULL);
    if (h == INVALID_HANDLE_VALUE) {
        char why[160]; _snprintf_s(why, sizeof why, _TRUNCATE, "it couldn't be saved in the fms folder (Windows error %lu).", GetLastError());
        FmFail(why);
        return;
    }
    CUR.fmHandle = h; CUR.fmSize = CUR.fmFileEnd = bytes; CUR.fmPos = CUR.fmAck = 0; CUR.fmCrc = 0;
    strcpy_s(CUR.fmName, sizeof CUR.fmName, target); strcpy_s(CUR.fmPart, sizeof CUR.fmPart, part);
    Log("fmget: downloading %s (%llu bytes) to %s", file, bytes, part);
    char sz[24]; FmSizeText(bytes, sz, sizeof sz);
    SesLock(); S.xferDir = 2; S.xferDone = 0; S.xferTotal = (unsigned)bytes; SesSet("downloading", "Downloading %s (%s) from the host...", label, sz); SesUnlock();
}

static void FmData(const char *p, unsigned len)   // client: M_FMDATA
{
    if (!CUR.fmHandle || CUR.fmPos + len > CUR.fmFileEnd) { FmFail("the host sent more than the file holds."); return; }
    DWORD put = 0;
    if (!WriteFile(CUR.fmHandle, p, len, &put, NULL) || put != len) {
        char why[160]; _snprintf_s(why, sizeof why, _TRUNCATE, "writing it to the %s folder failed (Windows error %lu).", CUR.fmKind ? "tfcoop_mods" : "fms", GetLastError());
        FmFail(why);
        return;
    }
    CUR.fmCrc = Crc32(CUR.fmCrc, p, len);
    CUR.fmPos += len;
    if (CUR.fmPos - CUR.fmAck >= TFC_FM_ACK || CUR.fmPos == CUR.fmSize) { CUR.fmAck = CUR.fmPos; SendMsg(M_FMACK, &CUR.fmAck, 8); }
    SesLock(); S.xferDone = (unsigned)CUR.fmPos; S.dirty = 1; SesUnlock();
}

static void FmEnd(const char *p, unsigned len)   // client: M_FMEND
{
    unsigned crc = 0; if (len >= 4) memcpy(&crc, p, 4);
    if (!CUR.fmHandle || CUR.fmPos != CUR.fmFileEnd || crc != CUR.fmCrc) {
        Log("fmget: ERROR %llu of %llu bytes, CRC %08X here, %08X at the host", CUR.fmPos, CUR.fmFileEnd, CUR.fmCrc, crc);
        FmFail("the file didn't arrive whole.");
        return;
    }
    CloseHandle(CUR.fmHandle); CUR.fmHandle = NULL;
    if (CUR.fmKind) { ModFileEnd(crc); return; }   // one of the host's mods (tfc_modget.c)
    char part[MAX_PATH], final[MAX_PATH];
    FmPartPath(CUR.fmName, part, sizeof part);
    _snprintf_s(final, sizeof final, _TRUNCATE, "%s\\fms\\%s", g_gameDir, CUR.fmName);
    if (!MoveFileExA(part, final, MOVEFILE_REPLACE_EXISTING)) {
        char why[160]; _snprintf_s(why, sizeof why, _TRUNCATE, "it couldn't take its place in the fms folder (Windows error %lu).", GetLastError());
        FmFail(why);
        return;
    }
    CUR.fmDone = 1; CUR.fmPart[0] = 0;
    Log("fmget: %s downloaded (%llu bytes, CRC %08X) - loading it, then joining again", final, CUR.fmSize, crc);
    char label[300];
    SesLock();
    strcpy_s(label, sizeof label, S.fmLabel);
    S.xferDir = 0; S.fmOffer[0] = 0; strcpy_s(S.fmDoneFile, sizeof S.fmDoneFile, CUR.fmName); S.fmDoneSeq++;
    SesSet("fmready", "Downloaded %s. Loading it, then joining again...", label);
    SesUnlock();
    InterlockedExchange(&g_fmWant, 0);
    CloseConnGently(); TunStop();
}

// A download connection closed or broke (PumpRx, the loop's limits)
static void FmConnLost(void)
{
    if (CUR.fm == 1) { FmServeEnd(); return; }
    if (CUR.fmDone) { CloseConn(); return; }
    FmFail("the connection to the host was lost.");
}

// Console: tfcoop_fmget (the page's Download link): the last join again, asking for the host's fan mission
static void __cdecl CmdFmGet(void)
{
    SesLock();
    int ws = !strcmp(S.fmOffer, "wsget") || !strcmp(S.fmOffer, "wsupd");
    int mods = !strcmp(S.fmOffer, "mods");   // the host's mods (tfc_modget.c)
    int cached = mods && !S.modGet[0];       // every file is here already: nothing to download
    int ok = ws || ((!strcmp(S.fmOffer, "get") || mods) && S.joinAddr[0]);
    SesUnlock();
    if (ws) { InterlockedExchange(&g_wsReq, 1); SesWake(); return; }   // from Steam, not the host
    if (!ok) { Log("fmget: tfcoop_fmget without an offer - ignored"); return; }
    if (cached) { ModReady("Switching to the host's mods, then joining again..."); return; }
    InterlockedExchange(&g_fmWant, mods ? 2 : 1);   // before the join is asked for: its hello says what it wants
    SesLock(); S.reqJoin = 1; SesUnlock();
    SesWake();
}

// Console: tfcoop_menureload (the page, once it has loaded a campaign): the game reloads every menu document on the
// next frame, the way a language change does (RVA_MENU_RELOAD: the Options module's per-frame update), so the menus
// take the campaign's own files. The page's own kex.reload_all_documents ran inside the page's event and crashed the
// game (runs fg1, fg4: a freed document's lookup).
// The co-op menu's own files, whatever campaign is loaded. The game's RmlUi file interface (kexShock2RmlFileInterface,
// Open = vtable +0x08, 0x1EE1A0) first tries "<fan mission root minus kpf:/>/<path>" when the root (RVA_FM_ROOT)
// starts with "kpf:/" - as it does after a campaign is loaded while the game runs (fm_path becomes "kpf:/fms", 0x49FD10)
// - and only then the plain path. So a fan mission that ships menu/lua/modscript.lua (or any file of ours) hid ours
// (runs fw1, ft1: no Co-op button). The slot points at RmlOpenWrap: for a file that exists in <game>\local (ours) the
// root's first byte is 0 for the call, so only the plain lookup runs and local\ wins as it does with no fan mission;
// everything else, the campaign's own files included, goes through unchanged. Research: scratchpad lookup_re.md.
typedef uintptr_t (*RmlOpenFn)(void *self, const void *path);
static RmlOpenFn g_rmlOpen;

static int OursLocal(const char *p, size_t n)   // a file of the co-op menu (<game>\local\<path>)
{
    while (n && (*p == '/' || *p == '\\')) { p++; n--; }
    if (!n || n > 200) return 0;
    char path[MAX_PATH];
    _snprintf_s(path, sizeof path, _TRUNCATE, "local\\%.*s", (int)n, p);
    for (char *c = path; *c; c++) if (*c == '/') *c = '\\';
    DWORD a = GetFileAttributesA(path);
    return a != INVALID_FILE_ATTRIBUTES && !(a & FILE_ATTRIBUTE_DIRECTORY);
}

static uintptr_t RmlOpenWrap(void *self, const void *str)   // game thread (RmlUi)
{
    const char *p = NULL; size_t n = 0;
    __try {   // std::string (MSVC x64): +0 the chars (inline while the capacity is under 16) or a pointer, +0x10 size, +0x18 capacity
        n = *(const size_t *)((const char *)str + 0x10);
        size_t cap = *(const size_t *)((const char *)str + 0x18);
        p = cap > 15 ? *(const char *const *)str : (const char *)str;
    } __except (EXCEPTION_EXECUTE_HANDLER) { p = NULL; }
    if (p && OursLocal(p, n)) {
        volatile char *root = (volatile char *)(g_img + RVA_FM_ROOT);
        char first = root[0];
        if (first) { root[0] = 0; uintptr_t h = g_rmlOpen(self, str); root[0] = first; return h; }
    }
    return g_rmlOpen(self, str);
}

static int MenuOpenHook(void)   // start-up, once the addresses are known
{
    void **slot = (void **)(g_img + RVA_RMLFILE_VT + 8);
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(g_img + ((IMAGE_DOS_HEADER *)g_img)->e_lfanew);
    unsigned char *fn = (unsigned char *)*slot;
    if (fn < g_img || fn >= g_img + nt->OptionalHeader.SizeOfImage) { Log("start-up: the RmlUi file interface isn't as expected - a fan mission's menu files may hide the co-op menu's"); return 0; }
    DWORD old;
    if (!VirtualProtect(slot, sizeof *slot, PAGE_READWRITE, &old)) { Log("start-up: ERROR the RmlUi file interface can't be changed (%lu)", GetLastError()); return 0; }
    g_rmlOpen = (RmlOpenFn)fn;
    *slot = (void *)RmlOpenWrap;
    VirtualProtect(slot, sizeof *slot, old, &old);
    Log("start-up: the co-op menu's files win over a fan mission's (RmlUi Open hooked)");
    return 1;
}

static void __cdecl CmdMenuReload(void)
{
    if (!g_img) return;
    *(volatile unsigned char *)(g_img + RVA_MENU_RELOAD) = 1;
    Log("fmget: the menus reload on the next frame (the campaign changed)");
}

// --- Workshop downloads ------------------------------------------------------------------------------------------------
// tfcoop_fmget on a "wsget"/"wsupd" offer: subscribe (when not yet) and ask Steam for a high-priority download; the
// session loop (WsPump) shows its progress and, once Steam has installed it, hands it to the page like a finished
// download (fmready: the page loads "workshop:<id>" and joins again). Steam keeps the subscription; nothing is undone.
static uint64_t g_wsGetId;        // session thread: the item on its way (0 none)
static ULONGLONG g_wsGetMoved, g_wsGetAsked;
static uint64_t g_wsGetSeen;

static void WsGetBegin(void)   // session thread
{
    char file[128], label[300];
    SesLock(); strcpy_s(file, sizeof file, S.fmFile); strcpy_s(label, sizeof label, S.fmLabel); SesUnlock();
    uint64_t id = WsId(file);
    if (!id || !WsLoad()) { Log("fmget: Workshop download asked without an item or Steam"); return; }
    unsigned st = WsState(id);
    __try {
        if (!(st & WS_STATE_SUBSCRIBED)) { WS.Subscribe(WS.ugc, id); Log("fmget: subscribed to Workshop item %llu", (unsigned long long)id); }
        WS.Download(WS.ugc, id, 1);
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("fmget: Steam's Workshop calls faulted"); return; }
    g_wsGetId = id; g_wsGetMoved = g_wsGetAsked = GetTickCount64(); g_wsGetSeen = 0;
    SesLock(); S.fmWs = 1; S.xferDir = 2; S.xferDone = 0; S.xferTotal = 0; SesSet("downloading", "Downloading %s from the Steam Workshop...", label); SesUnlock();
}

static void WsPump(void)   // session thread, every pass
{
    if (InterlockedExchange(&g_wsReq, 0)) WsGetBegin();
    FmWhyPump();
    {   // a Workshop offer waiting for its title and size (the details query answers after a moment)
        char kind[8], file[128], size[24];
        SesLock(); strcpy_s(kind, sizeof kind, S.fmOffer); strcpy_s(file, sizeof file, S.fmFile); strcpy_s(size, sizeof size, S.fmSize); SesUnlock();
        if (kind[0] && WsId(file) && !size[0]) {
            char t[130]; uint64_t wb = 0; WsInfo(WsId(file), t, sizeof t, &wb);
            if (wb) {
                char field[64], label[300]; FmSizeText(wb, size, sizeof size);
                _snprintf_s(field, sizeof field, _TRUNCATE, "%s:0", file); FmLabel(field, label, sizeof label);
                SesLock(); strcpy_s(S.fmSize, sizeof S.fmSize, size); strcpy_s(S.fmLabel, sizeof S.fmLabel, label); S.dirty = 1; SesUnlock();
            }
        }
    }
    if (!g_wsGetId) return;
    ULONGLONG now = GetTickCount64();
    uint64_t done = 0, total = 0; unsigned st = WsState(g_wsGetId);
    __try { WS.DlInfo(WS.ugc, g_wsGetId, &done, &total); } __except (EXCEPTION_EXECUTE_HANDLER) { done = total = 0; }
    if (done != g_wsGetSeen) { g_wsGetSeen = done; g_wsGetMoved = now; }
    while (total > 0xFFFF0000ull) { total >>= 4; done >>= 4; }   // the page's fields are 32-bit
    SesLock(); S.xferDone = (unsigned)done; S.xferTotal = (unsigned)total; S.dirty = 1; SesUnlock();
    if ((st & WS_STATE_INSTALLED) && !(st & (WS_STATE_DOWNLOADING | WS_STATE_PENDING | WS_STATE_NEEDSUPDATE))) {
        char file[128], label[300];
        _snprintf_s(file, sizeof file, _TRUNCATE, "workshop:%llu", (unsigned long long)g_wsGetId);
        Log("fmget: Workshop item %llu installed (version %u) - loading it, then joining again", (unsigned long long)g_wsGetId, WsInstalled(g_wsGetId, NULL, 0));
        g_wsGetId = 0;
        SesLock();
        strcpy_s(label, sizeof label, S.fmLabel);
        S.xferDir = 0; S.fmOffer[0] = 0; strcpy_s(S.fmDoneFile, sizeof S.fmDoneFile, file); S.fmDoneSeq++;
        SesSet("fmready", "Downloaded %s. Loading it, then joining again...", label);
        SesUnlock();
        return;
    }
    if (!(st & (WS_STATE_DOWNLOADING | WS_STATE_PENDING)) && now - g_wsGetAsked > 3000) {   // Steam hasn't started it yet: ask again
        g_wsGetAsked = now;
        __try { WS.Download(WS.ugc, g_wsGetId, 1); } __except (EXCEPTION_EXECUTE_HANDLER) { }
    }
    if (now - g_wsGetMoved > 120000) {
        Log("fmget: Workshop item %llu - no progress for 2 minutes (state %u)", (unsigned long long)g_wsGetId, st);
        g_wsGetId = 0;
        SesLock(); S.xferDir = 0; SesSet("failed", "The Steam Workshop download didn't move for two minutes. Check Steam's downloads, then join again."); SesUnlock();
    }
}

static void WsGetStop(void) { if (g_wsGetId) { Log("fmget: no longer waiting for Workshop item %llu (Steam carries on)", (unsigned long long)g_wsGetId); g_wsGetId = 0; } }

// Console: tfcoop_fmcur (the page, after loading a campaign): local\tfcoop\fmcur.lua says the game's campaign now
// (tfc_fmcur, "" = the original one) and, for a test, the campaign the host should load (coop_run campA=)
static void __cdecl CmdFmCur(void)
{
    char name[256], test[256] = "", t[700];
    FmName(name, sizeof name);
    if (!GetEnvironmentVariableA("TFCOOP_TEST_CAMPAIGN", test, sizeof test)) test[0] = 0;
    for (char *c = name; *c; c++) if (*c == '"' || *c == '\\') *c = '_';
    for (char *c = test; *c; c++) if (*c == '"' || *c == '\\') *c = '_';
    int n = _snprintf_s(t, sizeof t, _TRUNCATE, "tfc_fmcur = \"%s\"\ntfc_fmtest = \"%s\"\n", name, test);
    if (n > 0) WriteWholeFile("local\\tfcoop\\fmcur.lua", t, (DWORD)n);
}

// --- the menu script tfcoop hides -------------------------------------------------------------------------------------
// tfcoop's local\menu\lua\modscript.lua replaces the file of that name in the active fan mission or in another mod: the
// game loads one (search order: res\, the fan mission, mod_path in order). The one that would have run is copied to
// local\tfcoop\other_modscript.lua and ours runs it first (TTM's sets its own menu background). The menus ask for it
// every time they load (tfcoop_modscript, from our modscript.lua); the copy is redone when the campaign or the mod list
// changed. A compressed entry can't be read here (the game's kpfs and ours are stored): logged, not run.
#define MS_ENTRY "menu/lua/modscript.lua"
#define MS_OUT   "local\\tfcoop\\other_modscript.lua"
static char g_msKey[TFC_MODPATH_MAX + 300];   // game thread: what the copy was made for
static volatile LONG g_msAsked;               // the menus asked at least once

// base: a .kpf/.zip, or a folder; 1 = found (*data malloc'd)
static int MsFrom(const char *base, const char *what, char **data, DWORD *size, char *from, size_t fn)
{
    size_t k = strlen(base);
    if (k > 4 && (_stricmp(base + k - 4, ".kpf") == 0 || _stricmp(base + k - 4, ".zip") == 0)) {
        int r = ZipReadStored(base, MS_ENTRY, data, size, 1u << 20);
        if (r == -1) Log("menu script: %s has a modscript.lua, but compressed - it can't run beside ours", what);
        if (r != 1) return 0;
    } else {
        char path[MAX_PATH]; _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\menu\\lua\\modscript.lua", base);
        if (!ReadWholeFile(path, data, size)) return 0;
    }
    strncpy_s(from, fn, what, _TRUNCATE);
    return 1;
}

static void ModScriptOut(int force)   // game thread
{
    char name[256], line[TFC_MODPATH_MAX] = "", key[sizeof g_msKey];
    FmName(name, sizeof name);
    {
        char ini[MAX_PATH], *t = NULL; DWORD sz = 0;
        _snprintf_s(ini, sizeof ini, _TRUNCATE, "%s\\cam_mod.ini", g_savedGames);
        if (ReadWholeFile(ini, &t, &sz)) { ModPathLine(t, line, sizeof line); free(t); }
    }
    _snprintf_s(key, sizeof key, _TRUNCATE, "%s|%s", name, line);
    if (!force && !strcmp(key, g_msKey)) return;
    strcpy_s(g_msKey, sizeof g_msKey, key);
    char *data = NULL, from[200] = "", base[MAX_PATH], what[200]; DWORD size = 0;
    if (WsId(name)) {   // a Workshop one: the file Steam installed
        char file[MAX_PATH]; WsInstalled(WsId(name), file, sizeof file);
        _snprintf_s(what, sizeof what, _TRUNCATE, "the Workshop fan mission %s", name + 9);
        if (file[0]) MsFrom(file, what, &data, &size, from, sizeof from);
    } else if (name[0]) {   // the fan mission: its file in fms\, or its folder
        char file[128]; unsigned long long b;
        _snprintf_s(what, sizeof what, _TRUNCATE, "the fan mission %s", name);
        if (FmFileFind(name, file, sizeof file, &b)) _snprintf_s(base, sizeof base, _TRUNCATE, "%s\\fms\\%s", g_gameDir, file);
        else _snprintf_s(base, sizeof base, _TRUNCATE, "%s\\fms\\%s", g_gameDir, name);
        MsFrom(base, what, &data, &size, from, sizeof from);
    }
    for (char *ctx = NULL, *tok = data ? NULL : strtok_s(line, "+", &ctx); tok && !data; tok = strtok_s(NULL, "+", &ctx)) {   // the mods, in order
        const char *m = tok;
        if (_strnicmp(m, "kpf:/mods/", 10) == 0) m += 10; else continue;
        if (_stricmp(m, "tfcoop") == 0) continue;
        _snprintf_s(what, sizeof what, _TRUNCATE, "the mod %s", m);
        _snprintf_s(base, sizeof base, _TRUNCATE, "%s\\mods\\%s.kpf", g_gameDir, m);
        if (GetFileAttributesA(base) == INVALID_FILE_ATTRIBUTES) _snprintf_s(base, sizeof base, _TRUNCATE, "%s\\mods\\%s", g_gameDir, m);
        MsFrom(base, what, &data, &size, from, sizeof from);
    }
    if (data) {
        char head[300]; int hl = _snprintf_s(head, sizeof head, _TRUNCATE, "-- %s's menu/lua/modscript.lua, copied by Taffer's Co-op (its own file of that name hides this one)\n", from);
        char *all = (char *)malloc((size_t)hl + size);
        if (all) { memcpy(all, head, hl); memcpy(all + hl, data, size); WriteWholeFile(MS_OUT, all, (DWORD)(hl + size)); free(all); }
        Log("menu script: %s's modscript.lua runs before ours (%lu bytes)", from, size);
        free(data);
    } else {
        DeleteFileA(MS_OUT);
        Log("menu script: no other modscript.lua (campaign \"%s\")", name);
    }
}

// Console: tfcoop_modscript (our modscript.lua, every time the menus load, before it runs the copy)
static void __cdecl CmdModScript(void)
{
    InterlockedExchange(&g_msAsked, 1);
    ModScriptOut(0);
}

// The proxy's commands are added ~2 s into the game, about when the main menu first loads: if the menus asked before
// the command existed, a copy made now reaches them by reloading them once (only when there is one to run)
static void ModScriptAtStart(void)   // game thread, once the commands are registered
{
    if (g_msAsked) return;
    ModScriptOut(1);
    if (GetFileAttributesA(MS_OUT) != INVALID_FILE_ATTRIBUTES && g_img) {
        *(volatile unsigned char *)(g_img + RVA_MENU_RELOAD) = 1;
        Log("menu script: the menus loaded before our commands - reloading them once with it");
    }
}
