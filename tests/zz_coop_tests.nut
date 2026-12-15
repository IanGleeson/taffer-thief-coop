// Taffer's Co-op: the driven tests (coop_run.ps1 test=<name>) and the test-run logging. TEST INSTALLS ONLY: this
// file is not part of the tfcoop package; coop_run.ps1 copies it into res\sq_scripts\ (shared code and the place markers
// expanded as build.py does) next to zz_coop_testcfg.nut, which sets ::TFC_TEST to the test's name.
//
// The engine loads every sq_scripts\*.nut into one VM in name order: zz_coop_net.nut is in before this file, so the
// top-level code at the end of this file can add to its script classes. Everything else here runs later (::TFC_TEST
// is read at call time, so the order of zz_coop_testcfg.nut doesn't matter). The net script calls in through hook
// functions named TfcTest*, each behind `if ("TfcTest" in getroottable())` (::TfcTest is defined at the end):
//   TfcTestMarkWorld(when)      TfcMarkWorld, before and after marking
//   TfcTestShopMoney()          TfcShopMoney
//   TfcTestRespawned(plr)       TfcRespawn
//   TfcTestNoRoom()             TfcBodyPut: true = act as if there were no room (carryd)
//   TfcTestTagDrawn(head, pos)  TfcDrawTag
//   TfcTestDrawHUD()            TfcHudOverlay.DrawHUD, every frame, after the marker and the panel
//   TfcTestPrintRelay()         ZZCoopNet's TfcNetStart timer, first thing
//   TfcTestMissionStart()       TfcNetStart, once it is a mission (not the client's shop run)
//   TfcTestTick(plr)            ZZCoopNet's TfcNetWatch timer, every second, last
//   TfcTestTimer(plr, n)        ZZCoopNet.OnTimer, for timer names it doesn't know
//   TfcTestPartnerDied()        ZZCoopNet.OnTfcPartnerDead
//   TfcTestFrobEnd(o)           TfcFrobClaim.OnFrobWorldEnd
// The hooks run as plain calls from the scripts' handlers, so `this` is the script instance and SetOneShotTimer,
// PostMessage and message() work in them as in the handlers themselves (a function kept in a table is called with
// .call(this, ...) for the same reason).
// Each test is one entry in ::TfcTest.tests: what it does once both players are in, and every second.
// The test messages from the other copy arrive at the partner's avatar: TfcAvatar gets one generic handler for
// them here (end of file); a release install has none of them.
// Test state is kept in ::TfcNet, as it was when the tests were in zz_coop_net.nut.

// ---- helpers shared by the tests ----------------------------------------------------------------------

// 4-player phase 1: the tests are written for two players. "The partner" is the other player's record (with more
// players, the lowest-numbered one); zz_coop_net.nut has a record per player (::TfcPeers).
function TfcPartnerPeer()
{
    if (!::TfcPeers.len()) try { TfcPeerScan(); } catch (e) { TfcQuiet(e, __WHERE__); }
    local best = null;
    foreach (n, P in ::TfcPeers) if (best == null || n < best.num) best = P;
    return best;
}
function TfcPartnerAvatar() { local P = TfcPartnerPeer(); return (P != null) ? P.av : 0; }
function TfcPartnerAway() { local P = TfcPartnerPeer(); return P != null && P.away; }
function TfcTestAvTags(what) { local av = TfcPartnerAvatar(); if (av) Debug.Command("tfcoop_avtags", av + " " + what); }

// The AI nearest to `from` (archetype `kind`, never an avatar) that passes ok(i) when given: [id, ft]; [0, 1e9] = none.
function TfcTestNearest(from, ok = null, kind = "Human")
{
    local best = 0, bd = 1e9;
    for (local i = 2; i < 6000; i++) {
        if (!Object.Exists(i) || !Object.InheritsFrom(i, kind) || Object.InheritsFrom(i, "Avatar")) continue;
        if (ok != null && !ok(i)) continue;
        local d = (Object.Position(i) - from).Length();
        if (d < bd) { bd = d; best = i; }
    }
    return [best, bd];
}

// a guard on his feet: not knocked out, at least minHp hit points
function TfcTestStanding(g, minHp = 20) { return !Object.HasMetaProperty(g, "M-KnockedOut") && Property.Get(g, "HitPoints") >= minHp; }

// client: where it really looks (camera position and heading), sent to the host (TfcAim) and kept here
function TfcTestSendAim(plr)
{
    local cp = Camera.GetPosition(), cf = Camera.GetFacing();
    Networking.Broadcast(plr, "TfcAim", false, format("%f %f %f %f", cp.x, cp.y, cp.z, cf.z));
    ::TfcNet.aim <- [cp.x, cp.y, cp.z, cf.z];
}

// host: the mission completes (the client follows)
function TfcTestComplete()
{
    Quest.Set("MISSION_COMPLETE", 1, eQuestDataType.kQuestDataMission);
    DarkGame.EndMission();
}

// ---- hooks the net script calls -------------------------------------------------------------------------

// v18 test runs: the client's own script log is lost (both copies share darkscript.log), so the other mods' lines
// (print) go to the host too, as "[COOP][remote] client: ...". Only with ::TFC_TEST set; ZZCoopNet calls this at
// mission start (TfcNetStart), when every script file is in.
function TfcTestPrintRelay()
{
    if (!("TFC_TEST" in getroottable()) || ("TfcOrigPrint" in getroottable())) return;
    ::TfcOrigPrint <- ::print;
    ::print <- function(s) {
        ::TfcOrigPrint(s);
        local t = s + "";
        if (t.find("[COOP]") == 0 || !("TfcNet" in getroottable()) || !::TfcNet.player) return;
        try { if (Networking.IsMultiplayer() && TfcMe() != 1) Networking.Broadcast(::TfcNet.player, "TfcLog", false, "client: " + t); } catch (e) { TfcQuiet(e, __WHERE__); }
    };
}

function TfcTestMarkWorld(when)   // v19: the test item lookups are two more full scans: test runs only
{
    if ("TFC_TEST" in getroottable()) TfcNetLog("net: test item " + when + " marking: " + TfcDescribe(TfcTestItem()));
}

function TfcTestShopMoney() { if ("TFC_TEST" in getroottable()) { TfcStoreList(); TfcShopProbe(); } }
// shop names probe (4-player batch; the client's own shop showed blank tool names, skull icons and "Scroll" tips):
// each copy's tool archetypes as its shop is set up - name, model, proxy (the proxy's IsProxyGate makes an archetype
// local on a client until its synch). Read only.
function TfcShopProbe()
{
    local mp = false, me = 0; try { mp = Networking.IsMultiplayer(); me = Networking.MyPlayerNum(); } catch (e) { TfcQuiet(e, __WHERE__); }
    local s = format("shop probe: multiplayer %s, me %d, players %d |", mp + "", me, Networking.NumPlayers());
    foreach (n in ["TP_SleepDart", "TP_MarkDart", "Broadhead"]) {
        local a = Object.Named(n), gn = "?", mn = "?", px = "?";
        if (!a) { s += " " + n + " missing |"; continue; }
        try { px = Networking.IsProxy(a) + ""; } catch (e) { px = "err"; }
        try { gn = Property.Get(a, "GameName") + ""; } catch (e) { gn = "err"; }
        try { mn = Property.Get(a, "ModelName") + ""; } catch (e) { mn = "err"; }
        s += format(" %s %d name '%s' model '%s' proxy %s |", n, a, gn, mn, px);
    }
    TfcSlog(s);
}

function TfcTestRespawned(plr)   // test=die_body: die again (tag candidates)
{
    if (!("TFC_TEST" in getroottable()) || ::TFC_TEST != "die_body") return;
    if (!("bodyDeaths" in ::TfcNet)) ::TfcNet.bodyDeaths <- 1;
    if (++::TfcNet.bodyDeaths <= 4) PostMessage(plr, "TfcKillAgain");
}
ZZCoopNet.OnTfcKillAgain <- function() { SetOneShotTimer("TfcKill", 6.0); };

function TfcTestNoRoom()   // test=carryd: the first put-down acts as if there were no room (the failed drop's path)
{
    if (!("TFC_TEST" in getroottable()) || ::TFC_TEST != "carryd" || ("carrydFailed" in ::TfcNet)) return false;
    ::TfcNet.carrydFailed <- true;
    TfcSlog("carry test: the host acts as if there were no room");
    return true;
}

function TfcTestTagDrawn(head, pos) { if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "hudjit") TfcHudJitLog(head, pos); }

function TfcTestDrawHUD()
{
    if (::TfcHud.drawn == 1 && ("TFC_TEST" in getroottable())) TfcSlog("hud: first overlay frame");
    if (("lagOn" in ::TfcNet) && ::TfcNet.lagOn) try { TfcLagProbe(); } catch (e) { TfcHudLogOnce("lagerr", "lagprobe error " + e); }
    if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "hudgrid" && TfcFontBitmap() >= 0) {
        // how many different source rectangles can be drawn: every cell of the sheet, one block row per line
        // (cell rows 0..63 top to bottom, 32 lines per column, two columns), each letter 9 units apart
        local F = ::TFC_FONT, H = ::TfcHud, k = H.fontK, sw = (F.cellW * k + 0.5).tointeger(), sh = (F.cellH * k + 0.5).tointeger();
        local nrows = 2 * F.vphases * F.phases * F.rows;
        for (local r = 0; r < nrows; r++)
            for (local c = 0; c < F.cols; c++)
                DarkOverlay.DrawSubBitmap(H.fontBm, 4 + (r / 32) * 432 + c * 9, 12 + (r % 32) * 13,
                                          (c * F.cellW * k + 0.5).tointeger(), (r * F.cellH * k + 0.5).tointeger(), sw, sh);
    }
    if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "hudtag" && TfcFontBitmap() >= 0) {   // sheet edges
        // every block of the sheet (colour x down x across phase): letters from both of its rows
        local F = ::TFC_FONT;
        for (local b = 0; b < 2 * F.vphases * F.phases; b++) {
            local col = b % (F.vphases * F.phases), row = b / (F.vphases * F.phases);
            local pv = col / F.phases, ph = col % F.phases;
            TfcSmallDraw("09 m Ag~", 10.0 + (col % 8) * 52 + ph.tofloat() / F.phases, 40 + (row * 2 + col / 8) * 14 + pv.tofloat() / F.vphases, row == 1);
        }
    }
}

function TfcTestMissionStart()   // die_end / die_watch / die_respawn: the death setting for the test
{
    if (!("TFC_TEST" in getroottable()) || ::TFC_TEST.find("die_") != 0) return;
    ::TfcDeath.mode = (::TFC_TEST == "die_end") ? "endMission" : (::TFC_TEST.find("die_watch") == 0) ? "watch" : "respawn";
    if (::TFC_TEST == "die_watch_fp") ::TfcDeath.view = "firstPerson";
    if (::TFC_TEST == "die_body") { ::TfcDeath.mode = "respawn"; ::TfcDeath.at = "deathSpot"; }
    ::TfcDeath.delay = 5.0;
    TfcNetLog("test: death mode " + ::TfcDeath.mode + " (respawn delay 5 s)");
}

function TfcTestPartnerDied()
{
    if (("TFC_TEST" in getroottable()) && ::TFC_TEST.find("die_watch") == 0 && TfcMe() == 1 && !::TfcDeath.dead)
        SetOneShotTimer("TfcKill", 10.0);   // test: the host dies too, 10 s later -> both dead
}

function TfcTestFrobEnd(o)   // test=autotool: every door frob on both copies (who frobbed: our player or the partner's avatar)
{
    if (!("TFC_TEST" in getroottable()) || ::TFC_TEST != "autotool") return;
    try {
        local f = message().Frobber;
        TfcNetLog(format("autotool: frob end on %d by %d (%s)", o, f, f == ::TfcNet.player ? "our player" : f == TfcPartnerAvatar() ? "the PARTNER's avatar" : "other"));
    } catch (e) { TfcQuiet(e, __WHERE__); }
}

// the pickup log: every watched item's state each second, a line when it changes (v19: a debugging aid)
function TfcItemState(o)
{
    if (!Object.Exists(o)) return "gone";
    local an = Object.GetName(Object.Archetype(o));
    local lk = Link.GetOne("Contains", 0, o);
    local where = lk ? ("held by " + sLink(lk).source) : "in world";
    return an + " " + where + " (cat " + Property.Get(o, "NetworkCategory") + " proxy " + Networking.IsProxy(o) + " hostedHere " + Networking.HostedHere(o) + ")";
}

function TfcPickupLog()
{
    local who = (TfcMe() == 1) ? "host" : "client";
    foreach (o, last in ::TfcNet.watch) {
        local st = TfcItemState(o);
        if (st != last) {
            if (last != "") {
                local line = format("%s t%d: item %d %s: %s -> %s", who, ::TfcNet.tick, o,
                                    Object.Exists(o) ? Object.GetName(Object.Archetype(o)) : "?", last, st);
                TfcNetLog(line);
            }
            ::TfcNet.watch[o] <- st;
        }
    }
    foreach (o, st in clone ::TfcNet.watch) if (st == "gone") delete ::TfcNet.watch[o];   // ids get reused
}

// every second (ZZCoopNet's TfcNetWatch): the pickup log, the crystal test's teleport, the test's start once both
// players are in (tick 8 or later; a name without an entry in ::TfcTest.tests: TfcPlaceTest), then its tick
function TfcTestTick(plr)
{
    local testing = "TFC_TEST" in getroottable();
    if (testing) TfcPickupLog();
    // test helper (driven crystal test): once both players are in, put them in front of the water
    // crystal's alcove (Bafford, crystal at 104.5 -150.7 -3.6, alcove opens to the south). The spots
    // are where arrows were launched earlier (open air), so the player drops to the floor.
    if (("TFC_TP" in getroottable()) && !("teleported" in ::TfcNet) && ::TfcNet.tick >= 8 && Networking.NumPlayers() >= 2) {   // define ::TFC_TP to enable
        ::TfcNet.teleported <- true;
        local me = TfcMe();
        local p = (me == 1) ? vector(106.0, -158.5, -2.2) : vector(104.45, -154.6, -2.2);
        Object.Teleport(plr, p, vector(0, 0, (me == 1) ? 100 : 90));
        TfcNetLog("test: player " + me + " placed at " + p + "; crystal " + TfcDescribe(TfcTestItem()));
    }
    if (!testing) return;
    local E = TfcTestEntry(::TFC_TEST);
    if (!("testDone" in ::TfcNet) && ::TfcNet.tick >= 8 && Networking.NumPlayers() >= 2) {
        ::TfcNet.testDone <- true;
        if (E == null) TfcPlaceTest(plr, ::TFC_TEST);
        else if ("start" in E) E.start.call(this, plr);
    }
    if (E != null && ("tick" in E)) try { E.tick.call(this, plr); } catch (e) { TfcTestFailed(E, e); }
}

// a test's entry: its own name, else the longest "prefix*" its name starts with; null = none
function TfcTestEntry(name)
{
    local T = ::TfcTest.tests, best = null, len = 0;
    if (name in T) return T[name];
    foreach (k, E in T) {
        local n = k.len() - 1;
        if (n > len && k[n] == '*' && name.find(k.slice(0, n)) == 0) { best = E; len = n; }
    }
    return best;
}

function TfcTestFailed(E, e)   // a tick's error: "ERROR (<err>): ..." in the script log and/or "<err> error ..." in the proxy log
{
    local log = ("log" in E) ? E.log : "net";
    if (log != "slog") TfcNetLog("ERROR (" + E.err + "): " + e);
    if (log != "net") TfcSlog(E.err + " error " + e);
}

// ZZCoopNet's timers for the tests
function TfcTestTimer(plr, n)
{
    if (n == "TfcDieWatch") {   // test log: hp and height every 0.5 s
        local p = Object.Position(plr);
        TfcNetLog(format("die t+%.1f: hp %s z %.2f%s", ::TfcNet.dieT * 0.5, Property.Get(plr, "HitPoints") + "", p.z, Camera.IsRemote() ? " (watching)" : ""));
        if (++::TfcNet.dieT < 40) SetOneShotTimer("TfcDieWatch", 0.5);
    } else if (n == "TfcTestFail") {
        TfcSlog("test: host fails the mission");
        DarkGame.EndMission();
    } else if (n == "TfcTestWin") {
        TfcNetLog("test: host completes the mission");
        TfcTestComplete();
    } else if (n == "TfcKill") {
        TfcNetLog("test: killing " + ((TfcMe() == 1) ? "the host" : "the client"));
        ::TfcNet.dieT <- 0; SetOneShotTimer("TfcDieWatch", 0.5);
        Damage.Damage(plr, 0, 100, 0);
    } else if (n == "TfcWalk") {
        // 8 s cycle at 20 Hz: 3 s forward, 1 s still, 3 s back, 1 s still; 6 ft/s (a brisk walk)
        local k = ::TfcNet.walkStep++ % 160;
        local dir = (k < 60) ? 1.0 : (k >= 80 && k < 140) ? -1.0 : 0.0;
        if (dir != 0.0) {
            local v = vector(0, 0, 0);
            Physics.GetVelocity(plr, v);
            local f = Object.ObjectToWorld(plr, vector(1, 0, 0)) - Object.Position(plr);   // unit forward
            Physics.SetVelocity(plr, vector(f.x * 6.0 * dir, f.y * 6.0 * dir, v.z));
        }
        if (k == 0 || k == 60 || k == 80 || k == 140) {
            local p = Object.Position(plr);
            TfcNetLog(format("walk step %d: %s at %.1f %.1f %.1f", ::TfcNet.walkStep, (dir > 0) ? "forward" : (dir < 0) ? "back" : "stop", p.x, p.y, p.z));
        }
        SetOneShotTimer("TfcWalk", 0.05);
    }
}

// ---- the tests ---------------------------------------------------------------------------------------------

// test item: the route bonus water arrow of the climbing routes mod (tfroutes, disabled since 2026-12-11), by name
// (ids in the save differ from the mission file); fallback: the first loose water crystal
function TfcTestItem()
{
    if ("testItem" in ::TfcNet) return ::TfcNet.testItem;   // looked up once
    // list the route bonus items (named TPR_bonus_...); the test target is the first loose one
    local o = 0;
    for (local i = 1; i < 12000; i++) {
        if (!Object.Exists(i)) continue;
        local n = Object.GetName(i);
        if (n == null || n.find("TPR_bonus_") != 0) continue;
        local lk = Link.GetOne("Contains", 0, i), by = lk ? sLink(lk).source : 0;
        TfcNetLog("test: bonus " + TfcDescribe(i) + " name " + n + (by ? " contained by " + by : ""));
        if (!o && !by) o = i;
    }
    if (!o)   // no loose route bonus: use the first water crystal
        for (local i = 1; i < 12000 && !o; i++)
            if (Object.Exists(i) && Object.InheritsFrom(i, "WaterCrystal") && !Link.AnyExist("Contains", 0, i)) o = i;
    ::TfcNet.testItem <- o;
    return o;
}

// driven tests (coop_run test=<name>): put a device in front of the player's view at the start spot, on
// both copies; the harness then frobs it in one window.
//   lever:  a lever/button that controls a door        locker: a footlocker with something inside
function TfcPlaceTest(plr, kind)
{
    local dev = 0, info = "";
    for (local i = 1; i < 12000 && !dev; i++) {
        if (!Object.Exists(i) || !(Object.HasMetaProperty(i, "TFC_NetHosted") || Object.HasMetaProperty(i, "TFC_NetHostedLocalFrob"))) continue;
        if (kind == "lever" && TfcHasScript(i, ["StdLever", "StdButton"])) {
            try { foreach (l in Link.GetAll("ControlDevice", i)) if (Object.InheritsFrom(sLink(l).dest, "Door")) { dev = i; break; } } catch (e) { TfcQuiet(e, __WHERE__); }
            if (dev) info = "controls" + TfcTargets(dev);
        } else if (kind == "locker" && TfcHasScript(i, ["Container"]) && Link.AnyExist("Contains", i, 0)) {
            dev = i;
            foreach (l in Link.GetAll("Contains", i)) { local c = sLink(l).dest; info += " " + c + " " + Object.GetName(Object.Archetype(c)); }
            info = "contains" + info;
        }
    }
    if (!dev) { TfcNetLog("test: nothing found for " + kind); return; }
    local at = Object.ObjectToWorld(plr, vector(2.0, 0, (kind == "locker") ? 1.6 : 2.3));   // ahead, about eye height
    Object.Teleport(dev, at, vector(0, 0, Object.Facing(plr).z + 180));
    TfcNetLog("test: " + kind + " test device " + dev + " " + Object.GetName(Object.Archetype(dev)) + " moved to " + at + "; " + info);
}

// Guard test (coop_run test=guard): the client stands on the route of the nearest patrolling guard, at the
// patrol point after the one the guard is walking to, so the guard walks towards it.
function TfcGuardTest(plr)
{
    local g = TfcTestNearest(Object.Position(plr), @(i) Link.AnyExist("AICurrentPatrol", i, 0), "Creature"), best = g[0], bd = g[1];
    if (!best) { TfcNetLog("test: no patrolling guard"); return; }
    local cur = sLink(Link.GetOne("AICurrentPatrol", best)).dest, nxt = cur;
    local l = Link.GetOne("AIPatrol", cur);
    if (l) nxt = sLink(l).dest;
    local at = Object.Position(nxt) + vector(0, 0, 1.0);
    Object.Teleport(plr, at, Object.Facing(plr));
    TfcNetLog(format("test: guard %d %s %.0f ft away, heading for patrol point %d; client placed at point %d %s",
                     best, Object.GetName(Object.Archetype(best)), bd, cur, nxt, at.tostring()));
}

