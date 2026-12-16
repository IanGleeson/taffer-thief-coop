// tfe_fixes.c: engine features on tfe_core.c that aren't co-op's (#included by dxgi_proxy.c after tfe_core.c).
// Each one checks the addresses it needs (one not found switches that feature off, logged) and none depends on co-op
// being on or on co-op's addresses being found:
//  - the Mods page's pictures of mods in the mods folder (EngineFeatures: always, co-op on or off);
//  - MenuFolderMount: <game>\local mounted as with the -local launch option (menu .rml / Lua overrides). Only co-op
//    asks for it: co-op's local\menu\lua\modscript.lua hides any other modscript.lua (a fan mission's, another
//    mod's) and only co-op brings the hidden one back (tfcoop_modscript), so with co-op off the mount would cost fan
//    missions their menu script. A feature for every mod would need a folder of its own;
//  - the overlay destroy fix (v47, EngineFeatures: always): destroying one script overlay item no longer blanks another;
//  - the shop icon fix (v48, EngineFeatures: always): rows scrolled in with the mouse wheel get their item pictures;
//  - LogSplit (test runs): each copy's own engine log.
// v46 (16 December 2026): split out of dxgi_proxy.c, the code moved as it was.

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

static void InstallModPictures(unsigned char *img)   // DllMain: no game threads yet
{
    if (!RVA_ZIP_LOAD || !RVA_RML_LOADTEX) { Log("mods page: the picture code isn't where expected - the default pictures stay"); return; }   // v40: optional
    // the zip reader first: if only the note got in, nothing would read it
    if (!EntryDetour(img + RVA_ZIP_LOAD, ZIPLOAD_BYTES, (void *)ZipPathFix, 0, 1, "mods page (zip reader)")) return;
    if (EntryDetour(img + RVA_RML_LOADTEX, LOADTEX_BYTES, (void *)NoteModPicture, 2, 0, "mods page (texture loader)"))
        Log("mods page: pictures of mods in the mods folder enabled");
}

// --- the menu folder (v9, v46: out of co-op's start-up) ---------------------------------------------------------
// The engine mounts <game>\local only with -local; the jump past the mount (RVA_LOCAL_CHECK) becomes a nop. Only when
// the folder is there: the engine stops at start-up with an error dialog when it mounts a <game>\local that isn't
// (seen 2026-12-09 in a one-copy test without the menu files). DllMain only.
// Returns 1 mounted, 0 no folder (nothing patched), -1 not patched (address not found, or the bytes differ).
// RVA_LOCAL_CHECK: mount: je past the <game>\local mount when -local is absent
static const unsigned char LOCAL_OLD[6] = { 0x0F, 0x84, 0x7D, 0x01, 0x00, 0x00 }, LOCAL_NEW[6] = { 0x66, 0x0F, 0x1F, 0x44, 0x00, 0x00 };
static int MenuFolderMount(unsigned char *img)
{
    char dir[MAX_PATH];
    if (!g_gameDir[0]) return 0;
    _snprintf_s(dir, sizeof dir, _TRUNCATE, "%s\\local", g_gameDir);
    DWORD a = GetFileAttributesA(dir);
    if (a == INVALID_FILE_ATTRIBUTES || !(a & FILE_ATTRIBUTE_DIRECTORY)) return 0;
    if (!RVA_LOCAL_CHECK) { Log("ERROR start-up: the -local mount check wasn't found - the menu folder isn't mounted"); return -1; }
    return EarlyPatch(img + RVA_LOCAL_CHECK, LOCAL_OLD, LOCAL_NEW, sizeof LOCAL_OLD, "-local mount") ? 1 : -1;
}

