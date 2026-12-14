# Partner avatar: skins, weapons, attack and carry animations (research, 9 December 2026)

Static research (Ghidra on Thief1Remastered.exe and SystemShock2Remastered.exe, archive listings), then three in-game runs (av1-av3, below).

## Test results (runs av1-av3, test=avanim + coop_run `avanim [phases=N]`)

Harness: the client steps 8 ft ahead, the host stands 7 ft in front of it looking back and tries one thing every 3 s on the client's avatar (TfcAvAnimTick, list ::TFC_AVANIM); proxy test command `tfcoop_avtags once|hold|off <tags>` makes the partner's avatar play tags through GhostTagsHook. Pictures: %TEMP%\tfcoop_runs\av3_av_pNNa/b.png.

Works:
- Attacks need the actor tag: "meleecombat, attack, direction 0|5|6, withsword" and "meleecombat, attack, specialattack, withsword" all play full sword swings (side slash, high swing, low swing, overhead). Without "withsword" nothing matches (sword NPCs carry MotActorTagList "WithSword 0", archers "WithBow 0", in dark.gam).
- "meleecombat, block, withsword" (block), "stand, meleecombat, withsword" (guard stance), "receivewound, withsword" and "meleecombat, receivewound, withsword" (hit flinches), "crumple, knockout, withsword" (falls), "rangedcombat, withbow" (full bow draw and aim), "locomote, withtray" (walk, arm forward).
- A one-shot motion must be protected until it ends: the original picker cuts it off with "stand" on the next frame (av1/av2 showed nothing for "once" tags). The hook now returns "no new motion" until motionDone.
- ModelName set on the live avatar takes effect at once: thiefsw -> expgarsw (HD Garrett, sword) -> expgarb (HD Garrett, bow + quiver). Property.Get still returns the previous name right after the set. expgar (no weapon) is the old low-poly model.
- CreatureAttachment link to the avatar works with an integer Joint (0 N/A, 1 Head, 2 Neck, 3 Abdomen, 4 Butt, 5/6 L/R Shoulder, 7/8 Elbow, 9/10 Wrist, 11/12 Fingers, 13/14 Hip, 15/16 Knee, 17/18 Ankle, 19/20 Toe, 21 Tail). A name string sets 0. A Marker with ModelName blacjack at joint 10 shows behind the hand: needs rel pos/rot. An attached mguard mesh renders unposed.
- StartWindup / StartAttack / EndAttack reach the PLAYER's script (OnStartWindup etc. on Garrett) for every sword swing, from 0. Sender side needs no exe hook.
- Puppet service exists in Squirrel; Puppet.PlayMotion(avatar, "humdrink") returned true but showed nothing (the ghost's motion coordinator owns the avatar).

Doesn't work (yet):
- MeshTex: Property.Set on its fields leaves them empty (duplicate field labels?); Property.CopyFrom from a DML archetype fills it (ND-plsword -> TFC_pink) but the sword stays unchanged on screen. Recolours would need mesh copies with renamed material names instead (plain strings in the LGMM .bin), untested.
- MotActorTagList via Property.SetSimple: not possessed afterwards. Not needed: add "withsword"/"withbow" to the requested tags.
- "stand, withtray": nothing.

## What the avatar is today

`Default Avatar` (tfcoop/dbmods/zz_coop_avatars.dml) is a Humanoid creature with the NPC thief mesh `thiefsw`. The engine's player-ghost code moves it and picks its motion from the sender's player mode and speed (FUN_140193AF0): stand / idlegesture / locomote (+direction, locourgent) / crouching / climbing / leaning / jumping. Our GhostTagsHook (dxgi_proxy.c) adds "crumple, die" for a dead player and for bodies.

It never plays an attack, a bow draw, or anything for carrying a body, because Thief sends none of that (below). The sword in the screenshots is part of the `thiefsw` mesh and just hangs from the hand.

## The engine already has the plumbing (from SS2), Thief leaves it empty

| Piece | Where | What it does | Thief |
|---|---|---|---|
| GhostNotify(obj, bits) | 0x18F2C0 | ORs action bits into the local ghost (+0xCC) | Called only with 1 (an AI's death, 0x3D9160) and 0x10/0x20 (physics). Never 4 or 8. |
| Action hook `[0xF71EAB8]` (obj, mode, bit) -> motion number | read in heartbeat build 0x194C60 | Sender turns bit 1/2/4/8 into a motion number, sent in the heartbeat; receiver plays that motion (0x193650 with empty tags plays ghost+0x78) | NULL |
| Weapon hook `[0xF71EAB0]` (obj, weapon) | 0x18EFA0, 0x191000, GhostRecvHeartbeat 0x191FD0 | Receiver is told when the sender's weapon byte (local ghost +4) changes (heartbeat flag 0x200, byte +0x21) | NULL, and nothing sets the weapon byte |
| Physics hook `[0xF71EAA8]` | GhostProcessRemote 0x193F10 | | NULL |

SS2's versions (installed by 0x4B01F0):
- Action hook 0x510410: bit 1 -> "crumple", 2 -> "receivewound", 4 -> "attack, meleecombat, direction 0" (or direction 5), 8 -> "rangedcombat" ("rangedcombat, crouching" when crouched). It looks the tags up in the motion database together with "Player" and returns the motion number.
- Weapon hook 0x5103C0 -> 0x512170 attaches a weapon model to the avatar; 0x512030 maps the weapon archetype name to an index from a table ("Pistol", ...).

## Motions Thief's humanoids have (exe strings + motiondb.bin)

AI melee (the strings the AI combat code builds): `MeleeCombat 0,Attack 0,Direction 0` / `Direction 5` / `Direction 6`, `MeleeCombat 0,Attack 0,SpecialAttack 0`, `MeleeCombat 0,Block 0`, `Stand 0,MeleeCombat 0`, `MeleeCombat 0,ReceiveWound 0`, `Locomote 0,MeleeCombat 0,Direction n`. Also `Crumple 0,KnockOut 0`, `Crumple 0,Die 0`, `ReceiveWound 0, SevereWound 0`.

Tag names in the DB also include RangedCombat, WithBow, ItemBow, WithSword, ItemSword, ReadyItem, BlackJack, Hammer, WithTray, AtChest, AtWaist, Unarmed. Bow motion names: d99bbegn / d99bdown / d99brelx, GABaim, bowFlex.

No third-person body-carry motion exists. PlyrBodyCarry / PlyrCorpseCarry are first-person arm motions (playarm skeleton); `carry5.bin` is the first-person carry arm.

## Script and property facts that help

- Script messages `StartWindup`, `StartAttack`, `EndAttack` (sAttackMsg) exist. If they reach Squirrel on the player or the weapon, the sender needs no exe hook to notice a swing. To verify.
- `Puppet` service with `PlayMotion(obj, motionName)` / `GetMotion` (cPuppetSrv). Plays a motion by name on a creature. To verify from Squirrel.
- `CreatureAttachment` link (sCreatureAttachInfo: Joint, relative transform, Rot Mode, "Is Weapon?"): attach an object to a creature joint.
- `MeshTex` property ("texture in model" -> "replace with"): swaps a mesh texture per object. A skin can be a texture swap without copying meshes.
- `net_avatar` config: the archetype each player sends at sync (otherwise "Default Avatar <n>"). A per-player skin archetype can ride on this.

## Models

HD remaster meshes (mods/thiefee.kpf, same biped skeleton, all play the humanoid motions):

| Mesh | Look | Weapon in mesh | HD textures |
|---|---|---|---|
| expgarsw | Garrett | sword | ND-thief, ND-plsword |
| expgarb | Garrett | bow + quiver | ND-thiefbow, ND-bow, ND-mshquiver |
| thiefsw | purple-hood thief (today's avatar) | sword | ND-thiefpsw |
| thiefbow | thief | bow + quiver | ND-thiefpurp |
| mguard / bowman2 | city guard | sword / bow | ND-newguard, ND-ghead |
| opguarsw / opguabow | Bafford/opera guard | sword / bow | ND-opguard |
| magswgu / magbowgu | mage guard | sword / bow | ND-magswgu |
| exphamw2 (+ hambow) | Hammerite | hammer / bow | ND-hamold |
| expserv2, unthglm, actorm ... | servants, commoners | none | |

`expgar` (Garrett, no weapon) exists only low-poly (thief.kpf), not in the HD set. Weapon object models: obj/sword.bin, obj/BLACJACK.BIN, obj/bow.bin.

## Options

1. Attack and bow motions (sender: notice the swing / draw; receiver: play the motion)
   - a. Our own route, reuses what already works: sender's script or a proxy hook notices the swing, sends a message; receiver's GhostTagsHook returns "meleecombat, attack, direction 0/5/6" (or the bow tags) once for that player's ghost. Same path that already plays "crumple, die".
   - b. Native route: GhostNotify(player, 4 or 8) on the sender plus our own `[0xF71EAB8]` that turns the bit into a motion number. Sends inside the heartbeat, no extra message, but needs the motion-DB query function found in T1R.
   - Blackjack: no AI blackjack swing, so use the overhead sword swing ("direction 0") with the blackjack attached.
2. Weapon in hand: switch between the sword and bow mesh variants of the chosen skin, or keep one mesh, hide its baked sword with MeshTex (ND-plsword -> a transparent texture) and attach sword / blackjack / bow objects with CreatureAttachment. Second way also covers the blackjack and "nothing in hand".
3. Carrying a body: observer-side stand-in body (local object, the carried guard's model) attached to the avatar's shoulder with CreatureAttachment, posed limp with Puppet.PlayMotion (KO or death fall end frame). Carrier pose: try `WithTray` stand/locomote (servant carrying a tray: both arms forward), else normal walk. Authoring a new carry motion means writing .mi/.mc files and adding them to motiondb.bin: possible, much bigger job.
4. Skins: archetypes "TFC Skin <name>" under Default Avatar (ModelName + MeshTex), chosen per player in the Co-op settings, sent through net_avatar or our session messages. Recolours = new textures in our kpf (mesh/txt16, with a .mtl like the ND ones) plus MeshTex.

## First test run (cheap, answers most open questions)

Harness command that makes the partner's avatar play a list of tag sets in turn, a screenshot each: the attack directions, block, rangedcombat + bow motions, WithTray stand/locomote, ReadyItem. Same run: Puppet.PlayMotion from Squirrel, a CreatureAttachment sword/blackjack on the hand joint, MeshTex hiding ND-plsword, changing ModelName on the live avatar (expgarsw <-> expgarb), and whether StartAttack / StartWindup reach a Squirrel script.

## Built (v17 work in progress, 9 December 2026, uncommitted)

- Skins: `make_skins.py` writes recoloured HD mesh copies (tfcoop/mesh/tc*.bin/.cal: the cloth texture's 16-byte material name renamed) and textures (mesh/txt16/TC-*.png + the original .mtl), the skin table `sq_scripts/zz_coop_skins.nut` and the Settings page choices in coop.lua (between the skins markers). 11 skins: Garrett (+ crimson, midnight blue, forest green, ash grey), purple-hooded thief (+ red hood), City watch, Bafford's guard, Mage tower guard, Hammerite (exphams4; bow = old low-poly hambow). Gallery: %TEMP%\tfcoop_runs\sk1_gallery.png (test=skins). Dropped: City watch "red" (its texture is lavender in game: came out pink). build.py now packages `mesh/`. 7.2 MB of PNG: DDS would be smaller.
- Setting `skin` (each player's own): tfc_session.c (S.skin, SkinOk, load/save/Put/CmdSet), coop.lua row "How you look to the other player", config/tp_coop.json default "garrett". The script reads it at load (TfcDeathApply -> ::TfcAv.skin).
- Avatar state: each player sends TfcAvState "<skin> <none|sword|blackjack|bow>" (weapon from DarkUI.InvWeapon's archetype chain names; polled every 0.25 s, re-sent every 5 s); the receiver's TfcAvatar sets the skin's sword or bow model. Default Avatar model is now expgarsw.
- Swings: OnStartWindup/OnStartAttack/OnEndAttack on the player -> TfcAvAct; receiver: windup = hold "stand, meleecombat, <tags>" (bow: hold "rangedcombat, withbow"), attack = once "meleecombat, attack, direction 0/5/6 (rotating), <tags>" (blackjack: specialattack = overhead; bow: off), end after a windup without attack = off. Run sw2: all relayed, pictures %TEMP%\tfcoop_runs\sw2_sheet.png.
- Carry look experiment (test=carrylook, run cl2): a local copy of a guard (BeginCreate + NetworkCategory 0, knocked out with ActReact.Stimulate, Physics.DeregisterModel) attached by CreatureAttachment keeps its knocked-out pose and follows the joint. Joint 5 (left shoulder) and 2 (neck) read as a body over the shoulders; 6 and 3 clip. No offset: the link's relative transform isn't in the sdesc (only Joint, Rot Mode, Is Weapon?); a proxy write into the link data would allow placement. Not built into play yet: waiting for the user's look decision.
- Open: blackjack shown as the sword model (attachment needs an offset baked or written by the proxy); hold-motions freeze the legs while walking.

## Batch: waist sword, sounds, flinch, Hammerite bow, outfit x colour (9 December 2026, runs pr5-pr6, sw7-sw8, sk6-sk7, st3, cb24)

- Waist sword: `swordsbr` on joint 4 (pelvis) with attachxf "0.1 0.35 0 0 -45 0" hangs slanted at the left hip (pr6); shown whenever the hand holds anything but the sword (slot "belt").
- Hammerite bow form: his sword mesh with the sword hidden, and the game's HD `bow` attached to the left wrist (joint 9, no offset) only while he draws - at rest the attached bow sticks out sideways (pr6).
- Sounds: schemas sword_swing_S/M/L, bjack_swing, bow_begin, bowtwang_player exist (dark.gam); Sound.PlaySchemaAtObject(av, schema, av) returns true (pr5). Not heard by a person yet.
- Flinch: the player's OnDamage -> TfcAvAct "hit" -> once "receivewound, withsword" (sw8).
- DXT1: Pillow 13 writes DXT1/DXT5 (not BC7); a DXT1 texture loads through OTxtRepr (pr5).
- Outfit x colour: two settings (skin = outfit, colour), session code + Settings rows; the colour row cycles only the colours the outfit takes; look key "<outfit>[_<colour>]". Masks: "cool" (Garrett, thief, guards) and "red" for the Hammerite (hue 325-14, s > 0.35, his face area excluded, colours not brightened); bright outfits (watch, mage guards) get a darker crimson (pure light red is pink); Bafford's guard has no colours (warm brown cloth like skin).
- Settings focus: rows have ids; coop.cycle notes the row; after the redraw the row gets the focus back (st3: Enter twice moved two outfits).
- Carry: the host no longer clears the stand-in when the partner's drop arrives; on a failed drop the partner's state still says "0" for a moment, so the stand-in is recreated once (cb24).

## Probes and rebuild (later 9 December 2026, runs pr1-pr4, sw4-sw6, sk4-sk5)

- Combat walks: "locomote, meleecombat, withsword" = an ordinary walk with the sword low, "+ locourgent" a run, "+ direction 1" a sidestep with the sword out; "locomote, withbow" walks holding the bow; "locomote, rangedcombat, withbow" matches nothing. Used: while the partner moves (avatar position over ~1.4 ft/s between our 0.25 s polls), a wind-up or draw plays no stance and a held stance is let go; the swing itself still plays.
- MeshTex: no effect with any name form ("ND-thief.psd", path, ".png"). Material alpha in the KEX block: ignored. KEX material record: name[20], float alpha at +20, ..., then flag, first index, index count; the u32 pair before a name belongs to the previous material.
- OTxtRepr0/1 work on meshes whose materials are named replace0/replace1, with a FULL path ("mesh/txt16/TC-gsbthie"; the bare name shows magenta). TFC_none (.mtl "blend ZERO ONE") and a fully transparent PNG both hide a material.
- Blackjack: obj model "blacjack" (HD, ND-blackjack) on a local-only Marker attached at joint 10 (right wrist) with no offset sits in the hand and follows the overhead swing. A sword at the left hip (joint 13, "swordsbr", no offset) hangs hilt forward, blade down and back, but moves with the thigh.
- Rebuilt: make_skins.py now writes one replace0/replace1 copy per base mesh (tcgars/tcgarb, tcthfs/b, tcgrds/b, tcbafs/b, tcmags/b, tchams; Hammerite bow = old hambow untouched) and recolour textures only; the skin table rows carry the cloth texture path per mesh. TfcAvLook sets ModelName (always: Property.Get returns the old name for a while), OTxtRepr0, OTxtRepr1 and the held object. 6.2 MB instead of 7.2.
- Found in the gallery: the partner's own 5-second state message overwrote the look under test (test=skins now ignores it).

## Carried body and skin previews (later 9 December 2026, uncommitted)

- Attachment placement: proxy `tfcoop_attachxf <link> x y z heading pitch bank` writes the CreatureAttachment link data (relation [0x1507D80], IRelation vt+0x68 GetData: int joint, ushort flags at +6, float rot[9] at +8, pos[3] at +0x2C; the per-frame placement 0x3FAE0 reads them every frame). Abdomen-joint axes (run cf1): x forward, y left, z up; heading 90 lays a lying body across the shoulders.
- Pose for a creature with no AI: proxy `tfcoop_pose <obj> <tags>` does what GhostProcessRemote does: coordinator 0x51E40(3), bind vt+0x18(creature from manager [0x19D4350] +0x168 index / +0x148 table +8), mode 0x40410(obj, 3), then the play function 0x193650 with a zeroed 0xE8 record holding obj at +0 and the coordinator at +0x70. Records are keyed by creature pointer. Puppet.PlayMotion does nothing on such a creature (run cp3); Puppet.GetMotion takes no object.
- Stand-in: DML archetype TFC_BodyStandIn (Object + Creature Humanoid + ExtraLight), created LOCAL ONLY (BeginCreate, NetworkCategory 0, EndCreate) with the carried body's ModelName, posed "crumple, knockout, withsword", kept 60 ft below while it falls, then physics removed (the pose gives creature physics back; attached, it pushed the avatar) and attached at joint 3 with "-0.45 0 1.6 90 0 180" (across the shoulders, face down). No AI: guards can't "find" it (T1R has Notices Bodies / Found body). Each player's TfcAvState now carries the body it holds ("<skin> <weapon> <body>"); the other copy shows / removes the stand-in; the host also removes it when the partner's drop arrives, before throwing the body from the avatar. Timers don't fire on the avatar (a proxy): the attach is done by our player's 0.25 s poll. Run cs1 (test=carryshow): front, side and back pictures, gone after the drop.
- The "carry bug" (runs ca4-cb21: after the client's drop its player fell out of the world, mission breach goals fired) was the TEST: test=carry teleports each player to look at the dropped body (t19, fixed spot 6 ft back along heading 35.5), and from the client's current start spot that point is inside solid geometry (a raycast starting inside a solid sees no wall). Fixed in the test: tries 8 headings x 3 distances, needs a clear line from the body and floor below with the downward ray starting 2 ft higher, and keeps the player's height above the floor (run cb22: client stays at z -5). The committed v16 test had the same flaw; cb19 passed only because the client started elsewhere.
- Real bug found on the way, fixed: a second stand-in could get the id AND the memory of the destroyed first one, and tfcoop_pose reused the old coordinator, so it stayed in its default pose (upside down once attached). tfcoop_pose now makes a fresh coordinator every call (run cb23: all stand-ins posed).
- "No room" on a partner's drop is the designed fallback (the body back in their hands, as in single-player against an obstacle); the stand-in disappears for ~0.75 s then (removed when the drop arrives, back when the body is).
- Skin previews: make_skins.py `previews <run>` cuts the sword and bow shots of a test=skins run (partner marker off for it) into tfcoop/local/menu/skins/<key>.png (300x230); the Settings page shows the chosen one under the rows (coop_skinprev, help text beside it). Run st2 (pages skinpage). Keyboard: after Enter changes a row, the redraw drops focus (a second Enter does nothing).

## Carrying and the bow (proxy v31, 14 December 2026; runs cb1-cb5, ch1-ch5)

Same pipeline as climbing (analysis/climbing.md): motions written by `make_poses.py`, added to the loaded motion database by the proxy (table `g_avMots`, 15 motions, all with the "receivewound" controller), asked for by GhostTagsHook.

- Style: `tfcoop_avstyle carry|bow|off` (script: TfcAvStyleTick, from the 0.25 s poll). The hook calls the game's picker and swaps "stand"/"idlegesture" for tfccstnd / tfcbstnd and "locomote" for tfccwalk / tfcbwalk (still after 0.3 s without moving); "crouching", "jumping", "leaning", "climbing" pass through. A style change or `avtags off` asks the picker again with motionDone=1, so the change shows at once. Carry wins over bow; the bow style only for skins whose mesh holds a bow (not the Hammerite).
- Bow: the drawn bow is BH313001 (the archers' draw: turns side-on, ~86 deg, left arm along the view, bow upright). Aimed holds turn its last frame about the world axis across the aim (60% at the abdomen, 40% at the neck and both shoulders). The bow's axis in the left wrist's frame comes from that frame; the rest hold keeps it upright with the forearm forward (two-vector frame, a plain arc tilted it 45 deg). The drawer's script sends `windup <deg up>` and `aim <deg up>` (6 deg steps) in TfcAvAct; the receiver plays `seq tfcbdraw|tfcaimN`, then `then tfcaimN`. Camera.GetFacing().y is pitch, positive looking down; mouse ~65 units a degree in the harness.
- Walk loop: BH111040 + BH111041 (16 + 15 frames, 2.5 ft root travel each) with the x travel removed; the ghost moves the avatar.
- Skeleton (skins' .cal): torso 0 = butt 8 with hips 6/7 at (0.3, +-0.36, -0.6) and abdomen 18 at (0.09, 0, 0.5); torso 1 = abdomen with neck 9 (0.06, 0, 1.35) and shoulders 10/11 (0.04, +-0.65, 1.0). Bind bone directions are not the plain axes: upper arm (-0.09, 0.96, -0.26), forearm (0.32, 0.94, 0.09), thigh (-0.03, -0.03, -1), shin (-0.05, 0, -1). `make_poses.py preview <png>` draws stick figures (front / side / top).
- Carried body: shape chosen by the user (cb2 shape: half the fold at the butt, half at the abdomen, attached `0 -0.75 1.3 180 0 0` on the abdomen joint). At y -0.5 it went through the carrier's neck. A pitch or bank in the attachment does nothing to a creature (run cb2: -35/-20/0/+20 identical); heading does. The stand-in shows the butt's turn differently from the preview (the upper body lies across the back, legs hang forward). A fold at the abdomen alone, attached further forward, hung like a sack (run cb4, not chosen).
- Head shake (ch1-ch5): only the carried head, fast. Not head tracking: CretHTrack ("Creature: Disable Head Track", global [0x19D4360] read in 0x450E0) gates only the turn toward a focus (cr+0x9dc, default the player camera), and value 0 skips it; but the skip path still eases the stored head turn (cr+0x9b0) toward the neck joint every frame through matrix -> quaternion -> slerp. Any fully upside-down head is a 180 deg rotation (z -> -z forces trace -1), where the quaternion's sign flips at random: the slerp swings the head. Fix: the neck lolls 40 deg sideways and tips back 30 deg; the head's turn is then ~137 deg in the body's frame and the world's. The knockout pose (head not inverted) never shook.
- CretPose ("Current Pose": Type (0 Tags / 1 Motion Name), Motion, Frac, Model scale, Ballistic) does not find our added motions: a stand-in posed that way showed a T-pose (run ch4).
- A stand-in keeps the last frame of its pose when the motion ends (run cb1); a re-pose every 8 s was tried while hunting the head shake and removed (each tfcoop_pose makes a new coordinator and the old one is never released).


## Swimming, lockpicking, reaching (proxy v34, 14 December 2026; runs up1, ur1-ur3)

Same pipeline (make_poses.py `write_swim_use`, two-bone IK `ik2` for hands and feet; `preview_use <png>` draws them). Six motions in g_avMots: tfctread / tfcswim (swim), tfcpick / tfcpickl (lock waist high / low), tfcreach / tfcreachl (once).

- Player mode 2 = swimming (verified ur1-ur3: "swim: avatar plays tfctread / tfcswim"). GhostTagsHook: mode 2 -> tfcswim while the game says "locomote" (0.5 s hold-over), else tfctread. While swimming or climbing, script holds (the sword's ready stance) are ignored and come back on land.
- The butt rotation (joint 8) IS a track of the template (rotations of joints 2-15 include 8). On land the stroke lies flat on the floor (up1: the SWIM_Z 0.6 lift doesn't show); in Bafford's cellar water (ur2) the treader's head is above the surface, the stroke lies at the surface, head a little under.
- Frob messages for hosted objects run on the HOST only: a door the client opens gives FrobWorldBegin on the host with Frobber = the client's avatar (ur1), none on the client. So the machine showing the frobber's avatar plays it itself; the frobber's own machine broadcasts TfcAvAct (both happen for host frobs: a reach within 1.5 s isn't played twice).
- Picking a lock: the lock gets NO FrobToolBegin/End and no PickStateChange (ur2, message probe TfcMsgProbe = OnMessage). It gets TweqComplete in bursts (~8 at 17 ms, every ~0.25 s) while worked on. TfcUseTweq: our player holds a PickSrc item within 8 ft -> "pick <dz>" (re-sent every second), no tweq for 1.5 s -> "unpick" (some locks take several goes; ur3: two holds, the pose held through the gap, let go when the door opened).
- Client lockpicking on a hosted door did nothing at all (ur1). Fixed in v35 (section below).
- Pickups: OnContainer (event 2 add / 4 combine) on our player; the item's position is gone by then (dz 0), so always the chest-high reach. Gear given in the first 6 s doesn't count.
- dz = target z - frobber z: door 0.74 (ur2/ur3); TFC_USE_LOW -2.0 still a guess for chests.
- test=usepose (avanim harness, phases=13): the motions on the avatar on land. test=usereal + coop_run `usereal`: host picks (two goes), opens, takes a flash bomb; client swims at water points (60,-28) / host (60,-40) from make_water_mist.py (ur1's guessed host spot was outside the map). tg.ps1 gained rdown / rup.


## The client picks locks; lock knobs (proxy v35, 14 December 2026; runs pc1-pc7)

- Tool frobs (0x460A20, old build) are routed by the TOOL's FrobHandler (property global DAT_14f7225c0; enum Host 0 -> FrobReq to the host, Local Only 1 -> handled here (0x460C50), All Machines 2). The client's lockpick (Local Only object) went to the host, which has no such object: nothing. Metaprop TFC_LocalTool (FrobHandler Local Only) on the lockpicks and keys a player carries (TfcMarkTools: at marking and on every pickup, co-op only).
- Lock picking is the PickLock service (StartPicking 0x444700, per-frame step 0x4442A0 from 0x4413B0's loop over the active picks, tool check 0x4437B0, pin advance 0x443F90, advanced locks 0x443A20; old build). No owner checks. The step stops at once when the lock has no PickState; StartPicking creates it, but on a proxy it only arrives back from the host later (pc2: first go dead, second go picked). The host adds PickState to every pickable lock at load (TfcPickStates). pc3: first go picked, unlocked + open on both copies.
- Knob: 0x443890 computes the angle (stage + pins picked / pins of the stage) and 0x470BC0 (RVA_LOCK_KNOB, live 0x471E80) sets the lock tweq's target; the lock tweq (0x470A20) DOES run on proxies (flags2 02, misc 0000: no host-only bit). Only the picker's copy sets angles, so the proxy hooks 0x470BC0 (6 bytes, xmm kept: frac in xmm1) and the scripts relay it (quest tp_coop_knobobj / tp_coop_knob x1000, TfcAvAct "knob", tfcoop_knob; angles outside 0..1.5 dropped). pc4 hit NaN angles: the test lock had Pins 0 (0/0); now 1 stage of 3 pins.
- The client's copy of a hosted lock delivers no TweqComplete to its scripts (pc6), so TfcUsePoll also counts our own knob angle (tp_coop_knobobj) as picking (pc7: host saw the client's avatar pick, knob turning, door open).
- Ghidra project = build 6B10AA78; live game = 6B1C7F6F (pick code +0x12C0 there). Map old -> live by the first bytes (pefile) or make_sigs.py.
