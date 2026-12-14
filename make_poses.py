"""The partner avatar's carry, bow, swim and use motions (tfcoop/motions/), next to the climbing ones (make_climb.py).

Carrying a body (the game has no third-person carry):
  tfccbody  the carried body, folded at the waist (played once on the local stand-in riding on the avatar)
  tfccstnd  the carrier standing: leaning a little forward, right arm round the body's legs
  tfccwalk  the carrier walking: the game's two walk steps (BH111040 + BH111041) with that arm and lean
Holding the bow (the archers' own idle holds it sideways past the leg):
  tfcbstnd  standing, bow upright in the left hand at the side, forearm forward
  tfcbwalk  walking (the same walk steps) with that arm
  tfcbdraw  the archers' draw (a copy of BH313001: turns side-on, draws, aims along the view)
  tfcaim0..tfcaim6  the drawn bow held, aimed 60 deg down (0) to 60 deg up (6), 20 deg apart (3 = level = the
            draw's last frame)
Swimming (v34; the game shows a swimming player as standing or walking):
  tfctread  still in the water: upright, arms sculling, legs pedalling (loops)
  tfcswim   moving: breaststroke, the body tipped forward, head up (loops)
Climbing a rope (v36; the ladder motions are make_climb.py's):
  tfcrope   hand over hand up the rope, the legs drawn up and clamping it between the feet (loops)
  tfcropeh  hanging on: hands one above the other, the rope clamped between the feet (loops)
Using things (v34):
  tfcpick   picking a lock at waist height (a door): knees bent, leaning in, both hands at the lock (loops)
  tfcpickl  picking a low lock (a chest): kneeling on the right knee (loops)
  tfcreach  the right hand reaches out at chest height and comes back (once)
  tfcreachl the same, bending down to the floor (once)

Skeleton (from the skins' .cal): torso 0 = the butt (8) with the hips (6, 7) and the abdomen (18); torso 1 = the
abdomen with the neck (9) and the shoulders (10, 11). Rotation facts, file layout and helpers: make_climb.py.

Run: python -I mods-src/_coop/make_poses.py  (reads thief.kpf; writes tfcoop/motions/)
"""
import math
import os
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))   # -I leaves the script's folder off the path
import make_climb as mc
from make_climb import qmul, qconj, qrot, arc, slerp, vnorm, ease

L, R = 0, 1
SHOULDER, ELBOW, WRIST = mc.SHOULDER, mc.ELBOW, mc.WRIST
HIP, KNEE = mc.HIP, mc.KNEE

# The bones in the bind pose (the skins' .cal: each limb segment's direction and length, left side; the right side
# is the mirror). A joint's rotation turns the segment that starts at it.
SEG = {10: ((-0.09, 0.96, -0.26), 0.88), 12: ((0.32, 0.94, 0.09), 0.96), 14: ((0.17, 0.98, -0.12), 0.65),
       6: ((-0.03, -0.03, -1.0), 1.19), 4: ((-0.05, 0.0, -1.0), 1.42), 2: ((0.98, 0.05, -0.18), 0.83),
       9: ((0.0, 0.0, 1.0), 0.85)}
for _j, (_v, _n) in list(SEG.items()):
    if _j in (10, 12, 14, 6, 4, 2):
        SEG[_j + 1] = (mc.mirror(_v), _n)
SEG = {j: (vnorm(v), n) for j, (v, n) in SEG.items()}
# torso fixed points: torso 0 (butt): hips 6/7, abdomen 18; torso 1 (abdomen): neck 9, shoulders 10/11
FIXED0 = {6: (0.3, 0.36, -0.6), 7: (0.3, -0.36, -0.6), 18: (0.09, 0.0, 0.5)}
FIXED1 = {9: (0.06, 0.0, 1.35), 10: (0.04, 0.65, 1.0), 11: (0.04, -0.65, 1.0)}


def bone(j):
    return SEG[j][0]


def axis(ax, deg):
    """Rotation by deg about a unit axis (usual convention)."""
    h = math.radians(deg) / 2
    return (math.cos(h),) + tuple(math.sin(h) * c for c in ax)


Y = (0.0, 1.0, 0.0)


def frames_of(z, name):
    mi, mcd, comps, offs, data = mc.read_motion(z, name)
    n = len(data[0])
    rots = [{j: d[k] for (t, j, h), d in zip(comps, data) if t == 0} for k in range(n)]
    pos = [d for (t, j, h), d in zip(comps, data) if t == 1][0]
    return mi, comps, rots, list(pos)


def torso_w(rot):
    return qmul(rot[8], rot[18])


def set_arm(rot, side, up, lo, wrist_w=None):
    """The arm on that side to world directions (upper arm, forearm), the wrist to a world rotation if given."""
    tw = torso_w(rot)
    w_up0 = qmul(tw, rot[SHOULDER[side]])
    w_up = qmul(arc(qrot(w_up0, bone(SHOULDER[side])), up), w_up0)
    rot[SHOULDER[side]] = qmul(qconj(tw), w_up)
    w_lo0 = qmul(w_up, rot[ELBOW[side]])
    w_lo = qmul(arc(qrot(w_lo0, bone(ELBOW[side])), lo), w_lo0)
    rot[ELBOW[side]] = qmul(qconj(w_up), w_lo)
    if wrist_w is not None:
        rot[WRIST[side]] = qmul(qconj(w_lo), wrist_w)
    return w_up, w_lo


