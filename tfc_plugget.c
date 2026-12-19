// tfc_plugget.c: Taffer's Engine plugins in co-op (v58; plan: analysis/plugin-sharing.md). #included by tfc_session.c after
// tfc_modget.c.
//
// 1. The join check. The hello's "plugins" lists the plugins this copy runs that every player needs (loaded, in, SetCoop
//    TFE_COOP_MATCH; Taffer's Co-op itself is checked by the protocol and its mod), "<name>:<sha256>:<version>" each. A
//    plugin that says TFE_COOP_LOCAL is each player's own and isn't listed. CompareHello refuses a join when the lists
//    differ (PgSame names the first difference).
// 2. The offer (client, PlugOfferSet): when the plugins are all that differs, the next start can run the host's set: a copy
//    here with the host's SHA-256 (installed, or downloaded from an earlier game) is switched on for that start, a plugin
//    the host doesn't run is left out of it, and a plugin missing here comes from the host when this player allows it:
//    acceptPlugins on (Settings, default off), a game with a Steam friend (the host is on this player's Steam friends list,
//    joined through Steam: not by address, not from the public list), and a yes to the files the page lists
//    (dialog_coop_plugins.rml; a file whose SHA-256 is one of PG_KNOWN, Taffer's own releases, isn't asked about).
// 3. The download: the fan mission's transfer (tfc_fmget.c, fmKind 2): hello want=plugins:<name>:<sha256>,...; for each,
//    M_FMINFO "<bytes>\n<name>.dll\n", its pieces, M_FMEND. Files go to Saved Games\tfcoop_mods\plugins\, then the engine
//    takes each (api->PluginAdd: it checks the SHA-256 and keeps it in tfengine\plugins_downloaded, switched off).
// 4. The next start (PgApply): api->PluginNextStart for each change, for that one start only; the player's own Plugins tab
//    settings stay as they were. The page asks for a restart (dialog_coop_restart.rml); tfcoop_restart keeps the game to join
//    in tfengine\tfcoop\rejoin.txt and starts the game again once this one has closed; the next start's menu joins it
//    (state "rejoin").
// 5. Messages for other plugins (tfcoop_api.h, api->Provide "tfcoop"): M_PLUG over co-op's connection.

#define PG_DIR "tfcoop_mods\\plugins"
#define PG_REJOIN "tfengine\\tfcoop\\rejoin.txt"
#define PG_REJOIN_LUA "tfengine\\tfcoop\\rejoin.lua"   // the answer to tfcoop_rejoinget (this copy's own pending rejoin)
#define PG_MAX 32

// SHA-256s of the plugins Taffer released (Taffer's Tweaks' tftweaks.dll is TFE_COOP_LOCAL, so it is never offered):
// a download of one of these isn't asked about. Add a release's hash here when one of its plugins every player needs.
static const char *const PG_KNOWN[] = { NULL };

static volatile LONG g_joinOpenNext, g_joinOpen;   // the page's next join is from the public list / the current one was

typedef struct { char name[64], sha[65], ver[32]; unsigned long long bytes; } PgItem;

static int PgKnown(const char *sha) { for (int i = 0; PG_KNOWN[i]; i++) if (!_stricmp(PG_KNOWN[i], sha)) return 1; return 0; }
static int PgNameOk(const char *n)   // a plugin's name as the engine takes it: letters, digits, _ - . (no dot first), at most 60
{
    size_t k = n ? strlen(n) : 0;
    if (!k || k > 60 || n[0] == '.') return 0;
    for (size_t i = 0; i < k; i++) if (!isalnum((unsigned char)n[i]) && n[i] != '_' && n[i] != '-' && n[i] != '.') return 0;
    return 1;
}
static int PgShaOk(const char *s)
{
    if (!s || strlen(s) != 64) return 0;
    for (int i = 0; i < 64; i++) if (!isxdigit((unsigned char)s[i])) return 0;
    return 1;
}

// The hello's lists: plugins = name:sha256:version for the plugins every player needs; plugsend = name:bytes of the same
// (a host can send any plugin it runs). Session thread.
static void PgHelloLists(char *list, size_t ln, char *send, size_t sn)
{
    list[0] = send[0] = 0;
    int n = g_api->PluginCount();
    for (int i = 0; i < n; i++) {
        TfePluginInfo x; x.size = sizeof x;
        if (!g_api->PluginGet(i, &x) || !x.loaded || !x.in || x.coop != TFE_COOP_MATCH || !_stricmp(x.name, "tfcoop") || !PgShaOk(x.sha256)) continue;
        char ver[32]; size_t k = 0;
        for (const char *c = x.version; *c && k < sizeof ver - 1; c++) if (isalnum((unsigned char)*c) || *c == '.' || *c == '-' || *c == '_') ver[k++] = *c;
        ver[k] = 0;
        size_t at = strlen(list);
        _snprintf_s(list + at, ln - at, _TRUNCATE, "%s%s:%s:%s", at ? "," : "", x.name, x.sha256, ver);
        at = strlen(send);
        _snprintf_s(send + at, sn - at, _TRUNCATE, "%s%s:%llu", at ? "," : "", x.name, x.bytes);
    }
}

// "a:sha:ver,b:sha:ver" into items; returns how many
static int PgParse(const char *list, PgItem *it, int max)
{
    int n = 0;
    for (const char *p = list; p && *p && n < max; ) {
        const char *e = strchr(p, ',');
        size_t len = e ? (size_t)(e - p) : strlen(p);
        char one[200];
        if (len < sizeof one) {
            memcpy(one, p, len); one[len] = 0;
            char *c1 = strchr(one, ':'), *c2 = c1 ? strchr(c1 + 1, ':') : NULL;
            if (c1) {
                *c1 = 0; if (c2) *c2 = 0;
                memset(&it[n], 0, sizeof it[n]);
                strncpy_s(it[n].name, sizeof it[n].name, one, _TRUNCATE);
                strncpy_s(it[n].sha, sizeof it[n].sha, c1 + 1, _TRUNCATE);
                if (c2) {   // (review) cleaned here too: the other copy's text goes into the page's list
                    size_t k = 0;
                    for (const char *c = c2 + 1; *c && k < sizeof it[n].ver - 1; c++) if (isalnum((unsigned char)*c) || *c == '.' || *c == '-' || *c == '_') it[n].ver[k++] = *c;
                    it[n].ver[k] = 0;
                }
                // (review) Taffer's Co-op itself is checked by the protocol and its mod, never as a plugin from the host
                if (PgNameOk(it[n].name) && PgShaOk(it[n].sha) && _stricmp(it[n].name, "tfcoop")) n++;
            }
        }
        p = e ? e + 1 : NULL;
    }
    return n;
}
static int PgFind(const PgItem *it, int n, const char *name) { for (int i = 0; i < n; i++) if (!_stricmp(it[i].name, name)) return i; return -1; }
static unsigned long long PgSendBytes(const char *send, const char *name)   // a plugsend entry's size, 0 when not there
{
    size_t k = strlen(name);
    for (const char *p = send; p && *p; ) {
        const char *e = strchr(p, ',');
        size_t len = e ? (size_t)(e - p) : strlen(p);
        if (len > k && !_strnicmp(p, name, k) && p[k] == ':') return _strtoui64(p + k + 1, NULL, 10);
        p = e ? e + 1 : NULL;
    }
    return 0;
}

