"""The partner avatar's climbing motions: tfcoop/motions/tfcclimb (hand over hand, loops) and tfcchold (hanging still).

Thief has no climbing motion for its human characters (humanoid NPCs never climb), so on a ladder or rope the
partner's avatar used to stand upright in the air. The co-op proxy adds these two motions to the game's motion
database at run time (tag TfcClimb; see analysis/climbing.md) and asks for them while the partner climbs.

Files: motions/<name>.mi (header, frame count, 30 fps, the tracks) + motions/<name>_.mc (per-frame data). The
.mi is written in the 64-BIT layout the remaster reads for a motion that isn't in motiondb.bin (count +0x60, pointer
+0x68, flag count +0x70, pointer +0x78, tracks from +0x80); thief.kpf's .mi files are the old 32-bit layout (tracks
from +0x70), read 16 bytes off they gave a T-pose or nothing (runs cl14-cl17). The
tracks are copied from BH111001 (a standing idle): position of the hips (joint 8), then rotations of joints
2-15 and 18. Joints: 2/3 ankles, 4/5 knees, 6/7 hips, 8 butt (root), 9 neck, 10/11 shoulders, 12/13 elbows,
14/15 wrists, 18 abdomen (left first). Facts from the game's motions (14 December 2026): +x forward, +y left,
+z up; the bind pose is a T-pose (left arm +y, right arm -y, legs -z); the stored quaternions are w-first and
the CONJUGATE of the usual rotation (the walk BH111040 reads right only that way).

Run: python -I mods-src/_coop/make_climb.py  (reads thief.kpf; writes tfcoop/motions/)
"""
import math
import os
import struct
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
GAME = os.path.dirname(os.path.dirname(HERE))
OUT = os.path.join(HERE, 'tfcoop', 'motions')
TEMPLATE = 'BH111001'
FPS = 30

# --- quaternions (w, x, y, z), the usual convention -------------------------------------------------------------
def qmul(a, b):
    aw, ax, ay, az = a
    bw, bx, by, bz = b
    return (aw * bw - ax * bx - ay * by - az * bz, aw * bx + ax * bw + ay * bz - az * by,
            aw * by - ax * bz + ay * bw + az * bx, aw * bz + ax * by - ay * bx + az * bw)


def qconj(q):
    return (q[0], -q[1], -q[2], -q[3])


def qnorm(q):
    n = math.sqrt(sum(v * v for v in q))
    return tuple(v / n for v in q)


def qrot(q, v):
    return qmul(qmul(q, (0.0,) + tuple(v)), qconj(q))[1:]


def vnorm(v):
    n = math.sqrt(sum(c * c for c in v))
    return tuple(c / n for c in v)


def arc(a, b):
    """The shortest rotation taking direction a to direction b."""
    a, b = vnorm(a), vnorm(b)
    d = sum(x * y for x, y in zip(a, b))
    if d > 0.999999:
        return (1.0, 0.0, 0.0, 0.0)
    c = (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])
    if d < -0.999999:   # opposite: any perpendicular axis
        c = (0.0, 0.0, 1.0) if abs(a[2]) < 0.9 else (1.0, 0.0, 0.0)
        return qnorm((0.0,) + c)
    return qnorm((1.0 + d,) + c)


def slerp(a, b, t):
    d = sum(x * y for x, y in zip(a, b))
    if d < 0:
        b = tuple(-v for v in b)
        d = -d
    if d > 0.9995:
        return qnorm(tuple(x + (y - x) * t for x, y in zip(a, b)))
    th = math.acos(d)
    s = math.sin(th)
    return tuple((math.sin((1 - t) * th) * x + math.sin(t * th) * y) / s for x, y in zip(a, b))


# --- the template ----------------------------------------------------------------------------------------------
def read_motion(z, name):
    low = {n.lower(): n for n in z.namelist()}
    mi = z.read(low[('motions/%s.mi' % name).lower()])
    mc = z.read(low[('motions/%s_.mc' % name).lower()])
    nframes = int(struct.unpack_from('<f', mi, 8)[0])
    ncomp = struct.unpack_from('<i', mi, 0x60)[0]
    comps = [struct.unpack_from('<3i', mi, 0x70 + 12 * i) for i in range(ncomp)]
    offs = struct.unpack_from('<%di' % ncomp, mc, 4)
    data = []
    for (t, j, h), o in zip(comps, offs):
        if t == 1:
            data.append([struct.unpack_from('<3f', mc, o + 12 * k) for k in range(nframes)])
        else:   # stored conjugated: turn into the usual rotation
            data.append([qconj(struct.unpack_from('<4f', mc, o + 16 * k)) for k in range(nframes)])
    return mi, mc, comps, offs, data


