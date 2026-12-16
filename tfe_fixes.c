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
//  - the shop sort (v49, EngineFeatures; setting shopSort): the shop's lists sorted by type;
//  - the engine's menu files (v50, EngineFeatures): menu/ files are read from the mod kpf tfengine.kpf first, when it's on;
//  - the shop page's row tags (v51, with the shop sort's list wrapper): Black Market rows and the info lines marked for
//    tfengine.kpf's shop page (boxes beside Cash, a ribbon);
//  - LogSplit (test runs): each copy's own engine log.
// v46 (16 December 2026): split out of dxgi_proxy.c, the code moved as it was.

// v52: which features went in (the settings page's Engine tab lists them)
enum { FEAT_PICTURES = 1, FEAT_OVERLAY = 2, FEAT_ICONS = 4, FEAT_LISTS = 8, FEAT_MENU = 16, FEAT_CMDS = 32 };
static volatile long g_tfeFeat;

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
        { Log("mods page: pictures of mods in the mods folder enabled"); InterlockedOr(&g_tfeFeat, FEAT_PICTURES); }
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
        { Log("overlay: destroying an item no longer blanks another (trampoline %p)", t); InterlockedOr(&g_tfeFeat, FEAT_OVERLAY); }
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
        { Log("shop icons: rows scrolled in with the mouse wheel get their pictures"); InterlockedOr(&g_tfeFeat, FEAT_ICONS); }
}

// --- the shop's lists sorted by type (v49) -----------------------------------------------------------------------
// The shop's three lists (0 starting gear, 1 cart, 2 wares; RVA_LOADOUT_LISTS, a std::vector each) are rebuilt by
// RVA_FN_LOADOUT_LIST(?, kind, container) whenever the shop opens or anything is bought, sold or cleared (co-op's shared
// stock calls it too): it walks the container and appends one 0x58-byte row per item (RVA_FN_LOADOUT_ADD), in the
// container system's order - no order at all to a player. The menu only reads a list on its next update (the append just
// marks "storefront" / "cart" changed), so the builder is wrapped (CoreWrap) and each list is sorted right after it.
// Row: +0 list kind, +8 the name (MSVC std::string: text inline under 16 characters, size +0x18, capacity +0x20; not
// self-referential, so rows move byte for byte), +0x28 a second string, +0x48 the item's object id, +0x4C / +0x50 numbers.
// Order: by type - each row's family by archetype (Object.InheritsFrom through the object script service), the families
// in the order of the setting shopOrder - then each item in its place in an item list (SS_ITEMS: the game's items in
// the order the campaign first gives or sells them, read from the missions' starting points and stores - same mission:
// the game's own first, then ours, at the campaign position their mods first stock them). A row takes the place of the
// most specific list entry it inherits from, so an item built on one in the list sorts with it; one built on none goes
// to the end of its family. Then by name, a Black Market row right after the regular one of the same name; a Black
// Market "deal" (a stand-in object, a Scroll child dressed as the item) takes the family and place of the regular row
// its name starts with. Settings (tfengine.txt): shopSort=0 leaves the game's order; shopOrder = the families (arrows,
// throwables, potions, tools, maps, other); shopItems = archetype names that come first, in that order (the rest keep
// the list's order).
#define SS_ROW 0x58
static volatile long g_emShopPage;   // v51: the shop page in use is tfengine.kpf's (InstallMenuFiles) - rows get tagged
#define SS_MAX 256
enum { SS_ARROWS, SS_THROWABLES, SS_POTIONS, SS_TOOLS, SS_MAPS, SS_OTHER, SS_FAMILIES };
static const char *const SS_FAMILY_NAME[SS_FAMILIES] = { "arrows", "throwables", "potions", "tools", "maps", "other" };
// the archetype that makes each family (other: none); checked in this order, so Potions comes before Tulz
static const struct { int family; const char *arch; } SS_TEST[] = {
    { SS_ARROWS, "Projectile" }, { SS_THROWABLES, "Grenadz" }, { SS_POTIONS, "Potions" }, { SS_MAPS, "Scroll" }, { SS_TOOLS, "Tulz" },
};
// the default item order (archetype names). Campaign positions: Bafford 2, Cragscleft 3, Bonehoard 4, Assassins 5,
// Thieves' Guild 6, Haunted Cathedral 8, Mage Towers 9, Lost City 10, Undercover 12.
static const char *const SS_ITEMS[] = {
    "Broadhead", "Water", "TP_MarkDart", "EarthArrow", "TP_SleepDart", "RopeArrow", "Noise", "TP_FlareArrow", "FireArr",   // arrows
    "GasArrow", "TP_VineArrow",
    "TP_DecoyBell", "TP_Bait", "TP_GlassEye", "TP_SmokeBomb", "Flashbomb", "Mine", "TP_FlashMine", "GasMine",            // throwables
    "HealingPotion", "TP_InvisPotion", "TP_SlowFall", "SpeedPotion", "TP_BlessedOil", "TP_GraveDust", "TP_Votive",       // potions
    "HolyH2O", "AirPotion",
    "TP_Flare", "TP_ScoutOrb", "TP_LongerRopes", "LockPick",   // tools (LockPick: both picks and each one)
    "Papyrus", "TP_MapScrap", "TP_TNote1", "TP_TNote2", "TP_TNote3", "TP_TNote4",                                       // maps, notes
};
#define SS_ITEMS_MAX 96
static char g_ssItemBuf[1024];                 // the setting shopItems (names cut in place)
static const char *g_ssItem[SS_ITEMS_MAX];     // the order in use: shopItems first, then SS_ITEMS without those
static int g_ssItems;
#define SS_UNLISTED 10000                      // the place of a row that inherits from no list entry
typedef void (*LoadoutListFn)(void *, int, int);
static LoadoutListFn g_ssOrig;
static int g_ssRank[SS_FAMILIES];   // family -> place in the order
static volatile long g_ssLogged;
static int g_ssOn;                  // v51: the sort (setting shopSort); the wrapper is in for the shop page's tags too
static int g_stBoxes = 1, g_stRibbon = 1;   // v52: the shop page's info boxes / Black Market ribbon (shopBoxes, shopRibbon)

