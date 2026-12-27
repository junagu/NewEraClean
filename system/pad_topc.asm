; Data moved out of development.asm to fill alignment padding (patch_pad). If this and what is
; before it outgrow the gap, the aligned block moves up a whole page: check the padding DISPLAY.

; Offset from the view centre, in pixels, of a direction 0..48 angle
; units away: 64 x tan(units x 360 / 256 degrees). (Beyond 48 units, 68
; degrees, a direction is outside the 320 pixel view.)
Development_Compass_Offsets:
        DEFB    0,3,6,9,13,16,19,22,25
        DEFB    29,32,35,39,42,46,49,53,57
        DEFB    61,64,68,73,77,81,86,90,95
        DEFB    100,105,110,116,122,128,134,141,148
        DEFB    156

; Names of the eight points, 3 bytes each, in bearing order (N = 0).
Development_Compass_Names:
        DEFB    "N",0,0
        DEFB    "NE",0
        DEFB    "E",0,0
        DEFB    "SE",0
        DEFB    "S",0,0
        DEFB    "SW",0
        DEFB    "W",0,0
        DEFB    "NW",0

Development_Compass_Index:
        DEFB    0

