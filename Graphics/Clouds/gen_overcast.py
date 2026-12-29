#!/usr/bin/env python3
"""Draws the overcast texture tile: 256 x 32, wraps left to right.
Writes clouds_over.bin (column by column, 32 bytes each) beside this script."""
import os
import random

W, H = 256, 32
CLEAR, PATCH = 0, 0xE1             # 0 = gap (the copper colours show); $E1 = the patch colour
SEED = 3                           # change for a different sky
CORE = 22                          # percent of the tile drawn solid
EDGE = 22                          # percent drawn as a checkerboard round the patches

rng = random.Random(SEED)


def noise(cell_x, cell_y):
    """Smooth noise 0..1 that repeats every 256 pixels across."""
    nx, ny = W // cell_x, H // cell_y + 2
    grid = [[rng.random() for _ in range(ny)] for _ in range(nx)]

    def at(x, y):
        i, fx = divmod(x, cell_x)
        j, fy = divmod(y, cell_y)
        fx, fy = fx / cell_x, fy / cell_y
        fx, fy = fx * fx * (3 - 2 * fx), fy * fy * (3 - 2 * fy)
        a = grid[i % nx][j] * (1 - fx) + grid[(i + 1) % nx][j] * fx
        b = grid[i % nx][j + 1] * (1 - fx) + grid[(i + 1) % nx][j + 1] * fx
        return a * (1 - fy) + b * fy

    return at


big, small = noise(32, 8), noise(16, 4)


def value(x, y):
    fade = min(1.0, (min(y, H - 1 - y) + 1) / 8)     # no hard top or bottom edge
    return (0.7 * big(x, y) + 0.3 * small(x, y)) * fade


values = sorted(value(x, y) for x in range(W) for y in range(H))
solid = values[len(values) * (100 - CORE) // 100]
soft = values[len(values) * (100 - CORE - EDGE) // 100]


def pixel(x, y):
    v = value(x, y)
    return PATCH if v >= solid or (v >= soft and (x + y) & 1) else CLEAR


data = bytes(pixel(x, y) for x in range(W) for y in range(H))
HERE = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(HERE, "clouds_over.bin"), "wb") as f:
    f.write(data)
print("wrote clouds_over.bin, covered: %d%%" % (100 * sum(v != CLEAR for v in data) // len(data)))