// What the AIs make of the other player's avatar (host side, test=guard): every AI aware of it, and the
// two AIs nearest to it.
function TfcGuardWatch(av)
{
    local s = "guards:", ap = Object.Position(av), near = [];
    for (local i = 2; i < 6000; i++) {
        if (!Object.Exists(i) || !Object.InheritsFrom(i, "Creature") || Object.InheritsFrom(i, "Avatar")) continue;
        near.append([(Object.Position(i) - ap).Length(), i]);
        foreach (l in Link.GetAll("AIAwareness", i)) {
            local d = sLink(l).dest;
            if (d != av && d != ::TfcNet.player) continue;
            local lv = "?"; try { lv = LinkTools.LinkGetData(l, "Level"); } catch (e) { TfcQuiet(e, __WHERE__); }
            s += format(" %d aware of %s level %s;", i, (d == av) ? "AVATAR" : "host", lv + "");
        }
    }
    near.sort(@(a, b) a[0] <=> b[0]);
    for (local k = 0; k < near.len() && k < 2; k++) {
        local g = near[k][1], al = "?", md = "?";
        try { al = Property.Get(g, "AI_Alertness", "Level"); } catch (e) { TfcQuiet(e, __WHERE__); }
        try { md = Property.Get(g, "AI_Mode"); } catch (e) { TfcQuiet(e, __WHERE__); }
        s += format(" | %d %.0f ft alert %s mode %s", g, near[k][0], al + "", md + "");
    }
    local hp = "?"; try { hp = Property.Get(av, "HitPoints"); } catch (e) { TfcQuiet(e, __WHERE__); }
    s += " | avatar hp " + hp + (TfcPartnerAway() ? " (hidden: partner away, at " + Object.Position(av) + ")" : "");
    TfcSlog(s);   // v20: in the proxy log, where the harness reads
}

// test=doorsync (0.4.1): scripted door and lock changes on either copy end the same on both. Door D (closed,
// unlocked) and door L (locked), nearest to the host; each copy picks them itself and logs its pick (compare).
//   t10 client opens D by script        t14 check (both open)
//   t16 host closes D by script          t19 check (both closed: the engine's own mirror)
//   t21 client unlocks L on its copy     t24 client opens L by script      t27 check (unlocked + open on both)
//   t29 host locks + closes L            t32 check (locked + closed on both)
//   t34 race: host opens D, client closes D, same second        t38 check (the same on both, either way)
function TfcDoorSyncTick(plr)
{
    local t = ::TfcNet.tick, me = TfcMe(), X = ("ds" in ::TfcNet) ? ::TfcNet.ds : null;
    if (t == 8) {
        local ref = (me == 1) ? Object.Position(plr) : Object.Position(TfcPartnerAvatar());
        local D = 0, dd = 1e9, L = 0, ld = 1e9;
        for (local i = 2; i < 12000; i++) {
            if (!Object.Exists(i) || !Object.InheritsFrom(i, "Door")) continue;
            if (Object.GetName(Object.Archetype(i)).tolower().find("door") == null) continue;   // a real door (not a portcullis)
            local d = (Object.Position(i) - ref).Length(), locked = Property.Possessed(i, "Locked") && Property.Get(i, "Locked");
            if (locked && d < ld) { ld = d; L = i; }
            if (!locked && TfcSyncVal("d", i) == 0 && d < dd) { dd = d; D = i; }
        }
        ::TfcNet.ds <- { D = D, L = L };
        TfcNetLog(format("doorsync: picked D %d (%.0f ft), L %d (%.0f ft)", D, dd, L, ld));
        return;
    }
    if (X == null || !X.D || !X.L) return;
    local D = X.D, L = X.L;
    local say = function(what) {
        local s = "doorsync t" + t + " " + what + ":";
        foreach (o in [D, L]) {
            local ed = ("d" + o in ::TfcSync.keys) ? ::TfcSync.keys["d" + o] : null;
            s += format(" door %d state %d locked %s (host %s seq %s);", o, Door.GetDoorState(o), Property.Get(o, "Locked") + "",
                        ed ? ed.host + "" : "?", ed ? ed.seq + "" : "?");
        }
        TfcNetLog(s);
    };
    if (t == 10 && me == 2) { Door.OpenDoor(D); say("client opened D by script"); }
    if (t == 14) say("check: D open on both?");
    if (t == 16 && me == 1) { Door.CloseDoor(D); say("host closed D by script"); }
    if (t == 19) say("check: D closed on both?");
    if (t == 21 && me == 2) {
        try { Property.SetLocal(L, "Locked", "", false); } catch (e) { Property.SetLocal(L, "Locked", false); }
        say("client unlocked L on its copy");
    }
    if (t == 24 && me == 2) { Door.OpenDoor(L); say("client opened L by script"); }
    if (t == 27) say("check: L unlocked + open on both?");
    if (t == 29 && me == 1) { Property.SetSimple(L, "Locked", true); Door.CloseDoor(L); say("host locked + closed L"); }
    if (t == 32) say("check: L locked + closed on both?");
    if (t == 34) { if (me == 1) Door.OpenDoor(D); else Door.CloseDoor(D); say("race on D"); }
    if (t == 38 || t == 42) say("check: D the same on both?");
}

// test=autotool (0.4.1): the third-party AutoTool mod (mods/autotool.kpf) in co-op. Its object script counts any
// Avatar as the player, so the question is what the host's copy does with the partner's frobs.
//   t8  both: a key K that fits a locked door LK; a second locked door LP made pickable (PickCfg, both copies);
//       the lockpicks each player carries (made if missing)
//   t10 client takes K                    t12 both: who holds K
//   t13 host takes out its own lockpick   t14 client frobs LK with an empty hand (tfcoop_frob, the Use button)
//   t18 both: LK, the host's hand (put away by AutoTool?)
//   t22 client frobs LP with an empty hand    t25 both: hands (did the host get the partner's pick?)
// TfcFrobClaim logs every door frob on both copies in this test (who frobbed: our player or the partner's avatar).
function TfcAtHand()
{
    local cur = DarkUI.InvItem(), away = ("g_AutoToolAway" in getroottable()) && cur && (cur in ::g_AutoToolAway);
    local by = cur ? Link.GetOne("Contains", 0, cur) : 0;
    return cur ? format("%d %s (owner %d%s)", cur, Object.GetName(Object.Archetype(cur)), by ? sLink(by).source : 0, away ? ", PUT AWAY by AutoTool" : "") : "nothing";
}

function TfcAtPicks(who)
{
    local s = "";
    foreach (l in Link.GetAll("Contains", who)) { local o = sLink(l).dest; if (Property.Possessed(o, "PickSrc") || Property.Possessed(o, "KeySrc")) s += " " + o + " " + Object.GetName(Object.Archetype(o)); }
    return s == "" ? " none" : s;
}

function TfcAutoToolTick(plr)
{
    local t = ::TfcNet.tick, me = TfcMe(), pav = TfcPartnerAvatar();
    if (t == 8) {
        local A = { K = 0, LK = 0, LP = 0, myPick = 0 };
        local doors = [];
        for (local i = 2; i < 12000; i++)
            if (Object.Exists(i) && Object.InheritsFrom(i, "Door") && Property.Possessed(i, "Locked") && Property.Get(i, "Locked")) doors.append(i);
        for (local i = 2; i < 12000 && !A.K; i++) {
            if (!Object.Exists(i) || !Property.Possessed(i, "KeySrc") || Object.InheritsFrom(i, "Creature")) continue;
            foreach (d in doors) if (Key.TryToUseKey(i, d, eKeyUse.kKeyUseCheck)) { A.K = i; A.LK = d; break; }
        }
        foreach (d in doors) if (d != A.LK) { A.LP = d; break; }
        // lockpicks: what the save gives, else made here (local objects)
        foreach (a in ["LockPickSM", "LockPickLG"]) {
            local have = 0;
            foreach (l in Link.GetAll("Contains", plr)) if (Object.InheritsFrom(sLink(l).dest, a)) have = sLink(l).dest;
            if (!have) { have = Object.Create(Object.Named(a)); Container.Add(have, plr, 0, 1); TfcNetLog("autotool: made a " + a + " " + have); }
            if (!A.myPick) A.myPick = have;
        }
        local bits = 0;
        foreach (a in ["LockPickSM", "LockPickLG"]) try { bits = bits | Property.Get(Object.Named(a), "PickSrc", "PickBits").tointeger(); } catch (e) { TfcQuiet(e, __WHERE__); }
        if (A.LP) try {
            if (!Property.Possessed(A.LP, "PickCfg")) Property.Add(A.LP, "PickCfg");
            foreach (n in [1, 2, 3]) Property.Set(A.LP, "PickCfg", "LockBits " + n, bits);
        } catch (e) { TfcNetLog("ERROR (autotool): can't make " + A.LP + " pickable: " + e); }
        ::TfcNet.at <- A;
        TfcNetLog(format("autotool: loaded %s; key %d %s fits door %d; pick door %d (PickCfg %s, bits %d); my picks/keys:%s",
            ("g_AutoToolAway" in getroottable()) ? "yes" : "NO", A.K, A.K ? Object.GetName(Object.Archetype(A.K)) : "-", A.LK, A.LP,
            A.LP && Property.Possessed(A.LP, "PickCfg") ? "yes" : "no", bits, TfcAtPicks(plr)));
        return;
    }
    if (!("at" in ::TfcNet)) return;
    local A = ::TfcNet.at;
    local doorS = function(d) { return d ? format("door %d state %d locked %s", d, Door.GetDoorState(d), Property.Get(d, "Locked") + "") : "no door"; };
    local keyAt = function() { local l = A.K ? Link.GetOne("Contains", 0, A.K) : 0; return l ? sLink(l).source + "" : "world"; };
    if (t == 10 && me == 2 && A.K) { Container.Add(A.K, plr, 0, 1); TfcNetLog("autotool t10: client took key " + A.K); }
    if (t == 12) TfcNetLog(format("autotool t12: key %d held by %s (our player %d, partner avatar %d); partner's picks/keys here:%s", A.K, keyAt(), plr, pav, pav ? TfcAtPicks(pav) : " ?"));
    if (t == 13 && me == 1) { DarkUI.InvSelect(A.myPick); TfcNetLog("autotool t13: host took out its pick; hand " + TfcAtHand()); }
    if (t == 14 && me == 2 && A.LK) { Debug.Command("tfcoop_frob", A.LK + ""); TfcNetLog("autotool t14: client frobs " + doorS(A.LK) + ", hand " + TfcAtHand()); }
    if (t == 18) TfcNetLog("autotool t18: " + doorS(A.LK) + "; key held by " + keyAt() + "; hand " + TfcAtHand());
    if (t == 20 && me == 1) {   // the host's pick back in hand for the next step (inv_select: InvSelect is ignored after clear_item)
        Debug.Command("inv_select", Object.GetName(Object.Archetype(A.myPick)));
        TfcNetLog("autotool t20: host pick out again; hand " + TfcAtHand());
    }
    if (t == 22 && me == 2 && A.LP) { Debug.Command("tfcoop_frob", A.LP + ""); TfcNetLog("autotool t22: client frobs " + doorS(A.LP) + ", hand " + TfcAtHand()); }
    if (t == 25 || t == 30) TfcNetLog("autotool t" + t + ": " + doorS(A.LP) + "; hand " + TfcAtHand());
}

// Test econ (coop_run econ test=econ): checks for each player having their own gold and shop.
//  1. a loot pickup by the client (real frob, the harness right-clicks): where does the loot go on each
//     copy, and do the loot and money values change on the client's own copy?
//  2. quest variables set on one copy (campaign and mission): do they reach the other copy?
// Then the host completes the mission (the client follows), so both get a debrief and the next shop.
function TfcEconState(plr, tag)
{
    local s = "econ " + tag + ":";
    foreach (q in ["DrSMoneyStart", "DrSMoneySpent", "TOTAL_LOOT", "tfc_qt_both", "tfc_qt_c", "tp_qt_c", "tp_coop_gold", "tp_coop_ploot",
                   "tp_coop_pgold", "tp_coop_mgold", "goal_state_2", "goal_state_4"])
        s += " " + q + "=" + (Quest.Exists(q) ? Quest.Get(q) + "" : "-");
    TfcNetLog(s);
    local holders = [[plr, "own player"]], pav = TfcPartnerAvatar();
    if (pav) holders.append([pav, "partner avatar"]);
    foreach (h in holders) {
        local t = "", own = "-";
        foreach (l in Link.GetAll("Contains", h[0])) {
            local o = sLink(l).dest;
            if (!Object.InheritsFrom(o, "IsLoot")) continue;
            local v = "?";
            try { v = Property.Get(o, "Loot", "Gold") + "/" + Property.Get(o, "Loot", "Gems") + "/" + Property.Get(o, "Loot", "Art"); } catch (e) { TfcQuiet(e, __WHERE__); }
            t += format(" %d %s (%s)", o, Object.GetName(Object.Archetype(o)), v);
        }
        try { if (Property.Possessed(h[0], "Loot")) own = Property.Get(h[0], "Loot", "Gold") + "/" + Property.Get(h[0], "Loot", "Gems") + "/" + Property.Get(h[0], "Loot", "Art"); } catch (e) { TfcQuiet(e, __WHERE__); }
        TfcNetLog("econ " + tag + " " + h[1] + " " + h[0] + ": Loot property " + own + "; loot carried:" + ((t == "") ? " none" : t));
    }
    if ("econItem" in ::TfcNet) {
        local o = ::TfcNet.econItem, lk = Object.Exists(o) ? Link.GetOne("Contains", 0, o) : 0;
        TfcNetLog("econ " + tag + " test loot: " + TfcDescribe(o) + (lk ? " held by " + sLink(lk).source : ""));
    }
}

function TfcEconTick(plr)
{
    if (!("econT" in ::TfcNet)) {
        if (::TfcNet.tick < 8 || Networking.NumPlayers() < 2) return;
        ::TfcNet.econT <- 0;
    }
    local t = ::TfcNet.econT++, me = TfcMe(), C = eQuestDataType.kQuestDataCampaign;
    if (t == 0) {
        Quest.Set("tfc_qt_both", 1, C);   // exists on both copies before the client changes it
        // the test loot: the lowest-id loose hosted loot (the same object on both copies). Both players start
        // on the same spot, so each copy puts it 2 ft in front of its own player, held in the air.
        local o = 0;
        for (local i = 1; i < 12000 && !o; i++)
            if (Object.Exists(i) && Object.InheritsFrom(i, "IsLoot") && Object.HasMetaProperty(i, "TFC_NetHosted") && !Link.AnyExist("Contains", 0, i)) o = i;
        ::TfcNet.econItem <- o;
        if (o) {
            Object.Teleport(o, Object.ObjectToWorld(plr, vector(2.0, 0, 2.3)), vector(0, 0, 0));
            try { Physics.ControlCurrentPosition(o); } catch (e) { TfcNetLog("ERROR (econ): ControlCurrentPosition: " + e); }
        }
        TfcEconState(plr, "start");
    } else if (t == 2) {
        if (me == 2) {
            Quest.Set("tfc_qt_both", 42, C); Quest.Set("tfc_qt_c", 7, C);
            Quest.Set("tfc_qt_m", 9, eQuestDataType.kQuestDataMission); Quest.Set("tp_qt_c", 3, C);   // tp_: must stay local (v11)
            TfcNetLog("econ: client set tfc_qt_both=42, tfc_qt_c=7 (campaign), tfc_qt_m=9 (mission)");
        } else {
            Quest.Set("tfc_qt_h", 5, C);
            TfcNetLog("econ: host set tfc_qt_h=5 (campaign)");
        }
    } else if (t == 4) TfcEconState(plr, "qvars");
    else if (t == 6 && me == 1 && ::TFC_TEST.find("stats") == 0) {   // stats tests: the host has loot of its own too
        local o = Object.Create(Object.Named("Purse"));
        Property.Set(o, "Loot", "Gold", 200); Property.Set(o, "Loot", "Gems", 50); Property.Set(o, "Loot", "Art", 0);
        Container.Add(o, plr, 0, 1);
        TfcNetLog("stats: host takes 200 gold and 50 in gems");
    }
    else if (t == 6 && me == 2) {   // the client gets 400 more gold (by script, its own copy only)
        local o = Object.Create(Object.Named("Purse"));
        Property.Set(o, "Loot", "Gold", 400); Property.Set(o, "Loot", "Gems", 0); Property.Set(o, "Loot", "Art", 0);
        Container.Add(o, plr, 0, 1);
        TfcNetLog("econ: client takes 400 gold more (loot now " + TfcLootValue(o) + " in that item)");
    }
    else if (t == 12) TfcEconState(plr, "after");
    else if (t == 7 && me == TfcStatsKo() && ::TFC_TEST.find("stats") == 0)   // step away from the host's avatar (it shares the start spot)
        Object.Teleport(plr, Object.ObjectToWorld(plr, vector(8.0, 0, 0)), Object.Facing(plr));
    else if (t == 9 && me == 1 && ::TFC_TEST.find("stats") == 0) TfcStatsGuard(plr);
    else if (t == 5 && me == 2 && ::TFC_TEST == "statsk") {   // one knockout from both thresholds (50 knockouts, 10 aerials)
        Quest.Set("DrSCmKnockout", 49, eQuestDataType.kQuestDataCampaign); Quest.Set("DrSCmAerials", 9, eQuestDataType.kQuestDataCampaign);
        TfcSlog("stats test: client's campaign knockouts 49, aerials 9");
    }
    else if (t == 8 && me == TfcStatsKo() && ::TFC_TEST.find("stats") == 0) {   // where the client really looks, for the host
        local cp = Camera.GetPosition(), cf = Camera.GetFacing();
        Networking.Broadcast(plr, "TfcAim", false, format("%f %f %f %f", cp.x, cp.y, cp.z, cf.z));
        TfcSlog(format("stats test: client aims from %.1f %.1f %.1f heading %.1f", cp.x, cp.y, cp.z, cf.z));
    }
    else if (t == 15 && ::TFC_TEST.find("stats") == 0) TfcStatsLog("before the end");
    else if (t >= 9 && t <= 16 && me == 1 && ("statsGuard" in ::TfcNet))
        TfcNetLog("stats test: guard " + ::TfcNet.statsGuard + " hp " + Property.Get(::TfcNet.statsGuard, "HitPoints"));
    else if (t == ((::TFC_TEST.find("stats") == 0) ? 17 : 14) && me == 1) {
        TfcNetLog("econ: host completes the mission");
        TfcTestComplete();
    }
}

// test=stats (v15): the host puts the nearest guard 2.5 ft in front of the client's avatar, back turned, for the
// harness to knock out with the client's blackjack (a real swing); both copies log their stat counters.
::TFC_STATS <- ["TOTAL_LOOT", "DrSLootTotal", "DrSPocketOK", "DrSPocketCnt", "DrSLockPick", "DrSBackStabs", "DrSKnockout",
                "DrSAerials", "DrSDmgDealt", "DrSDmgTaken", "DrSHealing", "DrSInnocent", "DrSKills", "DrSBodyFound",
                "DrSCmLoot", "DrSCmKnockout", "DrSCmDmgDeal", "DrAchDetected", "tp_coop_ploot", "tp_coop_gold"];

function TfcStatsLog(tag)
{
    local s = "";
    foreach (n in ::TFC_STATS) s += " " + n + "=" + TfcQ(n);
    TfcNetLog("stats " + tag + ":" + s);
}

