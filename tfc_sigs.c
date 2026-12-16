// tfc_sigs.c: finds the game addresses the proxy uses by byte pattern (v24).
// The patterns come from sigs/make_sigs.py (tfc_sigs.h). Each entry carries where it was in the build it was
// checked against; that place is tried first, and only patterns that don't match there are looked for in the
// module's code (one pass over .text for all of them). A pattern has to occur exactly once. The exe's entries are
// resolved in DllMain; co-op stays off unless every one of its own is found (v46: the engine features' entries, tfe_fixes.c,
// only switch their feature off). Mission DLL entries (mod 1 = miss05) are resolved when that DLL is loaded.
// v46: #included by tfe_core.c (the engine layer); sigs/test_sigs.c includes it alone (it needs Log and tfc_sigs.h).
// v41: kind 3 entries (OFF_*) are structure offsets read out of the game's own code: an instruction that uses the field
// (mov eax,[rcx+1CCh]) is found by pattern with the offset's bytes as wildcards, and the value there is what the proxy
// uses. A game update that changes such a structure moves the value with it, or breaks the pattern: then the offset is
// missing like an address (co-op off, or only its feature when it is optional), instead of the proxy reading the wrong
// field.

// (tfc_sigs.h is included at the top of dxgi_proxy.c, before tfe_core.c)

typedef struct { unsigned char b[128], m[128]; int n, q; } SigPat;   // m: 1 = fixed byte; q: anchor (2 fixed bytes)

static int SigParse(const char *s, SigPat *p)
{
    p->n = 0;
    while (s && *s && p->n < 128) {
        while (*s == ' ') s++;
        if (!*s) break;
        // v40 (audit 1.10): two characters per byte, checked (a lone '?' or hex digit at the end stepped past the string)
        if (!s[1] || (s[2] && s[2] != ' ')) return 0;
        if (s[0] == '?' && s[1] == '?') { p->b[p->n] = 0; p->m[p->n] = 0; s += 2; }
        else {
            unsigned v = 0;
            for (int k = 0; k < 2; k++, s++) {
                char c = (char)(*s | 0x20);
                if (*s >= '0' && *s <= '9') v = v * 16 + (unsigned)(*s - '0');
                else if (c >= 'a' && c <= 'f') v = v * 16 + (unsigned)(c - 'a' + 10);
                else return 0;
            }
            p->b[p->n] = (unsigned char)v; p->m[p->n] = 1;
        }
        p->n++;
    }
    // anchor: the middle of the longest run of fixed bytes (a run of at least 2)
    int best = -1, bestLen = 0;
    for (int i = 0; i < p->n;) {
        if (!p->m[i]) { i++; continue; }
        int j = i;
        while (j < p->n && p->m[j]) j++;
        if (j - i > bestLen) { bestLen = j - i; best = i + (j - i - 2) / 2; }
        i = j;
    }
    p->q = bestLen >= 2 ? best : -1;
    return p->n > 0 && p->q >= 0;
}

static int SigMatch(const unsigned char *at, const SigPat *p)
{
    for (int i = 0; i < p->n; i++) if (p->m[i] && at[i] != p->b[i]) return 0;
    return 1;
}

static int SigText(unsigned char *base, unsigned *va, unsigned *size)
{
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    IMAGE_SECTION_HEADER *sh = IMAGE_FIRST_SECTION(nt);
    for (int i = 0; i < nt->FileHeader.NumberOfSections; i++)
        if (memcmp(sh[i].Name, ".text", 6) == 0) { *va = sh[i].VirtualAddress; *size = sh[i].Misc.VirtualSize; return 1; }
    return 0;
}

// kind 1: RIP-relative (next instruction + disp32); kind 2: an image-base-relative table read, the disp32 is the rva;
// kind 3 (v41): a structure offset, the signed disp8 / disp32 / imm32 (end = its size) at dispOff
static unsigned SigData(unsigned char *base, int kind, unsigned at, int dispOff, int end, int addend)
{
    if (kind == 3) return end == 1 ? (unsigned)(int)*(signed char *)(base + at + dispOff) : (unsigned)*(int *)(base + at + dispOff);
    int disp = *(int *)(base + at + dispOff);
    return kind == 2 ? (unsigned)disp + (unsigned)addend : (unsigned)((long long)at + end + disp + addend);
}

