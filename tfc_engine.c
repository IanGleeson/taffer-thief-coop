// tfc_engine.c: Taffer's Co-op's way into Taffer's Engine (v54). Co-op is a plugin of the engine (tfcoop.dll in
// <game>\tfengine\plugins; the interface is engine/tfe_api.h). This file keeps the names the co-op code has always called
// (Log, WriteCode, EntryDetour, QuestIface, CoreAddKexCmds ...), each now going through the engine's interface, so the
// rest of co-op reads as it did when the engine was compiled into the same DLL (v46-v53).
// #included by tfcoop.c first (after the system headers and tfe_api.h).

static const TfeApi *g_api;   // TfePluginLoad
static TfePlugin *g_self;

// --- log: co-op's own file, tfcoop_<pid>.log (the test harness reads it) ---
static int g_verbose;   // v9: periodic diagnostics (test runs: -multiplayer or tfcoop_debug.txt)
#define Log(...) (g_api->Log)(g_self, __FILE__, __LINE__, __VA_ARGS__)
#define LogNet(...) (g_api->Log)(g_self, NULL, 0, __VA_ARGS__)   // state changes: never limited

// --- folders, image, flags ---
static unsigned char *g_exe;       // the exe's image (Co-op's own g_img is set only once co-op's addresses checked out)
static char g_gameDir[MAX_PATH];   // the game folder
static int g_pathLossy;            // v40: a folder path has characters outside this PC's code page
static int g_engineOld;            // v55: the engine is older than 1.2.0 (it can't serve the Co-op page from tfcoop.kpf)
static const char *SaveDir(void) { return g_api->saveDir; }
static int FlagFile(const char *name)
{
    char path[MAX_PATH];
    if (!SaveDir()[0]) return 0;
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\%s", SaveDir(), name);
    return GetFileAttributesA(path) != INVALID_FILE_ATTRIBUTES;
}
// v40: the precise clock in microseconds
static ULONGLONG NowUs(void)
{
    static LARGE_INTEGER qpf;
    LARGE_INTEGER qn;
    if (!qpf.QuadPart) QueryPerformanceFrequency(&qpf);
    QueryPerformanceCounter(&qn);
    ULONGLONG q = (ULONGLONG)qn.QuadPart, f = (ULONGLONG)qpf.QuadPart;
    return q / f * 1000000ull + q % f * 1000000ull / f;
}

// --- addresses: co-op's table (tfc_sigs.h) through the engine's resolver ---
typedef TfeSigTable SigTable;
static int SigResolveTable(const SigTable *t, unsigned char *base, int mod) { return g_api->SigResolve(g_self, t, base, mod); }
static int SigText(unsigned char *base, unsigned *va, unsigned *size)   // the module's .text section
{
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    IMAGE_SECTION_HEADER *sh = IMAGE_FIRST_SECTION(nt);
    for (int i = 0; i < nt->FileHeader.NumberOfSections; i++)
        if (memcmp(sh[i].Name, ".text", 6) == 0) { *va = sh[i].VirtualAddress; *size = sh[i].Misc.VirtualSize; return 1; }
    return 0;
}
// the displacement of a RIP-relative instruction at at (length len, disp32 at dispOff) set so it points at rva
static void SigRip(unsigned char *buf, const unsigned char *at, int dispOff, int len, unsigned char *base, unsigned rva)
{
    *(int *)(buf + dispOff) = (int)((long long)(base + rva) - (long long)(at + len));
}
// The engine's addresses co-op uses (engine/sigs/tfe_sigs.txt), by name (EngineAddrsGet, at load)
static unsigned RVA_CMD_SETS, RVA_CMD_TABLE, RVA_CMD_COUNTS, RVA_SERVICE_MGR, RVA_IID_QUESTDATA, RVA_FN_LOADOUT_LIST,
                RVA_LOADOUT_DIRTY, RVA_RMLFILE_VT, RVA_KEX_CONSOLE_FN, OFF_KEX_HEAD, OFF_KEX_TAIL, RVA_KEX_ARGS_PTR;
static const struct { const char *name; unsigned *v; } COOP_ENGINE_ADDRS[] = {
    { "RVA_CMD_SETS", &RVA_CMD_SETS }, { "RVA_CMD_TABLE", &RVA_CMD_TABLE }, { "RVA_CMD_COUNTS", &RVA_CMD_COUNTS },
    { "RVA_IID_QUESTDATA", &RVA_IID_QUESTDATA }, { "RVA_SERVICE_MGR", &RVA_SERVICE_MGR },
    { "RVA_FN_LOADOUT_LIST", &RVA_FN_LOADOUT_LIST }, { "RVA_LOADOUT_DIRTY", &RVA_LOADOUT_DIRTY }, { "RVA_RMLFILE_VT", &RVA_RMLFILE_VT },
    { "RVA_KEX_CONSOLE_FN", &RVA_KEX_CONSOLE_FN }, { "OFF_KEX_HEAD", &OFF_KEX_HEAD }, { "OFF_KEX_TAIL", &OFF_KEX_TAIL },
    { "RVA_KEX_ARGS_PTR", &RVA_KEX_ARGS_PTR },
};
static void EngineAddrsGet(void)
{
    for (int i = 0; i < (int)(sizeof COOP_ENGINE_ADDRS / sizeof COOP_ENGINE_ADDRS[0]); i++)
        *COOP_ENGINE_ADDRS[i].v = g_api->EngineAddr(COOP_ENGINE_ADDRS[i].name);
}

