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
//
// Test runs (coop_run.ps1) also install tests/zz_coop_tests.nut, the driven tests and their logging, which this
// script calls through its TfcTest* hooks (each behind `if ("TfcTest" in getroottable())`; list in that file).

//@include tp_config.nut

::TfcNet <- { lids = {}, hostScripts = ["StdLever", "StdButton", "gong"], player = 0, marked = false, remote = {}, watch = {}, tick = 0, shots = 0,
              kitRun = false, kitTries = 0, lootSent = -1, kitTakes = 0, kitPrev = "", waitShown = false, meleeSent = "-",
              tracking = {}, trackRunning = false };

// 0.10.0: highest object id the object scans look at (the shared code's MAX_OBJ; the scans mixed 8191 and 12000)
::TFC_MAX_OBJ <- 8192;

// 0.10.0: the co-op bit in the shared team hold (TfcTeamHold), and the servants' team that fights no one
const TFC_TEAM_BIT = 8;
const TFC_TEAM_NEUTRAL = 1;

// 0.10.0: this script VM's token. The VM starts again at every load but the timers in a save still fire after it, so
// each self-restarting timer chain carries the token in its data and a chain from the save (another token) stops
// (before, every mid-mission load added one more 1 s and 0.25 s chain). The partner's messages about deaths and the
// heartbeat carry it too: a new token from them means a new mission run there (TfcPeerMsgOk).
::TfcNet.gen <- format("%d_%d_%d", time(), (clock() * 1000).tointeger(), rand());

// v21: this copy's player number (1 host, 2 client). Networking.MyPlayerNum() can't be used for that: once the
// host has gone, the client is the only player left and the engine numbers it 1 (run v10: the client then read
// the host's link file, never saw "gone" and played on in a frozen world). The number is kept from while both
// were there; before that (a partner lost while the mission loaded) the proxy's session role is used.
function TfcMe()
{
    local n = Networking.MyPlayerNum();
    // v42: the host is always the engine's player 1; a client who joined again while its old game was still listed
    // there is number 3 (run rj3), but it is still the client (2) for the link and partner files and every check
    if (Networking.NumPlayers() >= 2) { local me = (n == 1) ? 1 : 2; ::TfcNet.myNum <- me; return me; }
    if ("myNum" in ::TfcNet) return ::TfcNet.myNum;
    local r = Quest.Exists("tp_coop_role") ? Quest.Get("tp_coop_role") : 0;   // set by the proxy (dxgi_proxy.c EconSync)
    return (r == 1 || r == 2) ? r : n;
}

// ---- 4-player co-op (phase 1, 15 December 2026): the other players ----------------------------------------------
// Each other player in the mission has a record in ::TfcPeers, keyed by their ENGINE player number (the host is 1; a
// player's number is the same on every copy, so messages name players by it). Their messages arrive at their avatar
// (TfcAvatar: self), which TfcPeerOf finds. TfcPeerScan (once a second) adds a player whose avatar appears; a player
// the engine no longer lists is gone (TfcPeerGone hides their avatar); the record goes with the avatar.
const TFC_MAX_NUM = 8;   // the highest engine player number looked at (numbers are reused: a rejoin takes a free one)
const TFC_UNLISTED = 5;  // scans (seconds) a player must be missing from the engine's list before they count as gone
::TfcPeers <- {};

// this copy's engine player number, kept from while others were there (as TfcMe: with the host gone the engine
// numbers us 1)
function TfcMyNum()
{
    local n = 1;
    try { n = Networking.MyPlayerNum(); } catch (e) { TfcQuiet(e, __WHERE__); }
    if (Networking.NumPlayers() >= 2) ::TfcNet.myEngineNum <- n;
    else if ("myEngineNum" in ::TfcNet) n = ::TfcNet.myEngineNum;
    return n;
}

// phase 2: this copy's seat (1 host, 2-4 a client; the proxy's tp_coop_seat, from the host): it names the proxy's files
// for this copy (tfcoop_link_p<seat>.txt, partner, players, kit), so two clients on one PC don't share them
function TfcSeat()
{
    local s = TfcQ("tp_coop_seat");
    return (s >= 1 && s <= 4) ? s : TfcMe();
}

// phase 2: every player's name by engine number, from the proxy's tfcoop_players_p<seat>.txt ("<num> <seat> <name>"
// per line; the host's roster). Read again every 5 s (TfcPeerScan); a player the roster doesn't have yet keeps "".
function TfcRosterRead()
{
    local t = null;
    try { t = ::TPConfig.ReadText("user:tfcoop_players_p" + TfcSeat() + ".txt"); } catch (e) { TfcQuiet(e, __WHERE__); return; }
    foreach (line in split(t, "\r\n")) {
        local a = line.find(" ");
        if (a == null) continue;
        local b = line.find(" ", a + 1);
        if (b == null) continue;
        local num = 0;
        try { num = line.slice(0, a).tointeger(); } catch (e) { continue; }
        local name = strip(line.slice(b + 1));
        if (num in ::TfcPeers && name != "" && ::TfcPeers[num].name != name) { ::TfcPeers[num].name = name; ::TfcPeers[num].hudName = ""; }
    }
}

function TfcPeerNew(num, av)
{
    return { num = num, av = av, name = "", hudName = "", away = false, awayAt = 0, absent = false, unlisted = 0, live = false, teamChecked = false,
             // deaths: their life count (odd = dead), their script VM's token and earlier ones (TfcPeerMsgOk), where they
             // walked (a respawn beside them)
             dead = false, life = 0, epoch = null, oldEpochs = {}, trail = [],
             // how their avatar looks and moves here (v17-v36): skin, weapon, objects on its joints, the body they carry
             skin = "garrett", weap = "sword", applied = "", appliedAv = 0, dir = 0, act = "", held = 0, belt = 0, bow = 0,
             carryObj = 0, standin = 0, carryLink = 0, carryPending = 0, dropHold = 0, dropAt = 0, pCarry = 0,
             moving = false, lastPos = null, holding = false, stance = false, actAt = -100000, aimTag = "",
             using = false, useAt = 0, useTag = "", reachAt = -100000, style = null, climbSent = "",
             // the stand-in that sources their knockouts here; on the host, the detection credits sent for them
             koSrc = 0, detectSent = false, hammerSent = false,
             // HUD: wall between us, the distance shown, the name tag's measured size
             seen = true, seenAt = 0, shownM = -1.0, distM = -1.0, distText = "", distSz = null, tagFor = null, tagSmall = null, tagSz = null };
}

function TfcPeerScan(count = true)   // count: the 1 Hz scan (review 2: a lookup's scan doesn't age the unlisted count)
{
    if (!Networking.IsMultiplayer()) return;
    if (!("rosterAt" in ::TfcNet) || Engine.SimTime() - ::TfcNet.rosterAt > 5000 || Engine.SimTime() < ::TfcNet.rosterAt) {
        ::TfcNet.rosterAt <- Engine.SimTime();
        try { TfcRosterRead(); } catch (e) { TfcQuiet(e, __WHERE__); }
    }
    local me = TfcMyNum(), plr = ::TfcNet.player, listed = {};
    for (local n = 1; n <= TFC_MAX_NUM; n++) {
        if (n == me) continue;
        local av = 0;
        try { av = Networking.PlayerNumToObj(n); } catch (e) { TfcQuiet(e, __WHERE__); }
        if (!av || av == plr || !Object.Exists(av)) continue;
        listed[n] <- true;
        local P = (n in ::TfcPeers) ? ::TfcPeers[n] : null;
        if (P != null && P.av == av) { P.absent = false; P.unlisted = 0; continue; }
        if (P != null) { TfcPeerDrop(P, "a new avatar " + av); delete ::TfcPeers[n]; }
        ::TfcPeers[n] <- TfcPeerNew(n, av);
        ::TfcNet.rosterAt <- -100000;   // its name from the roster on the next scan
        TfcSlog("peers: player " + n + " is avatar " + av);
    }
    foreach (n, P in clone ::TfcPeers) {
        if (n in listed) continue;
        if (!Object.Exists(P.av)) {   // review: gone as a player who left (the message, the "nobody else alive" check, a watcher moves on)
            if (!P.away) try { TfcPeerGone(P, "gone"); } catch (e) { TfcNetLog("ERROR (player gone): " + e); }
            TfcPeerDrop(P, "its avatar is gone"); delete ::TfcPeers[n]; continue;
        }
        if (!count) continue;
        // no longer listed, the avatar still here (the game keeps it until the session drops them): they left - once the
        // engine hasn't listed them for TFC_UNLISTED scans in a row (run p1b: right after the synch a client's scan missed
        // the host once and the client ended its mission). In a Co-op page session the proxy's link file says so first.
        if (P.unlisted++ == 0) {
            local o = 0; try { o = Networking.PlayerNumToObj(n); } catch (e) { o = "error " + e; }
            TfcSlog(format("peers: player %d not listed (PlayerNumToObj %s, our player %d, NumPlayers %d, us %d)", n, o + "", plr, Networking.NumPlayers(), me));
        }
        if (P.unlisted >= TFC_UNLISTED && !P.absent) { P.absent = true; if (!P.away) TfcPeerGone(P, "gone"); }
    }
}

// a record goes: the local objects made for it, the proxy's motion state for its avatar, the watch view on it
function TfcPeerDrop(P, why)
{
    try { TfcAvCarryClear(P); } catch (e) { TfcQuiet(e, __WHERE__); }
    foreach (slot in ["held", "belt", "bow"]) if (P[slot] && Object.Exists(P[slot])) Object.Destroy(P[slot]);
    if (P.koSrc) {
        if (Object.Exists(P.koSrc)) Object.Destroy(P.koSrc);
        try { Debug.Command("tfcoop_kosrc", P.av + " 0"); } catch (e) { TfcQuiet(e, __WHERE__); }
    }
    try { Debug.Command("tfcoop_avforget", P.av + ""); } catch (e) { TfcQuiet(e, __WHERE__); }
    if (::TfcDeath.watchNum == P.num) TfcStopWatching(::TfcNet.player);
    if (P.num in ::TfcDeath.watchers) delete ::TfcDeath.watchers[P.num];
    TfcSlog("peers: player " + P.num + " (avatar " + P.av + ") dropped: " + why);
}

// the record of the player whose avatar av is (a message's sender), or null
function TfcPeerOf(av)
{
    if (!av) return null;
    foreach (n, P in ::TfcPeers) if (P.av == av) return P;
    TfcPeerScan(false);
    foreach (n, P in ::TfcPeers) if (P.av == av) return P;
    return null;
}
function TfcPeerNum(num) { return (num in ::TfcPeers) ? ::TfcPeers[num] : null; }

// the other players in this mission (not gone from it), by number
function TfcPeersHere()
{
    local out = [];
    foreach (n, P in ::TfcPeers) if (!P.away) out.append(P);
    out.sort(@(a, b) a.num <=> b.num);
    return out;
}
function TfcPeerFirst() { local h = TfcPeersHere(); return h.len() ? h[0] : null; }   // with two players, the partner
function TfcPeerAliveAny() { foreach (n, P in ::TfcPeers) if (!P.away && !P.dead) return true; return false; }

// the other player nearest pos (only living ones when alive is true), or null
function TfcPeerNearest(pos, alive)
{
    local best = null, bd = 0.0;
    foreach (n, P in ::TfcPeers) {
        if (P.away || (alive && P.dead) || !Object.Exists(P.av)) continue;
        local d = (Object.Position(P.av) - pos).Length();
        if (best == null || d < bd) { best = P; bd = d; }
    }
    return best;
}

