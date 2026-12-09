// Co-op probe (test only; copied into res\ by coop_run.ps1 and removed afterwards).
// Every second, prints to darkscript.log and shows on screen:
// the local player, every other object descended from "Avatar" (the net_avatar archetype) and any
// object created since the probe started, with archetype, position and model.

::CP <- { tag = null, started = false, hi = 0, tick = 0 };
::CP_QUIET <- true;   // play sessions: no probe text on screen except a short line per door/loot change

function CPWrite(s)
{
    // scripts can't write files in this build, so print to darkscript.log (host side) and keep the
    // latest line for the on-screen summary (the client's log is lost: both copies share one log)
    print("[COOP] " + (::CP.tag == null ? "?" : ::CP.tag) + " " + s);
    ::CP.last <- s;
}

function CPArch(o)
{
    local a = Object.Archetype(o);
    return a ? Object.GetName(a) : "?";
}

function CPModel(o)
{
    local m = Property.Get(o, "ModelName");
    return (typeof m == "string") ? m : "-";
}

// Puppet test: the engine maps "player N's Garrett" to "Default Avatar N" on the other machine, but its
// own position heartbeats don't move the avatar. So each Garrett broadcasts its position 5 times a
// second (Networking.Broadcast to its own object = to its proxy avatar elsewhere), and the avatar
// script teleports itself there.
::CP.sent <- 0; ::CP.got <- 0; ::CP.gotA <- 0; ::CP.gotB <- 0; ::CP.chan <- 0;

// Move the avatar of the sending player. data = "x y z heading playerNum"
function CPApply(d, route)
{
    local p = split(d.tostring(), " ");
    if (p.len() < 5) return;
    local from = p[4].tointeger();
    if (from == Networking.MyPlayerNum()) return;          // our own echo
    local av = Networking.PlayerNumToObj(from);
    if (!av) return;
    Object.Teleport(av, vector(p[0].tofloat(), p[1].tofloat(), p[2].tofloat()), vector(0, 0, p[3].tofloat()));
    if (route == "A") ::CP.gotA++; else ::CP.gotB++;
    local n = ::CP.gotA + ::CP.gotB;
    if (n <= 3 || n % 25 == 0) print("[COOP] route " + route + ": avatar " + av + " of player " + from + " moved to " + d);
}

// Route B: a concrete mission object with the same id on both copies (same save) gets this script.
class ZZCoopChannel extends SqRootScript
{
    function OnTfcPos() { CPApply(message().data, "B"); }
}

// log each distinct message name an object receives (once per object and name)
::CP.seen <- {};
function CPSeen(obj, who, m)
{
    local k = obj + ":" + m.message;
    if (k in ::CP.seen) return;
    ::CP.seen[k] <- true;
    local d = ""; try { d = " data " + m.data; } catch (e) {}
    print("[COOP] " + who + " " + obj + " got message '" + m.message + "'" + d);
    ::CP.lastMsg <- who + " got " + m.message;
}

class ZZAvatarPuppet extends SqRootScript
{
    function OnMessage() { CPSeen(self, "avatar", message()); }
    // the client's probe sends its log lines here (its own darkscript.log is lost); the host prints them
    function OnTfcLog() { print("[COOP][remote] " + message().data); }
    // the other player fired an arrow: fire a local copy with the same flight (zz_coop_net.nut)
    function OnTfcLid() { try { ::TfcApplyLid(message().data); } catch (e) { print("[COOP] lid apply error " + e); } }
    function OnTfcShot() { try { ::TfcSpawnShot(message().data); } catch (e) { print("[COOP] shot spawn error " + e); } }
    // co-op death (zz_coop_net.nut): the other player died / came back; the host's death settings
    function OnTfcDead() { SendMessage(::TfcNet.player, "TfcPartnerDead", message().data); }
    function OnTfcAlive() { SendMessage(::TfcNet.player, "TfcPartnerAlive", message().data); }
    function OnTfcEndNow() { SendMessage(::TfcNet.player, "TfcPartnerEndNow", message().data); }
    function OnTfcLookReq() { SendMessage(::TfcNet.player, "TfcPartnerLookReq", message().data); }
    function OnTfcLook() { ::TfcApplyLook(message().data); }
    function OnTfcCfg() { try { ::TfcDeathFromHost(message().data); } catch (e) { print("[COOP] settings from host error " + e); } }

    function OnTfcPos()
    {
        local d = message().data;
        local p = split(d.tostring(), " ");
        if (p.len() < 4) return;
        Object.Teleport(self, vector(p[0].tofloat(), p[1].tofloat(), p[2].tofloat()), vector(0, 0, p[3].tofloat()));
        ::CP.got++;
        if (::CP.got <= 3 || ::CP.got % 25 == 0) print("[COOP] puppet " + self + " moved to " + d + " (#" + ::CP.got + ")");
    }
}

