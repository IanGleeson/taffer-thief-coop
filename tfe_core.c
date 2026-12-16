// tfe_core.c: the engine layer under Taffer's Co-op (#included by dxgi_proxy.c ahead of the co-op code).
//
// What any feature that changes the game's code needs, with nothing of co-op in it:
//  - dxgi.dll's exports, forwarded to the system's dxgi.dll (FWD);
//  - the log (Log / LogNet; tfcoop_<pid>.log in Saved Games, the name the test harness reads), the Saved Games folder
//    (SaveDir), flag files there (FlagFile), the game folder (g_gameDir) and image (g_exe);
//  - game addresses by byte pattern (tfc_sigs.c, SigsExe): each user checks the entries it needs itself;
//  - code changes: WriteCode / WriteJump (every other thread paused), shared code caves, PatchVerified / EarlyPatch
//    (the original bytes checked first), EntryDetour (a call at a function's entry, or a gate in front of it);
//  - the game's services (ServiceIface; QuestIface and the Quest* calls) and console commands for scripts and the
//    menu (CoreAddDarkCmds / CoreDarkCmdFind: Dark's commands, Debug.Command; CoreAddKexCmds / KexArgs: the Kex
//    console, kex.execute in the menu's Lua);
//  - CoreWrap (v49: a whole function wrapped, the original still callable) and the engine's settings file (tfengine.txt).
// Engine features built on it: tfe_fixes.c. Co-op (dxgi_proxy.c and the tfc_*.c files) uses both.
// v46 (16 December 2026): split out of dxgi_proxy.c, the code moved as it was; the command helpers are new.

#define FWD(name) __pragma(comment(linker, "/export:" #name "=C:\\Windows\\System32\\dxgi." #name))
FWD(ApplyCompatResolutionQuirking)
FWD(CompatString)
FWD(CompatValue)
FWD(CreateDXGIFactory)
FWD(CreateDXGIFactory1)
FWD(CreateDXGIFactory2)
FWD(DXGID3D10CreateDevice)
FWD(DXGID3D10CreateLayeredDevice)
FWD(DXGID3D10GetLayeredDeviceSize)
FWD(DXGID3D10RegisterLayers)
FWD(DXGIDeclareAdapterRemovalSupport)
FWD(DXGIDisableVBlankVirtualization)
FWD(DXGIDumpJournal)
FWD(DXGIGetDebugInterface1)
FWD(DXGIReportAdapterConfiguration)
FWD(PIXBeginCapture)
FWD(PIXEndCapture)
FWD(PIXGetCaptureState)
FWD(SetAppCompatStringPointer)
FWD(UpdateHMDEmulationStatus)

static FILE *g_log;

static int g_verbose;   // v9: periodic diagnostics in the log (test runs: -multiplayer or tfcoop_debug.txt)

// v19: one write per line under a lock (lines from several threads no longer interleave), the file stops at
// 32 MB, and outside test runs one call site logs at most 20 lines per 10 s (per-frame callers can't
// flood it). Test runs keep every line: the harness reads them.
// v40: the budget is per call site (file + line), not per format string: every Log("%s", ...) shared one budget,
// and net-state lines were dropped with the rest. LogNet lines (state changes) are never limited.
#define LOG_CAP_BYTES (32ull << 20)
#define LOG_SITES 512
static SRWLOCK g_logLock = SRWLOCK_INIT;
static unsigned long long g_logBytes;
static int g_logFull;
static ULONGLONG g_logStart;   // the first minute (start-up: many hook lines) is never limited
static struct { const char *file; int line; ULONGLONG since; unsigned n, dropped; } g_logRate[LOG_SITES];
#define Log(...) LogAt(__FILE__, __LINE__, __VA_ARGS__)
#define LogNet(...) LogAt(NULL, 0, __VA_ARGS__)
static void LogAt(const char *file, int lineNo, const char *fmt, ...)
{
    if (!g_log) return;
    char line[4096]; SYSTEMTIME t; GetLocalTime(&t);
    int o = _snprintf_s(line, sizeof line, _TRUNCATE, "%02d:%02d:%02d.%03d ", t.wHour, t.wMinute, t.wSecond, t.wMilliseconds);
    if (o < 0) o = 0;
    AcquireSRWLockExclusive(&g_logLock);
    if (file && !g_verbose && GetTickCount64() - g_logStart > 60000) {
        ULONGLONG now = GetTickCount64();
        unsigned h = (unsigned)((((ULONG_PTR)file >> 3) * 31u + (unsigned)lineNo) % LOG_SITES);
        for (int i = 0; i < 8; i++, h = (h + 1) % LOG_SITES) {
            if (g_logRate[h].file && (g_logRate[h].file != file || g_logRate[h].line != lineNo)) continue;
            if (!g_logRate[h].file) { g_logRate[h].file = file; g_logRate[h].line = lineNo; g_logRate[h].since = now; }
            if (now - g_logRate[h].since > 10000) {
                if (g_logRate[h].dropped) {
                    int k = _snprintf_s(line + o, sizeof line - o, _TRUNCATE, "(%u more lines like the next were skipped) ", g_logRate[h].dropped);
                    if (k > 0) o += k;
                }
                g_logRate[h].since = now; g_logRate[h].n = 0; g_logRate[h].dropped = 0;
            }
            if (++g_logRate[h].n > 20) { g_logRate[h].dropped++; ReleaseSRWLockExclusive(&g_logLock); return; }
            break;
        }
    }
    va_list ap; va_start(ap, fmt); _vsnprintf_s(line + o, sizeof line - o - 1, _TRUNCATE, fmt, ap); va_end(ap);
    size_t len = strlen(line);
    line[len++] = '\n'; line[len] = 0;
    if (g_logBytes + len > LOG_CAP_BYTES) {
        if (!g_logFull) { g_logFull = 1; fputs("log full (32 MB) - nothing more is written\n", g_log); fflush(g_log); }
    } else {
        fwrite(line, 1, len, g_log); fflush(g_log);
        g_logBytes += len;
    }
    ReleaseSRWLockExclusive(&g_logLock);
}

