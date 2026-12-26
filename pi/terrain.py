# terrain.py - Pi-side port of pass 1 of the Z80 terrain renderer (renderer.asm), fine rows.
#
# Reproduces Renderer3D_DrawMesh's sampling arithmetic exactly (16 bit wrap, truncation, clamps)
# so that the reply can replace the Z80's own pass 1 byte for byte.  Verified against the real
# Z80 routines in test_terrain.py (see the notes there for the two routines that are stubs).
# Fine rows only (rows 0-25); the 10 backdrop rows are not ported yet.
#
# No allocation tricks: plain Python, for correctness first.  Move to C once it matches.
import os
import struct

SIN = [
    0, 2, 3, 5, 6, 8, 9, 11, 12, 14, 16, 17, 19, 20, 22, 23,
    24, 26, 27, 29, 30, 32, 33, 34, 36, 37, 38, 39, 41, 42, 43, 44,
    45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 56, 57, 58, 59,
    59, 60, 60, 61, 61, 62, 62, 62, 63, 63, 63, 64, 64, 64, 64, 64,
    64, 64, 64, 64, 64, 64, 63, 63, 63, 62, 62, 62, 61, 61, 60, 60,
    59, 59, 58, 57, 56, 56, 55, 54, 53, 52, 51, 50, 49, 48, 47, 46,
    45, 44, 43, 42, 41, 39, 38, 37, 36, 34, 33, 32, 30, 29, 27, 26,
    24, 23, 22, 20, 19, 17, 16, 14, 12, 11, 9, 8, 6, 5, 3, 2,
    0, -2, -3, -5, -6, -8, -9, -11, -12, -14, -16, -17, -19, -20, -22, -23,
    -24, -26, -27, -29, -30, -32, -33, -34, -36, -37, -38, -39, -41, -42, -43, -44,
    -45, -46, -47, -48, -49, -50, -51, -52, -53, -54, -55, -56, -56, -57, -58, -59,
    -59, -60, -60, -61, -61, -62, -62, -62, -63, -63, -63, -64, -64, -64, -64, -64,
    -64, -64, -64, -64, -64, -64, -63, -63, -63, -62, -62, -62, -61, -61, -60, -60,
    -59, -59, -58, -57, -56, -56, -55, -54, -53, -52, -51, -50, -49, -48, -47, -46,
    -45, -44, -43, -42, -41, -39, -38, -37, -36, -34, -33, -32, -30, -29, -27, -26,
    -24, -23, -22, -20, -19, -17, -16, -14, -12, -11, -9, -8, -6, -5, -3, -2,
]

LAND_SHADE = [
    36, 44, 52, 60, 60, 68, 68, 76, 76, 84, 84, 84, 92, 92, 92, 92,
    100, 100, 100, 100, 108, 108, 108, 116, 116, 116, 116, 116, 124, 124, 124, 124,
    124, 132, 132, 132, 132, 132, 132, 140, 140, 140, 140, 140, 140, 140, 140, 148,
    148, 148, 148, 148, 148, 148, 148, 156, 156, 156, 156, 156, 156, 156, 164, 164,
    164, 164, 164, 164, 164, 164, 164, 164, 172, 172, 172, 172, 172, 172, 172, 172,
    172, 180, 180, 180, 180, 180, 180, 180, 180, 180, 180, 180, 188, 188, 188, 188,
    188, 188, 188, 188, 188, 188, 188, 196, 196, 196, 196, 196, 196, 196, 196, 196,
    196, 196, 196, 196, 204, 204, 204, 204, 204, 204, 204, 204, 204, 204, 204, 204,
    204, 204, 212, 212, 212, 212, 212, 212, 212, 212, 212, 212, 212, 212, 212, 212,
    212, 220, 220, 220, 220, 220, 220, 220, 220, 220, 220, 220, 220, 220, 220, 220,
    220, 228, 228, 228, 228, 228, 228, 228, 228, 228, 228, 228, 228, 228, 228, 228,
    228, 236, 236, 236, 236, 236, 236, 236, 236, 236, 236, 236, 236, 236, 236, 236,
    244, 244, 244, 244, 244, 244, 244, 244, 244, 244, 244, 244, 244, 244, 244, 244,
    252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252,
    252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252,
    252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252,
]

# ---------------------------------------------------------------------------
# Row depths of the fine rows (Q6 samples, 64 = one sample), nearest first.
FINE_DEPTHS = [2, 4, 6, 8, 10, 12, 14, 16, 18, 24, 32, 42, 56, 72, 96, 126,
               166, 220, 248, 280, 316, 356, 402, 452, 510, 576]
FINE_ROWS = 26
COLS = 21
RELIEF_NUM = 5            # RENDER3D_RELIEF_NUM
RELIEF_SHIFT = 4          # RENDER3D_RELIEF_SHIFT
DEPTH_FRAC = 6            # RENDER3D_DEPTH_FRAC
COLUMN_SHIFT = 3          # MESH_COLUMN_SHIFT
WINDOW = 200              # the Z80 window: samples 0..199, edges repeat