// The lowest-id concrete object without scripts of its own (identical on both copies: same save).
function CPPickChannel()
{
    for (local i = 2; i < 3000; i++) {
        if (!Object.Exists(i) || Property.Possessed(i, "Scripts") || Object.InheritsFrom(i, "Avatar")) continue;
        if (Object.InheritsFrom(i, "Creature") || Object.InheritsFrom(i, "Projectile")) continue;
        Property.Add(i, "Scripts");
        Property.Set(i, "Scripts", "Script 0", "ZZCoopChannel");
        print("[COOP] channel object " + i + " (" + CPArch(i) + ") got the channel script");
        return i;
    }
    return -1;
}

class ZZCoopProbe extends SqRootScript
{
    function OnTfcPos() { CPApply(message().data, "A"); }   // route A: arrives at the other side's Garrett
    function OnMessage() { CPSeen(self, "garrett", message()); }

    function OnBeginScript()
    {
        if (::CP.started) return;
        ::CP.started = true;
        if (::CP.tag == null) {
            ::CP.tag = "";
        }
        SetOneShotTimer("CPTick", 1.0);
        SetOneShotTimer("CPSend", 0.2);
    }

    function OnTimer()
    {
        if (message().name == "CPSend") {
            if (!("CP_PUPPET" in getroottable())) return;   // native ghost avatar now; define ::CP_PUPPET for the old script puppet
            try {
                if (Networking.IsMultiplayer()) {
                    local p = Object.Position(self), f = Object.Facing(self);
                    local d = format("%f %f %f %f %d", p.x, p.y, p.z, f.z, Networking.MyPlayerNum());
                    ::CP.ret <- Networking.Broadcast(self, "TfcPos", false, d);   // 0 = refused (local only / proxy)
                    if (::CP.ret) ::CP.accepted <- (("accepted" in ::CP) ? ::CP.accepted : 0) + 1;
                    ::CP.sent++;
                    if (::CP.sent == 1) print("[COOP] first position broadcast sent (channel object " + ::CP.chan + ")");
                }
            } catch (e) { if (::CP.sent < 3) print("[COOP] broadcast ERROR " + e); ::CP.sent++; }
            SetOneShotTimer("CPSend", 0.2);
            return;
        }
        if (message().name != "CPTick") return;
        try { Tick(); } catch (e) { CPWrite("ERROR " + e); }
        SetOneShotTimer("CPTick", 1.0);
    }