// v21: the game's Saved Games folder. Windows lets the user move Saved Games (another drive, OneDrive), and the
// game follows the move, so %USERPROFILE%\Saved Games could be the wrong folder: cam_mod.ini wasn't found there
// and co-op stayed off without a word. The folder comes from the shell's own setting (User Shell Folders,
// expanded); registry only, because this runs inside DllMain.
static char g_saveDir[MAX_PATH];   // ...\Nightdive Studios\Thief Remastered
// v40: the proxy's paths come from ANSI APIs; a character outside the system code page (a user name in another
// script) comes back as '?', which no Windows file name can hold. Noted here, said in the log and on the Co-op page.
static int g_pathLossy;
static void PathCheck(const char *p) { if (strchr(p, '?')) g_pathLossy = 1; }
static const char *SaveDir(void)
{
    if (g_saveDir[0]) return g_saveDir;
    char sg[MAX_PATH] = ""; DWORD n = sizeof sg;
    if (RegGetValueA(HKEY_CURRENT_USER, "Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\User Shell Folders",
                     "{4C5C32FF-BB9D-43b0-B5B4-2D72E54EAAA4}", RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ, NULL, sg, &n) != ERROR_SUCCESS || !sg[0]) {
        char up[MAX_PATH];
        if (!GetEnvironmentVariableA("USERPROFILE", up, sizeof up)) return "";
        _snprintf_s(sg, sizeof sg, _TRUNCATE, "%s\\Saved Games", up);
    }
    _snprintf_s(g_saveDir, sizeof g_saveDir, _TRUNCATE, "%s\\Nightdive Studios\\Thief Remastered", sg);
    PathCheck(g_saveDir);
    return g_saveDir;
}

static void OpenLog(void)
{
    const char *dir = SaveDir();
    char path[MAX_PATH];
    if (!dir[0]) return;
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\tfcoop_%lu.log", dir, GetCurrentProcessId());
    g_log = _fsopen(path, "w", _SH_DENYNO);   // readable while the game runs
    g_logStart = GetTickCount64();
    // v9: one log per game start; remove this proxy's logs older than three days.
    // v23: and keep only the newest few, so a day of many starts doesn't pile them up.
    #define LOG_KEEP 5
    char pat[MAX_PATH]; WIN32_FIND_DATAA fd;
    char mine[64]; _snprintf_s(mine, sizeof mine, _TRUNCATE, "tfcoop_%lu.log", GetCurrentProcessId());
    struct { ULONGLONG t; char name[MAX_PATH]; } keep[LOG_KEEP - 1];   // the newest others, newest first
    int kept = 0;
    _snprintf_s(pat, sizeof pat, _TRUNCATE, "%s\\tfcoop_*.log", dir);
    HANDLE h = FindFirstFileA(pat, &fd);
    if (h != INVALID_HANDLE_VALUE) {
        FILETIME now; GetSystemTimeAsFileTime(&now);
        ULONGLONG n = ((ULONGLONG)now.dwHighDateTime << 32) | now.dwLowDateTime;
        do {
            if (!_stricmp(fd.cFileName, mine)) continue;
            ULONGLONG t = ((ULONGLONG)fd.ftLastWriteTime.dwHighDateTime << 32) | fd.ftLastWriteTime.dwLowDateTime;
            char drop[MAX_PATH] = "";
            if (n > t && n - t > 3ull * 24 * 3600 * 10000000) {
                strcpy_s(drop, sizeof drop, fd.cFileName);
            } else {
                int i = kept;                                    // insert by age; whatever falls off the end goes
                while (i > 0 && keep[i - 1].t < t) i--;
                if (i < LOG_KEEP - 1) {
                    if (kept == LOG_KEEP - 1) strcpy_s(drop, sizeof drop, keep[kept - 1].name);
                    else kept++;
                    memmove(&keep[i + 1], &keep[i], (kept - 1 - i) * sizeof keep[0]);
                    keep[i].t = t; strcpy_s(keep[i].name, sizeof keep[i].name, fd.cFileName);
                } else {
                    strcpy_s(drop, sizeof drop, fd.cFileName);
                }
            }
            if (drop[0]) {
                char old[MAX_PATH];
                _snprintf_s(old, sizeof old, _TRUNCATE, "%s\\%s", dir, drop);
                DeleteFileA(old);
            }
        } while (FindNextFileA(h, &fd));
        FindClose(h);
    }
}