typedef int *(*ObjNamedFn)(void *, int *, const char *);
typedef int *(*ObjInheritsFn)(void *, int *, int, int);
typedef int *(*ObjArchetypeFn)(void *, int *, int);   // vt+0xF0 (Object.Archetype's thunk 0x2EEA90 calls it so)
static int SsNamed(void **svc, const char *name) { int out = 0; ((ObjNamedFn)(*(void ***)svc)[0x60 / 8])(svc, &out, name); return out; }
static int SsInherits(void **svc, int obj, int arch) { int out = 0; ((ObjInheritsFn)(*(void ***)svc)[0x80 / 8])(svc, &out, obj, arch); return out != 0; }
static int SsArchetype(void **svc, int obj) { int out = 0; ((ObjArchetypeFn)(*(void ***)svc)[0xF0 / 8])(svc, &out, obj); return out; }
// Black Market stand-ins (Taffer's Economy): archetypes TP_BMSlot1..10, the item each one is sold for in the mission
// value tp_bm_s<N> (an archetype id). Review: without it a stand-in in the cart, or one whose regular item sold out,
// sorted as a map (Scroll).
#define SS_BM_SLOTS 10

static const char *SsName(const unsigned char *r, size_t *len)
{
    size_t size = *(const size_t *)(r + 0x18), cap = *(const size_t *)(r + 0x20);
    *len = size;
    return cap >= 16 ? *(const char *const *)(r + 8) : (const char *)(r + 8);
}
static size_t SsBaseLen(const char *s, size_t n)   // the name without " (Black Market...)"; n when there is none
{
    static const char bm[] = " (Black Market";
    for (size_t i = 0; i + sizeof bm - 1 <= n; i++) if (_strnicmp(s + i, bm, sizeof bm - 1) == 0) return i;
    return n;
}
static int SsCmp(const char *a, size_t an, const char *b, size_t bn)   // case-insensitive, then shorter first
{
    size_t m = an < bn ? an : bn;
    int c = _strnicmp(a, b, m);
    return c ? c : (an < bn ? -1 : an > bn ? 1 : 0);
}

