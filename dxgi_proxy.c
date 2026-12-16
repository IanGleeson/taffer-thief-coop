// Co-op experiment: dxgi.dll proxy for Thief: The Dark Project Remastered (build 1.1.7314).
//
// Thief1Remastered.exe imports dxgi.dll, so a dxgi.dll in the game folder loads before the system
// one. Every real dxgi export is forwarded to C:\Windows\System32\dxgi.dll.
//
// The first need: the DirectPlay emulation kicks every joining player with "Maximum players reached" because
// its player limit (one byte, session object +0x54: RVA_LIMIT_BYTE) is never set in Thief and stays 0 (System
// Shock 2's multiplayer menu writes 4 there). The join check itself is patched to a constant (MAX_PLAYERS).
//
// Safety:
//  - does nothing unless the tfcoop mod is enabled or the command line contains "-multiplayer";
//  - every game address is found by byte pattern first (tfc_sigs.c), and each patch checks the bytes it replaces;
//  - logs to Saved Games\Nightdive Studios\Thief Remastered\tfcoop_<pid>.log.
//
// v7 patches the frob pickup gate and waits 1.5 s after load before the synch.
// v8 (co-op death): EndMission gate + console commands tfcoop_hold_death / tfcoop_revive for the script.
// v37: the host can load a save, quick load or restart during a co-op mission; the partner reloads with it (g_reload).
// v38: on a restart the client restarts too (own briefing and shop). v39: the death hold goes off at every mission end.
// v40 (audit 15 December): partner messages checked (knockouts, credits, kit values), one WriteCode / code cave for
// every patch, hooks that went in late now go in at start-up, g_kit / g_reload changed on the game thread only, the
// proxy's own quest values no longer go over the network, test flags and pre-v6 paths removed.
// v41: the structure offsets the proxy reads and writes (netman, player mode, physics model, ghosts, motion database...)
// are read out of the game's own code at start-up (OFF_* in tfc_sigs.h), so a game update that changes one switches
// co-op (or only the feature using it) off with a log line instead of the proxy using the wrong field.
// v6 sends loop message 0x400 from the main loop like System Shock 2 (see LoopExtra).
// v3 adds a detour (see TfcHook below and tfc_stub.asm) that calls the game's own netman StartSynch
// once per mission load on the game thread, because Thief never calls it, and logs the synch state.
//
// Build (x64 Native Tools / vcvars64):
//   ml64 /nologo /c /Fo tfc_stub.obj tfc_stub.asm
//   cl /nologo /O2 /W3 /LD dxgi_proxy.c tfc_stub.obj /Fe:dxgi.dll /link /NOLOGO

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <math.h>
#include <intrin.h>
#include <stdio.h>
#include <string.h>
#include <share.h>
#include <tlhelp32.h>
#include <stdlib.h>
#include <stddef.h>   // v30: offsetof
#include "tfc_sigs.h"   // v26: game addresses by byte pattern (sigs/make_sigs.py)
#pragma comment(lib, "advapi32.lib")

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

// v40: the join check is "players < limit" with the host counted (decompiled, devlog v21); System Shock 2 writes its 4
// for four players in all. 4-player research (phase 0, 15 December 2026): 4 players plus one slot of slack (a player
// who crashed and joins again isn't refused while the engine still lists their old player). The netman has its own
// limit of 4 (net+0x250, constructor), enough for 4 players but not for that rejoin yet; the session layer (one
// partner, S.peer) still refuses a second partner from the Co-op page.
#define MAX_PLAYERS      5
// RVA_LIMIT_BYTE: session object (RVA_SESSION) + 0x54
// RVA_LIMIT_CHECK: movzx ecx, byte ptr [rip+...] -> the limit byte
// net state read for the log (from static analysis of 1.1.7314; meanings partly inferred)
// RVA_REMOTE_INGAME: remote players in game mode ("GameMode" net messages)
// RVA_LOCAL_INGAME: this machine in game mode
// RVA_PAUSE_FEATURE: "pause until all players are in game mode" switch
// RVA_SYNCHING: netman synch in progress
// RVA_PLAYER_OBJ: player object id
static const unsigned char CHECK_BYTES[7] = {   // v26: the displacement is filled in at run time (SigRip)
    0x0F, 0xB6, 0x0D, 0xAA, 0x16, 0x34, 0x01 };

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

// --- StartSynch detour (v3) ----------------------------------------------------------------------
// Thief never calls netman StartSynch (System Shock 2 calls it from its loading screen), so the
// "GameMode" handler ignores the other player's messages and both sides stay net-paused.
// We detour the network loop handler's per-frame branch (RVA 0x4ABE9C: cmp [synching],0 / je)
// to TfcStub (tfc_stub.asm), which calls TfcHook on the game thread every frame.
// RVA_SYNCH_DONE: set when the synch handshake finished
// RVA_GAMEMODE_OK: GameMode handler accepts messages once synch began (event 8)
// RVA_NETMAN_PTR: netman object (same as rdi at the hook)
// RVA_GHOST_FRAME_MS: v22: last sim frame's ms (int), the ghost code's dt
// RVA_FN_STARTSYNCH: void StartSynch(netman)
// RVA_FN_PAUSECHECK: void (void): re-evaluates the "all players in game mode" pause
// RVA_HOOK_ZERO: original je target (synching == 0)
// RVA_HOOK_NONZERO: fall-through (synching != 0)
static const unsigned char HOOK_BYTES[13] = { 0x83, 0x3D, 0xB1, 0x6A, 0x27, 0x0F, 0x00, 0x0F, 0x84, 0x6E, 0xFF, 0xFF, 0xFF };

extern void TfcStub(void);
extern unsigned char g_synch;
extern unsigned long long g_jmpZero, g_jmpNonZero;

static unsigned char *g_img;
static volatile int g_armed = 1, g_nudged = 0;
// v20: the time between our StartSynch and the synch's end (both copies loading): a partner lost there left
// this copy paused for good ("PAUSED" and nothing else)
static volatile int g_synchWithPeer;     // a partner was connected when this mission's synch began
static volatile int g_partnerOutPre;     // the partner left for the menus before the synch finished (review 2: every other
                                         // player is out or in the mission - tfc_session.c SesOutPre, per player)
static int SesOutPre(ULONGLONG now);     // tfc_session.c (review 2)
static int SesOutPreLink(void);
static ULONGLONG g_preStuckSince;        // the partner has been in a mission (or loading one) while we wait
static int g_preAloneLog;
static int g_noSynchTest = -1;           // test: TFCOOP_NOSYNCH in this copy's environment
static void PreSynchWatch(unsigned char *img, void *net, int playerObj);
static int SesPartnerState(void);
static void SesRequestDrop(void);
static void LinkWrite(const char *state);   // tfc_session.c
static ULONGLONG g_nudgedAt;   // v9: when this mission's synch nudge ran (PartnerOutCheck waits for it)
// v9: set when EndMission goes through (End Game, mission over, death, a load from the menu); cleared by the
// next mission's synch. The player object id stays set after End Game (run c11), so it can't tell.
static volatile int g_missionEnded;
static volatile int g_rearm;   // v9: set by EndMission, TfcHook re-arms the per-mission synch
// v37: the host loads a save (1) or restarts the mission (2) during a co-op mission, for both players. Set on both
// copies (the client by M_RELOAD) and cleared when the next mission's synch is done. While the old mission still
// runs it sends no ghost updates (the other copy may already be in the new one), a partner leaving it isn't
// "left the mission", and EndMission tells the partner nothing. g_reloadGo: the game thread loads now
// (host: g_reloadSlot; client: the host's save in slot 20). g_reloadMenu: the host asked from the menu (Load Game),
// whose wait dialog loads by itself when the partner is ready (reloadready in the state file); if it hasn't started
// the load by g_reloadGoAt (the dialog was closed), the proxy does.
static volatile int g_reload, g_reloadGo, g_reloadSlot, g_reloadMenu;
// v42 late join (a player joins while the host plays a mission), game thread: 0 none; 1 new players are let in and
// we wait for their game to join ours; 2 our mission is paused and saved, the load for both is under way (v37 path).
// g_ljReq: the session thread's request (1 let new players in, 2 the same for a late join, 3 stop). g_leavePatched:
// a guest leaving no longer ends our game's session (start-up patch RVA_LEAVE_ENDS); without it no late join.
static volatile int g_lj, g_ljReq, g_ljStop, g_leavePatched;
static ULONGLONG g_ljAt, g_ljSeenAt;
static int g_ljBase;
static volatile ULONGLONG g_reloadGoAt;
// review: g_reloadNow = this copy's load or restart has actually started (the old mission is being replaced now).
// Only then does EndMission go through unheld and untold; during the transfer before it a death hold still applies.
static volatile int g_reloadNow; static volatile ULONGLONG g_reloadNowAt;
// v38: the host restarts the mission while we are in it: our game restarts it too, natively, so the client gets its
// own briefing and shop (own money, own purchases) and then joins the host's relayed start like a new mission
static volatile int g_clientRestart;
static void SesWhere(int w);
// v37: avatars a co-op save brought (AvatarsLoadSkip); removed once the loaded mission runs, before the synch
static volatile int g_staleAvPending;
static void StaleAvatarsRemove(void);
// v9 relay (tfc_session.c): a fresh co-op mission start on the host is saved and sent to the client, because
// two copies that each start a mission themselves give the players different object ids (run c16: the
// client's Garrett was 1342, the host's 1) and the client crashed in the ghost code 2 s after the synch.
static int SesRole(void);
static int SesPeer(void);
static void SesRequestRelay(void);
static volatile int g_expectSaveLoad;
// RVA_FN_SLOTPATH: (slot) -> path object (thief.save_game's lambda 0x2C4F90)
// RVA_FN_OPENSAVE: (path, 1) -> write stream, vtable slot 2 = close
// RVA_FN_SAVEGAME: (description, stream) -> HRESULT
#define TFC_RELAY_SLOT_N  21
static int RelaySaveRaw(const char *what)   // game thread: this mission into the relay slot (v42: also for a late join)
{
    __try {
        void *path = ((void *(*)(int))(g_img + RVA_FN_SLOTPATH))(TFC_RELAY_SLOT_N);
        void *st = ((void *(*)(void *, int))(g_img + RVA_FN_OPENSAVE))(path, 1);
        if (!st) { Log("relay: couldn't open slot %d for writing", TFC_RELAY_SLOT_N); return 0; }
        int hr = ((int (*)(const char *, void *))(g_img + RVA_FN_SAVEGAME))("Co-op", st);
        (*(void (***)(void *))st)[2](st);
        Log("relay: %s saved to slot %d (hr %08X)", what, TFC_RELAY_SLOT_N, hr);
        return hr >= 0;
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("relay: the save faulted"); return 0; }
}
static int RelaySave(void)   // game thread
{
    if (!RelaySaveRaw("new mission")) return 0;
    SesRequestRelay();
    return 1;
}
// Load a hidden co-op slot from anywhere, a running mission included (v11). quick_load's handler 0x43FB80 is
// just 0x43FC00(0x4A2A10("quick.sav")): 0x43FC00 opens the save, reads its description and hands it to the
// game's own save loader (kexThiefSaveLoader, loading.rml), -0x400 = couldn't open (it then shows the
// "load failed" message). 0x4A2A10 and 0x2C2AC0 build the same kind of path (both feed 0x951AD0), so a slot
// goes in the same way. Only slots 20-29: the player's own saves are never loaded from here.
// v37: thief.load_game (Lua, 0x2C5BA0 in the old build) is only this path + 0x43FC00 call, and 0x43FC00 itself
// switches the screen to loading.rml, so a load from here is the menu's own load, a menu open or not.
static int LoadSlotAny(int slot);
static int LoadSlot(int slot)   // game thread; returns the HRESULT (or -1 refused/faulted)
{
    if (slot < 20 || slot > 29) { Log("load: slot %d refused (only the co-op slots 20-29)", slot); return -1; }
    return LoadSlotAny(slot);
}
static int LoadSlotAny(int slot)   // game thread: any save slot (15 = quick.sav); the host's co-op reload uses it
{
    __try {
        void *path = ((void *(*)(int))(g_img + RVA_FN_SLOTPATH))(slot);
        int hr = ((int (*)(void *))(g_img + RVA_FN_LOADSAVE))(path);
        Log("load: slot %d -> %d", slot, hr);
        return hr;
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("load: slot %d faulted", slot); return -1; }
}
static void CmdLoadSlot(const char *arg) { LoadSlot(arg ? atoi(arg) : -1); }

static ULONGLONG g_playerSince;   // when the player object appeared (v7 delays StartSynch by 1.5 s)
static volatile unsigned long g_hookCalls;
// RVA_FN_FLUSHPLAYER: void Flush(netman, playerQueueNode, guaranteed)
// RVA_OBJNET: ObjNet interface*: vtable +0x38 IsProxy(obj), +0x40 HostedHere(obj)

#include "tfc_sigs.c"   // v26: resolves tfc_sigs.h

static int FlagFile(const char *name)
{
    char path[MAX_PATH];
    if (!SaveDir()[0]) return 0;
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\%s", SaveDir(), name);
    return GetFileAttributesA(path) != INVALID_FILE_ATTRIBUTES;
}

// v11: each player's own shop (defined further down)
static volatile int g_kit;
static volatile int g_dustHooks;  // v24: Grave Dust hooks in (grave dust section)
static void DustClear(const char *why);   // v25 (grave dust section)
static volatile int g_kitAbort;   // v19: the session ended (session thread): the game thread drops the shop run / load
static ULONGLONG g_kitSince, g_kitArmedAt;
static int g_kitLeft;
static void __cdecl CmdKit(const char *arg);
static void KitRestore(void);
static void KitAbortCheck(void);
static void KitLoadFailed(void);
static void SesLock(void);
static void SesUnlock(void);
static void SesSet(const char *phase, const char *fmt, ...);
static void SesLoadFail(void);
static void EconSync(void);
static volatile int g_hostEnd;
static void KitFilePath(char *out, size_t n);
static void FadeIn(void);
// RVA_PLAYER_MODE_PTR: player mode struct*, +0x24 = mode, +0x40 fade start, +0x44 fade rate
// RVA_SIM_TIME_MS: sim time in ms (the fade code reads it)

// v40 (audit 2.19): g_kit, g_reload and g_reloadNow change on the game thread only (the session thread's
// check-then-set raced the game thread's). The session thread posts what it wants; LoopExtra and TfcHook run the
// requests at their start, in the order they came (a gear list, then the save's failure: the kit state is set, then
// dropped). A request made on the game thread runs at once.
enum { GR_KIT_LOAD = 1, GR_RELOAD_SET, GR_RELOAD_CLEAR, GR_RELOAD_CLEAR2, GR_RELOAD_DROP, GR_RELOAD_GO, GR_RELOAD_GONE, GR_RELOAD_CANCEL,
       GR_LJ_OPEN, GR_LJ_STOP };   // v42: arg 0 let new players in, 1 the same for a late join; stop a late join
#define GR_MAX 32
typedef struct { int op, arg; } GameReqItem;
static GameReqItem g_gr[GR_MAX];
static volatile int g_grN;
static SRWLOCK g_grLock = SRWLOCK_INIT;
static volatile DWORD g_gameThread;
static void GameReqApply(int op, int arg)
{
    switch (op) {
    case GR_KIT_LOAD: g_kitLeft = 0; g_kit = 3; break;                     // the client's gear for the save that loads next
    case GR_RELOAD_SET: g_reload = arg; if (arg == 2) g_clientRestart = 1; break;   // M_RELOAD: 1 load, 2 restart
    case GR_RELOAD_CLEAR: g_reload = 0; break;
    case GR_RELOAD_CLEAR2: if (g_reload == 2) g_reload = 0; break;         // the host gave up its restart
    case GR_RELOAD_DROP: g_reload = 0; if (g_kit == 3) g_kit = 0; break;   // the host's save couldn't be stored here
    case GR_RELOAD_GO: g_reloadGo = 1; break;
    case GR_RELOAD_GONE:                                                    // the partner went during a load for both
        if (g_reload) { if (arg && !g_reloadNow) g_reloadGo = 0; g_reload = 0; }   // arg 1: we are the client
        break;
    case GR_RELOAD_CANCEL: g_reload = 0; g_reloadGo = 0; g_reloadGoAt = 0; g_reloadNow = 0; break;
    case GR_LJ_OPEN: g_ljReq = arg ? 2 : 1; break;   // v42: TfcHook does it (LateJoinTick)
    case GR_LJ_STOP: g_ljStop = 1; g_ljReq = 0; break;   // an open asked for before it is dropped
    }
}
// v41 (review): the requests are applied while g_grLock is held (they only set variables, nothing can fault or lock),
// so ReloadSeen() on the session thread never sees them gone from the queue but not yet applied. A request made on
// the game thread first applies the older ones still queued, then its own: the order stays as they were made.
static void GameReqDrainLocked(void)   // game thread, g_grLock held
{
    for (int i = 0; i < g_grN; i++) GameReqApply(g_gr[i].op, g_gr[i].arg);
    g_grN = 0;
}
static void GameReq(int op, int arg)
{
    if (g_gameThread && GetCurrentThreadId() == g_gameThread) {
        AcquireSRWLockExclusive(&g_grLock);
        GameReqDrainLocked();
        GameReqApply(op, arg);
        ReleaseSRWLockExclusive(&g_grLock);
        return;
    }
    AcquireSRWLockExclusive(&g_grLock);
    int ok = g_grN < GR_MAX;
    if (ok) { g_gr[g_grN].op = op; g_gr[g_grN].arg = arg; g_grN++; }
    ReleaseSRWLockExclusive(&g_grLock);
    if (!ok) Log("ERROR game request %d dropped (queue full)", op);
}
// g_reload as it will be once the requests still queued have run: the session thread reads this where a message right
// behind the one that posted (M_START_SAVE after M_RELOAD) must see the change
static int ReloadSeen(void)
{
    AcquireSRWLockExclusive(&g_grLock);
    int v = g_reload;
    for (int i = 0; i < g_grN; i++)
        switch (g_gr[i].op) {
        case GR_RELOAD_SET: v = g_gr[i].arg; break;
        case GR_RELOAD_CLEAR: case GR_RELOAD_DROP: case GR_RELOAD_GONE: case GR_RELOAD_CANCEL: v = 0; break;
        case GR_RELOAD_CLEAR2: if (v == 2) v = 0; break;
        }
    ReleaseSRWLockExclusive(&g_grLock);
    return v;
}
static void GameReqRun(void)   // game thread
{
    if (!g_gameThread) g_gameThread = GetCurrentThreadId();
    if (!g_grN) return;
    AcquireSRWLockExclusive(&g_grLock);
    GameReqDrainLocked();   // v41: applied under the lock (see GameReq)
    ReleaseSRWLockExclusive(&g_grLock);
}

static int SesReload(int slot);
static void GearSaveFor(int slot);
static void SesLateJoinFailed(const char *why);
// v42 late join, game thread. Over: the pause (if ours) lifted, new players refused again while a mission runs.
static void LateJoinEnd(unsigned char *net, const char *why)
{
    if (!g_lj) return;
    unsigned char *img = g_img;
    if (g_lj == 2 && !g_reload && !g_reloadNow) {
        int players = net ? *(volatile int *)(net + OFF_NET_PLAYERS) : 1;
        *(volatile int *)(img + RVA_REMOTE_INGAME) = players > 1 ? players - 1 : 0;
        ((void (*)(void))(img + RVA_FN_PAUSECHECK))();
    }
    if (net && g_nudged && !g_missionEnded) *(volatile int *)(net + OFF_NET_JOINSCLOSED) = 1;
    g_lj = 0;
    Log("latejoin: over (%s)", why);
}
static void LateJoinFail(unsigned char *net, const char *why) { LateJoinEnd(net, why); SesLateJoinFailed(why); }
// The netman's synch (DoSynch 0x4AE9B0 in 1.1.7314) sets net+0x1C8, and from then on its new-player handler
// (0x4AA1D0) refuses everyone ("Cannot join game", run rj1). Cleared here when the host lets a player in; the next
// mission's synch sets it again. A late join then waits for the player count to go up, puts the HUD line up (1.5 s:
// script timers stop in the pause), pauses this copy (remoteInGame 0), saves the mission to the relay slot and
// loads it for both players like a host's load during a co-op mission (SesReload, v37).
static void LateJoinTick(unsigned char *img, unsigned char *net)
{
    if (g_ljStop) { g_ljStop = 0; LateJoinEnd(net, "stopped"); }
    int req = g_ljReq;
    if (req) {
        g_ljReq = 0;
        if (net) {
            volatile int *closed = (volatile int *)(net + OFF_NET_JOINSCLOSED);
            if (*closed) { *closed = 0; Log("latejoin: new players are let in again (net+%X was set)", (unsigned)OFF_NET_JOINSCLOSED); }
            if (req == 2) {
                g_lj = 1; g_ljAt = GetTickCount64(); g_ljSeenAt = 0;
                g_ljBase = *(volatile int *)(net + OFF_NET_PLAYERS);
                Log("latejoin: waiting for their game to join ours (players now %d)", g_ljBase);
            }
        }
    }
    if (!g_lj || !net) return;
    ULONGLONG now = GetTickCount64();
    if (g_lj == 2) {   // the load for both didn't happen (refused, failed): we stay in our mission
        if (!g_reload && !g_reloadNow && !g_reloadGo) LateJoinFail(net, "the load for both players didn't happen");
        return;
    }
    if (!*(volatile int *)(img + RVA_PLAYER_OBJ) || g_missionEnded || !g_nudged) { LateJoinFail(net, "the mission ended meanwhile"); return; }
    int players = *(volatile int *)(net + OFF_NET_PLAYERS);
    if (players < g_ljBase && !g_ljSeenAt) g_ljBase = players;   // the old copy's entry timed out meanwhile
    if (players > g_ljBase) {
        if (!g_ljSeenAt) { g_ljSeenAt = now; Log("latejoin: their game joined ours (players %d -> %d)", g_ljBase, players); return; }
        if (now - g_ljSeenAt < 1500) return;
        *(volatile int *)(img + RVA_REMOTE_INGAME) = 0;   // paused until both are in the reloaded mission
        ((void (*)(void))(img + RVA_FN_PAUSECHECK))();
        g_lj = 2;
        if (!RelaySaveRaw("the running mission (late join)")) { LateJoinFail(net, "the mission couldn't be saved"); return; }
        GearSaveFor(TFC_RELAY_SLOT_N);   // a player coming back gets their own gear (kept under their name, v41)
        g_reloadMenu = 0;
        if (!SesReload(TFC_RELAY_SLOT_N)) { LateJoinFail(net, "the save couldn't be found"); return; }
        Log("latejoin: mission paused and saved - loading it for both players");
    } else if (now - g_ljAt > 20000) LateJoinFail(net, "their game couldn't connect to yours");
}

// Phase 2 (4 players): the netman's own player limit. Its constructor (0x4AC0A0 in 1.1.7314) writes 4 to net+0x250
// (`mov dword [rsi+0x250], 4`); the new-player handler refuses anyone while players >= it ("Cannot join game", 0xFC).
// Four players fit, but a player who crashed and joins again while the engine still lists their old self makes 5. The
// field's offset is read from those bytes (one match in the .text section) at start-up; the game thread raises it.
static int g_netLimitOff;
static void NetLimitFind(unsigned char *img)
{
    static const unsigned char pat[10] = { 0xC7, 0x86, 0x50, 0x02, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00 };
    unsigned va = 0, size = 0, n = 0, at = 0;
    if (!SigText(img, &va, &size)) { Log("netman limit: no .text section"); return; }
    for (unsigned i = 0; i + sizeof pat <= size; i++) if (img[va + i] == 0xC7 && memcmp(img + va + i, pat, sizeof pat) == 0) { n++; at = va + i; }
    if (n != 1) { Log("netman limit: %u matches of the constructor's bytes - left at 4 (a fourth player can't rejoin a full game)", n); return; }
    g_netLimitOff = *(int *)(img + at + 2);
    Log("netman limit: net+0x%X, constructor at RVA 0x%X - raised to %d once the netman exists", g_netLimitOff, at, MAX_PLAYERS);
}
static void NetLimitRaise(unsigned char *net)   // game thread
{
    if (!g_netLimitOff || !net) return;
    volatile int *lim = (volatile int *)(net + g_netLimitOff);
    if (*lim == 4) { *lim = MAX_PLAYERS; Log("netman limit: 4 -> %d", MAX_PLAYERS); }
}

static void AvStReset(void);   // review: the avatar motion and stand-in tables, at every mission end
void TfcHook(void *netFromRdi)
{
    unsigned char *img = g_img;
    g_hookCalls++;
    GameReqRun();   // v40
    int playerObj = *(volatile int *)(img + RVA_PLAYER_OBJ);
    void *net = *(void * volatile *)(img + RVA_NETMAN_PTR);
    NetLimitRaise((unsigned char *)net);   // phase 2
    int synching = *(volatile int *)(img + RVA_SYNCHING);
    int done = *(volatile int *)(img + RVA_SYNCH_DONE);
    if (g_hookCalls == 1) Log("hook: first call on the game thread (rdi %p, netman %p)", netFromRdi, net);
    LateJoinTick(img, (unsigned char *)net);   // v42
    if (g_rearm) {   // v9: EndMission went through; the player object id can stay set (End Game, run c20)
        g_rearm = 0;
        if (!g_armed) Log("hook: mission ended -> re-armed for the next mission (synchDone %d)", done);
        AvStReset();
        g_armed = 1; g_nudged = 0; g_playerSince = 0;
        if (g_kit == 5) { g_kit = 0; Log("kit: the failed shop run's mission ended"); }
        g_synchWithPeer = 0;   // v20
    }
    KitAbortCheck();
    if (g_kit == 5) return;   // v19: a shop run whose load failed: this copy isn't the host's mission - never synch it
    if (g_kit) {   // v11: the client's shop run and the load of the host's mission after it: no synch
        int gm = *(volatile int *)(img + RVA_LOCAL_INGAME);
        ULONGLONG now = GetTickCount64();
        if (g_kit == 1 && playerObj && gm) {
            if (!g_kitSince) {
                g_kitSince = now; Log("kit: shop run in game mode - waiting for the script's gear list");
                // not synched, so Dark holds this copy paused for the other player and script timers never run
                // (runs e2-e4): count the partner in, as after a synch
                int players = net ? *(volatile int *)((unsigned char *)net + OFF_NET_PLAYERS) : 0;
                if (players > 1) {
                    *(volatile int *)(img + RVA_REMOTE_INGAME) = players - 1;
                    ((void (*)(void))(img + RVA_FN_PAUSECHECK))();
                    Log("kit: pause lifted for the shop run (players %d)", players);
                }
                // v12: nobody should see this mission start: fully faded out from its first frame (the renderer
                // fades by (simTime - [pm+40h]) * [pm+44h]); the host's mission fades in after the load
                unsigned char *pm = *(unsigned char * volatile *)(img + RVA_PLAYER_MODE_PTR);
                if (pm) { *(volatile int *)(pm + OFF_PMODE_FADESTART) = *(volatile int *)(img + RVA_SIM_TIME_MS) - 1000; *(volatile float *)(pm + OFF_PMODE_FADERATE) = 0.01f; }
            }
            else if (now - g_kitSince > 4000) { Log("kit: no gear list from the script after 4 s - loading without it"); CmdKit(""); }
        } else if (g_kit == 1 && !g_kitSince && now - g_kitArmedAt > 60000) {
            Log("kit: the shop run never started - disarmed"); g_kit = 0;
        }
        if (g_kit == 1 || g_kit == 2) return;
        if (g_kit == 3) {
            // v37: in a reload the old mission is only left at the load's EndMission (the gate sets g_kitLeft): a
            // client in its own menu is out of game mode too, and its gear must not go back into the old mission
            if (!gm && !(g_reload && !g_missionEnded)) g_kitLeft = 1;
            else if (g_kitLeft && playerObj) { g_kit = 4; KitRestore(); }   // then the usual synch below
            if (g_kit == 3) return;
        }
    }
    if (!playerObj) {
        if (!g_armed) Log("hook: no player object -> re-armed for the next mission");
        g_armed = 1; g_nudged = 0; g_playerSince = 0;
    } else if (!g_playerSince) {
        // v7: give mission scripts 1.5 s (net marking) before the synch; v9: counted from game mode, so a
        // stale player id at the menu after End Game starts nothing
        if (*(volatile int *)(img + RVA_LOCAL_INGAME)) {
            g_playerSince = GetTickCount64();
            // v20: a fresh link state for this mission, before the script's first look: a "gone"/"out" the
            // script finds at that first look then belongs to this mission. A partner who backed out or was lost
            // while it loaded (the game still lists them) is reported right away.
            if (SesRole()) {
                int players = net ? *(volatile int *)((unsigned char *)net + OFF_NET_PLAYERS) : 0;
                LinkWrite("start");
                if (SesOutPreLink()) {}   // review 2: each player counted out ("out <num>"; "out" with one)
                else if (!SesPeer() && players >= 2) LinkWrite("gone");
            }
        }
    } else if (net && g_armed && !synching && !done && GetTickCount64() - g_playerSince >= 1500) {
        g_armed = 0;
        g_synchWithPeer = SesPeer(); g_preStuckSince = 0;   // v20
        if (SesRole() == 1 && SesPeer()) {
            if (!g_expectSaveLoad) RelaySave();   // a fresh mission: the client gets it as a save
            g_expectSaveLoad = 0;
        }
        if (g_noSynchTest < 0) { char e[4]; g_noSynchTest = GetEnvironmentVariableA("TFCOOP_NOSYNCH", e, sizeof e) ? 1 : 0; }
        if (g_noSynchTest) Log("hook: StartSynch NOT called (test: TFCOOP_NOSYNCH - a copy that never finishes loading)");
        else {
        Log("hook: calling StartSynch(netman %p)", net);
        ((void (*)(void *))(img + RVA_FN_STARTSYNCH))(net);
        Log("hook: StartSynch returned, synching=%d gameModeOk=%d", *(volatile int *)(img + RVA_SYNCHING),
            *(volatile int *)(img + RVA_GAMEMODE_OK));
        }
    }
    PreSynchWatch(img, net, playerObj);   // v20
    done = *(volatile int *)(img + RVA_SYNCH_DONE);
    if (done && !g_nudged && !g_armed && net && playerObj) {   // v9: only after our own StartSynch for this mission
        int players = *(volatile int *)((unsigned char *)net + OFF_NET_PLAYERS);
        int remote = *(volatile int *)(img + RVA_REMOTE_INGAME);
        g_nudged = 1; g_nudgedAt = GetTickCount64(); g_missionEnded = 0;
        g_hostEnd = 0;   // v11: the last mission's end no longer counts (was only reset at the handshake)
        if (g_reload) { Log("reload: both players are in the new mission"); g_reload = 0; }   // v37
        if (g_lj) { g_lj = 0; Log("latejoin: done - both players are in the mission"); }   // v42
        g_reloadNow = 0;
        if (g_kit == 4) g_kit = 0;   // the script reads tfcoop_kit.txt once the game runs (after this synch)
        if (players > 1 && remote < players - 1) {
            *(volatile int *)(img + RVA_REMOTE_INGAME) = players - 1;
            Log("hook: synch done; remoteInGame %d -> %d, re-running the pause check", remote, players - 1);
            ((void (*)(void))(img + RVA_FN_PAUSECHECK))();
        } else {
            Log("hook: synch done; players=%d remoteInGame=%d (no nudge)", players, remote);
        }
    }
    g_synch = *(volatile int *)(img + RVA_SYNCHING) != 0;
}

// --- conversation guard (v4) ---------------------------------------------------------------------
// Crash 2026-12-08 18:51 (RVA 0x3D4FE8): with Creature NetworkCategory = Hosted the client's guards are
// net proxies (cAINetProxyBehaviorSet), which have no conversation component. Mission scripts still
// start AI conversations on the client; cAIConversation stores a null component for each proxy actor
// (AddActor 0x3D4990) and the first call through it (end 0x3D4FC0, steps 0x3D5100/0x3D5190) reads null.
// In Dark multiplayer the host runs AI, so on a client cAIConversationManager::Start (vtable slot 3,
// RVA 0x3D3CB0, returns 0 on failure) now refuses to start conversations.
// RVA_NET_ACTIVE: checked by netman MyPlayerNum (vtable slot 6, 0x4AC720)
static const unsigned char CONV_BYTES[10] = { 0x48, 0x89, 0x5C, 0x24, 0x08, 0x48, 0x89, 0x6C, 0x24, 0x10 };
static volatile unsigned long g_convBlocked, g_convAllowed;

// --- loop message 0x400 (v6) -----------------------------------------------------------------------
// System Shock 2 Remastered's cLoopManager::cLoop::Go sends loop message 0x400 to every loop client
// between the 0x80 frame message and the 0x200 end message, at most every 32 ms, with data
// { first 8 bytes of the frame info, ms since the last 0x400, cLoop+0x24 }. Thief's build has that
// block removed, so nothing that listens for 0x400 ever runs (netman queue flush, ghost sends, maybe
// more). We detour Thief's Go at RVA 0x99B1EB (right after the 0x80 dispatch; rsi = cLoop,
// r12 = frame info) and send it the same way. Without it every message sent after the synch (ghost heartbeats,
// script broadcasts) would pile up in netman's queues for good.
static const unsigned char LOOP_BYTES[10] = { 0x48, 0x8B, 0x4E, 0x10, 0x48, 0x8B, 0x01, 0xFF, 0x50, 0x38 };
static volatile unsigned long g_loop400Sent;
static ULONGLONG g_loop400Last;

static void RegisterCommands(void);
static void SnapshotBody(void);
static int PlayerMode(void);
static volatile int g_cmdsRegistered;
// v9: Dark pauses every copy while any player is out of game mode: in the game's menu (Esc, objectives, map)
// or out of the mission (End Game, debrief). Run c7: the host froze for good once the client left. Once this
// mission's synch is done, every drop in remoteInGame is answered by counting the partner back in and
// re-running the pause check (unpauses, as the synch nudge does). Each player's own menu still pauses their
// own game only; the host's menu stops the guards for everyone (they run on the host).
static void LinkWrite(const char *state);   // tfc_session.c
static int SesRole(void);
static int SesPeer(void);
static int SesJoining(void);   // v42
static void SesRequestEnd(int how);
static volatile int g_hostEnd;
static int g_outDone;
static void PartnerOutCheck(void)
{
    unsigned char *img = g_img;
    int playerObj = *(volatile int *)(img + RVA_PLAYER_OBJ);
    if (!playerObj || g_missionEnded) { g_outDone = 0; return; }
    unsigned char *net = *(unsigned char * volatile *)(img + RVA_NETMAN_PTR);
    if (!net || !*(volatile int *)(img + RVA_NET_ACTIVE) || !*(volatile int *)(img + RVA_SYNCH_DONE)) return;
    // right after the synch remoteInGame is still 0 until TfcHook's nudge (run c8: a false "left" at start)
    if (!g_nudged || GetTickCount64() - g_nudgedAt < 2000) return;
    int players = *(volatile int *)(net + OFF_NET_PLAYERS);
    int remote = *(volatile int *)(img + RVA_REMOTE_INGAME);
    if (players < 2 || remote >= players - 1) return;
    if (g_lj) return;   // v42: a late join: paused on purpose (or the new player isn't in a mission yet)
    *(volatile int *)(img + RVA_REMOTE_INGAME) = players - 1;
    ((void (*)(void))(img + RVA_FN_PAUSECHECK))();
    if (++g_outDone <= 10 || g_outDone % 50 == 0)
        Log("partner out of game mode (menu, or left the mission; remoteInGame %d of %d) - pause lifted (#%d)", remote, players, g_outDone);
    // whether they left the mission or only opened the menu comes over the control channel (M_STATE)
}

// v20 (game thread, every frame): our StartSynch is out and the synch hasn't finished. If the partner is gone
// (connection lost, or they backed out to the menus), nothing would ever lift the network pause: count them in
// as after a synch, so this copy plays on (the script then says they left; a client's mission ends there). If
// they sit in a mission or a load of one for 45 s while ours waits, their game is stuck: drop them.
static void PreSynchWatch(unsigned char *img, void *net, int playerObj)
{
    // from the moment this mission is playable here until its synch finishes, in a co-op session
    if (g_nudged || !net || !playerObj || !g_playerSince || !SesRole()) { g_preStuckSince = 0; g_preAloneLog = 0; return; }
    ULONGLONG now = GetTickCount64();
    int players = *(volatile int *)((unsigned char *)net + OFF_NET_PLAYERS);
    // review 2: per player - one in the menus for 10 s is out; the wait ends once the rest are in the mission
    if (SesOutPre(now) && !g_partnerOutPre) g_partnerOutPre = 1;
    if (g_partnerOutPre || (!SesPeer() && (players >= 2 || g_synchWithPeer))) {
        static ULONGLONG last;
        if (now - last < 1000) return;
        last = now;
        int want = players > 1 ? players - 1 : 0;
        if (*(volatile int *)(img + RVA_REMOTE_INGAME) < want) *(volatile int *)(img + RVA_REMOTE_INGAME) = want;
        ((void (*)(void))(img + RVA_FN_PAUSECHECK))();
        if (!g_preAloneLog++) Log("synch: the partner %s before the synch finished - pause lifted, this copy plays on (players %d)",
                                  g_partnerOutPre ? "went to the menus" : "is gone", players);
        return;
    }
    if (g_armed || !g_synchWithPeer) { g_preStuckSince = 0; return; }   // the stuck check starts with our StartSynch
    int ps = SesPartnerState();
    if (ps == 1 || ps == 2 || ps == 4) {
        if (!g_preStuckSince) g_preStuckSince = now;
        else if (now - g_preStuckSince > (SesRole() == 1 ? 45000u : 90000u)) {   // the host decides; the client only as a fallback
            Log("synch: the partner has been in the mission %llu s and the synch hasn't finished - dropping them", (now - g_preStuckSince) / 1000);
            g_preStuckSince = 0;
            SesRequestDrop();
        }
    } else g_preStuckSince = 0;
}