    function Tick()
    {
        local me = self;
        ::CP.tick++;
        if (::CP.tick == 1) {
            local hi = 0;
            for (local i = 1; i < 12000; i++) if (Object.Exists(i)) hi = i;
            ::CP.hi = hi;
            CPWrite("start: player " + me + " (" + CPArch(me) + ", avatar child " + Object.InheritsFrom(me, "Avatar") +
                    ") at " + Object.Position(me) + "; highest object id " + hi);
        }
        local line = "t" + ::CP.tick + " me " + Object.Position(me);
        local others = 0;
        for (local i = 1; i < 12000; i++) {
            if (i == me || !Object.Exists(i)) continue;
            local isAv = Object.InheritsFrom(i, "Avatar");
            if (isAv || i > ::CP.hi) {
                others++;
                if (others <= 12)
                    line += " | " + i + " " + CPArch(i) + (isAv ? " AVATAR" : " new") + " at " + Object.Position(i) + " model " + CPModel(i);
            }
        }
        line += " | others " + others;
        // what the Networking service says about players
        local net = "";
        try {
            net = "net: players " + Networking.NumPlayers() + " me#" + Networking.MyPlayerNum();
            for (local n = 1; n <= 4; n++) {
                local o = Networking.PlayerNumToObj(n);
                if (o) net += " | #" + n + "=" + o + " " + CPArch(o) + " at " + Object.Position(o);
            }
        } catch (e) { net = "net: ERROR " + e; }
        // network status of the player object and of the other player's avatar
        try {
            local other = (Networking.MyPlayerNum() == 1) ? 2 : 1;
            local av = Networking.PlayerNumToObj(other);
            net += "\ndiag: bcast ret " + (("ret" in ::CP) ? ::CP.ret : "-") + " accepted " + (("accepted" in ::CP) ? ::CP.accepted : 0) +
                   " | me LocalOnly " + Networking.LocalOnly(me) + " IsProxy " + Networking.IsProxy(me) + " HostedHere " + Networking.HostedHere(me) + " Owner " + Networking.Owner(me) +
                   " | avatar " + av + (av ? (" LocalOnly " + Networking.LocalOnly(av) + " IsProxy " + Networking.IsProxy(av) + " Owner " + Networking.Owner(av)) : "") +
                   " | NetworkCategory me " + Property.Get(me, "NetworkCategory") + (av ? " av " + Property.Get(av, "NetworkCategory") : "");
        } catch (e) { net += "\ndiag: ERROR " + e; }
        line += " || " + net;
        CPWrite(line);
        // native avatar check: where am I, where is the other player's avatar, is it a creature with physics
        try {
            local other = (Networking.MyPlayerNum() == 1) ? 2 : 1, av = Networking.PlayerNumToObj(other);
            local mp = Object.Position(me);
            local s = format("AV %s t%d me %.1f %.1f %.1f h%d hp %s vis %s", (other == 2) ? "host" : "client", ::CP.tick, mp.x, mp.y, mp.z, Object.Facing(me).z.tointeger(),
                             Property.Get(me, "HitPoints") + "", Property.Get(me, "AI_Visibility", "Level") + "/" + Property.Get(me, "AI_Visibility", "Light rating"));
            if (av && Object.Exists(av)) s += " | avatar vis " + Property.Get(av, "AI_Visibility", "Level") + "/" + Property.Get(av, "AI_Visibility", "Light rating");
            if (av && Object.Exists(av)) {
                local ap = Object.Position(av);
                s += format(" | avatar %d at %.1f %.1f %.1f h%d creature %s physics %s model %s", av, ap.x, ap.y, ap.z, Object.Facing(av).z.tointeger(),
                            Property.Possessed(av, "Creature") ? Property.Get(av, "Creature") + "" : "no", Physics.HasPhysics(av) ? "yes" : "no", CPModel(av));
            } else s += " | no avatar";
            print("[COOP] " + s);
            if (other == 1 && ::CP.tick % 2 == 0) Networking.Broadcast(me, "TfcLog", false, s);
        } catch (e) { print("[COOP] AV error " + e); }
        // ownership of the nearest doors, loot and AI (computed once, a few seconds after synch)
        if (::CP.tick == 15 || ::CP.tick == 22) {
            local own = "own:";
            foreach (kind in ["Door", "IsLoot", "Creature"]) {
                local best = [], pp = Object.Position(me);
                for (local i = 2; i < 6000; i++) {
                    if (!Object.Exists(i) || !Object.InheritsFrom(i, kind) || Object.InheritsFrom(i, "Avatar")) continue;
                    best.append([(Object.Position(i) - pp).Length(), i]);
                }
                best.sort(@(a, b) a[0] <=> b[0]);
                for (local k = 0; k < best.len() && k < 2; k++) {
                    local o = best[k][1];
                    own += " " + kind + " " + o + " owner " + Networking.Owner(o) + " proxy " + Networking.IsProxy(o) +
                           " hostedHere " + Networking.HostedHere(o) + " localOnly " + Networking.LocalOnly(o) + ";";
                }
            }
            ::CP.own <- own;
            print("[COOP] " + own);
        }
        // on-screen summary (shown for 1.2 s, refreshed every second)
        local shown = "COOP probe: others " + others + "  me " + Object.Position(me) + "  sent " + ::CP.sent + " got avatar " + ::CP.got + " A " + ::CP.gotA + "  last msg: " + (("lastMsg" in ::CP) ? ::CP.lastMsg : "-") + "\n" + net;
        local k = 0;
        for (local i = 1; i < 12000 && k < 3; i++) {
            if (i == me || !Object.Exists(i)) continue;
            if (Object.InheritsFrom(i, "Avatar") || i > ::CP.hi) { k++; shown += "\n" + i + " " + CPArch(i) + " at " + Object.Position(i) + " model " + CPModel(i); }
        }
        if ("own" in ::CP) shown += "\n" + ::CP.own;
        // animation check: put the client's Garrett on guard 252's patrol route (Quick Save mission),
        // on a spot the guard itself walked through, looking down the route (heading 270 = -y)
        // From tick 22 the client follows guard 252: every second Garrett goes to where the guard was a
        // second ago (open floor by definition) and faces the guard, so the guard stays in view.
        local follow = ("CP_FOLLOW" in getroottable()) && ::CP.tick >= 22 && Networking.MyPlayerNum() == 2 && Object.Exists(252);   // define ::CP_FOLLOW to enable
        if (follow) {
            local gp = Object.Position(252);
            if ("prev252" in ::CP) {
                Object.Teleport(me, ::CP.prev252, vector(0, 0, Object.Facing(252).z));   // guards face where they walk
            }
            ::CP.prev252 <- gp;
        }
        // AI sync check: the 6 lowest-id creatures (same ids on both copies), position every second
        if (!("ais" in ::CP)) {
            ::CP.ais <- [];
            for (local i = 2; i < 6000 && ::CP.ais.len() < 6; i++)
                if (Object.Exists(i) && Object.InheritsFrom(i, "Creature") && !Object.InheritsFrom(i, "Avatar")) ::CP.ais.append(i);
        }
        local ai = "AI:";
        foreach (o in ::CP.ais) {
            if (!Object.Exists(o)) { ai += " " + o + " gone;"; continue; }
            local p = Object.Position(o), f = Object.Facing(o);
            ai += format(" %d %.1f %.1f h%d%s;", o, p.x, p.y, f.z.tointeger(), Networking.IsProxy(o) ? "p" : "");
        }
        shown = ai + "\n" + shown;   // first, so the on-screen length limit never cuts it
        // play test: watch every door and every loot object; log each change. The client also sends its
        // lines to the host (OnTfcLog on the avatar), so both sides end up in the host's darkscript.log.
        local mine = Networking.MyPlayerNum();
        if (!("watch" in ::CP)) {
            ::CP.watch <- {};
            for (local i = 2; i < 6000; i++) {
                if (!Object.Exists(i) || Object.InheritsFrom(i, "Avatar")) continue;
                if (Object.InheritsFrom(i, "Door")) ::CP.watch[i] <- "";
                else if (Object.InheritsFrom(i, "IsLoot")) ::CP.watch[i] <- "";
            }
            print("[COOP] watching " + ::CP.watch.len() + " doors and loot objects");
        }
        local who = (mine == 1) ? "host" : "client";
        foreach (o, last in ::CP.watch) {
            local st;
            if (!Object.Exists(o)) st = "gone";
            else if (Object.InheritsFrom(o, "Door")) st = "door state " + Door.GetDoorState(o);
            else {
                local lk = Link.GetOne("Contains", 0, o);
                st = "loot in " + (lk ? sLink(lk).source : 0);
            }
            if (st != last) {
                if (last != "") {
                    local line = format("%s t%d: %d %s -> %s", who, ::CP.tick, o, last, st);
                    print("[COOP] " + line);
                    ::CP.lastChange <- line;
                    if (mine != 1) try { Networking.Broadcast(self, "TfcLog", false, line); } catch (e) {}
                }
                ::CP.watch[o] <- st;
            }
        }
        if ("lastChange" in ::CP) shown = "last change: " + ::CP.lastChange + "\n" + shown;
        if ("CP_DLTEST" in getroottable()) try {   // scripted actions (run g8); define ::CP_DLTEST to enable
            if (::CP.tick == 24 && mine == 1) { Door.OpenDoor(1379); print("[COOP] host opens door 1379"); }
            if (::CP.tick == 30 && mine == 1) { Container.Add(885, me); print("[COOP] host takes loot 885"); }
            if (::CP.tick == 36 && mine == 2) { Door.OpenDoor(1072); print("[COOP] client opens door 1072"); }
            if (::CP.tick == 42 && mine == 2) { Container.Add(610, me); print("[COOP] client takes loot 610"); }
        } catch (e) { print("[COOP] DL action error " + e); }
        local dl = "DL t" + ::CP.tick + ":";
        foreach (d in [1379, 1072]) dl += format(" door %d st %d%s;", d, Object.Exists(d) ? Door.GetDoorState(d) : -1, Networking.IsProxy(d) ? "p" : "");
        foreach (l in [885, 610]) {
            if (!Object.Exists(l)) { dl += " loot " + l + " gone;"; continue; }
            local p = Object.Position(l);
            dl += format(" loot %d held %d at %.1f %.1f %.1f%s;", l, Link.AnyExist("Contains", 0, l) ? 1 : 0, p.x, p.y, p.z, Networking.IsProxy(l) ? "p" : "");
        }
        shown = dl + "\n" + shown;
        print("[COOP] " + dl);
        if ("CP_QUIET" in getroottable()) {   // play sessions: only a short line when something changes
            if ("lastChange" in ::CP && ::CP.lastChange != (("shownChange" in ::CP) ? ::CP.shownChange : "")) {
                DarkUI.TextMessage(::CP.lastChange, 0, 3000);
                ::CP.shownChange <- ::CP.lastChange;
            }
            return;
        }
        if (follow) shown = "following guard 252 at " + Object.Position(252);   // keep the view clear
        print("[COOP] t" + ::CP.tick + " " + ai);
        DarkUI.TextMessage(shown, 0, 1200);
    }
}