def set_leg(rot, side, up, lo):
    hips = rot[8]
    w_th0 = qmul(hips, rot[HIP[side]])
    w_th = qmul(arc(qrot(w_th0, bone(HIP[side])), up), w_th0)
    rot[HIP[side]] = qmul(qconj(hips), w_th)
    w_sh0 = qmul(w_th, rot[KNEE[side]])
    w_sh = qmul(arc(qrot(w_sh0, bone(KNEE[side])), lo), w_sh0)
    rot[KNEE[side]] = qmul(qconj(w_th), w_sh)


def lean(rot, deg):
    """Bend the upper body forward (positive) at the abdomen, in the avatar's frame."""
    rot[18] = qmul(qmul(qconj(rot[8]), qmul(axis(Y, deg), rot[8])), rot[18])


def bow_parts(aim):
    """The drawn bow (BH313001's last frame, upright there): the left wrist's world rotation and, in the wrist's own
    frame, the bow's axis (world up) and the forearm's direction."""
    tw = torso_w(aim)
    w_lo = qmul(qmul(tw, aim[SHOULDER[L]]), aim[ELBOW[L]])
    w_wr = qmul(w_lo, aim[WRIST[L]])
    return w_wr, qrot(qconj(w_wr), (0.0, 0.0, 1.0)), qrot(qconj(w_wr), qrot(w_lo, bone(ELBOW[L])))


def frame_to(a1, b1, a2, b2):
    """The rotation taking direction a1 to a2 and (as near as it can) b1 to b2."""
    def basis(a, b):
        a = vnorm(a)
        d = sum(x * y for x, y in zip(a, b))
        e = vnorm(tuple(y - d * x for x, y in zip(a, b)))
        c = (a[1] * e[2] - a[2] * e[1], a[2] * e[0] - a[0] * e[2], a[0] * e[1] - a[1] * e[0])
        return a, e, c
    f1, f2 = basis(a1, b1), basis(a2, b2)
    m = [[sum(f2[k][i] * f1[k][j] for k in range(3)) for j in range(3)] for i in range(3)]   # F2 * F1^T
    w = math.sqrt(max(0.0, 1.0 + m[0][0] + m[1][1] + m[2][2])) / 2
    if w > 1e-4:
        return mc.qnorm((w, (m[2][1] - m[1][2]) / (4 * w), (m[0][2] - m[2][0]) / (4 * w), (m[1][0] - m[0][1]) / (4 * w)))
    i = max(range(3), key=lambda k: m[k][k])   # 180 deg turn
    j, k = (i + 1) % 3, (i + 2) % 3
    s = math.sqrt(max(0.0, 1.0 + m[i][i] - m[j][j] - m[k][k])) * 2
    q = [0.0, 0.0, 0.0, 0.0]
    q[0] = (m[k][j] - m[j][k]) / s; q[1 + i] = s / 4; q[1 + j] = (m[j][i] + m[i][j]) / s; q[1 + k] = (m[k][i] + m[i][k]) / s
    return mc.qnorm(tuple(q))


# the bow at rest: upright with its top tipped a little forward, the forearm forward and a little down
BOW_UP = vnorm((0.22, 0.0, 0.98))
BOW_FOREARM = vnorm((0.93, 0.10, -0.36))


def bow_hold(rot, aim):
    """Left arm: upper arm down by the side, forearm forward, the bow upright in the hand (the wrist turned so the
    drawn bow's hold keeps its axis upright and its grip along the forearm)."""
    w_wr, bow_l, fore_l = bow_parts(aim)
    w_up, w_lo = set_arm(rot, L, vnorm((0.10, 0.22, -0.97)), BOW_FOREARM)
    # the wrist's world rotation W: W*bow_l = BOW_UP, W*fore_l along the forearm
    W = frame_to(bow_l, fore_l, BOW_UP, BOW_FOREARM)
    rot[WRIST[L]] = qmul(qconj(w_lo), W)


# The carrier's right arm round the body's legs (the body hangs over the right shoulder, legs down the front):
# elbow forward and low, forearm up across the front of the thighs.
CARRY_ARM = (vnorm((0.55, -0.05, -0.83)), vnorm((0.20, 0.90, 0.38)))
CARRY_LEAN = 9.0


def carry_pose(rot):
    lean(rot, CARRY_LEAN)
    set_arm(rot, R, *CARRY_ARM)


def walk_cycle(z):
    """The two walk steps as one in-place loop (31 frames): the butt's travel along x taken out (the game moves the
    avatar), sway and bob kept."""
    mi, comps, r1, p1 = frames_of(z, 'BH111040')
    _, comps2, r2, p2 = frames_of(z, 'BH111041')
    assert comps == comps2
    rots = r1 + r2
    pos = [(0.0, p[1], p[2]) for p in p1 + p2]
    return mi, comps, rots, pos