// the exe's image (EngineInit). Co-op has its own g_img, set only once co-op's addresses checked out: co-op code
// tests it before touching game memory, so the engine layer never sets that one.
static unsigned char *g_exe;
static char g_gameDir[MAX_PATH];   // the folder of Thief1Remastered.exe (EngineInit)

static int FlagFile(const char *name)
{
    char path[MAX_PATH];
    if (!SaveDir()[0]) return 0;
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\%s", SaveDir(), name);
    return GetFileAttributesA(path) != INVALID_FILE_ATTRIBUTES;
}

// v40: the precise clock in microseconds. Was count / (freq / 1000000) in whole numbers: 19% fast on a 3.58 MHz timer.
static ULONGLONG NowUs(void)
{
    static LARGE_INTEGER qpf;
    LARGE_INTEGER qn;
    if (!qpf.QuadPart) QueryPerformanceFrequency(&qpf);
    QueryPerformanceCounter(&qn);
    ULONGLONG q = (ULONGLONG)qn.QuadPart, f = (ULONGLONG)qpf.QuadPart;
    return q / f * 1000000ull + q % f * 1000000ull / f;
}

#include "tfc_sigs.c"   // v26: resolves tfc_sigs.h

// The exe's addresses, resolved once (DllMain). Returns co-op's verdict: 1 when every entry that is neither optional
// nor an engine feature's was found, with their fixed distances (SigRelationsOk). An engine feature doesn't go by it:
// it checks its own entries (0 = not found).
static int SigsExe(void)
{
    static int done;
    if (!done) {
        done = 1;
        __try { g_sigsOk = SigResolve((unsigned char *)GetModuleHandleW(NULL), 0) == 0 && SigRelationsOk(); }
        __except (EXCEPTION_EXECUTE_HANDLER) { g_sigsOk = 0; Log("sigs: the game's code isn't readable"); }
    }
    return g_sigsOk;
}

// --- code patches (v40) ----------------------------------------------------------------------------------------
// Every trampoline lives in a shared code cave: 64 KB within reach (rel32) of the code it serves, searched below and
// above it, execute-read-write only while one trampoline is written (CaveOpen .. CaveClose, under a lock), execute-read
// otherwise. Before, each trampoline had a 64 KB read-write-execute block of its own for the whole session, searched
// upward only, and the reach was checked after it was written (and the block leaked when it failed). A cave serves
// every site within reach; a site out of reach of all of them (a mission DLL far away) gets another.
#define CAVE_SIZE 0x10000
#define CAVE_MAX 4
static struct { unsigned char *base; size_t used; } g_cave[CAVE_MAX];
static int g_caves, g_caveCur = -1;
static SRWLOCK g_caveLock = SRWLOCK_INIT;
static int Rel32Ok(const unsigned char *from, const unsigned char *to)
{
    long long d = (long long)(to - from);
    return d > -0x7FF00000LL && d < 0x7FF00000LL;   // a margin for the few bytes around a site
}
// free memory within rel32 reach of target, the nearest first, below or above it
static unsigned char *NearFree(unsigned char *target, size_t size, DWORD prot)
{
    SYSTEM_INFO si; GetSystemInfo(&si);
    ULONG_PTR gran = si.dwAllocationGranularity, t = (ULONG_PTR)target;
    for (ULONG_PTR off = gran; off < 0x7FE00000; off += gran)
        for (int up = 0; up < 2; up++) {
            if (!up && t < off + gran) continue;
            ULONG_PTR a = (up ? t + off : t - off) & ~(gran - 1);
            unsigned char *p = (unsigned char *)VirtualAlloc((void *)a, size, MEM_RESERVE | MEM_COMMIT, prot);
            if (!p) continue;
            if (Rel32Ok(target, p) && Rel32Ok(target, p + size)) return p;
            VirtualFree(p, 0, MEM_RELEASE);
        }
    return NULL;
}
// room for a trampoline of up to max bytes within reach of at: the cave is writable and locked until CaveClose
static unsigned char *CaveOpen(unsigned char *at, size_t max)
{
    AcquireSRWLockExclusive(&g_caveLock);
    int k = -1;
    for (int i = 0; i < g_caves && k < 0; i++) {
        unsigned char *p = g_cave[i].base + g_cave[i].used;
        if (g_cave[i].used + max <= CAVE_SIZE && Rel32Ok(at, p) && Rel32Ok(at, p + max)) k = i;
    }
    if (k < 0 && g_caves < CAVE_MAX) {
        unsigned char *b = NearFree(at, CAVE_SIZE, PAGE_EXECUTE_READ);
        if (b) { k = g_caves++; g_cave[k].base = b; g_cave[k].used = 0; }
    }
    DWORD old;
    if (k < 0 || !VirtualProtect(g_cave[k].base, CAVE_SIZE, PAGE_EXECUTE_READWRITE, &old)) {
        DWORD e = GetLastError();
        ReleaseSRWLockExclusive(&g_caveLock);
        Log("ERROR patch: no code cave within reach of %p (%d caves, error %lu)", at, g_caves, k < 0 ? 0 : e);
        return NULL;
    }
    g_caveCur = k;
    return g_cave[k].base + g_cave[k].used;
}
// the trampoline from t up to end is written: the cave goes back to execute-read and the lock is released
static void CaveClose(unsigned char *t, unsigned char *end)
{
    int k = g_caveCur;
    g_cave[k].used = ((size_t)(end - g_cave[k].base) + 15) & ~(size_t)15;
    DWORD old;
    int ok = VirtualProtect(g_cave[k].base, CAVE_SIZE, PAGE_EXECUTE_READ, &old);
    FlushInstructionCache(GetCurrentProcess(), t, (SIZE_T)(end - t));
    g_caveCur = -1;
    ReleaseSRWLockExclusive(&g_caveLock);
    if (!ok) Log("ERROR patch: the code cave stays writable (error %lu)", GetLastError());
}
static unsigned char *DataNear(unsigned char *at, size_t n)   // read-write data within rel32 reach (the resend timer)
{
    unsigned char *d = NearFree(at, n, PAGE_READWRITE);
    if (!d) Log("ERROR patch: no memory within reach of %p for data", at);
    return d;
}