// CompareHello: 1 when both copies run the same plugins (order aside); else diff names the first difference
static int PgSame(const char *mine, const char *theirs, char *diff, size_t n)
{
    static PgItem a[PG_MAX], b[PG_MAX];   // session thread only
    int na = PgParse(mine, a, PG_MAX), nb = PgParse(theirs, b, PG_MAX);
    for (int i = 0; i < na; i++) {
        int j = PgFind(b, nb, a[i].name);
        if (j < 0) { _snprintf_s(diff, n, _TRUNCATE, "the plugin %s runs only here", a[i].name); return 0; }
        if (_stricmp(a[i].sha, b[j].sha)) {
            if (a[i].ver[0] && b[j].ver[0] && strcmp(a[i].ver, b[j].ver))
                _snprintf_s(diff, n, _TRUNCATE, "the plugin %s is a different version (here %s, on the other PC %s)", a[i].name, a[i].ver, b[j].ver);
            else _snprintf_s(diff, n, _TRUNCATE, "the plugin %s is a different build on each PC", a[i].name);
            return 0;
        }
    }
    for (int j = 0; j < nb; j++)
        if (PgFind(a, na, b[j].name) < 0) { _snprintf_s(diff, n, _TRUNCATE, "the plugin %s runs only on the other PC", b[j].name); return 0; }
    return 1;
}

// Test only (coop_run plugmiss=<name>): this copy acts as if it had no copy of that plugin (both test copies of the game
// share one plugins folder), so the host's comes as a download
static int PgMissTest(const char *name)
{
    char v[400];
    return GetEnvironmentVariableA("TFCOOP_PLUGGET_MISS", v, sizeof v) > 0 && MgListHas(v, name);
}

