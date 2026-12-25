/* terrain.c - Pi-side pass 1 (fine rows 0-25), C port of terrain.py, which ports Renderer3D_DrawMesh.
   Same arithmetic as the Z80: 16 bit wraps, truncating shifts, clamps.  No libc, no includes, no
   division (the Pi's ARMv6 has none, so a division would need libgcc): it builds with -nostdlib.
   build.py sends this file to the Pi compressed (ASCII only).
   p1(request, out)  request = the 16 byte TERRAIN_P1 request (terrain.Req), out = 1092 bytes.
   The sample window is the 200 x 200 array win[] (word = bits 0-13 height dm, 14-15 class); the
   request's Sx0/Sy0 are not used: the window is already the Pi's copy of the Z80's window.
   T6a fills win[] with the synthetic world via synth(); window() gives its address for later.
   T6b: p1m(request, out) samples the block mirror instead: the Z80's 6 x 6 resident blocks, sent with
   put().  Block (bx, by) lives in slot (by mod 6) * 6 + (bx mod 6) like in terrain_world.asm; a word is
   at (y and 63) * 64 + (x and 63) in its block; the request's Sx0/Sy0 (world samples) give the square's
   corner.  A block that is not complete in its slot reads as sea. */
typedef unsigned char u8;
typedef signed char s8;
typedef unsigned short u16;
typedef short s16;
typedef unsigned int u32;

#define WIN 200
#define ROWS 26
#define COLS 21

static const u16 depths[ROWS] = {2, 4, 6, 8, 10, 12, 14, 16, 18, 24, 32, 42, 56, 72, 96, 126,
  166, 220, 248, 280, 316, 356, 402, 452, 510, 576};
static const u8 quarter[65] = {0, 2, 3, 5, 6, 8, 9, 11, 12, 14, 16, 17, 19, 20, 22, 23, 24, 26, 27, 29,
  30, 32, 33, 34, 36, 37, 38, 39, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 56,
  57, 58, 59, 59, 60, 60, 61, 61, 62, 62, 62, 63, 63, 63, 64, 64, 64, 64, 64, 64};
static const u16 steps[27] = {1, 2, 3, 5, 7, 9, 12, 16, 20, 23, 28, 33, 39, 47, 55, 62, 72, 81, 92,
  103, 116, 130, 145, 161, 177, 192, 208};

static s8 sin_t[256];
static u8 land[256];
static u16 win[WIN * WIN];
static int ready;
static u16 blk[36][4096];
static u32 bxs[36], bys[36], have[36];
/* backdrop window: 2 x 2 blocks of 64 x 64 posts (800 m), heights in dm; sent with put(), by | 0x8000 */
static u16 bd[4][4096];
static u32 bdx[4], bdy[4], bdh[4];
static const u16 bddepths[10] = {64, 92, 132, 188, 268, 380, 540, 768, 1088, 1408};
static const u8 bdlights[10] = {2, 2, 2, 2, 5, 5, 5, 6, 6, 6};
static int mirror;
static u32 sx0, sy0;

static void init(void) {
  int i, k;
  for (i = 0; i < 128; i++) {
    int v = i <= 64 ? quarter[i] : quarter[128 - i];
    sin_t[i] = (s8)v;
    sin_t[i + 128] = (s8)(-v);
  }
  for (i = 0; i < 256; i++) {
    int v = 36;
    for (k = 0; k < 27; k++)
      if (i >= steps[k]) v += 8;
    land[i] = (u8)v;
  }
  ready = 1;
}

u16 *window(void) { return win; }

/* T6a stand-in for the world: the same formula as svc.Synth.word */
void synth(void) {
  u32 x, y;
  for (y = 0; y < WIN; y++)
    for (x = 0; x < WIN; x++) {
      u32 h = 2000 + ((x * 53 + y * 29) % 97) * 31 + ((x ^ y) & 31) * 17;
      u32 c = 0;
      if ((x * 3 + y * 5) % 101 < 4) c = 1;
      else if ((x + 2 * y) % 89 < 3) c = 2;
      else if (h < 2300) c = 3;
      win[y * WIN + x] = (u16)(h | (c << 14));
    }
}

/* one chunk of block (bx, by): d = len bytes of the block's 8192, starting at byte off.  The chunks of a
   block must come in order from off = 0.  Returns 0 if taken, 1 if refused (the block is then not valid). */