// Suspend every other thread of the game, making sure none is executing inside the bytes we patch. v40: a thread of
// this process that can't be opened or paused fails it (it was counted as safe); one that ended since the snapshot is
// fine. Nothing here may log or allocate while threads are paused (one of them may hold the lock).
// v41 (review): on failure *why / *tid / *err say what failed (the caller logs it once the threads run again).
static int SuspendOthers(HANDLE *hs, int max, unsigned char *lo, unsigned char *hi, const char **why, DWORD *tid, DWORD *err)
{
    *why = "?"; *tid = 0; *err = 0;
    for (int attempt = 0; attempt < 50; attempt++) {
        int n = 0, bad = 0, fail = 0;
        HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
        if (snap == INVALID_HANDLE_VALUE) { *why = "CreateToolhelp32Snapshot"; *err = GetLastError(); return -1; }
        THREADENTRY32 te; te.dwSize = sizeof te;
        DWORD me = GetCurrentThreadId(), pid = GetCurrentProcessId();
        if (Thread32First(snap, &te)) do {
            if (te.th32OwnerProcessID != pid || te.th32ThreadID == me) continue;
            if (n >= max) { fail = 1; *why = "too many threads"; *tid = te.th32ThreadID; *err = (DWORD)max; break; }
            HANDLE h = OpenThread(THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT | SYNCHRONIZE, FALSE, te.th32ThreadID);
            if (!h) {
                DWORD e = GetLastError();
                if (e != ERROR_INVALID_PARAMETER) { fail = 1; *why = "OpenThread"; *tid = te.th32ThreadID; *err = e; break; }
                continue;   // invalid: it ended
            }
            if (SuspendThread(h) == (DWORD)-1) {
                DWORD e = GetLastError();
                int ended = WaitForSingleObject(h, 0) == WAIT_OBJECT_0;
                CloseHandle(h);
                if (!ended) { fail = 1; *why = "SuspendThread"; *tid = te.th32ThreadID; *err = e; break; }
                continue;
            }
            CONTEXT c; c.ContextFlags = CONTEXT_CONTROL;
            if (GetThreadContext(h, &c) && (unsigned char *)c.Rip >= lo && (unsigned char *)c.Rip < hi) bad = 1;
            hs[n++] = h;
        } while (Thread32Next(snap, &te));
        CloseHandle(snap);
        if (!bad && !fail) return n;
        for (int i = 0; i < n; i++) { ResumeThread(hs[i]); CloseHandle(hs[i]); }
        if (fail) return -1;
        Sleep(1);
    }
    *why = "a thread stayed inside the patched bytes (50 tries)";
    return -1;
}

// v40: the one way code (or a vtable) is changed: every other thread paused (none inside the bytes), the protection
// checked and put back, the threads resumed whatever happened. 1 = written. Was copied about nine times, and none
// checked VirtualProtect (a failure faulted with every other thread suspended).
// v41: set while DllMain's attach runs: the exe hasn't reached its entry point, so no other thread can be inside
// game code and the pause is skipped (each thread snapshot cost ~45 ms: ~1.3 s of start-up for ~30 patches)
static volatile LONG g_loaderPhase;
// v41 (review): one writer at a time. The game thread (QuestSendHookInstall, M05Watch) and the Worker both patch;
// two pausing each other at once would leave both suspended. Initialised first thing in DllMain.
static CRITICAL_SECTION g_codeCs;
static int WriteCode(unsigned char *at, const void *bytes, size_t n, const char *what)
{
    static HANDLE hs[1024];   // under g_codeCs
    const char *why = ""; DWORD ftid = 0, ferr = 0;
    EnterCriticalSection(&g_codeCs);
    int cnt = g_loaderPhase ? 0 : SuspendOthers(hs, 1024, at, at + n, &why, &ftid, &ferr);
    if (cnt < 0) {
        LeaveCriticalSection(&g_codeCs);
        Log("ERROR %s: could not pause the other threads (%s, thread %lu, error %lu) - not patched", what, why, ftid, ferr);
        return 0;
    }
    DWORD old, err = 0;
    int ok = VirtualProtect(at, n, PAGE_EXECUTE_READWRITE, &old);
    if (ok) {
        memcpy(at, bytes, n);
        DWORD tmp; VirtualProtect(at, n, old, &tmp);
        FlushInstructionCache(GetCurrentProcess(), at, n);
    } else err = GetLastError();
    for (int i = 0; i < cnt; i++) { ResumeThread(hs[i]); CloseHandle(hs[i]); }
    LeaveCriticalSection(&g_codeCs);
    if (!ok) Log("ERROR %s: VirtualProtect failed (%lu) - not patched", what, err);
    return ok;
}
// a 5-byte jmp at at to t, then nops up to n bytes (the rest of the instructions it replaces)
static int WriteJump(unsigned char *at, unsigned char *t, size_t n, const char *what)
{
    unsigned char patch[16];
    if (n < 5 || n > sizeof patch) return 0;
    memset(patch, 0x90, sizeof patch);
    patch[0] = 0xE9; *(int *)(patch + 1) = (int)(t - (at + 5));
    return WriteCode(at, patch, n, what);
}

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