static void ShopSort(int kind)
{
    if (kind < 0 || kind > 2) return;
    unsigned char **v = (unsigned char **)(g_exe + RVA_LOADOUT_LISTS + kind * 0x18);
    unsigned char *begin = v[0], *end = v[1];
    if (!begin || end <= begin || (size_t)(end - begin) % SS_ROW) return;
    int n = (int)((end - begin) / SS_ROW);
    if (n < 2) return;
    if (n > SS_MAX) { Log("shop sort: %d rows - left as they are", n); return; }
    void **svc = *(void ***)(g_exe + RVA_OBJSRV_PTR);
    if (!svc) return;
    int arch[sizeof SS_TEST / sizeof SS_TEST[0]];
    for (int t = 0; t < (int)(sizeof SS_TEST / sizeof SS_TEST[0]); t++) arch[t] = SsNamed(svc, SS_TEST[t].arch);
    int bmSlot[SS_BM_SLOTS + 1], bmReal[SS_BM_SLOTS + 1] = { 0 };
    void **q = NULL;
    __try { q = QuestIface(); } __except (EXCEPTION_EXECUTE_HANDLER) { q = NULL; }
    for (int s = 1; s <= SS_BM_SLOTS; s++) {
        char nm[24], qv[24];
        _snprintf_s(nm, sizeof nm, _TRUNCATE, "TP_BMSlot%d", s);
        _snprintf_s(qv, sizeof qv, _TRUNCATE, "tp_bm_s%d", s);
        bmSlot[s] = SsNamed(svc, nm);
        __try { if (bmSlot[s] && q && QuestExists(q, qv)) bmReal[s] = QuestGet(q, qv); } __except (EXCEPTION_EXECUTE_HANDLER) { bmReal[s] = 0; }
    }
    QuestRelease(q);
    static int itemArch[SS_ITEMS_MAX];
    for (int e = 0; e < g_ssItems; e++) itemArch[e] = SsNamed(svc, g_ssItem[e]);   // 0: not in this game (another mod's)
    static struct { int fam, bm, idx, place; size_t len, base; const char *name; } k[SS_MAX];   // game thread only
    for (int i = 0; i < n; i++) {
        const unsigned char *r = begin + (size_t)i * SS_ROW;
        int obj = *(const int *)(r + 0x48);
        if (obj) {   // a Black Market stand-in: sort it as the item it stands in for
            int a = SsArchetype(svc, obj);
            for (int s = 1; a && s <= SS_BM_SLOTS; s++) if (bmSlot[s] == a && bmReal[s] < 0) { obj = bmReal[s]; break; }
        }
        k[i].idx = i;
        k[i].name = SsName(r, &k[i].len);
        k[i].base = SsBaseLen(k[i].name, k[i].len);
        k[i].bm = k[i].base < k[i].len;
        k[i].fam = SS_OTHER;
        for (int t = 0; t < (int)(sizeof SS_TEST / sizeof SS_TEST[0]); t++)
            if (arch[t] && obj && SsInherits(svc, obj, arch[t])) { k[i].fam = SS_TEST[t].family; break; }
        // its place: the most specific list entry it inherits from (one that no other matching entry inherits from)
        int best = -1;
        for (int e = 0; obj && e < g_ssItems; e++) {
            if (!itemArch[e] || !SsInherits(svc, obj, itemArch[e])) continue;
            if (best < 0 || SsInherits(svc, itemArch[e], itemArch[best])) best = e;
        }
        k[i].place = best < 0 ? SS_UNLISTED : best;
    }
    for (int i = 0; i < n; i++) {   // a Black Market row: the family of the regular row of the same name, if there is one
        if (!k[i].bm) continue;
        for (int j = 0; j < n; j++)
            if (!k[j].bm && k[j].len == k[i].base && _strnicmp(k[j].name, k[i].name, k[i].base) == 0) { k[i].fam = k[j].fam; k[i].place = k[j].place; break; }
    }
    int perm[SS_MAX];
    for (int i = 0; i < n; i++) perm[i] = i;
    for (int i = 1; i < n; i++) {   // insertion sort (stable): family, place, name without the Black Market part, regular first, name
        int x = perm[i], j = i - 1;
        for (; j >= 0; j--) {
            int y = perm[j], c = g_ssRank[k[y].fam] - g_ssRank[k[x].fam];
            if (!c) c = k[y].place - k[x].place;
            if (!c) c = SsCmp(k[y].name, k[y].base, k[x].name, k[x].base);
            if (!c) c = k[y].bm - k[x].bm;
            if (!c) c = SsCmp(k[y].name, k[y].len, k[x].name, k[x].len);
            if (c <= 0) break;
            perm[j + 1] = y;
        }
        perm[j + 1] = x;
    }
    int moved = 0;
    for (int i = 0; i < n; i++) if (perm[i] != i) { moved = 1; break; }
    if (g_verbose && InterlockedIncrement(&g_ssLogged) <= 6) {
        Log("shop sort: list %d, %d rows%s", kind, n, moved ? "" : " (already in order)");
        for (int i = 0; i < n; i++) {
            int p = k[perm[i]].place;
            Log("shop sort:   %-10s %-16s %.*s", SS_FAMILY_NAME[k[perm[i]].fam], p == SS_UNLISTED ? "(not listed)" : g_ssItem[p], (int)k[perm[i]].len, k[perm[i]].name);
        }
    }
    if (!moved) return;
    unsigned char *tmp = (unsigned char *)malloc((size_t)n * SS_ROW);
    if (!tmp) return;
    for (int i = 0; i < n; i++) memcpy(tmp + (size_t)i * SS_ROW, begin + (size_t)perm[i] * SS_ROW, SS_ROW);
    memcpy(begin, tmp, (size_t)n * SS_ROW);   // whole rows moved; nothing points into them (see above)
    free(tmp);
}
// v51: rows tagged for the engine's shop page (tfengine.kpf menu/pre_shop.rml), only while that page is the one served.
// A row's second string (+0x28) is the data model's "desc", which the game's page never shows (the description below the
// lists is the selected object's own, looked up by id), so it carries a tag the page can test with ==:
//   "tfe:bm" a Black Market row (its name has " (Black Market"): the page gives it a ribbon;
//   "tfe:purse" / "tfe:fence" / "tfe:gear" the info lines of Taffer's Economy in the starting gear (label objects
//   TP_PurseLabel "Saved gold: N", TP_FenceLabel "Fence's cut: Ng (N%)", TP_EquipLabel "Fence's cut of gear: N%"): the
//   page shows each in a box beside Cash, with its own caption, so the name keeps only the part after ": ".
// Strings are changed in place and only made shorter, or a tag written into a string with room for it (MSVC strings
// have room for 15 characters at least), so nothing is allocated or freed.
static const struct { const char *obj, *tag; } ST_INFO[] = {
    { "TP_PurseLabel", "tfe:purse" }, { "TP_FenceLabel", "tfe:fence" }, { "TP_EquipLabel", "tfe:gear" },
};
static void StSet(unsigned char *s, const char *text, size_t n)   // an MSVC std::string at s, given text that fits
{
    size_t cap = *(size_t *)(s + 0x18);
    if (n > cap) return;
    char *d = cap >= 16 ? *(char **)s : (char *)s;
    memmove(d, text, n); d[n] = 0;
    *(size_t *)(s + 0x10) = n;
}
static void ShopTag(int kind)
{
    if (kind < 0 || kind > 2 || !g_ssOrig) return;   // the wrapper's checks passed (lists, rows, object service)
    unsigned char **v = (unsigned char **)(g_exe + RVA_LOADOUT_LISTS + kind * 0x18);
    unsigned char *begin = v[0], *end = v[1];
    if (!begin || end <= begin || (size_t)(end - begin) % SS_ROW) return;
    int n = (int)((end - begin) / SS_ROW), info[sizeof ST_INFO / sizeof ST_INFO[0]] = { 0 };
    void **svc = *(void ***)(g_exe + RVA_OBJSRV_PTR);
    if (kind == 0 && svc && g_stBoxes) for (int i = 0; i < (int)(sizeof ST_INFO / sizeof ST_INFO[0]); i++) info[i] = SsNamed(svc, ST_INFO[i].obj);
    for (int r = 0; r < n; r++) {
        unsigned char *row = begin + (size_t)r * SS_ROW;
        size_t len; const char *name = SsName(row, &len);
        int obj = *(const int *)(row + 0x48), done = 0;
        for (int i = 0; kind == 0 && obj && i < (int)(sizeof ST_INFO / sizeof ST_INFO[0]); i++) {
            if (info[i] != obj) continue;
            StSet(row + 0x28, ST_INFO[i].tag, strlen(ST_INFO[i].tag));
            for (size_t c = 0; c + 1 < len; c++)
                if (name[c] == ':' && name[c + 1] == ' ') { StSet(row + 8, name + c + 2, len - c - 2); break; }
            done = 1;
        }
        if (!done && g_stRibbon && SsBaseLen(name, len) < len) StSet(row + 0x28, "tfe:bm", 6);
    }
    // the info lines to the end of the starting gear, in ST_INFO's order: the page hides them there and shows them as
    // boxes in list order, whatever order (or none) the sort gave them
    if (kind != 0) return;
    int at[SS_MAX], m = 0, ninfo = 0;
    if (n > SS_MAX) return;
    for (int r = 0; r < n; r++) {
        int obj = *(const int *)(begin + (size_t)r * SS_ROW + 0x48), is = 0;
        for (int i = 0; obj && i < (int)(sizeof ST_INFO / sizeof ST_INFO[0]); i++) if (info[i] == obj) is = 1;
        if (!is) at[m++] = r; else ninfo++;
    }
    if (!ninfo) return;
    for (int i = 0; i < (int)(sizeof ST_INFO / sizeof ST_INFO[0]); i++)
        for (int r = 0; r < n && m < SS_MAX; r++) if (info[i] && *(const int *)(begin + (size_t)r * SS_ROW + 0x48) == info[i]) at[m++] = r;
    if (m != n) return;
    unsigned char *tmp = (unsigned char *)malloc((size_t)n * SS_ROW);
    if (!tmp) return;
    for (int r = 0; r < n; r++) memcpy(tmp + (size_t)r * SS_ROW, begin + (size_t)at[r] * SS_ROW, SS_ROW);
    memcpy(begin, tmp, (size_t)n * SS_ROW);   // whole rows moved, as the sort does
    free(tmp);
}
static void __cdecl ShopListWrap(void *a, int kind, int container)
{
    g_ssOrig(a, kind, container);
    if (g_ssOn) __try { ShopSort(kind); } __except (EXCEPTION_EXECUTE_HANDLER) { Log("ERROR shop sort: faulted - list %d left as built", kind); }
    if (g_emShopPage) __try { ShopTag(kind); } __except (EXCEPTION_EXECUTE_HANDLER) { Log("ERROR shop page: tagging faulted - list %d", kind); }
}
// the order (setting shopOrder): named families first, in that order; the rest after, in the default order
static void SsSetOrder(const char *list)
{
    char order[256];
    strcpy_s(order, sizeof order, list ? list : "");
    int next = 0, placed[SS_FAMILIES] = { 0 }, rank[SS_FAMILIES];
    for (char *ctx = NULL, *tok = strtok_s(order, ", ", &ctx); tok; tok = strtok_s(NULL, ", ", &ctx))
        for (int f = 0; f < SS_FAMILIES; f++)
            if (!placed[f] && _stricmp(tok, SS_FAMILY_NAME[f]) == 0) { placed[f] = 1; rank[f] = next++; }
    for (int f = 0; f < SS_FAMILIES; f++) if (!placed[f]) rank[f] = next++;
    memcpy(g_ssRank, rank, sizeof rank);
}
static void SsOrderText(char *out, size_t n)   // the order in use, "arrows,throwables,..."
{
    out[0] = 0;
    for (int r = 0; r < SS_FAMILIES; r++)
        for (int f = 0; f < SS_FAMILIES; f++)
            if (g_ssRank[f] == r) { if (out[0]) strcat_s(out, n, ","); strcat_s(out, n, SS_FAMILY_NAME[f]); }
}
static const unsigned char SS_LIST_BYTES[5] = { 0x48, 0x89, 0x5C, 0x24, 0x18 };   // mov [rsp+18h], rbx
static void InstallShopSort(unsigned char *img)   // DllMain: no game threads yet
{
    g_ssOn = EngineSettingInt("shopSort", 1);
    if (!g_ssOn) Log("shop sort: off (tfengine.txt shopSort=0)");
    g_stBoxes = EngineSettingInt("shopBoxes", 1);    // v52
    g_stRibbon = EngineSettingInt("shopRibbon", 1);
    { char o[256]; EngineSetting("shopOrder", o, sizeof o, "arrows,throwables,potions,tools,maps,other"); SsSetOrder(o); }
    if (!RVA_FN_LOADOUT_LIST || !RVA_FN_LOADOUT_ADD || !RVA_LOADOUT_LISTS || !RVA_OBJSRV_PTR || !RVA_SQ_INHERITS_CALL) {
        Log("shop sort: the shop's list code isn't where expected - left in the game's order");
        return;
    }
    // what the sort relies on, read from the game's own code: rows of 0x58 bytes (add qword [rcx+8],58h), the object id
    // copied at +0x48 (mov eax,[r8+48h] / mov [rdx+48h],eax), the three lists 0x18 apart (lea rcx -> lists, +0x18, +0x30);
    // the InheritsFrom thunk calls the service at RVA_OBJSRV_PTR through vt+0x80
    unsigned char *add = img + RVA_FN_LOADOUT_ADD, *inh = img + RVA_SQ_INHERITS_CALL;
    int leas = 0;
    __try {
        for (int i = 0; i + 7 <= 0x60; i++)
            if (add[i] == 0x48 && add[i + 1] == 0x8D && add[i + 2] == 0x0D) {
                unsigned char *t = add + i + 7 + *(int *)(add + i + 3), *l = img + RVA_LOADOUT_LISTS;
                if (t == l || t == l + 0x18 || t == l + 0x30) leas++;
            }
    } __except (EXCEPTION_EXECUTE_HANDLER) { leas = 0; }
    if (leas != 3 || !CodeHas(add, 0x100, "\x48\x83\x41\x08\x58", 5) || !CodeHas(add, 0x100, "\x41\x8B\x40\x48\x89\x42\x48", 7)
        || inh + 7 + *(int *)(inh + 3) != img + RVA_OBJSRV_PTR || memcmp(inh + 0x12, "\xFF\x90\x80\x00\x00\x00", 6) != 0) {
        Log("ERROR shop sort: the shop's list code isn't the expected one - left in the game's order");
        return;
    }
    // the item order (setting shopItems): those named first, then the default list without them
    EngineSetting("shopItems", g_ssItemBuf, sizeof g_ssItemBuf, "");
    g_ssItems = 0;
    for (char *ctx = NULL, *tok = strtok_s(g_ssItemBuf, ", ", &ctx); tok && g_ssItems < SS_ITEMS_MAX; tok = strtok_s(NULL, ", ", &ctx))
        g_ssItem[g_ssItems++] = tok;
    int own = g_ssItems;
    for (int d = 0; d < (int)(sizeof SS_ITEMS / sizeof SS_ITEMS[0]) && g_ssItems < SS_ITEMS_MAX; d++) {
        int dup = 0;
        for (int u = 0; u < own; u++) if (_stricmp(g_ssItem[u], SS_ITEMS[d]) == 0) dup = 1;
        if (!dup) g_ssItem[g_ssItems++] = SS_ITEMS[d];
    }
    if (own) Log("shop sort: %d items placed first by the setting shopItems", own);
    if (CoreWrap(img + RVA_FN_LOADOUT_LIST, SS_LIST_BYTES, sizeof SS_LIST_BYTES, (void *)ShopListWrap, (void *volatile *)&g_ssOrig, "shop sort (list builder)"))
    {
        Log(g_ssOn ? "shop sort: the shop's lists are sorted by type (%d items in the order)" : "shop sort: the list builder is wrapped for the shop page's tags only (%d items)", g_ssItems);
        InterlockedOr(&g_tfeFeat, FEAT_LISTS);
    }
    else g_ssOn = 0;
}

