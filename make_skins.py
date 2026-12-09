"""Partner avatar skins for Taffer's Co-op (tfcoop).

Colour variants of the remaster's HD creature meshes: a copy of the mesh (and its .cal skeleton) with one
texture name changed (material names are fixed 16-byte fields, e.g. "ND-thief.psd"), plus a recoloured copy of
that texture with the original's .mtl (same specular map). Stock skins need no files: they use the game's own
meshes by name.

    python mods-src/_coop/make_skins.py            (numpy + Pillow; reads mods/thiefee.kpf)
    python mods-src/_coop/make_skins.py preview    (texture previews only, to the folder given by TFC_PREVIEW)
    python mods-src/_coop/make_skins.py previews <run tag>   (Settings-page pictures from a test=skins run)

Output: tfcoop/mesh/<model>.bin/.cal, tfcoop/mesh/txt16/<tex>.png/.mtl, and tfcoop/sq_scripts/zz_coop_skins.nut
(the skin table the mission script uses).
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

# Skins: key, name shown on the Settings page, sword model, bow model, motion tags the model's own NPCs carry.
# A recolour: (base skin key, {texture: new texture}, hue in degrees or None for grey, saturation, brightness).
STOCK = [
    ('garrett', 'Garrett', 'expgarsw', 'expgarb', 'withsword'),
    ('thief', 'Purple-hooded thief', 'thiefsw', 'thiefbow', 'withsword'),
    ('guard', 'City watch', 'mguard', 'bowman2', 'withsword'),
    ('bafford', 'Bafford\'s guard', 'opguarsw', 'opguabow', 'withsword'),
    ('mage', 'Mage tower guard', 'magswgu', 'magbowgu', 'withsword'),
    ('hammer', 'Hammerite', 'exphams4', 'hambow', 'withsword'),   # no HD Hammerite archer: the old hambow
]
RECOLOUR = [
    # key, name, base, model suffix, hue, saturation, brightness
    ('garrett_red', 'Garrett, crimson', 'garrett', 'r', 355, 0.55, 1.15),
    ('garrett_blue', 'Garrett, midnight blue', 'garrett', 'b', 222, 0.55, 1.15),
    ('garrett_green', 'Garrett, forest green', 'garrett', 'g', 105, 0.45, 1.1),
    ('garrett_grey', 'Garrett, ash grey', 'garrett', 'a', None, 0.0, 1.6),
    ('thief_red', 'Thief, red hood', 'thief', 'r', 355, 0.6, 1.1),
]
# the texture each base model's cloth is on (what a recolour replaces); short new names, 8 chars before .psd
CLOTH = {
    'expgarsw': 'ND-thief', 'expgarb': 'ND-thiefbow',
    'thiefsw': 'ND-thiefpsw', 'thiefbow': 'ND-thiefpurp',
    'mguard': 'ND-newguard', 'bowman2': 'ND-newguard',
}
MODEL_ID = {'expgarsw': 'tcgs', 'expgarb': 'tcgb', 'thiefsw': 'tcts', 'thiefbow': 'tctb', 'mguard': 'tcms', 'bowman2': 'tcmb'}


def recolour(rgba, hue, sat, bright):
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


def rename_material(data, old, new):
    old_b = (old + '.psd').encode(); new_b = (new + '.psd').encode()
    assert len(new_b) < 16, new
    i = data.find(old_b + b'\0')
    assert i > 0 and data.find(old_b + b'\0', i + 1) < 0, (old, i)
    return data[:i] + new_b + b'\0' * (len(old_b) - len(new_b)) + data[i + len(old_b):] if len(new_b) <= len(old_b) else \
        data[:i] + new_b + data[i + len(new_b):]


def previews(tag):
    """Settings-page pictures from a test=skins run (coop_run.ps1 <tag> menu test=skins avanim phases=23): each skin's
    sword shot and bow shot side by side -> tfcoop/local/menu/skins/<key>.png (shown under the skin row)."""
    from PIL import ImageEnhance
    runs = os.path.join(os.environ['TEMP'], 'tfcoop_runs')
    keys = [k for k, _, _, _, _ in STOCK] + [r[0] for r in RECOLOUR]
    out = os.path.join(PKG, 'local', 'menu', 'skins')
    os.makedirs(out, exist_ok=True)
    n = len(keys)
    for i, k in enumerate(keys):
        sw = Image.open(os.path.join(runs, '%s_av_p%02db.png' % (tag, 2 + i))).convert('RGB').crop((330, 250, 590, 688))
        bw = Image.open(os.path.join(runs, '%s_av_p%02db.png' % (tag, 2 + n + i))).convert('RGB').crop((230, 250, 590, 688))
        h = 230
        sw = sw.resize((round(sw.width * h / sw.height), h), Image.LANCZOS)
        bw = bw.resize((round(bw.width * h / bw.height), h), Image.LANCZOS)
        im = Image.new('RGB', (sw.width + bw.width, h))
        im.paste(sw, (0, 0)); im.paste(bw, (sw.width, 0))
        im = ImageEnhance.Brightness(im).enhance(1.7).resize((300, 230), Image.LANCZOS)   # one size: the page sets it exactly
        im.save(os.path.join(out, k + '.png'), optimize=True)
    print('previews:', n, 'in', out)


def main():
    if len(sys.argv) > 2 and sys.argv[1] == 'previews':
        return previews(sys.argv[2])
    preview = len(sys.argv) > 1 and sys.argv[1] == 'preview'
    z = zipfile.ZipFile(HD)
    low = {n.lower(): n for n in z.namelist()}
    stock = {k: (name, sw, bw, tags) for k, name, sw, bw, tags in STOCK}
    rows = [(k, name, sw, bw, tags) for k, name, sw, bw, tags in STOCK]
    os.makedirs(os.path.join(PKG, 'mesh', 'txt16'), exist_ok=True)
    if not preview:   # start clean: only this run's files
        for sub in ('mesh', os.path.join('mesh', 'txt16')):
            for f in os.listdir(os.path.join(PKG, sub)):
                if f.lower().startswith(('tc', 'tc-')) and os.path.isfile(os.path.join(PKG, sub, f)):
                    os.remove(os.path.join(PKG, sub, f))
    pv = []
    for key, name, base, suf, hue, sat, bright in RECOLOUR:
        _, sw, bw, tags = stock[base]
        models = []
        for src in (sw, bw):
            tex = CLOTH[src]
            newtex = 'TC-' + MODEL_ID[src][2:] + suf + tex[3:7]          # e.g. TC-gsrthie
            newtex = newtex[:12]
            img = Image.open(io.BytesIO(z.read(low['mesh/txt16/%s.dds' % tex.lower()]))).convert('RGBA')
            out = recolour(img, hue, sat, bright)
            pv.append((key + ' ' + src, out))
            model = MODEL_ID[src] + suf                                    # e.g. tcgsr
            models.append(model)
            if preview:
                continue
            out.save(os.path.join(PKG, 'mesh', 'txt16', newtex + '.png'))
            mtl = z.read(low['mesh/txt16/%s.mtl' % tex.lower()]).decode('utf-8', 'replace')
            mtl = mtl.replace("from: '%s.png'" % tex, "from: '%s.png' (Taffer's Co-op recolour of %s)" % (newtex, tex))
            open(os.path.join(PKG, 'mesh', 'txt16', newtex + '.mtl'), 'w', newline='\r\n').write(mtl)
            data = rename_material(z.read(low['mesh/%s.bin' % src]), tex, newtex)
            open(os.path.join(PKG, 'mesh', model + '.bin'), 'wb').write(data)
            open(os.path.join(PKG, 'mesh', model + '.cal'), 'wb').write(z.read(low['mesh/%s.cal' % src]))
        rows.append((key, name, models[0], models[1], tags))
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
        f.write('// Taffer\'s Co-op: the partner avatar skins (written by make_skins.py - edit the script, not this).\n')
        f.write('// key: [name, model with a sword, model with a bow, the motion tags that model\'s own NPCs carry]\n')
        f.write('::TFC_SKINS <- [\n')
        for k, name, sw, bw, tags in rows:
            f.write('    ["%s", "%s", "%s", "%s", "%s"],\n' % (k, name.replace('"', '\\"'), sw, bw, tags))
        f.write('];\n')
    # the Settings page's choices (tfcoop/local/menu/lua/coop.lua, between the skins markers)
    lua = os.path.join(PKG, 'local', 'menu', 'lua', 'coop.lua')
    t = open(lua, encoding='utf-8').read()
    a = t.index('    -- skins (written by make_skins.py)\n'); b = t.index('    -- end skins\n')
    items = ', '.join('{ "%s", "%s" }' % (k, name.replace('"', '\\"')) for k, name, _, _, _ in rows)
    t = t[:a] + '    -- skins (written by make_skins.py)\n    skin = { %s },\n' % items + t[b:]
    open(lua, 'w', encoding='utf-8', newline='\r\n').write(t)
    print('skins:', len(rows))


if __name__ == '__main__':
    main()