// A detour at a function's first 5 bytes (one whole instruction, copied to the trampoline): fn is called with
// rcx = the original rcx (argReg 0) or r8 (argReg 2), the other argument registers as they were. useResult:
// 1 = rax replaces rcx before the original runs, 2 = rax replaces rdx, 3 = gate: when fn returns nonzero the
// function returns fn's result minus 1 at once (the original doesn't run). | 0x10: xmm0-3 (float arguments)
// are kept across fn.
static int EntryDetourLen(unsigned char *at, const unsigned char *orig, int len, void *fn, int argReg, int useResult, const char *what);
static int EntryDetour(unsigned char *at, const unsigned char *orig, void *fn, int argReg, int useResult, const char *what)
{
    return EntryDetourLen(at, orig, 5, fn, argReg, useResult, what);
}
// the same with len (5..15) bytes of whole instructions moved to the trampoline (no rip-relative ones)
static unsigned char *EntryTramp(unsigned char *at, const unsigned char *orig, int len, void *fn, int argReg, int useResult, const char *what);
static int EntryDetourLen(unsigned char *at, const unsigned char *orig, int len, void *fn, int argReg, int useResult, const char *what)
{
    unsigned char *t = EntryTramp(at, orig, len, fn, argReg, useResult, what);
    // v40: the first 5 bytes only (a jump); the rest of the moved instructions is never reached. Every other thread is
    // paused while it is written (it was a bare write: hooks installed while the game ran could tear an instruction).
    return t && WriteJump(at, t, 5, what);
}
// v40: builds the trampoline only (M05Watch writes the jump to it again after a reload)
static unsigned char *EntryTramp(unsigned char *at, const unsigned char *orig, int len, void *fn, int argReg, int useResult, const char *what)
{
    __try { if (memcmp(at, orig, len) != 0) { Log("ERROR %s: original bytes differ - not installed", what); return NULL; } }
    __except (EXCEPTION_EXECUTE_HANDLER) { Log("ERROR %s: the code isn't readable - not installed", what); return NULL; }
    unsigned char *t = CaveOpen(at, 160);
    if (!t) return NULL;
    unsigned char *p = t;
    int keepXmm = (useResult & 0x10) != 0;   // float arguments (xmm0-3) survive fn
    useResult &= 0xF;
    unsigned char frame = keepXmm ? 0x68 : 0x28;
    *p++ = 0x51; *p++ = 0x52; *p++ = 0x41; *p++ = 0x50; *p++ = 0x41; *p++ = 0x51;   // push rcx, rdx, r8, r9
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xEC; *p++ = frame;                            // sub rsp,28h/68h (aligned)
    if (keepXmm) for (int x = 0; x < 4; x++) {                                      // movdqu [rsp+28h+16x],xmmx
        *p++ = 0xF3; *p++ = 0x0F; *p++ = 0x7F; *p++ = (unsigned char)(0x44 | (x << 3)); *p++ = 0x24; *p++ = (unsigned char)(0x28 + 16 * x);
    }
    if (argReg == 2) { *p++ = 0x4C; *p++ = 0x89; *p++ = 0xC1; }                     // mov rcx,r8
    *p++ = 0x48; *p++ = 0xB8; *(unsigned long long *)p = (unsigned long long)(ULONG_PTR)fn; p += 8;
    *p++ = 0xFF; *p++ = 0xD0;                                                       // call rax
    if (keepXmm) for (int x = 0; x < 4; x++) {                                      // movdqu xmmx,[rsp+28h+16x]
        *p++ = 0xF3; *p++ = 0x0F; *p++ = 0x6F; *p++ = (unsigned char)(0x44 | (x << 3)); *p++ = 0x24; *p++ = (unsigned char)(0x28 + 16 * x);
    }
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xC4; *p++ = frame;                            // add rsp,28h/68h
    *p++ = 0x41; *p++ = 0x59; *p++ = 0x41; *p++ = 0x58; *p++ = 0x5A; *p++ = 0x59;   // pop r9, r8, rdx, rcx
    if (useResult == 1) { *p++ = 0x48; *p++ = 0x89; *p++ = 0xC1; }                  // mov rcx,rax
    if (useResult == 2) { *p++ = 0x48; *p++ = 0x89; *p++ = 0xC2; }                  // mov rdx,rax
    if (useResult == 3) {                                                           // test eax,eax / jz +4
        *p++ = 0x85; *p++ = 0xC0; *p++ = 0x74; *p++ = 0x04;
        *p++ = 0x8D; *p++ = 0x40; *p++ = 0xFF; *p++ = 0xC3;                         // lea eax,[rax-1] / ret
    }
    memcpy(p, orig, len); p += len;                                                 // the original first instruction(s)
    *p++ = 0xE9; *(int *)p = (int)((at + len) - (p + 4)); p += 4;                   // jmp back
    CaveClose(t, p);
    return t;
}