// --- The engine's menu files (v50) ---------------------------------------------------------------------------------------
// Menu pages load through the game's RmlUi file interface (kexShock2RmlFileInterface, Open = vtable +0x08), which reads
// the engine's file system: base.kpf, <game>\local with -local (co-op's), a campaign's root. Mod kpfs are mounted there
// too, but nothing asks them for menu files. The engine's pages and its changes to the game's ship in the mod kpf
// tfengine.kpf: for a path under menu/ the hook first opens it inside that kpf, and the path itself only when the kpf
// hasn't got it. RmlUi keeps the path it asked for, so a page's own links (rcss/x.rcss, lua/x.lua) come here as well
// (only a replaced .rml tested so far). Pictures (menu/assets) most likely load through the render interface, not here.
// The engine's file system names a mod kpf's files mods/<kpf name>/<path> (not kpf:/mods/..., nor with .kpf), and only
// while the mod is on in Extras > Mods: switched off, it isn't mounted and the game's own pages load (runs m1, m2).
// Order: the kpf's file wins over co-op's local\ copy and over a campaign's own (as co-op's do over a campaign's). So the
// kpf must never carry co-op's files: the hook passes them by (EmCoopFile), or the Co-op button would go.
// Next in the chain: co-op's hook on the same slot when co-op put it in (MenuOpenHook, tfc_fmget.c, installed first),
// else the game's Open.
#define EM_PREFIX "mods/tfengine/"
EXTERN_C IMAGE_DOS_HEADER __ImageBase;   // this DLL
typedef uintptr_t (*EmOpenFn)(void *self, const void *path);
static EmOpenFn g_emNext;
static int g_emLogged;