// --- client: the offer ------------------------------------------------------------------------------------------------
// A failed handshake (lock not held), after ModOfferSet: the "plugins" offer when the plugins are all that differs.
static void PlugOfferSet(const char *mine, const char *theirs)
{
    static char a[TFC_MODS_MAX], b[TFC_MODS_MAX], send[TFC_MODS_MAX];   // session thread only
    SesLock(); int taken = S.fmOffer[0] != 0; SesUnlock();
    if (taken) return;   // the campaign's or the mods' offer first; the plugins' comes on the next join
    static const char *const keys[] = { "proto", "exe", "mods" };
    for (int i = 0; i < 3; i++) { HelloField(mine, keys[i], a, sizeof a); HelloField(theirs, keys[i], b, sizeof b); if (strcmp(a, b)) return; }
    {
        char fa[300], fb[300], why[300];
        HelloField(mine, "fm", fa, sizeof fa); HelloField(theirs, "fm", fb, sizeof fb);
        if (!FmSame(fa, fb, why, sizeof why)) return;
    }
    HelloField(mine, "plugins", a, sizeof a); HelloField(theirs, "plugins", b, sizeof b);
    HelloField(theirs, "plugsend", send, sizeof send);
    static PgItem host[PG_MAX], here[PG_MAX];
    int nh = PgParse(b, host, PG_MAX), nm = PgParse(a, here, PG_MAX);
    char from[64]; HelloField(theirs, "name", from, sizeof from); CleanText(from);
    static char get[sizeof S.plugGet], plan[sizeof S.plugPlan], ask[sizeof S.plugAsk];
    get[0] = plan[0] = ask[0] = 0;
    char sGet[600] = "", sOn[600] = "", sOff[600] = "", bad[300] = "";
    unsigned long long total = 0;
    int nGet = 0, nChange = 0;
    int nrec = g_api->PluginCount();
    for (int i = 0; i < nh && !bad[0]; i++) {
        if (PgFind(here, nm, host[i].name) >= 0 && !_stricmp(here[PgFind(here, nm, host[i].name)].sha, host[i].sha)) continue;   // runs here already
        int found = -1, src = 0;
        for (int r = 0; r < nrec && found < 0 && !bad[0]; r++) {
            TfePluginInfo x; x.size = sizeof x;
            if (!g_api->PluginGet(r, &x) || _stricmp(x.name, host[i].name) || _stricmp(x.sha256, host[i].sha) || PgMissTest(x.name)) continue;
            // (review) a copy that wouldn't run at the next start doesn't count: one marked Remove or changed since it was
            // accepted comes again (PluginAdd takes the Remove back or replaces the file); one that runs but stays out
            // would stay out again
            if (x.removing || x.damaged) continue;
            if (x.loaded && !x.in) { _snprintf_s(bad, sizeof bad, _TRUNCATE, "the plugin %s is here, but it doesn't start (its log or the engine's says why)", host[i].name); break; }
            found = r; src = x.source;
        }
        if (bad[0]) break;
        char line[160];
        if (found >= 0) {   // a copy here: on for the next start
            _snprintf_s(line, sizeof line, _TRUNCATE, "on %s %s\n", host[i].name, src == TFE_PLUG_DOWNLOADED ? host[i].sha : "installed");
            MgSayAdd(sOn, sizeof sOn, host[i].name, 0);
        } else {
            unsigned long long bytes = PgSendBytes(send, host[i].name);
            if (!bytes) { _snprintf_s(bad, sizeof bad, _TRUNCATE, "the host can't send the plugin %s", host[i].name); break; }
            char item[160]; _snprintf_s(item, sizeof item, _TRUNCATE, "%s:%s:%llu", host[i].name, host[i].sha, bytes);
            if (!PgKnown(host[i].sha)) {   // (review) every file the player isn't asked about is one of PG_KNOWN: else no offer
                char q[200]; _snprintf_s(q, sizeof q, _TRUNCATE, "%s|%s|%llu|%s", host[i].name, host[i].ver, bytes, host[i].sha);
                if (strlen(ask) + strlen(q) + 2 >= sizeof ask || strlen(get) + strlen(item) + 2 >= sizeof get) { strcpy_s(bad, sizeof bad, "the host runs too many plugins to list them all here"); break; }
                if (ask[0]) strcat_s(ask, sizeof ask, ";");
                strcat_s(ask, sizeof ask, q);
            }
            if (strlen(get) + strlen(item) + 2 >= sizeof get) { strcpy_s(bad, sizeof bad, "the host runs too many plugins to download at once"); break; }
            MgAppend(get, sizeof get, item);
            _snprintf_s(line, sizeof line, _TRUNCATE, "on %s %s\n", host[i].name, host[i].sha);
            MgSayAdd(sGet, sizeof sGet, host[i].name, bytes);
            total += bytes; nGet++;
        }
        if (strlen(plan) + strlen(line) >= sizeof plan) { strcpy_s(bad, sizeof bad, "too many plugin changes at once"); break; }
        strcat_s(plan, sizeof plan, line);
        nChange++;
    }
    for (int i = 0; i < nm && !bad[0]; i++) {   // what the host doesn't run: left out of the next start
        if (PgFind(host, nh, here[i].name) >= 0) continue;
        char line[100]; _snprintf_s(line, sizeof line, _TRUNCATE, "off %s\n", here[i].name);
        if (strlen(plan) + strlen(line) >= sizeof plan) { strcpy_s(bad, sizeof bad, "too many plugin changes at once"); break; }
        strcat_s(plan, sizeof plan, line);
        MgSayAdd(sOff, sizeof sOff, here[i].name, 0);
        nChange++;
    }
    if (!bad[0] && nGet) {   // a download: only with the player's say-so, and only from a Steam friend's game
        char accept[4], via[8]; SesLock(); strcpy_s(accept, sizeof accept, S.acceptPlugins); strcpy_s(via, sizeof via, S.via); SesUnlock();
        int friendGame = (!strcmp(via, "steam") || !strcmp(via, "test")) && TunHostFriend() && !g_joinOpen;
        if (strcmp(accept, "on"))
            _snprintf_s(bad, sizeof bad, _TRUNCATE, "turn on Accept plugins in your co-op Settings to get %s from a Steam friend's game, or install it yourself", sGet);
        else if (!friendGame)
            _snprintf_s(bad, sizeof bad, _TRUNCATE, "plugins only come from a Steam friend's game joined through Steam (an invite, the friends list or their code); install %s yourself", sGet);
    }
    if (!bad[0] && !nChange) return;
    if (bad[0]) {
        Log("plugget: no offer - %s", bad);
        SesLock();
        if (!strcmp(S.phase, "mismatch")) { size_t at = strlen(S.msg); _snprintf_s(S.msg + at, sizeof S.msg - at, _TRUNCATE, " It can't be fixed from here: %s.", bad); S.dirty = 1; }
        SesUnlock();
        return;
    }
    char size[24] = ""; if (nGet) FmSizeText(total, size, sizeof size);
    char sum[600] = "", part[3][620]; int np = 0;
    if (sGet[0]) _snprintf_s(part[np++], sizeof part[0], _TRUNCATE, "downloads %s", sGet);
    if (sOn[0]) _snprintf_s(part[np++], sizeof part[0], _TRUNCATE, "switches on %s", sOn);
    if (sOff[0]) _snprintf_s(part[np++], sizeof part[0], _TRUNCATE, "leaves out %s", sOff);
    {
        char l[1300] = "";
        for (int i = 0; i < np; i++) { if (i) strncat_s(l, sizeof l, i == np - 1 ? " and " : ", ", _TRUNCATE); strncat_s(l, sizeof l, part[i], _TRUNCATE); }
        _snprintf_s(sum, sizeof sum, _TRUNCATE, "The fix %s for your next start of the game, then restarts it and joins again. Your own plugin settings count again the start after.", l);
    }
    SesLock();
    strcpy_s(S.modSum, sizeof S.modSum, sum);
    strcpy_s(S.fmOffer, sizeof S.fmOffer, "plugins");
    strcpy_s(S.fmLabel, sizeof S.fmLabel, "the host's plugins");
    S.fmFile[0] = 0; strcpy_s(S.fmSize, sizeof S.fmSize, size); S.fmBytes = total;
    strcpy_s(S.plugGet, sizeof S.plugGet, get); strcpy_s(S.plugPlan, sizeof S.plugPlan, plan); strcpy_s(S.plugAsk, sizeof S.plugAsk, ask);
    strcpy_s(S.plugFrom, sizeof S.plugFrom, from[0] ? from : "the host");
    S.modFlow = 0; S.fmOfferSeq++; S.dirty = 1;
    SesUnlock();
    Log("plugget: offer - %d to download (%s), %d change(s) for the next start: %s", nGet, nGet ? size : "nothing", nChange, sum);
}

// BuildHello, a plugins download: "want=plugins:<name>:<sha256>,...\n"
static void PgWantLine(char *out, size_t n)
{
    static char get[sizeof S.plugGet];
    SesLock(); strcpy_s(get, sizeof get, S.plugGet); SesUnlock();
    _snprintf_s(out, n, _TRUNCATE, "want=plugins:");
    for (char *ctx = NULL, *tok = strtok_s(get, ",", &ctx); tok; tok = strtok_s(NULL, ",", &ctx)) {
        char *last = strrchr(tok, ':'); if (last) *last = 0;   // without the size
        size_t at = strlen(out);
        _snprintf_s(out + at, n - at, _TRUNCATE, "%s%s", out[at - 1] == ':' ? "" : ",", tok);
    }
    size_t at = strlen(out);
    _snprintf_s(out + at, n - at, _TRUNCATE, "\n");
}

