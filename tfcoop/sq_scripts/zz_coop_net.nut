// Taffer's Co-op: network layer, script side. Runs only in a network game (the co-op proxy dxgi.dll
// makes one); in single player every handler returns at once.
//
// 1. World items. At load both copies give every loose item that a player can pick up (FrobInfo World
//    Action has Move) the TFC_NetHosted metaproperty (NetworkCategory = Hosted), so pickups go through
//    the host and the other copy disappears. Contained items (inventories, chests) are left alone: at
//    synch the client claims every proxy in its own inventory, and with a shared save those would be
//    the host's items. The proxy DLL waits 1.5 s after load before starting the synch so this runs first.
// 2. Pickup log. Every marked item's state is logged when it changes (client lines go to the host's log).
// 3. Shots. The bow sends nothing over the network, so ZZShotWatch (on every projectile) notices the
//    player's own shot, Garrett broadcasts archetype/position/facing/velocity, and the other machine's
//    avatar script fires a local copy with the same flight. Each copy then sticks or breaks on its own.

//@include tp_config.nut

::TfcNet <- { lids = {}, hostScripts = ["StdLever", "StdButton", "gong"], player = 0, marked = false, remote = {}, watch = {}, tick = 0, shots = 0,
              kitRun = false, kitTries = 0, lootSent = -1, kitTakes = 0, kitPrev = "", waitShown = false, meleeSent = "-",
              tracking = {}, trackRunning = false };

// v21: this copy's player number (1 host, 2 client). Networking.MyPlayerNum() can't be used for that: once the
// host has gone, the client is the only player left and the engine numbers it 1 (run v10: the client then read
// the host's link file, never saw "gone" and played on in a frozen world). The number is kept from while both
// were there; before that (a partner lost while the mission loaded) the proxy's session role is used.
function TfcMe()
{
    local n = Networking.MyPlayerNum();
    if (Networking.NumPlayers() >= 2) { ::TfcNet.myNum <- n; return n; }
    if ("myNum" in ::TfcNet) return ::TfcNet.myNum;
    local r = Quest.Exists("tp_coop_role") ? Quest.Get("tp_coop_role") : 0;   // set by the proxy (dxgi_proxy.c EconSync)
    return (r == 1 || r == 2) ? r : n;
}

// v18 test runs: the client's own script log is lost (both copies share darkscript.log), so the other mods' lines
// (print) go to the host too, as "[COOP][remote] client: ...". Only with ::TFC_TEST set (test runs; its file loads
// after this one, so this runs at mission start).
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

// Co-op's own log lines only while co-op is in use (a session, the client's shop run, test runs): single player
// with the mod installed stays quiet in darkscript.log. Lines about errors are always written.
function TfcLogOn()
{
    if ("TFC_TEST" in getroottable()) return true;
    try { if (Networking.IsMultiplayer()) return true; } catch (e) { TfcQuiet(e, __WHERE__); }
    try { return ::TfcNet.kitRun || TfcQ("tp_coop_kit") != 0; } catch (e) { TfcQuiet(e, __WHERE__); }
    return false;
}

// A failure co-op expects and carries on from: nothing is written unless tp_debug.txt is in the Saved Games
// folder (debug for every one of Taffer's mods, looked for again at each load); then each place reports its
// first one. where: "file:line" in mods-src, written in by build.py in place of __WHERE__.
::TfcQuietState <- { on = null, seen = {} };
function TfcQuiet(e, where)
{
    try {
        local s = ::TfcQuietState;
        if (s.on == null) { s.on = false; try { file("user:tp_debug.txt", "rb").close(); s.on = true; } catch (x) { s.on = false; } }
        if (!s.on || (where in s.seen)) return;
        s.seen[where] <- true;
        local fn = "";
        try { fn = " in " + getstackinfos(2).func; } catch (x) { fn = ""; }
        print("[COOP] (ignored, shown once) " + where + fn + ": " + e);
    } catch (x) { return; }   // logging must never be what breaks co-op
}

// For the work in the controller's constructor: the engine builds every script on the player ~94 times in a row
// as a saved game loads, about 1 ms apart, and keeps only the last one. True for the first call of such a run;
// a call in a later second starts a new run (a new mission runs the constructor before the shop and again when
// play starts). A run that crosses into the next second does the work twice, which is harmless.
::TfcBurstAt <- {};
function TfcFirstOfBurst(key)
{
    local now = time(), again = (key in ::TfcBurstAt) && ::TfcBurstAt[key] == now;
    ::TfcBurstAt[key] <- now;
    return !again;
}

// Lines start "ERROR" for failures; those are written even outside a co-op game.
function TfcNetLog(s)
{
    if (!TfcLogOn() && (s + "").find("error") == null && (s + "").find("ERROR") == null) return;
    print("[COOP] " + s);
    // the client's own darkscript.log is lost (both copies share it): send its lines to the host - in test runs
    // only (v18: hundreds of lines at mission start would crowd the internet link in real play)
    if (::TfcNet.player && ("TFC_TEST" in getroottable()) && Networking.IsMultiplayer() && TfcMe() != 1)
        try { Networking.Broadcast(::TfcNet.player, "TfcLog", false, "client: " + s); } catch (e) { TfcQuiet(e, __WHERE__); }
}

// test item: the route bonus water arrow, by name (ids in the save differ from the mission file);
// fallback: the first loose water arrow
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

// test helper: what does the marking pass see for one object?
function TfcDescribe(o)
{
    if (!Object.Exists(o)) return o + " does not exist";
    local wa = "?";
    try { wa = Property.Get(o, "FrobInfo", "World Action"); } catch (e) { TfcQuiet(e, __WHERE__); }
    return o + " " + Object.GetName(Object.Archetype(o)) + " worldAction " + wa + " contained " + Link.AnyExist("Contains", 0, o)
         + " hostedMeta " + Object.HasMetaProperty(o, "TFC_NetHosted") + " cat " + Property.Get(o, "NetworkCategory")
         + " at " + Object.Position(o);
}

function TfcHasScript(o, names)
{
    for (local k = 0; k < 4; k++) {
        local v = null;
        try { v = Property.Get(o, "Scripts", "Script " + k); } catch (e) { TfcQuiet(e, __WHERE__); }
        if (v != null) foreach (n in names) if (v == n) return true;
    }
    return false;
}

