"""The partner avatar's carry and bow motions (tfcoop/motions/), next to the climbing ones (make_climb.py).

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


if __name__ == '__main__' and len(sys.argv) < 2:
    main()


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