static void CombatTick(void);   // v16
static void VoTick(void);       // v45
static void ResendTune(void);   // v22
static void QuestSendHookInstall(void);   // v40
static int EarlyPatch(unsigned char *at, const unsigned char *expect, const unsigned char *repl, size_t n, const char *what);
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
static void __cdecl LoopExtra(unsigned char *loop, unsigned char *frameInfo)
{
    GameReqRun();   // v40: what the session thread asked for
    if (!g_cmdsRegistered) RegisterCommands();   // game thread, after start-up registration
    QuestSendHookInstall();   // v40: once the quest service is up
    KitAbortCheck();
    PartnerOutCheck();
    SnapshotBody();
    if (g_kit == 2) {   // v11: the shop run's gear is taken: load the host's mission (hidden slot 20)
        g_kit = 3; g_kitLeft = 0;
        if (LoadSlot(20) < 0) {
            // v19: was a silent black screen, and then a synch of this copy (not the host's mission: crash risk).
            // Lift the fade, never synch this copy (state 5 until it ends), tell both players.
            KitLoadFailed();
        }
    }
    if (g_staleAvPending && *(volatile int *)(g_img + RVA_PLAYER_OBJ) && *(volatile int *)(g_img + RVA_LOCAL_INGAME))
        StaleAvatarsRemove();   // v37: the loaded mission runs; the synch starts 1.5 s later
    if (g_clientRestart) {
        g_clientRestart = 0;
        if (g_reload == 2 && *(volatile int *)(g_img + RVA_PLAYER_OBJ) && !g_missionEnded) {
            // thief.restart is just these two calls (0x2ADA30 in 1.1.7314): end action 2 = restart, then EndMission
            // (our gate lets it through untold while g_reloadNow is set)
            Log("restart: the host restarts the mission - ours restarts too (own briefing and shop)");
            g_reloadNow = 1;
            __try { ((void (*)(int))(g_img + RVA_FN_ENDACTION))(2); ((void (*)(void))(g_img + RVA_END_MISSION))(); }
            __except (EXCEPTION_EXECUTE_HANDLER) { Log("restart: our restart faulted"); }
            g_reload = 0; g_reloadNow = 0;   // from here on it is the new-mission path (own shop, then the relay)
            SesWhere(3);
        }
    }
    if (g_reloadGoAt && GetTickCount64() >= g_reloadGoAt) {   // v37: the menu's wait dialog didn't load it
        g_reloadGoAt = 0;
        // not tied to g_reload: the partner may have gone meanwhile (the host then loads alone)
        if (g_nudged && !g_reloadNow) { Log("reload: the menu didn't start the load - loading here"); g_reloadGo = 1; }
    }
    // review: a load that started but never replaced the old mission (the loader failed later): the partner's game is
    // in the new one or on its way, so the two can't go on together - the session is dropped, this copy plays on
    if (g_reloadNow && g_nudged && GetTickCount64() - g_reloadNowAt > 15000) {
        Log("reload: still in the old mission 15 s after the load started - dropping the partner");
        g_reload = 0; g_reloadNow = 0;
        LinkWrite("loadfailhere");
        SesRequestDrop();
    }
    if (g_reloadGo) {   // v37: a co-op reload: load now (host: the save it chose; client: the host's, in slot 20)
        g_reloadGo = 0;
        int host = SesRole() == 1, slot = host ? g_reloadSlot : 20;
        Log("reload: loading %s slot %d", host ? "our" : "the host's save from", slot);
        g_reloadNow = 1; g_reloadNowAt = GetTickCount64();
        int hr = LoadSlotAny(slot);
        if (hr < 0) {
            // review: the partner already has the save and is loading it (READY came first): the two copies can't
            // follow each other now, so the session is dropped (host: plays on alone; client: its mission ends)
            g_reload = 0; g_reloadNow = 0;
            if (g_kit == 3) g_kit = 0;
            LinkWrite("loadfailhere");
            SesRequestDrop();
        }
    }
    EconSync();
    CombatTick();
    VoTick();   // v45
    if (!*(volatile int *)(g_img + RVA_NET_ACTIVE)) return;   // only in a network session
    // v22 (network audit): was "more than 32 ms" on GetTickCount64, which moves in 15.6 ms steps: the pass came every
    // 46.9 ms (about 20 Hz, every third frame at 60 fps). Now a precise clock and a pass every frame, at most every
    // 15 ms (frame rates above ~66 fps skip some frames: an object over its send threshold repeats its update every
    // pass, analysis/net-timing.md section 1).
    ULONGLONG nowUs = NowUs();
    unsigned elapsed = g_loop400Last ? (unsigned)((nowUs - g_loop400Last) / 1000) : 15;
    if (g_loop400Last && nowUs - g_loop400Last < 15000) return;
    g_loop400Last = nowUs;
    ResendTune();
    struct { unsigned long long head; unsigned elapsed; int modeTime; } d;
    d.head = *(unsigned long long *)frameInfo;
    d.elapsed = elapsed;
    d.modeTime = *(int *)(loop + 0x24);
    void *disp = *(void **)(loop + 0x10);
    typedef int (*SendFn)(void *self, int msg, void *data, int flags);
    // v22: the ghost sender advances its copy of the receiver's prediction by the last frame's ms ([0x19DAF54]); with
    // frames skipped that copy fell behind and sent extra heartbeats. During this pass it is the time since the last.
    volatile int *ghostFrame = (volatile int *)(g_img + RVA_GHOST_FRAME_MS);
    int frameMs = *ghostFrame, passMs = elapsed > 100 ? 100 : (int)elapsed;
    if (passMs > frameMs) *ghostFrame = passMs;
    // v37: a reload under way and this copy still in the mission it replaces: no ghost updates (the partner's copy may
    // already be in the new mission, and a heartbeat for an unknown object makes a remote ghost there). The netman
    // queues are still flushed below, so the old mission's own messages go out before it ends.
    if (!(g_reload && g_nudged) && g_lj != 2) (*(SendFn **)disp)[0x18 / 8](disp, 0x400, &d, 1);   // v42: not while paused for a late join
    *ghostFrame = frameMs;
    // v22: the ghost and netman loop clients get 0x400 in no fixed order; if netman flushed first, this pass's ghost
    // updates would wait for the next pass. Flush what is queued now (the same flush TfcHook did before v6).
    unsigned char *net = *(unsigned char * volatile *)(g_img + RVA_NETMAN_PTR);
    if (net && !*(volatile int *)(g_img + RVA_SYNCHING) && *(volatile int *)(g_img + RVA_SYNCH_DONE)) {
        typedef void (*FlushFn)(void *net, void *node, int guaranteed);
        FlushFn flush = (FlushFn)(g_img + RVA_FN_FLUSHPLAYER);
        // v41: +0x2E0 is a fixed byte of RVA_HOOK's pattern (the same branch's first queue); the rest is read from that code
        for (void **node = *(void ***)(net + 0x2E0); node; node = (void **)*node) flush(net, node, 1);
        for (void **node = *(void ***)(net + OFF_NET_QUEUE2); node; node = (void **)*node) flush(net, node, 0);
        void (**vt)(void *) = *(void (***)(void *))net;
        vt[OFF_NET_VT_SEND / 8](net);
    }
    if (++g_loop400Sent == 1) Log("loop: first loop message 0x400 sent to all loop clients");
}

// --- player death in co-op (v8) ------------------------------------------------------------------------
// Thief ends the mission a few seconds after the player dies (and on "use weapon" while dead) through
// EndMission (RVA 0x438550 -> game shell; the metagame then picks the "death" debrief because
// MISSION_COMPLETE is unset). The co-op script decides what death does (zz_coop_net.nut: end the mission
// for both / watch the other player / respawn) and talks to us through two console commands we register
// (scripts run them with Debug.Command):
//   tfcoop_hold_death 1|0|-1  (-1 = 0 and no revive grace: the script ends the mission on purpose) while 1, EndMission is refused while the local player is dead (mode 7) or was
//                          ...; and for 10 s after tfcoop_revive (the death script's timer) even with hold 0.
//                          MISSION_COMPLETE set always lets EndMission through.
//   tfcoop_revive          player mode back to 0 (standing) through the game's own SetPlayerMode, body
//                          rebuilt, death fade lifted
//   tfcoop_unfade          lift the death fade only (the dead player watches the other one)
static unsigned char *CaveOpen(unsigned char *at, size_t max);   // v40 (code patches section)
static void CaveClose(unsigned char *t, unsigned char *end);
static int WriteJump(unsigned char *at, unsigned char *t, size_t n, const char *what);
static int WriteCode(unsigned char *at, const void *bytes, size_t n, const char *what);
static int EntryDetourLen(unsigned char *at, const unsigned char *orig, int len, void *fn, int argReg, int useResult, const char *what);   // v30: used by the climbing hook
static const unsigned char ENDM_BYTES[6] = { 0x40, 0x53, 0x48, 0x83, 0xEC, 0x20 };   // push rbx / sub rsp,20h
// RVA_FN_SETPLAYERMODE: void SetPlayerMode(int mode): 0 stand ... 7 dead
// RVA_PLAYER_MODE_PTR: player mode struct*, +0x24 = mode, +0x40 fade start, +0x44 fade rate
// RVA_SIM_TIME_MS: sim time in ms (the fade code reads it)
// RVA_CMD_SETS: int: number of registered command arrays (max 0x100)
// RVA_CMD_TABLE: command array pointers
// RVA_CMD_COUNTS: int per array: number of commands in it
// RVA_SERVICE_MGR: service manager*: vtable[0] = QueryInterface(iid, &out), 0 = ok
// RVA_IID_QUESTDATA: the quest-data interface the metagame asks for MISSION_COMPLETE
static volatile int g_holdDeath = 0, g_cmdsRegistered = 0;
static volatile unsigned long g_endBlocked;
static ULONGLONG g_revivedAt;   // the script's death timer can still call EndMission just after a revive

// The death routine (0x1A2DF0) collapses the player's physics model: every sub-model offset (array at
// model+0x124, 12 bytes each, count at +0x1C) is zeroed, every sub-model position (array at +0x11C,
// 0x50 bytes each: three copies at +0, +0x18, +0x30) set to the centre, and a random spin is added
// (rotational velocity at +0x48 of model+0x154 when [[model+0xE8]] == 3, else of [model+0x21C]).
// We keep a copy of the offsets while the player is alive and put the body back together on revive.
// RVA_PHYS_MODELS: hash set obj -> physics model
// RVA_FN_HASHLOOKUP: HashSet_Lookup(set, out {?, node**}, key)
#define MAX_SUBMODELS 8
static float g_subOff[MAX_SUBMODELS][3];
static int g_subCount;

static unsigned char *PlayerModel(void)
{
    int plr = *(volatile int *)(g_img + RVA_PLAYER_OBJ);
    if (!plr) return NULL;
    struct { void *a; unsigned char **node; } r = { 0, 0 };
    typedef void (*LookupFn)(void *, void *, long long);
    ((LookupFn)(g_img + RVA_FN_HASHLOOKUP))(g_img + RVA_PHYS_MODELS, &r, (long long)plr);
    return (r.node && *r.node) ? *r.node : NULL;
}

static void SnapshotBody(void)   // game thread, every frame while alive
{
    if (PlayerMode() == 7) return;
    __try {   // v40: a fault leaves the last good copy (v41: the model's offsets come from the death routine's code)
        unsigned char *m = PlayerModel();
        if (!m) return;
        int n = *(int *)(m + OFF_PHYS_SUBCOUNT);
        float *off = *(float **)(m + OFF_PHYS_SUBOFF);
        if (n <= 0 || n > MAX_SUBMODELS || !off) return;
        float zero = 1;
        for (int i = 0; i < n * 3; i++) if (off[i] != 0.0f) zero = 0;
        if (zero) return;                       // already collapsed: keep the last good copy
        memcpy(g_subOff, off, (size_t)n * 12);
        g_subCount = n;
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        static int once;
        if (!once++) Log("ERROR death: reading the player's body faulted - a revive won't rebuild it");
    }
}

static void RestoreBodyIn(void);
static void RestoreBody(void)
{
    __try { RestoreBodyIn(); } __except (EXCEPTION_EXECUTE_HANDLER) { Log("ERROR death: rebuilding the body faulted"); }   // v40
}
static void RestoreBodyIn(void)
{
    unsigned char *m = PlayerModel();
    if (!m || g_subCount <= 0 || *(int *)(m + OFF_PHYS_SUBCOUNT) != g_subCount) { Log("death: body not restored (model %p, saved %d)", m, g_subCount); return; }
    float *off = *(float **)(m + OFF_PHYS_SUBOFF), *ctr = (float *)(m + OFF_PHYS_POS);
    unsigned char *pos = *(unsigned char **)(m + OFF_PHYS_SUBPOS);
    if (!off) { Log("ERROR death: body not restored (no sub-model offsets)"); return; }
    memcpy(off, g_subOff, (size_t)g_subCount * 12);
    // sPosition = { vector pos; short cell, hint; angvec { bank, pitch, heading } }: the body upright, keep heading
    short *ang = (short *)(m + OFF_PHYS_ANG);
    ang[0] = 0; ang[1] = 0;
    for (int i = 0; i < g_subCount && pos; i++)
        for (int c = 0; c < 3; c++) {
            unsigned char *b = pos + i * 0x50 + c * 0x18;
            float v[3] = { ctr[0] + g_subOff[i][0], ctr[1] + g_subOff[i][1], ctr[2] + g_subOff[i][2] };
            memcpy(b, v, 12);
            short *sa = (short *)(b + 0x10);
            sa[0] = 0; sa[1] = 0; sa[2] = ang[2];
        }
    int *kind = *(int **)(m + OFF_PHYS_KIND);
    unsigned char *dyn = (kind && *kind == 3) ? m + OFF_PHYS_DYN : *(unsigned char **)(m + OFF_PHYS_DYNPTR);
    if (dyn) { float z[3] = { 0, 0, 0 }; memcpy(dyn + OFF_PDYN_ROTVEL, z, 12); }
    Log("death: body restored (%d sub-models, head offset %.2f %.2f %.2f)", g_subCount, g_subOff[0][0], g_subOff[0][1], g_subOff[0][2]);
}

static int MissionComplete(void)   // the quest var the metagame reads to choose success or death
{
    void **mgr = *(void ** volatile *)(g_img + RVA_SERVICE_MGR), **q = NULL;
    if (!mgr) return 0;
    typedef int (*QIFn)(void *, const void *, void ***);
    if ((*(QIFn **)mgr)[0](mgr, g_img + RVA_IID_QUESTDATA, &q) != 0 || !q) return 0;
    typedef int (*GetFn)(void *, const char *);
    typedef unsigned long (*RelFn)(void *);
    int v = (*(GetFn **)q)[0x28 / 8](q, "MISSION_COMPLETE");
    (*(RelFn **)q)[0x10 / 8](q);
    return v;
}

