# NXWD world file, version 2 (split data files)

All values little-endian. Offsets are bytes from the start of the file.
Sample (x, y) is at easting `origin_e + 50x`, northing `origin_n + 50y`. **y = 0 is the south row**, +x is east (same as the engine's flat map).

**Version 1** was one file holding everything (header, block table, coarse levels and all block data, 246 MB for Britain). **Version 2 is the same layout with the block data moved out into small files.** The engine accepts version 2 only.

## Files
| File | Content |
|---|---|
| `Terrain/world.bin` | Header, block table and coarse levels, **no block data** (about 44 MB for all of Britain) |
| `Terrain/w000.bin` ... | The block data: 256 pages of 8 KB = **2 MB per file** (the last one is shorter). Names are `w` plus three decimal digits, directly in `Terrain/`. Britain: 24,754 stored blocks in 97 files, `w000` to `w096` |
| `Terrain/bd800.bin` | The distant backdrop, a separate derived file (see below) |

A seek on the SD card costs time in proportion to the offset into the file (the cluster chain is walked from the start): about 16 ms per MB. One 246 MB file gave an average seek of about 2 s; 2 MB files give about 16 ms. Any new large seekable data must be tiled into small files for the same reason.

## Header (128 bytes, page 0)
| Offset | Type | Field |
|---|---|---|
| 0 | char[4] | `NXWD` |
| 4 | u16 | version (2) |
| 6 | u16 | header size (128) |
| 8 | u16 | sample size in metres (50) |
| 10 | u16 | block side in samples (64) |
| 12 | u32 | origin easting (metres; a multiple of 3,200) |
| 16 | u32 | origin northing (metres; a multiple of 3,200) |
| 20 | u16 | blocks across (`bxn`) |
| 22 | u16 | blocks up (`byn`) |
| 24 | u32 | block count (`bxn * byn`) |
| 28 | u32 | blocks stored |
| 32 | u16 | section count |
| 34 | u16 | page number of the first stored block (`page0`) |
| 36 | 12 bytes each | section table: `u16 id, u16 param, u32 offset, u32 length` (up to 7, so it ends at 120) |
| 120 | u16, u16 | grid origin in blocks (`origin_e / 3200`, `origin_n / 3200`), so the Z80 needs no 32-bit division |
| 124 | u16 | log2 of the pages per data file (**8** = 256 pages = 2 MB); version 2 only |

The Z80 loader (`Terrain_CheckHeader`) refuses a file unless the magic is `NXWD`, the version is 2, byte 124 is 8, the sample size is 50, the block side is 64 and the first section id is 1.

Section ids: 1 = block table (param 4 = bytes per entry), 2 = coarse level (param = post spacing in metres: 200, 800), 3 = reserved for baked skylines (not written yet). Unknown ids must be ignored, so sections can be added without breaking the engine.

## Block table (section 1)
`bxn * byn` entries of u32, row-major, south row first. Entry = **page number** of the block (as if all the block data were still one file: file offset / 8192), **0 = absent (all sea)**. Entry for block (bx, by) is at `table_offset + 4 * (by * bxn + bx)`, so the engine can read one block row of the table (Britain: about 880 bytes) at a time; no second-level directory is needed.

To find a block's data in version 2:

```
q      = page - page0              (page0 = header bytes 34..35)
file   = q >> 8                    the data file w<file>.bin
offset = (q AND 255) * 8192        byte offset of the block inside that file
```

The Z80 requires every table entry to be below 65,536, so the block data can hold at most 65,535 pages (512 MB, files `w000` to `w255`).

## Blocks
64 x 64 samples, 8,192 bytes, aligned to 8,192 within its data file, so each loads straight into one RAM page. Row-major, row 0 = south, x = west to east. Sample = u16: **bits 0-13 height in decimetres** (0..16,383), **bits 14-15 water class** (0 none, 1 lake, 2 river, 3 sea). Class 1 = inland water areas (OpenMapLocal `SurfaceWater_Area`: lakes, reservoirs, wide rivers), 2 = river or canal line (OS Open Rivers, drawn about one sample wide), 3 = tidal water or no data. Priority where they overlap: sea, then lake, then river. The height bits keep the terrain height under water. A block whose samples are all exactly height 0, sea, is not stored.

## Coarse levels (section 2)
Whole-grid arrays of u16 heights in dm (mean of the fine samples, sea counted as 0), row-major, south row first, `blocks * 64 * 50 / post` posts across, for 200 m and 800 m posts. **The engine does not read them any more**: the distant rows use `bd800.bin`. They remain in the file for tools and for a possible mid-distance band.

## The backdrop file `Terrain/bd800.bin`
A coarse **maximum-height** map of the same area at 800 m, for the distant rows (0.8 to 17.6 km). It is **derived from the world**, so rebuild it whenever the world is rebuilt. It is not mentioned in the world header.

Headerless. One u16 per **post**, a post covering 16 x 16 fine samples (800 m):

- the value is the **highest fine height (dm)** of those samples; sea samples (class 3) count as 0, lakes and rivers keep their height;
- the post's value sits at the **south-west corner** (sample `16 * post`);
- posts are stored in blocks of 64 x 64 posts (8 KB), dense, row 0 = south; posts beyond the world read as 0.

With `NBX = (bxn + 15) / 16` and `NBY = (byn + 15) / 16`, block (BX, BY) = (px >> 6, py >> 6) starts at `(BY * NBX + BX) * 8192`, and post (px, py) is at `2 * ((py MOD 64) * 64 + (px MOD 64))` inside it.

All of Britain: 207 x 385 blocks give 828 x 1540 posts in 13 x 25 blocks, **2,662,400 bytes**. The highest post is 1345.1 m, which is more than the 50 m sample at a summit's grid reference (Ben Nevis 1345.1 against 1343.1 m, Snowdon 1080.7 against 1057.7 m), as the maximum rule intends.

The engine (`terrain_world.asm`) keeps a 2 x 2 block window (102 km) in four extra RAM pages (ids 36..39), moves it when the camera is within 26 posts of its edge, and reads only the blocks it does not already hold. A missing file or a failed read is **not fatal**: the backdrop is simply not drawn.

## Making the files
```
python3 build_world.py build Terrain/GeographyOS_source Terrain/world.bin --rivers Terrain/OpenRivers --oml Terrain/OpenMapLocal
python3 build_world.py split Terrain/world.bin Terrain/split
python3 build_world.py backdrop Terrain/split/world.bin Terrain/bd800.bin
```
`build` writes a version 1 file; `split` leaves it untouched and writes the version 2 `world.bin` and `w000.bin`... into `Terrain/split/`. Copy **all** of them over `Terrain/`: `world.bin` must be the new index of about 44 MB, not the 246 MB original. For a split world the `w*.bin` files must be beside the `world.bin` that `backdrop` is given. `sample()` in `build_world.py`, and so `query` and `gen_places.py`, read either version.

## 10 km square names
Not stored: computed from easting and northing (the 100 km letter pair, then the tens-of-kilometres digits of E and N). `build_world.py` has `grid_tag()` as the reference; example E397000 N478000 -> `NY97`.

## Sea rule
Without a tidal-water layer (`--oml` not given): no-data and exactly 0.0 m are sea; negative fen heights are clamped to 0 as land; `--zero-is-land` keeps 0.0 as land.
With `--oml`: sea is no-data plus the OpenMapLocal `TidalWater` polygons, and 0.0 m elsewhere is ordinary land. Only features covering a sample centre are drawn (a river is marked on every sample its line passes through; a pond smaller than a sample may not appear).