# --- poses --------------------------------------------------------------------------------------------------------
L, R = 0, 1
SHOULDER, ELBOW, WRIST = (10, 11), (12, 13), (14, 15)
HIP, KNEE, ANKLE = (6, 7), (4, 5), (2, 3)
ARM_BIND = ((0.0, 1.0, 0.0), (0.0, -1.0, 0.0))
LEG_BIND = (0.0, 0.0, -1.0)


def mirror(v):   # left <-> right
    return (v[0], -v[1], v[2])


# Directions in the avatar's frame (it faces the ladder or rope: +x). Given for the LEFT limb; the right one is
# the mirror. upper = upper arm / thigh, lower = forearm / shin.
ARM = {
    'high': ((0.22, 0.16, 0.96), (0.14, 0.02, 0.99)),     # reaching for the next rung, hand above the head
    'mid': ((0.45, 0.22, 0.55), (0.35, 0.00, 0.94)),      # hanging on: hand a little above the head
    'low': ((0.62, 0.30, -0.25), (0.42, -0.05, 0.90)),    # pulling: elbow down by the chest, hand at face height
}
LEG = {   # v30 hands-on (run crh2): the first knee lift (thigh 38 deg up) didn't show from a few metres away
    'up': ((0.95, 0.08, -0.30), (0.05, 0.00, -1.00)),     # knee raised to the next rung, thigh nearly level
    'mid': ((0.70, 0.08, -0.71), (-0.10, 0.00, -0.99)),   # one foot a rung higher while hanging
    'down': ((0.20, 0.07, -0.98), (-0.08, 0.00, -1.00)),  # standing on the rung, knee a little bent
}


def mix(a, b, t):
    """Between two limb settings (names in ARM / LEG or (upper, lower) direction pairs), by direction: blending the
    joint rotations instead swung the arms out sideways halfway through a swap."""
    return tuple(vnorm(tuple(x + (y - x) * t for x, y in zip(da, db))) for da, db in zip(a, b))


def pose(base, arm_l, arm_r, leg_l, leg_r, lean=0.0):
    """Local joint rotations (usual convention) for a pose; joints not set keep the template's frame.
    Limbs: a name from ARM / LEG or an (upper, lower) pair of directions."""
    rot = dict(base)
    # a slight lean into the ladder from the abdomen
    rot[18] = qmul(base[18], (math.cos(lean / 2), 0.0, math.sin(lean / 2), 0.0))
    torso = qmul(rot[8], rot[18])
    for side, which in ((L, arm_l), (R, arm_r)):
        up, lo = ARM[which] if isinstance(which, str) else which
        if side == R:
            up, lo = mirror(up), mirror(lo)
        bind = ARM_BIND[side]
        w_up_base = qmul(torso, base[SHOULDER[side]])
        w_up = qmul(arc(qrot(w_up_base, bind), up), w_up_base)
        rot[SHOULDER[side]] = qmul(qconj(torso), w_up)
        w_lo_base = qmul(w_up, base[ELBOW[side]])
        w_lo = qmul(arc(qrot(w_lo_base, bind), lo), w_lo_base)
        rot[ELBOW[side]] = qmul(qconj(w_up), w_lo)
    hips = rot[8]
    for side, which in ((L, leg_l), (R, leg_r)):
        up, lo = LEG[which] if isinstance(which, str) else which
        if side == R:
            up, lo = mirror(up), mirror(lo)
        w_th_base = qmul(hips, base[HIP[side]])
        w_th = qmul(arc(qrot(w_th_base, LEG_BIND), up), w_th_base)
        rot[HIP[side]] = qmul(qconj(hips), w_th)
        w_sh_base = qmul(w_th, base[KNEE[side]])
        w_sh = qmul(arc(qrot(w_sh_base, LEG_BIND), lo), w_sh_base)
        rot[KNEE[side]] = qmul(qconj(w_th), w_sh)
        # the foot stays flat on the rung: undo the knee's tilt at the ankle
        w_ft = qmul(w_sh, base[ANKLE[side]])
        w_ft_flat = qmul(arc(qrot(w_ft, (1.0, 0.0, 0.0)), (1.0, 0.0, -0.15)), w_ft)
        rot[ANKLE[side]] = qmul(qconj(w_sh), w_ft_flat)
    return rot