def body_pose(base):
    """The carried body, folded at the waist over a shoulder. Its own frame: the fold on top, legs hanging toward -x,
    the upper body toward +x, face toward -x (attached turned 180 deg, so the face is to the carrier's back and the
    legs hang down the carrier's front)."""
    rot = dict(base)
    # Half the fold at the butt, half at the abdomen. In game (runs cb1, cb2) this shows the upper body lying across
    # the carrier's back and the legs hanging forward and down (the user: "looks better"), not the narrow fold the
    # preview draws: the stand-in doesn't take the butt's turn the way the preview does. A pitch or bank in the
    # attachment does nothing to a creature (run cb2: -35, -20, 0 and +20 looked the same); its heading does.
    # Run cb4 also tried the whole fold at the abdomen, attached further forward (it hung like a sack); the user chose
    # this shape.
    rot[8] = axis(Y, 75.0)
    rot[18] = qmul(axis(Y, 75.0), base[18])
    for side in (L, R):
        s = 1 if side == L else -1
        set_leg(rot, side, vnorm((-0.20, 0.10 * s, -0.97)), vnorm((-0.35, 0.05 * s, -0.94)))
        set_arm(rot, side, vnorm((0.18, 0.20 * s, -0.96)), vnorm((0.05, 0.12 * s, -0.99)))
    # The head lolls to one side and tips back a little. Hanging straight down it shook fast (runs cb1-ch4): every
    # frame the engine eases a creature's stored head turn toward the neck (0x450E0, also with head tracking off),
    # through quaternions, and any fully upside-down head is a 180 deg turn, where the quaternion's sign flips at
    # random. This neck keeps the head's turn near 137 deg from upright in the body's frame and in the world's.
    rot[9] = qmul(qmul(axis((1.0, 0.0, 0.0), 40.0), axis(Y, -30.0)), base[9])
    return rot


def pitched(aim, deg):
    """The drawn bow aimed deg up (negative: down): 60% of the turn at the abdomen, the rest at the neck and both
    shoulders, about the world axis across the aim (the archer stands side-on, aiming along +x)."""
    rot = dict(aim)
    ra, rb = axis(Y, -deg * 0.6), axis(Y, -deg * 0.4)   # about +y by -deg takes +x up
    rot[18] = qmul(qmul(qconj(rot[8]), qmul(ra, rot[8])), rot[18])
    tw = torso_w(rot)
    for j in (9, 10, 11):
        w = qmul(rb, qmul(tw, rot[j]))
        rot[j] = qmul(qconj(tw), w)
    return rot


def main():
    with zipfile.ZipFile(os.path.join(mc.GAME, 'thief.kpf')) as z:
        tmi, comps, idle, _ = frames_of(z, mc.TEMPLATE)
        _, dcomps, draw, dpos = frames_of(z, 'BH313001')
        _, wcomps, wrots, wpos = walk_cycle(z)
    assert dcomps == comps and wcomps == comps, 'track layouts differ'
    base = dict(idle[0])
    base[8] = (1.0, 0.0, 0.0, 0.0)
    aim = draw[-1]

    # the carried body: one pose, held (10 frames; the stand-in has nobody to pick its next motion)
    # one pose, held: played once, its last frame stays (run cb1)
    body = body_pose(base)
    mc.write_motion('tfccbody', tmi, comps, [body] * 30, [(0.0, 0.0, 0.0)] * 30)

    # the carrier: standing (a slow breath: the lean goes 9 -> 11 deg and back) and walking
    st = []
    for k in range(60):
        r = dict(base)
        lean(r, CARRY_LEAN + 0.6 * (0.5 - 0.5 * math.cos(2 * math.pi * k / 60)))   # a small breath: the body's head swings with it
        set_arm(r, R, *CARRY_ARM)
        st.append(r)
    mc.write_motion('tfccstnd', tmi, comps, st, [(0.0, 0.0, 0.0)] * 60)
    wk = []
    for r0 in wrots:
        r = dict(r0)
        carry_pose(r)
        wk.append(r)
    mc.write_motion('tfccwalk', tmi, comps, wk, wpos)

    # the bow at rest: standing (breathing as above, the arm still) and walking
    st = []
    for k in range(60):
        r = dict(base)
        lean(r, 1.5 * (0.5 - 0.5 * math.cos(2 * math.pi * k / 60)))
        bow_hold(r, aim)
        st.append(r)
    mc.write_motion('tfcbstnd', tmi, comps, st, [(0.0, 0.0, 0.0)] * 60)
    wk = []
    for r0 in wrots:
        r = dict(r0)
        bow_hold(r, aim)
        wk.append(r)
    mc.write_motion('tfcbwalk', tmi, comps, wk, wpos)

    # the draw (the archers' own) and the aimed holds
    mc.write_motion('tfcbdraw', tmi, comps, draw, dpos)
    for i in range(7):
        p = pitched(aim, (i - 3) * 20.0)
        mc.write_motion('tfcaim%d' % i, tmi, comps, [p] * 10, [dpos[-1]] * 10)

    # v34: swimming, picking a lock, reaching for something (functions below the preview section)
    write_swim_use(tmi, comps, base)
    # v36: climbing a rope (hands on it, the rope between the feet)
    for name, (fr, ps) in build_rope(base).items():
        mc.write_motion(name, tmi, comps, fr, ps)


