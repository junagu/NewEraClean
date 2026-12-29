#!/usr/bin/env python3
"""Draws the distant fair-weather clouds: 256 x 32, wraps left to right.
Writes clouds_far.bin (column by column, 32 bytes each) beside this script."""
import os
import random

W, H = 256, 32
CLEAR, WHITE = 0, 0xE1             # 0 = gap (LDIX skips it); $E1 = the cloud's palette entry
SEED = 11                          # change for a different sky

rng = random.Random(SEED)
tile = [[CLEAR] * H for _ in range(W)]

# base row, clouds round the tile, narrowest, widest, height / width, look
RANKS = [(9, 6, 18, 28, 0.32, "shaded"),       # nearest of the far ones
         (18, 9, 11, 18, 0.28, "shaded"),
         (25, 12, 7, 12, 0.24, "plain"),
         (30, 15, 5, 10, 0.12, "faint")]       # slivers, half there


def ellipse(cx, base, rx, ry, look):
    """The top half of an ellipse on a flat base."""
    for dx in range(-rx, rx + 1):
        for dy in range(ry + 1):
            if (dx / (rx + 0.5)) ** 2 + (dy / (ry + 0.5)) ** 2 > 1:
                continue
            x, y = (cx + dx) % W, base - dy
            gap = (x + y) & 1 and (look == "faint" or (look == "shaded" and dy == 0))
            if 0 <= y < H and not gap:
                tile[x][y] = WHITE


for base, count, narrow, wide, shape, look in RANKS:
    for i in range(count):
        cx = int((i + rng.uniform(0.15, 0.85)) * W / count)
        width = rng.randint(narrow, wide)
        height = max(1, round(width * shape))
        y = base + rng.randint(-1, 1)
        ellipse(cx, y, width // 2, max(1, height * 2 // 3), look)     # the flat body
        ellipse(cx + rng.randint(-width // 6, width // 6), y,
                max(1, width // 4), height, look)                     # one puff standing up

data = bytes(tile[x][y] for x in range(W) for y in range(H))
HERE = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(HERE, "clouds_far.bin"), "wb") as f:
    f.write(data)
print("wrote clouds_far.bin, covered: %d%%" % (100 * sum(v != CLEAR for v in data) // len(data)))
