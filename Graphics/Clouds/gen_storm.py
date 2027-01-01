#!/usr/bin/env python3
"""Draws the storm sky: bands that get thinner and closer towards the horizon.
Screen rows 10..105, cut into three 256 x 32 tiles that wrap left to right.
Writes clouds_storm_top.bin, _mid.bin and _far.bin (column by column) beside this script."""
import math
import os
import random

W, TOP, ROWS, HORIZON = 256, 10, 96, 133
CLEAR, PATCH = 0, 0xE1
SEED = 5            # change for a different sky
CORE = 38           # percent drawn solid
EDGE = 18           # percent drawn as a checkerboard round the bands
BANDS = 4.0         # more = closer bands

rng = random.Random(SEED)


def noise(cell):
    """Smooth noise 0..1, repeating every 256 across; y is in band units."""
    nx = W // cell
    grid = [[rng.random() for _ in range(64)] for _ in range(nx)]

    def at(x, y):
        i, fx = divmod(x, cell)
        j = math.floor(y)
        fx, fy = fx / cell, y - j
        fx, fy = fx * fx * (3 - 2 * fx), fy * fy * (3 - 2 * fy)
        a = grid[i % nx][j % 64] * (1 - fx) + grid[(i + 1) % nx][j % 64] * fx
        b = grid[i % nx][(j + 1) % 64] * (1 - fx) + grid[(i + 1) % nx][(j + 1) % 64] * fx
        return a * (1 - fy) + b * fy

    return at


wide, middle, narrow = noise(64), noise(32), noise(16)


def value(x, row):
    y = TOP + row
    depth = -BANDS * math.log(HORIZON - y)          # band spacing shrinks with distance
    far = row / (ROWS - 1)                          # 0 overhead, 1 distant
    lumps = (1 - far) * wide(x, depth * 2) + middle(x, depth * 2) * 0.6 + far * narrow(x, depth * 2)
    lumps /= 1.6
    stripe = math.sin(2 * math.pi * depth + 3 * (wide(x, depth) - 0.5))
    fade = min(1.0, (row + 1) / 8, (ROWS - row) / 8)
    return (0.25 * stripe + lumps) * fade


values = sorted(value(x, r) for x in range(W) for r in range(ROWS))
solid = values[len(values) * (100 - CORE) // 100]
soft = values[len(values) * (100 - CORE - EDGE) // 100]


def pixel(x, row):
    v = value(x, row)
    return PATCH if v >= solid or (v >= soft and (x + row) & 1) else CLEAR


picture = [[pixel(x, r) for r in range(ROWS)] for x in range(W)]

if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    for n, name in enumerate(("top", "mid", "far")):
        data = bytes(picture[x][r] for x in range(W) for r in range(n * 32, n * 32 + 32))
        with open(os.path.join(here, "clouds_storm_%s.bin" % name), "wb") as f:
            f.write(data)
    print("wrote 3 storm tiles")