// --- code changes ---
static int WriteCode(unsigned char *at, const void *bytes, size_t n, const char *what) { return g_api->WriteCode(g_self, at, bytes, n, what); }
static int WriteJump(unsigned char *at, unsigned char *t, size_t n, const char *what) { return g_api->WriteJump(g_self, at, t, n, what); }
static unsigned char *CaveOpen(unsigned char *at, size_t max) { return g_api->CaveOpen(g_self, at, max); }
static void CaveClose(unsigned char *t, unsigned char *end) { g_api->CaveClose(g_self, t, end); }
static unsigned char *DataNear(unsigned char *at, size_t n) { return (unsigned char *)g_api->DataNear(g_self, at, n); }
static int PatchVerified(unsigned char *at, const unsigned char *expect, const unsigned char *repl, size_t n, const char *what)
{
    if (memcmp(at, expect, n) != 0) { Log("ERROR %s: original bytes differ - not patching", what); return 0; }
    if (!WriteCode(at, repl, n, what)) return 0;
    Log("%s: patched at %p", what, at);
    return 1;
}
static int EarlyPatch(unsigned char *at, const unsigned char *expect, const unsigned char *repl, size_t n, const char *what)
{
    if (memcmp(at, expect, n) != 0) { Log("ERROR start-up: %s: original bytes differ - not patching", what); return 0; }
    if (!WriteCode(at, repl, n, what)) return 0;
    Log("start-up: %s patched", what);
    return 1;
}
// a call at a function's entry, shared with the engine's and other plugins' hooks (tfe_api.h Detour)
static int EntryDetourLen(unsigned char *at, const unsigned char *orig, int len, void *fn, int argReg, int useResult, const char *what)
{
    return g_api->Detour(g_self, at, orig, len, fn, argReg, useResult, what);
}
static int EntryDetour(unsigned char *at, const unsigned char *orig, void *fn, int argReg, int useResult, const char *what)
{
    return EntryDetourLen(at, orig, 5, fn, argReg, useResult, what);
}
// the call-out alone (M05Watch writes the jump to it after each load of the mission DLL)
static unsigned char *EntryTramp(unsigned char *at, const unsigned char *orig, int len, void *fn, int argReg, int useResult, const char *what)
{
    return g_api->DetourBuild(g_self, at, orig, len, fn, argReg, useResult, what);
}
static int CodeHas(const unsigned char *f, size_t within, const char *bytes, size_t n)
{
    for (size_t i = 0; i + n <= within; i++) if (memcmp(f + i, bytes, n) == 0) return 1;
    return 0;
}

// --- the game's services, quest values ---
static void **QuestIface(void) { return g_api->Quest(); }
static void QuestRelease(void **q) { TfeQuestRelease(q); }
static int QuestGet(void **q, const char *n) { return TfeQuestGet(q, n); }
static int QuestExists(void **q, const char *n) { return TfeQuestExists(q, n); }
static void QuestPut(void **q, const char *n, int v, int type) { TfeQuestPut(q, n, v, type); }
static void **ServiceIface(unsigned rvaIid) { return rvaIid ? g_api->Service(g_exe + rvaIid) : NULL; }

// --- console commands ---
typedef TfeDarkCmd DarkCmd;
typedef TfeKexCmd KexCmd;
static int CoreAddDarkCmds(DarkCmd *set, int n) { return g_api->AddDarkCmds(g_self, set, n); }
static DarkCmd *CoreDarkCmdFind(const char *name) { return g_api->FindDarkCmd(name); }
static int CoreAddKexCmds(KexCmd *cmds, int n) { return g_api->AddKexCmds(g_self, cmds, n); }
static void KexArgs(char *out, size_t n) { g_api->KexArgs(out, n); }

// at load (TfePluginLoad): the interface, the folders, the engine's addresses
static void EngineLink(const TfeApi *api, TfePlugin *self)
{
    g_api = api; g_self = self;
    g_exe = api->exe;
    strcpy_s(g_gameDir, sizeof g_gameDir, api->gameDir);
    g_pathLossy = (api->flags & TFE_PATH_LOSSY) != 0;
    EngineAddrsGet();
}