# --- preview: stick figures (python make_poses.py preview <out.png>; needs Pillow, so not under -I) ---------------
def joints(rot, pos=(0.0, 0.0, 0.0)):
    """World points of the skeleton: {joint: point} and the bones as (a, b, side) lines."""
    P = {8: tuple(pos)}
    w8 = rot[8]
    add = lambda a, b: tuple(x + y for x, y in zip(a, b))
    for j, v in FIXED0.items():
        P[j] = add(P[8], qrot(w8, v))
    w18 = qmul(w8, rot[18])
    for j, v in FIXED1.items():
        P[j] = add(P[18], qrot(w18, v))
    lines = [(8, 6, 'c'), (8, 7, 'c'), (8, 18, 'c'), (18, 9, 'c'), (18, 10, 'c'), (18, 11, 'c')]
    W = {}
    for chain, parent, side in (((6, 4, 2), w8, 'l'), ((7, 5, 3), w8, 'r'), ((10, 12, 14), w18, 'l'),
                                ((11, 13, 15), w18, 'r'), ((9,), w18, 'c')):
        w = parent
        for k, j in enumerate(chain):
            w = qmul(w, rot[j])
            W[j] = w
            v, n = SEG[j]
            end = add(P[j], tuple(c * n for c in qrot(w, v)))
            nxt = chain[k + 1] if k + 1 < len(chain) else ('e%d' % j)
            P[nxt] = end
            lines.append((j, nxt, side))
    return P, lines, W


def xf_matrix(h, p, b):
    """tfcoop_attachxf's rotation (heading, pitch, bank in degrees) as a function on vectors."""
    k = math.pi / 180
    ch, sh, cp, sp, cb, sb = math.cos(h * k), math.sin(h * k), math.cos(p * k), math.sin(p * k), math.cos(b * k), math.sin(b * k)
    cx = (ch * cp, sh * cp, -sp)
    cy = (ch * sp * sb - sh * cb, sh * sp * sb + ch * cb, cp * sb)
    cz = (ch * sp * cb + sh * sb, sh * sp * cb - ch * sb, cp * cb)
    return lambda v: tuple(cx[i] * v[0] + cy[i] * v[1] + cz[i] * v[2] for i in range(3))


def preview(out):
    from PIL import Image, ImageDraw
    with zipfile.ZipFile(os.path.join(mc.GAME, 'thief.kpf')) as z:
        tmi, comps, idle, _ = frames_of(z, mc.TEMPLATE)
        _, _, draw, dpos = frames_of(z, 'BH313001')
        _, _, wrots, wpos = walk_cycle(z)
    base = dict(idle[0]); base[8] = (1.0, 0.0, 0.0, 0.0)
    aim = draw[-1]
    # the bow's axis in the left wrist's frame, from the drawn bow (upright there)
    _, _, Wa = joints(aim)
    bow_local = qrot(qconj(Wa[14]), (0.0, 0.0, 1.0))

    def fig(rot, pos=(0, 0, 0), extra=None, bow=False):
        P, lines, W = joints(rot, pos)
        segs = [(P[a], P[b], s) for a, b, s in lines]
        if bow:
            hand = P[14]
            ax = qrot(W[14], bow_local)
            segs.append((tuple(h - 1.4 * a for h, a in zip(hand, ax)), tuple(h + 1.4 * a for h, a in zip(hand, ax)), 'b'))
        if extra:
            segs += extra
        return segs, P

    scenes = []
    # the carrier + the body on the abdomen joint (offset / turn as tfcoop_attachxf gets them)
    def carried(rot, xf):
        P, lines, W = joints(rot)
        wabd = qmul(rot[8], rot[18])
        R = xf_matrix(*xf[3:])
        bP, blines, _ = joints(body_pose(base))
        tr = lambda v: tuple(a + b for a, b in zip(P[18], qrot(wabd, tuple(o + r for o, r in zip(xf[:3], R(v))))))
        return [(tr(bP[a]), tr(bP[b]), 'g') for a, b, s in blines]
    XF = (0.0, -0.75, 1.3, 180.0, 0.0, 0.0)
    st = dict(base); lean(st, CARRY_LEAN); set_arm(st, R, *CARRY_ARM)
    scenes.append(('carry stand', fig(st, extra=carried(st, XF))[0]))
    w0 = dict(wrots[4]); carry_pose(w0)
    scenes.append(('carry walk f4', fig(w0, (0.0,) + tuple(wpos[4][1:]), extra=carried(w0, XF))[0]))
    scenes.append(('body alone', fig(body_pose(base))[0]))
    b = dict(base); bow_hold(b, aim)
    scenes.append(('bow stand', fig(b, bow=True)[0]))
    bw = dict(wrots[10]); bow_hold(bw, aim)
    scenes.append(('bow walk f10', fig(bw, bow=True)[0]))
    scenes.append(('draw f0', fig(draw[0], dpos[0], bow=True)[0]))
    for i in (0, 3, 6):
        scenes.append(('aim%d' % i, fig(pitched(aim, (i - 3) * 20.0), dpos[-1], bow=True)[0]))

    views = (('front', lambda p: (p[1], p[2])), ('right side', lambda p: (p[0], p[2])), ('top', lambda p: (-p[1], p[0])))
    cell, sc = 230, 34
    img = Image.new('RGB', (cell * 3, cell * len(scenes)), 'white')
    d = ImageDraw.Draw(img)
    col = {'c': (0, 0, 0), 'l': (30, 80, 220), 'r': (220, 40, 40), 'g': (20, 150, 40), 'b': (150, 90, 0)}
    for si, (name, segs) in enumerate(scenes):
        for vi, (vn, f) in enumerate(views):
            ox, oy = vi * cell + cell // 2, si * cell + cell // 2 + (0 if vn == 'top' else 10)
            d.rectangle([vi * cell, si * cell, vi * cell + cell - 1, si * cell + cell - 1], outline=(200, 200, 200))
            d.text((vi * cell + 4, si * cell + 3), '%s - %s' % (name, vn), fill=(0, 0, 0))
            for a, bb, s in segs:
                (x1, y1), (x2, y2) = f(a), f(bb)
                d.line([ox + x1 * sc, oy - y1 * sc, ox + x2 * sc, oy - y2 * sc], fill=col[s], width=3 if s == 'b' else 2)
    img.save(out)
    print('preview:', out)