def ease(t):
    return t * t * (3 - 2 * t)


def blend(a, b, t):
    return {j: slerp(a[j], b[j], t) for j in a}


# --- writing ---------------------------------------------------------------------------------------------------------
def write_motion(name, tmpl_mi, comps, frames, positions):
    """frames: list of {joint: rotation (usual convention)}; positions: list of (x, y, z) for the hips."""
    n = len(frames)
    head = bytearray(tmpl_mi[:0x60])   # type, joint mask, frames, fps, number, name (+0x14..+0x60)
    struct.pack_into('<f', head, 8, float(n))
    struct.pack_into('<i', head, 0x0C, FPS)
    struct.pack_into('<i', head, 0x10, 0)
    head[0x14:0x60] = name.encode('ascii').ljust(0x4C, b'\0')
    # 64-bit sMotionInfo tail: int count, pad, ptr (filled by the game), int flag count, pad, ptr; then the tracks
    mi = bytes(head) + struct.pack('<iiQiiQ', len(comps), 0, 0, 0, 0, 0) + b''.join(struct.pack('<3i', *c) for c in comps)
    head = 4 + 4 * len(comps) + 24   # BH111001's layout: count, offsets, 24 bytes of zeros, then the tracks
    body = bytearray()
    offs = []
    for (t, j, h) in comps:
        offs.append(head + len(body))
        for k in range(n):
            if t == 1:
                body += struct.pack('<3f', *positions[k])
            else:
                body += struct.pack('<4f', *qconj(qnorm(frames[k][j])))   # stored conjugated
    mc = struct.pack('<i', len(comps)) + struct.pack('<%di' % len(comps), *offs) + bytes(24) + bytes(body)
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, name + '.mi'), 'wb') as f:
        f.write(mi)
    with open(os.path.join(OUT, name + '_.mc'), 'wb') as f:
        f.write(mc)
    print('%s: %d frames (%.2f s), %d + %d bytes' % (name, n, n / FPS, len(mi), len(mc)))


def main():
    with zipfile.ZipFile(os.path.join(GAME, 'thief.kpf')) as z:
        mi, mc, comps, offs, data = read_motion(z, TEMPLATE)
    base = {j: d[0] for (t, j, h), d in zip(comps, data) if t == 0}
    base[8] = (1.0, 0.0, 0.0, 0.0)   # face straight ahead (the idle turns a little)
    lean = math.radians(6)

    hold = pose(base, 'high', 'mid', 'mid', 'down', lean)

    # hand over hand in one second: left hand up with the right knee, then the other side, eased at each grip.
    # The hand travelling up passes in front of the face (through 'mid'), not out to the side.
    climb = []
    period = 30
    for k in range(period):
        t = k / period
        u = ease(t * 2) if t < 0.5 else 1 - ease(t * 2 - 1)   # 0: left high, 1: right high
        arm_l = mix(ARM['high'], ARM['low'], u)
        arm_r = mix(ARM['low'], ARM['high'], u)
        leg_l = mix(LEG['down'], LEG['up'], u)
        leg_r = mix(LEG['up'], LEG['down'], u)
        climb.append(pose(base, arm_l, arm_r, leg_l, leg_r, lean))
    # the body rises a little as each hand pulls, then settles (in place: the game moves the avatar itself)
    climb_pos = [(0.0, 0.0, 0.08 * math.sin(2 * math.pi * 2 * k / period)) for k in range(period)]
    write_motion('tfcclimb', mi, comps, climb, climb_pos)

    # hanging still: a slow breath between two close poses (the motion repeats when it ends)
    hold2 = pose(base, 'high', 'mid', 'mid', 'down', lean * 0.6)
    still = [blend(hold, hold2, 0.5 - 0.5 * math.cos(2 * math.pi * k / 60)) for k in range(60)]
    write_motion('tfcchold', mi, comps, still, [(0.0, 0.0, 0.0)] * 60)


if __name__ == '__main__':
    main()