static int g_sigsOk;   // 1 when every exe entry of co-op's own was found (optional ones and the engine features' aside)

// v36 (review): entries co-op works without (cosmetic): when one isn't found it stays 0 and is logged, but co-op isn't
// switched off for it; the code using it checks for 0. v40 (audit 1.9): test commands, achievement logging and checks,
// the verbose ghost table, the partner avatar's motions and poses, the Mods-page pictures - a game update that moves
// one of them no longer switches co-op off. v46: the Mods-page pictures are an engine feature now (SigFeature below).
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

// v46: entries of the engine features (tfe_fixes.c), which co-op doesn't use: the feature's name, NULL for any other
// entry. One not found switches that feature off and nothing else; co-op's verdict doesn't count it.
static const char *SigFeature(const char *name)
{
    static const struct { const char *sig, *feature; } feat[] = {
        { "RVA_ZIP_LOAD", "the Mods-page pictures" }, { "RVA_RML_LOADTEX", "the Mods-page pictures" },
        { "RVA_OVL_DESTROY_ZERO", "the overlay destroy fix" },   // v47
        { "RVA_FN_SHOP_ICON_CLAIM", "the shop icon fix" }, { "RVA_SHOP_ICON_SLOTS", "the shop icon fix" },   // v48
        { "RVA_FN_LOADOUT_ADD", "the shop sort" }, { "RVA_LOADOUT_LISTS", "the shop sort" },                  // v49
        { "RVA_OBJSRV_PTR", "the shop sort" }, { "RVA_SQ_INHERITS_CALL", "the shop sort" },
    };
    for (int i = 0; i < (int)(sizeof feat / sizeof feat[0]); i++) if (strcmp(name, feat[i].sig) == 0) return feat[i].feature;
    return NULL;
}
// v48 (review): co-op's own entries that an engine feature uses too - still counted for co-op; the log names the feature
static const char *SigAlsoFeature(const char *name)
{
    if (strcmp(name, "RVA_LOADOUT_DIRTY") == 0) return "the shop icon fix";
    if (strcmp(name, "RVA_FN_LOADOUT_LIST") == 0) return "the shop sort";   // v49
    if (strcmp(name, "RVA_RMLFILE_VT") == 0) return "the engine's menu files";   // v50
    if (strcmp(name, "RVA_KEX_CONSOLE_FN") == 0 || strcmp(name, "OFF_KEX_HEAD") == 0 || strcmp(name, "OFF_KEX_TAIL") == 0
        || strcmp(name, "RVA_KEX_ARGS_PTR") == 0) return "the engine's settings page";   // v52
    return NULL;
}
// how a missing entry is logged: "ERROR " in front of co-op's own, and what goes off after it
static const char *SigMissPre(const char *name) { return SigOptional(name) || SigFeature(name) ? "" : "ERROR "; }
static const char *SigMissPost(const char *name)
{
    static char buf[96];
    if (SigFeature(name)) { _snprintf_s(buf, sizeof buf, _TRUNCATE, " (engine feature off: %s)", SigFeature(name)); return buf; }
    if (SigAlsoFeature(name)) { _snprintf_s(buf, sizeof buf, _TRUNCATE, " (engine feature off too: %s)", SigAlsoFeature(name)); return buf; }
    return SigOptional(name) ? " (optional: co-op goes on without it)" : "";
}
static int SigCounts(const char *name) { return !SigOptional(name) && !SigFeature(name); }   // in co-op's verdict

