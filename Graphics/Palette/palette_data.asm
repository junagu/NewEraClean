; ============================================================
; ZX Spectrum Next - 9-bit RGB sky keyframes
; File: Graphics/Palette/palette_data.asm
;
; Ten sky bands are ordered TOP -> HORIZON ($F0-$F9). Each ramp is
; authored as a coherent tonal progression through the 3-bit RGB cube,
; rather than ten unrelated colours. Presets deliberately share tonal
; structure while shifting hue/temperature to support day-cycle blends.
;
; Palette reference: use RGB cube/channel relationships and tonal ramps;
; do not treat the external palette chart as a set of colors to copy.
; Future continuous lighting should interpolate R/G/B components in 0..7
; space, then repack to NextReg $44's 9-bit format (avoid packed-byte
; interpolation, which can bleed between channels).
;
; NextReg $44 format:
;   byte 1 = (R<<5) | (G<<2) | (B>>1)
;   byte 2 = B & 1
; ============================================================

PALETTE_SKY_FIRST_INDEX EQU $F0
PALETTE_SKY_ENTRY_COUNT EQU 10
PALETTE_SKY_BYTES       EQU PALETTE_SKY_ENTRY_COUNT * 2


Palette_Sky_Dawn:
        DEFB $25,$01 ; RGB 1,1,3
        DEFB $26,$00 ; RGB 1,1,4
        DEFB $46,$01 ; RGB 2,1,5
        DEFB $67,$00 ; RGB 3,1,6
        DEFB $8B,$00 ; RGB 4,2,6
        DEFB $AB,$00 ; RGB 5,2,6
        DEFB $CE,$01 ; RGB 6,3,5
        DEFB $EE,$00 ; RGB 7,3,4
        DEFB $F1,$01 ; RGB 7,4,3
        DEFB $F5,$01 ; RGB 7,5,3

Palette_Sky_Day:
        DEFB $05,$01 ; RGB 0,1,3
        DEFB $06,$00 ; RGB 0,1,4
        DEFB $0A,$01 ; RGB 0,2,5
        DEFB $2F,$00 ; RGB 1,3,6
        DEFB $33,$01 ; RGB 1,4,7
        DEFB $57,$01 ; RGB 2,5,7
        DEFB $7B,$01 ; RGB 3,6,7
        DEFB $9B,$01 ; RGB 4,6,7
        DEFB $BF,$01 ; RGB 5,7,7
        DEFB $DF,$01 ; RGB 6,7,7

Palette_Sky_Dusk:
        DEFB $21,$01 ; RGB 1,0,3
        DEFB $42,$00 ; RGB 2,0,4
        DEFB $62,$01 ; RGB 3,0,5
        DEFB $86,$01 ; RGB 4,1,5
        DEFB $A6,$01 ; RGB 5,1,5
        DEFB $CA,$01 ; RGB 6,2,5
        DEFB $CE,$00 ; RGB 6,3,4
        DEFB $ED,$01 ; RGB 7,3,3
        DEFB $F1,$00 ; RGB 7,4,2
        DEFB $F5,$00 ; RGB 7,5,2

Palette_Sky_Night:
        DEFB $00,$00 ; RGB 0,0,0 (black night)
        DEFB $00,$00 ; RGB 0,0,0 (black night)
        DEFB $00,$00 ; RGB 0,0,0 (black night)
        DEFB $00,$00 ; RGB 0,0,0 (black night)
        DEFB $00,$00 ; RGB 0,0,0 (black night)
        DEFB $00,$00 ; RGB 0,0,0 (black night)
        DEFB $00,$00 ; RGB 0,0,0 (black night)
        DEFB $00,$00 ; RGB 0,0,0 (black night)
        DEFB $00,$00 ; RGB 0,0,0 (black night)
        DEFB $00,$00 ; RGB 0,0,0 (black night)


; ============================================================
; Terrain ramps (one per lighting phase), with five light levels
;
; 5 blocks of 32 entries, loaded together at PALETTE_TERRAIN_FIRST_INDEX
; ($40 .. $DF). The renderer's colour index is
;       MESH_RAMP_FIRST + 32 * light level + ramp entry
; Light level 0 (shadow) .. 4 (sunlit) comes from the slope of the ground
; against a sun in the north west; level 2 is flat ground, the plain ramp.
; Ramp entries (shade / 8) in every block:
;   0 sea   1 lake   2 river   3 shore    water, the same in every block
;   4 .. 31 land, 28 height bands (Renderer3D_Mesh_LandShade)
; Land in the other levels is the level 2 colour scaled per channel in 0..7
; space (levels 0, 1, 3, 4: x(0.55,0.58,0.70), x(0.78,0.80,0.86),
; x(1.18,1.16,1.10), x(1.38,1.32,1.20) for R, G, B: shadows a little bluer).
; Land entries are the old Day tint resampled to 28 bands, scaled per
; phase: Dawn x(0.85, 0.72, 0.68); Dusk x(0.72, 0.50, 0.48);
; Night x(0.15, 0.22, 0.42). Water entries are hand-set per phase.
; ============================================================

PALETTE_TERRAIN_FIRST_INDEX EQU MESH_RAMP_FIRST
PALETTE_TERRAIN_ENTRY_COUNT EQU MESH_RAMP_COUNT * MESH_LIGHT_LEVELS

        ASSERT PALETTE_TERRAIN_ENTRY_COUNT == 224, "Terrain ramps below hold 7 x 32 entries (5 light levels, 2 haze fades)"

