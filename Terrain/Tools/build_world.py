#!/usr/bin/env python3
"""
build_world.py - OS Terrain 50 -> NXWD world file (format version 1)

  python build_world.py inspect <data_folder>
  python build_world.py build   <data_folder> <world.bin> [--bbox EMIN NMIN EMAX NMAX]
  python build_world.py query   <world.bin> <easting> <northing>
  python build_world.py backdrop <world.bin> <bd800.bin> [--checks N]   (tiled 800 m maximum heights)

Needs Python 3 and numpy. Reads OS Terrain 50 ASC grids, loose or inside .zip files
(searched recursively). The 2 water bits are 0 land, 1 lake, 2 river, 3 sea. Lakes and
tidal water come from --oml (OS OpenMap Local), rivers from --rivers (OS Open Rivers);
without them only land and sea are written. See WORLD_FORMAT.md.

Coordinates are metres on the OS National Grid. Sample (x, y) is at
(origin_e + 50x, origin_n + 50y); y = 0 is the SOUTH row, as in the engine's flat map.
"""
import argparse, io, os, re, struct, sys, zipfile
import numpy as np

CELL = 50                  # metres per sample
BLK = 64                   # samples per block side
BLK_M = BLK * CELL         # 3200 m
PAGE = 8192                # block size in bytes = one Next RAM page
HDR = 128
MAGIC = b"NXWD"
VERSION = 1
SEA_WORD = 3 << 14         # height 0, water class 3 (sea)
SEC_BLOCKTABLE, SEC_COARSE, SEC_SKYLINE = 1, 2, 3
COARSE_POSTS = (200, 800)  # metres
SPLIT_SHIFT = 8            # split files hold 2**8 = 256 pages (2 MB) each

LETTERS = "ABCDEFGHJKLMNOPQRSTUVWXYZ"   # no I


