"""Partner avatar skins for Taffer's Co-op (tfcoop), v17.

Each base look (Garrett, the thief, the guards, the Hammerite) gets one copy of its HD sword mesh and one of its
HD bow mesh (mods/thiefee.kpf) in which the cloth material is renamed "replace0" and the sword "replace1". The
mission script then picks the textures at runtime with the OTxtRepr0/OTxtRepr1 properties (a full path,
"mesh/txt16/<name>"): the original cloth or a recolour, the sword or TFC_none (draws nothing: no sword in the hand
while holding the blackjack or nothing). So a colour is only a texture, and every look has an unarmed form.
HD material records sit in a KEX block after the classic mesh: name[20] (e.g. "ND-thief.psd"), alpha, ..., and the
index range; only the name is changed.

    python mods-src/_coop/make_skins.py            (numpy + Pillow; reads mods/thiefee.kpf)
    python mods-src/_coop/make_skins.py preview    (recolour texture previews only, to the folder in TFC_PREVIEW)
    python mods-src/_coop/make_skins.py previews <run tag>   (Settings-page pictures from a test=skins run)

Output: tfcoop/mesh/<model>.bin/.cal, tfcoop/mesh/txt16/<tex>.png/.mtl, tfcoop/sq_scripts/zz_coop_skins.nut (the
skin table) and the Settings page choices in tfcoop/local/menu/lua/coop.lua.
"""
import io
import os
import sys
import zipfile

import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
GAME = os.path.abspath(os.path.join(HERE, '..', '..'))
PKG = os.path.join(HERE, 'tfcoop')
HD = os.path.join(GAME, 'mods', 'thiefee.kpf')

# Outfits: key, name, sword mesh, its cloth, bow mesh, its cloth, our model id, recolour mask ("cool": dark, weakly
# coloured cloth - leather and skin stay; "red": strong reds only, for the Hammerite's robes), colours it takes.
# Bafford's guard has warm brown cloth like skin and leather: no colours. The Hammerite has no HD archer: his bow
# form is his sword mesh with the sword hidden and the game's HD bow put in his left hand while he draws.
OUTFITS = [
    ('garrett', 'Garrett', 'expgarsw', 'ND-thief', 'expgarb', 'ND-thiefbow', 'gar', 'cool', ['red', 'blue', 'green', 'grey']),
    ('thief', 'Hooded thief', 'thiefsw', 'ND-thiefpsw', 'thiefbow', 'ND-thiefpurp', 'thf', 'cool', ['red', 'blue', 'green', 'grey']),
    ('guard', 'City watch', 'mguard', 'ND-newguard', 'bowman2', 'ND-newguard', 'grd', 'cool', ['red', 'blue', 'green', 'grey']),
    ('bafford', "Bafford's guard", 'opguarsw', 'ND-opguard', 'opguabow', 'ND-opguard', 'baf', 'cool', []),
    ('mage', 'Mage tower guard', 'magswgu', 'ND-magswgu', 'magbowgu', 'ND-magswgu', 'mag', 'cool', ['red', 'blue', 'green', 'grey']),
    ('hammer', 'Hammerite', 'exphams4', 'ND-hamguard', None, None, 'ham', 'red', ['blue', 'green', 'grey']),
]
# colour key: (name on the Settings page, (hue in degrees or None for grey, saturation, brightness))
COLOURS = {
    'original': ('Original colours', None),
    'red': ('Crimson', (355, 0.55, 1.15)),
    'blue': ('Midnight blue', (222, 0.55, 1.15)),
    'green': ('Forest green', (105, 0.45, 1.1)),
    'grey': ('Ash grey', (None, 0.0, 1.6)),
}
TAGS = 'withsword'
# bright cloth (the City watch's lavender, the mage guards' teal): a red as light as that is pink - a darker crimson
DARK_RED = {'guard': 0.62, 'mage': 0.62}
NONE_MTL = """// Taffer's Co-op: a material that draws nothing (the partner avatar's sword while it holds something else)
render_material_only 1

render_pass
{
   texture $TEXTURE
   blend ZERO ONE
   shaded 0
}
"""