Palette_Terrain_Day:
        ; light level 0 (x0.55 0.58 0.70)
        DEFB $0A,$01 ;   0: RGB 0,2,5  (sea)
        DEFB $2F,$00 ;   1: RGB 1,3,6  (lake)
        DEFB $53,$01 ;   2: RGB 2,4,7  (river)
        DEFB $77,$01 ;   3: RGB 3,5,7  (spume blue)
        DEFB $28,$01 ;   4: RGB 1,2,1
        DEFB $2C,$01 ;   5: RGB 1,3,1
        DEFB $2C,$01 ;   6: RGB 1,3,1
        DEFB $2C,$01 ;   7: RGB 1,3,1
        DEFB $2C,$01 ;   8: RGB 1,3,1
        DEFB $30,$01 ;   9: RGB 1,4,1
        DEFB $30,$01 ;  10: RGB 1,4,1
        DEFB $50,$01 ;  11: RGB 2,4,1
        DEFB $50,$01 ;  12: RGB 2,4,1
        DEFB $70,$01 ;  13: RGB 3,4,1
        DEFB $70,$01 ;  14: RGB 3,4,1
        DEFB $70,$01 ;  15: RGB 3,4,1
        DEFB $70,$01 ;  16: RGB 3,4,1
        DEFB $8C,$01 ;  17: RGB 4,3,1
        DEFB $8C,$01 ;  18: RGB 4,3,1
        DEFB $8C,$01 ;  19: RGB 4,3,1
        DEFB $8C,$01 ;  20: RGB 4,3,1
        DEFB $68,$01 ;  21: RGB 3,2,1
        DEFB $68,$01 ;  22: RGB 3,2,1
        DEFB $68,$01 ;  23: RGB 3,2,1
        DEFB $68,$01 ;  24: RGB 3,2,1
        DEFB $6D,$00 ;  25: RGB 3,3,2
        DEFB $8D,$00 ;  26: RGB 4,3,2
        DEFB $91,$01 ;  27: RGB 4,4,3
        DEFB $92,$00 ;  28: RGB 4,4,4
        DEFB $92,$01 ;  29: RGB 4,4,5
        DEFB $92,$01 ;  30: RGB 4,4,5
        DEFB $B7,$00 ;  31: RGB 5,5,6
        ; light level 1 (x0.78 0.80 0.86)
        DEFB $0A,$01 ;  32: RGB 0,2,5  (sea)
        DEFB $2F,$00 ;  33: RGB 1,3,6  (lake)
        DEFB $53,$01 ;  34: RGB 2,4,7  (river)
        DEFB $FF,$01 ;  35: RGB 7,7,7  (spume white)
        DEFB $28,$01 ;  36: RGB 1,2,1
        DEFB $2C,$01 ;  37: RGB 1,3,1
        DEFB $2C,$01 ;  38: RGB 1,3,1
        DEFB $4C,$01 ;  39: RGB 2,3,1
        DEFB $4C,$01 ;  40: RGB 2,3,1
        DEFB $50,$01 ;  41: RGB 2,4,1
        DEFB $50,$01 ;  42: RGB 2,4,1
        DEFB $50,$01 ;  43: RGB 2,4,1
        DEFB $50,$01 ;  44: RGB 2,4,1
        DEFB $70,$01 ;  45: RGB 3,4,1
        DEFB $70,$01 ;  46: RGB 3,4,1
        DEFB $70,$01 ;  47: RGB 3,4,1
        DEFB $70,$01 ;  48: RGB 3,4,1
        DEFB $8C,$01 ;  49: RGB 4,3,1
        DEFB $8C,$01 ;  50: RGB 4,3,1
        DEFB $8C,$01 ;  51: RGB 4,3,1
        DEFB $8C,$01 ;  52: RGB 4,3,1
        DEFB $69,$00 ;  53: RGB 3,2,2
        DEFB $69,$00 ;  54: RGB 3,2,2
        DEFB $69,$00 ;  55: RGB 3,2,2
        DEFB $69,$00 ;  56: RGB 3,2,2
        DEFB $6D,$01 ;  57: RGB 3,3,3
        DEFB $8D,$01 ;  58: RGB 4,3,3
        DEFB $91,$01 ;  59: RGB 4,4,3
        DEFB $B6,$00 ;  60: RGB 5,5,4
        DEFB $B6,$01 ;  61: RGB 5,5,5
        DEFB $B6,$01 ;  62: RGB 5,5,5
        DEFB $DB,$00 ;  63: RGB 6,6,6
        ; light level 2 (flat ground: the plain ramp)
        DEFB $0A,$01 ;  64: RGB 0,2,5  (sea)
        DEFB $2F,$00 ;  65: RGB 1,3,6  (lake)
        DEFB $53,$01 ;  66: RGB 2,4,7  (river)
        DEFB $2A,$00 ;  67: RGB 1,2,4  (shore)
        DEFB $2C,$01 ;  68: RGB 1,3,1
        DEFB $30,$01 ;  69: RGB 1,4,1
        DEFB $30,$01 ;  70: RGB 1,4,1
        DEFB $50,$01 ;  71: RGB 2,4,1
        DEFB $50,$01 ;  72: RGB 2,4,1
        DEFB $54,$01 ;  73: RGB 2,5,1
        DEFB $54,$01 ;  74: RGB 2,5,1
        DEFB $74,$01 ;  75: RGB 3,5,1
        DEFB $74,$01 ;  76: RGB 3,5,1
        DEFB $94,$01 ;  77: RGB 4,5,1
        DEFB $94,$01 ;  78: RGB 4,5,1
        DEFB $94,$01 ;  79: RGB 4,5,1
        DEFB $94,$01 ;  80: RGB 4,5,1
        DEFB $B0,$01 ;  81: RGB 5,4,1
        DEFB $B0,$01 ;  82: RGB 5,4,1
        DEFB $B0,$01 ;  83: RGB 5,4,1
        DEFB $B0,$01 ;  84: RGB 5,4,1
        DEFB $8D,$00 ;  85: RGB 4,3,2
        DEFB $8D,$00 ;  86: RGB 4,3,2
        DEFB $8D,$00 ;  87: RGB 4,3,2
        DEFB $8D,$00 ;  88: RGB 4,3,2
        DEFB $91,$01 ;  89: RGB 4,4,3
        DEFB $B1,$01 ;  90: RGB 5,4,3
        DEFB $B6,$00 ;  91: RGB 5,5,4
        DEFB $DA,$01 ;  92: RGB 6,6,5
        DEFB $DB,$00 ;  93: RGB 6,6,6
        DEFB $DB,$00 ;  94: RGB 6,6,6
        DEFB $FF,$01 ;  95: RGB 7,7,7
        ; light level 3 (x1.18 1.16 1.10)
        DEFB $0A,$01 ;  96: RGB 0,2,5  (sea)
        DEFB $2F,$00 ;  97: RGB 1,3,6  (lake)
        DEFB $53,$01 ;  98: RGB 2,4,7  (river)
        DEFB $B5,$01 ;  99: RGB 5,5,3  (shore)
        DEFB $2C,$01 ; 100: RGB 1,3,1
        DEFB $34,$01 ; 101: RGB 1,5,1
        DEFB $34,$01 ; 102: RGB 1,5,1
        DEFB $54,$01 ; 103: RGB 2,5,1
        DEFB $54,$01 ; 104: RGB 2,5,1
        DEFB $58,$01 ; 105: RGB 2,6,1
        DEFB $58,$01 ; 106: RGB 2,6,1
        DEFB $98,$01 ; 107: RGB 4,6,1
        DEFB $98,$01 ; 108: RGB 4,6,1
        DEFB $B8,$01 ; 109: RGB 5,6,1
        DEFB $B8,$01 ; 110: RGB 5,6,1
        DEFB $B8,$01 ; 111: RGB 5,6,1
        DEFB $B8,$01 ; 112: RGB 5,6,1
        DEFB $D4,$01 ; 113: RGB 6,5,1
        DEFB $D4,$01 ; 114: RGB 6,5,1
        DEFB $D4,$01 ; 115: RGB 6,5,1
        DEFB $D4,$01 ; 116: RGB 6,5,1
        DEFB $AD,$00 ; 117: RGB 5,3,2
        DEFB $AD,$00 ; 118: RGB 5,3,2
        DEFB $AD,$00 ; 119: RGB 5,3,2
        DEFB $AD,$00 ; 120: RGB 5,3,2
        DEFB $B5,$01 ; 121: RGB 5,5,3
        DEFB $D5,$01 ; 122: RGB 6,5,3
        DEFB $DA,$00 ; 123: RGB 6,6,4
        DEFB $FF,$00 ; 124: RGB 7,7,6
        DEFB $FF,$01 ; 125: RGB 7,7,7
        DEFB $FF,$01 ; 126: RGB 7,7,7
        DEFB $FF,$01 ; 127: RGB 7,7,7
        ; light level 4 (x1.38 1.32 1.20)
        DEFB $0A,$01 ; 128: RGB 0,2,5  (sea)
        DEFB $2F,$00 ; 129: RGB 1,3,6  (lake)
        DEFB $53,$01 ; 130: RGB 2,4,7  (river)
        DEFB $B5,$01 ; 131: RGB 5,5,3  (shore)
        DEFB $30,$01 ; 132: RGB 1,4,1
        DEFB $34,$01 ; 133: RGB 1,5,1
        DEFB $34,$01 ; 134: RGB 1,5,1
        DEFB $74,$01 ; 135: RGB 3,5,1
        DEFB $74,$01 ; 136: RGB 3,5,1
        DEFB $78,$01 ; 137: RGB 3,6,1
        DEFB $78,$01 ; 138: RGB 3,6,1
        DEFB $98,$01 ; 139: RGB 4,6,1
        DEFB $98,$01 ; 140: RGB 4,6,1
        DEFB $B8,$01 ; 141: RGB 5,6,1
        DEFB $B8,$01 ; 142: RGB 5,6,1
        DEFB $B8,$01 ; 143: RGB 5,6,1
        DEFB $B8,$01 ; 144: RGB 5,6,1
        DEFB $D4,$01 ; 145: RGB 6,5,1
        DEFB $D4,$01 ; 146: RGB 6,5,1
        DEFB $D4,$01 ; 147: RGB 6,5,1
        DEFB $D4,$01 ; 148: RGB 6,5,1
        DEFB $B1,$00 ; 149: RGB 5,4,2
        DEFB $B1,$00 ; 150: RGB 5,4,2
        DEFB $B1,$00 ; 151: RGB 5,4,2
        DEFB $B1,$00 ; 152: RGB 5,4,2
        DEFB $B6,$00 ; 153: RGB 5,5,4
        DEFB $D6,$00 ; 154: RGB 6,5,4
        DEFB $DA,$01 ; 155: RGB 6,6,5
        DEFB $FF,$00 ; 156: RGB 7,7,6
        DEFB $FF,$01 ; 157: RGB 7,7,7
        DEFB $FF,$01 ; 158: RGB 7,7,7
        DEFB $FF,$01 ; 159: RGB 7,7,7
        ; light level 5: flat light 50% of the way to the haze colour (RGB 6,7,7)
        DEFB $77,$00 ;   0: RGB 3,5,6
        DEFB $97,$01 ;   1: RGB 4,5,7
        DEFB $9B,$01 ;   2: RGB 4,6,7
        DEFB $DA,$01 ;   3: RGB 6,6,5
        DEFB $51,$01 ;   4: RGB 2,4,3
        DEFB $51,$01 ;   5: RGB 2,4,3
        DEFB $51,$01 ;   6: RGB 2,4,3
        DEFB $71,$01 ;   7: RGB 3,4,3
        DEFB $71,$01 ;   8: RGB 3,4,3
        DEFB $71,$01 ;   9: RGB 3,4,3
        DEFB $71,$01 ;  10: RGB 3,4,3
        DEFB $71,$01 ;  11: RGB 3,4,3
        DEFB $71,$01 ;  12: RGB 3,4,3
        DEFB $71,$01 ;  13: RGB 3,4,3
        DEFB $71,$01 ;  14: RGB 3,4,3
        DEFB $71,$01 ;  15: RGB 3,4,3
        DEFB $71,$01 ;  16: RGB 3,4,3
        DEFB $91,$01 ;  17: RGB 4,4,3
        DEFB $91,$01 ;  18: RGB 4,4,3
        DEFB $91,$01 ;  19: RGB 4,4,3
        DEFB $91,$01 ;  20: RGB 4,4,3
        DEFB $72,$00 ;  21: RGB 3,4,4
        DEFB $72,$00 ;  22: RGB 3,4,4
        DEFB $72,$00 ;  23: RGB 3,4,4
        DEFB $72,$00 ;  24: RGB 3,4,4
        DEFB $72,$00 ;  25: RGB 3,4,4
        DEFB $92,$00 ;  26: RGB 4,4,4
        DEFB $92,$01 ;  27: RGB 4,4,5
        DEFB $96,$01 ;  28: RGB 4,5,5
        DEFB $96,$01 ;  29: RGB 4,5,5
        DEFB $96,$01 ;  30: RGB 4,5,5
        DEFB $B7,$00 ;  31: RGB 5,5,6
        ; light level 6: flat light 85% of the way to the haze colour (RGB 6,7,7)
        DEFB $BB,$01 ;   0: RGB 5,6,7
        DEFB $BB,$01 ;   1: RGB 5,6,7
        DEFB $BF,$01 ;   2: RGB 5,7,7
        DEFB $DF,$00 ;   3: RGB 6,7,6
        DEFB $72,$00 ;   4: RGB 3,4,4
        DEFB $72,$00 ;   5: RGB 3,4,4
        DEFB $72,$00 ;   6: RGB 3,4,4
        DEFB $72,$00 ;   7: RGB 3,4,4
        DEFB $72,$00 ;   8: RGB 3,4,4
        DEFB $72,$00 ;   9: RGB 3,4,4
        DEFB $72,$00 ;  10: RGB 3,4,4
        DEFB $72,$00 ;  11: RGB 3,4,4
        DEFB $72,$00 ;  12: RGB 3,4,4
        DEFB $72,$00 ;  13: RGB 3,4,4
        DEFB $72,$00 ;  14: RGB 3,4,4
        DEFB $72,$00 ;  15: RGB 3,4,4
        DEFB $72,$00 ;  16: RGB 3,4,4
        DEFB $72,$00 ;  17: RGB 3,4,4
        DEFB $72,$00 ;  18: RGB 3,4,4
        DEFB $72,$00 ;  19: RGB 3,4,4
        DEFB $72,$00 ;  20: RGB 3,4,4
        DEFB $72,$01 ;  21: RGB 3,4,5
        DEFB $72,$01 ;  22: RGB 3,4,5
        DEFB $72,$01 ;  23: RGB 3,4,5
        DEFB $72,$01 ;  24: RGB 3,4,5
        DEFB $72,$01 ;  25: RGB 3,4,5
        DEFB $72,$01 ;  26: RGB 3,4,5
        DEFB $72,$01 ;  27: RGB 3,4,5
        DEFB $72,$01 ;  28: RGB 3,4,5
        DEFB $72,$01 ;  29: RGB 3,4,5
        DEFB $72,$01 ;  30: RGB 3,4,5
        DEFB $92,$01 ;  31: RGB 4,4,5

