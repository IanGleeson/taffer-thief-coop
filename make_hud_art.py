"""Co-op HUD pictures -> tfcoop/intrface/ (needs Pillow: run WITHOUT -I)

    TFC_panel0..3.png       64x64 see-through dark tiles for the message panel, solid to faint (fade-out steps)
    TFC_arrow00..15.png     the partner arrow, 16 directions clockwise from up (22.5 degree steps), 128x128,
    TFC_arrowNN.mtl         "ui_scale 26 26": drawn 26 canvas units wide from 128 pixels, so it stays sharp at 4K
                            (a bitmap without one is drawn 1 pixel per canvas unit, about 4.5x blown up at 4K)
    TFC_font.png / .mtl     the partner's name tag letters (Podkova, the overlay's own font, from base.kpf), ASCII
                            32-126 in two colours (in sight / behind a wall) with a dark outline, FONT_PX pixels per
                            canvas unit; DarkOverlay has no font size (SetFont doesn't exist in the remaster), so the
                            tag draws them one by one with DrawSubBitmap
    ../sq_scripts/zz_coop_font.nut   the sheet's layout and each letter's advance (pixels) for the script
    ../local/menu/assets/coop_buttontile_single.png   the menu frame for a page with ONE button (Settings: Done):
                            the game's top tile's upper half over its bottom tile's lower half (@2x, base.kpf). A lone
                            main_link is "first last" and the game's .last rule (bottom tile) left it without a top
"""
import io
import os
import zipfile

from PIL import Image, ImageDraw, ImageFilter, ImageFont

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


FONT_PX = 5          # pixels per canvas unit (4K draws 4.5 screen pixels per unit)
FONT_LINE = 9        # canvas units from the top of the tallest letter to the bottom of the lowest (DrawString: 13)
FONT_COLOURS = ((240, 232, 212), (150, 146, 136))   # in sight, behind a wall (the tag's old text colours)
FONT_FIRST, FONT_LAST, FONT_COLS = 32, 126, 32
FONT_MARGIN = (4, 3)   # empty cells right and below: DrawSubBitmap cuts letters short of the sheet's real edges
FONT_PHASES = 4      # each letter at 0, 1/4, 1/2 and 3/4 of a canvas unit: DrawSubBitmap only places on whole units


def font():
    base = os.path.join(os.path.dirname(OUT), '..', '..', '..', 'base.kpf')
    ttf = zipfile.ZipFile(base).read('fonts/Podkova-Regular.ttf')
    line = FONT_LINE * FONT_PX
    size = 10
    while True:   # the biggest size whose ascent + descent fits the line
        a, d = ImageFont.truetype(io.BytesIO(ttf), (size + 1) * SS).getmetrics()
        if (a + d) / SS > line: break
        size += 1
    f = ImageFont.truetype(io.BytesIO(ttf), size * SS)
    asc, desc = f.getmetrics()
    chars = [chr(c) for c in range(FONT_FIRST, FONT_LAST + 1)]
    adv = [f.getlength(c) / SS for c in chars]
    pad = 2   # outline room, pixels, each side
    cw = -(-int(max(f.getbbox(c)[2] / SS for c in chars) + 2 * pad) // FONT_PX) * FONT_PX
    ch = -(-(line + 2 * pad) // FONT_PX) * FONT_PX
    rows = -(-len(chars) // FONT_COLS)
    sheet = Image.new('RGBA', ((FONT_COLS + FONT_MARGIN[0]) * cw, (2 * FONT_PHASES * rows + FONT_MARGIN[1]) * ch), (0, 0, 0, 0))
    for ci, col in enumerate(FONT_COLOURS):
      for ph in range(FONT_PHASES):
        for i, c in enumerate(chars):
            g = Image.new('L', (cw * SS, ch * SS), 0)
            ImageDraw.Draw(g).text(((pad + ph * FONT_PX / FONT_PHASES) * SS, (pad + (line - (asc + desc) / SS) / 2) * SS), c, font=f, fill=255)
            rim = g.filter(ImageFilter.MaxFilter(2 * SS + 1)).filter(ImageFilter.GaussianBlur(SS * 0.6))
            g = g.resize((cw, ch), Image.LANCZOS)
            rim = rim.resize((cw, ch), Image.LANCZOS)
            cell = Image.new('RGBA', (cw, ch), (8, 6, 4, 0))
            cell.putalpha(rim.point(lambda v: v * 190 // 255))
            cell.paste(Image.new('RGBA', (cw, ch), col + (255,)), (0, 0), g)
            x, y = (i % FONT_COLS) * cw, ((ci * FONT_PHASES + ph) * rows + i // FONT_COLS) * ch
            sheet.alpha_composite(cell, (x, y))
    sheet.save(os.path.join(OUT, 'TFC_font.png'), optimize=True)
    with open(os.path.join(OUT, 'TFC_font.mtl'), 'w', newline='\n') as fo:
        fo.write('ui_scale %d %d' % (sheet.width // FONT_PX, sheet.height // FONT_PX))
    nut = os.path.join(os.path.dirname(OUT), 'sq_scripts', 'zz_coop_font.nut')
    lines = [
        '// Written by make_hud_art.py: the name tag letter sheet intrface/TFC_font.png (Podkova, %d px per' % FONT_PX,
        '// canvas unit). Cells cellW x cellH pixels, cols per row, letters first..last in blocks of rows rows:',
        '// block (colour * phases + phase), colour 0 in sight / 1 behind a wall, phase = the letter moved right',
        '// by phase/phases of a canvas unit. adv = advance per letter in pixels; pad = outline room left of each letter.',
        '::TFC_FONT <- { px = %d, cellW = %d, cellH = %d, cols = %d, rows = %d, phases = %d, first = %d, last = %d, pad = %d, w = %d, h = %d,'
        % (FONT_PX, cw, ch, FONT_COLS, rows, FONT_PHASES, FONT_FIRST, FONT_LAST, pad, sheet.width, sheet.height),
        '    adv = [' + ', '.join('%.2f' % a for a in adv) + '] };',
    ]
    with open(nut, 'w', newline='\r\n') as fo:
        fo.write(''.join(l + '\n' for l in lines))
    print('font: size %d, sheet %dx%d, cell %dx%d' % (size, sheet.width, sheet.height, cw, ch))


def single_button_tile():
    base = os.path.join(os.path.dirname(OUT), '..', '..', '..', 'base.kpf')
    z = zipfile.ZipFile(base)
    top, bottom = (Image.open(io.BytesIO(z.read('menu/assets/menu_fg_main_buttontile_%s@2x.dds' % n))).convert('RGBA')
                   for n in ('top', 'bottom'))
    h = top.height // 2
    tile = bottom.copy()
    tile.paste(top.crop((0, 0, top.width, h)), (0, 0))
    out = os.path.join(os.path.dirname(OUT), 'local', 'menu', 'assets')
    os.makedirs(out, exist_ok=True)
    tile.save(os.path.join(out, 'coop_buttontile_single.png'), optimize=True)
    print('single button tile', tile.size)


if __name__ == '__main__':
    os.makedirs(OUT, exist_ok=True)
    panels()
    arrows()
    font()
    single_button_tile()
    print('written to', OUT)
