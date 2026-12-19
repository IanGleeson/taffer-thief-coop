// coop_ping.c: an example plugin of Taffer's Engine that talks to the other players' copies of itself through Taffer's
// Co-op (tfcoop_api.h). Every 5 seconds in a co-op game it sends "ping <n>" to everyone else; each copy answers a ping with
// "pong <n>" to the player who sent it. Both are written to its log (coop_ping_<process id>.log in Saved Games), which is
// how Taffer's Co-op's tests check that messages arrive and go where they are sent.
//
// Build (x64 Native Tools prompt), from this folder:
//   cl /nologo /O2 /W3 /LD /I ..\..\engine /I ..\.. coop_ping.c /Fe:coop_ping.dll /link /NOLOGO
// Install: coop_ping.dll in <game>\tfengine\plugins on every player's PC (or let co-op send it from a friend's game).
#include <windows.h>
#include <stdio.h>
#include <string.h>
#include "tfe_api.h"
#include "tfcoop_api.h"

static const TfeApi *api;
static TfePlugin *me;
static const TfcoopApi *co;

// a message on our channel (the game's main thread, during a mission)
static void OnMessage(const char *channel, int from, const void *data, unsigned len, void *user)
{
    (void)user;
    char text[64];
    unsigned n = len < sizeof text - 1 ? len : (unsigned)sizeof text - 1;
    memcpy(text, data, n); text[n] = 0;
    api->Log(me, NULL, 0, "got \"%s\" on %s from player %d", text, channel, from);
    int seq;
    if (sscanf_s(text, "ping %d", &seq) == 1) {   // answer the sender only
        char pong[32]; int k = _snprintf_s(pong, sizeof pong, _TRUNCATE, "pong %d", seq);
        if (!co->Send(me, "coop_ping.msg", from, pong, (unsigned)k)) api->Log(me, NULL, 0, "ERROR the pong to player %d didn't go", from);
    }
}

static DWORD WINAPI Pinger(LPVOID unused)
{
    (void)unused;
    for (int seq = 1;; ) {
        Sleep(5000);
        if (co->Session() == TFCOOP_NONE) continue;
        TfcoopPlayer pl[TFCOOP_PLAYERS_MAX];
        int n = co->Players(pl, TFCOOP_PLAYERS_MAX);
        if (n < 2) continue;
        char ping[32]; int k = _snprintf_s(ping, sizeof ping, _TRUNCATE, "ping %d", seq);
        if (co->Send(me, "coop_ping.msg", 0, ping, (unsigned)k)) { api->Log(me, NULL, 0, "sent \"%s\" to everyone (%d players)", ping, n); seq++; }
    }
}

static void OnLoaded(int event, void *data, void *user)
{
    (void)event; (void)data; (void)user;
    co = (const TfcoopApi *)api->Find("tfcoop");
    if (!co || co->version < TFCOOP_API_VERSION) { api->Log(me, NULL, 0, "Taffer's Co-op isn't running - nothing to do"); co = NULL; return; }
    co->Listen(me, "coop_ping.msg", OnMessage, NULL);
    CloseHandle(CreateThread(NULL, 0, Pinger, NULL, 0, NULL));
    api->Log(me, NULL, 0, "listening on coop_ping.msg");
}

TFE_PLUGIN_EXPORT int TfePluginLoad(const TfeApi *a, TfePlugin *self)
{
    if (a->version < TFE_API_VERSION) return 0;
    api = a; me = self;
    api->SetInfo(me, "Co-op ping (example)", "1.0.0");
    api->SetCoop(me, TFE_COOP_MATCH);   // every player needs it (the default, said here to show it)
    api->LogFile(me, "coop_ping", 1);
    api->On(me, TFE_EV_LOADED, OnLoaded, NULL);
    return 1;
}