Palette_Terrain_Dawn:
        ; light level 0 (x0.55 0.58 0.70)
        DEFB $26,$00 ;   0: RGB 1,1,4  (sea)
        DEFB $4A,$01 ;   1: RGB 2,2,5  (lake)
        DEFB $6F,$00 ;   2: RGB 3,3,6  (river)
        DEFB $73,$00 ;   3: RGB 3,4,6  (spume blue)
        DEFB $24,$01 ;   4: RGB 1,1,1
        DEFB $28,$01 ;   5: RGB 1,2,1
        DEFB $28,$01 ;   6: RGB 1,2,1
        DEFB $28,$01 ;   7: RGB 1,2,1
        DEFB $28,$01 ;   8: RGB 1,2,1
        DEFB $2C,$01 ;   9: RGB 1,3,1
        DEFB $2C,$01 ;  10: RGB 1,3,1
        DEFB $4C,$01 ;  11: RGB 2,3,1
        DEFB $4C,$01 ;  12: RGB 2,3,1
        DEFB $4C,$01 ;  13: RGB 2,3,1
        DEFB $4C,$01 ;  14: RGB 2,3,1
        DEFB $4C,$01 ;  15: RGB 2,3,1
        DEFB $4C,$01 ;  16: RGB 2,3,1
        DEFB $68,$01 ;  17: RGB 3,2,1
        DEFB $68,$01 ;  18: RGB 3,2,1
        DEFB $68,$01 ;  19: RGB 3,2,1
        DEFB $68,$01 ;  20: RGB 3,2,1
        DEFB $44,$01 ;  21: RGB 2,1,1
        DEFB $44,$01 ;  22: RGB 2,1,1
        DEFB $44,$01 ;  23: RGB 2,1,1
        DEFB $44,$01 ;  24: RGB 2,1,1
        DEFB $48,$01 ;  25: RGB 2,2,1
        DEFB $68,$01 ;  26: RGB 3,2,1
        DEFB $6D,$00 ;  27: RGB 3,3,2
        DEFB $8D,$00 ;  28: RGB 4,3,2
        DEFB $8D,$01 ;  29: RGB 4,3,3
        DEFB $8D,$01 ;  30: RGB 4,3,3
        DEFB $92,$00 ;  31: RGB 4,4,4
        ; light level 1 (x0.78 0.80 0.86)
        DEFB $26,$00 ;  32: RGB 1,1,4  (sea)
        DEFB $4A,$01 ;  33: RGB 2,2,5  (lake)
        DEFB $6F,$00 ;  34: RGB 3,3,6  (river)
        DEFB $FB,$00 ;  35: RGB 7,6,6  (spume white)
        DEFB $28,$01 ;  36: RGB 1,2,1
        DEFB $28,$01 ;  37: RGB 1,2,1
        DEFB $28,$01 ;  38: RGB 1,2,1
        DEFB $48,$01 ;  39: RGB 2,2,1
        DEFB $48,$01 ;  40: RGB 2,2,1
        DEFB $4C,$01 ;  41: RGB 2,3,1
        DEFB $4C,$01 ;  42: RGB 2,3,1
        DEFB $4C,$01 ;  43: RGB 2,3,1
        DEFB $4C,$01 ;  44: RGB 2,3,1
        DEFB $4C,$01 ;  45: RGB 2,3,1
        DEFB $4C,$01 ;  46: RGB 2,3,1
        DEFB $4C,$01 ;  47: RGB 2,3,1
        DEFB $4C,$01 ;  48: RGB 2,3,1
        DEFB $68,$01 ;  49: RGB 3,2,1
        DEFB $68,$01 ;  50: RGB 3,2,1
        DEFB $68,$01 ;  51: RGB 3,2,1
        DEFB $68,$01 ;  52: RGB 3,2,1
        DEFB $48,$01 ;  53: RGB 2,2,1
        DEFB $48,$01 ;  54: RGB 2,2,1
        DEFB $48,$01 ;  55: RGB 2,2,1
        DEFB $48,$01 ;  56: RGB 2,2,1
        DEFB $49,$00 ;  57: RGB 2,2,2
        DEFB $69,$00 ;  58: RGB 3,2,2
        DEFB $6D,$01 ;  59: RGB 3,3,3
        DEFB $8D,$01 ;  60: RGB 4,3,3
        DEFB $8D,$01 ;  61: RGB 4,3,3
        DEFB $8D,$01 ;  62: RGB 4,3,3
        DEFB $B2,$00 ;  63: RGB 5,4,4
        ; light level 2 (flat ground: the plain ramp)
        DEFB $26,$00 ;  64: RGB 1,1,4  (sea)
        DEFB $4A,$01 ;  65: RGB 2,2,5  (lake)
        DEFB $6F,$00 ;  66: RGB 3,3,6  (river)
        DEFB $29,$01 ;  67: RGB 1,2,3  (shore)
        DEFB $28,$01 ;  68: RGB 1,2,1
        DEFB $2C,$01 ;  69: RGB 1,3,1
        DEFB $2C,$01 ;  70: RGB 1,3,1
        DEFB $4C,$01 ;  71: RGB 2,3,1
        DEFB $4C,$01 ;  72: RGB 2,3,1
        DEFB $50,$01 ;  73: RGB 2,4,1
        DEFB $50,$01 ;  74: RGB 2,4,1
        DEFB $70,$01 ;  75: RGB 3,4,1
        DEFB $70,$01 ;  76: RGB 3,4,1
        DEFB $70,$01 ;  77: RGB 3,4,1
        DEFB $70,$01 ;  78: RGB 3,4,1
        DEFB $70,$01 ;  79: RGB 3,4,1
        DEFB $70,$01 ;  80: RGB 3,4,1
        DEFB $8C,$01 ;  81: RGB 4,3,1
        DEFB $8C,$01 ;  82: RGB 4,3,1
        DEFB $8C,$01 ;  83: RGB 4,3,1
        DEFB $8C,$01 ;  84: RGB 4,3,1
        DEFB $68,$01 ;  85: RGB 3,2,1
        DEFB $68,$01 ;  86: RGB 3,2,1
        DEFB $68,$01 ;  87: RGB 3,2,1
        DEFB $68,$01 ;  88: RGB 3,2,1
        DEFB $6D,$00 ;  89: RGB 3,3,2
        DEFB $8D,$00 ;  90: RGB 4,3,2
        DEFB $91,$01 ;  91: RGB 4,4,3
        DEFB $B1,$01 ;  92: RGB 5,4,3
        DEFB $B2,$00 ;  93: RGB 5,4,4
        DEFB $B2,$00 ;  94: RGB 5,4,4
        DEFB $D6,$01 ;  95: RGB 6,5,5
        ; light level 3 (x1.18 1.16 1.10)
        DEFB $26,$00 ;  96: RGB 1,1,4  (sea)
        DEFB $4A,$01 ;  97: RGB 2,2,5  (lake)
        DEFB $6F,$00 ;  98: RGB 3,3,6  (river)
        DEFB $91,$00 ;  99: RGB 4,4,2  (shore)
        DEFB $28,$01 ; 100: RGB 1,2,1
        DEFB $2C,$01 ; 101: RGB 1,3,1
        DEFB $2C,$01 ; 102: RGB 1,3,1
        DEFB $4C,$01 ; 103: RGB 2,3,1
        DEFB $4C,$01 ; 104: RGB 2,3,1
        DEFB $54,$01 ; 105: RGB 2,5,1
        DEFB $54,$01 ; 106: RGB 2,5,1
        DEFB $94,$01 ; 107: RGB 4,5,1
        DEFB $94,$01 ; 108: RGB 4,5,1
        DEFB $94,$01 ; 109: RGB 4,5,1
        DEFB $94,$01 ; 110: RGB 4,5,1
        DEFB $94,$01 ; 111: RGB 4,5,1
        DEFB $94,$01 ; 112: RGB 4,5,1
        DEFB $AC,$01 ; 113: RGB 5,3,1
        DEFB $AC,$01 ; 114: RGB 5,3,1
        DEFB $AC,$01 ; 115: RGB 5,3,1
        DEFB $AC,$01 ; 116: RGB 5,3,1
        DEFB $88,$01 ; 117: RGB 4,2,1
        DEFB $88,$01 ; 118: RGB 4,2,1
        DEFB $88,$01 ; 119: RGB 4,2,1
        DEFB $88,$01 ; 120: RGB 4,2,1
        DEFB $8D,$00 ; 121: RGB 4,3,2
        DEFB $AD,$00 ; 122: RGB 5,3,2
        DEFB $B5,$01 ; 123: RGB 5,5,3
        DEFB $D5,$01 ; 124: RGB 6,5,3
        DEFB $D6,$00 ; 125: RGB 6,5,4
        DEFB $D6,$00 ; 126: RGB 6,5,4
        DEFB $FB,$00 ; 127: RGB 7,6,6
        ; light level 4 (x1.38 1.32 1.20)
        DEFB $26,$00 ; 128: RGB 1,1,4  (sea)
        DEFB $4A,$01 ; 129: RGB 2,2,5  (lake)
        DEFB $6F,$00 ; 130: RGB 3,3,6  (river)
        DEFB $91,$00 ; 131: RGB 4,4,2  (shore)
        DEFB $2C,$01 ; 132: RGB 1,3,1
        DEFB $30,$01 ; 133: RGB 1,4,1
        DEFB $30,$01 ; 134: RGB 1,4,1
        DEFB $70,$01 ; 135: RGB 3,4,1
        DEFB $70,$01 ; 136: RGB 3,4,1
        DEFB $74,$01 ; 137: RGB 3,5,1
        DEFB $74,$01 ; 138: RGB 3,5,1
        DEFB $94,$01 ; 139: RGB 4,5,1
        DEFB $94,$01 ; 140: RGB 4,5,1
        DEFB $94,$01 ; 141: RGB 4,5,1
        DEFB $94,$01 ; 142: RGB 4,5,1
        DEFB $94,$01 ; 143: RGB 4,5,1
        DEFB $94,$01 ; 144: RGB 4,5,1
        DEFB $B0,$01 ; 145: RGB 5,4,1
        DEFB $B0,$01 ; 146: RGB 5,4,1
        DEFB $B0,$01 ; 147: RGB 5,4,1
        DEFB $B0,$01 ; 148: RGB 5,4,1
        DEFB $8C,$01 ; 149: RGB 4,3,1
        DEFB $8C,$01 ; 150: RGB 4,3,1
        DEFB $8C,$01 ; 151: RGB 4,3,1
        DEFB $8C,$01 ; 152: RGB 4,3,1
        DEFB $91,$00 ; 153: RGB 4,4,2
        DEFB $B1,$00 ; 154: RGB 5,4,2
        DEFB $B6,$00 ; 155: RGB 5,5,4
        DEFB $D6,$00 ; 156: RGB 6,5,4
        DEFB $D6,$01 ; 157: RGB 6,5,5
        DEFB $D6,$01 ; 158: RGB 6,5,5
        DEFB $FB,$00 ; 159: RGB 7,6,6
        ; light level 5: flat light 50% of the way to the haze colour (RGB 7,5,3)
        DEFB $8E,$00 ;   0: RGB 4,3,4
        DEFB $B2,$00 ;   1: RGB 5,4,4
        DEFB $B2,$01 ;   2: RGB 5,4,5
        DEFB $D5,$01 ;   3: RGB 6,5,3
        DEFB $91,$00 ;   4: RGB 4,4,2
        DEFB $91,$00 ;   5: RGB 4,4,2
        DEFB $91,$00 ;   6: RGB 4,4,2
        DEFB $B1,$00 ;   7: RGB 5,4,2
        DEFB $B1,$00 ;   8: RGB 5,4,2
        DEFB $B5,$00 ;   9: RGB 5,5,2
        DEFB $B5,$00 ;  10: RGB 5,5,2
        DEFB $B5,$00 ;  11: RGB 5,5,2
        DEFB $B5,$00 ;  12: RGB 5,5,2
        DEFB $B5,$00 ;  13: RGB 5,5,2
        DEFB $B5,$00 ;  14: RGB 5,5,2
        DEFB $B5,$00 ;  15: RGB 5,5,2
        DEFB $B5,$00 ;  16: RGB 5,5,2
        DEFB $D1,$00 ;  17: RGB 6,4,2
        DEFB $D1,$00 ;  18: RGB 6,4,2
        DEFB $D1,$00 ;  19: RGB 6,4,2
        DEFB $D1,$00 ;  20: RGB 6,4,2
        DEFB $B1,$00 ;  21: RGB 5,4,2
        DEFB $B1,$00 ;  22: RGB 5,4,2
        DEFB $B1,$00 ;  23: RGB 5,4,2
        DEFB $B1,$00 ;  24: RGB 5,4,2
        DEFB $B1,$01 ;  25: RGB 5,4,3
        DEFB $D1,$01 ;  26: RGB 6,4,3
        DEFB $D5,$01 ;  27: RGB 6,5,3
        DEFB $D5,$01 ;  28: RGB 6,5,3
        DEFB $D6,$00 ;  29: RGB 6,5,4
        DEFB $D6,$00 ;  30: RGB 6,5,4
        DEFB $F6,$00 ;  31: RGB 7,5,4
        ; light level 6: flat light 85% of the way to the haze colour (RGB 7,5,3)
        DEFB $D1,$01 ;   0: RGB 6,4,3
        DEFB $D5,$01 ;   1: RGB 6,5,3
        DEFB $D5,$01 ;   2: RGB 6,5,3
        DEFB $F5,$01 ;   3: RGB 7,5,3
        DEFB $D5,$01 ;   4: RGB 6,5,3
        DEFB $D5,$01 ;   5: RGB 6,5,3
        DEFB $D5,$01 ;   6: RGB 6,5,3
        DEFB $D5,$01 ;   7: RGB 6,5,3
        DEFB $D5,$01 ;   8: RGB 6,5,3
        DEFB $D5,$01 ;   9: RGB 6,5,3
        DEFB $D5,$01 ;  10: RGB 6,5,3
        DEFB $D5,$01 ;  11: RGB 6,5,3
        DEFB $D5,$01 ;  12: RGB 6,5,3
        DEFB $D5,$01 ;  13: RGB 6,5,3
        DEFB $D5,$01 ;  14: RGB 6,5,3
        DEFB $D5,$01 ;  15: RGB 6,5,3
        DEFB $D5,$01 ;  16: RGB 6,5,3
        DEFB $F5,$01 ;  17: RGB 7,5,3
        DEFB $F5,$01 ;  18: RGB 7,5,3
        DEFB $F5,$01 ;  19: RGB 7,5,3
        DEFB $F5,$01 ;  20: RGB 7,5,3
        DEFB $D5,$01 ;  21: RGB 6,5,3
        DEFB $D5,$01 ;  22: RGB 6,5,3
        DEFB $D5,$01 ;  23: RGB 6,5,3
        DEFB $D5,$01 ;  24: RGB 6,5,3
        DEFB $D5,$01 ;  25: RGB 6,5,3
        DEFB $F5,$01 ;  26: RGB 7,5,3
        DEFB $F5,$01 ;  27: RGB 7,5,3
        DEFB $F5,$01 ;  28: RGB 7,5,3
        DEFB $F5,$01 ;  29: RGB 7,5,3
        DEFB $F5,$01 ;  30: RGB 7,5,3
        DEFB $F5,$01 ;  31: RGB 7,5,3

