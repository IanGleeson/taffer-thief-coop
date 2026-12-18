// tfc_sigs.c: co-op's own game addresses (tfc_sigs.h, from sigs/sigs.txt), resolved with the engine's resolver
// (v54: api->SigResolve, through tfc_engine.c's SigResolveTable). v53: the engine's entries are a table of their own
// (engine/tfe_sigs.h; co-op reads the ones it uses by name, tfc_engine.c); co-op stays off unless every one of its own
// entries is found (the optional ones aside) and every engine entry it uses too (CoopEngineSigsOk).
// Mission DLL entries (mod 1 = miss05) are resolved when that DLL is loaded.
// #included by tfcoop.c after tfc_engine.c; sigs/test_sigs.c includes it with the engine's tfe_sigs.c.

static int g_sigsOk;   // 1 when every exe entry of co-op's own was found (optional ones and the engine features' aside)

// v36 (review): entries co-op works without (cosmetic): when one isn't found it stays 0 and is logged, but co-op isn't
// switched off for it; the code using it checks for 0. v40 (audit 1.9): test commands, achievement logging and checks,
// the verbose ghost table, the partner avatar's motions and poses, the Mods-page pictures - a game update that moves
// one of them no longer switches co-op off. (v46: the Mods-page pictures moved to the engine; v53: its entries too.)
static int SigOptional(const char *name)
{
    static const char *const opt[] = {
        "RVA_LOCK_KNOB",                                                      // the partner's lock knob angle
        "RVA_FROB_SEND", "RVA_DROP_ITEM",                                     // test commands (tfcoop_frob / tfcoop_drop)
        "RVA_ACH_UNLOCK", "RVA_ACH_PROGRESS", "RVA_ACH_INCSTAT", "RVA_ACH_SETSTAT",   // achievement log lines
        "RVA_ACH_REQUEST", "RVA_ACH_SRV_OBJ", "RVA_ACH_MAIN", "RVA_STAT_GET", "RVA_ON_GROUND",   // knockout achievement checks
        "RVA_GHOST_LOCAL_HASH",                                               // verbose ghost table log
        "RVA_MOTION_SET", "RVA_MOTION_DB", "RVA_TAG_TYPE", "RVA_MP_REGISTER", "RVA_MP_USED", "RVA_MP_CAP",
        "RVA_INTARRAY_SIZE", "RVA_MOTSET_SETUP", "RVA_MOTSET_BUILDMAP",       // the partner avatar's own motions
        "RVA_CREATURE_MGR", "RVA_NEW_COORD", "RVA_CREATURE_MODE", "RVA_GHOST_PLAY", "RVA_CREATURE_ATTACH_REL",   // carried-body pose
        // v41: structure offsets of the same features
        "OFF_GSTATE_TURN", "OFF_GSTATE_HEAD",                                 // a climbing avatar faces the ladder
        "OFF_GHOST_COORD", "OFF_GHOST_MOTION", "OFF_GHOST_SIZE",              // carried-body pose (the stand-in's ghost record)
        "OFF_CRMGR_INDEX", "OFF_CRMGR_LIST", "OFF_CRMGR_COUNT",
        "OFF_MDB_NAMES", "OFF_MDB_ACTBITS", "OFF_MDB_RECS", "OFF_MDB_COUNT", "OFF_MDB_ACTORS", "OFF_MDB_TAGDB",   // avatar motions
        "OFF_MSET_INFO", "OFF_MSET_INFOCOUNT", "OFF_MSET_MAP", "OFF_MSET_MAPCOUNT", "OFF_MSET_HANDLES", "OFF_MSET_HCOUNT", "OFF_MSET_MOTIONS",
    };
    for (int i = 0; i < (int)(sizeof opt / sizeof opt[0]); i++) if (strcmp(name, opt[i]) == 0) return 1;
    return 0;
}

// how a missing entry is logged: "ERROR " in front of co-op's own, and that co-op goes on without an optional one
static const char *SigMissPre(const char *name) { return SigOptional(name) ? "" : "ERROR "; }
static const char *SigMissPost(const char *name) { return SigOptional(name) ? " (optional: co-op goes on without it)" : ""; }
static int SigCounts(const char *name) { return !SigOptional(name); }   // in co-op's verdict
static const SigTable g_tfcSigTable = { "co-op", g_sigDefs, SIG_COUNT, g_rva, SigMissPre, SigMissPost, SigCounts };
static int SigResolve(unsigned char *base, int mod) { return SigResolveTable(&g_tfcSigTable, base, mod); }