// test=stats3 (4-player review, mpn_run.ps1 n=3 menu ko): engine player 3 swings, so two clients are in the game
// and the host has to tell whose forwarded damage it is
function TfcStatsKo() { return (::TFC_TEST == "stats3") ? 3 : 2; }
function TfcStatsGuard(plr)
{
    local av = (::TFC_TEST == "statsh" || ::TFC_TEST == "statssh") ? plr : TfcPartnerAvatar();   // statsh: in front of the host itself
    if (::TFC_TEST == "stats3") { local P = TfcPeerNum(3); av = (P != null) ? P.av : 0; }
    if (!av) { TfcSlog("stats test: no client avatar"); return; }
    local g = TfcTestNearest(Object.Position(av)), best = g[0], bd = g[1];
    if (!best) { TfcSlog("stats test: no guard"); return; }
    try { Property.SetSimple(best, "AI_Vision", 0); Property.SetSimple(best, "AI_Hearing", 0); } catch (e) { TfcSlog("stats test: blinding failed " + e); }
    if (::TFC_TEST == "statsv") {   // can see and hear, facing the client
        try { Property.Remove(best, "AI_Vision"); Property.Remove(best, "AI_Hearing"); } catch (e) { TfcQuiet(e, __WHERE__); }
    }
    if (::TFC_TEST == "statsk") {   // fresh mission start: the guard stays where it stands, asleep; the client comes to it
        try { Property.SetSimple(best, "AI_Mode", 0); } catch (e) { TfcQuiet(e, __WHERE__); }
        ::TfcNet.statsGuard <- best;
        Networking.Broadcast(plr, "TfcKoAt", false, best.tostring());
        TfcStatsLog("guard placed");
        TfcSlog(format("stats test: guard placed (%d %s asleep where it stands; the client comes behind it)", best, Object.GetName(Object.Archetype(best))));
        return;
    }
    if (::TFC_TEST.find("statss") == 0) try { Property.SetSimple(best, "AI_Mode", 0); TfcSlog("stats test: guard asleep (AI_Mode " + Property.Get(best, "AI_Mode") + ")"); } catch (e) { TfcSlog("stats test: sleep failed " + e); }
    local dist = (::TFC_TEST == "statsa") ? 4.0 : 2.5;   // statsa: room for an arrow to fly
    local at = Object.ObjectToWorld(av, vector(dist, 0, 0)), h = Object.Facing(av).z;
    if (::TFC_TEST != "statsh" && ::TFC_TEST != "statssh" && ("aim" in ::TfcNet)) {   // along the client's own view, on the floor below it
        local a = ::TfcNet.aim, r = a[3] * PI / 180.0;
        at = vector(a[0] + dist * cos(r), a[1] + dist * sin(r), Object.Position(av).z);
        h = a[3];
    }
    if (::TFC_TEST == "statsv") h += 180.0;   // facing the client
    Object.Teleport(best, at, vector(0, 0, h));
    ::TfcNet.statsGuard <- best;
    TfcStatsLog("guard placed");
    TfcSlog(format("stats test: guard placed (%d %s, was %.0f ft away)", best, Object.GetName(Object.Archetype(best)), bd));
}

// test=combat (v16 checks, one run): the client steps away from the shared start spot and reports its view;
// the host then sets up one phase every 10 s with a fresh guard along the shooter's view, the harness attacks,
// the host logs what happened to the guard and puts him back where he came from:
//   1 client sword (blind guard, 2.5 ft)    2 client fire arrow (blind, 4 ft)   3 client gas arrow (blind, 4 ft)
//   4 client broadhead at a guard who can see and hear (4 ft): does he turn on the client's avatar?
//   5 host broadhead (blind guard in front of the host, 4 ft: between the host and the client)
// then the host ends the mission (both stats pages).
::TFC_COMBAT <- [ { who = 1, dist = 4.0, blind = true,  what = "host broadhead" },
                  { who = 2, dist = 4.0, blind = false, what = "client broadhead, guard can see and hear" },
                  { who = 2, dist = 2.5, blind = true,  what = "client sword" },
                  { who = 2, dist = 4.0, blind = true,  what = "client fire arrow" },
                  { who = 2, dist = 4.0, blind = true,  what = "client gas arrow" },
                  { who = 2, dist = 4.0, torch = true,  what = "client water arrow at a torch" } ];

// the torch nearest to here (an object whose archetype name has "orch" and that has a light), and its state
function TfcCombatTorch(near)
{
    local best = 0, bd = 1e9;
    for (local i = 2; i < 6000; i++) {
        if (!Object.Exists(i) || Object.GetName(Object.Archetype(i)).tolower().find("orch") == null) continue;
        if (!Property.Possessed(i, "AnimLight")) continue;
        local d = (Object.Position(i) - near).Length();
        if (d < bd) { bd = d; best = i; }
    }
    return best;
}
function TfcTorchState(o)
{
    local s = format("torch %d %s", o, Object.GetName(Object.Archetype(o)));
    try { s += " light mode " + Property.Get(o, "AnimLight", "Mode"); } catch (e) { TfcQuiet(e, __WHERE__); }
    try { s += " brightness " + Property.Get(o, "AnimLight", "max brightness"); } catch (e) { TfcQuiet(e, __WHERE__); }
    return s;
}

function TfcCombatGuardState(g)
{
    local hp = Property.Get(g, "HitPoints"), ko = Object.HasMetaProperty(g, "M-KnockedOut");
    local s = format("guard %d hp %s%s", g, hp + "", ko ? " KNOCKED OUT" : "");
    local av = TfcPartnerAvatar();
    foreach (l in Link.GetAll("AIAwareness", g)) {
        local d = sLink(l).dest;
        if (d == av || d == ::TfcNet.player) {
            local lv = "?";
            try { lv = LinkTools.LinkGetData(l, "Level") + ""; } catch (e) { TfcQuiet(e, __WHERE__); }
            s += format(" | aware of %s (level %s)", (d == av) ? "the client's avatar" : "the host", lv);
        }
    }
    try { s += " | alertness " + Property.Get(g, "AI_Alertness", "Level"); } catch (e) { TfcQuiet(e, __WHERE__); }
    return s;
}

// phase 6 (water arrow): each copy moves its own nearest torch to 4 ft along the client's view (at eye height),
// a second before the phase; both log the torch before and after
function TfcCombatTorchTick(plr, t)
{
    if (::TFC_TEST == "combatw" && ::TFC_COMBAT.len() > 1) ::TFC_COMBAT = [ ::TFC_COMBAT.top() ];   // the water phase alone
    local start = 10 + 10 * (::TFC_COMBAT.len() - 1);
    if (!("aim" in ::TfcNet) || (t != start - 1 && t != start + 7)) return;
    local a = ::TfcNet.aim, r = a[3] * PI / 180.0, at = vector(a[0] + 3.0 * cos(r), a[1] + 3.0 * sin(r), a[2] - 1.0);
    if (t == start - 1) {
        local o = TfcCombatTorch(at);
        if (!o) { TfcNetLog("combat test: no torch"); return; }
        ::TfcNet.torch <- o;
        Object.Teleport(o, at, vector());
        TfcNetLog("combat test: water phase, before: " + TfcTorchState(o));
    } else if ("torch" in ::TfcNet) TfcNetLog("combat test: water phase, after: " + TfcTorchState(::TfcNet.torch));
}

function TfcCombatTick(plr)
{
    local t = ::TfcNet.tick, me = TfcMe();
    if (me == 2) {
        if (t == 5) foreach (a in ["Firearr", "GasArrow"]) {   // arrows the test save's Garrett may not carry
            local arch = Object.Named(a);
            if (!arch) continue;
            for (local i = 0; i < 3; i++) Container.Add(Object.Create(arch), plr, 0, 1);
        }
        if (t == 7) Object.Teleport(plr, Object.ObjectToWorld(plr, vector(8.0, 0, 0)), Object.Facing(plr));
        if (t == 8) TfcTestSendAim(plr);
        TfcCombatTorchTick(plr, t);
        return;
    }
    TfcCombatTorchTick(plr, t);
    if (!("combat" in ::TfcNet)) ::TfcNet.combat <- { used = {}, g = 0, home = null, n = -1 };
    local C = ::TfcNet.combat;
    if (t >= 10 && (t - 10) % 10 == 7 && C.g) {   // results, then the guard goes back out of the line
        TfcSlog(format("combat test: phase %d result: %s", C.n + 1, TfcCombatGuardState(C.g)));
        try { AI.UnFreeze(C.g); } catch (e) { TfcQuiet(e, __WHERE__); }
        Object.Teleport(C.g, C.home, vector());
        C.g = 0;
    }
    if (t >= 10 && (t - 10) % 10 == 0) {
        local n = (t - 10) / 10;
        if (n >= ::TFC_COMBAT.len()) {
            if (n == ::TFC_COMBAT.len()) {
                TfcStatsLog("before the end");
                TfcSlog("combat test: the host ends the mission");
                TfcTestComplete();
            }
            return;
        }
        local P = ::TFC_COMBAT[n], av = TfcPartnerAvatar();
        if ("torch" in P) { C.n = n; TfcSlog(format("combat test: phase %d ready (%s)", n + 1, P.what)); return; }
        local best = TfcXGuard(C.used);   // fresh guards only
        if (!best) { TfcSlog("combat test: phase " + (n + 1) + ": no guard left"); return; }
        C.used[best] <- true; C.g = best; C.home = Object.Position(best); C.n = n;
        // every other guard blind and deaf for the test (run v8: one around the corner heard the shots and came
        // running); the target gets its senses back unless the phase blinds it
        if (!("muted" in C)) C.muted <- {};
        for (local i = 2; i < 6000; i++) {
            if (i == best || (i in C.muted) || !Object.Exists(i) || !Object.InheritsFrom(i, "Human") || Object.InheritsFrom(i, "Avatar")) continue;
            try { Property.SetSimple(i, "AI_Vision", 0); Property.SetSimple(i, "AI_Hearing", 0); C.muted[i] <- true; } catch (e) { TfcQuiet(e, __WHERE__); }
        }
        if (P.blind) try { Property.SetSimple(best, "AI_Vision", 0); Property.SetSimple(best, "AI_Hearing", 0); } catch (e) { TfcQuiet(e, __WHERE__); }
        else if (best in C.muted) try { Property.Remove(best, "AI_Vision"); Property.Remove(best, "AI_Hearing"); } catch (e) { TfcQuiet(e, __WHERE__); }
        // off its patrol, so it stays in the line of fire (run v6: a patrolling sergeant walked out before the fire
        // arrow arrived); it can still see and hear where the phase wants that
        try { foreach (l in Link.GetAll("AICurrentPatrol", best)) Link.Destroy(l); } catch (e) { TfcQuiet(e, __WHERE__); }
        try { Property.SetSimple(best, "AI_Patrol", false); } catch (e) { TfcQuiet(e, __WHERE__); }
        local at, h;
        if (P.who == 1) {   // the client stands ahead of the host: turn the host 60 degrees right, into the open street
            h = Object.Facing(plr).z - 60.0;
            Object.Teleport(plr, Object.Position(plr), vector(0, 0, h));
            local r = h * PI / 180.0, pp = Object.Position(plr);
            at = vector(pp.x + P.dist * cos(r), pp.y + P.dist * sin(r), pp.z);
        }
        else if ("aim" in ::TfcNet) {
            local a = ::TfcNet.aim, r = a[3] * PI / 180.0;
            at = vector(a[0] + P.dist * cos(r), a[1] + P.dist * sin(r), Object.Position(av).z); h = a[3];
        } else { at = Object.ObjectToWorld(av, vector(P.dist, 0, 0)); h = Object.Facing(av).z; }
        Object.Teleport(best, at, vector(0, 0, h));
        // blind phases: frozen where it was put (an idle guard walks back to its own spot, run v8); a phase that
        // tests what the guard notices leaves it free
        local frozen = "";
        if (P.blind) try { AI.Freeze(best, 9.0); frozen = AI.IsFrozen(best) ? ", frozen" : ", freeze had no effect"; } catch (e) { frozen = ", no AI.Freeze (" + e + ")"; }
        TfcSlog(format("combat test: phase %d ready (%s): %s, %s%s", n + 1, P.what, Object.GetName(Object.Archetype(best)), TfcCombatGuardState(best), frozen));
    }
}

// test=extras (v16 polish checks, one run): E1 noise arrow, E2 rope arrow, E3 flash bomb, E4 mine, E5 pickpocket,
// E6 knock out + carry the body, E7 lockpick a chest. A phase every 12 s from t=10; the host sets each up along the
// client's real view (TfcAim), logs before/after on its copy; the client logs its side. Things the client must aim
// at are held in its view (ControlCurrentPosition), since its view can't be turned from here.
::TFC_EXTRAS <- ["noise", "rope", "flash", "mine", "pocket", "carry", "lock"];

function TfcXAt(d, side = 0.0, dz = 0.0)   // d ft ahead along the client's view (side ft to its right), floor or eye
{
    local a = ::TfcNet.aim, r = a[3] * PI / 180.0, rr = r - PI / 2;
    return vector(a[0] + d * cos(r) + side * cos(rr), a[1] + d * sin(r) + side * sin(rr), a[2] + dz);
}
function TfcXFloor(p)
{
    local below = vector(), hit = object();
    local r = Engine.ObjRaycast(p, p - vector(0, 0, 12), below, hit, 1, 0, ::TfcNet.player, 0);
    return (r == 1) ? below + vector(0, 0, 3.0) : p - vector(0, 0, 2.5);   // a creature's origin is ~3 ft up
}
function TfcXN(set) { local n = 0; foreach (l in set) n++; return n; }
function TfcXMetas(o)
{
    local s = "";
    foreach (l in Link.GetAll("MetaProp", o)) s += " " + Object.GetName(sLink(l).dest);
    return s;
}
function TfcXGuard(used, minHp = 20, wantPocket = false)   // the standing guard nearest to our player, not one of `used`
{
    return TfcTestNearest(Object.Position(::TfcNet.player), @(i) !(i in used) && TfcTestStanding(i, minHp) && (!wantPocket || TfcXPocket(i)))[0];
}
function TfcXPocket(g)   // something on the guard's belt that can be picked (the game marks it frobbable in the world)
{
    foreach (l in Link.GetAll("Contains", g)) {
        local o = sLink(l).dest;
        if (Object.InheritsFrom(o, "IsLoot") || Object.InheritsFrom(o, "Key") || Object.InheritsFrom(o, "Food")) return o;
    }
    return 0;
}
function TfcXCount(name, near, radius)
{
    local n = 0, arch = Object.Named(name);
    if (!arch) return -1;
    for (local i = 2; i < 12000; i++)
        if (Object.Exists(i) && Object.InheritsFrom(i, arch) && !Link.AnyExist("Contains", 0, i) && (Object.Position(i) - near).Length() < radius) n++;
    return n;
}
function TfcXBlind(g, deaf)
{
    try { Property.SetSimple(g, "AI_Vision", 0); if (deaf) Property.SetSimple(g, "AI_Hearing", 0); } catch (e) { TfcQuiet(e, __WHERE__); }
}
function TfcXGuardLine(g)
{
    local s = format("guard %d %s hp %s alert %s", g, Object.GetName(Object.Archetype(g)), Property.Get(g, "HitPoints") + "",
                     Property.Get(g, "AI_Alertness", "Level") + "");
    local av = TfcPartnerAvatar();
    foreach (l in Link.GetAll("AIAwareness", g)) if (sLink(l).dest == av) { try { s += " | aware of the client level " + LinkTools.LinkGetData(l, "Level"); } catch (e) { TfcQuiet(e, __WHERE__); } }
    return s + " | metas" + TfcXMetas(g);
}
::TFC_MATS <- ["MatStone", "MatTile", "MatMetal", "MatCeramic", "MatGlass", "MatEarth"];

// both copies: things each copy does to its own world
function TfcXBoth(plr, t)
{
    if (!("aim" in ::TfcNet)) return;
    local X = ::TfcNet.extras, n = (t - 10) / 12, k = (t - 10) % 12;
    if (t >= 10 && n == ::TFC_EXTRAS.len() && k == 8 && X.chest) TfcNetLog("extras lock: after picking, door " + X.chest + " locked " + Property.Get(X.chest, "Locked"));
    if (t < 9 || n >= ::TFC_EXTRAS.len()) return;
    local what = ::TFC_EXTRAS[(k == 11) ? n + 1 : n];
    if (k == 11 && n + 1 >= ::TFC_EXTRAS.len()) return;
    if (k == 11 && what == "rope") {   // rope arrows stick in stone for this test (as Vine Arrows do)
        foreach (m in ::TFC_MATS) { local a = Object.Named(m); if (a) try { Property.SetSimple(a, "CanAttach", true); } catch (e) { TfcQuiet(e, __WHERE__); } }
        X.ropes = TfcXCount("RopeArrowRope", Object.Position(plr), 40.0);
        TfcNetLog("extras rope: ropes nearby before " + X.ropes);
    }
    if (k == 9 && what == "rope") {
        TfcNetLog("extras rope: ropes nearby after " + TfcXCount("RopeArrowRope", Object.Position(plr), 40.0) + " (before " + X.ropes + ")");
        foreach (m in ::TFC_MATS) { local a = Object.Named(m); if (a) try { Property.Remove(a, "CanAttach"); } catch (e) { TfcQuiet(e, __WHERE__); } }
    }
    if (k == 6 && what == "mine") TfcNetLog("extras mine: mines lying near the view " + TfcXCount("mine", TfcXAt(4.0), 15.0));
    if (k == 11 && what == "lock") {   // the nearest locked door; the client goes and stands in front of it
        local best = 0, bd = 1e9, ref = Object.Position(plr);
        for (local i = 2; i < 6000; i++) {
            if (!Object.Exists(i) || !Object.InheritsFrom(i, "Door") || !Property.Possessed(i, "Locked") || !Property.Get(i, "Locked")) continue;
            if (Object.GetName(Object.Archetype(i)).tolower().find("door") == null) continue;   // a real door (not a portcullis)
            local d = (Object.Position(i) - ref).Length();
            if (d < bd) { bd = d; best = i; }
        }
        X.chest = best;
        TfcNetLog("extras lock: door " + best + (best ? " " + Object.GetName(Object.Archetype(best)) + format(" %.0f ft away", bd) : ""));
        if (best && TfcMe() == 2) {
            local c = Object.Position(best), spot = null;
            foreach (off in [vector(2.8, 0, 0), vector(-2.8, 0, 0), vector(0, 2.8, 0), vector(0, -2.8, 0)]) {
                local p = Object.ObjectToWorld(best, off), h = vector();
                if (Engine.PortalRaycast(c, p, h) && (h - p).Length() > 0.3) continue;   // a wall in the way
                local fl = vector();
                if (!Engine.PortalRaycast(p, p - vector(0, 0, 8), fl)) continue;      // no floor below
                spot = p; break;
            }
            if (spot) {
                local d = c - spot;
                Object.Teleport(plr, spot, vector(0, 0, atan2(d.y, d.x) * 180.0 / PI));
                TfcNetLog(format("extras lock: client stands at %.1f %.1f %.1f facing the door", spot.x, spot.y, spot.z));
            } else TfcNetLog("extras lock: no open spot in front of door " + best);
        }
    }
    if (k == 11 && what == "pocket") TfcNetLog("extras pocket: our inventory has " + TfcXN(Link.GetAll("Contains", plr)) + " things");
    if (k == 10 && what == "lock" && X.chest) TfcNetLog("extras lock: door " + X.chest + " locked " + Property.Get(X.chest, "Locked"));
    if (k == 10 && what == "pocket") {
        local s = ""; foreach (l in Link.GetAll("Contains", plr)) { local o = sLink(l).dest; if (Object.InheritsFrom(o, "Key")) s += " " + o; }
        TfcNetLog("extras pocket: our inventory has " + TfcXN(Link.GetAll("Contains", plr)) + " things, keys:" + s);
    }
    if (k == 10 && what == "carry") {
        local s = "";
        foreach (l in Link.GetAll("Contains", plr)) { local o = sLink(l).dest; if (Object.InheritsFrom(o, "Creature")) s += " " + o; }
        local av = TfcPartnerAvatar();
        if (av) foreach (l in Link.GetAll("Contains", av)) { local o = sLink(l).dest; if (Object.InheritsFrom(o, "Creature")) s += " (partner's avatar holds " + o + ")"; }
        TfcNetLog("extras carry: bodies carried:" + (s == "" ? " none" : s) + (("carryG" in X && X.carryG) ? " | body " + X.carryG + " at " + Object.Position(X.carryG) : ""));
    }
}