Palette_Terrain_Dusk:
        ; light level 0 (x0.55 0.58 0.70)
        DEFB $21,$01 ;   0: RGB 1,0,3  (sea)
        DEFB $46,$00 ;   1: RGB 2,1,4  (lake)
        DEFB $6A,$01 ;   2: RGB 3,2,5  (river)
        DEFB $6E,$01 ;   3: RGB 3,3,5  (spume blue)
        DEFB $24,$00 ;   4: RGB 1,1,0
        DEFB $24,$00 ;   5: RGB 1,1,0
        DEFB $24,$00 ;   6: RGB 1,1,0
        DEFB $24,$00 ;   7: RGB 1,1,0
        DEFB $24,$00 ;   8: RGB 1,1,0
        DEFB $28,$00 ;   9: RGB 1,2,0
        DEFB $28,$00 ;  10: RGB 1,2,0
        DEFB $28,$00 ;  11: RGB 1,2,0
        DEFB $28,$00 ;  12: RGB 1,2,0
        DEFB $48,$00 ;  13: RGB 2,2,0
        DEFB $48,$00 ;  14: RGB 2,2,0
        DEFB $48,$00 ;  15: RGB 2,2,0
        DEFB $48,$00 ;  16: RGB 2,2,0
        DEFB $64,$00 ;  17: RGB 3,1,0
        DEFB $64,$00 ;  18: RGB 3,1,0
        DEFB $64,$00 ;  19: RGB 3,1,0
        DEFB $64,$00 ;  20: RGB 3,1,0
        DEFB $44,$01 ;  21: RGB 2,1,1
        DEFB $44,$01 ;  22: RGB 2,1,1
        DEFB $44,$01 ;  23: RGB 2,1,1
        DEFB $44,$01 ;  24: RGB 2,1,1
        DEFB $44,$01 ;  25: RGB 2,1,1
        DEFB $64,$01 ;  26: RGB 3,1,1
        DEFB $68,$01 ;  27: RGB 3,2,1
        DEFB $68,$01 ;  28: RGB 3,2,1
        DEFB $69,$00 ;  29: RGB 3,2,2
        DEFB $69,$00 ;  30: RGB 3,2,2
        DEFB $8D,$00 ;  31: RGB 4,3,2
        ; light level 1 (x0.78 0.80 0.86)
        DEFB $21,$01 ;  32: RGB 1,0,3  (sea)
        DEFB $46,$00 ;  33: RGB 2,1,4  (lake)
        DEFB $6A,$01 ;  34: RGB 3,2,5  (river)
        DEFB $D6,$01 ;  35: RGB 6,5,5  (spume white)
        DEFB $28,$00 ;  36: RGB 1,2,0
        DEFB $28,$00 ;  37: RGB 1,2,0
        DEFB $28,$00 ;  38: RGB 1,2,0
        DEFB $28,$00 ;  39: RGB 1,2,0
        DEFB $28,$00 ;  40: RGB 1,2,0
        DEFB $28,$00 ;  41: RGB 1,2,0
        DEFB $28,$00 ;  42: RGB 1,2,0
        DEFB $48,$00 ;  43: RGB 2,2,0
        DEFB $48,$00 ;  44: RGB 2,2,0
        DEFB $48,$00 ;  45: RGB 2,2,0
        DEFB $48,$00 ;  46: RGB 2,2,0
        DEFB $48,$00 ;  47: RGB 2,2,0
        DEFB $48,$00 ;  48: RGB 2,2,0
        DEFB $68,$00 ;  49: RGB 3,2,0
        DEFB $68,$00 ;  50: RGB 3,2,0
        DEFB $68,$00 ;  51: RGB 3,2,0
        DEFB $68,$00 ;  52: RGB 3,2,0
        DEFB $48,$01 ;  53: RGB 2,2,1
        DEFB $48,$01 ;  54: RGB 2,2,1
        DEFB $48,$01 ;  55: RGB 2,2,1
        DEFB $48,$01 ;  56: RGB 2,2,1
        DEFB $48,$01 ;  57: RGB 2,2,1
        DEFB $68,$01 ;  58: RGB 3,2,1
        DEFB $69,$00 ;  59: RGB 3,2,2
        DEFB $69,$00 ;  60: RGB 3,2,2
        DEFB $69,$01 ;  61: RGB 3,2,3
        DEFB $69,$01 ;  62: RGB 3,2,3
        DEFB $8D,$01 ;  63: RGB 4,3,3
        ; light level 2 (flat ground: the plain ramp)
        DEFB $21,$01 ;  64: RGB 1,0,3  (sea)
        DEFB $46,$00 ;  65: RGB 2,1,4  (lake)
        DEFB $6A,$01 ;  66: RGB 3,2,5  (river)
        DEFB $25,$01 ;  67: RGB 1,1,3  (shore)
        DEFB $28,$00 ;  68: RGB 1,2,0
        DEFB $28,$00 ;  69: RGB 1,2,0
        DEFB $28,$00 ;  70: RGB 1,2,0
        DEFB $28,$00 ;  71: RGB 1,2,0
        DEFB $28,$00 ;  72: RGB 1,2,0
        DEFB $2C,$00 ;  73: RGB 1,3,0
        DEFB $2C,$00 ;  74: RGB 1,3,0
        DEFB $4C,$00 ;  75: RGB 2,3,0
        DEFB $4C,$00 ;  76: RGB 2,3,0
        DEFB $6C,$00 ;  77: RGB 3,3,0
        DEFB $6C,$00 ;  78: RGB 3,3,0
        DEFB $6C,$00 ;  79: RGB 3,3,0
        DEFB $6C,$00 ;  80: RGB 3,3,0
        DEFB $88,$00 ;  81: RGB 4,2,0
        DEFB $88,$00 ;  82: RGB 4,2,0
        DEFB $88,$00 ;  83: RGB 4,2,0
        DEFB $88,$00 ;  84: RGB 4,2,0
        DEFB $68,$01 ;  85: RGB 3,2,1
        DEFB $68,$01 ;  86: RGB 3,2,1
        DEFB $68,$01 ;  87: RGB 3,2,1
        DEFB $68,$01 ;  88: RGB 3,2,1
        DEFB $68,$01 ;  89: RGB 3,2,1
        DEFB $88,$01 ;  90: RGB 4,2,1
        DEFB $8D,$00 ;  91: RGB 4,3,2
        DEFB $8D,$00 ;  92: RGB 4,3,2
        DEFB $8D,$01 ;  93: RGB 4,3,3
        DEFB $8D,$01 ;  94: RGB 4,3,3
        DEFB $B1,$01 ;  95: RGB 5,4,3
        ; light level 3 (x1.18 1.16 1.10)
        DEFB $21,$01 ;  96: RGB 1,0,3  (sea)
        DEFB $46,$00 ;  97: RGB 2,1,4  (lake)
        DEFB $6A,$01 ;  98: RGB 3,2,5  (river)
        DEFB $8C,$01 ;  99: RGB 4,3,1  (shore)
        DEFB $28,$00 ; 100: RGB 1,2,0
        DEFB $28,$00 ; 101: RGB 1,2,0
        DEFB $28,$00 ; 102: RGB 1,2,0
        DEFB $28,$00 ; 103: RGB 1,2,0
        DEFB $28,$00 ; 104: RGB 1,2,0
        DEFB $2C,$00 ; 105: RGB 1,3,0
        DEFB $2C,$00 ; 106: RGB 1,3,0
        DEFB $4C,$00 ; 107: RGB 2,3,0
        DEFB $4C,$00 ; 108: RGB 2,3,0
        DEFB $8C,$00 ; 109: RGB 4,3,0
        DEFB $8C,$00 ; 110: RGB 4,3,0
        DEFB $8C,$00 ; 111: RGB 4,3,0
        DEFB $8C,$00 ; 112: RGB 4,3,0
        DEFB $A8,$00 ; 113: RGB 5,2,0
        DEFB $A8,$00 ; 114: RGB 5,2,0
        DEFB $A8,$00 ; 115: RGB 5,2,0
        DEFB $A8,$00 ; 116: RGB 5,2,0
        DEFB $88,$01 ; 117: RGB 4,2,1
        DEFB $88,$01 ; 118: RGB 4,2,1
        DEFB $88,$01 ; 119: RGB 4,2,1
        DEFB $88,$01 ; 120: RGB 4,2,1
        DEFB $88,$01 ; 121: RGB 4,2,1
        DEFB $A8,$01 ; 122: RGB 5,2,1
        DEFB $AD,$00 ; 123: RGB 5,3,2
        DEFB $AD,$00 ; 124: RGB 5,3,2
        DEFB $AD,$01 ; 125: RGB 5,3,3
        DEFB $AD,$01 ; 126: RGB 5,3,3
        DEFB $D5,$01 ; 127: RGB 6,5,3
        ; light level 4 (x1.38 1.32 1.20)
        DEFB $21,$01 ; 128: RGB 1,0,3  (sea)
        DEFB $46,$00 ; 129: RGB 2,1,4  (lake)
        DEFB $6A,$01 ; 130: RGB 3,2,5  (river)
        DEFB $8C,$01 ; 131: RGB 4,3,1  (shore)
        DEFB $2C,$00 ; 132: RGB 1,3,0
        DEFB $2C,$00 ; 133: RGB 1,3,0
        DEFB $2C,$00 ; 134: RGB 1,3,0
        DEFB $2C,$00 ; 135: RGB 1,3,0
        DEFB $2C,$00 ; 136: RGB 1,3,0
        DEFB $30,$00 ; 137: RGB 1,4,0
        DEFB $30,$00 ; 138: RGB 1,4,0
        DEFB $70,$00 ; 139: RGB 3,4,0
        DEFB $70,$00 ; 140: RGB 3,4,0
        DEFB $90,$00 ; 141: RGB 4,4,0
        DEFB $90,$00 ; 142: RGB 4,4,0
        DEFB $90,$00 ; 143: RGB 4,4,0
        DEFB $90,$00 ; 144: RGB 4,4,0
        DEFB $AC,$00 ; 145: RGB 5,3,0
        DEFB $AC,$00 ; 146: RGB 5,3,0
        DEFB $AC,$00 ; 147: RGB 5,3,0
        DEFB $AC,$00 ; 148: RGB 5,3,0
        DEFB $8C,$01 ; 149: RGB 4,3,1
        DEFB $8C,$01 ; 150: RGB 4,3,1
        DEFB $8C,$01 ; 151: RGB 4,3,1
        DEFB $8C,$01 ; 152: RGB 4,3,1
        DEFB $8C,$01 ; 153: RGB 4,3,1
        DEFB $AC,$01 ; 154: RGB 5,3,1
        DEFB $B1,$00 ; 155: RGB 5,4,2
        DEFB $B1,$00 ; 156: RGB 5,4,2
        DEFB $B2,$00 ; 157: RGB 5,4,4
        DEFB $B2,$00 ; 158: RGB 5,4,4
        DEFB $D6,$00 ; 159: RGB 6,5,4
        ; light level 5: flat light 50% of the way to the haze colour (RGB 7,5,2)
        DEFB $8D,$01 ;   0: RGB 4,3,3
        DEFB $AD,$01 ;   1: RGB 5,3,3
        DEFB $B2,$00 ;   2: RGB 5,4,4
        DEFB $D1,$00 ;   3: RGB 6,4,2
        DEFB $90,$01 ;   4: RGB 4,4,1
        DEFB $90,$01 ;   5: RGB 4,4,1
        DEFB $90,$01 ;   6: RGB 4,4,1
        DEFB $90,$01 ;   7: RGB 4,4,1
        DEFB $90,$01 ;   8: RGB 4,4,1
        DEFB $90,$01 ;   9: RGB 4,4,1
        DEFB $90,$01 ;  10: RGB 4,4,1
        DEFB $B0,$01 ;  11: RGB 5,4,1
        DEFB $B0,$01 ;  12: RGB 5,4,1
        DEFB $B0,$01 ;  13: RGB 5,4,1
        DEFB $B0,$01 ;  14: RGB 5,4,1
        DEFB $B0,$01 ;  15: RGB 5,4,1
        DEFB $B0,$01 ;  16: RGB 5,4,1
        DEFB $D0,$01 ;  17: RGB 6,4,1
        DEFB $D0,$01 ;  18: RGB 6,4,1
        DEFB $D0,$01 ;  19: RGB 6,4,1
        DEFB $D0,$01 ;  20: RGB 6,4,1
        DEFB $B1,$00 ;  21: RGB 5,4,2
        DEFB $B1,$00 ;  22: RGB 5,4,2
        DEFB $B1,$00 ;  23: RGB 5,4,2
        DEFB $B1,$00 ;  24: RGB 5,4,2
        DEFB $B1,$00 ;  25: RGB 5,4,2
        DEFB $D1,$00 ;  26: RGB 6,4,2
        DEFB $D1,$00 ;  27: RGB 6,4,2
        DEFB $D1,$00 ;  28: RGB 6,4,2
        DEFB $D1,$01 ;  29: RGB 6,4,3
        DEFB $D1,$01 ;  30: RGB 6,4,3
        DEFB $D5,$01 ;  31: RGB 6,5,3
        ; light level 6: flat light 85% of the way to the haze colour (RGB 7,5,2)
        DEFB $D1,$00 ;   0: RGB 6,4,2
        DEFB $D1,$00 ;   1: RGB 6,4,2
        DEFB $D5,$00 ;   2: RGB 6,5,2
        DEFB $F5,$00 ;   3: RGB 7,5,2
        DEFB $D5,$00 ;   4: RGB 6,5,2
        DEFB $D5,$00 ;   5: RGB 6,5,2
        DEFB $D5,$00 ;   6: RGB 6,5,2
        DEFB $D5,$00 ;   7: RGB 6,5,2
        DEFB $D5,$00 ;   8: RGB 6,5,2
        DEFB $D5,$00 ;   9: RGB 6,5,2
        DEFB $D5,$00 ;  10: RGB 6,5,2
        DEFB $D5,$00 ;  11: RGB 6,5,2
        DEFB $D5,$00 ;  12: RGB 6,5,2
        DEFB $D5,$00 ;  13: RGB 6,5,2
        DEFB $D5,$00 ;  14: RGB 6,5,2
        DEFB $D5,$00 ;  15: RGB 6,5,2
        DEFB $D5,$00 ;  16: RGB 6,5,2
        DEFB $F5,$00 ;  17: RGB 7,5,2
        DEFB $F5,$00 ;  18: RGB 7,5,2
        DEFB $F5,$00 ;  19: RGB 7,5,2
        DEFB $F5,$00 ;  20: RGB 7,5,2
        DEFB $D5,$00 ;  21: RGB 6,5,2
        DEFB $D5,$00 ;  22: RGB 6,5,2
        DEFB $D5,$00 ;  23: RGB 6,5,2
        DEFB $D5,$00 ;  24: RGB 6,5,2
        DEFB $D5,$00 ;  25: RGB 6,5,2
        DEFB $F5,$00 ;  26: RGB 7,5,2
        DEFB $F5,$00 ;  27: RGB 7,5,2
        DEFB $F5,$00 ;  28: RGB 7,5,2
        DEFB $F5,$00 ;  29: RGB 7,5,2
        DEFB $F5,$00 ;  30: RGB 7,5,2
        DEFB $F5,$00 ;  31: RGB 7,5,2

