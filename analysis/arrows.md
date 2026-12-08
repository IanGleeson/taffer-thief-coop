# Fired arrows in a network game (static analysis, 8 December 2026)

Thief1Remastered.exe 1.1.7314 plus gen-windows-x86_64.dll (imported into the Ghidra project copy `ghidra_proj_b`). Decompiles were in the session scratchpad (`crash\arr\a*.c`, `g*.c`).

## Path of a player's arrow

1. **Bow release (0x454BB0):** the player launcher 0x1A4DE0 runs on the nocked arrow, which was split off the inventory stack by cloning (0x4554C0, 0x45A810). The clone is **Local Only**, because no Thief data sets NetworkCategory. **0x1A4DE0 sends no FireProj or ProjTraj.** Only the AI launcher 0x4DBA90 does.
2. **Collision:**
   - 0x4F5BB0 hands the CollisionType callbacks (0x4DB530, 0x4DB430) to 0x506A70.
   - 0x506A70 sends the script message `PhysCollision`, but skips scripts when the arrow is a proxy.
   - A reply of 3 means Slay (the arrow is destroyed). A reply of 4 means stick (0x518D20 makes it non-physical).
3. **Scripts (gen.dll):**
   - `CollisionStick::OnPhysCollision` (0x262B0) replies `ShouldStick(collObj) ? 4 : 3`.
   - ShouldStick (0x25D70) needs CanAttach on the object hit. Terrain inherits CanAttach from its material: only MatWood, MatCarpet and MatVegetation have it. Immobile non-door objects stick only at random, and movable objects or creatures never do.
   - `DeployRope` (0x31820) creates `RopeArrowRope` only when ShouldStick is true.
4. **Every network check on this path asks "is it a proxy or hosted?"** For a Local Only arrow on the host, all of them take the single-player branch.

## Conclusions

- On the host, arrows should behave exactly as in single player. **The vanishing broadhead and rope arrow most likely hit a surface without CanAttach.** Many beams and doors that look wooden are objects that never stick. This is a judgement call; check it in single player at the same spot.
- **The real co-op gap:** player shots are never sent to the other machine, so neither player sees the other's arrows or ropes. Guard arrows do arrive on the client, as independent local copies (`LocalCopy` = 1).
- **The user's mods are not involved.** Flare and vine arrows only change their own archetypes. Vine arrows temporarily give CanAttach to stone, tile and metal, which makes sticking more likely, not less.

## Fix options

- **Do not** give projectiles NetworkCategory Hosted. On the client the proxy arrow would get no PhysCollision, no Slay and no local Destroy. The rope would exist only on the host, and there would be extra ghost traffic.
- **Recommended:** copy the engine's FireProj model, so each machine simulates its own local copy and the stick and rope scripts run on both.
  - **Native:** after 0x1A4DE0 returns an arrow, send FireProj like the AI launcher does at 0x4DC3E3, using `(*(void***)0x14F722BA8)[1](msg, 0, launcher, archetype, flags, (double)power, &pos, &facing, &vel)`. Send the archetype and clear flag bit 8. With bit 8 set, the receiver calls `IAIManager+0x70(PlayerObj)`, and on the client that is the wrong Garrett. The receiver's handler 0x4DB770 → 0x4DB810 creates the copy and sets LocalCopy.
  - **Script:** broadcast {archetype, pos, facing, velocity}. The receiver runs BeginCreate, Teleport, SetVelocity and EndCreate.
- **Side issue:** Garrett is Hosted, so the client's own Garrett might count as a proxy. If so, script messages to it are dropped (0x9675F0) and damage is suppressed. The probe's "me IsProxy" line has always shown false so far.