int put(u32 bx, u32 by, u32 off, const u8 *d, u32 len) {
  u32 s, i, *px, *py, *ph;
  u8 *dst;
  if (by & 0x8000) {
    by &= 0x7FFF;
    s = (by & 1) * 2 + (bx & 1);
    dst = (u8 *)bd[s]; px = &bdx[s]; py = &bdy[s]; ph = &bdh[s];
  } else {
    s = (by % 6) * 6 + (bx % 6);
    dst = (u8 *)blk[s]; px = &bxs[s]; py = &bys[s]; ph = &have[s];
  }
  if (off == 0) { *px = bx; *py = by; *ph = 0; }
  if ((off & 1) || (len & 1) || off + len > 8192 || *px != bx || *py != by || off != *ph) {
    *ph = 0;
    return 1;
  }
  for (i = 0; i < len; i++) dst[off + i] = d[i];
  *ph = off + len;
  return 0;
}

/* block (bx, by) is all sea (the Z80 filled its page with sea words): no need to send the 8192 bytes */
int put_sea(u32 bx, u32 by) {
  u32 s = (by % 6) * 6 + (bx % 6), i;
  for (i = 0; i < 4096; i++) blk[s][i] = 0xC000;
  bxs[s] = bx;
  bys[s] = by;
  have[s] = 8192;
  return 0;
}

static u16 mword(u32 wx, u32 wy) {
  u32 bx = wx >> 6, by = wy >> 6, s = (by % 6) * 6 + (bx % 6);
  if (have[s] != 8192 || bxs[s] != bx || bys[s] != by) return 0xC000;
  return blk[s][(wy & 63) * 64 + (wx & 63)];
}

static u16 getw(int x, int y) {
  if (mirror == 0) return win[y * WIN + x];
  return mword(sx0 + (u32)x, sy0 + (u32)y);
}

static u16 depth_mul(u16 half, int a) {
  u32 m = (u32)(a < 0 ? -a : a);
  u16 p = (u16)((((u32)half * m) & 0xFFFF) >> 5);
  return a < 0 ? (u16)(0 - p) : p;
}

static void to_sample(u16 v, int *s, int *f) {
  if (v & 0x8000) { *s = 0; *f = 0; return; }
  *s = v >> 6;
  if (*s >= 199) { *s = 199; *f = 0; return; }
  *f = (v & 63) << 2;
}

static u16 lerp(u16 a, u16 b, u16 f) {
  u16 d = (u16)(b - a);
  int neg = d >> 15;
  u16 r;
  if (neg) d = (u16)(0 - d);
  r = (u16)(((d >> 8) * f) + (((d & 255) * f) >> 8));
  if (neg) r = (u16)(0 - r);
  return (u16)(a + r);
}

static int light_level(u16 d) {
  int neg = d >> 15;
  int step;
  if (neg) d = (u16)(0 - d);
  if (d < 100) return 2;
  step = (d - 100 < 200) ? 1 : 2;
  return neg ? 2 - step : 2 + step;
}

static u16 scale_grad(u16 g16, int w) {
  int neg = 0, b = w;
  u32 g = g16, p;
  if (w < 0) { b = -w; neg ^= 1; }
  if (g & 0x8000) { g = (u16)(0 - g); neg ^= 1; }
  if ((g >> 8) >= 2) g = 511;
  p = (((g & 255) * b + ((((g >> 8) & 1) * b) << 8)) & 0xFFFF) >> 6;
  return neg ? (u16)(0 - p) : (u16)p;
}

static u16 glue_slope(u16 h00, u16 h10, u16 h01, int we, int wn) {
  return (u16)(scale_grad((u16)(h10 - h00), we) + scale_grad((u16)(h01 - h00), wn));
}

static int calc_screen_y(u16 height, u16 depth, u16 cam_h, u16 horizon) {
  int diff = (int)cam_h - (int)height, above = 0, b, y;
  u32 num, den, q = 0;
  if (diff < 0) { diff = (int)height - (int)cam_h; above = 1; }
  if (diff >= 13108) diff = 13107;
  num = (u32)diff * 5;
  den = depth >> 1;
  if (den == 0) den = 1;
  for (b = 16; b >= 0; b--)
    if ((den << b) <= num) { num -= den << b; q |= 1u << b; }
  if (q > 255) q = 255;
  y = above ? (int)horizon - (int)q : (int)horizon + (int)q;
  y = (s16)(u16)y;
  return y < 1 ? 1 : y > 255 ? 255 : y;
}

