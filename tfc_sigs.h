// tfc_sigs.h - written by sigs/make_sigs.py: do not edit. Patterns made from Thief1Remastered.exe 6B10AA78,
// checked against 6B1C7F6F (hints = the addresses in that build, tried first).
// kind 0: code, address = match + off. kind 1: data, address = match + end + disp32 at match + dispOff (+ addend);
// kind 2: data read image-base-relative ([reg+reg*4+disp32]), address = disp32 at match + dispOff (+ addend);
// pat2 (when present) is a second reference that has to agree. at/at2 = where the pattern starts and hint =
// the address, both in the checked build: tried first, the code is scanned only when they do not match.

enum {
    SIG_RVA_LIMIT_BYTE,
    SIG_RVA_LIMIT_CHECK,
    SIG_RVA_REMOTE_INGAME,
    SIG_RVA_LOCAL_INGAME,
    SIG_RVA_PAUSE_FEATURE,
    SIG_RVA_SYNCHING,
    SIG_RVA_PLAYER_OBJ,
    SIG_RVA_SYNCH_DONE,
    SIG_RVA_GAMEMODE_OK,
    SIG_RVA_NETMAN_PTR,
    SIG_RVA_GHOST_FRAME_MS,
    SIG_RVA_FN_STARTSYNCH,
    SIG_RVA_FN_PAUSECHECK,
    SIG_RVA_HOOK,
    SIG_RVA_HOOK_ZERO,
    SIG_RVA_HOOK_NONZERO,
    SIG_RVA_FN_SLOTPATH,
    SIG_RVA_FN_OPENSAVE,
    SIG_RVA_FN_SAVEGAME,
    SIG_RVA_FN_LOADSAVE,
    SIG_RVA_FN_FLUSHPLAYER,
    SIG_RVA_AIMANAGER,
    SIG_RVA_OBJNET,
    SIG_RVA_FN_GHOSTLOCAL,
    SIG_RVA_FN_GHOSTREMOTE,
    SIG_RVA_FN_GHOSTLOOP,
    SIG_RVA_PLAYER_MODE_PTR,
    SIG_RVA_SIM_TIME_MS,
    SIG_RVA_CONV_START,
    SIG_RVA_NET_ACTIVE,
    SIG_RVA_LOOP_SITE,
    SIG_RVA_LOOP_RESUME,
    SIG_RVA_END_MISSION,
    SIG_RVA_FN_SETPLAYERMODE,
    SIG_RVA_CMD_SETS,
    SIG_RVA_CMD_TABLE,
    SIG_RVA_CMD_COUNTS,
    SIG_RVA_SERVICE_MGR,
    SIG_RVA_IID_QUESTDATA,
    SIG_RVA_PHYS_MODELS,
    SIG_RVA_FN_HASHLOOKUP,
    SIG_RVA_NETMSG_QUESSET,
    SIG_RVA_NETMSG_QUESCREATE,
    SIG_RVA_FN_QUESSET,
    SIG_RVA_FN_QUESCREATE,
    SIG_RVA_LOADOUT_START,
    SIG_RVA_LOADOUT_FRONT,
    SIG_RVA_LOADOUT_CART,
    SIG_RVA_LOADOUT_COUNT,
    SIG_RVA_LOADOUT_DIRTY,
    SIG_RVA_FN_LOADOUT_CLEAR,
    SIG_RVA_FN_LOADOUT_LIST,
    SIG_RVA_IID_OBJSYS,
    SIG_RVA_IID_CONTAINSYS,
    SIG_RVA_KEX_CONSOLE_FN,
    SIG_RVA_KEX_ARGS_PTR,
    SIG_RVA_ACH_UNLOCK,
    SIG_RVA_ACH_PROGRESS,
    SIG_RVA_ACH_INCSTAT,
    SIG_RVA_ACH_SETSTAT,
    SIG_RVA_ACH_REQUEST,
    SIG_RVA_GHOST_TAGS,
    SIG_RVA_CREATURE_ATTACH_REL,
    SIG_RVA_CREATURE_MGR,
    SIG_RVA_NEW_COORD,
    SIG_RVA_CREATURE_MODE,
    SIG_RVA_GHOST_PLAY,
    SIG_RVA_PICKUP_GATE,
    SIG_RVA_PHYS_SITE,
    SIG_RVA_PHYS_ALT,
    SIG_RVA_PHYS_RESUME,
    SIG_RVA_KEX_ASSERT,
    SIG_RVA_LOCAL_CHECK,
    SIG_RVA_NONET_CTOR,
    SIG_RVA_NONET_INIT,
    SIG_RVA_MEDIA_DEFAULT,
    SIG_RVA_JOIN_WAITFLAG,
    SIG_RVA_AI_HANDOFF,
    SIG_RVA_RESEND_LOAD,
    SIG_RVA_RESEND_LIMIT,
    SIG_RVA_AI_GHOSTVEL,
    SIG_RVA_AI_GHOSTVEL_TAIL,
    SIG_RVA_AI_HB_GAP,
    SIG_RVA_AI_RATE_LOAD,
    SIG_RVA_STEER_HALF,
    SIG_RVA_STEER_RESUME,
    SIG_RVA_GHOST_RECV,
    SIG_RVA_GHOST_RECV_BODY,
    SIG_RVA_GHOST_REMOTE_HASH,
    SIG_RVA_ACK_COMPARE,
    SIG_RVA_VERIFYMSG,
    SIG_RVA_ZIP_LOAD,
    SIG_RVA_RML_LOADTEX,
    SIG_RVA_FX_DISPATCH,
    SIG_RVA_DMG_FILTER,
    SIG_RVA_DMG_NETRECV,
    SIG_RVA_DMG_FROMNET,
    SIG_RVA_KO_REACTION,
    SIG_RVA_DMG_EVENT,
    SIG_RVA_CULPRIT_ROOT,
    SIG_RVA_STAT_ADD,
    SIG_RVA_IS_AI,
    SIG_RVA_AIFLAGS_PROP,
    SIG_RVA_ACTREACT_SRV,
    SIG_RVA_NETWORKING_SRV,
    SIG_RVA_ON_GROUND,
    SIG_RVA_STAT_GET,
    SIG_RVA_ACH_SRV_OBJ,
    SIG_RVA_ACH_MAIN,
    SIG_RVA_THROW_OBJ,
    SIG_RVA_DROP_FORCE,
    SIG_RVA_FROB_SEND,
    SIG_RVA_DROP_ITEM,
    SIG_RVA_SNEAK_FILTER,
    SIG_RVA_AWARE_PROP,
    SIG_RVA_SNEAK_BONUS,
    SIG_M05_RVA_ESCAPE_WIN,
    SIG_RVA_IS_HOSTILE,
    SIG_RVA_TEAM_CMP,
    SIG_RVA_TEAM_PROP,
    SIG_RVA_SESSION,
    SIG_RVA_GHOST_LOCAL_HASH,
    SIG_RVA_LAN_STR,
    SIG_RVA_FLOAT_0P2,
    SIG_RVA_MOTION_SET,
    SIG_RVA_MOTION_DB,
    SIG_RVA_TAG_TYPE,
    SIG_RVA_MP_REGISTER,
    SIG_RVA_MP_USED,
    SIG_RVA_MP_CAP,
    SIG_RVA_INTARRAY_SIZE,
    SIG_RVA_MOTSET_SETUP,
    SIG_RVA_MOTSET_BUILDMAP,
    SIG_RVA_LOCK_KNOB,
    SIG_COUNT
};

typedef struct { const char *name; unsigned char mod, kind; int off; const char *pat;
                 int dispOff, end, addend; const char *pat2; int dispOff2, end2; unsigned at, at2, hint; } TfcSig;