if __name__ == '__main__' and len(sys.argv) > 2 and sys.argv[1] == 'preview':
    preview(sys.argv[2])


# --- v34: swimming, picking a lock, reaching (written by main through write_swim_use) -----------------------------
# Hands and feet are placed by a two-bone solver (ik2) on the skeleton above (joints()); limbs that move are blended
# by direction (mc.mix), as in the climb. The butt's turn (rot[8]) is a track of its own (the native layout has
# rotations for joints 2-15, the butt included), so the swimmer tips the whole body forward there.
ARM_LEN = (SEG[10][1], SEG[12][1])   # upper arm, forearm (to the wrist)
LEG_LEN = (SEG[6][1], SEG[4][1])     # thigh, shin (to the ankle)
SWIM_PITCH = 62.0    # the swimmer's body, tipped forward from upright
SWIM_Z = 0.6         # and raised, so the head stays near the surface (to check in game)


def vadd(a, b): return tuple(x + y for x, y in zip(a, b))
def vsub(a, b): return tuple(x - y for x, y in zip(a, b))
def vscale(a, k): return tuple(x * k for x in a)
def vdot(a, b): return sum(x * y for x, y in zip(a, b))
def vlen(a): return math.sqrt(vdot(a, a))


def ik2(A, T, l1, l2, pole):
    """Directions of the two bones from A that put the far end at T (or as near as they reach), bending toward pole."""
    d = vsub(T, A)
    dist = min(max(vlen(d), abs(l1 - l2) + 1e-3), l1 + l2 - 1e-3)
    u = vnorm(d)
    v = vnorm(vsub(pole, vscale(u, vdot(pole, u))))
    ca = (l1 * l1 + dist * dist - l2 * l2) / (2 * l1 * dist)
    b1 = vnorm(vadd(vscale(u, ca), vscale(v, math.sqrt(max(0.0, 1 - ca * ca)))))
    E = vadd(A, vscale(b1, l1))
    return b1, vnorm(vsub(vadd(A, vscale(u, dist)), E))


def arm_to(rot, pos, side, wrist, pole):
    P = joints(rot, pos)[0]
    return set_arm(rot, side, *ik2(P[SHOULDER[side]], wrist, ARM_LEN[0], ARM_LEN[1], pole))


def leg_to(rot, pos, side, ankle, pole):
    P = joints(rot, pos)[0]
    set_leg(rot, side, *ik2(P[HIP[side]], ankle, LEG_LEN[0], LEG_LEN[1], pole))


def foot_to(rot, side, fdir):
    """Turn the foot (ankle joint) so it points along fdir (avatar frame)."""
    ank, knee = mc.ANKLE[side], KNEE[side]
    W = joints(rot)[2]
    cur = qrot(W[ank], SEG[ank][0])
    rot[ank] = qmul(qconj(W[knee]), qmul(arc(cur, fdir), W[ank]))


def neck(rot, base, deg):
    """Head down (positive) or up (negative), from the template's neck."""
    rot[9] = qmul(axis(Y, deg), base[9])


def twist_wrist(rot, side, deg):
    """Turn the hand about the forearm."""
    W = joints(rot)[2]
    fore = qrot(W[ELBOW[side]], SEG[ELBOW[side]][0])
    rot[WRIST[side]] = qmul(qconj(W[ELBOW[side]]), qmul(axis(fore, deg), W[WRIST[side]]))


def limb_dirs(rot, side, arm=True):
    """The (upper, lower) world directions of an arm or leg as posed."""
    W = joints(rot)[2]
    a, b = (SHOULDER[side], ELBOW[side]) if arm else (HIP[side], KNEE[side])
    return qrot(W[a], SEG[a][0]), qrot(W[b], SEG[b][0])