// Addresses that the code hooked there needs at fixed distances from each other (a trampoline copies the
// bytes between them or resumes after them; a branch in a checked patch targets the other). 1 when all hold.
static int SigRelationsOk(void)
{
    static const struct { int a, b, d; } rel[] = {
        { SIG_RVA_HOOK, SIG_RVA_HOOK_NONZERO, 13 },            // cmp + je (13 bytes) replaced, resumes after
        { SIG_RVA_GHOST_RECV, SIG_RVA_GHOST_RECV_BODY, 8 },    // test + je skipped, 9 bytes copied from +8
        { SIG_RVA_LOOP_SITE, SIG_RVA_LOOP_RESUME, 10 },
        { SIG_RVA_STEER_HALF, SIG_RVA_STEER_RESUME, 15 },      // three mulss replaced
        { SIG_RVA_PHYS_SITE, SIG_RVA_PHYS_RESUME, 16 },
        { SIG_RVA_PHYS_SITE, SIG_RVA_PHYS_ALT, 0x3F },         // the je 36h in PHYS_BYTES
        { SIG_RVA_AI_GHOSTVEL, SIG_RVA_AI_GHOSTVEL_TAIL, 0x30 },
        { SIG_RVA_SESSION, SIG_RVA_LIMIT_BYTE, 0x54 },
    };
    int ok = 1;
    for (int i = 0; i < (int)(sizeof rel / sizeof rel[0]); i++)
        if (g_rva[rel[i].b] - g_rva[rel[i].a] != (unsigned)rel[i].d) {
            Log("sigs: %s is %d bytes after %s, expected %d", g_sigDefs[rel[i].b].name, (int)(g_rva[rel[i].b] - g_rva[rel[i].a]),
                g_sigDefs[rel[i].a].name, rel[i].d);
            ok = 0;
        }
    return ok;
}

// The engine's entries co-op uses itself (commands, the quest and service interfaces, the shop lists' rebuild, the menu file
// interface, the Kex console): co-op stays off when one of them is missing.
static int CoopEngineSigsOk(void)
{
    static const struct { const char *name; unsigned *v; } need[] = {
        { "RVA_CMD_SETS", &RVA_CMD_SETS }, { "RVA_CMD_TABLE", &RVA_CMD_TABLE }, { "RVA_CMD_COUNTS", &RVA_CMD_COUNTS },
        { "RVA_IID_QUESTDATA", &RVA_IID_QUESTDATA }, { "RVA_SERVICE_MGR", &RVA_SERVICE_MGR },
        { "RVA_FN_LOADOUT_LIST", &RVA_FN_LOADOUT_LIST }, { "RVA_LOADOUT_DIRTY", &RVA_LOADOUT_DIRTY }, { "RVA_RMLFILE_VT", &RVA_RMLFILE_VT },
        { "RVA_KEX_CONSOLE_FN", &RVA_KEX_CONSOLE_FN }, { "OFF_KEX_HEAD", &OFF_KEX_HEAD }, { "OFF_KEX_TAIL", &OFF_KEX_TAIL },
        { "RVA_KEX_ARGS_PTR", &RVA_KEX_ARGS_PTR },
    };
    int ok = 1;
    for (int i = 0; i < (int)(sizeof need / sizeof need[0]); i++)
        if (!*need[i].v) { Log("ERROR sigs: co-op needs the engine's %s, which wasn't found", need[i].name); ok = 0; }
    return ok;
}

// Co-op's verdict on the exe (CoopStart): co-op's own entries, their fixed distances, and the engine entries co-op uses
// (the engine resolved its own table before any plugin loaded). Once.
static int SigsExe(void)
{
    static int done;
    if (!done) {
        done = 1;
        __try { g_sigsOk = SigResolve((unsigned char *)GetModuleHandleW(NULL), 0) == 0 && SigRelationsOk() && CoopEngineSigsOk(); }
        __except (EXCEPTION_EXECUTE_HANDLER) { g_sigsOk = 0; Log("sigs: the game's code isn't readable"); }
    }
    return g_sigsOk;
}