typedef struct { union { char buf[16]; const char *ptr; }; size_t size, cap; } EmStr;   // MSVC x64 std::string

static uintptr_t EmOpenPath(void *self, const char *path)   // the next Open, for a path of ours
{
    EmStr s; memset(&s, 0, sizeof s);
    s.ptr = path; s.size = strlen(path); s.cap = s.size > 15 ? s.size : 15 + 1;   // always the pointer form: a capacity over 15 says so
    return g_emNext(self, &s);
}

static int EmCoopFile(const char *p, size_t n)   // co-op's menu files (local\menu): lua/modscript.lua, *coop*, skins/
{
    char low[208]; size_t i;
    for (i = 0; i < n && i < sizeof low - 1; i++) low[i] = p[i] == '\\' ? '/' : (char)tolower((unsigned char)p[i]);
    low[i] = 0;
    return strcmp(low, "menu/lua/modscript.lua") == 0 || strstr(low, "coop") != NULL || strncmp(low, "menu/skins/", 11) == 0;
}

static void SettingsPageStart(void);   // v52, below

static uintptr_t EmOpenWrap(void *self, const void *str)   // game thread (RmlUi)
{
    static int started;
    if (!started) { started = 1; SettingsPageStart(); }   // v52: the console exists once menus load
    const char *p = NULL; size_t n = 0;
    __try {
        n = *(const size_t *)((const char *)str + 0x10);
        size_t cap = *(const size_t *)((const char *)str + 0x18);
        p = cap > 15 ? *(const char *const *)str : (const char *)str;
        while (n && (*p == '/' || *p == '\\')) { p++; n--; }
        if (n < 6 || n > 200 || _strnicmp(p, "menu", 4) != 0 || (p[4] != '/' && p[4] != '\\') || EmCoopFile(p, n)) p = NULL;
    } __except (EXCEPTION_EXECUTE_HANDLER) { p = NULL; }
    if (p) {
        char path[sizeof EM_PREFIX + 208];
        _snprintf_s(path, sizeof path, _TRUNCATE, EM_PREFIX "%.*s", (int)n, p);
        for (char *c = path; *c; c++) if (*c == '\\') *c = '/';
        uintptr_t h = EmOpenPath(self, path);
        if (_stricmp(path + sizeof EM_PREFIX - 1, "menu/pre_shop.rml") == 0) {   // v51: the shop's rows tagged for this page, or not
            // (review) the lists may be built before the page is read (co-op builds them first): tag them now too
            if (h && !InterlockedExchange(&g_emShopPage, 1))
                for (int k = 0; k < 3; k++) __try { ShopTag(k); } __except (EXCEPTION_EXECUTE_HANDLER) { }
            if (!h) InterlockedExchange(&g_emShopPage, 0);   // the kpf switched off: the game's own page, untagged rows
        }
        if (h) {
            if (g_emLogged < 40) { g_emLogged++; Log("menu files: %s served from tfengine.kpf", path + sizeof EM_PREFIX - 1); }
            return h;
        }
    }
    return g_emNext(self, str);
}

