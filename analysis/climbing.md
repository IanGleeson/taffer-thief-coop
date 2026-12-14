# Partner avatar climbing (research, 14 December 2026)

Read-only research (Ghidra on Thief1Remastered.exe, build 6B1C7F6F; addresses below are the Ghidra project's
build, look them up again with sigs/make_sigs.py before patching).

## What happens today

The engine already sends the climbing state: every player ghost update carries the sender's player mode byte
(ghost +0x2C). The pose picker FUN_140193AF0 (hooked by GhostTagsHook in dxgi_proxy.c) maps it to tags:

| mode | still | moving |
|---|---|---|
| 0 stand, 2/4/5/7 (via 0x10) | "stand" / "idlegesture" | "locomote" (+ locourgent / direction 1, 2, 4) |
| 1 crouch | "stand, crouching" | "locomote, crouching" |
| 3 climb | "stand" | "locomote, climbing" |
| 6 jump | "jumping" | "jumping, locourgent, direction 3" |
| 8-13 lean | "stand,leaningleft/right/forward" | |

thief.kpf motiondb.bin has NO "Climbing" tag (strings checked), so on a ladder or rope the avatar stands
upright in the air (still) or plays the best "locomote" match (walks in the air) while it rises. Humanoid NPCs
never climb; the only climb motions are first-person arm motions (garclimb, garclimbend in dark.gam).
`Physics.GetClimbingObject` (Athlon review) isn't needed to know THAT the partner climbs; it could still help
to face the avatar toward the ladder or rope.

## Motion files

`motions/<name>.mi` (motion info) + `motions/<name>_.mc` (data), loose in thief.kpf (621 + 624); thiefee.kpf
replaces 109 .mc files, t1fixed.kpf adds BH111048 / BH111o48 and ITS OWN motiondb.bin.

.mi (BH111001, 364 bytes):
- +0x00 int type (0), +0x04 int joint mask (0xFFFFF = 20 joints), +0x08 float frame count (55.0),
  +0x0C int frame rate (30), +0x10 int (0 / 62), +0x14 name (zero padded, up to +0x60)
- +0x60 int component count (16), +0x64 int, +0x68 int flag count (AP111000: 6), +0x6C int
- +0x70 components, 12 bytes each: (int type, int joint, int handle = index). type 1 = position (joint 8 =
  butt, 12 bytes per frame), type 0 = rotation (quaternion, 16 bytes per frame)
- then flags, 8 bytes each (int frame, int flags; AP111000: frames 21/40/60/80/101/120, flag 0x40)

_.mc: int component count, then one offset per component, then the data at those offsets (frame count x 12
or 16 bytes per component).

Joint numbers (Dark humanoid, to confirm in game): 0 LToe 1 RToe 2 LAnkle 3 RAnkle 4 LKnee 5 RKnee 6 LHip 7 RHip
8 Butt 9 Neck 10 LShldr 11 RShldr 12 LElbow 13 RElbow 14 LWrist 15 RWrist 16 LFinger 17 RFinger 18 Abdomen 19 Head.
Consistent with BH111001: component 0 = position of joint 8, rotations of 2..15 and 18.

## motiondb.bin and why not to ship one

Header deadbeef "MotDBase" (version 1), 554 names ("+" + 16 bytes), 24 bytes of cached info per motion, then
the tag trees per actor and 0x30-byte schema records. Loader FUN_1400539C0: an FM/mod path's motiondb.bin or
mschema/motiondb.bin first, else resname_base; then cMotionSet::Load (vt+0x68, global [0x14F71A0D0]) and
cMotionDatabase::Load (vt+0x20, 0x52BD0, global [0x14F71A0D8]).