// Every file is here: the page asks for the restart (dialog_coop_restart.rml). Nothing is written for the next start until
// the player says Restart (tfcoop_plugapply), so closing the question leaves their next start as it was. Session or game
// thread.
static void PgApply(void)
{
    SesLock();
    S.xferDir = 0; S.fmOffer[0] = 0;
    S.plugReadySeq++; SesSet("restart", "The host's plugins are ready. The game restarts to load them, then joins %s again.", S.plugFrom);
    SesUnlock();
    InterlockedExchange(&g_fmWant, 0);
    Log("plugget: ready - the page asks for the restart");
}
// tfcoop_plugapply <nonce> (the page's Restart, before tfcoop_restart): the next start's choices (S.plugPlan) to the engine.
// Writes tfengine\tfcoop\plugapply.lua: { nonce, ok, why }; the page restarts only on ok.
#define PG_APPLY_LUA "tfengine\\tfcoop\\plugapply.lua"
static void __cdecl CmdPlugApply(const char *arg)
{
    char nonce[24] = "";
    if (arg) sscanf_s(arg, "%23s", nonce, (unsigned)sizeof nonce);
    for (char *c = nonce; *c; c++) if (!isalnum((unsigned char)*c)) *c = '_';
    static char plan[sizeof S.plugPlan];
    SesLock(); strcpy_s(plan, sizeof plan, S.plugPlan); SesUnlock();
    int ok = plan[0] != 0, n = 0;
    if (ok) g_api->PluginNextStart(g_self, NULL, NULL, 0);   // nothing left from an earlier try
    for (char *ctx = NULL, *ln = ok ? strtok_s(plan, "\n", &ctx) : NULL; ln; ln = strtok_s(NULL, "\n", &ctx)) {
        char how[8] = "", name[64] = "", copy[72] = "";
        if (sscanf_s(ln, "%7s %63s %71s", how, (unsigned)sizeof how, name, (unsigned)sizeof name, copy, (unsigned)sizeof copy) < 2) continue;
        int on = !strcmp(how, "on");
        ok &= g_api->PluginNextStart(g_self, name, (on && strcmp(copy, "installed")) ? copy : NULL, on);
        n++;
    }
    if (!ok && plan[0]) g_api->PluginNextStart(g_self, NULL, NULL, 0);   // not half of it
    char body[300];
    int k = _snprintf_s(body, sizeof body, _TRUNCATE, "tfc_plugapply = { nonce = \"%s\", ok = %s, why = \"%s\" }\n", nonce, ok ? "true" : "false",
                        ok ? "" : (plan[0] ? "the next start couldn't be set up (the engine's log says why)" : "there is nothing to set up"));
    if (k > 0) WriteWholeFile(PG_APPLY_LUA, body, (DWORD)k);
    Log("plugget: %d choice(s) for the next start %s", n, ok ? "kept" : "- not kept");
}

// --- host: sending ------------------------------------------------------------------------------------------------------
// A running plugin by name and SHA-256: its file's path and size. 1 = found.
static int PgRunning(const char *name, const char *sha, char *path, size_t pn, unsigned long long *bytes)
{
    int n = g_api->PluginCount();
    for (int i = 0; i < n; i++) {
        TfePluginInfo x; x.size = sizeof x;
        if (g_api->PluginGet(i, &x) && x.loaded && x.in && x.coop == TFE_COOP_MATCH && !_stricmp(x.name, name) && !_stricmp(x.sha256, sha)) {
            strcpy_s(path, pn, x.path); *bytes = x.bytes;
            return 1;
        }
    }
    return 0;
}
// The next file of the current peer's list ("name:sha256" a item): opened and announced. 0 = it failed (closed).
static int PlugServeNext(void)
{
    char item[160] = "";
    {
        char *c = strchr(CUR.fmQ, ',');
        size_t k = c ? (size_t)(c - CUR.fmQ) : strlen(CUR.fmQ);
        if (k >= sizeof item) k = sizeof item - 1;
        memcpy(item, CUR.fmQ, k); item[k] = 0;
        memmove(CUR.fmQ, c ? c + 1 : CUR.fmQ + strlen(CUR.fmQ), strlen(c ? c + 1 : CUR.fmQ + strlen(CUR.fmQ)) + 1);
    }
    char *colon = strchr(item, ':'); if (colon) *colon = 0;
    char path[MAX_PATH]; unsigned long long b = 0;
    HANDLE h = INVALID_HANDLE_VALUE;
    if (colon && PgRunning(item, colon + 1, path, sizeof path, &b))
        h = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, NULL);
    LARGE_INTEGER sz; sz.QuadPart = 0;
    if (h == INVALID_HANDLE_VALUE || !GetFileSizeEx(h, &sz) || sz.QuadPart <= 0 || (unsigned long long)sz.QuadPart != b) {
        Log("plugget: ERROR the plugin %s can't be sent (%lu)", item, GetLastError());
        if (h != INVALID_HANDLE_VALUE) CloseHandle(h);
        char t[200]; _snprintf_s(t, sizeof t, _TRUNCATE, "The host's game couldn't open its plugin %s.", item);
        SendMsg(M_BUSY, t, (unsigned)strlen(t));
        CloseConn();
        return 0;
    }
    if (CUR.fmHandle && CUR.fmHandle != INVALID_HANDLE_VALUE) CloseHandle(CUR.fmHandle);
    CUR.fmHandle = h; CUR.fmCrc = 0; CUR.fmIdx++;
    CUR.fmFileEnd = CUR.fmPos + (unsigned long long)sz.QuadPart;
    _snprintf_s(CUR.fmName, sizeof CUR.fmName, _TRUNCATE, "%s.dll", item);
    char info[200]; _snprintf_s(info, sizeof info, _TRUNCATE, "%llu\n%s\n", (unsigned long long)sz.QuadPart, CUR.fmName);
    SendMsg(M_FMINFO, info, (unsigned)strlen(info));
    Log("plugget: sending %s (%lld bytes) to %s", CUR.fmName, sz.QuadPart, CUR.name);
    return 1;
}
// A hello with want=plugins:<name>:<sha256>,... (key checked): send them, or say why not
static void PlugServeBegin(const char *who, const char *list)
{
    static char q[sizeof ((Peer *)0)->fmQ], l[TFC_MODS_MAX];   // session thread only
    char why[220] = ""; unsigned long long total = 0; int n = 0;
    q[0] = 0;
    strncpy_s(l, sizeof l, list, _TRUNCATE);
    for (char *ctx = NULL, *tok = strtok_s(l, ",", &ctx); tok && !why[0]; tok = strtok_s(NULL, ",", &ctx)) {
        char *colon = strchr(tok, ':');
        char path[MAX_PATH]; unsigned long long b = 0;
        if (colon) *colon = 0;
        if (!colon || !PgNameOk(tok) || !PgShaOk(colon + 1) || !PgRunning(tok, colon + 1, path, sizeof path, &b)) {
            _snprintf_s(why, sizeof why, _TRUNCATE, "The host can't send the plugin %s. It may have changed since you joined; join again.", PgNameOk(tok) ? tok : "asked for");
            break;
        }
        *colon = ':';
        if (strlen(q) + strlen(tok) + 2 >= sizeof q) { strcpy_s(why, sizeof why, "Too many plugins asked for at once."); break; }
        MgAppend(q, sizeof q, tok);
        total += b; n++;
    }
    if (!why[0] && !n) strcpy_s(why, sizeof why, "No plugins were asked for.");
    if (why[0]) {
        Log("plugget: %s asked for our plugins - refused (%s)", who, why);
        SendMsg(M_BUSY, why, (unsigned)strlen(why));
        CloseConnGently();
        return;
    }
    CUR.fm = 1; CUR.fmKind = 2; CUR.fmSize = total; CUR.fmPos = CUR.fmAck = 0; CUR.fmFileEnd = 0; CUR.fmIdx = 0;
    strcpy_s(CUR.fmQ, sizeof CUR.fmQ, q);
    strcpy_s(CUR.name, sizeof CUR.name, who);
    Log("plugget: %s downloads %d of our plugins (%llu bytes): %s", who, n, total, q);
    if (!PlugServeNext()) return;
    char sz[24]; FmSizeText(total, sz, sizeof sz);
    SesLock(); SesSet(S.peer ? NULL : "listening", n == 1 ? "%s is downloading %d plugin (%s) from you." : "%s is downloading %d plugins (%s) from you.", who, n, sz); SesUnlock();
}