function TfcTargets(o)
{
    local t = "";
    try { foreach (l in Link.GetAll("ControlDevice", o)) { local d = sLink(l).dest; t += " " + d + " " + Object.GetName(Object.Archetype(d)); } } catch (e) { t += " ?" + e; }
    return t;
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
    local best = 0, bd = 1e9, pp = Object.Position(plr);
    for (local i = 2; i < 6000; i++) {
        if (!Object.Exists(i) || !Object.InheritsFrom(i, "Creature") || Object.InheritsFrom(i, "Avatar")) continue;
        if (!Link.AnyExist("AICurrentPatrol", i, 0)) continue;
        local d = (Object.Position(i) - pp).Length();
        if (d < bd) { bd = d; best = i; }
    }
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

function TfcMarkWorld()
{
    local n = 0, held = 0, watched = 0;
    local testing = "TFC_TEST" in getroottable();   // v19: the test item lookups are two more full scans: test runs only
    if (testing) TfcNetLog("net: test item before marking: " + TfcDescribe(TfcTestItem()));
    for (local i = 1; i < 12000; i++) {
        if (i == ::TfcNet.player || !Object.Exists(i)) continue;
        try {   // 0.4.1: door and lock sync (TfcSyncPoll); listing an object again changes nothing
            if (Object.InheritsFrom(i, "Door")) TfcSyncTrack("d", i);
            if (Property.Possessed(i, "Locked") && !Object.InheritsFrom(i, "Creature") && !Link.AnyExist("Contains", 0, i)) TfcSyncTrack("l", i);
        } catch (e) { TfcNetLog("ERROR (sync): can't list " + i + ": " + e); }
        if (Object.InheritsFrom(i, "Door") && !Object.HasMetaProperty(i, "TFC_FrobClaim") && !Object.HasMetaProperty(i, "TFC_MsgProbe")) { Object.AddMetaProperty(i, "TFC_FrobClaim"); continue; }   // v18: frob claims (v34: not on test=usereal's probed door)
        if (Object.InheritsFrom(i, "Creature") || Object.InheritsFrom(i, "Avatar") || Object.InheritsFrom(i, "Door")) continue;
        local wa = 0;
        try { wa = Property.Get(i, "FrobInfo", "World Action"); wa = (wa == null) ? 0 : wa.tointeger(); } catch (e) { wa = 0; }
        if (wa == 0) continue;
        if ((wa & 1) == 0 && (wa & 6) == 6 && !Link.AnyExist("Contains", 0, i) && !Object.HasMetaProperty(i, "TFC_NetHostedLocalFrob")) {
            // scripted consumable (Script|Delete, e.g. crystals): hosted, frob runs on the frobber's machine
            Object.AddMetaProperty(i, "TFC_NetHostedLocalFrob");
            Object.AddMetaProperty(i, "TFC_FrobClaim");   // v18
            ::TfcNet.watch[i] <- "";
            TfcNetLog("net: marking scripted pickup " + i + " " + Object.GetName(Object.Archetype(i)) + " (hosted, local frob)");
            n++;
            continue;
        }
        if ((wa & 1) == 0 && !Link.AnyExist("Contains", 0, i) && !Object.HasMetaProperty(i, "TFC_NetHostedLocalFrob") && TfcHasScript(i, ["Container"])) {
            // footlocker: the frob runs on the opener's machine, so the contents go into that player's own
            // inventory (inventory changes then sync); a host-run frob gave them to the avatar instead (test d5)
            Object.AddMetaProperty(i, "TFC_NetHostedLocalFrob");
            Object.AddMetaProperty(i, "TFC_FrobClaim");   // v18
            ::TfcNet.watch[i] <- "";
            ::TfcNet.lids[i] <- TfcLidState(i);
            TfcNetLog("net: marking container " + i + " " + Object.GetName(Object.Archetype(i)) + " (hosted, local frob)");
            n++;
            continue;
        }
        if ((wa & 1) == 0 && !Link.AnyExist("Contains", 0, i) && !Object.HasMetaProperty(i, "TFC_NetHosted") && TfcHasScript(i, ::TfcNet.hostScripts)) {
            // lever / button / footlocker / gong: hosted; a client's frob goes to the host (FrobReq), which runs the script and
            // whatever it triggers (doors already sync from the host)
            Object.AddMetaProperty(i, "TFC_NetHosted");
            ::TfcNet.watch[i] <- "";
            TfcNetLog("net: marking device " + i + " " + Object.GetName(Object.Archetype(i)) + " controls" + TfcTargets(i));
            n++;
            continue;
        }
        if ((wa & 1) == 0) {   // frob does something else (script, delete, tool): watch it, don't mark it
            if (!Link.AnyExist("Contains", 0, i) && !(i in ::TfcNet.watch)) {
                ::TfcNet.watch[i] <- ""; watched++;
                local sc = "";
                try { for (local k = 0; k < 4; k++) { local v = Property.Get(i, "Scripts", "Script " + k); if (v != null && v != "") sc += " " + v; } } catch (e) { TfcQuiet(e, __WHERE__); }
                TfcNetLog("net: watch " + i + " " + Object.GetName(Object.Archetype(i)) + " name '" + Object.GetName(i) + "' worldAction " + wa + " scripts" + sc + " at " + Object.Position(i)
                           + " door " + Object.InheritsFrom(i, "Door") + " claim " + Object.HasMetaProperty(i, "TFC_FrobClaim") + " localfrob " + Object.HasMetaProperty(i, "TFC_NetHostedLocalFrob"));
            }
            continue;
        }   // world action Move = can be picked up
        local clk = Link.GetOne("Contains", 0, i), by = clk ? sLink(clk).source : 0;
        if (by && (by == ::TfcNet.player || Object.InheritsFrom(by, "Avatar"))) { held++; continue; }   // carried by a player
        if (by && Object.GetName(Object.Archetype(by)) == "Object") { held++; continue; }   // a mod's hidden storage container
        if (by) TfcNetLog("net: marking " + i + " " + Object.GetName(Object.Archetype(i)) + " inside " + by + " " + Object.GetName(Object.Archetype(by)));
        if (Object.HasMetaProperty(i, "TFC_NetHosted")) continue;   // marked by an earlier pass
        Object.AddMetaProperty(i, "TFC_NetHosted");
        ::TfcNet.watch[i] <- "";
        n++;
    }
    ::TfcNet.marked = true;
    try { TfcMarkUse(); } catch (e) { TfcNetLog("ERROR (use watch): " + e); }   // v34
    try { TfcMarkTools(::TfcNet.player); } catch (e) { TfcNetLog("ERROR (tools): " + e); }   // v35
    try { TfcPickStates(); } catch (e) { TfcNetLog("ERROR (pick states): " + e); }   // v35
    TfcNetLog("net: marked " + n + " loose world items Hosted; " + held + " items carried by players left Local Only; " + watched + " other frobbable objects watched");
    if (testing) TfcNetLog("net: test item after marking: " + TfcDescribe(TfcTestItem()));
}

// v19: is o a twin of the partner's shot (made here, so our shot watcher must not send it back)? Ids are reused:
// an entry whose object is gone or is now something else doesn't count (before, our own next arrow could get a
// destroyed twin's id and was never relayed - no damage on the other copy).
function TfcIsRemote(o)
{
    if (!(o in ::TfcNet.remote)) return false;
    if (!Object.Exists(o)) { delete ::TfcNet.remote[o]; return false; }
    if (("remoteArch" in ::TfcNet) && (o in ::TfcNet.remoteArch) && Object.Archetype(o) != ::TfcNet.remoteArch[o]) {
        delete ::TfcNet.remote[o]; delete ::TfcNet.remoteArch[o];
        return false;
    }
    return true;
}

// v19 (1 Hz): the shot tables grew for the whole mission. Entries whose object is gone (or reused) go.
function TfcPruneShots()
{
    foreach (o, _ in clone ::TfcNet.remote) TfcIsRemote(o);
    if ("remoteArch" in ::TfcNet) foreach (o, _ in clone ::TfcNet.remoteArch) if (!(o in ::TfcNet.remote)) delete ::TfcNet.remoteArch[o];
    if ("shotObjs" in ::TfcNet) foreach (o, _ in clone ::TfcNet.shotObjs) if (!Object.Exists(o)) delete ::TfcNet.shotObjs[o];
    if ("shotAt" in ::TfcNet) foreach (o, _ in clone ::TfcNet.shotAt) if (!Object.Exists(o)) delete ::TfcNet.shotAt[o];
    if ("twins" in ::TfcNet) foreach (id, tw in clone ::TfcNet.twins) {
        if (Object.Exists(tw[0]) && Object.Archetype(tw[0]) == tw[1]) continue;
        delete ::TfcNet.twins[id];
        if (("shotSeq" in ::TfcNet) && (id in ::TfcNet.shotSeq)) delete ::TfcNet.shotSeq[id];
        if (("trackOff" in ::TfcNet) && (id in ::TfcNet.trackOff)) delete ::TfcNet.trackOff[id];
    }
}

// Batch D: a shot that comes to rest (an arrow on the floor) is a separate object on each copy, made during the
// mission with a different id on each, so both players could pick up "the same" arrow. When our player picks up
// our shot or our twin of the partner's shot, the partner's copy of it goes too. ZZShotWatch calls this when the
// object goes into our player's hands (Contained) or is merged into a stack there (destroyed: only at rest and
// within reach - an arrow that breaks on impact is no pickup).
function TfcShotTaken(o, how)
{
    if (!Networking.IsMultiplayer() || Networking.NumPlayers() < 2 || !::TfcNet.player) return;
    if (("taking" in ::TfcNet) && (o in ::TfcNet.taking)) { delete ::TfcNet.taking[o]; return; }   // we removed it for the partner
    local kind = "", id = 0;
    if (TfcIsRemote(o) && ("twins" in ::TfcNet)) {
        foreach (sid, tw in ::TfcNet.twins) if (tw[0] == o) { kind = "t"; id = sid; break; }
    } else if (("shotObjs" in ::TfcNet) && (o in ::TfcNet.shotObjs) && ::TfcNet.shotObjs[o] == Object.Archetype(o)) { kind = "o"; id = o; }
    if (kind == "") return;
    if (how == "destroy") {
        // an arrow deleted as it hits a guard close by isn't a pickup: the partner's twin of it may still be on
        // its way to do the damage there. Shots younger than 2 s don't count.
        if (!("shotAt" in ::TfcNet) || !(o in ::TfcNet.shotAt) || Engine.SimTime() - ::TfcNet.shotAt[o] < 2000) return;
        if ((Object.Position(o) - Camera.GetPosition()).Length() > 10.0) return;
        local v = vector();
        try { if (Physics.HasPhysics(o)) Physics.GetVelocity(o, v); } catch (e) { TfcQuiet(e, __WHERE__); }
        if (v.Length() > 1.0) return;
        local wa = 0;
        try { wa = Property.Get(o, "FrobInfo", "World Action").tointeger(); } catch (e) { TfcQuiet(e, __WHERE__); }
        if (!(wa & 1)) return;   // not something you pick up (Move)
    }
    Networking.Broadcast(::TfcNet.player, "TfcShotTaken", false, kind + " " + id);
    TfcNetLog(format("shot: we picked up %s %d (%s, %s) - the partner's copy goes", (kind == "o") ? "our shot" : "the partner's shot", o, Object.GetName(Object.Archetype(o)), how));
}
function TfcShotTakenThere(d)   // the partner picked up their copy of a shot: ours goes
{
    local p = split(d.tostring(), " ");
    if (p.len() < 2) return;
    local id = p[1].tointeger(), o = 0, arch = 0;
    if (p[0] == "o") {   // their own shot: our twin of it
        if (!("twins" in ::TfcNet) || !(id in ::TfcNet.twins)) { TfcNetLog("shot: the partner picked up their shot " + id + " - no twin of it here"); return; }
        o = ::TfcNet.twins[id][0]; arch = ::TfcNet.twins[id][1];
        delete ::TfcNet.twins[id];
    } else {   // the twin of our shot there: our shot
        if (!("shotObjs" in ::TfcNet) || !(id in ::TfcNet.shotObjs)) { TfcNetLog("shot: the partner picked up our shot " + id + " - not ours any more"); return; }
        o = id; arch = ::TfcNet.shotObjs[id];
        delete ::TfcNet.shotObjs[id];
    }
    if (!Object.Exists(o) || Object.Archetype(o) != arch || Link.AnyExist("Contains", 0, o)) { TfcNetLog("shot: our copy " + o + " is already gone or taken"); return; }
    if (!("taking" in ::TfcNet)) ::TfcNet.taking <- {};
    ::TfcNet.taking[o] <- true;
    Object.Destroy(o);
    if (o in ::TfcNet.taking) delete ::TfcNet.taking[o];
    TfcNetLog("shot: the partner picked up their copy - ours (" + o + ") removed");
}

function TfcItemState(o)
{
    if (!Object.Exists(o)) return "gone";
    local an = Object.GetName(Object.Archetype(o));
    local lk = Link.GetOne("Contains", 0, o);
    local where = lk ? ("held by " + sLink(lk).source) : "in world";
    return an + " " + where + " (cat " + Property.Get(o, "NetworkCategory") + " proxy " + Networking.IsProxy(o) + " hostedHere " + Networking.HostedHere(o) + ")";
}

// Footlocker lids: the Container script only animates the lid (StTweqJoints) and plays sounds; the engine
// moves the contents. Each copy polls the lids; when one starts moving (On bit set, or the direction bit
// flips while on) the new AnimS value is sent and the other copy sets the same value, so its engine plays the
// same movement. Ends of movements are never sent (each copy finishes on its own).
function TfcLidState(o)
{
    local v = 0;
    try { v = Property.Get(o, "StTweqJoints", "AnimS"); v = (v == null) ? 0 : v.tointeger(); } catch (e) { v = 0; }
    return v;
}

function TfcPollLids()
{
    foreach (o, last in ::TfcNet.lids) {
        if (!Object.Exists(o)) continue;
        local v = TfcLidState(o);
        if (v == last) continue;
        ::TfcNet.lids[o] <- v;
        local started = (v & 1) && (!(last & 1) || ((v & 2) != (last & 2)));
        if (started && !(("lidApplied" in ::TfcNet) && (o in ::TfcNet.lidApplied) && ::TfcNet.lidApplied[o] == v)) {
            local ok = 0;
            try { ok = Networking.Broadcast(::TfcNet.player, "TfcLid", false, o + " " + v); } catch (e) { TfcQuiet(e, __WHERE__); }
            TfcNetLog("lid: " + o + " started moving (AnimS " + last + " -> " + v + "), sent " + ok);
        }
    }
}

// called on the receiving machine by the avatar's script (TfcAvatar.OnTfcLid)
function TfcApplyLid(d)
{
    local p = split(d.tostring(), " ");
    if (p.len() < 2) return;
    local o = p[0].tointeger(), v = p[1].tointeger();
    if (!Object.Exists(o)) return;
    if (!("lidApplied" in ::TfcNet)) ::TfcNet.lidApplied <- {};
    ::TfcNet.lidApplied[o] <- v;
    // on a proxy (the client's copy of a host-owned object) a plain Set doesn't stick (it's forwarded to the
    // owner); SetLocal sets it on this machine only
    local ok = true, how = "Set";
    if (Networking.IsProxy(o)) {
        how = "SetLocal";
        try { Property.SetLocal(o, "StTweqJoints", "AnimS", v); } catch (e) { ok = false; how += " (" + e + ")"; }
    } else {
        try { Property.Set(o, "StTweqJoints", "AnimS", v); } catch (e) { ok = false; }
    }
    ::TfcNet.lids[o] <- TfcLidState(o);
    // the open/close sound: the Container script plays it as an env schema with these tags (gen.dll 0x11B70);
    // reverse bit (2) clear = opening
    local tags = (v & 2) ? "Event StateChange, OpenState Closing, OldOpenState Open"
                         : "Event StateChange, OpenState Opening, OldOpenState Closed";
    local snd = "?";
    try { snd = Sound.PlayEnvSchema(o, tags, o, 0, eEnvSoundLoc.kEnvSoundOnObj); }
    catch (e) { try { snd = Sound.PlayEnvSchema(o, tags, o); } catch (e2) { snd = "ERR " + e2; } }
    TfcNetLog("lid: remote " + o + " sound '" + tags + "' -> " + snd);
    TfcNetLog("lid: remote " + o + " AnimS " + v + " via " + how + (ok ? " applied" : " FAILED") + " (now " + ::TfcNet.lids[o] + ", proxy " + Networking.IsProxy(o) + ")");
}

// called on the receiving machine by the avatar's script (TfcAvatar.OnTfcShot)
function TfcSpawnShot(d, av = 0)
{
    local p = split(d.tostring(), " ");
    if (p.len() < 10) return;
    local arch = p[0].tointeger();
    local pos = vector(p[1].tofloat(), p[2].tofloat(), p[3].tofloat());
    local fac = vector(p[4].tofloat(), p[5].tofloat(), p[6].tofloat());
    local vel = vector(p[7].tofloat(), p[8].tofloat(), p[9].tofloat());
    // v18: the message took about half the round trip to get here: start the twin that much further along its
    // flight (straight line; not through a wall), so it hits where the shooter's shot hits
    local lead = 0.0, ping = TfcPingMs();
    if (ping > 20 && vel.Length() > 5.0) {
        local dt = ping / 2000.0;
        if (dt > 0.3) dt = 0.3;
        local to = pos + vel * dt, hit = vector(), obj = object();
        if (Engine.ObjRaycast(pos, to, hit, obj, 0, 0, av, 0) == 0) { pos = to; lead = dt; }
    }
    local o = Object.BeginCreate(arch);
    if (!o) { TfcNetLog("shot: could not create " + arch); return; }
    ::TfcNet.remote[o] <- true;   // our own shot watcher must not send it back
    if (!("shotAt" in ::TfcNet)) ::TfcNet.shotAt <- {};
    ::TfcNet.shotAt[o] <- Engine.SimTime();   // batch D (TfcShotTaken)
    if (!("remoteArch" in ::TfcNet)) ::TfcNet.remoteArch <- {};
    ::TfcNet.remoteArch[o] <- Object.Archetype(o);   // v19: TfcIsRemote checks the id still holds this twin
    if (p.len() > 10) {
        local sid = p[10].tointeger();
        if (!("twins" in ::TfcNet)) ::TfcNet.twins <- {};
        ::TfcNet.twins[sid] <- [o, arch];
        // v19: the shooter reuses ids too: an earlier shot's sequence/rest record under this id would make the
        // new shot's flight reports look old and be dropped
        if (("shotSeq" in ::TfcNet) && (sid in ::TfcNet.shotSeq)) delete ::TfcNet.shotSeq[sid];
        if (("trackOff" in ::TfcNet) && (sid in ::TfcNet.trackOff)) delete ::TfcNet.trackOff[sid];
    }
    Object.Teleport(o, pos, fac);
    Object.EndCreate(o);
    // v16: the shooter is to blame for what it does here (guards turn on them, the stats credit them), and its
    // damage on our proxies isn't forwarded (the shooter's own copy of the shot hits those)
    if (av) try { Link.Create(LinkTools.LinkKindNamed("CulpableFor"), av, o); } catch (e) { TfcNetLog("ERROR (shot): no culprit link: " + e); }
    try { Debug.Command("tfcoop_shot", o + ""); } catch (e) { TfcQuiet(e, __WHERE__); }
    local ok = true;
    try { Physics.SetVelocity(o, vel); } catch (e) { ok = false; }
    TfcNetLog("shot: remote " + Object.GetName(arch) + " fired as obj " + o + (ok ? "" : " (no velocity: no physics model?)")
              + ((lead > 0) ? format(", started %.0f ms along its flight", lead * 1000) : ""));
}

// v16: the partner's knockouts are replayed here by the proxy with a stand-in as their source: a marker kept at
// the partner's avatar and blamed on it (CulpableFor), so the guard's own rules and the stats see the partner. The
// knockout's effects strip the source's physics, so it must never be a player or avatar (runs k1/k2: a host that
// knocked a guard out by script could no longer walk).
function TfcKoSource()
{
    local av = TfcPartnerAvatar();
    if (!av) return;
    local K = ("koSrc" in ::TfcNet) ? ::TfcNet.koSrc : 0;
    if (!K || !Object.Exists(K)) {
        local arch = Object.Named("Marker");
        if (!arch) return;
        K = TfcTempMake(arch);   // v20: local only (it was networked and teleported 4 times a second), cleared on load
        if (!K) return;
        ::TfcNet.koSrc <- K;
        try { Link.Create(LinkTools.LinkKindNamed("CulpableFor"), av, K); } catch (e) { TfcQuiet(e, __WHERE__); }
        try { Debug.Command("tfcoop_kosrc", K + ""); } catch (e) { TfcQuiet(e, __WHERE__); }
        TfcNetLog("knockouts: stand-in " + K + " for the partner's avatar " + av);
    }
    Object.Teleport(K, Object.Position(av), Object.Facing(av));
}

// v16 (user, hands-on session u2: "host is stuck"): both players start on the same spot of the same save, so the
// client's solid avatar stands inside the host. v19 (user: "when we spawn in co-op we occupy the same space"): the
// client steps 4 ft aside as its mission starts (TfcSpreadEarly, from BeginScript: the level is enough, the host
// starts on this same spot), before anyone sees the two together; was 3 ft (shoulder to shoulder), and only after
// the partner was in and a second had passed. TfcSpread stays as the check once the partner is in.
const TFC_SPREAD_FT = 4.0;

// one step to the first side with no wall in between and floor below; true if it moved
function TfcSpreadStep(plr, av, why)
{
    local me = Object.Position(plr), f = TFC_SPREAD_FT;
    foreach (off in [vector(0, -f, 0), vector(0, f, 0), vector(-f, 0, 0), vector(f, 0, 0)]) {   // right, left, back, ahead
        local to = Object.ObjectToWorld(plr, off), hit = vector(), obj = object();
        if (Engine.ObjRaycast(me, to, hit, obj, 1, 0, plr, av) != 0) continue;                      // something in the way
        local fl = vector();
        if (Engine.ObjRaycast(to, to - vector(0, 0, 6), fl, obj, 1, 0, plr, av) != 1) continue;     // no floor below
        Object.Teleport(plr, to, Object.Facing(plr));
        TfcNetLog(format("spread: %s - stepped %s", why, (off.y < 0) ? "right" : (off.y > 0) ? "left" : (off.x < 0) ? "back" : "ahead"));
        return true;
    }
    TfcNetLog("spread: " + why + " - no clear spot beside");
    return false;
}

function TfcSpreadEarly(plr)
{
    if (TfcMe() != 2 || TfcQ("tp_coop_kit") == 1) return;   // the client's shop run isn't a mission
    TfcSpreadStep(plr, 0, "mission start, the host starts on this spot");
}

function TfcSpread(plr)
{
    if (TfcMe() != 2) { ::TfcNet.spread <- true; return; }
    local av = TfcPartnerAvatar();
    if (!av || TfcQ("tp_coop_sync") != 1) return;   // not in yet: try again next second
    ::TfcNet.spread <- true;
    local d = Object.Position(plr) - Object.Position(av);
    d.z = 0;
    if (d.Length() > 2.5) return;   // not on top of each other
    TfcSpreadStep(plr, av, "still inside the host");
}

// v16: our shots' flights, 10 times a second, until each comes to rest. Each copy flies its own twin of a shot from
// the same start; a bouncing mine or flash bomb drifts apart (20 ft in run x3), an arrow can stick a little
// elsewhere. The other copy puts its twin back on our shot's track at every report; the last one is where ours
// came to rest. Run from the player's script: a shot's own scripts can restart (a mine arming lost its timer, x7).
function TfcTrackTick(plr)
{
    local T = ::TfcNet.tracking, done = [];
    foreach (o, s in T) {
        if (!Object.Exists(o) || Link.AnyExist("Contains", 0, o)) { done.append(o); continue; }   // gone or picked up
        local v = vector();
        try { Physics.GetVelocity(o, v); } catch (e) { TfcQuiet(e, __WHERE__); }
        local p = Object.Position(o), f = Object.Facing(o), still = v.Length() <= 0.3;
        // v18: every report carries its sequence number (the other copy ignores older ones: unreliable messages can
        // arrive out of order), and the rest report goes 3 times, 0.3 s apart (it is the one that counts)
        if ("rest" in s) {
            s.rest++;
            if (s.rest == 3 || s.rest == 6) Networking.Broadcast(plr, "TfcShotRest", false, s.restMsg);
            if (s.rest >= 6) done.append(o);
            continue;
        }
        if ((still && s.still) || s.n >= 120) {
            s.restMsg <- format("%d %.3f %.3f %.3f %.2f %.2f %.2f %d", o, p.x, p.y, p.z, f.x, f.y, f.z, s.n);
            Networking.Broadcast(plr, "TfcShotRest", false, s.restMsg);
            s.rest <- 0;
            continue;
        }
        if (!still) Networking.Broadcast(plr, "TfcShotRest", false, format("%d %.3f %.3f %.3f %.2f %.2f %.2f %.3f %.3f %.3f %d",
                                                                          o, p.x, p.y, p.z, f.x, f.y, f.z, v.x, v.y, v.z, s.n));
        s.still = still; s.n++;
    }
    foreach (o in done) delete T[o];
    return T.len() > 0;
}

// v16: the other player's thrown item came to rest: its twin here goes to the same spot (two copies roll a mine
// their own way: in run x3 they ended up 20 ft apart, and the guards only walk into the owner's world)
function TfcShotRest(d)
{
    local p = split(d.tostring(), " ");
    if (p.len() < 7 || !("twins" in ::TfcNet)) return;
    local id = p[0].tointeger();
    if (!(id in ::TfcNet.twins)) return;
    local o = ::TfcNet.twins[id][0];
    // gone, picked up, or its id already reused by something else (a spark shower took a flare twin's id, run s2m)
    if (!Object.Exists(o) || Object.Archetype(o) != ::TfcNet.twins[id][1] || Link.AnyExist("Contains", 0, o)) { delete ::TfcNet.twins[id]; return; }
    local pos = vector(p[1].tofloat(), p[2].tofloat(), p[3].tofloat()), fac = vector(p[4].tofloat(), p[5].tofloat(), p[6].tofloat());
    local off = (Object.Position(o) - pos).Length(), flying = p.len() >= 10;
    // v18: reports can arrive late or twice: keep the newest; once at rest, no more flight
    local n = (p.len() == 8 || p.len() == 11) ? p[p.len() - 1].tointeger() : -1;
    if (!("shotSeq" in ::TfcNet)) ::TfcNet.shotSeq <- {};
    if (id in ::TfcNet.shotSeq) {
        local q = ::TfcNet.shotSeq[id];
        if (q.rested && flying) return;
        if (n >= 0 && n < q.n) return;
        if (q.rested && !flying && n == q.n) return;   // a repeat of the rest report already applied
    }
    ::TfcNet.shotSeq[id] <- { n = n, rested = !flying };
    // its rope already hangs where it stuck: leave it (v18: also a vine arrow whose vine hangs - tp_vinearrows.nut)
    if (!flying && (Object.InheritsFrom(o, "RopeArrow") || (("TPVine" in getroottable()) && ::TPVine.Hung(o)))) return;
    Object.Teleport(o, pos, fac);
    try { Physics.SetVelocity(o, flying ? vector(p[7].tofloat(), p[8].tofloat(), p[9].tofloat()) : vector()); } catch (e) { TfcQuiet(e, __WHERE__); }
    if (!("trackOff" in ::TfcNet)) ::TfcNet.trackOff <- {};
    if (flying) { if (!(id in ::TfcNet.trackOff) || off > ::TfcNet.trackOff[id]) ::TfcNet.trackOff[id] <- off; }
    else TfcNetLog(format("shot: %s %d rests where the other player's did (%.1f %.1f %.1f); it was %.2f ft off, at most %.2f ft in flight",
                          Object.GetName(Object.Archetype(o)), o, pos.x, pos.y, pos.z, off, (id in ::TfcNet.trackOff) ? ::TfcNet.trackOff[id] : 0.0));
}

// ---- v18: frob claims ---------------------------------------------------------------------------------
// A crystal or footlocker runs its frob on the frobber's own machine, and a door both players click at once
// toggles twice. When our player starts using one (button down), the other copy is told and locks its copy for a
// moment (FrobInfo World Action 0 on that machine only). If both start before hearing of each other, the host's
// use stands: the client locks its own before the button comes up. Messages go through the player objects.
::TfcClaims <- { pressed = {}, locked = {} };

function TfcClaimLock(o, secs)
{
    if (!Object.Exists(o) || (o in ::TfcClaims.locked)) return;
    local wa = 0;
    try { wa = Property.Get(o, "FrobInfo", "World Action"); wa = (wa == null) ? 0 : wa.tointeger(); } catch (e) { return; }
    if (wa == 0) return;
    try { Property.SetLocal(o, "FrobInfo", "World Action", 0); } catch (e) { TfcNetLog("ERROR (claim): can't lock " + o + ": " + e); return; }
    ::TfcClaims.locked[o] <- wa;
    // v19: the old value rides in the timer: a save made during the lock keeps the 0 and the timer, but a load
    // starts with an empty table, and the door / chest / crystal stayed locked for good
    SetOneShotTimer(::TfcNet.player, "TfcUnclaim", secs, o + " " + wa);
}

function TfcClaimUnlock(d)   // timer data "obj worldAction"
{
    local p = split(d.tostring(), " "), o = p[0].tointeger(), wa = null;
    if (o in ::TfcClaims.locked) { wa = ::TfcClaims.locked[o]; delete ::TfcClaims.locked[o]; }
    else if (p.len() > 1) {   // after a load: put it back only if it is still locked
        local now = null;
        try { now = Property.Get(o, "FrobInfo", "World Action"); } catch (e) { TfcQuiet(e, __WHERE__); }
        if (now == null || now.tointeger() == 0) wa = p[1].tointeger();
    }
    if (wa != null && Object.Exists(o)) try { Property.SetLocal(o, "FrobInfo", "World Action", wa); } catch (e) { TfcQuiet(e, __WHERE__); }
}

function TfcClaimFromPartner(o)   // the partner started using o
{
    if (!Object.Exists(o)) return;
    local door = Object.InheritsFrom(o, "Door"), mine = o in ::TfcClaims.pressed;
    if (mine && TfcMe() == 1) { TfcNetLog("claim: " + o + " - both at once, the host's use stands"); return; }
    TfcClaimLock(o, door ? 1.0 : 3.0);
    TfcNetLog("claim: the partner uses " + o + " " + Object.GetName(Object.Archetype(o)) + (mine ? " - both at once, the host's use stands" : "") + ", locked here");
}

// ---- 0.4.1: door and lock sync ----------------------------------------------------------------------
// Doors are hosted: a frob on the client goes to the host and the host's door state comes back. A door opened
// or closed by a script on the client (Door.OpenDoor from another mod, a client-side trigger) moved only the
// client's copy, and a lock unlocked there stayed locked on the host. Now both copies poll every door's target
// (open or closed) and every lock's Locked value with the lid poll. The host is the authority: each change of
// its value goes to the client with a sequence number (TfcSyncAt). When the client's value differs from the
// host's for SYNC_SETTLE ms, whichever changed last wins: a change made here (after the host's last word) is
// sent to the host as a request (TfcSyncReq) with the sequence number it was based on, otherwise this copy
// follows the host (a missing mirror, or a lock the engine doesn't copy). The host applies a request only if
// nothing changed there since (same sequence number); otherwise it answers with its value and the client follows.
// Keys: "d<id>" door target, "l<id>" Locked. Halted doors (blocked half way) are left as they were.
::TfcSync <- { keys = {}, SETTLE = 500, WAIT = 1500 };

function TfcSyncVal(kind, o)
{
    if (!Object.Exists(o)) return null;
    if (kind == "d") {
        local s = -1;
        try { s = Door.GetDoorState(o); } catch (e) { return null; }
        return (s == 0 || s == 2) ? 0 : (s == 1 || s == 3) ? 1 : null;   // closed/closing, open/opening; halt: none
    }
    local v = null;
    try { v = Property.Get(o, "Locked"); } catch (e) { return null; }
    return (v == null) ? null : (v ? 1 : 0);
}

function TfcSyncTrack(kind, o)
{
    local k = kind + o;
    if (k in ::TfcSync.keys) return ::TfcSync.keys[k];
    local v = TfcSyncVal(kind, o);
    local e = { kind = kind, o = o, last = v, host = v, seq = 0, hostAt = 0, localAt = 0, pend = null, pendAt = 0, waitUntil = 0 };
    ::TfcSync.keys[k] <- e;
    return e;
}

function TfcSyncEntry(k)   // a key from a message: tracked on the spot if this copy hadn't listed it
{
    if (k in ::TfcSync.keys) return ::TfcSync.keys[k];
    if (k.len() < 2 || (k[0] != 'd' && k[0] != 'l')) return null;
    local o = k.slice(1).tointeger();
    return Object.Exists(o) ? TfcSyncTrack(k.slice(0, 1), o) : null;
}

function TfcSyncName(e) { return (e.kind == "d" ? "door " : "lock ") + e.o + " " + Object.GetName(Object.Archetype(e.o)); }

// Set a value on this copy. On the client a door moves only here (Door.OpenDoor doesn't go through the host)
// and a proxy needs SetLocal (a plain Set is forwarded to the owner).
function TfcSyncApply(e, v)
{
    if (e.kind == "d") {
        if (v) Door.OpenDoor(e.o); else Door.CloseDoor(e.o);
    } else if (Networking.IsProxy(e.o)) {
        try { Property.SetLocal(e.o, "Locked", "", v == 1); } catch (x) { Property.SetLocal(e.o, "Locked", v == 1); }
    } else Property.SetSimple(e.o, "Locked", v == 1);
}

function TfcSyncSend(msg, k, v, n)
{
    try { Networking.Broadcast(::TfcNet.player, msg, false, k + " " + v + " " + n); } catch (x) { TfcNetLog("ERROR (sync): can't send " + msg + ": " + x); }
}

function TfcSyncPoll()
{
    if (!::TfcNet.player || Networking.NumPlayers() < 2 || TfcPartnerAway()) return;
    local host = TfcMe() == 1, now = Engine.SimTime();
    // locks first: a door unlocked and opened here (a key used by script, then Door.OpenDoor) must reach the host
    // unlocked before the request to open it
    foreach (pass in ["l", "d"])
    foreach (k, e in ::TfcSync.keys) {
        if (e.kind != pass) continue;
        local v = TfcSyncVal(e.kind, e.o);
        if (v == null) continue;
        if (v != e.last) {
            e.last = v;
            if (host) {
                if (v != e.host) { e.host = v; e.seq++; TfcSyncSend("TfcSyncAt", k, v, e.seq + " 0"); }
                continue;
            }
            e.localAt = now;
        }
        if (host) continue;
        if (v == e.host) { e.pend = null; continue; }
        if (e.pend != v) { e.pend = v; e.pendAt = now; continue; }   // differs: wait until it has held SETTLE ms
        if (now - e.pendAt < ::TfcSync.SETTLE || now < e.waitUntil) continue;
        e.waitUntil = now + ::TfcSync.WAIT;
        if (e.localAt > e.hostAt) {
            TfcNetLog("sync: " + TfcSyncName(e) + " is " + v + " here, " + e.host + " at the host (seq " + e.seq + "): asking the host");
            TfcSyncSend("TfcSyncReq", k, v, e.seq);
        } else {
            try { TfcSyncApply(e, e.host); } catch (x) { TfcNetLog("ERROR (sync): can't set " + TfcSyncName(e) + ": " + x); }
            local now2 = TfcSyncVal(e.kind, e.o);
            TfcNetLog("sync: " + TfcSyncName(e) + " follows the host: " + v + " -> " + e.host + " (now " + now2 + ")");
        }
    }
}

function TfcSyncFromClient(d)   // host: the client asks for a value ("key value seq")
{
    local p = split(d.tostring(), " ");
    if (p.len() < 3) return;
    local e = TfcSyncEntry(p[0]);
    if (e == null) return;
    local v = p[1].tointeger(), seen = p[2].tointeger(), cur = TfcSyncVal(e.kind, e.o);
    if (seen == e.seq && cur != null && cur != v) {
        try { TfcSyncApply(e, v); } catch (x) { TfcNetLog("ERROR (sync): can't set " + TfcSyncName(e) + ": " + x); }
        local now = TfcSyncVal(e.kind, e.o);
        TfcNetLog("sync: the client set " + TfcSyncName(e) + " to " + v + " (was " + cur + ", now " + now + ")");
        if (now != null && now != e.host) { e.last = now; e.host = now; e.seq++; TfcSyncSend("TfcSyncAt", p[0], now, e.seq + " 0"); return; }
    } else if (seen != e.seq) TfcNetLog("sync: the client's " + TfcSyncName(e) + " = " + v + " came after a change here (seq " + seen + " < " + e.seq + "): the host's " + cur + " stands");
    TfcSyncSend("TfcSyncAt", p[0], (cur == null) ? e.host : cur, e.seq + " 1");
}

function TfcSyncFromHost(d)   // client: the host's value ("key value seq reply")
{
    local p = split(d.tostring(), " ");
    if (p.len() < 3) return;
    local e = TfcSyncEntry(p[0]);
    if (e == null) return;
    local seq = p[2].tointeger();
    if (seq < e.seq) return;   // older than what we have
    e.host = p[1].tointeger(); e.seq = seq; e.hostAt = Engine.SimTime(); e.waitUntil = 0;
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

// ---- player death in co-op ------------------------------------------------------------------------
// Settings (config/tp_coop.json, Saved Games/tp_coop.json laid over it; the host's values are used by both):
//   onDeath "endMission" | "watch" | "respawn", respawnDelay (s), respawnAt "partner" | "start" | "deathSpot".
// The game's own death would fail the mission a few seconds later (a script timer calls EndMission). The
// proxy (v8) gives us console commands, run with Debug.Command:
//   tfcoop_hold_death 1|0  refuse EndMission while the local player is dead
//   tfcoop_revive          player mode back to standing, body rebuilt, death fade lifted
//   tfcoop_unfade          lift the death fade only (to watch the other player)
// Each machine handles its own player's death and tells the other one (TfcDead / TfcAlive broadcasts).
// v14 HUD state (the HUD itself is further down, before ZZCoopNet)
::TfcHud <- { marker = "both", dist = true, msgs = [], bms = null, live = false, name = "", seen = true, seenAt = 0, drawn = 0,
              logged = {}, fontBm = null, fontK = 0.0, compBm = null, compK = 0.0,
              // the view's projection (canvas units), measured from WorldToScreen while the camera holds still
              fx = 0.0, fy = 0.0, cx = 0.0, cy = 0.0, calN = 0, lastCam = null,
              ang = null, angAt = 0, shownM = -1.0 };

function TfcHudSetMarker(v, from)
{
    if (typeof v == "string" && ["both", "tag", "arrow", "none"].find(v) != null) ::TfcHud.marker = v;
    else TfcNetLog("settings (" + from + "): partnerMarker \"" + v + "\" is not both, tag, arrow or none - ignored");
}

function TfcHudSetDistance(v, from)
{
    if (typeof v == "string" && (v == "on" || v == "off")) ::TfcHud.dist = (v == "on");
    else TfcNetLog("settings (" + from + "): partnerDistance \"" + v + "\" is not on or off - ignored");
}

// v17 partner avatar: what we report about ourselves, what the partner reported
::TfcAv <- { skin = "garrett", colour = "original", sent = "", pSkin = "garrett", pWeap = "sword", applied = "", appliedAv = 0, dir = 0, act = "",
             carryObj = 0, standin = 0, carryLink = 0, carryPending = 0, dropHold = 0, dropAt = 0 };

::TfcDeath <- { mode = "endMission", delay = 10.0, at = "partner", dead = false, partnerDead = false, ending = false,
                start = null, startH = 0.0, deathSpot = null, trail = [], cam = 0, camLink = 0, fromHost = false,
                view = "thirdPerson", dist = 4.0, height = 2.5, lookReq = false, hidAv = 0,
                // v18: life = our deaths + respawns (odd = dead); pLife = the partner's, from their messages and their
                // avatar heartbeat (TfcAvState, every second). A lost or late TfcDead / TfcAlive is put right by the next
                // heartbeat, and anything older than what we know is ignored. ended: EndMission already called.
                life = 0, pLife = 0, ended = false };

function TfcDeathApply(st, from)
{
    local D = ::TfcDeath;
    foreach (k, v in st) {
        if (k.len() > 0 && k[0] == '_') continue;
        if (k == "onDeath") {
            if (typeof v == "string" && ["endMission", "watch", "respawn"].find(v) != null) D.mode = v;
            else TfcNetLog("settings (" + from + "): onDeath \"" + v + "\" is not endMission, watch or respawn - ignored");
        } else if (k == "respawnDelay") {
            if (typeof v == "integer" || typeof v == "float") D.delay = (v < 3) ? 3.0 : (v > 300) ? 300.0 : v.tofloat();
            else TfcNetLog("settings (" + from + "): respawnDelay must be a number - ignored");
        } else if (k == "respawnAt") {
            if (typeof v == "string" && ["partner", "start", "deathSpot"].find(v) != null) D.at = v;
            else TfcNetLog("settings (" + from + "): respawnAt \"" + v + "\" is not partner, start or deathSpot - ignored");
        } else if (k == "watchView") {     // your own choice (not taken from the host)
            if (typeof v == "string" && ["thirdPerson", "firstPerson"].find(v) != null) D.view = v;
            else TfcNetLog("settings (" + from + "): watchView \"" + v + "\" is not thirdPerson or firstPerson - ignored");
        } else if (k == "watchDistance" || k == "watchHeight") {
            if (typeof v == "integer" || typeof v == "float") {
                if (k == "watchDistance") D.dist = (v < 2) ? 2.0 : (v > 20) ? 20.0 : v.tofloat();
                else D.height = (v < -2) ? -2.0 : (v > 10) ? 10.0 : v.tofloat();
            } else TfcNetLog("settings (" + from + "): " + k + " must be a number - ignored");
        } else if (k == "partnerMarker") TfcHudSetMarker(v, from);   // your own choice
        else if (k == "partnerDistance") TfcHudSetDistance(v, from);   // your own choice
        else if (k == "skin" || k == "colour") {   // your own choice (checked against ::TFC_SKINS when used)
            if (typeof v == "string") ::TfcAv[k] = v;
            else TfcNetLog("settings (" + from + "): " + k + " must be a name - ignored");
        }
        else if (k == "gold" || k == "shop" || k == "upnp" || k == "shareSettings" || k == "confirmLoad") {}   // the proxy reads these
        else TfcNetLog("settings (" + from + "): unknown setting \"" + k + "\" - ignored");
    }
}

if ("TPConfig" in getroottable()) {
    local cfg = ::TPConfig.Load("[COOP]", ::TPConfig.Root(), "tp_coop.json");
    if ("settings" in cfg) TfcDeathApply(cfg.settings, "settings file");
} else print("[COOP] settings reader (tp_config.nut) missing - co-op death uses its defaults");

// The client takes the host's settings ("mode delay at"), so both machines agree.
function TfcDeathFromHost(d)
{
    local p = split(d.tostring(), " ");
    if (p.len() < 3) return;
    local D = ::TfcDeath, was = D.mode + " " + D.delay + " " + D.at;
    TfcDeathApply({ onDeath = p[0], respawnDelay = p[1].tofloat(), respawnAt = p[2] }, "host");
    if (!D.fromHost || was != D.mode + " " + D.delay + " " + D.at) TfcNetLog("death: using the host's settings: " + D.mode + " " + D.delay + " s " + D.at);
    D.fromHost = true;
}

function TfcPartnerAvatar()
{
    // v21: kept from while both were there: once the host has gone the client is player 1 and player 1's object
    // is no longer the host's avatar (run v11: the host's figure stayed standing, "avatar 0 hidden")
    if (Networking.NumPlayers() >= 2) {
        local other = (TfcMe() == 1) ? 2 : 1, av = Networking.PlayerNumToObj(other);
        if (av && Object.Exists(av) && av != ::TfcNet.player) { ::TfcNet.avKnown <- av; return av; }
    }
    if ("avKnown" in ::TfcNet && Object.Exists(::TfcNet.avKnown) && ::TfcNet.avKnown != ::TfcNet.player) return ::TfcNet.avKnown;
    return 0;
}

// v19: the partner's name for messages ("Player Two has left the game.")
function TfcPartnerName()
{
    if (::TfcHud.name != "") return ::TfcHud.name;
    if (("name" in ::TfcLink) && ::TfcLink.name != "") return ::TfcLink.name;
    local p = TfcPartnerInfo();
    return (p != null && p.name != "") ? p.name : "The other player";
}

// the same in the middle of a sentence ("You can watch the other player.")
function TfcPartnerMid()
{
    local n = TfcPartnerName();
    return (n == "The other player") ? "the other player" : n;
}

function TfcPartnerAway() { return ("partnerAway" in ::TfcNet) && ::TfcNet.partnerAway; }

// v20: an object the script makes for itself: local only (a networked one is copied to the partner) and marked,
// so the copies a host save took along are removed when a mission starts (TfcTempSweep)
function TfcTempMake(arch)
{
    local o = Object.BeginCreate(arch);
    if (!o) return 0;
    Property.SetSimple(o, "NetworkCategory", 0);
    Object.AddMetaProperty(o, "TFC_Temp");
    Object.EndCreate(o);
    return o;
}

function TfcTempSweep()
{
    local mp = Object.Named("TFC_Temp"), n = 0;
    if (!mp) return;
    local A = ::TfcAv, keep = {};   // ones this run already made (a partner message can come first)
    foreach (k in ["held", "belt", "bow", "standin"]) if ((k in A) && A[k]) keep[A[k]] <- true;
    if ("koSrc" in ::TfcNet) keep[::TfcNet.koSrc] <- true;
    if (::TfcDeath.cam) keep[::TfcDeath.cam] <- true;
    for (local i = 1; i < 12000; i++)
        if (!(i in keep) && Object.Exists(i) && Object.HasMetaProperty(i, "TFC_Temp")) { Object.Destroy(i); n++; }
    if (n) TfcSlog("temp: " + n + " leftover helper objects from the save removed");
}

// v19: the partner left the mission or the game. Their avatar stayed standing where they were (the game keeps a
// player's avatar until the session drops them): hide it here with everything on it, and no name tag or arrow.
function TfcHidePartner(why)
{
    ::TfcNet.partnerAway <- true;
    ::TfcNet.awayAt <- Engine.SimTime();
    ::TfcHud.live = false;
    local av = TfcPartnerAvatar();
    try { TfcAvCarryClear(); } catch (e) { TfcQuiet(e, __WHERE__); }
    foreach (slot in ["held", "belt", "bow"]) try { TfcAvHeld(av, slot, "", 0, ""); } catch (e) { TfcQuiet(e, __WHERE__); }
    Debug.Command("tfcoop_avtags", "off");
    ::TfcAv.holding <- false; ::TfcAv.stance <- false;
    if (av) TfcSetRenderType(av, 1);
    if (av) { ::TfcNet.awayPos <- Object.Position(av); ::TfcNet.awayH <- Object.Facing(av).z; }   // where they stood (tests)
    // v20: hidden isn't gone for the guards: with the host far off, a guard 5 ft from the hidden avatar went to full
    // alert in a second and stayed (runs g4/g5). Moving the avatar doesn't last (the game puts a remote player's
    // avatar back where they last were, g3) and a zero AI_Visibility changes nothing (g5). Guards fight by team:
    // the hidden avatar goes to the servants' team (Neutral), here only.
    local team = "untouched";
    if (av && !(("TFC_TEST" in getroottable()) && ::TFC_TEST == "guard2raw")) {
        local was = Property.Get(av, "AI_Team");
        try { Property.SetLocal(av, "AI_Team", "", 1); } catch (e) { try { Property.SetLocal(av, "AI_Team", 1); } catch (e2) { team = "error " + e2; } }
        if (team == "untouched") team = was + " -> " + Property.Get(av, "AI_Team");
    }
    TfcSlog("partner away (" + why + "): avatar " + av + " hidden; team " + team);
}

// v20: the partner came back into this mission: their avatar as it was
function TfcShowPartner()
{
    ::TfcNet.partnerAway <- false;
    local av = TfcPartnerAvatar();
    if (av) {
        TfcSetRenderType(av, 0);
        try { Property.SetLocal(av, "AI_Team", "", 0); } catch (e) { try { Property.SetLocal(av, "AI_Team", 0); } catch (e2) { TfcQuiet(e2, __WHERE__); } }   // Good, as players are
    }
    ::TfcAv.applied = "";   // dress it again (TfcAvLook)
    TfcSay(TfcPartnerName() + " has joined the game.", 4000, "wait");
    TfcSlog("partner back in the mission: avatar " + av + " shown");
}

// A dead player is out of the fight, but nothing told the AIs (on your own the game's death ends the mission, so it
// never had to): a zombie kept swinging at the host's body until he came back (run cd2). On the host, where the AIs
// are real, a dead player goes to the servants' team (Neutral), as a partner who left does (TfcHidePartner), and
// back to the players' team (Good) on coming back. Only here: the other machine's AIs are copies.
function TfcDownTeam(o, down, why)
{
    if (TfcMe() != 1 || !o || !Object.Exists(o)) return;
    if (!down && o != ::TfcNet.player && TfcPartnerAway()) return;   // gone from the mission: stays Neutral
    local t = down ? 1 : 0;
    try { Property.SetLocal(o, "AI_Team", "", t); } catch (e) { try { Property.SetLocal(o, "AI_Team", t); } catch (e2) { TfcQuiet(e2, __WHERE__); } }
    local now = -1;
    try { now = Property.Get(o, "AI_Team"); } catch (e) { TfcQuiet(e, __WHERE__); }
    TfcSlog("death: " + why + " - " + o + " on team " + now + (down ? " (out of the fight)" : ""));
}

// a spot the other player passed through at least 2 s ago and is now 2.5 ft or more away from (open floor)
function TfcPartnerSpot()
{
    local av = TfcPartnerAvatar(), t = ::TfcDeath.trail;
    if (!av) return null;
    local now = Object.Position(av);
    for (local i = t.len() - 3; i >= 0; i--) if ((t[i] - now).Length() >= 2.5) return t[i];
    return null;
}

// Watching the other player: a marker riding their avatar, the camera on the marker.
//   thirdPerson: behind them (watchDistance back, watchHeight up, a little to the right)
//   firstPerson: at their eyes, their model hidden here, their camera pitch sent 10 times a second (TfcLook)
function TfcWatchPartner(plr)
{
    local D = ::TfcDeath, av = TfcPartnerAvatar();
    if (!av || D.cam) return;
    local cam = TfcTempMake(Object.Named("Marker"));   // v20: local only, cleared on load
    Object.Teleport(cam, Object.Position(av), Object.Facing(av));
    local first = (D.view == "firstPerson");
    try {
        local l = Link.Create(LinkTools.LinkKindNamed("DetailAttachement"), cam, av);
        LinkTools.LinkSetData(l, "Type", 0);
        LinkTools.LinkSetData(l, "rel pos", first ? vector(0.4, 0, 1.6) : vector(-D.dist, -1.5, D.height));
        LinkTools.LinkSetData(l, "rel rot", vector(0, 0, 0));
        D.camLink = l;
    } catch (e) { TfcNetLog("ERROR (death): camera marker not attached: " + e); Object.Destroy(cam); return; }
    D.cam = cam;
    if (first) {
        TfcSetRenderType(av, 1);   // not rendered here (we are inside their head)
        D.hidAv = av;
        Networking.Broadcast(plr, "TfcLookReq", false, "1");
    }
    Camera.DynamicAttach(cam);
    TfcNetLog("death: watching the other player (" + D.view + ")");
}

// RenderType on a proxy, on this machine only (1 = not rendered, 0 = normal)
function TfcSetRenderType(o, v)
{
    try { Property.SetLocal(o, "RenderType", "", v); return; } catch (e) { TfcNetLog("death: SetLocal with field: " + e); }
    try { Property.SetLocal(o, "RenderType", v); } catch (e) { TfcNetLog("death: SetLocal without field: " + e); }
}

// the other player's camera pitch (first person watching)
function TfcApplyLook(d)
{
    local D = ::TfcDeath;
    if (!D.camLink || D.view != "firstPerson") return;
    try { LinkTools.LinkSetData(D.camLink, "rel rot", vector(0, d.tofloat(), 0)); } catch (e) { TfcQuiet(e, __WHERE__); }
}

function TfcStopWatching(plr = 0)
{
    local D = ::TfcDeath;
    try { if (D.cam) Camera.CameraReturn(D.cam); } catch (e) { TfcQuiet(e, __WHERE__); }
    try { if (Camera.IsRemote()) Camera.ForceCameraReturn(); } catch (e) { TfcQuiet(e, __WHERE__); }
    if (D.cam && Object.Exists(D.cam)) Object.Destroy(D.cam);
    if (D.hidAv && Object.Exists(D.hidAv)) TfcSetRenderType(D.hidAv, 0);
    if (D.hidAv && plr) Networking.Broadcast(plr, "TfcLookReq", false, "0");
    D.cam = 0; D.camLink = 0; D.hidAv = 0;
}

function TfcEndMissionNow(why)
{
    if (::TfcDeath.ended) return;   // v18: both machines may decide it (both dead at once)
    ::TfcDeath.ended = true;
    TfcStopWatching(::TfcNet.player);
    Debug.Command("tfcoop_hold_death", "-1");
    TfcNetLog("death: " + why);
    DarkGame.EndMission();
}

function TfcRespawn(plr)
{
    local D = ::TfcDeath, spot = null, how = D.at;
    if (how == "partner") { spot = TfcPartnerSpot(); if (spot == null) how = "deathSpot"; }
    if (how == "start") { spot = D.start; if (spot == null) how = "deathSpot"; }
    if (spot == null) { spot = D.deathSpot; how = "deathSpot"; }
    TfcStopWatching(plr);
    Debug.Command("tfcoop_revive");
    try { Damage.Resurrect(plr, 0); } catch (e) { TfcQuiet(e, __WHERE__); }
    local mx = Property.Get(plr, "MAX_HP");
    Property.SetSimple(plr, "HitPoints", (mx == null) ? 15 : mx);
    Object.Teleport(plr, spot + vector(0, 0, 0.5), vector(0, 0, (how == "start") ? D.startH : Object.Facing(plr).z));
    Debug.Command("tfcoop_hold_death", "0");
    TfcDownTeam(plr, false, "we're back");
    D.dead = false;
    D.life++;
    Networking.Broadcast(plr, "TfcAlive", false, how + " " + D.life);
    if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "die_body") {   // test: die again (tag candidates)
        if (!("bodyDeaths" in ::TfcNet)) ::TfcNet.bodyDeaths <- 1;
        if (++::TfcNet.bodyDeaths <= 4) PostMessage(plr, "TfcKillAgain");
    }
    TfcNetLog("death: respawned at " + how + " " + spot + ", hp " + Property.Get(plr, "HitPoints"));
}

// ---- the co-op proxy's link file --------------------------------------------------------------------
// The proxy (dxgi.dll) writes Saved Games/.../tfcoop_link_p<player number>.txt: "<seq> <state>". Read every
// second; each new seq is acted on once. A state already there when the mission starts belongs to an
// earlier mission and is skipped.
::TfcLink <- { seq = -1, ending = false, endAt = 0 };

function TfcLinkRead()
{
    local text = null;
    try { text = ::TPConfig.ReadText("user:tfcoop_link_p" + TfcMe() + ".txt"); } catch (e) { return null; }
    local sp = text.find(" ");
    if (sp == null) return null;
    local seq = 0;
    try { seq = text.slice(0, sp).tointeger(); } catch (e) { return null; }
    // v20: "<seq> <state>" then the partner's name on the next line
    local rest = text.slice(sp + 1), nl = rest.find("\n"), name = "";
    if (nl != null) { name = strip(rest.slice(nl + 1)); rest = rest.slice(0, nl); }
    return { seq = seq, state = strip(rest), name = name };
}

// The other player is gone (game lost, or left the mission). The host owns the guards and the world, so it
// can carry on alone. On the client the guards only move on the host's computer: the mission ends.
function TfcPartnerGone(plr, how)
{
    local D = ::TfcDeath;
    D.lookReq = false;   // v19: nobody watches through our eyes any more (the 10 Hz camera messages went on)
    ::TfcNet.waitShown = false;   // v19: and no "<name> is in the mission too" after this
    // v19: key "wait": replaces a "waiting for <name>" line still up from the mission start
    local name = TfcPartnerName();
    try { TfcHidePartner(how); } catch (e) { TfcNetLog("ERROR (hide partner): " + e); }
    if (TfcMe() == 1) {
        TfcSay(name + ((how == "out") ? " has left the mission." : " has left the game."), 6000, "wait");
        D.mode = "endMission";   // alone again: dying ends the mission, as in the original game
        if (D.dead) TfcEndMissionNow("partner gone while this player was dead");
    } else if (!::TfcLink.ending) {
        ::TfcLink.ending = true;
        // the guards only move on the host's computer: the client's mission can't go on
        TfcSay(name + " has left the game. The mission is over.", 8000, "wait");
        ::TfcLink.endAt = ::TfcNet.tick + 7;   // TfcLinkPoll ends the mission then
    }
    TfcNetLog("link: partner " + how);
    TfcSlog("link: partner " + how + " - " + name);
}

function TfcLinkPoll(plr)
{
    if (::TfcLink.endAt && ::TfcNet.tick >= ::TfcLink.endAt) { ::TfcLink.endAt = 0; TfcEndMissionNow("the host left"); }
    local L = TfcLinkRead();
    if (L == null) return;
    if (L.name != "") ::TfcLink.name <- L.name;   // v20: for the leave lines (the partner file is empty by then)
    if (::TfcLink.seq < 0) {   // first read of this mission
        ::TfcLink.seq = L.seq;
        // v20: the proxy writes "start" as this mission begins (before the network pause lets scripts run), so a
        // "gone"/"out" here is this mission's: the partner was lost or backed out while it loaded
        if (L.state == "gone" || L.state == "out") TfcPartnerGone(plr, L.state);
        return;
    }
    if (L.seq == ::TfcLink.seq) return;
    ::TfcLink.seq = L.seq;
    local st = L.state;
    if (st == "gone" || st == "out") TfcPartnerGone(plr, st);
    else if (st == "end success" && TfcMe() != 1 && !::TfcLink.ending) {
        ::TfcLink.ending = true;
        TfcNetLog("link: the host completed the mission");
        Quest.Set("MISSION_COMPLETE", 1, eQuestDataType.kQuestDataMission);
        DarkGame.EndMission();
    }
    else if (st == "end fail" && TfcMe() != 1 && !::TfcLink.ending) {
        ::TfcLink.ending = true;
        TfcEndMissionNow("the host's mission ended");
    }
    // v19: the menu line stays until the host is back (it went after 5 s while the guards stayed frozen)
    else if (st == "hostmenu") TfcSay("The host is in the game menu. The guards are frozen until they're back.", 600000, "host");
    else if (st == "hostback") TfcSay("The host is back.", 2500, "host");
    else if (st == "nosave") TfcSay("In co-op only the host can save.", 4000);
    else if (st == "noload") TfcSay("In co-op only the host can load a save.", 4000);
    // v37: the host's load or restart for both players
    else if (st == "hostrestart") TfcSay(TfcPartnerName() + " is restarting the mission. You join them when it begins.", 600000, "host");
    else if (st == "loadagain") TfcSay("Press quick load again to load the quick save for both players.", 3000, "load");
    else if (st == "loadwait") TfcSay("Wait until " + TfcPartnerMid() + " is in the mission, then load.", 4000, "load");
    else if (st == "reloadfail") TfcSay("The load for both players didn't happen. You are both still in the mission.", 6000, "load");
    else if (st == "loadfailhere") TfcSay("Your game couldn't load that save.", 6000, "load");
}

// The mission being played, as the Co-op pages show it: "Lord Bafford's Manor, Expert".
// the number in the map file's name (miss14.mis -> 14), or -1
function TfcMapNumber()
{
    local n = -1;
    try {
        local s = string(); Version.GetMap(s);
        local map = s.tostring().tolower(), i = map.find("miss");
        if (i != null) {
            local digits = "";
            for (local j = i + 4; j < map.len() && map[j] >= '0' && map[j] <= '9'; j++) digits += map[j].tochar();
            if (digits.len()) n = digits.tointeger();
        }
    } catch (e) { TfcQuiet(e, __WHERE__); }
    return n;
}

// Completing this mission ends the campaign: its MISSFLAG.STR flags hold "end" (the Maw: "no_loadout,cutscene,end,credits";
// fan missions use the same file)
function TfcFinalMission()
{
    local n = TfcMapNumber(), flags = "";
    if (n <= 0) return false;
    try { flags = Data.GetString("missflag", "miss_" + n, "", "strings"); } catch (e) { return false; }
    foreach (f in split(flags.tolower(), ", ")) if (f == "end") return true;
    return false;
}

function TfcMissionText()
{
    local n = TfcMapNumber(), title = "";
    if (n > 0) try { title = Data.GetString("titles", "title_" + n, "", "strings"); } catch (e) { title = ""; }
    if (title == "" && n > 0) title = "Mission " + n;
    local diff = "";
    try { diff = ["Normal", "Hard", "Expert"][Quest.Get("difficulty")]; } catch (e) { TfcQuiet(e, __WHERE__); }
    return (diff == "") ? title : title + ", " + diff;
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
    else if (t == 7 && me == 2 && ::TFC_TEST.find("stats") == 0)   // step away from the host's avatar (it shares the start spot)
        Object.Teleport(plr, Object.ObjectToWorld(plr, vector(8.0, 0, 0)), Object.Facing(plr));
    else if (t == 9 && me == 1 && ::TFC_TEST.find("stats") == 0) TfcStatsGuard(plr);
    else if (t == 5 && me == 2 && ::TFC_TEST == "statsk") {   // one knockout from both thresholds (50 knockouts, 10 aerials)
        Quest.Set("DrSCmKnockout", 49, eQuestDataType.kQuestDataCampaign); Quest.Set("DrSCmAerials", 9, eQuestDataType.kQuestDataCampaign);
        TfcSlog("stats test: client's campaign knockouts 49, aerials 9");
    }
    else if (t == 8 && me == 2 && ::TFC_TEST.find("stats") == 0) {   // where the client really looks, for the host
        local cp = Camera.GetPosition(), cf = Camera.GetFacing();
        Networking.Broadcast(plr, "TfcAim", false, format("%f %f %f %f", cp.x, cp.y, cp.z, cf.z));
        TfcSlog(format("stats test: client aims from %.1f %.1f %.1f heading %.1f", cp.x, cp.y, cp.z, cf.z));
    }
    else if (t == 15 && ::TFC_TEST.find("stats") == 0) TfcStatsLog("before the end");
    else if (t >= 9 && t <= 16 && me == 1 && ("statsGuard" in ::TfcNet))
        TfcNetLog("stats test: guard " + ::TfcNet.statsGuard + " hp " + Property.Get(::TfcNet.statsGuard, "HitPoints"));
    else if (t == ((::TFC_TEST.find("stats") == 0) ? 17 : 14) && me == 1) {
        TfcNetLog("econ: host completes the mission");
        Quest.Set("MISSION_COMPLETE", 1, eQuestDataType.kQuestDataMission);
        DarkGame.EndMission();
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

function TfcStatsGuard(plr)
{
    local av = (::TFC_TEST == "statsh" || ::TFC_TEST == "statssh") ? plr : TfcPartnerAvatar();   // statsh: in front of the host itself
    if (!av) { TfcSlog("stats test: no client avatar"); return; }
    local best = 0, bd = 1e9, ap = Object.Position(av);
    for (local i = 2; i < 6000; i++) {
        if (!Object.Exists(i) || !Object.InheritsFrom(i, "Human") || Object.InheritsFrom(i, "Avatar")) continue;
        local d = (Object.Position(i) - ap).Length();
        if (d < bd) { bd = d; best = i; }
    }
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
        if (t == 8) {
            local cp = Camera.GetPosition(), cf = Camera.GetFacing();
            Networking.Broadcast(plr, "TfcAim", false, format("%f %f %f %f", cp.x, cp.y, cp.z, cf.z));
            ::TfcNet.aim <- [cp.x, cp.y, cp.z, cf.z];
        }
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
                Quest.Set("MISSION_COMPLETE", 1, eQuestDataType.kQuestDataMission);
                DarkGame.EndMission();
            }
            return;
        }
        local P = ::TFC_COMBAT[n], av = TfcPartnerAvatar();
        if ("torch" in P) { C.n = n; TfcSlog(format("combat test: phase %d ready (%s)", n + 1, P.what)); return; }
        local best = 0, bd = 1e9, ref = Object.Position(plr);
        for (local i = 2; i < 6000; i++) {
            if (!Object.Exists(i) || !Object.InheritsFrom(i, "Human") || Object.InheritsFrom(i, "Avatar") || (i in C.used)) continue;
            if (Object.HasMetaProperty(i, "M-KnockedOut") || Property.Get(i, "HitPoints") < 20) continue;   // fresh guards only
            local d = (Object.Position(i) - ref).Length();
            if (d < bd) { bd = d; best = i; }
        }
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

// v16: the weapons in our hand are the only damage the other copy can't see (shots are relayed): tell the
// proxy which inventory objects they are (sword, blackjack and anything descended from them)
function TfcMeleeReport(plr)
{
    local s = "";
    foreach (l in Link.GetAll("Contains", plr)) {
        local o = sLink(l).dest;
        foreach (w in ["sword", "blackjack"]) if (Object.InheritsFrom(o, w)) { s += " " + o; break; }
    }
    if (s == ::TfcNet.meleeSent) return;
    ::TfcNet.meleeSent = s;
    try { Debug.Command("tfcoop_melee", strip(s)); } catch (e) { TfcQuiet(e, __WHERE__); }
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
function TfcXGuard(used, minHp = 20, wantPocket = false)
{
    local best = 0, bd = 1e9, ref = Object.Position(::TfcNet.player);
    for (local i = 2; i < 6000; i++) {
        if (!Object.Exists(i) || !Object.InheritsFrom(i, "Human") || Object.InheritsFrom(i, "Avatar") || (i in used)) continue;
        if (Object.HasMetaProperty(i, "M-KnockedOut") || Property.Get(i, "HitPoints") < minHp) continue;
        if (wantPocket && !TfcXPocket(i)) continue;
        local d = (Object.Position(i) - ref).Length();
        if (d < bd) { bd = d; best = i; }
    }
    return best;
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
        if (t == 8) {
            local cp = Camera.GetPosition(), cf = Camera.GetFacing();
            Networking.Broadcast(plr, "TfcAim", false, format("%f %f %f %f", cp.x, cp.y, cp.z, cf.z));
            ::TfcNet.aim <- [cp.x, cp.y, cp.z, cf.z];
        }
        TfcXBoth(plr, t);
        local n = (t - 10) / 12, k = (t - 10) % 12;
        if (t >= 10 && n < ::TFC_EXTRAS.len() && (::TFC_EXTRAS[n] == "pocket" || ::TFC_EXTRAS[n] == "carry") && k == 0)
            foreach (l in Link.GetAll("Contains", plr)) { local o = sLink(l).dest; if (Object.InheritsFrom(o, "LockPickSM")) { DarkUI.InvSelect(o); break; } }
        if (t >= 10 && n < ::TFC_EXTRAS.len() && k == 2) {   // where we look now (crouched or not), for the host
            local cp = Camera.GetPosition(), cf = Camera.GetFacing();
            Networking.Broadcast(plr, "TfcAim", false, format("%f %f %f %f", cp.x, cp.y, cp.z, cf.z));
            ::TfcNet.aim <- [cp.x, cp.y, cp.z, cf.z];
        }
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
            Quest.Set("MISSION_COMPLETE", 1, eQuestDataType.kQuestDataMission);
            DarkGame.EndMission();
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

// v16 polish: the AI scripts that set "Detected?" (any AI at alert 3) only run on the host's copy, so the client
// never got it. The host credits the client when an AI at alert 3 is fully aware of the client's avatar, as the
// mission's AchPlayerDetected does for the local player (AIs with NoStatDetect don't count). Undercover's hammer
// guards (AchStealHammerDetected, no NoStatDetect check there) set their own flag for Furta Sacra the same way.
function TfcDetectWatch()
{
    if (TfcMe() != 1 || (("detectSent" in ::TfcNet) && ("hammerSent" in ::TfcNet))) return;
    local av = TfcPartnerAvatar();
    if (!av) return;
    foreach (l in Link.GetAll("AIAwareness", 0, av)) {
        local ai = sLink(l).source, lv = 0, al = 0;
        try { lv = LinkTools.LinkGetData(l, "Level"); } catch (e) { TfcQuiet(e, __WHERE__); }
        try { al = Property.Get(ai, "AI_Alertness", "Level"); } catch (e) { TfcQuiet(e, __WHERE__); }
        if (lv < 3 || al < 3) continue;
        local nsd = false;
        try { nsd = Property.Possessed(ai, "NoStatDetect") && Property.Get(ai, "NoStatDetect"); } catch (e) { TfcQuiet(e, __WHERE__); }
        if (!nsd && !("detectSent" in ::TfcNet)) {
            ::TfcNet.detectSent <- true;
            try { Debug.Command("tfcoop_credit", "DrAchDetected"); } catch (e) { TfcQuiet(e, __WHERE__); }
            TfcNetLog("detected: AI " + ai + " is on to the client - their stats say Detected");
        }
        local hg = false;
        try { hg = Object.InheritsFrom(ai, "AchStealHammerDetectedScript"); } catch (e) { TfcQuiet(e, __WHERE__); }
        if (hg && !("hammerSent" in ::TfcNet)) {
            ::TfcNet.hammerSent <- true;
            try { Debug.Command("tfcoop_credit", "DrAchStealHammerDetected"); } catch (e) { TfcQuiet(e, __WHERE__); }
            TfcNetLog("detected: hammer guard " + ai + " is on to the client - no Furta Sacra for them");
        }
    }
}

// --- each player's own gold and gear (proxy v11) ---------------------------------------------------------
// The shop's money is the quest value TOTAL_LOOT (the engine adds Garrett's loot to it at mission end and reads
// it when the shop opens, 0x436700 / 0x2B0070). The proxy keeps per-player values (tp_*, TOTAL_LOOT, DrS*) from
// syncing, so each copy has its own: that is "own" gold. For "shared" and "split" the partner's loot from the
// last mission (tp_coop_ploot, kept by the proxy) is added here, before the shop opens.
function TfcQ(name) { return Quest.Exists(name) ? Quest.Get(name) : 0; }
function TfcSlog(t) { try { Debug.Command("tfcoop_slog", t); } catch (e) { TfcQuiet(e, __WHERE__); } }   // this copy's proxy log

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

function TfcShopMoney()
{
    if (Quest.Exists("DrSMoneyStart")) return;   // the shop is set up already (gameplay, a loaded save)
    if (TfcQ("tp_coop_money")) return;           // done already for this mission start
    Quest.Set("tp_coop_money", 1, eQuestDataType.kQuestDataMission);
    // the host's stand-ins for the partner's loot (TfcLootMirror) are in TOTAL_LOOT now: they aren't ours
    local mirror = TfcQ("tp_coop_mgold") + TfcQ("tp_coop_mgems") + TfcQ("tp_coop_mart");
    foreach (n in ["tp_coop_mgold", "tp_coop_mgems", "tp_coop_mart"]) if (Quest.Exists(n)) Quest.Set(n, 0, eQuestDataType.kQuestDataCampaign);
    local mine = TfcQ("TOTAL_LOOT") - mirror;
    if (mine < 0) mine = 0;
    // v15: the game added the stand-ins to the campaign's loot totals too (loot taken, loot there was to find)
    if (mirror) foreach (n in ["DrSCmLoot", "DrSCmLootTotal"]) {
        local v = TfcQ(n) - mirror;
        if (Quest.Exists(n)) Quest.Set(n, (v < 0) ? 0 : v, eQuestDataType.kQuestDataCampaign);
    }
    local total = mine, how = "own";
    if (Quest.Exists("tp_coop_gold")) {
        local mode = TfcQ("tp_coop_gold"), theirs = TfcQ("tp_coop_ploot");
        if (mode == 1) { total = mine + theirs; how = "shared, partner's " + theirs; }
        else if (mode == 2) { total = (mine + theirs) / 2; how = "split, partner's " + theirs; }
    }
    if (total != TfcQ("TOTAL_LOOT")) Quest.Set("TOTAL_LOOT", total, eQuestDataType.kQuestDataCampaign);
    if (TfcLogOn()) print(format("[COOP] shop money (%s): own loot %d%s -> %d", how, mine, mirror ? ", partner's stand-ins " + mirror + " taken off" : "", total));
    TfcSlog(format("shop money (%s): own loot %d%s -> %d", how, mine, mirror ? ", stand-ins " + mirror + " taken off" : "", total));
    if ("TFC_TEST" in getroottable()) TfcStoreList();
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

// Loot Garrett carries, by kind (gold, gems, goods), as the engine counts it at mission end.
function TfcLootOf(plr)
{
    local v = [0, 0, 0], f = ["Gold", "Gems", "Art"];
    foreach (l in Link.GetAll("Contains", plr)) {
        local o = sLink(l).dest;
        if (!Property.Possessed(o, "Loot")) continue;
        for (local i = 0; i < 3; i++) { local x = Property.Get(o, "Loot", f[i]); if (x != null) v[i] += x; }
    }
    return v;
}
function TfcLootValue(o)
{
    if (!Property.Possessed(o, "Loot")) return 0;
    local v = 0;
    foreach (f in ["Gold", "Gems", "Art"]) { local x = Property.Get(o, "Loot", f); if (x != null) v += x; }
    return v;
}

// our own loot so far (without the host's stand-ins for the partner's), for the proxy
function TfcLootReport(plr)
{
    if (::TfcNet.kitRun || !Networking.IsMultiplayer()) return;
    local v = TfcLootOf(plr);
    if (TfcMe() == 1) {
        local m = [TfcQ("tp_coop_mgold"), TfcQ("tp_coop_mgems"), TfcQ("tp_coop_mart")];
        for (local i = 0; i < 3; i++) { v[i] -= m[i]; if (v[i] < 0) v[i] = 0; }
    }
    local key = (v[0] + v[1] + v[2]) + " " + v[0] + " " + v[1] + " " + v[2];
    if (key == ::TfcNet.lootSent) return;
    ::TfcNet.lootSent = key;
    try { Debug.Command("tfcoop_loot", key); } catch (e) { TfcQuiet(e, __WHERE__); }
}

// Host: the mission's loot goals ("steal 700 worth") are counted by the mission's own script from the loot
// Garrett carries (Thief merges all loot into one item; its Container message carries the total). The
// client's pickups land in the client's avatar here, so they wouldn't count. A local stand-in (a purse with
// the same value, never sent to the client) goes into Garrett for whatever the client has added since.
// TfcShopMoney takes the stand-ins off again before the next shop.
function TfcLootMirror(plr)
{
    if (TfcMe() != 1 || Networking.NumPlayers() < 2) return;
    local want = [TfcQ("tp_coop_pgold"), TfcQ("tp_coop_pgems"), TfcQ("tp_coop_part")];
    local have = [TfcQ("tp_coop_mgold"), TfcQ("tp_coop_mgems"), TfcQ("tp_coop_mart")];
    local d = [0, 0, 0], any = false;
    for (local i = 0; i < 3; i++) { d[i] = want[i] - have[i]; if (d[i] > 0) any = true; else d[i] = 0; }
    if (!any) return;
    local arch = Object.Named("Purse");
    if (!arch) { TfcNetLog("loot goals: no Purse archetype"); return; }
    local o = Object.Create(arch);
    if (!o) return;
    Property.Set(o, "Loot", "Gold", d[0]); Property.Set(o, "Loot", "Gems", d[1]); Property.Set(o, "Loot", "Art", d[2]);
    local n = ["tp_coop_mgold", "tp_coop_mgems", "tp_coop_mart"];   // first: the pickup event reports our loot
    for (local i = 0; i < 3; i++) Quest.Set(n[i], have[i] + d[i], eQuestDataType.kQuestDataCampaign);
    Container.Add(o, plr, 0, 1);   // combine with Garrett's loot
    local t = TfcLootOf(plr);
    TfcNetLog(format("loot goals: the partner's loot %d/%d/%d counted here too (Garrett now carries %d/%d/%d)",
                     want[0], want[1], want[2], t[0], t[1], t[2]));
}

// Shop goods Garrett carries: archetype:count,... (sorted). Things with a sale price only, so keys, loot and
// plot items stay as the mission has them.
function TfcGearList(plr)
{
    local counts = {};
    foreach (l in Link.GetAll("Contains", plr)) {
        local o = sLink(l).dest, a = Object.Archetype(o), n = 1;
        if (!Property.Possessed(o, "SalePrice") && !Property.Possessed(a, "SalePrice")) continue;
        try { local c = Property.Get(o, "StackCount"); if (c != null && c > 0) n = c; } catch (e) { TfcQuiet(e, __WHERE__); }
        counts[a] <- ((a in counts) ? counts[a] : 0) + n;
    }
    local keys = [];
    foreach (a, n in counts) keys.append(a);
    keys.sort();
    local s = "";
    foreach (a in keys) s += a + ":" + counts[a] + ",";
    return s;
}

// Client: our shop goods and loot every few seconds, for the host's saves (the proxy adds our own values)
function TfcGearReport(plr)
{
    if (TfcMe() == 1 || Networking.NumPlayers() < 2 || ::TfcNet.kitRun) return;
    local v = TfcLootOf(plr);
    try { Debug.Command("tfcoop_gear", TfcGearList(plr) + ";" + v[0] + "," + v[1] + "," + v[2]); } catch (e) { TfcQuiet(e, __WHERE__); }
}

// Shop run (client): the mission started only so the client could shop. As soon as the gear Garrett got
// from the start point has stopped changing (two reads 0.1 s apart), the list goes to the proxy, which then
// loads the host's mission.
function TfcKitTake(plr)
{
    local s = TfcGearList(plr);
    ::TfcNet.kitTakes++;
    if (::TfcNet.kitTakes < 15 && (s != ::TfcNet.kitPrev || (s == "" && ::TfcNet.kitTakes < 4))) { ::TfcNet.kitPrev = s; return false; }   // empty: 3 equal reads
    TfcSlog("kit: own gear " + s + " (read " + ::TfcNet.kitTakes + ")");
    Debug.Command("tfcoop_kit", s);
    return true;
}

// After the host's mission loaded (client): swap the host's copied shop goods for our own; after a save
// load also our own loot instead of the host's. Saved Games\tfcoop_kit.txt: gear=<archetype:count,...>
// and (save loads) loot=<gold>,<gems>,<goods>.
function TfcKitPut(plr)
{
    local text = null;
    try { text = ::TPConfig.ReadText("user:tfcoop_kit.txt"); } catch (e) { TfcNetLog("kit: no gear list (" + e + ")"); return; }
    local gearText = null, lootText = null;
    foreach (line in split(text, "\r\n")) {
        if (line.find("gear=") == 0) gearText = line.slice(5);
        else if (line.find("loot=") == 0) lootText = line.slice(5);
    }
    if (gearText == null) gearText = strip(text);   // a v11 file
    local msg = "";
    if (lootText != null) {   // a save: the loot Garrett carries in it is the host's
        local ours = [0, 0, 0], parts = split(lootText, ",");
        for (local i = 0; i < 3 && i < parts.len(); i++) try { ours[i] = parts[i].tointeger(); } catch (e) { TfcQuiet(e, __WHERE__); }
        local had = TfcLootOf(plr);
        foreach (l in Link.GetAll("Contains", plr)) {
            local o = sLink(l).dest;
            if (Property.Possessed(o, "Loot")) { Container.Remove(o, plr); Object.Destroy(o); }
        }
        if (ours[0] + ours[1] + ours[2] > 0) {
            local o = Object.Create(Object.Named("Purse"));
            if (o) {
                Property.Set(o, "Loot", "Gold", ours[0]); Property.Set(o, "Loot", "Gems", ours[1]); Property.Set(o, "Loot", "Art", ours[2]);
                Container.Add(o, plr, 0, 1);
            }
        }
        msg += format(" loot %d/%d/%d -> %d/%d/%d;", had[0], had[1], had[2], ours[0], ours[1], ours[2]);
    }
    local want = {};
    foreach (part in split(strip(gearText), ",")) {
        local c = part.find(":");
        if (c == null) continue;
        try { want[part.slice(0, c).tointeger()] <- part.slice(c + 1).tointeger(); } catch (e) { TfcQuiet(e, __WHERE__); }
    }
    if (!want.len()) { TfcNetLog("kit:" + msg + " no gear list - the host's gear stays"); return; }
    local have = {};
    foreach (l in Link.GetAll("Contains", plr)) {
        local o = sLink(l).dest, a = Object.Archetype(o);
        if (!(a in want) && !Property.Possessed(o, "SalePrice") && !Property.Possessed(a, "SalePrice")) continue;   // not shop goods
        if (!(a in have)) have[a] <- [];
        have[a].append(o);
    }
    local changed = "";
    foreach (a, objs in have) if (!(a in want)) want[a] <- 0;
    foreach (a, w in want) {
        local objs = (a in have) ? have[a] : [], cur = 0;
        foreach (o in objs) { local c = null; try { c = Property.Get(o, "StackCount"); } catch (e) { TfcQuiet(e, __WHERE__); } cur += (c != null && c > 0) ? c : 1; }
        if (cur == w) continue;
        changed += format(" %s %d->%d", Object.GetName(a), cur, w);
        local stack = Property.Possessed(a, "StackCount");   // stackable archetype (as the shop items are)
        if (objs.len() && stack) {   // one stack keeps the count, any others go
            for (local i = (w > 0) ? 1 : 0; i < objs.len(); i++) { Container.Remove(objs[i], plr); Object.Destroy(objs[i]); }
            if (w > 0) Property.SetSimple(objs[0], "StackCount", w);
            continue;
        }
        for (local i = objs.len() - 1; i >= 0 && cur > w; i--, cur--) { Container.Remove(objs[i], plr); Object.Destroy(objs[i]); }
        while (cur < w) {
            local o = Object.Create(a);
            if (!o) break;
            if (stack) { Property.SetSimple(o, "StackCount", w - cur); cur = w; }
            else cur++;
            Container.Add(o, plr);
        }
    }
    TfcNetLog("kit:" + msg + " own gear back in place:" + ((changed == "") ? " (same as the host's)" : changed));
}

// v13: until both players are in, the engine only shows PAUSED. Say who we wait for (the proxy writes the
// partner's name and state to tfcoop_partner_p<N>.txt; state 3 = still in their briefing or shop). Nothing
// runs while the game is paused, so the line is shown once at the start and replaced after the synch.
// v18: the round trip to the partner in ms (the proxy writes it on the third line of the partner file), 0 unknown
function TfcPingMs()
{
    local t = null;
    try { t = ::TPConfig.ReadText("user:tfcoop_partner_p" + TfcMe() + ".txt"); } catch (e) { return 0; }
    local parts = split(t, "\r\n");
    if (parts.len() < 3) return 0;
    try { return parts[2].tointeger(); } catch (e) { return 0; }
}

function TfcPartnerInfo()
{
    local t = null;
    try { t = ::TPConfig.ReadText("user:tfcoop_partner_p" + TfcMe() + ".txt"); } catch (e) { return null; }
    local parts = split(t, "\r\n");
    if (parts.len() < 1 || parts[0] == "") return null;
    local st = 0;
    if (parts.len() > 1) try { st = parts[1].tointeger(); } catch (e) { TfcQuiet(e, __WHERE__); }
    return { name = parts[0], state = st };
}

function TfcWaitMessage()
{
    if (TfcQ("tp_coop_sync") == 1 || TfcQ("tp_coop_kit") == 1) return;
    local p = TfcPartnerInfo();
    if (p == null) return;
    local t;
    if (TfcMe() == 1)
        t = (p.state == 3) ? "Waiting for " + p.name + ", still in the briefing or shop."
                           : "Waiting for " + p.name + " to join the mission.";
    else t = "Joining " + p.name + "'s mission...";
    TfcSay(t, 600000, "wait");
    ::TfcNet.waitShown = true;
}

function TfcWaitOver()
{
    if (!::TfcNet.waitShown || TfcQ("tp_coop_sync") != 1) return;
    ::TfcNet.waitShown = false;
    local p = TfcPartnerInfo(), name = (p != null) ? p.name : "The other player";
    TfcSay((TfcMe() == 1) ? name + " has joined the game." : "You have joined " + name + "'s game.", 4000, "wait");
}

// ---- v14: co-op HUD - message panel, partner name tag and off-screen arrow -------------------------------
// Drawn by our own overlay handler (DarkOverlay, canvas 853x480 at any resolution; text is crisp, bitmaps
// are scaled with the canvas). The panel sits top left: a dark see-through box (intrface/TFC_panel<N>.png,
// N = 0..3 from solid to faint, used to fade out) with a gold bar on its left, up to 3 messages.
// The partner marker is each player's own setting partnerMarker: "both" (name over them when they're on
// screen, and a compass arrow above the light gem pointing their way), "tag", "arrow" or "none". The name is
// greyed when a wall is between you. partnerDistance "on" adds how far away they are, in metres, under the name
// (or beside the arrow when the name isn't showing). Bitmaps outlive the scripts, so they are loaded once and let
// go in OnEndScript.
// A co-op message: shown in the panel for ms milliseconds (game time; it waits while the game is paused).
function TfcSay(text, ms, key = null)
{
    local H = ::TfcHud, now = Engine.SimTime();
    for (local i = H.msgs.len() - 1; i >= 0; i--)
        if (H.msgs[i].text == text || (key != null && H.msgs[i].key == key)) H.msgs.remove(i);
    H.msgs.append({ text = text, until = now + ms, lines = null, key = key });
    while (H.msgs.len() > 3) H.msgs.remove(0);
    if (TfcLogOn()) print("[COOP] says: " + text);
}

function TfcHudBitmaps()
{
    local H = ::TfcHud;
    if (H.bms != null) return H.bms;
    H.bms = [];
    for (local i = 0; i < 4; i++) {
        local bm = -1;
        try { bm = DarkOverlay.GetBitmap("TFC_panel" + i, "intrface\\"); } catch (e) { TfcQuiet(e, __WHERE__); }
        H.bms.append(bm);
    }
    return H.bms;
}

function TfcHudRelease()
{
    local H = ::TfcHud;
    if (H.bms == null) H.bms = [];
    foreach (bm in H.bms) if (bm >= 0) try { DarkOverlay.FlushBitmap(bm); } catch (e) { TfcQuiet(e, __WHERE__); }
    H.bms = null;
    if (H.compBm != null && H.compBm >= 0) try { DarkOverlay.FlushBitmap(H.compBm); } catch (e) { TfcQuiet(e, __WHERE__); }
    H.compBm = null;
    if (H.fontBm != null && H.fontBm >= 0) try { DarkOverlay.FlushBitmap(H.fontBm); } catch (e) { TfcQuiet(e, __WHERE__); }
    H.fontBm = null;
}

function TfcTextSize(s)
{
    local w = int_ref(), h = int_ref();
    try { DarkOverlay.GetStringSize(s, w, h); return [w.tointeger(), h.tointeger()]; } catch (e) { TfcQuiet(e, __WHERE__); }
    return [s.len() * 6, 12];
}

// a see-through box: the panel picture tiled over the area (DrawSubBitmap clips the last tiles)
function TfcBox(bm, x, y, w, h)
{
    if (bm < 0 || w <= 0 || h <= 0) return;
    local sw = int_ref(), sh = int_ref();
    DarkOverlay.GetBitmapSize(bm, sw, sh);
    local tw = sw.tointeger(), th = sh.tointeger();
    if (tw <= 0 || th <= 0) return;
    for (local yy = 0; yy < h; yy += th)
        for (local xx = 0; xx < w; xx += tw)
            DarkOverlay.DrawSubBitmap(bm, x + xx, y + yy, 0, 0, (w - xx < tw) ? w - xx : tw, (h - yy < th) ? h - yy : th);
}

function TfcWrap(text, maxW)
{
    local out = [], line = "";
    foreach (word in split(text, " ")) {
        local next = (line == "") ? word : line + " " + word;
        if (line != "" && TfcTextSize(next)[0] > maxW) { out.append(line); line = word; }
        else line = next;
    }
    if (line != "") out.append(line);
    return out;
}

const TFC_PANEL_X = 10;
const TFC_PANEL_Y = 10;
const TFC_PANEL_W = 300;     // text width before wrapping (canvas units)
const TFC_FADE_MS = 700;

function TfcDrawPanel()
{
    local H = ::TfcHud, now = Engine.SimTime();
    for (local i = H.msgs.len() - 1; i >= 0; i--) if (H.msgs[i].until <= now) H.msgs.remove(i);
    if (!H.msgs.len()) return;
    // v21: sizes measured once (line height, each message's wrap and width), not every frame
    if (!("lh" in H)) H.lh <- TfcTextSize("Ag")[1] + 2;
    local bms = TfcHudBitmaps(), lh = H.lh, y = TFC_PANEL_Y;
    foreach (m in H.msgs) {
        if (m.lines == null) {
            m.lines = TfcWrap(m.text, TFC_PANEL_W);
            local mw = 0;
            foreach (l in m.lines) { local lw = TfcTextSize(l)[0]; if (lw > mw) mw = lw; }
            m.w <- mw;
        }
        local w = m.w;
        local left = m.until - now, f = (left >= TFC_FADE_MS) ? 1.0 : left.tofloat() / TFC_FADE_MS;   // 1 -> 0 while fading
        local step = (f >= 1.0) ? 0 : (f > 0.66) ? 1 : (f > 0.33) ? 2 : 3;
        local bh = m.lines.len() * lh + 8;
        TfcBox(bms[step], TFC_PANEL_X, y, w + 20, bh);
        local g = (0.25 + 0.75 * f);
        DarkOverlay.SetTextColor((200 * g).tointeger(), (160 * g).tointeger(), (80 * g).tointeger());
        DarkOverlay.DrawLine(TFC_PANEL_X, y, TFC_PANEL_X, y + bh - 1);
        DarkOverlay.DrawLine(TFC_PANEL_X + 1, y, TFC_PANEL_X + 1, y + bh - 1);
        DarkOverlay.SetTextColor((235 * g).tointeger(), (228 * g).tointeger(), (210 * g).tointeger());
        local ty = y + 4;
        foreach (l in m.lines) { DarkOverlay.DrawString(l, TFC_PANEL_X + 10, ty); ty += lh; }
        y += bh + 4;
    }
}

function TfcCanvas()
{
    local w = int_ref(), h = int_ref();
    try { Engine.GetCanvasSize(w, h); return [w.tointeger(), h.tointeger()]; } catch (e) { TfcQuiet(e, __WHERE__); }
    return [853, 480];
}

// once per key; also into this copy's proxy log (both copies write the same darkscript.log, so one copy's lines get lost)
function TfcHudLogOnce(key, s) { if (!(key in ::TfcHud.logged)) { ::TfcHud.logged[key] <- true; TfcNetLog("hud: " + s); TfcSlog("hud: " + s); } }

// Where the partner is, seen from the camera: [left, up, forward] in feet (Dark: x/y flat, z up; heading
// turns from +x towards +y; the view's pitch is positive looking down).
function TfcCamSpace(p)
{
    local cp = Camera.GetPosition(), cf = Camera.GetFacing(), d = p - cp;
    local h = cf.z * PI / 180.0, pt = cf.y; if (pt > 180) pt -= 360;
    pt = pt * PI / 180.0;
    local x1 = d.x * cos(h) + d.y * sin(h), y1 = -d.x * sin(h) + d.y * cos(h);
    return [y1, x1 * sin(pt) + d.z * cos(pt), x1 * cos(pt) - d.z * sin(pt)];
}

// The view's projection, so the tag can sit between whole canvas units: WorldToScreen answers in whole units, and a
// tag placed on them shook by 2-4 screen pixels while moving. fx / fy (canvas units per unit of left/ahead and
// up/ahead) and the centre are measured with WorldToScreen at four points 100 ft ahead, but only while the camera
// holds still (a moving camera could give a mix of two frames). Before the first measurement, and while leaning
// (the view rolls), the tag uses WorldToScreen itself.
function TfcCalibrate()
{
    local H = ::TfcHud, cp = Camera.GetPosition(), cf = Camera.GetFacing();
    local cam = [cp.x, cp.y, cp.z, cf.x, cf.y, cf.z], still = (H.lastCam != null);
    if (still) for (local i = 0; i < 6; i++) if (fabs(cam[i] - H.lastCam[i]) > 0.0001) { still = false; break; }
    H.lastCam = cam;
    local bank = (cf.x > 180) ? cf.x - 360 : cf.x;
    if (!still || fabs(bank) > 0.01 || (H.calN >= 20 && (H.drawn % 30) != 0)) return;   // settled: twice a second
    local h = cf.z * PI / 180.0, pt = (cf.y > 180) ? cf.y - 360 : cf.y;
    pt = pt * PI / 180.0;
    local f = [cos(h) * cos(pt), sin(h) * cos(pt), -sin(pt)], l = [-sin(h), cos(h), 0.0], u = [cos(h) * sin(pt), sin(h) * sin(pt), cos(pt)];
    local out = [];
    foreach (k in [[30.0, 0.0], [-30.0, 0.0], [0.0, 20.0], [0.0, -20.0]]) {
        local p = vector(cp.x + 100 * f[0] + k[0] * l[0] + k[1] * u[0], cp.y + 100 * f[1] + k[0] * l[1] + k[1] * u[1],
                         cp.z + 100 * f[2] + k[0] * l[2] + k[1] * u[2]);
        local sx = int_ref(), sy = int_ref(), ok = false;
        try { ok = DarkOverlay.WorldToScreen(p, sx, sy); } catch (e) { TfcQuiet(e, __WHERE__); }
        if (!ok) return;
        out.append([sx.tointeger().tofloat(), sy.tointeger().tofloat()]);
    }
    local fx = (out[1][0] - out[0][0]) / 0.6, fy = (out[3][1] - out[2][1]) / 0.4;
    if (fx < 100 || fx > 3000 || fy < 100 || fy > 3000) return;
    local cx = (out[0][0] + out[1][0]) / 2, cy = (out[2][1] + out[3][1]) / 2;
    local k = (H.calN < 8) ? 1.0 / (H.calN + 1) : 0.15;   // a running average (each reading is off by up to half a unit)
    if (H.calN == 0) { H.fx = fx; H.fy = fy; H.cx = cx; H.cy = cy; }
    else { H.fx += (fx - H.fx) * k; H.fy += (fy - H.fy) * k; H.cx += (cx - H.cx) * k; H.cy += (cy - H.cy) * k; }
    H.calN++;
    if (H.calN == 8) TfcHudLogOnce("cal", format("projection measured: %.1f x %.1f units, centre %.1f,%.1f", H.fx, H.fy, H.cx, H.cy));
}

// A point on the canvas, in fractions of a unit: [x, y], or null when it isn't in front of the view
function TfcProject(p)
{
    local H = ::TfcHud, cf = Camera.GetFacing(), bank = (cf.x > 180) ? cf.x - 360 : cf.x;
    if (H.calN == 0 || fabs(bank) > 0.01) {
        if (TfcCamSpace(p)[2] <= 0.5) return null;
        local sx = int_ref(), sy = int_ref(), ok = false;
        try { ok = DarkOverlay.WorldToScreen(p, sx, sy); } catch (e) { TfcQuiet(e, __WHERE__); }
        return ok ? [sx.tointeger().tofloat(), sy.tointeger().tofloat()] : null;
    }
    local c = TfcCamSpace(p);
    if (c[2] <= 0.5) return null;
    return [H.cx - H.fx * c[0] / c[2], H.cy - H.fy * c[1] / c[2]];
}

// How far away the partner is, in whole metres. The number changes only once the distance is 0.7 m past it, so it
// doesn't flick between two values while you stand still.
function TfcDistText(head)
{
    local H = ::TfcHud, d = head - Camera.GetPosition();
    local m = sqrt(d.x * d.x + d.y * d.y + d.z * d.z) * 0.3048;
    if (H.shownM < 0 || fabs(m - H.shownM) >= 0.7) H.shownM = floor(m + 0.5);
    return format("%d m", (H.shownM < 1) ? 1 : H.shownM.tointeger());
}

// The arrow: a compass needle in one place, in the bottom right corner (right of and below the inventory item and
// its loot lines), turning to point at the partner as if the screen were the ground seen from above (up = ahead of
// you, down = behind). intrface/TFC_compass<tier>.png holds TFC_COMPASS_FRAMES turns clockwise from up,
// TFC_COMPASS_COLS per row, each frame TFC_ARROW canvas units square. The needle eases to a new direction over about
// 50 ms, so a one-frame wobble doesn't shake it. The distance, when shown, sits over it.
const TFC_ARROW = 28;
const TFC_COMPASS_FRAMES = 64;
const TFC_COMPASS_COLS = 8;
const TFC_COMPASS_IN = 22;    // the needle's middle, canvas units in from the right and bottom edges

function TfcCompassBitmap()
{
    local H = ::TfcHud;
    if (H.compBm == null) {
        local bm = -1, tier = TfcHudTier();
        try { bm = DarkOverlay.GetBitmap("TFC_compass" + tier, "intrface\\"); } catch (e) { TfcQuiet(e, __WHERE__); }
        local w = int_ref(), h = int_ref(), k = 0.0;
        if (bm >= 0) { DarkOverlay.GetBitmapSize(bm, w, h); k = w.tointeger().tofloat() / (TFC_COMPASS_COLS * TFC_ARROW); }
        H.compBm = bm; H.compK = k;
        TfcHudLogOnce("compass" + tier, format("compass sheet %s: bitmap %d, %dx%d units (%.2f of the layout)", tier, bm, w.tointeger(), h.tointeger(), k));
    }
    return (H.compBm >= 0 && H.compK > 0) ? H.compBm : -1;
}

function TfcDrawCompass(head, cw, ch, dtext)
{
    local H = ::TfcHud, cp = Camera.GetPosition(), h = Camera.GetFacing().z * PI / 180.0, d = head - cp;
    local ahead = d.x * cos(h) + d.y * sin(h), left = -d.x * sin(h) + d.y * cos(h);
    local target = (fabs(ahead) + fabs(left) < 0.01) ? 0.0 : atan2(-left, ahead) * 180.0 / PI;   // clockwise from ahead
    local now = Engine.SimTime();
    if (H.ang == null || now - H.angAt > 500) H.ang = target;
    else if (now > H.angAt) {
        local diff = target - H.ang;
        while (diff > 180) diff -= 360;
        while (diff < -180) diff += 360;
        H.ang += diff * (1.0 - exp(-(now - H.angAt) / 50.0));
    }
    H.angAt = now;
    while (H.ang < 0) H.ang += 360.0;
    while (H.ang >= 360) H.ang -= 360.0;
    local bm = TfcCompassBitmap();
    local mx = cw - TFC_COMPASS_IN, my = ch - TFC_COMPASS_IN;
    if (bm >= 0) {
        local i = ((H.ang / 360.0 * TFC_COMPASS_FRAMES) + 0.5).tointeger() % TFC_COMPASS_FRAMES;
        local cell = TFC_ARROW * H.compK;
        DarkOverlay.DrawSubBitmap(bm, mx - TFC_ARROW / 2, my - TFC_ARROW / 2, ((i % TFC_COMPASS_COLS) * cell + 0.5).tointeger(),
                                  ((i / TFC_COMPASS_COLS) * cell + 0.5).tointeger(), (cell + 0.5).tointeger(), (cell + 0.5).tointeger());
        TfcHudLogOnce("arrow", format("compass drawn (partner ahead %.1f left %.1f ft, %.0f degrees, frame %d)", ahead, left, H.ang, i));
    }
    if (dtext != null) {
        local sz = TfcSmallSize(dtext);
        if (sz != null) TfcSmallDraw(dtext, mx - sz[0] / 2.0, my - TFC_ARROW / 2 - sz[1] + 1, false);
    }
}

// The name tag over the partner's head (their avatar's origin is at its middle, about 2.5 ft below the eyes), with
// the distance under the name when that setting is on. Returns true when it was drawn (they're on the screen).
function TfcDrawTag(head, cw, ch, dtext)
{
    local H = ::TfcHud;
    // the tag's foot: just above the top of the head (helmets reach about 0.5 ft over this point)
    local pos = TfcProject(head + vector(0, 0, 0.6));
    if (pos == null || pos[0] < 0 || pos[0] > cw || pos[1] < 0 || pos[1] > ch) return false;
    if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "hudjit") TfcHudJitLog(head, pos);
    local n = (H.name != "") ? H.name : "Partner";
    if (!("tagFor" in H) || H.tagFor != n) {   // v21: measured when the name changes
        H.tagFor <- n; H.tagSmall <- TfcSmallSize(n);
        H.tagSz <- (H.tagSmall != null) ? H.tagSmall : TfcTextSize(n);
    }
    local small = H.tagSmall, sz = H.tagSz, dsz = (dtext != null) ? TfcSmallSize(dtext) : null;
    local below = (dsz != null) ? dsz[1] - 2 : 0;   // the distance line, a little under the name
    local top = pos[1] - sz[1] - below;
    if (top < 2) top = 2.0; else if (top > ch - sz[1] - below - 2) top = (ch - sz[1] - below - 2).tofloat();
    local x = pos[0] - sz[0] / 2.0;
    if (x < 2) x = 2.0; else if (x + sz[0] > cw - 2) x = (cw - 2 - sz[0]).tofloat();
    if (small != null) TfcSmallDraw(n, x, top, !H.seen);
    else {   // a letter the sheet doesn't have: the overlay's own (bigger) text, on whole units
        if (H.seen) DarkOverlay.SetTextColor(240, 232, 212); else DarkOverlay.SetTextColor(150, 146, 136);
        DarkOverlay.DrawString(n, floor(x + 0.5).tointeger(), floor(top + 0.5).tointeger());
    }
    if (dsz != null) {
        local dx = pos[0] - dsz[0] / 2.0;
        if (dx < 2) dx = 2.0; else if (dx + dsz[0] > cw - 2) dx = (cw - 2 - dsz[0]).tofloat();
        TfcSmallDraw(dtext, dx, top + sz[1] - 2, true);
    }
    TfcHudLogOnce("tag", format("name tag drawn (%s, %s) at %.2f,%.2f%s%s", n, (small != null) ? "small letters" : "overlay text",
                                x, top, H.seen ? "" : " behind a wall", (dtext != null) ? ", " + dtext : ""));
    return true;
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

// The partner's head: the tag goes just above it, and the compass points at it.
function TfcDrawMarker()
{
    local H = ::TfcHud, D = ::TfcDeath;
    if (H.marker == "none" || !H.live || ::TfcNet.kitRun || D.dead || D.partnerDead || Camera.IsRemote()) {
        if ("TFC_TEST" in getroottable()) TfcHudLogOnce("skip" + H.marker + H.live + ::TfcNet.kitRun + D.dead + D.partnerDead,
            format("no marker: setting %s, live %s, kit %s, dead %s, partner dead %s", H.marker, "" + H.live, "" + ::TfcNet.kitRun, "" + D.dead, "" + D.partnerDead));
        return;
    }
    local av = TfcPartnerAvatar();
    if (!av) { if ("TFC_TEST" in getroottable()) TfcHudLogOnce("noav", "no marker: no partner avatar"); return; }
    local head = Object.Position(av) + vector(0, 0, 2.5), now = Engine.SimTime();
    if (now - H.seenAt > 250) {   // is a wall between us? (4 times a second is plenty)
        H.seenAt = now;
        local hit = vector(), obj = object();
        local r = Engine.ObjRaycast(Camera.GetPosition(), head - vector(0, 0, 1.0), hit, obj, 1, 0, ::TfcNet.player, av);
        H.seen = (r != 1);
    }
    local cv = TfcCanvas(), cw = cv[0], ch = cv[1];
    TfcCalibrate();
    local dtext = H.dist ? TfcDistText(head) : null;
    local tagged = (H.marker != "arrow") && TfcDrawTag(head, cw, ch, dtext);
    // "both": the compass stays put whether or not the name shows; the distance goes with the name when there is one
    if (H.marker != "tag") TfcDrawCompass(head, cw, ch, tagged ? null : dtext);
}

// Which sheets to draw from: the densest the screen can show. DrawSubBitmap clips its source rectangle at the
// bitmap's size in SCREEN pixels (engine 0x4510D0), so a sheet with more pixels per canvas unit than the screen
// loses its right and bottom parts (at 4K the screen has 4.5 pixels per unit, at 1080p 2.25). The proxy reports
// the window's scale (tp_coop_hudscale, x1000); when the window changes size the sheets are swapped.
function TfcHudTier()
{
    local H = ::TfcHud, F = ::TFC_FONT, s = TfcQ("tp_coop_hudscale") / 1000.0, t = 0;
    for (local i = 0; i < F.scales.len(); i++) if (F.scales[i] <= s + 0.001) t = i;
    local tier = F.tiers[t];
    if (!("tier" in H)) H.tier <- tier;
    else if (H.tier != tier) {
        TfcHudLogOnce("tier" + tier, format("screen scale %.2f: letter and arrow sheets %s (were %s)", s, tier, H.tier));
        foreach (k in ["fontBm", "compBm"]) if (H[k] != null && H[k] >= 0) try { DarkOverlay.FlushBitmap(H[k]); } catch (e) { TfcQuiet(e, __WHERE__); }
        H.fontBm = null; H.compBm = null; H.tier = tier;
        if ("tagFor" in H) delete H.tagFor;
    }
    return tier;
}

// The name tag's small letters: intrface/TFC_font<tier>.png, laid out by zz_coop_font.nut (make_hud_art.py) in canvas
// units. The overlay can't size its text (no SetFont in the remaster), so the tag draws letter by letter with
// DrawSubBitmap.
function TfcFontBitmap()
{
    local H = ::TfcHud;
    if (H.fontBm == null) {
        local bm = -1, F = ::TFC_FONT, tier = TfcHudTier();
        try { bm = DarkOverlay.GetBitmap("TFC_font" + tier, "intrface\\"); } catch (e) { TfcQuiet(e, __WHERE__); }
        local w = int_ref(), h = int_ref(), k = 0.0;
        if (bm >= 0) { DarkOverlay.GetBitmapSize(bm, w, h); k = w.tointeger().tofloat() / (F.cols * F.cellW); }
        H.fontBm = bm; H.fontK = k;
        TfcHudLogOnce("font" + tier, format("letter sheet %s: bitmap %d, %dx%d units (%.2f of the layout)", tier, bm, w.tointeger(), h.tointeger(), k));
    }
    return (H.fontBm >= 0 && H.fontK > 0) ? H.fontBm : -1;
}

// [width, height] in canvas units, or null when the sheet is missing or lacks a letter
function TfcSmallSize(s)
{
    if (!("TFC_FONT" in getroottable()) || TfcFontBitmap() < 0) return null;
    local F = ::TFC_FONT, w = 0.0;
    foreach (c in s) { if (c < F.first || c > F.last) return null; w += F.adv[c - F.first]; }
    return [(w + 0.5).tointeger(), F.line + 2];
}

// x, y: the top left of the text in canvas units, fractions too (the sheet has each letter at quarter-unit steps
// both ways; the rest of the position picks the copy of the letter moved by that much)
function TfcSmallDraw(s, x, y, grey)
{
    local F = ::TFC_FONT, H = ::TfcHud, bm = H.fontBm, k = H.fontK, at = x.tofloat() - F.pad;
    local sw = (F.cellW * k + 0.5).tointeger(), sh = (F.cellH * k + 0.5).tointeger(), top = y.tofloat() - F.pad + 1;
    local uy = floor(top), pv = ((top - uy) * F.vphases + 0.5).tointeger();
    if (pv >= F.vphases) { uy += 1; pv = 0; }
    foreach (c in s) {
        local i = c - F.first;
        if (c != ' ') {
            local ux = floor(at), ph = ((at - ux) * F.phases + 0.5).tointeger();
            if (ph >= F.phases) { ux += 1; ph = 0; }
            local row = (((grey ? 1 : 0) * F.vphases + pv) * F.phases + ph) * F.rows + i / F.cols, col = i % F.cols;
            DarkOverlay.DrawSubBitmap(bm, ux.tointeger(), uy.tointeger(), (col * F.cellW * k + 0.5).tointeger(), (row * F.cellH * k + 0.5).tointeger(), sw, sh);
        }
        at += F.adv[i];
    }
}

class TfcHudOverlay extends IDarkOverlayHandler
{
    function DrawHUD()
    {
        if (++::TfcHud.drawn == 1 && ("TFC_TEST" in getroottable())) TfcSlog("hud: first overlay frame");
        if (("lagOn" in ::TfcNet) && ::TfcNet.lagOn) try { TfcLagProbe(); } catch (e) { TfcHudLogOnce("lagerr", "lagprobe error " + e); }
        try { TfcDrawMarker(); } catch (e) { TfcHudLogOnce("markerr", "marker error " + e); }
        try { TfcDrawPanel(); } catch (e) { TfcHudLogOnce("panelerr", "panel error " + e); }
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
}

if ("g_TfcHudOverlay" in getroottable()) { try { DarkOverlay.RemoveHandler(::g_TfcHudOverlay); } catch (e) { TfcQuiet(e, __WHERE__); } }
::g_TfcHudOverlay <- TfcHudOverlay();
DarkOverlay.AddHandler(::g_TfcHudOverlay);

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

// v16 carrying bodies (test=carry, runs cb1-cb12; see dxgi_proxy.c "carrying bodies"). Picking a body up hands it to
// the carrier's copy, but on the client that copy never ran the knockout (still a standing guard's AI and shape)
// and the guard's ghost stays the host's, so the client's drops failed, the guard stood up, or the copy jumped
// back; the host never saw it move. Bodies stay with the host now:
//  - the client asks the host to take each body it picks up back (tfcoop_takeover);
//  - the client's drop is refused by the proxy (the game puts the body back in its hands); the client then lets
//    go of its copy itself - its Garrett's contents are the client's to change: the host's copy left the avatar
//    when the host removed it but went back in (cb11), and the client's later contents message took the host's
//    body's physics (left hanging in the air);
//  - the host, once its avatar no longer holds the body, puts it down in front of the avatar with the game's
//    throw (tfcoop_throw); no room: the client gets it back. The host's ghost moves the client's copy.
function TfcBodyEvent(plr, ev, o)   // the client's Garrett: a body went into (2) or out of (3) our hands
{
    if (!Networking.IsMultiplayer() || TfcMe() == 1) return false;
    if (!("bodies" in ::TfcNet)) ::TfcNet.bodies <- {};
    local B = ::TfcNet.bodies;
    if (ev == 2) {
        if (o in B) return false;   // back in our hands after a refused drop
        B[o] <- { asked = -10 };
        Networking.Broadcast(plr, "TfcBodyUp", false, o + "");
        TfcNetLog("body: picked up " + o + ", the host keeps it");
        return false;
    }
    if (!(o in B) || (("bodyLetGo" in ::TfcNet) && ::TfcNet.bodyLetGo == o)) return false;
    if (time() - B[o].asked < 3) return false;   // already on its way
    B[o].asked = time();
    ::TfcNet.bodyDrop <- o;
    return true;   // the caller lets go of it once the game has put it back (a timer)
}
function TfcBodyLetGo(plr)   // client, just after a refused drop
{
    local o = ("bodyDrop" in ::TfcNet) ? ::TfcNet.bodyDrop : 0;
    ::TfcNet.bodyDrop <- 0;
    if (!o || !("bodies" in ::TfcNet) || !(o in ::TfcNet.bodies)) return;
    ::TfcNet.bodyLetGo <- o;
    if (Link.AnyExist("Contains", plr, o)) Container.Remove(o, plr);
    ::TfcNet.bodyLetGo <- 0;
    delete ::TfcNet.bodies[o];
    Debug.Command("tfcoop_bodyfall", o + "");   // our copy falls again when the host's lands
    Networking.Broadcast(plr, "TfcBodyDrop", false, o + "");
    TfcNetLog("body: let go of " + o + ", the host puts it down");
}
// The host's knocked-out and dead AIs: the host lists them (AI mode Dead - knocked out or killed) and sends the
// list to the client whenever it changes; the client's proxy keeps their copies lying still (its ghost code would
// stand them up whenever the host's body moves, e.g. after it was carried). The client's copies can't tell:
// their AI mode stays Normal and hit points don't reach them (run cb16: a slain guard had 25 there).
function TfcBodyList(plr)
{
    if (!Networking.IsMultiplayer() || TfcMe() != 1) return;
    if (!("aiList" in ::TfcNet)) {
        ::TfcNet.aiList <- [];
        for (local i = 2; i < 12000; i++)
            if (Object.Exists(i) && Object.InheritsFrom(i, "Creature") && !Object.InheritsFrom(i, "Avatar") && i != plr) ::TfcNet.aiList.append(i);
        ::TfcNet.bodyList <- "-";
    }
    local s = "";
    foreach (o in ::TfcNet.aiList) {
        if (!Object.Exists(o)) continue;
        local md = 0; try { md = Property.Get(o, "AI_Mode").tointeger(); } catch (e) { TfcQuiet(e, __WHERE__); }
        if (md == 5) s += (s == "" ? "" : " ") + o;
    }
    if (s != ::TfcNet.bodyList || ::TfcNet.tick % 10 == 0) {   // and every 10 s for a partner who just joined
        if (s != ::TfcNet.bodyList) TfcNetLog("body: knocked out or dead: " + (s == "" ? "none" : s));
        ::TfcNet.bodyList = s;
        Networking.Broadcast(plr, "TfcBodies", false, s);
    }
}
function TfcBodyUp(av, o)   // host: the client picked our body up
{
    if (!Object.Exists(o)) return;
    if (!Networking.HostedHere(o)) Debug.Command("tfcoop_takeover", o + "");
    TfcNetLog(format("body: the partner holds %d (ours again: %s)", o, Networking.HostedHere(o) + ""));
}
function TfcBodyPut(av, o, tries)   // host: put the client's body down once the avatar no longer holds it; true = done
{
    if (!Object.Exists(o)) return true;
    local held = false;
    foreach (l in Link.GetAll("Contains", av)) if (sLink(l).dest == o) held = true;
    if (held && tries < 10) return false;   // the client's contents message is on its way
    if (held) Container.Remove(o, av);
    if (!Networking.HostedHere(o)) Debug.Command("tfcoop_takeover", o + "");
    // test=carryd: the first put-down acts as if there were no room (the failed drop's path)
    local fake = ("TFC_TEST" in getroottable()) && ::TFC_TEST == "carryd" && !("carrydFailed" in ::TfcNet);
    if (fake) { ::TfcNet.carrydFailed <- true; TfcSlog("carry test: the host acts as if there were no room"); }
    else Debug.Command("tfcoop_throw", av + " " + o);
    local ok = !fake && Physics.HasPhysics(o);
    // batch D: the body on the partner's shoulders stays up while a put-down is under way (TfcAvCarry); it goes
    // now that the body lies here, or stays for the trip back to their hands
    local A = ::TfcAv;
    if (ok) { A.dropHold = 0; if (A.carryObj == o) TfcAvCarryClear(); }
    else if (A.dropHold == o) A.dropAt = Engine.SimTime();
    if (!ok) Networking.Broadcast(::TfcNet.player, "TfcBodyBack", false, o + "");
    TfcNetLog(format("body: the partner's %d %s (%d waits), at %s", o, ok ? "put down" : "had no room - back to the partner", tries, Object.Position(o) + ""));
    return true;
}
function TfcBodyBack(o)   // client: no room where we tried to put it down - back in our hands
{
    if (!Object.Exists(o) || Link.AnyExist("Contains", 0, o)) return;
    Container.Add(o, ::TfcNet.player);
    TfcNetLog("body: " + o + " back in our hands (no room)");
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
        local best = 0, bd = 1e9, ref = Object.Position(plr);
        for (local i = 2; i < 6000; i++) {
            if (!Object.Exists(i) || !Object.InheritsFrom(i, "Human") || Object.InheritsFrom(i, "Avatar")) continue;
            if (Property.Get(i, "HitPoints") < 20 || Object.HasMetaProperty(i, "M-KnockedOut")) continue;
            local d = (Object.Position(i) - ref).Length();
            if (d < bd) { bd = d; best = i; }
        }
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
    if (t == 28) { Quest.Set("MISSION_COMPLETE", 1, eQuestDataType.kQuestDataMission); DarkGame.EndMission(); }
}

function TfcCarryTick(plr)   // test=carry: the client picks a knocked-out guard up and drops him, twice (tfcoop_frob / tfcoop_drop)
{                              // test=carryd (batch D): the same with a killed guard, and a first put-down with no room
    local t = ::TfcNet.tick, me = TfcMe(), dead = ::TFC_TEST == "carryd" || ::TFC_TEST == "carrydr";
    if (!("carry" in ::TfcNet)) ::TfcNet.carry <- { body = 0 };
    local C = ::TfcNet.carry;
    if (me == 1 && t == 8) Object.Teleport(plr, Object.ObjectToWorld(plr, vector(8.0, 0, 0)), Object.Facing(plr));   // away from the client
    if (me == 1 && t == 10) {
        local av = TfcPartnerAvatar(), best = 0, bd = 1e9, ref = Object.Position(av ? av : plr);
        for (local i = 2; i < 6000; i++) {
            if (!Object.Exists(i) || !Object.InheritsFrom(i, "Human") || Object.InheritsFrom(i, "Avatar") || i == plr) continue;
            if (Property.Get(i, "HitPoints") < 20) continue;
            local d = (Object.Position(i) - ref).Length();
            if (d < bd) { bd = d; best = i; }
        }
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
        local best = 0, bd = 1e9, ref = Object.Position(plr);
        for (local i = 2; i < 6000; i++) {
            if (!Object.Exists(i) || !Object.InheritsFrom(i, "Human") || Object.InheritsFrom(i, "Avatar") || i == C.body) continue;
            if (Property.Get(i, "HitPoints") < 1) continue;
            local d = (Object.Position(i) - ref).Length();
            if (d < bd) { bd = d; best = i; }
        }
        if (best) { Damage.Slay(best, 0); Networking.Broadcast(plr, "TfcCarryBody", false, best + ""); }
        TfcNetLog(format("carry: guard %d slain", best));
    }
    if (me == 2 && t == 38 + w && C.body) {
        local o = C.body, md = "?", mp = "";
        try { md = Property.Get(o, "AI_Mode"); } catch (e) { TfcQuiet(e, __WHERE__); }
        foreach (m in ["M-KnockedOut", "M-Dead", "M-Corpse"]) if (Object.Named(m) && Object.HasMetaProperty(o, m)) mp += " " + m;
        TfcNetLog(format("carry: slain guard %d on the client: hp %s, mode %s, metas%s", o, Property.Get(o, "HitPoints") + "", md + "", mp));
    }
    if (me == 1 && t == 40 + w) { TfcSlog("carry test: done"); Quest.Set("MISSION_COMPLETE", 1, eQuestDataType.kQuestDataMission); DarkGame.EndMission(); }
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
    if (me == 1 && t == 26) { TfcSlog("twinpick: done"); Quest.Set("MISSION_COMPLETE", 1, eQuestDataType.kQuestDataMission); DarkGame.EndMission(); }
}

function TfcLiftBody(d)   // the client: hold its copy of the body where the host holds the real one
{
    local p = split(d.tostring(), " ");
    if (p.len() < 5) return;
    local b = p[0].tointeger();
    ::TfcNet.carry <- { body = b };
    if (!Object.Exists(b)) return;
    Object.Teleport(b, vector(p[1].tofloat(), p[2].tofloat(), p[3].tofloat()), vector(0, 0, p[4].tofloat()));
    try { Physics.ControlCurrentPosition(b); } catch (e) { TfcQuiet(e, __WHERE__); }
    TfcSlog("carry test: our copy of body " + b + " held up too");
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
    if (t == 34 && me == 1) { TfcSlog("modshots: done"); Quest.Set("MISSION_COMPLETE", 1, eQuestDataType.kQuestDataMission); DarkGame.EndMission(); }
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
function TfcModShots2Tick(plr)
{
    local t = ::TfcNet.tick, me = TfcMe();
    if (me == 2) {
        if (t == 5) foreach (a in ["TP_DecoyBell", "TP_SleepDart", "TP_MarkDart", "TP_VineArrow", "TP_GlassEye"]) {
            local arch = Object.Named(a);
            if (arch) for (local i = 0; i < 2; i++) Container.Add(Object.Create(arch), plr, 0, 1);
            else TfcSlog("modshots2: no archetype " + a);
        }
        if (t == 7) Object.Teleport(plr, Object.ObjectToWorld(plr, vector(8.0, 0, 0)), Object.Facing(plr));
        if (t == 8) {
            local cp = Camera.GetPosition(), cf = Camera.GetFacing();
            Networking.Broadcast(plr, "TfcAim", false, format("%f %f %f %f", cp.x, cp.y, cp.z, cf.z));
            ::TfcNet.aim <- [cp.x, cp.y, cp.z, cf.z];
        }
    }
    if (t < 10) return;
    local L = (::TFC_TEST == "modshots2v") ? [::TFC_MS2[0]] : (::TFC_TEST == "modshots2e") ? [::TFC_MS2[1]] : ::TFC_MS2;   // modshots2v / 2e: the vine or the Glass Eye phase alone (quick)
    local n = (t - 10) / 10, k = (t - 10) % 10;
    if (n >= L.len()) {
        if (me == 1 && n == L.len() && k == 0) { TfcSlog("modshots2: done"); Quest.Set("MISSION_COMPLETE", 1, eQuestDataType.kQuestDataMission); DarkGame.EndMission(); }
        return;
    }
    local P = L[n];
    if (!("ms2" in ::TfcNet)) ::TfcNet.ms2 <- { used = {}, g = 0 };
    local M = ::TfcNet.ms2;
    if (me == 1 && k == 0 && ("guard" in P) && ("aim" in ::TfcNet)) {
        local g = TfcXGuard(M.used);
        if (g) {
            M.used[g] <- true; M.g = g; M.home <- Object.Position(g);
            TfcXBlind(g, true);
            local a = ::TfcNet.aim, r = a[3] * PI / 180.0, av = TfcPartnerAvatar();
            Object.Teleport(g, vector(a[0] + 7.0 * cos(r), a[1] + 7.0 * sin(r), Object.Position(av).z), vector(0, 0, a[3]));   // a wall stands ~11 ft out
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

// ---- v17: the partner's avatar looks and moves like them --------------------------------------------
// Each player reports "<skin> <weapon>" (TfcAvState, on change and every 5 s) and its swings (TfcAvAct, from the
// game's StartWindup / StartAttack / EndAttack messages on the player). The other machine gives the partner's
// avatar the skin's model for that weapon (zz_coop_skins.nut: a sword model and a bow model) and plays the
// motion through the proxy (tfcoop_avtags: once = until the motion ends, hold = again each time it ends).
// The NPC motions need the model's actor tags ("withsword", "withbow"), or nothing matches.
function TfcSkinRow(key)
{
    if (!("TFC_SKINS" in getroottable())) return ["garrett", "Garrett", "expgarsw", "expgarb", "withsword", "", ""];
    foreach (sk in ::TFC_SKINS) if (sk[0] == key) return sk;
    return ::TFC_SKINS[0];
}

function TfcLookKey()   // our outfit and colour as a skin key ("garrett", "garrett_red"); an older "garrett_red" skin works too
{
    local A = ::TfcAv, k = (A.colour == "original" || A.colour == "") ? A.skin : A.skin + "_" + A.colour;
    if ("TFC_SKINS" in getroottable()) {
        foreach (sk in ::TFC_SKINS) if (sk[0] == k) return k;
        foreach (sk in ::TFC_SKINS) if (sk[0] == A.skin) return A.skin;   // a colour this outfit doesn't take
    }
    return "garrett";
}

function TfcWeaponKind()   // what our player holds: sword, blackjack, bow (any arrow) or none
{
    local w = 0;
    try { w = DarkUI.InvWeapon(); } catch (e) { TfcQuiet(e, __WHERE__); }
    if (!w || !Object.Exists(w)) return "none";
    local a = w;
    for (local i = 0; i < 8 && a; i++) {
        local n = Object.GetName(a).tolower();
        if (n.find("blackjack") != null) return "blackjack";
        if (n.find("sword") != null) return "sword";
        local up = Object.Archetype(a);
        if (!up || up == a) break;
        a = up;
    }
    return "bow";
}

function TfcCarriedBody(plr)   // the creature our player carries, or 0
{
    foreach (l in Link.GetAll("Contains", plr)) {
        local d = sLink(l).dest;
        if (Object.Exists(d) && Object.InheritsFrom(d, "Creature")) return d;
    }
    return 0;
}

function TfcAvSend(plr, force)
{
    if (!Networking.IsMultiplayer() || Networking.NumPlayers() < 2) return;
    local A = ::TfcAv, D = ::TfcDeath, st = TfcLookKey() + " " + TfcWeaponKind() + " " + TfcCarriedBody(plr);
    if (st == A.sent && !force) return;
    if (st != A.sent) TfcSlog("avatar: we look like " + st);
    A.sent = st;
    // v18: also our life count and whether we are ending the mission for both - the partner's copy puts right a
    // death, respawn or mission end whose own message was lost
    Networking.Broadcast(plr, "TfcAvState", false, st + " " + D.life + " " + (D.ending ? 1 : 0));
}

// v18: the partner's heartbeat (TfcAvState): what they carry, their life count, ending the mission. Events whose
// own message was lost are put right here; the events themselves stay the fast path.
function TfcHeartbeat(av, carried, life, ending)
{
    local D = ::TfcDeath;
    if (ending && !D.ending && !D.ended) {   // they are failing the mission for both and their TfcDead/TfcEndNow got lost
        TfcNetLog("heartbeat: the partner is ending the mission");
        D.ending = true;
        TfcSay("The mission is lost.", 4000);
        SetOneShotTimer(::TfcNet.player, "TfcEndFallback", 4.0);
    }
    if (life > D.pLife) {
        if (life % 2 == 1) SendMessage(::TfcNet.player, "TfcPartnerDead", D.mode + " " + life);
        else SendMessage(::TfcNet.player, "TfcPartnerAlive", "heartbeat " + life);
    }
    // host: the partner says it carries nothing, but its avatar here still holds a body it held: put it down
    if (TfcMe() == 1 && carried == 0 && ("pCarry" in ::TfcNet) && ::TfcNet.pCarry) {
        local o = ::TfcNet.pCarry;
        ::TfcNet.pCarry = 0;
        local held = false;
        foreach (l in Link.GetAll("Contains", av)) if (sLink(l).dest == o) held = true;
        if (held) {
            TfcNetLog("heartbeat: the partner no longer carries " + o + " - putting it down");
            ::TfcAv.dropHold = o; ::TfcAv.dropAt = Engine.SimTime();   // batch D
            try { if (!TfcBodyPut(av, o, 0)) SetOneShotTimer(av, "TfcBodyPut", 0.1, o + " 1"); } catch (e) { TfcNetLog("ERROR (body put, heartbeat): " + e); }
        }
    } else if (TfcMe() == 1 && carried) ::TfcNet.pCarry <- carried;
}

function TfcAvApply(av, data)   // the partner's "<skin> <weapon>"
{
    local p = split(data, " ");
    if (p.len() < 2) return;
    local A = ::TfcAv;
    if (TfcPartnerAway()) {
        // v20: they are in this mission after all (the Co-op page loaded it for them after they had gone to the
        // menus, run e1): show them again. A heartbeat still on its way as they left doesn't count (5 s).
        if (Engine.SimTime() - ::TfcNet.awayAt < 5000) return;
        TfcShowPartner();
    }
    if (("TFC_TEST" in getroottable()) && (::TFC_TEST == "skins" || ::TFC_TEST.find("probe") == 0)) return;   // these tests set the looks themselves
    A.pSkin = p[0]; A.pWeap = p[1];
    try { TfcAvCarry(av, (p.len() > 2) ? p[2].tointeger() : 0); } catch (e) { TfcNetLog("ERROR (avatar carry): " + e); }
    if (p.len() > 4) try { TfcHeartbeat(av, p[2].tointeger(), p[3].tointeger(), p[4].tointeger()); } catch (e) { TfcNetLog("ERROR (heartbeat): " + e); }
    // v31: both hands are on the body they carry: no weapon shows (the bow stayed in the left hand, run cb1)
    local key = TfcAvLook(av, TfcSkinRow(p[0]), (p.len() > 2 && p[2] != "0") ? "none" : p[1]);
    if (key != "") TfcSlog("avatar: partner is " + data + ", " + key);
}

// v17: how the avatar looks with this skin and weapon. The skin meshes (make_skins.py) have the cloth as replace0
// and, on the sword mesh, the sword as replace1: OTxtRepr0 = the cloth texture (original or a recolour), OTxtRepr1 =
// the sword, or TFC_none (draws nothing) when the hand holds anything else. The blackjack is the game's HD model
// on the right wrist (no offset: run pr4). As in the first-person view, no weapon shows when the hand is empty
// (v19; the hip sword of v17 is gone). Returns what changed, or "".
function TfcAvLook(av, sk, weap)
{
    local A = ::TfcAv, bow = weap == "bow", model = bow ? sk[3] : sk[2], tex = bow ? sk[6] : sk[5];
    local key = model + " " + tex + " " + weap;
    if (key == A.applied && av == A.appliedAv) return "";
    Property.SetSimple(av, "ModelName", model);   // always: Property.Get returns the old name for a while after a change
    if (tex != "") Property.SetSimple(av, "OTxtRepr0", tex);
    if (model == sk[2]) Property.SetSimple(av, "OTxtRepr1", (weap == "sword") ? "mesh/txt16/ND-plsword" : "mesh/txt16/TFC_none");
    TfcAvHeld(av, "held", (weap == "blackjack") ? "blacjack" : "", 10, "");                    // right wrist
    // v19: no sword at the hip any more: like the first-person view, a sword shows only when it is in hand (the
    // sheathed model went through the body, and its blade stuck out by the hand - the user took it for a loose sword)
    TfcAvHeld(av, "belt", "", 4, "");
    A.applied = key; A.appliedAv = av;
    return key;
}

// An object on one of the avatar's joints (slot "held", "belt" or "bow"), or none. Local only: a networked object
// and its link would be copied to the partner, whose copy of our avatar is their own player (see TfcAvCarry).
function TfcAvHeld(av, slot, model, joint, xf)
{
    local A = ::TfcAv;
    if ((slot in A) && A[slot] && Object.Exists(A[slot])) {
        if (model != "" && Property.Get(A[slot], "ModelName") == model) return;
        Object.Destroy(A[slot]);
    }
    A[slot] <- 0;
    if (model == "" || !av) return;
    local o = TfcTempMake(Object.Named("Marker"));
    Property.SetSimple(o, "ModelName", model);
    Property.SetSimple(o, "RenderType", 0);
    try { Property.Set(o, "ExtraLight", "Amount (-1..1)", 0.3); Property.Set(o, "ExtraLight", "Additive?", true); } catch (e) { TfcQuiet(e, __WHERE__); }
    local l = Link.Create("CreatureAttachment", av, o);
    LinkTools.LinkSetData(l, "Joint", joint);
    if (xf != "") Debug.Command("tfcoop_attachxf", l + " " + xf);
    A[slot] = o;
}

// The game's own sounds for the partner's swings and bow, at their avatar.
function TfcAvSound(av, schema)
{
    local sc = Object.Named(schema);
    if (av && sc) try { Sound.PlaySchemaAtObject(av, sc, av); } catch (e) { TfcQuiet(e, __WHERE__); }
}

// v17: is the partner walking? (their avatar's position, sampled by our player's 0.25 s poll). A held wind-up or
// bow draw replays a standing motion and froze the legs; when they move it is let go and the walk goes on.
// v31: carrying a body, or a bow at rest, the avatar stands and walks with its own motions (the proxy swaps the
// game's stand / walk: tfcoop_avstyle). Only skins whose mesh holds a bow (not the Hammerite's attached one).
function TfcAvStyleTick()
{
    local A = ::TfcAv, sk = TfcSkinRow(A.pSkin), st = "off";
    if (::TfcDeath.partnerDead || TfcPartnerAway()) st = "off";
    else if (A.carryObj && A.standin) st = "carry";
    else if (A.pWeap == "bow" && sk[3] != sk[2]) st = "bow";
    if (!("style" in A) || A.style != st) { Debug.Command("tfcoop_avstyle", st); A.style <- st; }
}

function TfcAvMotionPoll()
{
    local A = ::TfcAv, av = TfcPartnerAvatar();
    if (!av) return;
    try { TfcAvStyleTick(); } catch (e) { TfcSlog("avatar style: " + e); }
    local p = Object.Position(av);
    A.moving <- ("lastPos" in A) && (p - A.lastPos).Length() > 0.35;   // over ~1.4 ft/s
    A.lastPos <- p;
    if (A.moving && ("holding" in A) && A.holding) { Debug.Command("tfcoop_avtags", "off"); A.holding = false; }
    if (("using" in A) && A.using && (A.moving || Engine.SimTime() - A.useAt > 2500)) TfcAvUse("unpick", 0.0);   // v34
    // v19: like the first-person view: a sword or blackjack in hand is held up, ready (the guards' sword stance),
    // while the partner stands; walking plays the normal walk. A swing or flinch plays out first (~1.2 s).
    if (!("stance" in A)) A.stance <- false;
    if (!("holding" in A)) A.holding <- false;
    local since = Engine.SimTime() - (("actAt" in A) ? A.actAt : -100000);
    local want = !A.moving && (A.pWeap == "sword" || A.pWeap == "blackjack") && !A.holding && !A.carryObj && !(("using" in A) && A.using)
                 && !::TfcDeath.partnerDead && !TfcPartnerAway();
    if (since < 1200) return;
    if (want && !A.stance) { Debug.Command("tfcoop_avtags", "hold stand, meleecombat, " + TfcSkinRow(A.pSkin)[4]); A.stance = true; }
    else if (!want && A.stance) { if (!A.holding) Debug.Command("tfcoop_avtags", "off"); A.stance = false; }
}

// What the partner carries: a plain creature with the body's model (TFC_BodyStandIn: no AI, so no guard can find it
// and it makes no sound), posed by the proxy (tfcoop_pose; v31: tfccbody, folded at the waist - make_poses.py), then
// attached over the avatar's right shoulder (CreatureAttachment at the abdomen joint, placed by tfcoop_attachxf),
// legs down the front, head down the back. It waits out of sight while the pose blends in (attached ~0.75 s later:
// TfcAvCarryAttach). The avatar holds it with tfcoop_avstyle carry (TfcAvStyleTick).
// the folded body on the abdomen joint: x forward, y left, z up (ft); heading, pitch, bank (run cb1: at y -0.5 it
// went through the carrier's neck)
::TFC_CARRY_XF <- "0 -0.75 1.3 180 0 0";
::TFC_CARRY_POSE <- "tfccbody";   // its pose (make_poses.py)
function TfcAvCarryClear()
{
    local A = ::TfcAv;
    if (A.carryLink) try { Link.Destroy(A.carryLink); } catch (e) { TfcQuiet(e, __WHERE__); }
    if (A.standin && Object.Exists(A.standin)) Object.Destroy(A.standin);
    A.standin = 0; A.carryLink = 0; A.carryObj = 0; A.carryPending = 0;
}
function TfcAvCarry(av, o)
{
    local A = ::TfcAv;
    if (o && o == A.dropHold) A.dropHold = 0;   // back in their hands after a put-down with no room
    // batch D: they let go of it and the host is putting it down: the stand-in stays until that is done (it
    // went at once before, and came back ~0.75 s after a put-down with no room)
    if (!o && A.dropHold && A.dropHold == A.carryObj && Engine.SimTime() - A.dropAt < 3000) return;
    if (o == A.carryObj && (!o || (A.standin && Object.Exists(A.standin)))) return;
    TfcAvCarryClear();
    if (!o || !Object.Exists(o)) return;
    // local only from the start: a networked stand-in and its link would be copied to the partner, whose copy of
    // our avatar is their own player (run ca4: the client's Garrett got the creature attached and fell out of the world)
    local s = TfcTempMake(Object.Named("TFC_BodyStandIn"));
    local model = Property.Get(o, "ModelName");
    if (model) Property.SetSimple(s, "ModelName", model);
    Object.Teleport(s, Object.Position(av) + vector(0, 0, -60.0), vector(0, 0, 0));
    try { Physics.DeregisterModel(s); } catch (e) { TfcQuiet(e, __WHERE__); }
    Debug.Command("tfcoop_pose", s + " " + ::TFC_CARRY_POSE);   // its last frame stays when the motion ends (run cb1)
    A.carryObj = o; A.standin = s; A.carryPending = 3;   // attached by our player's 0.25 s poll after ~0.75 s (proxies get no timers)
    TfcSlog("avatar: partner carries " + o + " (" + model + "), stand-in " + s + " (local only " + Networking.LocalOnly(s) + ")");
}
function TfcAvCarryAttach(av)
{
    local A = ::TfcAv;
    A.carryPending = 0;
    if (!av || !A.standin || !Object.Exists(A.standin)) return;
    local had = Physics.HasPhysics(A.standin);
    try { Physics.DeregisterModel(A.standin); } catch (e) { TfcQuiet(e, __WHERE__); }   // the pose gives the creature its physics back; attached, it would push the avatar
    TfcSlog("avatar: stand-in " + A.standin + " physics " + had + " -> " + Physics.HasPhysics(A.standin));
    local l = Link.Create("CreatureAttachment", av, A.standin);
    LinkTools.LinkSetData(l, "Joint", 3);   // abdomen
    Debug.Command("tfcoop_attachxf", l + " " + ::TFC_CARRY_XF);   // v31: over the right shoulder
    A.carryLink = l;
}

// v31: the drawn bow aims where the partner looks: 7 held poses (make_poses.py tfcaim0..6), 60 deg down to 60 up.
// The partner's script sends its view's pitch with the draw ("windup <up>") and again while it holds it ("aim <up>").
function TfcAimTag(up)
{
    local i = (up / 20.0 + 3.5).tointeger();
    return "tfcaim" + ((i < 0) ? 0 : (i > 6) ? 6 : i);
}
function TfcAimUp()   // our view's pitch, degrees up
{
    local pt = Camera.GetFacing().y;
    if (pt > 180) pt -= 360;
    return -pt;
}
function TfcAimPoll(plr)   // while we hold the bow drawn: the pitch, when it changed by 6 deg or more
{
    local A = ::TfcAv;
    if (!("drawing" in A) || !A.drawing) return;
    if (TfcWeaponKind() != "bow") { A.drawing = false; return; }   // put away or switched without loosing
    local up = TfcAimUp();
    if (fabs(up - A.aimSent) < 6.0) return;
    A.aimSent = up;
    Networking.Broadcast(plr, "TfcAvAct", false, format("aim %.0f", up));
}

function TfcAvAction(data)   // the partner's swing: windup / attack / end (v31: windup and aim carry the bow's pitch)
{
    local w = split(data, " "), up = (w.len() > 1) ? w[1].tofloat() : 0.0;
    data = (w.len() > 0) ? w[0] : "";
    if (data == "pick" || data == "unpick" || data == "reach") { TfcAvUse(data, up); return; }   // v34
    if (data == "knob") { if (w.len() > 2) Debug.Command("tfcoop_knob", w[1] + " " + w[2]); return; }   // v35: the partner's lock knob
    local A = ::TfcAv, tags = TfcSkinRow(A.pSkin)[4], bow = A.pWeap == "bow";
    if (data == "aim") {
        if (bow && ("holding" in A) && A.holding) {
            local t = TfcAimTag(up);
            if (!("aimTag" in A) || t != A.aimTag) {
                Debug.Command("tfcoop_avtags", "then " + t); A.aimTag <- t;
                if ("TFC_TEST" in getroottable()) TfcSlog(format("avatar: partner aims %.0f deg up -> %s", up, t));
            }
        }
        return;
    }
    local moving = ("moving" in A) && A.moving;
    if (!("holding" in A)) A.holding <- false;
    local av = TfcPartnerAvatar(), sk = TfcSkinRow(A.pSkin);
    if (TfcPartnerAway()) return;   // v19
    if (!("stance" in A)) A.stance <- false;
    if (data == "hit") {   // the partner was hurt: a flinch (not during a wind-up, not when dead)
        if (!A.holding && !::TfcDeath.partnerDead) {
            Debug.Command("tfcoop_avtags", "once receivewound, " + tags);
            A.stance = false; A.actAt <- Engine.SimTime();   // v19: the ready stance comes back after it
        }
        return;
    }
    if (bow && sk[3] == sk[2]) TfcAvHeld(av, "bow", (data == "windup") ? "bow" : "", 9, "");   // no bow mesh: the bow in the left hand while drawing
    if (data == "windup" && bow) TfcAvSound(av, "bow_begin");
    if (data == "attack") TfcAvSound(av, bow ? "bowtwang_player" : (A.pWeap == "blackjack") ? "bjack_swing" : ["sword_swing_S", "sword_swing_M", "sword_swing_L"][A.dir % 3]);
    if (data == "windup") {
        if (!moving) {   // walking: no stance, the walk goes on
            if (bow) {   // v31
                A.aimTag <- TfcAimTag(up); Debug.Command("tfcoop_avtags", "seq tfcbdraw|" + A.aimTag);
                if ("TFC_TEST" in getroottable()) TfcSlog(format("avatar: partner draws, %.0f deg up -> %s", up, A.aimTag));
            }
            else Debug.Command("tfcoop_avtags", "hold stand, meleecombat, " + tags);
            A.holding = true;
        }
    } else if (data == "attack") {
        A.holding = false;
        A.stance = false; A.actAt <- Engine.SimTime();   // v19: the swing replaces the ready stance; the poll brings it back
        if (bow) { Debug.Command("tfcoop_avtags", "off"); A.act = data; return; }
        local t;
        if (A.pWeap == "blackjack") t = "meleecombat, attack, specialattack, " + tags;   // overhead
        else { t = "meleecombat, attack, direction " + [0, 5, 6][A.dir % 3] + ", " + tags; A.dir++; }
        Debug.Command("tfcoop_avtags", "once " + t);
    } else if (data == "end") {
        if (A.act == "windup" && A.holding) { Debug.Command("tfcoop_avtags", "off"); A.stance = false; }   // wound up, never swung
        A.holding = false;
    }
    A.act = data;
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
// v30: the partner's avatar faces the ladder or rope it climbs, wherever the partner looks. The engine turns the avatar
// to the partner's view; the proxy (tfcoop_climbto x y) turns it to that point instead while the partner is in climbing
// mode. Here: the nearest climbable (archetype "climbable": ladders, ropes, vines) to the partner's avatar, within
// 3.5 ft across the ground. Climbables are found by a rolling scan, 400 ids per quarter second (all 8192 in about
// 5 s), so ropes from rope arrows join the list soon after they hang. v36: a rope (archetype Rope: placed ropes, rope
// arrow ropes, vines) or a pole adds "rope": the proxy then plays the rope motions instead of the ladder ones.
::TfcClimb <- { list = [], scanAt = 1, sent = "" };
function TfcClimbFaceTick()
{
    local C = ::TfcClimb, arch = Object.Named("climbable");
    if (!arch) return;
    for (local n = 0; n < 400; n++) {
        local o = C.scanAt;
        C.scanAt = (o >= 8191) ? 1 : o + 1;
        local at = C.list.find(o), is = Object.Exists(o) && Object.InheritsFrom(o, arch);
        if (is && at == null) C.list.append(o);
        else if (!is && at != null) C.list.remove(at);
    }
    local av = TfcPartnerAvatar(), s = "-";
    if (av) {
        local p = Object.Position(av), best = 3.5, found = 0, bx = 0.0, by = 0.0;
        foreach (o in C.list) {
            if (!Object.Exists(o)) continue;
            local q = Object.Position(o), d = sqrt((q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y));
            if (d < best) { best = d; found = o; bx = q.x; by = q.y; }
        }
        local rope = Object.Named("Rope"), pole = Object.Named("ParticlePole");   // v36 (review): looked up, as "climbable" is
        if (found) s = format("%.2f %.2f", bx, by) + (((rope && Object.InheritsFrom(found, rope)) || (pole && Object.InheritsFrom(found, pole))) ? " rope" : "");
    }
    if (s != C.sent) {
        C.sent = s; Debug.Command("tfcoop_climbto", s);
        if (("TFC_TEST" in getroottable()) && ::TFC_TEST.find("climb") == 0) TfcSlog("climb: the partner's avatar faces " + s);
    }
}

// ---- v34: the partner's avatar picks locks and reaches for what they use -----------------------------------
// Each player's own frobs come from the frob scripts on the things used (TfcFrobClaim on doors, footlockers and
// crystals; TfcUseWatch on levers, buttons and other locked things) and from the player's Container message
// (pickups). The frobber's machine sends TfcAvAct "reach <dz>", "pick <dz>" (again every second while it lasts) or
// "unpick"; dz = how far above the frobber's position the thing is (ft), which picks the waist-high or the low motion
// (make_poses.py: tfcpick / tfcpickl, tfcreach / tfcreachl). When the frob message runs on the machine that shows the
// frobber's avatar (a hosted object frobbed by the client runs on the host), that machine plays it itself. A reach
// right after another one (a footlocker's contents) is not played again.
// Picking: the lock gets no FrobTool messages (run ur2), but a stream of TweqComplete while it is worked on (bursts
// every ~0.25 s; only on the host's copy) and its knob turns. v36 (review): only the knob counts - our own knob angles
// from the pick code (the proxy's tp_coop_knobobj, both copies); TweqComplete also came from levers, footlocker lids
// and the partner's relayed knob. With a lockpick in our hand within 8 ft, that is our player picking it. No knob
// angle for 1.5 s: stopped
// (some locks take several goes, Use let go and pressed again between them: the avatar stays at the lock).
::TFC_USE_LOW <- -2.0;   // dz below this: the low motions (a first guess, to check against run ur1's log)
::TfcUse <- { mine = null, reachAt = -100000, sentAt = -100000 };

function TfcUseDz(o, who)
{
    try { return Object.Position(o).z - Object.Position(who).z; } catch (e) { return 0.0; }
}

function TfcUseSay(s) { if ("TFC_TEST" in getroottable()) TfcSlog("use: " + s); }

// a frob message on o (kind: "world" = FrobWorldBegin, "toolb" / "toole" = FrobToolBegin / FrobToolEnd)
function TfcUseMsg(o, kind)
{
    if (!Networking.IsMultiplayer() || Networking.NumPlayers() < 2 || !::TfcNet.player) return;
    local m = message(), f = 0, tool = 0;
    try { f = m.Frobber; tool = m.SrcObjId; } catch (e) { return; }
    local av = TfcPartnerAvatar(), ours = f == ::TfcNet.player;
    TfcUseSay(format("%s on %d by %d (%s), tool %d", kind, o, f, ours ? "our player" : (av && f == av) ? "the partner's avatar" : "other", tool));
    if (!ours && (!av || f != av)) return;
    local pick = kind != "world" && tool && Object.Exists(tool) && Property.Possessed(tool, "PickSrc");
    if (kind == "toole" || pick) return;   // picking is told by the lock's knob (TfcUsePicking)
    local act = format("reach %.2f", TfcUseDz(o, f));
    if (!ours) { TfcAvAction(act); return; }
    TfcUseSend(act);
}

function TfcUsePicking(o)   // our knob turned on lock o (the pick code): are we picking it?
{
    if (!Networking.IsMultiplayer() || Networking.NumPlayers() < 2 || !::TfcNet.player) return;
    local plr = ::TfcNet.player, it = DarkUI.InvItem(), now = Engine.SimTime(), U = ::TfcUse;
    if (!it || !Object.Exists(it) || !Property.Possessed(it, "PickSrc")) return;
    if ((Object.Position(o) - Object.Position(plr)).Length() > 8.0) return;
    if (U.mine && U.mine.o == o) { U.mine.at = now; return; }
    U.mine = { o = o, dz = TfcUseDz(o, plr), at = now, from = Object.Position(plr) };
    TfcUseSend(format("pick %.2f", U.mine.dz));
}

function TfcUseSend(act)
{
    ::TfcUse.sentAt = Engine.SimTime();
    try { Networking.Broadcast(::TfcNet.player, "TfcAvAct", false, act); } catch (e) { TfcQuiet(e, __WHERE__); }
    TfcUseSay("sent " + act);
}

function TfcUsePickup(plr, o)   // o just went into our inventory
{
    if (!Networking.IsMultiplayer() || Networking.NumPlayers() < 2 || ::TfcNet.tick < 6) return;   // not the gear given at the start
    if (Engine.SimTime() - ::TfcUse.sentAt < 1000) return;   // the footlocker's or crystal's own reach
    local dz = 0.0, d = (Object.Position(o) - Object.Position(plr)).Length();
    if (d > 0.1 && d < 10.0) dz = TfcUseDz(o, plr);   // where it lay, if the engine still says
    TfcUseSend(format("reach %.2f", dz));
}

function TfcUsePoll(plr)   // every 0.25 s: while we pick a lock, tell the partner's copy again each second
{
    local U = ::TfcUse;
    // v35: our lock knob's angle (the proxy's tp_coop_knobobj / tp_coop_knob) turns the same knob on the partner's copy
    local ko = TfcQ("tp_coop_knobobj"), kp = TfcQ("tp_coop_knob");
    if (ko && (!("knob" in U) || U.knob != ko + " " + kp)) {
        U.knob <- ko + " " + kp;
        try { Networking.Broadcast(plr, "TfcAvAct", false, "knob " + U.knob); } catch (e) { TfcQuiet(e, __WHERE__); }
    }
    // the knob turning is also how the client knows it picks: its copy of a hosted lock sends its scripts no
    // TweqComplete (run pc6), the host's own lock does
    if (ko) try { TfcUsePicking(ko); } catch (e) { TfcQuiet(e, __WHERE__); }
    if (!U.mine) return;
    local now = Engine.SimTime();
    if (!Object.Exists(U.mine.o) || now - U.mine.at > 1500 || (Object.Position(plr) - U.mine.from).Length() > 1.5) {
        U.mine = null; TfcUseSend("unpick 0"); return;   // the tweqs stopped (let go, or the lock opened), or we walked off
    }
    if (now - U.sentAt >= 1000) TfcUseSend(format("pick %.2f", U.mine.dz));
}

function TfcAvUse(kind, dz)   // the partner picks a lock / stopped / reaches for something
{
    local A = ::TfcAv, now = Engine.SimTime();
    if (!("using" in A)) { A.using <- false; A.useAt <- 0; A.useTag <- ""; }
    if (kind == "unpick") {   // v36 (review): before the checks below, or a partner killed at a lock kept picking
        if (!A.using) return;
        Debug.Command("tfcoop_avtags", "off");
        A.using = false; A.actAt <- now;
        TfcUseSay("partner stopped picking");
        return;
    }
    if (TfcPartnerAway() || ::TfcDeath.partnerDead || A.carryObj) return;
    local low = dz < ::TFC_USE_LOW;
    if (kind == "pick") {
        local t = low ? "tfcpickl" : "tfcpick";
        A.useAt = now;
        if (!A.using || A.useTag != t) {
            Debug.Command("tfcoop_avtags", "hold " + t);
            A.using = true; A.useTag = t; A.stance <- false;
            TfcUseSay(format("partner picks a lock (dz %.2f): %s", dz, t));
        }
        return;
    }
    if (A.using || (("holding" in A) && A.holding) || now - ::TfcUse.reachAt < 1500) return;
    ::TfcUse.reachAt = now;
    local t = low ? "tfcreachl" : "tfcreach";
    Debug.Command("tfcoop_avtags", "once " + t);
    A.stance <- false; A.actAt <- now;   // the ready stance comes back after it
    TfcUseSay(format("partner reaches (dz %.2f): %s", dz, t));
}

// v35: our lockpicks and keys run their frobs on this machine (TFC_LocalTool, see zz_coop_net.dml): a client's pick
// or key on a hosted lock otherwise went to the host, which can't use the client's own tool.
function TfcMarkTools(plr)
{
    if (!plr || !Networking.IsMultiplayer()) return;
    local n = 0;
    foreach (l in Link.GetAll("Contains", plr)) {
        local o = sLink(l).dest;
        if (!Object.Exists(o) || Object.HasMetaProperty(o, "TFC_LocalTool")) continue;
        if (!Property.Possessed(o, "PickSrc") && !Property.Possessed(o, "KeySrc")) continue;
        Object.AddMetaProperty(o, "TFC_LocalTool");
        n++;
    }
    if (n) TfcNetLog("net: " + n + " lockpicks and keys use locks on this machine");
}

// v35: the host gives every pickable lock its PickState (how far it is picked) before anyone picks it. StartPicking
// makes it when it is missing, but on the client the lock is the host's object and the new property only arrives
// back from the host later: the client's first go at a lock did nothing (run pc2: StartPicking, then the step stopped
// at "no PickState"; the second go picked).
function TfcPickStates()
{
    if (TfcMe() != 1) return;
    local n = 0;
    foreach (k, v in ::TfcSync.keys) {
        if (k[0] != 'l') continue;
        local o = k.slice(1).tointeger();
        if (!Object.Exists(o) || Property.Possessed(o, "PickState")) continue;
        if (!Property.Possessed(o, "PickCfg") && !Property.Possessed(o, "AdvPickStateCfg")) continue;
        Property.Add(o, "PickState");
        n++;
    }
    if (n) TfcNetLog("net: " + n + " pickable locks given a pick state");
}

// levers, buttons and gongs (hosted devices) and locked things without a frob claim get TfcUseWatch. Not on an
// object with Scripts of its own, or with a metaproperty that has Scripts (a mission's or another mod's): a second
// Scripts value on the object would hide that one.
function TfcMetaScripts(o)
{
    foreach (l in Link.GetAll("MetaProp", o)) { local m = sLink(l).dest; if (Property.PossessedSimple(m, "Scripts")) return true; }
    return false;
}
function TfcMarkUse()
{
    local n = 0, cand = {};
    foreach (k, v in ::TfcSync.keys) if (k[0] == 'l') cand[k.slice(1).tointeger()] <- true;
    foreach (o, v in ::TfcNet.watch) if (Object.Exists(o) && TfcHasScript(o, ::TfcNet.hostScripts)) cand[o] <- true;
    foreach (o, v in cand) {
        if (!Object.Exists(o) || Object.InheritsFrom(o, "Door") || Object.InheritsFrom(o, "Creature")) continue;
        if (Object.HasMetaProperty(o, "TFC_FrobClaim") || Object.HasMetaProperty(o, "TFC_UseWatch") || Property.PossessedSimple(o, "Scripts") || TfcMetaScripts(o)) continue;
        Object.AddMetaProperty(o, "TFC_UseWatch");
        n++;
    }
    if (n) TfcNetLog("net: " + n + " levers, buttons and locked things tell the partner when they are used");
}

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
        if (i == ::TFC_AVANIM.len()) { if (i > 0) Debug.Command("tfcoop_avtags", "off"); TfcAvAnimSay("done"); }
        return;
    }
    local kind = ::TFC_AVANIM[i][0], arg = ::TFC_AVANIM[i][1], res = "";
    if (kind == "skinsw" || kind == "skinbw") {   // test=skins: the gallery
        local sk = ::TFC_SKINS[arg.tointeger()], bow = kind == "skinbw";
        Debug.Command("tfcoop_avtags", "off");
        TfcAvLook(av, sk, bow ? "bow" : "sword");
        TfcAvHeld(av, "bow", (bow && sk[3] == sk[2]) ? "bow" : "", 9, "");   // the Hammerite draws the attached bow
        if (bow) Debug.Command("tfcoop_avtags", "once rangedcombat, withbow");
        TfcAvAnimSay(format("phase %d %s %s (%s) model %s", i + 1, kind, sk[0], sk[1], bow ? sk[3] : sk[2]));
        return;
    }
    if (kind != "tags" && kind != "swing" && ["carrybow", "carryhead"].find(::TFC_TEST) == null) Debug.Command("tfcoop_avtags", "off");   // carrybow: the game drives the avatar
    if (kind == "kogod") {   // knock out the guard nearest the avatar (the real one), note his motion as he falls
        local best = 0, bd = 1e9, ap = Object.Position(av);
        for (local j = 2; j < 6000; j++) {
            if (!Object.Exists(j) || !Object.InheritsFrom(j, "Human") || Object.InheritsFrom(j, "Avatar")) continue;
            local d = (Object.Position(j) - ap).Length();
            if (d < bd) { bd = d; best = j; }
        }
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
        ::TfcAv.applied = "";
        res = TfcAvLook(av, TfcSkinRow(w[0]), w[1]);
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
        local best = 0, bd = 1e9, ap = Object.Position(av);
        for (local j = 2; j < 6000; j++) {
            if (!Object.Exists(j) || !Object.InheritsFrom(j, "Human") || Object.InheritsFrom(j, "Avatar")) continue;
            local d = (Object.Position(j) - ap).Length();
            if (d < bd) { bd = d; best = j; }
        }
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
        local best = 0, bd = 1e9, ap = Object.Position(av);
        for (local j = 2; j < 6000; j++) {
            if (!Object.Exists(j) || !Object.InheritsFrom(j, "Human") || Object.InheritsFrom(j, "Avatar")) continue;
            local d = (Object.Position(j) - ap).Length();
            if (d < bd) { bd = d; best = j; }
        }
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
        local w = split(arg, "|"), T = ::TfcAv;
        ::TFC_CARRY_POSE = w[0]; ::TFC_CARRY_XF = w[1];
        Debug.Command("tfcoop_pose", T.standin + " " + w[0]);
        try { Physics.DeregisterModel(T.standin); } catch (e) { TfcQuiet(e, __WHERE__); }
        Debug.Command("tfcoop_attachxf", T.carryLink + " " + w[1]);
        res = "stand-in " + T.standin + " link " + T.carryLink;
    } else if (kind == "cxf") {   // the partner's carried body (TfcAvCarryAttach's link) placed another way
        Debug.Command("tfcoop_attachxf", ::TfcAv.carryLink + " " + arg);
        res = "carry link " + ::TfcAv.carryLink;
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
        if (kind == "tags") Debug.Command("tfcoop_avtags", arg);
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
            Debug.Command("tfcoop_avtags", "once meleecombat, attack, direction 0");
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

class ZZCoopNet extends SqRootScript
{
    // Runs when the mission loads (before the shop) and again when gameplay starts.
    constructor()
    {
        if (!TfcFirstOfBurst("ctor")) return;   // the engine builds this ~94 times per load: work once
        try { TfcShopMoney(); } catch (e) { TfcNetLog("ERROR (shop money): " + e); }
    }

    // mission ending or a save being loaded: give back the HUD pictures (they outlive the scripts)
    function OnEndScript() { try { TfcHudRelease(); } catch (e) { TfcQuiet(e, __WHERE__); } }
    // v17: our swings, for the partner's copy of our avatar
    function TfcSwing(what)
    {
        if (!Networking.IsMultiplayer() || Networking.NumPlayers() < 2) return;
        TfcAvSend(self, false);   // the weapon first, so the right motion is picked
        local A = ::TfcAv, bow = TfcWeaponKind() == "bow";
        A.drawing <- bow && what == "windup";   // v31: the bow's pitch goes with the draw, then while it is held
        if (A.drawing) { A.aimSent <- TfcAimUp(); what = format("windup %.0f", A.aimSent); }
        Networking.Broadcast(self, "TfcAvAct", false, what);
        if (("TFC_TEST" in getroottable()) && (::TFC_TEST == "avanim" || ::TFC_TEST == "swings" || ::TFC_TEST.find("combat") == 0)) TfcSlog("avatar: we swing (" + what + ", " + TfcWeaponKind() + ")");
    }
    function OnStartWindup() { TfcSwing("windup"); }
    function OnDamage()   // v17: we were hurt - the partner's copy of our avatar flinches (at most once a second)
    {
        local now = Networking.IsMultiplayer() ? time() : 0;
        if (!Networking.IsMultiplayer() || Networking.NumPlayers() < 2 || ::TfcDeath.dead) return;
        if (("hitAt" in ::TfcAv) && ::TfcAv.hitAt == now) return;
        ::TfcAv.hitAt <- now;
        Networking.Broadcast(self, "TfcAvAct", false, "hit");
    }
    function OnStartAttack() { TfcSwing("attack"); }
    function OnEndAttack() { TfcSwing("end"); }

    function OnBeginScript()
    {
        ::TfcNet.player = self;
        ::TfcQuietState.on = null;   // tp_debug.txt may have been added or removed since the last load
        // the host tells the proxy what is being played (sent to the other player with a relayed mission)
        if (Networking.IsMultiplayer() && TfcMe() == 1) {
            local t = TfcMissionText();
            if (t != "") try { Debug.Command("tfcoop_mission", t); } catch (e) { TfcQuiet(e, __WHERE__); }
        }
        // both copies: after the last mission the menus show the campaign ending, not a wait for the next mission
        if (Networking.IsMultiplayer()) try { Debug.Command("tfcoop_final", TfcFinalMission() ? "1" : "0"); } catch (e) { TfcQuiet(e, __WHERE__); }
        TfcSlog("begin script: multiplayer " + Networking.IsMultiplayer() + ", player " + TfcMe() + ", tp_coop_kit " + TfcQ("tp_coop_kit"));
        if (Networking.IsMultiplayer()) try { TfcWaitMessage(); } catch (e) { TfcSlog("wait message: " + e); }
        if (Networking.IsMultiplayer()) try { TfcSpreadEarly(self); } catch (e) { TfcNetLog("ERROR (spread): " + e); }   // v19
        if (Networking.IsMultiplayer()) try { Debug.Command("tfcoop_ids", Object.Named("Knockout") + ""); } catch (e) { TfcQuiet(e, __WHERE__); }   // v16
        if (Networking.IsMultiplayer() || TfcQ("tp_coop_kit")) SetOneShotTimer("TfcNetStart", 0.05);
    }

    function OnTimer()
    {
        local n = message().name;
        if (n == "TfcBodyLetGo") { try { TfcBodyLetGo(self); } catch (e) { TfcNetLog("ERROR (body let go): " + e); } return; }
        if (n == "TfcUnclaim") { try { TfcClaimUnlock(message().data); } catch (e) { TfcNetLog("ERROR (claim): can't unlock: " + e); } return; }   // v18
        if (n == "TfcNetStart") {
            try { TfcTestPrintRelay(); } catch (e) { TfcQuiet(e, __WHERE__); }   // v18 tests
            if (TfcQ("tp_coop_kit") == 1) {   // the client's shop run: nothing else to do in this mission
                ::TfcNet.kitRun = true;
                TfcSlog("kit: shop run - listing the gear once it settles");
                SetOneShotTimer("TfcKitTake", 0.1);
                return;
            }
            try { TfcTempSweep(); } catch (e) { TfcNetLog("ERROR (temp sweep): " + e); }   // v20: before anything new is made
            SetOneShotTimer("TfcKitPut", 0.05);   // after a shop run (client): our own gear
            ::TfcDeath.start = Object.Position(self); ::TfcDeath.startH = Object.Facing(self).z;
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST.find("die_") == 0) {   // die_end / die_watch / die_respawn
                ::TfcDeath.mode = (::TFC_TEST == "die_end") ? "endMission" : (::TFC_TEST.find("die_watch") == 0) ? "watch" : "respawn";
                if (::TFC_TEST == "die_watch_fp") ::TfcDeath.view = "firstPerson";
                if (::TFC_TEST == "die_body") { ::TfcDeath.mode = "respawn"; ::TfcDeath.at = "deathSpot"; }
                ::TfcDeath.delay = 5.0;
                TfcNetLog("test: death mode " + ::TfcDeath.mode + " (respawn delay 5 s)");
            }
            if (!::TfcNet.marked) TfcMarkWorld();
            SetOneShotTimer("TfcNetWatch", 1.0);
            SetOneShotTimer("TfcLidPoll", 0.25);
        } else if (n == "TfcTrack") {
            local more = false;
            try { more = TfcTrackTick(self); } catch (e) { TfcNetLog("ERROR (track): " + e); }
            if (more) SetOneShotTimer("TfcTrack", 0.1); else ::TfcNet.trackRunning = false;
        } else if (n == "TfcKitTake") {
            local done = true;
            try { done = TfcKitTake(self); } catch (e) { TfcSlog("kit: listing failed " + e); Debug.Command("tfcoop_kit", ""); }
            if (!done) SetOneShotTimer("TfcKitTake", 0.1);
        } else if (n == "TfcKitPut") {
            // the proxy puts our own values back the moment gameplay starts, then sets tp_coop_kit 2 (up to ~1.3 s)
            if (TfcQ("tp_coop_kit") != 2) {
                if (++::TfcNet.kitTries < 26) SetOneShotTimer("TfcKitPut", 0.05);
                return;
            }
            Quest.Set("tp_coop_kit", 0, eQuestDataType.kQuestDataCampaign);
            try { TfcKitPut(self); } catch (e) { TfcNetLog("ERROR (kit): putting the gear back failed: " + e); }
        } else if (n == "TfcLidPoll") {
            try { TfcPollLids(); } catch (e) { TfcNetLog("ERROR (lid poll): " + e); }
            try { TfcClimbFaceTick(); } catch (e) { TfcNetLog("ERROR (climb face): " + e); }   // v30
            try { TfcSyncPoll(); } catch (e) { TfcNetLog("ERROR (sync poll): " + e); }   // 0.4.1
            try { TfcAvSend(self, false); } catch (e) { TfcQuiet(e, __WHERE__); }
            try { TfcAvMotionPoll(); } catch (e) { TfcQuiet(e, __WHERE__); }
            try { TfcAimPoll(self); } catch (e) { TfcQuiet(e, __WHERE__); }   // v31
            try { TfcUsePoll(self); } catch (e) { TfcQuiet(e, __WHERE__); }   // v34
            try { TfcKoSource(); } catch (e) { TfcQuiet(e, __WHERE__); }   // v18: the knockout stand-in keeps closer to the partner (was once a second)
            if (::TfcAv.carryPending > 0 && --::TfcAv.carryPending == 0) try { TfcAvCarryAttach(TfcPartnerAvatar()); } catch (e) { TfcSlog("avatar carry attach: " + e); }
            SetOneShotTimer("TfcLidPoll", 0.25);
        } else if (n == "TfcNetWatch") {
            ::TfcNet.tick++;
            if (("TFC_TEST" in getroottable()) && ::TfcNet.tick % 5 == 0) TfcSlog("script tick " + ::TfcNet.tick + ", players " + Networking.NumPlayers());
            try { TfcBodyList(self); } catch (e) { TfcNetLog("ERROR (body list): " + e); }
            try { TfcLinkPoll(self); } catch (e) { TfcNetLog("ERROR (link poll): " + e); }
            try { TfcWaitOver(); } catch (e) { TfcQuiet(e, __WHERE__); }
            if (!("spread" in ::TfcNet)) try { TfcSpread(self); } catch (e) { TfcNetLog("ERROR (spread): " + e); }
            try { TfcKoSource(); } catch (e) { TfcNetLog("ERROR (knockout stand-in): " + e); }
            if (::TfcNet.tick % 3 == 1) try { TfcMeleeReport(self); } catch (e) { TfcQuiet(e, __WHERE__); }   // v16
            ::TfcHud.live = Networking.NumPlayers() >= 2 && TfcQ("tp_coop_sync") == 1 && !TfcPartnerAway();   // v19: not after they left
            if (::TfcHud.live && (::TfcHud.name == "" || ::TfcNet.tick % 10 == 0)) { local pi = TfcPartnerInfo(); if (pi != null) ::TfcHud.name = pi.name; }
            try { TfcLootReport(self); } catch (e) { TfcNetLog("ERROR (loot report): " + e); }
            try { TfcLootMirror(self); } catch (e) { TfcNetLog("ERROR (loot goals): " + e); }
            if (::TfcNet.tick % 5 == 2) try { TfcGearReport(self); } catch (e) { TfcNetLog("ERROR (gear report): " + e); }
            try { TfcAvSend(self, true); } catch (e) { TfcQuiet(e, __WHERE__); }   // v17 late joiners / v18 heartbeat (life, carried body): every second
            try { TfcPruneShots(); } catch (e) { TfcNetLog("ERROR (shot prune): " + e); }   // v19
            // the pickup log below reads every watched item each second: a debugging aid, test runs only (v19)
            local who = (TfcMe() == 1) ? "host" : "client";
            if ("TFC_TEST" in getroottable()) foreach (o, last in ::TfcNet.watch) {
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
            if ("TFC_TEST" in getroottable()) foreach (o, st in clone ::TfcNet.watch) if (st == "gone") delete ::TfcNet.watch[o];   // ids get reused
            if (::TfcNet.tick == 10) TfcMarkWorld();   // catch objects created after load (route bonuses?)
            local D = ::TfcDeath, pav = TfcPartnerAvatar();
            if (pav && !D.partnerDead) { D.trail.append(Object.Position(pav)); if (D.trail.len() > 12) D.trail.remove(0); }
            if (TfcMe() == 1 && Networking.NumPlayers() >= 2 && (::TfcNet.tick == 3 || ::TfcNet.tick % 20 == 0))
                Networking.Broadcast(self, "TfcCfg", false, format("%s %f %s", D.mode, D.delay, D.at));
            // test helper (driven crystal test): once both players are in, put them in front of the water
            // crystal's alcove (Bafford, crystal at 104.5 -150.7 -3.6, alcove opens to the south). The spots
            // are where arrows were launched earlier (open air), so the player drops to the floor.
            if (("TFC_TP" in getroottable()) && !("teleported" in ::TfcNet) && ::TfcNet.tick >= 8 && Networking.NumPlayers() >= 2) {   // define ::TFC_TP to enable
                ::TfcNet.teleported <- true;
                local me = TfcMe();
                local p = (me == 1) ? vector(106.0, -158.5, -2.2) : vector(104.45, -154.6, -2.2);
                Object.Teleport(self, p, vector(0, 0, (me == 1) ? 100 : 90));
                TfcNetLog("test: player " + me + " placed at " + p + "; crystal " + TfcDescribe(TfcTestItem()));
            }
            if (("TFC_TEST" in getroottable()) && !("testDone" in ::TfcNet) && ::TfcNet.tick >= 8 && Networking.NumPlayers() >= 2) {
                ::TfcNet.testDone <- true;
                if (::TFC_TEST == "walk") {
                    // avatar test: the client walks itself (pushed by velocity, so physics keeps it on the floor),
                    // the host stays put and watches the client's avatar; no input needed
                    if (TfcMe() == 2) { ::TfcNet.walkStep <- 0; SetOneShotTimer("TfcWalk", 0.05); TfcNetLog("test: client starts walking"); }
                } else if (::TFC_TEST == "lagprobe") {
                    // network audit: both walk the 8 s cycle; DrawHUD logs every frame's positions (TfcLagProbe)
                    ::TfcNet.walkStep <- 0; SetOneShotTimer("TfcWalk", 0.05);
                    ::TfcNet.lagOn <- true;
                } else if (::TFC_TEST.find("die_") == 0) {
                    // death tests: the client dies 6 s from now (late enough for the harness screenshots)
                    if (TfcMe() == 2) {
                        SetOneShotTimer("TfcKill", 6.0);
                        if (::TFC_TEST == "die_body")   // die in front of the host: 8 ft ahead on the open street (the walk test's path)
                            Object.Teleport(self, Object.ObjectToWorld(self, vector(8.0, 0, 0)), Object.Facing(self));
                    } else if (::TFC_TEST != "die_body") { ::TfcNet.walkStep <- 0; SetOneShotTimer("TfcWalk", 0.05); }   // the host walks (a trail to respawn on, something to watch)
                } else if (::TFC_TEST == "guard") {
                    if (TfcMe() == 2) TfcGuardTest(self);
                } else if (::TFC_TEST == "achdet") {
                    // achievements test: the client stands on a guard's patrol route (seen), the host completes
                    // the mission 25 s later; the proxy logs show which copy reports which achievement
                    if (TfcMe() == 2) TfcGuardTest(self);
                    else SetOneShotTimer("TfcTestWin", 25.0);
                } else if (::TFC_TEST == "win") {
                    // session test: the client tries a quick save (must be refused), then the host completes
                    // the mission and the client's mission must end as complete too
                    if (TfcMe() == 2) { TfcNetLog("test: client quick save"); Debug.Command("quick_save", ""); }
                    else SetOneShotTimer("TfcTestWin", 8.0);
                } else if (::TFC_TEST == "fail") {   // batch D: the host fails the mission (debrief Restart / Load Game)
                    if (TfcMe() == 1) SetOneShotTimer("TfcTestFail", 6.0);
                } else if (::TFC_TEST == "hud" || ::TFC_TEST == "hudtag" || ::TFC_TEST == "hudjit" || ::TFC_TEST == "hudgrid") {
                    // HUD test: the client steps 8 ft ahead on the open street (the die_body spot), then the host
                    // turns a quarter left every 3 s: the client is on its right, behind, left, then ahead again
                    if (TfcMe() == 2) {
                        Object.Teleport(self, Object.ObjectToWorld(self, vector(8.0, 0, 0)), Object.Facing(self));
                        TfcSlog("hud test: client stepped 8 ft ahead");
                    } else if (::TFC_TEST == "hud") { ::TfcNet.hudPhase <- 0; ::TfcNet.hudH <- Object.Facing(self).z; }
                } else if (::TFC_TEST != "econ" && ::TFC_TEST.find("combat") != 0 && ::TFC_TEST.find("extras") != 0 && ::TFC_TEST != "kit" && ::TFC_TEST != "testbed" && ::TFC_TEST.find("modshots") != 0 && ::TFC_TEST.find("carry") != 0 && ::TFC_TEST.find("stats") != 0 && ["avanim", "skins", "swings", "carrylook", "carryfit", "carrypose", "carryshow", "probe17", "probe17b", "probe17c", "probe18", "probe18b", "climbpose", "climbreal", "climbrope", "spread", "twinpick", "carrybow", "carryhead", "usepose", "usereal", "usepickc", "usekeyc", "usekeyh", "roperun", "bannershot"].find(::TFC_TEST) == null) TfcPlaceTest(self, ::TFC_TEST);
            }
            if (("hudPhase" in ::TfcNet) && ::TfcNet.hudPhase < 4 && ::TfcNet.tick >= 11 + 3 * ::TfcNet.hudPhase) {
                local ph = ++::TfcNet.hudPhase;
                Object.Teleport(self, Object.Position(self), vector(0, 0, ::TfcNet.hudH + 90.0 * ph));
                if ("arrow" in ::TfcHud.logged) delete ::TfcHud.logged.arrow;
                if ("tag" in ::TfcHud.logged) delete ::TfcHud.logged.tag;
                TfcSlog("hud test: phase " + ph + " (host turned " + (90 * ph) + " degrees left)");
            }
            try { TfcDetectWatch(); } catch (e) { TfcQuiet(e, __WHERE__); }   // v16 polish
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "modshots") try { TfcModShotsTick(self); } catch (e) { TfcNetLog("ERROR (modshots): " + e); }
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST.find("modshots2") == 0) try { TfcModShots2Tick(self); } catch (e) { TfcNetLog("ERROR (modshots2): " + e); TfcSlog("modshots2 error " + e); }
            if (("TFC_TEST" in getroottable()) && (::TFC_TEST == "carry" || ::TFC_TEST == "carryd" || ::TFC_TEST == "carrydr")) try { TfcCarryTick(self); } catch (e) { TfcNetLog("ERROR (carry): " + e); }
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "twinpick") try { TfcTwinPickTick(self); } catch (e) { TfcNetLog("ERROR (twinpick): " + e); }
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "carryk") try { TfcCarryKTick(self); } catch (e) { TfcNetLog("ERROR (carryk): " + e); }
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "doorsync") try { TfcDoorSyncTick(self); } catch (e) { TfcNetLog("ERROR (doorsync): " + e); }
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "autotool") try { TfcAutoToolTick(self); } catch (e) { TfcNetLog("ERROR (autotool test): " + e); }
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "climbreal") try { TfcClimbRealTick(self); } catch (e) { TfcSlog("climbreal error " + e); }
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "climbrope") try { TfcClimbRopeTick(self); } catch (e) { TfcSlog("climbrope error " + e); }
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "bannershot") try { TfcBannerTick(self); } catch (e) { TfcSlog("bannershot error " + e); }
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "roperun") try { TfcRopeRunTick(self); } catch (e) { TfcSlog("roperun error " + e); }   // v36
            if (("TFC_TEST" in getroottable()) && (::TFC_TEST == "usekeyc" || ::TFC_TEST == "usekeyh")) try { TfcKeyTestTick(self); } catch (e) { TfcSlog("keytest error " + e); }   // v35
            if (("TFC_TEST" in getroottable()) && (::TFC_TEST == "usereal" || ::TFC_TEST == "usepickc")) try { TfcUseRealTick(self); } catch (e) { TfcSlog("usereal error " + e); }   // v34
            if (("TFC_TEST" in getroottable()) && ["avanim", "skins", "swings", "carrylook", "carryfit", "carrypose", "carryshow", "probe17", "probe17b", "probe17c", "probe18", "probe18b", "climbpose", "carrybow", "carryhead", "usepose"].find(::TFC_TEST) != null) try { TfcAvAnimTick(self); } catch (e) { TfcSlog("avanim error " + e); }
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "testbed" && ::TfcNet.tick == 8) try { TfcTestbed(self); } catch (e) { TfcNetLog("ERROR (testbed): " + e); }
            if (("TFC_TEST" in getroottable()) && (::TFC_TEST == "kit" || ::TFC_TEST == "testbed") && ::TfcNet.tick == 5)   // hands-on sessions: tools for both
                foreach (a in ["lockpicksm", "lockpicklg", "flashbomb", "mine", "Noise", "ropearrow"]) {
                    local arch = Object.Named(a);
                    if (arch) for (local i = 0; i < 3; i++) Container.Add(Object.Create(arch), self, 0, 1);
                }
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST.find("extras") == 0)
                try { TfcExtrasTick(self); } catch (e) { TfcNetLog("ERROR (extras test): " + e); }
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST.find("combat") == 0)
                try { TfcCombatTick(self); } catch (e) { TfcNetLog("ERROR (combat test): " + e); }
            if (("TFC_TEST" in getroottable()) && (::TFC_TEST == "econ" || ::TFC_TEST.find("stats") == 0))
                try { TfcEconTick(self); } catch (e) { TfcNetLog("ERROR (econ): " + e); }
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "guard" && TfcMe() == 1 && ::TfcNet.tick >= 8) {
                local av = Networking.PlayerNumToObj(2);
                if (av) try { TfcGuardWatch(av); } catch (e) { TfcNetLog("ERROR (guard watch): " + e); }
            }
            // v20 test=tempsweep: two helper objects as a save would bring them, then the sweep a load runs
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "tempsweep" && ::TfcNet.tick == 3) try {
                local a = TfcTempMake(Object.Named("Marker")), b = TfcTempMake(Object.Named("Marker"));
                TfcSlog("tempsweep: made " + a + " and " + b + " (local only " + Networking.LocalOnly(a) + ")");
                TfcTempSweep();
                TfcSlog("tempsweep: after the sweep " + a + " exists " + Object.Exists(a) + ", " + b + " exists " + Object.Exists(b)
                        + "; knockout stand-in kept " + (("koSrc" in ::TfcNet) && Object.Exists(::TfcNet.koSrc)));
            } catch (e) { TfcSlog("tempsweep error " + e); }
            // v20 test=guard2: once the partner has left the mission, an armed guard stands 5 ft in front of their
            // hidden avatar, facing it - does it still see someone there?
            if (("TFC_TEST" in getroottable()) && (::TFC_TEST == "guard2" || ::TFC_TEST == "guard2raw") && TfcMe() == 1 && ::TfcNet.tick >= 8) {
                local av = Networking.PlayerNumToObj(2);
                if (av && TfcPartnerAway() && !("g2" in ::TfcNet)) try {
                    local best = 0, bd = 1e9, ap = ("awayPos" in ::TfcNet) ? ::TfcNet.awayPos : Object.Position(av);
                    for (local i = 2; i < 6000; i++) {
                        if (!Object.Exists(i) || !Object.InheritsFrom(i, "Creature") || Object.InheritsFrom(i, "Avatar")) continue;
                        local an = Object.GetName(Object.Archetype(i)).tolower();
                        if (an.find("guard") == null || Property.Get(i, "HitPoints") < 20) continue;
                        local d = (Object.Position(i) - ap).Length();
                        if (d < bd) { bd = d; best = i; }
                    }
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
            SetOneShotTimer("TfcNetWatch", 1.0);
        } else if (n == "TfcDieWatch") {   // test log: hp and height every 0.5 s
            local p = Object.Position(self);
            TfcNetLog(format("die t+%.1f: hp %s z %.2f%s", ::TfcNet.dieT * 0.5, Property.Get(self, "HitPoints") + "", p.z, Camera.IsRemote() ? " (watching)" : ""));
            if (++::TfcNet.dieT < 40) SetOneShotTimer("TfcDieWatch", 0.5);
        } else if (n == "TfcTestFail") {
            TfcSlog("test: host fails the mission");
            DarkGame.EndMission();
        } else if (n == "TfcTestWin") {
            TfcNetLog("test: host completes the mission");
            Quest.Set("MISSION_COMPLETE", 1, eQuestDataType.kQuestDataMission);
            DarkGame.EndMission();
        } else if (n == "TfcKill") {
            TfcNetLog("test: killing " + ((TfcMe() == 1) ? "the host" : "the client"));
            ::TfcNet.dieT <- 0; SetOneShotTimer("TfcDieWatch", 0.5);
            Damage.Damage(self, 0, 100, 0);
        } else if (n == "TfcDeathWatch") {   // after the fall: see again and follow the other player
            local D = ::TfcDeath;
            if (!D.dead || D.ending) return;
            Debug.Command("tfcoop_unfade");
            if (!D.cam) {
                try { TfcWatchPartner(self); } catch (e) { TfcNetLog("ERROR (death watch): " + e); }
                TfcSay((D.mode == "respawn") ? format("You are dead. You'll be back in %d seconds.", D.delay.tointeger()) : "You are dead. You can watch " + TfcPartnerMid() + ".", 5000);
            }
        } else if (n == "TfcLook") {   // the dead player watches through our eyes: send our camera pitch
            if (!::TfcDeath.lookReq) return;
            try { Networking.Broadcast(self, "TfcLook", false, format("%.1f", Camera.GetFacing().y)); } catch (e) { TfcQuiet(e, __WHERE__); }
            SetOneShotTimer("TfcLook", 0.1);
        } else if (n == "TfcRespawn") {
            if (::TfcDeath.dead && !::TfcDeath.ending && !::TfcDeath.ended) TfcRespawn(self);   // v19: not after the mission ended
        } else if (n == "TfcEndBoth") {   // the mission is lost for both: tell the other machine, then end ours
            Networking.Broadcast(self, "TfcEndNow", false, "");
            TfcEndMissionNow("ending the mission for both");
        } else if (n == "TfcEndFallback") {   // the other machine never said it ended: end ours anyway
            if (::TfcDeath.ending) TfcEndMissionNow("no word from the other player, ending the mission");
        } else if (n == "TfcWalk") {
            // 8 s cycle at 20 Hz: 3 s forward, 1 s still, 3 s back, 1 s still; 6 ft/s (a brisk walk)
            local k = ::TfcNet.walkStep++ % 160;
            local dir = (k < 60) ? 1.0 : (k >= 80 && k < 140) ? -1.0 : 0.0;
            if (dir != 0.0) {
                local v = vector(0, 0, 0);
                Physics.GetVelocity(self, v);
                local f = Object.ObjectToWorld(self, vector(1, 0, 0)) - Object.Position(self);   // unit forward
                Physics.SetVelocity(self, vector(f.x * 6.0 * dir, f.y * 6.0 * dir, v.z));
            }
            if (k == 0 || k == 60 || k == 80 || k == 140) {
                local p = Object.Position(self);
                TfcNetLog(format("walk step %d: %s at %.1f %.1f %.1f", ::TfcNet.walkStep, (dir > 0) ? "forward" : (dir < 0) ? "back" : "stop", p.x, p.y, p.z));
            }
            SetOneShotTimer("TfcWalk", 0.05);
        }
    }

    // our player died (co-op only; on your own the game's death runs as usual)
    function OnSlain()
    {
        if (!Networking.IsMultiplayer() || Networking.NumPlayers() < 2) return;
        local D = ::TfcDeath;
        if (D.dead) return;
        D.dead = true;
        D.life++;
        D.deathSpot = Object.Position(self);
        if (D.mode == "endMission" || D.partnerDead) {
            // the mission fails for both. We end it ourselves 3 s from now (the fall plays first) and tell the
            // other machine the moment we do: whoever leaves the mission first makes the other one pause
            // (network pause), so both must leave together.
            TfcNetLog("death: dead (" + D.mode + (D.partnerDead ? ", partner already dead" : "") + "), mission fails");
            Debug.Command("tfcoop_hold_death", "1");
            Networking.Broadcast(self, "TfcDead", false, (D.partnerDead ? "all " : "end ") + D.life);
            D.ending = true;
            SetOneShotTimer("TfcEndBoth", 3.0);
            return;
        }
        Debug.Command("tfcoop_hold_death", "1");
        TfcDownTeam(self, true, "we died");
        Networking.Broadcast(self, "TfcDead", false, D.mode + " " + D.life);
        TfcNetLog("death: dead (" + D.mode + ")" + ((D.mode == "respawn") ? format(", back in %.0f s at %s", D.delay, D.at) : ""));
        SetOneShotTimer("TfcDeathWatch", 2.5);
        SetOneShotTimer("TfcDeathWatch", 4.5);   // again, in case the death fade started late
        if (D.mode == "respawn") SetOneShotTimer("TfcRespawn", D.delay);
    }

    // from the other player's avatar (TfcAvatar): they died / came back
    function OnTfcPartnerDead()
    {
        local D = ::TfcDeath, p = split(message().data + "", " "), how = p.len() ? p[0] : "respawn";
        local life = (p.len() > 1) ? p[1].tointeger() : D.pLife + 1;
        if (life <= D.pLife && (how != "end" && how != "all")) return;   // v18: older than what the heartbeat told us
        if (life > D.pLife) D.pLife = life;
        if (D.partnerDead && how != "end" && how != "all") return;   // already known (heartbeat first)
        D.partnerDead = true;
        TfcNetLog("death: partner died (" + how + ")");
        TfcDownTeam(TfcPartnerAvatar(), true, "partner died");
        // v18: both died within the message's trip (each saw the other alive when it died): in watch mode nobody
        // would be left to end the mission. Both machines see this and both end it (TfcEndMissionNow runs once).
        if (D.dead && !D.ending && D.mode == "watch" && how == "watch") {
            TfcSay("You have both been killed. The mission is lost.", 4000);
            D.ending = true;
            SetOneShotTimer("TfcEndBoth", 3.0);
            return;
        }
        if (how == "end" || how == "all") {
            // they end the mission for both in 3 s and send TfcEndNow as they do (OnTfcPartnerEndNow)
            TfcSay((how == "end") ? TfcPartnerName() + " has been killed. The mission is lost." : "You have both been killed. The mission is lost.", 4000);
            D.ending = true;
            SetOneShotTimer("TfcEndFallback", 8.0);
        } else TfcSay((how == "respawn") ? format("%s has been killed. They'll be back in %d seconds.", TfcPartnerName(), D.delay.tointeger())
                                    : TfcPartnerName() + " has been killed.", 4000);
        if (("TFC_TEST" in getroottable()) && ::TFC_TEST.find("die_watch") == 0 && TfcMe() == 1 && !D.dead)
            SetOneShotTimer("TfcKill", 10.0);   // test: the host dies too, 10 s later -> both dead
    }

    function OnTfcPartnerEndNow() { TfcEndMissionNow("the other player ended the mission"); }

    function OnTfcPartnerLookReq()
    {
        local on = (message().data + "") == "1";
        if (on && !::TfcDeath.lookReq) SetOneShotTimer("TfcLook", 0.1);
        ::TfcDeath.lookReq = on;
    }

    function OnTfcKillAgain() { SetOneShotTimer("TfcKill", 6.0); }

    function OnTfcPartnerAlive()
    {
        local D = ::TfcDeath, p = split(message().data + "", " ");
        local life = (p.len() > 1) ? p[1].tointeger() : D.pLife + 1;
        if (life <= D.pLife && !D.partnerDead) return;   // v18: stale, or the heartbeat already said so
        if (life > D.pLife) D.pLife = life;
        if (!D.partnerDead) return;
        D.partnerDead = false;
        TfcNetLog("death: partner is back (" + message().data + ")");
        TfcDownTeam(TfcPartnerAvatar(), false, "partner is back");
        TfcSay(TfcPartnerName() + " is back.", 3000);
    }

    // something entered (or merged into) Garrett's inventory: log exactly what it was
    function OnContainer()
    {
        local m = message(), o = m.containee;
        if (::TfcNet.kitRun) return;
        TfcNetLog("pickup: event " + m.event + " " + TfcDescribe(o) + " name " + Object.GetName(o));
        if ((m.event == 2 || m.event == 3) && Object.InheritsFrom(o, "Creature"))
            try { if (TfcBodyEvent(self, m.event, o)) SetOneShotTimer("TfcBodyLetGo", 0.05); } catch (e) { TfcNetLog("ERROR (body): " + e); }
        else if (m.event == 2 || m.event == 4) {
            try { TfcUsePickup(self, o); } catch (e) { TfcQuiet(e, __WHERE__); }   // v34
            try { TfcMarkTools(self); } catch (e) { TfcNetLog("ERROR (tools): " + e); }   // v35: a key or lockpick picked up
        }
        if (::TfcNet.player) try { TfcLootReport(self); } catch (e) { TfcQuiet(e, __WHERE__); }   // a pickup just before the mission ends counts
    }

    // from ZZShotWatch on one of our own arrows
    function OnTfcTrackStart()
    {
        if (::TfcNet.trackRunning) return;
        ::TfcNet.trackRunning = true;
        SetOneShotTimer("TfcTrack", 0.1);
    }
    function OnTfcShotOut()
    {
        ::TfcNet.shots++;
        local ok = 0;
        try { ok = Networking.Broadcast(self, "TfcShot", false, message().data); } catch (e) { TfcQuiet(e, __WHERE__); }
        TfcNetLog("shot: sent " + message().data + " (broadcast " + ok + ")");
    }
}