Shipping a whole motiondb.bin in tfcoop.kpf would replace T1Fixed's (or be replaced by it, by mod order).
DromEd 1.27 can dump (`dump_motion_schemas`) and rebuild (`build_motion_database`, mschema/*.mtg) it, but the
file route still clashes with T1Fixed. The exe has no .mtg builder.

## The run-time route (recommended)

The game still has the builder interface that DromEd's build uses:

- cMotionDatabase vt+0x30 (0x52D20) RegisterTag(name, flags): looks the tag up in the hash at +0x58; adds it to
  the tag database (+0xA8, vt+0x10) when missing.
- cMotionDatabase vt+0x38 (0x52DB0) AddSchema(desc): desc fields read: +0x10 int (archetype given by name),
  +0x14 archetype name, +0x24 archetype id, +0x28 actor index (< db+0xA4), +0x2C tag count, +0x30 tags
  (0x14 each: name[16], int value), +0x38 motion count, +0x40 motions (0x28 each: name[16], info at +0x10),
  +0x48/+0x4C time warp / duration, +0x50/+0x54 stretch / distance. Appends a 0x30 schema record (+0x98) and
  inserts the key set into the actor's tag tree (+0xA8 vt+8). Unregistered tags (-10000000) are skipped.
- cMotionSet vt+0x98 (0x56F50) GetOrAddMotion(name, info, &num): a new name is APPENDED (array +8, count +0x10,
  name hash +0x30) and motions/<name>.mi is loaded through the resource system ("Binary", "motions/").

So the proxy can, after the database is loaded: RegisterTag("Climbing"), then AddSchema for the humanoid actor
with tags {Locomote, Climbing} -> our looping motion, and {Stand, Climbing} -> a held pose, motion files in
tfcoop.kpf. GhostTagsHook returns "stand, climbing" for a still climbing player (the original says "stand").
Nothing is replaced on disk; T1Fixed's database stays as loaded; single player is untouched (proxy only runs
with co-op).

Still to find: the humanoid actor index (expected 0), the info block for a new motion (0x18 bytes, from our .mi),
whether the database is reloaded later (then add again; check the schema count at +0xA0), and the exact
RegisterTag arguments.

## The motion itself

Written by a Python generator (like the custom item models): components copied from a humanoid motion
(position of the butt + joint rotations), keyframes from existing poses (arms raised from an overhead attack
frame, legs from a crouch / step frame), hands and feet alternating, slerped, 30 fps, about 1 s per cycle.
Checked in game with `tfcoop_avtags hold locomote, climbing` on the partner avatar (avanim harness), then a
real climb on the Bafford ladder (-46.5, -101.85, 12, from the routes probe) and a rope arrow.

## Built (proxy v30, 14 December 2026): what it took

Five things the editor's builder path doesn't do, each found with a run:

1. **Tag ids** (run cl2): AddSchema files keys under the database's own tag numbers; loading remaps the trees to the
   global tag registry (0x4845F0 GetOrCreate(name, 1), id at +0x18), which requests use. Our name-map entries
   (db+0x40: +4 first id, +8 entries, +0x10 count; entry = name[16] + id at +0x10) get the registry ids before
   AddSchema; the tag info array (tagdb +0x18, 8 bytes {int flag, float weight}, count +0x20) grows past them
   (tagdb vt+0x10 AddTagInfo); the action-tag bit table is rebuilt with tagdb vt+0x38(tagdb, db+0x78)
   (db+0x78 = &db+0x40, set by the constructor 0x53750). Our tags have flag 1 (like Stand / Locomote).
2. **Controller** (runs cl3-cl9): the coordinator (ghost+0x70, vt+0x28 BuildPlan 0x52100) plays a schema with the
   controller of its archetype object (record flag bit 0, record +8); without it the default controller, which
   can't play a human motion; the "stand" controller keeps the idle. Ours copy flag bit 0, archetype and archetype
   object from the human "receivewound" schema (209: archetype 0, object -1352).
3. **Handle list** (run cl11: maneuver ended as it began): a loaded schema record (0x30) has a second list at +0x24
   (count +0x2C) = the motions' player handles (motion set vt+0x78: set+0x14[number]); AddSchema leaves it empty.
4. **Player slot** (run cl13): the motion player's array (0x94B830 register, used/cap globals) is sized at load to
   the motion count and full. So our two motions join the set at the end of ITS load: an entry detour on
   0x56930 (sizes the player, gives every motion with data a handle) calls GetOrAddMotion for them first.
   The proxy loads 13 s before the motion set (run cl14).
5. **.mi layout** (runs cl14-cl17: T-pose / invisible, even a byte copy of BH111001): GetOrAddMotion parses the
   64-bit sMotionInfo (count +0x60, ptr +0x68, flag count +0x70, ptr +0x78, components from +0x80); thief.kpf's
   .mi files are the 32-bit layout (components from +0x70) and are never read that way (the game's own infos come
   from motiondb.bin). make_climb.py writes the 64-bit layout. The .mc format is unchanged.

Motion maths (make_climb.py): stored quaternions are w-first and the conjugate of the usual rotation; +x forward,
+y left, +z up; bind pose = T-pose; local = conj(parent world) * world; limb poses blended by direction (blending
the rotations swung the arms out sideways).

Verified: posing test (coop_run `menu avanim test=climbpose phases=10`) and a hands-on climb by the user on the
Bafford sewer ladder (coop_run `menu manual shots test=climbreal`): the host saw the partner's avatar climb hand
over hand and hang. The avatar faces the partner's view (looking round on a ladder turns it); legs stay nearly
straight (the knee lift is small).

## Facing and timing (runs cl20, crh3)

- The ghost turns a player's avatar to the partner's view. Ghost state (received +0x0C, predicted +0x3C; 0x30 bytes):
  pos +0, velocity +0xC, heading (16-bit, 0 = +x, counter-clockwise) +0x1C, its turn rate +0x1A, flags byte +0x1E
  (steering 0x1918D0). GhostProcessRemote 0x193F10 steers first, then calls the picker (our hook), so headings set in
  the hook and after each received heartbeat (GhostRecvWrap) are what the next frame steers to.
- Script: rolling scan of archetype "climbable" (400 ids per 0.25 s), nearest to the partner's avatar within 3.5 ft
  across the ground -> tfcoop_climbto x y. (Physics.GetClimbingObject wants an `object` instance as its 2nd argument;
  with one it returned a null object even while climbing - not used.)
- The game's moving/still for a climbing player flickers every 0.2-0.6 s: the loop holds 0.5 s after the last moving.