// A player's name for messages ("Player Two has left the game."): the host's roster (TfcRosterRead). Without one (a
// session made without the Co-op page, or the roster not in yet): with two players the session's partner (the proxy's
// partner and link files; P may be null for "the partner"), with more "Player <number>".
function TfcPeerName(P)
{
    if (P != null && P.name != "") return P.name;
    if (P == null || ::TfcPeers.len() <= 1) {
        if (("name" in ::TfcLink) && ::TfcLink.name != "") return ::TfcLink.name;
        local p = TfcPartnerInfo();
        if (p != null && p.name != "") return p.name;
        return "The other player";
    }
    return "Player " + P.num;
}
// the same in the middle of a sentence ("You can watch the other player.")
function TfcPeerMid(P) { local n = TfcPeerName(P); return (n == "The other player") ? "the other player" : n; }
// everyone else: the one other player's name, or "the other players"
function TfcOthersMid() { local h = TfcPeersHere(); return (h.len() == 1) ? TfcPeerMid(h[0]) : "the other players"; }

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
::TfcQuietState <- { on = null, seen = {}, errSeen = {} };
function TfcDebugFile()
{
    local s = ::TfcQuietState;
    if (s.on == null) { s.on = false; try { file("user:tp_debug.txt", "rb").close(); s.on = true; } catch (x) { s.on = false; } }
    return s.on;
}
function TfcQuiet(e, where)
{
    try {
        local s = ::TfcQuietState;
        if (!TfcDebugFile() || (where in s.seen)) return;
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

// 0.10.0: per-object detail (each item marked or watched, each lid movement): only with tp_debug.txt or in test runs.
// The summary lines stay in TfcNetLog.
function TfcDbg(s)
{
    if (("TFC_TEST" in getroottable()) || TfcDebugFile()) TfcNetLog(s);
}

// 0.10.0: a failure in a call made several times a second (the avatar's 4 Hz polls): "ERROR" once per place, with or
// without tp_debug.txt, so a broken poll shows in darkscript.log without filling it.
function TfcErrOnce(what, e)
{
    try {
        local s = ::TfcQuietState;
        if (what in s.errSeen) return;
        s.errSeen[what] <- true;
        print("[COOP] ERROR (" + what + ", shown once): " + e);
    } catch (x) { return; }
}

// what does the marking pass see for one object? (the pickup log, test runs)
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

function TfcMarkWorld()
{
    local n = 0, held = 0, watched = 0;
    if ("TfcTest" in getroottable()) TfcTestMarkWorld("before");
    for (local i = 1; i <= ::TFC_MAX_OBJ; i++) {
        if (i == ::TfcNet.player || !Object.Exists(i)) continue;
        try {   // 0.4.1: door and lock sync (TfcSyncPoll); listing an object again changes nothing
            if (Object.InheritsFrom(i, "Door")) TfcSyncTrack("d", i);
            if (Property.Possessed(i, "Locked") && !Object.InheritsFrom(i, "Creature") && !Link.AnyExist("Contains", 0, i)) TfcSyncTrack("l", i);
        } catch (e) { TfcNetLog("ERROR (sync): can't list " + i + ": " + e); }
        if (Object.InheritsFrom(i, "Door") && !Object.HasMetaProperty(i, "TFC_FrobClaim") && !Object.HasMetaProperty(i, "TFC_MsgProbe")) { Object.AddMetaProperty(i, "TFC_FrobClaim"); continue; }   // v18: frob claims (v34: not on test=usereal's probed door)
        if (Object.InheritsFrom(i, "Creature") || Object.InheritsFrom(i, "Avatar") || Object.InheritsFrom(i, "Door")) continue;
        local wa = 0;
        try { wa = Property.Get(i, "FrobInfo", "World Action"); wa = (wa == null) ? 0 : wa.tointeger(); } catch (e) { TfcQuiet(e, __WHERE__); wa = 0; }
        if (wa == 0) continue;
        if ((wa & 1) == 0 && (wa & 6) == 6 && !Link.AnyExist("Contains", 0, i) && !Object.HasMetaProperty(i, "TFC_NetHostedLocalFrob")) {
            // scripted consumable (Script|Delete, e.g. crystals): hosted, frob runs on the frobber's machine
            Object.AddMetaProperty(i, "TFC_NetHostedLocalFrob");
            Object.AddMetaProperty(i, "TFC_FrobClaim");   // v18
            ::TfcNet.watch[i] <- "";
            TfcDbg("net: marking scripted pickup " + i + " " + Object.GetName(Object.Archetype(i)) + " (hosted, local frob)");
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
            TfcDbg("net: marking container " + i + " " + Object.GetName(Object.Archetype(i)) + " (hosted, local frob)");
            n++;
            continue;
        }
        if ((wa & 1) == 0 && !Link.AnyExist("Contains", 0, i) && !Object.HasMetaProperty(i, "TFC_NetHosted") && TfcHasScript(i, ::TfcNet.hostScripts)) {
            // lever / button / footlocker / gong: hosted; a client's frob goes to the host (FrobReq), which runs the script and
            // whatever it triggers (doors already sync from the host)
            Object.AddMetaProperty(i, "TFC_NetHosted");
            ::TfcNet.watch[i] <- "";
            TfcDbg("net: marking device " + i + " " + Object.GetName(Object.Archetype(i)) + " controls" + TfcTargets(i));
            n++;
            continue;
        }
        if ((wa & 1) == 0) {   // frob does something else (script, delete, tool): watch it, don't mark it
            if (!Link.AnyExist("Contains", 0, i) && !(i in ::TfcNet.watch)) {
                ::TfcNet.watch[i] <- ""; watched++;
                local sc = "";
                try { for (local k = 0; k < 4; k++) { local v = Property.Get(i, "Scripts", "Script " + k); if (v != null && v != "") sc += " " + v; } } catch (e) { TfcQuiet(e, __WHERE__); }
                TfcDbg("net: watch " + i + " " + Object.GetName(Object.Archetype(i)) + " name '" + Object.GetName(i) + "' worldAction " + wa + " scripts" + sc + " at " + Object.Position(i)
                           + " door " + Object.InheritsFrom(i, "Door") + " claim " + Object.HasMetaProperty(i, "TFC_FrobClaim") + " localfrob " + Object.HasMetaProperty(i, "TFC_NetHostedLocalFrob"));
            }
            continue;
        }   // world action Move = can be picked up
        local clk = Link.GetOne("Contains", 0, i), by = clk ? sLink(clk).source : 0;
        if (by && (by == ::TfcNet.player || Object.InheritsFrom(by, "Avatar"))) { held++; continue; }   // carried by a player
        if (by && Object.GetName(Object.Archetype(by)) == "Object") { held++; continue; }   // a mod's hidden storage container
        if (Object.HasMetaProperty(i, "TFC_NetHosted")) continue;   // marked by an earlier pass
        if (by) TfcDbg("net: marking " + i + " " + Object.GetName(Object.Archetype(i)) + " inside " + by + " " + Object.GetName(Object.Archetype(by)));
        Object.AddMetaProperty(i, "TFC_NetHosted");
        ::TfcNet.watch[i] <- "";
        n++;
    }
    ::TfcNet.marked = true;
    try { TfcMarkUse(); } catch (e) { TfcNetLog("ERROR (use watch): " + e); }   // v34
    try { TfcMarkTools(::TfcNet.player); } catch (e) { TfcNetLog("ERROR (tools): " + e); }   // v35
    try { TfcPickStates(); } catch (e) { TfcNetLog("ERROR (pick states): " + e); }   // v35
    TfcNetLog("net: marked " + n + " loose world items Hosted; " + held + " items carried by players left Local Only; " + watched + " other frobbable objects watched");
    if ("TfcTest" in getroottable()) TfcTestMarkWorld("after");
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
    if ("twinsBy" in ::TfcNet) foreach (k, tw in clone ::TfcNet.twinsBy)
        if (!Object.Exists(tw[0]) || Object.Archetype(tw[0]) != tw[1]) TfcTwinForget(k);
    if ("twins" in ::TfcNet) foreach (id, tw in clone ::TfcNet.twins)   // entries other mods made (Vine Arrows)
        if (!Object.Exists(tw[0]) || Object.Archetype(tw[0]) != tw[1]) delete ::TfcNet.twins[id];
}

// 4-player phase 1: a twin is known by its shooter's player number and the shot's object id there ("<num>:<id>"):
// ::TfcNet.twinsBy[key] = [twin, archetype, num, id]. Shooters' ids can be the same number. ::TfcNet.twins[id] =
// [twin, archetype] is kept as well, as other mods read it (_shared tp_net.nut TPNet.Twin; with two players it is exact).
function TfcTwinKey(num, id) { return num + ":" + id; }
// 0.10.0: a twin's records go together (the twin, its last flight report, its distance off track)
function TfcTwinForget(key)
{
    local T = ::TfcNet;
    if (("twinsBy" in T) && (key in T.twinsBy)) {
        local tw = T.twinsBy[key];
        if (("twins" in T) && (tw[3] in T.twins) && T.twins[tw[3]][0] == tw[0]) delete T.twins[tw[3]];
        delete T.twinsBy[key];
    }
    if (("shotSeq" in T) && (key in T.shotSeq)) delete T.shotSeq[key];
    if (("trackOff" in T) && (key in T.trackOff)) delete T.trackOff[key];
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
    local kind = "", id = 0, owner = 0;
    if (TfcIsRemote(o) && ("twinsBy" in ::TfcNet)) {
        foreach (k, tw in ::TfcNet.twinsBy) if (tw[0] == o) { kind = "t"; owner = tw[2]; id = tw[3]; break; }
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
    // "o <id>": our own shot; "t <owner> <id>": our twin of player <owner>'s shot <id> (their copy, and every other twin of it, goes)
    Networking.Broadcast(::TfcNet.player, "TfcShotTaken", false, (kind == "o") ? "o " + id : "t " + owner + " " + id);
    TfcNetLog(format("shot: we picked up %s %d (%s, %s) - the other copies go", (kind == "o") ? "our shot" : "player " + owner + "'s shot", o, Object.GetName(Object.Archetype(o)), how));
}
function TfcShotTakenThere(P, d)   // player P picked up their copy of a shot: ours goes
{
    local p = split(d.tostring(), " "), o = 0, arch = 0, owner = 0, id = 0;
    if (p.len() == 2 && p[0] == "o") { owner = P.num; id = TfcShotId(p[1]); }   // their own shot
    else if (p.len() == 3 && p[0] == "t") { owner = TfcShotId(p[1]); id = TfcShotId(p[2]); }   // a twin of <owner>'s shot
    if (!owner || !id) return;   // 0.10.0: exactly "o <id>" or (4-player) "t <owner> <id>"
    if (owner == TfcMyNum()) {   // our own shot
        if (!("shotObjs" in ::TfcNet) || !(id in ::TfcNet.shotObjs)) { TfcNetLog("shot: player " + P.num + " picked up our shot " + id + " - not ours any more"); return; }
        o = id; arch = ::TfcNet.shotObjs[id];
        delete ::TfcNet.shotObjs[id];
    } else {   // our twin of <owner>'s shot
        local k = TfcTwinKey(owner, id);
        if (!("twinsBy" in ::TfcNet) || !(k in ::TfcNet.twinsBy)) { TfcNetLog("shot: player " + P.num + " picked up player " + owner + "'s shot " + id + " - no twin of it here"); return; }
        o = ::TfcNet.twinsBy[k][0]; arch = ::TfcNet.twinsBy[k][1];
        TfcTwinForget(k);
    }
    if (!Object.Exists(o) || Object.Archetype(o) != arch || Link.AnyExist("Contains", 0, o)) { TfcNetLog("shot: our copy " + o + " is already gone or taken"); return; }
    if (!("taking" in ::TfcNet)) ::TfcNet.taking <- {};
    ::TfcNet.taking[o] <- true;
    Object.Destroy(o);
    if (o in ::TfcNet.taking) delete ::TfcNet.taking[o];
    TfcNetLog("shot: player " + P.num + " picked up their copy - ours (" + o + ") removed");
}

// Footlocker lids: the Container script only animates the lid (StTweqJoints) and plays sounds; the engine
// moves the contents. Each copy polls the lids; when one starts moving (On bit set, or the direction bit
// flips while on) the new AnimS value is sent and the other copy sets the same value, so its engine plays the
// same movement. Ends of movements are never sent (each copy finishes on its own).
function TfcLidState(o)
{
    local v = 0;
    try { v = Property.Get(o, "StTweqJoints", "AnimS"); v = (v == null) ? 0 : v.tointeger(); } catch (e) { TfcQuiet(e, __WHERE__); v = 0; }
    return v;
}

// 0.10.0: the partner's lid movement we just copied (TfcApplyLid) isn't sent back. The record ({ v, at }) goes as soon as
// our value differs from it or after TFC_LID_QUIET ms: before, it stayed for the mission and our own later open with the
// same value was never sent.
const TFC_LID_QUIET = 500;
function TfcPollLids()
{
    local LA = ("lidApplied" in ::TfcNet) ? ::TfcNet.lidApplied : null, now = Engine.SimTime();
    foreach (o, last in ::TfcNet.lids) {
        if (!Object.Exists(o)) continue;
        local v = TfcLidState(o);
        if (v == last) continue;
        ::TfcNet.lids[o] <- v;
        local started = (v & 1) && (!(last & 1) || ((v & 2) != (last & 2))), copied = false;
        if (LA != null && (o in LA)) {
            copied = LA[o].v == v && now - LA[o].at < TFC_LID_QUIET;
            if (!copied) delete LA[o];
        }
        if (started && !copied) {
            local ok = 0;
            try { ok = Networking.Broadcast(::TfcNet.player, "TfcLid", false, o + " " + v); } catch (e) { TfcQuiet(e, __WHERE__); }
            TfcDbg("lid: " + o + " started moving (AnimS " + last + " -> " + v + "), sent " + ok);
        }
    }
}

// called on the receiving machine by the avatar's script (TfcAvatar.OnTfcLid)
function TfcApplyLid(d)
{
    local p = split(d.tostring(), " ");
    if (p.len() != 2) return;
    local o = p[0].tointeger(), v = p[1].tointeger();
    if (!(o in ::TfcNet.lids) || !Object.Exists(o)) return;   // 0.10.0: only a footlocker lid this copy polls too
    if (!("lidApplied" in ::TfcNet)) ::TfcNet.lidApplied <- {};
    ::TfcNet.lidApplied[o] <- { v = v, at = Engine.SimTime() };
    // on a proxy (the client's copy of a host-owned object) a plain Set doesn't stick (it's forwarded to the
    // owner); SetLocal sets it on this machine only
    local ok = true, how = "Set";
    if (Networking.IsProxy(o)) {
        how = "SetLocal";
        try { Property.SetLocal(o, "StTweqJoints", "AnimS", v); } catch (e) { ok = false; how += " (" + e + ")"; }
    } else {
        try { Property.Set(o, "StTweqJoints", "AnimS", v); } catch (e) { ok = false; how += " (" + e + ")"; }
    }
    ::TfcNet.lids[o] <- TfcLidState(o);
    // the open/close sound: the Container script plays it as an env schema with these tags (gen.dll 0x11B70);
    // reverse bit (2) clear = opening
    local tags = (v & 2) ? "Event StateChange, OpenState Closing, OldOpenState Open"
                         : "Event StateChange, OpenState Opening, OldOpenState Closed";
    local snd = "?";
    try { snd = Sound.PlayEnvSchema(o, tags, o, 0, eEnvSoundLoc.kEnvSoundOnObj); }
    catch (e) { try { snd = Sound.PlayEnvSchema(o, tags, o); } catch (e2) { snd = "ERR " + e2; } }
    TfcDbg("lid: remote " + o + " sound '" + tags + "' -> " + snd);
    if (!ok) TfcNetLog("ERROR (lid): remote " + o + " AnimS " + v + " via " + how + " not applied");
    else TfcDbg("lid: remote " + o + " AnimS " + v + " via " + how + " applied (now " + ::TfcNet.lids[o] + ", proxy " + Networking.IsProxy(o) + ")");
}

// 0.10.0 (audit 1.3): the partner's shot messages are checked before anything is made or moved: the archetype must be a
// kind ZZShotWatch relays (Projectile, Grenadz, or one of Taffer's Tools' thrown items in zz_coop_modshots.dml), the
// field count exact, every number finite and in range (a "nan", "inf" or 1e30 is refused).
::TFC_SHOT_ROOTS <- ["Projectile", "Grenadz", "TP_SmokeBomb", "TP_DecoyBell", "TP_FlashMine", "TP_LitFlare", "TP_ScoutOrb", "TP_Bait"];
const TFC_SHOT_POS = 32768.0;   // ft, world coordinates
const TFC_SHOT_FAC = 720.0;     // degrees
const TFC_SHOT_VEL = 1000.0;    // ft/s

function TfcShotArch(a)
{
    if (a >= 0) return false;
    foreach (n in ::TFC_SHOT_ROOTS) { local r = Object.Named(n); if (r && Object.InheritsFrom(a, r)) return true; }
    return false;
}

// three numbers p[i..i+2] as a vector, or null when one isn't a number, isn't finite or is over lim
function TfcShotVec(p, i, lim)
{
    local v = [0.0, 0.0, 0.0];
    for (local k = 0; k < 3; k++) {
        local f = null;
        try { f = p[i + k].tofloat(); } catch (e) { return null; }   // not a number: the message is refused
        if (f != f || fabs(f) > lim) return null;                    // nan fails f == f; inf and huge fail the limit
        v[k] = f;
    }
    return vector(v[0], v[1], v[2]);
}

function TfcShotId(s)   // a sender's object id, or 0
{
    local n = 0;
    try { n = s.tointeger(); } catch (e) { return 0; }   // not a number: the caller refuses the message
    return (n > 0 && n <= ::TFC_MAX_OBJ) ? n : 0;
}

// called on the receiving machine by the shooter's avatar's script (TfcAvatar.OnTfcShot): "arch pos fac vel sid"
function TfcSpawnShot(d, P)
{
    local av = P.av;
    local p = split(d.tostring(), " ");
    if (p.len() != 11) { TfcNetLog("ERROR (shot): refused a shot message with " + p.len() + " fields"); return; }
    local arch = 0;
    try { arch = p[0].tointeger(); } catch (e) { arch = 0; }   // not a number: refused below
    local pos = TfcShotVec(p, 1, TFC_SHOT_POS), fac = TfcShotVec(p, 4, TFC_SHOT_FAC), vel = TfcShotVec(p, 7, TFC_SHOT_VEL);
    local sid = TfcShotId(p[10]);
    if (!TfcShotArch(arch) || pos == null || fac == null || vel == null || !sid) { TfcNetLog("ERROR (shot): refused player " + P.num + "'s shot " + d); return; }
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
    if (!o) { TfcNetLog("ERROR (shot): could not create " + arch); return; }
    ::TfcNet.remote[o] <- true;   // our own shot watcher must not send it back
    if (!("shotAt" in ::TfcNet)) ::TfcNet.shotAt <- {};
    ::TfcNet.shotAt[o] <- Engine.SimTime();   // batch D (TfcShotTaken)
    if (!("remoteArch" in ::TfcNet)) ::TfcNet.remoteArch <- {};
    ::TfcNet.remoteArch[o] <- Object.Archetype(o);   // v19: TfcIsRemote checks the id still holds this twin
    // v19: the shooter reuses ids too: an earlier shot's sequence/rest record under this id would make the new shot's
    // flight reports look old and be dropped
    local key = TfcTwinKey(P.num, sid);
    TfcTwinForget(key);
    if (!("twinsBy" in ::TfcNet)) ::TfcNet.twinsBy <- {};
    if (!("twins" in ::TfcNet)) ::TfcNet.twins <- {};
    ::TfcNet.twinsBy[key] <- [o, arch, P.num, sid];
    ::TfcNet.twins[sid] <- [o, arch];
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

// v16: another player's knockouts are replayed here by the proxy with a stand-in as their source: a marker kept at
// their avatar and blamed on it (CulpableFor), so the guard's own rules and the stats see them. One per player. The
// knockout's effects strip the source's physics, so it must never be a player or avatar (runs k1/k2: a host that
// knocked a guard out by script could no longer walk).
function TfcKoSource()
{
    foreach (n, P in ::TfcPeers) {
        if (P.away || !Object.Exists(P.av)) continue;
        local K = P.koSrc;
        if (!K || !Object.Exists(K)) {
            local arch = Object.Named("Marker");
            if (!arch) return;
            K = TfcTempMake(arch);   // v20: local only (it was networked and teleported 4 times a second), cleared on load
            if (!K) return;
            P.koSrc = K;
            try { Link.Create(LinkTools.LinkKindNamed("CulpableFor"), P.av, K); } catch (e) { TfcQuiet(e, __WHERE__); }
            try { Debug.Command("tfcoop_kosrc", P.av + " " + K); } catch (e) { TfcQuiet(e, __WHERE__); }
            TfcNetLog("knockouts: stand-in " + K + " for player " + P.num + "'s avatar " + P.av);
        }
        Object.Teleport(K, Object.Position(P.av), Object.Facing(P.av));
    }
    // Sleep Darts' fallback source (tp_sleepdarts.nut reads ::TfcNet.koSrc): the first other player's
    local F = TfcPeerFirst();
    ::TfcNet.koSrc <- (F != null) ? F.koSrc : 0;
}

// v16 (user, hands-on session u2: "host is stuck"): both players start on the same spot of the same save, so the
// client's solid avatar stands inside the host. v19 (user: "when we spawn in co-op we occupy the same space"): the
// client steps 4 ft aside as its mission starts (TfcSpreadEarly, from BeginScript: the level is enough, the host
// starts on this same spot), before anyone sees the two together; was 3 ft (shoulder to shoulder), and only after
// the partner was in and a second had passed. TfcSpread stays as the check once the partner is in.
const TFC_SPREAD_FT = 4.0;

// one step to the first side with no wall in between and floor below; true if it moved. 4-player: the sides are tried
// from side number first on (0 right, 1 left, 2 back, 3 ahead), so the clients start on different sides of the host
function TfcSpreadStep(plr, av, why, first = 0)
{
    local me = Object.Position(plr), f = TFC_SPREAD_FT, sides = [vector(0, -f, 0), vector(0, f, 0), vector(-f, 0, 0), vector(f, 0, 0)];   // right, left, back, ahead
    for (local k = 0; k < 4; k++) {
        local off = sides[(k + first) % 4];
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
    TfcSpreadStep(plr, 0, "mission start, the host starts on this spot", (TfcMyNum() + 2) % 4);   // player 2 right, 3 left, 4 back
}

function TfcSpread(plr)
{
    if (TfcMe() != 2) { ::TfcNet.spread <- true; return; }
    local here = TfcPeersHere();
    if (!here.len() || TfcQ("tp_coop_sync") != 1) return;   // nobody in yet: try again next second
    ::TfcNet.spread <- true;
    foreach (P in here) {
        if (!Object.Exists(P.av)) continue;
        local d = Object.Position(plr) - Object.Position(P.av);
        d.z = 0;
        if (d.Length() > 2.5) continue;   // not on top of each other
        TfcSpreadStep(plr, P.av, "still inside player " + P.num, (TfcMyNum() + 2) % 4);
        return;
    }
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
// Messages: at rest "id pos fac n" (8 fields), flying "id pos fac vel n" (11).
function TfcShotRest(P, d)
{
    local p = split(d.tostring(), " ");
    if ((p.len() != 8 && p.len() != 11) || !("twinsBy" in ::TfcNet)) return;   // 0.10.0: exact field counts
    local id = TfcShotId(p[0]), key = TfcTwinKey(P.num, id);
    if (!(key in ::TfcNet.twinsBy)) return;
    local tw = ::TfcNet.twinsBy[key], o = tw[0], flying = p.len() == 11;
    // gone, picked up, or its id already reused by something else (a spark shower took a flare twin's id, run s2m)
    if (!Object.Exists(o) || Object.Archetype(o) != tw[1] || Link.AnyExist("Contains", 0, o)) { TfcTwinForget(key); return; }
    local pos = TfcShotVec(p, 1, TFC_SHOT_POS), fac = TfcShotVec(p, 4, TFC_SHOT_FAC), vel = flying ? TfcShotVec(p, 7, TFC_SHOT_VEL) : vector();
    local n = -1;
    try { n = p[p.len() - 1].tointeger(); } catch (e) { n = -1; }   // not a number: refused below
    if (pos == null || fac == null || vel == null || n < 0) { TfcNetLog("ERROR (shot): refused player " + P.num + "'s flight report " + d); return; }
    local off = (Object.Position(o) - pos).Length();
    // v18: reports can arrive late or twice: keep the newest; once at rest, no more flight
    if (!("shotSeq" in ::TfcNet)) ::TfcNet.shotSeq <- {};
    if (key in ::TfcNet.shotSeq) {
        local q = ::TfcNet.shotSeq[key];
        if (q.rested && flying) return;
        if (n < q.n) return;
        if (q.rested && !flying && n == q.n) return;   // a repeat of the rest report already applied
    }
    ::TfcNet.shotSeq[key] <- { n = n, rested = !flying };
    // its rope already hangs where it stuck: leave it (v18: also a vine arrow whose vine hangs - tp_vinearrows.nut)
    if (!flying && (Object.InheritsFrom(o, "RopeArrow") || (("TPVine" in getroottable()) && ::TPVine.Hung(o)))) return;
    Object.Teleport(o, pos, fac);
    try { Physics.SetVelocity(o, vel); } catch (e) { TfcQuiet(e, __WHERE__); }
    if (!("trackOff" in ::TfcNet)) ::TfcNet.trackOff <- {};
    if (flying) { if (!(key in ::TfcNet.trackOff) || off > ::TfcNet.trackOff[key]) ::TfcNet.trackOff[key] <- off; }
    else TfcNetLog(format("shot: %s %d rests where player %d's did (%.1f %.1f %.1f); it was %.2f ft off, at most %.2f ft in flight",
                          Object.GetName(Object.Archetype(o)), o, P.num, pos.x, pos.y, pos.z, off, (key in ::TfcNet.trackOff) ? ::TfcNet.trackOff[key] : 0.0));
}

// ---- v18: frob claims ---------------------------------------------------------------------------------
// A crystal or footlocker runs its frob on the frobber's own machine, and a door both players click at once
// toggles twice. When our player starts using one (button down), the other copy is told and locks its copy for a
// moment (FrobInfo World Action 0 on that machine only). If two start before hearing of each other, the lower player
// number's use stands (the host's over a client's): the other locks its own before the button comes up. Messages go
// through the player objects.
// pressed: our own uses, object -> SimTime of the button going down; one counts as ours for TFC_CLAIM_MINE ms (0.10.0: the
// entries never expired, so a use whose FrobWorldEnd never came made every later partner use "both at once").
::TfcClaims <- { pressed = {}, locked = {} };
const TFC_CLAIM_MINE = 1500;

// 0.10.0: a lock's old World Action is also kept in this copy's quest value tp_coop_cl<obj> (per player, saved with the
// game): a save made during the lock keeps the 0, and the client loads the host's save. TfcClaimRestore puts back every
// one still listed when a mission starts.
function TfcClaimVar(o) { return "tp_coop_cl" + o; }

function TfcClaimLock(o, secs)
{
    if (!Object.Exists(o) || (o in ::TfcClaims.locked)) return;
    local wa = 0;
    try { wa = Property.Get(o, "FrobInfo", "World Action"); wa = (wa == null) ? 0 : wa.tointeger(); } catch (e) { TfcQuiet(e, __WHERE__); return; }
    if (wa == 0) return;
    try { Property.SetLocal(o, "FrobInfo", "World Action", 0); } catch (e) { TfcNetLog("ERROR (claim): can't lock " + o + ": " + e); return; }
    ::TfcClaims.locked[o] <- wa;
    Quest.Set(TfcClaimVar(o), wa + 1, eQuestDataType.kQuestDataMission);
    // v19: the old value rides in the timer: a save made during the lock keeps the 0 and the timer, but a load
    // starts with an empty table, and the door / chest / crystal stayed locked for good
    SetOneShotTimer(::TfcNet.player, "TfcUnclaim", secs, o + " " + wa);
}

function TfcClaimForget(o) { TfcQDel(TfcClaimVar(o)); }   // 0 in a network game, as the shared QDel

// put back World Action wa on o if it is still 0 here
function TfcClaimPutBack(o, wa)
{
    if (!Object.Exists(o)) return false;
    local now = null;
    try { now = Property.Get(o, "FrobInfo", "World Action"); } catch (e) { TfcQuiet(e, __WHERE__); }
    if (now != null && now.tointeger() != 0) return false;
    try { Property.SetLocal(o, "FrobInfo", "World Action", wa); } catch (e) { TfcNetLog("ERROR (claim): can't unlock " + o + ": " + e); return false; }
    return true;
}

function TfcClaimUnlock(d)   // timer data "obj worldAction"
{
    local p = split(d.tostring(), " ");
    if (p.len() != 2) return;
    local o = p[0].tointeger(), wa = null;
    TfcClaimForget(o);
    if (o in ::TfcClaims.locked) { wa = ::TfcClaims.locked[o]; delete ::TfcClaims.locked[o]; }
    else wa = p[1].tointeger();   // after a load: put it back only if it is still locked
    TfcClaimPutBack(o, wa);
}

// 0.10.0 (audit 2.17): at mission start, before anything else: locks a save took along (this copy's, or the host's in
// the host's save) are lifted. There is no hook before a save is written, so they are found afterwards.
function TfcClaimRestore()
{
    local n = 0;
    for (local o = 1; o <= ::TFC_MAX_OBJ; o++) {
        local q = TfcClaimVar(o);
        if (!Quest.Exists(q)) continue;
        local wa = Quest.Get(q) - 1;
        TfcClaimForget(o);
        if (wa > 0 && !(o in ::TfcClaims.locked) && TfcClaimPutBack(o, wa)) n++;
    }
    if (n) TfcNetLog("claim: " + n + " objects locked for the partner when the save was made are free again");
}

function TfcClaimMine(o)   // our player pressed the button on o less than TFC_CLAIM_MINE ms ago
{
    local P = ::TfcClaims.pressed;
    if (!(o in P)) return false;
    if (Engine.SimTime() - P[o] < TFC_CLAIM_MINE) return true;
    delete P[o];
    return false;
}

function TfcClaimFrom(P, o)   // player P started using o
{
    if (!Object.Exists(o) || !Object.HasMetaProperty(o, "TFC_FrobClaim")) return;   // 0.10.0: only what both copies claim
    local door = Object.InheritsFrom(o, "Door"), mine = TfcClaimMine(o);
    if (mine && TfcMyNum() < P.num) { TfcNetLog("claim: " + o + " - both at once with player " + P.num + ", ours stands"); return; }
    TfcClaimLock(o, door ? 1.0 : 3.0);
    TfcNetLog("claim: player " + P.num + " uses " + o + " " + Object.GetName(Object.Archetype(o)) + (mine ? " - both at once, theirs stands" : "") + ", locked here");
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
// 0.10.0: keys only ever come from this copy's own listing (TfcMarkWorld's filter: doors; locked things that aren't
// creatures and aren't inside anything); a key from the partner that isn't listed here is ignored (the partner could
// open any object or lock it, and each new key grew the poll table). byKind: the same entries split by kind, for the
// poll. push: keys the host still has to send to a partner who has just come into the mission (TfcSyncPushAll).
::TfcSync <- { keys = {}, byKind = { l = {}, d = {} }, push = [], SETTLE = 500, WAIT = 1500 };

function TfcSyncVal(kind, o)
{
    if (!Object.Exists(o)) return null;
    if (kind == "d") {
        local s = -1;
        try { s = Door.GetDoorState(o); } catch (e) { TfcQuiet(e, __WHERE__); return null; }
        return (s == 0 || s == 2) ? 0 : (s == 1 || s == 3) ? 1 : null;   // closed/closing, open/opening; halt: none
    }
    local v = null;
    try { v = Property.Get(o, "Locked"); } catch (e) { TfcQuiet(e, __WHERE__); return null; }
    return (v == null) ? null : (v ? 1 : 0);
}

function TfcSyncTrack(kind, o)
{
    local k = kind + o;
    if (k in ::TfcSync.keys) return ::TfcSync.keys[k];
    local v = TfcSyncVal(kind, o);
    local e = { kind = kind, o = o, last = v, host = v, seq = 0, hostAt = 0, localAt = 0, pend = null, pendAt = 0, waitUntil = 0 };
    ::TfcSync.keys[k] <- e;
    ::TfcSync.byKind[kind][k] <- e;
    return e;
}

function TfcSyncForget(k)
{
    if (!(k in ::TfcSync.keys)) return;
    local e = ::TfcSync.keys[k];
    delete ::TfcSync.keys[k];
    if (k in ::TfcSync.byKind[e.kind]) delete ::TfcSync.byKind[e.kind][k];
}

function TfcSyncEntry(k)   // a key from a message: only one this copy listed itself (0.10.0)
{
    return (typeof k == "string" && (k in ::TfcSync.keys)) ? ::TfcSync.keys[k] : null;
}

// 0.10.0 (audit 2.18): a player has come (back) into the mission: the host sends its value of every door and lock,
// 25 per 0.25 s poll (TfcSyncPushTick), so a player who joined or came back later doesn't keep the save's doors.
function TfcSyncPushAll()
{
    if (TfcMe() != 1) return;
    local P = [];
    foreach (k, e in ::TfcSync.keys) P.append(k);
    ::TfcSync.push = P;
    if (P.len()) TfcNetLog("sync: sending the others the state of " + P.len() + " doors and locks");
}
function TfcSyncPushTick()
{
    local P = ::TfcSync.push;
    for (local i = 0; i < 25 && P.len(); i++) {
        local k = P.pop();
        if (!(k in ::TfcSync.keys)) continue;
        local e = ::TfcSync.keys[k], v = TfcSyncVal(e.kind, e.o);
        TfcSyncSend("TfcSyncAt", k, (v == null) ? e.host : v, e.seq + " 0");
    }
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
    if (!::TfcNet.player || !TfcPeersHere().len()) return;
    local host = TfcMe() == 1, now = Engine.SimTime(), gone = [];
    if (host && ::TfcSync.push.len()) TfcSyncPushTick();
    // locks first: a door unlocked and opened here (a key used by script, then Door.OpenDoor) must reach the host
    // unlocked before the request to open it
    foreach (pass in ["l", "d"])
    foreach (k, e in ::TfcSync.byKind[pass]) {
        if (!Object.Exists(e.o)) { gone.append(k); continue; }   // 0.10.0: dropped from the table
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
    foreach (k in gone) TfcSyncForget(k);
}

// a partner's "key value seq[ reply]": the entry, the value (0 or 1) and the numbers, or null
function TfcSyncParse(d, fields)
{
    local p = split(d.tostring(), " ");
    if (p.len() != fields) return null;
    local e = TfcSyncEntry(p[0]);
    if (e == null) return null;
    local v = p[1].tointeger(), seq = p[2].tointeger();
    if ((v != 0 && v != 1) || seq < 0) return null;
    return { k = p[0], e = e, v = v, seq = seq };
}

function TfcSyncFromClient(d)   // host: the client asks for a value ("key value seq")
{
    local m = TfcSyncParse(d, 3);
    if (m == null) return;
    local p = [m.k], e = m.e, v = m.v, seen = m.seq, cur = TfcSyncVal(e.kind, e.o);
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
    local m = TfcSyncParse(d, 4);
    if (m == null) return;
    local e = m.e;
    if (m.seq < e.seq) return;   // older than what we have
    e.host = m.v; e.seq = m.seq; e.hostAt = Engine.SimTime(); e.waitUntil = 0;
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
::TfcHud <- { marker = "both", dist = true, msgs = [], bms = null, live = false, drawn = 0,
              logged = {}, fontBm = null, fontK = 0.0, compBm = null, compK = 0.0,
              // the view's projection (canvas units), measured from WorldToScreen while the camera holds still
              fx = 0.0, fy = 0.0, cx = 0.0, cy = 0.0, calN = 0, lastCam = null,
              ang = null, angAt = 0,
              // 0.10.0: released: OnEndScript gave the pictures back; nothing is fetched again until OnBeginScript (a frame
              // drawn in between would take slots that are never given back). canvas / bmSize: sizes kept between the
              // 1 Hz refreshes (TfcHudSecond). (4-player phase 1: each player's name tag, wall check and distance text are
              // in their record.)
              released = false, canvas = null, bmSize = {} };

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
// (4-player phase 1: what the other players reported is in their records, ::TfcPeers)
::TfcAv <- { skin = "garrett", colour = "original", sent = "" };

::TfcDeath <- { mode = "endMission", delay = 10.0, at = "partner", dead = false, ending = false,
                start = null, startH = 0.0, deathSpot = null, cam = 0, camLink = 0, fromHost = false,
                view = "thirdPerson", dist = 4.0, height = 2.5, hidAv = 0,
                // v18: life = our deaths + respawns (odd = dead). Each other player's own count is in their record
                // (::TfcPeers), from their messages and their avatar heartbeat (TfcAvState, every second): a lost or late
                // TfcDead / TfcAlive is put right by the next heartbeat, and anything older than what we know is ignored.
                // ended: EndMission already called. 0.10.0: mode is always the configured rule (the host's, on a client);
                // alone in the mission, deaths go by TfcDeathMode() instead.
                // 4-player phase 1: watchNum = the player we watch while dead (0: none); watchers = the players watching
                // through our eyes (first person: our camera pitch goes to them, TfcLook).
                life = 0, ended = false, watchNum = 0, watchers = {}, wasWatching = false, lookOn = false };   // lookOn: the TfcLook chain runs (review 2)   // wasWatching: dead and watching someone (review)

// The rule that holds for our death now: the configured one, or "endMission" while we are alone in the mission (as in
// the original game: nobody is left to play on).
function TfcDeathMode() { return TfcPeersHere().len() ? ::TfcDeath.mode : "endMission"; }

// 0.10.0 (audit 2.4): may a message from player P about deaths, or their heartbeat, be used? Not until this mission has
// been in sync for 2 s (tp_coop_sync 1 for two 1 s ticks: messages the other copy sent in the mission before a load come in
// as the network starts again), and not if it carries one of their earlier tokens. A new token is a new mission run
// there: what we knew about their lives starts again.
function TfcPeerMsgOk(P, ep)
{
    if (P == null || !("syncTicks" in ::TfcNet) || ::TfcNet.syncTicks < 2) return false;
    if (ep == P.epoch) return true;
    if (ep in P.oldEpochs) return false;
    if (P.epoch != null) {
        P.oldEpochs[P.epoch] <- true;
        TfcNetLog("death: player " + P.num + "'s game started again (load or rejoin): their lives count from 0");
        if (P.dead) TfcDownTeam(P.av, false, "player " + P.num + " started again");
    }
    P.epoch = ep; P.life = 0; P.dead = false;
    return true;
}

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
        else if (k == "gold" || k == "shop" || k == "upnp" || k == "shareSettings" || k == "confirmLoad" || k == "listing" || k == "lateJoin" || k == "maxPlayers" || k == "shareMods") {}   // the proxy reads these (0.10.0: listing, written by the Co-op page)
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
    local keep = {};   // ones this run already made (a message from another player can come first)
    foreach (num, P in ::TfcPeers) foreach (k in ["held", "belt", "bow", "standin", "koSrc"]) if (P[k]) keep[P[k]] <- true;
    if (::TfcDeath.cam) keep[::TfcDeath.cam] <- true;
    for (local i = 1; i <= ::TFC_MAX_OBJ; i++)
        if (!(i in keep) && Object.Exists(i) && Object.HasMetaProperty(i, "TFC_Temp")) { Object.Destroy(i); n++; }
    if (n) TfcSlog("temp: " + n + " leftover helper objects from the save removed");
}

// v19: a player left the mission or the game. Their avatar stays standing where they were (the game keeps a player's
// avatar until the session drops them): hidden here with everything on it, and no name tag.
function TfcHidePeer(P, why)
{
    P.away = true; P.awayAt = Engine.SimTime(); P.live = false;
    if (::TfcDeath.watchNum == P.num) TfcStopWatching(::TfcNet.player);   // review 2: first, or first person shows them again
    local av = P.av, there = av && Object.Exists(av);
    try { TfcAvCarryClear(P); } catch (e) { TfcQuiet(e, __WHERE__); }
    foreach (slot in ["held", "belt", "bow"]) try { TfcAvHeld(P, slot, "", 0, ""); } catch (e) { TfcQuiet(e, __WHERE__); }
    TfcAvTags(P, "off");
    P.holding = false; P.stance = false;
    if (there) { TfcSetRenderType(av, 1); ::TfcNet.awayPos <- Object.Position(av); ::TfcNet.awayH <- Object.Facing(av).z; }   // where they stood (tests)
    // v20: hidden isn't gone for the guards: with the host far off, a guard 5 ft from the hidden avatar went to full
    // alert in a second and stayed (runs g4/g5). Moving the avatar doesn't last (the game puts a remote player's
    // avatar back where they last were, g3) and a zero AI_Visibility changes nothing (g5). Guards fight by team:
    // the hidden avatar goes to the servants' team (Neutral), here only (0.10.0: through the shared team hold).
    local team = "untouched";
    if (there && !(("TFC_TEST" in getroottable()) && ::TFC_TEST == "guard2raw")) {
        local was = TfcTeamOf(av);
        TfcTeamHold(av, TFC_TEAM_BIT);
        team = was + " -> " + TfcTeamOf(av);
    }
    if (P.num in ::TfcDeath.watchers) delete ::TfcDeath.watchers[P.num];
    TfcSlog("player " + P.num + " away (" + why + "): avatar " + av + " hidden; team " + team);
}

// v20: a player came back into this mission: their avatar as it was
function TfcShowPeer(P)
{
    P.away = false;
    if (P.av && Object.Exists(P.av)) { TfcSetRenderType(P.av, 0); TfcTeamRelease(P.av, TFC_TEAM_BIT); }
    // 0.10.0 (audit 2.2): a player who comes back starts a new life: their deaths count from 0, not dead, a new trail
    P.life = 0; P.dead = false; P.trail = [];
    P.applied = "";   // dress it again (TfcAvLook)
    // the host back on a client that had counted them gone: the mission goes on after all
    if (P.num == 1 && TfcMe() != 1 && ::TfcLink.endAt) { ::TfcLink.endAt = 0; ::TfcLink.ending = false; TfcSlog("link: the host is back - the mission goes on"); }
    TfcSay(TfcPeerName(P) + " has joined the game.", 4000, "peer" + P.num);
    TfcSlog("player " + P.num + " back in the mission: avatar " + P.av + " shown, team " + (P.av ? TfcTeamOf(P.av) : -1));
}

// ---- 0.10.0 (audit 2.9): Neutral for a while, shared with Taffer's Tools --------------------------------------
// The same protocol as TeamHold / TeamRelease in the shared tp_common.nut (this script doesn't include it): mission
// values tp_team_<id> = the creature's own team + 1 (kept by the first holder) and tp_teamh_<id> = the holders' bits; the
// own team comes back only when the last holder lets go. Bits: Grave Dust 1, Votive Candle 2, Invisibility (the
// partner's avatar) 4, co-op (a dead player, a partner gone from the mission) 8. So the potion's end no longer puts a
// dead partner back on the players' team, and a respawn no longer ends the partner's invisibility.
// One difference: the last release here sets the kept team on this machine (SetLocal) instead of removing the
// property first, as players and avatars are networked objects (a Remove on the partner's avatar could reach the
// partner's own Garrett); the team that results is the same.
// (TFC_TEAM_BIT and TFC_TEAM_NEUTRAL are at the top of the file: constants must come before their first use)

function TfcTeamOf(o) { local t = -1; try { t = Property.Get(o, "AI_Team"); } catch (e) { TfcQuiet(e, __WHERE__); } return (typeof t == "integer") ? t : -1; }
function TfcTeamSet(o, t)
{
    try { Property.SetLocal(o, "AI_Team", "", t); } catch (e) { try { Property.SetLocal(o, "AI_Team", t); } catch (e2) { TfcNetLog("ERROR (team): can't set " + o + " to " + t + ": " + e2); } }
}
function TfcQDel(name)   // as the shared QDel: deleted on your own, set to 0 in a network game
{
    if (!Quest.Exists(name)) return;
    local mp = false;
    try { mp = Networking.IsMultiplayer(); } catch (e) { TfcQuiet(e, __WHERE__); mp = false; }
    if (!mp) try { Quest.Delete(name); return; } catch (e) { TfcQuiet(e, __WHERE__); }
    Quest.Set(name, 0, eQuestDataType.kQuestDataMission);
}
function TfcTeamHold(o, bit)
{
    local id = o.tointeger(), h = TfcQ("tp_teamh_" + id);
    if ((h & bit) != 0) return false;
    if (h == 0) Quest.Set("tp_team_" + id, TfcTeamOf(o) + 1, eQuestDataType.kQuestDataMission);
    Quest.Set("tp_teamh_" + id, h | bit, eQuestDataType.kQuestDataMission);
    TfcTeamSet(o, TFC_TEAM_NEUTRAL);
    return true;
}
function TfcTeamRelease(o, bit)
{
    local id = o.tointeger(), h = TfcQ("tp_teamh_" + id);
    if ((h & bit) == 0) return false;
    h = h & ~bit;
    if (!Object.Exists(o)) { TfcQDel("tp_teamh_" + id); TfcQDel("tp_team_" + id); return true; }   // gone: nothing to give back
    if (h != 0) { Quest.Set("tp_teamh_" + id, h, eQuestDataType.kQuestDataMission); return true; }
    local t = TfcQ("tp_team_" + id) - 1;
    TfcQDel("tp_teamh_" + id); TfcQDel("tp_team_" + id);
    // no kept team (missing, or none when held): Good (0), as players and avatars always were before the shared hold
    // (the shared TeamRelease removes the property instead, which this one doesn't do on networked objects)
    if (t < 0) t = 0;
    if (TfcTeamOf(o) != t) TfcTeamSet(o, t);
    return true;
}

// After a load: the co-op bit is kept in the save's mission values, but whether a player is dead or away starts again
// (false) in this VM, so a bit saved while one was would never be let go (Neutral for good, and the next real death's
// TfcTeamHold would find it already held). Once per VM: our player at mission start, each other player's avatar the first
// time it is known (here or when they are first in the mission). Let go if held and not dead or away now.
function TfcTeamCheckLoaded()
{
    local T = ::TfcNet, D = ::TfcDeath;
    if (!("teamSelfChecked" in T) && T.player) {
        T.teamSelfChecked <- true;
        if (!D.dead && (TfcQ("tp_teamh_" + T.player.tointeger()) & TFC_TEAM_BIT) != 0) {
            TfcTeamRelease(T.player, TFC_TEAM_BIT);
            TfcSlog("team: our player " + T.player + " was held for co-op in the save, let go: team " + TfcTeamOf(T.player));
        }
    }
    foreach (n, P in ::TfcPeers) {
        if (P.teamChecked || P.away || !Object.Exists(P.av)) continue;
        P.teamChecked = true;
        if (!P.dead && (TfcQ("tp_teamh_" + P.av.tointeger()) & TFC_TEAM_BIT) != 0) {
            TfcTeamRelease(P.av, TFC_TEAM_BIT);
            TfcSlog("team: player " + P.num + "'s avatar " + P.av + " was held for co-op in the save, let go: team " + TfcTeamOf(P.av));
        }
    }
}

// A dead player is out of the fight, but nothing told the AIs (on your own the game's death ends the mission, so it
// never had to): a zombie kept swinging at the host's body until he came back (run cd2). On the host, where the AIs
// are real, a dead player goes to the servants' team (Neutral), as a player who left does (TfcHidePeer), and
// back to their own team on coming back. Only here: the other machine's AIs are copies. 0.10.0: through the team hold
// (bit TFC_TEAM_BIT), so another holder's Neutral (Invisibility) stays until that one lets go.
function TfcDownTeam(o, down, why)
{
    if (TfcMe() != 1 || !o || !Object.Exists(o)) return;
    if (!down && o != ::TfcNet.player) { local P = TfcPeerOf(o); if (P != null && P.away) return; }   // gone from the mission: stays Neutral
    if (down) TfcTeamHold(o, TFC_TEAM_BIT); else TfcTeamRelease(o, TFC_TEAM_BIT);
    TfcSlog("death: " + why + " - " + o + " on team " + TfcTeamOf(o) + (down ? " (out of the fight)" : ""));
}

// a spot player P passed through at least 2 s ago and is now 2.5 ft or more away from (open floor)
function TfcPeerSpot(P)
{
    if (P == null || !Object.Exists(P.av)) return null;
    local t = P.trail, now = Object.Position(P.av);
    for (local i = t.len() - 3; i >= 0; i--) if ((t[i] - now).Length() >= 2.5) return t[i];
    return null;
}

// Watching another player (the nearest one alive, TfcWatchNext): a marker riding their avatar, the camera on the marker.
//   thirdPerson: behind them (watchDistance back, watchHeight up, a little to the right)
//   firstPerson: at their eyes, their model hidden here, their camera pitch sent 10 times a second (TfcLook)
function TfcWatchPeer(plr, P)
{
    local D = ::TfcDeath;
    if (P == null || D.cam || !Object.Exists(P.av)) return;
    local av = P.av;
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
    D.watchNum = P.num; D.wasWatching = true;
    if (first) {
        TfcSetRenderType(av, 1);   // not rendered here (we are inside their head)
        D.hidAv = av;
        Networking.Broadcast(plr, "TfcLookReq", false, "1 " + P.num);   // "<on> <who>": only that player sends us their pitch
    }
    Camera.DynamicAttach(cam);
    TfcNetLog("death: watching player " + P.num + " (" + D.view + ")");
}

// dead: watch the nearest player still alive (none: the view stays where it is)
function TfcWatchNext(plr)
{
    local D = ::TfcDeath;
    if (!D.dead || D.ending || D.ended) return;
    local P = TfcPeerNearest(Camera.GetPosition(), true);
    if (P == null || P.num == D.watchNum) return;
    TfcStopWatching(plr);
    TfcWatchPeer(plr, P);
}

// RenderType on a proxy, on this machine only (1 = not rendered, 0 = normal)
function TfcSetRenderType(o, v)
{
    try { Property.SetLocal(o, "RenderType", "", v); return; } catch (e) { TfcNetLog("death: SetLocal with field: " + e); }
    try { Property.SetLocal(o, "RenderType", v); } catch (e) { TfcNetLog("death: SetLocal without field: " + e); }
}

// the camera pitch of the player we watch (first person watching)
function TfcApplyLook(P, d)
{
    local D = ::TfcDeath;
    if (!D.camLink || D.view != "firstPerson" || D.watchNum != P.num) return;
    try { LinkTools.LinkSetData(D.camLink, "rel rot", vector(0, d.tofloat(), 0)); } catch (e) { TfcQuiet(e, __WHERE__); }
}

function TfcStopWatching(plr = 0)
{
    local D = ::TfcDeath;
    try { if (D.cam) Camera.CameraReturn(D.cam); } catch (e) { TfcQuiet(e, __WHERE__); }
    try { if (Camera.IsRemote()) Camera.ForceCameraReturn(); } catch (e) { TfcQuiet(e, __WHERE__); }
    if (D.cam && Object.Exists(D.cam)) Object.Destroy(D.cam);
    local away = false;   // review 2: a player who left stays hidden
    foreach (P in ::TfcPeers) if (P.av == D.hidAv && P.away) away = true;
    if (D.hidAv && Object.Exists(D.hidAv) && !away) TfcSetRenderType(D.hidAv, 0);
    if (D.hidAv && plr && D.watchNum) Networking.Broadcast(plr, "TfcLookReq", false, "0 " + D.watchNum);
    D.cam = 0; D.camLink = 0; D.hidAv = 0; D.watchNum = 0;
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
    // "partner": beside the nearest player still alive (4-player phase 1)
    if (how == "partner") { spot = TfcPeerSpot(TfcPeerNearest((D.deathSpot != null) ? D.deathSpot : Object.Position(plr), true)); if (spot == null) how = "deathSpot"; }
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
    D.dead = false; D.wasWatching = false;
    D.life++;
    Networking.Broadcast(plr, "TfcAlive", false, how + " " + D.life + " " + ::TfcNet.gen);
    if ("TfcTest" in getroottable()) TfcTestRespawned(plr);
    TfcNetLog("death: respawned at " + how + " " + spot + ", hp " + Property.Get(plr, "HitPoints"));
}

// ---- the co-op proxy's link file --------------------------------------------------------------------
// The proxy (dxgi.dll) writes Saved Games/.../tfcoop_link_p<seat>.txt (TfcSeat): "<seq> <state>". Read every
// second; each new seq is acted on once. A state already there when the mission starts belongs to an
// earlier mission and is skipped.
::TfcLink <- { seq = -1, ending = false, endAt = 0 };

function TfcLinkRead()
{
    local text = null;
    try { text = ::TPConfig.ReadText("user:tfcoop_link_p" + TfcSeat() + ".txt"); } catch (e) { TfcQuiet(e, __WHERE__); return null; }
    local sp = text.find(" ");
    if (sp == null) return null;
    local seq = 0;
    try { seq = text.slice(0, sp).tointeger(); } catch (e) { TfcQuiet(e, __WHERE__); return null; }
    // v20: "<seq> <state>" then the partner's name on the next line
    local rest = text.slice(sp + 1), nl = rest.find("\n"), name = "";
    if (nl != null) { name = strip(rest.slice(nl + 1)); rest = rest.slice(0, nl); }
    return { seq = seq, state = strip(rest), name = name };
}

// A player is gone (game lost, or left the mission; P null = the session's partner). The host owns the guards and the
// world, so the mission goes on without a client. On a client the guards only move on the host's computer: the host
// gone ends the mission.
function TfcPeerGone(P, how)
{
    local D = ::TfcDeath;
    // already gone: the engine stopped listing them (TfcPeerScan) and the proxy's link file says so too
    if (P != null && P.away) { TfcSlog("link: player " + P.num + " " + how + " (already away)"); return; }
    ::TfcNet.waitShown = false;   // v19: and no "<name> is in the mission too" after this
    local name = TfcPeerName(P);
    if (P != null && !P.away) try { TfcHidePeer(P, how); } catch (e) { TfcNetLog("ERROR (hide player): " + e); }
    if (TfcMe() != 1 && (P == null || P.num == 1)) {
        if (!::TfcLink.ending) {
            ::TfcLink.ending = true;
            // the guards only move on the host's computer: the client's mission can't go on (key "wait": replaces a
            // "waiting for <name>" line still up from the mission start)
            TfcSay(name + " has left the game. The mission is over.", 8000, "wait");
            ::TfcLink.endAt = ::TfcNet.tick + 7;   // TfcLinkPoll ends the mission then
        }
    } else {
        TfcSay(name + ((how == "out") ? " has left the mission." : " has left the game."), 6000, "peer" + ((P != null) ? P.num : 0));
        // nobody alive left: dying ends the mission, as in the original game (TfcDeathMode; the configured rule is kept)
        if (D.dead && !TfcPeerAliveAny()) TfcEndMissionNow("nobody else alive in the mission while this player is dead");
    }
    local who = (P != null) ? "player " + P.num : "the partner";
    TfcNetLog("link: " + who + " " + how);
    TfcSlog("link: " + who + " " + how + " - " + name);
}

// "gone" / "out" from the proxy's link file, with the player's number when the session gives one; without it, the
// session's one partner: the host on a client, every other player on the host
function TfcLinkGone(how, num)
{
    if (num > 0) {   // review 2: a number with no record (and others known) is nobody here: no second "has left" line
        local P = TfcPeerNum(num);
        if (P != null || !::TfcPeers.len()) TfcPeerGone(P, how); else TfcNetLog("link: player " + num + " " + how + " - no record of them here");
        return;
    }
    if (TfcMe() != 1) { TfcPeerGone(TfcPeerNum(1), how); return; }
    local any = false;
    foreach (P in TfcPeersHere()) { TfcPeerGone(P, how); any = true; }
    if (!any && !::TfcPeers.len()) TfcPeerGone(null, how);   // lost while the mission loaded: no record of them yet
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
        local w0 = split(L.state, " ");
        if (w0.len() && (w0[0] == "gone" || w0[0] == "out")) TfcLinkGone(w0[0], (w0.len() > 1) ? w0[1].tointeger() : 0);
        return;
    }
    if (L.seq == ::TfcLink.seq) return;
    ::TfcLink.seq = L.seq;
    local st = L.state, w = split(st, " ");
    if (w.len() && (w[0] == "gone" || w[0] == "out")) TfcLinkGone(w[0], (w.len() > 1) ? w[1].tointeger() : 0);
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
    else if (st == "loadagain") TfcSay("Press quick load again to load the quick save for both players.", 3000, "load");
    else if (st == "loadwait") TfcSay("Wait until " + TfcOthersMid() + ((TfcPeersHere().len() == 1) ? " is" : " are") + " in the mission, then load.", 4000, "load");
    else if (st == "reloadfail") TfcSay("The load for both players didn't happen. You are both still in the mission.", 6000, "load");
    else if (st == "loadfailhere") TfcSay("Your game couldn't load that save.", 6000, "load");
    // v42: a player joining the host's running mission
    else if (st == "joinask") TfcSay(L.name + " wants to join. Open the game menu (Esc) to answer.", 60000, "join");
    else if (st == "joining") TfcSay(L.name + " is joining. The mission is saved and loads again for both of you.", 60000, "join");
    else if (st == "joinno") TfcSay(L.name + " wasn't let in.", 4000, "join");
    else if (st == "joinfail") TfcSay(L.name + " couldn't join. The mission goes on.", 6000, "join");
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
    try { flags = Data.GetString("missflag", "miss_" + n, "", "strings"); } catch (e) { TfcQuiet(e, __WHERE__); return false; }
    foreach (f in split(flags.tolower(), ", ")) if (f == "end") return true;
    return false;
}

function TfcMissionText()
{
    local n = TfcMapNumber(), title = "";
    if (n > 0) try { title = Data.GetString("titles", "title_" + n, "", "strings"); } catch (e) { TfcQuiet(e, __WHERE__); title = ""; }
    if (title == "" && n > 0) title = "Mission " + n;
    local diff = "";
    try { diff = ["Normal", "Hard", "Expert"][Quest.Get("difficulty")]; } catch (e) { TfcQuiet(e, __WHERE__); }
    return (diff == "") ? title : title + ", " + diff;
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

// v16 polish: the AI scripts that set "Detected?" (any AI at alert 3) only run on the host's copy, so the client
// never got it. The host credits a client when an AI at alert 3 is fully aware of that client's avatar, as the
// mission's AchPlayerDetected does for the local player (AIs with NoStatDetect don't count). Undercover's hammer
// guards (AchStealHammerDetected, no NoStatDetect check there) set their own flag for Furta Sacra the same way.
function TfcDetectWatch()
{
    if (TfcMe() != 1) return;
    foreach (P in TfcPeersHere()) {
        if (P.detectSent && P.hammerSent) continue;
        foreach (l in Link.GetAll("AIAwareness", 0, P.av)) {
            local ai = sLink(l).source, lv = 0, al = 0;
            try { lv = LinkTools.LinkGetData(l, "Level"); } catch (e) { TfcQuiet(e, __WHERE__); }
            try { al = Property.Get(ai, "AI_Alertness", "Level"); } catch (e) { TfcQuiet(e, __WHERE__); }
            if (lv < 3 || al < 3) continue;
            local nsd = false;
            try { nsd = Property.Possessed(ai, "NoStatDetect") && Property.Get(ai, "NoStatDetect"); } catch (e) { TfcQuiet(e, __WHERE__); }
            if (!nsd && !P.detectSent) {
                P.detectSent = true;
                try { Debug.Command("tfcoop_credit", "DrAchDetected " + P.num); } catch (e) { TfcQuiet(e, __WHERE__); }
                TfcNetLog("detected: AI " + ai + " is on to player " + P.num + " - their stats say Detected");
            }
            local hg = false;
            try { hg = Object.InheritsFrom(ai, "AchStealHammerDetectedScript"); } catch (e) { TfcQuiet(e, __WHERE__); }
            if (hg && !P.hammerSent) {
                P.hammerSent = true;
                try { Debug.Command("tfcoop_credit", "DrAchStealHammerDetected " + P.num); } catch (e) { TfcQuiet(e, __WHERE__); }
                TfcNetLog("detected: hammer guard " + ai + " is on to player " + P.num + " - no Furta Sacra for them");
            }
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
        else if (mode == 2) {   // phase 2: everyone's loot shared out among all the players
            local n = TfcQ("tp_coop_pcount"); if (n < 1) n = 1;
            total = (mine + theirs) / (n + 1); how = "split " + (n + 1) + " ways, the others' " + theirs;
        }
    }
    if (total != TfcQ("TOTAL_LOOT")) Quest.Set("TOTAL_LOOT", total, eQuestDataType.kQuestDataCampaign);
    if (TfcLogOn()) print(format("[COOP] shop money (%s): own loot %d%s -> %d", how, mine, mirror ? ", partner's stand-ins " + mirror + " taken off" : "", total));
    TfcSlog(format("shop money (%s): own loot %d%s -> %d", how, mine, mirror ? ", stand-ins " + mirror + " taken off" : "", total));
    if ("TfcTest" in getroottable()) TfcTestShopMoney();   // test runs: what this copy's shop sells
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

// Client: our shop goods and loot, for the host's saves, every 5 s. Always sent: the proxy adds our own quest values
// (tp_*, stats, achievements, money) to it and itself skips a text that hasn't changed, so a change in those alone
// must still reach it.
function TfcGearReport(plr)
{
    if (TfcMe() == 1 || Networking.NumPlayers() < 2 || ::TfcNet.kitRun) return;
    local v = TfcLootOf(plr), s = TfcGearList(plr) + ";" + v[0] + "," + v[1] + "," + v[2];
    try { Debug.Command("tfcoop_gear", s); } catch (e) { TfcNetLog("ERROR (gear report): " + e); }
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
// load also our own loot instead of the host's. Saved Games\tfcoop_kit_p<seat>.txt: gear=<archetype:count,...>
// and (save loads) loot=<gold>,<gems>,<goods>.
function TfcKitPut(plr)
{
    local text = null;
    try { text = ::TPConfig.ReadText("user:tfcoop_kit_p" + TfcSeat() + ".txt"); } catch (e) { TfcNetLog("kit: no gear list (" + e + ")"); return; }
    local gearText = null, lootText = null;
    foreach (line in split(text, "\r\n")) {
        if (line.find("gear=") == 0) gearText = line.slice(5);
        else if (line.find("loot=") == 0) lootText = line.slice(5);
    }
    if (gearText == null) gearText = "";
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
// partner's name and state to tfcoop_partner_p<seat>.txt; state 3 = still in their briefing or shop). Nothing
// runs while the game is paused, so the line is shown once at the start and replaced after the synch.
// v18: the round trip to the partner in ms (the proxy writes it on the third line of the partner file), 0 unknown
// 0.10.0: read at most once a second (it was read for every incoming shot)
function TfcPingMs()
{
    local now = Engine.SimTime();
    if (("pingAt" in ::TfcNet) && now - ::TfcNet.pingAt < 1000 && now >= ::TfcNet.pingAt) return ::TfcNet.ping;
    local ms = 0, t = null;
    try { t = ::TPConfig.ReadText("user:tfcoop_partner_p" + TfcSeat() + ".txt"); } catch (e) { TfcQuiet(e, __WHERE__); t = null; }
    if (t != null) {
        local parts = split(t, "\r\n");
        if (parts.len() >= 3) try { ms = parts[2].tointeger(); } catch (e) { TfcQuiet(e, __WHERE__); ms = 0; }
    }
    ::TfcNet.ping <- ms; ::TfcNet.pingAt <- now;
    return ms;
}

function TfcPartnerInfo()
{
    local t = null;
    try { t = ::TPConfig.ReadText("user:tfcoop_partner_p" + TfcSeat() + ".txt"); } catch (e) { TfcQuiet(e, __WHERE__); return null; }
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
    TfcSay((TfcMe() == 1) ? name + ((name.find(" and ") != null) ? " have" : " has") + " joined the game." : "You have joined " + name + "'s game.", 4000, "wait");   // phase 2: several names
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
    if (H.released) return [-1, -1, -1, -1];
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
    H.released = true;
    H.bmSize = {};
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
// a bitmap's size, kept until the 1 Hz refresh (0.10.0: was asked for every box every frame)
function TfcBitmapSize(bm)
{
    local S = ::TfcHud.bmSize;
    if (bm in S) return S[bm];
    local sw = int_ref(), sh = int_ref();
    DarkOverlay.GetBitmapSize(bm, sw, sh);
    return S[bm] <- [sw.tointeger(), sh.tointeger()];
}

function TfcBox(bm, x, y, w, h)
{
    if (bm < 0 || w <= 0 || h <= 0) return;
    local sz = TfcBitmapSize(bm), tw = sz[0], th = sz[1];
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

function TfcCanvas()   // 0.10.0: kept until the 1 Hz refresh
{
    local H = ::TfcHud;
    if (H.canvas != null) return H.canvas;
    local w = int_ref(), h = int_ref();
    try { Engine.GetCanvasSize(w, h); H.canvas = [w.tointeger(), h.tointeger()]; return H.canvas; } catch (e) { TfcQuiet(e, __WHERE__); }
    return [853, 480];
}

// 0.10.0 (audit 2.6, 4.7): once a second from the 1 Hz tick: sizes measured again, the sheet tier checked (a new window
// size swaps the letter and arrow sheets), a sheet that wasn't there tried again
function TfcHudSecond()
{
    local H = ::TfcHud;
    if (H.released) return;
    H.canvas = null; H.bmSize = {};
    if (!("TFC_FONT" in getroottable())) return;
    TfcHudTier();
    if (H.fontBm != null && H.fontBm < 0) H.fontBm = null;
    if (H.compBm != null && H.compBm < 0) H.compBm = null;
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
    if (H.calN == 8 && !("cal" in H.logged)) TfcHudLogOnce("cal", format("projection measured: %.1f x %.1f units, centre %.1f,%.1f", H.fx, H.fy, H.cx, H.cy));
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

// How far away player P is, in whole metres. The number changes only once the distance is 0.7 m past it, so it
// doesn't flick between two values while you stand still.
function TfcDistText(P, head)
{
    local H = P, d = head - Camera.GetPosition();
    local m = sqrt(d.x * d.x + d.y * d.y + d.z * d.z) * 0.3048;
    if (H.shownM < 0 || fabs(m - H.shownM) >= 0.7) H.shownM = floor(m + 0.5);
    if (H.shownM != H.distM) {   // 0.10.0: the text and its size only when the number changes
        H.distM = H.shownM;
        H.distText = format("%d m", (H.shownM < 1) ? 1 : H.shownM.tointeger());
        H.distSz = null;
    }
    return H.distText;
}

function TfcDistSize(P, dtext)   // the distance text's size (small letters), kept with the text; null without the sheet
{
    local H = P;
    if (dtext != H.distText) return TfcSmallSize(dtext);
    if (H.distSz == null) H.distSz = TfcSmallSize(dtext);
    return H.distSz;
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
    if (H.released) return -1;
    if (H.compBm == null) {
        local bm = -1, tier = TfcHudTier();
        try { bm = DarkOverlay.GetBitmap("TFC_compass" + tier, "intrface\\"); } catch (e) { TfcQuiet(e, __WHERE__); }
        local w = int_ref(), h = int_ref(), k = 0.0;
        if (bm >= 0) { DarkOverlay.GetBitmapSize(bm, w, h); k = w.tointeger().tofloat() / (TFC_COMPASS_COLS * TFC_ARROW); }
        H.compBm = bm; H.compK = k;
        if (!(("compass" + tier) in H.logged)) TfcHudLogOnce("compass" + tier, format("compass sheet %s: bitmap %d, %dx%d units (%.2f of the layout)", tier, bm, w.tointeger(), h.tointeger(), k));
    }
    return (H.compBm >= 0 && H.compK > 0) ? H.compBm : -1;
}

function TfcDrawCompass(P, head, cw, ch, dtext)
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
        if (!("arrow" in H.logged)) TfcHudLogOnce("arrow", format("compass drawn (player %d ahead %.1f left %.1f ft, %.0f degrees, frame %d)", P.num, ahead, left, H.ang, i));
    }
    if (dtext != null) {
        local sz = TfcDistSize(P, dtext);
        if (sz != null) TfcSmallDraw(dtext, mx - sz[0] / 2.0, my - TFC_ARROW / 2 - sz[1] + 1, false);
    }
}

// The name tag over player P's head (their avatar's origin is at its middle, about 2.5 ft below the eyes), with
// the distance under the name when that setting is on. Returns true when it was drawn (they're on the screen).
function TfcDrawTag(P, head, cw, ch, dtext)
{
    local H = ::TfcHud;
    // the tag's foot: just above the top of the head (helmets reach about 0.5 ft over this point)
    local pos = TfcProject(head + vector(0, 0, 0.6));
    if (pos == null || pos[0] < 0 || pos[0] > cw || pos[1] < 0 || pos[1] > ch) return false;
    if ("TfcTest" in getroottable()) TfcTestTagDrawn(head, pos);
    local n = (P.hudName != "") ? P.hudName : "Player " + P.num;
    if (P.tagFor != n) {   // v21: measured when the name changes
        P.tagFor = n; P.tagSmall = TfcSmallSize(n);
        P.tagSz = (P.tagSmall != null) ? P.tagSmall : TfcTextSize(n);
    }
    local small = P.tagSmall, sz = P.tagSz, dsz = (dtext != null) ? TfcDistSize(P, dtext) : null;
    local below = (dsz != null) ? dsz[1] - 2 : 0;   // the distance line, a little under the name
    local top = pos[1] - sz[1] - below;
    if (top < 2) top = 2.0; else if (top > ch - sz[1] - below - 2) top = (ch - sz[1] - below - 2).tofloat();
    local x = pos[0] - sz[0] / 2.0;
    if (x < 2) x = 2.0; else if (x + sz[0] > cw - 2) x = (cw - 2 - sz[0]).tofloat();
    if (small != null) TfcSmallDraw(n, x, top, !P.seen);
    else {   // a letter the sheet doesn't have: the overlay's own (bigger) text, on whole units
        if (P.seen) DarkOverlay.SetTextColor(240, 232, 212); else DarkOverlay.SetTextColor(150, 146, 136);
        DarkOverlay.DrawString(n, floor(x + 0.5).tointeger(), floor(top + 0.5).tointeger());
    }
    if (dsz != null) {
        local dx = pos[0] - dsz[0] / 2.0;
        if (dx < 2) dx = 2.0; else if (dx + dsz[0] > cw - 2) dx = (cw - 2 - dsz[0]).tofloat();
        TfcSmallDraw(dtext, dx, top + sz[1] - 2, true);
    }
    if (!("tag" in H.logged)) TfcHudLogOnce("tag", format("name tag drawn (%s, %s) at %.2f,%.2f%s%s", n, (small != null) ? "small letters" : "overlay text",
                                x, top, P.seen ? "" : " behind a wall", (dtext != null) ? ", " + dtext : ""));
    return true;
}

// Each other player's head: their tag goes just above it. One compass, pointing at the nearest of them (user, 2026-12-15).
function TfcDrawMarker()
{
    local H = ::TfcHud, D = ::TfcDeath;
    if (H.marker == "none" || !H.live || ::TfcNet.kitRun || D.dead || Camera.IsRemote()) {
        if ("TFC_TEST" in getroottable()) TfcHudLogOnce("skip" + H.marker + H.live + ::TfcNet.kitRun + D.dead,
            format("no marker: setting %s, live %s, kit %s, dead %s", H.marker, "" + H.live, "" + ::TfcNet.kitRun, "" + D.dead));
        return;
    }
    local cv = TfcCanvas(), cw = cv[0], ch = cv[1], cam = Camera.GetPosition(), now = Engine.SimTime();
    TfcCalibrate();
    local near = null, nearD = 0.0, nearHead = null, nearTagged = false;
    foreach (n, P in ::TfcPeers) {
        if (P.away || P.dead || !Object.Exists(P.av)) continue;
        local head = Object.Position(P.av) + vector(0, 0, 2.5);
        if (now - P.seenAt > 250) {   // is a wall between us? (4 times a second is plenty)
            P.seenAt = now;
            local hit = vector(), obj = object();
            P.seen = Engine.ObjRaycast(cam, head - vector(0, 0, 1.0), hit, obj, 1, 0, ::TfcNet.player, P.av) != 1;
        }
        local dtext = H.dist ? TfcDistText(P, head) : null;
        local tagged = (H.marker != "arrow") && TfcDrawTag(P, head, cw, ch, dtext);
        local d = (head - cam).Length();
        if (near == null || d < nearD) { near = P; nearD = d; nearHead = head; nearTagged = tagged; }
    }
    if (near == null) { if ("TFC_TEST" in getroottable()) TfcHudLogOnce("noav", "no marker: no other player's avatar"); return; }
    // "both": the compass stays put whether or not a name shows; the distance goes with the name when there is one
    if (H.marker != "tag") TfcDrawCompass(near, nearHead, cw, ch, (nearTagged || !H.dist) ? null : TfcDistText(near, nearHead));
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
        foreach (n, P in ::TfcPeers) P.tagFor = null;
    }
    return tier;
}

// The name tag's small letters: intrface/TFC_font<tier>.png, laid out by zz_coop_font.nut (make_hud_art.py) in canvas
// units. The overlay can't size its text (no SetFont in the remaster), so the tag draws letter by letter with
// DrawSubBitmap.
function TfcFontBitmap()
{
    local H = ::TfcHud;
    if (H.released) return -1;
    if (H.fontBm == null) {
        local bm = -1, F = ::TFC_FONT, tier = TfcHudTier();
        try { bm = DarkOverlay.GetBitmap("TFC_font" + tier, "intrface\\"); } catch (e) { TfcQuiet(e, __WHERE__); }
        local w = int_ref(), h = int_ref(), k = 0.0;
        if (bm >= 0) { DarkOverlay.GetBitmapSize(bm, w, h); k = w.tointeger().tofloat() / (F.cols * F.cellW); }
        H.fontBm = bm; H.fontK = k;
        if (!(("font" + tier) in H.logged)) TfcHudLogOnce("font" + tier, format("letter sheet %s: bitmap %d, %dx%d units (%.2f of the layout)", tier, bm, w.tointeger(), h.tointeger(), k));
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
        if (::TfcHud.released) return;   // 0.10.0: between OnEndScript and the next OnBeginScript
        ++::TfcHud.drawn;
        try { TfcDrawMarker(); } catch (e) { TfcErrOnce("hud marker", e); }   // 0.10.0: ERROR lines (shown once)
        try { TfcDrawPanel(); } catch (e) { TfcErrOnce("hud panel", e); }
        if ("TfcTest" in getroottable()) TfcTestDrawHUD();
    }
}

if ("g_TfcHudOverlay" in getroottable()) { try { DarkOverlay.RemoveHandler(::g_TfcHudOverlay); } catch (e) { TfcQuiet(e, __WHERE__); } }
::g_TfcHudOverlay <- TfcHudOverlay();
DarkOverlay.AddHandler(::g_TfcHudOverlay);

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
// 0.10.0: the creature list is made again every 30 s (creatures made during the mission: spawned zombies, a mod's), and
// the proxy keeps at most TFC_BODY_CAP of the ids it gets: more is logged once.
const TFC_BODY_CAP = 128;
function TfcBodyList(plr)
{
    if (!Networking.IsMultiplayer() || TfcMe() != 1) return;
    if (!("aiList" in ::TfcNet) || ::TfcNet.tick % 30 == 0) {
        ::TfcNet.aiList <- [];
        for (local i = 2; i <= ::TFC_MAX_OBJ; i++)
            if (Object.Exists(i) && Object.InheritsFrom(i, "Creature") && !Object.InheritsFrom(i, "Avatar") && i != plr) ::TfcNet.aiList.append(i);
        if (!("bodyList" in ::TfcNet)) ::TfcNet.bodyList <- "-";
    }
    local s = "", n = 0;
    foreach (o in ::TfcNet.aiList) {
        if (!Object.Exists(o)) continue;
        local md = 0; try { md = Property.Get(o, "AI_Mode").tointeger(); } catch (e) { TfcQuiet(e, __WHERE__); }
        if (md == 5) { s += (s == "" ? "" : " ") + o; n++; }
    }
    if (n > TFC_BODY_CAP && !("bodyCapSaid" in ::TfcNet)) {
        ::TfcNet.bodyCapSaid <- true;
        TfcNetLog("ERROR (body list): " + n + " knocked out or dead; the proxy keeps the first " + TFC_BODY_CAP + " still on the client");
    }
    if (s != ::TfcNet.bodyList || ::TfcNet.tick % 10 == 0) {   // and every 10 s for a partner who just joined
        if (s != ::TfcNet.bodyList) TfcNetLog("body: knocked out or dead: " + (s == "" ? "none" : s));
        ::TfcNet.bodyList = s;
        Networking.Broadcast(plr, "TfcBodies", false, s);
    }
}
function TfcBodyUp(P, o)   // host: client P picked our body up
{
    if (!Object.Exists(o) || !Object.InheritsFrom(o, "Creature")) return;   // 0.10.0: a body, nothing else
    if (!Networking.HostedHere(o)) Debug.Command("tfcoop_takeover", o + "");
    TfcNetLog(format("body: player %d holds %d (ours again: %s)", P.num, o, Networking.HostedHere(o) + ""));
}
function TfcBodyPut(P, o, tries)   // host: put client P's body down once their avatar no longer holds it; true = done
{
    if (!Object.Exists(o) || !Object.InheritsFrom(o, "Creature")) return true;   // 0.10.0: a body, nothing else
    local av = P.av, held = false;
    foreach (l in Link.GetAll("Contains", av)) if (sLink(l).dest == o) held = true;
    if (held && tries < 10) return false;   // the client's contents message is on its way
    if (held) Container.Remove(o, av);
    if (!Networking.HostedHere(o)) Debug.Command("tfcoop_takeover", o + "");
    // a test run can act as if there were no room (test=carryd: the failed drop's path)
    local fake = ("TfcTest" in getroottable()) && TfcTestNoRoom();
    if (!fake) Debug.Command("tfcoop_throw", av + " " + o);
    local ok = !fake && Physics.HasPhysics(o);
    // batch D: the body on their shoulders stays up while a put-down is under way (TfcAvCarry); it goes now that the
    // body lies here, or stays for the trip back to their hands
    if (ok) { P.dropHold = 0; if (P.carryObj == o) TfcAvCarryClear(P); }
    else if (P.dropHold == o) P.dropAt = Engine.SimTime();
    if (!ok) Networking.Broadcast(::TfcNet.player, "TfcBodyBack", false, o + " " + P.num);   // "<body> <whose>": only that client takes it back
    TfcNetLog(format("body: player %d's %d %s (%d waits), at %s", P.num, o, ok ? "put down" : "had no room - back to them", tries, Object.Position(o) + ""));
    return true;
}
function TfcBodyBack(o)   // client: no room where we tried to put it down - back in our hands
{
    // 0.10.0: only a body we let go of (it was any object the partner named)
    if (!Object.Exists(o) || !Object.InheritsFrom(o, "Creature") || Link.AnyExist("Contains", 0, o)) return;
    Container.Add(o, ::TfcNet.player);
    TfcNetLog("body: " + o + " back in our hands (no room)");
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

// our outfit and colour as a skin key ("garrett", "garrett_red"); kept for the mission (0.10.0: worked out once).
// skin is an outfit name ("garrett"), colour a colour ("red"); anything else is a settings mistake and gives Garrett.
function TfcLookKey()
{
    local A = ::TfcAv;
    if ("lookKey" in A) return A.lookKey;
    local key = "garrett";
    if ("TFC_SKINS" in getroottable()) {
        local k = (A.colour == "original" || A.colour == "") ? A.skin : A.skin + "_" + A.colour, outfit = false;
        foreach (sk in ::TFC_SKINS) if (sk[0] == A.skin && A.skin.find("_") == null) outfit = true;
        if (!outfit) TfcNetLog("settings: skin \"" + A.skin + "\" is not an outfit (garrett, thief, guard, bafford, mage or hammer) - Garrett it is");
        else {
            key = A.skin;   // a colour this outfit doesn't take: its original colours
            foreach (sk in ::TFC_SKINS) if (sk[0] == k) key = k;
        }
        A.lookKey <- key;   // only once the skins list is in (it is loaded after this file)
    }
    return key;
}

// what our player holds: sword, blackjack, bow (any arrow) or none. 0.10.0: worked out again only when the weapon
// object changes (it ran 4 times a second)
function TfcWeaponKind()
{
    local w = 0, A = ::TfcAv;
    try { w = DarkUI.InvWeapon(); } catch (e) { TfcQuiet(e, __WHERE__); }
    if (!w || !Object.Exists(w)) return "none";
    if (("weapObj" in A) && A.weapObj == w) return A.weapKind;
    local a = w, kind = "bow";
    for (local i = 0; i < 8 && a; i++) {
        local n = Object.GetName(a).tolower();
        if (n.find("blackjack") != null) { kind = "blackjack"; break; }
        if (n.find("sword") != null) { kind = "sword"; break; }
        local up = Object.Archetype(a);
        if (!up || up == a) break;
        a = up;
    }
    A.weapObj <- w; A.weapKind <- kind;
    return kind;
}

// the creature our player carries, or 0. 0.10.0: kept in ::TfcAv.carried, updated by our player's Container events
// (TfcCarriedUpdate) and once a second, not looked up 4 times a second
function TfcCarriedBody(plr)
{
    foreach (l in Link.GetAll("Contains", plr)) {
        local d = sLink(l).dest;
        if (Object.Exists(d) && Object.InheritsFrom(d, "Creature")) return d;
    }
    return 0;
}
function TfcCarriedUpdate(plr) { ::TfcAv.carried <- TfcCarriedBody(plr); }

function TfcAvSend(plr, force)
{
    if (!Networking.IsMultiplayer() || Networking.NumPlayers() < 2) return;
    local A = ::TfcAv, D = ::TfcDeath;
    if (!("carried" in A)) TfcCarriedUpdate(plr);
    local st = TfcLookKey() + " " + TfcWeaponKind() + " " + A.carried;
    if (st == A.sent && !force) return;
    if (st != A.sent) TfcSlog("avatar: we look like " + st);
    A.sent = st;
    // v18: also our life count and whether we are ending the mission for both - the partner's copy puts right a
    // death, respawn or mission end whose own message was lost. 0.10.0: and our VM token (TfcPeerMsgOk).
    Networking.Broadcast(plr, "TfcAvState", false, st + " " + D.life + " " + (D.ending ? 1 : 0) + " " + ::TfcNet.gen);
}

// v18: a player's heartbeat (TfcAvState): what they carry, their life count, ending the mission. Events whose own
// message was lost are put right here; the events themselves stay the fast path.
function TfcHeartbeat(P, carried, life, ending, ep)
{
    local D = ::TfcDeath, av = P.av;
    if (ending && !D.ending && !D.ended) {   // they are failing the mission for everyone and their TfcDead/TfcEndNow got lost
        TfcNetLog("heartbeat: player " + P.num + " is ending the mission");
        D.ending = true;
        TfcSay("The mission is lost.", 4000);
        SetOneShotTimer(::TfcNet.player, "TfcEndFallback", 4.0);
    }
    if (life > P.life) {
        // 0.10.0: the reason as their own TfcDead would give it: "end" when it ends the mission (it said our own mode)
        local how = (ending || TfcDeathMode() == "endMission") ? "end" : D.mode;
        if (life % 2 == 1) SendMessage(::TfcNet.player, "TfcPartnerDead", P.num + " " + how + " " + life + " " + ep);
        else SendMessage(::TfcNet.player, "TfcPartnerAlive", P.num + " heartbeat " + life + " " + ep);
    }
    // host: they say they carry nothing, but their avatar here still holds a body it held: put it down
    if (TfcMe() == 1 && carried == 0 && P.pCarry) {
        local o = P.pCarry;
        P.pCarry = 0;
        local held = false;
        foreach (l in Link.GetAll("Contains", av)) if (sLink(l).dest == o) held = true;
        if (held) {
            TfcNetLog("heartbeat: player " + P.num + " no longer carries " + o + " - putting it down");
            P.dropHold = o; P.dropAt = Engine.SimTime();   // batch D
            try { if (!TfcBodyPut(P, o, 0)) SetOneShotTimer(av, "TfcBodyPut", 0.1, o + " 1 " + ::TfcNet.gen); } catch (e) { TfcNetLog("ERROR (body put, heartbeat): " + e); }
        }
    } else if (TfcMe() == 1 && carried) P.pCarry = carried;
}

function TfcAvApply(P, data)   // player P's "<skin> <weapon> <carried> <life> <ending> <token>"
{
    local p = split(data, " ");
    if (p.len() != 6) return;   // 0.10.0: exactly the current fields
    if (P.away) {
        // v20: they are in this mission after all (the Co-op page loaded it for them after they had gone to the
        // menus, run e1): show them again. A heartbeat still on its way as they left doesn't count (5 s), nor one
        // from a player the engine no longer lists.
        if (P.absent || Engine.SimTime() - P.awayAt < 5000) return;
        TfcShowPeer(P);
    }
    if (("TFC_TEST" in getroottable()) && (::TFC_TEST == "skins" || ::TFC_TEST.find("probe") == 0)) return;   // these tests set the looks themselves
    // 0.10.0 (audit 2.15): they put the bow away or switched while it was drawn: the drawn pose goes
    if (P.weap == "bow" && p[1] != "bow") {
        if (P.holding) { TfcAvTags(P, "off"); P.holding = false; P.stance = false; }
        try { TfcAvHeld(P, "bow", "", 9, ""); } catch (e) { TfcQuiet(e, __WHERE__); }   // the bow put in the hand while drawing
    }
    P.skin = p[0]; P.weap = p[1];
    // 0.10.0 (audit 2.4): what they carry and their lives only from this mission run (TfcPeerMsgOk)
    local carried = p[2].tointeger();
    if (TfcPeerMsgOk(P, p[5])) {
        try { TfcAvCarry(P, carried); } catch (e) { TfcNetLog("ERROR (avatar carry): " + e); }
        try { TfcHeartbeat(P, carried, p[3].tointeger(), p[4].tointeger(), p[5]); } catch (e) { TfcNetLog("ERROR (heartbeat): " + e); }
    }
    // v31: both hands are on the body they carry: no weapon shows (the bow stayed in the left hand, run cb1)
    local key = TfcAvLook(P, TfcSkinRow(p[0]), (p[2] != "0") ? "none" : p[1]);
    if (key != "") TfcSlog("avatar: player " + P.num + " is " + data + ", " + key);
}

// a motion for player P's avatar (the proxy keeps one state per avatar: tfcoop_avtags <avatar> ...)
function TfcAvTags(P, what) { if (P.av) Debug.Command("tfcoop_avtags", P.av + " " + what); }

// v17: how the avatar looks with this skin and weapon. The skin meshes (make_skins.py) have the cloth as replace0
// and, on the sword mesh, the sword as replace1: OTxtRepr0 = the cloth texture (original or a recolour), OTxtRepr1 =
// the sword, or TFC_none (draws nothing) when the hand holds anything else. The blackjack is the game's HD model
// on the right wrist (no offset: run pr4). As in the first-person view, no weapon shows when the hand is empty
// (v19; the hip sword of v17 is gone). Returns what changed, or "".
function TfcAvLook(P, sk, weap)
{
    local av = P.av, bow = weap == "bow", model = bow ? sk[3] : sk[2], tex = bow ? sk[6] : sk[5];
    local key = model + " " + tex + " " + weap;
    if (key == P.applied && av == P.appliedAv) return "";
    Property.SetSimple(av, "ModelName", model);   // always: Property.Get returns the old name for a while after a change
    if (tex != "") Property.SetSimple(av, "OTxtRepr0", tex);
    if (model == sk[2]) Property.SetSimple(av, "OTxtRepr1", (weap == "sword") ? "mesh/txt16/ND-plsword" : "mesh/txt16/TFC_none");
    TfcAvHeld(P, "held", (weap == "blackjack") ? "blacjack" : "", 10, "");                    // right wrist
    // v19: no sword at the hip any more: like the first-person view, a sword shows only when it is in hand (the
    // sheathed model went through the body, and its blade stuck out by the hand - the user took it for a loose sword)
    TfcAvHeld(P, "belt", "", 4, "");
    P.applied = key; P.appliedAv = av;
    return key;
}

// An object on one of player P's avatar's joints (slot "held", "belt" or "bow"), or none. Local only: a networked
// object and its link would be copied to that player, whose copy of their avatar is their own player (see TfcAvCarry).
function TfcAvHeld(P, slot, model, joint, xf)
{
    if (P[slot] && Object.Exists(P[slot])) {
        if (model != "" && Property.Get(P[slot], "ModelName") == model) return;
        Object.Destroy(P[slot]);
    }
    P[slot] = 0;
    if (model == "" || !P.av) return;
    local o = TfcTempMake(Object.Named("Marker"));
    Property.SetSimple(o, "ModelName", model);
    Property.SetSimple(o, "RenderType", 0);
    try { Property.Set(o, "ExtraLight", "Amount (-1..1)", 0.3); Property.Set(o, "ExtraLight", "Additive?", true); } catch (e) { TfcQuiet(e, __WHERE__); }
    local l = Link.Create("CreatureAttachment", P.av, o);
    LinkTools.LinkSetData(l, "Joint", joint);
    if (xf != "") Debug.Command("tfcoop_attachxf", l + " " + xf);
    P[slot] = o;
}

// The game's own sounds for the partner's swings and bow, at their avatar.
function TfcAvSound(av, schema)
{
    local sc = Object.Named(schema);
    if (av && sc) try { Sound.PlaySchemaAtObject(av, sc, av); } catch (e) { TfcQuiet(e, __WHERE__); }
}

// v17: is each other player walking? (their avatar's position, sampled by our player's 0.25 s poll). A held wind-up or
// bow draw replays a standing motion and froze the legs; when they move it is let go and the walk goes on.
// v31: carrying a body, or a bow at rest, the avatar stands and walks with its own motions (the proxy swaps the
// game's stand / walk: tfcoop_avstyle). Only skins whose mesh holds a bow (not the Hammerite's attached one).
function TfcAvStyleTick(P)
{
    local sk = TfcSkinRow(P.skin), st = "off";
    if (P.dead || P.away) st = "off";
    else if (P.carryObj && P.standin) st = "carry";
    else if (P.weap == "bow" && sk[3] != sk[2]) st = "bow";
    if (P.style != st) { Debug.Command("tfcoop_avstyle", P.av + " " + st); P.style = st; }
}

function TfcAvMotionPoll()
{
    foreach (n, P in ::TfcPeers) {
        if (!P.av || !Object.Exists(P.av)) continue;
        try { TfcAvMotionPollOne(P); } catch (e) { TfcErrOnce("avatar motion", e); }
    }
}
function TfcAvMotionPollOne(P)
{
    try { TfcAvStyleTick(P); } catch (e) { TfcErrOnce("avatar style", e); }
    local p = Object.Position(P.av);
    P.moving = (P.lastPos != null) && (p - P.lastPos).Length() > 0.35;   // over ~1.4 ft/s
    P.lastPos = p;
    if (P.moving && P.holding) { TfcAvTags(P, "off"); P.holding = false; }
    if (P.using && (P.moving || Engine.SimTime() - P.useAt > 2500)) TfcAvUse(P, "unpick", 0.0);   // v34
    // v19: like the first-person view: a sword or blackjack in hand is held up, ready (the guards' sword stance),
    // while they stand; walking plays the normal walk. A swing or flinch plays out first (~1.2 s).
    local since = Engine.SimTime() - P.actAt;
    local want = !P.moving && (P.weap == "sword" || P.weap == "blackjack") && !P.holding && !P.carryObj && !P.using && !P.dead && !P.away;
    if (since < 1200) return;
    if (want && !P.stance) { TfcAvTags(P, "hold stand, meleecombat, " + TfcSkinRow(P.skin)[4]); P.stance = true; }
    else if (!want && P.stance) { if (!P.holding) TfcAvTags(P, "off"); P.stance = false; }
}

// What another player carries: a plain creature with the body's model (TFC_BodyStandIn: no AI, so no guard can find it
// and it makes no sound), posed by the proxy (tfcoop_pose; v31: tfccbody, folded at the waist - make_poses.py), then
// attached over the avatar's right shoulder (CreatureAttachment at the abdomen joint, placed by tfcoop_attachxf),
// legs down the front, head down the back. It waits out of sight while the pose blends in (attached ~0.75 s later:
// TfcAvCarryAttach). The avatar holds it with tfcoop_avstyle carry (TfcAvStyleTick).
// the folded body on the abdomen joint: x forward, y left, z up (ft); heading, pitch, bank (run cb1: at y -0.5 it
// went through the carrier's neck)
::TFC_CARRY_XF <- "0 -0.75 1.3 180 0 0";
::TFC_CARRY_POSE <- "tfccbody";   // its pose (make_poses.py)
function TfcAvCarryClear(P)
{
    if (P.carryLink) try { Link.Destroy(P.carryLink); } catch (e) { TfcQuiet(e, __WHERE__); }
    if (P.standin && Object.Exists(P.standin)) Object.Destroy(P.standin);
    P.standin = 0; P.carryLink = 0; P.carryObj = 0; P.carryPending = 0;
}
function TfcAvCarry(P, o)
{
    if (o && o == P.dropHold) P.dropHold = 0;   // back in their hands after a put-down with no room
    // batch D: they let go of it and the host is putting it down: the stand-in stays until that is done (it
    // went at once before, and came back ~0.75 s after a put-down with no room)
    if (!o && P.dropHold && P.dropHold == P.carryObj && Engine.SimTime() - P.dropAt < 3000) return;
    if (o == P.carryObj && (!o || (P.standin && Object.Exists(P.standin)))) return;
    TfcAvCarryClear(P);
    if (!o || !Object.Exists(o)) return;
    // local only from the start: a networked stand-in and its link would be copied to that player, whose copy of
    // their avatar is their own player (run ca4: the client's Garrett got the creature attached and fell out of the world)
    local s = TfcTempMake(Object.Named("TFC_BodyStandIn"));
    local model = Property.Get(o, "ModelName");
    if (model) Property.SetSimple(s, "ModelName", model);
    Object.Teleport(s, Object.Position(P.av) + vector(0, 0, -60.0), vector(0, 0, 0));
    try { Physics.DeregisterModel(s); } catch (e) { TfcQuiet(e, __WHERE__); }
    Debug.Command("tfcoop_pose", s + " " + ::TFC_CARRY_POSE);   // its last frame stays when the motion ends (run cb1)
    P.carryObj = o; P.standin = s; P.carryPending = 3;   // attached by our player's 0.25 s poll after ~0.75 s (proxies get no timers)
    TfcSlog("avatar: player " + P.num + " carries " + o + " (" + model + "), stand-in " + s + " (local only " + Networking.LocalOnly(s) + ")");
}
function TfcAvCarryAttach(P)
{
    P.carryPending = 0;
    if (!P.standin || !Object.Exists(P.standin)) return;
    if (!P.av || !Object.Exists(P.av)) { P.carryPending = 4; return; }   // 0.10.0: no avatar yet: try again in a second (it was never attached)
    local had = Physics.HasPhysics(P.standin);
    try { Physics.DeregisterModel(P.standin); } catch (e) { TfcQuiet(e, __WHERE__); }   // the pose gives the creature its physics back; attached, it would push the avatar
    TfcSlog("avatar: stand-in " + P.standin + " physics " + had + " -> " + Physics.HasPhysics(P.standin));
    local l = Link.Create("CreatureAttachment", P.av, P.standin);
    LinkTools.LinkSetData(l, "Joint", 3);   // abdomen
    Debug.Command("tfcoop_attachxf", l + " " + ::TFC_CARRY_XF);   // v31: over the right shoulder
    P.carryLink = l;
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
    if (TfcWeaponKind() != "bow") {   // put away or switched without loosing
        A.drawing = false;
        Networking.Broadcast(plr, "TfcAvAct", false, "end");   // 0.10.0 (audit 2.15): the partner's copy lets the draw go
        return;
    }
    local up = TfcAimUp();
    if (fabs(up - A.aimSent) < 6.0) return;
    A.aimSent = up;
    Networking.Broadcast(plr, "TfcAvAct", false, format("aim %.0f", up));
}

function TfcAvAction(P, data)   // player P's swing: windup / attack / end (v31: windup and aim carry the bow's pitch)
{
    local w = split(data, " "), up = (w.len() > 1) ? w[1].tofloat() : 0.0;
    data = (w.len() > 0) ? w[0] : "";
    if (data == "pick" || data == "unpick" || data == "reach") { TfcAvUse(P, data, up); return; }   // v34
    if (data == "knob") { if (w.len() == 3) Debug.Command("tfcoop_knob", w[1].tointeger() + " " + w[2].tointeger()); return; }   // v35: their lock knob (0.10.0: two numbers)
    local tags = TfcSkinRow(P.skin)[4], bow = P.weap == "bow";
    if (data == "aim") {
        if (bow && P.holding) {
            local t = TfcAimTag(up);
            if (t != P.aimTag) {
                TfcAvTags(P, "then " + t); P.aimTag = t;
                if ("TFC_TEST" in getroottable()) TfcSlog(format("avatar: player %d aims %.0f deg up -> %s", P.num, up, t));
            }
        }
        return;
    }
    local av = P.av, sk = TfcSkinRow(P.skin);
    if (P.away) return;   // v19
    if (data == "hit") {   // they were hurt: a flinch (not during a wind-up, not when dead)
        if (!P.holding && !P.dead) {
            TfcAvTags(P, "once receivewound, " + tags);
            P.stance = false; P.actAt = Engine.SimTime();   // v19: the ready stance comes back after it
        }
        return;
    }
    if (bow && sk[3] == sk[2]) TfcAvHeld(P, "bow", (data == "windup") ? "bow" : "", 9, "");   // no bow mesh: the bow in the left hand while drawing
    if (data == "windup" && bow) TfcAvSound(av, "bow_begin");
    if (data == "attack") TfcAvSound(av, bow ? "bowtwang_player" : (P.weap == "blackjack") ? "bjack_swing" : ["sword_swing_S", "sword_swing_M", "sword_swing_L"][P.dir % 3]);
    if (data == "windup") {
        if (!P.moving) {   // walking: no stance, the walk goes on
            if (bow) {   // v31
                P.aimTag = TfcAimTag(up); TfcAvTags(P, "seq tfcbdraw|" + P.aimTag);
                if ("TFC_TEST" in getroottable()) TfcSlog(format("avatar: player %d draws, %.0f deg up -> %s", P.num, up, P.aimTag));
            }
            else TfcAvTags(P, "hold stand, meleecombat, " + tags);
            P.holding = true;
        }
    } else if (data == "attack") {
        P.holding = false;
        P.stance = false; P.actAt = Engine.SimTime();   // v19: the swing replaces the ready stance; the poll brings it back
        if (bow) { TfcAvTags(P, "off"); P.act = data; return; }
        local t;
        if (P.weap == "blackjack") t = "meleecombat, attack, specialattack, " + tags;   // overhead
        else { t = "meleecombat, attack, direction " + [0, 5, 6][P.dir % 3] + ", " + tags; P.dir++; }
        TfcAvTags(P, "once " + t);
    } else if (data == "end") {
        if (P.act == "windup" && P.holding) { TfcAvTags(P, "off"); P.stance = false; }   // wound up, never swung
        P.holding = false;
    }
    P.act = data;
}

// v30: another player's avatar faces the ladder or rope it climbs, wherever they look. The engine turns the avatar
// to their view; the proxy (tfcoop_climbto <avatar> x y) turns it to that point instead while they are in climbing
// mode. Here: the nearest climbable (archetype "climbable": ladders, ropes, vines) to each other player's avatar, within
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
        C.scanAt = (o >= ::TFC_MAX_OBJ) ? 1 : o + 1;
        local at = C.list.find(o), is = Object.Exists(o) && Object.InheritsFrom(o, arch);
        if (is && at == null) C.list.append(o);
        else if (!is && at != null) C.list.remove(at);
    }
    local rope = Object.Named("Rope"), pole = Object.Named("ParticlePole");   // v36 (review): looked up, as "climbable" is
    foreach (num, P in ::TfcPeers) {
        local s = "-";
        if (!P.away && P.av && Object.Exists(P.av)) {
            local p = Object.Position(P.av), best = 3.5, found = 0, bx = 0.0, by = 0.0;
            foreach (o in C.list) {
                if (!Object.Exists(o)) continue;
                local q = Object.Position(o), d = sqrt((q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y));
                if (d < best) { best = d; found = o; bx = q.x; by = q.y; }
            }
            if (found) s = format("%.2f %.2f", bx, by) + (((rope && Object.InheritsFrom(found, rope)) || (pole && Object.InheritsFrom(found, pole))) ? " rope" : "");
        }
        if (s != P.climbSent) {
            P.climbSent = s; Debug.Command("tfcoop_climbto", P.av + " " + s);
            if (("TFC_TEST" in getroottable()) && ::TFC_TEST.find("climb") == 0) TfcSlog("climb: player " + P.num + "'s avatar faces " + s);
        }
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
::TfcUse <- { mine = null, sentAt = -100000 };   // (each player's last reach: their record)

function TfcUseDz(o, who)
{
    try { return Object.Position(o).z - Object.Position(who).z; } catch (e) { TfcQuiet(e, __WHERE__); return 0.0; }
}

function TfcUseSay(s) { if ("TFC_TEST" in getroottable()) TfcSlog("use: " + s); }

// a frob message on o (kind: "world" = FrobWorldBegin, "toolb" / "toole" = FrobToolBegin / FrobToolEnd)
function TfcUseMsg(o, kind)
{
    if (!Networking.IsMultiplayer() || Networking.NumPlayers() < 2 || !::TfcNet.player) return;
    local m = message(), f = 0, tool = 0;
    try { f = m.Frobber; tool = m.SrcObjId; } catch (e) { TfcQuiet(e, __WHERE__); return; }
    local ours = f == ::TfcNet.player, P = null;
    if (!ours && f && Object.Exists(f) && Object.InheritsFrom(f, "Avatar")) P = TfcPeerOf(f);
    TfcUseSay(format("%s on %d by %d (%s), tool %d", kind, o, f, ours ? "our player" : (P != null) ? "player " + P.num + "'s avatar" : "other", tool));
    if (!ours && P == null) return;
    local pick = kind != "world" && tool && Object.Exists(tool) && Property.Possessed(tool, "PickSrc");
    if (kind == "toole" || pick) return;   // picking is told by the lock's knob (TfcUsePicking)
    local act = format("reach %.2f", TfcUseDz(o, f));
    if (!ours) { TfcAvAction(P, act); return; }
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

function TfcAvUse(P, kind, dz)   // player P picks a lock / stopped / reaches for something
{
    local now = Engine.SimTime();
    if (kind == "unpick") {   // v36 (review): before the checks below, or a player killed at a lock kept picking
        if (!P.using) return;
        TfcAvTags(P, "off");
        P.using = false; P.actAt = now;
        TfcUseSay("player " + P.num + " stopped picking");
        return;
    }
    if (P.away || P.dead || P.carryObj) return;
    local low = dz < ::TFC_USE_LOW;
    if (kind == "pick") {
        local t = low ? "tfcpickl" : "tfcpick";
        P.useAt = now;
        if (!P.using || P.useTag != t) {
            TfcAvTags(P, "hold " + t);
            P.using = true; P.useTag = t; P.stance = false;
            TfcUseSay(format("player %d picks a lock (dz %.2f): %s", P.num, dz, t));
        }
        return;
    }
    if (P.using || P.holding || now - P.reachAt < 1500) return;
    P.reachAt = now;
    local t = low ? "tfcreachl" : "tfcreach";
    TfcAvTags(P, "once " + t);
    P.stance = false; P.actAt = now;   // the ready stance comes back after it
    TfcUseSay(format("player %d reaches (dz %.2f): %s", P.num, dz, t));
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
        ::TfcHud.released = false;   // 0.10.0: the HUD may fetch its pictures again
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
        if (Networking.IsMultiplayer() || TfcQ("tp_coop_kit")) SetOneShotTimer("TfcNetStart", 0.05, ::TfcNet.gen);
    }

    // 0.10.0 (audit 2.3): the timer chains below carry this VM's token (::TfcNet.gen); one from a save has another
    function OurChain() { return message().data == ::TfcNet.gen; }

    function OnTimer()
    {
        local n = message().name;
        if (n == "TfcBodyLetGo") { try { TfcBodyLetGo(self); } catch (e) { TfcNetLog("ERROR (body let go): " + e); } return; }
        if (n == "TfcUnclaim") { try { TfcClaimUnlock(message().data); } catch (e) { TfcNetLog("ERROR (claim): can't unlock: " + e); } return; }   // v18
        if (n == "TfcNetStart") {
            if (!OurChain() || ("started" in ::TfcNet)) return;   // 0.10.0: once per VM
            ::TfcNet.started <- true;
            if ("TfcTest" in getroottable()) try { TfcTestPrintRelay(); } catch (e) { TfcQuiet(e, __WHERE__); }   // v18 tests
            if (TfcQ("tp_coop_kit") == 1) {   // the client's shop run: nothing else to do in this mission
                ::TfcNet.kitRun = true;
                TfcSlog("kit: shop run - listing the gear once it settles");
                SetOneShotTimer("TfcKitTake", 0.1, ::TfcNet.gen);
                return;
            }
            try { TfcClaimRestore(); } catch (e) { TfcNetLog("ERROR (claim restore): " + e); }   // 0.10.0: locks a save took along
            try { TfcTeamCheckLoaded(); } catch (e) { TfcNetLog("ERROR (team check): " + e); }   // co-op team holds a save took along
            try { TfcTempSweep(); } catch (e) { TfcNetLog("ERROR (temp sweep): " + e); }   // v20: before anything new is made
            SetOneShotTimer("TfcKitPut", 0.05, ::TfcNet.gen);   // after a shop run (client): our own gear
            ::TfcDeath.start = Object.Position(self); ::TfcDeath.startH = Object.Facing(self).z;
            if ("TfcTest" in getroottable()) TfcTestMissionStart();   // die_* tests: their death setting
            if (!::TfcNet.marked) TfcMarkWorld();
            SetOneShotTimer("TfcNetWatch", 1.0, ::TfcNet.gen);
            SetOneShotTimer("TfcLidPoll", 0.25, ::TfcNet.gen);
        } else if (n == "TfcTrack") {
            if (!OurChain()) return;
            local more = false;
            try { more = TfcTrackTick(self); } catch (e) { TfcNetLog("ERROR (track): " + e); }
            if (more) SetOneShotTimer("TfcTrack", 0.1, ::TfcNet.gen); else ::TfcNet.trackRunning = false;
        } else if (n == "TfcKitTake") {
            if (!OurChain()) return;
            local done = true;
            try { done = TfcKitTake(self); } catch (e) { TfcSlog("kit: listing failed " + e); Debug.Command("tfcoop_kit", ""); }
            if (!done) SetOneShotTimer("TfcKitTake", 0.1, ::TfcNet.gen);
        } else if (n == "TfcKitPut") {
            if (!OurChain()) return;
            // the proxy puts our own values back the moment gameplay starts, then sets tp_coop_kit 2 (up to ~1.3 s)
            if (TfcQ("tp_coop_kit") != 2) {
                if (++::TfcNet.kitTries < 26) SetOneShotTimer("TfcKitPut", 0.05, ::TfcNet.gen);
                return;
            }
            Quest.Set("tp_coop_kit", 0, eQuestDataType.kQuestDataCampaign);
            try { TfcKitPut(self); } catch (e) { TfcNetLog("ERROR (kit): putting the gear back failed: " + e); }
        } else if (n == "TfcLidPoll") {
            if (!OurChain()) return;
            try { TfcPollLids(); } catch (e) { TfcNetLog("ERROR (lid poll): " + e); }
            try { TfcClimbFaceTick(); } catch (e) { TfcNetLog("ERROR (climb face): " + e); }   // v30
            try { TfcSyncPoll(); } catch (e) { TfcNetLog("ERROR (sync poll): " + e); }   // 0.4.1
            // 0.10.0: these four run 4 times a second: a failure is an ERROR line once per place, with or without tp_debug.txt
            try { TfcAvSend(self, false); } catch (e) { TfcErrOnce("avatar state", e); }
            try { TfcAvMotionPoll(); } catch (e) { TfcErrOnce("avatar motion", e); }
            try { TfcAimPoll(self); } catch (e) { TfcErrOnce("bow aim", e); }   // v31
            try { TfcUsePoll(self); } catch (e) { TfcErrOnce("use poll", e); }   // v34
            try { TfcKoSource(); } catch (e) { TfcErrOnce("knockout stand-in", e); }   // v18: each knockout stand-in keeps close to its player (0.10.0: here only)
            foreach (num, P in ::TfcPeers) if (P.carryPending > 0 && --P.carryPending == 0) try { TfcAvCarryAttach(P); } catch (e) { TfcNetLog("ERROR (avatar carry attach): " + e); }
            SetOneShotTimer("TfcLidPoll", 0.25, ::TfcNet.gen);
        } else if (n == "TfcNetWatch") {
            if (!OurChain()) return;
            ::TfcNet.tick++;
            if (("TFC_TEST" in getroottable()) && ::TfcNet.tick % 5 == 0) TfcSlog("script tick " + ::TfcNet.tick + ", players " + Networking.NumPlayers());
            // 0.10.0: how long this mission has been in sync (TfcPeerMsgOk), and players coming (back) into it
            local inSync = TfcQ("tp_coop_sync") == 1;
            ::TfcNet.syncTicks <- inSync ? ((("syncTicks" in ::TfcNet) ? ::TfcNet.syncTicks : 0) + 1) : 0;
            try { TfcPeerScan(); } catch (e) { TfcNetLog("ERROR (players): " + e); }   // 4-player phase 1
            try { TfcBodyList(self); } catch (e) { TfcNetLog("ERROR (body list): " + e); }
            try { TfcLinkPoll(self); } catch (e) { TfcNetLog("ERROR (link poll): " + e); }
            try { TfcWaitOver(); } catch (e) { TfcQuiet(e, __WHERE__); }
            if (!("spread" in ::TfcNet)) try { TfcSpread(self); } catch (e) { TfcNetLog("ERROR (spread): " + e); }
            if (::TfcNet.tick % 3 == 1) try { TfcMeleeReport(self); } catch (e) { TfcQuiet(e, __WHERE__); }   // v16
            local here = TfcPeersHere(), live = inSync && here.len() > 0, arrived = false;   // v19: not those who left
            foreach (P in here) if (inSync && !P.live) { P.live = true; arrived = true; }
            if (arrived) {   // 0.10.0 (audit 2.18): a player is (back) in: the host's doors and locks
                try { TfcSyncPushAll(); } catch (e) { TfcNetLog("ERROR (sync push): " + e); }
                // once more 5 s later: a client takes only keys it has listed itself (TfcMarkWorld), and a slow
                // client may not have listed them yet the first time
                ::TfcNet.pushAgain <- ::TfcNet.tick + 5;
                try { TfcTeamCheckLoaded(); } catch (e) { TfcNetLog("ERROR (team check): " + e); }   // their avatar, if not known at the start
            } else if (live && ("pushAgain" in ::TfcNet) && ::TfcNet.tick >= ::TfcNet.pushAgain) {
                delete ::TfcNet.pushAgain;
                try { TfcSyncPushAll(); } catch (e) { TfcNetLog("ERROR (sync push): " + e); }
            }
            if (!live && ("pushAgain" in ::TfcNet)) delete ::TfcNet.pushAgain;   // gone again: the next arrival pushes anew
            ::TfcHud.live = live;
            foreach (P in here) if (P.hudName == "" || ::TfcNet.tick % 10 == 0) P.hudName = TfcPeerName(P);   // the name tags' names
            try { TfcHudSecond(); } catch (e) { TfcNetLog("ERROR (hud sizes): " + e); }   // 0.10.0
            try { TfcLootReport(self); } catch (e) { TfcNetLog("ERROR (loot report): " + e); }
            try { TfcLootMirror(self); } catch (e) { TfcNetLog("ERROR (loot goals): " + e); }
            if (::TfcNet.tick % 5 == 2) try { TfcGearReport(self); } catch (e) { TfcNetLog("ERROR (gear report): " + e); }
            try { TfcCarriedUpdate(self); } catch (e) { TfcErrOnce("carried body", e); }   // 0.10.0: the cached carried body, once a second too
            try { TfcAvSend(self, true); } catch (e) { TfcErrOnce("avatar heartbeat", e); }   // v17 late joiners / v18 heartbeat (life, carried body): every second
            try { TfcPruneShots(); } catch (e) { TfcNetLog("ERROR (shot prune): " + e); }   // v19
            local D = ::TfcDeath;
            foreach (P in here) if (!P.dead && Object.Exists(P.av)) { P.trail.append(Object.Position(P.av)); if (P.trail.len() > 12) P.trail.remove(0); }
            // dead and watching someone who died or left: the nearest one still alive
            // (review: also when the one we watched left: the watch view stopped and nothing started it again)
            if (D.dead && !D.ending && !D.ended && (D.watchNum || (D.wasWatching && !D.cam))) {
                local W = TfcPeerNum(D.watchNum);
                if (W == null || W.away || W.dead) try { TfcWatchNext(self); } catch (e) { TfcNetLog("ERROR (death watch): " + e); }
            }
            // the configured rule (0.10.0: D.mode no longer turns into endMission while the partner is away)
            if (TfcMe() == 1 && Networking.NumPlayers() >= 2 && (::TfcNet.tick == 3 || ::TfcNet.tick % 20 == 0))
                Networking.Broadcast(self, "TfcCfg", false, format("%s %f %s", D.mode, D.delay, D.at));
            try { TfcDetectWatch(); } catch (e) { TfcQuiet(e, __WHERE__); }   // v16 polish
            if ("TfcTest" in getroottable()) try { TfcTestTick(self); } catch (e) { TfcNetLog("ERROR (test tick): " + e); }   // test runs: the driven test's steps
            SetOneShotTimer("TfcNetWatch", 1.0, ::TfcNet.gen);
        } else if (n == "TfcDeathWatch") {   // after the fall: see again and follow the other player
            local D = ::TfcDeath;
            if (!D.dead || D.ending) return;
            Debug.Command("tfcoop_unfade");
            if (!D.cam) {
                local W = TfcPeerNearest(Camera.GetPosition(), true);   // the nearest player still alive
                try { TfcWatchPeer(self, W); } catch (e) { TfcNetLog("ERROR (death watch): " + e); }
                TfcSay((TfcDeathMode() == "respawn") ? format("You are dead. You'll be back in %d seconds.", D.delay.tointeger())
                                                     : "You are dead. You can watch " + ((W != null) ? TfcPeerMid(W) : TfcOthersMid()) + ".", 5000);
            }
        } else if (n == "TfcLook") {   // dead players watch through our eyes: send our camera pitch
            if (!OurChain()) return;
            if (!::TfcDeath.watchers.len()) { ::TfcDeath.lookOn = false; return; }
            try { Networking.Broadcast(self, "TfcLook", false, format("%.1f", Camera.GetFacing().y)); } catch (e) { TfcQuiet(e, __WHERE__); }
            SetOneShotTimer("TfcLook", 0.1, ::TfcNet.gen);
        } else if (n == "TfcRespawn") {
            if (::TfcDeath.dead && !::TfcDeath.ending && !::TfcDeath.ended) TfcRespawn(self);   // v19: not after the mission ended
        } else if (n == "TfcEndBoth") {   // the mission is lost for everyone: tell the other machines, then end ours
            if (!::TfcDeath.ending || ::TfcDeath.ended) return;   // 0.10.0: a timer from a save, or already over
            Networking.Broadcast(self, "TfcEndNow", false, ::TfcNet.gen);
            TfcEndMissionNow("ending the mission for everyone");
        } else if (n == "TfcEndFallback") {   // the other machine never said it ended: end ours anyway
            if (::TfcDeath.ending) TfcEndMissionNow("no word from the other player, ending the mission");
        } else if ("TfcTest" in getroottable()) TfcTestTimer(self, n);   // the tests' timers (walks, kills, mission ends)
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
        local mode = TfcDeathMode(), allDead = !TfcPeerAliveAny();   // 0.10.0: endMission while alone, else the configured rule
        // user, 2026-12-15: with "endMission" one player's death fails the mission for everyone; with "watch" or
        // "respawn" only the last one alive dying does
        if (mode == "endMission" || allDead) {
            // the mission fails for everyone. We end it ourselves 3 s from now (the fall plays first) and tell the
            // other machines the moment we do: whoever leaves the mission first makes the others pause
            // (network pause), so all must leave together.
            TfcNetLog("death: dead (" + mode + (allDead ? ", nobody else alive" : "") + "), mission fails");
            Debug.Command("tfcoop_hold_death", "1");
            Networking.Broadcast(self, "TfcDead", false, ((allDead && mode != "endMission") ? "all " : "end ") + D.life + " " + ::TfcNet.gen);
            D.ending = true;
            SetOneShotTimer("TfcEndBoth", 3.0);
            return;
        }
        Debug.Command("tfcoop_hold_death", "1");
        TfcDownTeam(self, true, "we died");
        Networking.Broadcast(self, "TfcDead", false, mode + " " + D.life + " " + ::TfcNet.gen);
        TfcNetLog("death: dead (" + mode + ")" + ((mode == "respawn") ? format(", back in %.0f s at %s", D.delay, D.at) : ""));
        SetOneShotTimer("TfcDeathWatch", 2.5);
        SetOneShotTimer("TfcDeathWatch", 4.5);   // again, in case the death fade started late
        if (mode == "respawn") SetOneShotTimer("TfcRespawn", D.delay);
    }

    // from another player's avatar (TfcAvatar): they died / came back. Data "<player number> <how> <life> <token>"
    // (0.10.0: all of them required; a message without a life count is refused, and one from an earlier mission run there
    // is ignored)
    function OnTfcPartnerDead()
    {
        local D = ::TfcDeath, p = split(message().data + "", " ");
        if (p.len() != 4 || ["end", "all", "watch", "respawn"].find(p[1]) == null) return;
        local P = TfcPeerNum(p[0].tointeger()), how = p[1], life = p[2].tointeger();
        if (P == null || life % 2 != 1 || !TfcPeerMsgOk(P, p[3])) return;   // dead = an odd life count
        // v18: older than what the heartbeat told us; the same death again counts only to end the mission for everyone
        if (life < P.life || (life == P.life && how != "end" && how != "all")) return;
        P.life = life;
        if (P.dead && how != "end" && how != "all") return;   // already known (heartbeat first)
        P.dead = true;
        TfcNetLog("death: player " + P.num + " died (" + how + ")");
        TfcDownTeam(P.av, true, "player " + P.num + " died");
        local name = TfcPeerName(P), all = (TfcPeersHere().len() <= 1) ? "You have both been killed." : "You have all been killed.";   // review 2: players still here
        // v18: everyone died within the messages' trips (each saw another alive when it died): in watch mode nobody
        // would be left to end the mission. Every machine sees this and ends it (TfcEndMissionNow runs once).
        if (D.dead && !D.ending && D.mode == "watch" && how == "watch" && !TfcPeerAliveAny()) {
            TfcSay(all + " The mission is lost.", 4000);
            D.ending = true;
            SetOneShotTimer("TfcEndBoth", 3.0);
            return;
        }
        if (how == "end" || how == "all") {
            // they end the mission for everyone in 3 s and send TfcEndNow as they do (OnTfcPartnerEndNow)
            TfcSay((how == "end") ? name + " has been killed. The mission is lost." : all + " The mission is lost.", 4000);
            D.ending = true;
            SetOneShotTimer("TfcEndFallback", 8.0);
        } else {
            TfcSay((how == "respawn") ? format("%s has been killed. They'll be back in %d seconds.", name, D.delay.tointeger())
                                      : name + " has been killed.", 4000);
            if (D.dead && D.watchNum == P.num) try { TfcWatchNext(self); } catch (e) { TfcNetLog("ERROR (death watch): " + e); }   // we watched them
        }
        if ("TfcTest" in getroottable()) TfcTestPartnerDied();
    }

    function OnTfcPartnerEndNow()   // data: "<player number> <their token>" (0.10.0: not one from an earlier mission run)
    {
        local p = split(message().data + "", " ");
        if (p.len() != 2 || !TfcPeerMsgOk(TfcPeerNum(p[0].tointeger()), p[1])) return;
        TfcEndMissionNow("player " + p[0] + " ended the mission");
    }

    function OnTfcPartnerLookReq()   // data: "<player number> <1|0> <whom they watch>"
    {
        local p = split(message().data + "", " ");
        if (p.len() != 3 || p[2].tointeger() != TfcMyNum()) return;   // they watch someone else
        local num = p[0].tointeger(), W = ::TfcDeath.watchers;
        if (p[1] == "1") {
            if (!::TfcDeath.lookOn) { ::TfcDeath.lookOn = true; SetOneShotTimer("TfcLook", 0.1, ::TfcNet.gen); }   // review 2: never two chains
            W[num] <- true;
        } else if (num in W) delete W[num];
    }

    function OnTfcPartnerAlive()   // data "<player number> <how> <life> <token>"
    {
        local p = split(message().data + "", " ");
        if (p.len() != 4) return;
        local P = TfcPeerNum(p[0].tointeger()), life = p[2].tointeger();
        if (P == null || life % 2 != 0 || !TfcPeerMsgOk(P, p[3])) return;   // alive = an even life count
        if (life <= P.life) return;   // 0.10.0 (audit 2.16): stale - an older "alive" never revives a later death
        P.life = life;
        if (!P.dead) return;
        P.dead = false;
        TfcNetLog("death: player " + P.num + " is back (" + message().data + ")");
        TfcDownTeam(P.av, false, "player " + P.num + " is back");
        TfcSay(TfcPeerName(P) + " is back.", 3000);
    }

    // something entered (or merged into) Garrett's inventory: log exactly what it was
    function OnContainer()
    {
        local m = message(), o = m.containee;
        if (::TfcNet.kitRun) return;
        TfcNetLog("pickup: event " + m.event + " " + TfcDescribe(o) + " name " + Object.GetName(o));
        if ((m.event == 2 || m.event == 3) && Object.InheritsFrom(o, "Creature")) {
            try { TfcCarriedUpdate(self); } catch (e) { TfcQuiet(e, __WHERE__); }   // 0.10.0: the body we carry, for TfcAvSend
            try { if (TfcBodyEvent(self, m.event, o)) SetOneShotTimer("TfcBodyLetGo", 0.05); } catch (e) { TfcNetLog("ERROR (body): " + e); }
        }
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
        SetOneShotTimer("TfcTrack", 0.1, ::TfcNet.gen);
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
// starts using this object (see TfcClaimFrom)
class TfcFrobClaim extends SqRootScript
{
    function OurFrob()
    {
        if (!Networking.IsMultiplayer() || Networking.NumPlayers() < 2 || !::TfcNet.player) return false;
        local f = 0;
        try { f = message().Frobber; } catch (e) { TfcQuiet(e, __WHERE__); return false; }
        return f == ::TfcNet.player;
    }
    function OnFrobToolBegin() { TfcUseMsg(self, "toolb"); }   // v34
    function OnFrobWorldBegin()
    {
        TfcUseMsg(self, "world");   // v34
        if (!OurFrob()) return;
        ::TfcClaims.pressed[self] <- Engine.SimTime();   // 0.10.0: when, so it can expire
        try { Networking.Broadcast(::TfcNet.player, "TfcClaim", false, self + ""); } catch (e) { TfcQuiet(e, __WHERE__); }
    }
    function OnFrobWorldEnd()
    {
        if ("TfcTest" in getroottable()) TfcTestFrobEnd(self);
        if (OurFrob() && (self in ::TfcClaims.pressed)) delete ::TfcClaims.pressed[self];   // 0.10.0: only our own button up
    }
}

// v34: levers, buttons and locked things without a frob claim (metaproperty TFC_UseWatch, TfcMarkUse)
class TfcUseWatch extends SqRootScript
{
    function OnFrobWorldBegin() { TfcUseMsg(self, "world"); }
    function OnFrobToolBegin() { TfcUseMsg(self, "toolb"); }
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
        local q = split(message().data + "", " ");
        if (q.len() < 3 || !IsDataSet("tfcPollGen") || q[0].tointeger() != GetData("tfcPollGen")) return;   // superseded
        local n = q[1].tointeger(), tag = q[2];
        if (n > 400) return;   // about 20 s without flying: not a shot
        // 0.10.0 (audit 2.13): a world item marked Hosted (TfcMarkWorld) is never relayed: its chain ends here (it polled
        // 20 times a second for 20 s doing nothing, every hosted arrow and mine after every load). A shot fired from a
        // carried stack is a new object with its own scripts (OnBeginScript / MadePhysical start its chain).
        if (Object.HasMetaProperty(self, "TFC_NetHosted")) return;
        if (Link.AnyExist("Contains", 0, self)) return;   // carried: wait for MadePhysical
        {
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
    // 4-player phase 1: whose avatar this is (the sender of every message that arrives here), and whether that is the host
    function Peer() { return TfcPeerOf(self); }
    function FromHost() { local P = TfcPeerOf(self); return P != null && P.num == 1; }
    // a death message for our player's script, with the sender's player number first
    function Relay(name) { local P = Peer(); if (P != null) SendMessage(::TfcNet.player, name, P.num + " " + message().data); }

    // the client's log lines (its own darkscript.log is lost when two copies share one PC)
    function OnTfcLog() { print("[COOP][remote] " + message().data); }
    // (the tests' own messages, TfcAim, TfcKoAt and the rest: a test install adds an OnMessage here, tests/zz_coop_tests.nut)
    function OnTfcAvState()   // v17
    {
        local P = Peer();
        if (P != null) try { ::TfcAvApply(P, message().data + ""); } catch (e) { TfcNetLog("ERROR (avatar state): " + e); }
    }
    function OnTfcAvAct() { local P = Peer(); if (P != null) try { ::TfcAvAction(P, message().data + ""); } catch (e) { TfcNetLog("ERROR (avatar action): " + e); } }
    // host: a body a client put down, waiting for their avatar to let go of it (data "<obj> <tries> <token>"; 0.10.0: a
    // timer from a save, with another VM's token, stops)
    function OnTimer()
    {
        if (message().name != "TfcBodyPut") return;
        local p = split(message().data + "", " "), P = Peer();
        if (p.len() != 3 || p[2] != ::TfcNet.gen || P == null) return;
        local o = p[0].tointeger(), n = p[1].tointeger();
        try { if (!::TfcBodyPut(P, o, n)) SetOneShotTimer("TfcBodyPut", 0.1, o + " " + (n + 1) + " " + ::TfcNet.gen); } catch (e) { TfcNetLog("ERROR (body put): " + e); }
    }
    function OnContainer()   // this player's avatar let go of a body: our copy falls again (client)
    {
        local m = message();
        if (m.event == 3 && TfcMe() != 1 && Object.InheritsFrom(m.containee, "Creature")) Debug.Command("tfcoop_bodyfall", m.containee + "");
    }
    function OnTfcBodies() { if (TfcMe() != 1 && FromHost()) Debug.Command("tfcoop_bodies", message().data + ""); }   // client, from the host
    function OnTfcBodyUp()   // host: a client picked a body up (the other clients hear it too and leave it)
    {
        local P = Peer();
        if (TfcMe() == 1 && P != null) try { ::TfcBodyUp(P, message().data.tointeger()); } catch (e) { TfcNetLog("ERROR (body up): " + e); }
    }
    function OnTfcBodyDrop()   // host: a client let go of a body
    {
        local P = Peer();
        if (TfcMe() != 1 || P == null) return;
        local o = message().data.tointeger();
        P.dropHold = o; P.dropAt = Engine.SimTime();   // batch D: the stand-in stays for now
        if (P.pCarry == o) P.pCarry = 0;   // v18: the heartbeat needn't
        try { if (!::TfcBodyPut(P, o, 0)) SetOneShotTimer("TfcBodyPut", 0.1, o + " 1 " + ::TfcNet.gen); } catch (e) { TfcNetLog("ERROR (body drop): " + e); }
    }
    function OnTfcBodyBack()   // client: the host had no room for the body we let go of ("<body> <player number>")
    {
        if (TfcMe() == 1 || !FromHost()) return;
        local p = split(message().data + "", " ");
        if (p.len() != 2 || p[1].tointeger() != TfcMyNum()) return;   // another client's
        try { ::TfcBodyBack(p[0].tointeger()); } catch (e) { TfcNetLog("ERROR (body back): " + e); }
    }
    function OnTfcShotTaken() { local P = Peer(); if (P != null) try { ::TfcShotTakenThere(P, message().data); } catch (e) { TfcNetLog("ERROR (shot taken): " + e); } }   // batch D
    // a footlocker lid moved / another player fired an arrow: copy it here
    function OnTfcLid() { try { ::TfcApplyLid(message().data); } catch (e) { TfcNetLog("ERROR (lid apply): " + e); } }
    function OnTfcClaim() { local P = Peer(); if (P != null) try { ::TfcClaimFrom(P, message().data.tointeger()); } catch (e) { TfcNetLog("ERROR (claim): " + e); } }   // v18
    function OnTfcSyncReq() { if (TfcMe() == 1) try { ::TfcSyncFromClient(message().data); } catch (e) { TfcNetLog("ERROR (sync request): " + e); } }   // 0.4.1
    function OnTfcSyncAt() { if (TfcMe() != 1 && FromHost()) try { ::TfcSyncFromHost(message().data); } catch (e) { TfcNetLog("ERROR (sync): " + e); } }
    function OnTfcShot() { local P = Peer(); if (P != null) try { ::TfcSpawnShot(message().data, P); } catch (e) { TfcNetLog("ERROR (shot spawn): " + e); } }
    function OnTfcShotRest() { local P = Peer(); if (P != null) try { ::TfcShotRest(P, message().data); } catch (e) { TfcNetLog("ERROR (shot rest): " + e); } }
    // co-op death: this player died / came back / ended the mission; watch view; the host's settings
    function OnTfcDead() { Relay("TfcPartnerDead"); }
    function OnTfcAlive() { Relay("TfcPartnerAlive"); }
    function OnTfcEndNow() { Relay("TfcPartnerEndNow"); }   // data: their token
    function OnTfcLookReq() { Relay("TfcPartnerLookReq"); }   // data: "<1|0> <whom they watch>"
    function OnTfcLook() { local P = Peer(); if (P != null) ::TfcApplyLook(P, message().data); }
    function OnTfcCfg() { if (FromHost()) try { ::TfcDeathFromHost(message().data); } catch (e) { TfcNetLog("ERROR (settings from host): " + e); } }
}