// Resolves every entry of module mod (0 exe, 1 miss05) loaded at base. Returns the number of co-op's own entries not
// found (optional ones and the engine features' aside: each of those is 0 when missing, and its user checks).
static int SigResolve(unsigned char *base, int mod)
{
    unsigned tva, tsize;
    if (!SigText(base, &tva, &tsize)) { Log("sigs: no .text section"); return SIG_COUNT; }
    unsigned isize = ((IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew))->OptionalHeader.SizeOfImage;
    static SigPat pats[SIG_COUNT][2];
    int pend[SIG_COUNT * 2], npend = 0, missing = 0, scanned = 0;
    unsigned found[SIG_COUNT][2]; int count[SIG_COUNT][2]; char parsed[SIG_COUNT][2];
    memset(parsed, 0, sizeof parsed);
    for (int i = 0; i < SIG_COUNT; i++) {
        const TfcSig *d = &g_sigDefs[i];
        count[i][0] = count[i][1] = 0;
        if (d->mod != mod) continue;
        g_rva[i] = 0;
        for (int k = 0; k < 2; k++) {
            const char *s = k ? d->pat2 : d->pat;
            unsigned at = k ? d->at2 : d->at;
            if (!s) continue;
            if (!SigParse(s, &pats[i][k])) { Log("sigs: %s: bad pattern", d->name); continue; }
            parsed[i][k] = 1;
            if (at >= tva && at + pats[i][k].n <= tva + tsize && SigMatch(base + at, &pats[i][k])) { found[i][k] = at; count[i][k] = 1; }
            else pend[npend++] = i * 2 + k;
        }
    }
    if (npend) {   // a hint missed: not the checked build, so EVERY pattern is searched and has to occur exactly once
        npend = 0;     // (a short pattern still matching at its old place could otherwise be a leftover of moved code)
        for (int i = 0; i < SIG_COUNT; i++)
            for (int k = 0; k < 2; k++)
                if (g_sigDefs[i].mod == mod && parsed[i][k]) { count[i][k] = 0; pend[npend++] = i * 2 + k; }
    }
    if (npend) {   // one pass over the code for all of them
        scanned = npend;
        static short heads[65536];
        static short next[SIG_COUNT * 2];
        memset(heads, -1, sizeof heads);
        for (int j = 0; j < npend; j++) {
            SigPat *p = &pats[pend[j] / 2][pend[j] % 2];
            int key = p->b[p->q] | (p->b[p->q + 1] << 8);
            next[pend[j]] = heads[key]; heads[key] = (short)pend[j];
        }
        unsigned char *t = base + tva;
        for (unsigned x = 0; x + 1 < tsize; x++) {
            short e = heads[t[x] | (t[x + 1] << 8)];
            for (; e >= 0; e = next[e]) {
                SigPat *p = &pats[e / 2][e % 2];
                if ((int)x < p->q || x - p->q + p->n > tsize) continue;
                unsigned at = x - p->q;
                if (SigMatch(t + at, p)) { found[e / 2][e % 2] = tva + at; count[e / 2][e % 2]++; }
            }
        }
    }
    for (int i = 0; i < SIG_COUNT; i++) {
        const TfcSig *d = &g_sigDefs[i];
        if (d->mod != mod) continue;
        if (count[i][0] != 1) { Log("%ssigs: %s: found %d times%s", SigMissPre(d->name), d->name, count[i][0], SigMissPost(d->name)); if (SigCounts(d->name)) missing++; continue; }
        unsigned v = d->kind == 0 ? found[i][0] + d->off : SigData(base, d->kind, found[i][0], d->dispOff, d->end, d->addend);
        if (d->kind == 3 ? (v == 0 || v >= 0x100000) : v >= isize) {   // v41: an offset is never 0 or negative here
            Log("%ssigs: %s: %X is %s%s", SigMissPre(d->name), d->name, v, d->kind == 3 ? "no plausible structure offset" : "outside the module", SigMissPost(d->name));
            if (SigCounts(d->name)) missing++;
            continue;
        }
        if (d->pat2 && count[i][1] == 1) {   // a second reference, if it is still there, has to agree
            unsigned v2 = SigData(base, d->kind, found[i][1], d->dispOff2, d->end2, d->addend);
            if (v2 != v) { Log("%ssigs: %s: references disagree (%X / %X)%s", SigMissPre(d->name), d->name, v, v2, SigMissPost(d->name)); if (SigCounts(d->name)) missing++; continue; }
        }
        g_rva[i] = v;
        if (v != d->hint) Log("sigs: %s %s %X (was %X in the checked build)", d->name, d->kind == 3 ? "is" : "at", v, d->hint);
    }
    Log("sigs: module %d: %s, %d address(es) not found", mod, scanned ? "a hint missed - every pattern searched for" : "all at their hints", missing);
    return missing;
}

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

// Fills the displacement of a RIP-relative instruction at code address at (instruction length len, disp32 at
// dispOff) into buf so it points at the game address rva: the expected bytes of a check, or new ones of a patch.
static void SigRip(unsigned char *buf, const unsigned char *at, int dispOff, int len, unsigned char *base, unsigned rva)
{
    *(int *)(buf + dispOff) = (int)((long long)(base + rva) - (long long)(at + len));
}