// --- quest data from the proxy (v11) ---------------------------------------------------------------------
// IQuestData (service manager QueryInterface): +0x10 Release, +0x18 Create(name, value, type 0 mission /
// 1 campaign), +0x20 Set(name, value), +0x28 Get(name), +0x30 Exists(name), +0x40 Iter(type) -> iterator with
// +0x18 Done() (0 = more), +0x20 Next(), +0x28 Name(), +0x30 Value() (quest_data_list 0x46C2E0, shop setup 0x2B0070).
static void **QuestIface(void)
{
    if (!RVA_SERVICE_MGR || !RVA_IID_QUESTDATA) return NULL;   // v46: each user of the engine layer checks its own
    void **mgr = *(void ** volatile *)(g_exe + RVA_SERVICE_MGR), **q = NULL;
    if (!mgr) return NULL;
    typedef int (*QIFn)(void *, const void *, void ***);
    if ((*(QIFn **)mgr)[0](mgr, g_exe + RVA_IID_QUESTDATA, &q) != 0) return NULL;
    return q;
}
static void QuestRelease(void **q) { if (q) (*(unsigned long (***)(void *))q)[0x10 / 8](q); }
static int QuestGet(void **q, const char *n) { return (*(int (***)(void *, const char *))q)[0x28 / 8](q, n); }
static int QuestExists(void **q, const char *n) { return (*(int (***)(void *, const char *))q)[0x30 / 8](q, n); }
static void QuestPut(void **q, const char *n, int v, int type)   // set, or create with that type
{
    if (QuestExists(q, n)) (*(int (***)(void *, const char *, int))q)[0x20 / 8](q, n, v);
    else (*(int (***)(void *, const char *, int, int))q)[0x18 / 8](q, n, v, type);
}
static void **ServiceIface(unsigned rvaIid)
{
    if (!RVA_SERVICE_MGR || !rvaIid) return NULL;   // v46
    void **mgr = *(void ** volatile *)(g_exe + RVA_SERVICE_MGR), **i = NULL;
    if (!mgr) return NULL;
    typedef int (*QIFn)(void *, const void *, void ***);
    if ((*(QIFn **)mgr)[0](mgr, g_exe + rvaIid, &i) != 0) return NULL;
    return i;
}

static int CodeHas(const unsigned char *f, size_t within, const char *bytes, size_t n)
{
    for (size_t i = 0; i + n <= within; i++) if (memcmp(f + i, bytes, n) == 0) return 1;
    return 0;
}

// Dark console command descriptor (0x28 bytes): name, type (0 = no argument, 5 = string argument),
// function, help text, flags (ANDed with a global mask at dispatch: 0 = never runs; the engine uses -1).
typedef struct { const char *name; int type; int pad; void *fn; const char *help; unsigned long long flags; } DarkCmd;

// The Kex console (kex.execute from the menu's Lua, the ~ console) has its own command list and doesn't
// see Dark's command tables: "Unknown command: tfcoop_ui" (run c1). Its commands are nodes
// { name, next, fn(void), 0 } appended by static initialisers (e.g. 0x11A60 for net_host) to the list at
// console+0x10040 (head) / +0x10048 (tail); console = 0x13E0F0(). A command reads its argument text from
// the args object [0x19C4E40]: +0x10 char*, +0x18 length (net_client's wrapper 0x3366D0 via 0x214E0).
typedef struct KexCmd { const char *name; struct KexCmd *next; void (*fn)(void); void *extra; } KexCmd;
static void KexArgs(char *out, size_t n)
{
    out[0] = 0;
    if (!RVA_KEX_ARGS_PTR) return;   // v46
    __try {
        unsigned char *a = *(unsigned char **)(g_exe + RVA_KEX_ARGS_PTR);
        const char *s = a ? *(const char **)(a + 0x10) : NULL;
        size_t len = a ? *(size_t *)(a + 0x18) : 0;
        if (s && len) { if (len >= n) len = n - 1; memcpy(out, s, len); out[len] = 0; }
    } __except (EXCEPTION_EXECUTE_HANDLER) { out[0] = 0; }
}