def build_swim_use(base):
    """name -> (frames, butt positions) for the v34 motions."""
    out = {}
    P0 = joints(base)[0]
    ank0 = {L: P0[2], R: P0[3]}
    ground = min(P0[2][2], P0[3][2])
    m = lambda v, side: v if side == L else mc.mirror(v)
    loop = lambda n: [k / n for k in range(n)]

    # --- picking a lock at waist height (a door's lock, ~3 ft up): knees bent, leaning in, hands together -----------
    fr, ps = [], []
    for t in loop(48):
        pos = (0.0, 0.0, -0.5)
        r = dict(base)
        lean(r, 24.0 + 1.0 * math.sin(2 * math.pi * t))
        neck(r, base, 16.0)
        leg_to(r, pos, L, (ank0[L][0] + 0.25, ank0[L][1], ground), (1.0, 0.0, 0.0))
        leg_to(r, pos, R, (ank0[R][0] - 0.15, ank0[R][1], ground), (1.0, 0.0, 0.0))
        for side in (L, R):
            foot_to(r, side, m((1.0, 0.05, -0.12), side))
        w = 2 * math.pi * 3 * t   # three small turns of the pick per loop
        arm_to(r, pos, L, (1.40, 0.10, -0.12), (-0.2, 0.8, -0.6))
        arm_to(r, pos, R, (1.48, -0.10 + 0.03 * math.sin(w), -0.20 + 0.04 * math.cos(w)), (-0.2, -0.8, -0.6))
        twist_wrist(r, R, 18.0 * math.sin(w))
        fr.append(r); ps.append(pos)
    out['tfcpick'] = (fr, ps)

    # --- picking a low lock (a chest): kneeling on the right knee, the left foot forward ---------------------------
    fr, ps = [], []
    for t in loop(48):
        pos = (0.0, 0.0, -1.45)
        r = dict(base)
        lean(r, 34.0 + 1.0 * math.sin(2 * math.pi * t))
        neck(r, base, 18.0)
        leg_to(r, pos, L, (1.30, 0.42, ground), (1.0, 0.0, 0.3))
        leg_to(r, pos, R, (-1.00, -0.36, ground + 0.22), (1.0, 0.0, -0.2))
        foot_to(r, L, (1.0, 0.05, -0.12))
        foot_to(r, R, vnorm((-0.30, 0.0, -0.95)))   # on its toes behind
        w = 2 * math.pi * 3 * t
        arm_to(r, pos, L, (1.45, 0.12, -1.55), (-0.2, 0.8, -0.6))
        arm_to(r, pos, R, (1.52, -0.12 + 0.03 * math.sin(w), -1.62 + 0.04 * math.cos(w)), (-0.2, -0.8, -0.6))
        twist_wrist(r, R, 18.0 * math.sin(w))
        fr.append(r); ps.append(pos)
    out['tfcpickl'] = (fr, ps)

    # --- reaching out at chest height (a door, a lever, a pickup on a table), once -----------------------------------
    rest = limb_dirs(base, R)
    fr, ps = [], []
    n = 27
    for k in range(n):
        t = k / (n - 1)
        u = ease(t / 0.4) if t < 0.4 else 1.0 if t < 0.55 else 1 - ease((t - 0.55) / 0.45)
        pos = (0.0, 0.0, 0.0)
        r = dict(base)
        lean(r, 6.0 * u)
        peak = dict(r)
        arm_to(peak, pos, R, (1.55, -0.40, 0.85), (-0.3, -0.6, -0.7))
        up, lo = mc.mix(rest, limb_dirs(peak, R), u)
        set_arm(r, R, up, lo)
        fr.append(r); ps.append(pos)
    out['tfcreach'] = (fr, ps)

    # --- reaching down to the floor, once: bend at the waist and knees, the left hand on the left knee ---------------
    fr, ps = [], []
    n = 36
    restl = limb_dirs(base, L)
    for k in range(n):
        t = k / (n - 1)
        u = ease(t / 0.42) if t < 0.42 else 1.0 if t < 0.58 else 1 - ease((t - 0.58) / 0.42)
        pos = (0.0, 0.0, -1.1 * u)
        r = dict(base)
        lean(r, 55.0 * u)
        neck(r, base, -12.0 * u)   # the head comes up a little to look at it
        leg_to(r, pos, L, (ank0[L][0] + 0.3 * u, ank0[L][1], ground), (1.0, 0.0, 0.0))
        leg_to(r, pos, R, (ank0[R][0] - 0.2 * u, ank0[R][1], ground), (1.0, 0.0, 0.0))
        for side in (L, R):
            foot_to(r, side, m((1.0, 0.05, -0.12), side))
        peak = dict(r)
        arm_to(peak, pos, R, (1.75, -0.35, -2.45), (0.0, -0.6, -0.4))
        Pk = joints(r, pos)[0]
        arm_to(peak, pos, L, vadd(Pk[4], (0.25, 0.05, 0.15)), (-0.2, 0.8, -0.3))   # the left knee
        set_arm(r, R, *mc.mix(rest, limb_dirs(peak, R), u))
        set_arm(r, L, *mc.mix(restl, limb_dirs(peak, L), u))
        fr.append(r); ps.append(pos)
    out['tfcreachl'] = (fr, ps)

    # --- treading water: upright, arms sculling, legs pedalling --------------------------------------------------------
    fr, ps = [], []
    for t in loop(60):
        r = dict(base)
        lean(r, 8.0)
        s = 0.5 - 0.5 * math.cos(2 * math.pi * 2 * t)   # two sculls a loop
        for side in (L, R):
            up = vnorm((0.35, 0.80, -0.48))
            lo = mc.mix(((0.85, 0.45, -0.25),), ((0.75, -0.35, -0.30),), s)[0]
            set_arm(r, side, m(up, side), m(lo, side))
            c = 0.5 + 0.5 * math.cos(2 * math.pi * t + (0.0 if side == L else math.pi))
            th, sh = mc.mix(((0.55, 0.10, -0.83), (-0.45, 0.05, -0.89)), ((0.05, 0.08, -1.0), (0.0, 0.04, -1.0)), c)
            set_leg(r, side, m(th, side), m(sh, side))
            foot_to(r, side, m(vnorm((0.35, 0.05, -0.94)), side))
        fr.append(r); ps.append((0.0, 0.0, 0.05 * math.sin(2 * math.pi * 2 * t)))
    out['tfctread'] = (fr, ps)

    # --- swimming: breaststroke, the body tipped forward, head up ------------------------------------------------------
    # limb directions in the BODY's frame (z along the spine to the head, x out of the chest, y left), left side
    EXT = ((0.12, 0.15, 0.98), (0.05, 0.08, 0.99))     # arms ahead (overhead in the body's frame): the glide
    OUT = ((0.05, 0.75, 0.66), (0.25, 0.55, 0.80))     # swept wide
    IN = ((0.45, 0.35, -0.82), (0.50, -0.35, 0.79))    # elbows in by the ribs, hands together under the chin
    STR = ((0.0, 0.06, -1.0), (0.0, 0.04, -1.0))       # legs straight behind
    DRAW = ((0.55, 0.35, -0.76), (-0.55, 0.25, -0.80))  # knees drawn up and out, heels toward the seat
    KICK = ((0.15, 0.55, -0.82), (0.0, 0.45, -0.89))   # kicked out wide
    def seq(keys, t):
        for (t0, a), (t1, b) in zip(keys, keys[1:]):
            if t0 <= t <= t1:
                return mc.mix(a, b, ease((t - t0) / (t1 - t0)) if t1 > t0 else 1.0)
        return keys[-1][1]
    arms = [(0.0, EXT), (0.2, EXT), (0.4, OUT), (0.55, IN), (0.75, EXT), (1.0, EXT)]
    legs = [(0.0, STR), (0.45, STR), (0.65, DRAW), (0.78, KICK), (0.92, STR), (1.0, STR)]
    body = axis(Y, SWIM_PITCH)
    fr, ps = [], []
    for t in loop(42):
        r = dict(base)
        r[8] = body
        neck(r, base, -SWIM_PITCH * 0.75)
        a, g = seq(arms, t), seq(legs, t)
        for side in (L, R):
            set_arm(r, side, qrot(body, m(a[0], side)), qrot(body, m(a[1], side)))
            set_leg(r, side, qrot(body, m(g[0], side)), qrot(body, m(g[1], side)))
            foot_to(r, side, qrot(body, m(vnorm((-0.25, 0.05, -0.97)), side)))   # toes pointed
        fr.append(r); ps.append((0.0, 0.0, SWIM_Z + 0.08 * math.sin(2 * math.pi * (t - 0.3))))
    out['tfcswim'] = (fr, ps)
    return out


