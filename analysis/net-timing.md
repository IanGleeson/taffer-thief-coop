# Net timing: what adds delay or stutter to co-op (static RE, Thief1Remastered.exe 1.1.7314)

Static only (Ghidra 12.2 headless + capstone), 2026-12-11. RVAs are image-relative. "Confirmed" = read in the
decompile or disassembly. "Guess" = an inference that needs a runtime check.

## 0. AI ownership handoff (live finding: guards moved to the client's local ghost table)

Confirmed chain:

| RVA | What |
|---|---|
| 0x3D5BC0 | AI ability goal-change hook (in 6 AI ability vtables: C98958, C98B90, C990E0, CA34D0, CA3708, CB7018 = combat-type abilities). When the goal owned by this ability becomes active, it reads the AI's link through relation `[0x1578C68]` (+0x88 GetSingleLink(ai), +0x58 Get -> dest) and calls IAINetServices slot +0x30 with (ai, linkDest). That link is the AI's target, so this fires when a guard starts attacking/chasing someone. |
| 0x3F05C0 | IAINetServices +0x30 (cAIManager vtable CA2FD0 slot 6) "hand this AI to that player". Checks in order: AI is in the manager list; if `this+0x44 & 1` the request is queued in `this+0x68` (deferred, same checks later); target is a player (`0x19FBA0`) and is not the local player (`[0xF71EB78]`); property **AI_NoHandoff** (`[0x1578D60]`, label "No Multiplayer Handoff", created in 0x3F98E0) is not set on the AI; IAINetServices +0x18 (networking on); config var **`ai_no_distribution`** is NOT defined (lookup `0x1409624A0(&0x141898DC0, ...)`); `objNet->+0x40(ai)` (hosted here). Then calls `(this-0x10)->vtbl+0x28`. |
| 0x3EF450 | cAIManager (vtable CA2F60 slot 5) transfer: objNet +0x78 (owner change), sends net msg **TransferAI** (descriptor 0xF410E0, flags 0 = guaranteed, handler 0x3EF250 on the receiver), sets AI_IsProxy=1 on this copy. The owner change then moves the ghost between tables (objNet owner-change listeners 0x509C60/0x509CE0 -> GhostAddRemote, 0x516180/0x516570 -> GhostAddLocal). |

So: an AI that goes into combat against the remote player (the client) is handed to the client. Not distance, not
periodic. Our body path (objNet +0x68 TakeOver, 0x18F3A0, 0x41F960) does not go through 0x3F05C0.

Ways to stop it (any one):
1. Exe patch 0x3F05C0: `48 89 5C 24 10` -> `31 C0 C3 90 90` (xor eax,eax; ret). Kills every AI distribution
   request, including deferred ones. Does not touch TakeOver.
2. Define config var `ai_no_distribution` (any value) before the mission: the check is a plain "is it defined".
3. Per AI: set property `AI_NoHandoff` true (script `Property.Set(ai, "AI_NoHandoff", true)`; untested name
   spelling for scripts).

## 1. Local ghost send policy (per 0x400 pass)