// v18: on crystals, footlockers and doors (metaproperty TFC_FrobClaim): tells the other copy when our player
// starts using this object (see TfcClaimFromPartner)
class TfcFrobClaim extends SqRootScript
{
    function OurFrob()
    {
        if (!Networking.IsMultiplayer() || Networking.NumPlayers() < 2 || !::TfcNet.player) return false;
        local f = 0;
        try { f = message().Frobber; } catch (e) { return false; }
        return f == ::TfcNet.player;
    }
    function OnFrobToolBegin() { TfcUseMsg(self, "toolb"); }   // v34
    function OnFrobWorldBegin()
    {
        TfcUseMsg(self, "world");   // v34
        if (!OurFrob()) return;
        ::TfcClaims.pressed[self] <- true;
        try { Networking.Broadcast(::TfcNet.player, "TfcClaim", false, self + ""); } catch (e) { TfcQuiet(e, __WHERE__); }
    }
    function OnFrobWorldEnd()
    {
        if (("TFC_TEST" in getroottable()) && ::TFC_TEST == "autotool") try {
            local f = message().Frobber;
            TfcNetLog(format("autotool: frob end on %d by %d (%s)", self, f, f == ::TfcNet.player ? "our player" : f == TfcPartnerAvatar() ? "the PARTNER's avatar" : "other"));
        } catch (e) { TfcQuiet(e, __WHERE__); }
        if (self in ::TfcClaims.pressed) delete ::TfcClaims.pressed[self];
    }
}