REQ = struct.Struct('<HHBbHHHHbB')  # camX camY angle wE camH horizon Sx0 Sy0 wN pad  (16 bytes)


class Req:
    """TERRAIN_P1 request (16 bytes): camera in window coordinates (8.8), angle 0..255, camera height (dm),
    horizon row, window origin in world samples, and the light direction (Glue_LightWE / Glue_LightWN)."""
    def __init__(self, camx, camy, angle, cam_h, horizon, sx0=0, sy0=0, we=63, wn=-63):
        self.camx, self.camy, self.angle = camx, camy, angle
        self.cam_h, self.horizon, self.sx0, self.sy0 = cam_h, horizon, sx0, sy0
        self.we, self.wn = we, wn

    @classmethod
    def parse(cls, payload):
        camx, camy, angle, we, cam_h, horizon, sx0, sy0, wn, _pad = REQ.unpack(payload)
        return cls(camx, camy, angle, cam_h, horizon, sx0, sy0, we, wn)

    def pack(self):
        return REQ.pack(self.camx, self.camy, self.angle, self.we, self.cam_h, self.horizon,
                        self.sx0, self.sy0, self.wn, 0)


def s16(v):
    v &= 0xFFFF
    return v - 65536 if v & 0x8000 else v


def depth_mul(half, a):
    """Renderer3D_Mesh_DepthMul: half a depth * signed Q6 sin/cos / 32, 16 bit, truncated towards zero."""
    neg = a < 0
    m = -a if neg else a
    p = ((half * m) & 0xFFFF) >> 5
    return (-p) & 0xFFFF if neg else p


def to_sample(v):
    """Renderer3D_Mesh_ToSample: signed Q6 -> (sample 0..199, fraction 0..255)."""
    v &= 0xFFFF
    if v & 0x8000:
        return 0, 0
    s = v >> 6
    if s >= 199:
        return 199, 0
    return s, (v & 63) << 2


def lerp(a, b, f):
    """Terrain_Lerp: a + (b - a) * f / 256, magnitude floored, then signed."""
    d = (b - a) & 0xFFFF
    neg = d & 0x8000
    if neg:
        d = (-d) & 0xFFFF
    r = (((d >> 8) * f) + (((d & 255) * f) >> 8)) & 0xFFFF
    if neg:
        r = (-r) & 0xFFFF
    return (a + r) & 0xFFFF


def light_level(d16):
    """Renderer3D_Mesh_LightLevel: east - north height difference -> 0..4 (2 = flat)."""
    d = d16 & 0xFFFF
    neg = d & 0x8000
    if neg:
        d = (-d) & 0xFFFF
    if d < 100:
        return 2
    step = 1 if d - 100 < 200 else 2
    return 2 - step if neg else 2 + step


def clamp_y(y16):
    """Renderer3D_ClampY: signed 16 bit -> 1..255 (row 0 is left to the sky)."""
    y = s16(y16)
    return 1 if y < 1 else 255 if y > 255 else y


def calc_screen_y(height, depth, cam_h, horizon):
    """Renderer3D_CalculateScreenY: horizon -/+ |camH - h| * 5 / (depth * 32 / 64), quotient <= 255."""
    diff = cam_h - height
    above = False
    if diff < 0:
        diff = height - cam_h
        above = True
    if diff >= 65535 // RELIEF_NUM + 1:
        diff = 65535 // RELIEF_NUM
    num = diff * RELIEF_NUM
    den = depth >> (DEPTH_FRAC - RELIEF_SHIFT)
    if den == 0:
        den = 1
    q = num // den
    if q > 255:
        q = 255
    return clamp_y((horizon - q) if above else (horizon + q))


def fine_points(req, row, word_at):
    """Pass 1 for one fine row: list of 21 [Y, shade], before smoothing.
    word_at(x, y) = sample word at window position (x, y) 0..199: bits 0-13 height dm, 14-15 water class."""
    depth = FINE_DEPTHS[row]
    sin = SIN[req.angle & 255]
    cos = SIN[(req.angle + 64) & 255]
    half = depth >> 1
    dsin = depth_mul(half, sin)
    dcos = depth_mul(half, cos)
    cdx = (s16(dcos) >> COLUMN_SHIFT) & 0xFFFF
    cdy = (-(s16(dsin) >> COLUMN_SHIFT)) & 0xFFFF
    px = ((req.camx >> 2) + dsin - 10 * s16(cdx)) & 0xFFFF
    py = ((req.camy >> 2) + dcos - 10 * s16(cdy)) & 0xFFFF
    pts = []
    for _ in range(COLS):
        x, fx = to_sample(px)
        y, fy = to_sample(py)
        nx = min(x + (1 if fx >= 128 else 0), 199)
        ny = min(y + (1 if fy >= 128 else 0), 199)
        x1 = x if x == 199 else x + 1
        y1 = y if y == 199 else y + 1
        h00 = word_at(x, y) & 0x3FFF
        h10 = word_at(x1, y) & 0x3FFF
        h01 = word_at(x, y1) & 0x3FFF
        h11 = word_at(x1, y1) & 0x3FFF
        h = lerp(lerp(h00, h10, fx), lerp(h01, h11, fx), fy)
        light = light_level(glue_slope(h00, h10, h01, req.we, req.wn))
        cls = (word_at(nx, ny) >> 14) & 3
        if cls == 0:
            shade = (LAND_SHADE[h >> 6] & 0xF8) | light
        elif cls == 3:
            shade = 0
        else:
            shade = cls * 8
        pts.append([calc_screen_y(h, depth, req.cam_h, req.horizon), shade])
        px = (px + cdx) & 0xFFFF
        py = (py + cdy) & 0xFFFF
    return pts