function TfcExtrasTick(plr)
{
    local t = ::TfcNet.tick, me = TfcMe();
    if (::TFC_TEST == "extras2" && ::TFC_EXTRAS.len() > 3) ::TFC_EXTRAS = ["pocket", "carry", "lock"];
    if (!("extras" in ::TfcNet)) ::TfcNet.extras <- { used = {}, g = 0, home = null, ropes = 0, chest = 0, carryG = 0, minePos = null };
    local X = ::TfcNet.extras;
    if (me == 2) {
        if (t == 5) foreach (a in ["ropearrow", "Noise", "flashbomb", "mine", "lockpicksm", "lockpicklg"]) {
            local arch = Object.Named(a);
            if (!arch) { TfcNetLog("extras: no archetype " + a); continue; }
            TfcNetLog("extras: giving " + a + " = " + arch + " " + Object.GetName(arch) + (Object.InheritsFrom(arch, "Projectile") ? " (a projectile)" : ""));
            for (local i = 0; i < 2; i++) Container.Add(Object.Create(arch), plr, 0, 1);
        }
        if (t == 7) Object.Teleport(plr, Object.ObjectToWorld(plr, vector(8.0, 0, 0)), Object.Facing(plr));
        if (t == 8) TfcTestSendAim(plr);
        TfcXBoth(plr, t);
        local n = (t - 10) / 12, k = (t - 10) % 12;
        if (t >= 10 && n < ::TFC_EXTRAS.len() && (::TFC_EXTRAS[n] == "pocket" || ::TFC_EXTRAS[n] == "carry") && k == 0)
            foreach (l in Link.GetAll("Contains", plr)) { local o = sLink(l).dest; if (Object.InheritsFrom(o, "LockPickSM")) { DarkUI.InvSelect(o); break; } }
        if (t >= 10 && n < ::TFC_EXTRAS.len() && k == 2) TfcTestSendAim(plr);   // where we look now (crouched or not), for the host
        if (t >= 10 && n < ::TFC_EXTRAS.len() && ::TFC_EXTRAS[n] == "noise" && k == 0) {   // the noise arrow on the bow
            foreach (l in Link.GetAll("Contains", plr)) { local o = sLink(l).dest; if (Object.InheritsFrom(o, "Noise")) { DarkUI.InvSelect(o); TfcNetLog("extras noise: arrow " + o + " on the bow"); break; } }
        }
        if (t >= 10 && n < ::TFC_EXTRAS.len() && ::TFC_EXTRAS[n] == "mine" && k == 5) {   // where our mine lies, for the host
            local best = 0, arch = Object.Named("mine");
            for (local i = 2; i < 12000 && arch; i++)
                if (Object.Exists(i) && Object.InheritsFrom(i, arch) && !Link.AnyExist("Contains", 0, i)) best = i;
            if (best) {
                local p = Object.Position(best);
                Networking.Broadcast(plr, "TfcMinePos", false, format("%f %f %f", p.x, p.y, p.z));
                TfcNetLog(format("extras mine: our mine %d lies at %.1f %.1f %.1f", best, p.x, p.y, p.z));
            } else TfcNetLog("extras mine: no mine of ours in the world");
        }
        return;
    }
    TfcXBoth(plr, t);
    if (t < 10 || !("aim" in ::TfcNet)) return;
    local n = (t - 10) / 12, k = (t - 10) % 12;
    if (n >= ::TFC_EXTRAS.len()) {
        if (n == ::TFC_EXTRAS.len() && k == 10) {
            TfcSlog("extras test: the host ends the mission");
            TfcTestComplete();
        }
        return;
    }
    local what = ::TFC_EXTRAS[n];
    if (k == 0) {
        local g = 0;
        if (what == "noise") {   // blind, can hear; beside the line of fire, facing away
            g = TfcXGuard(X.used); if (g) { TfcXBlind(g, false); Object.Teleport(g, TfcXFloor(TfcXAt(3.0, 4.0, 0)), vector(0, 0, ::TfcNet.aim[3] - 90.0)); }
        } else if (what == "flash") {   // can see; looking at the client from 6 ft
            g = TfcXGuard(X.used); if (g) Object.Teleport(g, TfcXFloor(TfcXAt(6.0)), vector(0, 0, ::TfcNet.aim[3] + 180.0));
        } else if (what == "pocket") {   // blind and deaf, back to the client, 2.2 ft ahead, with something on his belt
            g = TfcXGuard(X.used, 20, true);
            if (g) { TfcXBlind(g, true); Object.Teleport(g, TfcXFloor(TfcXAt(2.2)), vector(0, 0, ::TfcNet.aim[3])); }
            if (g) TfcSlog("extras pocket: belt item " + TfcXPocket(g) + " " + Object.GetName(Object.Archetype(TfcXPocket(g))));
        } else if (what == "carry") {   // blind and deaf, back to the client, 2.5 ft: the blackjack, then the body is held up
            g = TfcXGuard(X.used); if (g) { TfcXBlind(g, true); Object.Teleport(g, TfcXFloor(TfcXAt(2.5)), vector(0, 0, ::TfcNet.aim[3])); }
            X.carryG = g;
            if (g && ::TFC_TEST == "extras2") try { ActReact.Stimulate(g, Object.Named("Knockout"), 0.0, 0); } catch (e) { TfcSlog("extras carry: knockout by script failed " + e); }
        }
        if (g) { X.used[g] <- true; X.g = g; X.home = null; }
        else X.g = 0;
        TfcSlog(format("extras test: phase %d ready (%s)%s", n + 1, what, X.g ? ": " + TfcXGuardLine(X.g) : ""));
    }
    if (what == "mine" && ("minePos" in X) && X.minePos && k == 7) {   // a guard walks onto the client's mine
        local g = TfcXGuard(X.used);
        if (g) { X.used[g] <- true; X.g = g; TfcXBlind(g, true); Object.Teleport(g, X.minePos + vector(0, 0, 3.0), vector()); }
        TfcSlog("extras mine: host mines near that spot " + TfcXCount("mine", X.minePos, 6.0) + "; guard " + g + " put on it");
    }
    if (what == "carry" && k == ((::TFC_TEST == "extras2") ? 4 : 6) && X.carryG) {   // knocked out: hold the body up in the client's view
        TfcSlog("extras carry: before lifting " + TfcXGuardLine(X.carryG));
        Object.Teleport(X.carryG, TfcXAt(2.0, 0.0, 0.0), vector(0, 0, ::TfcNet.aim[3]));
        try { Physics.ControlCurrentPosition(X.carryG); } catch (e) { TfcQuiet(e, __WHERE__); }
    }
    if (k == 10 && X.g) TfcSlog(format("extras test: phase %d result (%s): %s", n + 1, what, TfcXGuardLine(X.g)));
}

// test=lagprobe (network audit): every frame, this copy's view of both players and every creature, into the proxy
// log (wall-clock ms stamps; both copies run on one PC). Object ids are the same on both copies (same save).
// "lp <sim ms> <player num> me x y z | av x y z" then "lg <k> id x y z ..." in lines of 6 creatures.
function TfcLagProbe()
{
    if (!("lagIds" in ::TfcNet)) {
        local ids = [];
        for (local i = 2; i < 6000; i++)
            if (Object.Exists(i) && Object.InheritsFrom(i, "Creature") && !Object.InheritsFrom(i, "Avatar") && i != ::TfcNet.player) ids.append(i);
        ::TfcNet.lagIds <- ids;
        ::TfcNet.lagHp <- -999;
        TfcSlog("lagprobe: " + ids.len() + " creatures");
    }
    local plr = ::TfcNet.player, av = TfcPartnerAvatar(), p = Object.Position(plr);
    local s = format("lp %d %d me %.3f %.3f %.3f", Engine.SimTime(), TfcMe(), p.x, p.y, p.z);
    if (av) { local q = Object.Position(av); s += format(" av %.3f %.3f %.3f", q.x, q.y, q.z); }
    local hp = Property.Get(plr, "HitPoints");
    if (hp != ::TfcNet.lagHp) { ::TfcNet.lagHp <- hp; TfcSlog("lagprobe: my hit points " + hp); }
    TfcSlog(s);
    local ids = ::TfcNet.lagIds, line = "", n = 0, k = 0;
    foreach (o in ids) {
        if (!Object.Exists(o)) continue;
        local q = Object.Position(o);
        line += format(" %d %.3f %.3f %.3f", o, q.x, q.y, q.z);
        if (++n == 6) { TfcSlog("lg " + k + line); line = ""; n = 0; k++; }
    }
    if (n) TfcSlog("lg " + k + line);
}

// test runs: what this copy's shop sells (both copies' lists go to their proxy logs)
function TfcStoreList()
{
    local s = "";
    for (local i = 1; i < 12000; i++) {
        if (!Object.Exists(i) || !Property.Possessed(i, "ItemStore")) continue;
        foreach (l in Link.GetAll("Contains", i)) {
            local o = sLink(l).dest, c = null;
            try { c = Property.Get(o, "StackCount"); } catch (e) { TfcQuiet(e, __WHERE__); }
            s += " " + Object.GetName(Object.Archetype(o)) + ((c != null) ? "x" + c : "");
        }
    }
    TfcSlog("store:" + s);
}

// test=hudjit: every frame the tag is drawn, where it went and what WorldToScreen says (whole units) - is the tag
// steady as the partner or the view moves? Into this copy's proxy log, for the first 1200 frames.
function TfcHudJitLog(head, pos)
{
    local H = ::TfcHud;
    if (!("jitN" in H)) H.jitN <- 0;
    if (++H.jitN > 1200) return;
    local sx = int_ref(), sy = int_ref(), ok = false;
    try { ok = DarkOverlay.WorldToScreen(head + vector(0, 0, 0.6), sx, sy); } catch (e) { TfcQuiet(e, __WHERE__); }
    local cf = Camera.GetFacing(), cp = Camera.GetPosition();
    TfcSlog(format("hj %d %d tag %.2f %.2f w2s %d %d cal %d cam %.3f %.3f %.3f h %.3f p %.3f head %.3f %.3f %.3f",
                   H.drawn, Engine.SimTime(), pos[0], pos[1], ok ? sx.tointeger() : -1, ok ? sy.tointeger() : -1, H.calN,
                   cp.x, cp.y, cp.z, cf.z, cf.y, head.x, head.y, head.z));
}

// test=testbed (hands-on sessions): at the start spot, 8 s in, every AI within 150 ft is put to sleep (blind and
// deaf too) and three guards are brought next to the players. (No lockpicking here: Bafford's locked doors and
// chests all need keys - none has a pick setup, run t2.) Positions are from the host's
// view at the start (the client starts on the same spot): x ahead, y to the left.
//   belt guard (something to pickpocket) 6 ahead, 3 right, back turned
//   standing guard (blackjack him, then carry him) 9 ahead, 6 right
//   a guard knocked out already, on the floor 5 ahead, 6 right (carry him straight away)
// The tools come from test=kit's list (lockpicks, flash bombs, mines, noise and rope arrows) for both players.
function TfcBedSpot(plr, x, y)
{
    local p = Object.ObjectToWorld(plr, vector(x, -y, 0)), down = vector(), hit = object();
    local r = Engine.ObjRaycast(p + vector(0, 0, 2), p - vector(0, 0, 10), down, hit, 1, 0, plr, 0);
    return (r == 1) ? down : p - vector(0, 0, 3);   // the floor under the spot
}
function TfcBedSleep(g)   // "asleep" for the test: blind, deaf and off its patrol, but awake
{
    // (AI_Mode Asleep from a script made a guard unhittable for both players' blackjacks - runs z1/z2)
    try { Property.SetSimple(g, "AI_Vision", 0); Property.SetSimple(g, "AI_Hearing", 0); } catch (e) { TfcQuiet(e, __WHERE__); }
    try { foreach (l in Link.GetAll("AICurrentPatrol", g)) Link.Destroy(l); } catch (e) { TfcQuiet(e, __WHERE__); }
    try { Property.SetSimple(g, "AI_Patrol", false); } catch (e) { TfcQuiet(e, __WHERE__); }
}
function TfcBedBelt(g)
{
    foreach (l in Link.GetAll("Contains", g)) {
        local o = sLink(l).dest;
        if (Object.InheritsFrom(o, "IsLoot") || Object.InheritsFrom(o, "Key")) return o;
    }
    return 0;
}
function TfcTestbed(plr)
{
    local me = TfcMe(), here = Object.Position(plr), h = Object.Facing(plr).z;
    if (me == 2) return;   // the host sets it up
    // every AI within 80 ft asleep
    local ais = [], belt = 0, beltItem = 0, bd = 1e9;
    for (local i = 2; i < 6000; i++) {
        if (!Object.Exists(i) || !Object.InheritsFrom(i, "Human") || Object.InheritsFrom(i, "Avatar")) continue;
        local d = (Object.Position(i) - here).Length();
        if (TfcBedBelt(i) && Property.Get(i, "HitPoints") >= 20 && d < bd) { bd = d; belt = i; beltItem = TfcBedBelt(i); }   // anywhere
        if (d > 150.0) continue;
        TfcBedSleep(i);
        ais.append(i);
    }
    if (belt) TfcBedSleep(belt);
    local others = [];
    foreach (g in ais) if (g != belt && Property.Get(g, "HitPoints") >= 20) others.append(g);
    if (belt) Object.Teleport(belt, TfcBedSpot(plr, 6, -3) + vector(0, 0, 3), vector(0, 0, h));
    if (others.len() > 0) Object.Teleport(others[0], TfcBedSpot(plr, 9, -6) + vector(0, 0, 3), vector(0, 0, h));
    if (others.len() > 1) {
        Object.Teleport(others[1], TfcBedSpot(plr, 5, -6) + vector(0, 0, 3), vector(0, 0, h));
        try { ActReact.Stimulate(others[1], Object.Named("Knockout"), 0.0, 0); } catch (e) { TfcQuiet(e, __WHERE__); }   // no source: it would lose its physics
    }
    TfcSlog(format("testbed: %d AIs asleep; belt guard %d (%s on his belt), standing guard %d, knocked out %d", ais.len(), belt,
                   beltItem ? Object.GetName(Object.Archetype(beltItem)) : "-", (others.len() > 0) ? others[0] : 0, (others.len() > 1) ? others[1] : 0));
    local msg = "Test bed: the guards near you can't see or hear you and stay put. One has something on his belt, one stands further on, one is knocked out already.";
    TfcSay(msg, 15000);
    Networking.Broadcast(plr, "TfcBedSay", false, msg);
}

// test=carry (v16 checks): the host knocks out the nearest guard and holds him at the client's eye level 2.2 ft
// ahead on both copies (a knocked-out guard's copy on the client doesn't follow the host, run x5); the harness
// has the client pick him up, drop him (R) and use again; both copies log where the body is. Then the host walks
// (is the host stuck? hands-on sessions u2/u3).
function TfcCarryWhere(b)
{
    if (!b || !Object.Exists(b)) return "gone";
    local s = format("at %s", Object.Position(b) + "");
    foreach (l in Link.GetAll("Contains", 0, b)) s += format(" | in %d %s", sLink(l).source, Object.GetName(Object.Archetype(sLink(l).source)));
    local md = "?", hp = "?", ph = "?";
    try { md = Property.Get(b, "AI_Mode"); } catch (e) { TfcQuiet(e, __WHERE__); }
    try { hp = Property.Get(b, "HitPoints"); } catch (e) { TfcQuiet(e, __WHERE__); }
    try { ph = Physics.HasPhysics(b); } catch (e) { TfcQuiet(e, __WHERE__); }
    s += format(" | proxy %s hostedHere %s mode %s ko %s hp %s phys %s facing %s", Networking.IsProxy(b) + "", Networking.HostedHere(b) + "", md + "",
                Object.HasMetaProperty(b, "M-KnockedOut") + "", hp + "", ph + "", Object.Facing(b) + "");
    return s;
}
// test=carryk: which scripted knockout freezes the host? walk / knockout (no source) / walk / knockout (host as
// source) / walk, positions logged
function TfcCarryKTick(plr)
{
    local t = ::TfcNet.tick;
    if (TfcMe() != 1) return;
    if (t == 5 || t == 9 || t == 15 || t == 21 || t == 25) TfcNetLog(format("carryk: host at %s (t%d)", Object.Position(plr) + "", t));
    if (t == 6 || t == 16 || t == 22) TfcSlog("carryk: walk " + t);
    if (t == 12 || t == 19) {
        local g = TfcTestNearest(Object.Position(plr), @(i) TfcTestStanding(i)), best = g[0], bd = g[1];
        local src = (t == 12) ? 0 : plr;
        try { ActReact.Stimulate(best, Object.Named("Knockout"), 0.0, src); } catch (e) { TfcNetLog("ERROR (carryk): " + e); }
        TfcNetLog(format("carryk: guard %d (%.0f ft away) knocked out, source %d", best, bd, src));
    }
    if (t == 18 || t == 20) {   // every link from and to the host's Garrett, before and after the knockout with it as source
        local s = "";
        foreach (l in Link.GetAll(0, plr)) s += format(" %s->%d", LinkTools.LinkKindName(sLink(l).flavor), sLink(l).dest);
        foreach (l in Link.GetAll(0, 0, plr)) s += format(" %d->%s", sLink(l).source, LinkTools.LinkKindName(sLink(l).flavor));
        TfcNetLog(format("carryk t%d links:%s", t, s));
        try { local p = int_ref(); TfcNetLog(format("carryk t%d: physics %s, controlled %s", t, Physics.HasPhysics(plr) + "", Property.Possessed(plr, "PhysControl") + "")); } catch (e) { TfcQuiet(e, __WHERE__); }
    }
    if (t == 28) TfcTestComplete();
}

function TfcCarryTick(plr)   // test=carry: the client picks a knocked-out guard up and drops him, twice (tfcoop_frob / tfcoop_drop)
{                              // test=carryd (batch D): the same with a killed guard, and a first put-down with no room
    local t = ::TfcNet.tick, me = TfcMe(), dead = ::TFC_TEST == "carryd" || ::TFC_TEST == "carrydr";
    if (!("carry" in ::TfcNet)) ::TfcNet.carry <- { body = 0 };
    local C = ::TfcNet.carry;
    if (me == 1 && t == 8) Object.Teleport(plr, Object.ObjectToWorld(plr, vector(8.0, 0, 0)), Object.Facing(plr));   // away from the client
    if (me == 1 && t == 10) {
        local av = TfcPartnerAvatar(), g = TfcTestNearest(Object.Position(av ? av : plr), @(i) Property.Get(i, "HitPoints") >= 20), best = g[0], bd = g[1];
        if (!best) { TfcSlog("carry test: no guard"); return; }
        if (dead) { try { Damage.Slay(best, 0); } catch (e) { TfcSlog("carry test: slay failed " + e); } }   // batch D: a killed guard
        else try { ActReact.Stimulate(best, Object.Named("Knockout"), 0.0, 0); } catch (e) { TfcQuiet(e, __WHERE__); }
        C.body = best;
        Networking.Broadcast(plr, "TfcCarryBody", false, best + "");
        TfcSlog(format("carry test: guard %d %s (%.0f ft from the client)", best, dead ? "killed" : "knocked out", bd));
    }
    // carryd: pick up, drop (the host acts as if there were no room: back in the hands), drop, pick up, drop
    // carrydr: a killed guard, the carry test's steps (no faked put-down)
    // A slain guard goes on moving and only lies dead ~4 s later (AI mode 3 until then): the steps start 6 s
    // later for him (picked up at mode 5 mid-fall, his body never fitted anywhere - runs d3, d5)
    local fakeStep = ::TFC_TEST == "carryd", w = dead ? 6 : 0;
    local ups = fakeStep ? [20, 32] : [14 + w, 22 + w], downs = fakeStep ? [24, 28, 34] : [18 + w, 26 + w];
    if (me == 2 && C.body && ups.find(t) != null) { Debug.Command("tfcoop_frob", C.body + ""); TfcSlog("carry test: client picks up " + C.body + " (t" + t + ")"); }
    if (me == 2 && C.body && downs.find(t) != null) {
        TfcSlog(format("carry test: client drops (t%d; in our hands: %s)", t, Link.AnyExist("Contains", plr, C.body) + ""));
        Debug.Command("tfcoop_drop");
    }
    if (C.body && !Link.AnyExist("Contains", 0, C.body) && (t == 19 + w || (t == 34 + w && me == 2))) {   // look at the body: 6 ft (client) / 7 ft to the side (host)
        // a clear spot only: the fixed one (6 ft back along heading 35.5) was inside the wall behind the client
        // in runs ca4-cb20 - the client fell out of the world there, which looked like a carry bug
        local bp = Object.Position(C.body), from = Object.Position(plr), h0 = (me == 2) ? 35.5 : 125.5, done = false;
        local f0 = vector(), o0 = object(), lift = 3.0;   // our height above the floor here, kept at the new spot (a step there put the feet inside it)
        if (Engine.ObjRaycast(from, from - vector(0, 0, 8), f0, o0, 1, 0, plr, C.body) == 1) lift = from.z - f0.z;
        foreach (dh in [0.0, 45.0, -45.0, 90.0, -90.0, 135.0, -135.0, 180.0]) foreach (d in ((me == 2) ? [6.0, 4.5, 3.0] : [7.0, 5.0, 3.5])) {
            if (done) break;
            local h = h0 + dh, r = h * PI / 180.0, to = vector(bp.x - d * cos(r), bp.y - d * sin(r), from.z), eye = vector(bp.x, bp.y, from.z);
            local hit = vector(), obj = object(), fl = vector();
            if (Engine.ObjRaycast(eye, to, hit, obj, 1, 0, plr, C.body) != 0) continue;                    // a wall between the body and the spot
            if (Engine.ObjRaycast(to + vector(0, 0, 2), to - vector(0, 0, 6), fl, obj, 1, 0, plr, C.body) != 1) continue;   // no floor below
            if (fl.z > from.z - lift + 1.5) continue;                                                       // a step up of more than 1.5 ft
            to.z = fl.z + lift;
            Object.Teleport(plr, to, vector(0, 0, h));
            done = true;
            TfcSlog(format("carry test t%d: body at %s, %s moved from %s to %s (heading %.0f, %.1f ft, floor %.2f -> %.2f)", t, bp + "", (me == 2) ? "client" : "host", from + "", to + "", h, d, from.z - lift, fl.z));
        }
        if (!done) TfcSlog(format("carry test t%d: no clear spot to look at the body from - %s stays", t, (me == 2) ? "client" : "host"));
    }
    if (me == 1 && C.body && t == 29 + w) { Debug.Command("tfcoop_frob", C.body + ""); TfcSlog("carry test: host picks up " + C.body); }
    if (me == 1 && C.body && t == 33 + w) { Debug.Command("tfcoop_drop"); TfcSlog("carry test: host drops"); }
    if (t >= 11 && t <= 36 + w && C.body) TfcNetLog(format("carry t%d: body %d %s", t, C.body, TfcCarryWhere(C.body)));
    if (me == 1 && t == 35 && !dead) {   // a killed guard: does the client's copy know it is dead (its body list)?
        local best = TfcTestNearest(Object.Position(plr), @(i) i != C.body && Property.Get(i, "HitPoints") >= 1)[0];
        if (best) { Damage.Slay(best, 0); Networking.Broadcast(plr, "TfcCarryBody", false, best + ""); }
        TfcNetLog(format("carry: guard %d slain", best));
    }
    if (me == 2 && t == 38 + w && C.body) {
        local o = C.body, md = "?", mp = "";
        try { md = Property.Get(o, "AI_Mode"); } catch (e) { TfcQuiet(e, __WHERE__); }
        foreach (m in ["M-KnockedOut", "M-Dead", "M-Corpse"]) if (Object.Named(m) && Object.HasMetaProperty(o, m)) mp += " " + m;
        TfcNetLog(format("carry: slain guard %d on the client: hp %s, mode %s, metas%s", o, Property.Get(o, "HitPoints") + "", md + "", mp));
    }
    if (me == 1 && t == 40 + w) { TfcSlog("carry test: done"); TfcTestComplete(); }
}
// test=twinpick (batch D): pickups of shots at rest. The client lets a rope arrow from its own stack fly to the floor
// 4 ft ahead (relayed as its shot; the host makes a twin), then picks it up: the host's twin must go. Then a
// second one, picked up by the host from its twin: the client's arrow must go.
function TfcTwinPickShoot(plr)
{
    // a rope arrow: on stone it doesn't hold and falls to the floor, where it can be picked up again (a
    // broadhead breaks on stone and is gone, run d7)
    local arch = 0;
    foreach (l in Link.GetAll("Contains", plr)) {
        local a = Object.Archetype(sLink(l).dest);
        if (Object.GetName(a).tolower().find("rope") != null) { arch = a; break; }
    }
    if (!arch) { TfcSlog("twinpick: no rope arrows on the client"); return 0; }
    local cp = Camera.GetPosition(), h = Camera.GetFacing().z * PI / 180.0, dir = vector(cos(h), sin(h), 0);
    local o = Object.BeginCreate(arch);
    Object.Teleport(o, cp + dir * 1.0 - vector(0, 0, 0.4), vector(0, 30, Camera.GetFacing().z));
    Object.EndCreate(o);
    try { Physics.SetVelocity(o, dir * 10.0 - vector(0, 0, 9.0)); } catch (e) { TfcSlog("twinpick: velocity " + e); }
    TfcSlog("twinpick: client shoots " + o + " (" + Object.GetName(arch) + ")");
    return o;
}
function TfcTwinPickWhere(o)
{
    if (!o || !Object.Exists(o)) return "gone";
    local wa = "?", v = vector();
    try { wa = Property.Get(o, "FrobInfo", "World Action") + ""; } catch (e) { TfcQuiet(e, __WHERE__); }
    try { if (Physics.HasPhysics(o)) Physics.GetVelocity(o, v); } catch (e) { TfcQuiet(e, __WHERE__); }
    return format("%d %s at %s, speed %.1f, contained %s, world action %s", o, Object.GetName(Object.Archetype(o)), Object.Position(o) + "",
                  v.Length(), Link.AnyExist("Contains", 0, o) + "", wa);
}
function TfcTwinPickTick(plr)
{
    local t = ::TfcNet.tick, me = TfcMe();
    if (!("twinpick" in ::TfcNet)) ::TfcNet.twinpick <- { a = 0, b = 0 };
    local T = ::TfcNet.twinpick;
    local twin = function(n) {   // the host's twins, newest first
        local ids = [];
        if ("twins" in ::TfcNet) foreach (sid, tw in ::TfcNet.twins) ids.append(sid);
        ids.sort(@(x, y) y <=> x);
        return (ids.len() > n) ? ::TfcNet.twins[ids[n]][0] : 0;
    };
    if (me == 2 && t == 8) T.a = TfcTwinPickShoot(plr);
    if (me == 2 && (t == 11 || t == 14)) TfcSlog("twinpick: client's first arrow: " + TfcTwinPickWhere(T.a));
    if (me == 1 && (t == 11 || t == 14)) TfcSlog("twinpick: host's twin: " + TfcTwinPickWhere(twin(0)));
    if (me == 2 && t == 12 && T.a) { Debug.Command("tfcoop_frob", T.a + ""); TfcSlog("twinpick: client picks up its arrow " + T.a); }
    if (me == 2 && t == 16) T.b = TfcTwinPickShoot(plr);
    if (me == 1 && t == 19) { T.b = twin(0); TfcSlog("twinpick: host's twin of the second: " + TfcTwinPickWhere(T.b)); }
    if (me == 2 && t == 19) TfcSlog("twinpick: client's second arrow: " + TfcTwinPickWhere(T.b));
    if (me == 1 && t == 20 && T.b) { Debug.Command("tfcoop_frob", T.b + ""); TfcSlog("twinpick: host picks up the twin " + T.b); }
    if (t == 23) TfcSlog("twinpick: after the host's pickup: " + ((me == 2) ? "client's arrow " + TfcTwinPickWhere(T.b) : "host's twin " + TfcTwinPickWhere(T.b)));
    if (me == 1 && t == 26) { TfcSlog("twinpick: done"); TfcTestComplete(); }
}