// --- console commands (v46: the table work out of co-op's RegisterCommands) -------------------------------------
// Dark's command sets: a count (RVA_CMD_SETS), a table of set pointers (RVA_CMD_TABLE) and each set's size
// (RVA_CMD_COUNTS). A set added here runs like the game's own (scripts: Debug.Command). Game thread only.
// Returns the set's number, -2 when it is in already, -1 when the table is full or unknown.
static int CoreAddDarkCmds(DarkCmd *set, int n)
{
    int *sets = (int *)(g_exe + RVA_CMD_SETS);
    void **table = (void **)(g_exe + RVA_CMD_TABLE);
    int *counts = (int *)(g_exe + RVA_CMD_COUNTS);
    if (!RVA_CMD_SETS || !RVA_CMD_TABLE || !RVA_CMD_COUNTS) { Log("commands: the command table wasn't found - not registering"); return -1; }
    if (*sets < 0 || *sets >= 0x100) { Log("commands: table full or unknown (%d) - not registering", *sets); return -1; }
    for (int i = 0; i < *sets; i++) if (table[i] == (void *)set) return -2;
    table[*sets] = set;
    counts[*sets] = n;
    (*sets)++;
    return *sets - 1;
}
// a command of any set (the game's own too), NULL when there is none. Game thread only.
static DarkCmd *CoreDarkCmdFind(const char *name)
{
    if (!RVA_CMD_SETS || !RVA_CMD_TABLE || !RVA_CMD_COUNTS) return NULL;
    int sets = *(int *)(g_exe + RVA_CMD_SETS);
    void **table = (void **)(g_exe + RVA_CMD_TABLE);
    int *counts = (int *)(g_exe + RVA_CMD_COUNTS);
    for (int i = 0; i < sets && i < 0x100; i++) {
        DarkCmd *c = (DarkCmd *)table[i];
        for (int j = 0; c && j < counts[i]; j++) if (c[j].name && strcmp(c[j].name, name) == 0) return &c[j];
    }
    return NULL;
}
// the Kex console's list: cmds appended (each node's next is ours to set). Game thread only, once per list. 1 = in.
static int CoreAddKexCmds(KexCmd *cmds, int n)
{
    if (!RVA_KEX_CONSOLE_FN || !OFF_KEX_HEAD || !OFF_KEX_TAIL) return 0;
    __try {
        unsigned char *con = ((unsigned char *(*)(void))(g_exe + RVA_KEX_CONSOLE_FN))();
        KexCmd **head = (KexCmd **)(con + OFF_KEX_HEAD), **tail = (KexCmd **)(con + OFF_KEX_TAIL);
        for (int i = 0; i < n; i++) {
            KexCmd *c = &cmds[i];
            c->next = NULL;
            if (!*head) *head = c;
            if (*tail) (*tail)->next = c;
            *tail = c;
        }
        return 1;
    } __except (EXCEPTION_EXECUTE_HANDLER) { return 0; }
}

// --- wrapping a whole function (v49) -----------------------------------------------------------------------------
// The function's entry jumps to fn; the returned pointer runs the original (its first len bytes - whole instructions,
// none RIP-relative - copied, then a jump back), so fn can call it and do its own work before or after. DllMain only
// (or under WriteCode's pause). *orig_out is set before the jump goes live (a thread entering at once finds it); NULL
// when not installed (logged).
static void *CoreWrap(unsigned char *at, const unsigned char *orig, int len, void *fn, void *volatile *orig_out, const char *what)
{
    *orig_out = NULL;
    if (len < 5 || len > 15) return NULL;
    __try { if (memcmp(at, orig, len) != 0) { Log("ERROR %s: original bytes differ - not installed", what); return NULL; } }
    __except (EXCEPTION_EXECUTE_HANDLER) { Log("ERROR %s: the code isn't readable - not installed", what); return NULL; }
    unsigned char *t = CaveOpen(at, 64);
    if (!t) return NULL;
    unsigned char *p = t;
    memcpy(p, orig, len); p += len;                                                 // the original's first instructions
    *p++ = 0xE9; *(int *)p = (int)((at + len) - (p + 4)); p += 4;                   // jmp back into it
    unsigned char *j = p;                                                           // the entry's jump lands here:
    *p++ = 0xFF; *p++ = 0x25; *(int *)p = 0; p += 4;                                // jmp [rip+0]
    *(unsigned long long *)p = (unsigned long long)(ULONG_PTR)fn; p += 8;           // dq fn
    CaveClose(t, p);
    *orig_out = t;   // review: before the entry's jump, not after
    if (!WriteJump(at, j, len, what)) { *orig_out = NULL; return NULL; }
    return t;
}