Palette_Terrain_Night:
        ; light level 0 (x0.55 0.58 0.70)
        DEFB $00,$01 ;   0: RGB 0,0,1  (sea)
        DEFB $01,$00 ;   1: RGB 0,0,2  (lake)
        DEFB $05,$01 ;   2: RGB 0,1,3  (river)
        DEFB $25,$01 ;   3: RGB 1,1,3  (spume blue)
        DEFB $04,$00 ;   4: RGB 0,1,0
        DEFB $04,$00 ;   5: RGB 0,1,0
        DEFB $04,$00 ;   6: RGB 0,1,0
        DEFB $04,$00 ;   7: RGB 0,1,0
        DEFB $04,$00 ;   8: RGB 0,1,0
        DEFB $04,$00 ;   9: RGB 0,1,0
        DEFB $04,$00 ;  10: RGB 0,1,0
        DEFB $04,$00 ;  11: RGB 0,1,0
        DEFB $04,$00 ;  12: RGB 0,1,0
        DEFB $24,$00 ;  13: RGB 1,1,0
        DEFB $24,$00 ;  14: RGB 1,1,0
        DEFB $24,$00 ;  15: RGB 1,1,0
        DEFB $24,$00 ;  16: RGB 1,1,0
        DEFB $24,$00 ;  17: RGB 1,1,0
        DEFB $24,$00 ;  18: RGB 1,1,0
        DEFB $24,$00 ;  19: RGB 1,1,0
        DEFB $24,$00 ;  20: RGB 1,1,0
        DEFB $24,$01 ;  21: RGB 1,1,1
        DEFB $24,$01 ;  22: RGB 1,1,1
        DEFB $24,$01 ;  23: RGB 1,1,1
        DEFB $24,$01 ;  24: RGB 1,1,1
        DEFB $24,$01 ;  25: RGB 1,1,1
        DEFB $24,$01 ;  26: RGB 1,1,1
        DEFB $24,$01 ;  27: RGB 1,1,1
        DEFB $24,$01 ;  28: RGB 1,1,1
        DEFB $25,$00 ;  29: RGB 1,1,2
        DEFB $25,$00 ;  30: RGB 1,1,2
        DEFB $25,$00 ;  31: RGB 1,1,2
        ; light level 1 (x0.78 0.80 0.86)
        DEFB $00,$01 ;  32: RGB 0,0,1  (sea)
        DEFB $01,$00 ;  33: RGB 0,0,2  (lake)
        DEFB $05,$01 ;  34: RGB 0,1,3  (river)
        DEFB $6E,$00 ;  35: RGB 3,3,4  (spume white)
        DEFB $04,$00 ;  36: RGB 0,1,0
        DEFB $04,$00 ;  37: RGB 0,1,0
        DEFB $04,$00 ;  38: RGB 0,1,0
        DEFB $04,$00 ;  39: RGB 0,1,0
        DEFB $04,$00 ;  40: RGB 0,1,0
        DEFB $04,$00 ;  41: RGB 0,1,0
        DEFB $04,$00 ;  42: RGB 0,1,0
        DEFB $04,$00 ;  43: RGB 0,1,0
        DEFB $04,$00 ;  44: RGB 0,1,0
        DEFB $24,$00 ;  45: RGB 1,1,0
        DEFB $24,$00 ;  46: RGB 1,1,0
        DEFB $24,$00 ;  47: RGB 1,1,0
        DEFB $24,$00 ;  48: RGB 1,1,0
        DEFB $24,$00 ;  49: RGB 1,1,0
        DEFB $24,$00 ;  50: RGB 1,1,0
        DEFB $24,$00 ;  51: RGB 1,1,0
        DEFB $24,$00 ;  52: RGB 1,1,0
        DEFB $24,$01 ;  53: RGB 1,1,1
        DEFB $24,$01 ;  54: RGB 1,1,1
        DEFB $24,$01 ;  55: RGB 1,1,1
        DEFB $24,$01 ;  56: RGB 1,1,1
        DEFB $24,$01 ;  57: RGB 1,1,1
        DEFB $24,$01 ;  58: RGB 1,1,1
        DEFB $25,$00 ;  59: RGB 1,1,2
        DEFB $25,$00 ;  60: RGB 1,1,2
        DEFB $25,$01 ;  61: RGB 1,1,3
        DEFB $25,$01 ;  62: RGB 1,1,3
        DEFB $29,$01 ;  63: RGB 1,2,3
        ; light level 2 (flat ground: the plain ramp)
        DEFB $00,$01 ;  64: RGB 0,0,1  (sea)
        DEFB $01,$00 ;  65: RGB 0,0,2  (lake)
        DEFB $05,$01 ;  66: RGB 0,1,3  (river)
        DEFB $00,$01 ;  67: RGB 0,0,1  (shore)
        DEFB $04,$00 ;  68: RGB 0,1,0
        DEFB $04,$00 ;  69: RGB 0,1,0
        DEFB $04,$00 ;  70: RGB 0,1,0
        DEFB $04,$00 ;  71: RGB 0,1,0
        DEFB $04,$00 ;  72: RGB 0,1,0
        DEFB $04,$00 ;  73: RGB 0,1,0
        DEFB $04,$00 ;  74: RGB 0,1,0
        DEFB $04,$00 ;  75: RGB 0,1,0
        DEFB $04,$00 ;  76: RGB 0,1,0
        DEFB $24,$00 ;  77: RGB 1,1,0
        DEFB $24,$00 ;  78: RGB 1,1,0
        DEFB $24,$00 ;  79: RGB 1,1,0
        DEFB $24,$00 ;  80: RGB 1,1,0
        DEFB $24,$00 ;  81: RGB 1,1,0
        DEFB $24,$00 ;  82: RGB 1,1,0
        DEFB $24,$00 ;  83: RGB 1,1,0
        DEFB $24,$00 ;  84: RGB 1,1,0
        DEFB $24,$01 ;  85: RGB 1,1,1
        DEFB $24,$01 ;  86: RGB 1,1,1
        DEFB $24,$01 ;  87: RGB 1,1,1
        DEFB $24,$01 ;  88: RGB 1,1,1
        DEFB $24,$01 ;  89: RGB 1,1,1
        DEFB $24,$01 ;  90: RGB 1,1,1
        DEFB $25,$00 ;  91: RGB 1,1,2
        DEFB $25,$00 ;  92: RGB 1,1,2
        DEFB $25,$01 ;  93: RGB 1,1,3
        DEFB $25,$01 ;  94: RGB 1,1,3
        DEFB $29,$01 ;  95: RGB 1,2,3
        ; light level 3 (x1.18 1.16 1.10)
        DEFB $00,$01 ;  96: RGB 0,0,1  (sea)
        DEFB $01,$00 ;  97: RGB 0,0,2  (lake)
        DEFB $05,$01 ;  98: RGB 0,1,3  (river)
        DEFB $24,$01 ;  99: RGB 1,1,1  (shore)
        DEFB $04,$00 ; 100: RGB 0,1,0
        DEFB $04,$00 ; 101: RGB 0,1,0
        DEFB $04,$00 ; 102: RGB 0,1,0
        DEFB $04,$00 ; 103: RGB 0,1,0
        DEFB $04,$00 ; 104: RGB 0,1,0
        DEFB $04,$00 ; 105: RGB 0,1,0
        DEFB $04,$00 ; 106: RGB 0,1,0
        DEFB $04,$00 ; 107: RGB 0,1,0
        DEFB $04,$00 ; 108: RGB 0,1,0
        DEFB $24,$00 ; 109: RGB 1,1,0
        DEFB $24,$00 ; 110: RGB 1,1,0
        DEFB $24,$00 ; 111: RGB 1,1,0
        DEFB $24,$00 ; 112: RGB 1,1,0
        DEFB $24,$00 ; 113: RGB 1,1,0
        DEFB $24,$00 ; 114: RGB 1,1,0
        DEFB $24,$00 ; 115: RGB 1,1,0
        DEFB $24,$00 ; 116: RGB 1,1,0
        DEFB $24,$01 ; 117: RGB 1,1,1
        DEFB $24,$01 ; 118: RGB 1,1,1
        DEFB $24,$01 ; 119: RGB 1,1,1
        DEFB $24,$01 ; 120: RGB 1,1,1
        DEFB $24,$01 ; 121: RGB 1,1,1
        DEFB $24,$01 ; 122: RGB 1,1,1
        DEFB $25,$00 ; 123: RGB 1,1,2
        DEFB $25,$00 ; 124: RGB 1,1,2
        DEFB $25,$01 ; 125: RGB 1,1,3
        DEFB $25,$01 ; 126: RGB 1,1,3
        DEFB $29,$01 ; 127: RGB 1,2,3
        ; light level 4 (x1.38 1.32 1.20)
        DEFB $00,$01 ; 128: RGB 0,0,1  (sea)
        DEFB $01,$00 ; 129: RGB 0,0,2  (lake)
        DEFB $05,$01 ; 130: RGB 0,1,3  (river)
        DEFB $24,$01 ; 131: RGB 1,1,1  (shore)
        DEFB $04,$00 ; 132: RGB 0,1,0
        DEFB $04,$00 ; 133: RGB 0,1,0
        DEFB $04,$00 ; 134: RGB 0,1,0
        DEFB $04,$00 ; 135: RGB 0,1,0
        DEFB $04,$00 ; 136: RGB 0,1,0
        DEFB $04,$00 ; 137: RGB 0,1,0
        DEFB $04,$00 ; 138: RGB 0,1,0
        DEFB $04,$00 ; 139: RGB 0,1,0
        DEFB $04,$00 ; 140: RGB 0,1,0
        DEFB $24,$00 ; 141: RGB 1,1,0
        DEFB $24,$00 ; 142: RGB 1,1,0
        DEFB $24,$00 ; 143: RGB 1,1,0
        DEFB $24,$00 ; 144: RGB 1,1,0
        DEFB $24,$00 ; 145: RGB 1,1,0
        DEFB $24,$00 ; 146: RGB 1,1,0
        DEFB $24,$00 ; 147: RGB 1,1,0
        DEFB $24,$00 ; 148: RGB 1,1,0
        DEFB $24,$01 ; 149: RGB 1,1,1
        DEFB $24,$01 ; 150: RGB 1,1,1
        DEFB $24,$01 ; 151: RGB 1,1,1
        DEFB $24,$01 ; 152: RGB 1,1,1
        DEFB $24,$01 ; 153: RGB 1,1,1
        DEFB $24,$01 ; 154: RGB 1,1,1
        DEFB $25,$00 ; 155: RGB 1,1,2
        DEFB $25,$00 ; 156: RGB 1,1,2
        DEFB $26,$00 ; 157: RGB 1,1,4
        DEFB $26,$00 ; 158: RGB 1,1,4
        DEFB $2E,$00 ; 159: RGB 1,3,4
        ; light level 5: flat light 50% of the way to the haze colour (black night: RGB 0,0,0)
        DEFB $00,$01 ;   0: RGB 0,0,1
        DEFB $00,$01 ;   1: RGB 0,0,1
        DEFB $05,$00 ;   2: RGB 0,1,2
        DEFB $24,$01 ;   3: RGB 1,1,1
        DEFB $04,$00 ;   4: RGB 0,1,0
        DEFB $04,$00 ;   5: RGB 0,1,0
        DEFB $04,$00 ;   6: RGB 0,1,0
        DEFB $04,$00 ;   7: RGB 0,1,0
        DEFB $04,$00 ;   8: RGB 0,1,0
        DEFB $04,$00 ;   9: RGB 0,1,0
        DEFB $04,$00 ;  10: RGB 0,1,0
        DEFB $04,$00 ;  11: RGB 0,1,0
        DEFB $04,$00 ;  12: RGB 0,1,0
        DEFB $24,$00 ;  13: RGB 1,1,0
        DEFB $24,$00 ;  14: RGB 1,1,0
        DEFB $24,$00 ;  15: RGB 1,1,0
        DEFB $24,$00 ;  16: RGB 1,1,0
        DEFB $24,$00 ;  17: RGB 1,1,0
        DEFB $24,$00 ;  18: RGB 1,1,0
        DEFB $24,$00 ;  19: RGB 1,1,0
        DEFB $24,$00 ;  20: RGB 1,1,0
        DEFB $24,$01 ;  21: RGB 1,1,1
        DEFB $24,$01 ;  22: RGB 1,1,1
        DEFB $24,$01 ;  23: RGB 1,1,1
        DEFB $24,$01 ;  24: RGB 1,1,1
        DEFB $24,$01 ;  25: RGB 1,1,1
        DEFB $24,$01 ;  26: RGB 1,1,1
        DEFB $24,$01 ;  27: RGB 1,1,1
        DEFB $24,$01 ;  28: RGB 1,1,1
        DEFB $25,$00 ;  29: RGB 1,1,2
        DEFB $25,$00 ;  30: RGB 1,1,2
        DEFB $25,$00 ;  31: RGB 1,1,2
        ; light level 6: flat light 85% of the way to the haze colour (black night: RGB 0,0,0)
        DEFB $00,$00 ;   0: RGB 0,0,0
        DEFB $00,$00 ;   1: RGB 0,0,0
        DEFB $00,$00 ;   2: RGB 0,0,0
        DEFB $00,$00 ;   3: RGB 0,0,0
        DEFB $00,$00 ;   4: RGB 0,0,0
        DEFB $00,$00 ;   5: RGB 0,0,0
        DEFB $00,$00 ;   6: RGB 0,0,0
        DEFB $00,$00 ;   7: RGB 0,0,0
        DEFB $00,$00 ;   8: RGB 0,0,0
        DEFB $00,$00 ;   9: RGB 0,0,0
        DEFB $00,$00 ;  10: RGB 0,0,0
        DEFB $00,$00 ;  11: RGB 0,0,0
        DEFB $00,$00 ;  12: RGB 0,0,0
        DEFB $00,$00 ;  13: RGB 0,0,0
        DEFB $00,$00 ;  14: RGB 0,0,0
        DEFB $00,$00 ;  15: RGB 0,0,0
        DEFB $00,$00 ;  16: RGB 0,0,0
        DEFB $00,$00 ;  17: RGB 0,0,0
        DEFB $00,$00 ;  18: RGB 0,0,0
        DEFB $00,$00 ;  19: RGB 0,0,0
        DEFB $00,$00 ;  20: RGB 0,0,0
        DEFB $00,$00 ;  21: RGB 0,0,0
        DEFB $00,$00 ;  22: RGB 0,0,0
        DEFB $00,$00 ;  23: RGB 0,0,0
        DEFB $00,$00 ;  24: RGB 0,0,0
        DEFB $00,$00 ;  25: RGB 0,0,0
        DEFB $00,$00 ;  26: RGB 0,0,0
        DEFB $00,$00 ;  27: RGB 0,0,0
        DEFB $00,$00 ;  28: RGB 0,0,0
        DEFB $00,$00 ;  29: RGB 0,0,0
        DEFB $00,$00 ;  30: RGB 0,0,0
        DEFB $00,$00 ;  31: RGB 0,0,0