// test=modshots: the client throws a Smoke Bomb (t 10) and fires a Flare Arrow (t 16) - the harness presses the
// buttons; both copies log what of those lies in the world (t 15 and t 22)
function TfcModShotsTick(plr)
{
    local t = ::TfcNet.tick, me = TfcMe();
    local find = function(arch) {
        local a = Object.Named(arch), s = "";
        if (!a) return " (no " + arch + ")";
        for (local i = 2; i < 12000; i++) if (Object.Exists(i) && Object.InheritsFrom(i, a) && !Link.AnyExist("Contains", 0, i)) s += format(" %d at %s", i, Object.Position(i) + "");
        return s == "" ? " none" : s;
    };
    if (me == 2 && t == 5) foreach (a in ["TP_SmokeBomb", "TP_FlareArrow"]) {
        local arch = Object.Named(a);
        if (arch) for (local i = 0; i < 2; i++) Container.Add(Object.Create(arch), plr, 0, 1);
    }
    if (me == 2 && t == 7) Object.Teleport(plr, Object.ObjectToWorld(plr, vector(8.0, 0, 0)), Object.Facing(plr));
    if (me == 2 && (t == 9 || t == 15)) {   // the item in hand for the harness's button
        local want = (t == 9) ? "TP_SmokeBomb" : "TP_FlareArrow";
        foreach (l in Link.GetAll("Contains", plr)) { local o = sLink(l).dest; if (Object.InheritsFrom(o, want)) { DarkUI.InvSelect(o); break; } }
        TfcSlog("modshots: " + want + " ready");
    }
    if (t == 14) TfcNetLog("modshots: smoke bombs in the world:" + find("TP_SmokeBomb"));
    if (t == 22) TfcNetLog("modshots: flare arrows in the world:" + find("TP_FlareArrow") + " | lit flares:" + find("TP_FlareLit"));
    if (t == 34 && me == 1) { TfcSlog("modshots: done"); TfcTestComplete(); }
}

// v18 test=modshots2 (+ coop_run `modshots2`): the client uses the co-op-aware mod items, one phase every 10 s from
// tick 10: 0 Sleep Dart at a guard, 1 Marking Dart at a guard, 2 Vine Arrow, 3 Glass Eye (thrown), 4 Decoy Bell
// (thrown; last, it alerts the guards). The host puts a fresh, blind and deaf guard 14 ft along the client's view, back turned, for the darts.
// Both copies log what each item left behind 7 s into its phase; the host ends the mission after phase 4.
// the vine first: a knocked-out guard's copy on the client doesn't follow the host's teleport home, so it would
// lie in the line of fire; the bell last: it alerts the guards
::TFC_MS2 <- [ { item = "TP_VineArrow" }, { item = "TP_GlassEye", thrown = true }, { item = "TP_SleepDart", guard = true },
               { item = "TP_MarkDart", guard = true }, { item = "TP_DecoyBell", thrown = true } ];
function TfcMs2Find(arch)
{
    local a = Object.Named(arch), s = "";
    if (!a) return " (no " + arch + ")";
    for (local i = 2; i < 12000; i++) if (Object.Exists(i) && Object.InheritsFrom(i, a) && !Link.AnyExist("Contains", 0, i)) s += format(" %d at %s", i, Object.Position(i) + "");
    return s == "" ? " none" : s;
}
// test=eyes3 (4-player review, mpn_run.ps1 n=3 menu mods eyes): players 2 and 3 each throw a Glass Eye. The host
// keeps a stand-in per client eye (keyed "<num>:<eye>"; before the fix each client's report destroyed the other's).
// The host logs its stand-ins at t16, t20 and t24: two, with the same ids each time; then ends the mission.
function TfcEyes3Tick(plr)
{
    local t = ::TfcNet.tick, me = Networking.MyPlayerNum();
    if (me == 2 || me == 3) {
        if (t == 5) { local a = Object.Named("TP_GlassEye"); if (a) Container.Add(Object.Create(a), plr, 0, 1); else TfcSlog("eyes3: no TP_GlassEye archetype"); }
        if (t == 7) Object.Teleport(plr, Object.ObjectToWorld(plr, vector(me == 2 ? 6.0 : 3.0, me == 2 ? 0.0 : 4.0, 0)), Object.Facing(plr));
        if (t == 9) {
            foreach (l in Link.GetAll("Contains", plr)) { local o = sLink(l).dest; if (Object.InheritsFrom(o, "TP_GlassEye")) { DarkUI.InvSelect(o); break; } }
            TfcSlog("eyes3: ready (throw)");
        }
        if (t == 16) TfcSlog("eyes3 t16: my eyes in the world:" + TfcMs2Find("TP_GlassEye"));
    }
    if (me == 1 && (t == 16 || t == 20 || t == 24)) {
        local s = "", n = 0, a = Object.Named("TP_GlassEye");
        if (a) for (local i = 2; i < 12000; i++) if (Object.Exists(i) && Object.InheritsFrom(i, a)) {
            local nm = Object.GetName(i);
            if (nm != null && nm.find("TP_EyeStandIn_") == 0) { n++; s += " " + i; }
        }
        TfcSlog(format("eyes3 t%d: host stand-ins %d:%s", t, n, s));
    }
    if (me == 1 && t == 26) { TfcSlog("eyes3: done"); TfcTestComplete(); }
}

// test=archprobe (4-player batch, Item Looks question): in a mission, a client changes an archetype (RopeArrow's
// ModelName, as Item Looks would for that player alone): does it stick on the client, and does it reach the host?
function TfcArchProbeTick(plr)
{
    local t = ::TfcNet.tick, me = Networking.MyPlayerNum(), a = Object.Named("RopeArrow");
    if (!a) { if (t == 5) TfcSlog("archprobe: no RopeArrow"); return; }
    local M = function() { local m = "?"; try { m = Property.Get(a, "ModelName") + ""; } catch (e) { m = "err"; } return m; };
    if (t == 5 && me == 2) {
        local before = M(), px = "?";
        try { px = Networking.IsProxy(a) + ""; } catch (e) { px = "err"; }
        Property.SetSimple(a, "ModelName", (before == "arrow") ? "tpropear" : "arrow");
        TfcSlog("archprobe t5: client set RopeArrow ModelName: before '" + before + "', after '" + M() + "' (proxy " + px + ")");
    }
    if (t == 9 && me == 1) {   // the other way: the host changes an archetype (the send gate keeps it here)
        local b = Object.Named("Broadhead");
        if (b) { Property.SetSimple(b, "SalePrice", 999); TfcSlog("archprobe t9: host set Broadhead SalePrice 999"); }
    }
    if (t == 3 || t == 8 || t == 12) {
        local b = Object.Named("Broadhead"), sp = "?";
        try { sp = Property.Get(b, "SalePrice") + ""; } catch (e) { sp = "err"; }
        TfcSlog(format("archprobe t%d: player %d sees RopeArrow ModelName '%s', Broadhead SalePrice %s", t, me, M(), sp));
    }
    if (me == 1 && t == 14) { TfcSlog("archprobe: done"); TfcTestComplete(); }
}

function TfcModShots2Tick(plr)
{
    local t = ::TfcNet.tick, me = TfcMe();
    if (me == 2 && Networking.MyPlayerNum() != 2) me = 3;   // 4-player batch: only engine player 2 shoots (TfcMe is 2 on every client: its aim moved the guard, run b8)
    if (me == 2) {
        if (t == 5) foreach (a in ["TP_DecoyBell", "TP_SleepDart", "TP_MarkDart", "TP_VineArrow", "TP_GlassEye"]) {
            local arch = Object.Named(a);
            if (arch) for (local i = 0; i < 2; i++) Container.Add(Object.Create(arch), plr, 0, 1);
            else TfcSlog("modshots2: no archetype " + a);
        }
        if (t == 7) Object.Teleport(plr, Object.ObjectToWorld(plr, vector(8.0, 0, 0)), Object.Facing(plr));
        if (t == 8) TfcTestSendAim(plr);
    }
    if (t < 10) return;
    local L = (::TFC_TEST == "modshots2v") ? [::TFC_MS2[0]] : (::TFC_TEST == "modshots2e") ? [::TFC_MS2[1]] : (::TFC_TEST == "modshots2g") ? [::TFC_MS2[2]] : ::TFC_MS2;   // 2g: the Sleep Dart alone, at an alert guard   // modshots2v / 2e: the vine or the Glass Eye phase alone (quick)
    local n = (t - 10) / 10, k = (t - 10) % 10;
    if (n >= L.len()) {
        if (me == 1 && n == L.len() && k == 0) { TfcSlog("modshots2: done"); TfcTestComplete(); }
        return;
    }
    local P = L[n];
    if (!("ms2" in ::TfcNet)) ::TfcNet.ms2 <- { used = {}, g = 0 };
    local M = ::TfcNet.ms2;
    if (me == 1 && k == 0 && ("guard" in P) && ("aim" in ::TfcNet)) {
        local g = TfcXGuard(M.used);
        if (g) {
            M.used[g] <- true; M.g = g; M.home <- Object.Position(g);
            local alert = ::TFC_TEST == "modshots2g";   // the dart must glance off: he sees the shooter, facing them, on alert
            if (!alert) TfcXBlind(g, true);
            local a = ::TfcNet.aim, r = a[3] * PI / 180.0, av = TfcPartnerAvatar();
            Object.Teleport(g, vector(a[0] + 7.0 * cos(r), a[1] + 7.0 * sin(r), Object.Position(av).z), vector(0, 0, a[3] + (alert ? 180.0 : 0.0)));   // a wall stands ~11 ft out
            if (alert) try { Property.Set(g, "AI_Alertness", "Level", 3); } catch (e) { TfcSlog("modshots2g: alertness " + e); }
            TfcSlog("modshots2: phase " + n + " guard " + g + " placed: " + TfcXGuardLine(g));
        }
    }
    if (me == 2 && k == 1) {
        if (P.item == "TP_VineArrow") { ::TfcNet.ms2Back <- [Object.Position(plr), Object.Facing(plr)]; Object.Teleport(plr, vector(-18.0, -163.47, Object.Position(plr).z), vector(0, 0, 180));
            TfcSlog("modshots2: client 8 ft from the stone wall (Bafford start, the single-player vine test's spot)"); }   // stone at eye height: room to hang
        foreach (l in Link.GetAll("Contains", plr)) { local o = sLink(l).dest; if (Object.InheritsFrom(o, P.item)) { DarkUI.InvSelect(o); break; } }
        TfcSlog("modshots2: phase " + n + " " + P.item + " ready (" + (("thrown" in P) ? "throw" : "fire") + ")");
    }
    if (me == 1 && k == 2 && P.item == "TP_VineArrow") {   // out of the client's line of fire: 6 ft behind it (it faces -x)
        local av = TfcPartnerAvatar();
        if (av) { local q = Object.Position(av); Object.Teleport(plr, vector(q.x + 6.0, q.y, Object.Position(plr).z), vector(0, 0, 180)); TfcSlog("modshots2: host stepped behind the client"); }
    }
    if (me == 2 && k == 8 && ("ms2Back" in ::TfcNet)) { Object.Teleport(plr, ::TfcNet.ms2Back[0], ::TfcNet.ms2Back[1]); delete ::TfcNet.ms2Back; }   // back where the darts aim from
    if (k == 7) {
        local line = "modshots2: phase " + n + " " + P.item + " in the world:" + TfcMs2Find(P.item);
        if (P.item == "TP_GlassEye") line += " | stand-ins:" + TfcMs2Find("TP_GlassEye");
        if (P.item == "TP_VineArrow") line += " | ropes:" + TfcMs2Find("RopeArrowRope");
        if (("guard" in P) && M.g && Object.Exists(M.g)) line += " | " + TfcXGuardLine(M.g);
        TfcSlog(line);
        TfcNetLog(line);
        if (me == 1 && ("guard" in P) && M.g && Object.Exists(M.g) && ("home" in M)) { Object.Teleport(M.g, M.home, vector()); M.g = 0; }   // out of the line of fire
    }
}

// test=avanim (v17 research): what the partner's avatar can show. The client steps 8 ft ahead, the host stands
// 7 ft in front of it looking back; then the host tries one thing every 3 s on the client's avatar (motion tags
// through the proxy's tfcoop_avtags, Puppet.PlayMotion, MeshTex, CreatureAttachment, ModelName). The harness takes
// the pictures. Phase 1 = the client's real sword swings (what the avatar does today, and which attack messages
// reach the scripts).
::TFC_AVANIM <- [
    ["swing", "the client swings its sword"],
    ["model", "expgarsw"],
    ["tags", "once meleecombat, attack, direction 0, withsword"],
    ["tags", "once meleecombat, attack, direction 5, withsword"],
    ["tags", "once meleecombat, attack, direction 6, withsword"],
    ["tags", "once meleecombat, attack, specialattack, withsword"],
    ["tags", "once receivewound, withsword"],
    ["tags", "once meleecombat, receivewound, withsword"],
    ["tags", "once crumple, knockout, withsword"],
    ["meshtex", "copy"],
    ["model", "expgar"],
    ["attach", "blacjack 10"],
    ["model", "expgarb"],
    ["tags", "once rangedcombat, withbow"],
];

function TfcAvAnimSay(s) { TfcSlog("avanim: " + s); }

// test=climbreal (v30): a hands-on climb (coop_run `menu manual shots test=climbreal`). At the start the client stands
// 1.6 ft in front of the mission's first ladder (archetype "climbable"), facing it, and the host 5 ft back and 3 ft
// to the side, facing the ladder; the user climbs with the client while the harness photographs the host's view.
// The client logs when it starts and stops climbing (Physics.GetClimbingObject).
function TfcClimbRealTick(plr)
{
    local me = TfcMe(), t = ::TfcNet.tick;
    if (!("climbreal" in ::TfcNet)) ::TfcNet.climbreal <- { L = 0, cl = 0 };
    local C = ::TfcNet.climbreal;
    if (t == 8) {
        local arch = Object.Named("climbable"), rope = Object.Named("Rope");
        for (local o = 1; o < 8000 && arch && !C.L; o++)
            if (Object.Exists(o) && Object.InheritsFrom(o, arch) && !(rope && Object.InheritsFrom(o, rope))) C.L = o;
        if (!C.L) { TfcSlog("climbreal: no ladder in this mission"); return; }
        local lp = Object.Position(C.L);
        local p = Object.ObjectToWorld(C.L, vector(1.6, 0, 0));   // the client's spot (on the sewer floor in Bafford)
        if (me == 1) p = p + vector(11.0, -0.3, 0);   // host: 11 ft down the tunnel (6 ft lost the climber above the view) (it runs along +x there; 5 ft back was outside the map)
        p.z = lp.z;
        Object.Teleport(plr, p, vector(0, 0, atan2(lp.y - p.y, lp.x - p.x) * 57.29578));
        TfcSlog("climbreal: " + (me == 2 ? "client" : "host") + " at ladder " + C.L + " " + p);
    }
    if (me == 2 && C.L && t > 8) {
        local cl = 0;
        try { cl = Physics.GetClimbingObject(plr, object()); } catch (e) { cl = -1; if (!("err" in C)) { C.err <- 1; TfcSlog("climbreal: GetClimbingObject: " + e); } }
        if (cl != C.cl) { TfcSlog("climbreal: climbing object " + C.cl + " -> " + cl + " at " + Object.Position(plr)); C.cl = cl; }
    }
}
// test=climbrope (v31): a hands-on rope climb (coop_run `menu manual shots test=climbrope`). Both copies let rope arrows
// stick in stone as well as wood (the extras test's way), the client gets 4 rope arrows and steps 8 ft ahead, the host
// stands 15 ft ahead turned round and turns to the partner's avatar every second. Both copies log every rope that
// appears and whether it counts as "climbable" (what the facing lock looks for).
function TfcClimbRopeTick(plr)
{
    local me = TfcMe(), t = ::TfcNet.tick;
    if (!("climbrope" in ::TfcNet)) ::TfcNet.climbrope <- { seen = [], spot = null };
    local C = ::TfcNet.climbrope;
    if (t == 5) {
        foreach (m in ::TFC_MATS) { local a = Object.Named(m); if (a) try { Property.SetSimple(a, "CanAttach", true); } catch (e) { TfcQuiet(e, __WHERE__); } }
        local arch = Object.Named("ropearrow");
        if (me == 2 && arch) for (local i = 0; i < 4; i++) Container.Add(Object.Create(arch), plr, 0, 1);
        TfcSlog("climbrope: rope arrows stick in stone too" + ((me == 2) ? ", client has 4 (" + arch + ")" : ""));
    }
    if (t == 8 && me == 2) Object.Teleport(plr, Object.ObjectToWorld(plr, vector(8.0, 0, 0)), Object.Facing(plr));
    if (t == 9 && me == 1) {
        C.spot = Object.ObjectToWorld(plr, vector(15.0, 0, 0));   // 18 ft dropped the host out of the map (run crr1)
        Object.Teleport(plr, C.spot, vector(0, 0, Object.Facing(plr).z + 180.0));
        TfcSlog("climbrope: host at " + C.spot);
    }
    if (me == 1 && t > 10 && C.spot) {
        local av = TfcPartnerAvatar();
        if (av) { local a = Object.Position(av); Object.Teleport(plr, C.spot, vector(0, 0, atan2(a.y - C.spot.y, a.x - C.spot.x) * 57.29578)); }
    }
    if (t > 10 && t % 2 == 0) {
        local rope = Object.Named("RopeArrowRope"), clim = Object.Named("climbable");
        for (local o = 1; o < 8192 && rope; o++) {
            if (!Object.Exists(o) || !Object.InheritsFrom(o, rope) || C.seen.find(o) != null) continue;
            C.seen.append(o);
            TfcSlog(format("climbrope: rope %d (%s) at %s, climbable %s", o, Object.GetName(Object.Archetype(o)), Object.Position(o) + "", (clim && Object.InheritsFrom(o, clim)) + ""));
        }
    }
    // v36: while the client climbs, where its body is against the rope: does it go round the rope when the player turns?
    if (me == 2 && t > 10 && C.seen.len()) {
        local p = Object.Position(plr), best = 1e9, r = null;
        foreach (o in C.seen) if (Object.Exists(o)) { local q = Object.Position(o), d = (q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y); if (d < best) { best = d; r = q; } }
        local cl = 0;
        try { cl = Physics.GetClimbingObject(plr, object()); } catch (e) { TfcQuiet(e, __WHERE__); }
        if (r && best < 25.0) {
            local bear = atan2(r.y - p.y, r.x - p.x) * 57.29578 - Object.Facing(plr).z;
            while (bear > 180) bear -= 360; while (bear < -180) bear += 360;
            TfcSlog(format("climbrope: client %.2f ft from the rope across, heading %.0f, rope at %.0f deg off it; climbing %s",
                sqrt(best), Object.Facing(plr).z, bear, cl ? "yes" : "no"));
        }
    }
}