// --- overlay items: destroying one blanked another (v47) --------------------------------------------------------
// Script overlay items (DarkOverlay.CreateTOverlayItem*, cDarkOverlayScrSrv) live in a 64-slot table; each slot holds a
// "drawn this frame" flag (+0) and its renderer handle (+4, -1 = none). Destroy (vtable slot 14) releases the item's
// renderer entry and then zeroes the whole slot, so the handle reads 0, not -1. A slot below the top stays in the
// table, and the per-frame pass, seeing an undrawn slot with a handle that isn't -1, releases renderer entry 0: the
// layer that owns it (often another mod's) goes blank for good. Destroying the top slot was safe (the count shrinks).
// Run ov2 (16 December 2026, no proxy): layers A, B1, B2 made in that order, B1 destroyed -> A blank, B2 fine. Mods
// that destroy and remake their items after every menu (TDS HUD, Visual Sound) blank other mods' HUD this way.
// Fix: the slot's last zero store (mov [rdi+rsi+40h],rax; rsi = table, rdi = index * 0x48) jumps to a trampoline that
// does it and then writes -1 to the handle, as Create does for a new slot. Nothing else changes: the next Create still
// takes a slot the same way, and the per-frame pass skips a slot whose handle is -1. Review: it also ends a crash - a
// script that destroyed the item it was filling (Begin, Destroy, End) had End unlock renderer entry 0 through a null
// pointer when that entry was free; End's range check turns -1 away.
static const unsigned char OVL_ZERO_BYTES[5] = { 0x48, 0x89, 0x44, 0x37, 0x40 };   // mov [rdi+rsi+40h], rax
// Destroy's own read of the handle a little before the site (0x45201D, 0x51 bytes before it in this build): with it, +4
// of the same slot (same registers) is still the renderer handle. A game update that kept the zero-fill but moved the
// handle would lose it, and the fix stays out instead of writing -1 into another field (review, 16 December 2026).
static const unsigned char OVL_HANDLE_READ[7] = { 0x8B, 0x54, 0x37, 0x04, 0x83, 0xFA, 0xFF };   // mov edx,[rdi+rsi+4] / cmp edx,-1
static void InstallOverlayDestroyFix(unsigned char *img)   // DllMain: no game threads yet
{
    if (!RVA_OVL_DESTROY_ZERO) { Log("overlay: Destroy's code isn't where expected - destroying an item can still blank another"); return; }
    unsigned char *at = img + RVA_OVL_DESTROY_ZERO;
    if (memcmp(at, OVL_ZERO_BYTES, sizeof OVL_ZERO_BYTES) != 0) { Log("ERROR overlay: Destroy's bytes differ - not fixed"); return; }
    if (!CodeHas(at - 0x80, 0x80, (const char *)OVL_HANDLE_READ, sizeof OVL_HANDLE_READ)) { Log("ERROR overlay: Destroy doesn't read the handle where expected - not fixed"); return; }
    unsigned char *t = CaveOpen(at, 32);
    if (!t) return;
    unsigned char *p = t;
    memcpy(p, OVL_ZERO_BYTES, sizeof OVL_ZERO_BYTES); p += sizeof OVL_ZERO_BYTES;       // the store it replaces
    *p++ = 0xC7; *p++ = 0x44; *p++ = 0x37; *p++ = 0x04; *(int *)p = -1; p += 4;          // mov dword [rdi+rsi+4], -1
    *p++ = 0xE9; *(int *)p = (int)((at + sizeof OVL_ZERO_BYTES) - (p + 4)); p += 4;       // jmp back
    CaveClose(t, p);
    if (WriteJump(at, t, sizeof OVL_ZERO_BYTES, "overlay (destroy)"))
        Log("overlay: destroying an item no longer blanks another (trampoline %p)", t);
}