static int run(const u8 *r, u8 *out, int m) {
  u16 camx = (u16)(r[0] | (r[1] << 8)), camy = (u16)(r[2] | (r[3] << 8));
  int angle = r[4], we = (s8)r[5], wn = (s8)r[14];
  u16 cam_h = (u16)(r[6] | (r[7] << 8)), horizon = (u16)(r[8] | (r[9] << 8));
  int row, i;
  if (ready == 0) init();
  mirror = m;
  sx0 = (u32)(r[10] | (r[11] << 8));
  sy0 = (u32)(r[12] | (r[13] << 8));
  for (row = 0; row < ROWS; row++) {
    u16 depth = depths[row], half = depth >> 1;
    int sn = sin_t[angle & 255], cs = sin_t[(angle + 64) & 255];
    u16 dsin = depth_mul(half, sn), dcos = depth_mul(half, cs);
    u16 cdx = (u16)(((s16)dcos) >> 2), cdy = (u16)(-(((s16)dsin) >> 2));
    u16 px = (u16)((camx >> 2) + dsin - 10 * (s16)cdx);
    u16 py = (u16)((camy >> 2) + dcos - 10 * (s16)cdy);
    u8 y[COLS], sh[COLS], t[COLS + 2];
    for (i = 0; i < COLS; i++) {
      int x, fx, yy, fy, nx, ny, x1, y1, light, cls, shade;
      u16 h00, h10, h01, h11, h;
      to_sample(px, &x, &fx);
      to_sample(py, &yy, &fy);
      nx = x + (fx >= 128); if (nx > 199) nx = 199;
      ny = yy + (fy >= 128); if (ny > 199) ny = 199;
      x1 = x == 199 ? x : x + 1;
      y1 = yy == 199 ? yy : yy + 1;
      h00 = getw(x, yy) & 0x3FFF;
      h10 = getw(x1, yy) & 0x3FFF;
      h01 = getw(x, y1) & 0x3FFF;
      h11 = getw(x1, y1) & 0x3FFF;
      h = lerp(lerp(h00, h10, (u16)fx), lerp(h01, h11, (u16)fx), (u16)fy);
      light = light_level(glue_slope(h00, h10, h01, we, wn));
      cls = (getw(nx, ny) >> 14) & 3;
      if (cls == 0) shade = (land[h >> 6] & 0xF8) | light;
      else if (cls == 3) shade = 0;
      else shade = cls * 8;
      y[i] = (u8)calc_screen_y(h, depth, cam_h, horizon);
      sh[i] = (u8)shade;
      px = (u16)(px + cdx);
      py = (u16)(py + cdy);
    }
    /* smooth the light (shade bits 0-2) 1-2-1 across the row; water is left alone */
    for (i = 0; i < COLS; i++) t[i + 1] = sh[i] < 32 ? 0xFF : (u8)(sh[i] & 7);
    t[0] = t[1];
    t[COLS + 1] = t[COLS];
    for (i = 0; i < COLS; i++) {
      int c = t[i + 1], prev = t[i], nxt = t[i + 2];
      if (c == 0xFF) continue;
      if (prev == 0xFF) prev = c;
      if (nxt == 0xFF) nxt = c;
      sh[i] = (u8)((sh[i] & 0xF8) | ((prev + 2 * c + nxt + 2) >> 2));
    }
    for (i = 0; i < COLS; i++) {
      out[row * COLS * 2 + i * 2] = y[i];
      out[row * COLS * 2 + i * 2 + 1] = sh[i];
    }
  }
  return ROWS * COLS * 2;
}

/* post (lx, ly) of the backdrop window with origin (px0, py0); a block not there reads as sea */
static u16 bdword(u32 px0, u32 py0, int lx, int ly) {
  u32 bx = (px0 >> 6) + (u32)(lx >> 6), by = (py0 >> 6) + (u32)(ly >> 6), s = (by & 1) * 2 + (bx & 1);
  if (bdh[s] != 8192 || bdx[s] != bx || bdy[s] != by) return 0;
  return bd[s][(ly & 63) * 64 + (lx & 63)];
}

/* Renderer3D_Mesh_BdHeight: position in Q6 posts of the window -> height in dm */
static u16 bdheight(u32 px0, u32 py0, u16 vx, u16 vy) {
  int x, fx, y, fy, x1, y1;
  to_sample(vx, &x, &fx);
  to_sample(vy, &y, &fy);
  if (x >= 128) { x = 127; fx = 0; }
  if (y >= 128) { y = 127; fy = 0; }
  x1 = x == 127 ? x : x + 1;
  y1 = y == 127 ? y : y + 1;
  return lerp(lerp(bdword(px0, py0, x, y), bdword(px0, py0, x1, y), (u16)fx),
              lerp(bdword(px0, py0, x, y1), bdword(px0, py0, x1, y1), (u16)fx), (u16)fy);
}