GhostLoop 0x18FDD0, msg 0x400: for every local ghost, `GhostSendLocal(ghost, dt)` with
`dt = g_ghostFrame / 1000.0` (`[0x19DAF54]` = last sim frame's ms, written in 0x1AC9C0; 1000.0 at 0xDACAA8). There
is no per-pass budget, priority or count limit. The 0x400 message data is ignored.

Ghost type = flags & 3: 1 = AI (CreateAI 0x3E7550: flags 0x41, rate 0.4 from float 0xDAC134, loaded at
0x3E7765 local / 0x3E77A0 remote), 2 = physics object, 3 = player (DoSynch 0x4AEAF6: flags 3, rate 0.2 from
0xDAC0A4). Flag 0x40 = take facing from the object and compute turn rate (0x194B10) instead of physics
rotational velocity. Flag 8 = "send full first" (set by GhostAddLocal, cleared after first send). 0x80000 /
0x100000 = don't send (dormant). Ghost +0xCC bits 0x10/0x20 are set by the AI networking component
(cAINetwork 0x3EF060 on alertness change, through 0x18F2C0): 0x10 = go dormant (stop sending), 0x20 = wake/force send.

`GhostSendLocal` 0x195670:
1. Advance the sender's mirror of what the receiver predicts: `0x1918D0(obj, last+0x10, mirror+0x40, ..., dt)`
   (gravity, friction 0x191720, pos += vel*dt with a collision sweep, turn += rotvel*dt).
2. Build current state `0x194C60(ghost, cur)`; it returns 1 = "send a heartbeat now", 0 = "maybe a Kex delta".
3. 1 -> `0x194980`: picks FullHB (flags 0x800|0x4: action pending / standing-on object changed), NormHB (flag 1:
   first send, player mode change, stop, forced) or `GhostSendClassic` 0x194270 (Terse / Mini / AI / Obj / Rot by
   which fields changed). Then last-sent state = cur, mirror = cur, `ghost+0x3C = simTime`, seq `+0x70`++.
4. 0 -> `GhostSendKexDelta` 0x194520.

`0x194C60` decision (confirmed):
- Minimum heartbeat interval per type, table at **0xC65618** (u32 ms): type0 0, **AI 500 (0x1F4 at 0xC6561C)**,
  object 250, **player 100**. Inside it, returns 0 unless forced (action pending, player mode change, flag 0x20).
- After it, send if any of: |vel - lastSentVel| > 4*rate (4.0 at 0xDACA80, used 0x1953ED);
  |pos - lastSentPos| > 10*rate (10.0 at 0xDACB90, 0x195472); |pos - mirrorPos| > 2*rate; heading error >
  rate*4096, pitch/bank > rate*10240 (angle units 65536/turn); start/stop transitions.
  AI (0.4): 1.6 ft/s, 4 ft, **0.8 ft predicted-position error**, ~9 deg. Player (0.2): 0.8 ft/s, 2 ft, 0.4 ft, ~4.5 deg.
- No periodic refresh of position: the 30 s branch (`last+30000 < now`) only forces a send for angle drift > 0xFF.

`GhostSendKexDelta` 0x194520 (confirmed): only within 500 ms after the last heartbeat
(`cmp eax,0x1F4` at **0x194564**, `ja` = skip). Error = sum of (int)|dpos| / 0.2 + (int)deg / 30 + (int)|dvel| / 0.1
against the RAW last-sent state (not the mirror; casts truncate, so < 1 ft / < 1 ft/s per axis counts 0);
send if >= 1.0. AI/player: AIHB (pos+vel+facing) if |dz| and |dvz| < 0.15, else MiniHB + KexVel. Objects:
KexPos / KexRot / KexVel separately. These do not update last-sent state, so once over the threshold they
repeat every pass until the 500 ms window ends.

Config vars `ghost_local_frame_rate` [0xF71EAC0] and `ghost_local_process_ms` [0xF71EA3C] are registered in
GhostLoop init but **never read** (only the registering DATA refs). No other ghost_/net_ knobs for timing.

Side effect of the proxy's 32 ms 0x400 throttle (confirmed mechanism, effect guessed small): the mirror advances by
one frame's dt per pass, not by the 32 ms since the last pass. At 144 fps it advances ~7 ms per 32 ms, so the
sender sees false mirror error and sends extra heartbeats (more traffic, not more lag). Fix: send 0x400 every
frame, or write the elapsed ms into `[0x19DAF54]` around the proxy's 0x400 dispatch.

## 2. Queues and reliability

cNetMsg::Send 0x4B1F40 (vtable CD0AA0 +8): descriptor flags bit 4 = broadcast via netman +0xC0 with
`guaranteed = !(flags & 1)`; bit 2 = to host (+0xC8); bit 8 = to object owner (+0xB8, guaranteed).
Ghost descriptors (0xF2A4B0..0xF2AF00, first qword = flags):

| msg | flags | delivery |
|---|---|---|
| GhostFullHB, GhostNormHB, GhostKexFcsObj | 4 | broadcast, **guaranteed** |
| GhostHBTerse, MiniHB, ObjHB, AIHB, RotHB, KexPosHB, KexRotHB, KexVelHB | 5 | broadcast, **not guaranteed** |
| GhostKexQuery | 8 | to owner, guaranteed |
| TransferAI (0xF410E0) | 0 | guaranteed |

Netman broadcast 0x4A9300: if `[0xF72296C]` (set on loop msg 0x4000 for the game mode GUID, cleared on
0x2000/0x8000) and synch done: queue into `net+0x2E0` (guaranteed) / `+0x2F0` (not); else send at once
(0x4A9510). Queues are flushed only on loop 0x400 (and on 0x80 while synching): 0x4AB990 msg 0x400 ->
FlushPlayerQueue 0x4AAB10 (bundles up to 1000 bytes into one type-2 bundle message) -> 0x4A9510 ->
`cNet->SendEx(..., guaranteed ? 0x201 : 0x200, ...)` -> cKexDPlay 0x166170 -> kexMultiplayerManager::SendPacket
0xA72A0 with mmPacketFlags `guaranteed ? 3 : 0` -> lanLobbyDriver send 0x1062F0.

So ordinary moving-ghost updates are unreliable (confirmed). Lost ones are never repaired directly: the sender's
mirror already took the lost state, so the next send waits for a new error or a new interval.

UDP receive, lanLobbyDriver::VerifyMessage 0x1101B0 (confirmed): reliable (flags&1) packets must carry exactly
`last+1`; any other seq is **dropped** (flag set to force an ack), not buffered. Go-back-N: after one lost reliable
packet, every later reliable packet is thrown away until the sender's 0.5 s resend. Sequenced-only (flags&2) packets
are taken if newer. Plain unreliable packets are delivered at once (not held behind reliable gaps).

## 3. Remote ghost application (receiver)

- Receive, GhostRecvHeartbeat 0x191FD0: drops older seq unless the message is a "full" one; writes received
  pos/vel/facing to ghost+0xC.. and **copies it straight into the predicted state** (+0x3C..): the prediction
  snaps. No timestamp, no latency compensation.
- Every frame (loop 0x80, GhostProcessRemote 0x193F10): predicted state dead-reckoned with `0x1918D0`
  (vel blended toward received vel at rate 8/s only when HB flag 8 is clear; AIs and players send flag 8, so vel =
  received vel), pos += vel*dt with collision.
- Physics follows the prediction, 0x1927D0 (confirmed): error = predicted - physics pos. If |err|^2 > 64 (8 ft,
  0xDACCA0 at 0x192AB1) or first time: teleport. Else, AI/player: control velocity = **0.5 * (8*err + predVel)**
  (0.5 = 0xDAC168 loaded at 0x192908 into xmm12; 8.0 = 0xDACB70 at 0x192C09); PhysSetVelocity only if the
  physics vel differs by > sqrt(2.4) (0xDAC8C8 at 0x192C35); PhysControlVelocity 0x515D50 always.
  Steady state while moving at v: trails by v/8 = **125 ms** if predVel is right, v/4 = **250 ms** if predVel = 0.
  Objects: vel = 2*err when the received vel is ~0.
- Facing, 0x1922D0: turn by diff*dt*8 per frame, clamped to [512, 49152]*dt angle units/s.
- Idle remote: after 3000 ms with no heartbeat (`cmp eax,0xBB8` at 0x194219) the receiver sends one KexQuery; the
  owner answers (0x1909A0) with NormHB of its LAST-SENT state, not its current state.

Why a standing guard keeps a 0.37 ft offset: the stop heartbeat carries the position at the moment the velocity
changed; the guard then settles < 0.8 ft (2*rate) from it, no threshold fires, KexDelta truncates < 1 ft to 0, there
is no periodic position refresh, and the 3 s query returns the same stale state.

Why AI ghosts lag more than the avatar (guess, ranked):
1. AI velocity in the heartbeat comes from IAINetServices +0x38 (0x3F0780 -> AI move enactor `cAI+0xC4` ->
   +0x1C8 = 0x3EAB90, copies the struct at enactor+0x54: probably the target impulse). If that is low/zero for
   mocap locomotion, receiver predVel ~ 0 and the 0.5*(8*err) controller trails by v/4 = 250 ms, while the sender
   resends each time the mirror error passes 0.8 ft. This matches +250 ms and "smooth". Check: on the client, read
   a walking guard's remote ghost received vel (ghost+0x18..0x20) and compare with the host's physics velocity.
2. AI minimum heartbeat interval 500 ms vs player 100 ms, and rate 0.4 vs 0.2.
Freezes under loss: AI updates are unreliable; after a lost one the earliest repair is a KexDelta (only inside the
500 ms window and only once moved >= 1 ft) or the next heartbeat after the 500 ms gate; for players the gate is
100 ms. That fits 430-500 ms (AI) vs <= 170 ms (avatar) better than the UDP 0.5 s resend, which only affects
guaranteed traffic (but that also stalls: Full/Norm HB, TransferAI, game messages).

## 4. UDP layer (lanLobbyDriver)

- Pump: kexMultiplayerManager update 0xA9060 -> lanServiceDriver +0x30 0x103840 -> per-node update 0x10D4F0,
  on game thread, called from netman on loop 0x10 and 0x40 (cKexDPlay +0x1B8 0x161C50). No network thread, no
  sleep.
- Receive: 0x10D4F0 loops recvfrom until empty (64 KB buffer 0x1518220), no per-frame cap. Netman drains the
  DPlay queue fully on loop 0x80 (0x4AA1D0, loops until Receive fails).
- Send: sub-packets appended per node into one buffer (0x106900), flushed by driver +0xC0 (0x106D60, kexnet_send
  0x100BC0) from netman +0x198 (cKexDPlay +0x1C0 -> 0xA89A0) on loop 0x10 and 0x400, or when the buffer is
  full. So one datagram per node per flush; payload > 0x575 bytes gets flag 2 and is split with flag 8.
- Resend: per node, if unacked list non-empty and `now - node[0xF0] >= 0.5`: resend everything (coalesced up to
  0x571 bytes per datagram), node[0xF0] = now, resend count byte +0x10E++. **Fixed, not RTT-based.** 0.5 is the
  shared double 0xDAC560, loaded at **0x10DE65 `F2 0F 10 35 F3 E6 C9 00` (movsd xmm6,[0xDAC560])**. Timeout:
  `cmp byte [r13+0x10E],0x28` at 0x10E875 (40 resends). Keepalive 5.0 (0xDAC870, 0x10DE6D). Acks (0x82) sent in the
  same update when +0x10F&2.
- Node +0xF0 is set when the unacked list goes from empty to non-empty (0x106900) and reset by acks (0x10EB40).

## 5. Fixed delays (sender to screen, same PC)

1. Ghost send only on the proxy's 0x400 (<= 32 ms + frame), messages queued and flushed in the netman's 0x400
   handler. Ghost and netman loop clients have no ordering constraint for 0x400 (descriptors 0xF2A320,
   0xF72520), so if netman runs first, ghost messages wait for the next 0x400 (+32 ms). Not determined statically.
2. Socket flush on the same 0x400 (or next frame's 0x10).
3. Receive on the next frame's 0x10/0x40 pump, applied on 0x80.
4. Steering trail 125-250 ms (section 3), the largest fixed part.
No jitter buffer, no separate time-based ghost timer, no sleeps.

## 6. Patch candidates

| # | Where | Original | New | Effect / risk |
|---|---|---|---|---|
| A | 0x3F05C0 | `48 89 5C 24 10` | `31 C0 C3 90 90` | no AI handoff at all; or define `ai_no_distribution` |
| B | 0x10DE65 | `F2 0F 10 35 F3 E6 C9 00` | `F2 0F 10 35 2B E6 C9 00` (-> 0xDAC498 = 0.2) or `CB E5 C9 00` (-> 0xDAC438 = 0.1) | faster resend of reliable traffic; node timeout becomes 40 x interval (raise 0x10E87C byte 0x28, e.g. to 0x64 for 0.2 s) |
| C | 0xC6561C (.rdata u32) | `F4 01 00 00` | `64 00 00 00` | AI heartbeat gate 500 -> 100 ms (also shortens the Kex window effect); more traffic |
| D | 0x3E7765 | `F3 0F 10 0D C7 49 9C 00` | `F3 0F 10 0D 37 49 9C 00` (-> 0xDAC0A4 = 0.2) | AI rate 0.4 -> 0.2 (half the error thresholds: 0.4 ft predicted pos); affects AIs created after the patch |
| E | 0x192908 | `F3 44 0F 10 25 57 98 C1 00` (0.5) | point at a 1.0 float (0xDAC31C: disp 0x00C19A0B -> `0B 9A C1 00`) | steering = 8*err + predVel: trail ~0 with correct vel, but overshoot risk; also used for case 10/0xD lean offsets in the same function (check) |
| F | proxy | 0x400 every 32 ms | every frame, or set [0x19DAF54] = elapsed during dispatch; run the netman flush after the 0x400 dispatch | removes up to 32 ms + an ordering wait, fixes mirror dt |
| G | 0x194564 | `3D F4 01 00 00` | larger window or `3D FF FF FF 7F` | KexDelta always active: corrects >= 1 ft drift anytime; more traffic |

## 7. AI ghost velocity (follow-up after run lp8: host local AI ghosts send 0.84 ft/s)

Source of the AI velocity (confirmed). In `0x194C60`, for type-1 ghosts only (`cmp al,1` / `jne 0x194F93` at
0x194E56/0x194E58):

```
194E5E  48 8B 0D 63 9C 58 0F     mov  rcx,[0xF71EAC8]        ; IAINetServices
194E65  4C 8D 44 24 30           lea  r8,[rsp+0x30]          ; out float[3] (callee writes 20 bytes!)
194E6A  8B 17                    mov  edx,[rdi]              ; rdi = local ghost, [rdi] = obj
194E6C  4C 89 74 24 30           mov  [rsp+0x30],r14         ; r14 = 0
194E71  44 89 74 24 38           mov  [rsp+0x38],r14d
194E76  48 8B 01                 mov  rax,[rcx]
194E79  FF 50 38                 call [rax+0x38]             ; 0x3F0780(this, obj, out)
194E7C  F2 0F 10 44 24 30        movsd xmm0,[rsp+0x30]
194E82  8B 44 24 38              mov  eax,[rsp+0x38]
194E86  F2 0F 11 43 0C           movsd [rbx+0xC],xmm0        ; rbx = current state, +0xC.. = vel
194E8B  89 43 14                 mov  [rbx+0x14],eax
194E8E  41 BF 00 02 00 00        mov  r15d,0x200             ; common tail: flag 8 = "vel authoritative"
194E94  66 83 4B 1E 08           or   word [rbx+0x1E],8
```

`0x3F0780` (IAINetServices +0x38) finds the AI, takes its move enactor (`cAI` vtable +0xB8 = 0x3A8BE0 returns
`*(cAI+0xC4)`), and calls enactor +0x1C8 = `0x3EAB90`, which copies 5 dwords from `*(enactor+0x54)`. That
struct is the enactor's last move impulse, written in `0x3EC400` after `0x3EBD00` builds it:
`{ float vx, vy, vz_or_zrate, turn, uint flags }`. The same impulse goes to `0x413640` (IAINetServices +0x28 ->
0x3F0590). With flags bit 0 clear it becomes physics control velocity x 7.5 (double 0xDAC8D8); with bit 0 set (the
motion-capture branch of 0x3EBD00, used by walking guards) it is only facing direction x AI speed property
(`[0x1578D40]`, default 1.4 at 0xDAC41C) x speed table 0xCA31C0 {0, 0.1, 0.2, 0.3, 0.65, 1.0} x a turn slow-down,
and the real motion comes from the mocap. So it is a speed scale, not ft/s; 0.84 is presumably 1.4 x 0.65 x a
slow-down factor or similar (exact factors not derived). It is not the real velocity.

Real velocity: the same function already has it. `r13 = physModel + 0x154` (set at 0x194C9B `lea r13,[rax+0x154]`,
callee-saved, unchanged afterwards); the physics path at 0x194FCF copies `[r13+0x20..0x28]` (= model +0x174..0x17C,
the main sub-model velocity), subtracts the standing-on object's velocity when `r9d` (= `[rbx+0x24]`, still live)
is set, then joins the same tail at 0x194E8E. Players with that flag and objects use this path.

Patch (type-1 ghosts only; other types keep the `jne`):
`0x194E5E  48 8B 0D 63 9C 58 0F` -> `E9 6C 01 00 00 90 90` (jmp 0x194FCF). Statically clean: r13, r9d, rbx and
rbp are the same as on the other path. Check at run time that model+0x174 really holds the walking speed for mocap
AIs (the coordinator's ~2.4 ft/s). If it doesn't, detour instead: compute the speed from position deltas per AI
and write `[rbx+0xC..0x14]`, then jump to 0x194E8E.

Receiver offsets (remote ghost, from 0x191FD0 / 0x193F10):
`+0x0` obj, `+0x4` rate, `+0x8` flags, `+0xC..+0x14` received pos, `+0x18..+0x20` received vel,
`+0x24..+0x2B` facing / turn rates, `+0x2C` mode, `+0x30` standing-on obj, `+0x38` time of last heartbeat (ms),
`+0x3C..+0x44` predicted pos, `+0x48..+0x50` predicted vel, `+0x54..` predicted facing, `+0x6C` u16 last seq.
Local ghost: `+0x10` last-sent pos, `+0x1C..+0x24` last-sent vel, `+0x3C` last heartbeat time,
`+0x40..` mirror pos, `+0x4C..` mirror vel, `+0x70` u16 seq, `+0xC8` u16 action, `+0xCC` dormant/wake bits.

Unexplained statically: the client reading 0.00 at remote +0x18. AIHB/Mini/Terse/Norm all carry vx,vy in their
blob (AIHB/Mini 0x18 bytes: pos 12, vx, vy, facing u16, flags u16; handler 0x190610 puts them at +0x18/+0x1C and
keeps the old vz). Rot/KexPos/KexRot keep the stored vel (zero-filled at GhostAddRemote). Suggest logging the
blob in 0x191FD0 (`r9` = param_4, vel at +0xC..+0x14) for a guard; a heartbeat dropped as "older seq" (only the
mode byte is kept) would also leave vel untouched.

UDP resend xmm6 (question 4): in `0x10D4F0`, xmm6 is saved in the prologue (0x10D511), loaded once at 0x10DE65,
read only by `comisd xmm0,xmm6` at 0x10E535 (the resend test), and restored in the epilogue (0x10EA88).
Keepalive uses xmm7 (5.0, 0x10DE6D); the node timeout is the separate resend count (`inc byte [r13+0x10E]` at
0x10E686, `cmp ...,0x28` at 0x10E875, imm byte at 0x10E87C, max 255 so at least ~0.08 s per resend for 20 s).
The double 0xDAC560 itself is shared (e.g. 0x3EBD00 uses it), so re-pointing the disp is right and changing the
constant is not. Acks go out on the receiver's next update (once per frame), so RTT includes up to one frame; the
0.15 s floor covers it. The join-request resend (0.5 s) is separate code and is not affected.