// --- shop icons after a mouse-wheel scroll (v48) --------------------------------------------------------------
// The shop draws each row's item picture into one of 30 icon slots (RVA_SHOP_ICON_SLOTS, 0x38 each, keyed by item +0x2C
// and container +0x30). A row claims its slot every frame it is drawn on screen (RVA_FN_SHOP_ICON_CLAIM: the key search
// runs first, then the screen test, so a row drawn off screen keeps a slot it has but takes no new one). Slots are only
// ever given back all at once: by the shop's tick when the flag RVA_LOADOUT_DIRTY is set (its only reader; set by
// selecting a row, buying, selling, clearing the cart, building the lists, a resize), and directly by a few other paths
// (building the lists, the gamepad-disconnected screen). Every arrow-key press selects, so the keyboard empties the table
// each time. The mouse wheel scrolls without selecting: rows that scrolled away keep their slots, and once 30 are taken
// the newly shown rows have no picture (user's File 1, Undercover shop, 53 rows:
// run wrun 16 December 2026 - 30/30 taken, 19 held by rows off screen, ~1400 claims a second refused, the bottom rows
// blank; one Down press brought them back).
// Fix: in front of the claim, when the row has no slot and all 30 are taken, set the rebuild flag (what a selection does):
// the next tick frees them and the ~20 rows on screen claim again. Every row of the lists calls the claim each frame,
// on screen or not (53 rows -> ~3200 calls a second at 60 fps), but after a reset only the rows on screen take slots and
// the rest find free ones, so it doesn't repeat; only a restyled shop with more than 30 rows on screen at once could, and
// the 250 ms limit keeps that to 4 resets a second (vanilla would leave rows blank there). Review 16 December 2026.
static const unsigned char SHOPICON_BYTES[5] = { 0x48, 0x89, 0x5C, 0x24, 0x18 };   // mov [rsp+18h], rbx
static ULONGLONG g_shopIconReset;
static volatile long g_shopIconResets;
static void __cdecl ShopIconClaim(const unsigned char *info)   // the claim's first argument (the row's info record)
{
    __try {
        const unsigned char *s = g_exe + RVA_SHOP_ICON_SLOTS;
        int item = *(const int *)(info + 0x24), cont = *(const int *)(info + 0x28);
        for (int i = 0; i < 30; i++, s += 0x38) {
            int o = *(const int *)(s + 0x2C);
            if (o == 0 || (o == item && *(const int *)(s + 0x30) == cont)) return;   // it has one, or one is free
        }
        volatile int *dirty = (volatile int *)(g_exe + RVA_LOADOUT_DIRTY);
        ULONGLONG now = GetTickCount64();
        if (*dirty || now - g_shopIconReset < 250) return;
        *dirty = 1;
        g_shopIconReset = now;
        if (InterlockedIncrement(&g_shopIconResets) <= 3) Log("shop icons: all 30 slots taken - the icons are drawn again");
    } __except (EXCEPTION_EXECUTE_HANDLER) { }
}
static void InstallShopIconFix(unsigned char *img)   // DllMain: no game threads yet
{
    if (!RVA_FN_SHOP_ICON_CLAIM || !RVA_SHOP_ICON_SLOTS || !RVA_LOADOUT_DIRTY) { Log("shop icons: the icon code isn't where expected - not fixed"); return; }
    unsigned char *f = img + RVA_FN_SHOP_ICON_CLAIM;
    // the claim's own search must be the one this copies: 30 slots (cmp edi,1Eh), 0x38 apart (add rcx,38h), from the
    // container key of slot 0 (lea rcx,[rip+d] -> slots + 0x30)
    int lea = 0;
    __try {
        for (int i = 0; i + 7 <= 0x100 && !lea; i++)
            if (f[i] == 0x48 && f[i + 1] == 0x8D && f[i + 2] == 0x0D && f + i + 7 + *(int *)(f + i + 3) == img + RVA_SHOP_ICON_SLOTS + 0x30) lea = 1;
    } __except (EXCEPTION_EXECUTE_HANDLER) { lea = 0; }
    // and the offsets ShopIconClaim reads: slot key at +0x2C (mov eax,[rcx-4]), the row's item +0x24 (cmp eax,[rsi+24h])
    // and container +0x28 (mov eax,[rsi+28h])
    if (!lea || !CodeHas(f, 0x100, "\x48\x83\xC1\x38", 4) || !CodeHas(f, 0x100, "\x83\xFF\x1E", 3)
        || !CodeHas(f, 0x100, "\x8B\x41\xFC", 3) || !CodeHas(f, 0x100, "\x3B\x46\x24", 3) || !CodeHas(f, 0x100, "\x8B\x46\x28", 3)) {
        Log("ERROR shop icons: the claim's slot search isn't the expected one - not fixed");
        return;
    }
    if (EntryDetour(f, SHOPICON_BYTES, (void *)ShopIconClaim, 0, 0, "shop icons (claim)"))
        Log("shop icons: rows scrolled in with the mouse wheel get their pictures");
}

// DllMain, after co-op's start-up (if co-op is on): the features every player gets. No game threads yet.
static void EngineFeatures(void)
{
    unsigned char *img = (unsigned char *)GetModuleHandleW(NULL);
    InitializeCriticalSection(&g_zipCs);
    SigsExe();   // resolves the addresses if co-op didn't; its answer is co-op's (the features check their own)
    if (g_gameDir[0]) InstallModPictures(img);
    InstallOverlayDestroyFix(img);   // v47
    InstallShopIconFix(img);         // v48
}