// --- client: the files ----------------------------------------------------------------------------------------------------
static int PgNth(const char *list, int i, PgItem *out)   // the i-th (from 0) "name:sha256:bytes" of S.plugGet
{
    for (const char *p = list; p && *p; i--) {
        const char *e = strchr(p, ',');
        size_t len = e ? (size_t)(e - p) : strlen(p);
        if (i == 0) {
            char one[200]; if (len >= sizeof one) return 0;
            memcpy(one, p, len); one[len] = 0;
            char *c1 = strchr(one, ':'), *c2 = c1 ? strchr(c1 + 1, ':') : NULL;
            if (!c1 || !c2) return 0;
            *c1 = *c2 = 0;
            memset(out, 0, sizeof *out);
            strncpy_s(out->name, sizeof out->name, one, _TRUNCATE); strncpy_s(out->sha, sizeof out->sha, c1 + 1, _TRUNCATE);
            out->bytes = _strtoui64(c2 + 1, NULL, 10);
            return 1;
        }
        p = e ? e + 1 : NULL;
    }
    return 0;
}
static void PgPartPath(const PgItem *it, char *out, size_t n) { _snprintf_s(out, n, _TRUNCATE, "%s\\" PG_DIR "\\%s-%.16s.dll.part", g_savedGames, it->name, it->sha); }

static void PlugInfo(const char *p, unsigned len)   // M_FMINFO on a plugins download
{
    char t[300]; unsigned m = len < sizeof t - 1 ? len : (unsigned)sizeof t - 1;
    memcpy(t, p, m); t[m] = 0;
    char *nl = strchr(t, '\n'), file[128] = "";
    unsigned long long bytes = _strtoui64(t, NULL, 10);
    if (nl) { char *e = strchr(nl + 1, '\n'); if (e) *e = 0; strncpy_s(file, sizeof file, nl + 1, _TRUNCATE); }
    static char get[sizeof S.plugGet];
    unsigned long long total;
    SesLock(); strcpy_s(get, sizeof get, S.plugGet); total = S.fmBytes; SesUnlock();
    PgItem it; char want[80];
    int known = PgNth(get, CUR.fmIdx, &it);
    _snprintf_s(want, sizeof want, _TRUNCATE, "%s.dll", known ? it.name : "");
    if (!known || _stricmp(file, want) || bytes != it.bytes) {
        Log("plugget: ERROR the host offers \"%s\" (%llu bytes), expected %s (%llu bytes)", file, bytes, known ? want : "nothing", known ? it.bytes : 0ull);
        FmFail("the host sent something other than the plugins it named.");
        return;
    }
    char dir[MAX_PATH];
    MgDirMake();
    _snprintf_s(dir, sizeof dir, _TRUNCATE, "%s\\" PG_DIR, g_savedGames); CreateDirectoryA(dir, NULL);
    if (CUR.fmHandle && CUR.fmHandle != INVALID_HANDLE_VALUE) { CloseHandle(CUR.fmHandle); CUR.fmHandle = NULL; }   // (review) an M_FMINFO twice
    if (CUR.fmIdx == 0) {
        ULARGE_INTEGER freeB;
        if (GetDiskFreeSpaceExA(dir, &freeB, NULL, NULL) && freeB.QuadPart < total + (64ull << 20)) { FmFail("there isn't enough free space for the plugins."); return; }
        CUR.fmSize = total; CUR.fmPos = CUR.fmAck = 0;
        char sz[24]; FmSizeText(total, sz, sizeof sz);
        SesLock(); S.xferDir = 2; S.xferDone = 0; S.xferTotal = (unsigned)total; SesSet("downloading", "Downloading the host's plugins (%s)...", sz); SesUnlock();
    }
    char part[MAX_PATH]; PgPartPath(&it, part, sizeof part);
    HANDLE h = CreateFileA(part, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_FLAG_SEQUENTIAL_SCAN, NULL);
    if (h == INVALID_HANDLE_VALUE) {
        char why[160]; _snprintf_s(why, sizeof why, _TRUNCATE, "%s couldn't be saved (Windows error %lu).", want, GetLastError());
        FmFail(why);
        return;
    }
    CUR.fmHandle = h; CUR.fmCrc = 0; CUR.fmIdx++;
    CUR.fmFileEnd = CUR.fmPos + bytes;
    strcpy_s(CUR.fmName, sizeof CUR.fmName, want); strcpy_s(CUR.fmPart, sizeof CUR.fmPart, part);
    Log("plugget: downloading %s (%llu bytes) to %s", want, bytes, part);
}

static void PlugFileEnd(unsigned crc)   // M_FMEND on a plugins download, the file whole and closed (tfc_fmget.c FmEnd)
{
    static char get[sizeof S.plugGet];
    char from[64];
    SesLock(); strcpy_s(get, sizeof get, S.plugGet); strcpy_s(from, sizeof from, S.plugFrom); SesUnlock();
    PgItem it;
    if (!PgNth(get, CUR.fmIdx - 1, &it)) { FmFail("the plugins arrived out of order."); return; }
    // the engine checks the SHA-256 the host named and keeps it in tfengine\plugins_downloaded (switched off)
    int r = g_api->PluginAdd(g_self, CUR.fmPart, it.name, it.sha, from);
    if (!r) {
        DeleteFileA(CUR.fmPart); CUR.fmPart[0] = 0;
        char why[200]; _snprintf_s(why, sizeof why, _TRUNCATE, "the plugin %s isn't the file the host named, or it couldn't be kept (the engine's log says which).", it.name);
        FmFail(why);
        return;
    }
    if (r == 2) DeleteFileA(CUR.fmPart);   // that copy was there already
    CUR.fmPart[0] = 0;
    Log("plugget: %s (%.12s) downloaded and kept by the engine (CRC %08X)", it.name, it.sha, crc);
    PgItem nx;
    if (PgNth(get, CUR.fmIdx, &nx)) return;   // the next one comes
    CUR.fmDone = 1;
    Log("plugget: all %d plugins downloaded", CUR.fmIdx);
    PgApply();
    CloseConnGently(); TunStop();
}