static void InstallMenuFiles(unsigned char *img)   // DllMain: no game threads yet
{
    if (!RVA_RMLFILE_VT) { Log("menu files: the RmlUi file interface wasn't found - the engine's menu pages are off"); return; }
    void **slot = (void **)(img + RVA_RMLFILE_VT + 8);
    void *fn = *slot;
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(img + ((IMAGE_DOS_HEADER *)img)->e_lfanew);
    unsigned char *dll = (unsigned char *)&__ImageBase;
    IMAGE_NT_HEADERS *dnt = (IMAGE_NT_HEADERS *)(dll + __ImageBase.e_lfanew);
    int inExe = (unsigned char *)fn >= img && (unsigned char *)fn < img + nt->OptionalHeader.SizeOfImage;
    int ours = (unsigned char *)fn >= dll && (unsigned char *)fn < dll + dnt->OptionalHeader.SizeOfImage;   // co-op's hook, already in
    if (fn == (void *)EmOpenWrap) return;   // in already (it would call itself)
    if (!inExe && !ours) { Log("ERROR menu files: the RmlUi file interface isn't as expected - the engine's menu pages are off"); return; }
    DWORD old;
    if (!VirtualProtect(slot, sizeof *slot, PAGE_READWRITE, &old)) { Log("ERROR menu files: the RmlUi file interface can't be changed (%lu)", GetLastError()); return; }
    if (g_gameDir[0]) {   // v52 (review): an older run's values must not stand in for this one's (the page reads this file)
        char st[MAX_PATH]; _snprintf_s(st, sizeof st, _TRUNCATE, "%s\\tfengine\\state.lua", g_gameDir); DeleteFileA(st);
    }
    g_emNext = (EmOpenFn)fn;
    *slot = (void *)EmOpenWrap;
    VirtualProtect(slot, sizeof *slot, old, &old);
    Log("menu files: menu/ files are read from tfengine.kpf first%s", inExe ? "" : " (then co-op's hook)");
    InterlockedOr(&g_tfeFeat, FEAT_MENU);
}