; ---- cold dusk: made from the warm dusk tables by patch_dusk_v1.py ----
Palette_Sky_DuskCold:
        DEFB $25,$00
        DEFB $25,$00
        DEFB $49,$01
        DEFB $49,$01
        DEFB $6E,$00
        DEFB $6E,$00
        DEFB $92,$01
        DEFB $92,$01
        DEFB $B7,$00
        DEFB $B7,$00
Palette_Terrain_DuskCold:
        DEFB $25,$00
        DEFB $49,$01
        DEFB $6E,$00
        DEFB $6E,$00
        DEFB $24,$01
        DEFB $24,$01
        DEFB $24,$01
        DEFB $24,$01
        DEFB $24,$01
        DEFB $28,$01
        DEFB $28,$01
        DEFB $28,$01
        DEFB $28,$01
        DEFB $48,$01
        DEFB $48,$01
        DEFB $48,$01
        DEFB $48,$01
        DEFB $44,$01
        DEFB $44,$01
        DEFB $44,$01
        DEFB $44,$01
        DEFB $25,$00
        DEFB $25,$00
        DEFB $25,$00
        DEFB $25,$00
        DEFB $25,$00
        DEFB $45,$00
        DEFB $49,$00
        DEFB $49,$00
        DEFB $49,$01
        DEFB $49,$01
        DEFB $6D,$01
        DEFB $25,$00
        DEFB $49,$01
        DEFB $6E,$00
        DEFB $B7,$00
        DEFB $28,$01
        DEFB $28,$01
        DEFB $28,$01
        DEFB $28,$01
        DEFB $28,$01
        DEFB $28,$01
        DEFB $28,$01
        DEFB $48,$01
        DEFB $48,$01
        DEFB $48,$01
        DEFB $48,$01
        DEFB $48,$01
        DEFB $48,$01
        DEFB $49,$00
        DEFB $49,$00
        DEFB $49,$00
        DEFB $49,$00
        DEFB $49,$00
        DEFB $49,$00
        DEFB $49,$00
        DEFB $49,$00
        DEFB $49,$00
        DEFB $49,$00
        DEFB $49,$01
        DEFB $49,$01
        DEFB $49,$01
        DEFB $49,$01
        DEFB $6E,$00
        DEFB $25,$00
        DEFB $49,$01
        DEFB $6E,$00
        DEFB $25,$00
        DEFB $28,$01
        DEFB $28,$01
        DEFB $28,$01
        DEFB $28,$01
        DEFB $28,$01
        DEFB $29,$00
        DEFB $29,$00
        DEFB $4D,$00
        DEFB $4D,$00
        DEFB $6D,$00
        DEFB $6D,$00
        DEFB $6D,$00
        DEFB $6D,$00
        DEFB $69,$00
        DEFB $69,$00
        DEFB $69,$00
        DEFB $69,$00
        DEFB $49,$00
        DEFB $49,$00
        DEFB $49,$00
        DEFB $49,$00
        DEFB $49,$00
        DEFB $69,$00
        DEFB $6D,$01
        DEFB $6D,$01
        DEFB $6E,$00
        DEFB $6E,$00
        DEFB $92,$00
        DEFB $25,$00
        DEFB $49,$01
        DEFB $6E,$00
        DEFB $6D,$01
        DEFB $28,$01
        DEFB $28,$01
        DEFB $28,$01
        DEFB $28,$01
        DEFB $28,$01
        DEFB $29,$00
        DEFB $29,$00
        DEFB $4D,$00
        DEFB $4D,$00
        DEFB $6D,$00
        DEFB $6D,$00
        DEFB $6D,$00
        DEFB $6D,$00
        DEFB $69,$00
        DEFB $69,$00
        DEFB $69,$00
        DEFB $69,$00
        DEFB $69,$00
        DEFB $69,$00
        DEFB $69,$00
        DEFB $69,$00
        DEFB $69,$00
        DEFB $69,$00
        DEFB $8D,$01
        DEFB $8D,$01
        DEFB $8E,$00
        DEFB $8E,$00
        DEFB $B6,$01
        DEFB $25,$00
        DEFB $49,$01
        DEFB $6E,$00
        DEFB $6D,$01
        DEFB $29,$00
        DEFB $29,$00
        DEFB $29,$00
        DEFB $29,$00
        DEFB $29,$00
        DEFB $4D,$00
        DEFB $4D,$00
        DEFB $6D,$00
        DEFB $6D,$00
        DEFB $71,$00
        DEFB $71,$00
        DEFB $71,$00
        DEFB $71,$00
        DEFB $8D,$00
        DEFB $8D,$00
        DEFB $8D,$00
        DEFB $8D,$00
        DEFB $6D,$01
        DEFB $6D,$01
        DEFB $6D,$01
        DEFB $6D,$01
        DEFB $6D,$01
        DEFB $8D,$01
        DEFB $92,$00
        DEFB $92,$00
        DEFB $92,$01
        DEFB $92,$01
        DEFB $B6,$01
        DEFB $25,$00
        DEFB $49,$01
        DEFB $6E,$00
        DEFB $B2,$00
        DEFB $71,$01
        DEFB $71,$01
        DEFB $71,$01
        DEFB $71,$01
        DEFB $71,$01
        DEFB $71,$01
        DEFB $71,$01
        DEFB $91,$01
        DEFB $91,$01
        DEFB $91,$01
        DEFB $91,$01
        DEFB $91,$01
        DEFB $91,$01
        DEFB $B1,$01
        DEFB $B1,$01
        DEFB $B1,$01
        DEFB $B1,$01
        DEFB $92,$00
        DEFB $92,$00
        DEFB $92,$00
        DEFB $92,$00
        DEFB $92,$00
        DEFB $B2,$00
        DEFB $B2,$00
        DEFB $B2,$00
        DEFB $B2,$00
        DEFB $B2,$00
        DEFB $B6,$01
        DEFB $25,$00
        DEFB $49,$01
        DEFB $6E,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
        DEFB $B6,$00
