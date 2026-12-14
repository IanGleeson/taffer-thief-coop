// tfc_sigs.c: finds the game addresses the proxy uses by byte pattern (v24). #included by dxgi_proxy.c.
// The patterns come from sigs/make_sigs.py (tfc_sigs.h). Each entry carries where it was in the build it was
// checked against; that place is tried first, and only patterns that don't match there are looked for in the
// module's code (one pass over .text for all of them). A pattern has to occur exactly once. The exe's entries are
// resolved in DllMain; co-op stays off unless every one of them is found. Mission DLL entries (mod 1 = miss05) are
// resolved when that DLL is loaded.

// (tfc_sigs.h is included at the top of dxgi_proxy.c)

typedef struct { unsigned char b[128], m[128]; int n, q; } SigPat;   // m: 1 = fixed byte; q: anchor (2 fixed bytes)

static int SigParse(const char *s, SigPat *p)
{
    p->n = 0;
    while (s && *s && p->n < 128) {
        while (*s == ' ') s++;
        if (!*s) break;
        if (s[0] == '?') { p->b[p->n] = 0; p->m[p->n] = 0; s += 2; }
        else {
            unsigned v = 0;
            for (int k = 0; k < 2; k++, s++) v = v * 16 + (unsigned)(*s <= '9' ? *s - '0' : (*s | 0x20) - 'a' + 10);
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

// kind 1: RIP-relative (next instruction + disp32); kind 2: an image-base-relative table read, the disp32 is the rva
static unsigned SigData(unsigned char *base, int kind, unsigned at, int dispOff, int end, int addend)
{
    int disp = *(int *)(base + at + dispOff);
    return kind == 2 ? (unsigned)disp + (unsigned)addend : (unsigned)((long long)at + end + disp + addend);
}

static int g_sigsOk;   // 1 when every exe entry was found (optional ones aside)

// v36 (review): entries co-op works without (cosmetic): when one isn't found it stays 0 and is logged, but co-op isn't
// switched off for it; the code using it checks for 0
static int SigOptional(const char *name) { return strcmp(name, "RVA_LOCK_KNOB") == 0; }

// Resolves every entry of module mod (0 exe, 1 miss05) loaded at base. Returns the number not found.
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
        if (count[i][0] != 1) { Log("sigs: %s: found %d times%s", d->name, count[i][0], SigOptional(d->name) ? " (optional: co-op goes on without it)" : ""); if (!SigOptional(d->name)) missing++; continue; }
        unsigned v = d->kind == 0 ? found[i][0] + d->off : SigData(base, d->kind, found[i][0], d->dispOff, d->end, d->addend);
        if (v >= isize) { Log("sigs: %s: %X is outside the module", d->name, v); if (!SigOptional(d->name)) missing++; continue; }
        if (d->pat2 && count[i][1] == 1) {   // a second reference, if it is still there, has to agree
            unsigned v2 = SigData(base, d->kind, found[i][1], d->dispOff2, d->end2, d->addend);
            if (v2 != v) { Log("sigs: %s: references disagree (%X / %X)", d->name, v, v2); if (!SigOptional(d->name)) missing++; continue; }
        }
        g_rva[i] = v;
        if (v != d->hint) Log("sigs: %s at %X (was %X in the checked build)", d->name, v, d->hint);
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
