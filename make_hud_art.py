"""Co-op HUD pictures -> tfcoop/intrface/ (needs Pillow: run WITHOUT -I)

    TFC_panel0..3.png       64x64 see-through dark tiles for the message panel, solid to faint (fade-out steps)
    TFC_arrow00..15.png     the partner arrow, 16 directions clockwise from up (22.5 degree steps), 128x128,
    TFC_arrowNN.mtl         "ui_scale 26 26": drawn 26 canvas units wide from 128 pixels, so it stays sharp at 4K
                            (a bitmap without one is drawn 1 pixel per canvas unit, about 4.5x blown up at 4K)
"""
import os

from PIL import Image, ImageDraw, ImageFilter

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'tfcoop', 'intrface')
ARROW_PX = 128
ARROW_UNITS = 26
SS = 4   # supersampling


def panels():
    for i, a in enumerate((170, 120, 75, 35)):
        Image.new('RGBA', (64, 64), (14, 11, 8, a)).save(os.path.join(OUT, 'TFC_panel%d.png' % i), optimize=True)


def arrow_up():
    n = ARROW_PX * SS
    im = Image.new('RGBA', (n, n), (0, 0, 0, 0))
    s = n / 96.0
    # an arrowhead pointing up with a notch at the back
    pts = [(48 * s, 14 * s), (76 * s, 74 * s), (48 * s, 60 * s), (20 * s, 74 * s)]
    shadow = Image.new('L', (n, n), 0)
    ImageDraw.Draw(shadow).polygon([(x + 3 * s, y + 4 * s) for x, y in pts], fill=200)
    shadow = shadow.filter(ImageFilter.GaussianBlur(4 * s))
    im.paste((0, 0, 0, 255), (0, 0), shadow)
    d = ImageDraw.Draw(im)
    d.polygon(pts, fill=(24, 18, 10, 255))                       # dark rim
    inner = [(48 * s, 22 * s), (70 * s, 68 * s), (48 * s, 56 * s), (26 * s, 68 * s)]
    d.polygon(inner, fill=(228, 188, 92, 255))                   # gold
    hl = [(48 * s, 22 * s), (48 * s, 56 * s), (26 * s, 68 * s)]  # lit left half
    d.polygon(hl, fill=(246, 214, 130, 255))
    return im


def arrows():
    up = arrow_up()
    for i in range(16):
        im = up.rotate(-22.5 * i, Image.BICUBIC)                 # PIL turns anticlockwise
        im = im.resize((ARROW_PX, ARROW_PX), Image.LANCZOS)
        name = 'TFC_arrow%02d' % i
        im.save(os.path.join(OUT, name + '.png'), optimize=True)
        with open(os.path.join(OUT, name + '.mtl'), 'w', newline='\n') as f:
            f.write('ui_scale %d %d' % (ARROW_UNITS, ARROW_UNITS))


if __name__ == '__main__':
    os.makedirs(OUT, exist_ok=True)
    panels()
    arrows()
    print('written to', OUT)
