# Pickups in a network game (static analysis, 8 December 2026)

Thief1Remastered.exe 1.1.7314, compared with SystemShock2Remastered.exe. Decompiles were in the session scratchpad (`crash\p*.c`, `s*.c`, `t1_msgs.txt`, `ss2_msgs.txt`).

## Network category without the property = Local Only

- Enum `eNetworkCategory` { 0 Local Only, 1 Hosted, 2 Obsolete } (names F72F08; property created in 4B3BE0, global F722A00). ObjNet reads it with default 0.
- cObjectNetworking vtable C65918:

  | Slot | Method | RVA | Notes |
  |---|---|---|---|
  | +0x38 | IsProxy | 199380 | |
  | +0x40 | HostedHere | 199290 | 0 for Local Only |
  | +0x48 | LocalOnly | 199430 | |
  | +0x50 | HostPlayer | 199470 | |
  | +0x68 | TakeOver | 198F30 | |

- Nothing about a Local Only object is ever sent. A SenderObjID parameter aborts the send if the object isn't HostedHere (4B21B0), and the receiver maps Local Only ids to 0 (199160).
- No Thief data (dark.gam, t1fdark.gam, the missions) sets NetworkCategory, so everything except what our DML marks is Local Only. SS2's shock2.gam marks all of `Physical` (plus SFX, rooms, traps, markers, player, avatar) Hosted, with Local Only exceptions only for effects.

## Frob pickup path

1. 41DE90 / 41E220 call 460A20. That sends **FrobReq** to the object's host, or runs it locally.
2. The handler is 460580 then 460C50. World action Move calls 41FE20(obj, frobber).
3. **The gate at 41FEA6-41FEC7:** `if (!IsNetworkGame || HostedHere(obj))` take it, else call `41FBA0(0, frobber)`, which refuses. SS2R 48B860 has the identical gate.
4. 41FBA0 sends **FrobPickup** to the frobber's host.
5. 41F960 does TakeOver(obj), then ContainSys->Add(frobber, obj, 0, combine).

## Root causes

- **Broadheads can't be picked up:** they're Local Only, so after the sync HostedHere is 0 everywhere and the gate refuses. Dropped items and stuck arrows are affected the same way.
- **The host's pickup isn't seen by the client:** Local Only means each machine has its own copy. Even for Hosted objects there is no "now held" message. The other machine only learns about a pickup in two cases:
  - NewOwner;
  - Destroy, when the pickup merges into an existing stack.

  Phys Deregister (518D20) is skipped while an object is contained.
- **The water arrow:** both players picked it up, which contradicts the code. Next time, log category, IsProxy and synchDone at the moment of pickup.

## Fixes

- **A. Data plus script (recommended):**
  1. In DML, add metaprop `TFC_NetHosted` with NetworkCategory = Hosted (optionally Heartbeat 1000).
  2. At sim start, a script adds it on both copies to every uncontained, non-Creature object whose FrobInfo World Action includes Move.
  3. For first-of-a-kind pickups, broadcast a "held" message so the other copy hides its object.
- **Never mark archetypes that players carry at load as Hosted** (Projectile, Key, Potions, Physical, and so on). At FinishSynch (4AF680) the client claims every proxy in its inventory and sends PlyrCont. The host's handler 4A8810 then moves those ids, which are the host's own inventory from the same save, into the client's avatar.
- **B. Native, 2 bytes:**

  | RVA | Original | Patched | Effect |
  |---|---|---|---|
  | 41FEBB | `FF 50 40` | `FF 50 38` | calls IsProxy instead of HostedHere |
  | 41FEC0 | `75 24` | `74 24` | `jne` becomes `je` |

  The gate becomes `!IsNetworkGame || !IsProxy(obj)`: Local Only and hosted-here objects pass, proxies are refused. Bytes from 41FEB3: `48 8B 03 8B D5 48 8B CB FF 50 40 85 C0 75 24` (verified). This fixes the broadheads, dropped items and stuck arrows, but not the host-to-client pickup sync.
- **Risks:**
  - Carrying bodies (Creature is Hosted and has world action Move).
  - Runtime stack splits creating Hosted objects.
  - The IsLoot Hosted metaprop if a save has loot inside Garrett.