// --- the restart (game thread: the page's commands) ----------------------------------------------------------------------
// script (this PC's code page) as PowerShell's -EncodedCommand wants it: base64 of its UTF-16LE text. 1 = it fitted.
static int PgPsEncode(const char *script, char *out, size_t n)
{
    static WCHAR w[4096];
    int wl = MultiByteToWideChar(CP_ACP, 0, script, -1, w, (int)(sizeof w / sizeof w[0]));
    if (wl <= 1) return 0;
    const unsigned char *b = (const unsigned char *)w;
    size_t bn = (size_t)(wl - 1) * 2;   // without the terminating 0
    if ((bn + 2) / 3 * 4 + 1 > n) return 0;
    static const char B64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    char *o = out;
    for (size_t i = 0; i < bn; i += 3) {
        unsigned v = (unsigned)b[i] << 16 | (i + 1 < bn ? (unsigned)b[i + 1] << 8 : 0) | (i + 2 < bn ? b[i + 2] : 0);
        *o++ = B64[v >> 18 & 63]; *o++ = B64[v >> 12 & 63];
        *o++ = i + 1 < bn ? B64[v >> 6 & 63] : '=';
        *o++ = i + 2 < bn ? B64[v & 63] : '=';
    }
    *o = 0;
    return 1;
}
static void PgPsQuote(const char *in, char *out, size_t n)   // for a PowerShell '...' string: a ' is doubled (non-ASCII as is)
{
    size_t k = 0;
    for (const char *c = in; *c && k + 3 < n; c++) { if (*c == '\'') out[k++] = '\''; out[k++] = *c; }
    out[k] = 0;
}
// tfcoop_restart <the game to join>: kept in rejoin.txt, and a helper starts the game again once this one has closed (the
// page quits the game right after). A copy started from its exe (steam_appid.txt in the game folder, as test copies are)
// starts the same way with the same options; any other through Steam, which adds the player's launch options.
static void __cdecl CmdRestart(const char *arg)
{
    char target[200] = "";
    if (arg) strncpy_s(target, sizeof target, arg, _TRUNCATE);
    for (char *c = target; *c; c++) if (*c == '\r' || *c == '\n' || *c == '\'' || *c == '"') *c = ' ';
    char body[260]; long long now = (long long)time(NULL);
    int n = _snprintf_s(body, sizeof body, _TRUNCATE, "%lld\n%s\n", now, target);
    if (n <= 0 || !WriteWholeFile(PG_REJOIN, body, (DWORD)n)) Log("plugget: ERROR rejoin.txt couldn't be written - join again by hand after the restart");
    char appid[MAX_PATH]; _snprintf_s(appid, sizeof appid, _TRUNCATE, "%s\\steam_appid.txt", g_gameDir);
    int direct = GetFileAttributesA(appid) != INVALID_FILE_ATTRIBUTES;
    char ps[MAX_PATH]; UINT sl = GetSystemDirectoryA(ps, MAX_PATH - 40);
    if (!sl || sl >= MAX_PATH - 40) { Log("plugget: ERROR no system folder - start the game again by hand"); return; }
    strcat_s(ps, sizeof ps, "\\WindowsPowerShell\\v1.0\\powershell.exe");
    static char script[4096], cmdline[24000];
    char exe[MAX_PATH], qexe[2 * MAX_PATH], qdir[2 * MAX_PATH];
    GetModuleFileNameA(NULL, exe, MAX_PATH);
    PgPsQuote(exe, qexe, sizeof qexe); PgPsQuote(g_gameDir, qdir, sizeof qdir);
    if (direct) {   // the exe again, with this run's options
        const char *cl = GetCommandLineA(), *args = cl;
        if (*args == '"') { args = strchr(args + 1, '"'); args = args ? args + 1 : cl + strlen(cl); }
        else { while (*args && *args != ' ') args++; }
        while (*args == ' ') args++;
        char q[1500]; PgPsQuote(args, q, sizeof q);
        _snprintf_s(script, sizeof script, _TRUNCATE, "Wait-Process -Id %lu -Timeout 120 -ErrorAction SilentlyContinue; Start-Sleep -Milliseconds 800; "
                    "Start-Process -FilePath '%s' -WorkingDirectory '%s'%s%s%s", GetCurrentProcessId(), qexe, qdir, q[0] ? " -ArgumentList '" : "", q, q[0] ? "'" : "");
    } else {
        _snprintf_s(script, sizeof script, _TRUNCATE, "Wait-Process -Id %lu -Timeout 120 -ErrorAction SilentlyContinue; Start-Sleep -Seconds 2; "
                    "Start-Process 'steam://rungameid/4200960'", GetCurrentProcessId());
    }
    // -EncodedCommand: the script as base64 of UTF-16LE, so nothing in it (quotes in the options or the paths) meets the
    // command line's own quoting
    int at = _snprintf_s(cmdline, sizeof cmdline, _TRUNCATE, "\"%s\" -NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand ", ps);
    if (at < 0 || !PgPsEncode(script, cmdline + at, sizeof cmdline - (size_t)at)) { Log("plugget: ERROR the restart helper's command is too long - start the game again by hand"); return; }
    STARTUPINFOA si; PROCESS_INFORMATION pi;
    memset(&si, 0, sizeof si); si.cb = sizeof si; memset(&pi, 0, sizeof pi);
    if (!CreateProcessA(ps, cmdline, NULL, NULL, FALSE, CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP, NULL, g_gameDir, &si, &pi)) {
        Log("plugget: ERROR the restart helper couldn't start (%lu) - start the game again by hand", GetLastError());
        return;
    }
    CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
    Log("plugget: restarting the game (%s) to load the host's plugins, then joining %s", direct ? "its exe, as started" : "through Steam", target[0] ? target : "(nothing kept)");
}
// tfcoop_plugcancel: the player said no to the restart: the next start runs their own plugins
static void __cdecl CmdPlugCancel(void)
{
    g_api->PluginNextStart(g_self, NULL, NULL, 0);
    SesLock(); S.plugPlan[0] = 0; SesUnlock();
    Log("plugget: the restart was declined - the next start runs your own plugins");
}
// tfcoop_joinopen 0|1 (the page, just before tfcoop_join): the join is from the public list (no plugins from there)
static void __cdecl CmdJoinOpen(const char *arg) { InterlockedExchange(&g_joinOpenNext, arg && arg[0] == '1'); }
// tfcoop_rejoined: the page took the game to join after a restart (state "rejoin")
static void __cdecl CmdRejoined(void) { SesLock(); S.rejoin[0] = 0; S.dirty = 1; SesUnlock(); DeleteFileA(PG_REJOIN_LUA); }
// tfcoop_rejoinget <nonce> (the main menu, before the Co-op page has a key): this copy's own pending rejoin into rejoin.lua,
// with the caller's nonce. (Run pl1c: a file written once at start-up was read by the other copy of the game sharing the
// folder, which joined its own game; asked this way, each copy hears only its own.)
static void __cdecl CmdRejoinGet(const char *arg)
{
    char nonce[24] = "", target[200]; int seq;
    if (arg) sscanf_s(arg, "%23s", nonce, (unsigned)sizeof nonce);
    for (char *c = nonce; *c; c++) if (!isalnum((unsigned char)*c)) *c = '_';
    SesLock(); strcpy_s(target, sizeof target, S.rejoin); seq = S.rejoinSeq; SesUnlock();
    char lua[300]; int k = _snprintf_s(lua, sizeof lua, _TRUNCATE, "tfc_rejoin = { nonce = \"%s\", seq = %d, target = \"%s\" }\n", nonce, seq, target);
    if (k > 0) WriteWholeFile(PG_REJOIN_LUA, lua, (DWORD)k);
}