// test=usereal (v34): the HOST picks a lock, opens a door and takes something while the client watches its avatar,
// then the client swims while the host watches (coop_run `menu quiet usereal test=usereal`; the harness holds the keys).
// (Run ur1: the client's lockpick on a hosted door did nothing at all - its tool frob went to the host, which can't
// use the client's own lockpick; v35 TFC_LocalTool.) test=usepickc: the same with the CLIENT as the picker (the host
// watches); the swim is the same.
//   t8  both: the first locked door LP made pickable, its frob claim swapped for TfcMsgProbe (every message it gets is
//       logged); the host 2.6 ft from it facing it with a lockpick, the client 7 ft out and 2.5 ft to the side
//       ("usereal: phase 1": the harness holds the host's Use 5 s, lets go 0.6 s, holds it 5 s more)
//   t26 host: hand emptied ("phase 2": the harness clicks the host's Use on the door)
//   t30 host: a flash bomb made on the floor in front of it and taken ("phase 3")
//   t34 both into Bafford's cellar water (map 2 only), the client seen side on ("phase 4": the harness holds W)
//   t44 "usereal: done"
function TfcUseRealTick(plr)
{
    local me = TfcMe(), t = ::TfcNet.tick, P = (::TFC_TEST == "usepickc") ? 2 : 1;   // the picker
    if (!("usereal" in ::TfcNet)) ::TfcNet.usereal <- { LP = 0 };
    local U = ::TfcNet.usereal;
    local say = function(s) { TfcSlog("usereal: " + s); };
    local face = function(from, to) { return vector(0, 0, atan2(to.y - from.y, to.x - from.x) * 57.29578); };
    if (t == 8) {
        for (local i = 2; i < 12000 && !U.LP; i++)
            if (Object.Exists(i) && Object.InheritsFrom(i, "Door") && Property.Possessed(i, "Locked") && Property.Get(i, "Locked")) U.LP = i;
        if (!U.LP) { say("no locked door"); return; }
        local bits = 0;
        foreach (a in ["LockPickSM", "LockPickLG"]) try { bits = bits | Property.Get(Object.Named(a), "PickSrc", "PickBits").tointeger(); } catch (e) { TfcQuiet(e, __WHERE__); }
        if (!Property.Possessed(U.LP, "PickCfg")) Property.Add(U.LP, "PickCfg");
        // v35: one stage of 3 pins, as a mission's lock has (pc5: with 0 pins the knob's angle is NaN)
        Property.Set(U.LP, "PickCfg", "LockBits 1", bits); Property.Set(U.LP, "PickCfg", "Pins 1", 3); Property.Set(U.LP, "PickCfg", "TimePct 1", 0);
        foreach (n in [2, 3]) Property.Set(U.LP, "PickCfg", "LockBits " + n, 0);
        TfcSyncTrack("l", U.LP); TfcPickStates();   // v35: as for the mission's own pickable locks
        Object.RemoveMetaProperty(U.LP, "TFC_FrobClaim");
        Object.AddMetaProperty(U.LP, "TFC_MsgProbe");
        // the door's thin axis (its two sides), from the physics box
        local sz = vector(1, 4, 7);
        try { sz = Property.Get(U.LP, "PhysDims", "Size"); } catch (e) { TfcQuiet(e, __WHERE__); }
        local thin = (sz.x <= sz.y) ? vector(1, 0, 0) : vector(0, 1, 0), wide = (sz.x <= sz.y) ? vector(0, 1, 0) : vector(1, 0, 0);
        local c = Object.Position(U.LP), a = Object.ObjectToWorld(U.LP, thin) - c, w = Object.ObjectToWorld(U.LP, wide) - c;
        a.z = 0; w.z = 0; a = a / a.Length(); w = w / w.Length();
        if ((Object.Position(plr) - (c + a)).Length() > (Object.Position(plr) - (c - a)).Length()) a = a * -1.0;
        local cs = c + a * 3.4 + w * 0.6 + vector(0, 0, 0.5), hs = c + a * 7.0 + w * 2.5 + vector(0, 0, 0.5);   // a little above the door's middle: the player drops to the floor
        if (me == P) {
            Object.Teleport(plr, cs, face(cs, c));
            local pk = Object.Create(Object.Named("LockPickSM"));
            Container.Add(pk, plr, 0, 1);
            U.pick <- pk;
        } else Object.Teleport(plr, hs, face(hs, cs));
        say(format("door %d size %s, picker (%s) at %s, watcher at %s; PickCfg bits %d", U.LP, sz + "", P == 1 ? "host" : "client", cs + "", hs + "", bits));
    }
    if (t == 10 && me == P && ("pick" in U)) {
        DarkUI.InvSelect(U.pick);
        say("phase 1: lockpick in hand " + TfcAtHand() + ", local tool " + Object.HasMetaProperty(U.pick, "TFC_LocalTool"));
    }
    if (t == 10 && me != P) say("phase 1");
    if (t == 9 || t == 10) say("door has PickState " + Property.Possessed(U.LP, "PickState"));   // v35
    if (t == 25 || t == 29) say("after picking: door locked " + Property.Get(U.LP, "Locked") + " state " + Door.GetDoorState(U.LP));
    if (t == 26) { if (me == P) Debug.Command("clear_item"); say("phase 2"); }
    if (t == 30) {
        if (me == P) {
            local o = Object.Create(Object.Named("flashbomb"));
            Object.Teleport(o, Object.ObjectToWorld(plr, vector(2.0, 0, -2.6)), vector(0, 0, 0));
            Container.Add(o, plr, 0, 1);
        }
        say("phase 3");
    }
    if (t == 34) {
        if (TfcMapNumber() != 2) { say("phase 4: no water test outside Bafford (map " + TfcMapNumber() + ")"); return; }
        local cs = vector(60.0, -28.0, -51.5), hs = vector(60.0, -40.0, -51.5);   // both on water points (make_water_mist.py); ur1's host spot was outside the map
        if (me == 2) Object.Teleport(plr, cs, vector(0, 0, 0));
        else Object.Teleport(plr, hs, face(hs, cs + vector(4.0, 0, 0)));
        say("phase 4");
    }
    if (t >= 34 && t <= 43 && me == 2) say("client at " + Object.Position(plr));
    if (t == 44) say("done");
}

// test=usekeyc (v35): the client uses a key on a hosted door (coop_run `menu quiet usekeyc test=usekeyc`).
//   t8  both: a locked door LK and a key K that fits it (as test=autotool finds them); the client gets its own new key
//       with K's KeySrc (TfcMarkTools makes it a local tool) and stands 3.4 ft from LK facing it; the host watches
//   t10 client: key in hand ("keytest: phase 1": the harness clicks Use)
//   t14 both: LK locked? ("keytest: after key")   t15 client: hand emptied ("phase 2": the harness clicks Use: open)
//   t19 both: LK open? ("keytest: after open")    t21 "keytest: done"
function TfcKeyTestTick(plr)
{
    local me = TfcMe(), t = ::TfcNet.tick, P = (::TFC_TEST == "usekeyh") ? 1 : 2;   // the key user (usekeyh: the host, as a control)
    if (!("keytest" in ::TfcNet)) ::TfcNet.keytest <- { LK = 0, K = 0, mine = 0 };
    local U = ::TfcNet.keytest;
    local say = function(s) { TfcSlog("keytest: " + s); };
    local face = function(from, to) { return vector(0, 0, atan2(to.y - from.y, to.x - from.x) * 57.29578); };
    local doorS = function() { return U.LK ? format("door %d locked %s state %d", U.LK, Property.Get(U.LK, "Locked") + "", Door.GetDoorState(U.LK)) : "no door"; };
    if (t == 8) {
        local doors = [];
        for (local i = 2; i < 12000; i++)
            if (Object.Exists(i) && Object.InheritsFrom(i, "Door") && Property.Possessed(i, "Locked") && Property.Get(i, "Locked")) doors.append(i);
        for (local i = 2; i < 12000 && !U.K; i++) {
            if (!Object.Exists(i) || !Property.Possessed(i, "KeySrc") || Object.InheritsFrom(i, "Creature")) continue;
            foreach (d in doors) if (Key.TryToUseKey(i, d, eKeyUse.kKeyUseCheck)) { U.K = i; U.LK = d; break; }
        }
        if (!U.LK) { say("no key that fits a locked door"); return; }
        local sz = vector(1, 4, 7);
        try { sz = Property.Get(U.LK, "PhysDims", "Size"); } catch (e) { TfcQuiet(e, __WHERE__); }
        local thin = (sz.x <= sz.y) ? vector(1, 0, 0) : vector(0, 1, 0), wide = (sz.x <= sz.y) ? vector(0, 1, 0) : vector(1, 0, 0);
        local c = Object.Position(U.LK), a = Object.ObjectToWorld(U.LK, thin) - c, w = Object.ObjectToWorld(U.LK, wide) - c;
        a.z = 0; w.z = 0; a = a / a.Length(); w = w / w.Length();
        if ((Object.Position(plr) - (c + a)).Length() > (Object.Position(plr) - (c - a)).Length()) a = a * -1.0;
        local cs = c + a * 3.4 + vector(0, 0, 0.5), hs = c + a * 7.0 + w * 2.5 + vector(0, 0, 0.5);
        if (me == P) {
            Object.Teleport(plr, cs, face(cs, c));
            U.mine = Object.Create(Object.Archetype(U.K));
            Property.CopyFrom(U.mine, "KeySrc", U.K);
            Container.Add(U.mine, plr, 0, 1);
            Object.AddMetaProperty(U.mine, "TFC_MsgProbe");   // every message the key gets, logged
        } else Object.Teleport(plr, hs, face(hs, cs));
        say(format("key %d (%s) fits %s; hosted door %s", U.K, Object.GetName(Object.Archetype(U.K)), doorS(), Object.HasMetaProperty(U.LK, "TFC_FrobClaim") + ""));
    }
    if (t == 10 && me == P && U.mine) {
        DarkUI.InvSelect(U.mine);
        say("phase 1: key in hand " + TfcAtHand() + ", fits " + Key.TryToUseKey(U.mine, U.LK, eKeyUse.kKeyUseCheck) + ", local tool " + Object.HasMetaProperty(U.mine, "TFC_LocalTool"));
    }
    if (t == 14) say("after key: " + doorS());
    if (t == 15) { if (me == P) Debug.Command("clear_item"); say("phase 2"); }
    if (t == 19) say("after open: " + doorS());
    if (t == 21) say("done");
}

// test=roperun (v36): the client climbs a rope made in the street (PlacedRope, 30 ft of rope physics hanging from
// where it is made) while the host watches from the side (coop_run `menu quiet roperun test=roperun`).
//   t8  both: the rope 11 ft ahead of the client's start, its top 14 ft up; the client 3 ft short of it facing it; the
//       host 10 ft to the side, facing the rope ("roperun: phase 1": the harness walks the client in, looks up, climbs)
//   from t9, every second (client): where it is against the rope (distance across the ground, bearing to the rope
//   against its own heading) - does the body go round the rope when the player turns?
//   t40 "roperun: done"
function TfcRopeRunTick(plr)
{
    local me = TfcMe(), t = ::TfcNet.tick;
    if (!("roperun" in ::TfcNet)) ::TfcNet.roperun <- { rope = 0, at = null };
    local U = ::TfcNet.roperun;
    local say = function(s) { TfcSlog("roperun: " + s); };
    if (t == 8) {
        local h = Object.Facing(plr).z, start = Object.Position(plr);
        U.at = Object.ObjectToWorld(plr, vector(11.0, 0, 14.0));
        U.rope = Object.Create(Object.Named("PlacedRope"));
        Object.Teleport(U.rope, U.at, vector(0, 0, 0));
        local cs = Object.ObjectToWorld(plr, vector(8.0, 0, 0)), hs = Object.ObjectToWorld(plr, vector(11.0, -10.0, 0));
        if (me == 2) Object.Teleport(plr, cs, vector(0, 0, h));
        else Object.Teleport(plr, hs, vector(0, 0, h + 90.0));
        say(format("phase 1: rope %d at %s (climbable %s)", U.rope, U.at + "", Object.InheritsFrom(U.rope, "climbable") + ""));
    }
    if (me == 2 && U.rope && t >= 9 && t < 40) {
        local p = Object.Position(plr), r = Object.Position(U.rope), dx = r.x - p.x, dy = r.y - p.y;
        local bear = atan2(dy, dx) * 57.29578 - Object.Facing(plr).z, vh = -Camera.GetFacing().z;
        while (bear > 180) bear -= 360; while (bear < -180) bear += 360;
        say(format("client %.2f ft from the rope across, %.1f ft up its top; rope at %.0f deg off our heading; climbing %d",
            sqrt(dx * dx + dy * dy), r.z - p.z, bear, Physics.GetClimbingObject(plr, object()) ? 1 : 0));
    }
    if (t == 40) say("done");
}

// test=bannershot (GitHub banner, make_banner.py): pictures of the client's thief from the host's fixed camera, for a
// composite with two thieves. The host stays at the start looking down the street (the Mods-menu picture's view),
// name tag and arrow off.
//   t9  client behind the host's camera: "bannershot: plate" (the empty street)
//   t13 client: hooded thief in midnight blue, 6 ft ahead and 2 ft to the left, facing the camera, a little turned:
//       "bannershot: B" (the harness draws the sword: the ready stance)
//   t21 client: Garrett, 11 ft ahead and 2.5 ft to the right, facing down the street at a guard and drawing the bow:
//       "bannershot: A". The guard: on the host, a stand-in (TFC_BodyStandIn, the City watch's model, no AI) 17 ft
//       down the street (run bn5: 24 ft is inside the house at the end), facing the camera, posed running
//       (tfcoop_pose), a sword in his right hand
// (Runs bn2, bn3: the client died on the teleport to B. The plate spot 4 ft behind the start is off the floor; falling
// there for 4 s and keeping the speed through the teleport killed it on landing. Now 1 ft behind the camera, and every
// teleport stops the player.)
//   t30 "bannershot: done"
// Down the street from the host's start (hp, heading hh): rays every 2 deg over the right half of the view, 40 ft at
// eye height; the longest clear ones are the street. The guard's spot: one step in from the band's left edge (the
// middle of the street on screen; run bn12: the band's middle put him behind Garrett), 4 ft short of what the ray hit
// (24 ft at most), on the floor there. A free creature's origin sits higher than a player's: 1.4 ft up (bn11/bn12:
// at the player's height he was in the ground to the knees).
function TfcBannerStreet(hp, hh)
{
    local eye = hp + vector(0, 0, 1.0), hit = vector(), ds = [], best = 0.0;
    for (local a = -40; a <= 0; a += 2) {
        local r = (hh + a) / 57.29578, to = eye + vector(cos(r) * 40.0, sin(r) * 40.0, 0), d = 40.0;
        if (Engine.PortalRaycast(eye, to, hit)) d = (hit - eye).Length();
        ds.append([a, d]); if (d > best) best = d;
    }
    local top = []; foreach (x in ds) if (x[1] >= best - 1.0) top.append(x[0]);
    local ang = top[top.len() > 1 ? top.len() - 2 : 0], dist = best - 4.0;
    if (dist > 24.0) dist = 24.0;
    local r = (hh + ang) / 57.29578, spot = eye + vector(cos(r) * dist, sin(r) * dist, 0);
    local floorAt = function(p) { return Engine.PortalRaycast(p, p - vector(0, 0, 12.0), hit) ? hit.z : null; };
    local f0 = floorAt(eye), f1 = floorAt(spot);
    spot.z = ((f0 != null && f1 != null) ? f1 + (hp.z - f0) : hp.z) + 1.4;
    return { p = spot, ang = ang, free = best, rays = ds };
}

function TfcBannerTick(plr)
{
    local me = TfcMe(), t = ::TfcNet.tick;
    if (!("banner" in ::TfcNet)) ::TfcNet.banner <- { p = null, h = 0.0 };
    local U = ::TfcNet.banner;
    local say = function(s) { TfcSlog("bannershot: " + s); };
    local put = function(pos, h) { Object.Teleport(plr, pos, vector(0, 0, h)); Physics.SetVelocity(plr, vector(0, 0, 0)); };
    local at = function(fwd, left) {
        local r = U.h / 57.29578;
        return U.p + vector(cos(r) * fwd - sin(r) * left, sin(r) * fwd + cos(r) * left, 0);
    };
    // Garrett on the right, the guard in the middle of the street running at him, Garrett facing him down the street.
    // The two machines start at different spots (bn10: spots from each one's own start didn't line up), so the guard's
    // spot is from the HOST's start (hat: the client takes it from the host's avatar at t8); Garrett's and the hooded
    // thief's stay client-relative (those spots are known to be clear).
    local garP = U.p ? at(10.0, -3.2) : null, grdP = ("street" in U) ? U.street.p : null;
    local toward = function(from, to) { return atan2(to.y - from.y, to.x - from.x) * 57.29578; };
    if (t == 8) {
        U.p = Object.Position(plr); U.h = Object.Facing(plr).z;
        local hav = (me == 2) ? TfcPartnerAvatar() : 0;
        U.hp <- hav ? Object.Position(hav) : U.p; U.hh <- hav ? Object.Facing(hav).z : U.h;
        say(format("start %s heading %.0f; host's start %s heading %.0f", U.p + "", U.h, U.hp + "", U.hh));
        U.street <- TfcBannerStreet(U.hp, U.hh);
        garP = at(10.0, -3.2); grdP = U.street.p;
        local rs = ""; foreach (x in U.street.rays) rs += format(" %d:%.0f", x[0], x[1]);
        say(format("street: %d deg off the view, %.0f ft clear; guard at %s; rays%s", U.street.ang, U.street.free, grdP + "", rs));
        if (me == 1) { ::TfcHud.marker = "none"; Object.Teleport(plr, at(0.0, 0.0), vector(0, 0, U.h)); }
    }
    if (me == 1 && t == 20) {   // the guard, before Garrett's pictures
        local g = TfcTempMake(Object.Named("TFC_BodyStandIn"));
        Object.Teleport(g, grdP, vector(0, 0, toward(grdP, garP)));   // with his physics: on the floor (bn7:
        // without it, as the carried-body stand-in has, he fell through the street)
        Debug.Command("tfcoop_pose", g + " locomote, locourgent, withsword");
        local w = TfcTempMake(Object.Named("Marker"));
        Property.SetSimple(w, "ModelName", "swordsbr"); Property.SetSimple(w, "RenderType", 0);
        LinkTools.LinkSetData(Link.Create("CreatureAttachment", g, w), "Joint", 10);
        say("guard " + g + " at " + Object.Position(g));
        U.guard <- g;
    }
    if (me == 1 && t > 20 && t < 27 && ("guard" in U) && Object.Exists(U.guard)) {
        Debug.Command("tfcoop_pose", U.guard + " locomote, locourgent, withsword");   // again each second: caught mid-run
        local gp = Object.Position(U.guard);
        if (fabs(gp.z - grdP.z) > 3.0 || (gp - grdP).Length() > 4.0) { Object.Teleport(U.guard, grdP, vector(0, 0, toward(grdP, garP))); Physics.SetVelocity(U.guard, vector(0, 0, 0)); }
        say(format("guard at %s, model %s, render %s", Object.Position(U.guard) + "", Property.Get(U.guard, "ModelName") + "", Property.Get(U.guard, "RenderType") + ""));
    }
    if (me != 2) { if (t == 9 || t == 13 || t == 21 || t == 30) say(t == 9 ? "plate" : t == 13 ? "B" : t == 21 ? "A" : "done"); return; }
    if (t == 9) { put(at(-1.0, 0.0), U.h); say("plate"); }
    if (t == 13) {
        ::TfcAv.skin = "thief"; ::TfcAv.colour = "blue";
        put(at(6.0, 2.0), U.h + 180.0 - 25.0);
        say("B");
    }
    if (t == 21) {
        ::TfcAv.skin = "garrett"; ::TfcAv.colour = "original";
        put(garP, toward(garP, grdP));   // facing the guard down the street
        say("A");
    }
    if (t == 30) say("done");
}