// --- The settings page (v52) ------------------------------------------------------------------------------------------
// tfengine.kpf's menu/tfe_settings.rml (Extras > Taffer's Engine): the page's Lua has no file functions but dofile, which
// reads the plain file system from the game folder, so the engine keeps <game>\tfengine\state.lua up to date (the
// settings and which features are in) and the page changes a setting through the Kex console: tfe_set key=value, which
// writes tfengine.txt (EngineSettingPut) and applies it at once. Both start on the first menu file the hook sees.
static const struct { const char *key; int *flag; } TS_FLAGS[] = {
    { "shopSort", &g_ssOn }, { "shopBoxes", &g_stBoxes }, { "shopRibbon", &g_stRibbon },
};
static int g_tsUnsaved;   // the last change couldn't be written to tfengine.txt (it counts for this session only)
static void TsLuaStr(char *out, size_t n, const char *s)   // a Lua string literal
{
    size_t o = 0;
    if (n < 3) { if (n) out[0] = 0; return; }
    out[o++] = '"';
    for (; *s && o + 3 < n; s++) {
        if (*s == '"' || *s == '\\') out[o++] = '\\';
        out[o++] = (*s == '\r' || *s == '\n') ? ' ' : *s;
    }
    out[o++] = '"'; out[o] = 0;
}
static void SettingsStateWrite(void)
{
    if (!g_gameDir[0]) return;
    char dir[MAX_PATH], path[MAX_PATH], order[128], ord[160], items[1100], itemsQ[1200], file[MAX_PATH], fileQ[2 * MAX_PATH];
    _snprintf_s(dir, sizeof dir, _TRUNCATE, "%s\\tfengine", g_gameDir);
    CreateDirectoryA(dir, NULL);
    _snprintf_s(path, sizeof path, _TRUNCATE, "%s\\state.lua", dir);
    SsOrderText(order, sizeof order); TsLuaStr(ord, sizeof ord, order);
    EngineSetting("shopItems", items, sizeof items, ""); TsLuaStr(itemsQ, sizeof itemsQ, items);
    if (SaveDir()[0]) _snprintf_s(file, sizeof file, _TRUNCATE, "%s\\tfengine.txt", SaveDir());
    else strcpy_s(file, sizeof file, "(the Saved Games folder wasn't found)");
    TsLuaStr(fileQ, sizeof fileQ, file);
    long f = g_tfeFeat;
    char body[4096];
    int n = _snprintf_s(body, sizeof body, _TRUNCATE,
        "-- written by Taffer's Engine (dxgi.dll) for its settings page; the settings themselves are in tfengine.txt\r\n"
        "tfengine = { version = %d, file = %s,\r\n"
        "  shopSort = %d, shopOrder = %s, shopBoxes = %d, shopRibbon = %d, shopItems = %s,\r\n"
        "  unsaved = %s,\r\n"
        "  feat = { pictures = %s, overlay = %s, icons = %s, lists = %s, menu = %s, cmds = %s } }\r\n",
        TFE_VERSION, fileQ, EngineSettingInt("shopSort", 1) ? 1 : 0, ord, g_stBoxes ? 1 : 0, g_stRibbon ? 1 : 0, itemsQ,
        g_tsUnsaved ? "true" : "false",
        (f & FEAT_PICTURES) ? "true" : "false", (f & FEAT_OVERLAY) ? "true" : "false", (f & FEAT_ICONS) ? "true" : "false",
        (f & FEAT_LISTS) ? "true" : "false", (f & FEAT_MENU) ? "true" : "false", (f & FEAT_CMDS) ? "true" : "false");
    if (n < 0) return;
    HANDLE h = CreateFileA(path, GENERIC_WRITE, FILE_SHARE_READ, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) { Log("settings page: ERROR %s can't be written (%lu)", path, GetLastError()); return; }
    DWORD w = 0;
    if (!WriteFile(h, body, (DWORD)n, &w, NULL) || w != (DWORD)n) Log("settings page: ERROR %s not written whole", path);
    CloseHandle(h);
}
// tfe_set key=value (the settings page). Known keys only; the value checked; written, applied, the state file again.
static void TsSet(const char *arg)
{
    char key[32] = "", val[200] = "";
    const char *eq = strchr(arg, '=');
    if (!eq || eq == arg || (size_t)(eq - arg) >= sizeof key) { Log("settings page: tfe_set \"%s\" - not key=value", arg); return; }
    memcpy(key, arg, (size_t)(eq - arg)); key[eq - arg] = 0;
    const char *v0 = eq + 1; while (*v0 == ' ') v0++;
    if (strlen(v0) >= sizeof val) { Log("settings page: tfe_set %s - the value is too long", key); return; }
    strcpy_s(val, sizeof val, v0);
    for (char *e = val + strlen(val); e > val && (e[-1] == ' ' || e[-1] == '\r' || e[-1] == '\n'); ) *--e = 0;
    for (int i = 0; i < (int)(sizeof TS_FLAGS / sizeof TS_FLAGS[0]); i++) {
        if (_stricmp(key, TS_FLAGS[i].key) != 0) continue;
        int on = !_stricmp(val, "1") || !_stricmp(val, "on") || !_stricmp(val, "yes") || !_stricmp(val, "true");
        if (!on && _stricmp(val, "0") && _stricmp(val, "off") && _stricmp(val, "no") && _stricmp(val, "false")) {
            Log("settings page: %s=%s - not on or off", key, val); return;
        }
        int ok = EngineSettingPut(TS_FLAGS[i].key, on ? "1" : "0");
        g_tsUnsaved = !ok;
        *TS_FLAGS[i].flag = on && (TS_FLAGS[i].flag != &g_ssOn || g_ssOrig);   // the sort needs the wrapper in
        Log("settings page: %s %s%s", TS_FLAGS[i].key, on ? "on" : "off", ok ? "" : " (ERROR tfengine.txt not written)");
        SettingsStateWrite();
        return;
    }
    if (!_stricmp(key, "shopOrder")) {
        char chk[256]; strcpy_s(chk, sizeof chk, val);
        for (char *ctx = NULL, *tok = strtok_s(chk, ", ", &ctx); tok; tok = strtok_s(NULL, ", ", &ctx)) {
            int known = 0;
            for (int f = 0; f < SS_FAMILIES; f++) if (!_stricmp(tok, SS_FAMILY_NAME[f])) known = 1;
            if (!known) { Log("settings page: shopOrder - unknown type \"%s\"", tok); return; }
        }
        SsSetOrder(val);
        char order[128]; SsOrderText(order, sizeof order);
        int ok = EngineSettingPut("shopOrder", order);
        g_tsUnsaved = !ok;
        Log("settings page: shopOrder %s%s", order, ok ? "" : " (ERROR tfengine.txt not written)");
        SettingsStateWrite();
        return;
    }
    Log("settings page: tfe_set - unknown setting \"%s\"", key);
}
static void __cdecl KexTfeSet(void) { char a[256]; KexArgs(a, sizeof a); TsSet(a); }
static KexCmd g_tfeCmds[] = { { "tfe_set", NULL, KexTfeSet, NULL } };
static void SettingsPageStart(void)   // game thread: the menu hook's first file
{
    if (!RVA_KEX_CONSOLE_FN || !OFF_KEX_HEAD || !OFF_KEX_TAIL || !RVA_KEX_ARGS_PTR) Log("settings page: the Kex console wasn't found - the page can't change settings");
    else if (CoreAddKexCmds(g_tfeCmds, (int)(sizeof g_tfeCmds / sizeof g_tfeCmds[0]))) { InterlockedOr(&g_tfeFeat, FEAT_CMDS); Log("settings page: tfe_set added to the Kex console"); }
    else Log("settings page: ERROR the Kex console isn't reachable - the page can't change settings");
    SettingsStateWrite();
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
    InstallShopSort(img);            // v49
    InstallMenuFiles(img);           // v50
}