// --- the engine's settings (v49) -----------------------------------------------------------------------------------
// Saved Games\...\tfengine.txt: one "key=value" a line ('#' starts a comment). Read once at start-up (EngineInit); a
// missing file or key means the default. v52: the settings page writes it (EngineSettingPut); comments and unknown keys stay.
#define TFE_VERSION 52   // the proxy's version (the start-up log line, the settings page's Engine tab)
#define TFE_SETTINGS_MAX 8192
static char g_tfeSettings[TFE_SETTINGS_MAX];
static int g_tfeSettingsCut;   // v52 (review): the file is longer than the buffer - never written back (it would lose the rest)
static void EngineSettingsLoad(void)
{
    char path[MAX_PATH];
    g_tfeSettings[0] = 0;
    g_tfeSettingsCut = 0;
    if (!SaveDir()[0]) return;
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\tfengine.txt", SaveDir());
    HANDLE h = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) return;
    DWORD n = 0;
    if (!ReadFile(h, g_tfeSettings, TFE_SETTINGS_MAX - 1, &n, NULL)) n = 0;
    LARGE_INTEGER size;
    if (GetFileSizeEx(h, &size) && size.QuadPart > (LONGLONG)n) g_tfeSettingsCut = 1;
    CloseHandle(h);
    g_tfeSettings[n] = 0;
    if (n >= 3 && (unsigned char)g_tfeSettings[0] == 0xEF && (unsigned char)g_tfeSettings[1] == 0xBB && (unsigned char)g_tfeSettings[2] == 0xBF)
        memmove(g_tfeSettings, g_tfeSettings + 3, n - 2);   // a UTF-8 BOM (Notepad, PowerShell 5.1) would hide the first key
}
// the value of key (trimmed) into out; 0 when the key isn't there (out = def). A key given twice: the last one counts
// (a settings page can append).
static int EngineSetting(const char *key, char *out, size_t n, const char *def)
{
    size_t kl = strlen(key);
    int found = 0;
    strcpy_s(out, n, def ? def : "");
    for (const char *l = g_tfeSettings; *l; ) {
        const char *e = l; while (*e && *e != '\n') e++;
        const char *s = l; while (s < e && (*s == ' ' || *s == '\t')) s++;
        if (*s != '#' && (size_t)(e - s) > kl && _strnicmp(s, key, kl) == 0) {
            const char *v = s + kl; while (v < e && (*v == ' ' || *v == '\t')) v++;
            if (v < e && *v == '=') {
                v++; while (v < e && (*v == ' ' || *v == '\t')) v++;
                const char *z = e; while (z > v && (z[-1] == '\r' || z[-1] == ' ' || z[-1] == '\t')) z--;
                size_t len = (size_t)(z - v); if (len >= n) len = n - 1;
                memcpy(out, v, len); out[len] = 0;
                found = 1;
            }
        }
        l = *e ? e + 1 : e;
    }
    return found;
}
// v52: key=value into the settings (every earlier line of that key taken out, the new one at the end) and the file
// written again (a temporary file, then moved over it). Game thread (the settings page's command). 1 = written; 0 = not
// (the setting still counts for this session). The file is read once at start-up: edits made to it while the game runs
// are replaced by the next change from the page.
static int EngineSettingPut(const char *key, const char *value)
{
    static char buf[TFE_SETTINGS_MAX];
    if (g_tfeSettingsCut || !SaveDir()[0]) return 0;
    size_t kl = strlen(key), o = 0;
    for (const char *l = g_tfeSettings; *l; ) {
        const char *e = l; while (*e && *e != '\n') e++;
        const char *s = l; while (s < e && (*s == ' ' || *s == '\t')) s++;
        int mine = 0;
        if (*s != '#' && (size_t)(e - s) >= kl && _strnicmp(s, key, kl) == 0) {
            const char *v = s + kl; while (v < e && (*v == ' ' || *v == '\t')) v++;
            mine = v < e && *v == '=';
        }
        size_t len = (size_t)(e - l) + (*e ? 1 : 0);
        if (!mine) {
            if (o + len >= sizeof buf) return 0;
            memcpy(buf + o, l, len); o += len;
            if (!*e && len && buf[o - 1] != '\n') { if (o + 2 >= sizeof buf) return 0; buf[o++] = '\r'; buf[o++] = '\n'; }
        }
        l = e + (*e ? 1 : 0);
    }
    int n = _snprintf_s(buf + o, sizeof buf - o, _TRUNCATE, "%s=%s\r\n", key, value);
    if (n < 0) return 0;
    o += (size_t)n;
    memcpy(g_tfeSettings, buf, o); g_tfeSettings[o] = 0;
    char path[MAX_PATH], tmp[MAX_PATH];
    if (!SaveDir()[0]) return 0;
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\tfengine.txt", SaveDir());
    _snprintf_s(tmp, sizeof tmp, _TRUNCATE, "%s\\tfengine.txt.new", SaveDir());
    HANDLE h = CreateFileA(tmp, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) return 0;
    DWORD w = 0; BOOL ok = WriteFile(h, g_tfeSettings, (DWORD)o, &w, NULL) && w == (DWORD)o;
    CloseHandle(h);
    if (!ok || !MoveFileExA(tmp, path, MOVEFILE_REPLACE_EXISTING)) { DeleteFileA(tmp); return 0; }
    return 1;
}
// a number, or yes / no words (true, on, yes = 1; false, off, no = 0)
static int EngineSettingInt(const char *key, int def)
{
    char v[32];
    if (!EngineSetting(key, v, sizeof v, NULL)) return def;
    if (!_stricmp(v, "true") || !_stricmp(v, "on") || !_stricmp(v, "yes")) return 1;
    if (!_stricmp(v, "false") || !_stricmp(v, "off") || !_stricmp(v, "no")) return 0;
    return atoi(v);
}

// --- start-up (v46) ----------------------------------------------------------------------------------------------
// DllMain (attach), first: the code writer's lock, the game folder. g_loaderPhase stays 1 until DllMain ends.
static void EngineInit(HINSTANCE inst)
{
    g_loaderPhase = 1;
    g_exe = (unsigned char *)GetModuleHandleW(NULL);
    InitializeCriticalSection(&g_codeCs);   // v41: before any WriteCode
    DisableThreadLibraryCalls(inst);
    DWORD gn = GetModuleFileNameA(NULL, g_gameDir, MAX_PATH);
    char *gs = (gn && gn < MAX_PATH) ? strrchr(g_gameDir, '\\') : NULL;
    if (gs) *gs = 0; else g_gameDir[0] = 0;
    PathCheck(g_gameDir);   // v40
    EngineSettingsLoad();   // v49
}