def write_swim_use(tmi, comps, base):
    for name, (fr, ps) in build_swim_use(base).items():
        mc.write_motion(name, tmi, comps, fr, ps)


def preview_use(out):
    """Stick figures of the v34 motions (python make_poses.py preview_use <out.png>; needs Pillow)."""
    from PIL import Image, ImageDraw
    with zipfile.ZipFile(os.path.join(mc.GAME, 'thief.kpf')) as z:
        tmi, comps, idle, _ = frames_of(z, mc.TEMPLATE)
    base = dict(idle[0]); base[8] = (1.0, 0.0, 0.0, 0.0)
    mots = build_swim_use(base)
    shots = [('tfcpick', 0), ('tfcpick', 8), ('tfcpickl', 0), ('tfcreach', 13), ('tfcreachl', 17),
             ('tfctread', 0), ('tfctread', 15), ('tfcswim', 0), ('tfcswim', 14), ('tfcswim', 22), ('tfcswim', 30)]
    ground = min(joints(base)[0][2][2], joints(base)[0][3][2])
    views = (('front', lambda p: (p[1], p[2])), ('right side', lambda p: (p[0], p[2])), ('top', lambda p: (-p[1], p[0])))
    cell, sc = 230, 30
    img = Image.new('RGB', (cell * 3, cell * len(shots)), 'white')
    d = ImageDraw.Draw(img)
    col = {'c': (0, 0, 0), 'l': (30, 80, 220), 'r': (220, 40, 40)}
    for si, (nm, k) in enumerate(shots):
        fr, ps = mots[nm]
        P, lines, _ = joints(fr[k], ps[k])
        for vi, (vn, f) in enumerate(views):
            ox, oy = vi * cell + cell // 2, si * cell + cell // 2 - (0 if vn == 'top' else 20)
            d.rectangle([vi * cell, si * cell, vi * cell + cell - 1, si * cell + cell - 1], outline=(200, 200, 200))
            d.text((vi * cell + 4, si * cell + 3), '%s f%d - %s' % (nm, k, vn), fill=(0, 0, 0))
            if vn != 'top':
                d.line([vi * cell, oy - ground * sc, vi * cell + cell, oy - ground * sc], fill=(170, 200, 170))
                d.line([vi * cell, oy, vi * cell + 8, oy], fill=(170, 170, 170))   # the avatar's origin height
            for a, b, s in lines:
                (x1, y1), (x2, y2) = f(P[a]), f(P[b])
                d.line([ox + x1 * sc, oy - y1 * sc, ox + x2 * sc, oy - y2 * sc], fill=col[s], width=2)
    img.save(out)
    print('preview:', out)


# --- v36: climbing a rope ------------------------------------------------------------------------------------------
# The rope hangs ROPE_X ft in front of the butt (the avatar faces it: tfcoop_climbto). Each hand grips it and slides
# down as the body rises, then lets go and reaches up past the other hand, a little to the side; the legs inchworm:
# knees drawn up with the feet off the rope, then the feet clamp it and push down.
ROPE_X = 0.95
ROPE_TOP, ROPE_LOW = 2.5, 1.35       # wrist heights: reaching up over the head / gripping at chest height


