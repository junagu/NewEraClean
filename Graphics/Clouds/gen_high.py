#!/usr/bin/env python3
"""Draws the large overhead fair-weather clouds: 256 x 32, wraps left to right.
Writes clouds_high.bin (column by column, 32 bytes each) beside this script."""
import os
import random

W, H = 256, 32
CLEAR, WHITE = 0, 0xE1             # 0 = gap (LDIX skips it); $E1 = the cloud's palette entry
SEED = 5                           # change for a different sky

rng = random.Random(SEED)
tile = [[CLEAR] * H for _ in range(W)]


def cloud(cx, base, width, height):
    """Round lumps on a flat base, tallest in the middle; the lowest rows are shaded."""
    half = width // 2
    lumps = [(x, base - 3, rng.randint(3, 5)) for x in range(-half + 4, half - 3, 6)]
    for pos, size in ((-0.22, 0.6), (0.05, 1.0), (0.27, 0.7)):
        r = max(4, int(height * size * 0.55))
        x = int(pos * width) + rng.randint(-3, 3)
        lumps.append((x, base - int(height * size) + r, r))
    for lx, ly, r in lumps:
        for dx in range(-r, r + 1):
            for dy in range(-r, r + 1):
                x, y = (cx + lx + dx) % W, ly + dy
                if dx * dx + dy * dy <= r * r and 0 <= y <= base:
                    under = y > base - 5
                    tile[x][y] = CLEAR if under and (x + y) & 1 else WHITE


# centre x, base row, width, height
for cx, base, width, height in [(40, 29, 66, 25), (130, 18, 38, 15), (196, 31, 78, 28)]:
    cloud(cx, base, width, height)

data = bytes(tile[x][y] for x in range(W) for y in range(H))
HERE = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(HERE, "clouds_high.bin"), "wb") as f:
    f.write(data)
print("wrote clouds_high.bin, covered: %d%%" % (100 * sum(v != CLEAR for v in data) // len(data)))