// v34: levers, buttons and locked things without a frob claim (metaproperty TFC_UseWatch, TfcMarkUse)
class TfcUseWatch extends SqRootScript
{
    function OnFrobWorldBegin() { TfcUseMsg(self, "world"); }
    function OnFrobToolBegin() { TfcUseMsg(self, "toolb"); }
}

// v34, test=usereal: a door's frob claim with every other message logged (metaproperty TFC_MsgProbe)
class TfcMsgProbe extends TfcFrobClaim
{
    function OnMessage()
    {
        local m = message(), s = "";
        foreach (f in ["Frobber", "SrcObjId", "DstObjId", "prevstate", "currentstate", "data"]) if (f in m) try { s += " " + f + " " + m[f]; } catch (e) { TfcQuiet(e, __WHERE__); }
        TfcSlog("msgprobe: " + self + " got " + m.message + s);
    }
}

class ZZShotWatch extends SqRootScript
{
    // v21: one poll chain per object (timer data "<generation> <count> <b|m>"): a MadePhysical during a running
    // chain used to start a second one. An item in a container (every inventory stack) stops polling; it gets
    // physics again when it leaves (thrown, dropped, a fired arrow made from the stack) and that restarts it.
    function PollStart(delay, tag)
    {
        local g = IsDataSet("tfcPollGen") ? GetData("tfcPollGen") + 1 : 1;
        SetData("tfcPollGen", g);
        SetOneShotTimer("TfcShotPoll", delay, g + " 0 " + tag);
    }

