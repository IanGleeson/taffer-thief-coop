// tfcoop_api.h: Taffer's Co-op's interface for other plugins of Taffer's Engine (co-op 0.23.0, engine 1.10.0 or later).
//
// A plugin reaches it through the engine, once every plugin has loaded (TFE_EV_LOADED or later):
//
//     #include "tfe_api.h"
//     #include "tfcoop_api.h"
//     const TfcoopApi *co = (const TfcoopApi *)api->Find("tfcoop");   // NULL: co-op isn't running in this game
//     if (co && co->version >= TFCOOP_API_VERSION) co->Listen(me, "mymod.door", OnDoor, NULL);
//
// What it gives:
//  - Session: whether this game is in a co-op game, and as what.
//  - Players: everyone past the handshake, the host first, with the game's player numbers (the host is 1).
//  - Send / Listen: messages of the plugin's own between the players' copies of it, on a channel named by the plugin.
//    Co-op carries them over its own connection. A client's message goes through the host to the players it is for.
//
// Rules
//  - Channels: letters, digits, _ - . (at most 32). Start them with your plugin's name ("mymod.door") so two plugins never
//    share one.
//  - Send may be called from any thread. It copies the data (at most TFCOOP_MSG_MAX bytes) and returns at once; 1 = on its
//    way, 0 = not (no co-op game, the channel name or size isn't usable, or too many messages are waiting).
//  - Listen's function runs on the game's main thread, once per frame for each message that came, during a mission (the
//    game loop is where co-op runs). Messages that come between missions wait for the next one; leaving the co-op game
//    drops any still waiting.
//  - A plugin that every player must have says so with api->SetCoop(self, TFE_COOP_MATCH) (the default): co-op then lets
//    nobody in without the same build. A plugin that is each player's own (looks, controls) says TFE_COOP_LOCAL.
#ifndef TFCOOP_API_H
#define TFCOOP_API_H

#ifdef __cplusplus
extern "C" {
#endif

#define TFCOOP_API_VERSION 1
#define TFCOOP_MSG_MAX 60000          // bytes in one message
#define TFCOOP_PLAYERS_MAX 4

enum { TFCOOP_NONE = 0, TFCOOP_HOST = 1, TFCOOP_CLIENT = 2 };   // Session()

typedef struct TfcoopPlayer {
    int number;      // the game's player number (the host 1, the others 2 and up); the address for Send
    int seat;        // the colour seat co-op gave the player (1 the host, 2-4 the others)
    int me;          // 1 for this copy's own player
    char name[64];   // the name the player shows in co-op
} TfcoopPlayer;

// One message on a channel the plugin listens to: from = the sender's player number. data is only valid during the call.
typedef void (*TfcoopRecvFn)(const char *channel, int from, const void *data, unsigned len, void *user);

typedef struct TfePlugin TfePlugin;   // (tfe_api.h)
typedef struct TfcoopApi {
    unsigned size;      // sizeof(TfcoopApi) in this co-op
    unsigned version;   // TFCOOP_API_VERSION
    // TFCOOP_NONE, TFCOOP_HOST (hosting, whether or not anyone has joined yet) or TFCOOP_CLIENT (joined, past the handshake)
    int (*Session)(void);
    // Up to max players into out, the host first; returns how many (0 outside a co-op game)
    int (*Players)(TfcoopPlayer *out, int max);
    // A message to the player with that number, or to everyone else (to 0)
    int (*Send)(TfePlugin *self, const char *channel, int to, const void *data, unsigned len);
    // fn for every message on that channel from here on (several plugins may listen to one channel). 1 = in.
    int (*Listen)(TfePlugin *self, const char *channel, TfcoopRecvFn fn, void *user);
} TfcoopApi;

#ifdef __cplusplus
}
#endif
#endif
