"""Co-op HUD pictures -> tfcoop/intrface/ (needs Pillow: run WITHOUT -I)

    TFC_panel0..3.png       64x64 see-through dark tiles for the message panel, solid to faint (fade-out steps)
    TFC_compass<tier>.png   the partner arrow (a compass needle in one fixed spot): COMPASS_FRAMES turns clockwise from up
                            in one sheet, drawn with DrawSubBitmap so the spin costs one bitmap
    TFC_font<tier>.png      the partner's name tag letters (FONT_FILE from base.kpf; Podkova is the overlay's own font),
                            ASCII 32-126 in two colours (in sight / behind a wall) with a dark outline, each letter at
                            quarter-unit steps across and down (the overlay draws on whole units); DarkOverlay has no font
                            size (SetFont doesn't exist in the remaster), so the tag draws them one by one
    ../sq_scripts/zz_coop_font.nut   the letter sheets' layout and each letter's advance for the script
    Tiers: every sheet comes in HUD_TIERS densities (1.5, 2.25, 3 and 4.5 pixels per canvas unit; the .mtl gives each
    the same size in canvas units). DrawSubBitmap clips its source rectangle at the bitmap's size in SCREEN pixels
    (engine 0x4510D0 compares texel coordinates with it), so a sheet denser than the screen loses its right and bottom
    parts: at 4K the screen has 4.5 pixels per unit, at 1080p 2.25. The script picks the densest sheet the screen can
    take (the proxy reports the window's scale as quest value tp_coop_hudscale).
    ../local/menu/assets/coop_buttontile_single.png   the menu frame for a page with ONE button (Settings: Done):
                            the game's top tile's upper half over its bottom tile's lower half (@2x, base.kpf). A lone
                            main_link is "first last" and the game's .last rule (bottom tile) left it without a top
    ../local/menu/assets/coop_popup_one.png   the orange message box with ONE wide button frame (v38), for co-op dialogs
                            with a single link: the game's two-button box (@2x) with the divider between its two frames
                            replaced by a straight piece of the left frame (its junction bolts go with it)
"""
import io
import os
import zipfile

from PIL import Image, ImageDraw, ImageFilter, ImageFont

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'tfcoop', 'intrface')
HUD_TIERS = (('15', 1.5), ('22', 2.25), ('30', 3.0), ('45', 4.5))   # sheet suffix, pixels per canvas unit
HI = 16          # pixels per canvas unit while drawing (every tier is made from these by shrinking)
ARROW_UNITS = 28  # the compass needle's frame, canvas units (a multiple of 4: whole pixels in every tier)
SS = 4   # supersampling of the arrow drawing


def panels():
    for i, a in enumerate((170, 120, 75, 35)):
        Image.new('RGBA', (64, 64), (14, 11, 8, a)).save(os.path.join(OUT, 'TFC_panel%d.png' % i), optimize=True)


def arrow_up():
    n = ARROW_UNITS * HI * SS // 4 * 4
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


def clear(prefix):
    for f in os.listdir(OUT):
        if f.startswith(prefix):
            os.remove(os.path.join(OUT, f))


def save_tiers(name, units_w, units_h, paste):
    """One sheet per tier: paste(sheet, tier_px) fills it. The .mtl makes every tier the same size in canvas units."""
    for suffix, px in HUD_TIERS:
        sheet = Image.new('RGBA', (round(units_w * px), round(units_h * px)), (0, 0, 0, 0))
        paste(sheet, px)
        sheet.save(os.path.join(OUT, '%s%s.png' % (name, suffix)), optimize=True)
        with open(os.path.join(OUT, '%s%s.mtl' % (name, suffix)), 'w', newline='\n') as f:
            f.write('ui_scale %d %d' % (units_w, units_h))
        print('%s%s: %dx%d' % (name, suffix, sheet.width, sheet.height))


COMPASS_FRAMES = 64   # 5.625 degree steps
COMPASS_COLS = 8