def grid_tag(e, n, digits=True):
    """OS grid square name, e.g. 'NY97' (10 km) for E397000 N478000."""
    e100, n100 = int(e) // 100000, int(n) // 100000
    l1 = (19 - n100) - (19 - n100) % 5 + (e100 + 10) // 5
    l2 = ((19 - n100) * 5) % 25 + e100 % 5
    s = LETTERS[l1] + LETTERS[l2]
    if digits:
        s += str((int(e) % 100000) // 10000) + str((int(n) % 100000) // 10000)
    return s


def grid_ref(e, n):
    """8-figure style reference, e.g. 'NY 97000 78000' (metres within the 100 km square)."""
    return "%s %05d %05d" % (grid_tag(e, n, False), int(e) % 100000, int(n) % 100000)


# ---------------------------------------------------------------- ASC reading
def parse_asc(text):
    """Return (xll, yll, ncols, nrows, cellsize, nodata, array[row_from_north][col])."""
    hdr, pos = {}, 0
    while True:
        end = text.find("\n", pos)
        ln = text[pos:end if end >= 0 else len(text)]
        tok = ln.split()
        if not tok or not tok[0][0].isalpha():
            if not tok and end >= 0:      # skip stray blank lines
                pos = end + 1
                continue
            break
        hdr[tok[0].lower()] = tok[1] if len(tok) > 1 else ""
        pos = end + 1 if end >= 0 else len(text)
        if end < 0:
            break
    body = text[pos:]
    nc, nr = int(hdr["ncols"]), int(hdr["nrows"])
    cs = float(hdr["cellsize"])
    if "xllcorner" in hdr:
        xll, yll = float(hdr["xllcorner"]), float(hdr["yllcorner"])
    else:
        xll = float(hdr["xllcenter"]) - cs / 2
        yll = float(hdr["yllcenter"]) - cs / 2
    nodata = float(hdr.get("nodata_value", "-9999"))
    arr = np.array(body.split(), dtype=np.float32)
    if arr.size != nc * nr:
        raise ValueError("data count %d != %d x %d" % (arr.size, nc, nr))
    return xll, yll, nc, nr, cs, nodata, arr.reshape(nr, nc)


def scan_asc_sources(root):
    """Yield (container_path, member_or_None) for every .asc under root (zips opened one level)."""
    for dp, _, fns in os.walk(root):
        for fn in sorted(fns):
            p = os.path.join(dp, fn)
            low = fn.lower()
            if low.endswith(".asc"):
                yield p, None
            elif low.endswith(".zip"):
                try:
                    with zipfile.ZipFile(p) as z:
                        for m in z.namelist():
                            if m.lower().endswith(".asc"):
                                yield p, m
                except zipfile.BadZipFile:
                    print("  skipped bad zip:", p, file=sys.stderr)


def read_source(src):
    path, member = src
    if member is None:
        with open(path, "r", errors="replace") as f:
            return f.read()
    with zipfile.ZipFile(path) as z:
        return z.read(member).decode("ascii", "replace")


def read_header_only(src):
    path, member = src
    if member is None:
        with open(path, "r", errors="replace") as f:
            head = "".join(f.readline() for _ in range(6))
    else:
        with zipfile.ZipFile(path) as z, z.open(member) as f:
            head = "".join(f.readline().decode("ascii", "replace") for _ in range(6))
    hdr = {}
    for ln in head.split("\n"):
        tok = ln.split()
        if tok and tok[0][0].isalpha():
            hdr[tok[0].lower()] = tok[1] if len(tok) > 1 else ""
    cs = float(hdr["cellsize"])
    if "xllcorner" in hdr:
        xll, yll = float(hdr["xllcorner"]), float(hdr["yllcorner"])
    else:
        xll = float(hdr["xllcenter"]) - cs / 2
        yll = float(hdr["yllcenter"]) - cs / 2
    return xll, yll, int(hdr["ncols"]), int(hdr["nrows"]), cs


# ---------------------------------------------------------------- inspect
def cmd_inspect(a):
    import sqlite3
    root = a.folder
    print("Python", sys.version.split()[0], "| numpy", np.__version__)
    for m in ("geopandas", "rasterio", "fiona", "shapely", "osgeo"):
        try:
            __import__(m)
            print("  %-10s installed" % m)
        except ImportError:
            print("  %-10s not installed" % m)
    srcs = list(scan_asc_sources(root))
    print("\nASC grids found: %d" % len(srcs))
    if srcs:
        xs, ys, bad = [], [], 0
        for s in srcs:
            try:
                x, y, nc, nr, cs = read_header_only(s)
                if cs != CELL or nc != 200 or nr != 200:
                    bad += 1
                xs.append(x); ys.append(y)
            except Exception as ex:
                bad += 1
                print("  unreadable:", s, ex)
        print("  first:", srcs[0])
        print("  extent: E %d..%d  N %d..%d (lower-left corners)" % (min(xs), max(xs), min(ys), max(ys)))
        print("  not 200x200 @ 50 m: %d" % bad)
        tags = sorted({grid_tag(x, y, False) for x, y in zip(xs, ys)})
        print("  100 km squares:", " ".join(tags))
    print("\nOther data files:")
    for dp, _, fns in os.walk(root):
        for fn in sorted(fns):
            low = fn.lower()
            p = os.path.join(dp, fn)
            if low.endswith((".gpkg", ".shp")):
                print("  ", p, "(%.1f MB)" % (os.path.getsize(p) / 1e6))
                if low.endswith(".gpkg"):
                    try:
                        c = sqlite3.connect("file:%s?mode=ro" % p, uri=True)
                        for t, dt in c.execute("select table_name, data_type from gpkg_contents"):
                            n = c.execute('select count(*) from "%s"' % t).fetchone()[0]
                            print("       layer %-30s %-9s %d rows" % (t, dt, n))
                        c.close()
                    except Exception as ex:
                        print("       (could not read: %s)" % ex)
    zips = [os.path.join(dp, f) for dp, _, fns in os.walk(root) for f in fns if f.lower().endswith(".zip")]
    other = []
    for z in zips:
        try:
            with zipfile.ZipFile(z) as zf:
                names = [n for n in zf.namelist() if n.lower().endswith((".gpkg", ".shp"))]
                if names:
                    other.append((z, names[:6]))
        except zipfile.BadZipFile:
            pass
    for z, names in other:
        print("  ", z, "contains", names)



# ---------------------------------------------------------------- water (shapefiles)
RIVER_FORMS = {"inlandRiver", "tidalRiver", "canal"}     # the "lake" centrelines are skipped


def find_files(root, suffix):
    out = []
    for dp, _, fns in os.walk(root):
        for fn in fns:
            if fn.lower().endswith(suffix):
                out.append(os.path.join(dp, fn))
    return sorted(out)


def shp_header_bbox(path):
    with open(path, "rb") as f:
        h = f.read(100)
    return struct.unpack_from("<4d", h, 36)          # xmin, ymin, xmax, ymax


def iter_shp(path, region):
    """Yield (record_index, parts, points[N,2], bbox) for line/polygon records touching region."""
    with open(path, "rb") as f:
        data = f.read()
    pos, idx = 100, 0
    while pos + 8 <= len(data):
        _, clen = struct.unpack_from(">ii", data, pos)
        body = pos + 8
        pos = body + clen * 2
        st = struct.unpack_from("<i", data, body)[0]
        if st in (3, 5, 13, 15, 23, 25):
            bb = struct.unpack_from("<4d", data, body + 4)
            if bb[0] < region[2] and bb[2] > region[0] and bb[1] < region[3] and bb[3] > region[1]:
                nparts, npts = struct.unpack_from("<2i", data, body + 36)
                parts = np.frombuffer(data, "<i4", nparts, body + 44).copy()
                pts = np.frombuffer(data, "<f8", npts * 2, body + 44 + 4 * nparts).reshape(-1, 2).copy()
                yield idx, parts, pts, bb
        idx += 1


def read_dbf_column(path, name):
    with open(path, "rb") as f:
        h = f.read(32)
        nrec, hlen, rlen = struct.unpack_from("<IHH", h, 4)
        off, foff, flen = 1, None, 0
        while True:
            d = f.read(32)
            if not d or d[0] == 0x0D:
                break
            fn, fl = d[:11].split(b"\0")[0].decode("latin1"), d[16]
            if fn.lower() == name.lower():
                foff, flen = off, fl
            off += fl
        if foff is None:
            sys.exit("field %s not found in %s" % (name, path))
        f.seek(hlen)
        data = f.read(nrec * rlen)
    return [data[i * rlen + foff:i * rlen + foff + flen].decode("latin1").strip() for i in range(nrec)]


def load_water(a, oe, on, W, by_n):
    region = (oe, on, oe + W * CELL, on + by_n * BLK_M)
    feats = {"river": [], "lake": [], "sea": []}
    if a.rivers:
        for p in find_files(a.rivers, "watercourselink.shp"):
            forms = read_dbf_column(p[:-4] + ".dbf", "form")
            for idx, parts, pts, bb in iter_shp(p, region):
                if forms[idx] in RIVER_FORMS:
                    feats["river"].append((bb, parts, pts))
    if a.oml:
        for suffix, kind in (("_surfacewater_area.shp", "lake"), ("_tidalwater.shp", "sea")):
            for p in find_files(a.oml, suffix):
                hb = shp_header_bbox(p)
                if not (hb[0] < region[2] and hb[2] > region[0] and hb[1] < region[3] and hb[3] > region[1]):
                    continue
                for idx, parts, pts, bb in iter_shp(p, region):
                    feats[kind].append((bb, parts, pts))
    if not any(feats.values()):
        return None
    out = {}
    for kind, fl in feats.items():
        rows = [[] for _ in range(by_n)]
        for i, (bb, _, _) in enumerate(fl):
            r0 = max(0, int((bb[1] - on) // BLK_M))
            r1 = min(by_n - 1, int((bb[3] - on) // BLK_M))
            for r in range(r0, r1 + 1):
                rows[r].append(i)
        out[kind] = (fl, rows)
        print("  water %-5s %d features" % (kind, len(fl)))
    return out


def _slices(parts, npts):
    st = list(parts) + [npts]
    return [(st[i], st[i + 1]) for i in range(len(parts))]


def raster_lines(mask, pts, parts, oe, n0):
    """Mark every sample a polyline passes through (points every 25 m along it)."""
    for s, e in _slices(parts, len(pts)):
        p = pts[s:e]
        if len(p) < 2:
            continue
        d = p[1:] - p[:-1]
        cnt = np.maximum(1, np.ceil(np.hypot(d[:, 0], d[:, 1]) / (CELL / 2))).astype(np.int64)
        rep = np.repeat(np.arange(len(d)), cnt)
        start = np.cumsum(cnt) - cnt
        t = (np.arange(int(cnt.sum())) - np.repeat(start, cnt)) / np.repeat(cnt, cnt)
        xy = np.vstack([p[:-1][rep] + d[rep] * t[:, None], p[-1:]])
        ix = np.floor((xy[:, 0] - oe) / CELL).astype(np.int64)
        iy = np.floor((xy[:, 1] - n0) / CELL).astype(np.int64)
        ok = (ix >= 0) & (ix < mask.shape[1]) & (iy >= 0) & (iy < mask.shape[0])
        mask[iy[ok], ix[ok]] = True


def raster_poly(mask, pts, parts, bb, oe, n0):
    """Fill the samples whose centre is inside the polygon (even-odd, so holes work)."""
    H, Wd = mask.shape
    r0 = max(0, int(np.ceil((bb[1] - n0) / CELL - 0.5)))
    r1 = min(H - 1, int(np.floor((bb[3] - n0) / CELL - 0.5)))
    if r0 > r1:
        return
    sl = _slices(parts, len(pts))
    x1 = np.concatenate([pts[s:e - 1, 0] for s, e in sl])
    y1 = np.concatenate([pts[s:e - 1, 1] for s, e in sl])
    x2 = np.concatenate([pts[s + 1:e, 0] for s, e in sl])
    y2 = np.concatenate([pts[s + 1:e, 1] for s, e in sl])
    for r in range(r0, r1 + 1):
        yc = n0 + (r + 0.5) * CELL
        c = ((y1 <= yc) & (y2 > yc)) | ((y2 <= yc) & (y1 > yc))
        if not c.any():
            continue
        xs = x1[c] + (yc - y1[c]) * (x2[c] - x1[c]) / (y2[c] - y1[c])
        xs.sort()
        if len(xs) % 2:
            xs = xs[:-1]
        ca = np.ceil((xs[0::2] - oe) / CELL - 0.5).astype(np.int64)
        cb = np.floor((xs[1::2] - oe) / CELL - 0.5).astype(np.int64)
        for u, v in zip(ca, cb):
            u, v = max(u, 0), min(v, Wd - 1)
            if u <= v:
                mask[r, u:v + 1] = True


def water_masks(water, by, oe, n0, W):
    m = {}
    for kind in ("river", "lake", "sea"):
        mk = np.zeros((BLK, W), bool)
        fl, rows = water[kind]
        for i in rows[by]:
            bb, parts, pts = fl[i]
            if kind == "river":
                raster_lines(mk, pts, parts, oe, n0)
            else:
                raster_poly(mk, pts, parts, bb, oe, n0)
        m[kind] = mk
    return m

# ---------------------------------------------------------------- build
def cmd_build(a):
    srcs = list(scan_asc_sources(a.folder))
    if not srcs:
        sys.exit("No .asc files found under " + a.folder)
    tiles = {}
    for s in srcs:
        x, y, nc, nr, cs = read_header_only(s)
        if cs != CELL or nc != nr:
            print("  skipped (cell %g, %dx%d): %s" % (cs, nc, nr, s[0]), file=sys.stderr)
            continue
        tiles[(int(x), int(y))] = s
    tsize = 200 * CELL
    if a.bbox:
        emin, nmin, emax, nmax = a.bbox
    else:
        emin = min(k[0] for k in tiles); nmin = min(k[1] for k in tiles)
        emax = max(k[0] for k in tiles) + tsize; nmax = max(k[1] for k in tiles) + tsize
    tiles = {k: v for k, v in tiles.items() if k[0] < emax and k[0] + tsize > emin
             and k[1] < nmax and k[1] + tsize > nmin}
    print("%d tiles in region" % len(tiles))
    if not tiles:
        sys.exit("No tiles inside the bounding box")

    oe = (emin // BLK_M) * BLK_M
    on = (nmin // BLK_M) * BLK_M
    bx_n = -(-(emax - oe) // BLK_M)
    by_n = -(-(nmax - on) // BLK_M)
    W = bx_n * BLK                      # samples across
    nblocks = bx_n * by_n
    print("origin E%d N%d, grid %d x %d blocks (%d x %d samples)" % (oe, on, bx_n, by_n, W, by_n * BLK))
    water = load_water(a, oe, on, W, by_n)
    # with a tidal-water layer the sea comes from it, so a height of exactly 0.0 is ordinary land
    zero_land = a.zero_is_land or bool(water and water["sea"][0])
    cellcount = np.zeros(4, np.int64)

    # layout: page 0 header; block table; coarse levels; blocks
    pad = lambda n: -(-n // PAGE) * PAGE
    table_off = PAGE
    table_len = nblocks * 4
    off = table_off + pad(table_len)
    coarse = []
    for post in COARSE_POSTS:
        f = post // CELL
        cw, ch = W // f, by_n * BLK // f
        coarse.append(dict(post=post, f=f, w=cw, h=ch, off=off, len=cw * ch * 2,
                           data=np.zeros((ch, cw), np.uint16)))
        off += pad(cw * ch * 2)
    blocks_off = off
    page0 = blocks_off // PAGE

    table = np.zeros(nblocks, np.uint32)       # page number; 0 = absent
    out = open(a.output, "wb")
    out.seek(blocks_off)
    npresent = 0
    cache = {}
    tile_keys = sorted(tiles)

    def load(k):
        if k not in cache:
            if len(cache) > 120:
                cache.clear()
            xll, yll, nc, nr, cs, nd, arr = parse_asc(read_source(tiles[k]))
            h = np.rint(arr[::-1] * 10).astype(np.int32)           # south row first, dm
            valid = (arr[::-1] != nd) & (arr[::-1] > -9000)
            land = valid & ((h != 0) | zero_land)
            w = np.where(land, np.clip(h, 0, 16383), SEA_WORD).astype(np.uint16)
            cache[k] = w
        return cache[k]

    for by in range(by_n):
        n0 = on + by * BLK_M
        strip = np.full((BLK, W), SEA_WORD, np.uint16)
        for (tx, ty) in tile_keys:
            if ty + tsize <= n0 or ty >= n0 + BLK_M:
                continue
            w = load((tx, ty))
            # sample ranges of the tile and strip that overlap
            sx0 = max(tx, oe); sx1 = min(tx + tsize, oe + W * CELL)
            sy0 = max(ty, n0); sy1 = min(ty + tsize, n0 + BLK_M)
            if sx0 >= sx1 or sy0 >= sy1:
                continue
            strip[(sy0 - n0) // CELL:(sy1 - n0) // CELL, (sx0 - oe) // CELL:(sx1 - oe) // CELL] = \
                w[(sy0 - ty) // CELL:(sy1 - ty) // CELL, (sx0 - tx) // CELL:(sx1 - tx) // CELL]
        if water:
            wm = water_masks(water, by, oe, n0, W)
            strip[wm["sea"]] = (strip[wm["sea"]] & 0x3FFF) | (3 << 14)
            m = wm["lake"] & ((strip >> 14) == 0)
            strip[m] |= np.uint16(1 << 14)
            m = wm["river"] & ((strip >> 14) == 0)
            strip[m] |= np.uint16(2 << 14)
        cellcount += np.bincount((strip >> 14).ravel(), minlength=4)
        heights = (strip & 0x3FFF).astype(np.float32)
        for c in coarse:
            f = c["f"]
            rows = BLK // f
            m = heights.reshape(rows, f, W // f, f).mean(axis=(1, 3))
            c["data"][by * rows:(by + 1) * rows, :] = np.rint(m).astype(np.uint16)
        for bx in range(bx_n):
            blk = strip[:, bx * BLK:(bx + 1) * BLK]
            if np.all(blk == SEA_WORD):
                continue
            out.write(blk.astype("<u2").tobytes())
            table[by * bx_n + bx] = page0 + npresent
            npresent += 1
        if by % 10 == 0 or by == by_n - 1:
            print("  block row %d / %d, %d blocks stored" % (by + 1, by_n, npresent))

    # tables, coarse levels, header
    out.seek(table_off)
    out.write(table.astype("<u4").tobytes())
    for c in coarse:
        out.seek(c["off"])
        out.write(c["data"].astype("<u2").tobytes())
    hdr = bytearray(HDR)
    struct.pack_into("<4sHHHHIIHHII", hdr, 0, MAGIC, VERSION, HDR, CELL, BLK, oe, on,
                     bx_n, by_n, nblocks, npresent)
    secs = [(SEC_BLOCKTABLE, 4, table_off, table_len)]
    secs += [(SEC_COARSE, c["post"], c["off"], c["len"]) for c in coarse]
    struct.pack_into("<HH", hdr, 32, len(secs), page0)
    struct.pack_into("<HH", hdr, 120, oe // BLK_M, on // BLK_M)   # grid origin in blocks (for the Z80)
    for i, (sid, prm, so, sl) in enumerate(secs):
        struct.pack_into("<HHII", hdr, 36 + 12 * i, sid, prm, so, sl)
    out.seek(0)
    out.write(hdr)
    out.close()
    size = os.path.getsize(a.output)
    print("samples: land %d, lake %d, river %d, sea %d" % tuple(cellcount))
    print("done: %s, %d blocks stored of %d (%.1f%%), %.1f MB" %
          (a.output, npresent, nblocks, 100.0 * npresent / nblocks, size / 1e6))


# ---------------------------------------------------------------- query
def read_header(f):
    f.seek(0)
    h = f.read(HDR)
    magic, ver, hs, cell, blk, oe, on, bxn, byn, nb, npres = struct.unpack_from("<4sHHHHIIHHII", h, 0)
    if magic != MAGIC:
        sys.exit("not an NXWD file")
    nsec, page0 = struct.unpack_from("<HH", h, 32)
    secs = [struct.unpack_from("<HHII", h, 36 + 12 * i) for i in range(nsec)]
    split = struct.unpack_from("<H", h, 124)[0] if ver == 2 else 0
    return dict(ver=ver, cell=cell, blk=blk, oe=oe, on=on, bxn=bxn, byn=byn,
                nblocks=nb, npresent=npres, page0=page0, secs=secs, split=split)


def sample(f, H, e, n):
    """Return (height_dm, water_class) or None when outside the grid."""
    x, y = int((e - H["oe"]) // H["cell"]), int((n - H["on"]) // H["cell"])
    if x < 0 or y < 0 or x >= H["bxn"] * H["blk"] or y >= H["byn"] * H["blk"]:
        return None
    bx, by = x // H["blk"], y // H["blk"]
    tab = [s for s in H["secs"] if s[0] == SEC_BLOCKTABLE][0][2]
    f.seek(tab + 4 * (by * H["bxn"] + bx))
    page = struct.unpack("<I", f.read(4))[0]
    if page == 0:
        return 0, 3
    within = 2 * ((y % H["blk"]) * H["blk"] + (x % H["blk"]))
    if H["split"]:
        q = page - H["page0"]
        name = os.path.join(os.path.dirname(f.name), "w%03d.bin" % (q >> H["split"]))
        with open(name, "rb") as g:
            g.seek((q & ((1 << H["split"]) - 1)) * PAGE + within)
            w = struct.unpack("<H", g.read(2))[0]
    else:
        f.seek(page * PAGE + within)
        w = struct.unpack("<H", f.read(2))[0]
    return w & 0x3FFF, w >> 14


def cmd_query(a):
    with open(a.world, "rb") as f:
        H = read_header(f)
        r = sample(f, H, a.easting, a.northing)
        print("grid ref:", grid_ref(a.easting, a.northing), "| square", grid_tag(a.easting, a.northing))
        if r is None:
            print("outside the world grid")
        else:
            print("height %.1f m (%d dm), water class %d" % (r[0] / 10.0, r[0], r[1]))


def cmd_split(a):
    """world.bin (version 1) -> <outdir>/world.bin (version 2: header, tables, coarse
    levels only) and <outdir>/w000.bin, w001.bin ... holding 256 block pages each."""
    per = 1 << SPLIT_SHIFT
    with open(a.world, "rb") as f:
        H = read_header(f)
        if H["ver"] != 1:
            sys.exit("not a version 1 (unsplit) world file")
        n, page0 = H["npresent"], H["page0"]
        if -(-n // per) > 256:
            sys.exit("too many blocks for 256 data files")
        os.makedirs(a.outdir, exist_ok=True)
        f.seek(0)
        idx = bytearray(f.read(page0 * PAGE))
        struct.pack_into("<H", idx, 4, 2)
        struct.pack_into("<H", idx, 124, SPLIT_SHIFT)
        with open(os.path.join(a.outdir, "world.bin"), "wb") as o:
            o.write(idx)
        f.seek(page0 * PAGE)
        files = 0
        for k in range(0, n, per):
            data = f.read(min(per, n - k) * PAGE)
            if len(data) != min(per, n - k) * PAGE:
                sys.exit("world file is shorter than its header says")
            with open(os.path.join(a.outdir, "w%03d.bin" % files), "wb") as o:
                o.write(data)
            files += 1
    print("wrote %s: world.bin (index, %.1f MB) and %d data files w000..w%03d.bin"
          % (a.outdir, len(idx) / 1e6, files, files - 1))
    print("copy all of them to Terrain/ on the SD card (replacing world.bin)")


# ---------------------------------------------------------------- backdrop
BD_POST = 800               # metres per backdrop post
BD_F = BD_POST // CELL      # fine samples per post side (16)
BD_BLK = 64                 # posts per block side: 64 x 64 u16 = 8 KB, like the fine blocks


def cmd_backdrop(a):
    """world.bin (version 1 or 2) -> tiled maximum-height backdrop file.

    One u16 per 800 m post = the highest fine height (dm) of its 16 x 16 samples; sea samples
    (class 3) count as 0. Dense, no header: blocks of 64 x 64 posts (8 KB), block (BX, BY) at
    file offset (BY * NBX + BX) * 8192, post (px, py) at 2 * ((py % 64) * 64 + px % 64) inside
    it; py = 0 is the SOUTH row. Post (px, py) covers samples 16 * px .. 16 * px + 15 (same for
    y) of the world grid, so the post of world sample (x, y) is (x // 16, y // 16).
    NBX = ceil(bxn * 4 / 64), NBY = ceil(byn * 4 / 64); posts beyond the world are 0."""
    per = BLK // BD_F                                   # posts per fine block side (4)
    if BLK % BD_F:
        sys.exit("block size is not a multiple of the post size")
    with open(a.world, "rb") as f:
        H = read_header(f)
        if H["cell"] != CELL or H["blk"] != BLK:
            sys.exit("unexpected cell / block size in the world file")
        bxn, byn = H["bxn"], H["byn"]
        tab = [s for s in H["secs"] if s[0] == SEC_BLOCKTABLE][0][2]
        f.seek(tab)
        table = np.frombuffer(f.read(4 * bxn * byn), "<u4")
        nx, ny = bxn * per, byn * per
        posts = np.zeros((ny, nx), np.uint16)
        present = np.nonzero(table)[0]
        present = present[np.argsort(table[present], kind="stable")]    # file order: sequential reads
        wdir = os.path.dirname(os.path.abspath(a.world))
        cur, cur_name, fmax = None, None, 0
        for k, idx in enumerate(present):
            page = int(table[idx])
            if H["split"]:
                q = page - H["page0"]
                name = os.path.join(wdir, "w%03d.bin" % (q >> H["split"]))
                off = (q & ((1 << H["split"]) - 1)) * PAGE
            else:
                name, off = a.world, page * PAGE
            if name != cur_name:
                if cur is not None:
                    cur.close()
                cur, cur_name = open(name, "rb"), name
            cur.seek(off)
            raw = cur.read(PAGE)
            if len(raw) != PAGE:
                sys.exit("short read in " + name)
            w = np.frombuffer(raw, "<u2").reshape(BLK, BLK)
            h = (w & 0x3FFF).astype(np.uint16)
            h[(w >> 14) == 3] = 0                       # sea = 0
            fmax = max(fmax, int(h.max()))
            by, bx = divmod(int(idx), bxn)
            posts[by * per:(by + 1) * per, bx * per:(bx + 1) * per] = \
                h.reshape(per, BD_F, per, BD_F).max(axis=(1, 3))
            if k % 2000 == 0:
                print("  block %d / %d" % (k + 1, len(present)))
        if cur is not None:
            cur.close()
        if int(posts.max()) != fmax:
            sys.exit("internal error: highest post %d != highest sample %d" % (posts.max(), fmax))

        nbx, nby = -(-nx // BD_BLK), -(-ny // BD_BLK)
        pad = np.zeros((nby * BD_BLK, nbx * BD_BLK), np.uint16)
        pad[:ny, :nx] = posts
        blocks = pad.reshape(nby, BD_BLK, nbx, BD_BLK).transpose(0, 2, 1, 3)
        with open(a.output, "wb") as o:
            o.write(np.ascontiguousarray(blocks).astype("<u2").tobytes())
        size = os.path.getsize(a.output)
        assert size == nbx * nby * PAGE
        print("%s: %d x %d posts of %d m, %d x %d blocks, %d bytes, highest post %.1f m"
              % (a.output, nx, ny, BD_POST, nbx, nby, size, fmax / 10.0))

        # ---- verify against sample() and the engine's addressing formula
        with open(a.output, "rb") as g:
            def stored(px, py):
                g.seek(((py // BD_BLK) * nbx + px // BD_BLK) * PAGE + 2 * ((py % BD_BLK) * BD_BLK + px % BD_BLK))
                return struct.unpack("<H", g.read(2))[0]

            def expect(px, py):
                m = 0
                for j in range(BD_F):
                    for i in range(BD_F):
                        r = sample(f, H, H["oe"] + (px * BD_F + i) * CELL, H["on"] + (py * BD_F + j) * CELL)
                        if r is not None and r[1] != 3:
                            m = max(m, r[0])
                return m

            rng = np.random.default_rng(1)
            land = np.argwhere(posts > 0)
            pts = [(0, 0), (nx - 1, 0), (0, ny - 1), (nx - 1, ny - 1)]
            for k in range(a.checks):
                if k % 2 == 0 and len(land):
                    py, px = land[rng.integers(len(land))]
                else:
                    px, py = rng.integers(nx), rng.integers(ny)
                pts.append((int(px), int(py)))
            bad = 0
            for px, py in pts:
                e, s = expect(px, py), stored(px, py)
                if e != s or int(posts[py, px]) != s:
                    bad += 1
                    print("  MISMATCH post (%d, %d): sample() says %d, file %d" % (px, py, e, s))
            print("verified %d posts against sample(): %s" % (len(pts), "all OK" if not bad else "%d WRONG" % bad))
            # summit check: the post holding a known summit must be at least as high as the summit sample
            for name, e, n in (("Ben Nevis", 216600, 771200), ("Snowdon", 260900, 354300), ("Scafell Pike", 321500, 507200)):
                r = sample(f, H, e, n)
                if r is None:
                    continue
                px, py = (e - H["oe"]) // CELL // BD_F, (n - H["on"]) // CELL // BD_F
                v = stored(int(px), int(py))
                print("  %-13s %s: summit sample %.1f m, post %.1f m %s"
                      % (name, grid_ref(e, n), r[0] / 10.0, v / 10.0, "OK" if v >= r[0] else "TOO LOW"))
                bad += v < r[0]
        if bad:
            sys.exit(1)


def main():
    ap = argparse.ArgumentParser()
    sp = ap.add_subparsers(dest="cmd", required=True)
    p = sp.add_parser("inspect"); p.add_argument("folder"); p.set_defaults(fn=cmd_inspect)
    p = sp.add_parser("build"); p.add_argument("folder"); p.add_argument("output")
    p.add_argument("--bbox", type=int, nargs=4, metavar=("EMIN", "NMIN", "EMAX", "NMAX"))
    p.add_argument("--zero-is-land", action="store_true",
                   help="treat height 0.0 as land (default: 0.0 and no-data are sea)")
    p.add_argument("--rivers", metavar="DIR", help="folder holding OS Open Rivers WatercourseLink.shp")
    p.add_argument("--oml", metavar="DIR", help="folder holding the OpenMapLocal squares (SurfaceWater_Area, TidalWater)")
    p.set_defaults(fn=cmd_build)
    p = sp.add_parser("query"); p.add_argument("world")
    p.add_argument("easting", type=float); p.add_argument("northing", type=float)
    p.set_defaults(fn=cmd_query)
    p = sp.add_parser("split"); p.add_argument("world"); p.add_argument("outdir")
    p.set_defaults(fn=cmd_split)
    p = sp.add_parser("backdrop"); p.add_argument("world"); p.add_argument("output")
    p.add_argument("--checks", type=int, default=100, help="random posts to verify against sample() (default 100)")
    p.set_defaults(fn=cmd_backdrop)
    a = ap.parse_args()
    a.fn(a)


if __name__ == "__main__":
    main()