// --- quest data from the proxy (v11) ---------------------------------------------------------------------
// IQuestData (service manager QueryInterface): +0x10 Release, +0x18 Create(name, value, type 0 mission /
// 1 campaign), +0x20 Set(name, value), +0x28 Get(name), +0x30 Exists(name), +0x40 Iter(type) -> iterator with
// +0x18 Done() (0 = more), +0x20 Next(), +0x28 Name(), +0x30 Value() (quest_data_list 0x46C2E0, shop setup 0x2B0070).
static void **QuestIface(void)
{
    void **mgr = *(void ** volatile *)(g_img + RVA_SERVICE_MGR), **q = NULL;
    if (!mgr) return NULL;
    typedef int (*QIFn)(void *, const void *, void ***);
    if ((*(QIFn **)mgr)[0](mgr, g_img + RVA_IID_QUESTDATA, &q) != 0) return NULL;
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

// --- per-player quest data stays on each machine (v11) -------------------------------------------------
// Dark sends every quest variable change to the other machine ("Set Quest Data" / "Create Quest Data" net
// messages; run e1: campaign and mission values both ways). That makes the money and the mods' own state a
// tug of war: each copy adds its own Garrett's loot to TOTAL_LOOT at mission end (0x436700) and the later
// write wins; Persistent Purse/Equipment record on both copies. So incoming changes to per-player names are
// dropped: tp_* (the mods' state), TOTAL_LOOT (next shop's money), DrS* (money spent, mission stats).
// Objectives and plot values still sync. The handlers sit in the message descriptors (data section, +0x10);
// they only forward to the local quest data: QuesSet(name, value, qd) -> qd vt+0xA8, QuesCreate(name, value,
// type, qd) -> qd vt+0xA0. We swap the two pointers in DllMain, before the game registers its messages.
static void *g_origQuesSet, *g_origQuesCreate;
static volatile long g_questKept, g_questPassed;
// v40 (audit 1.3): the one rule for per-player quest values. scope QP_NET: a change that stays on its own machine
// (the net filters, sending and receiving). DrAch*: the achievement flags and counters are each player's own (run
// achB2: the client's DrAchDetected credit came back to the host and cost the host Ghost; the host's own detection
// script doesn't count the partner's avatar). scope 1 / 0 (campaign / mission type): what goes with the client's own
// gear (shop run, the host's saves): the proxy's own tp_coop_* aside (each copy sets them fresh), and of the mission
// values only the shop's.
#define QP_NET (-1)
#define QP_NAME_MAX 48   // KitQ.name
static int PerPlayerQuest(const char *n, int scope)
{
    __try {
        if (!n) return 0;
        int own = strncmp(n, "tp_", 3) == 0 || strncmp(n, "DrS", 3) == 0 || strncmp(n, "DrAch", 5) == 0;
        if (scope == QP_NET) return own || strcmp(n, "TOTAL_LOOT") == 0;
        if (strncmp(n, "tp_coop_", 8) == 0 || strnlen(n, QP_NAME_MAX) >= QP_NAME_MAX) return 0;
        if (scope == 1) return own;
        if (scope == 0) return strcmp(n, "DrSMoneyStart") == 0 || strcmp(n, "DrSMoneySpent") == 0 || strcmp(n, "DrSShopItems") == 0;
        return 0;
    } __except (EXCEPTION_EXECUTE_HANDLER) { return 0; }
}
static void QuestNetLog(const char *what, const char *n, int v, int kept)
{
    long c = kept ? InterlockedIncrement(&g_questKept) : InterlockedIncrement(&g_questPassed);
    if (c > 12 && c % 200) return;
    char name[48] = "?";
    __try { strncpy_s(name, sizeof name, n, _TRUNCATE); } __except (EXCEPTION_EXECUTE_HANDLER) { strcpy_s(name, sizeof name, "(unreadable)"); }
    Log("quest net: %s %s = %d from the other player: %s (#%ld)", what, name, v, kept ? "kept local, ignored" : "applied", c);
}
static void __cdecl QuesSetFilter(const char *name, int value, void *qd)
{
    if (PerPlayerQuest(name, QP_NET)) { QuestNetLog("set", name, value, 1); return; }
    QuestNetLog("set", name, value, 0);
    ((void (*)(const char *, int, void *))g_origQuesSet)(name, value, qd);
}
static void __cdecl QuesCreateFilter(const char *name, int value, int type, void *qd)
{
    if (PerPlayerQuest(name, QP_NET)) { QuestNetLog("create", name, value, 1); return; }
    QuestNetLog("create", name, value, 0);
    ((void (*)(const char *, int, int, void *))g_origQuesCreate)(name, value, type, qd);
}
static int SwapHandler(unsigned char *img, unsigned rvaDesc, unsigned rvaFn, void *mine, void **orig, const char *what)
{
    void **slot = (void **)(img + rvaDesc + 0x10);
    if (*slot != (void *)(img + rvaFn)) { Log("ERROR start-up: %s handler not where expected - quest values sync as before", what); return 0; }
    void *was = *slot;
    *orig = was;   // set before the swap: a message may arrive at once
    if (!WriteCode((unsigned char *)slot, &mine, sizeof mine, what)) return 0;
    Log("start-up: %s handler swapped (per-player values stay local)", what);
    return 1;
}

// v40 (audit 4.8): per-player values aren't sent at all. IQuestData Set (+0x20) and Create (+0x18) send the "Set /
// Create Quest Data" net message and then jump to the local-only versions (+0xA8 / +0xA0, which the net handlers above
// call too). For a per-player name ours calls the local version alone: the partner dropped those values anyway, and
// the proxy's own tp_coop_* values went out up to 4x a second while picking a lock. The two vtable slots are swapped
// once the quest service is up (game thread), after checking that each original ends in that jump.
typedef int (*QSetFn)(void *, const char *, int);
typedef int (*QCreateFn)(void *, const char *, int, int);
static QSetFn g_qSetOrig;
static QCreateFn g_qCreateOrig;
static int g_qSendHook;   // 0 not yet, 1 in, -1 not possible (logged once)
static int __cdecl QuestSetSend(void *q, const char *n, int v)
{
    if (PerPlayerQuest(n, QP_NET)) return ((QSetFn)(*(void ***)q)[0xA8 / 8])(q, n, v);
    return g_qSetOrig(q, n, v);
}
static int __cdecl QuestCreateSend(void *q, const char *n, int v, int type)
{
    if (PerPlayerQuest(n, QP_NET)) return ((QCreateFn)(*(void ***)q)[0xA0 / 8])(q, n, v, type);
    return g_qCreateOrig(q, n, v, type);
}
static int CodeHas(const unsigned char *f, size_t within, const char *bytes, size_t n)
{
    for (size_t i = 0; i + n <= within; i++) if (memcmp(f + i, bytes, n) == 0) return 1;
    return 0;
}
static int WriteCode(unsigned char *at, const void *bytes, size_t n, const char *what);
static void **QuestIface(void);
static void QuestRelease(void **q);
static void QuestSendHookInstall(void)   // game thread, each frame until the quest service answers
{
    if (g_qSendHook) return;
    void **q = NULL;
    __try { q = QuestIface(); } __except (EXCEPTION_EXECUTE_HANDLER) { q = NULL; }
    if (!q) return;
    void **vt = *(void ***)q;
    unsigned char *fc = (unsigned char *)vt[0x18 / 8], *fs = (unsigned char *)vt[0x20 / 8];
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(g_img + ((IMAGE_DOS_HEADER *)g_img)->e_lfanew);
    unsigned char *end = g_img + nt->OptionalHeader.SizeOfImage;
    int ok = 0;
    __try {
        ok = fc > g_img && fc < end && fs > g_img && fs < end && (void *)fc != (void *)QuestCreateSend
             && CodeHas(fc, 0x80, "\xFF\xA0\xA0\x00\x00\x00", 6) && CodeHas(fs, 0x80, "\xFF\xA0\xA8\x00\x00\x00", 6);
    } __except (EXCEPTION_EXECUTE_HANDLER) { ok = 0; }
    if (!ok) { g_qSendHook = -1; QuestRelease(q); Log("ERROR quest net: Set / Create aren't the expected code - per-player values still go to the partner (who drops them)"); return; }
    g_qCreateOrig = (QCreateFn)fc; g_qSetOrig = (QSetFn)fs;
    void *mine[2] = { (void *)QuestCreateSend, (void *)QuestSetSend };   // slots +0x18, +0x20
    g_qSendHook = WriteCode((unsigned char *)&vt[0x18 / 8], mine, sizeof mine, "quest net (send filter)") ? 1 : -1;
    QuestRelease(q);
    if (g_qSendHook == 1) Log("quest net: per-player values are no longer sent to the partner");
}

// --- each player's own shop (v11) ------------------------------------------------------------------------
// Between missions the client goes to its own briefing and shop. Its Play starts that mission for a moment
// (the "shop run"): the mission script lists Garrett's inventory (tfcoop_kit), we keep it plus the client's
// own per-player quest values, and load the host's relayed mission (slot 20). After that load the values go
// back in and the script swaps the copied host gear for the client's own (Saved Games\tfcoop_kit.txt).
// Quest values the script reads (campaign, never synced: tp_ prefix): tp_coop_kit 1 = this is a shop run,
// 2 = put the kit back; tp_coop_gold 0 own / 1 shared / 2 split; tp_coop_ploot = the partner's loot from the
// last mission (tfcoop_loot from their script, sent at mission end).
static volatile int g_kit;   // 0 none, 1 shop run armed, 2 kit taken - load pending, 3 loading, 4 restored
static ULONGLONG g_kitSince;
static int g_kitLeft;        // 3: the shop run's game mode ended (the load is under way)
#define KIT_MAXQ 300
typedef struct { char name[48]; int value, type; } KitQ;
// v21: g_kitQ is written on the session thread (KitFromText, the host's gear for its save) and read on the game
// thread (KitRestore); g_kitLock covers both. Nothing that can fault runs while it is held.
static KitQ g_kitQ[KIT_MAXQ];
static int g_kitQn;
static SRWLOCK g_kitLock = SRWLOCK_INIT;
static void KitQSet(const KitQ *src, int n)
{
    AcquireSRWLockExclusive(&g_kitLock);
    if (n > 0) memcpy(g_kitQ, src, (size_t)n * sizeof *src);
    g_kitQn = n > 0 ? n : 0;
    ReleaseSRWLockExclusive(&g_kitLock);
}
static int KitQGet(KitQ *dst)
{
    AcquireSRWLockShared(&g_kitLock);
    int n = g_kitQn;
    if (n) memcpy(dst, g_kitQ, (size_t)n * sizeof *dst);
    ReleaseSRWLockShared(&g_kitLock);
    return n;
}
static volatile int g_myLoot;   // our Garrett's loot this mission (the script reports it)
static void SesKitArmed(void);
static void SesLootFinal(int loot);
static int SesGoldMode(void);
static int SesPartnerLoot(void);
static int SesLootCount(void);   // phase 2
static int SesSeat(void);        // phase 2
static void KitFilePath(char *out, size_t n);

static int QuestSnapshot(void **q, KitQ *out, int max);
static KitQ g_kitUse[KIT_MAXQ];   // game thread's copy
static void KitSnapshot(void **q)   // the client's own per-player values, before the host's mission loads
{
    KitQSet(g_kitUse, QuestSnapshot(q, g_kitUse, KIT_MAXQ));
}
static int QuestSnapshot(void **q, KitQ *out, int max)
{
    int count = 0;
    typedef void **(*IterFn)(void *, int);
    for (int type = 1; type >= 0; type--) {
        void **it = (*(IterFn **)q)[0x40 / 8](q, type);
        if (!it) continue;
        while ((*(int (***)(void *))it)[0x18 / 8](it) == 0 && count < max) {
            const char *n = (*(const char *(***)(void *))it)[0x28 / 8](it);
            int v = (*(int (***)(void *))it)[0x30 / 8](it);
            if (PerPlayerQuest(n, type)) {   // v40: the shared rule
                strncpy_s(out[count].name, sizeof out[0].name, n, _TRUNCATE);
                out[count].value = v; out[count].type = type; count++;
            }
            (*(void (***)(void *))it)[0x20 / 8](it);
        }
        (*(unsigned long (***)(void *))it)[0x10 / 8](it);   // v21: IQuestDataIter is an IUnknown: Release (was leaked)
    }
    return count;
}

// tfcoop_kit <archetype:count,...> (mission script, shop run): the client's own gear
static int WriteWholeFile(const char *path, const char *data, DWORD size);   // tfc_session.c
static void __cdecl CmdKit(const char *arg)
{
    if (g_kit != 1) { Log("kit: inventory arrived outside a shop run - ignored"); return; }
    char path[MAX_PATH]; KitFilePath(path, sizeof path);
    const char *inv = arg ? arg : "";
    {   // v40: temp file + replace, as the session thread writes it (the script never reads half a file)
        size_t bn = strlen(inv) + 8;
        char *body = (char *)malloc(bn);
        if (!body || !WriteWholeFile(path, body, (DWORD)_snprintf_s(body, bn, _TRUNCATE, "gear=%s\n", inv)))
            Log("ERROR kit: couldn't write %s (%lu)", path, GetLastError());
        free(body);
    }
    void **q = NULL;
    __try { q = QuestIface(); if (q) KitSnapshot(q); } __except (EXCEPTION_EXECUTE_HANDLER) { Log("kit: reading quest values faulted"); }
    QuestRelease(q);
    int money = 0, spent = 0, nk = KitQGet(g_kitUse);
    for (int i = 0; i < nk; i++) {
        if (!strcmp(g_kitUse[i].name, "DrSMoneyStart")) money = g_kitUse[i].value;
        if (!strcmp(g_kitUse[i].name, "DrSMoneySpent")) spent = g_kitUse[i].value;
    }
    Log("kit: own gear %s; %d own values (shop money %d, spent %d) - loading the host's mission", inv[0] ? inv : "(none)", nk, money, spent);
    g_kit = 2;
}

static void KitRestore(void)   // game thread: the host's mission has loaded on the client
{
    void **q = NULL;
    int nk = KitQGet(g_kitUse), put = 0, refused = 0;
    __try {
        q = QuestIface();
        if (q) {
            for (int i = 0; i < nk; i++) {
                // v40 (audit 1.3): the values may come from the host (M_GEARLOAD): per-player names only, type 0 or 1
                g_kitUse[i].name[QP_NAME_MAX - 1] = 0;
                // v41 (review): the type first - QP_NET (-1) would take PerPlayerQuest's network rule and skip its checks
                if (g_kitUse[i].type != 0 && g_kitUse[i].type != 1) { refused++; continue; }
                if (!PerPlayerQuest(g_kitUse[i].name, g_kitUse[i].type)) { refused++; continue; }
                QuestPut(q, g_kitUse[i].name, g_kitUse[i].value, g_kitUse[i].type); put++;
            }
            QuestPut(q, "tp_coop_kit", 2, 1);
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("ERROR kit: restoring quest values faulted"); }
    QuestRelease(q);
    __try { FadeIn(); } __except (EXCEPTION_EXECUTE_HANDLER) { Log("ERROR kit: lifting the fade faulted"); }   // v12: after the black shop run
    if (refused) Log("ERROR kit: %d value(s) refused (not a per-player name, or a wrong type)", refused);
    Log("kit: %d own values restored; the script puts the own gear back", put);
}

// v19 (game thread, every frame): the session ended while a shop run or the load of the host's save was
// pending. Before, g_kit stayed set and the next mission that loaded - even a solo save - got the old co-op
// money and gear written over it, or a stuck shop run loaded slot 20 later.
static void KitAbortCheck(void)
{
    if (!g_kitAbort) return;
    g_kitAbort = 0;
    if (!g_kit || g_kit == 5) return;
    int was = g_kit;
    g_kit = 0; KitQSet(NULL, 0); g_kitSince = 0;
    void **q = NULL;
    __try { q = QuestIface(); if (q) QuestPut(q, "tp_coop_kit", 0, 1); } __except (EXCEPTION_EXECUTE_HANDLER) { }
    QuestRelease(q);
    if (was == 1 || was == 2) { __try { FadeIn(); } __except (EXCEPTION_EXECUTE_HANDLER) { } }   // the black shop run becomes visible
    Log("kit: the session ended during the shop run / load (state %d) - dropped", was);
}

// v19 (game thread): slot 20 didn't load after the shop run. Was a silent black screen, then a synch of this
// copy, which isn't the host's mission (different object ids: crash risk). Now: lift the fade, never synch
// this copy (state 5 until its mission ends), tell both players.
static void KitLoadFailed(void)
{
    Log("kit: the host's mission didn't load - the shop run stays unsynched until it ends");
    g_kit = 5;
    void **q = NULL;
    __try { q = QuestIface(); if (q) QuestPut(q, "tp_coop_kit", 0, 1); } __except (EXCEPTION_EXECUTE_HANDLER) { }
    QuestRelease(q);
    __try { FadeIn(); } __except (EXCEPTION_EXECUTE_HANDLER) { }
    SesLock(); SesSet("ready", "The host's mission didn't load. Press Esc, choose End Game, then ask the host to start it again."); SesUnlock();
    SesLoadFail();
}

static volatile int g_knobObj, g_knobPermille;   // v35: our own lock knob angle while we pick (LockKnobEnter)
static volatile ULONGLONG g_knobAt;
// game thread, a few times a second: keep the values the mission script reads up to date
static ULONGLONG g_econLast;
static void SesPartnerLive(int *v3);
static int HudScale1000(void);
static void EconSync(void)
{
    ULONGLONG now = GetTickCount64();
    if (now - g_econLast < 250) return;
    g_econLast = now;
    int inSession = SesPeer() && SesRole() != 0;
    int gold = inSession ? SesGoldMode() : 0, ploot = inSession ? SesPartnerLoot() : 0;
    void **q = NULL;
    __try {
        q = QuestIface();
        if (q) {
            if (inSession || QuestExists(q, "tp_coop_gold")) {
                if (!QuestExists(q, "tp_coop_gold") || QuestGet(q, "tp_coop_gold") != gold) QuestPut(q, "tp_coop_gold", gold, 1);
                if (!QuestExists(q, "tp_coop_ploot") || QuestGet(q, "tp_coop_ploot") != ploot) QuestPut(q, "tp_coop_ploot", ploot, 1);
                // phase 2: how many players tp_coop_ploot adds up (split gold: everyone's loot / (this + 1))
                int pc = inSession ? SesLootCount() : 0;
                if (!QuestExists(q, "tp_coop_pcount") || QuestGet(q, "tp_coop_pcount") != pc) QuestPut(q, "tp_coop_pcount", pc, 1);
                // v12: the partner's loot so far this mission, by kind (the host's script mirrors it for loot goals)
                int live[3] = { 0, 0, 0 }; static const char *lv[3] = { "tp_coop_pgold", "tp_coop_pgems", "tp_coop_part" };
                if (inSession) SesPartnerLive(live);
                for (int i = 0; i < 3; i++) if (!QuestExists(q, lv[i]) || QuestGet(q, lv[i]) != live[i]) QuestPut(q, lv[i], live[i], 1);
            }
            // v21: our session role for the script (1 host, 2 client): once the partner has gone the engine numbers
            // the one player left 1, so the script can't tell a lone client from the host by its player number
            // v35: our own lock knob angle while we pick (LockKnobEnter), for the partner's copy of the lock
            {
                int ko = (GetTickCount64() - g_knobAt < 700) ? g_knobObj : 0, kp = ko ? g_knobPermille : 0;
                if (ko || QuestExists(q, "tp_coop_knobobj")) {
                    if (!QuestExists(q, "tp_coop_knobobj") || QuestGet(q, "tp_coop_knobobj") != ko) QuestPut(q, "tp_coop_knobobj", ko, 1);
                    if (!QuestExists(q, "tp_coop_knob") || QuestGet(q, "tp_coop_knob") != kp) QuestPut(q, "tp_coop_knob", kp, 1);
                }
            }
            // phase 2: our seat (1 host, 2-4 a client): the script's link, partner, players and kit files are named by it
            int seat = SesSeat();
            if (seat || QuestExists(q, "tp_coop_seat"))
                if (!QuestExists(q, "tp_coop_seat") || QuestGet(q, "tp_coop_seat") != seat) QuestPut(q, "tp_coop_seat", seat, 1);
            int role = SesRole();
            if (role || QuestExists(q, "tp_coop_role"))
                if (!QuestExists(q, "tp_coop_role") || QuestGet(q, "tp_coop_role") != role) QuestPut(q, "tp_coop_role", role, 1);
            int sync = (g_nudged && !g_missionEnded && *(volatile int *)(g_img + RVA_PLAYER_OBJ)) ? 1 : 0;
            // 4-player phase 1: also in a network game made without the Co-op page (console net_host / net_client, the
            // 3- and 4-copy test runs): the script's in-sync checks follow the engine's synch, not the session
            int netOn = *(volatile int *)(g_img + RVA_NET_ACTIVE) != 0;
            if (inSession || netOn || QuestExists(q, "tp_coop_sync"))
                if (!QuestExists(q, "tp_coop_sync") || QuestGet(q, "tp_coop_sync") != sync) QuestPut(q, "tp_coop_sync", sync, 1);
            if (!sync) DustClear("mission over");   // v25: object ids mean nothing in the next mission
            // the HUD's screen pixels per canvas unit (x1000) for the script: DrawSubBitmap clips a bitmap's source
            // rectangle at the bitmap's size in SCREEN pixels, so the script picks letter / arrow sheets no denser
            int hud = HudScale1000();
            if (hud && (inSession || netOn || QuestExists(q, "tp_coop_hudscale")))
                if (!QuestExists(q, "tp_coop_hudscale") || QuestGet(q, "tp_coop_hudscale") != hud) QuestPut(q, "tp_coop_hudscale", hud, 1);
            // v24: Grave Dust can spare one player (tfcoop_dust) - the script uses it when this is 1
            if (g_dustHooks && (inSession || QuestExists(q, "tp_coop_dust")))
                if (!QuestExists(q, "tp_coop_dust") || QuestGet(q, "tp_coop_dust") != 1) QuestPut(q, "tp_coop_dust", 1, 1);
            int kitWant = (g_kit == 1) ? 1 : (g_kit == 4) ? 2 : 0;
            if (kitWant == 1 || (QuestExists(q, "tp_coop_kit") && QuestGet(q, "tp_coop_kit") == 1 && kitWant == 0))
                if (QuestGet(q, "tp_coop_kit") != kitWant) QuestPut(q, "tp_coop_kit", kitWant, 1);
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { }
    QuestRelease(q);
}

// tfcoop_loot <total> <gold> <gems> <goods> (mission script): our Garrett's loot so far this mission
static volatile int g_myLootT[3];
static void SesLootLive(int gold, int gems, int art);
static void __cdecl CmdLoot(const char *arg)
{
    if (!arg) return;
    int t = 0, v[3] = { 0, 0, 0 };
    int n = sscanf_s(arg, "%d %d %d %d", &t, &v[0], &v[1], &v[2]);
    g_myLoot = t;
    if (n == 4 && (v[0] != g_myLootT[0] || v[1] != g_myLootT[1] || v[2] != g_myLootT[2])) {
        g_myLootT[0] = v[0]; g_myLootT[1] = v[1]; g_myLootT[2] = v[2];
        SesLootLive(v[0], v[1], v[2]);
    }
}

// --- v12: the client's gear goes with the host's saves ---------------------------------------------------
// The client's script reports its shop goods and loot every few seconds (tfcoop_gear "<archetype:count,...>;
// <gold>,<gems>,<goods>"); we add its own per-player quest values and send it all to the host, which writes
// it next to every save it makes (tfcoop_gear_<slot>.txt) and sends it back when that save is loaded.
static KitQ g_gearQ[KIT_MAXQ];
static char g_gearText[20000], g_gearSent[20000];   // game thread only
// v41 (review): set by the session thread when a partner's handshake passes (a join or a rejoin): the next report goes
// to the host even if it is unchanged (the script sends every 5 s and leaves the skip to us). A flag, not a write to
// g_gearSent, which belongs to the game thread.
static volatile LONG g_gearResend;
// v41 (review): the knockout refused before the script named its stand-in source is logged once per session (reset
// with the handshake, tfc_session.c)
static volatile LONG g_koEarlyLogged;
static void SesGearSend(const char *text);
static void __cdecl CmdGear(const char *arg)
{
    if (!arg || SesRole() != 2 || !SesPeer()) return;
    if (InterlockedExchange(&g_gearResend, 0)) g_gearSent[0] = 0;
    char gear[4096] = "", loot[64] = "0,0,0";
    const char *semi = strchr(arg, ';');
    size_t gl = semi ? (size_t)(semi - arg) : strlen(arg);
    if (gl >= sizeof gear) gl = sizeof gear - 1;
    memcpy(gear, arg, gl); gear[gl] = 0;
    if (semi) strncpy_s(loot, sizeof loot, semi + 1, _TRUNCATE);
    int nq = 0; void **q = NULL;
    __try { q = QuestIface(); if (q) nq = QuestSnapshot(q, g_gearQ, KIT_MAXQ); } __except (EXCEPTION_EXECUTE_HANDLER) { nq = 0; }
    QuestRelease(q);
    size_t at = (size_t)_snprintf_s(g_gearText, sizeof g_gearText, _TRUNCATE, "gear=%s\nloot=%s\n", gear, loot);
    for (int i = 0; i < nq && at < sizeof g_gearText - 80; i++)
        at += (size_t)_snprintf_s(g_gearText + at, sizeof g_gearText - at, _TRUNCATE, "q %d %d %s\n", g_gearQ[i].type, g_gearQ[i].value, g_gearQ[i].name);
    if (strcmp(g_gearText, g_gearSent) == 0) return;
    strcpy_s(g_gearSent, sizeof g_gearSent, g_gearText);
    SesGearSend(g_gearText);
}

// --- v12: shared shop stock -----------------------------------------------------------------------------------
// The shop screen (kexThiefRmlModuleLoadout) keeps three containers: storefront [0xF720104], cart [0xF720108]
// and the player [0xF720100]; StackCount through the property at [0xF720128] (vt+0xB8 Get(obj, &n, 0),
// vt+0x90 Set(obj, n)). After a move the Lua call (0x2B1F30) rebuilds the screen's lists: 0x2ADC40(), then
// 0x2B07A0(?, 0 starting / 1 cart / 2 storefront, container) three times, and sets [0xF720138] = 1.
// tfcoop_shopsub <objid> <n> (menu): the partner bought n of this storefront item - take them off our shop.
// RVA_IID_OBJSYS: object system: vt+0x30 Destroy(obj)
// RVA_IID_CONTAINSYS: contain system: vt+0xC0 iterate(container) -> int[] { done, ?, ?, obj }, +0xE0 next, +0xE8 end
static void **ServiceIface(unsigned rvaIid)
{
    void **mgr = *(void ** volatile *)(g_img + RVA_SERVICE_MGR), **i = NULL;
    if (!mgr) return NULL;
    typedef int (*QIFn)(void *, const void *, void ***);
    if ((*(QIFn **)mgr)[0](mgr, g_img + rvaIid, &i) != 0) return NULL;
    return i;
}
// Batch D: the partner bought the last of an item. It leaves our storefront but is kept here ("parked", with
// the row's name|price key), so a sell-back by the partner can return it: before, a sold-out item was destroyed
// and never came back (stacks), and a single item (no StackCount) never returned at all. Contain system vt+0x28
// Add(container, obj, type, flags) (decompiled 0x4599B0: removes from the old container first; flag 1 = merge
// into a stack) and vt+0x30 Remove(container, obj). Parked items still out when Play is pressed are destroyed
// (tfcoop_shopdone): out of every container, they would lie in the mission.
#define SHOP_PARK_MAX 48
static struct { int obj, front, stack; char key[96]; } g_park[SHOP_PARK_MAX];
static int g_nPark;
static void ShopRebuild(unsigned char *img, int front)
{
    ((void (*)(void))(img + RVA_FN_LOADOUT_CLEAR))();
    typedef void (*ListFn)(void *, int, int);
    ((ListFn)(img + RVA_FN_LOADOUT_LIST))(NULL, 0, *(volatile int *)(img + RVA_LOADOUT_START));
    ((ListFn)(img + RVA_FN_LOADOUT_LIST))(NULL, 1, *(volatile int *)(img + RVA_LOADOUT_CART));
    ((ListFn)(img + RVA_FN_LOADOUT_LIST))(NULL, 2, front);
    *(volatile int *)(img + RVA_LOADOUT_DIRTY) = 1;
}
static int ShopSub(int obj, int n, const char *key)   // game thread (the menu's command); obj 0: the row is gone here
{
    unsigned char *img = g_img;
    int front = *(volatile int *)(img + RVA_LOADOUT_FRONT);
    if (!front || n == 0 || (obj == 0 && n > 0)) return 0;   // n < 0: the partner sold that many back
    int onFront = 0, left = -1, back = 0, parked = 0;
    void **cs = NULL, **os = NULL;
    __try {
        cs = ServiceIface(RVA_IID_CONTAINSYS);
        if (!cs) return 0;
        if (obj) {
            int *it = (*(int *(***)(void *, int))cs)[0xC0 / 8](cs, front);
            while (it && it[0] == 0) {
                if (it[3] == obj) onFront = 1;
                (*(void (***)(void *, int *))cs)[0xE0 / 8](cs, it);
            }
            if (it) (*(void (***)(void *, int *))cs)[0xE8 / 8](cs, it);
        }
        void **cnt = *(void ** volatile *)(img + RVA_LOADOUT_COUNT);
        int have = 0;
        int found = (onFront && cnt) ? (*(int (***)(void *, int, int *, int))cnt)[0xB8 / 8](cnt, obj, &have, 0) : 0;
        if (n < 0 && onFront && found && have > 0) {   // a stack still on the shelf grows again
            (*(int (***)(void *, int, int))cnt)[0x90 / 8](cnt, obj, have - n); left = have - n; back = -n;
        } else if (n < 0) {   // the row is gone here, or a single item: bring parked ones back
            int want = -n;
            for (int i = g_nPark - 1; i >= 0 && want > 0; i--) {
                if (g_park[i].front != front || strcmp(g_park[i].key, key) != 0) continue;
                int o = g_park[i].obj, st = g_park[i].stack;
                g_park[i] = g_park[--g_nPark];
                (*(int (***)(void *, int, int, int, int))cs)[0x28 / 8](cs, front, o, 0, 0);
                if (st && cnt) { (*(int (***)(void *, int, int))cnt)[0x90 / 8](cnt, o, want); back += want; left = want; want = 0; }
                else { back++; want--; left = 0; }
            }
        } else if (onFront && found && have > n) {
            (*(int (***)(void *, int, int))cnt)[0x90 / 8](cnt, obj, have - n); left = have - n;
        } else if (onFront) {   // the last of it: off the shelf, kept for a sell-back
            if (g_nPark < SHOP_PARK_MAX) {
                (*(int (***)(void *, int, int))cs)[0x30 / 8](cs, front, obj);
                g_park[g_nPark].obj = obj; g_park[g_nPark].front = front; g_park[g_nPark].stack = found;
                strcpy_s(g_park[g_nPark].key, sizeof g_park[0].key, key);
                g_nPark++; parked = 1;
            } else {
                os = ServiceIface(RVA_IID_OBJSYS);
                if (os) (*(int (***)(void *, int))os)[0x30 / 8](os, obj);
            }
            left = 0;
        }
        if (onFront || back) ShopRebuild(img, front);
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("shop: changing item %d (%s) faulted", obj, key); left = -2; }
    QuestRelease(cs); QuestRelease(os);
    if (n > 0)
        Log("shop: the partner bought %d of storefront item %d (%s): %s (count here now %d)", n, obj, key,
            !onFront ? "not on our storefront" : left < 0 ? "failed" : parked ? "sold out - kept for a sell-back" : "done", left);
    else
        Log("shop: the partner sold %d of %s back: %d back on our shelf%s", -n, key, back, back ? "" : " (nothing kept for it)");
    return onFront || back;
}
// tfcoop_shopdone (menu: Play): parked shop items nobody sold back are destroyed before the mission runs
static void ShopParkDone(void)
{
    if (!g_nPark) return;
    void **os = NULL; int k = 0;
    __try {
        os = ServiceIface(RVA_IID_OBJSYS);
        if (os) for (int i = 0; i < g_nPark; i++) { (*(int (***)(void *, int))os)[0x30 / 8](os, g_park[i].obj); k++; }
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("shop: removing the kept items faulted"); }
    QuestRelease(os);
    Log("shop: %d sold-out item(s) kept for a sell-back removed (Play)", k);
    g_nPark = 0;
}
// tfcoop_slog <text> (mission script): a line in this copy's proxy log (a second copy's darkscript.log is lost)
static void __cdecl CmdScriptLog(const char *arg) { Log("script: %s", arg ? arg : ""); }

static int PlayerMode(void)
{
    unsigned char *pm = *(unsigned char * volatile *)(g_img + RVA_PLAYER_MODE_PTR);
    return pm ? *(volatile int *)(pm + OFF_PMODE_MODE) : -1;
}

// v38: the mission is over (a real end, a load or a restart): a death hold has nothing left to hold. The script sets it
// again at every death, but one left on from a death before a load would carry into the next mission.
static void HoldOff(void)
{
    if (g_holdDeath) { g_holdDeath = 0; Log("death: hold off (the mission ended)"); }
}
static int __cdecl EndMissionAllowed(void *ret)
{
    int mode = PlayerMode();
    void *bt[8]; USHORT n = RtlCaptureStackBackTrace(1, 8, bt, NULL);
    char trace[160] = ""; size_t at = 0;
    for (USHORT i = 0; i < n && at < sizeof trace - 12; i++) {
        unsigned long long a = (unsigned long long)(ULONG_PTR)bt[i], b = (unsigned long long)(ULONG_PTR)g_img;
        at += (size_t)sprintf_s(trace + at, sizeof trace - at, " %llX", (a >= b && a < b + 0x10000000ULL) ? a - b : a);
    }
    // v9: the host decides when a co-op mission ends. (EndMission also runs when a save is loaded from the
    // menu; "synched" = this mission's co-op synch is done, so only real mission ends count.)
    int synched = *(volatile int *)(g_img + RVA_SYNCH_DONE) && *(volatile int *)(g_img + RVA_PLAYER_OBJ);
    int role = SesRole(), peer = SesPeer();
    // v37: the host's load or restart for both: the mission is being replaced, not ended. Always let it through (a
    // dead player's death hold too), and send no mission end or loot: the partner reloads with us.
    if (g_reloadNow) {
        Log("reload: EndMission for the co-op %s (player mode %d, synched %d), caller %p - the partner isn't told",
            g_reload == 2 ? "restart" : "load", mode, synched, ret);
        g_missionEnded = 1; g_rearm = 1; HoldOff();
        if (g_kit == 3) g_kitLeft = 1;   // the partner's gear for this save goes in once the new mission runs
        return 1;
    }
    if (synched && peer && role == 2 && !g_hostEnd && MissionComplete()) {
        if (++g_endBlocked <= 5 || g_endBlocked % 50 == 0)
            Log("end: client's mission complete - held until the host's mission ends (caller %p)", ret);
        return 0;
    }
    int recent = g_revivedAt && GetTickCount64() - g_revivedAt < 10000;
    // v19: the death hold only while a partner is there (it kept a dead player whose partner had gone from
    // ever leaving the mission, End Game included)
    if ((g_holdDeath && mode == 7 && peer) || recent) {   // a co-op revive always gets the grace window
        int done = MissionComplete();
        if (!done) {
            if (++g_endBlocked <= 5 || g_endBlocked % 50 == 0)
                Log("death: EndMission refused (%s, co-op), caller %p, %lu refused; trace%s",
                    mode == 7 ? "player dead" : "just revived", ret, g_endBlocked, trace);
            return 0;
        }
        Log("death: EndMission allowed under hold: MISSION_COMPLETE is set");
        if (synched && peer && !SesJoining() && role == 1) SesRequestEnd(2);   // the client's mission ends too (v42: not a joiner's)
        if (synched && peer && !SesJoining()) SesLootFinal(g_myLoot);   // v11: our loot this mission, for the partner's next shop
        g_missionEnded = 1; g_rearm = 1; HoldOff();
        return 1;
    }
    Log("death: EndMission allowed (player mode %d, hold %d), caller %p; trace%s", mode, g_holdDeath, ret, trace);
    if (synched && peer && !SesJoining() && role == 1) SesRequestEnd(MissionComplete() ? 2 : 1);   // the client's mission ends too (v42: not a joiner's)
    if (synched && peer && !SesJoining()) SesLootFinal(g_myLoot);   // v11: our loot this mission, for the partner's next shop
    g_missionEnded = 1; g_rearm = 1; HoldOff();
    return 1;
}

static void __cdecl CmdHoldDeath(const char *arg)
{
    int v = arg ? atoi(arg) : 0;
    g_holdDeath = (v > 0);
    if (v < 0) g_revivedAt = 0;   // -1: the script ends the mission on purpose, no grace either
    Log("death: tfcoop_hold_death %s -> hold %d (player mode %d)", arg ? arg : "(none)", g_holdDeath, PlayerMode());
}

// Undo the death fade: the renderer (0x5707D7) fades by (simTime - [pm+40h]) * [pm+44h]; a negative rate
// fades back in from black (1 s here), 0 = no fade.
static void FadeIn(void)
{
    unsigned char *pm = *(unsigned char * volatile *)(g_img + RVA_PLAYER_MODE_PTR);
    if (!pm) return;
    *(volatile int *)(pm + OFF_PMODE_FADESTART) = *(volatile int *)(g_img + RVA_SIM_TIME_MS);
    *(volatile float *)(pm + OFF_PMODE_FADERATE) = -0.001f;
}

static void __cdecl CmdRevive(void)
{
    int before = PlayerMode();
    typedef void (*SetModeFn)(int);
    if (before == 7) { ((SetModeFn)(g_img + RVA_FN_SETPLAYERMODE))(0); RestoreBody(); }
    g_revivedAt = GetTickCount64();
    FadeIn();
    Log("death: tfcoop_revive, player mode %d -> %d", before, PlayerMode());
}

static void __cdecl CmdUnfade(void)   // a dead player who watches the other one needs to see
{
    FadeIn();
    Log("death: tfcoop_unfade (player mode %d)", PlayerMode());
}

// Dark console command descriptor (0x28 bytes): name, type (0 = no argument, 5 = string argument),
// function, help text, flags (ANDed with a global mask at dispatch: 0 = never runs; the engine uses -1).
typedef struct { const char *name; int type; int pad; void *fn; const char *help; unsigned long long flags; } DarkCmd;

#include "tfc_session.c"   // v9/v10: session control channel + the menu's commands

static void __cdecl CmdOwnShot(const char *arg);   // v16 (combat section)
static void __cdecl CmdIds(const char *arg);
static void __cdecl CmdMelee(const char *arg);
static void __cdecl CmdDust(const char *arg);       // v24 (grave dust section)
static void __cdecl CmdCredit(const char *arg);
static void __cdecl CmdKoSource(const char *arg);
static void __cdecl CmdFrob(const char *arg);
static void __cdecl CmdDrop(void);
static void __cdecl CmdTakeover(const char *arg);
static void __cdecl CmdThrow(const char *arg);
static void __cdecl CmdBodies(const char *arg);
static void __cdecl CmdBodyFall(const char *arg);
static void __cdecl CmdAvTags(const char *arg);
static void __cdecl CmdClimbTo(const char *arg);   // v30
static void __cdecl CmdAvStyle(const char *arg);   // v31
static void __cdecl CmdAvForget(const char *arg);   // 4-player phase 1
static void InstallLockKnobs(unsigned char *img);   // v35
static void __cdecl CmdKnob(const char *arg);   // v35
static void __cdecl CmdAttachXf(const char *arg);
static void __cdecl CmdPose(const char *arg);
static DarkCmd g_cmds[] = {   // v40: sized by its entries
    { "tfcoop_hold_death", 5, 0, (void *)CmdHoldDeath, "Co-op: 1 keeps the mission going while the local player is dead", 0xFFFFFFFFull },
    { "tfcoop_revive",     0, 0, (void *)CmdRevive,    "Co-op: bring the dead local player back to standing", 0xFFFFFFFFull },
    { "tfcoop_unfade",     0, 0, (void *)CmdUnfade,    "Co-op: lift the death fade-out (dead player watching the other)", 0xFFFFFFFFull },
    { "tfcoop_ui",         5, 0, (void *)CmdUi,        "Co-op menu: page key (state file local/tfcoop/state_<key>.lua)", 0xFFFFFFFFull },
    { "tfcoop_host",       0, 0, (void *)CmdHost,      "Co-op menu: wait for a partner (TCP 5069)", 0xFFFFFFFFull },
    { "tfcoop_join",       5, 0, (void *)CmdJoin,      "Co-op menu: connect to a host: tfcoop_join <code | steam:<lobby> | address[:port]> [code]", 0xFFFFFFFFull },
    { "tfcoop_start",      5, 0, (void *)CmdStart,     "Co-op menu (host): tfcoop_start save:<slot> | mission:<n>:<difficulty>:<loot>", 0xFFFFFFFFull },
    { "tfcoop_leave",      0, 0, (void *)CmdLeave,     "Co-op menu: end the session", 0xFFFFFFFFull },
    { "tfcoop_fmget",      0, 0, (void *)CmdFmGet,     "Co-op menu (client): download the host's fan mission (after a campaign mismatch)", 0xFFFFFFFFull },
    { "tfcoop_menureload", 0, 0, (void *)CmdMenuReload, "Co-op menu: reload every menu document on the next frame (after loading a campaign)", 0xFFFFFFFFull },
    { "tfcoop_fmcur",      0, 0, (void *)CmdFmCur,     "Co-op menu: write the game's campaign now to local/tfcoop/fmcur.lua", 0xFFFFFFFFull },
    { "tfcoop_modscript",  0, 0, (void *)CmdModScript, "Co-op menu: copy the modscript.lua that ours hides (fan mission or mod) for ours to run", 0xFFFFFFFFull },
    { "tfcoop_mission",    5, 0, (void *)CmdInfo,      "Co-op (mission script): the mission being played, shown on the Co-op pages", 0xFFFFFFFFull },
    { "tfcoop_final",      5, 0, (void *)CmdFinal,     "Co-op (mission script): 1 when completing this mission ends the campaign (MISSFLAG.STR \"end\")", 0xFFFFFFFFull },
    { "tfcoop_loadslot",   5, 0, (void *)CmdLoadSlot,  "Co-op: load hidden co-op slot 20-29 (also from inside a mission)", 0xFFFFFFFFull },
    { "tfcoop_kit",        5, 0, (void *)CmdKit,       "Co-op (mission script, shop run): the client's own gear, archetype:count,...", 0xFFFFFFFFull },
    { "tfcoop_loot",       5, 0, (void *)CmdLoot,      "Co-op (mission script): the loot this player carries", 0xFFFFFFFFull },
    { "tfcoop_slog",       5, 0, (void *)CmdScriptLog, "Co-op (mission script): a line in the proxy log", 0xFFFFFFFFull },
    { "tfcoop_gear",       5, 0, (void *)CmdGear,      "Co-op (mission script, client): shop goods and loot, kept with the host's saves", 0xFFFFFFFFull },
    { "tfcoop_shot",       5, 0, (void *)CmdOwnShot,   "Co-op (mission script): a shot that has a twin on the other copy", 0xFFFFFFFFull },
    { "tfcoop_ids",        5, 0, (void *)CmdIds,       "Co-op (mission script): the Knockout stimulus id", 0xFFFFFFFFull },
    { "tfcoop_melee",      5, 0, (void *)CmdMelee,     "Co-op (mission script): our melee weapons' object ids", 0xFFFFFFFFull },
    { "tfcoop_dust",       5, 0, (void *)CmdDust,      "Co-op (mission script, host): <undead team> <player>[:<undead it hurt>,...] ... - players the undead leave alone", 0xFFFFFFFFull },
    { "tfcoop_credit",     5, 0, (void *)CmdCredit,    "Co-op (mission script, host): <flag> [<player number>] - that player was detected (their stats)", 0xFFFFFFFFull },
    { "tfcoop_kosrc",      5, 0, (void *)CmdKoSource,  "Co-op (mission script): <avatar> <stand-in> - the object that sources that player's knockouts here (0: none)", 0xFFFFFFFFull },
    { "tfcoop_frob",       5, 0, (void *)CmdFrob,      "Co-op (tests): the local player frobs a world object as with the Use button: tfcoop_frob <obj>", 0xFFFFFFFFull },
    { "tfcoop_drop",       0, 0, (void *)CmdDrop,      "Co-op (tests): the local player drops what is in hand, as with the Drop key", 0xFFFFFFFFull },
    { "tfcoop_takeover",   5, 0, (void *)CmdTakeover,  "Co-op (mission script, host): a body the partner picked up stays ours", 0xFFFFFFFFull },
    { "tfcoop_throw",      5, 0, (void *)CmdThrow,     "Co-op (mission script, host): <thrower> <obj> - put a carried body down in front of the thrower", 0xFFFFFFFFull },
    { "tfcoop_bodies",     5, 0, (void *)CmdBodies,    "Co-op (mission script, client): the AIs that are knocked out or dead (they lie still)", 0xFFFFFFFFull },
    { "tfcoop_bodyfall",   5, 0, (void *)CmdBodyFall,  "Co-op (mission script): a body left someone's hands - it falls again", 0xFFFFFFFFull },
    { "tfcoop_pose",       5, 0, (void *)CmdPose,      "Co-op (mission script): a creature without AI plays motion tags: tfcoop_pose <obj> <tags>", 0xFFFFFFFFull },
    { "tfcoop_attachxf",   5, 0, (void *)CmdAttachXf,  "Co-op (mission script): placement of a CreatureAttachment: <link> <x> <y> <z> <heading> <pitch> <bank>", 0xFFFFFFFFull },
    { "tfcoop_knob",       5, 0, (void *)CmdKnob,      "Co-op (mission script): the partner's lock knob angle on our copy: tfcoop_knob <lock> <permille>", 0xFFFFFFFFull },
    { "tfcoop_climbto",    5, 0, (void *)CmdClimbTo,   "Co-op (mission script): <avatar> <x> <y> [rope] - that avatar faces the point while climbing (<avatar> - = nothing near)", 0xFFFFFFFFull },
    { "tfcoop_avtags",     5, 0, (void *)CmdAvTags,    "Co-op (mission script): an avatar plays motion tags: tfcoop_avtags <avatar> once|hold|off <tags>, seq <once>|<then held>, then <held>", 0xFFFFFFFFull },
    { "tfcoop_avstyle",    5, 0, (void *)CmdAvStyle,   "Co-op (mission script): how an avatar stands and walks: tfcoop_avstyle <avatar> carry|bow|off", 0xFFFFFFFFull },
    { "tfcoop_avforget",   5, 0, (void *)CmdAvForget,  "Co-op (mission script): <avatar> - its player left: its motion state goes", 0xFFFFFFFFull },
};

// The Kex console (kex.execute from the menu's Lua, the ~ console) has its own command list and doesn't
// see Dark's command tables: "Unknown command: tfcoop_ui" (run c1). Its commands are nodes
// { name, next, fn(void), 0 } appended by static initialisers (e.g. 0x11A60 for net_host) to the list at
// console+0x10040 (head) / +0x10048 (tail); console = 0x13E0F0(). A command reads its argument text from
// the args object [0x19C4E40]: +0x10 char*, +0x18 length (net_client's wrapper 0x3366D0 via 0x214E0).
typedef struct KexCmd { const char *name; struct KexCmd *next; void (*fn)(void); void *extra; } KexCmd;
static void KexArgs(char *out, size_t n)
{
    out[0] = 0;
    __try {
        unsigned char *a = *(unsigned char **)(g_img + RVA_KEX_ARGS_PTR);
        const char *s = a ? *(const char **)(a + 0x10) : NULL;
        size_t len = a ? *(size_t *)(a + 0x18) : 0;
        if (s && len) { if (len >= n) len = n - 1; memcpy(out, s, len); out[len] = 0; }
    } __except (EXCEPTION_EXECUTE_HANDLER) { out[0] = 0; }
}
static void KexUi(void)    { char a[256]; KexArgs(a, sizeof a); CmdUi(a); }
static void KexHost(void)  { CmdHost(); }
static void KexJoin(void)  { char a[256]; KexArgs(a, sizeof a); CmdJoin(a); }
static void KexStart(void) { char a[256]; KexArgs(a, sizeof a); CmdStart(a); }
static void KexLeave(void) { CmdLeave(); }
static void KexFmGet(void) { CmdFmGet(); }   // fan mission downloads (tfc_fmget.c)
static void KexMenuReload(void) { CmdMenuReload(); }
static void KexModScript(void) { CmdModScript(); }
static void KexFmCur(void) { CmdFmCur(); }
static void KexModPlan(void) { char a[64]; KexArgs(a, sizeof a); CmdModPlan(a); }   // the host's mods (tfc_modget.c)
// tfcoop_note nosave|noload: the menu refused a save/load; the mission script shows why on the HUD
static void KexNote(void)
{
    char a[64]; KexArgs(a, sizeof a);
    if (strcmp(a, "nosave") == 0 || strcmp(a, "noload") == 0) LinkWrite(a);
    else if (strcmp(a, "loadfail") == 0) { Log("menu: the host's save didn't load here"); SesLoadFail(); }   // v19
}
static void KexQuit(void) { CmdQuit(); }   // v19: tfcoop_quit (menu, before the game's quit)
// tfcoop_log <text>: the menu's Lua writes into this copy's proxy log (a second copy's kexengine.log is lost)
static void KexLog(void) { char a[300]; KexArgs(a, sizeof a); Log("menu: %s", a); }
static void KexPage(void)  { char a[8]; KexArgs(a, sizeof a); CmdPage(a); }
static void KexInfo(void)  { char a[200]; KexArgs(a, sizeof a); CmdInfo(a); }
static void KexReady(void) { char a[8]; KexArgs(a, sizeof a); CmdReady(a); }   // v43 lobby
static void KexSet(void)   { char a[64]; KexArgs(a, sizeof a); CmdSet(a); }
static void KexCopy(void)  { char a[16]; KexArgs(a, sizeof a); CmdCopy(a); }
static void KexInvite(void) { CmdInvite(); }
static void KexScan(void)  { char a[8]; KexArgs(a, sizeof a); CmdScan(a); }
static void KexLoadSlot(void) { char a[8]; KexArgs(a, sizeof a); CmdLoadSlot(a); }
// v37: tfcoop_reload <slot>|restart (menu, host in a co-op mission): Load Game / Restart for both players
static void KexReload(void) { char a[16]; KexArgs(a, sizeof a); CmdReload(a); }
static void KexJoinAnswer(void) { char a[8]; KexArgs(a, sizeof a); CmdJoinAnswer(a); }   // v42
// tfcoop_kitarm (menu, client's Play on its own shop screen): this mission start is a shop run
static void SesWhere(int w);
// tfcoop_where 3|4|0 (menu): in our own briefing/shop, watching the campaign ending, or neither (the partner's page says so)
static void KexWhere(void) { char a[8]; KexArgs(a, sizeof a); SesWhere(atoi(a)); }
// tfcoop_saved <slot> (menu, host): a save was made - keep the partner's gear with it
static void KexSaved(void) { char a[8]; KexArgs(a, sizeof a); if (SesRole() == 1 && SesPeer()) GearSaveFor(atoi(a)); }
// tfcoop_shopbuy <+1|-1> <name>|<price> (menu): we bought / sold back a shop item; the partner's shop follows
static void SesShopSend(const char *text);
static void KexShopBuy(void) { char a[200]; KexArgs(a, sizeof a); if (a[0]) SesShopSend(a); }
// tfcoop_shopsub <objid> <n> <name>|<price> (menu): the partner bought n of what is our storefront item objid (n < 0: sold
// back; objid 0 when the row is gone here)
static void KexShopSub(void)
{
    char a[200], key[96] = ""; int obj = 0, n = 0;
    KexArgs(a, sizeof a);
    if (sscanf_s(a, "%d %d %95[^\n]", &obj, &n, key, (unsigned)sizeof key) >= 2) ShopSub(obj, n, key);
}
// tfcoop_shopdone (menu, Play on the shop screen): batch D
static void KexShopDone(void) { ShopParkDone(); }
// tfcoop_stats (menu, the post-mission pages): this player's mission stats, as the game wrote them at the
// mission end (the engine keeps its counters inside and writes the DrS* quest values then; they read 0 during
// the mission, run s1). On the host the stand-in purses for the partner's loot (tp_coop_m*, TfcLootMirror) are
// in the loot values and in the loot there was to find: they come off here. Each copy counts only what its
// own player did (the stat code credits a culprit only when it is the local player), so the two sets are
// exchanged (M_STATS) and the stats page shows them side by side.
static void SesStatsMine(const char *text);
static int QuestOr0(void **q, const char *n) { return QuestExists(q, n) ? QuestGet(q, n) : 0; }
static void KexStats(void)
{
    static const char *const F[][2] = {
        { "time", "DrSTime" }, { "det", "DrAchDetected" }, { "loot", "TOTAL_LOOT" }, { "avail", "DrSLootTotal" },
        { "pok", "DrSPocketOK" }, { "pcnt", "DrSPocketCnt" }, { "lock", "DrSLockPick" }, { "bs", "DrSBackStabs" },
        { "ko", "DrSKnockout" }, { "aer", "DrSAerials" }, { "dd", "DrSDmgDealt" }, { "dt", "DrSDmgTaken" },
        { "heal", "DrSHealing" }, { "inn", "DrSInnocent" }, { "kill", "DrSKills" }, { "body", "DrSBodyFound" },
        { "ctime", "DrSCmTime" }, { "cloot", "DrSCmLoot" }, { "cdd", "DrSCmDmgDeal" }, { "cdt", "DrSCmDmgTake" },
        { "done", "MISSION_COMPLETE" } };
    char out[800] = ""; size_t at = 0;
    void **q = NULL; int ok = 0, mirror = 0;
    __try {
        q = QuestIface();
        if (q) {
            mirror = QuestOr0(q, "tp_coop_mgold") + QuestOr0(q, "tp_coop_mgems") + QuestOr0(q, "tp_coop_mart");
            for (int i = 0; i < (int)(sizeof F / sizeof F[0]); i++) {
                int v = QuestOr0(q, F[i][1]);
                if (!strcmp(F[i][0], "loot") || !strcmp(F[i][0], "avail") || !strcmp(F[i][0], "cloot")) { v -= mirror; if (v < 0) v = 0; }
                _snprintf_s(out + at, sizeof out - at, _TRUNCATE, "%s=%d;", F[i][0], v);
                at = strlen(out);
            }
            ok = 1;
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { ok = 0; }
    QuestRelease(q);
    if (!ok) { Log("stats: quest data not readable"); return; }
    int live[3] = { 0, 0, 0 };
    SesLootMine(live);
    _snprintf_s(out + at, sizeof out - at, _TRUNCATE, "lg=%d;lgm=%d;lgd=%d;mirror=%d;", live[0], live[1], live[2], mirror);
    SesStatsMine(out);
}
static void KexKitArm(void)
{
    g_kit = 1; g_kitSince = 0; g_kitArmedAt = GetTickCount64(); SesKitArmed();
    // the mission script asks right when gameplay starts, which can be 50 ms after Play (run e2): mark it now
    void **q = NULL;
    __try { q = QuestIface(); if (q) QuestPut(q, "tp_coop_kit", 1, 1); } __except (EXCEPTION_EXECUTE_HANDLER) { }
    QuestRelease(q);
    Log("kit: shop run armed (the client pressed Play)");
}
static KexCmd g_kexCmds[] = {   // v40: sized by its entries
    { "tfcoop_ui", NULL, KexUi, NULL }, { "tfcoop_host", NULL, KexHost, NULL }, { "tfcoop_join", NULL, KexJoin, NULL },
    { "tfcoop_start", NULL, KexStart, NULL }, { "tfcoop_leave", NULL, KexLeave, NULL }, { "tfcoop_fmget", NULL, KexFmGet, NULL }, { "tfcoop_menureload", NULL, KexMenuReload, NULL }, { "tfcoop_modscript", NULL, KexModScript, NULL }, { "tfcoop_fmcur", NULL, KexFmCur, NULL }, { "tfcoop_modplan", NULL, KexModPlan, NULL },{ "tfcoop_note", NULL, KexNote, NULL },
    { "tfcoop_log", NULL, KexLog, NULL }, { "tfcoop_page", NULL, KexPage, NULL }, { "tfcoop_info", NULL, KexInfo, NULL }, { "tfcoop_ready", NULL, KexReady, NULL },
    { "tfcoop_set", NULL, KexSet, NULL }, { "tfcoop_copy", NULL, KexCopy, NULL }, { "tfcoop_scan", NULL, KexScan, NULL },
    { "tfcoop_loadslot", NULL, KexLoadSlot, NULL },
    { "tfcoop_kitarm", NULL, KexKitArm, NULL },
    { "tfcoop_saved", NULL, KexSaved, NULL }, { "tfcoop_shopbuy", NULL, KexShopBuy, NULL }, { "tfcoop_shopsub", NULL, KexShopSub, NULL }, { "tfcoop_shopdone", NULL, KexShopDone, NULL },
    { "tfcoop_where", NULL, KexWhere, NULL }, { "tfcoop_stats", NULL, KexStats, NULL },
    { "tfcoop_invite", NULL, KexInvite, NULL },
    { "tfcoop_quit", NULL, KexQuit, NULL },   // v19
    { "tfcoop_reload", NULL, KexReload, NULL },   // v37
    { "tfcoop_joinanswer", NULL, KexJoinAnswer, NULL },   // v42
};
#define KEX_CMDS ((int)(sizeof g_kexCmds / sizeof g_kexCmds[0]))
static void RegisterKexCommands(void)   // game thread only, once
{
    __try {
        unsigned char *con = ((unsigned char *(*)(void))(g_img + RVA_KEX_CONSOLE_FN))();
        KexCmd **head = (KexCmd **)(con + OFF_KEX_HEAD), **tail = (KexCmd **)(con + OFF_KEX_TAIL);
        for (int i = 0; i < KEX_CMDS; i++) {
            KexCmd *c = &g_kexCmds[i];
            c->next = NULL;
            if (!*head) *head = c;
            if (*tail) (*tail)->next = c;
            *tail = c;
        }
        Log("commands: %d menu commands added to the Kex console", KEX_CMDS);
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("commands: Kex console not reachable - the co-op menu can't talk to the proxy"); }
}

// v9: in a co-op session only the host saves (the client's mission is a copy of the host's save), and nobody
// loads during a co-op mission (the partner's copy wouldn't follow). The menu's save/load go through Lua
// (modscript.lua); the quick save/load keys run Dark's quick_save / quick_load commands, wrapped here.
static void *g_origQuickSave, *g_origQuickLoad;
static int CoopInSession(void) { return SesPeer() && SesRole() != 0; }
static void GearSaveFor(int slot);
static void __cdecl WrapQuickSave(void *arg)
{
    if (CoopInSession() && SesRole() == 2) { Log("quick save refused (co-op client)"); LinkWrite("nosave"); return; }
    ((void (*)(void *))g_origQuickSave)(arg);
    if (CoopInSession() && SesRole() == 1) GearSaveFor(15);   // v12: the partner's gear for this save
}
// v37: the host's quick load during a co-op mission loads the quick save for both players (SesReload); with
// confirmLoad on (tp_coop.json) a second press within 3 s does it. The client still can't load.
static int SesReload(int slot);
static int SesConfirmLoad(void);
static ULONGLONG g_quickAskAt;
static void __cdecl WrapQuickLoad(void *arg)
{
    if (CoopInSession() && *(volatile int *)(g_img + RVA_PLAYER_OBJ) && !g_missionEnded) {
        if (SesRole() == 2) { Log("quick load refused (co-op client)"); LinkWrite("noload"); return; }
        if (!g_nudged) { Log("quick load refused (the partner is still loading this mission)"); LinkWrite("loadwait"); return; }
        if (g_reload) { Log("quick load: a co-op load is already under way"); return; }
        if (SesJoining()) { Log("quick load refused (a player is joining the mission)"); LinkWrite("loadwait"); return; }   // v42
        if (SesConfirmLoad()) {
            ULONGLONG now = GetTickCount64();
            if (!g_quickAskAt || now - g_quickAskAt > 3000) { g_quickAskAt = now; LinkWrite("loadagain"); return; }
        }
        g_quickAskAt = 0;
        g_reloadMenu = 0;
        if (SesReload(15)) return;
        // no quick save: the game's own quick load says so
    }
    ((void (*)(void *))g_origQuickLoad)(arg);
}
static void WrapSaveCommands(void)   // game thread, once
{
    int sets = *(int *)(g_img + RVA_CMD_SETS);
    void **table = (void **)(g_img + RVA_CMD_TABLE);
    int *counts = (int *)(g_img + RVA_CMD_COUNTS);
    for (int i = 0; i < sets && i < 0x100; i++) {
        DarkCmd *c = (DarkCmd *)table[i];
        for (int j = 0; c && j < counts[i]; j++) {
            if (!c[j].name) continue;
            if (!g_origQuickSave && strcmp(c[j].name, "quick_save") == 0) { g_origQuickSave = c[j].fn; c[j].fn = (void *)WrapQuickSave; Log("commands: quick_save wrapped (type %d)", c[j].type); }
            else if (!g_origQuickLoad && strcmp(c[j].name, "quick_load") == 0) { g_origQuickLoad = c[j].fn; c[j].fn = (void *)WrapQuickLoad; Log("commands: quick_load wrapped (type %d)", c[j].type); }
        }
    }
    if (!g_origQuickSave || !g_origQuickLoad) Log("commands: quick_save/quick_load not found (save=%p load=%p)", g_origQuickSave, g_origQuickLoad);
}

static void RegisterCommands(void)   // game thread only
{
    RegisterKexCommands();
    ModScriptAtStart();       // the menu script ours hides, if the menus loaded before the commands existed (tfc_fmget.c)
    TunRegisterCallbacks();   // v18: Steam invites, "Join Game", networking session requests
    __try { WrapSaveCommands(); } __except (EXCEPTION_EXECUTE_HANDLER) { Log("commands: wrapping quick save/load faulted"); }
    int *sets = (int *)(g_img + RVA_CMD_SETS);
    void **table = (void **)(g_img + RVA_CMD_TABLE);
    int *counts = (int *)(g_img + RVA_CMD_COUNTS);
    g_cmdsRegistered = 1;
    if (*sets < 0 || *sets >= 0x100) { Log("commands: table full or unknown (%d) - not registering", *sets); return; }
    for (int i = 0; i < *sets; i++) if (table[i] == (void *)g_cmds) return;
    table[*sets] = g_cmds;
    counts[*sets] = (int)(sizeof g_cmds / sizeof g_cmds[0]);
    (*sets)++;
    Log("commands: %d tfcoop_* commands registered (command set %d)", (int)(sizeof g_cmds / sizeof g_cmds[0]), *sets - 1);
}

// Achievement log: every achievement call that would go to Steam (kexSocialAchievementsSteam Unlock, SetProgress,
// IncrementAchievementStat, SetStat) is written to this copy's log, before the game's own checks (cheats on,
// mods from -file) decide whether Steam is told. Shows which player's copy earns what in co-op.
// RVA_ACH_UNLOCK: Unlock(this, const char *name, int user)
// RVA_ACH_PROGRESS: SetProgress(this, const char *name, int cur, int max, int user)
// RVA_ACH_INCSTAT: IncrementAchievementStat(this, const char *stat, const char *ach, int inc, int max, int user)
// RVA_ACH_SETSTAT: SetStat(this, int user, const char *name, __int64 value, bool store)
// RVA_ACH_REQUEST: cAchievementSrv::UnlockAchievement(this, const char *name): mission scripts and DLLs ask here
static void AchStr(char *out, size_t n, ULONG_PTR p)
{
    out[0] = 0;
    __try { if (p) strncpy_s(out, n, (const char *)p, _TRUNCATE); } __except (EXCEPTION_EXECUTE_HANDLER) { strcpy_s(out, n, "?"); }
}
static void __cdecl AchLogCall(ULONG_PTR which, ULONG_PTR a2, ULONG_PTR a3, ULONG_PTR a4)
{
    char s1[80], s2[80];
    switch (which) {
    case 0: AchStr(s1, sizeof s1, a2); Log("ach: unlock %s", s1); break;
    case 1: AchStr(s1, sizeof s1, a2); Log("ach: progress %s %d/%d", s1, (int)a3, (int)a4); break;
    case 2: AchStr(s1, sizeof s1, a2); AchStr(s2, sizeof s2, a3); Log("ach: add %d to stat %s (achievement %s)", (int)a4, s1, s2); break;
    case 3: AchStr(s1, sizeof s1, a3); Log("ach: stat %s = %lld", s1, (long long)a4); break;
    default: AchStr(s1, sizeof s1, a2); Log("ach: requested by the mission: %s", s1); break;
    }
}
static int InstallAchLog(unsigned char *img, unsigned rva, int which, const unsigned char *first5, const char *what)
{
    if (!rva) { Log("ach: %s isn't in this game version - not logged", what); return 0; }   // v40: optional
    unsigned char *at = img + rva;
    if (memcmp(at, first5, 5) != 0) { Log("ach: %s bytes differ - not logged", what); return 0; }
    unsigned char *t = CaveOpen(at, 64);
    if (!t) return 0;
    unsigned char *p = t;
    *p++ = 0x51; *p++ = 0x52; *p++ = 0x41; *p++ = 0x50; *p++ = 0x41; *p++ = 0x51;   // push rcx/rdx/r8/r9
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xEC; *p++ = 0x28;                             // sub rsp,28h
    *p++ = 0xB9; *(int *)p = which; p += 4;                                         // mov ecx,which (rdx/r8/r9 as called)
    *p++ = 0x48; *p++ = 0xB8; *(unsigned long long *)p = (unsigned long long)(ULONG_PTR)AchLogCall; p += 8;
    *p++ = 0xFF; *p++ = 0xD0;                                                       // call rax
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xC4; *p++ = 0x28;                             // add rsp,28h
    *p++ = 0x41; *p++ = 0x59; *p++ = 0x41; *p++ = 0x58; *p++ = 0x5A; *p++ = 0x59;   // pop r9/r8/rdx/rcx
    memcpy(p, first5, 5); p += 5;                                                   // original first instruction
    *p++ = 0xFF; *p++ = 0x25; *(int *)p = 0; p += 4;                                // jmp [rip+0]
    *(unsigned long long *)p = (unsigned long long)(ULONG_PTR)(at + 5); p += 8;
    CaveClose(t, p);
    return WriteJump(at, t, 5, "ach (log)");
}
static void InstallAchLogs(unsigned char *img)
{
    static const unsigned char unl[5] = { 0x48, 0x89, 0x5C, 0x24, 0x18 }, prg[5] = { 0x48, 0x89, 0x74, 0x24, 0x18 },
                               inc[5] = { 0x48, 0x89, 0x5C, 0x24, 0x10 }, sst[5] = { 0x48, 0x89, 0x5C, 0x24, 0x10 },
                               req[5] = { 0x48, 0x89, 0x5C, 0x24, 0x08 };
    int k = InstallAchLog(img, RVA_ACH_UNLOCK, 0, unl, "unlock") + InstallAchLog(img, RVA_ACH_PROGRESS, 1, prg, "progress")
          + InstallAchLog(img, RVA_ACH_INCSTAT, 2, inc, "increment") + InstallAchLog(img, RVA_ACH_SETSTAT, 3, sst, "stat")
          + InstallAchLog(img, RVA_ACH_REQUEST, 4, req, "request");
    Log("ach: %d of 5 achievement calls logged", k);
}

// v37: saves made during a co-op session. The netman writes an "AVATARS" chunk into every save made in a network
// game: (player number, avatar object, net handle) for each remote player's avatar. Its loader (RVA_FN_AVATARSLOAD,
// 0x4AB0E0 in 1.1.7314) then rebuilds that list and sets netman+0x248, so the next synch REUSES the saved avatars
// (Net_CreatePlayerAvatar 0x4A8F50) instead of making new ones; and on the copy whose player number has a record it
// makes that avatar the player and turns the old player object into the other player's avatar (runs rl2, cs1: the
// client became object 2568, an avatar body without Garrett's scripts, and saw the host as object 1, a dark block,
// with no ghost updates either way). The mod is built on both players starting as a copy of the host's Garrett
// (object 1) with fresh avatars from the synch, as from a save made in single player. So the chunk is read and left
// out: the loader does only what it does for a save without the chunk (it clears one netman global first), and the
// saved avatar objects, now nobody's, are destroyed once the mission runs (StaleAvatarsRemove), on both copies alike.
// The tag, its version, that global and the id remap are taken from the loader's own code (same layout in 1.1.7314
// and 6B1C7F6F; checked before the hook goes in).
static void *g_avTag, *g_avVer; static volatile int *g_avReset; static int (*g_objRemap)(int);
static int g_staleAv[8], g_nStaleAv;
static int __cdecl AvatarsLoadSkip(void *net, void **stream, int p3)
{
    (void)net; (void)p3;
    g_nStaleAv = 0; g_staleAvPending = 0;
    int opened = 0; void **vt = NULL;
    __try {
        *g_avReset = 0;
        typedef int (*OpenFn)(void *, void *, void *); typedef int (*MoreFn)(void *);
        typedef int (*ReadFn)(void *, void *, int); typedef int (*CloseFn)(void *);
        vt = *(void ***)stream;
        unsigned long long ver = *(unsigned long long *)g_avVer;
        if (((OpenFn)vt[0x28 / 8])(stream, g_avTag, &ver) < 0) return 1;   // no chunk: a save made outside co-op
        opened = 1;
        for (int n = 0; n < 64 && ((MoreFn)vt[0x60 / 8])(stream); n++) {
            int rec[3] = { 0, 0, 0 };
            for (int k = 0; k < 3; k++) ((ReadFn)vt[0x68 / 8])(stream, &rec[k], 4);
            int obj = g_objRemap(rec[1]);
            Log("avatars: the save holds player %d's avatar %d (saved as %d) - left out", rec[0], obj, rec[1]);
            if (obj > 1 && g_nStaleAv < 8) g_staleAv[g_nStaleAv++] = obj;
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("avatars: reading the save's AVATARS chunk faulted"); }
    if (opened) {   // closed whatever happened: the chunks after it are read from the same file
        typedef int (*CloseFn2)(void *);
        __try { ((CloseFn2)vt[0x30 / 8])(stream); } __except (EXCEPTION_EXECUTE_HANDLER) { Log("avatars: closing the chunk faulted"); }
    }
    if (g_nStaleAv) g_staleAvPending = 1;
    return 1;   // the original never runs
}
static void StaleAvatarsRemove(void)   // game thread, once the loaded mission runs
{
    g_staleAvPending = 0;
    int plr = *(volatile int *)(g_img + RVA_PLAYER_OBJ), k = 0;
    void **os = NULL;
    __try {
        os = ServiceIface(RVA_IID_OBJSYS);
        for (int i = 0; os && i < g_nStaleAv; i++) {
            if (g_staleAv[i] == plr) { Log("avatars: %d is our player now - kept", g_staleAv[i]); continue; }
            (*(int (***)(void *, int))os)[0x30 / 8](os, g_staleAv[i]); k++;
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("avatars: removing the save's avatars faulted"); }
    QuestRelease(os);
    Log("avatars: %d avatar(s) the save brought removed (player %d)", k, plr);
    g_nStaleAv = 0;
}
static int RipTarget(unsigned char *at, const char *op, int oplen, unsigned char **out)   // op + rel32 within 0x200 bytes
{
    for (int i = 0; i < 0x200 - oplen - 4; i++)
        if (memcmp(at + i, op, oplen) == 0) { *out = at + i + oplen + 4 + *(int *)(at + i + oplen); return i; }
    return -1;
}
static void InstallAvatarsSkip(unsigned char *img)
{
    static const unsigned char START[7] = { 0x48, 0x8B, 0xC4, 0x48, 0x89, 0x58, 0x08 };   // mov rax,rsp / mov [rax+8],rbx
    unsigned char *fn = img + RVA_FN_AVATARSLOAD, *reset = NULL, *ver = NULL, *tag = NULL, *remap = NULL;
    int ok = 0;
    __try {
        int r = RipTarget(fn, "\x44\x89\x35", 3, &reset);               // mov [rip+x],r14d (cleared first)
        int v = RipTarget(fn, "\x48\x8B\x05", 3, &ver);                 // mov rax,[rip+x] (the chunk version)
        int t = RipTarget(fn, "\x48\x8D\x15", 3, &tag);                 // lea rdx,[rip+x] (the tag), then call [rax+28h]
        int c = RipTarget(fn, "\xFF\x50\x68\x8B\x4E\x10\xE8", 7, &remap); // read, mov ecx,[rsi+10h], call remap
        ok = r >= 0 && v > r && t > v && c > t && memcmp(fn + t + 7, "\x49\x8B\xCC\xFF\x50\x28", 6) == 0
             && memcmp(tag, "AVATARS", 8) == 0;
    } __except (EXCEPTION_EXECUTE_HANDLER) { ok = 0; }
    if (!ok) { Log("avatars: the AVATARS loader isn't as expected - co-op saves keep their avatars (not installed)"); return; }
    g_avReset = (volatile int *)reset; g_avVer = ver; g_avTag = tag; g_objRemap = (int (*)(int))remap;
    if (EntryDetourLen(fn, START, 7, (void *)AvatarsLoadSkip, 0, 3, "avatars"))
        Log("avatars: the AVATARS loader replaced (saves made in co-op load like single-player ones)");
}

static int InstallEndMissionGate(unsigned char *img)
{
    unsigned char *at = img + RVA_END_MISSION;
    if (memcmp(at, ENDM_BYTES, sizeof ENDM_BYTES) != 0) { Log("ERROR death: EndMission bytes differ - gate not installed"); return 0; }
    unsigned char *t = CaveOpen(at, 80);
    if (!t) return 0;
    unsigned char *p = t;
    *p++ = 0x51; *p++ = 0x52; *p++ = 0x41; *p++ = 0x50; *p++ = 0x41; *p++ = 0x51;   // push rcx/rdx/r8/r9
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xEC; *p++ = 0x28;                             // sub rsp,28h
    *p++ = 0x48; *p++ = 0x8B; *p++ = 0x4C; *p++ = 0x24; *p++ = 0x48;                // mov rcx,[rsp+48h] (return address)
    *p++ = 0x48; *p++ = 0xB8; *(unsigned long long *)p = (unsigned long long)(ULONG_PTR)EndMissionAllowed; p += 8;
    *p++ = 0xFF; *p++ = 0xD0;                                                       // call rax
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xC4; *p++ = 0x28;                             // add rsp,28h
    *p++ = 0x41; *p++ = 0x59; *p++ = 0x41; *p++ = 0x58; *p++ = 0x5A; *p++ = 0x59;   // pop r9/r8/rdx/rcx
    *p++ = 0x85; *p++ = 0xC0;                                                       // test eax,eax
    *p++ = 0x74; *p++ = (unsigned char)(sizeof ENDM_BYTES + 14);                    // jz refuse
    memcpy(p, ENDM_BYTES, sizeof ENDM_BYTES); p += sizeof ENDM_BYTES;               // original 6 bytes
    *p++ = 0xFF; *p++ = 0x25; *(int *)p = 0; p += 4;                                // jmp [rip+0]
    *(unsigned long long *)p = (unsigned long long)(ULONG_PTR)(at + sizeof ENDM_BYTES); p += 8;
    *p++ = 0xC3;                                                                    // refuse: ret
    CaveClose(t, p);
    if (!WriteJump(at, t, sizeof ENDM_BYTES, "death (EndMission gate)")) return 0;
    Log("death: EndMission gate installed at %p (trampoline %p)", at, t);
    return 1;
}

// --- a dead player's avatar lies down (v8) -----------------------------------------------------------
// The ghost code picks the remote player's motion from its player mode (FUN_140193AF0(ghost, motionDone)
// returns motion tags); mode 7 (dead) falls through to "stand", so a dead player stood on the other
// machine. Hook: for a player ghost in mode 7 return "crumple, die" once (the humanoid death fall), then no new
// motion, so the body keeps the last frame. Any other mode runs the original (which also clears our mark).
static const unsigned char GTAGS_BYTES[7] = { 0x40, 0x53, 0x55, 0x56, 0x57, 0x41, 0x56 };   // push rbx/rbp/rsi/rdi/r14
// "crumple" alone, "die" and "die, direction 0" match nothing for a humanoid (it keeps standing);
// "crumple, die" is the death fall (run db2, 9 December 2026)
static const char g_deadTags[] = "crumple, die";
static volatile unsigned long g_crumples;

// v16: the same for the host's knocked-out and dead guards on the client. For an AI ghost the original picks
// "stand" whenever the body is not moving, so a body that was carried and put down stood up on the client
// (runs cb12/cb13: the guard dropped at the client's feet was upright). The host's mission script lists the
// bodies (AI mode Dead; tfcoop_bodies on the client) and the client's asks for the fall again whenever a body
// leaves someone's hands (tfcoop_bodyfall).
static volatile int g_bodies[128], g_bodyN, g_bodyFall[16];
static int IsBody(int o) { for (int i = 0; i < g_bodyN && i < 128; i++) if (g_bodies[i] == o) return 1; return 0; }
static void __cdecl CmdBodies(const char *arg)   // mission script (client, from the host): the AIs that are knocked out or dead
{
    int n = 0, changed = 0; const char *p = arg ? arg : "";
    while (*p && n < 128) {
        while (*p == ' ') p++;
        if (!*p) break;
        int o = atoi(p);
        if (n >= g_bodyN || g_bodies[n] != o) changed = 1;
        g_bodies[n++] = o;
        while (*p && *p != ' ') p++;
    }
    if (n != g_bodyN) changed = 1;
    g_bodyN = n;
    if (changed) Log("body: %d knocked-out or dead AIs lie still on this copy", n);
}
static void __cdecl CmdBodyFall(const char *arg)   // mission script: this body left someone's hands - fall again
{
    int o = arg ? atoi(arg) : 0;
    if (!o) return;
    for (int i = 0; i < 16; i++) if (!g_bodyFall[i] || g_bodyFall[i] == o) { g_bodyFall[i] = o; return; }
}

// Avatar motions. Each other player's avatar (a player ghost) has its own state here (4-player phase 1, 15 December
// 2026: one global state was for the one partner). The mission script names the avatar first in every command:
//   tfcoop_avtags <avatar> once|hold|off <tags>, seq <once>|<then held>, then <held>
//     v17: once = until the motion ends (the game picks again then), hold = played again each time it ends;
//     v31: seq plays A once, then holds B (the bow: the draw, then the aim); then changes what is held after it (or,
//     once B is held, switches to it at once): the aim follows the other player's view while they hold the draw.
//   tfcoop_avstyle <avatar> carry|bow|off   v31: how it stands and walks while it carries a body or holds a bow: the
//     game's "stand" and "locomote" picks become our motions (make_poses.py: tfccstnd / tfccwalk, tfcbstnd / tfcbwalk);
//     crouching, jumping and leaning keep the game's own.
//   tfcoop_climbto <avatar> <x> <y> [rope] | <avatar> -   v30: what it climbs (see ClimbFace)
//   tfcoop_avforget <avatar>   the player left: the slot is free again
// The ghost tag picker (GhostTagsHook) looks each player ghost up by its object. Script commands and the picker both
// run on the game thread.
#define AVM_MAX 8   // 3 other players, plus old avatars of players who joined again
typedef struct {
    int av;                       // the avatar object (0 = a free slot)
    char tags[128], next[128];    // what plays; what is held after it (seq)
    int fresh, hold, once, kick;  // a new motion to start; held; played once (kept until it ends); ask the game afresh
    int style;                    // 0 none, 1 carry, 2 bow
    const char *styleCur;         // the style's motion playing now (NULL: the game's, or climbing)
    int climbOn, climbRope;       // facing a climbable (v30); it is a rope or a vine (v36: the rope motions)
    float climbX, climbY;
    const char *climbLast, *swimLast;           // the climb / swim pose playing now (NULL outside the mode)
    ULONGLONG climbMove, swimMove, styleMove;   // when the game last said "locomote" to each picker
    unsigned char prevMode;                     // the ghost's player mode the last time (v36)
    ULONGLONG seen;                             // review 2: last asked for (a full table gives the stalest slot away)
} AvSt;
static AvSt g_avm[AVM_MAX];
static volatile unsigned long g_avPlayed, g_avmFull;

static AvSt *AvStFor(int av, int make)
{
    if (av <= 0) return NULL;
    AvSt *freeSlot = NULL, *stale = NULL;
    ULONGLONG now = GetTickCount64();
    for (int i = 0; i < AVM_MAX; i++) {
        if (g_avm[i].av == av) { g_avm[i].seen = now; return &g_avm[i]; }
        if (!g_avm[i].av && !freeSlot) freeSlot = &g_avm[i];
        if (g_avm[i].av && now - g_avm[i].seen > 5000 && (!stale || g_avm[i].seen < stale->seen)) stale = &g_avm[i];
    }
    if (!make) return NULL;
    // review 2: a player who joined again leaves their old avatar's slot behind (its ghost asks for it until the game
    // drops it, up to ~50 s): with no free slot, the one nobody asked for longest (5 s or more) is reused
    if (!freeSlot && stale) { Log("avatar: motion slot of avatar %d (unused %llu s) goes to avatar %d", stale->av, (now - stale->seen) / 1000, av); freeSlot = stale; }
    if (!freeSlot) { if (++g_avmFull <= 5) Log("ERROR avatar: motion table full (%d avatars) - avatar %d plays the game's own motions", AVM_MAX, av); return NULL; }
    memset(freeSlot, 0, sizeof *freeSlot);
    freeSlot->av = av; freeSlot->seen = now;
    return freeSlot;
}
// "<avatar> <rest>": that avatar's slot (made if new), *rest = the rest of the line; NULL without an avatar number
static AvSt *AvStArg(const char *arg, const char **rest, const char *cmd)
{
    const char *p = arg ? arg : "";
    while (*p == ' ') p++;
    int av = atoi(p);
    if (av <= 0) { Log("ERROR %s: no avatar object first ('%s')", cmd, arg ? arg : ""); return NULL; }
    while (*p && *p != ' ') p++;
    while (*p == ' ') p++;
    *rest = p;
    return AvStFor(av, 1);
}

static void __cdecl CmdAvTags(const char *arg)
{
    const char *p;
    AvSt *m = AvStArg(arg, &p, "tfcoop_avtags");
    if (!m) return;
    int hold = !strncmp(p, "hold", 4), off = !strncmp(p, "off", 3), seq = !strncmp(p, "seq", 3), then = !strncmp(p, "then", 4);
    while (*p && *p != ' ') p++;
    while (*p == ' ') p++;
    if (off || !*p) {
        if (m->tags[0]) m->kick = 1;   // v31: the game's own pick (or the style's) at once, not when the held motion ends
        m->hold = 0; m->fresh = 0; m->once = 0; m->tags[0] = 0; m->next[0] = 0; Log("avatar: %d motion test off", m->av); return;
    }
    if (then) {
        if (m->next[0]) { strncpy_s(m->next, sizeof m->next, p, _TRUNCATE); return; }   // a seq queued or still in its first part
        if (!m->hold || !strcmp(m->tags, p)) return;   // nothing held (it was let go), or no change
        strncpy_s(m->tags, sizeof m->tags, p, _TRUNCATE); m->fresh = 1;
        return;
    }
    m->next[0] = 0;
    if (seq) {
        const char *bar = strchr(p, '|');
        if (!bar) { Log("avatar: seq without '|': '%s'", p); return; }
        size_t n = (size_t)(bar - p); if (n > sizeof m->tags - 1) n = sizeof m->tags - 1;
        memcpy(m->tags, p, n); m->tags[n] = 0;
        strncpy_s(m->next, sizeof m->next, bar + 1, _TRUNCATE);
        m->hold = 0; m->fresh = 1;
        Log("avatar: %d next motion '%s', then '%s' held", m->av, m->tags, m->next);
        return;
    }
    strncpy_s(m->tags, sizeof m->tags, p, _TRUNCATE);
    m->hold = hold; m->fresh = 1;
    Log("avatar: %d next motion '%s' (%s)", m->av, m->tags, hold ? "held" : "once");
}

static void __cdecl CmdAvStyle(const char *arg)
{
    const char *p;
    AvSt *m = AvStArg(arg, &p, "tfcoop_avstyle");
    if (!m) return;
    int st = !strncmp(p, "carry", 5) ? 1 : !strncmp(p, "bow", 3) ? 2 : 0;
    if (st != m->style) { m->style = st; m->kick = 1; Log("avatar: %d style %s", m->av, st == 1 ? "carry" : st == 2 ? "bow" : "off"); }
}

static void __cdecl CmdAvForget(const char *arg)
{
    AvSt *m = AvStFor(arg ? atoi(arg) : 0, 0);
    if (!m) return;
    Log("avatar: %d forgotten (its player left)", m->av);
    memset(m, 0, sizeof *m);
}

// v17: where an object attached to a creature joint sits. The CreatureAttachment relation ([0x1507D80],
// set up in 0x40A50) keeps per link {int joint; short; ushort flags; float rot[9] at +8; float pos[3] at +0x2C;
// int at +0x38}; the per-frame placement (0x3FAE0) composes the joint's transform with rot/pos, but the
// script sdesc only shows Joint, Rot Mode and Is Weapon?. We write rot/pos into the relation's data
// (IRelation vt+0x68 GetData(link)) directly.
static void __cdecl CmdAttachXf(const char *arg)
{
    int link = 0; float v[6] = { 0 };
    if (!arg || sscanf_s(arg, "%d %f %f %f %f %f %f", &link, &v[0], &v[1], &v[2], &v[3], &v[4], &v[5]) < 4) { Log("attach: bad arguments '%s'", arg ? arg : ""); return; }
    if (!RVA_CREATURE_ATTACH_REL) { Log("attach: not found in this game version - link %d left as it is", link); return; }   // v40: optional
    __try {
        void **rel = *(void ***)(g_img + RVA_CREATURE_ATTACH_REL);
        if (!rel) { Log("attach: no CreatureAttachment relation"); return; }
        typedef unsigned char *(*GetDataFn)(void *, int);
        unsigned char *d = ((GetDataFn)((*(void ***)rel)[0x68 / 8]))(rel, link);
        if (!d) { Log("attach: link %d has no data", link); return; }
        const double k = 3.14159265358979 / 180.0;
        double ch = cos(v[3] * k), sh = sin(v[3] * k), cp = cos(v[4] * k), sp = sin(v[4] * k), cb = cos(v[5] * k), sb = sin(v[5] * k);
        // R = Rz(heading) * Ry(pitch) * Rx(bank), stored as three column vectors (x, y, z axes)
        float *m = (float *)(d + 8), *t = (float *)(d + 0x2C);
        m[0] = (float)(ch * cp);                    m[1] = (float)(sh * cp);                    m[2] = (float)(-sp);
        m[3] = (float)(ch * sp * sb - sh * cb);     m[4] = (float)(sh * sp * sb + ch * cb);     m[5] = (float)(cp * sb);
        m[6] = (float)(ch * sp * cb + sh * sb);     m[7] = (float)(sh * sp * cb - ch * sb);     m[8] = (float)(cp * cb);
        t[0] = v[0]; t[1] = v[1]; t[2] = v[2];
        Log("attach: link %d joint %d flags %04X at %.2f %.2f %.2f, turned %.0f %.0f %.0f", link, *(int *)d, *(unsigned short *)(d + 6), v[0], v[1], v[2], v[3], v[4], v[5]);
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("attach: link %d - exception", link); }
}

// v17: pose a creature that has no AI and no ghost (the stand-in for a body the partner carries). Puppet.PlayMotion
// does nothing on such a creature. The ghost code's way instead (GhostProcessRemote 0x193F10): a motion
// coordinator from 0x51E40(3) bound to the creature (vt+0x18), the creature put in mode 3 (0x40410), then the
// play function 0x193650(ghost, tags), which only reads the coordinator at ghost+0x70 on the tags path.
typedef struct { int obj; void *cr; unsigned char *rec; } PoseRec;
static PoseRec g_pose[16];
static int AvMotReady(void);
static void __cdecl CmdPose(const char *arg)
{
    int obj = 0, n = 0;
    if (!arg || sscanf_s(arg, "%d %n", &obj, &n) < 1 || obj <= 0 || !arg[n]) { Log("pose: bad arguments '%s'", arg ? arg : ""); return; }
    const char *tags = arg + n;
    if (!RVA_CREATURE_MGR || !RVA_NEW_COORD || !RVA_CREATURE_MODE || !RVA_GHOST_PLAY || !OFF_CRMGR_INDEX || !OFF_CRMGR_LIST || !OFF_CRMGR_COUNT
        || !OFF_GHOST_COORD || !OFF_GHOST_MOTION || !OFF_GHOST_SIZE) { Log("pose: not found in this game version - %d keeps its pose", obj); return; }   // v40: optional
    // v40 (audit 1.10): manager +0x168 maps object id -> creature index (per object; the game reads it unchecked, so
    // only an id below 0x10000 here), +0x148 the creatures, +0x150 their count
    if (obj >= 0x10000) { Log("ERROR pose: object id %d out of range", obj); return; }
    AvMotReady();   // v31: the carried body's pose (tfccbody) is ours
    __try {
        unsigned char *mgr = *(unsigned char **)(g_img + RVA_CREATURE_MGR);
        if (!mgr || !*(int **)(mgr + OFF_CRMGR_INDEX) || !*(unsigned char ***)(mgr + OFF_CRMGR_LIST)) { Log("ERROR pose: no creature manager"); return; }
        int idx = (*(int **)(mgr + OFF_CRMGR_INDEX))[obj];
        if (idx < 1) { Log("pose: %d is not a creature", obj); return; }
        if (idx >= *(int *)(mgr + OFF_CRMGR_COUNT)) { Log("ERROR pose: %d has creature index %d of %d", obj, idx, *(int *)(mgr + OFF_CRMGR_COUNT)); return; }
        unsigned char *entry = (*(unsigned char ***)(mgr + OFF_CRMGR_LIST))[idx];
        void *cr = entry ? *(void **)(entry + 8) : NULL;
        if (!cr) { Log("pose: %d has no creature", obj); return; }
        PoseRec *r = NULL;
        for (int i = 0; i < 16; i++) if (g_pose[i].obj == obj) r = &g_pose[i];
        if (!r) for (int i = 0; i < 16; i++) if (!g_pose[i].obj || !g_pose[i].rec) { r = &g_pose[i]; break; }
        if (!r) r = &g_pose[0];
        // a fresh coordinator every time: a new stand-in can get both the id and the memory of a destroyed one, and the
        // old coordinator then posed nothing (run cb22: the second stand-in stayed in its default pose, upside down)
        {
            typedef void **(*NewCoordFn)(int);
            void **coord = ((NewCoordFn)(g_img + RVA_NEW_COORD))(3);
            if (!coord) { Log("pose: no coordinator"); return; }
            typedef void (*BindFn)(void *, void *);
            ((BindFn)((*(void ***)coord)[0x18 / 8]))(coord, cr);
            typedef unsigned long long (*ModeFn)(int, int);
            ((ModeFn)(g_img + RVA_CREATURE_MODE))(obj, 3);
            if (!r->rec) r->rec = (unsigned char *)calloc(1, OFF_GHOST_SIZE);   // v41: a ghost record's size, from GhostAddRemote
            else memset(r->rec, 0, OFF_GHOST_SIZE);
            if (!r->rec) return;
            *(int *)r->rec = obj; *(short *)(r->rec + OFF_GHOST_MOTION) = -1;
            *(void ***)(r->rec + OFF_GHOST_COORD) = coord;
            r->obj = obj; r->cr = cr;
        }
        typedef void (*PlayFn)(void *, const char *);
        ((PlayFn)(g_img + RVA_GHOST_PLAY))(r->rec, tags);
        Log("pose: %d plays '%s'", obj, tags);
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("ERROR pose: %d - exception", obj); }
}

// --- v30: the partner's avatar climbs (analysis/climbing.md); v31: carries bodies and holds the bow -----------------
// Thief's motion database has no climbing motion for humans, so a climbing partner (player mode 3) stood upright
// in the air or walked in it. tfcoop.kpf carries two motions (make_climb.py: motions/tfcclimb = hand over hand,
// tfcchold = hanging on). They are added to the LOADED database here, with the engine's own builder calls, so no
// motiondb.bin is replaced (T1 Fixed ships its own): RegisterTag TfcClimb / TfcHang, AddSchema for every actor;
// the motion set loads motions/<name>.mi by itself when a schema names a motion it doesn't know. GhostTagsHook then
// asks for "tfcclimb" (moving) or "tfchang" (still) for a climbing player ghost. Only the hook asks for these tags,
// so no AI can pick them.
// Tag ids (run cl2, 14 December 2026: the schemas went in but never matched): AddSchema is the EDITOR's build path
// and files a schema under the database's own tag numbers; loading remaps the trees to the ids of the game's global
// tag registry (0x4845F0 GetOrCreate(name, 1), id at +0x18), which requests use. So our name-map entries get the
// registry ids before AddSchema, the tag info array grows past them (AddSchema reads a weight by id), and the tag
// database's table of action tags (flag 1, like Stand / Locomote) is rebuilt with its own function (vt+0x38).
typedef struct { char name[16]; int value; } MotTag;                     // 0x14
typedef struct { char name[16]; unsigned char info[0x18]; } MotRef;       // 0x28: info as the motion set caches it
typedef struct {
    unsigned char pad0[0x10];
    int byName;            // +0x10: the schema's archetype given by name (+0x14), else id (+0x24)
    char archName[16];     // +0x14
    int archId;            // +0x24
    int actor;             // +0x28: 0 = humans (checked against the actor count at db +0xA4)
    int nTags;             // +0x2C
    MotTag *tags;          // +0x30
    int nMotions;          // +0x38
    int pad3C;
    MotRef *motions;       // +0x40
    float timeWarp, duration, stretch, distance;   // +0x48..+0x54 (0 = the motion's own)
} MotSchemaDesc;
typedef char MotSchemaDesc_layout[(offsetof(MotSchemaDesc, motions) == 0x40 && offsetof(MotSchemaDesc, tags) == 0x30 && offsetof(MotSchemaDesc, distance) == 0x54) ? 1 : -1];

// the first bytes of the four functions called through the vtables (same in builds 6B10AA78 and 6B1C7F6F; the
// GetTagId check stops before its first call)
static const unsigned char MOT_CHK_TAGID[] = { 0x40, 0x53, 0x48, 0x83, 0xEC, 0x40, 0x49, 0x8B, 0xD8, 0x48, 0x83, 0xC1, 0x58, 0x4C, 0x8B, 0xC2, 0x48, 0x8D, 0x54, 0x24, 0x20 };
static const unsigned char MOT_CHK_REGTAG[] = { 0x48, 0x89, 0x5C, 0x24, 0x08, 0x48, 0x89, 0x6C, 0x24, 0x10, 0x48, 0x89, 0x74, 0x24, 0x18, 0x57, 0x48, 0x83, 0xEC, 0x40, 0x49, 0x8B, 0xE8, 0x48 };
static const unsigned char MOT_CHK_ADDSCH[] = { 0x48, 0x8B, 0xC4, 0x48, 0x89, 0x58, 0x20, 0x48, 0x89, 0x48, 0x08, 0x55, 0x56, 0x57, 0x41, 0x54, 0x41, 0x55, 0x41, 0x56, 0x41, 0x57, 0x48, 0x8D, 0x68, 0xA1, 0x48, 0x81, 0xEC, 0xA0, 0x00, 0x00 };
static const unsigned char MOT_CHK_ADDINFO[] = { 0x48, 0x89, 0x5C, 0x24, 0x08, 0x57, 0x48, 0x83, 0xEC, 0x20, 0x48, 0x8D, 0x59, 0x18, 0x48, 0x8B };
static const unsigned char MOT_CHK_REBITS[] = { 0x48, 0x89, 0x5C, 0x24, 0x10, 0x48, 0x89, 0x6C, 0x24, 0x18, 0x48, 0x89, 0x74, 0x24, 0x20, 0x57, 0x41, 0x54, 0x41, 0x55, 0x41, 0x56, 0x41, 0x57, 0x48, 0x83, 0xEC, 0x30, 0x4C, 0x63, 0x61, 0x20 };
static const unsigned char MOT_CHK_GETADD[] = { 0x48, 0x8B, 0xC4, 0x48, 0x89, 0x58, 0x18, 0x55, 0x56, 0x57, 0x41, 0x54, 0x41, 0x55, 0x41, 0x56, 0x41, 0x57, 0x48, 0x8D, 0xA8, 0xF8, 0xFE, 0xFF };

// Our motions (make_climb.py, make_poses.py): tag the hook (or a script) asks for -> motion file, frames. A tag is
// asked for by nothing else, so no AI can pick these. Every name fits 15 characters.
typedef struct { const char *tag; const char *motion; int frames; } AvMot;
static const AvMot g_avMots[] = {
    { "TfcClimb", "tfcclimb", 30 }, { "TfcHang", "tfcchold", 60 },          // climbing (v30): hand over hand, hanging on
    { "tfccbody", "tfccbody", 30 },                                         // v31: the carried body, folded over the shoulder
    { "tfccstnd", "tfccstnd", 60 }, { "tfccwalk", "tfccwalk", 31 },         // the carrier standing, walking
    { "tfcbstnd", "tfcbstnd", 60 }, { "tfcbwalk", "tfcbwalk", 31 },         // the bow at rest, upright at the side
    { "tfcbdraw", "tfcbdraw", 76 },                                         // the draw (the archers' own)
    { "tfcaim0", "tfcaim0", 10 }, { "tfcaim1", "tfcaim1", 10 }, { "tfcaim2", "tfcaim2", 10 }, { "tfcaim3", "tfcaim3", 10 },
    { "tfcaim4", "tfcaim4", 10 }, { "tfcaim5", "tfcaim5", 10 }, { "tfcaim6", "tfcaim6", 10 },   // aimed 60 deg down .. 60 up
    { "tfctread", "tfctread", 60 }, { "tfcswim", "tfcswim", 42 },           // v34: swimming: still (treading water), moving
    { "tfcpick", "tfcpick", 48 }, { "tfcpickl", "tfcpickl", 48 },           // v34: picking a lock: waist high (a door), low (a chest)
    { "tfcreach", "tfcreach", 27 }, { "tfcreachl", "tfcreachl", 36 },       // v34: using something: reach out, reach down
    { "tfcrope", "tfcrope", 36 }, { "tfcropeh", "tfcropeh", 60 },           // v36: on a rope: hand over hand, hanging on
};
#define AV_MOTS ((int)(sizeof g_avMots / sizeof g_avMots[0]))

static void *g_climbDb;          // the database our schemas went into
static int g_climbCount;         // its schema count right after (a reload starts lower)
static int g_climbState;         // 0 not tried, 1 in, -1 failed for good (logged once)
static double g_climbTried;

static int MotFnOk(void **vt, int slot, const unsigned char *want, size_t n, const char *what)
{
    const unsigned char *f = (const unsigned char *)vt[slot];
    if (f && memcmp(f, want, n) == 0) return 1;
    Log("climb: %s (vtable slot %d) isn't the expected code - partner climbing poses stay off", what, slot);
    return 0;
}

static void MotName(char out[16], const char *s) { memset(out, 0, 16); strncpy_s(out, 16, s, _TRUNCATE); }

// One schema per actor: a single tag -> one motion. Returns 1 when the database took them all.
static int MotAddOne(void *db, void **vt, const char *tag, const char *motion, int frames, int actors)
{
    MotTag t; MotRef m; MotSchemaDesc d;
    memset(&t, 0, sizeof t); memset(&m, 0, sizeof m); memset(&d, 0, sizeof d);
    MotName(t.name, tag); t.value = 0;
    MotName(m.name, motion);
    // the motion set's cached info: int type 0, ushort blend 500 ms, 3 floats of travel (none: the game moves the
    // avatar), float length in seconds
    *(unsigned short *)(m.info + 4) = 500;
    *(float *)(m.info + 0x14) = (float)frames / 30.0f;
    // added without an archetype; ClimbUseStandController then gives the records the controller of the humans'
    // "stand" schema (see there)
    d.byName = 0; d.archId = 0;
    d.nTags = 1; d.tags = &t;
    d.nMotions = 1; d.motions = &m;
    int before = *(int *)((unsigned char *)db + OFF_MDB_COUNT);
    for (int a = 0; a < actors; a++) {   // which actor the avatar's creature uses isn't known; only the hook asks for these tags
        d.actor = a;
        ((void (*)(void *, MotSchemaDesc *))vt[7])(db, &d);
    }
    int after = *(int *)((unsigned char *)db + OFF_MDB_COUNT);
    unsigned motionsNow = 0;
    void *set = *(void **)(g_img + RVA_MOTION_SET);
    if (set) motionsNow = *(unsigned *)((unsigned char *)set + OFF_MSET_INFOCOUNT);
    Log("climb: schema %s -> %s for %d actors: schemas %d -> %d, motions now %u", tag, motion, actors, before, after, motionsNow);
    if (after > before) {   // the record (0x30): flags, archetype, archetype object, index, warp, stretch, motions
        unsigned *r = (unsigned *)(*(unsigned char **)((unsigned char *)db + OFF_MDB_RECS) + (size_t)(after - 1) * 0x30);
        Log("climb: last record flags %X arch %d obj %d index %d motions %d", r[0], (int)r[1], (int)r[2], (int)r[3], (int)r[8]);
    }
    return after == before + actors;
}

// v30: our two climbing motions join the motion set at the end of its load, just before it sizes the motion player
// and hands out handles (0x56930): then the game registers them like its own motions. (Added later, the player's
// array is full - run cl13: 554 of 554.) The tags and schemas are added later, in AvMotReady.
static const unsigned char MOTSET_BUILDMAP_BYTES[6] = { 0x40, 0x53, 0x56, 0x57, 0x41, 0x54 };   // push rbx/rsi/rdi/r12
static volatile int g_climbMotionsIn;
static void __cdecl MotSetBuildHook(unsigned char *set)
{
    __try {
        if (!set || set != *(unsigned char **)(g_img + RVA_MOTION_SET)) return;
        void **vt = *(void ***)set;
        if (memcmp(vt[19], MOT_CHK_GETADD, sizeof MOT_CHK_GETADD) != 0) { Log("climb: GetOrAddMotion isn't the expected code - no climbing motions"); return; }
        for (int i = 0; i < AV_MOTS; i++) {
            char nm[16]; unsigned char info[0x18]; int num = -1;
            MotName(nm, g_avMots[i].motion);
            memset(info, 0, sizeof info);
            *(unsigned short *)(info + 4) = 500;
            *(float *)(info + 0x14) = (float)g_avMots[i].frames / 30.0f;
            int ok = ((int (*)(void *, const char *, void *, int *))vt[19])(set, nm, info, &num);
            unsigned char *e = num >= 0 ? *(unsigned char **)(set + OFF_MSET_MOTIONS) + (size_t)num * 0x80 : NULL;
            int data = ok && e && *(void **)(e + 0x68);
            float fr = data ? *(float *)(e + 8) : 0.0f;
            if (!data || (int)fr != g_avMots[i].frames)
                Log("avatar motions: %s joins the motion set as %d (%s, %.0f frames, the table says %d)", g_avMots[i].motion, num, data ? "data loaded" : "NO DATA", fr, g_avMots[i].frames);
        }
        Log("avatar motions: %d motions joined the motion set", AV_MOTS);
        g_climbMotionsIn = 1;
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("climb: adding the motions at load faulted"); }
}
static int AvMotSigs(void);
static void InstallClimbMotions(unsigned char *img)   // DllMain (v40): the motion set loads later, so the hook always sees it
{
    if (!AvMotSigs()) { Log("climb: the motion database isn't where expected in this game version - the partner's avatar keeps the game's motions"); return; }
    if (EntryDetourLen(img + RVA_MOTSET_BUILDMAP, MOTSET_BUILDMAP_BYTES, 6, (void *)MotSetBuildHook, 0, 0, "climb (motion set load)")) Log("climb: motion set hook in");
}

// A motion the player can run: what the motion set's loader does for each motion with data (0x56930): register its
// info with the motion player (handle = its place there), append the number to the set's handle list (+0x20,
// count +0x28), map number -> handle (+0x14, count +0x1c), then the per-motion setup. The player's array was sized
// at load to the motion count, and the motions named without data never took a place, so there is room.
static int ClimbMotionHandle(unsigned char *set, int m, int *handle)
{
    typedef int (*SizeFn)(void *, int);
    typedef int (*RegFn)(void *);
    typedef void (*SetupFn)(void *, int, int);
    int mapN = *(int *)(set + OFF_MSET_MAPCOUNT);
    if (m < mapN && (*(int **)(set + OFF_MSET_MAP))[m] >= 0) { *handle = (*(int **)(set + OFF_MSET_MAP))[m]; return 1; }   // known motion
    unsigned char *info = *(unsigned char **)(set + OFF_MSET_MOTIONS) + (size_t)m * 0x80;
    int used = *(int *)(g_img + RVA_MP_USED), cap = *(int *)(g_img + RVA_MP_CAP), hn = *(int *)(set + OFF_MSET_HCOUNT);
    if (!*(void **)(info + 0x68)) { Log("climb: motion %d has no data loaded", m); return 0; }
    if (used >= cap || used != hn) { Log("climb: motion player has %d of %d places, the set lists %d - no room", used, cap, hn); return 0; }
    if (m >= mapN) {
        if (!((SizeFn)(g_img + RVA_INTARRAY_SIZE))(set + OFF_MSET_MAP, m + 1)) return 0;
        for (int i = mapN; i <= m; i++) (*(int **)(set + OFF_MSET_MAP))[i] = -1;
        *(int *)(set + OFF_MSET_MAPCOUNT) = m + 1;
    }
    if (!((SizeFn)(g_img + RVA_INTARRAY_SIZE))(set + OFF_MSET_HANDLES, hn + 1)) return 0;
    int h = ((RegFn)(g_img + RVA_MP_REGISTER))(info);
    if (h != hn) { Log("climb: motion player gave handle %d, expected %d", h, hn); return 0; }
    (*(int **)(set + OFF_MSET_HANDLES))[hn] = m; *(int *)(set + OFF_MSET_HCOUNT) = hn + 1;
    (*(int **)(set + OFF_MSET_MAP))[m] = h;
    ((SetupFn)(g_img + RVA_MOTSET_SETUP))(set, h, m);
    Log("climb: motion %d -> player handle %d (player now %d of %d)", m, h, *(int *)(g_img + RVA_MP_USED), cap);
    *handle = h;
    return 1;
}

// The coordinator plays a schema with a "controller" (the code that runs the motion): flag bit 0 = the controller
// comes from the archetype object at record +8 (the file loader fills it in; AddSchema leaves 0), otherwise the
// default one, which can't play a human motion (runs cl3/cl4: matched, but no plan). The humans' "stand" controller
// built a plan but kept the idle (runs cl6-cl8, also with existing motions). Our records copy flag bit 0, archetype
// and archetype object from a schema whose motion is seen to play through on the avatar: the hit flinch
// ("receivewound"), else the death fall ("crumple, die").
static int ClimbUseController(void *db, int first, int last)
{
    typedef unsigned char *(*TagTypeFn)(const char *, int);
    typedef int (*MatchFn)(void *, int, void *, void **, int);
    static const char *const sets[3][2] = { { "receivewound", NULL }, { "crumple", "die" }, { "stand", NULL } };
    unsigned *use = NULL; int pick = -1;
    for (int k = 0; k < 3; k++) {
        int e[8] = { 0 }, n = 0;
        for (int j = 0; j < 2 && sets[k][j]; j++) {
            unsigned char *rec = ((TagTypeFn)(g_img + RVA_TAG_TYPE))(sets[k][j], 1);
            e[n * 4] = rec ? *(int *)(rec + 0x18) : -1; n++;
        }
        struct { int *p; int n; int pad; } in = { e, n, 0 };
        unsigned *st = NULL;
        int ok = ((MatchFn)(*(void ***)db)[1])(db, 0, &in, (void **)&st, 0);
        Log("climb: controller candidate '%s%s%s': match %d schema %d flags %X archetype %d object %d", sets[k][0], sets[k][1] ? ", " : "",
            sets[k][1] ? sets[k][1] : "", ok, st ? (int)st[3] : -1, st ? st[0] : 0, st ? (int)st[1] : 0, st ? (int)st[2] : 0);
        if (ok && st && (st[0] & 1) && !use) { use = st; pick = k; }
    }
    if (!use) { Log("climb: no human schema with a controller - partner climbing poses stay off"); return 0; }
    unsigned char *recs = *(unsigned char **)((unsigned char *)db + OFF_MDB_RECS);
    unsigned char *set = *(unsigned char **)(g_img + RVA_MOTION_SET);
    typedef int (*SizeFn)(void *, int);
    for (int i = first; i < last; i++) {
        unsigned *r = (unsigned *)(recs + (size_t)i * 0x30);
        r[0] |= 1; r[1] = use[1]; r[2] = use[2];
        // the record's second list: the motions' player handles (the file loader fills it, AddSchema doesn't; without
        // it the maneuver ended as soon as it began - run cl11)
        int *mot = *(int **)(r + 6), handle = -1;
        if (!mot || r[8] < 1 || !ClimbMotionHandle(set, mot[0], &handle)) return 0;
        if (!((SizeFn)(g_img + RVA_INTARRAY_SIZE))(r + 9, 1)) { Log("climb: no memory for a handle list"); return 0; }
        **(int **)(r + 9) = handle; r[11] = 1;
    }
    Log("climb: schemas %d-%d use the controller of '%s' (schema %d)", first, last - 1, sets[pick][0], (int)use[3]);
    return 1;
}

// Once after the setup: what the database answers for our tags (and "stand"), per actor, and what the motion set
// loaded for our motions. The request is the one the matcher reads: {entries (16 bytes: id, value, flags, 0), count}.
static void ClimbDiag(void *db)
{
    __try {
        void **vt = *(void ***)db;
        typedef unsigned char *(*TagTypeFn)(const char *, int);
        typedef int (*MatchFn)(void *, int, void *, void **, int);
        static const char *const names[3] = { "tfcclimb", "tfchang", "stand" };
        int actors = *(int *)((unsigned char *)db + OFF_MDB_ACTORS);
        for (int n = 0; n < 3; n++) {
            unsigned char *rec = ((TagTypeFn)(g_img + RVA_TAG_TYPE))(names[n], 1);
            int id = rec ? *(int *)(rec + 0x18) : -1;
            char line[400]; int at = 0;
            at += _snprintf_s(line + at, sizeof line - at, _TRUNCATE, "climb: match '%s' (id %d):", names[n], id);
            for (int a = 0; a < actors && a < 9; a++) {
                int e[4] = { id, 0, 0, 0 };
                struct { int *p; int n; int pad; } in = { e, 1, 0 };
                void *out = NULL;
                int ok = ((MatchFn)vt[1])(db, a, &in, &out, 0);
                int idx = -1;
                if (ok && out) idx = (int)(((unsigned char *)out - *(unsigned char **)((unsigned char *)db + OFF_MDB_RECS)) / 0x30);
                at += _snprintf_s(line + at, sizeof line - at, _TRUNCATE, " a%d=%s", a, ok ? (idx >= 0 ? "" : "?") : "-");
                if (ok) at += _snprintf_s(line + at, sizeof line - at, _TRUNCATE, "%d", idx);
            }
            Log("%s", line);
        }
        unsigned char *set = *(unsigned char **)(g_img + RVA_MOTION_SET);
        unsigned cnt = *(unsigned *)(set + OFF_MSET_INFOCOUNT);
        unsigned char *arr = *(unsigned char **)(set + OFF_MSET_MOTIONS);
        for (unsigned m = cnt >= 3 ? cnt - 3 : 0; m < cnt; m++) {
            unsigned char *e = arr + (size_t)m * 0x80;
            unsigned char *inf = *(unsigned char **)(set + OFF_MSET_INFO) + (size_t)m * 0x18;
            Log("climb: motion %u: loaded info type %d sig %X frames %.1f fps %d name '%.12s' | cached type %d blend %u len %.2f",
                m, *(int *)e, *(unsigned *)(e + 4), *(float *)(e + 8), *(int *)(e + 12), (const char *)(e + 0x14),
                *(int *)inf, *(unsigned short *)(inf + 4), *(float *)(inf + 0x14));
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("climb: diagnosis faulted"); }
}

// Called by GhostTagsHook for player ghosts (game thread): 1 when our schemas are in the database.
static int AvMotSigs(void)   // v40: the motion database addresses are optional (cosmetic): all found, or no avatar motions
{
    return RVA_MOTION_SET && RVA_MOTION_DB && RVA_TAG_TYPE && RVA_MP_REGISTER && RVA_MP_USED && RVA_MP_CAP
        && RVA_INTARRAY_SIZE && RVA_MOTSET_SETUP && RVA_MOTSET_BUILDMAP
        && OFF_MDB_NAMES && OFF_MDB_ACTBITS && OFF_MDB_RECS && OFF_MDB_COUNT && OFF_MDB_ACTORS && OFF_MDB_TAGDB   // v41: and their offsets
        && OFF_MSET_INFO && OFF_MSET_INFOCOUNT && OFF_MSET_MAP && OFF_MSET_MAPCOUNT && OFF_MSET_HANDLES && OFF_MSET_HCOUNT && OFF_MSET_MOTIONS;
}
static int AvMotReady(void)
{
    if (g_climbState < 0) return 0;
    if (!AvMotSigs()) { g_climbState = -1; return 0; }   // v40: optional addresses not found
    if (!g_climbMotionsIn) return 0;                     // our motions haven't joined the motion set (yet)
    void *db = NULL;
    __try { db = *(void **)(g_img + RVA_MOTION_DB); } __except (EXCEPTION_EXECUTE_HANDLER) { db = NULL; }
    if (!db) return 0;
    if (g_climbState == 1 && db == g_climbDb && *(int *)((unsigned char *)db + OFF_MDB_COUNT) >= g_climbCount) return 1;
    if (g_climbState == 1) Log("climb: the motion database was loaded again - adding the climbing motions again");
    g_climbState = 0;
    double now = (double)GetTickCount64();
    if (now - g_climbTried < 5000) return 0;   // a failed try isn't repeated every frame
    g_climbTried = now;
    int ok = 0;
    __try {
        void **vt = *(void ***)db;
        void *set = *(void **)(g_img + RVA_MOTION_SET);
        if (!set || !MotFnOk(vt, 2, MOT_CHK_TAGID, sizeof MOT_CHK_TAGID, "GetTagId") || !MotFnOk(vt, 6, MOT_CHK_REGTAG, sizeof MOT_CHK_REGTAG, "RegisterTag")
            || !MotFnOk(vt, 7, MOT_CHK_ADDSCH, sizeof MOT_CHK_ADDSCH, "AddSchema") || !MotFnOk(*(void ***)set, 19, MOT_CHK_GETADD, sizeof MOT_CHK_GETADD, "GetOrAddMotion")) {
            g_climbState = -1;
            return 0;
        }
        unsigned char *tagdb = *(unsigned char **)((unsigned char *)db + OFF_MDB_TAGDB);
        if (!tagdb || !MotFnOk(*(void ***)tagdb, 2, MOT_CHK_ADDINFO, sizeof MOT_CHK_ADDINFO, "AddTagInfo")
            || !MotFnOk(*(void ***)tagdb, 7, MOT_CHK_REBITS, sizeof MOT_CHK_REBITS, "RebuildActionTags")) { g_climbState = -1; return 0; }
        void **tvt = *(void ***)tagdb;
        int actors = *(int *)((unsigned char *)db + OFF_MDB_ACTORS);
        typedef int (*GetTagIdFn)(void *, const char *, int *);
        typedef void (*RegTagFn)(void *, const char *, void *);
        typedef int (*AddInfoFn)(void *, void *);
        typedef void (*RebitsFn)(void *, void *);
        typedef unsigned char *(*TagTypeFn)(const char *, int);
        {   // the info of a few tags, for the record: {int flag (1 = action tag), float weight}
            static const char *const look[] = { "Locomote", "Stand", "Direction" };
            int ntags = *(int *)(tagdb + 0x20);
            for (int i = 0; i < 3; i++) {
                char nm[16]; int k = -1; MotName(nm, look[i]);
                if (((GetTagIdFn)vt[2])(db, nm, &k) && k >= 0 && k < ntags) {
                    unsigned char *e = *(unsigned char **)(tagdb + 0x18) + (size_t)k * 8;
                    Log("climb: tag %s = %d, info %d / %.3f", look[i], k, *(int *)e, *(float *)(e + 4));
                }
            }
        }
        int raw[AV_MOTS], rt[AV_MOTS], need = 0;
        unsigned char act[8]; int one = 1; float w0 = 0.0f; memcpy(act, &one, 4); memcpy(act + 4, &w0, 4);   // as Stand / Locomote
        unsigned char *map = (unsigned char *)db + OFF_MDB_NAMES;   // the database's tag names: +4 first id, +8 entries, +0x10 count
        for (int i = 0; i < AV_MOTS; i++) {
            const char *tag = g_avMots[i].tag;
            char nm[16]; MotName(nm, tag); raw[i] = rt[i] = -1;
            ((RegTagFn)vt[6])(db, nm, act);
            ((GetTagIdFn)vt[2])(db, nm, &raw[i]);
            unsigned char *rec = ((TagTypeFn)(g_img + RVA_TAG_TYPE))(nm, 1);
            rt[i] = rec ? *(int *)(rec + 0x18) : -1;
            int base = *(int *)(map + 4), cnt = *(int *)(map + 0x10);
            unsigned char *entry = (raw[i] >= base && raw[i] - base < cnt) ? (*(unsigned char ***)(map + 8))[raw[i] - base] : NULL;
            if (!entry || _strnicmp((const char *)entry, tag, 15) != 0 || rt[i] < 0) {
                Log("climb: tag %s: name entry %p, registry id %d - partner climbing poses stay off", tag, entry, rt[i]);
                g_climbState = -1; return 0;
            }
            *(int *)(entry + 0x10) = rt[i];   // AddSchema reads the key's id here
            if (rt[i] + 1 > need) need = rt[i] + 1;
        }
        {   // AddSchema adds the key's weight from the tag info array BY ID: grow it past the registry ids
            int grew = 0;
            unsigned char none[8] = { 0 };
            while (*(int *)(tagdb + 0x20) < need && grew < 4096) { ((AddInfoFn)tvt[2])(tagdb, none); grew++; }
            if (*(int *)(tagdb + 0x20) < need) { Log("climb: tag info array stuck at %d (need %d)", *(int *)(tagdb + 0x20), need); g_climbState = -1; return 0; }
            // the table of action tags is built once at load and sized to the largest id: rebuild it with ours in
            ((RebitsFn)tvt[7])(tagdb, (unsigned char *)db + OFF_MDB_ACTBITS);
            Log("avatar motions: %d actors, %d schemas; %d tags (TfcClimb raw %d -> id %d, last raw %d -> id %d); tag info grown by %d",
                actors, *(int *)((unsigned char *)db + OFF_MDB_COUNT), AV_MOTS, raw[0], rt[0], raw[AV_MOTS - 1], rt[AV_MOTS - 1], grew);
        }
        if (actors < 1) { g_climbState = -1; return 0; }
        int first = *(int *)((unsigned char *)db + OFF_MDB_COUNT);
        ok = 1;
        for (int i = 0; i < AV_MOTS && ok; i++)
            ok = MotAddOne(db, vt, g_avMots[i].tag, g_avMots[i].motion, g_avMots[i].frames, actors);
        ok = ok && ClimbUseController(db, first, *(int *)((unsigned char *)db + OFF_MDB_COUNT));
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("climb: adding the climbing motions faulted - partner climbing poses stay off"); g_climbState = -1; return 0; }
    if (!ok) { g_climbState = -1; Log("climb: the database didn't take the climbing schemas - partner climbing poses stay off"); return 0; }
    g_climbDb = db; g_climbCount = *(int *)((unsigned char *)db + OFF_MDB_COUNT); g_climbState = 1;
    ClimbDiag(db);
    return 1;
}

// v30: a climbing partner's avatar faces what it climbs. The engine turns a player ghost to the partner's view, so
// looking round on a ladder turned the avatar away from it (hands-on run crh2). The mission script sends the
// nearest ladder or rope to each other player's avatar (tfcoop_climbto <avatar> x y, or <avatar> -); while the ghost is in climbing mode
// its headings are set toward it: a ghost state (received +0x0C, predicted +0x3C) has the heading as a 16-bit angle
// at +0x1C (0 = +x, counter-clockwise) and its turn rate at +0x1A (steering 0x1918D0). Set in GhostTagsHook (each
// frame, after the steering) and after every received heartbeat (GhostRecvWrap), so the view never shows through.
static void __cdecl CmdClimbTo(const char *arg)
{
    const char *p;
    AvSt *m = AvStArg(arg, &p, "tfcoop_climbto");
    if (!m) return;
    float x = 0, y = 0;
    if (sscanf_s(p, "%f %f", &x, &y) == 2) { m->climbX = x; m->climbY = y; m->climbOn = 1; m->climbRope = strstr(p, "rope") != NULL; }
    else { m->climbOn = 0; m->climbRope = 0; }
}
static void ClimbFace(unsigned char *g, AvSt *m)
{
    if (!m || !m->climbOn || g[OFF_GHOST_MODE] != 3 || !OFF_GSTATE_TURN || !OFF_GSTATE_HEAD) return;   // v41: optional offsets
    float *pp = (float *)(g + OFF_GHOST_PRED);
    float dx = m->climbX - pp[0], dy = m->climbY - pp[1];
    if (dx * dx + dy * dy < 0.0025f) return;   // right on the line: keep what it has
    unsigned short h = (unsigned short)(int)(atan2((double)dy, (double)dx) * (65536.0 / 6.283185307179586));
    unsigned char *ps = g + OFF_GHOST_PRED, *rs = g + OFF_GHOST_RECV;
    *(unsigned short *)(ps + OFF_GSTATE_HEAD) = h; *(short *)(ps + OFF_GSTATE_TURN) = 0;   // predicted
    *(unsigned short *)(rs + OFF_GSTATE_HEAD) = h; *(short *)(rs + OFF_GSTATE_TURN) = 0;   // received
}

typedef char *(*GhostTagsFn)(unsigned char *, int);
static GhostTagsFn g_ghostTagsOrig;   // the original picker (its first bytes in our trampoline, then a jump back)
static volatile unsigned long g_climbPoses;

static ULONG_PTR __cdecl GhostTagsHook(unsigned char *g, int motionDone)
{
    if ((*(unsigned *)(g + OFF_GHOST_TYPE) & 3) != 3) {   // an AI's ghost
        int o = *(int *)g;
        if (!g_bodyN || !IsBody(o)) return 0;
        for (int i = 0; i < 16; i++) if (g_bodyFall[i] == o) { g_bodyFall[i] = 0; g[OFF_GHOST_PICKED] = 0; }
        if (g[OFF_GHOST_PICKED] == 0x77) return 1;
        g[OFF_GHOST_PICKED] = 0x77;
        if (++g_crumples <= 40) Log("body: %d (knocked out or dead) plays '%s'", o, g_deadTags);
        return (ULONG_PTR)g_deadTags;
    }
    if (g[OFF_GHOST_MODE] != 7) {   // not a dead player ghost: the original, unless a motion test runs
        AvSt *m = AvStFor(*(int *)g, 1);   // this player's own state (4-player phase 1)
        if (!m) return 0;
        // v36 (review): leaving the water or a ladder / rope asks the game for a fresh pick at once (it asks for the same
        // "stand" / "locomote" there as on land, so the stroke or the climb went on for up to 2 s), and each of the two
        // pickers forgets its last pose outside its own mode (water -> ladder -> water kept the old pose)
        unsigned char mode = g[OFF_GHOST_MODE];
        if (mode != m->prevMode) { if (m->prevMode == 2 || m->prevMode == 3) m->kick = 1; m->prevMode = mode; }
        if (mode != 3) m->climbLast = NULL;
        if (mode != 2) m->swimLast = NULL;
        // v34: swimming or climbing, the water's / ladder's motions win over the script's (the sword's ready stance
        // would stand the swimmer upright); what the script holds comes back on land
        if ((mode == 2 || mode == 3) && AvMotReady()) { m->fresh = 0; m->once = 0; m->next[0] = 0; }
        else if (m->fresh) {
            m->fresh = 0;
            if (++g_avPlayed <= 200) Log("avatar: %d plays '%s' (motion done %d)", m->av, m->tags, motionDone);
            m->once = !m->hold;
            return (ULONG_PTR)m->tags;
        }
        if (m->once) {   // keep it until it ends (the original would cut it off with "stand" right away)
            if (!motionDone) return 1;
            m->once = 0;
            if (m->next[0]) {   // v31: seq: now the held part
                strncpy_s(m->tags, sizeof m->tags, m->next, _TRUNCATE); m->next[0] = 0; m->hold = 1;
                if (++g_avPlayed <= 200) Log("avatar: %d holds '%s'", m->av, m->tags);
                return (ULONG_PTR)m->tags;
            }
            motionDone = 1;   // v31: the game (or the style) picks now
        }
        if (m->hold && m->tags[0] && mode != 2 && mode != 3) return motionDone ? (ULONG_PTR)m->tags : 1;
        // v30: climbing (player mode 3): the original says "stand" or "locomote, climbing"; ours instead
        if (mode == 3) ClimbFace(g, m);   // v30
        if (AvMotReady() && mode == 3 && g_ghostTagsOrig) {
            const char *o = g_ghostTagsOrig(g, motionDone);
            if (!o) return 1;
            // the game's moving / still flickers while climbing (run crh3: 0.2-0.6 s apart) and every change restarts the
            // motion with a blend: the loop goes on until half a second without "moving"
            ULONGLONG now = GetTickCount64();
            if (strstr(o, "locomote")) m->climbMove = now;
            int rope = m->climbOn && m->climbRope;   // v36
            const char *t = (now - m->climbMove < 500) ? (rope ? "tfcrope" : "tfcclimb") : (rope ? "tfcropeh" : "tfchang");
            m->styleCur = NULL;   // v31: off the ladder the style's motion starts afresh
            if (t == m->climbLast && !motionDone) return 1;   // v31 (review): already playing it - the game's moving/still flicker restarted the loop
            if (t != m->climbLast && ++g_climbPoses <= 200) Log("climb: avatar %d plays '%s' (the game asked '%s')", m->av, t, o);
            m->climbLast = t;
            return (ULONG_PTR)t;
        }
        // v34: swimming (player mode 2): the original says "stand" or "locomote" as on land; ours instead: treading water
        // still, the breaststroke moving. The moving / still flicker is held over as for climbing.
        if (AvMotReady() && mode == 2 && g_ghostTagsOrig) {
            const char *o = g_ghostTagsOrig(g, motionDone);
            if (!o) return 1;
            ULONGLONG now = GetTickCount64();
            if (strstr(o, "locomote")) m->swimMove = now;
            const char *t = (now - m->swimMove < 500) ? "tfcswim" : "tfctread";
            m->styleCur = NULL;   // out of the water the style's motion starts afresh
            if (t == m->swimLast && !motionDone) return 1;
            if (t != m->swimLast && ++g_climbPoses <= 200) Log("swim: avatar %d plays '%s' (the game asked '%s')", m->av, t, o);
            m->swimLast = t;
            return (ULONG_PTR)t;
        }
        // v31: a style (carrying a body, the bow at rest): the game's stand / walk become ours. A held motion that was
        // let go (kick) or a style change asks the game for a fresh pick at once.
        int kick = m->kick; m->kick = 0;
        if (m->style && g_ghostTagsOrig && AvMotReady()) {
            static const char *const stand[3] = { NULL, "tfccstnd", "tfcbstnd" }, *const walk[3] = { NULL, "tfccwalk", "tfcbwalk" };
            const char *o = g_ghostTagsOrig(g, motionDone || kick);
            if (!o) return 1;
            if (strstr(o, "crouching") || strstr(o, "jumping") || strstr(o, "leaning") || strstr(o, "climbing")) { m->styleCur = NULL; return (ULONG_PTR)o; }
            ULONGLONG now = GetTickCount64();
            if (strstr(o, "locomote")) m->styleMove = now;
            // the game's moving / still can flicker at walking pace (as while climbing): still after 0.3 s without moving
            const char *t = (now - m->styleMove < 300) ? walk[m->style] : stand[m->style];
            if (t == m->styleCur && !motionDone && !kick) return 1;   // already playing it: no restart
            if (t != m->styleCur && ++g_climbPoses <= 200) Log("avatar: %d plays '%s' (the game asked '%s')", m->av, t, o);
            m->styleCur = t;
            return (ULONG_PTR)t;
        }
        if (kick && g_ghostTagsOrig) { const char *o = g_ghostTagsOrig(g, 1); return o ? (ULONG_PTR)o : 1; }
        return 0;
    }
    if (g[OFF_GHOST_PICKED] == 0x77) return 1;                                    // already fallen: nothing new
    g[OFF_GHOST_PICKED] = 0x77;
    if (++g_crumples <= 20) Log("death: avatar %d (dead player) plays '%s'", *(int *)g, g_deadTags);
    return (ULONG_PTR)g_deadTags;
}

static int InstallGhostTagsHook(unsigned char *img)
{
    unsigned char *at = img + RVA_GHOST_TAGS;
    if (memcmp(at, GTAGS_BYTES, sizeof GTAGS_BYTES) != 0) { Log("ERROR death: ghost tag bytes differ - dead avatars stay standing"); return 0; }
    unsigned char *t = CaveOpen(at, 80);
    if (!t) return 0;
    unsigned char *p = t;
    *p++ = 0x51; *p++ = 0x52;                                                       // push rcx / push rdx
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xEC; *p++ = 0x28;                             // sub rsp,28h
    *p++ = 0x48; *p++ = 0xB8; *(unsigned long long *)p = (unsigned long long)(ULONG_PTR)GhostTagsHook; p += 8;
    *p++ = 0xFF; *p++ = 0xD0;                                                       // call rax
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xC4; *p++ = 0x28;                             // add rsp,28h
    *p++ = 0x5A; *p++ = 0x59;                                                       // pop rdx / pop rcx
    *p++ = 0x48; *p++ = 0x85; *p++ = 0xC0;                                          // test rax,rax
    *p++ = 0x74; *p++ = 0x0B;                                                       // jz original (+11)
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xF8; *p++ = 0x01;                             // cmp rax,1
    *p++ = 0x75; *p++ = 0x02;                                                       // jne +2 (return the tags)
    *p++ = 0x31; *p++ = 0xC0;                                                       // xor eax,eax (NULL: no new motion)
    *p++ = 0xC3;                                                                    // ret
    *p++ = 0x90; *p++ = 0x90;                                                       // (pad to keep the jz target simple)
    g_ghostTagsOrig = (GhostTagsFn)p;                                               // v30: the original, callable
    memcpy(p, GTAGS_BYTES, sizeof GTAGS_BYTES); p += sizeof GTAGS_BYTES;            // original: the 5 pushes
    *p++ = 0xFF; *p++ = 0x25; *(int *)p = 0; p += 4;
    *(unsigned long long *)p = (unsigned long long)(ULONG_PTR)(at + sizeof GTAGS_BYTES); p += 8;
    CaveClose(t, p);
    if (!WriteJump(at, t, sizeof GTAGS_BYTES, "death (avatar motion)")) { g_ghostTagsOrig = NULL; return 0; }
    Log("death: dead-avatar motion hook installed at %p (trampoline %p)", at, t);
    return 1;
}

static int __cdecl ConvAllowed(int convObj)
{
    unsigned char *img = g_img;
    unsigned char *net = *(unsigned char * volatile *)(img + RVA_NETMAN_PTR);
    int active = *(volatile int *)(img + RVA_NET_ACTIVE);
    int me = (net && active) ? *(volatile int *)(net + OFF_NET_MYNUM) : 1;   // same as netman MyPlayerNum()
    if (me > 1) {
        g_convBlocked++;
        Log("conv: blocked conversation obj %d on a client (player %d), %lu blocked so far", convObj, me, g_convBlocked);
        return 0;
    }
    g_convAllowed++;
    if (active) Log("conv: conversation obj %d starts here (player %d)", convObj, me);
    return 1;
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

static int InstallHook(unsigned char *img)
{
    unsigned char *at = img + RVA_HOOK;
    unsigned char hb[sizeof HOOK_BYTES];   // v26: cmp dword [synching],0 / je zero - displacements from the patterns
    memcpy(hb, HOOK_BYTES, sizeof hb);
    SigRip(hb, at, 2, 7, img, RVA_SYNCHING);
    SigRip(hb + 7, at + 7, 2, 6, img, RVA_HOOK_ZERO);
    if (memcmp(at, hb, sizeof hb) != 0) { Log("ERROR hook: original bytes differ - not installing"); return 0; }
    unsigned char *tramp = CaveOpen(at, 16);
    if (!tramp) return 0;
    // trampoline: jmp qword ptr [rip+0] ; dq TfcStub
    tramp[0] = 0xFF; tramp[1] = 0x25; tramp[2] = tramp[3] = tramp[4] = tramp[5] = 0;
    *(unsigned long long *)(tramp + 6) = (unsigned long long)(ULONG_PTR)TfcStub;
    CaveClose(tramp, tramp + 14);
    g_jmpZero = (unsigned long long)(ULONG_PTR)(img + RVA_HOOK_ZERO);
    g_jmpNonZero = (unsigned long long)(ULONG_PTR)(img + RVA_HOOK_NONZERO);
    if (!WriteJump(at, tramp, sizeof hb, "hook (mission sync)")) return 0;
    Log("hook: installed at %p (trampoline %p, stub %p)", at, tramp, (void *)TfcStub);
    return 1;
}

// --- frob pickup gate (v7) ---------------------------------------------------------------------------
// 41FE20 (world-frob "Move" callback) only lets a player take an object in a network game if it is
// HostedHere. Thief data marks nothing as Hosted, so loose arrows etc. ("Local Only") could be taken by
// nobody. Patch: ask IsProxy instead (vtable +0x38) and allow when it is NOT a proxy, i.e. the gate
// becomes !IsNetworkGame || !IsProxy(obj). See analysis/pickup.md.
static const unsigned char PICKUP_OLD[15] = { 0x48, 0x8B, 0x03, 0x8B, 0xD5, 0x48, 0x8B, 0xCB, 0xFF, 0x50, 0x40, 0x85, 0xC0, 0x75, 0x24 };
static const unsigned char PICKUP_NEW[15] = { 0x48, 0x8B, 0x03, 0x8B, 0xD5, 0x48, 0x8B, 0xCB, 0xFF, 0x50, 0x38, 0x85, 0xC0, 0x74, 0x24 };

static int PatchVerified(unsigned char *at, const unsigned char *expect, const unsigned char *repl, size_t n, const char *what)
{
    if (memcmp(at, expect, n) != 0) { Log("ERROR %s: original bytes differ - not patching", what); return 0; }
    if (!WriteCode(at, repl, n, what)) return 0;
    Log("%s: patched at %p", what, at);
    return 1;
}

static int InstallLoopHook(unsigned char *img)
{
    unsigned char *at = img + RVA_LOOP_SITE;
    if (memcmp(at, LOOP_BYTES, sizeof LOOP_BYTES) != 0) { Log("ERROR loop: original bytes differ - not installing"); return 0; }
    unsigned char *t = CaveOpen(at, 64);
    if (!t) return 0;
    unsigned char *p = t;
    // inside Go's body rsp is 16-byte aligned, so 0x20 of shadow space keeps it aligned for the call
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xEC; *p++ = 0x20;                             // sub rsp,20h
    *p++ = 0x48; *p++ = 0x89; *p++ = 0xF1;                                          // mov rcx,rsi (cLoop)
    *p++ = 0x4C; *p++ = 0x89; *p++ = 0xE2;                                          // mov rdx,r12 (frame info)
    *p++ = 0x48; *p++ = 0xB8; *(unsigned long long *)p = (unsigned long long)(ULONG_PTR)LoopExtra; p += 8;  // mov rax,imm64
    *p++ = 0xFF; *p++ = 0xD0;                                                       // call rax
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xC4; *p++ = 0x20;                             // add rsp,20h
    memcpy(p, LOOP_BYTES, sizeof LOOP_BYTES); p += sizeof LOOP_BYTES;               // original 10 bytes
    *p++ = 0xFF; *p++ = 0x25; *(int *)p = 0; p += 4;                                // jmp [rip+0]
    *(unsigned long long *)p = (unsigned long long)(ULONG_PTR)(img + RVA_LOOP_RESUME); p += 8;
    CaveClose(t, p);
    if (!WriteJump(at, t, sizeof LOOP_BYTES, "loop (0x400 sender)")) return 0;
    Log("loop: 0x400 sender installed at %p (trampoline %p)", at, t);
    return 1;
}

// --- physics null guard (v9) ---------------------------------------------------------------------------
// Runs c16 and c22 (Cragscleft, client, 2 s after the synch): the ghost code (0x1927D0) moves a remote object
// (id 0x43E both times) through 0x516C60, which for physics models with flag 0x10000000 reads the sphere radius
// array at model+0x248. Ghost setup (0x1914FD) sets that flag on every remote non-player ghost, assuming a creature
// sphere; 0x43E is a security camera (SecCamera2, Cragscleft has 942 and 1086): an AI with a box model, no radius
// array, so the pointer is null. The host never takes this path (the flag is for remote ghosts only).
// Detour at 0x516D27: when the pointer is null, take the routine's other branch (per-submodel positions,
// 0x516D66) instead of reading through it. Harmless: 0x516C60 only answers "does this position fit" and the
// ghost mover (0x1927D0) ignores the answer; the camera's position is set by 0x19C4E0 either way.
static const unsigned char PHYS_BYTES[16] = { 0xF7, 0x43, 0x30, 0x00, 0x00, 0x00, 0x10, 0x74, 0x36, 0x48, 0x8B, 0x83, 0x48, 0x02, 0x00, 0x00 };
static int InstallPhysGuard(unsigned char *img)
{
    unsigned char *at = img + RVA_PHYS_SITE;
    if (memcmp(at, PHYS_BYTES, sizeof PHYS_BYTES) != 0) { Log("ERROR phys: original bytes differ - guard not installed"); return 0; }
    unsigned char *t = CaveOpen(at, 48);
    if (!t) return 0;
    unsigned char *p = t;
    memcpy(p, PHYS_BYTES, 7); p += 7;                                   // test dword [rbx+30h],10000000h
    *p++ = 0x0F; *p++ = 0x84; *(int *)p = (int)((img + RVA_PHYS_ALT) - (p + 4)); p += 4;      // je alt
    memcpy(p, PHYS_BYTES + 9, 7); p += 7;                               // mov rax,[rbx+248h]
    *p++ = 0x48; *p++ = 0x85; *p++ = 0xC0;                              // test rax,rax
    *p++ = 0x0F; *p++ = 0x84; *(int *)p = (int)((img + RVA_PHYS_ALT) - (p + 4)); p += 4;      // je alt (null)
    *p++ = 0xE9; *(int *)p = (int)((img + RVA_PHYS_RESUME) - (p + 4)); p += 4;                // jmp resume
    CaveClose(t, p);
    if (!WriteJump(at, t, sizeof PHYS_BYTES, "phys (null guard)")) return 0;
    Log("phys: null guard installed at %p (trampoline %p)", at, t);
    return 1;
}

// --- network id assertions after leaving (v10) ------------------------------------------------------------
// After net_leave (Leave on the Co-op page, or the partner leaving) the game's per-frame network step (loop
// 0x40/0x10 -> netman vtable+0x190 -> 0x166700) still runs its debug checks IsValidDPID(m_CachedLocalDPID)
// (darkNetwork.cpp line 2153) and IsValidDPID(idRemotePlayer) (line 1523), and the Kex assertion routine
// 0x13D6F0(?, condition, file, line) shows a "Kex Assertion Failure" dialog (runs c30, c31; assert_0000.txt in
// the game folder). After the dialog's Continue (return value 2) the code goes on as if the check had passed.
// The detour answers 2 at once for IsValidDPID checks in darkNetwork.cpp; every other assertion is untouched.
static const unsigned char KASSERT_BYTES[5] = { 0x40, 0x55, 0x53, 0x56, 0x57 };   // push rbp/rbx/rsi/rdi
static volatile long g_dpidAsserts;
static int __cdecl AssertFilter(const char *cond, const char *file)
{
    int ours = 0;
    __try { ours = cond && file && strncmp(cond, "IsValidDPID", 11) == 0 && strstr(file, "darkNetwork.cpp") != NULL; }
    __except (EXCEPTION_EXECUTE_HANDLER) { ours = 0; }
    if (ours) {
        long n = InterlockedIncrement(&g_dpidAsserts);
        if (n <= 3 || n % 500 == 0) Log("assert: %s (%s) skipped after leaving, #%ld", cond, file, n);
    }
    return ours;
}
static int InstallAssertFilter(unsigned char *img)
{
    unsigned char *at = img + RVA_KEX_ASSERT;
    if (memcmp(at, KASSERT_BYTES, sizeof KASSERT_BYTES) != 0) { Log("ERROR assert: original bytes differ - filter not installed"); return 0; }
    unsigned char *t = CaveOpen(at, 64);
    if (!t) return 0;
    unsigned char *p = t;
    *p++ = 0x51; *p++ = 0x52; *p++ = 0x41; *p++ = 0x50; *p++ = 0x41; *p++ = 0x51;   // push rcx, rdx, r8, r9
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xEC; *p++ = 0x28;                             // sub rsp,28h (aligned)
    *p++ = 0x48; *p++ = 0x89; *p++ = 0xD1;                                          // mov rcx,rdx (condition)
    *p++ = 0x4C; *p++ = 0x89; *p++ = 0xC2;                                          // mov rdx,r8 (file)
    *p++ = 0x48; *p++ = 0xB8; *(unsigned long long *)p = (unsigned long long)(ULONG_PTR)AssertFilter; p += 8;
    *p++ = 0xFF; *p++ = 0xD0;                                                       // call rax
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xC4; *p++ = 0x28;                             // add rsp,28h
    *p++ = 0x41; *p++ = 0x59; *p++ = 0x41; *p++ = 0x58; *p++ = 0x5A; *p++ = 0x59;   // pop r9, r8, rdx, rcx
    *p++ = 0x85; *p++ = 0xC0;                                                       // test eax,eax
    *p++ = 0x74; *p++ = 0x06;                                                       // jz original
    *p++ = 0xB8; *(int *)p = 2; p += 4;                                             // mov eax,2 (Continue)
    *p++ = 0xC3;                                                                    // ret
    memcpy(p, KASSERT_BYTES, sizeof KASSERT_BYTES); p += sizeof KASSERT_BYTES;      // original: the 4 pushes
    *p++ = 0xE9; *(int *)p = (int)((at + sizeof KASSERT_BYTES) - (p + 4)); p += 4;  // jmp back
    CaveClose(t, p);
    if (!WriteJump(at, t, sizeof KASSERT_BYTES, "assert (filter)")) return 0;
    Log("assert: network id assertions after leaving are skipped (filter at %p, trampoline %p)", at, t);
    return 1;
}

static int InstallConvHook(unsigned char *img)
{
    unsigned char *at = img + RVA_CONV_START;
    if (memcmp(at, CONV_BYTES, sizeof CONV_BYTES) != 0) { Log("ERROR conv: original bytes differ - not installing"); return 0; }
    unsigned char *t = CaveOpen(at, 80);
    if (!t) return 0;
    unsigned char *p = t;
    // save the argument registers, align the stack, ask ConvAllowed(convObj)
    *p++ = 0x51; *p++ = 0x52; *p++ = 0x41; *p++ = 0x50; *p++ = 0x41; *p++ = 0x51;   // push rcx/rdx/r8/r9
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xEC; *p++ = 0x28;                             // sub rsp,28h
    *p++ = 0x89; *p++ = 0xD1;                                                       // mov ecx,edx
    *p++ = 0x48; *p++ = 0xB8; *(unsigned long long *)p = (unsigned long long)(ULONG_PTR)ConvAllowed; p += 8;  // mov rax,imm64
    *p++ = 0xFF; *p++ = 0xD0;                                                       // call rax
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xC4; *p++ = 0x28;                             // add rsp,28h
    *p++ = 0x41; *p++ = 0x59; *p++ = 0x41; *p++ = 0x58; *p++ = 0x5A; *p++ = 0x59;   // pop r9/r8/rdx/rcx
    *p++ = 0x85; *p++ = 0xC0;                                                       // test eax,eax
    *p++ = 0x74; *p++ = 0x18;                                                       // jz block (+24)
    memcpy(p, CONV_BYTES, sizeof CONV_BYTES); p += sizeof CONV_BYTES;               // original 10 bytes
    *p++ = 0xFF; *p++ = 0x25; *(int *)p = 0; p += 4;                                // jmp [rip+0]
    *(unsigned long long *)p = (unsigned long long)(ULONG_PTR)(at + sizeof CONV_BYTES); p += 8;
    *p++ = 0x31; *p++ = 0xC0; *p++ = 0xC3;                                          // block: xor eax,eax / ret
    CaveClose(t, p);
    if (!WriteJump(at, t, sizeof CONV_BYTES, "conv (guard)")) return 0;
    Log("conv: guard installed at %p (trampoline %p)", at, t);
    return 1;
}

// v19: <game>\local\tfcoop\proxy.lua = what the proxy found at start-up, for the Co-op page:
// tfc_proxy = { v = 19, ok = true|false, why = "<text for the player>" }. Rewritten at every start, so an old
// run's problem doesn't linger.
static char g_proxyProblem[600];
static void ProxyStatusWrite(void)
{
    if (!g_gameDir[0]) return;
    char path[MAX_PATH], body[1400], q[1300];
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\local", g_gameDir);
    if (GetFileAttributesA(path) == INVALID_FILE_ATTRIBUTES) return;   // no menu pages to read it
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\local\\tfcoop", g_gameDir);
    CreateDirectoryA(path, NULL);
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\local\\tfcoop\\proxy.lua", g_gameDir);
    LuaStr(q, sizeof q, g_proxyProblem);
    _snprintf_s(body, sizeof body, _TRUNCATE, "tfc_proxy = { v = 19, ok = %s, why = %s }\n", g_proxyProblem[0] ? "false" : "true", q);
    if (!WriteWholeFile(path, body, (DWORD)strlen(body))) Log("start-up: could not write %s (%lu)", path, GetLastError());
}
static void ProxyProblem(const char *fmt, ...)   // the first problem is the one the player sees
{
    if (!g_proxyProblem[0]) {
        va_list ap; va_start(ap, fmt); _vsnprintf_s(g_proxyProblem, sizeof g_proxyProblem, _TRUNCATE, fmt, ap); va_end(ap);
        Log("start-up problem for the Co-op page: %s", g_proxyProblem);
    }
    ProxyStatusWrite();
}

// --- v21: closing the window (X, Alt+F4, Windows shutting down) leaves the session first ----------------------
// Only the menu's Quit said goodbye (tfcoop_quit); a closed window left the partner waiting for the timeout and
// the router forward in place. The game window's procedure is wrapped: WM_CLOSE / WM_ENDSESSION run CmdQuit
// (up to about a second) before the game's own handling. The worker checks once a second that the window it
// wrapped is still the game's window and wraps a new one (never the same window twice: that would loop).
static HWND g_wndHooked;
static WNDPROC g_wndOrig;
static int g_wndWide;

// the overlay canvas (2560/3 x 480 units) fitted into the game window's client area: screen pixels per unit x1000
static int HudScale1000(void)
{
    RECT r;
    if (!g_wndHooked || !GetClientRect(g_wndHooked, &r) || r.right <= 0 || r.bottom <= 0) return 0;
    int sx = (int)((LONGLONG)r.right * 3000 / 2560), sy = (int)((LONGLONG)r.bottom * 1000 / 480);
    return sx < sy ? sx : sy;
}
static LRESULT CALLBACK CoopWndProc(HWND h, UINT m, WPARAM w, LPARAM l)
{
    if (m == WM_CLOSE || (m == WM_ENDSESSION && w)) {
        static volatile LONG once;
        if (InterlockedExchange(&once, 1) == 0) {
            Log("window: %s - leaving the session first", m == WM_CLOSE ? "closed" : "Windows is ending the session");
            CmdQuit();
        }
    }
    return g_wndWide ? CallWindowProcW(g_wndOrig, h, m, w, l) : CallWindowProcA(g_wndOrig, h, m, w, l);
}
static void WindowHookCheck(void)   // worker thread, once a second
{
    if (g_wndHooked && IsWindow(g_wndHooked)) return;
    HWND w = NULL; EnumWindows(FindOwnWindow, (LPARAM)&w);
    if (!w || w == g_wndHooked) return;
    int wide = IsWindowUnicode(w) != 0;
    WNDPROC orig = (WNDPROC)(wide ? GetWindowLongPtrW(w, GWLP_WNDPROC) : GetWindowLongPtrA(w, GWLP_WNDPROC));
    if (!orig || orig == CoopWndProc) return;
    g_wndOrig = orig; g_wndWide = wide;   // set before the swap: messages may arrive at once
    LONG_PTR prev = wide ? SetWindowLongPtrW(w, GWLP_WNDPROC, (LONG_PTR)CoopWndProc) : SetWindowLongPtrA(w, GWLP_WNDPROC, (LONG_PTR)CoopWndProc);
    char cls[64] = ""; GetClassNameA(w, cls, sizeof cls);
    if (!prev) { Log("window: couldn't wrap the game window (%s, error %lu)", cls, GetLastError()); g_wndHooked = w; return; }
    g_wndHooked = w;
    Log("window: closing the game window now leaves the session first (class %s, %s)", cls, wide ? "unicode" : "ansi");
}

static DWORD WINAPI Worker(LPVOID unused)
{
    (void)unused;
    unsigned char *img = (unsigned char *)GetModuleHandleW(NULL);
    if (!g_log) OpenLog();
    Log("worker started, image base %p", img);

    // the limit check's bytes (v40: checked once; the exe is readable from DllMain on, the SteamStub wait is gone)
    unsigned char chk[7];
    memcpy(chk, CHECK_BYTES, sizeof chk);
    SigRip(chk, img + RVA_LIMIT_CHECK, 3, 7, img, RVA_LIMIT_BYTE);   // movzx ecx, byte [limit byte]
    if (memcmp(img + RVA_LIMIT_CHECK, chk, sizeof chk) != 0) {
        Log("ERROR limit check bytes not found - unknown exe build, doing nothing");
        ProxyProblem("Co-op couldn't start: the game's code isn't what this version of Taffer's Co-op expects. Co-op stays off; the rest of the game is unaffected.");
        return 0;
    }
    Log("exe build matches; network player limit %d", MAX_PLAYERS);
    NetLimitFind(img);   // phase 2
    // v21: the join check itself reads a constant (mov ecx,MAX_PLAYERS; nop2 for movzx ecx,[limit byte]): the game
    // sets the byte back to 0 at start-up and on Close, and a join arriving before the poll below put it back was
    // refused with "Maximum players reached". The byte is still kept at MAX_PLAYERS for anything else that reads it.
    {
        static const unsigned char LIMIT_NEW[7] = { 0xB9, MAX_PLAYERS, 0x00, 0x00, 0x00, 0x66, 0x90 };
        PatchVerified(img + RVA_LIMIT_CHECK, chk, LIMIT_NEW, sizeof LIMIT_NEW, "join: player limit check (v21)");
    }

    g_img = img;
    // v9: the 2-second diagnostics (queues, ghost tables, message flow) only for test runs (-multiplayer)
    // or with Saved Games\...	fcoop_debug.txt; players get the session events only
    { const char *cl = GetCommandLineA(); g_verbose = (cl && strstr(cl, "-multiplayer")) || FlagFile("tfcoop_debug.txt"); }
    SesStartThread();   // v9: the menu's control channel
    // v19: the parts co-op can't work without: a failure is shown on the Co-op page instead of a mission that
    // never unpauses (results were ignored before)
    char missing[160] = "";
    if (!InstallHook(img)) strcat_s(missing, sizeof missing, " mission sync,");
    InstallConvHook(img);
    InstallPhysGuard(img);
    InstallAssertFilter(img);
    InstallAchLogs(img);
    if (!InstallLoopHook(img)) strcat_s(missing, sizeof missing, " network loop,");
    if (!InstallEndMissionGate(img)) strcat_s(missing, sizeof missing, " mission end,");
    InstallGhostTagsHook(img);   // (v40: the climbing, lock knob and AVATARS hooks go in in DllMain)
    if (missing[0]) {
        missing[strlen(missing) - 1] = 0;
        Log("ERROR start-up: required hooks missing:%s", missing);
        ProxyProblem("Co-op couldn't hook into the game (%s). Co-op won't work in this session. The log tfcoop_%lu.log in Saved Games\\Nightdive Studios\\Thief Remastered has the details.",
                     missing + 1, GetCurrentProcessId());
    }
    PatchVerified(img + RVA_PICKUP_GATE, PICKUP_OLD, PICKUP_NEW, sizeof PICKUP_OLD, "pickup gate");

    volatile unsigned char *limit = img + RVA_LIMIT_BYTE;
    unsigned long writes = 0, tick = 0;
    char last[384] = "";
    for (;;) {
        unsigned char v = *limit;
        if (v == 0) {
            *limit = MAX_PLAYERS;
            writes++;
            if (writes <= 20 || writes % 100 == 0) Log("limit byte was 0 -> set to %d (write #%lu)", MAX_PLAYERS, writes);
        }
        if (tick % 10 == 3) WindowHookCheck();   // v21
        if (++tick % 5 == 0) {   // every 0.5 s: log the net state when it changes
            unsigned char *net = *(unsigned char * volatile *)(img + RVA_NETMAN_PTR);
            int players = -1, starts = -1, finishes = -1;
            if (net) {   // v41: +0x1F8 / +0x1FC log only, left as in 1.1.7314 (StartSynch 0x4AEB90 / 0x4AF680 count them up)
                players = *(volatile int *)(net + OFF_NET_PLAYERS);
                starts = *(volatile int *)(net + 0x1F8);
                finishes = *(volatile int *)(net + 0x1FC);
            }
            char now[384];
            _snprintf_s(now, sizeof now, _TRUNCATE,
                "players=%d startSynchs=%d finishSynchs=%d synching=%d synchDone=%d gameModeOk=%d remoteInGame=%d localInGame=%d pauseFeature=%d playerObj=%d hook=%s",
                players, starts, finishes, *(volatile int *)(img + RVA_SYNCHING), *(volatile int *)(img + RVA_SYNCH_DONE),
                *(volatile int *)(img + RVA_GAMEMODE_OK), *(volatile int *)(img + RVA_REMOTE_INGAME),
                *(volatile int *)(img + RVA_LOCAL_INGAME), *(volatile int *)(img + RVA_PAUSE_FEATURE),
                *(volatile int *)(img + RVA_PLAYER_OBJ), g_hookCalls ? "running" : "idle");
            if (strcmp(now, last) != 0) { LogNet("%s", now); strcpy_s(last, sizeof last, now); }   // v40: never limited
        }
        if (g_verbose && tick % 20 == 10 && g_hookCalls) {   // every 2 s: per-player send queues vs. session slots
            char q[1024]; size_t o = 0;
            __try {
                unsigned char *net = *(unsigned char * volatile *)(img + RVA_NETMAN_PTR);
                o += _snprintf_s(q + o, sizeof q - o, _TRUNCATE, "queues:");
                for (int which = 0; which < 2 && net; which++) {
                    unsigned char *node = *(unsigned char **)(net + (which ? OFF_NET_QUEUE2 : 0x2E0));
                    o += _snprintf_s(q + o, sizeof q - o, _TRUNCATE, " %s[", which ? "other" : "guar");
                    for (int n = 0; node && n < 6; n++, node = *(unsigned char **)node)
                        o += _snprintf_s(q + o, sizeof q - o, _TRUNCATE, " dpid=%d cnt=%d bytes=%d;",
                                         *(int *)(node + 0x10), *(int *)(node + 0x14), *(int *)(node + 0x18));
                    o += _snprintf_s(q + o, sizeof q - o, _TRUNCATE, " ]");
                }
                unsigned char *sess = img + RVA_SESSION;
                unsigned char *arr = *(unsigned char **)sess;
                int cnt = *(int *)(sess + 0xC);
                o += _snprintf_s(q + o, sizeof q - o, _TRUNCATE, " | session slots=%d:", cnt);
                for (int i = 0; arr && i < cnt && i < 8; i++) {
                    unsigned char *ref = *(unsigned char **)(arr + i * 0x40 + 0x30);
                    int live = ref && *(unsigned long long *)(ref + 8) != 0;
                    o += _snprintf_s(q + o, sizeof q - o, _TRUNCATE, " [%d]%s", i, ref ? (live ? "live" : "dead") : "-");
                }
            } __except (EXCEPTION_EXECUTE_HANDLER) {
                _snprintf_s(q + o, sizeof q - o, _TRUNCATE, " <read fault>");
            }
            Log("%s", q);
        }
        if (g_verbose && tick % 20 == 5 && g_hookCalls && RVA_GHOST_LOCAL_HASH) {   // every 2 s: ghost tables (local = sent from here, remote = received)
            // cHashSet: +8 bucket array, +0x10 bucket count; bucket node {item, next}; item +0 = obj id.
            // local ghost +0x10 = last sent position, +0x70 flags; remote ghost +0xC = position (from the
            // heartbeat handlers 0x1903F0..0x190810, which copy the stored state and overwrite one part).
            const struct { unsigned rva, posOff, flagOff; const char *name; } tabs[2] = {
                { RVA_GHOST_LOCAL_HASH, 0x10, 0x70, "local" }, { RVA_GHOST_REMOTE_HASH, OFF_GHOST_RECV, 0x6C, "remote" } };
            for (int ti = 0; ti < 2; ti++) {
                char q[2048]; size_t o = 0; int total = 0;
                __try {
                    unsigned char *h = img + tabs[ti].rva;
                    unsigned char **buckets = *(unsigned char ***)(h + 8);
                    unsigned nb = *(unsigned *)(h + 0x10);
                    o += _snprintf_s(q + o, sizeof q - o, _TRUNCATE, "ghosts %s (buckets %u):", tabs[ti].name, nb);
                    for (unsigned b = 0; buckets && b < nb && b < 4096; b++)
                        for (unsigned char *node = buckets[b]; node; node = *(unsigned char **)(node + 8)) {
                            unsigned char *it = *(unsigned char **)node;
                            total++;
                            float *pv = it ? (float *)(it + tabs[ti].posOff) : NULL;
                            int moving = pv && (pv[3] != 0.0f || pv[4] != 0.0f || pv[5] != 0.0f);
                            if (it && (moving || total <= 6) && o < sizeof q - 64) {   // v22: moving ghosts first
                                float *p = (float *)(it + tabs[ti].posOff);   // v22: velocity follows the position
                                o += _snprintf_s(q + o, sizeof q - o, _TRUNCATE, " %d(%.1f,%.1f,%.1f v%.2f f%X)", *(int *)it,
                                                 p[0], p[1], p[2], sqrt(p[3] * p[3] + p[4] * p[4] + p[5] * p[5]),
                                                 *(unsigned short *)(it + tabs[ti].flagOff));
                            }
                        }
                    o += _snprintf_s(q + o, sizeof q - o, _TRUNCATE, " | total %d", total);
                } __except (EXCEPTION_EXECUTE_HANDLER) {
                    _snprintf_s(q + o, sizeof q - o, _TRUNCATE, " <read fault>");
                }
                Log("%s", q);
            }
        }
        if (g_verbose && tick % 20 == 0 && g_hookCalls) {   // every 2 s: message-flow flags (meanings from static analysis)
            unsigned char *net = *(unsigned char * volatile *)(img + RVA_NETMAN_PTR);   // v41: +0x380 (0x4AC3E0) / +0x294 (0x4AC700) log only, as in 1.1.7314
            Log("flow: netActive=%d ghostFrame=%d simTime=%d net+380(buffer)=%d net+294(suspend)=%d hookCalls=%lu",
                *(volatile int *)(img + RVA_NET_ACTIVE), *(volatile int *)(img + RVA_GHOST_FRAME_MS), *(volatile int *)(img + RVA_SIM_TIME_MS),
                net ? *(volatile int *)(net + 0x380) : -1, net ? *(volatile int *)(net + 0x294) : -1, g_hookCalls);
        }
        Sleep(100);
    }
}

// --- start-up (v9) -----------------------------------------------------------------------------------
// The proxy switches itself on when the tfcoop mod is enabled (Extras > Mods writes the list into
// Saved Games\...\cam_mod.ini as mod_path) or when the command line has -multiplayer (test runs).
// Then, in DllMain, before any game code runs, it patches what the launch options
// -local -lg-unset no_network -lg-set net_media=lan used to do (each patch checks the original bytes).
// RVA_LOCAL_CHECK: mount: je past the <game>\local mount when -local is absent
// RVA_NONET_CTOR: cNetManager ctor: je when no_network is not defined
// RVA_NONET_INIT: netman Init: same check
// RVA_MEDIA_DEFAULT: netman Init: movsd xmm0,[rip+X] loads the default "internet"
static const unsigned char LOCAL_OLD[6] = { 0x0F, 0x84, 0x7D, 0x01, 0x00, 0x00 }, LOCAL_NEW[6] = { 0x66, 0x0F, 0x1F, 0x44, 0x00, 0x00 };
static const unsigned char NONET_OLD[2] = { 0x74, 0x1A }, NONET_NEW[2] = { 0xEB, 0x1A };
// same instruction, displacement moved to the exe's own "lan" string (RVA_LAN_STR; a set net_media still wins).
// v26: the displacements in these arrays are from 1.1.7314 and replaced at run time.
static const unsigned char MEDIA_OLD[8] = { 0xF2, 0x0F, 0x10, 0x05, 0x5B, 0x64, 0x82, 0x00 }, MEDIA_NEW[8] = { 0xF2, 0x0F, 0x10, 0x05, 0xDF, 0x08, 0x78, 0x00 };

// v18: the client's join could hang for 12 s and fail (DPERR_TIMEOUT) when the host's accept and its player table
// arrive in the same burst. DPlay_InitializeConnection 0x1624F0 pumps the lobby until the accept (state 2), then
// sets "waiting for the player table" (session+0x55 = 1) - but one pump handles every queued datagram, so the
// table (lobby message type 3, which clears +0x55 in 0x168030) may already have come, and it is never sent again.
// The session reset 0x161F30 sets +0x55 = 1 before every join anyway, so the late set is dropped (5-byte nop).
// Found by static analysis 9 December 2026 (runs l10-l12: lag + jitter or loss bunched the host's packets).
// RVA_JOIN_WAITFLAG: mov byte [r15+55h], 1
static const unsigned char JOINFLAG_OLD[5] = { 0x41, 0xC6, 0x47, 0x55, 0x01 };
static const unsigned char JOINFLAG_NEW[5] = { 0x0F, 0x1F, 0x44, 0x00, 0x00 };   // nop dword [rax+rax+0]
// v42 RVA_LEAVE_ENDS: in the player update handler (0x169020 in 1.1.7314) a player other than the session's host
// leaving after the synch ("game started" byte) set m_bPendingDisconnect, and the next pump left the lobby: after a
// partner dropped, the host's game was no longer hosting (runs rj1, rj2). je -> jmp: only the host leaving ends it.
static const unsigned char LEAVEENDS_OLD[2] = { 0x74, 0x0C };
static const unsigned char LEAVEENDS_NEW[2] = { 0xEB, 0x0C };

// v18: the game's reliable sequence numbers are 16 bits, but the ack handler (message 0x82 in 0x10EB40) drops
// pending packets with an unsigned compare: "if (pending > acked) stop". Across the wrap (65535 -> 0) that
// either keeps an acked packet at the head of the queue for good - nothing is cleared again, and after 40
// resends without progress the partner is dropped ("UDP: Netnode timed out") - or clears packets still in
// flight, which are then never resent if lost. About 200-340 reliable packets a minute in play (run r1/r2), so a
// wrap comes every 3-6 hours of one session. Patch: the 16-bit difference decides (serial arithmetic). The
// bounds assert after the compare is dead code (the loop only runs with a count >= 1), so it gives the room:
//   cmp cx,r14w / ja stop / cmp edx,1 / jae remove   ->   sub cx,r14w / dec cx / jns stop / jmp remove
// v22 (network audit, run lp1 11 December 2026): a guard that goes for the client in combat was handed over to the
// client's copy (461/570/587 moved from the host's local ghost table to the client's). Everything co-op builds on
// assumes the host runs every AI (detection credit, knockouts, bodies). The handoff request is IAINetServices +0x30
// = 0x3F05C0, called from the combat goal hook 0x3D5BC0; it returns 0 when it hands nothing over. Patch: return 0.
// Bodies taken over on pickup use a different path (objNet +0x68, 0x18F3A0, 0x41F960).
static const unsigned char HANDOFF_OLD[5] = { 0x48, 0x89, 0x5C, 0x24, 0x10 };   // mov [rsp+10h], rbx
static const unsigned char HANDOFF_NEW[5] = { 0x31, 0xC0, 0xC3, 0x90, 0x90 };   // xor eax,eax / ret

// v22 (network audit): the UDP layer resends unacked reliable packets every 0.5 s, fixed (movsd xmm6,[0xDAC560] at
// 0x10DE65 in the per-node update), and the receiver drops every reliable packet after a gap (go-back-N), so one lost
// packet held back doors, pickups, full heartbeats and script messages for half a second. The load now reads a
// double of ours near the exe, set from the measured round trip each 0x400 pass: twice the ping, 0.2 s to 0.5 s.
// The give-up count (cmp byte [r13+10Eh],28h at 0x10E875: 40 resends, about 20 s) becomes 100, so a lost partner
// still drops after 20-50 s (the session notices one after 30 s anyway).
static const unsigned char RESEND_OLD[8] = { 0xF2, 0x0F, 0x10, 0x35, 0xF3, 0xE6, 0xC9, 0x00 };   // movsd xmm6,[0xDAC560]
static const unsigned char RESENDLIM_OLD[8] = { 0x41, 0x80, 0xBD, 0x0E, 0x01, 0x00, 0x00, 0x28 };
static const unsigned char RESENDLIM_NEW[8] = { 0x41, 0x80, 0xBD, 0x0E, 0x01, 0x00, 0x00, 0x64 };
static volatile double *g_resendSec;   // NULL: not installed
static int SesPingMs(void);
static volatile float g_recvLeadSec;
static void ResendTune(void)   // game thread (0x400 pass)
{
    int ping = SesPingMs();
    {   // heartbeat age (GhostRecvWrap): half the round trip + about half a frame on each end
        float lead = 0.010f + (ping > 0 ? ping / 2000.0f : 0.0f);
        g_recvLeadSec = lead > 0.25f ? 0.25f : lead;
    }
    if (!g_resendSec) return;
    double want = ping >= 0 ? 2.0 * ping / 1000.0 : 0.5;   // 0 = under the clock's 16 ms (same PC / LAN)
    if (want < 0.2) want = 0.2;
    if (want > 0.5) want = 0.5;
    want = (double)(int)(want * 20.0 + 0.5) / 20.0;   // 50 ms steps (no churn on ping jitter)
    if (want != *g_resendSec) {
        *g_resendSec = want;
        static int logged;
        if (logged++ < 20) Log("net: reliable resend every %.2f s (round trip %d ms)", want, ping);
    }
}
static void InstallResend(unsigned char *img)
{
    unsigned char *at = img + RVA_RESEND_LOAD;
    unsigned char ro[sizeof RESEND_OLD];   // v26: the constant's displacement is whatever this build has
    memcpy(ro, RESEND_OLD, 4); memcpy(ro + 4, at + 4, 4);
    if (memcmp(at, ro, sizeof ro) != 0 || *(double *)(at + 8 + *(int *)(at + 4)) != 0.5) { Log("start-up: resend timer: original bytes differ - not patching"); return; }
    double *d = (double *)DataNear(at, sizeof(double));   // v40: read-write data of its own (the cave is execute-read)
    if (!d) return;
    *d = 0.5;
    unsigned char nb[8]; memcpy(nb, RESEND_OLD, 4); int d32 = (int)((unsigned char *)d - (at + 8)); memcpy(nb + 4, &d32, 4);
    if (!EarlyPatch(img + RVA_RESEND_LIMIT, RESENDLIM_OLD, RESENDLIM_NEW, sizeof RESENDLIM_OLD, "net: resend give-up 40 -> 100 (v22)")) return;
    if (EarlyPatch(at, ro, nb, sizeof nb, "net: resend timer follows the round trip (v22)")) g_resendSec = d;
}

// v22 (network audit, run lp8): AI ghosts sent 0.84 ft/s for every walking guard (they walk ~2.4): the ghost state
// builder 0x194C60 takes an AI's velocity from its move enactor's last impulse (0x3F0780 -> 0x3EAB90), a speed scale
// for motion-captured walking, not a velocity. The client then predicted a nearly standing guard and its steering
// (0x1927D0, 0.5 * (8 * error + predicted velocity)) trailed the real one by about v/4 = 250 ms. Physics objects in
// the same function copy the physics model's velocity (0x194FCF, r13 = model+0x154, minus what they stand on) and
// join the same tail (0x194E8E) - but a motion-captured guard's physics velocity is 0 (animation moves it; run lp9:
// guards 300 -> 430 ms behind). So the velocity is measured: the state's position (state +0, written before this
// point) against the position at least 0.1 s earlier, per object, lightly smoothed. Hook at 0x194E5E (where the
// enactor call was): the trampoline calls AiGhostVel(state = rbx, ghost = rdi), which writes state +0xC..+0x14, then
// goes on at 0x194E8E. Nothing volatile is live there (the original made a call).
static const unsigned char AIVEL_OLD[7] = { 0x48, 0x8B, 0x0D, 0x63, 0x9C, 0x58, 0x0F };   // mov rcx,[ai net services]
#define AIVEL_SLOTS 4096
static struct { int obj; float pos[3], vel[3]; ULONGLONG atUs; } g_aiVel[AIVEL_SLOTS];
static volatile unsigned long g_aiVelCalls;
static void __cdecl AiGhostVel(float *state, int *ghost)   // game thread (ghost send pass)
{
    int obj = ghost ? ghost[0] : 0;
    float *out = state + 3;
    out[0] = out[1] = out[2] = 0.0f;
    if (obj <= 0) return;
    ULONGLONG nowUs = NowUs();
    unsigned h = (unsigned)obj % AIVEL_SLOTS;
    if (g_aiVel[h].obj != obj) {   // first look (or the slot belonged to another id): no velocity yet
        g_aiVel[h].obj = obj; memcpy(g_aiVel[h].pos, state, 12); memset(g_aiVel[h].vel, 0, 12); g_aiVel[h].atUs = nowUs;
        return;
    }
    ULONGLONG dtUs = nowUs - g_aiVel[h].atUs;
    if (dtUs >= 100000) {
        float dt = (float)dtUs / 1e6f, v[3], sp2 = 0;
        for (int i = 0; i < 3; i++) { v[i] = (state[i] - g_aiVel[h].pos[i]) / dt; sp2 += v[i] * v[i]; }
        if (dtUs > 1000000 || sp2 > 40.0f * 40.0f) memset(v, 0, sizeof v);   // a long gap or a teleport: no speed
        if (sp2 < 0.3f * 0.3f) memset(g_aiVel[h].vel, 0, 12);   // stopped: at once (smoothing would carry it on)
        else for (int i = 0; i < 3; i++) g_aiVel[h].vel[i] = 0.7f * v[i] + 0.3f * g_aiVel[h].vel[i];
        memcpy(g_aiVel[h].pos, state, 12); g_aiVel[h].atUs = nowUs;
    }
    memcpy(out, g_aiVel[h].vel, 12);
    if (++g_aiVelCalls == 1) Log("ai: first measured ghost velocity (obj %d)", obj);
}
static void InstallAiGhostVel(unsigned char *img)
{
    unsigned char *at = img + RVA_AI_GHOSTVEL;
    unsigned char vo[sizeof AIVEL_OLD];   // v26: mov rcx,[rip+d] - d is whatever this build has
    memcpy(vo, AIVEL_OLD, 3); memcpy(vo + 3, at + 3, 4);
    if (memcmp(at, vo, sizeof vo) != 0) { Log("ERROR start-up: AI ghost velocity: original bytes differ - not patching"); return; }
    unsigned char *t = CaveOpen(at, 48);
    if (!t) return;
    unsigned char *p = t;
    // rsp is 16-byte aligned here (the original code calls from this spot)
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xEC; *p++ = 0x20;                             // sub rsp,20h
    *p++ = 0x48; *p++ = 0x89; *p++ = 0xD9;                                          // mov rcx,rbx (state)
    *p++ = 0x48; *p++ = 0x89; *p++ = 0xFA;                                          // mov rdx,rdi (ghost)
    *p++ = 0x48; *p++ = 0xB8; *(unsigned long long *)p = (unsigned long long)(ULONG_PTR)AiGhostVel; p += 8;
    *p++ = 0xFF; *p++ = 0xD0;                                                       // call rax
    *p++ = 0x48; *p++ = 0x83; *p++ = 0xC4; *p++ = 0x20;                             // add rsp,20h
    *p++ = 0xFF; *p++ = 0x25; *(int *)p = 0; p += 4;                                // jmp [rip+0] -> tail
    *(unsigned long long *)p = (unsigned long long)(ULONG_PTR)(img + RVA_AI_GHOSTVEL_TAIL); p += 8;
    CaveClose(t, p);
    unsigned char nb[7] = { 0xE9, 0, 0, 0, 0, 0x90, 0x90 }; *(int *)(nb + 1) = (int)(t - (at + 5));
    EarlyPatch(at, vo, nb, sizeof nb, "ai: ghosts send their measured velocity (v22)");
}

// v22 (run lp10): with real velocities the guards' remaining errors (1-1.7 ft) came at turns: an AI ghost may send a
// heartbeat only every 500 ms (table of per-type gaps at 0xC65618: none, AI 500, object 250, player 100) and only
// past 0.8 ft of predicted-position error (2 x its rate 0.4; players 0.2). AIs now: 150 ms and rate 0.2 (the float
// at 0xDAC0A4 the player ghosts use; read when an AI is created, so from the next load).
static const unsigned char AIGAP_OLD[4] = { 0xF4, 0x01, 0x00, 0x00 };   // 500
static const unsigned char AIGAP_NEW[4] = { 0x96, 0x00, 0x00, 0x00 };   // 150
static const unsigned char AIRATE_OLD[8] = { 0xF3, 0x0F, 0x10, 0x0D, 0xC7, 0x49, 0x9C, 0x00 };   // movss xmm1,[0xDAC134] (0.4)
static const unsigned char AIRATE_NEW[8] = { 0xF3, 0x0F, 0x10, 0x0D, 0x37, 0x49, 0x9C, 0x00 };   // movss xmm1,[0xDAC0A4] (0.2)

// v22: a remote AI or avatar's physics follows the ghost's prediction through 0x1927D0: control velocity =
// 0.5 * (8 * error + predicted velocity), so with the right velocity it still settled v/8 (125 ms) behind (only half
// the velocity is fed forward). The three multiplies by 0.5 (xmm12, 0x192C59) go; it becomes 8 * error + velocity:
// no steady trail, the error still dies away in 1/8 s. xmm12 (0.5) also scales the lean-forward offset (0x192A0E),
// which stays. AIs only (run lp14: avatars, whose remote copies were already closer than the formula says, ran 65 ms
// AHEAD with it): a jump to a trampoline that skips the multiplies when the ghost (rdi) is an AI (flags & 3 == 1).
// The flags are recomputed right after (comiss at 0x192C81).
static const unsigned char STEER_OLD[15] = { 0xF3, 0x45, 0x0F, 0x59, 0xCC, 0xF3, 0x45, 0x0F, 0x59, 0xD4, 0xF3, 0x45, 0x0F, 0x59, 0xDC };
static void InstallSteer(unsigned char *img)
{
    unsigned char *at = img + RVA_STEER_HALF;
    if (memcmp(at, STEER_OLD, sizeof STEER_OLD) != 0) { Log("ERROR start-up: remote steering: original bytes differ - not patching"); return; }
    // v41 (review): the flags' offset as found (OFF_GHOST_TYPE), not a fixed 8; the encoding below holds a signed byte
    if (OFF_GHOST_TYPE > 0x7F) { Log("ERROR start-up: remote steering: ghost flags offset 0x%X doesn't fit the patch - not patching", (unsigned)OFF_GHOST_TYPE); return; }
    unsigned char *t = CaveOpen(at, 80);
    if (!t) return;
    unsigned char *p = t;
    *p++ = 0x50;                                                  // push rax
    *p++ = 0x8B; *p++ = 0x47; *p++ = (unsigned char)OFF_GHOST_TYPE;   // mov eax,[rdi+OFF_GHOST_TYPE] (ghost flags)
    *p++ = 0x83; *p++ = 0xE0; *p++ = 0x03;                        // and eax,3
    *p++ = 0x83; *p++ = 0xF8; *p++ = 0x01;                        // cmp eax,1 (AI)
    *p++ = 0x58;                                                  // pop rax
    *p++ = 0x74; *p++ = 27;                                       // je past the multiplies
    // others (players): x 0.7 (lp15: 0.5 left avatars 55 ms behind, 1.0 put them 65 ms ahead)
    float *k = (float *)(t + 64);
    *k = 0.7f;
    static const unsigned char regs[3] = { 0x0D, 0x15, 0x1D };   // mulss xmm9/10/11, [rip+disp]
    for (int i = 0; i < 3; i++) {
        *p++ = 0xF3; *p++ = 0x44; *p++ = 0x0F; *p++ = 0x59; *p++ = regs[i];
        *(int *)p = (int)((unsigned char *)k - (p + 4)); p += 4;
    }
    *p++ = 0xE9; *(int *)p = (int)((img + RVA_STEER_RESUME) - (p + 4)); p += 4;
    CaveClose(t, (unsigned char *)(k + 1));   // the constant after the code
    unsigned char nb[15]; memset(nb, 0x90, sizeof nb); nb[0] = 0xE9; *(int *)(nb + 1) = (int)(t - (at + 5));
    EarlyPatch(at, STEER_OLD, nb, sizeof nb, "ghost: remote guards' steering feeds the whole velocity forward (v22)");
}

// v22: a received heartbeat replaces the prediction (GhostRecvHeartbeat 0x191FD0: received state -> +0x3C pos,
// +0x48 vel) although it is already a one-way trip (+ up to a frame) old: the remote copy is put back by v * age,
// every heartbeat. Wrapper: run the original, then for AI and player ghosts whose prediction was just replaced (the
// predicted position equals the received one) move the prediction on by velocity * (half the round trip + 10 ms,
// at most 0.25 s). Entry 0x191FD0 = test ecx,ecx / je (the wrapper checks obj 0 itself) -> jmp to the wrapper; the
// original runs from 0x191FD8 (mov rax,rsp; push rbx; push rsi; push r14; push r15 = 9 bytes moved) on.
static const unsigned char RECV_OLD[17] = { 0x85, 0xC9, 0x0F, 0x84, 0xF1, 0x02, 0x00, 0x00,
                                            0x48, 0x8B, 0xC4, 0x53, 0x56, 0x41, 0x56, 0x41, 0x57 };
typedef void (*GhostRecvFn)(int obj, int seq, int standOn, void *msg, short *extra);
static GhostRecvFn g_ghostRecvOrig;
static volatile unsigned long g_recvComp;
static void __cdecl GhostRecvWrap(int obj, int seq, int standOn, void *msg, short *extra)
{
    if (obj == 0) return;
    g_ghostRecvOrig(obj, seq, standOn, msg, extra);
    float lead = g_recvLeadSec;
    if (lead <= 0.0f) return;
    struct { void *a; unsigned char **node; } r = { 0, 0 };
    typedef void (*LookupFn)(void *, void *, long long);
    ((LookupFn)(g_img + RVA_FN_HASHLOOKUP))(g_img + RVA_GHOST_REMOTE_HASH, &r, (long long)obj);
    unsigned char *g = (r.node && *r.node) ? *r.node : NULL;
    if (!g) return;
    unsigned type = *(unsigned *)(g + OFF_GHOST_TYPE) & 3;
    if (type != 1 && type != 3) return;   // AIs and players (objects bounce and roll: left alone)
    float *recv = (float *)(g + OFF_GHOST_RECV), *pp = (float *)(g + OFF_GHOST_PRED), *pv = (float *)(g + OFF_GHOST_PREDVEL);
    if (type == 3) ClimbFace(g, AvStFor(obj, 0));   // v30: a climbing player keeps facing the ladder or rope
    if (memcmp(recv, pp, 12) != 0) return;   // an older heartbeat it turned away: the prediction wasn't replaced
    for (int i = 0; i < 3; i++) pp[i] += pv[i] * lead;
    if (++g_recvComp == 1) Log("ghost: first received heartbeat moved on by its age (%.0f ms, obj %d)", lead * 1000.0f, obj);
}
static void InstallGhostRecv(unsigned char *img)
{
    unsigned char *at = img + RVA_GHOST_RECV;
    if (memcmp(at, RECV_OLD, sizeof RECV_OLD) != 0) { Log("ERROR start-up: heartbeat age: original bytes differ - not patching"); return; }
    unsigned char *t = CaveOpen(at, 48);
    if (!t) return;
    unsigned char *p = t;
    memcpy(p, RECV_OLD + 8, 9); p += 9;                                             // mov rax,rsp .. push r15
    *p++ = 0xE9; *(int *)p = (int)((img + RVA_GHOST_RECV_BODY + 9) - (p + 4)); p += 4;   // jmp 0x191FE1
    unsigned char *w = p;                                                           // entry jump target
    *p++ = 0x48; *p++ = 0xB8; *(unsigned long long *)p = (unsigned long long)(ULONG_PTR)GhostRecvWrap; p += 8;   // mov rax,imm64
    *p++ = 0xFF; *p++ = 0xE0;                                                       // jmp rax (args untouched)
    CaveClose(t, p);
    g_ghostRecvOrig = (GhostRecvFn)t;
    unsigned char nb[5] = { 0xE9, 0, 0, 0, 0 }; *(int *)(nb + 1) = (int)(w - (at + 5));
    EarlyPatch(at, RECV_OLD, nb, sizeof nb, "ghost: received heartbeats moved on by their age (v22)");
}

static const unsigned char ACKCMP_OLD[15] = { 0x66, 0x41, 0x3B, 0xCE, 0x0F, 0x87, 0xC0, 0x00, 0x00, 0x00, 0x83, 0xFA, 0x01, 0x73, 0x53 };
static const unsigned char ACKCMP_NEW[15] = { 0x66, 0x41, 0x2B, 0xCE, 0x66, 0xFF, 0xC9, 0x0F, 0x89, 0xBD, 0x00, 0x00, 0x00, 0xEB, 0x53 };

// Test runs only (TFCOOP_LOGSPLIT, set by coop_run.ps1): two copies on one PC share Saved Games\...\kexengine.log, and
// the second one's start wiped the first one's. The name is a fixed string in the exe's .rdata; each copy gets its own
// name of the same length, kex_<pid % 100000>.log, before the engine opens it (DllMain runs before the game's code).
static void LogSplit(unsigned char *img)
{
    char v[8];
    if (!GetEnvironmentVariableA("TFCOOP_LOGSPLIT", v, sizeof v)) return;
    static const char want[] = "kexengine.log";
    __try {
        IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(img + ((IMAGE_DOS_HEADER *)img)->e_lfanew);
        IMAGE_SECTION_HEADER *sec = IMAGE_FIRST_SECTION(nt);
        for (int i = 0; i < nt->FileHeader.NumberOfSections; i++) {
            if (memcmp(sec[i].Name, ".rdata", 6) != 0) continue;
            unsigned char *p = img + sec[i].VirtualAddress + 1, *end = img + sec[i].VirtualAddress + sec[i].Misc.VirtualSize - sizeof want;
            for (; p < end; p++) {
                if (p[-1] != 0 || memcmp(p, want, sizeof want) != 0) continue;
                char name[sizeof want]; DWORD old;
                _snprintf_s(name, sizeof name, _TRUNCATE, "kex_%05lu.log", GetCurrentProcessId() % 100000);
                if (VirtualProtect(p, sizeof want, PAGE_READWRITE, &old)) {
                    memcpy(p, name, sizeof want);
                    VirtualProtect(p, sizeof want, old, &old);
                    Log("start-up: test run - this copy's engine log is %s", name);
                }
                return;
            }
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { }
    Log("start-up: test run - the engine log's name wasn't found: the copies share kexengine.log");
}

static int EarlyPatch(unsigned char *at, const unsigned char *expect, const unsigned char *repl, size_t n, const char *what)
{
    if (memcmp(at, expect, n) != 0) { Log("ERROR start-up: %s: original bytes differ - not patching", what); return 0; }
    if (!WriteCode(at, repl, n, what)) return 0;
    Log("start-up: %s patched", what);
    return 1;
}

// 1 when cam_mod.ini's mod_path lists kpf:/mods/tfcoop (kernel32 only: this runs inside DllMain)
static int CoopModEnabled(void)
{
    char path[MAX_PATH];
    if (!SaveDir()[0]) return 0;
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\cam_mod.ini", SaveDir());
    char *text = NULL; DWORD size = 0;
    if (!ReadWholeFile(path, &text, &size)) return 0;
    static char line[TFC_MODPATH_MAX];   // DllMain only
    int on = 0;
    if (ModPathLine(text, line, sizeof line)) {
        for (char *ctx = NULL, *tok = strtok_s(line, "+", &ctx); tok; tok = strtok_s(NULL, "+", &ctx))
            if (_stricmp(tok, "kpf:/mods/tfcoop") == 0) on = 1;
    }
    free(text);
    return on;
}

// --- Mods menu pictures (v14) -------------------------------------------------------------------------
// Extras > Mods shows a mod's modimage.png through the address mod://<mod name>. For a mod in the game's
// mods folder that name is "kpf:/mods/<file>", and the menu's texture loader (kexShock2RmlContainer::
// LoadTexture) loses it while taking the address apart: its zip reader LoadBinaryFromZip_Internal(zipPath,
// name, &data, &size) is asked for "<game>\.kpf" and "<game>\.zip" (seen in a probe run), so every local mod
// got the default picture. Two detours fix it: LoadTexture's entry notes the mod file name of a
// "mod://kpf:/mods/<file>" address (for that thread), and the zip reader, given "<game>\.kpf" right after,
// is pointed at <game>\mods\<file>.kpf when that file exists. Everything else passes through untouched.
// This is installed even while the co-op mod is switched off (it only reads, and only for the Mods page), so
// the picture is there before the mod is enabled; every mod in the mods folder with a modimage.png gets its own.
static const unsigned char ZIPLOAD_BYTES[5] = { 0x48, 0x89, 0x4C, 0x24, 0x08 };   // mov [rsp+8],rcx
static const unsigned char LOADTEX_BYTES[5] = { 0x48, 0x89, 0x5C, 0x24, 0x08 };   // mov [rsp+8],rbx
static char g_gameDir[MAX_PATH];
static CRITICAL_SECTION g_zipCs;
static DWORD g_picThread;            // the thread that last asked LoadTexture for a mod:// picture
static char g_picName[64];           // its mod file name ("tfcoop"), "" for any other address
static char g_picPath[MAX_PATH];     // <game>\mods\<name>.kpf for the zip reader

// LoadTexture(this, out, const std::string &url): note which mod a mod://kpf:/mods/<file> address is for
static void __cdecl NoteModPicture(const unsigned long long *url)
{
    char name[64] = "";
    __try {
        const char *s = (url[3] > 15) ? (const char *)url[0] : (const char *)url;   // MSVC std::string
        size_t n = (size_t)url[2];
        if (n > 16 && n < 16 + sizeof name && _strnicmp(s, "mod://kpf:/mods/", 16) == 0) {
            memcpy(name, s + 16, n - 16); name[n - 16] = 0;
            if (strpbrk(name, "\\/:.")) name[0] = 0;
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { name[0] = 0; }
    EnterCriticalSection(&g_zipCs);
    g_picThread = GetCurrentThreadId();
    strcpy_s(g_picName, sizeof g_picName, name);
    LeaveCriticalSection(&g_zipCs);
}

static const char *__cdecl ZipPathFix(const char *path)
{
    size_t n = 0;
    __try { n = path ? strlen(path) : 0; } __except (EXCEPTION_EXECUTE_HANDLER) { return path; }
    if (n < 5 || _stricmp(path + n - 5, "\\.kpf") != 0) return path;
    const char *out = path;
    EnterCriticalSection(&g_zipCs);
    if (g_picName[0] && g_picThread == GetCurrentThreadId()) {
        _snprintf_s(g_picPath, sizeof g_picPath, _TRUNCATE, "%s\\mods\\%s.kpf", g_gameDir, g_picName);
        DWORD a = GetFileAttributesA(g_picPath);
        if (a != INVALID_FILE_ATTRIBUTES && !(a & FILE_ATTRIBUTE_DIRECTORY)) out = g_picPath;
        Log("mods page: picture of %s %s", g_picName, (out == path) ? "- no such file in mods" : "read from the mods folder");
        g_picName[0] = 0;
    }
    LeaveCriticalSection(&g_zipCs);
    return out;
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

// --- v16: the other player's blackjack, sword and shots --------------------------------------------------
// Found with probes (runs p1-p5, a1-a3): on the client the guards are proxies. A blackjack hit on one runs the
// guard's receptrons there, but the effect dispatcher 0x3A1350 skips every effect without flag 8 on a proxy
// ("AwareFilter", "add_metaprop" M-KnockedOut, "Knockout"): only "damage" (flag 8) runs, and the damage filter
// 0x44A730 sends that damage to the owner as "Damage By Local Object" with the culprit stripped to 0 (a local
// weapon). So the client's knockouts never happened, and nobody was blamed or credited for its damage. And a
// client arrow hit twice: its own arrow's damage was forwarded, and the host's relayed copy hit as well.
//  1. Knockout: when the "Knockout" effect is about to be skipped on a proxy and the hit comes from our own
//     player (not from one of our shots), the stimulus goes to the owner (M_STIM), which runs it on the real
//     object through the ActReact service (as ActReact.Stimulate does) with our avatar as the source - the
//     guard's own receptrons (AwareFilter, ...) decide there, as for the host's own blackjack.
//  2. Shots: the scripts report each of their own shots (tfcoop_ownshot); damage those do to a proxy is not
//     forwarded, because the other copy simulates the relayed shot itself.
//  3. Damage forwarded with culprit 0 is blamed on the sender's avatar (0x44A690 is only ever reached by that
//     net message), so the guard turns on the right player.
//  4. Stats: a knockout, damage or kill the world credits to the partner's avatar is sent to the partner
//     (M_CREDIT), which adds it to its own mission stats (0x441900, the game's stat counter).
// RVA_FX_DISPATCH: (reaction table, effect index, event, params)
// RVA_DMG_FILTER: (victim, culprit, int *damage) -> 1 = handled
// RVA_DMG_NETRECV: "Damage By Local Object" handler (victim, culprit, damage)
// RVA_DMG_FROMNET: set while that handler runs
// RVA_KO_REACTION: "Knockout" receptron effect (event, {target, source})
// RVA_DMG_EVENT: damage-model event listener: +0x10 kind (2 damage, 4 slain), +0x14 victim, +0x18 culprit, +0x20 int* amount
// RVA_CULPRIT_ROOT: int (int obj): who is to blame for obj (CulpableFor)
// RVA_STAT_ADD: void (const char *stat, int amount, int)
// RVA_IS_AI: AIManager_IsAI(obj)
// RVA_AIFLAGS_PROP: property*: vtable +0xA0 Get(obj, &v); bit 0 innocent, bit 4 robot
// RVA_ACTREACT_SRV: ActReact script service*: +0x30 Stimulate(obj, stim, float, source)
// RVA_NETWORKING_SRV: Networking script service*: +0xD8 PlayerNumToObj(num)
static const unsigned char FXD_BYTES[5] = { 0x48, 0x89, 0x5C, 0x24, 0x10 };     // mov [rsp+10h],rbx
static const unsigned char DMGF_BYTES[5] = { 0x48, 0x89, 0x5C, 0x24, 0x08 };    // mov [rsp+8],rbx
static const unsigned char DMGR_BYTES[5] = { 0x48, 0x89, 0x5C, 0x24, 0x08 };
static const unsigned char KOR_BYTES[5] = { 0x48, 0x89, 0x5C, 0x24, 0x08 };
static const unsigned char DEV_BYTES[5] = { 0x48, 0x89, 0x5C, 0x24, 0x10 };
static volatile int g_koStim;                // the Knockout stimulus (script: tfcoop_ids)
static volatile int g_koSource;              // the stand-in source for the partner's knockouts (script: tfcoop_kosrc)
static int IsMelee(int obj);
static int g_ownShots[64]; static volatile long g_ownShotN;
static int g_lastKoObj; static ULONGLONG g_lastKoAt;
// Knockout achievements for the partner's knockouts. The game checks Pleasant Dreams (50) and Aerial Assault (10)
// only in the knockout effect (0x416610), on the copy that runs it with its own player as the culprit; the
// partner's knockouts run on the owner's copy and come back here as a DrSKnockout credit, so these checks are
// repeated when that credit arrives. Aerial = this player off the ground (0x5170A0 returns 0), as at 0x416610;
// for our own blackjack the state when we swung (the credit comes a round trip later).
// RVA_ON_GROUND: int (int obj): 0 while off the ground
// RVA_STAT_GET: int (const char *stat)
// RVA_ACH_SRV_OBJ: the cAchievementSrv instance (its vtable +0x28 = 0x3860F0 UnlockAchievement)
// RVA_ACH_MAIN: vtable +0x38: 1 in The Dark Project campaign (the knockout checks need it)
static int g_koAir; static ULONGLONG g_koAirAt;
static volatile long g_combatLogs;

static int NetActive(void) { return *(volatile int *)(g_img + RVA_NET_ACTIVE) != 0; }
static int MyNum(void)
{
    unsigned char *net = *(unsigned char * volatile *)(g_img + RVA_NETMAN_PTR);
    return (net && NetActive()) ? *(volatile int *)(net + OFF_NET_MYNUM) : 1;
}
static int IsProxyObj(int obj)
{
    void *on = *(void **)(g_img + RVA_OBJNET);
    typedef int (*F)(void *, int);
    return on ? (*(F **)on)[0x38 / 8](on, obj) : 0;
}
static int CulpritRoot(int obj) { return obj ? ((int (*)(int))(g_img + RVA_CULPRIT_ROOT))(obj) : 0; }
// 4-player phase 1: whose avatar obj is - the engine player number of another player (the same on every copy), or 0
// (not an avatar, or our own player). PlayerNumToObj answers 0 for a number nobody has.
static int AvatarNum(int obj)
{
    void **srv = *(void ***)(g_img + RVA_NETWORKING_SRV);
    if (obj <= 0 || !srv || !NetActive() || obj == *(volatile int *)(g_img + RVA_PLAYER_OBJ)) return 0;
    typedef int (*F)(void *, int);
    int me = MyNum();
    for (int num = 1; num <= AVM_MAX; num++) if (num != me && ((F)(*(void ***)srv)[0xD8 / 8])(srv, num) == obj) return num;
    return 0;
}
// the other players' avatars: how many there are, *only = the avatar when there is exactly one
static int OtherAvatars(int *only)
{
    void **srv = *(void ***)(g_img + RVA_NETWORKING_SRV);
    *only = 0;
    if (!srv || !NetActive()) return 0;
    typedef int (*F)(void *, int);
    int me = MyNum(), player = *(volatile int *)(g_img + RVA_PLAYER_OBJ), n = 0;
    for (int num = 1; num <= AVM_MAX; num++) {
        if (num == me) continue;
        int a = ((F)(*(void ***)srv)[0xD8 / 8])(srv, num);
        if (a && a != player) { n++; *only = a; }
    }
    if (n != 1) *only = 0;
    return n;
}
static int IsOwnShot(int obj)
{
    if (!obj) return 0;
    for (int i = 0; i < 64; i++) if (g_ownShots[i] == obj) return 1;
    return 0;
}
// a twin shot or something it made (a fire arrow's explosion, a gas arrow's cloud): follow the blame a few steps
static int FromTwinShot(int obj)
{
    for (int i = 0; i < 4 && obj; i++) {
        if (IsOwnShot(obj)) return 1;
        int up = CulpritRoot(obj);
        if (up == obj) break;
        obj = up;
    }
    return 0;
}
static void __cdecl CmdOwnShot(const char *arg)   // mission script: a shot with a twin on the other copy (ours, or a relayed one)
{
    int o = arg ? atoi(arg) : 0;
    if (o) g_ownShots[InterlockedIncrement(&g_ownShotN) & 63] = o;
}
static void __cdecl CmdCredit(const char *arg)    // mission script (host): "<flag> [<player number>]" a flag another player earned here (seen by an AI)
{
    char name[40] = ""; int num = 0;
    if (!arg || sscanf_s(arg, "%39s %d", name, (unsigned)sizeof name, &num) < 1) return;
    if (!strcmp(name, "DrAchDetected") || !strcmp(name, "DrAchStealHammerDetected")) { SesCreditSend(num, name, 1); Log("combat: credit to player %d: %s", num, name); }
}
// 4-player phase 1: one stand-in per other player's avatar ("<avatar> <stand-in>"; 0 = none). g_koSource is the
// first one: the session has one partner until phase 2 gives each knockout its sender.
static struct { int av, src; } g_koSrcs[AVM_MAX];
// review: a new mission's avatars start afresh (the slots filled up mission by mission; a reused id kept the old state)
static void AvStReset(void)
{
    memset(g_avm, 0, sizeof g_avm);
    memset(g_koSrcs, 0, sizeof g_koSrcs); g_koSource = 0;
}
// phase 2: the stand-in for engine player num's knockouts (their avatar's); the first one when num isn't known
static int KoSourceFor(int num)
{
    void **srv = *(void ***)(g_img + RVA_NETWORKING_SRV);
    int av = 0;
    typedef int (*F)(void *, int);
    if (num > 0 && srv && NetActive()) __try { av = ((F)(*(void ***)srv)[0xD8 / 8])(srv, num); } __except (EXCEPTION_EXECUTE_HANDLER) { av = 0; }
    if (av) for (int i = 0; i < AVM_MAX; i++) if (g_koSrcs[i].av == av && g_koSrcs[i].src) return g_koSrcs[i].src;
    // review 2: a known sender without a stand-in yet (a late joiner's first seconds) gets nobody's: the knockout is
    // dropped (credited through another player's stand-in it went to them)
    if (num > 0) { Log("combat: no stand-in for player %d's avatar %d yet - their knockout is dropped", num, av); return 0; }
    return g_koSource;
}
static void __cdecl CmdKoSource(const char *arg)  // mission script: the stand-in that sources a player's knockouts
{
    int av = 0, o = 0;
    if (!arg || sscanf_s(arg, "%d %d", &av, &o) != 2 || av <= 0) { Log("ERROR tfcoop_kosrc: '%s' is not <avatar> <stand-in>", arg ? arg : ""); return; }
    int slot = -1;
    for (int i = 0; i < AVM_MAX; i++) if (g_koSrcs[i].av == av) slot = i;
    for (int i = 0; i < AVM_MAX && slot < 0; i++) if (!g_koSrcs[i].av) slot = i;
    if (slot < 0) { Log("ERROR combat: no room for avatar %d's knockout stand-in", av); return; }
    if (g_koSrcs[slot].src != o) Log("combat: knockouts from avatar %d are sourced by stand-in %d", av, o);
    g_koSrcs[slot].av = o ? av : 0; g_koSrcs[slot].src = o;
    int first = 0;
    for (int i = 0; i < AVM_MAX && !first; i++) if (g_koSrcs[i].av) first = g_koSrcs[i].src;
    g_koSource = first;
}
static void __cdecl CmdIds(const char *arg)       // mission script: "<Knockout stimulus>"
{
    int k = arg ? atoi(arg) : 0;
    if (k && k != g_koStim) { g_koStim = k; Log("combat: Knockout stimulus is %d", k); }
}
static void CombatLog(const char *fmt, int a, int b, int c)   // fmt: three %d at most
{
    if (InterlockedIncrement(&g_combatLogs) <= 60) Log(fmt, a, b, c);
}

// (1) client side: a knockout on a proxy that the game is about to skip
static void __cdecl FxDispatchHook(unsigned char *table, unsigned idx, unsigned char *ev, int *par)
{
    if (!g_koStim || !NetActive() || !ev || !par) return;
    __try {
        unsigned char *ent = *(unsigned char **)(table + 0x50) + (size_t)idx * 0x98;
        if (memcmp(ent, "Knockout", 9) != 0) return;
        if (*(unsigned *)(ent + 0x80) & 8) return;            // runs on proxies anyway
        int target = *(int *)(ev + 0x10), src = par[1];
        unsigned char *se = *(unsigned char **)ev;
        int stim = *(int *)(se + 0x10); float inten = *(float *)(se + 0x14);
        if (stim != g_koStim || !IsProxyObj(target)) return;
        if (!IsMelee(src) && src != *(volatile int *)(g_img + RVA_PLAYER_OBJ)) return;   // our blackjack only
        ULONGLONG now = GetTickCount64();
        if (target == g_lastKoObj && now - g_lastKoAt < 500) return;
        g_lastKoObj = target; g_lastKoAt = now;
        if (RVA_ON_GROUND) {   // v40: optional
            __try { g_koAir = ((int (*)(int))(g_img + RVA_ON_GROUND))(*(volatile int *)(g_img + RVA_PLAYER_OBJ)) == 0; g_koAirAt = now; }
            __except (EXCEPTION_EXECUTE_HANDLER) { g_koAirAt = 0; }
        }
        SesStimSend(target, stim, inten);
        Log("combat: our knockout on %d (stimulus %d, %.4f, by %d) goes to its owner", target, stim, inten, src);
    } __except (EXCEPTION_EXECUTE_HANDLER) {}
}

// (2) our shots' damage on a proxy is not forwarded: the relayed copy does it over there
// Only what the other copy can't simulate is sent: a hit by the weapon in our own hand (or by us). Shots are
// relayed both ways, and what they make (a fire arrow's explosion, a gas cloud) happens over there too - the
// game blames those on the shooter directly (run b4: FireArrowExplosion -> player), so they can't be told from
// the arrow by blame; guards falling or burning run on their owner's copy anyway.
static int g_melee[8];
static int IsMelee(int obj) { for (int i = 0; obj && i < 8; i++) if (g_melee[i] == obj) return 1; return 0; }
static void __cdecl CmdMelee(const char *arg)   // mission script: our melee weapons' object ids
{
    int v[8] = { 0 }, n = 0; const char *p = arg ? arg : "";
    while (*p && n < 8) { while (*p == ' ') p++; if (!*p) break; v[n++] = atoi(p); while (*p && *p != ' ') p++; }
    if (memcmp(v, g_melee, sizeof v) != 0) { memcpy(g_melee, v, sizeof v); Log("combat: melee weapons %d %d %d", v[0], v[1], v[2]); }
}
static int __cdecl DmgFilterGate(int victim, int culprit, int *dmg)
{
    if (!NetActive() || *(volatile int *)(g_img + RVA_DMG_FROMNET) || !dmg) return 0;
    __try {
        if (!IsProxyObj(victim)) return 0;
        if (culprit && (culprit == *(volatile int *)(g_img + RVA_PLAYER_OBJ) || IsMelee(culprit))) return 0;   // forwarded as before
        CombatLog("combat: damage %d on proxy %d by %d stays here - the owner's copy simulates its cause", *dmg, victim, culprit);
        *dmg = 0;
        return 2;   // the trampoline returns 1 (handled, nothing sent)
    } __except (EXCEPTION_EXECUTE_HANDLER) { return 0; }
}

// 4-player review: the sender of the net message being handled now. cNetMsg::HandleMsg (RVA_NETMSG_HANDLE, vtable
// slot 3: this, message, size, fromPlayer) unpacks the parameters and calls the descriptor's handler (+0x20) itself;
// the sender reaches a handler only when its descriptor asks for it (flag 0x20: appended as the last parameter), and
// "Damage By Local Object" doesn't. So its entry keeps fromPlayer for DmgNetRecv. Game thread only.
static volatile int g_msgFrom;
static volatile long g_msgFromLogs;
static const unsigned char NMH_BYTES[5] = { 0x48, 0x89, 0x5C, 0x24, 0x08 };   // mov [rsp+8],rbx
static void __cdecl NetMsgFromHook(void *msg, void *data, unsigned long long size, int from)
{
    (void)msg; (void)data; (void)size;
    g_msgFrom = from;
}

// Archetypes are each copy's own (4-player batch; user-reported client shop, then the Item Looks question). The engine
// networks property changes on archetypes (obj < 0) like those on world objects: cObjectNetworking::IsProxy
// (RVA_OBJNET_ISPROXY) answers "proxy" for EVERY archetype on a client, so cStoredProperty::Set (0x4CE440 in 1.1.7314)
// only forwarded a client's change to the host and never set it here; on the host a change was set and broadcast
// (listener 0x4CED90 -> RVA_PROPNET_SEND) to every client. Found: (1) a client's own briefing and shop run in its own
// copy of the next mission, where the mods' names, descriptions, prices and models set on their archetypes at load
// were dropped (blank shop rows, skull icons, tips named "Scroll"; runs s2-s5); (2) in a mission a client's change
// reached the host and came back to everyone (run il1: a client's Rope Arrow model changed the host's and its own a
// moment later) - so every per-player archetype change (Item Looks, ThiefEE's cutscene PickDist on "Physical") leaked
// to all players. Every copy loads the same game data and runs the same mods with the host's settings, so archetypes
// are now local everywhere: never a proxy (set here), never sent (RVA_PROPNET_SEND refuses obj < 0). World objects
// are untouched. Audit: our mods change archetypes only in their load-time setup; T1 Fixed none; ThiefEE through
// SetLocal (already local) plus that cutscene value. Each refused send is logged (first 40, with the property's name),
// so a change some mod or the game makes only on one copy shows up in the log.
static volatile long g_archLocalLogs, g_archSendLogs;
static const unsigned char ISPROXY_BYTES[5] = { 0x48, 0x89, 0x5C, 0x24, 0x08 };   // mov [rsp+8],rbx
static int __cdecl IsProxyGate(void *objnet, int obj)   // 1: IsProxy returns false (the trampoline's "use result" 3)
{
    (void)objnet;
    if (obj >= 0) return 0;
    if (InterlockedIncrement(&g_archLocalLogs) == 1) Log("net: archetypes are this copy's own (first asked: %d)", obj);
    return 1;
}
static const unsigned char PROPSEND_BYTES[5] = { 0x48, 0x89, 0x5C, 0x24, 0x18 };   // mov [rsp+18h],rbx
static int __cdecl PropSendGate(unsigned char *pn, int obj, void *value, unsigned flags)   // 1: not sent (returns 0)
{
    (void)value;
    if (obj >= 0) return 0;
    if (InterlockedIncrement(&g_archSendLogs) <= 40) {
        char name[17] = "?";
        __try { const char *n = (const char *)(*(unsigned char **)(pn + 0x10) + 8); memcpy(name, n, 16); name[16] = 0; }
        __except (EXCEPTION_EXECUTE_HANDLER) { strcpy_s(name, sizeof name, "?"); }
        Log("net: archetype %d property \"%s\" changed here - not sent (flags 0x%X)", obj, name, flags);
    }
    return 1;
}

// (3) forwarded damage: blame the sender's avatar instead of nobody
static int __cdecl DmgNetRecv(int victim, int culprit, void *dmg)
{
    (void)dmg;
    if (culprit) return culprit;
    // 4-player review: the sender's avatar (HandleMsg's fromPlayer: their player object here, or a player number);
    // with one other player and no sender known, that player's
    int from = g_msgFrom, av = 0, n = 0;
    __try {
        if (from > 0 && AvatarNum(from)) av = from;
        else if (from > 0 && from <= AVM_MAX && from != MyNum()) {
            void **srv = *(void ***)(g_img + RVA_NETWORKING_SRV);
            typedef int (*F)(void *, int);
            if (srv) av = ((F)(*(void ***)srv)[0xD8 / 8])(srv, from);
            if (av == *(volatile int *)(g_img + RVA_PLAYER_OBJ)) av = 0;
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { av = 0; }
    if (InterlockedIncrement(&g_msgFromLogs) <= 5) Log("combat: forwarded damage on %d, message sender %d -> avatar %d", victim, from, av);
    if (av) { CombatLog("combat: damage from player %d on %d: blamed on their avatar", AvatarNum(av), victim, av); return av; }
    __try { n = OtherAvatars(&av); } __except (EXCEPTION_EXECUTE_HANDLER) { av = 0; }
    if (av) CombatLog("combat: damage from the other player on %d: blamed on their avatar %d", victim, av, 0);
    else if (n > 1) CombatLog("combat: damage from another player on %d: %d other players, sender unknown - left unblamed", victim, n, 0);
    return av ? av : culprit;
}

// v16 carrying bodies (runs cb1-cb12). Picking a body up hands it to the carrier's copy (FrobPickup: TakeOver,
// then ContainSys Add), and the ghost code never moves an AI's ghost to the new owner (0x18F3A0 returns early
// for AIs). So on the client: its copy of the guard still had the standing guard's AI (only the owner's copy ran
// the knockout: mode Normal, a standing guard's shape), the drop failed the placement check or the guard stood
// up, and the stale remote ghost pulled the copy back to where it was picked up; the host never saw it move.
// Now bodies stay with the host: the client's script asks the host to take each body it picks up back
// (tfcoop_takeover), and the client's own drop is refused here - the game puts the body back in its hands; the
// script then lets go of its copy (the client's contents are its own to change) and the host, once the
// avatar no longer holds the body, puts it down in front of the avatar with the game's throw (tfcoop_throw).
// The host's ghost then moves the client's copy to where it landed.
// RVA_THROW_OBJ: bool (thrower, obj, float force): place a carried object in front of the thrower
static const unsigned char THROWOBJ_BYTES[7] = { 0x48, 0x8B, 0xC4, 0x48, 0x89, 0x58, 0x08 };
static volatile long g_bodyLogs;
static int __cdecl BodyThrowGate(int who, int obj)
{
    if (!NetActive() || MyNum() == 1) return 0;
    __try {
        if (!((int (*)(int))(g_img + RVA_IS_AI))(obj)) return 0;
        if (InterlockedIncrement(&g_bodyLogs) <= 40) Log("body: our drop of %d (by %d) goes to the host", obj, who);
        return 1;   // the throw returns 0: the caller puts the body back in our hands
    } __except (EXCEPTION_EXECUTE_HANDLER) { return 0; }
}
static void __cdecl CmdTakeover(const char *arg)   // mission script (host): a body the client picked up stays ours
{
    int o = arg ? atoi(arg) : 0;
    void *on = *(void **)(g_img + RVA_OBJNET);
    if (!o || !on || !IsProxyObj(o)) return;
    __try { ((void (*)(void *, unsigned long long))(*(void ***)on)[0x68 / 8])(on, (unsigned)o); Log("body: %d taken back (proxy now %d)", o, IsProxyObj(o)); }
    __except (EXCEPTION_EXECUTE_HANDLER) { Log("body: taking %d back failed", o); }
}
// RVA_DROP_FORCE: float: the Drop key's force
static void __cdecl CmdThrow(const char *arg)      // mission script (host): "<thrower> <obj>", as the Drop key throws
{
    int who = 0, o = 0;
    if (!arg || sscanf_s(arg, "%d %d", &who, &o) != 2 || !who || !o) return;
    unsigned char r = 0;
    __try { r = ((unsigned char (*)(int, int, float))(g_img + RVA_THROW_OBJ))(who, o, *(volatile float *)(g_img + RVA_DROP_FORCE)); }
    __except (EXCEPTION_EXECUTE_HANDLER) { Log("body: putting %d down failed", o); return; }
    Log("body: %d put down in front of %d: %s", o, who, r ? "yes" : "no room");
}

// --- v35: lock knobs in co-op -----------------------------------------------------------------------------------
// Picking a lock turns its knob: the pick code (0x443890) sets the knob's target angle (RVA_LOCK_KNOB: lock, a
// fraction 0..1 of the way through its pins and stages) and the lock tweq moves it there. That runs on the picker's
// own copy only, so the partner never saw the knob turn. Each copy's own knob angles go to the other copy through
// the script (quest values tp_coop_knobobj / tp_coop_knob = fraction x 1000, TfcAvAct "knob", tfcoop_knob), which
// sets the same angle on its copy of the lock. (Run pc5: a lock whose PickCfg has 0 pins gives NaN angles - only
// angles from 0 to 1.5 are passed on.)
static volatile int g_knobFromCmd;
static void __cdecl LockKnobEnter(int lock, float frac)
{
    if (g_knobFromCmd || !NetActive() || !(frac >= 0.0f && frac <= 1.5f)) return;   // the partner's angle (tfcoop_knob) isn't sent back
    // v36 (review): the knob function has a second caller besides the pick code (old build 0x466FCD region: a lock's
    // state changing, e.g. the door and lock sync unlocking our copy) that sets exactly 0 or 1; the pick code adds a
    // random jitter on nearly every frame. Exact 0 / 1 are not our picking (at most the first and last angle of a pick
    // are lost).
    if (frac == 0.0f || frac == 1.0f) return;
    g_knobObj = lock; g_knobPermille = (int)(frac * 1000.0f + 0.5f); g_knobAt = GetTickCount64();
}
// tfcoop_knob <lock> <permille> (mission script): the partner's knob angle on our copy of the lock
static void __cdecl CmdKnob(const char *arg)
{
    int lock = 0, pm = 0;
    if (!RVA_LOCK_KNOB || !arg || sscanf_s(arg, "%d %d", &lock, &pm) != 2 || lock <= 0 || pm < 0 || pm > 1500) return;
    g_knobFromCmd = 1;
    __try { ((unsigned long long (*)(int, float))(g_img + RVA_LOCK_KNOB))(lock, (float)pm / 1000.0f); }
    __except (EXCEPTION_EXECUTE_HANDLER) { Log("lock knob: setting %d failed", lock); }
    g_knobFromCmd = 0;
}
static void InstallLockKnobs(unsigned char *img)
{
    static const unsigned char bKnob[6] = { 0x40, 0x56, 0x48, 0x83, 0xEC, 0x40 };        // push rsi / sub rsp,40h
    if (!RVA_LOCK_KNOB) { Log("lock knob: the knob function wasn't found in this game version - the partner won't see lock knobs turn"); return; }
    if (!EntryDetourLen(img + RVA_LOCK_KNOB, bKnob, 6, (void *)LockKnobEnter, 0, 0x10, "lock knob (angle)"))
        Log("lock knob: no hook - the partner won't see lock knobs turn");
}

// tests: a world frob by the local player, as the Use button sends it (0x41DE90 with no tool in hand builds this
// message and passes it to 0x460A20, which runs it here or sends FrobReq to the object's host)
static void __cdecl CmdFrob(const char *arg)
{
    int o = arg ? atoi(arg) : 0;
    if (!o) return;
    if (!RVA_FROB_SEND) { Log("tests: frob isn't in this game version"); return; }   // v40: optional
    // ms held (0 = only pressed: 0x460C50 just notes it; the release with the time held acts), source object,
    // destination object, source location (0 world), destination location (3 none), frobber, flags
    int msg[7] = { 50, o, 0, 0, 3, *(volatile int *)(g_img + RVA_PLAYER_OBJ), 0 };
    __try { ((void (*)(int *))(g_img + RVA_FROB_SEND))(msg); Log("tests: frob of %d by %d sent", o, msg[5]); }
    __except (EXCEPTION_EXECUTE_HANDLER) { Log("tests: frob of %d failed", o); }
}

// RVA_DROP_ITEM: the Drop key's command (no arguments)
static void __cdecl CmdDrop(void)
{
    if (!RVA_DROP_ITEM) { Log("tests: drop isn't in this game version"); return; }   // v40: optional
    __try { ((void (*)(void))(g_img + RVA_DROP_ITEM))(); Log("tests: drop"); }
    __except (EXCEPTION_EXECUTE_HANDLER) { Log("tests: drop failed"); }
}

// (4) stats for the partner
static void __cdecl KoReactionHook(void *ev, int *par)
{
    (void)ev;
    if (!NetActive() || !par) return;
    __try {
        int num = AvatarNum(CulpritRoot(par[1]));
        if (num) { SesCreditSend(num, "DrSKnockout", 1); Log("combat: player %d knocked out %d", num, par[0]); }
    } __except (EXCEPTION_EXECUTE_HANDLER) {}
}
static void __cdecl DmgEventHook(unsigned char *ev)
{
    if (!NetActive() || !ev) return;
    __try {
        int kind = *(int *)(ev + 0x10), victim = *(int *)(ev + 0x14), culprit = *(int *)(ev + 0x18);
        if (kind != 2 && kind != 4) return;
        int num = AvatarNum(CulpritRoot(culprit));
        if (!num || AvatarNum(victim)) return;
        if (!((int (*)(int))(g_img + RVA_IS_AI))(victim)) return;   // guards and other AIs only (no friendly fire)
        if (kind == 2) {
            int amt = **(int **)(ev + 0x20);
            if (amt > 0) SesCreditSend(num, "DrSDmgDealt", amt);
            return;
        }
        const char *stat = "DrSKills";
        {
            void **prop = *(void ***)(g_img + RVA_AIFLAGS_PROP);
            int v = 0, got = 0;
            typedef int (*G)(void *, int, int *);
            if (prop) got = ((G)(*(void ***)prop)[0xA0 / 8])(prop, victim, &v);
            stat = (got && (v & 1)) ? "DrSInnocent" : (got && (v & 0x10)) ? "DrSRobotsKilled" : "DrSKills";
        }
        SesCreditSend(num, stat, 1);
        Log("combat: player %d killed %d (%s)", num, victim, stat);
    } __except (EXCEPTION_EXECUTE_HANDLER) {}
}

// (5) the sneak-attack bonus for the partner's shots: the damage filter 0x44A880 multiplies damage on an AI that
// isn't aware yet (level below 2) by (100 + [0x19D0AD0])% and counts a backstab - but only for a culprit that is
// or traces to the local player. The relayed copy of the partner's arrow traces to their avatar, so it hit for
// 1-2 where the same arrow from the host's own bow did 5 (run b6). Same rule here, for the partner's avatar;
// damage that arrived over the network is skipped (the sender's copy applied its bonus before sending).
// RVA_AWARE_PROP: property*: vtable +0xB8 Get(obj, &data, 0); *(int *)data = awareness level
// RVA_SNEAK_BONUS: percent
static const unsigned char SNEAK_BYTES[5] = { 0x48, 0x89, 0x5C, 0x24, 0x08 };
static void __cdecl SneakHook(int victim, int culprit, int *dmg)
{
    if (!NetActive() || !dmg || *dmg <= 0 || !culprit || *(volatile int *)(g_img + RVA_DMG_FROMNET)) return;
    __try {
        int num = AvatarNum(culprit);
        if (!num) num = AvatarNum(CulpritRoot(culprit));
        if (!num || IsProxyObj(victim)) return;   // another player's, on our own objects only (damage on a proxy stays local)
        void **prop = *(void ***)(g_img + RVA_AWARE_PROP);
        int *data = NULL;
        typedef int (*G)(void *, int, int **, int);
        if (!prop) return;
        ((G)(*(void ***)prop)[0xB8 / 8])(prop, victim, &data, 0);
        if (!data || *data >= 2) return;
        int before = *dmg;
        *dmg = ((*(volatile int *)(g_img + RVA_SNEAK_BONUS) + 100) * *dmg) / 100;
        SesCreditSend(num, "DrSBackStabs", 1);
        CombatLog("combat: a sneak attack by player %d: %d -> %d", num, before, *dmg);
    } __except (EXCEPTION_EXECUTE_HANDLER) {}
}

// v40: the achievement addresses are optional: without them the partner's knockouts still count, the checks don't run
static int AchSigs(void) { return RVA_STAT_GET && RVA_ACH_REQUEST && RVA_ACH_SRV_OBJ && RVA_ACH_MAIN && RVA_ON_GROUND; }
static void AchKnockoutCredited(void)   // game thread: a knockout of ours, run on the partner's copy, was credited
{
    if (!AchSigs()) return;
    __try {
        typedef int (*GetFn)(const char *);
        typedef int (*UnlFn)(void *, const char *);
        GetFn get = (GetFn)(g_img + RVA_STAT_GET);
        UnlFn unlock = (UnlFn)(g_img + RVA_ACH_REQUEST);
        void *srv = g_img + RVA_ACH_SRV_OBJ;
        ULONGLONG now = GetTickCount64();
        int recent = g_koAirAt && now - g_koAirAt < 3000, air = recent ? g_koAir : 0, player = *(volatile int *)(g_img + RVA_PLAYER_OBJ);
        if (!recent && player) air = ((int (*)(int))(g_img + RVA_ON_GROUND))(player) == 0;
        g_koAirAt = 0;
        if ((unsigned char)((int (*)(void))(g_img + RVA_ACH_MAIN))() != 1) return;
        if (get("DrSKnockout") + get("DrSCmKnockout") > 49) unlock(srv, "TTDPR_PLEASENT_DREAMS");
        if (air) {
            ((void (*)(const char *, int, int))(g_img + RVA_STAT_ADD))("DrSAerials", 1, 0);
            Log("combat: that knockout was aerial (DrSAerials now %d)", get("DrSAerials"));
            if (get("DrSAerials") + get("DrSCmAerials") > 9) unlock(srv, "TTDPR_AERIAL_ASSAULT");
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("ach: knockout checks faulted"); }
}

// "You've Been Warned" (Assassins, miss05): the status manager's "no one saw you leave after you got Ramirez" win
// (miss05 0x3BBD0) asks for it when this copy's DrAchStolePurse is set. "Detected" reaches that manager from the AIs,
// which run on the host only, so a client's own manager could take this path after being seen. In a co-op game the
// host's path decides: the host runs it as usual and tells the client, which asks for the achievement if it took
// the purse itself; the client's own path is skipped.
static const unsigned char M05_ESCAPE_BYTES[5] = { 0x48, 0x89, 0x5C, 0x24, 0x08 };   // mov [rsp+8],rbx
static HMODULE g_m05; static ULONGLONG g_m05Check;
static unsigned char *g_m05Tramp; static int g_m05Bad;   // v40: the trampoline for this load address; the code isn't ours
static int __cdecl M05EscapeWin(void *self)
{
    (void)self;
    if (!NetActive() || !SesPeer()) return 0;
    if (SesRole() == 1) { SesCreditSend(0, "AchEscapeUnseen", 1); Log("ach: Assassins - the host's \"no one saw you leave\" win; the clients are told"); return 0; }
    Log("ach: Assassins - the client's own \"no one saw you leave\" path skipped (the host's copy decides)");
    return 1;   // gate: the original doesn't run (it returns nothing)
}
static void M05Watch(void)   // game thread: hook the Assassins mission DLL while it is loaded
{
    ULONGLONG now = GetTickCount64();
    if (now - g_m05Check < 1000) return;
    g_m05Check = now;
    HMODULE m = GetModuleHandleA("miss05-windows-x86_64.dll");
    if (!m) return;
    if (m != g_m05) {   // another load address: resolve again, a new trampoline
        g_m05 = m; g_m05Tramp = NULL; g_m05Bad = 0;
        if (SigResolve((unsigned char *)m, 1)) { g_m05Bad = 1; Log("ach: Assassins mission code not recognised - its escape-win hook is left out"); return; }
    }
    if (g_m05Bad) return;
    // v40 (audit 2.20): checked by the jump itself, not by the handle: a reload at the same address (a quick load) is a
    // fresh copy of the DLL without our jump; its trampoline is still right for it (same code, same place), so no new one
    unsigned char *at = (unsigned char *)m + M05_RVA_ESCAPE_WIN;
    int ours = 0, orig = 0;
    __try { ours = at[0] == 0xE9 && g_m05Tramp && at + 5 + *(int *)(at + 1) == g_m05Tramp; orig = memcmp(at, M05_ESCAPE_BYTES, 5) == 0; }
    __except (EXCEPTION_EXECUTE_HANDLER) { return; }
    if (ours) return;
    if (!orig) { g_m05Bad = 1; Log("ERROR ach: the Assassins escape win's first bytes aren't as expected - hook left out"); return; }
    if (!g_m05Tramp) g_m05Tramp = EntryTramp(at, M05_ESCAPE_BYTES, 5, (void *)M05EscapeWin, 0, 3, "ach (Assassins escape win)");
    if (!g_m05Tramp || !WriteJump(at, g_m05Tramp, 5, "ach (Assassins escape win)")) { g_m05Bad = 1; return; }
    Log("ach: Assassins escape-win hook in");
}
static void AchEscapeUnseen(void)   // client: the host's "no one saw you leave" win
{
    if (!AchSigs()) return;
    __try {
        typedef int (*GetFn)(const char *);
        if ((unsigned char)((int (*)(void))(g_img + RVA_ACH_MAIN))() != 1) return;
        int stole = ((GetFn)(g_img + RVA_STAT_GET))("DrAchStolePurse");
        Log("ach: the host's Assassins win without being seen; we took the purse: %s", stole == 1 ? "yes" : "no");
        if (stole == 1) ((int (*)(void *, const char *))(g_img + RVA_ACH_REQUEST))(g_img + RVA_ACH_SRV_OBJ, "TTDPR_YOUVE_BEEN_WARNED");
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("ach: Assassins check faulted"); }
}

// game thread, every frame: run what the partner sent (knockouts to replay, stats to add)
// v40 (audit 1.3): the partner's messages are checked first. A knockout: the Knockout stimulus only, a finite
// intensity in range, on an AI of ours (not a proxy), at most a few a second. A credit: only the names this proxy
// sends, each with its own cap per message and per 10 s (a modified partner could add 100000 knockouts and unlock
// achievements here).
typedef struct { const char *name; int maxEach, maxPer10s; int n; ULONGLONG since; } CreditRule;
static CreditRule g_creditRules[] = {
    { "DrSKnockout", 2, 8 }, { "DrSDmgDealt", 500, 60 }, { "DrSKills", 1, 8 }, { "DrSInnocent", 1, 8 },
    { "DrSRobotsKilled", 1, 8 }, { "DrSBackStabs", 1, 8 }, { "DrAchDetected", 1, 4 }, { "DrAchStealHammerDetected", 1, 4 },
    { "AchEscapeUnseen", 1, 1 },
};
static int g_stimN[9]; static ULONGLONG g_stimSince[9];   // review 2: per sending player (0 = not known)
static volatile long g_refusedLogs;
static void Refused(const char *what, const char *name, int a, double b)
{
    if (InterlockedIncrement(&g_refusedLogs) <= 30) Log("ERROR partner message refused: %s (%s %d %.2f)", what, name, a, b);
}
static int StimOk(int obj, int stim, float inten, int num)
{
    // v41 (review): until the script has sent tfcoop_kosrc there is no stand-in source. That's the mission's start-up,
    // not hostile input: such a knockout is dropped without counting toward the limit, and logged once a session.
    if (g_koSource <= 0) {
        if (InterlockedExchange(&g_koEarlyLogged, 1) == 0)
            Log("combat: a knockout from the partner on %d came before the stand-in source was set (mission start-up) - dropped", obj);
        return 0;
    }
    ULONGLONG now = GetTickCount64();
    int q = (num > 0 && num < 9) ? num : 0;
    if (now - g_stimSince[q] > 1000) { g_stimSince[q] = now; g_stimN[q] = 0; }
    if (++g_stimN[q] > 4) { Refused("knockouts too fast", "obj", obj, inten); return 0; }
    if (!g_koStim || stim != g_koStim) { Refused("not the Knockout stimulus", "stim", stim, inten); return 0; }
    // review 2: 0 is a real knockout - the sender's game had already picked the Knockout effect for it (run r2g: a
    // blackjack swing came as 0.0000 and was refused, the next as ~0 went through). NaN fails both tests.
    if (!(inten >= 0.0f && inten <= 100.0f)) { Refused("knockout intensity out of range", "obj", obj, inten); return 0; }
    if (obj <= 0) { Refused("no object", "obj", obj, inten); return 0; }
    int ai = 0, proxy = 1;
    __try { ai = ((int (*)(int))(g_img + RVA_IS_AI))(obj); proxy = IsProxyObj(obj); } __except (EXCEPTION_EXECUTE_HANDLER) { ai = 0; }
    if (!ai || proxy) { Refused("knockout target isn't an AI run here", "obj", obj, inten); return 0; }
    return 1;
}
static int CreditOk(const char *name, int amount)
{
    for (int i = 0; i < (int)(sizeof g_creditRules / sizeof g_creditRules[0]); i++) {
        CreditRule *r = &g_creditRules[i];
        if (strcmp(name, r->name)) continue;
        if (amount <= 0 || amount > r->maxEach) { Refused("credit amount out of range", name, amount, 0); return 0; }
        ULONGLONG now = GetTickCount64();
        if (now - r->since > 10000) { r->since = now; r->n = 0; }
        if (++r->n > r->maxPer10s) { Refused("credits too fast", name, amount, 0); return 0; }
        return 1;
    }
    Refused("unknown credit", name, amount, 0);
    return 0;
}
static void CombatTick(void)
{
    int obj, stim, num; float inten;
    while (SesStimTake(&obj, &stim, &inten, &num)) {
        if (!StimOk(obj, stim, inten, num)) continue;
        // The source is a stand-in kept at that player's avatar (blamed on it through CulpableFor), never the avatar
        // itself: the knockout's effects strip the source's physics - with a player as the source that player could
        // no longer walk (runs k1/k2), with the avatar its body would go. Phase 2: the sender's own stand-in.
        int src = KoSourceFor(num);
        if (!src) continue;   // review 2: no stand-in for that player yet (logged)
        void **srv = *(void ***)(g_img + RVA_ACTREACT_SRV);
        if (!srv) { Log("ERROR combat: partner's knockout on %d dropped (no ActReact service)", obj); continue; }
        __try {
            typedef int (*SF)(void *, int, int, float, int);
            int r = ((SF)(*(void ***)srv)[0x30 / 8])(srv, obj, stim, inten, src);
            Log("combat: the partner's knockout on %d run here (stimulus %d, %.4f, stand-in source %d) -> %d", obj, stim, inten, src, r);
        } __except (EXCEPTION_EXECUTE_HANDLER) { Log("ERROR combat: stimulating %d failed", obj); }
    }
    M05Watch();
    char name[40]; int amount;
    while (SesCreditTake(name, sizeof name, &amount)) {
        if (!CreditOk(name, amount)) continue;
        if (!strcmp(name, "AchEscapeUnseen")) { AchEscapeUnseen(); continue; }
        __try { ((void (*)(const char *, int, int))(g_img + RVA_STAT_ADD))(name, amount, 0); } __except (EXCEPTION_EXECUTE_HANDLER) { Log("ERROR combat: adding %s faulted", name); }
        Log("combat: credited by the partner's copy: %s +%d", name, amount);
        if (!strcmp(name, "DrSKnockout")) for (int k = 0; k < amount; k++) AchKnockoutCredited();   // one check per knockout (at most 2)
    }
}

// --- v24: Taffer's Tools' Grave Dust in co-op ------------------------------------------------------------
// Single player makes every undead Neutral while the dust works. In co-op that would cover both players: an AI
// has one team for everyone. Two checks decide whether an AI fights someone (found with Ghidra, 12 December
// 2026): 0x3D6BB0, an AI's "hostile to this target?" (a virtual of the AI; rcx = the AI, whose object id is
// at *(int **)(rcx + 0x18), rdx = the target): same team or Neutral = no, then the AI's non-hostile setting;
// and 0x411170 (obj1, obj2), the plain team comparison many AI parts use: 0 enemies, 1 same team, 2 indifferent.
// (Putting the player on the undead's team doesn't work: guards then stop fighting them too.) The host's script
// sends the dusted players (tfcoop_dust): both checks then answer "not hostile" / "indifferent" for an AI on the
// undead team and a dusted player, unless that player has hurt that undead since (it knows them). Everything
// else - guards, the partner without dust - gets the game's own answer.
// RVA_IS_HOSTILE: bool (AI, target)
// RVA_TEAM_CMP: int (obj1, obj2)
// RVA_TEAM_PROP: the "AI_Team" property (cIntegralProperty *): vtable +0xB8 = Get(prop, obj, int *out, 7)
static const unsigned char HOSTILE_BYTES[7] = { 0x40, 0x53, 0x55, 0x56, 0x57, 0x41, 0x56 };   // push rbx, rbp, rsi, rdi, r14
static const unsigned char TEAMCMP_BYTES[5] = { 0x48, 0x89, 0x5C, 0x24, 0x08 };               // mov [rsp+8],rbx
#define DUST_PLAYERS 4
#define DUST_KNOWN 32
typedef struct { int who; int n; int known[DUST_KNOWN]; } DustEntry;
static DustEntry g_dust[DUST_PLAYERS];
static volatile int g_dustN, g_dustTeam = -1, g_dustHooks;
// v25: the script repeats the list every second while anyone is dusted; a list not repeated for DUST_STALE_MS
// (the script stopped, an error) counts as empty, and it's emptied when the mission ends
#define DUST_STALE_MS 10000
static volatile ULONGLONG g_dustStamp;
static char g_dustLast[256];
static int DustLive(void)
{
    return g_dustN > 0 && GetTickCount64() - g_dustStamp < DUST_STALE_MS;
}
static void DustClear(const char *why)
{
    if (g_dustN <= 0) return;
    g_dustN = 0; g_dustLast[0] = 0;
    Log("grave dust: list emptied (%s)", why);
}
static int AiTeam(int obj)   // the AI_Team property as the game reads it (7 = not set)
{
    int out = 7;
    __try {
        void *prop = *(void **)(g_img + RVA_TEAM_PROP);
        if (!prop) return -1;
        typedef void (__cdecl *GetFn)(void *, int, int *, int);
        ((GetFn)((*(void ***)prop)[0xB8 / 8]))(prop, obj, &out, 7);
    } __except (EXCEPTION_EXECUTE_HANDLER) { return -1; }
    return out;
}
static int DustSpares(int ai, int target)   // 1: this AI leaves this target alone
{
    if (!DustLive() || g_dustTeam < 0 || !ai || !target) return 0;
    for (int i = 0; i < g_dustN && i < DUST_PLAYERS; i++) {
        if (g_dust[i].who != target) continue;
        for (int k = 0; k < g_dust[i].n && k < DUST_KNOWN; k++) if (g_dust[i].known[k] == ai) return 0;
        return AiTeam(ai) == g_dustTeam;
    }
    return 0;
}
static int __cdecl HostileGate(void *ai, int target)   // gate: 1 = "not hostile" (returns 0), 0 = the game decides
{
    if (!DustLive()) return 0;
    int obj = 0;
    __try { obj = **(int **)((char *)ai + 0x18); } __except (EXCEPTION_EXECUTE_HANDLER) { return 0; }
    return DustSpares(obj, target) ? 1 : 0;
}
static int __cdecl TeamCmpGate(int a, int b)   // gate: 3 = "indifferent" (returns 2), 0 = the game decides
{
    if (!DustLive()) return 0;
    return (DustSpares(a, b) || DustSpares(b, a)) ? 3 : 0;
}
static void __cdecl CmdDust(const char *arg)   // "<team> <player>[:<a>,<b>...] ..." (nothing after the team = none)
{
    DustEntry d[DUST_PLAYERS]; int n = 0, team = -1; const char *q = arg ? arg : "";
    memset(d, 0, sizeof d);
    while (*q == ' ') q++;
    if (*q) { team = atoi(q); while (*q && *q != ' ') q++; }
    while (*q && n < DUST_PLAYERS) {
        while (*q == ' ') q++;
        if (!*q) break;
        d[n].who = atoi(q); while (*q && *q != ' ' && *q != ':') q++;
        if (*q == ':') {
            q++;
            while (*q && *q != ' ') {
                if (d[n].n < DUST_KNOWN) d[n].known[d[n].n++] = atoi(q);
                while (*q && *q != ' ' && *q != ',') q++;
                if (*q == ',') q++;
            }
        }
        if (d[n].who) n++;
    }
    const char *a = arg ? arg : "";
    g_dustStamp = GetTickCount64();
    if (!strcmp(a, g_dustLast) && g_dustN == n) return;   // the script's once-a-second repeat
    g_dustN = 0;                       // (the gates read only up to g_dustN: emptied first, filled, then set)
    memcpy(g_dust, d, sizeof d);
    g_dustTeam = team;
    g_dustN = n;
    strncpy_s(g_dustLast, sizeof g_dustLast, a, _TRUNCATE);
    Log("grave dust: undead team %d leave alone %d player(s)%s%s", team, n, n ? ": " : "", n ? a : "");
}

// --- v45: Garrett's lines, once on every machine -------------------------------------------------------------
// A voice-over line (cVoiceOverSys::Play, RVA_VO_PLAY) plays its schema's sample; the schemas of Thief's lines carry
// the SchPlayParams network flag (0x100), so the sample also went to the other machines as a plain "Sound" message,
// below their voice-over system. Each machine runs the mission's triggers itself, so a line both players trip (most of
// all at a mission's start) played on each machine AND arrived from the other one: twice. The voice-over system's own
// checks (refuse while a line plays: this+0x28; refuse a line already played: quest value SCHPLAY_<schema>) can't see
// a raw networked sample. Now, in a co-op session, a line plays only on its own machine (the flag is taken off the
// schema just before it plays) and its schema goes to the others (M_VO), whose voice-over system plays it like one of
// their own - with its checks: a line already playing or played there is refused, so each machine hears it once (and
// shows its subtitle). A line that came from another machine isn't sent on again (g_voFromNet).
static const unsigned char VO_BYTES[7] = { 0x4C, 0x8B, 0xDC, 0x49, 0x89, 0x5B, 0x10 };   // mov r11,rsp / mov [r11+10h],rbx
static void *volatile g_voSys;        // the voice-over system (the first Play call's this, else the service manager's)
static volatile int g_voFromNet;      // game thread: Play is running for a line from another machine

static void VoLocalOnly(int schema)   // the schema's samples stay on this machine
{
    void **prop = *(void ***)(g_img + RVA_SCHPLAY_PROP);
    if (!prop) return;
    unsigned *params = NULL;
    __try {
        typedef int (*GetFn)(void *, int, unsigned **);
        if (((GetFn)(*(void ***)prop)[0xA0 / 8])(prop, schema, &params) && params && (*params & 0x100)) {
            *params &= ~0x100u;
            Log("voice: line %d plays on this machine only (sent to the others as a line)", schema);
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { Log("ERROR voice: the play settings of line %d aren't readable", schema); }
}

static void __cdecl VoPlayHook(void *self, void *out, int schema)   // game thread, before every Play
{
    (void)out;
    if (!g_voSys) g_voSys = self;
    if (!CoopInSession()) return;
    VoLocalOnly(schema);
    if (g_voFromNet) return;
    int busy = 1;
    __try { busy = ((void *volatile *)self)[5] != NULL; } __except (EXCEPTION_EXECUTE_HANDLER) { busy = 1; }
    if (busy) return;   // a line is playing: the voice-over system refuses this one here, so it isn't sent either
    SesVoSend(schema);
    Log("voice: line %d played here - sent to the other players", schema);
}

static void *VoSys(void)
{
    if (g_voSys) return g_voSys;
    void **mgr = *(void ** volatile *)(g_img + RVA_SERVICE_MGR), *vo = NULL;
    if (!mgr) return NULL;
    __try {
        typedef int (*QIFn)(void *, const void *, void **);
        typedef unsigned long (*RelFn)(void *);
        if ((*(QIFn **)mgr)[0](mgr, g_img + RVA_IID_VOICEOVER, &vo) != 0) vo = NULL;
        if (vo) (*(RelFn **)vo)[0x10 / 8](vo);   // (the service manager keeps it alive)
    } __except (EXCEPTION_EXECUTE_HANDLER) { vo = NULL; }
    if (vo) g_voSys = vo;
    return vo;
}

static void VoTick(void)   // game thread: the lines other machines played
{
    int schema;
    while (SesVoTake(&schema)) {
        if (!*(volatile int *)(g_img + RVA_PLAYER_OBJ)) { Log("voice: line %d from another player dropped (no mission)", schema); continue; }
        void *vo = VoSys();
        if (!vo) { Log("ERROR voice: line %d from another player dropped (no voice-over system)", schema); continue; }
        void *handle = NULL;
        g_voFromNet = 1;
        __try {
            typedef void *(*PlayFn)(void *, void **, int);
            ((PlayFn)(*(void ***)vo)[0x18 / 8])(vo, &handle, schema);
        } __except (EXCEPTION_EXECUTE_HANDLER) { handle = NULL; Log("ERROR voice: playing line %d failed", schema); }
        g_voFromNet = 0;
        Log("voice: line %d from another player %s", schema, handle ? "plays here" : "refused here (playing or played already)");
    }
}

static void InstallVoice(unsigned char *img)   // DllMain, co-op on
{
    Log("voice: Garrett's lines sent as lines: %d", EntryDetourLen(img + RVA_VO_PLAY, VO_BYTES, 7, (void *)VoPlayHook, 0, 0, "voice (lines)"));
}

static void InstallCombat(unsigned char *img)   // DllMain, co-op on
{
    int a = EntryDetour(img + RVA_FX_DISPATCH, FXD_BYTES, (void *)FxDispatchHook, 0, 0, "combat (effects)");
    int b = EntryDetour(img + RVA_DMG_FILTER, DMGF_BYTES, (void *)DmgFilterGate, 0, 3, "combat (damage filter)");
    int c = EntryDetour(img + RVA_DMG_NETRECV, DMGR_BYTES, (void *)DmgNetRecv, 0, 2, "combat (forwarded damage)");
    int g = EntryDetour(img + RVA_NETMSG_HANDLE, NMH_BYTES, (void *)NetMsgFromHook, 0, 0, "combat (message sender)");   // 4-player review
    Log("combat: message sender hook %d", g);
    Log("net: archetypes local: proxy gate %d, send gate %d", EntryDetour(img + RVA_OBJNET_ISPROXY, ISPROXY_BYTES, (void *)IsProxyGate, 0, 3, "net (archetype proxy)"),
        EntryDetour(img + RVA_PROPNET_SEND, PROPSEND_BYTES, (void *)PropSendGate, 0, 3, "net (archetype send)"));
    int d = EntryDetour(img + RVA_KO_REACTION, KOR_BYTES, (void *)KoReactionHook, 0, 0, "combat (knockout)");
    int e = EntryDetour(img + RVA_DMG_EVENT, DEV_BYTES, (void *)DmgEventHook, 0, 0, "combat (damage events)");
    int f = EntryDetour(img + RVA_SNEAK_FILTER, SNEAK_BYTES, (void *)SneakHook, 0, 0, "combat (sneak attack)");
    Log("combat: hooks effects %d, damage filter %d, forwarded damage %d, knockout %d, damage events %d", a, b, c, d, e);
    Log("combat: sneak attack hook %d", f);
    Log("body: drop gate %d", EntryDetourLen(img + RVA_THROW_OBJ, THROWOBJ_BYTES, 7, (void *)BodyThrowGate, 0, 3 | 0x10, "body (throw)"));
    int h = EntryDetourLen(img + RVA_IS_HOSTILE, HOSTILE_BYTES, 7, (void *)HostileGate, 0, 3, "grave dust (hostile)");
    int t = EntryDetour(img + RVA_TEAM_CMP, TEAMCMP_BYTES, (void *)TeamCmpGate, 0, 3, "grave dust (team compare)");
    g_dustHooks = h && t;
    Log("grave dust: hooks hostile %d, team compare %d", h, t);
}

static void InstallModPictures(unsigned char *img)   // DllMain: no game threads yet
{
    if (!RVA_ZIP_LOAD || !RVA_RML_LOADTEX) { Log("mods page: the picture code isn't where expected - the default pictures stay"); return; }   // v40: optional
    // the zip reader first: if only the note got in, nothing would read it
    if (!EntryDetour(img + RVA_ZIP_LOAD, ZIPLOAD_BYTES, (void *)ZipPathFix, 0, 1, "mods page (zip reader)")) return;
    if (EntryDetour(img + RVA_RML_LOADTEX, LOADTEX_BYTES, (void *)NoteModPicture, 2, 0, "mods page (texture loader)"))
        Log("mods page: pictures of mods in the mods folder enabled");
}

// v26: the exe's addresses, resolved once (DllMain: co-op start-up and the Mods-page pictures both need them)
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

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, LPVOID reserved)
{
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        g_loaderPhase = 1;
        InitializeCriticalSection(&g_codeCs);   // v41: before any WriteCode
        DisableThreadLibraryCalls(inst);
        InitializeCriticalSection(&g_zipCs);
        {
            DWORD gn = GetModuleFileNameA(NULL, g_gameDir, MAX_PATH);
            char *gs = (gn && gn < MAX_PATH) ? strrchr(g_gameDir, '\\') : NULL;
            if (gs) *gs = 0; else g_gameDir[0] = 0;
            PathCheck(g_gameDir);   // v40
        }
        const char *cmd = GetCommandLineA();
        int viaArg = cmd && strstr(cmd, "-multiplayer") != NULL;
        int viaMod = CoopModEnabled();
        if (viaArg || viaMod) {
            InitializeCriticalSection(&g_sesCs);
            OpenLog();
            g_verbose = viaArg || FlagFile("tfcoop_debug.txt");   // v19: before the first lines (the log limit reads it)
            unsigned char *img = (unsigned char *)GetModuleHandleW(NULL);
            Log("tfcoop proxy v45 loaded (%s), image base %p", viaMod ? "tfcoop mod enabled" : "-multiplayer", img);
            Log("start-up: Saved Games folder %s", SaveDir());
            LogSplit(img);   // test runs: each copy's own engine log
            if (g_pathLossy) {   // v40
                Log("ERROR start-up: a folder path has characters outside this PC's code page ('?' above) - co-op can't use it");
                ProxyProblem("Co-op can't use your Saved Games or game folder: its path has characters that the older Windows file functions co-op uses can't read. "
                             "A path with only English letters (for example a game folder on another drive) works.");
            }
            int ok = 1;
            // the engine stops at start-up with an error dialog when it mounts a <game>\local that isn't there
            // (seen 2026-12-09 in a one-copy test without the menu files): only mount it when it exists
            char localDir[MAX_PATH]; DWORD n = GetModuleFileNameA(NULL, localDir, MAX_PATH);
            char *slash = (n && n < MAX_PATH) ? strrchr(localDir, '\\') : NULL;
            DWORD la = INVALID_FILE_ATTRIBUTES;
            if (slash) { strcpy_s(slash + 1, MAX_PATH - (slash + 1 - localDir), "local"); la = GetFileAttributesA(localDir); }
            int haveLocal = la != INVALID_FILE_ATTRIBUTES && (la & FILE_ATTRIBUTE_DIRECTORY);
            // v19/v26: every address is found first (by pattern, tfc_sigs.c). The hooks below check only a few bytes
            // each; at a wrong address those could still match, and the game would crash at the first damage.
            if (!SigsExe()) {
                Log("start-up: this game build's code isn't all where co-op expects it - co-op off, nothing patched but the menu folder");
                __try { if (haveLocal && RVA_LOCAL_CHECK) EarlyPatch(img + RVA_LOCAL_CHECK, LOCAL_OLD, LOCAL_NEW, sizeof LOCAL_OLD, "-local mount"); }
                __except (EXCEPTION_EXECUTE_HANDLER) { }
                ProxyProblem("This Thief update changed the game more than this version of Taffer's Co-op can follow, so co-op is off until the mod is updated. "
                             "Everything else in the game works as normal.");
                g_loaderPhase = 0;
                return TRUE;
            }
            g_img = img;   // v19: set before any hook can run (the combat hooks read it)
            ProxyStatusWrite();   // ok, until something below says otherwise
            __try {
                if (haveLocal) ok &= EarlyPatch(img + RVA_LOCAL_CHECK, LOCAL_OLD, LOCAL_NEW, sizeof LOCAL_OLD, "-local mount");
                else Log("start-up: no local folder next to the exe - not mounting it (the Co-op menu pages are missing)");
                ok &= EarlyPatch(img + RVA_NONET_CTOR, NONET_OLD, NONET_NEW, sizeof NONET_OLD, "no_network (constructor)");
                ok &= EarlyPatch(img + RVA_NONET_INIT, NONET_OLD, NONET_NEW, sizeof NONET_OLD, "no_network (Init)");
                {   // v26: old displacement as found, the new one points at this build's "lan"
                    unsigned char *at = img + RVA_MEDIA_DEFAULT, mo[8], mn[8];
                    memcpy(mo, MEDIA_OLD, 4); memcpy(mo + 4, at + 4, 4);
                    memcpy(mn, MEDIA_NEW, 4); SigRip(mn, at, 4, 8, img, RVA_LAN_STR);
                    if (memcmp(img + RVA_LAN_STR, "lan", 4) != 0) { Log("start-up: net_media default: no \"lan\" where expected - not patching"); ok = 0; }
                    else ok &= EarlyPatch(at, mo, mn, sizeof mo, "net_media default lan");
                }
                MenuOpenHook();   // campaign check: a fan mission's menu files don't hide the co-op menu's (tfc_fmget.c)
                ok &= EarlyPatch(img + RVA_JOIN_WAITFLAG, JOINFLAG_OLD, JOINFLAG_NEW, sizeof JOINFLAG_OLD, "join: player-table wait (v18)");
                g_leavePatched = EarlyPatch(img + RVA_LEAVE_ENDS, LEAVEENDS_OLD, LEAVEENDS_NEW, sizeof LEAVEENDS_OLD, "net: a guest leaving doesn't end the host's session (v42)");
                ok &= EarlyPatch(img + RVA_ACK_COMPARE, ACKCMP_OLD, ACKCMP_NEW, sizeof ACKCMP_OLD, "acks: sequence wrap (v18)");
                ok &= EarlyPatch(img + RVA_AI_HANDOFF, HANDOFF_OLD, HANDOFF_NEW, sizeof HANDOFF_OLD, "ai: no handoff to the partner (v22)");
                InstallResend(img);
                InstallAiGhostVel(img);
                InstallSteer(img);
                InstallGhostRecv(img);
                {
                    EarlyPatch(img + RVA_AI_HB_GAP, AIGAP_OLD, AIGAP_NEW, sizeof AIGAP_OLD, "ai: heartbeat gap 500 -> 150 ms (v22)");
                    unsigned char *at = img + RVA_AI_RATE_LOAD, ro[8], rn[8];   // v26: displacements as above
                    memcpy(ro, AIRATE_OLD, 4); memcpy(ro + 4, at + 4, 4);
                    memcpy(rn, AIRATE_NEW, 4); SigRip(rn, at, 4, 8, img, RVA_FLOAT_0P2);
                    if (*(float *)(at + 8 + *(int *)(at + 4)) == 0.4f && *(float *)(img + RVA_FLOAT_0P2) == 0.2f) EarlyPatch(at, ro, rn, sizeof ro, "ai: ghost rate 0.4 -> 0.2 (v22)");
                    else Log("ERROR start-up: ai: ghost rate constants (0.4 / 0.2) not as expected - not patching");
                }
                SwapHandler(img, RVA_NETMSG_QUESSET, RVA_FN_QUESSET, (void *)QuesSetFilter, &g_origQuesSet, "quest net \"Set Quest Data\"");
                SwapHandler(img, RVA_NETMSG_QUESCREATE, RVA_FN_QUESCREATE, (void *)QuesCreateFilter, &g_origQuesCreate, "quest net \"Create Quest Data\"");
                InstallCombat(img);   // v16
                InstallVoice(img);    // v45
                // v40 (audit 1.4): these went in from the Worker while the game ran, with a bare 5-byte write; here no
                // game code runs yet (and the write pauses any other thread anyway)
                InstallClimbMotions(img);
                InstallLockKnobs(img);
                InstallAvatarsSkip(img);
            } __except (EXCEPTION_EXECUTE_HANDLER) { ok = 0; Log("start-up: code not readable yet - patches skipped"); }
            if (!ok) {
                Log("start-up: not every patch applied (different exe build?) - launch options may still be needed");
                ProxyProblem("Co-op couldn't prepare the game's network code at start-up. Co-op won't work in this session. "
                             "The log tfcoop_%lu.log in Saved Games\\Nightdive Studios\\Thief Remastered has the details.", GetCurrentProcessId());
            }
            HANDLE h = CreateThread(NULL, 0, Worker, NULL, 0, NULL);
            if (h) CloseHandle(h);
        }
        {   // the Mods-page picture fix (co-op on or off): only when every address was found (v19, v26)
            unsigned char *im = (unsigned char *)GetModuleHandleW(NULL);
            if (g_gameDir[0] && SigsExe()) InstallModPictures(im);
        }
        // the worker can't start before the loader lock is free (end of this call); its later patches pause threads
        g_loaderPhase = 0;
    }
    return TRUE;
}