def compass():
    up = arrow_up()
    rows = -(-COMPASS_FRAMES // COMPASS_COLS)
    frames = [up.rotate(-360.0 * i / COMPASS_FRAMES, Image.BICUBIC) for i in range(COMPASS_FRAMES)]   # PIL turns anticlockwise

    def paste(sheet, px):
        size = round(ARROW_UNITS * px)
        for i, im in enumerate(frames):
            sheet.alpha_composite(im.resize((size, size), Image.LANCZOS), ((i % COMPASS_COLS) * size, (i // COMPASS_COLS) * size))
    clear('TFC_arrow'); clear('TFC_compass')   # v14's 16 single arrows, older sheets
    save_tiers('TFC_compass', COMPASS_COLS * ARROW_UNITS, rows * ARROW_UNITS, paste)


FONT_FILE = 'Podkova-Regular.ttf'   # from base.kpf fonts/ (the overlay's own font); --font picks another
FONT_LINE = 9        # canvas units from the top of the tallest letter to the bottom of the lowest (DrawString: 13)
FONT_COLOURS = ((240, 232, 212), (150, 146, 136))   # in sight, behind a wall (the tag's old text colours)
FONT_FIRST, FONT_LAST = 32, 126
FONT_COLS = 48       # letters per row (the 4.5 sheet stays under 4096 pixels wide)
FONT_PAD = 1         # canvas units of outline room left of and above each letter
FONT_CELL = (12, 12)  # cell size, canvas units (multiples of 4: whole pixels in every tier)
FONT_PHASES = 4      # each letter at 0, 1/4, 1/2 and 3/4 of a canvas unit across: the overlay places on whole units
FONT_VPHASES = 4     # and the same downwards (a tag moving on whole units shook by 2-4 screen pixels)


def font():
    base = os.path.join(os.path.dirname(OUT), '..', '..', '..', 'base.kpf')
    ttf = zipfile.ZipFile(base).read('fonts/' + FONT_FILE)
    line = FONT_LINE * HI
    size = 10
    while True:   # the biggest size whose ascent + descent fits the line
        a, d = ImageFont.truetype(io.BytesIO(ttf), size + 1).getmetrics()
        if a + d > line: break
        size += 1
    f = ImageFont.truetype(io.BytesIO(ttf), size)
    asc, desc = f.getmetrics()
    chars = [chr(c) for c in range(FONT_FIRST, FONT_LAST + 1)]
    adv = [f.getlength(c) / HI for c in chars]
    cw, ch = FONT_CELL[0] * HI, FONT_CELL[1] * HI
    widest = max(f.getbbox(c)[2] for c in chars) / HI + 2 * FONT_PAD + 1
    assert widest <= FONT_CELL[0], 'letters too wide for the cell: %.1f units' % widest
    cols = FONT_COLS
    rows = -(-len(chars) // cols)   # rows per block
    blocks = 2 * FONT_VPHASES * FONT_PHASES
    cells = []   # (x, y in cells, picture at HI)
    for ci, col in enumerate(FONT_COLOURS):
        for pv in range(FONT_VPHASES):
            for ph in range(FONT_PHASES):
                for i, c in enumerate(chars):
                    g = Image.new('L', (cw, ch), 0)
                    ImageDraw.Draw(g).text(((FONT_PAD + ph / FONT_PHASES) * HI,
                                            (FONT_PAD + pv / FONT_VPHASES) * HI + (line - (asc + desc)) / 2), c, font=f, fill=255)
                    rim = g.filter(ImageFilter.MaxFilter(7)).filter(ImageFilter.GaussianBlur(1.6))
                    cell = Image.new('RGBA', (cw, ch), (8, 6, 4, 0))
                    cell.putalpha(rim.point(lambda v: v * 190 // 255))
                    cell.paste(Image.new('RGBA', (cw, ch), col + (255,)), (0, 0), g)
                    cells.append((i % cols, ((ci * FONT_VPHASES + pv) * FONT_PHASES + ph) * rows + i // cols, cell))

    def paste(sheet, px):
        w, h = round(FONT_CELL[0] * px), round(FONT_CELL[1] * px)
        for x, y, cell in cells:
            sheet.alpha_composite(cell.resize((w, h), Image.LANCZOS), (x * w, y * h))
    clear('TFC_font')
    save_tiers('TFC_font', cols * FONT_CELL[0], blocks * rows * FONT_CELL[1], paste)
    nut = os.path.join(os.path.dirname(OUT), 'sq_scripts', 'zz_coop_font.nut')
    lines = [
        '// Written by make_hud_art.py: the name tag letter sheets intrface/TFC_font<tier>.png (%s), all laid out in' % FONT_FILE,
        '// canvas units: cells cellW x cellH, letters first..last, cols per row, in blocks of rows rows: block ((colour * vphases + down) *',
        '// phases + across), colour 0 in sight / 1 behind a wall, across / down = the letter moved right / down by that',
        '// many phases of a unit. adv = advance per letter; pad = outline room left of and above each letter; line =',
        '// the letters\' height. tiers / scales: the sheets\' suffixes and their pixels per canvas unit.',
        '::TFC_FONT <- { cellW = %d, cellH = %d, cols = %d, rows = %d, phases = %d, vphases = %d, first = %d, last = %d, pad = %d, line = %d,'
        % (FONT_CELL[0], FONT_CELL[1], cols, rows, FONT_PHASES, FONT_VPHASES, FONT_FIRST, FONT_LAST, FONT_PAD, FONT_LINE),
        '    tiers = [' + ', '.join('"%s"' % t for t, _ in HUD_TIERS) + '], scales = [' + ', '.join('%.2f' % p for _, p in HUD_TIERS) + '],',
        '    adv = [' + ', '.join('%.3f' % a for a in adv) + '] };',
    ]
    with open(nut, 'w', newline='\r\n') as fo:
        fo.write(''.join(l + '\n' for l in lines))
    print('font %s: size %d, widest %.1f units' % (FONT_FILE, size, widest))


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


def single_button_popup():
    base = os.path.join(os.path.dirname(OUT), '..', '..', '..', 'base.kpf')
    z = zipfile.ZipFile(base)
    box = Image.open(io.BytesIO(z.read('menu/assets/menu_fg_tech_popup1_orange@2x.dds'))).convert('RGBA')
    # @2x: the button row is y 640-865; the frames meet around x 1000-1115. A straight stretch of the left frame
    # (the same rows: bar above, frame edges, black inside, bar below) covers the join, fully over x 995-1115 and
    # faded in over 35 px on each side so the metal's colour doesn't change in a hard line.
    gap_x, gap_w, feather, src_x, y0, y1 = 960, 190, 35, 560, 640, 866
    piece = box.crop((src_x, y0, src_x + gap_w, y1))
    mask = Image.new('L', piece.size, 255)
    for x in range(feather):
        a = int(255 * (x + 1) / (feather + 1))
        for xx in (x, gap_w - 1 - x):
            mask.paste(a, (xx, 0, xx + 1, piece.height))
    box.paste(piece, (gap_x, y0), mask)
    out = os.path.join(os.path.dirname(OUT), 'local', 'menu', 'assets')
    os.makedirs(out, exist_ok=True)
    box.save(os.path.join(out, 'coop_popup_one.png'), optimize=True)
    print('one-button popup', box.size)
    tall_popups(z.read('menu/assets/menu_fg_tech_popup1_orange@2x.dds'), box, out)


TALL_EXTRA_DP = 224   # coop.rcss body.message.coop_tall: the box this much taller (dialog_message and dialog_links follow)


def tall_popup(box, extra):
    """The message box with its message panel `extra` px (@2x) taller: a band from the panel's middle (rows 300-620: the
    side frames run straight there) laid in after row 480 as often as needed, each join cross-faded over 24 px so the
    metal's texture runs on instead of being stretched."""
    split, b0, b1, fade = 480, 300, 620, 24
    band = box.crop((0, b0, box.width, b1))
    out = Image.new('RGBA', (box.width, box.height + extra))
    out.paste(box.crop((0, 0, box.width, split)), (0, 0))
    out.paste(box.crop((0, split, box.width, box.height)), (0, split + extra))
    y = split
    while y < split + extra:   # the band repeated, each piece faded in over the one before
        piece = band.crop((0, 0, box.width, min(band.height, split + extra - y + fade)))
        mask = Image.new('L', piece.size, 255)
        for k in range(min(fade, piece.height)):
            mask.paste(int(255 * (k + 1) / (fade + 1)), (0, k, piece.width, k + 1))
        out.paste(piece, (0, y - (fade if y > split else 0)), mask if y > split else None)
        y += band.height - fade if y > split else band.height
    # the lower part fades in over the last piece
    low = box.crop((0, split, box.width, split + fade))
    mask = Image.new('L', low.size, 0)
    for k in range(fade):
        mask.paste(int(255 * (k + 1) / (fade + 1)), (0, k, low.width, k + 1))
    out.paste(low, (0, split + extra), mask)
    return out


def tall_popups(orange_dds, one_box, out):
    extra = TALL_EXTRA_DP * 2
    two = Image.open(io.BytesIO(orange_dds)).convert('RGBA')
    tall_popup(two, extra).save(os.path.join(out, 'coop_popup_tall.png'), optimize=True)
    tall_popup(one_box, extra).save(os.path.join(out, 'coop_popup_one_tall.png'), optimize=True)
    print('tall popups', two.width, two.height + extra)


if __name__ == '__main__':
    import sys
    if '--font' in sys.argv:
        FONT_FILE = sys.argv[sys.argv.index('--font') + 1]
    if '--popups' in sys.argv:   # only the message box frames (the menu's co-op dialogs)
        single_button_popup()
        sys.exit(0)
    os.makedirs(OUT, exist_ok=True)
    panels()
    compass()
    font()
    single_button_tile()
    single_button_popup()
    print('written to', OUT)