def scale_grad(g16, w):
    """Glue_ScaleGrad: signed gradient (dm) * signed weight (-90..90) / 64, |g| limited to 511 first,
    truncated toward zero."""
    neg = False
    b = w
    if w < 0:
        b = -w
        neg = not neg
    g = g16 & 0xFFFF
    if g & 0x8000:
        g = (-g) & 0xFFFF
        neg = not neg
    if (g >> 8) >= 2:
        g = 511
    p = ((g & 255) * b + (((g >> 8) & 1) * b << 8)) & 0xFFFF
    p >>= 6
    return (-p) & 0xFFFF if neg else p


def glue_slope(h00, h10, h01, we, wn):
    """Glue_Slope (glue.asm): D = (wE * (h10 - h00) + wN * (h01 - h00)) / 64, each term truncated.
    we, wn = Glue_LightWE / Glue_LightWN, the light's direction (signed bytes), set once per game minute."""
    return (scale_grad(h10 - h00, we) + scale_grad(h01 - h00, wn)) & 0xFFFF


def smooth_row(pts):
    """Renderer3D_Mesh_Smooth for one fine row: 1-2-1 across the light (shade bits 0-2).
    Water points (shade < 32) are left alone and are not averaged into their neighbours."""
    t = [0xFF if p[1] < 32 else (p[1] & 7) for p in pts]
    t = [t[0]] + t + [t[-1]]
    for i in range(COLS):
        c = t[i + 1]
        if c == 0xFF:
            continue
        prev = t[i] if t[i] != 0xFF else c
        nxt = t[i + 2] if t[i + 2] != 0xFF else c
        light = (prev + 2 * c + nxt + 2) >> 2
        pts[i][1] = (pts[i][1] & 0xF8) | light
    return pts


def fine_row(req, row, word_at):
    """One smoothed fine row as 42 bytes (Y, shade per point, nearest column first)."""
    pts = smooth_row(fine_points(req, row, word_at))
    return bytes(b for p in pts for b in p)


def fine_rows(req, word_at, rows=FINE_ROWS):
    """The first `rows` fine rows, 42 bytes each (the start of the TERRAIN_P1 reply)."""
    return b''.join(fine_row(req, r, word_at) for r in range(rows))


def window_word_at(world, req):
    """word_at for a request: window (x, y) -> world sample (Sx0 + x, Sy0 + y)."""
    sx0, sy0 = req.sx0, req.sy0
    return lambda x, y: world.word(sx0 + x, sy0 + y)


class World:
    """Reader for the world files (WORLD_FORMAT v2) as described in the handover.  UNTESTED against
    real files: layout taken from the handover's reference text only."""
    SEA = 0xC000

    def __init__(self, folder):
        self.folder = folder
        hdr = open(os.path.join(folder, 'world.bin'), 'rb').read()
        if hdr[:4] != b'NXWD':
            raise ValueError('world.bin: bad magic')
        u16 = lambda o: struct.unpack_from('<H', hdr, o)[0]
        u32 = lambda o: struct.unpack_from('<I', hdr, o)[0]
        self.bxn, self.byn, self.page0 = u16(20), u16(22), u16(34)
        self.log2 = u16(124)
        table = None
        for o in range(36, 120, 12):
            sid, _param, off, length = u16(o), u16(o + 2), u32(o + 4), u32(o + 8)
            if sid == 1:
                table = struct.unpack_from('<%dI' % (self.bxn * self.byn), hdr, off)
        if table is None:
            raise ValueError('world.bin: no block table section')
        self.table = table
        self.files = {}

    def word(self, wx, wy):
        bx, by = wx >> 6, wy >> 6
        if not (0 <= bx < self.bxn and 0 <= by < self.byn):
            return self.SEA
        page = self.table[by * self.bxn + bx]
        if page == 0:
            return self.SEA
        q = page - self.page0
        fno = q >> self.log2
        f = self.files.get(fno)
        if f is None:
            f = self.files[fno] = open(os.path.join(self.folder, 'w%03d.bin' % fno), 'rb')
        f.seek((q & ((1 << self.log2) - 1)) * 8192 + ((wy & 63) * 64 + (wx & 63)) * 2)
        return struct.unpack('<H', f.read(2))[0]