static const TfcSig g_sigDefs[SIG_COUNT] = {
    { "RVA_LIMIT_BYTE", 0, 1, 0, "0F B6 0D ?? ?? ?? ?? 3B C1 7C 3F 48 8B 0D ?? ?? ?? ??", 3, 7, 0, 0, 0, 0, 0x169543u, 0, 0x14AD844u },
    { "RVA_LIMIT_CHECK", 0, 0, 0, "0F B6 0D ?? ?? ?? ?? 3B C1 7C 3F 48 8B 0D ?? ?? ?? ??", 0, 0, 0, 0, 0, 0, 0x169543u, 0, 0x169543u },
    { "RVA_REMOTE_INGAME", 0, 1, 0, "44 8B 05 ?? ?? ?? ?? 83 3D ?? ?? ?? ?? 00 0F 84 ?? ?? ?? ??", 3, 7, 0, "FF 05 ?? ?? ?? ?? E9 ?? ?? ?? ?? FF 0D ?? ?? ?? ??", 2, 6, 0x4B532Au, 0x4B549Du, 0xF725B98u },
    { "RVA_LOCAL_INGAME", 0, 1, 0, "8B 15 ?? ?? ?? ?? 44 8B 05 ?? ?? ?? ?? 83 3D ?? ?? ?? ?? 00", 2, 6, 0, "FF 0D ?? ?? ?? ?? E8 ?? ?? ?? ?? 48 8B 0D ?? ?? ?? ??", 2, 6, 0x4B5324u, 0x4B562Cu, 0xF725B9Cu },
    { "RVA_PAUSE_FEATURE", 0, 1, 0, "83 3D ?? ?? ?? ?? 00 0F 84 ?? ?? ?? ?? 41 8D 0C 10", 2, 7, 0, "83 3D ?? ?? ?? ?? 00 0F 85 ?? ?? ?? ?? C7 05 ?? ?? ?? ?? 01 00 00 00", 2, 7, 0x4B5331u, 0x4B5504u, 0xF725B74u },
    { "RVA_SYNCHING", 0, 1, 0, "83 3D ?? ?? ?? ?? 00 0F 84 ?? ?? ?? ?? 48 8B 9F E0 02 00 00", 2, 7, 0, "89 35 ?? ?? ?? ?? 89 35 ?? ?? ?? ?? 40 88 35 ?? ?? ?? ??", 2, 6, 0x4AD2BCu, 0x4AD889u, 0xF725AC0u },
    { "RVA_PLAYER_OBJ", 0, 1, 0, "8B 15 ?? ?? ?? ?? 85 D2 0F 84 ?? ?? ?? ?? 49 63 87 DC 09 00 00", 2, 6, 0, "44 8B 25 ?? ?? ?? ?? EB 10 49 8B 45 00 49 8B CD", 3, 7, 0x45768u, 0x47240u, 0xF721CF8u },
    { "RVA_SYNCH_DONE", 0, 1, 0, "83 3D ?? ?? ?? ?? 00 0F 84 ?? ?? ?? ?? 83 3D ?? ?? ?? ?? 00 0F 84 ?? ?? ?? ?? 83 B9 80 03 00 00 00", 15, 20, 0, "89 1D ?? ?? ?? ?? 39 9F 44 02 00 00 76 26 8B CB", 2, 6, 0x4AA745u, 0x4ACD15u, 0xF725AC8u },
    { "RVA_GAMEMODE_OK", 0, 1, 0, "83 3D ?? ?? ?? ?? 00 74 1A 85 C9 74 0B FF 05 ?? ?? ?? ??", 2, 7, 0, "89 05 ?? ?? ?? ?? C7 05 ?? ?? ?? ?? 01 00 00 00 C3", 2, 6, 0x4B5490u, 0x4B5884u, 0xF725B70u },
    { "RVA_NETMAN_PTR", 0, 1, 0, "48 8B 0D ?? ?? ?? ?? 45 33 C0 33 D2 48 8B 01 48 83 C4 28 48 FF 60 78", 3, 7, 0, "48 8B 0D ?? ?? ?? ?? 48 8B 01 48 83 C4 28 48 FF A0 78 01 00 00", 3, 7, 0x33790Au, 0x33796Au, 0xF725AD0u },
    { "RVA_GHOST_FRAME_MS", 0, 1, 0, "8B 1D ?? ?? ?? ?? 48 85 C9 74 75 48 8B 01 48 8D 54 24 30", 2, 6, 0, "8B 05 ?? ?? ?? ?? 85 C0 0F 84 ?? ?? ?? ?? 66 0F 6E C0 0F 5B C0 0F 5A C8 F2 0F 5E 0D ?? ?? ?? ?? 66 0F 5A F1 8B 0D ?? ?? ?? ?? 85 C9 0F 84 ?? ?? ?? ?? 48 8B 3D ?? ?? ?? ?? 48 8B C7 48 83 38 00 75 0C FF C3 48 83 C0 08 3B D9 72 F0 EB 65", 2, 6, 0x3F3C4u, 0x190185u, 0x19DE0C4u },
    { "RVA_FN_STARTSYNCH", 0, 0, 0, "48 89 5C 24 10 57 48 83 EC 20 8B 1D ?? ?? ?? ??", 0, 0, 0, 0, 0, 0, 0x4AFFB0u, 0, 0x4AFFB0u },
    { "RVA_FN_PAUSECHECK", 0, 0, 0, "48 89 5C 24 08 57 48 83 EC 20 48 8B 0D ?? ?? ?? ?? 48 85 C9 74 1C 48 8B 01 4C 8D 44 24 38 48 8D 15 ?? ?? ?? ?? FF 10 85 C0 75 07 48 8B 7C 24 38 EB 02 33 FF 48 89 7C 24 38", 0, 0, 0, 0, 0, 0, 0x4B52E0u, 0, 0x4B52E0u },
    { "RVA_HOOK", 0, 0, 0, "83 3D ?? ?? ?? ?? 00 0F 84 ?? ?? ?? ?? 48 8B 9F E0 02 00 00", 0, 0, 0, 0, 0, 0, 0x4AD2BCu, 0, 0x4AD2BCu },
    { "RVA_HOOK_ZERO", 0, 0, 0, "33 C0 4C 8D 9C 24 80 00 00 00 49 8B 5B 38 49 8B 6B 48", 0, 0, 0, 0, 0, 0, 0x4AD237u, 0, 0x4AD237u },
    { "RVA_HOOK_NONZERO", 0, 0, 0, "48 8B 9F E0 02 00 00 48 85 DB 74 24 66 66 66 0F 1F 84 00 00 00 00 00", 0, 0, 0, 0, 0, 0, 0x4AD2C9u, 0, 0x4AD2C9u },
    { "RVA_FN_SLOTPATH", 0, 0, 0, "40 53 48 81 EC A0 02 00 00 83 F9 0F 75 15 48 8D 0D ?? ?? ?? ??", 0, 0, 0, 0, 0, 0, 0x2C3D90u, 0, 0x2C3D90u },
    { "RVA_FN_OPENSAVE", 0, 0, 0, "48 89 5C 24 08 57 48 81 EC 30 01 00 00 48 8B F9", 0, 0, 0, 0, 0, 0, 0x952F30u, 0, 0x952F30u },
    { "RVA_FN_SAVEGAME", 0, 0, 0, "40 55 56 B8 28 10 00 00 E8 ?? ?? ?? ?? 48 2B E0", 0, 0, 0, 0, 0, 0, 0x43FF20u, 0, 0x43FF20u },
    { "RVA_FN_LOADSAVE", 0, 0, 0, "48 89 5C 24 08 48 89 6C 24 20 56 57 41 56 48 81 EC 60 04 00 00", 0, 0, 0, 0, 0, 0, 0x440EC0u, 0, 0x440EC0u },
    { "RVA_FN_FLUSHPLAYER", 0, 0, 0, "48 8B C4 44 89 40 18 48 89 48 08 41 55 41 57 48 83 EC 58", 0, 0, 0, 0, 0, 0, 0x4ABF30u, 0, 0x4ABF30u },
    { "RVA_AIMANAGER", 0, 1, 0, "48 8B 05 ?? ?? ?? ?? 33 C9 44 8B 40 60 45 85 C0", 3, 7, 0, "48 89 74 24 38 48 8B 35 ?? ?? ?? ?? 39 5E 60 76 38", 8, 12, 0x5DE02u, 0x334345u, 0x157BCD8u },
    { "RVA_OBJNET", 0, 1, 0, "48 8B 0D ?? ?? ?? ?? 48 8B 01 8B D3 FF 50 40 85 C0 0F 84 ?? ?? ?? ?? 8B CB", 3, 7, 0, "48 8B 0D ?? ?? ?? ?? 48 8B 01 8B D7 FF 50 40 85 C0 74 24", 3, 7, 0x3F03F2u, 0x420903u, 0x19E89F0u },
    { "RVA_FN_GHOSTLOCAL", 0, 0, 0, "85 C9 0F 88 ?? ?? ?? ?? 48 89 74 24 10 57 48 83 EC 50", 0, 0, 0, 0, 0, 0, 0x18F190u, 0, 0x18F190u },
    { "RVA_FN_GHOSTREMOTE", 0, 0, 0, "85 C9 0F 88 ?? ?? ?? ?? 48 89 74 24 18 57 48 83 EC 50", 0, 0, 0, 0, 0, 0, 0x18F2D0u, 0, 0x18F2D0u },
    { "RVA_FN_GHOSTLOOP", 0, 0, 0, "48 89 5C 24 18 48 89 74 24 20 57 48 83 EC 30 0F 29 74 24 20", 0, 0, 0, 0, 0, 0, 0x190100u, 0, 0x190100u },
    { "RVA_PLAYER_MODE_PTR", 0, 1, 0, "48 8B 0D ?? ?? ?? ?? F3 0F 58 C0 48 8B 5C 24 30", 3, 7, 0, "48 8B 05 ?? ?? ?? ?? 83 78 24 07 75 23 66 0F 1F 84 00 00 00 00 00", 3, 7, 0x160DF2u, 0x16DB0Au, 0xF721D00u },
    { "RVA_SIM_TIME_MS", 0, 1, 0, "48 8B 05 ?? ?? ?? ?? 85 C9 74 04 3B C1 76 19 83 4B 70 02", 3, 7, 0, "8B 05 ?? ?? ?? ?? 48 8D 0D ?? ?? ?? ?? BD FF FF FF FF", 2, 6, 0x5DEADu, 0x18F363u, 0x19DE0C0u },
    { "RVA_CONV_START", 0, 0, 0, "48 89 5C 24 08 48 89 6C 24 10 56 57 41 54 41 56 41 57 48 83 EC 30 44 8B E2", 0, 0, 0, 0, 0, 0, 0x3D4F70u, 0, 0x3D4F70u },
    { "RVA_NET_ACTIVE", 0, 1, 0, "89 3D ?? ?? ?? ?? 39 BE 28 02 00 00 76 31 48 8B DF", 2, 6, 0, "44 89 3D ?? ?? ?? ?? 41 8B F7 44 39 BF 28 02 00 00", 3, 7, 0x4AB36Eu, 0x4AB7B8u, 0xF725AC4u },
    { "RVA_LOOP_SITE", 0, 0, 0, "48 8B 4E 10 48 8B 01 FF 50 38 48 8B 4E 10 48 8B 01", 0, 0, 0, 0, 0, 0, 0x99C64Bu, 0, 0x99C64Bu },
    { "RVA_LOOP_RESUME", 0, 0, 0, "48 8B 4E 10 48 8B 01 41 B9 02 00 00 00 4D 8B C4", 0, 0, 0, 0, 0, 0, 0x99C655u, 0, 0x99C655u },
    { "RVA_END_MISSION", 0, 0, 0, "40 53 48 83 EC 20 48 8B 0D ?? ?? ?? ?? 48 85 C9 74 1C 48 8B 01 4C 8D 44 24 30 48 8D 15 ?? ?? ?? ?? FF 10 85 C0 75 07 48 8B 5C 24 30 EB 02 33 DB 48 89 5C 24 30 48 8B 03 4C 8D 05 ?? ?? ?? ?? BA 02 00 00 00", 0, 0, 0, 0, 0, 0, 0x439810u, 0, 0x439810u },
    { "RVA_FN_SETPLAYERMODE", 0, 0, 0, "48 89 5C 24 08 57 48 83 EC 20 48 8B 1D ?? ?? ?? ?? 48 8D 05 ?? ?? ?? ??", 0, 0, 0, 0, 0, 0, 0x1A20E0u, 0, 0x1A20E0u },
    { "RVA_CMD_SETS", 0, 1, 0, "8B 0D ?? ?? ?? ?? 81 F9 00 01 00 00 75 17 48 8D 15 ?? ?? ?? ?? B9 01 00 00 00 E8 ?? ?? ?? ?? 8B 0D ?? ?? ?? ?? 4C 8D 05 ?? ?? ?? ?? 48 8D 15 ?? ?? ?? ?? 85 C9 7E 12 49 8B C0 48 39 10 74 3A FF C3", 2, 6, 0, "48 83 EC 20 8B 0D ?? ?? ?? ?? 81 F9 00 01 00 00 75 17 48 8D 15 ?? ?? ?? ?? B9 01 00 00 00 E8 ?? ?? ?? ?? 8B 0D ?? ?? ?? ?? 33 FF", 6, 10, 0x19056Bu, 0x1A5F68u, 0x19C7CE8u },
    { "RVA_CMD_TABLE", 0, 1, 0, "4C 8D 05 ?? ?? ?? ?? 48 8D 15 ?? ?? ?? ?? 85 C9 7E 12 49 8B C0 48 39 10 74 3A FF C3", 3, 7, 0, "4C 8D 0D ?? ?? ?? ?? 4C 8D 05 ?? ?? ?? ?? 85 C9 7E 18 49 8B D1 66 0F 1F 44 00 00 4C 39 02 74 39 FF C0 48 83 C2 08 3B C1 7C F1 48 63 C1 4D 89 04 C1 48 8D 15 ?? ?? ?? ?? C7 04 82 01 00 00 00 39 3D ?? ?? ?? ?? 75 0A C7 05 ?? ?? ?? ?? FF FF FF FF FF C1 89 0D ?? ?? ?? ?? E8 ?? ?? ?? ??", 3, 7, 0x190590u, 0x1A5F95u, 0x19E7600u },
    { "RVA_CMD_COUNTS", 0, 1, 0, "48 8D 15 ?? ?? ?? ?? C7 04 82 01 00 00 00 83 3D ?? ?? ?? ?? 00 75 0A C7 05 ?? ?? ?? ?? FF FF FF FF FF C1 89 0D ?? ?? ?? ?? C7 44 24 48 01 00 00 00", 3, 7, 0, "48 8D 15 ?? ?? ?? ?? C7 04 82 01 00 00 00 39 3D ?? ?? ?? ?? 75 0A C7 05 ?? ?? ?? ?? FF FF FF FF FF C1 89 0D ?? ?? ?? ?? E8 ?? ?? ?? ??", 3, 7, 0x1905BBu, 0x1A5FC6u, 0x19E7E00u },
    { "RVA_SERVICE_MGR", 0, 1, 0, "48 8B 0D ?? ?? ?? ?? 33 DB 48 89 05 ?? ?? ?? ??", 3, 7, 0, "48 8B 0D ?? ?? ?? ?? 48 85 C9 74 1C 48 8B 01 4C 8D 44 24 70 48 8D 15 ?? ?? ?? ?? FF 10 85 C0 75 07 48 8B 5C 24 70 EB 02 33 DB 48 89 5C 24 78 48 8B 03", 3, 7, 0x3F2E3u, 0x3F714u, 0xF6F8370u },
    { "RVA_IID_QUESTDATA", 0, 1, 0, "48 8D 15 ?? ?? ?? ?? FF 10 85 C0 75 07 48 8B 7C 24 30 EB 02 33 FF 48 89 7C 24 30 48 8B 07 48 8D 15 ?? ?? ?? ?? 48 8B CF FF 50 30", 3, 7, 0, "48 8D 15 ?? ?? ?? ?? FF 10 85 C0 75 07 48 8B 5C 24 38 EB 02 33 DB 48 89 5C 24 38 48 8B 03 48 8D 15 ?? ?? ?? ?? 48 8B CB FF 50 30", 3, 7, 0x295F97u, 0x296047u, 0xC8FC90u },
    { "RVA_PHYS_MODELS", 0, 1, 0, "48 8D 0D ?? ?? ?? ?? E8 ?? ?? ?? ?? 48 8D 1D ?? ?? ?? ?? BA 65 00 00 00", 3, 7, 0, "48 8D 0D ?? ?? ?? ?? E8 ?? ?? ?? ?? 48 8B 4D 08 48 85 C9 0F 84 ?? ?? ?? ??", 3, 7, 0x1CF6Bu, 0x3FA44u, 0x19D422Cu },
    { "RVA_FN_HASHLOOKUP", 0, 0, 0, "48 89 5C 24 08 48 89 6C 24 10 48 89 74 24 18 57 48 83 EC 20 48 8B 01 48 8B DA", 0, 0, 0, 0, 0, 0, 0x40390u, 0, 0x40390u },
    { "RVA_NETMSG_QUESSET", 0, 1, 0, "48 8D 15 ?? ?? ?? ?? 48 8B C8 E8 ?? ?? ?? ?? EB 03 48 8B C3 48 89 47 78", 3, 7, 16, 0, 0, 0, 0x46B8C5u, 0, 0xF6C7D0u },
    { "RVA_NETMSG_QUESCREATE", 0, 1, 0, "48 8D 15 ?? ?? ?? ?? 48 8B C8 E8 ?? ?? ?? ?? EB 03 48 8B C3 48 89 47 70", 3, 7, 16, 0, 0, 0, 0x46B87Bu, 0, 0xF6C8C0u },
    { "RVA_FN_QUESSET", 0, 0, 0, "49 8B 00 4D 8B C8 44 8B C2 48 8B D1 49 8B C9 48 FF A0 A8 00 00 00", 0, 0, 0, 0, 0, 0, 0x46BDD0u, 0, 0x46BDD0u },
    { "RVA_FN_QUESCREATE", 0, 0, 0, "49 8B 01 4D 8B D1 45 8B C8 44 8B C2 48 8B D1 49 8B CA 48 FF A0 A0 00 00 00", 0, 0, 0, 0, 0, 0, 0x46BDB0u, 0, 0x46BDB0u },
    { "RVA_LOADOUT_START", 0, 1, 0, "89 05 ?? ?? ?? ?? 48 8B 07 BA FF FF FF FF 41 B8 01 00 00 00", 2, 6, 0, "44 8B 05 ?? ?? ?? ?? 33 D2 E8 ?? ?? ?? ?? 44 8B 05 ?? ?? ?? ?? BA 01 00 00 00 E8 ?? ?? ?? ?? 44 8B 05 ?? ?? ?? ?? BA 02 00 00 00 E8 ?? ?? ?? ?? 33 C0", 3, 7, 0x2B0D27u, 0x2B291Eu, 0xF723280u },
    { "RVA_LOADOUT_FRONT", 0, 1, 0, "89 05 ?? ?? ?? ?? 48 8B 07 48 8D 15 ?? ?? ?? ?? 48 8B CF FF 50 60", 2, 6, 0, "44 0F 48 35 ?? ?? ?? ?? 33 DB 41 89 5B 18 48 8B 0D ?? ?? ?? ??", 4, 8, 0x2B0D41u, 0x2B1055u, 0xF723284u },
    { "RVA_LOADOUT_CART", 0, 1, 0, "89 1D ?? ?? ?? ?? 48 8B 0D ?? ?? ?? ?? 48 8B 01 45 33 C0", 2, 6, 0, "44 8B 35 ?? ?? ?? ?? 45 85 C0 44 0F 48 35 ?? ?? ?? ??", 3, 7, 0x2B0D85u, 0x2B104Bu, 0xF723288u },
    { "RVA_LOADOUT_COUNT", 0, 1, 0, "48 83 3D ?? ?? ?? ?? 00 75 48 48 8B 0D ?? ?? ?? ??", 3, 8, 0, "48 8B 0D ?? ?? ?? ?? 48 8B 01 45 33 C9 4C 8D 44 24 70 8B D6 FF 90 B8 00 00 00 85 C0", 3, 7, 0x2B0C26u, 0x2B10A9u, 0xF7232A8u },
    { "RVA_LOADOUT_DIRTY", 0, 1, 0, "83 3D ?? ?? ?? ?? 00 74 0F E8 ?? ?? ?? ?? C7 05 ?? ?? ?? ?? 00 00 00 00", 2, 7, 0, "BA 02 00 00 00 E8 ?? ?? ?? ?? 33 C0 C7 05 ?? ?? ?? ?? 01 00 00 00", 14, 22, 0x2B1BB3u, 0x2B2944u, 0xF7232B8u },
    { "RVA_FN_LOADOUT_CLEAR", 0, 0, 0, "48 89 5C 24 08 48 89 74 24 10 48 89 7C 24 18 55 41 54 41 55 41 56 41 57 48 8B EC 48 81 EC 80 00 00 00 48 8B 3D ?? ?? ?? ??", 0, 0, 0, 0, 0, 0, 0x2AE8B0u, 0, 0x2AE8B0u },
    { "RVA_FN_LOADOUT_LIST", 0, 0, 0, "48 89 5C 24 18 89 54 24 10 48 89 4C 24 08 55 56 57 41 54 41 55 41 56 41 57 48 8D 6C 24 D9", 0, 0, 0, 0, 0, 0, 0x2B1410u, 0, 0x2B1410u },
    { "RVA_IID_OBJSYS", 0, 1, 0, "48 8D 15 ?? ?? ?? ?? FF 10 48 8B 7C 24 70 85 C0 74 03 48 8B FB 48 8D 05 ?? ?? ?? ??", 3, 7, 0, "48 8D 15 ?? ?? ?? ?? FF 10 85 C0 75 07 48 8B 5C 24 70 EB 02 33 DB 48 89 5C 24 78 48 8B 03", 3, 7, 0x3F342u, 0x3F728u, 0xC91370u },
    { "RVA_IID_CONTAINSYS", 0, 1, 0, "48 8D 15 ?? ?? ?? ?? FF 10 48 8B 0D ?? ?? ?? ?? 85 C0 75 07 48 8B 5C 24 70", 3, 7, 0, "48 8D 15 ?? ?? ?? ?? FF 10 85 C0 75 07 4C 8B 74 24 60 EB 03 45 33 F6 4C 89 74 24 78", 3, 7, 0x190C30u, 0x1A0104u, 0xC90ED0u },
    { "RVA_KEX_CONSOLE_FN", 0, 0, 0, "40 53 48 83 EC 20 65 48 8B 04 25 58 00 00 00 BA 30 01 00 00 48 8B 08 8B 04 0A 39 05 ?? ?? ?? ?? 7E 70", 0, 0, 0, 0, 0, 0, 0x13E420u, 0, 0x13E420u },
    { "RVA_KEX_ARGS_PTR", 0, 1, 0, "48 83 EC 28 E8 ?? ?? ?? ?? 48 89 05 ?? ?? ?? ??", 12, 16, 0, "48 8B 05 ?? ?? ?? ?? 8B B0 2C 00 01 00 E8 ?? ?? ?? ?? 83 F8 01", 3, 7, 0xA5D0u, 0x60F4Fu, 0x19C7E90u },
    { "RVA_ACH_UNLOCK", 0, 0, 0, "48 89 5C 24 18 57 48 83 EC 60 80 B9 1C 01 00 00 00", 0, 0, 0, 0, 0, 0, 0x263E30u, 0, 0x263E30u },
    { "RVA_ACH_PROGRESS", 0, 0, 0, "48 89 74 24 18 44 89 4C 24 20 55 57 41 54 41 56", 0, 0, 0, 0, 0, 0, 0x2644E0u, 0, 0x2644E0u },
    { "RVA_ACH_INCSTAT", 0, 0, 0, "48 89 5C 24 10 4C 89 44 24 18 55 56 57 48 8B EC", 0, 0, 0, 0, 0, 0, 0x264300u, 0, 0x264300u },
    { "RVA_ACH_SETSTAT", 0, 0, 0, "48 89 5C 24 10 48 89 74 24 18 55 57 41 54 41 56 41 57 48 8D 6C 24 D1", 0, 0, 0, 0, 0, 0, 0x263120u, 0, 0x263120u },
    { "RVA_ACH_REQUEST", 0, 0, 0, "48 89 5C 24 08 48 89 6C 24 20 48 89 54 24 10 56 57", 0, 0, 0, 0, 0, 0, 0x3873B0u, 0, 0x3873B0u },
    { "RVA_GHOST_TAGS", 0, 0, 0, "40 53 55 56 57 41 56 48 83 EC 20 44 0F B6 71 7E", 0, 0, 0, 0, 0, 0, 0x193E20u, 0, 0x193E20u },
    { "RVA_CREATURE_ATTACH_REL", 0, 1, 0, "48 8B 0D ?? ?? ?? ?? 8B 53 04 48 8B 01 FF 50 68 4C 8B D0", 3, 7, 0, "48 8B 0D ?? ?? ?? ?? 4C 8D 4C 24 48 44 8B C3 8B D7", 3, 7, 0x3F522u, 0x3F659u, 0x150ADC0u },
    { "RVA_CREATURE_MGR", 0, 1, 0, "48 8B 15 ?? ?? ?? ?? 33 C0 0F 57 C0 48 89 44 24 78", 3, 7, 0, "48 8B 15 ?? ?? ?? ?? 48 8B 82 68 01 00 00 4C 63 04 B0 45 85 C0 7E 1F", 3, 7, 0x3F5FEu, 0x3F7CCu, 0x19D74C0u },
    { "RVA_NEW_COORD", 0, 0, 0, "40 53 48 83 EC 20 48 8B 15 ?? ?? ?? ?? 8B D9 65 48 8B 0C D5 00 00 00 00", 0, 0, 0, 0, 0, 0, 0x51FC0u, 0, 0x51FC0u },
    { "RVA_CREATURE_MODE", 0, 0, 0, "48 89 5C 24 10 55 56 57 48 83 EC 30 48 63 F9 8B EA", 0, 0, 0, 0, 0, 0, 0x40590u, 0, 0x40590u },
    { "RVA_GHOST_PLAY", 0, 0, 0, "48 89 5C 24 08 55 56 57 41 54 41 55 41 56 41 57 48 8D 6C 24 D9 48 81 EC F0 00 00 00 4C 8B F9", 0, 0, 0, 0, 0, 0, 0x193980u, 0, 0x193980u },
    { "RVA_PICKUP_GATE", 0, 0, 0, "48 8B 03 8B D5 48 8B CB FF 50 40 85 C0 75 24 41 8B D6", 0, 0, 0, 0, 0, 0, 0x421173u, 0, 0x421173u },
    { "RVA_PHYS_SITE", 0, 0, 0, "F7 43 30 00 00 00 10 74 36 48 8B 83 48 02 00 00", 0, 0, 0, 0, 0, 0, 0x518147u, 0, 0x518147u },
    { "RVA_PHYS_ALT", 0, 0, 0, "33 FF 39 7B 1C 0F 8E ?? ?? ?? ?? 8B F7 44 8B F7", 0, 0, 0, 0, 0, 0, 0x518186u, 0, 0x518186u },
    { "RVA_PHYS_RESUME", 0, 0, 0, "F3 0F 10 00 0F 2F 05 ?? ?? ?? ?? 76 0A F2 0F 10 05 ?? ?? ?? ??", 0, 0, 0, 0, 0, 0, 0x518157u, 0, 0x518157u },
    { "RVA_KEX_ASSERT", 0, 0, 0, "40 55 53 56 57 41 54 41 56 41 57 48 8D AC 24 C0 F7 FF FF", 0, 0, 0, 0, 0, 0, 0x13DA20u, 0, 0x13DA20u },
    { "RVA_LOCAL_CHECK", 0, 0, 0, "0F 84 ?? ?? ?? ?? 8B 05 ?? ?? ?? ?? 0F BA E0 08 73 17", 0, 0, 0, 0, 0, 0, 0x15E78Eu, 0, 0x15E78Eu },
    { "RVA_NONET_CTOR", 0, 0, 0, "74 1A 8B 45 48 0F AF 05 ?? ?? ?? ?? 48 63 C8 48 03 0D ?? ?? ?? ??", 0, 0, 0, 0, 0, 0, 0x4AD6AFu, 0, 0x4AD6AFu },
    { "RVA_NONET_INIT", 0, 0, 0, "74 1A 8B 45 28 0F AF 05 ?? ?? ?? ?? 48 63 C8 48 03 0D ?? ?? ?? ??", 0, 0, 0, 0, 0, 0, 0x4AAC51u, 0, 0x4AAC51u },
    { "RVA_MEDIA_DEFAULT", 0, 0, 0, "F2 0F 10 05 ?? ?? ?? ?? F2 41 0F 11 07 0F B6 05 ?? ?? ?? ??", 0, 0, 0, 0, 0, 0, 0x4AACF5u, 0, 0x4AACF5u },
    { "RVA_JOIN_WAITFLAG", 0, 0, 0, "41 C6 47 55 01 48 8B 05 ?? ?? ?? ?? 48 8D 0D ?? ?? ?? ??", 0, 0, 0, 0, 0, 0, 0x163FAFu, 0, 0x163FAFu },
    { "RVA_AI_HANDOFF", 0, 0, 0, "48 89 5C 24 10 48 89 6C 24 18 56 57 41 56 48 83 EC 50 41 8B E8", 0, 0, 0, 0, 0, 0, 0x3F1880u, 0, 0x3F1880u },
    { "RVA_RESEND_LOAD", 0, 0, 0, "F2 0F 10 35 ?? ?? ?? ?? F2 0F 10 3D ?? ?? ?? ?? 0F B6 B5 E8 01 00 00", 0, 0, 0, 0, 0, 0, 0x10E195u, 0, 0x10E195u },
    { "RVA_RESEND_LIMIT", 0, 0, 0, "41 80 BD 0E 01 00 00 28 0F 82 ?? ?? ?? ?? 49 8D 8C 24 A0 00 00 00", 0, 0, 0, 0, 0, 0, 0x10EBA5u, 0, 0x10EBA5u },
    { "RVA_AI_GHOSTVEL", 0, 0, 0, "48 8B 0D ?? ?? ?? ?? 4C 8D 44 24 30 8B 17 4C 89 74 24 30", 0, 0, 0, 0, 0, 0, 0x19518Eu, 0, 0x19518Eu },
    { "RVA_AI_GHOSTVEL_TAIL", 0, 0, 0, "41 BF 00 02 00 00 66 83 4B 1E 08 44 0F B7 43 1E", 0, 0, 0, 0, 0, 0, 0x1951BEu, 0, 0x1951BEu },
    { "RVA_AI_HB_GAP", 0, 2, 0, "8B 8C 81 ?? ?? ?? ?? 48 8B 05 ?? ?? ?? ?? 41 03 C8", 3, 7, 4, 0, 0, 0, 0x1955E2u, 0, 0xC676CCu },
    { "RVA_AI_RATE_LOAD", 0, 0, 0, "F3 0F 10 0D ?? ?? ?? ?? 8B CF E8 ?? ?? ?? ?? EB 3A", 0, 0, 0, 0, 0, 0, 0x3E8A25u, 0, 0x3E8A25u },
    { "RVA_STEER_HALF", 0, 0, 0, "F3 45 0F 59 CC F3 45 0F 59 D4 F3 45 0F 59 DC F3 0F 58 F4", 0, 0, 0, 0, 0, 0, 0x192F89u, 0, 0x192F89u },
    { "RVA_STEER_RESUME", 0, 0, 0, "F3 0F 58 F4 F3 44 0F 11 4C 24 20 F3 44 0F 11 54 24 24", 0, 0, 0, 0, 0, 0, 0x192F98u, 0, 0x192F98u },
    { "RVA_GHOST_RECV", 0, 0, 0, "85 C9 0F 84 ?? ?? ?? ?? 48 8B C4 53 56 41 56 41 57", 0, 0, 0, 0, 0, 0, 0x192300u, 0, 0x192300u },
    { "RVA_GHOST_RECV_BODY", 0, 0, 0, "48 8B C4 53 56 41 56 41 57 48 83 EC 58 4C 63 F9", 0, 0, 0, 0, 0, 0, 0x192308u, 0, 0x192308u },
    { "RVA_GHOST_REMOTE_HASH", 0, 1, 0, "48 8D 0D ?? ?? ?? ?? E8 ?? ?? ?? ?? 48 8B 45 90 48 85 C0 0F 84 ?? ?? ?? ?? 4C 39 30", 3, 7, 0, "48 8D 0D ?? ?? ?? ?? E8 ?? ?? ?? ?? 48 8B 45 90 48 85 C0 74 05", 3, 7, 0x4471Cu, 0x44A1Du, 0x19C9220u },
    { "RVA_ACK_COMPARE", 0, 0, 0, "66 41 3B CE 0F 87 ?? ?? ?? ?? 83 FA 01 73 53 41 B9 47 05 00 00", 0, 0, 0, 0, 0, 0, 0x10F049u, 0, 0x10F049u },
    { "RVA_VERIFYMSG", 0, 0, 0, "48 89 5C 24 10 48 89 74 24 18 55 57 41 54 41 56 41 57 48 8B EC 48 83 EC 70 49 8B F8", 0, 0, 0, 0, 0, 0, 0x1104E0u, 0, 0x1104E0u },
    { "RVA_ZIP_LOAD", 0, 0, 0, "48 89 4C 24 08 56 57 41 56 48 81 EC D0 02 00 00", 0, 0, 0, 0, 0, 0, 0x49E070u, 0, 0x49E070u },
    { "RVA_RML_LOADTEX", 0, 0, 0, "48 89 5C 24 08 55 56 57 41 54 41 55 41 56 41 57 48 8D AC 24 50 F9 FF FF", 0, 0, 0, 0, 0, 0, 0x5B1FA0u, 0, 0x5B1FA0u },
    { "RVA_FX_DISPATCH", 0, 0, 0, "48 89 5C 24 10 48 89 6C 24 18 48 89 74 24 20 57 41 56 41 57 48 83 EC 30 4D 8B F9", 0, 0, 0, 0, 0, 0, 0x3A2610u, 0, 0x3A2610u },
    { "RVA_DMG_FILTER", 0, 0, 0, "48 89 5C 24 08 48 89 74 24 10 57 48 83 EC 40 83 3D ?? ?? ?? ?? 00", 0, 0, 0, 0, 0, 0, 0x44B9F0u, 0, 0x44B9F0u },
    { "RVA_DMG_NETRECV", 0, 0, 0, "48 89 5C 24 08 48 89 6C 24 10 48 89 74 24 18 57 48 83 EC 30 49 8B F8", 0, 0, 0, 0, 0, 0, 0x44B950u, 0, 0x44B950u },
    { "RVA_DMG_FROMNET", 0, 1, 0, "C7 05 ?? ?? ?? ?? 01 00 00 00 48 8B 03 C7 44 24 28 00 00 00 00", 2, 10, 0, "83 3D ?? ?? ?? ?? 00 49 8B F0 8B FA 8B D9 74 48", 2, 7, 0x44B99Au, 0x44B9FFu, 0xF723AA0u },
    { "RVA_KO_REACTION", 0, 0, 0, "48 89 5C 24 08 48 89 74 24 18 55 57 41 54 41 56 41 57 48 8B EC 48 81 EC 80 00 00 00", 0, 0, 0, 0, 0, 0, 0x4178D0u, 0, 0x4178D0u },
    { "RVA_DMG_EVENT", 0, 0, 0, "48 89 5C 24 10 55 56 57 41 56 41 57 48 8D 6C 24 C9", 0, 0, 0, 0, 0, 0, 0x44BFC0u, 0, 0x44BFC0u },
    { "RVA_CULPRIT_ROOT", 0, 0, 0, "48 89 5C 24 08 57 48 83 EC 30 48 8B 3D ?? ?? ?? ?? 8B D9", 0, 0, 0, 0, 0, 0, 0x46FC00u, 0, 0x46FC00u },
    { "RVA_STAT_ADD", 0, 0, 0, "48 89 5C 24 08 48 89 6C 24 10 48 89 74 24 18 57 41 56 41 57 48 83 EC 20 45 8B F8", 0, 0, 0, 0, 0, 0, 0x442BC0u, 0, 0x442BC0u },
    { "RVA_IS_AI", 0, 0, 0, "48 8B 05 ?? ?? ?? ?? 48 85 C0 74 4E 44 8B 48 60", 0, 0, 0, 0, 0, 0, 0x3E8220u, 0, 0x3E8220u },
    { "RVA_AIFLAGS_PROP", 0, 1, 0, "48 8B 0D ?? ?? ?? ?? 48 8B 01 4C 8D 45 78 8B D3", 3, 7, 0, "48 8B 0D ?? ?? ?? ?? 48 8B 01 4C 8D 45 38 41 8B D4", 3, 7, 0x3DB256u, 0x417A54u, 0xF7239E0u },
    { "RVA_ACTREACT_SRV", 0, 1, 0, "48 8B 0D ?? ?? ?? ?? 48 8B 01 FF 50 38 44 8B E0", 3, 7, 0, "48 8B 0D ?? ?? ?? ?? 48 8B 01 89 54 24 20 0F 28 DE", 3, 7, 0x2F84F1u, 0x2F8EA8u, 0xF723390u },
    { "RVA_NETWORKING_SRV", 0, 1, 0, "48 8B 0D ?? ?? ?? ?? 48 8B 01 44 89 B4 24 D0 00 00 00", 3, 7, 0, "48 8B 0D ?? ?? ?? ?? 48 8B 01 44 89 7D 67 48 8D 55 A7", 3, 7, 0x309A90u, 0x309E2Fu, 0xF723458u },
    { "RVA_ON_GROUND", 0, 0, 0, "48 8B C4 55 53 56 57 41 54 41 55 41 56 41 57 48 8D 6C 24 B8 48 81 EC 48 01 00 00 0F 29 70 A8 48 8D 54 24 60", 0, 0, 0, 0, 0, 0, 0x5184C0u, 0, 0x5184C0u },
    { "RVA_STAT_GET", 0, 0, 0, "48 89 5C 24 08 48 89 74 24 18 57 48 83 EC 20 48 8B F1 33 FF 48 8B 0D ?? ?? ?? ??", 0, 0, 0, 0, 0, 0, 0x442C70u, 0, 0x442C70u },
    { "RVA_ACH_SRV_OBJ", 0, 1, 0, "48 8B 05 ?? ?? ?? ?? 48 8D 0D ?? ?? ?? ?? FF 50 38 83 F8 01 75 39", 3, 7, 0, "48 8B 05 ?? ?? ?? ?? 48 8D 0D ?? ?? ?? ?? FF 50 38 83 F8 01 0F 85 ?? ?? ?? ?? 48 8D 0D ?? ?? ?? ?? E8 ?? ?? ?? ?? 85 C0", 3, 7, 0x417AB3u, 0x431EE6u, 0x14B5098u },
    { "RVA_ACH_MAIN", 0, 0, 0, "40 53 48 83 EC 20 33 DB 48 8D 05 ?? ?? ?? ?? 8B CB", 0, 0, 0, 0, 0, 0, 0x3875E0u, 0, 0x3875E0u },
    { "RVA_THROW_OBJ", 0, 0, 0, "48 8B C4 48 89 58 08 48 89 70 10 48 89 78 18 55 41 54 41 55 41 56 41 57 48 8D 68 A8", 0, 0, 0, 0, 0, 0, 0x420540u, 0, 0x420540u },
    { "RVA_DROP_FORCE", 0, 1, 0, "0F 2F 15 ?? ?? ?? ?? 72 0D F3 0F 10 05 ?? ?? ?? ??", 3, 7, 0, "F3 44 0F 10 0D ?? ?? ?? ?? F3 0F 5A C0 44 0F 29 6C 24 40", 5, 9, 0x35AD40u, 0x415A07u, 0xDAE1B8u },
    { "RVA_FROB_SEND", 0, 0, 0, "48 8B C4 48 89 58 18 55 56 57 41 56 41 57 48 83 EC 50", 0, 0, 0, 0, 0, 0, 0x461CE0u, 0, 0x461CE0u },
    { "RVA_DROP_ITEM", 0, 0, 0, "40 53 48 83 EC 20 48 8B 0D ?? ?? ?? ?? BA 01 00 00 00", 0, 0, 0, 0, 0, 0, 0x420980u, 0, 0x420980u },
    { "RVA_SNEAK_FILTER", 0, 0, 0, "48 89 5C 24 08 48 89 6C 24 10 56 57 41 56 48 83 EC 30 49 8B F0 8B EA", 0, 0, 0, 0, 0, 0, 0x44BB40u, 0, 0x44BB40u },
    { "RVA_AWARE_PROP", 0, 1, 0, "0F 85 ?? ?? ?? ?? 48 8B 0D ?? ?? ?? ?? 4C 8D 44 24 50 8B 53 0C", 9, 13, 0, "48 8B 0D ?? ?? ?? ?? 48 8B 01 45 33 C9 4C 8D 84 24 C8 00 00 00 8B 53 0C", 3, 7, 0x3AAAD2u, 0x3AAD04u, 0x157BDD8u },
    { "RVA_SNEAK_BONUS", 0, 1, 0, "8B 0D ?? ?? ?? ?? 83 C1 64 0F AF 0E B8 1F 85 EB 51", 2, 6, 0, 0, 0, 0, 0x44BBCFu, 0, 0x19D3C40u },
    { "M05_RVA_ESCAPE_WIN", 1, 0, 0, "48 89 5C 24 08 57 48 83 EC 50 48 8B 0D ?? ?? ?? ??", 0, 0, 0, 0, 0, 0, 0x3BBD0u, 0, 0x3BBD0u },
    { "RVA_IS_HOSTILE", 0, 0, 0, "40 53 55 56 57 41 56 48 83 EC 30 44 8B F2 48 8B E9", 0, 0, 0, 0, 0, 0, 0x3D7E70u, 0, 0x3D7E70u },
    { "RVA_TEAM_CMP", 0, 0, 0, "48 89 5C 24 08 48 89 6C 24 10 48 89 74 24 20 57 48 83 EC 20 8B E9", 0, 0, 0, 0, 0, 0, 0x412430u, 0, 0x412430u },
    { "RVA_TEAM_PROP", 0, 1, 0, "48 8B 46 18 4C 8D 44 24 70 48 8B 0D ?? ?? ?? ??", 12, 16, 0, "48 8B 0D ?? ?? ?? ?? 4C 8D 44 24 70 44 8B 7D 24", 3, 7, 0x3C0888u, 0x3C08C4u, 0x157BDB8u },
    { "RVA_SESSION", 0, 1, 0, "C6 05 ?? ?? ?? ?? 01 48 8D 0D ?? ?? ?? ?? E8 ?? ?? ?? ?? 90 48 8D 0D ?? ?? ?? ?? 48 83 C4 20", 10, 14, 0, "48 8D 0D ?? ?? ?? ?? E8 ?? ?? ?? ?? 48 8B 5C 24 50 48 8B 74 24 58", 3, 7, 0xAFFFu, 0x166C1Fu, 0x14AD7F0u },
    { "RVA_GHOST_LOCAL_HASH", 0, 1, 0, "48 8D 0D ?? ?? ?? ?? E8 ?? ?? ?? ?? 48 8B 44 24 28 48 85 C0 74 49 48 39 38", 3, 7, 0, "48 8D 0D ?? ?? ?? ?? E8 ?? ?? ?? ?? 48 8B 44 24 28 48 85 C0 74 47 48 83 38 00 74 41 8B 5F 58", 3, 7, 0x5890Du, 0x5A228u, 0x19C9200u },
    { "RVA_LAN_STR", 0, 1, 0, "48 8D 3D ?? ?? ?? ?? 48 8B D7 48 8D 0D ?? ?? ?? ??", 3, 7, 0, "48 8D 0D ?? ?? ?? ?? E8 ?? ?? ?? ?? 48 8B D8 48 8D 50 01 48 3B 94 24 98 00 00 00 76 10 41 B1 01 45 33 C0 48 8D 4C 24 78 E8 ?? ?? ?? ?? 48 8D 15 ?? ?? ?? ?? 4C 8B C3", 3, 7, 0x5B56u, 0x1628C0u, 0xC2C28Cu },
    { "RVA_FLOAT_0P2", 0, 1, 0, "F3 0F 10 05 ?? ?? ?? ?? 0F 28 CE 41 0F 54 CD 0F 2F C1", 4, 8, 0, "F3 44 0F 10 1D ?? ?? ?? ?? 44 0F 29 64 24 60 45 0F 57 E4", 5, 9, 0x16E738u, 0x1915D9u, 0xDAE24Cu },
    { "RVA_MOTION_SET", 0, 1, 0, "48 83 C4 20 5F 48 FF 60 30 48 8B 0D ?? ?? ?? ??", 12, 16, 0, "48 8B 0D ?? ?? ?? ?? 48 85 C9 74 0A 48 8B 01 BA 01 00 00 00 FF 10 48 8B 0D ?? ?? ?? ?? 33 DB", 3, 7, 0x3F074u, 0x3F1CEu, 0xF71D230u },
    { "RVA_MOTION_DB", 0, 1, 0, "48 8B 1D ?? ?? ?? ?? 33 F6 48 8B 8B A8 00 00 00", 3, 7, 0, "48 8B 0D ?? ?? ?? ?? 33 DB 48 89 1D ?? ?? ?? ?? 48 85 C9 74 0A", 3, 7, 0x3F092u, 0x3F1E4u, 0xF71D238u },
    { "RVA_TAG_TYPE", 0, 0, 0, "40 55 41 57 48 83 EC 48 44 8B FA 48 8B E9 4C 8B C1", 0, 0, 0, 0, 0, 0, 0x485A20u, 0, 0x485A20u },
    { "RVA_MP_REGISTER", 0, 0, 0, "4C 63 05 ?? ?? ?? ?? 44 3B 05 ?? ?? ?? ?? 7D 67", 0, 0, 0, 0, 0, 0, 0x94CC90u, 0, 0x94CC90u },
    { "RVA_MP_USED", 0, 1, 0, "3B 35 ?? ?? ?? ?? 0F 29 70 E8 0F 28 F2 0F 8F ?? ?? ?? ??", 2, 6, 0, "3B 05 ?? ?? ?? ?? 0F 8D ?? ?? ?? ?? 41 3B C5 0F 84 ?? ?? ?? ??", 2, 6, 0x43B6Du, 0x47F27u, 0xF74C4F8u },
    { "RVA_MP_CAP", 0, 1, 0, "89 0D ?? ?? ?? ?? 44 0F 29 40 C8 48 C1 E3 07 44 0F 29 48 B8", 2, 6, 0, "3B 05 ?? ?? ?? ?? 7D 67 0F 10 01 48 8B 05 ?? ?? ?? ??", 2, 6, 0x94C6B0u, 0x94CC98u, 0xF74C4C0u },
    { "RVA_INTARRAY_SIZE", 0, 0, 0, "40 53 48 83 EC 20 8B 41 08 83 C2 03 83 C0 03 83 E2 FC 83 E0 FC 48 8B D9 3B C2 74 3C 48 8B 09 85 D2 74 26 8D 14 95 00 00 00 00", 0, 0, 0, 0, 0, 0, 0x48DD0u, 0, 0x48DD0u },
    { "RVA_MOTSET_SETUP", 0, 0, 0, "48 89 5C 24 18 48 89 6C 24 20 56 41 54 41 55 41 56", 0, 0, 0, 0, 0, 0, 0x56900u, 0, 0x56900u },
    { "RVA_MOTSET_BUILDMAP", 0, 0, 0, "40 53 56 57 41 54 41 57 48 83 EC 40 48 63 59 40", 0, 0, 0, 0, 0, 0, 0x56AB0u, 0, 0x56AB0u },
    { "RVA_LOCK_KNOB", 0, 0, 0, "40 56 48 83 EC 40 8B F1 0F 29 74 24 30 48 8B 0D ?? ?? ?? ??", 0, 0, 0, 0, 0, 0, 0x471E80u, 0, 0x471E80u },
};