    function OnBeginScript()
    {
        if (!Networking.IsMultiplayer()) return;
        try { Physics.SubscribeMsg(self, ePhysScriptMsgType.kMadePhysMsg); } catch (e) { TfcQuiet(e, __WHERE__); }
        PollStart(0.05, "b");
    }

    function OnPhysMadePhysical() { if (!IsDataSet("tfcShotDone") && Networking.IsMultiplayer()) PollStart(0.02, "m"); }

    // batch D: picked up by our player - the partner's copy of this shot goes (TfcShotTaken)
    function OnContained() { try { if (message().container == ::TfcNet.player) ::TfcShotTaken(self, "contained"); } catch (e) { TfcQuiet(e, __WHERE__); } }
    function OnDestroy() { try { ::TfcShotTaken(self, "destroy"); } catch (e) { TfcQuiet(e, __WHERE__); } }

    function OnTimer()
    {
        if (message().name != "TfcShotPoll") return;
        if (TfcIsRemote(self) || IsDataSet("tfcShotDone")) return;
        local d = message().data;
        if (typeof d != "string") return;   // a chain from before v21 (a save made while it ran)
        local q = split(d, " ");
        if (q.len() < 3 || !IsDataSet("tfcPollGen") || q[0].tointeger() != GetData("tfcPollGen")) return;   // superseded
        local n = q[1].tointeger(), tag = q[2];
        if (n > 400) return;   // about 20 s without flying: not a shot
        local hosted = Object.HasMetaProperty(self, "TFC_NetHosted");
        if (!hosted && Link.AnyExist("Contains", 0, self)) return;   // carried: wait for MadePhysical
        if (!hosted) {
            local v = vector();
            try { Physics.GetVelocity(self, v); } catch (e) { TfcQuiet(e, __WHERE__); }
            if (v.Length() > 8.0) {
                SetData("tfcShotDone", true);
                local plr = ::TfcNet.player;
                // ours only if it leaves from our hand: shots start within ~0.6 ft of the eye, a thrown mine ~3.3 ft; an
                // impact's smoke puff further off is not a shot (run b9)
                if (!plr || (Object.Position(self) - Camera.GetPosition()).Length() > 5.0) return;
                local p = Object.Position(self), f = Object.Facing(self);
                // v16: something a shot or a twin makes (a mine's charge, run x4) isn't a new shot: the other copy's
                // twin makes its own. Relaying it would set it off twice.
                if (!("shotObjs" in ::TfcNet)) ::TfcNet.shotObjs <- {};
                foreach (o, _ in ::TfcNet.remote) if (o != self && Object.Exists(o) && (Object.Position(o) - p).Length() < 2.5) return;
                foreach (o, _ in ::TfcNet.shotObjs) if (o != self && Object.Exists(o) && (Object.Position(o) - p).Length() < 2.5) return;
                ::TfcNet.shotObjs[self] <- Object.Archetype(self);   // batch D: archetype, for TfcShotTakenThere
                if (!("shotAt" in ::TfcNet)) ::TfcNet.shotAt <- {};
                ::TfcNet.shotAt[self] <- Engine.SimTime();
                try { Debug.Command("tfcoop_shot", self + ""); } catch (e) { TfcQuiet(e, __WHERE__); }   // v16: its twin on the other copy does the damage
                SendMessage(plr, "TfcShotOut", format("%d %.3f %.3f %.3f %.2f %.2f %.2f %.3f %.3f %.3f %d",
                    Object.Archetype(self), p.x, p.y, p.z, f.x, f.y, f.z, v.x, v.y, v.z, self));
                ::TfcNet.tracking[self] <- { n = 0, still = false };   // its flight goes to the other copy as it happens
                SendMessage(plr, "TfcTrackStart");
                // v18: tell the shot's own scripts it is ours and away. On a co-op client a fired arrow never gets
                // OnBeginScript (it comes as a copy of the inventory stack, probe run m16), so mods that set a shot up
                // there (Vine Arrows) can do it on this message instead.
                SendMessage(self, "TfcOwnShot");
                if ("TFC_TEST" in getroottable()) TfcNetLog("shot: " + Object.GetName(Object.Archetype(self)) + " " + self + " seen by the " + (tag == "m" ? "made-physical" : "start") + " poll at " + n);
                return;
            }
        }
        SetOneShotTimer("TfcShotPoll", 0.05, q[0] + " " + (n + 1) + " " + tag);
    }
}

