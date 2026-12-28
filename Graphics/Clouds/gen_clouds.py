#!/usr/bin/env python3
"""Draws the fair-weather cloud tile: 256 x 32, wraps left to right.
Writes clouds_fair.bin (column by column, 32 bytes each) beside this script,
and clouds_preview.png if Pillow is installed."""
import os
import random

W, H = 256, 32
CLEAR, WHITE = 0, 0xE1             # 0 = gap (LDIX skips it); $E1 = the cloud's palette entry
SEED = 7                           # change for a different sky

rng = random.Random(SEED)
tile = [[CLEAR] * H for _ in range(W)]


def cloud(cx, base, width):
    """Round lumps on a flat base; the lowest rows are shaded."""
    # a row of small round bases, then a few bigger puffs standing up out of it
    lumps = []
    for x in range(-width // 2 + 3, width // 2 - 2, 5):
        r = rng.randint(3, 4)
        lumps.append((x, base - r + 1, r))
    big = max(1, width // 14)
    for i in range(big):
        x = int((i + 0.5) / big * width * 0.7 - width * 0.35) + rng.randint(-2, 2)
        r = max(3, int(width * rng.uniform(0.12, 0.2)))
        lumps.append((x, base - int(r * rng.uniform(0.8, 1.1)), r))
    for lx, ly, r in lumps:
        for dx in range(-r, r + 1):
            for dy in range(-r, r + 1):
                y = ly + dy
                if dx * dx + dy * dy <= r * r and 0 <= y <= base:
                    under = y > base - max(2, width // 14)
                    gx = (cx + lx + dx) % W
                    tile[gx][y] = CLEAR if under and (gx + y) & 1 else WHITE   # dithered underside


# centre x, base row, width
for cx, base, width in [(26, 27, 40), (88, 15, 22), (132, 30, 30),
                        (178, 20, 48), (232, 29, 18), (250, 10, 14)]:
    cloud(cx, base, width)

HERE = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(HERE, "clouds_fair.bin"), "wb") as f:
    f.write(bytes(tile[x][y] for x in range(W) for y in range(H)))
print("wrote clouds_fair.bin, covered: %d%%" % (100 * sum(v != CLEAR for c in tile for v in c) // (W * H)))

try:
    from PIL import Image
except ImportError:
    raise SystemExit("no Pillow: preview skipped")
COLOURS = {CLEAR: (73, 146, 219), WHITE: (255, 255, 255)}
img = Image.new("RGB", (W * 2, H + 16), COLOURS[CLEAR])
for x in range(W * 2):
    for y in range(H):
        img.putpixel((x, y + 8), COLOURS[tile[x % W][y]])
img.resize((W * 6, (H + 16) * 3), Image.NEAREST).save(os.path.join(HERE, "clouds_preview.png"))