def recolour(rgba, hue, sat, bright, mode='cool'):
    """Cloth only: dark, weakly coloured pixels whose hue is teal/blue/grey. Skin, leather (warm, saturated)
    and bright metal stay as they are."""
    a = np.asarray(rgba).astype(np.float32) / 255.0
    rgb = a[..., :3]
    mx = rgb.max(-1); mn = rgb.min(-1); d = mx - mn
    s = np.where(mx > 0, d / np.maximum(mx, 1e-6), 0)
    # hue in degrees
    r, g, b = rgb[..., 0], rgb[..., 1], rgb[..., 2]
    h = np.zeros_like(mx)
    m = d > 1e-6
    rm = m & (mx == r); gm = m & (mx == g) & ~rm; bm = m & ~rm & ~gm
    h[rm] = (60 * ((g - b)[rm] / d[rm])) % 360
    h[gm] = 60 * ((b - r)[gm] / d[gm]) + 120
    h[bm] = 60 * ((r - g)[bm] / d[bm]) + 240
    warm = ((h < 50) | (h > 330)) & (s > 0.15)        # skin, leather, wood
    metal = (mx > 0.45) & (s < 0.12)                   # buckles, blade
    cloth = ~warm & ~metal
    if mode == 'red':                                  # the Hammerite's robes: strong reds only (his skin is paler)
        cloth = ((h >= 325) | (h <= 14)) & (s > 0.35)
        H, W = cloth.shape                             # his face (lips, beard shadow) is reddish too: its texture area stays
        cloth[int(H * 0.20):int(H * 0.48), int(W * 0.31):int(W * 0.50)] = False
        bright = bright * (1.6 if hue is None else 1.0)   # saturated red is dark in luminance: only the grey needs lifting
    # weight: full for clearly teal/grey cloth, fading out towards warm hues
    w = cloth.astype(np.float32)
    lum = 0.3 * r + 0.59 * g + 0.11 * b
    v = np.clip(lum * bright, 0, 1)
    if hue is None:
        out = np.stack([v, v, v], -1)
    else:
        # target colour at this brightness: hsv(hue, sat, v) scaled so luminance ~ v
        hh = hue / 60.0
        c = sat
        x = c * (1 - abs(hh % 2 - 1))
        base = {0: (c, x, 0), 1: (x, c, 0), 2: (0, c, x), 3: (0, x, c), 4: (x, 0, c), 5: (c, 0, x)}[int(hh) % 6]
        col = np.array(base, np.float32) + (1 - c)
        col_l = 0.3 * col[0] + 0.59 * col[1] + 0.11 * col[2]
        out = v[..., None] * (col / col_l)[None, None, :]
        out = np.clip(out, 0, 1)
    res = rgb * (1 - w[..., None]) + out * w[..., None]
    a[..., :3] = res
    return Image.fromarray((a * 255 + 0.5).astype(np.uint8), 'RGBA')


def previews(tag):
    """Settings-page pictures from a test=skins run (coop_run.ps1 <tag> menu test=skins avanim phases=23): each skin's
    sword shot and bow shot side by side -> tfcoop/local/menu/skins/<key>.png (shown under the skin row)."""
    from PIL import ImageEnhance
    runs = os.path.join(os.environ['TEMP'], 'tfcoop_runs')
    keys = [o[0] if c == 'original' else o[0] + '_' + c for o in OUTFITS for c in ['original'] + o[8]]
    out = os.path.join(PKG, 'local', 'menu', 'skins')
    os.makedirs(out, exist_ok=True)
    n = len(keys)
    for i, k in enumerate(keys):
        sw = Image.open(os.path.join(runs, '%s_av_p%02db.png' % (tag, 2 + i))).convert('RGB').crop((330, 250, 590, 688))
        bw = Image.open(os.path.join(runs, '%s_av_p%02db.png' % (tag, 2 + n + i))).convert('RGB').crop((160, 250, 590, 688))
        h = 230
        sw = sw.resize((round(sw.width * h / sw.height), h), Image.LANCZOS)
        bw = bw.resize((round(bw.width * h / bw.height), h), Image.LANCZOS)
        im = Image.new('RGB', (sw.width + bw.width, h))
        im.paste(sw, (0, 0)); im.paste(bw, (sw.width, 0))
        im = ImageEnhance.Brightness(im).enhance(1.7).resize((300, 230), Image.LANCZOS)   # one size: the page sets it exactly
        im.quantize(256, dither=Image.Dither.FLOYDSTEINBERG).save(os.path.join(out, k + '.png'), optimize=True)
    print('previews:', n, 'in', out)


def hd_member(z, name):
    """The largest archive member with this name (a few names appear twice, the low-poly copy in other case)."""
    c = [i for i in z.infolist() if i.filename.lower() == name.lower()]
    return z.read(max(c, key=lambda i: i.file_size)) if c else None


def rename_material(data, old, new):
    o = (old + '.psd').encode() + b'\0'
    i = data.find(o)
    assert i > 0 and data.find(o, i + 1) < 0, (old, i)
    n = (new + '.psd').encode()
    assert len(n) < 20, new
    return data[:i] + n.ljust(20, b'\0') + data[i + 20:]