// The other player's stand-in ("Default Avatar <player number>", zz_coop_avatars.dml). A message the other
// machine's Garrett broadcasts arrives here: Networking.Broadcast to a player object lands on that player's
// avatar on the other copies.
class TfcAvatar extends SqRootScript
{
    // the client's log lines (its own darkscript.log is lost when two copies share one PC)
    function OnTfcLog() { print("[COOP][remote] " + message().data); }
    function OnTfcTestCarry()   // test=carryshow (client): the host asks us to pick a body up / put it down
    {
        local d = message().data + "";
        if (d == "drop") Debug.Command("tfcoop_drop"); else Debug.Command("tfcoop_frob", d);
        TfcSlog("carryshow: client " + d);
    }
    function OnTfcAvState()   // v17
    {
        try { ::TfcAvApply(self, message().data + ""); } catch (e) { TfcNetLog("ERROR (avatar state): " + e); }
    }
    function OnTfcAvAct() { try { ::TfcAvAction(message().data + ""); } catch (e) { TfcNetLog("ERROR (avatar action): " + e); } }
    function OnTfcLiftBody() { try { ::TfcLiftBody(message().data); } catch (e) { TfcNetLog("ERROR (lift body): " + e); } }
    function OnTfcCarryBody() { ::TfcNet.carry <- { body = message().data.tointeger() }; }
    function OnTimer()   // host: a body the partner put down, waiting for the avatar to let go of it (data "<obj> <tries>")
    {
        if (message().name != "TfcBodyPut") return;
        local p = split(message().data.tostring(), " "), o = p[0].tointeger(), n = p[1].tointeger();
        try { if (!::TfcBodyPut(self, o, n)) SetOneShotTimer("TfcBodyPut", 0.1, o + " " + (n + 1)); } catch (e) { TfcNetLog("ERROR (body put): " + e); }
    }
    function OnContainer()   // the partner's avatar let go of a body: our copy falls again (client)
    {
        local m = message();
        if (m.event == 3 && TfcMe() != 1 && Object.InheritsFrom(m.containee, "Creature")) Debug.Command("tfcoop_bodyfall", m.containee + "");
    }
    function OnTfcBodies() { if (TfcMe() != 1) Debug.Command("tfcoop_bodies", message().data + ""); }   // client
    function OnTfcBodyUp() { try { ::TfcBodyUp(self, message().data.tointeger()); } catch (e) { TfcNetLog("ERROR (body up): " + e); } }
    function OnTfcBodyDrop()   // host: the partner let go of a body
    {
        local o = message().data.tointeger();
        ::TfcAv.dropHold = o; ::TfcAv.dropAt = Engine.SimTime();   // batch D: the stand-in stays for now
        if (("pCarry" in ::TfcNet) && ::TfcNet.pCarry == o) ::TfcNet.pCarry = 0;   // v18: the heartbeat needn't
        try { if (!::TfcBodyPut(self, o, 0)) SetOneShotTimer("TfcBodyPut", 0.1, o + " 1"); } catch (e) { TfcNetLog("ERROR (body drop): " + e); }
    }
    function OnTfcBodyBack() { try { ::TfcBodyBack(message().data.tointeger()); } catch (e) { TfcNetLog("ERROR (body back): " + e); } }
    function OnTfcShotTaken() { try { ::TfcShotTakenThere(message().data); } catch (e) { TfcNetLog("ERROR (shot taken): " + e); } }   // batch D
    function OnTfcBedSay() { try { ::TfcSay(message().data.tostring(), 15000); } catch (e) { TfcQuiet(e, __WHERE__); } }
    function OnTfcMinePos()   // test=extras: where the client's mine lies
    {
        local p = split(message().data.tostring(), " ");
        if (p.len() == 3 && ("extras" in ::TfcNet)) ::TfcNet.extras.minePos = vector(p[0].tofloat(), p[1].tofloat(), p[2].tofloat());
    }
    function OnTfcAim()   // test=stats*: the client's camera position and heading
    {
        local p = split(message().data.tostring(), " ");
        if (p.len() == 4) ::TfcNet.aim <- [p[0].tofloat(), p[1].tofloat(), p[2].tofloat(), p[3].tofloat()];
    }
    // a footlocker lid moved / the other player fired an arrow: copy it here
    function OnTfcLid() { try { ::TfcApplyLid(message().data); } catch (e) { TfcNetLog("ERROR (lid apply): " + e); } }
    function OnTfcClaim() { try { ::TfcClaimFromPartner(message().data.tointeger()); } catch (e) { TfcNetLog("ERROR (claim): " + e); } }   // v18
    function OnTfcSyncReq() { if (TfcMe() == 1) try { ::TfcSyncFromClient(message().data); } catch (e) { TfcNetLog("ERROR (sync request): " + e); } }   // 0.4.1
    function OnTfcSyncAt() { if (TfcMe() != 1) try { ::TfcSyncFromHost(message().data); } catch (e) { TfcNetLog("ERROR (sync): " + e); } }
    function OnTfcShot() { try { ::TfcSpawnShot(message().data, self); } catch (e) { TfcNetLog("ERROR (shot spawn): " + e); } }
    function OnTfcShotRest() { try { ::TfcShotRest(message().data); } catch (e) { TfcNetLog("ERROR (shot rest): " + e); } }
    // co-op death: the other player died / came back / ended the mission; watch view; the host's settings
    function OnTfcDead() { SendMessage(::TfcNet.player, "TfcPartnerDead", message().data); }
    function OnTfcAlive() { SendMessage(::TfcNet.player, "TfcPartnerAlive", message().data); }
    function OnTfcEndNow() { SendMessage(::TfcNet.player, "TfcPartnerEndNow", message().data); }
    function OnTfcLookReq() { SendMessage(::TfcNet.player, "TfcPartnerLookReq", message().data); }
    function OnTfcLook() { ::TfcApplyLook(message().data); }
    function OnTfcKoAt()   // test=statsk (client): stand 2.5 ft behind that guard, facing its back
    {
        try {
            local g = message().data.tointeger(), gp = Object.Position(g), h = Object.Facing(g).z, r = h * PI / 180.0;
            Object.Teleport(::TfcNet.player, vector(gp.x - 2.5 * cos(r), gp.y - 2.5 * sin(r), gp.z + 0.3), vector(0, 0, h));
            TfcSlog(format("stats test: client behind guard %d (heading %.0f)", g, h));
        } catch (e) { TfcSlog("stats test: ko-at error " + e); }
    }
    function OnTfcCfg() { try { ::TfcDeathFromHost(message().data); } catch (e) { TfcNetLog("ERROR (settings from host): " + e); } }
}