function TfcAvAnimTick(plr)
{
    local me = TfcMe(), t = ::TfcNet.tick;
    if (!("avanim" in ::TfcNet)) {
        ::TfcNet.avanim <- { start = null, h = 0.0, ph = 0, made = [] };
        if (::TFC_TEST == "skins") {
            ::TfcHud.marker = "none";   // clean pictures (make_skins.py previews)
            ::TFC_AVANIM = [["swing", "the client swings its sword"]];
            foreach (k, sk in ::TFC_SKINS) ::TFC_AVANIM.append(["skinsw", k + ""]);
            foreach (k, sk in ::TFC_SKINS) ::TFC_AVANIM.append(["skinbw", k + ""]);
        }
        if (::TFC_TEST == "carryfit")   // which way the attachment offset axes point (abdomen joint)
        {
            ::TFC_AVANIM = [["swing", "-"], ["standin", "-"], ["carry", "3"]];
            foreach (xf in ["-0.45 0 1.6 90 0 180", "-0.45 0 1.6 90 0 0", "0 -0.55 1.5 0 0 180", "0 -0.55 1.5 0 -12 180"])
                foreach (v in ["front", "side", "back"]) ::TFC_AVANIM.append(["xfview", v + " " + xf]);
        }
        if (::TFC_TEST == "carrypose")   // a plain creature stand-in posed with the real body's knockout motion
            ::TFC_AVANIM = [["swing", "-"], ["kogod", "-"], ["standin2", "-"], ["pose", "crumple, knockout, withsword"], ["carry", "3"],
                            ["xfview", "front -0.45 0 1.6 90 0 180"], ["xfview", "side -0.45 0 1.6 90 0 180"], ["xfview", "back -0.45 0 1.6 90 0 180"]];
        if (::TFC_TEST == "probe17")   // combat walks, texture swaps, carry poses (one batch)
            ::TFC_AVANIM = [["swing", "-"], ["model", "expgarsw"],
                            ["tags", "hold locomote, meleecombat, withsword"], ["tags", "hold locomote, meleecombat, locourgent, withsword"],
                            ["tags", "hold locomote, meleecombat, direction 1, withsword"],
                            ["model", "expgarb"], ["tags", "hold locomote, rangedcombat, withbow"], ["tags", "hold locomote, withbow"],
                            ["model", "expgarsw"], ["meshtexarch", "TFC_MT1"], ["meshtexarch", "TFC_MT2"], ["meshtexarch", "TFC_MT3"],
                            ["model", "tcrep"], ["otxt", "TC-gsbthie"], ["otxt", "mesh/txt16/TC-gsbthie"],
                            ["model", "expgarsw"], ["kogod", "-"], ["standin2", "-"], ["pose", "crumple, die, withsword"], ["carry", "3"],
                            ["xfview", "front -0.45 0 1.6 90 0 180"], ["xfview", "side -0.45 0 1.6 90 0 180"],
                            ["carry", "6"], ["xf", "0 0 0 90 0 180"], ["xf", "0 0 0.3 0 0 180"]];
        if (::TFC_TEST == "probe17b")   // hiding the mesh's sword, runtime texture swaps, a blackjack in the hand
            ::TFC_AVANIM = [["swing", "-"], ["model", "tcns1"], ["model", "tcns2"],
                            ["model", "tcrep2"], ["otxtn", "0 mesh/txt16/ND-thief"], ["otxtn", "1 mesh/txt16/ND-plsword"],
                            ["otxtn", "1 mesh/txt16/TFC_none"], ["otxtn", "1 mesh/txt16/TFC_clear"], ["otxtn", "0 mesh/txt16/TC-gsrthie"],
                            ["model", "tcns1"], ["view", "front 4"], ["attach", "blacjack 10"], ["attachw", "blacjack 10"],
                            ["xf", "0 0 0 0 90 0"], ["xf", "0 0 0 0 -90 0"], ["xf", "0 0 0 90 0 0"], ["xf", "0.3 0 0 0 0 0"], ["xf", "0 0 -0.3 0 0 0"],
                            ["view", "side 4"], ["xf", "0 0 0 0 0 0"], ["xf", "0 0 0 0 90 0"]];
        if (::TFC_TEST == "probe17c")   // unarmed by texture, a lit blackjack in the hand (also swinging), a sword at the hip
            ::TFC_AVANIM = [["swing", "-"], ["model", "tcrep2"], ["otxtn", "0 mesh/txt16/ND-thief"], ["otxtn", "1 mesh/txt16/TFC_none"],
                            ["view", "front 6"], ["attach", "blacjack 10"], ["view", "side 6"], ["tags", "once meleecombat, attack, specialattack, withsword"],
                            ["xf", "0 0 0 0 180 0"], ["tags", "once meleecombat, attack, specialattack, withsword"], ["view", "front 6"],
                            ["tags", "once meleecombat, attack, specialattack, withsword"],
                            ["view", "left 6"], ["attach", "swordsbr 13"], ["xf", "0 0 0 0 90 0"], ["xf", "0 0 0 0 -90 0"], ["xf", "0 0 0 90 0 0"],
                            ["xf", "0 0 0 -90 0 0"], ["view", "back 6"], ["xf", "0 0 0 0 0 0"]];
        if (::TFC_TEST == "probe18")   // waist sword, the Hammerite's bow, a DXT1 texture, sounds at the avatar, the flinch
            ::TFC_AVANIM = [["swing", "-"], ["look", "garrett none"], ["view", "left 6"], ["attach", "swordsbr 4"],
                            ["xf", "0 0 0 0 90 0"], ["xf", "0 0 0 0 -90 0"], ["xf", "0 0 0 90 0 0"], ["xf", "0 0 0 -90 0 0"],
                            ["view", "front 6"], ["xf", "0 0 0 0 0 0"],
                            ["look", "hammer none"], ["attach", "bow 9"], ["tags", "hold rangedcombat, withbow"],
                            ["xf", "0 0 0 0 90 0"], ["xf", "0 0 0 0 -90 0"], ["xf", "0 0 0 90 0 0"], ["xf", "0 0 0 -90 0 0"], ["xf", "0 0 0 0 0 90"],
                            ["view", "side 6"], ["xf", "0 0 0 0 0 0"],
                            ["look", "garrett none"], ["otxtn", "0 mesh/txt16/TC-ddstest"], ["sound", "sword_swing_M"], ["sound", "bjack_swing"],
                            ["tags", "once receivewound, withsword"]];
        if (::TFC_TEST == "probe18b")   // the waist sword slanted, the Hammerite drawing the attached bow
            ::TFC_AVANIM = [["swing", "-"], ["look", "garrett none"], ["view", "left 6"], ["attach", "swordsbr 4"],
                            ["xf", "0 0.3 0 0 -60 0"], ["xf", "0.15 0.35 -0.1 0 -60 0"], ["xf", "0.1 0.35 0 0 -45 0"],
                            ["view", "front 6"], ["view", "back 6"], ["view", "side 6"],
                            ["look", "hammer none"], ["view", "front 6"], ["attach", "bow 9"], ["tags", "hold rangedcombat, withbow"], ["view", "side 6"],
                            ["tags", "off"], ["view", "front 6"]];
        if (::TFC_TEST == "carryshow")   // the real thing: the client picks a body up, the host looks from three sides
            ::TFC_AVANIM = [["swing", "-"], ["bodyprep", "-"], ["clientfrob", "-"], ["view", "front"], ["view", "side"], ["view", "back"],
                            ["clientdrop", "-"], ["view", "front"]];
        if (::TFC_TEST == "carrybow")   // v31: the client carries a body (still, walking), then its bow (at rest, walking,
            // drawn, aimed level / up / down); the harness (coop_run carrybow) walks, draws and looks with the client
            ::TFC_AVANIM = [["swing", "-"], ["bodyprep", "-"], ["clientfrob", "-"], ["view", "front"], ["view", "side"],
                            ["wait", "-"], ["wait", "-"], ["view", "front"], ["view", "back"],
                            ["view", "side 9"], ["view", "front"], ["view", "side 9"], ["clientdrop", "-"],
                            ["view", "front"], ["view", "side"], ["view", "side 9"], ["view", "side 8"], ["wait", "-"], ["wait", "-"], ["wait", "-"]];
        if (::TFC_TEST == "carryhead")   // v31: the carried body's head jiggles (the user, runs cb1-cb4): picture bursts
            ::TFC_AVANIM = [["swing", "-"], ["bodyprep", "-"], ["clientfrob", "-"], ["view", "back 5"], ["wait", "-"],
                            ["view", "side 5"], ["wait", "-"], ["view", "front 5"], ["clientdrop", "-"]];
        if (::TFC_TEST == "climbpose")   // v30: the climbing motions on the partner's avatar (side and front)
            ::TFC_AVANIM = [["swing", "-"], ["view", "side 6"], ["tags", "hold crumple, die, withsword"], ["tags", "hold tfcclimb"],
                            ["view", "front 6"], ["tags", "hold tfcclimb"], ["view", "side 6"], ["tags", "hold tfchang"],
                            ["view", "front 6"], ["tags", "hold tfchang"]];
        if (::TFC_TEST == "usepose")   // v34: the lockpick, reach and swim motions on the partner's avatar (side, then front)
            ::TFC_AVANIM = [["swing", "-"], ["view", "side 6"], ["tags", "hold tfcpick"], ["tags", "hold tfcpickl"], ["tags", "once tfcreach"],
                            ["tags", "once tfcreachl"], ["tags", "hold tfctread"], ["tags", "hold tfcswim"],
                            ["view", "front 6"], ["tags", "hold tfcpick"], ["tags", "hold tfcpickl"], ["tags", "hold tfctread"], ["tags", "hold tfcswim"]];
        if (::TFC_TEST == "carrylook")   // how a carried body could look on the partner's avatar
            ::TFC_AVANIM = [["swing", "-"], ["standin", "-"], ["carry", "6"], ["carry", "2"], ["carry", "3"], ["carry", "5"]];
        if (::TFC_TEST == "swings") {   // the harness swings the client's weapons; the host's view is photographed
            ::TFC_AVANIM = [];
            if (me == 2) { ::TfcAv.skin = "garrett"; ::TfcAv.colour = "blue"; }
        }
    }
    local A = ::TfcNet.avanim;
    if (t == 8) {
        A.start = Object.Position(plr); A.h = Object.Facing(plr).z;
        if (me == 2) {
            Object.Teleport(plr, Object.ObjectToWorld(plr, vector(8.0, 0, 0)), Object.Facing(plr));
            TfcAvAnimSay("client stepped 8 ft ahead to " + Object.Position(plr) + " heading " + A.h);
            A.spot <- Object.Position(plr);
        }
    }
    if (me == 2 && ::TFC_TEST == "swings" && t == 42) {
        if ("spot" in A) Object.Teleport(plr, A.spot, vector(0, 0, A.h));   // back in front of the host after the sidestep
        ::TfcAv.skin = "hammer"; ::TfcAv.colour = "green"; TfcSlog("swings: client is a green Hammerite");
    }
    if (me == 2 && ::TFC_TEST == "swings" && t == 52) { Damage.Damage(plr, 0, 1, 0); TfcSlog("swings: client hurt"); }
    if (me != 1) return;
    if (t == 9) {
        if (::TFC_TEST == "carryfit") {   // three-quarter view: ahead and to the side, looking at the client
            local cp = Object.ObjectToWorld(plr, vector(8.0, 0, 0)), hp = Object.ObjectToWorld(plr, vector(13.0, -5.0, 0));
            Object.Teleport(plr, hp, vector(0, 0, atan2(cp.y - hp.y, cp.x - hp.x) * 57.29578));
        } else   // the host: 15 ft ahead, turned round (the client 7 ft in front, facing us)
            Object.Teleport(plr, Object.ObjectToWorld(plr, vector(15.0, 0, 0)), vector(0, 0, A.h + 180.0));
        local av = TfcPartnerAvatar();
        TfcAvAnimSay("host at " + Object.Position(plr) + ", client avatar " + av + (av ? " at " + Object.Position(av) + " model " + Property.Get(av, "ModelName") : ""));
        TfcAvAnimSay("Puppet service " + ("Puppet" in getroottable()));
    }
    if (t < 12 || (t - 12) % 3 != 0) return;
    local i = (t - 12) / 3;
    local av = TfcPartnerAvatar();
    if (i >= ::TFC_AVANIM.len() || !av) {
        // an empty list (test=swings: the real game drives the avatar) must not cut off the ready stance (v19)
        if (i == ::TFC_AVANIM.len()) { if (i > 0) TfcTestAvTags("off"); TfcAvAnimSay("done"); }
        return;
    }
    local kind = ::TFC_AVANIM[i][0], arg = ::TFC_AVANIM[i][1], res = "";
    if (kind == "skinsw" || kind == "skinbw") {   // test=skins: the gallery
        local sk = ::TFC_SKINS[arg.tointeger()], bow = kind == "skinbw";
        TfcTestAvTags("off");
        TfcAvLook(TfcPartnerPeer(), sk, bow ? "bow" : "sword");
        TfcAvHeld(TfcPartnerPeer(), "bow", (bow && sk[3] == sk[2]) ? "bow" : "", 9, "");   // the Hammerite draws the attached bow
        if (bow) TfcTestAvTags("once rangedcombat, withbow");
        TfcAvAnimSay(format("phase %d %s %s (%s) model %s", i + 1, kind, sk[0], sk[1], bow ? sk[3] : sk[2]));
        return;
    }
    if (kind != "tags" && kind != "swing" && ["carrybow", "carryhead"].find(::TFC_TEST) == null) TfcTestAvTags("off");   // carrybow: the game drives the avatar
    if (kind == "kogod") {   // knock out the guard nearest the avatar (the real one), note his motion as he falls
        local best = TfcTestNearest(Object.Position(av))[0];
        ActReact.Stimulate(best, Object.Named("Knockout"), 10.0, 0);
        A.koGuard <- best;
        local gm = "?"; try { gm = Puppet.GetMotion() + ""; } catch (e) { gm = "error " + e; }
        res = "guard " + best + " knocked out, GetMotion() " + gm;
    } else if (kind == "standin2") {
        local g = A.koGuard, m = arg;
        local o = Object.BeginCreate(Object.Named("TFC_BodyStandIn"));
        Property.SetSimple(o, "NetworkCategory", 0);
        Object.EndCreate(o);
        Property.SetSimple(o, "ModelName", Property.Get(g, "ModelName"));
        Object.Teleport(o, Object.ObjectToWorld(av, vector(0, 4.0, 0)), vector(0, 0, 0));
        local ok = (m != "-") ? Puppet.PlayMotion(o, m) : "-";
        A.standin <- o;
        res = "stand-in " + o + " model " + Property.Get(g, "ModelName") + ", guard motion '" + m + "', PlayMotion " + ok + ", local " + Networking.LocalOnly(o) + ", physics " + Physics.HasPhysics(o);
    } else if (kind == "meshtexarch") {
        Property.CopyFrom(av, "MeshTex", Object.Named(arg));
        res = "MeshTex from " + arg + ": " + Property.Get(av, "MeshTex", "texture in model") + " -> " + Property.Get(av, "MeshTex", "replace with");
    } else if (kind == "look") {
        local w = split(arg, " ");
        foreach (m in A.made) if (Object.Exists(m)) Object.Destroy(m);
        A.made = [];
        TfcPartnerPeer().applied = "";
        res = TfcAvLook(TfcPartnerPeer(), TfcSkinRow(w[0]), w[1]);
    } else if (kind == "sound") {
        local ok = "?";
        try { ok = Sound.PlaySchemaAtObject(av, Object.Named(arg), av) + ""; } catch (e) { ok = "error " + e; }
        res = "schema " + arg + " (" + Object.Named(arg) + ") -> " + ok;
    } else if (kind == "otxtn") {
        local sp = arg.find(" "), pn = "OTxtRepr" + arg.slice(0, sp);
        Property.SetSimple(av, pn, arg.slice(sp + 1));
        res = pn + " set to " + arg.slice(sp + 1);
    } else if (kind == "otxt") {
        Property.SetSimple(av, "OTxtRepr0", arg);
        res = "OTxtRepr0 " + Property.Possessed(av, "OTxtRepr0") + " '" + Property.Get(av, "OTxtRepr0") + "'";
    } else if (kind == "pose") {
        Debug.Command("tfcoop_pose", A.standin + " " + arg);
        res = "stand-in " + A.standin;
    } else if (kind == "puppet2") {
        res = "PlayMotion " + arg + " -> " + Puppet.PlayMotion(A.standin, arg);
    } else if (kind == "standin") {   // a local copy of the nearest guard, knocked out, lying beside the avatar
        local best = TfcTestNearest(Object.Position(av))[0];
        if (!best) { TfcAvAnimSay("phase " + (i + 1) + " standin: no guard"); return; }
        local o = Object.BeginCreate(Object.Archetype(best));
        try { Property.SetSimple(o, "NetworkCategory", 0); } catch (e) { res += "(netcat " + e + ") "; }
        Object.EndCreate(o);
        Object.Teleport(o, Object.ObjectToWorld(av, vector(0, 4.0, 0)), vector(0, 0, 0));
        ActReact.Stimulate(o, Object.Named("Knockout"), 10.0, 0);
        try { Property.Set(o, "ExtraLight", "Amount (-1..1)", 0.5); Property.Set(o, "ExtraLight", "Additive?", true); } catch (e) { TfcQuiet(e, __WHERE__); }
        A.standin <- o;
        res = "standin " + o + " (" + Object.GetName(Object.Archetype(o)) + ") local " + Networking.LocalOnly(o);
    } else if (kind == "bodyprep") {   // the nearest guard, knocked out, lying 3 ft in front of the client's avatar
        local best = TfcTestNearest(Object.Position(av))[0];
        ActReact.Stimulate(best, Object.Named("Knockout"), 10.0, 0);
        Object.Teleport(best, Object.ObjectToWorld(av, vector(3.0, 0, 0)), vector(0, 0, 0));
        A.body <- best;
        res = "guard " + best;
    } else if (kind == "clientfrob" || kind == "clientdrop") {
        Networking.Broadcast(plr, "TfcTestCarry", false, (kind == "clientfrob") ? A.body + "" : "drop");
        res = "asked the client";
    } else if (kind == "view") {
        local h = Object.Facing(av).z * 0.01745329, fx = cos(h), fy = sin(h);
        local w = split(arg, " "), dist = (w.len() > 1) ? w[1].tofloat() : 7.0;
        local c = Object.Position(av), d = (w[0] == "front") ? vector(fx, fy, 0) : (w[0] == "side") ? vector(fy, -fx, 0) : (w[0] == "left") ? vector(-fy, fx, 0) : vector(-fx, -fy, 0);
        local hp = c + d * dist;
        Object.Teleport(plr, hp, vector(0, 0, atan2(c.y - hp.y, c.x - hp.x) * 57.29578));
        res = arg + " view";
    } else if (kind == "xfview") {   // host moves to look at the client's avatar from the front / its right side / behind
        local sp = arg.find(" "), view = arg.slice(0, sp), xf = arg.slice(sp + 1);
        local h = Object.Facing(av).z * 0.01745329, fx = cos(h), fy = sin(h), lx = -fy, ly = fx;
        local c = Object.Position(av), d = (view == "front") ? vector(fx, fy, 0) : (view == "side") ? vector(-lx, -ly, 0) : vector(-fx, -fy, 0);
        local hp = c + d * 7.0;
        Object.Teleport(plr, hp, vector(0, 0, atan2(c.y - hp.y, c.x - hp.x) * 57.29578));
        Debug.Command("tfcoop_attachxf", A.carryLink + " " + xf);
        res = view + " view";
    } else if (kind == "cpose") {   // the partner's carried body posed and placed another way: "<motion>|<attachxf>"
        local w = split(arg, "|"), T = TfcPartnerPeer();
        ::TFC_CARRY_POSE = w[0]; ::TFC_CARRY_XF = w[1];
        Debug.Command("tfcoop_pose", T.standin + " " + w[0]);
        try { Physics.DeregisterModel(T.standin); } catch (e) { TfcQuiet(e, __WHERE__); }
        Debug.Command("tfcoop_attachxf", T.carryLink + " " + w[1]);
        res = "stand-in " + T.standin + " link " + T.carryLink;
    } else if (kind == "cxf") {   // the partner's carried body (TfcAvCarryAttach's link) placed another way
        Debug.Command("tfcoop_attachxf", TfcPartnerPeer().carryLink + " " + arg);
        res = "carry link " + TfcPartnerPeer().carryLink;
    } else if (kind == "xf") {
        Debug.Command("tfcoop_attachxf", A.carryLink + " " + arg);
        res = "link " + A.carryLink;
    } else if (kind == "carry") {
        local o = ("standin" in A) ? A.standin : 0;
        if (!o) { TfcAvAnimSay("phase " + (i + 1) + " carry: no standin"); return; }
        if ("carryLink" in A && A.carryLink) try { Link.Destroy(A.carryLink); } catch (e) { TfcQuiet(e, __WHERE__); }
        try { Physics.DeregisterModel(o); res += "physics off; "; } catch (e) { res += "(physics " + e + ") "; }
        local l = Link.Create("CreatureAttachment", av, o);
        LinkTools.LinkSetData(l, "Joint", arg.tointeger());
        A.carryLink <- l;
        res += "attached at joint " + LinkTools.LinkGetData(l, "Joint") + ", AI_Mode " + Property.Get(o, "AI_Mode");
    }
    try {
        if (kind == "tags") TfcTestAvTags(arg);
        else if (kind == "puppet") res = "PlayMotion -> " + Puppet.PlayMotion(av, arg);
        else if (kind == "meshtex" && arg == "copy") {
            Property.CopyFrom(av, "MeshTex", Object.Named("TFC_MeshTexTest"));
            res = "copied: possessed " + Property.Possessed(av, "MeshTex") + " " + Property.Get(av, "MeshTex", "texture in model") + " -> " + Property.Get(av, "MeshTex", "replace with");
        } else if (kind == "meshtex") {
            local w = split(arg, " ");
            try { Property.Add(av, "MeshTex"); } catch (e) { res += "(add: " + e + ") "; }
            res += "possessed " + Property.Possessed(av, "MeshTex") + " ";
            Property.Set(av, "MeshTex", "texture in model", w[0]);
            Property.Set(av, "MeshTex", "replace with", w[1]);
            res += "MeshTex now " + Property.Get(av, "MeshTex", "texture in model") + " -> " + Property.Get(av, "MeshTex", "replace with");
        } else if (kind == "actortags") {
            try { Property.SetSimple(av, "MotActorTagList", arg); } catch (e) { res += "(set: " + e + ") "; }
            res += "possessed " + Property.Possessed(av, "MotActorTagList") + " value " + Property.Get(av, "MotActorTagList");
            TfcTestAvTags("once meleecombat, attack, direction 0");
        } else if (kind == "attach" || kind == "attachw") {
            foreach (m in A.made) if (Object.Exists(m)) Object.Destroy(m);
            A.made = [];
            local sp = arg.find(" "), model = arg.slice(0, sp), joint = arg.slice(sp + 1);
            local o = Object.BeginCreate(Object.Named("Marker"));
            Property.SetSimple(o, "NetworkCategory", 0);
            Object.EndCreate(o);
            A.made.append(o);
            Property.SetSimple(o, "ModelName", model);
            try { Property.SetSimple(o, "RenderType", 0); } catch (e) { res += "(RenderType: " + e + ") "; }
            try { Property.Set(o, "ExtraLight", "Amount (-1..1)", 0.5); Property.Set(o, "ExtraLight", "Additive?", true); } catch (e) { TfcQuiet(e, __WHERE__); }
            local l = Link.Create("CreatureAttachment", av, o);
            try { LinkTools.LinkSetData(l, "Joint", joint.tointeger()); } catch (e) { res += "(joint: " + e + ") "; }
            if (kind == "attachw") try { LinkTools.LinkSetData(l, "Is Weapon?", true); res += "weapon " + LinkTools.LinkGetData(l, "Is Weapon?") + "; "; } catch (e) { res += "(is weapon: " + e + ") "; }
            A.carryLink <- l;
            res += "link " + l + " joint " + LinkTools.LinkGetData(l, "Joint") + ", obj " + o + " at " + Object.Position(o);
        } else if (kind == "model") {
            foreach (o in A.made) if (Object.Exists(o)) Object.Destroy(o);
            A.made = [];
            Property.Remove(av, "MeshTex");
            Property.SetSimple(av, "ModelName", arg);
            res = "ModelName now " + Property.Get(av, "ModelName");
        }
    } catch (e) { res += " ERROR " + e; }
    TfcAvAnimSay(format("phase %d %s %s %s", i + 1, kind, arg, res));
}