// Start-up (session thread): a restart for the host's plugins left the game to join; the menu joins it (state rejoin)
static void PgRejoinRead(void)
{
    DeleteFileA(PG_REJOIN_LUA);   // (review) one from an earlier start that never reached the menu
    char *t = NULL; DWORD sz = 0;
    if (!ReadWholeFile(PG_REJOIN, &t, &sz)) return;
    DeleteFileA(PG_REJOIN);
    long long at = _strtoi64(t, NULL, 10), now = (long long)time(NULL);
    char *nl = strchr(t, '\n'), target[200] = "";
    if (nl) { char *e = strchr(nl + 1, '\n'); if (e) *e = 0; strncpy_s(target, sizeof target, nl + 1, _TRUNCATE); }
    free(t);
    if (!target[0] || now < at || now - at > 600) { Log("plugget: rejoin.txt %s - not joined", target[0] ? "is older than 10 minutes" : "names no game"); return; }
    for (char *c = target; *c; c++) if (*c == '"' || *c == '\\' || *c == '[' || *c == ']') *c = ' ';
    SesLock(); strcpy_s(S.rejoin, sizeof S.rejoin, target); S.rejoinSeq++; S.dirty = 1; SesUnlock();
    Log("plugget: back after the restart for the host's plugins - the menu joins %s", target);
}

// --- messages for other plugins (tfcoop_api.h) ------------------------------------------------------------------------
// Out: Send queues; the session loop sends (PgPump). In: HandleMsg M_PLUG queues; LoopExtra delivers (PgDeliver).
// M_PLUG: uint8 to, uint8 from, uint8 channel length, the channel, the data. The host forwards a client's message to the
// players it is for and puts the true sender in "from".
typedef struct PgMsg { struct PgMsg *next; int to, from; char chan[33]; unsigned len; unsigned char data[1]; } PgMsg;
static PgMsg *g_pgOut, *g_pgIn;
static int g_pgOutN, g_pgInN;
static SRWLOCK g_pgLock = SRWLOCK_INIT;
#define PG_QUEUE_MAX 256
#define PG_LISTEN_MAX 64
static struct { TfePlugin *p; char chan[33]; TfcoopRecvFn fn; void *user; } g_pgListen[PG_LISTEN_MAX];
static int g_pgListens;

static int PgChanOk(const char *c)
{
    size_t k = c ? strlen(c) : 0;
    if (!k || k > 32) return 0;
    for (size_t i = 0; i < k; i++) if (!isalnum((unsigned char)c[i]) && c[i] != '_' && c[i] != '-' && c[i] != '.') return 0;
    return 1;
}
static PgMsg *PgNew(const char *chan, int to, int from, const void *data, unsigned len)
{
    PgMsg *m = (PgMsg *)malloc(sizeof *m + len);
    if (!m) return NULL;
    m->next = NULL; m->to = to; m->from = from; m->len = len;
    strcpy_s(m->chan, sizeof m->chan, chan);
    if (len) memcpy(m->data, data, len);
    return m;
}
static void PgPush(PgMsg **q, int *n, PgMsg *m)   // at the end (lock held)
{
    PgMsg **at = q; while (*at) at = &(*at)->next;
    *at = m; (*n)++;
}
static void PgFreeAll(PgMsg **q, int *n) { while (*q) { PgMsg *m = *q; *q = m->next; free(m); } *n = 0; }
static void PgReset(void)   // leaving the co-op game: nothing waiting goes anywhere
{
    AcquireSRWLockExclusive(&g_pgLock);
    int had = g_pgOutN + g_pgInN;
    PgFreeAll(&g_pgOut, &g_pgOutN); PgFreeAll(&g_pgIn, &g_pgInN);
    ReleaseSRWLockExclusive(&g_pgLock);
    if (had) Log("plugmsg: %d plugin message(s) dropped on leaving", had);
}
static int PgMyNum(void) { int r; SesLock(); r = S.role == R_HOST ? 1 : S.myNum; SesUnlock(); return r; }