def main():
    if len(sys.argv) > 2 and sys.argv[1] == 'previews':
        return previews(sys.argv[2])
    preview = len(sys.argv) > 1 and sys.argv[1] == 'preview'
    z = zipfile.ZipFile(HD)
    mesh, txt = os.path.join(PKG, 'mesh'), os.path.join(PKG, 'mesh', 'txt16')
    os.makedirs(txt, exist_ok=True)
    if not preview:   # start clean: only this run's files
        for d in (mesh, txt):
            for f in os.listdir(d):
                if f.lower().startswith('tc') and os.path.isfile(os.path.join(d, f)):
                    os.remove(os.path.join(d, f))
        open(os.path.join(txt, 'TFC_none.mtl'), 'w', newline='\r\n').write(NONE_MTL)
        Image.new('RGBA', (8, 8), (0, 0, 0, 0)).save(os.path.join(txt, 'TFC_none.png'))
        for key, name, sw, swc, bw, bwc, mid, mask, cols in OUTFITS:
            for src, cloth, kind in ((sw, swc, 's'), (bw, bwc, 'b')):
                if not src:
                    continue
                data = rename_material(hd_member(z, 'mesh/%s.bin' % src), cloth, 'replace0')
                if kind == 's':
                    data = rename_material(data, 'ND-plsword', 'replace1')
                open(os.path.join(mesh, 'tc%s%s.bin' % (mid, kind)), 'wb').write(data)
                open(os.path.join(mesh, 'tc%s%s.cal' % (mid, kind)), 'wb').write(hd_member(z, 'mesh/%s.cal' % src))
    rows, pv = [], []
    for key, name, sw, swc, bw, bwc, mid, mask, cols in OUTFITS:
        for col in ['original'] + cols:
            cname, rc = COLOURS[col]
            tex = {}
            for src, cloth, kind in ((sw, swc, 's'), (bw, bwc, 'b')):
                if not src:
                    continue
                if rc is None:
                    tex[kind] = 'mesh/txt16/' + cloth
                    continue
                if kind == 'b' and cloth == swc:   # the same texture on both meshes: one recolour
                    tex[kind] = tex['s']
                    continue
                newtex = 'TC-%s-%s-%s' % (key, col, kind)
                img = Image.open(io.BytesIO(hd_member(z, 'mesh/txt16/%s.dds' % cloth))).convert('RGBA')
                if col == 'red' and key in DARK_RED:
                    rc = (rc[0], 0.7, rc[2] * DARK_RED[key])
                out = recolour(img, *rc, mode=mask)
                pv.append((newtex, out))
                if not preview:   # DXT1: half the size of a PNG, and the textures have no real alpha
                    out.save(os.path.join(txt, newtex + '.dds'), pixel_format='DXT1')
                    mtl = hd_member(z, 'mesh/txt16/%s.mtl' % cloth).decode('utf-8', 'replace')
                    mtl = mtl.replace("from: '%s.png'" % cloth, "from: '%s' (Taffer's Co-op recolour of %s)" % (newtex, cloth))
                    open(os.path.join(txt, newtex + '.mtl'), 'w', newline='\r\n').write(mtl.replace('\r\n', '\n'))
                tex[kind] = 'mesh/txt16/' + newtex
            lk = key if col == 'original' else key + '_' + col
            ln = name if col == 'original' else '%s, %s' % (name, cname.lower())
            swm = 'tc%ss' % mid
            bwm = ('tc%sb' % mid) if bw else swm       # no bow mesh: the sword mesh, the bow attached while drawing
            rows.append((lk, ln, swm, bwm, TAGS, tex['s'], tex.get('b', tex['s'])))
    if preview:
        dest = os.environ.get('TFC_PREVIEW', '.')
        w = 256
        sheet = Image.new('RGB', (w * len(pv), w))
        for i, (_, im) in enumerate(pv):
            sheet.paste(im.convert('RGB').resize((w, w)), (i * w, 0))
        sheet.save(os.path.join(dest, 'skins_preview.png'))
        print('preview:', [k for k, _ in pv])
        return
    with open(os.path.join(PKG, 'sq_scripts', 'zz_coop_skins.nut'), 'w', newline='\r\n') as f:
        f.write("// Taffer's Co-op: the partner avatar looks (written by make_skins.py - edit the script, not this).\n")
        f.write("// key (<outfit> or <outfit>_<colour>): [name, sword mesh, bow mesh (the sword mesh: the bow is put in the hand\n")
        f.write("// while drawing), motion tags, cloth texture on the sword mesh, on the bow mesh]\n")
        f.write('::TFC_SKINS <- [\n')
        for k, name, sw, bw, tags, t0, t1 in rows:
            f.write('    ["%s", "%s", "%s", "%s", "%s", "%s", "%s"],\n' % (k, name.replace('"', '\\"'), sw, bw, tags, t0, t1))
        f.write('];\n')
    # the Settings page's choices (tfcoop/local/menu/lua/coop.lua, between the skins markers): the outfit, the colour,
    # and the colours each outfit takes
    lua = os.path.join(PKG, 'local', 'menu', 'lua', 'coop.lua')
    t = open(lua, encoding='utf-8').read()
    a = t.index('    -- skins (written by make_skins.py)\n'); b = t.index('    -- end skins\n')
    outfits = ', '.join('{ "%s", "%s" }' % (o[0], o[1].replace('"', '\\"')) for o in OUTFITS)
    colours = ', '.join('{ "%s", "%s" }' % (c, COLOURS[c][0]) for c in COLOURS)
    per = ', '.join('%s = { "original"%s }' % (o[0], ''.join(', "%s"' % c for c in o[8])) for o in OUTFITS)
    t = (t[:a] + '    -- skins (written by make_skins.py)\n    skin = { %s },\n    colour = { %s },\n    skin_colours = { %s },\n'
         % (outfits, colours, per) + t[b:])
    open(lua, 'w', encoding='utf-8', newline='\r\n').write(t)
    print('skins:', len(rows))


if __name__ == '__main__':
    main()