// ---- what the tests do at the start and every second ----------------------------------------------------

// hands-on sessions (test=kit, testbed): tools for both, at tick 5
function TfcKitTools(plr)
{
    if (::TfcNet.tick != 5) return;
    foreach (a in ["lockpicksm", "lockpicklg", "flashbomb", "mine", "Noise", "ropearrow"]) {
        local arch = Object.Named(a);
        if (arch) for (local i = 0; i < 3; i++) Container.Add(Object.Create(arch), plr, 0, 1);
    }
}
function TfcTestbedTick(plr) { TfcKitTools(plr); if (::TfcNet.tick == 8) TfcTestbed(plr); }

function TfcGuardTick(plr)   // test=guard, host: what the AIs make of the client's avatar
{
    if (TfcMe() != 1 || ::TfcNet.tick < 8) return;
    local av = Networking.PlayerNumToObj(2);
    if (av) TfcGuardWatch(av);
}

// v20 test=guard2: once the partner has left the mission, an armed guard stands 5 ft in front of their
// hidden avatar, facing it - does it still see someone there?
function TfcGuard2Tick(plr)
{
    if (TfcMe() != 1 || ::TfcNet.tick < 8) return;
    local av = Networking.PlayerNumToObj(2);
    if (av && TfcPartnerAway() && !("g2" in ::TfcNet)) try {
        local ap = ("awayPos" in ::TfcNet) ? ::TfcNet.awayPos : Object.Position(av);
        local best = TfcTestNearest(ap, @(i) Object.GetName(Object.Archetype(i)).tolower().find("guard") != null && Property.Get(i, "HitPoints") >= 20, "Creature")[0];
        ::TfcNet.g2 <- best;
        // the host goes far off first (160 ft, the open street of the follow-cam probe): the guard must
        // only have the hidden avatar in front of it
        Object.Teleport(::TfcNet.player, vector(-45.3, -4.0, 3.6), vector(0, 0, 270));
        if (best) {
            local f = ("awayH" in ::TfcNet) ? ::TfcNet.awayH : Object.Facing(av).z, r = f * 3.14159265 / 180.0;
            Object.Teleport(best, ap + vector(5.0 * cos(r), 5.0 * sin(r), 0), vector(0, 0, f + 180));
            TfcSlog(format("guard2: guard %d %s placed 5 ft in front of the hidden avatar %d", best, Object.GetName(Object.Archetype(best)), av));
        } else TfcSlog("guard2: no armed guard found");
    } catch (e) { TfcSlog("guard2 error " + e); }
    if (av) try { TfcGuardWatch(av); } catch (e) { TfcNetLog("ERROR (guard watch): " + e); }
}

// v20 test=tempsweep: two helper objects as a save would bring them, then the sweep a load runs
function TfcTempSweepTick(plr)
{
    if (::TfcNet.tick != 3) return;
    local a = TfcTempMake(Object.Named("Marker")), b = TfcTempMake(Object.Named("Marker"));
    TfcSlog("tempsweep: made " + a + " and " + b + " (local only " + Networking.LocalOnly(a) + ")");
    TfcTempSweep();
    TfcSlog("tempsweep: after the sweep " + a + " exists " + Object.Exists(a) + ", " + b + " exists " + Object.Exists(b)
            + "; knockout stand-in kept " + (("koSrc" in ::TfcNet) && Object.Exists(::TfcNet.koSrc)));
}

// HUD test: the host turns a quarter left every 3 s from tick 11: the client is on its right, behind, left, then ahead
function TfcHudTick(plr)
{
    if (("hudPhase" in ::TfcNet) && ::TfcNet.hudPhase < 4 && ::TfcNet.tick >= 11 + 3 * ::TfcNet.hudPhase) {
        local ph = ++::TfcNet.hudPhase;
        Object.Teleport(plr, Object.Position(plr), vector(0, 0, ::TfcNet.hudH + 90.0 * ph));
        if ("arrow" in ::TfcHud.logged) delete ::TfcHud.logged.arrow;
        if ("tag" in ::TfcHud.logged) delete ::TfcHud.logged.tag;
        TfcSlog("hud test: phase " + ph + " (host turned " + (90 * ph) + " degrees left)");
    }
}

function TfcHudStart(plr)
{
    // HUD test: the client steps 8 ft ahead on the open street (the die_body spot), then the host
    // turns a quarter left every 3 s: the client is on its right, behind, left, then ahead again
    if (TfcMe() == 2) {
        Object.Teleport(plr, Object.ObjectToWorld(plr, vector(8.0, 0, 0)), Object.Facing(plr));
        TfcSlog("hud test: client stepped 8 ft ahead");
    } else if (::TFC_TEST == "hud") { ::TfcNet.hudPhase <- 0; ::TfcNet.hudH <- Object.Facing(plr).z; }
}

// test name (or "prefix*": every name starting so; the longest prefix wins) -> what the test does:
//   start(plr)  once both players are in, tick 8 or later (a name with no entry gets TfcPlaceTest: lever, locker)
//   tick(plr)   every second; err: its error label, log: "net" (script log, the default), "slog" (proxy log) or "both"
::TfcTest <- { tests = {
    // 4-player research (mpn_run.ps1, console session, every copy loads File 6): engine player number 2 walks the
    // 8 s cycle, 3 steps aside once more (both clients' spread puts them on one spot); every copy logs each player's
    // object and position and three Bafford guards every 2 ticks, by the ENGINE's numbers (not TfcMe)
    // phase 1 (per-player records): each copy also logs its records of the others (TfcPeerScan) every 4 ticks; at t14
    // player 3 fires a broadhead from its eye by script (shot twins keyed by shooter, on both other copies); at t24
    // player 2 dies: with onDeath "endMission" (default) the mission fails on every copy (user, 2026-12-15)
    nplayers = { start = function(plr) {
        local n = Networking.MyPlayerNum();
        if (n == 2) { ::TfcNet.walkStep <- 0; SetOneShotTimer("TfcWalk", 0.05); TfcSlog("np: player 2 starts walking"); }
        if (n == 3) TfcSpreadStep(plr, 0, "np: player 3 steps off player 2's spot", 1);
    }, tick = function(plr) {
        local t = ::TfcNet.tick, me = Networking.MyPlayerNum();
        if (t % 4 == 0) {
            local r = format("np peers t%d (me %d):", t, me);
            foreach (P in TfcPeersHere()) r += format(" [%d av %d %s %s%s%s]", P.num, P.av, P.skin, P.weap, P.dead ? " dead" : "", P.live ? " live" : "");
            foreach (n, P in ::TfcPeers) if (P.away) r += format(" [%d AWAY]", n);
            TfcSlog(r);
        }
        if (t == 14 && me == 3) {
            local arch = 0, used = "";
            foreach (nm in ["broadhead", "Broadhead", "ArrowBroadhead"]) if (!arch) { arch = Object.Named(nm); used = nm; }
            if (!arch) { TfcSlog("np: no broadhead archetype"); }
            else {
                local cp = Camera.GetPosition(), f = Object.ObjectToWorld(plr, vector(1, 0, 0)) - Object.Position(plr);
                local o = Object.BeginCreate(arch);
                Object.Teleport(o, cp + f, vector(0, 0, Object.Facing(plr).z));
                Object.EndCreate(o);
                try { Physics.SetVelocity(o, f * 60.0); } catch (e) { TfcSlog("np: arrow velocity " + e); }
                TfcSlog("np: player 3 fired " + used + " " + o);
            }
        }
        if (t == 24 && me == 2) { TfcSlog("np: player 2 dies now"); Damage.Damage(plr, 0, 100, 0); }
        if (t % 2) return;
        local s = format("np t%d: me %d of %d |", t, me, Networking.NumPlayers());
        for (local i = 1; i <= 6; i++) {
            local o = 0;
            try { o = Networking.PlayerNumToObj(i); } catch (e) { TfcQuiet(e, __WHERE__); }
            if (o) { local p = Object.Position(o); s += format(" p%d=%d(%.1f %.1f %.1f)", i, o, p.x, p.y, p.z); }
        }
        foreach (g in [252, 286, 302]) if (Object.Exists(g)) { local p = Object.Position(g); s += format(" g%d(%.1f %.1f)", g, p.x, p.y); }
        TfcSlog(s);
    }, err = "nplayers", log = "slog" },
    walk = { start = function(plr) {
        // avatar test: the client walks itself (pushed by velocity, so physics keeps it on the floor),
        // the host stays put and watches the client's avatar; no input needed
        if (TfcMe() == 2) { ::TfcNet.walkStep <- 0; SetOneShotTimer("TfcWalk", 0.05); TfcNetLog("test: client starts walking"); }
    } },
    lagprobe = { start = function(plr) {
        // network audit: both walk the 8 s cycle; DrawHUD logs every frame's positions (TfcLagProbe)
        ::TfcNet.walkStep <- 0; SetOneShotTimer("TfcWalk", 0.05);
        ::TfcNet.lagOn <- true;
    } },
    ["die_*"] = { start = function(plr) {
        // death tests: the client dies 6 s from now (late enough for the harness screenshots)
        if (TfcMe() == 2) {
            SetOneShotTimer("TfcKill", 6.0);
            if (::TFC_TEST == "die_body")   // die in front of the host: 8 ft ahead on the open street (the walk test's path)
                Object.Teleport(plr, Object.ObjectToWorld(plr, vector(8.0, 0, 0)), Object.Facing(plr));
        } else if (::TFC_TEST != "die_body") { ::TfcNet.walkStep <- 0; SetOneShotTimer("TfcWalk", 0.05); }   // the host walks (a trail to respawn on, something to watch)
    } },
    guard = { start = function(plr) { if (TfcMe() == 2) TfcGuardTest(plr); }, tick = TfcGuardTick, err = "guard watch" },
    achdet = { start = function(plr) {
        // achievements test: the client stands on a guard's patrol route (seen), the host completes
        // the mission 25 s later; the proxy logs show which copy reports which achievement
        if (TfcMe() == 2) TfcGuardTest(plr);
        else SetOneShotTimer("TfcTestWin", 25.0);
    } },
    win = { start = function(plr) {
        // session test: the client tries a quick save (must be refused), then the host completes
        // the mission and the client's mission must end as complete too
        if (TfcMe() == 2) { TfcNetLog("test: client quick save"); Debug.Command("quick_save", ""); }
        else SetOneShotTimer("TfcTestWin", 8.0);
    } },
    fail = { start = function(plr) { if (TfcMe() == 1) SetOneShotTimer("TfcTestFail", 6.0); } },   // batch D: the host fails the mission (debrief Restart / Load Game)
    hud = { start = TfcHudStart, tick = TfcHudTick, err = "hud test" },
    hudtag = { start = TfcHudStart }, hudjit = { start = TfcHudStart }, hudgrid = { start = TfcHudStart },
    econ = { tick = TfcEconTick, err = "econ" }, ["stats*"] = { tick = TfcEconTick, err = "econ" },
    ["combat*"] = { tick = TfcCombatTick, err = "combat test" },
    ["extras*"] = { tick = TfcExtrasTick, err = "extras test" },
    kit = { tick = TfcKitTools, err = "kit" }, testbed = { tick = TfcTestbedTick, err = "testbed" },
    modshots = { tick = TfcModShotsTick, err = "modshots" }, ["modshots2*"] = { tick = TfcModShots2Tick, err = "modshots2", log = "both" },
    ["modshots*"] = {},
    carry = { tick = TfcCarryTick, err = "carry" }, carryd = { tick = TfcCarryTick, err = "carry" }, carrydr = { tick = TfcCarryTick, err = "carry" },
    carryk = { tick = TfcCarryKTick, err = "carryk" }, ["carry*"] = {},
    twinpick = { tick = TfcTwinPickTick, err = "twinpick" },
    doorsync = { tick = TfcDoorSyncTick, err = "doorsync" },
    eyes3 = { tick = TfcEyes3Tick, err = "eyes3", log = "slog" },   // 4-player review
    archprobe = { tick = TfcArchProbeTick, err = "archprobe", log = "slog" },   // 4-player batch: client archetype changes in a mission
    autotool = { tick = TfcAutoToolTick, err = "autotool test" },
    climbreal = { tick = TfcClimbRealTick, err = "climbreal", log = "slog" },
    climbrope = { tick = TfcClimbRopeTick, err = "climbrope", log = "slog" },
    bannershot = { tick = TfcBannerTick, err = "bannershot", log = "slog" },
    roperun = { tick = TfcRopeRunTick, err = "roperun", log = "slog" },   // v36
    usekeyc = { tick = TfcKeyTestTick, err = "keytest", log = "slog" }, usekeyh = { tick = TfcKeyTestTick, err = "keytest", log = "slog" },   // v35
    usereal = { tick = TfcUseRealTick, err = "usereal", log = "slog" }, usepickc = { tick = TfcUseRealTick, err = "usereal", log = "slog" },   // v34
    guard2 = { tick = TfcGuard2Tick, err = "guard2", log = "slog" }, guard2raw = { tick = TfcGuard2Tick, err = "guard2", log = "slog" },
    tempsweep = { tick = TfcTempSweepTick, err = "tempsweep", log = "slog" },
    spread = {},
}, avatar = {} };
// the partner's avatar tests (TfcAvAnimTick): the host shows and photographs what the client's avatar can do
foreach (n in ["avanim", "skins", "swings", "carrylook", "carryfit", "carrypose", "carryshow", "probe17", "probe17b", "probe17c", "probe18", "probe18b",
               "climbpose", "carrybow", "carryhead", "usepose"])
    ::TfcTest.tests[n] <- { tick = TfcAvAnimTick, err = "avanim", log = "slog" };

// ---- the test messages, at the partner's avatar ------------------------------------------------------------
foreach (name, f in {
    TfcTestCarry = function() {   // test=carryshow (client): the host asks us to pick a body up / put it down
        local d = message().data + "";
        if (d == "drop") Debug.Command("tfcoop_drop"); else Debug.Command("tfcoop_frob", d);
        TfcSlog("carryshow: client " + d);
    },
    TfcCarryBody = function() { ::TfcNet.carry <- { body = message().data.tointeger() }; },   // test=carry: the host's guard
    TfcBedSay = function() { try { ::TfcSay(message().data.tostring(), 15000); } catch (e) { TfcQuiet(e, __WHERE__); } },   // test=testbed
    TfcMinePos = function() {   // test=extras: where the client's mine lies
        local p = split(message().data.tostring(), " ");
        if (p.len() == 3 && ("extras" in ::TfcNet)) ::TfcNet.extras.minePos = vector(p[0].tofloat(), p[1].tofloat(), p[2].tofloat());
    },
    TfcAim = function() {   // test=stats*, combat, extras, modshots2: the client's camera position and heading
        local p = split(message().data.tostring(), " ");
        if (p.len() == 4) ::TfcNet.aim <- [p[0].tofloat(), p[1].tofloat(), p[2].tofloat(), p[3].tofloat()];
    },
    TfcKoAt = function() {   // test=statsk (client): stand 2.5 ft behind that guard, facing its back
        try {
            local g = message().data.tointeger(), gp = Object.Position(g), h = Object.Facing(g).z, r = h * PI / 180.0;
            Object.Teleport(::TfcNet.player, vector(gp.x - 2.5 * cos(r), gp.y - 2.5 * sin(r), gp.z + 0.3), vector(0, 0, h));
            TfcSlog(format("stats test: client behind guard %d (heading %.0f)", g, h));
        } catch (e) { TfcSlog("stats test: ko-at error " + e); }
    },
}) ::TfcTest.avatar[name.tolower()] <- f;

// TfcAvatar (zz_coop_net.nut) has no OnMessage: this one gets every message it has no handler of its own for
TfcAvatar.OnMessage <- function()
{
    local n = message().message.tolower();
    if (n in ::TfcTest.avatar) ::TfcTest.avatar[n].call(this);
};

// v34, test=usereal: a door's frob claim with every other message logged (metaproperty TFC_MsgProbe, zz_coop_net.dml)
class TfcMsgProbe extends TfcFrobClaim
{
    function OnMessage()
    {
        local m = message(), s = "";
        foreach (f in ["Frobber", "SrcObjId", "DstObjId", "prevstate", "currentstate", "data"]) if (f in m) try { s += " " + f + " " + m[f]; } catch (e) { TfcQuiet(e, __WHERE__); }
        TfcSlog("msgprobe: " + self + " got " + m.message + s);
    }
}