static int ApiCoSession(void)
{
    int r; SesLock(); r = S.role == R_HOST ? TFCOOP_HOST : (S.role == R_CLIENT && S.peer) ? TFCOOP_CLIENT : TFCOOP_NONE; SesUnlock();
    return r;
}
static int ApiCoPlayers(TfcoopPlayer *out, int max)
{
    if (!out || max <= 0) return 0;
    char ros[sizeof S.roster]; int role, mine;
    SesLock(); strcpy_s(ros, sizeof ros, S.roster); role = S.role; mine = role == R_HOST ? 1 : S.myNum; SesUnlock();
    if (role == R_NONE) return 0;
    int n = 0;
    for (char *ctx = NULL, *ln = strtok_s(ros, "\n", &ctx); ln && n < max; ln = strtok_s(NULL, "\n", &ctx)) {
        int num = 0, seat = 0, at = 0;
        if (sscanf_s(ln, "%d %d %n", &num, &seat, &at) < 2) continue;
        memset(&out[n], 0, sizeof out[n]);
        out[n].number = num; out[n].seat = seat; out[n].me = num == mine;
        strncpy_s(out[n].name, sizeof out[n].name, ln + at, _TRUNCATE);
        n++;
    }
    return n;
}
static int ApiCoSend(TfePlugin *self, const char *channel, int to, const void *data, unsigned len)
{
    (void)self;
    if (!PgChanOk(channel) || len > TFCOOP_MSG_MAX || (len && !data) || to < 0 || to > 255) return 0;
    if (ApiCoSession() == TFCOOP_NONE) return 0;
    PgMsg *m = PgNew(channel, to, PgMyNum(), data, len);
    if (!m) return 0;
    int ok = 0;
    AcquireSRWLockExclusive(&g_pgLock);
    if (g_pgOutN < PG_QUEUE_MAX) { PgPush(&g_pgOut, &g_pgOutN, m); ok = 1; }
    ReleaseSRWLockExclusive(&g_pgLock);
    if (!ok) { free(m); Log("plugmsg: ERROR too many plugin messages waiting to go - one on %s dropped", channel); return 0; }
    SesWake();
    return 1;
}
static int ApiCoListen(TfePlugin *self, const char *channel, TfcoopRecvFn fn, void *user)
{
    if (!PgChanOk(channel) || !fn) return 0;
    int ok = 0;
    AcquireSRWLockExclusive(&g_pgLock);
    if (g_pgListens < PG_LISTEN_MAX) {
        g_pgListen[g_pgListens].p = self; strcpy_s(g_pgListen[g_pgListens].chan, sizeof g_pgListen[0].chan, channel);
        g_pgListen[g_pgListens].fn = fn; g_pgListen[g_pgListens].user = user; g_pgListens++; ok = 1;
    }
    ReleaseSRWLockExclusive(&g_pgLock);
    if (!ok) Log("plugmsg: ERROR more than %d plugin listeners - %s not added", PG_LISTEN_MAX, channel);
    return ok;
}
static const TfcoopApi g_coApi = { sizeof(TfcoopApi), TFCOOP_API_VERSION, ApiCoSession, ApiCoPlayers, ApiCoSend, ApiCoListen };

static void PgSendWire(const PgMsg *m)   // session thread: to the current peer
{
    static unsigned char buf[3 + 32 + TFCOOP_MSG_MAX];
    size_t cl = strlen(m->chan);
    buf[0] = (unsigned char)m->to; buf[1] = (unsigned char)m->from; buf[2] = (unsigned char)cl;
    memcpy(buf + 3, m->chan, cl);
    if (m->len) memcpy(buf + 3 + cl, m->data, m->len);
    SendMsg(M_PLUG, buf, (unsigned)(3 + cl + m->len));
}
static void PgRoute(const PgMsg *m, int fromPeer)   // host: to the clients it is for (not back to fromPeer)
{
    int sv = g_cur;
    for (g_cur = 0; g_cur < TFC_MAX_PEERS; g_cur++)
        if (CUR.s != INVALID_SOCKET && CUR.hello && g_cur != fromPeer && (m->to == 0 || CUR.num == m->to)) PgSendWire(m);
    g_cur = sv;
}
static void PgPump(void)   // session thread, each loop: the queued messages out
{
    AcquireSRWLockExclusive(&g_pgLock);
    PgMsg *q = g_pgOut; g_pgOut = NULL; g_pgOutN = 0;
    ReleaseSRWLockExclusive(&g_pgLock);
    if (!q) return;
    int host = SesRole() == R_HOST;
    while (q) {
        PgMsg *m = q; q = m->next;
        if (host) PgRoute(m, -1);
        else { int sv = g_cur; FOR_PEERS(PgSendWire(m)); g_cur = sv; }
        free(m);
    }
}
static void PgIncoming(const char *p, unsigned len)   // HandleMsg: M_PLUG from the current peer
{
    if (len < 3 || p[2] <= 0 || p[2] > 32 || len < 3u + (unsigned char)p[2]) { Log("plugmsg: a malformed plugin message from %s - dropped", CUR.name); return; }
    char chan[33]; unsigned cl = (unsigned char)p[2];
    if (len - 3 - cl > TFCOOP_MSG_MAX) { Log("plugmsg: a plugin message of %u bytes from %s - over %u, dropped", len - 3 - cl, CUR.name, TFCOOP_MSG_MAX); return; }   // (review) PgSendWire's buffer
    memcpy(chan, p + 3, cl); chan[cl] = 0;
    if (!PgChanOk(chan)) return;
    int to = (unsigned char)p[0], from = (unsigned char)p[1];
    int host = SesRole() == R_HOST;
    if (host) from = CUR.num;   // the true sender
    PgMsg *m = PgNew(chan, to, from, p + 3 + cl, len - 3 - cl);
    if (!m) return;
    if (host && to != 1) PgRoute(m, g_cur);   // for the other clients too (to 0) or only for one of them
    if (host && to != 0 && to != 1) { free(m); return; }
    AcquireSRWLockExclusive(&g_pgLock);
    int ok = g_pgInN < PG_QUEUE_MAX;
    if (ok) PgPush(&g_pgIn, &g_pgInN, m);
    ReleaseSRWLockExclusive(&g_pgLock);
    if (!ok) { free(m); Log("plugmsg: ERROR too many plugin messages waiting here - one on %s dropped", chan); }
}
// LoopExtra (game thread, each frame): the messages that came, to the plugins listening
static void PgDeliver(void)
{
    AcquireSRWLockExclusive(&g_pgLock);
    PgMsg *q = g_pgIn; g_pgIn = NULL; g_pgInN = 0;
    int nl = g_pgListens;
    ReleaseSRWLockExclusive(&g_pgLock);
    while (q) {
        PgMsg *m = q; q = m->next;
        for (int i = 0; i < nl; i++) {
            if (_stricmp(g_pgListen[i].chan, m->chan)) continue;
            __try { g_pgListen[i].fn(m->chan, m->from, m->data, m->len, g_pgListen[i].user); }
            __except (EXCEPTION_EXECUTE_HANDLER) { Log("plugmsg: ERROR a plugin's listener on %s faulted", m->chan); }
        }
        free(m);
    }
}