def rope_pose(base, hl, hr, feet_z, drawn, side_l=0.0, side_r=0.0, out_l=0.0, out_r=0.0):
    """Hands at wrist heights hl / hr (moved off the rope by side / out while they travel up), the feet at feet_z
    (drawn: 0 legs long, 1 knees up)."""
    r = dict(base)
    lean(r, 4.0)
    neck(r, base, -12.0)   # looking up the rope a little
    pos = (0.0, 0.0, 0.0)
    for side, h, sd, out in ((L, hl, side_l, out_l), (R, hr, side_r, out_r)):
        s = 1 if side == L else -1
        arm_to(r, pos, side, (ROPE_X - 0.1 - out, s * (0.05 + sd), h), (0.3, s * 0.8, -0.5))
    for side in (L, R):
        s = 1 if side == L else -1
        knee = (1.0, s * (0.3 + 0.4 * drawn), 0.2 + 0.6 * drawn)
        leg_to(r, pos, side, (ROPE_X - 0.2 - 0.25 * drawn, s * 0.09, feet_z), knee)
        foot_to(r, side, vnorm((0.35, -s * 0.35, -0.87)))   # toes down and in, round the rope
    return r


def build_rope(base):
    out = {}
    # hanging on: left hand up, right hand at the chest, feet clamping; a slow breath
    fr = []
    for k in range(60):
        b = 0.5 - 0.5 * math.cos(2 * math.pi * k / 60)
        fr.append(rope_pose(base, ROPE_TOP - 0.05 * b, ROPE_LOW + 0.35, -2.25 + 0.03 * b, 0.25))
    out['tfcropeh'] = (fr, [(0.0, 0.0, 0.0)] * 60)
    # climbing: one full cycle = a reach with each hand (1.2 s)
    n = 36
    fr, ps = [], []

    def hand(ph):   # ph 0..1: grip (slide down) for 0..0.6, reach up for 0.6..1
        if ph < 0.6:
            return ROPE_TOP - (ROPE_TOP - ROPE_LOW) * (ph / 0.6), 0.0, 0.0
        u = ease((ph - 0.6) / 0.4)
        a = math.sin(math.pi * u)
        return ROPE_LOW + (ROPE_TOP - ROPE_LOW) * u, 0.18 * a, 0.12 * a
    for k in range(n):
        t = k / n
        hl, sl, ol = hand(t)
        hr, sr, orr = hand((t + 0.5) % 1.0)
        # legs: drawn up (feet off) in the first half, clamp and push down in the second
        if t < 0.5:
            d = ease(t / 0.5)
            fz = -2.35 + 0.75 * d
        else:
            d = 1 - ease((t - 0.5) / 0.5)
            fz = -2.35 + 0.75 * d
        fr.append(rope_pose(base, hl, hr, fz, d, sl, sr, ol, orr))
        ps.append((0.0, 0.0, 0.05 * math.sin(2 * math.pi * 2 * t)))
    out['tfcrope'] = (fr, ps)
    return out


def preview_rope(out):
    """Stick figures of the rope motions (python make_poses.py preview_rope <out.png>; needs Pillow)."""
    from PIL import Image, ImageDraw
    with zipfile.ZipFile(os.path.join(mc.GAME, 'thief.kpf')) as z:
        tmi, comps, idle, _ = frames_of(z, mc.TEMPLATE)
    base = dict(idle[0]); base[8] = (1.0, 0.0, 0.0, 0.0)
    mots = build_rope(base)
    shots = [('tfcropeh', 0), ('tfcrope', 0), ('tfcrope', 9), ('tfcrope', 18), ('tfcrope', 27)]
    views = (('front', lambda p: (p[1], p[2])), ('right side', lambda p: (p[0], p[2])))
    cell, sc = 260, 34
    img = Image.new('RGB', (cell * 2, cell * len(shots)), 'white')
    d = ImageDraw.Draw(img)
    col = {'c': (0, 0, 0), 'l': (30, 80, 220), 'r': (220, 40, 40)}
    for si, (nm, k) in enumerate(shots):
        fr, ps = mots[nm]
        P, lines, _ = joints(fr[k], ps[k])
        for vi, (vn, f) in enumerate(views):
            ox, oy = vi * cell + cell // 2, si * cell + cell // 2 - 10
            d.rectangle([vi * cell, si * cell, vi * cell + cell - 1, si * cell + cell - 1], outline=(200, 200, 200))
            d.text((vi * cell + 4, si * cell + 3), '%s f%d - %s' % (nm, k, vn), fill=(0, 0, 0))
            x0 = ox + (ROPE_X * sc if vn == 'right side' else 0)   # the rope
            d.line([x0, si * cell + 15, x0, si * cell + cell - 5], fill=(160, 120, 60), width=2)
            for a, b, s in lines:
                (x1, y1), (x2, y2) = f(P[a]), f(P[b])
                d.line([ox + x1 * sc, oy - y1 * sc, ox + x2 * sc, oy - y2 * sc], fill=col[s], width=2)
    img.save(out)
    print('preview:', out)


if __name__ == '__main__' and len(sys.argv) > 2 and sys.argv[1] == 'preview_rope':
    preview_rope(sys.argv[2])
if __name__ == '__main__' and len(sys.argv) > 2 and sys.argv[1] == 'preview_use':
    preview_use(sys.argv[2])
if __name__ == '__main__' and len(sys.argv) < 2:
    main()
