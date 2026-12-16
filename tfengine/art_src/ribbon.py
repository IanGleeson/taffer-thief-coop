# The Black Market ribbon (menu/assets/tfe_ribbon.png): a plum cloth ribbon, gold edge threads, notched foot.
# Drawn at 2x (34 x 144 px = 17 x 72 dp), colour premultiplied by alpha. Run: python ribbon.py <out.png>
import sys
import numpy as np
from PIL import Image, ImageFilter

W, H, NOTCH = 34, 144, 16
rng = np.random.default_rng(7)
y, x = np.mgrid[0:H, 0:W].astype(float)
u = (x + 0.5) / W * 2 - 1                                  # -1 .. 1 across
shade = 0.70 + 0.30 * np.cos(u * 1.35)                    # the cloth curves away at the edges
weave = 0.94 + 0.06 * ((np.sin(x * 2.1) * np.sin(y * 1.7)) > 0)   # fine weave
grain = 0.96 + 0.04 * rng.random((H, 1))                   # threads along the length
sheen = 1 + 0.10 * np.exp(-((u + 0.35) ** 2) / 0.02)       # a soft highlight left of the middle
col = np.stack([88 * np.ones_like(u), 36 * np.ones_like(u), 110 * np.ones_like(u)], -1)
rgb = col * (shade * weave * grain * sheen)[..., None]
gold = np.array([170, 132, 70], float)
for cx in (3, W - 4):                                      # gold edge threads
    rgb[:, cx] = rgb[:, cx] * 0.35 + gold * 0.65 * (0.85 + 0.15 * rng.random((H, 1)))
rgb[:, :2] *= 0.55; rgb[:, -2:] *= 0.55                     # dark selvedge
rgb[:6] *= np.linspace(0.55, 1, 6)[:, None, None]          # folded over the row's top edge
alpha = np.full((H, W), 255.0)
for yy in range(H - NOTCH, H):                             # the V notch at the foot
    k = (yy - (H - NOTCH) + 1) * (W / 2) / NOTCH
    alpha[yy, np.abs(x[yy] + 0.5 - W / 2) < k] = 0
rgb[H - NOTCH - 2:] *= 0.88
img = Image.fromarray(np.dstack([np.clip(rgb, 0, 255), alpha]).astype(np.uint8), 'RGBA')
img = img.filter(ImageFilter.SMOOTH)                       # soften the notch edge a little
a = np.asarray(img).astype(float); a[..., 3] = np.where(alpha > 0, a[..., 3], 0)
# premultiplied: the menu's renderer adds a texture's colour as it is (run s1: the notch's clear pixels showed purple)
a[..., :3] *= a[..., 3:4] / 255
Image.fromarray(np.clip(a + 0.5, 0, 255).astype(np.uint8), 'RGBA').save(sys.argv[1])