/* rows 26-35: Renderer3D_Mesh_BdSample, then the band smoothing of Renderer3D_Mesh_Smooth */
static void backdrop(const u8 *r, u8 *out) {
  u32 camx = (u32)(r[0] | (r[1] << 8)), camy = (u32)(r[2] | (r[3] << 8));
  u32 wx = (u32)(r[10] | (r[11] << 8)), wy = (u32)(r[12] | (r[13] << 8));
  u32 px0 = (u32)(r[16] | (r[17] << 8)), py0 = (u32)(r[18] | (r[19] << 8));
  int angle = r[4];
  u16 cam_h = (u16)(r[6] | (r[7] << 8)), horizon = (u16)(r[8] | (r[9] << 8));
  u16 cbx = (u16)((((wx << 8) + camx) >> 6) - (px0 << 6));
  u16 cby = (u16)((((wy << 8) + camy) >> 6) - (py0 << 6));
  int row, i;
  for (row = 0; row < 10; row++) {
    u16 depth = bddepths[row], half = depth >> 1;
    u16 dsin = depth_mul(half, sin_t[angle & 255]), dcos = depth_mul(half, sin_t[(angle + 64) & 255]);
    u16 cdx = (u16)(((s16)dcos) >> 2), cdy = (u16)(-(((s16)dsin) >> 2));
    u16 ox = (u16)((((s16)cdx) >> 2) + (((s16)cdx) >> 4)), oy = (u16)((((s16)cdy) >> 2) + (((s16)cdy) >> 4));
    u16 px = (u16)(cbx + dsin - 10 * (s16)cdx);
    u16 py = (u16)(cby + dcos - 10 * (s16)cdy);
    u8 sh[COLS], t[COLS + 2];
    u8 *o = out + (ROWS + row) * COLS * 2;
    for (i = 0; i < COLS; i++) {
      u16 h;
      int base = 0;
      if (row >= 8) {
        u16 s = (u16)(bdheight(px0, py0, (u16)(px - ox), (u16)(py - oy))
          + bdheight(px0, py0, px, py)
          + bdheight(px0, py0, (u16)(px + ox), (u16)(py + oy)));
        h = (u16)((s >> 2) + (s >> 4) + (s >> 6) + (s >> 8));
      } else {
        h = bdheight(px0, py0, px, py);
      }
      if (h != 0) base = land[(h >> 6) & 255] & 0xF8;
      sh[i] = (u8)(base | bdlights[row]);
      o[i * 2] = (u8)calc_screen_y(h, (u16)(depth << 4), cam_h, horizon);
      px = (u16)(px + cdx);
      py = (u16)(py + cdy);
    }
    /* smooth the band (shade bits 3-7) 1-2-1; water (shade under 32) is left alone */
    for (i = 0; i < COLS; i++) t[i + 1] = sh[i] < 32 ? 0xFF : (u8)(sh[i] >> 3);
    t[0] = t[1];
    t[COLS + 1] = t[COLS];
    for (i = 0; i < COLS; i++) {
      int c = t[i + 1], prev = t[i], nxt = t[i + 2];
      if (c != 0xFF) {
        if (prev == 0xFF) prev = c;
        if (nxt == 0xFF) nxt = c;
        sh[i] = (u8)((sh[i] & 7) | (((prev + 2 * c + nxt + 2) >> 2) << 3));
      }
      o[i * 2 + 1] = sh[i];
    }
  }
}

/* the frame checksum of the service protocol: s1 += byte, s2 += s1 (mod 256); result s1 + 256 * s2 */
u32 cks(const u8 *d, u32 n) {
  u32 s1 = 0, s2 = 0, i;
  for (i = 0; i < n; i++) {
    s1 = (s1 + d[i]) & 255;
    s2 = (s2 + s1) & 255;
  }
  return s1 | (s2 << 8);
}

int p1(const u8 *r, u8 *out) { return run(r, out, 0); }
int p1m(const u8 *r, u8 *out) { return run(r, out, 1); }
/* 20 byte request: bytes 16-19 = backdrop window origin Px0, Py0 (posts); Px0 0xFFFF = fine rows only */
int p1b(const u8 *r, u8 *out) {
  int n = run(r, out, 1);
  if (r[16] == 0xFF && r[17] == 0xFF) return n;
  {
    /* Terrain_BackdropLocate: a camera outside the window gets the fine rows only */
    u32 lx = ((((u32)(r[10] | (r[11] << 8)) << 8) + (u32)(r[0] | (r[1] << 8))) >> 12) - (u32)(r[16] | (r[17] << 8));
    u32 ly = ((((u32)(r[12] | (r[13] << 8)) << 8) + (u32)(r[2] | (r[3] << 8))) >> 12) - (u32)(r[18] | (r[19] << 8));
    if (lx >= 128 || ly >= 128) return n;
  }
  backdrop(r, out);
  return (ROWS + 10) * COLS * 2;
}
