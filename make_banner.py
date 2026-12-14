"""The GitHub page's banner: docs/banner.png (1280 x 420), two thieves in Lord Bafford's street.

The figure in co-op only ever shows the OTHER player, so two thieves can't be in one game picture. The host's camera
stood still (coop_run `bannershot`, run bn4) for three pictures: the empty street (tfcoop/art_src/banner_plate.png),
the hooded thief in midnight blue with the sword ready (banner_thief.png) and Garrett drawing the bow
(banner_garrett.png). Each figure is cut out where its picture differs from the empty street, inside a box round it
(a light at the top of the frame flickers), and laid on the empty street: Garrett first, the nearer thief over him.
Then the dark tones are lifted a little, a strip above the HUD is kept, and the mod's name goes on the dark corner to
the left in the game's menu headline font, Carleton Headline (read from the game's base.kpf, not copied here), as
the Mods-menu picture (mods-src/tools/make_mod_images.py).

Run: python mods-src/_coop/make_banner.py  (needs Pillow and numpy, so not under -I)
"""
import io
import os
import zipfile

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
ART = os.path.join(HERE, 'tfcoop', 'art_src')
GAME = os.path.dirname(os.path.dirname(HERE))
OUT = os.path.join(HERE, 'docs', 'banner.png')
W, H = 1280, 420
TOP = 200                 # the strip of the 1280 x 720 pictures (the HUD starts near y 680)
BASE = 'banner_garrett.png'   # the scene itself: Garrett drawing at the guard running down the street
FIGURES = (               # cut-outs laid on it: picture, box (x0, y0, x1, y1), sideways shift in pixels; back to front
    # the hooded thief in midnight blue, sword ready, in front; where he stood he hid the guard, so he goes a little to
    # his right (the same distance from the camera, so the same size); the box starts below the lamp, which flickers
    ('banner_thief.png', (700, 255, 1180, 680), -110),   # clear of the title, the guard still in view
)


def load(name):
    return np.asarray(Image.open(os.path.join(ART, name)).convert('RGB'), np.float32)


def cutout(pic, plate, box):
    """0..1 mask of where pic differs from the empty street inside box, filled and softened at the edge."""
    d = np.abs(pic - plate).sum(2)
    m = np.zeros(d.shape, np.uint8)
    x0, y0, x1, y1 = box
    m[y0:y1, x0:x1] = (d[y0:y1, x0:x1] > 36) * 255
    img = Image.fromarray(m).filter(ImageFilter.MaxFilter(5)).filter(ImageFilter.MinFilter(3))   # close small gaps
    # fill the holes: where the figure happens to match the street (the thief's eye showed the wall through), the
    # outside can't reach from the box edge - flood the outside, and everything else is the figure
    fill = img.copy()
    ImageDraw.floodfill(fill, (x0, y0), 128)
    img = Image.fromarray(np.where(np.asarray(fill) == 128, 0, 255).astype(np.uint8))
    img.paste(0, (0, 0, img.width, y0)); img.paste(0, (0, y1, img.width, img.height))
    img.paste(0, (0, 0, x0, img.height)); img.paste(0, (x1, 0, img.width, img.height))
    return np.asarray(img.filter(ImageFilter.GaussianBlur(1.0)), np.float32)[..., None] / 255.0


def main():
    plate = load('banner_plate.png')
    out = load(BASE)
    for name, box, dx in FIGURES:
        pic = load(name)
        a = cutout(pic, plate, box)
        pic, a = np.roll(pic, dx, axis=1), np.roll(a, dx, axis=1)
        out = out * (1 - a) + pic * a
    # lift the dark tones (the street is lit for a thief, not for a web page)
    out = 255.0 * (np.clip(out, 0, 255) / 255.0) ** 0.78
    bg = Image.fromarray(out.astype(np.uint8)).crop((0, TOP, W, TOP + H)).convert('RGBA')
    # darker behind the title (left) and at the bottom edge
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    a = np.clip(1.0 - xx / (W * 0.5), 0, 1) ** 1.5 * 170 + np.clip((yy - H * 0.8) / (H * 0.2), 0, 1) * 110
    bg.alpha_composite(Image.fromarray(np.dstack([np.zeros((H, W, 3), np.uint8), np.clip(a, 0, 255).astype(np.uint8)]), 'RGBA'))
    d = ImageDraw.Draw(bg)
    with zipfile.ZipFile(os.path.join(GAME, 'base.kpf')) as z:
        data = z.read('fonts/CARLETON_HEADLINE_FONT.ttf')
    f, fs = ImageFont.truetype(io.BytesIO(data), 74), ImageFont.truetype(io.BytesIO(data), 30)
    x, y = 70, H // 2 - 72
    tw = d.textlength("Taffer's Co-op", font=f)   # the line under it is centred under the title
    for text, font, col, dy in (("Taffer's Co-op", f, (236, 226, 200, 255), 0), ('two thieves, one dark project', fs, (190, 176, 140, 255), 98)):
        tx = x + (tw - d.textlength(text, font=font)) / 2
        d.text((tx + 3, y + dy + 3), text, font=font, fill=(0, 0, 0, 210))
        d.text((tx, y + dy), text, font=font, fill=col)
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    bg.convert('RGB').save(OUT, optimize=True)
    print('banner:', OUT, os.path.getsize(OUT), 'bytes')


if __name__ == '__main__':
    main()