static unsigned g_rva[SIG_COUNT];

#define RVA_LIMIT_BYTE (g_rva[SIG_RVA_LIMIT_BYTE])
#define RVA_LIMIT_CHECK (g_rva[SIG_RVA_LIMIT_CHECK])
#define RVA_REMOTE_INGAME (g_rva[SIG_RVA_REMOTE_INGAME])
#define RVA_LOCAL_INGAME (g_rva[SIG_RVA_LOCAL_INGAME])
#define RVA_PAUSE_FEATURE (g_rva[SIG_RVA_PAUSE_FEATURE])
#define RVA_SYNCHING (g_rva[SIG_RVA_SYNCHING])
#define RVA_PLAYER_OBJ (g_rva[SIG_RVA_PLAYER_OBJ])
#define RVA_SYNCH_DONE (g_rva[SIG_RVA_SYNCH_DONE])
#define RVA_GAMEMODE_OK (g_rva[SIG_RVA_GAMEMODE_OK])
#define RVA_NETMAN_PTR (g_rva[SIG_RVA_NETMAN_PTR])
#define RVA_GHOST_FRAME_MS (g_rva[SIG_RVA_GHOST_FRAME_MS])
#define RVA_FN_STARTSYNCH (g_rva[SIG_RVA_FN_STARTSYNCH])
#define RVA_FN_PAUSECHECK (g_rva[SIG_RVA_FN_PAUSECHECK])
#define RVA_HOOK (g_rva[SIG_RVA_HOOK])
#define RVA_HOOK_ZERO (g_rva[SIG_RVA_HOOK_ZERO])
#define RVA_HOOK_NONZERO (g_rva[SIG_RVA_HOOK_NONZERO])
#define RVA_FN_SLOTPATH (g_rva[SIG_RVA_FN_SLOTPATH])
#define RVA_FN_OPENSAVE (g_rva[SIG_RVA_FN_OPENSAVE])
#define RVA_FN_SAVEGAME (g_rva[SIG_RVA_FN_SAVEGAME])
#define RVA_FN_LOADSAVE (g_rva[SIG_RVA_FN_LOADSAVE])
#define RVA_FN_FLUSHPLAYER (g_rva[SIG_RVA_FN_FLUSHPLAYER])
#define RVA_AIMANAGER (g_rva[SIG_RVA_AIMANAGER])
#define RVA_OBJNET (g_rva[SIG_RVA_OBJNET])
#define RVA_FN_GHOSTLOCAL (g_rva[SIG_RVA_FN_GHOSTLOCAL])
#define RVA_FN_GHOSTREMOTE (g_rva[SIG_RVA_FN_GHOSTREMOTE])
#define RVA_FN_GHOSTLOOP (g_rva[SIG_RVA_FN_GHOSTLOOP])
#define RVA_PLAYER_MODE_PTR (g_rva[SIG_RVA_PLAYER_MODE_PTR])
#define RVA_SIM_TIME_MS (g_rva[SIG_RVA_SIM_TIME_MS])
#define RVA_CONV_START (g_rva[SIG_RVA_CONV_START])
#define RVA_NET_ACTIVE (g_rva[SIG_RVA_NET_ACTIVE])
#define RVA_LOOP_SITE (g_rva[SIG_RVA_LOOP_SITE])
#define RVA_LOOP_RESUME (g_rva[SIG_RVA_LOOP_RESUME])
#define RVA_END_MISSION (g_rva[SIG_RVA_END_MISSION])
#define RVA_FN_SETPLAYERMODE (g_rva[SIG_RVA_FN_SETPLAYERMODE])
#define RVA_CMD_SETS (g_rva[SIG_RVA_CMD_SETS])
#define RVA_CMD_TABLE (g_rva[SIG_RVA_CMD_TABLE])
#define RVA_CMD_COUNTS (g_rva[SIG_RVA_CMD_COUNTS])
#define RVA_SERVICE_MGR (g_rva[SIG_RVA_SERVICE_MGR])
#define RVA_IID_QUESTDATA (g_rva[SIG_RVA_IID_QUESTDATA])
#define RVA_PHYS_MODELS (g_rva[SIG_RVA_PHYS_MODELS])
#define RVA_FN_HASHLOOKUP (g_rva[SIG_RVA_FN_HASHLOOKUP])
#define RVA_NETMSG_QUESSET (g_rva[SIG_RVA_NETMSG_QUESSET])
#define RVA_NETMSG_QUESCREATE (g_rva[SIG_RVA_NETMSG_QUESCREATE])
#define RVA_FN_QUESSET (g_rva[SIG_RVA_FN_QUESSET])
#define RVA_FN_QUESCREATE (g_rva[SIG_RVA_FN_QUESCREATE])
#define RVA_LOADOUT_START (g_rva[SIG_RVA_LOADOUT_START])
#define RVA_LOADOUT_FRONT (g_rva[SIG_RVA_LOADOUT_FRONT])
#define RVA_LOADOUT_CART (g_rva[SIG_RVA_LOADOUT_CART])
#define RVA_LOADOUT_COUNT (g_rva[SIG_RVA_LOADOUT_COUNT])
#define RVA_LOADOUT_DIRTY (g_rva[SIG_RVA_LOADOUT_DIRTY])
#define RVA_FN_LOADOUT_CLEAR (g_rva[SIG_RVA_FN_LOADOUT_CLEAR])
#define RVA_FN_LOADOUT_LIST (g_rva[SIG_RVA_FN_LOADOUT_LIST])
#define RVA_IID_OBJSYS (g_rva[SIG_RVA_IID_OBJSYS])
#define RVA_IID_CONTAINSYS (g_rva[SIG_RVA_IID_CONTAINSYS])
#define RVA_KEX_CONSOLE_FN (g_rva[SIG_RVA_KEX_CONSOLE_FN])
#define RVA_KEX_ARGS_PTR (g_rva[SIG_RVA_KEX_ARGS_PTR])
#define RVA_ACH_UNLOCK (g_rva[SIG_RVA_ACH_UNLOCK])
#define RVA_ACH_PROGRESS (g_rva[SIG_RVA_ACH_PROGRESS])
#define RVA_ACH_INCSTAT (g_rva[SIG_RVA_ACH_INCSTAT])
#define RVA_ACH_SETSTAT (g_rva[SIG_RVA_ACH_SETSTAT])
#define RVA_ACH_REQUEST (g_rva[SIG_RVA_ACH_REQUEST])
#define RVA_GHOST_TAGS (g_rva[SIG_RVA_GHOST_TAGS])
#define RVA_CREATURE_ATTACH_REL (g_rva[SIG_RVA_CREATURE_ATTACH_REL])
#define RVA_CREATURE_MGR (g_rva[SIG_RVA_CREATURE_MGR])
#define RVA_NEW_COORD (g_rva[SIG_RVA_NEW_COORD])
#define RVA_CREATURE_MODE (g_rva[SIG_RVA_CREATURE_MODE])
#define RVA_GHOST_PLAY (g_rva[SIG_RVA_GHOST_PLAY])
#define RVA_PICKUP_GATE (g_rva[SIG_RVA_PICKUP_GATE])
#define RVA_PHYS_SITE (g_rva[SIG_RVA_PHYS_SITE])
#define RVA_PHYS_ALT (g_rva[SIG_RVA_PHYS_ALT])
#define RVA_PHYS_RESUME (g_rva[SIG_RVA_PHYS_RESUME])
#define RVA_KEX_ASSERT (g_rva[SIG_RVA_KEX_ASSERT])
#define RVA_LOCAL_CHECK (g_rva[SIG_RVA_LOCAL_CHECK])
#define RVA_NONET_CTOR (g_rva[SIG_RVA_NONET_CTOR])
#define RVA_NONET_INIT (g_rva[SIG_RVA_NONET_INIT])
#define RVA_MEDIA_DEFAULT (g_rva[SIG_RVA_MEDIA_DEFAULT])
#define RVA_JOIN_WAITFLAG (g_rva[SIG_RVA_JOIN_WAITFLAG])
#define RVA_AI_HANDOFF (g_rva[SIG_RVA_AI_HANDOFF])
#define RVA_RESEND_LOAD (g_rva[SIG_RVA_RESEND_LOAD])
#define RVA_RESEND_LIMIT (g_rva[SIG_RVA_RESEND_LIMIT])
#define RVA_AI_GHOSTVEL (g_rva[SIG_RVA_AI_GHOSTVEL])
#define RVA_AI_GHOSTVEL_TAIL (g_rva[SIG_RVA_AI_GHOSTVEL_TAIL])
#define RVA_AI_HB_GAP (g_rva[SIG_RVA_AI_HB_GAP])
#define RVA_AI_RATE_LOAD (g_rva[SIG_RVA_AI_RATE_LOAD])
#define RVA_STEER_HALF (g_rva[SIG_RVA_STEER_HALF])
#define RVA_STEER_RESUME (g_rva[SIG_RVA_STEER_RESUME])
#define RVA_GHOST_RECV (g_rva[SIG_RVA_GHOST_RECV])
#define RVA_GHOST_RECV_BODY (g_rva[SIG_RVA_GHOST_RECV_BODY])
#define RVA_GHOST_REMOTE_HASH (g_rva[SIG_RVA_GHOST_REMOTE_HASH])
#define RVA_ACK_COMPARE (g_rva[SIG_RVA_ACK_COMPARE])
#define RVA_VERIFYMSG (g_rva[SIG_RVA_VERIFYMSG])
#define RVA_ZIP_LOAD (g_rva[SIG_RVA_ZIP_LOAD])
#define RVA_RML_LOADTEX (g_rva[SIG_RVA_RML_LOADTEX])
#define RVA_FX_DISPATCH (g_rva[SIG_RVA_FX_DISPATCH])
#define RVA_DMG_FILTER (g_rva[SIG_RVA_DMG_FILTER])
#define RVA_DMG_NETRECV (g_rva[SIG_RVA_DMG_NETRECV])
#define RVA_DMG_FROMNET (g_rva[SIG_RVA_DMG_FROMNET])
#define RVA_KO_REACTION (g_rva[SIG_RVA_KO_REACTION])
#define RVA_DMG_EVENT (g_rva[SIG_RVA_DMG_EVENT])
#define RVA_CULPRIT_ROOT (g_rva[SIG_RVA_CULPRIT_ROOT])
#define RVA_STAT_ADD (g_rva[SIG_RVA_STAT_ADD])
#define RVA_IS_AI (g_rva[SIG_RVA_IS_AI])
#define RVA_AIFLAGS_PROP (g_rva[SIG_RVA_AIFLAGS_PROP])
#define RVA_ACTREACT_SRV (g_rva[SIG_RVA_ACTREACT_SRV])
#define RVA_NETWORKING_SRV (g_rva[SIG_RVA_NETWORKING_SRV])
#define RVA_ON_GROUND (g_rva[SIG_RVA_ON_GROUND])
#define RVA_STAT_GET (g_rva[SIG_RVA_STAT_GET])
#define RVA_ACH_SRV_OBJ (g_rva[SIG_RVA_ACH_SRV_OBJ])
#define RVA_ACH_MAIN (g_rva[SIG_RVA_ACH_MAIN])
#define RVA_THROW_OBJ (g_rva[SIG_RVA_THROW_OBJ])
#define RVA_DROP_FORCE (g_rva[SIG_RVA_DROP_FORCE])
#define RVA_FROB_SEND (g_rva[SIG_RVA_FROB_SEND])
#define RVA_DROP_ITEM (g_rva[SIG_RVA_DROP_ITEM])
#define RVA_SNEAK_FILTER (g_rva[SIG_RVA_SNEAK_FILTER])
#define RVA_AWARE_PROP (g_rva[SIG_RVA_AWARE_PROP])
#define RVA_SNEAK_BONUS (g_rva[SIG_RVA_SNEAK_BONUS])
#define M05_RVA_ESCAPE_WIN (g_rva[SIG_M05_RVA_ESCAPE_WIN])
#define RVA_IS_HOSTILE (g_rva[SIG_RVA_IS_HOSTILE])
#define RVA_TEAM_CMP (g_rva[SIG_RVA_TEAM_CMP])
#define RVA_TEAM_PROP (g_rva[SIG_RVA_TEAM_PROP])
#define RVA_SESSION (g_rva[SIG_RVA_SESSION])
#define RVA_GHOST_LOCAL_HASH (g_rva[SIG_RVA_GHOST_LOCAL_HASH])
#define RVA_LAN_STR (g_rva[SIG_RVA_LAN_STR])
#define RVA_FLOAT_0P2 (g_rva[SIG_RVA_FLOAT_0P2])
#define RVA_MOTION_SET (g_rva[SIG_RVA_MOTION_SET])
#define RVA_MOTION_DB (g_rva[SIG_RVA_MOTION_DB])
#define RVA_TAG_TYPE (g_rva[SIG_RVA_TAG_TYPE])
#define RVA_MP_REGISTER (g_rva[SIG_RVA_MP_REGISTER])
#define RVA_MP_USED (g_rva[SIG_RVA_MP_USED])
#define RVA_MP_CAP (g_rva[SIG_RVA_MP_CAP])
#define RVA_INTARRAY_SIZE (g_rva[SIG_RVA_INTARRAY_SIZE])
#define RVA_MOTSET_SETUP (g_rva[SIG_RVA_MOTSET_SETUP])
#define RVA_MOTSET_BUILDMAP (g_rva[SIG_RVA_MOTSET_BUILDMAP])
#define RVA_LOCK_KNOB (g_rva[SIG_RVA_LOCK_KNOB])
