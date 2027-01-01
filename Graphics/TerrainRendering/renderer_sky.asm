; ============================================================
; ZX Spectrum Next - Sky backdrop renderer
; File: renderer_sky.asm
;
; PURPOSE
;   Fill the top of the BACK 320 x 256 Layer 2 buffer (rows 0 ..
;   SKY_BAND_COUNT * SKY_BAND_ROWS - 1, which reaches below the horizon
;   row; the terrain covers the excess) with the palette indices
;   $F0-$F9. RGB values are owned by Graphics/Palette/lighting.asm
;   and palette_data.asm; this routine does not load palettes.
;
; DEPENDENCIES
;   renderer_wireframe.asm (RENDER3D_HORIZON_Y, RENDER3D_BANKS,
;                          Renderer3D_MapBank, Renderer3D_UnmapLayer2)
;   Renderer_Init and Renderer_Clear must have run.
;
; Memory is organised by column (see renderer.asm), so a column
; of the sky is a run of consecutive bytes: each column is filled
; downwards from the lowest band with PUSH, the stack pointer as the fill
; pointer (two bytes per PUSH). Interrupts are off throughout.
;
; Palette bands: 10 indices, 14 rows each (top index $F0).
; ============================================================

SKY_FIRST_INDEX         EQU $F0
SKY_BAND_COUNT          EQU 10
SKY_BAND_ROWS           EQU 14                  ; even: two rows per PUSH
SKY_ROWS                EQU SKY_BAND_COUNT * SKY_BAND_ROWS

        ASSERT SKY_ROWS >= RENDER3D_HORIZON_Y, "Sky bands do not reach the horizon"
        ASSERT SKY_ROWS <= 256, "Sky is taller than the screen"
        ASSERT (SKY_BAND_ROWS & 1) == 0, "SKY_BAND_ROWS must be even"
        ASSERT SKY_FIRST_INDEX + SKY_BAND_COUNT <= $100, "Sky palette indices overflow"


Renderer3D_DrawSky:

        LD      (Renderer3D_Sky_SavedSP),SP

        ; The sky follows the horizon. Pitch_Offset (signed rows, a multiple of 4: stats.asm) moves the horizon to row
        ; 133 + offset, and the gradient moves down with it, so the colour at the horizon is always the haze colour.
        ; The bottom row drawn is SKY_ROWS + offset. Above the top band the sky keeps the top colour (offset > 0); with
        ; offset < 0 the top bands are cut off. Per column: Sky_Full whole bands, then Sky_Part words (two rows each)
        ; of the next band's colour, then Sky_Top words of the top colour. At offset 0 this is the old fill exactly.
        LD      A,(Pitch_Offset)
        LD      C,A
        ADD     A,SKY_ROWS
        LD      (Renderer3D_Sky_Bottom),A       ; the row just beyond the sky (100..180)
        LD      A,C
        BIT     7,A
        JR      NZ,Renderer3D_Sky_Down
        SRL     A                               ; offset / 2 words above the top band
        LD      (Renderer3D_Sky_Top),A
        XOR     A
        LD      (Renderer3D_Sky_Part),A
        LD      A,SKY_BAND_COUNT
        LD      (Renderer3D_Sky_Full),A
        JR      Renderer3D_Sky_Ready

Renderer3D_Sky_Down:

        XOR     A
        LD      (Renderer3D_Sky_Top),A
        LD      A,C
        SRA     A                               ; offset / 2 (negative)
        ADD     A,SKY_ROWS / 2                  ; words to draw: SKY_ROWS / 2 + offset / 2
        LD      B,0
Renderer3D_Sky_Div:
        CP      SKY_BAND_ROWS / 2
        JR      C,Renderer3D_Sky_DivDone
        SUB     SKY_BAND_ROWS / 2
        INC     B
        JR      Renderer3D_Sky_Div
Renderer3D_Sky_DivDone:
        LD      (Renderer3D_Sky_Part),A         ; words left over: part of the next band
        LD      A,B
        LD      (Renderer3D_Sky_Full),A         ; whole bands

Renderer3D_Sky_Ready:

        XOR     A
        LD      (Renderer3D_Sky_Bank),A

Renderer3D_Sky_BankLoop:

        ; Map this bank with the real stack in place (Renderer3D_MapBank calls).
        LD      SP,(Renderer3D_Sky_SavedSP)
        LD      A,(Renderer3D_Sky_Bank)
        LD      E,A
        CALL    Renderer3D_MapBank

        LD      D,0                             ; D = column within the bank

Renderer3D_Sky_Column:

        ; SP just beyond the sky rows of this column: column * 256 + the bottom row.
        LD      A,(Renderer3D_Sky_Bottom)
        LD      L,A
        LD      H,D
        LD      SP,HL

        LD      E,SKY_FIRST_INDEX + SKY_BAND_COUNT - 1  ; lowest band first
        LD      A,(Renderer3D_Sky_Full)
        OR      A
        JR      Z,Renderer3D_Sky_NoBands
        LD      C,A

Renderer3D_Sky_Band:

        LD      H,E
        LD      L,E
        DUP     SKY_BAND_ROWS / 2
        PUSH    HL
        EDUP
        DEC     E
        DEC     C
        JR      NZ,Renderer3D_Sky_Band

Renderer3D_Sky_NoBands:

        LD      A,(Renderer3D_Sky_Part)
        OR      A
        JR      Z,Renderer3D_Sky_NoPart
        LD      B,A
        LD      H,E
        LD      L,E
Renderer3D_Sky_PartLoop:
        PUSH    HL
        DJNZ    Renderer3D_Sky_PartLoop

Renderer3D_Sky_NoPart:

        LD      A,(Renderer3D_Sky_Top)
        OR      A
        JR      Z,Renderer3D_Sky_NoTop
        LD      B,A
        LD      H,SKY_FIRST_INDEX
        LD      L,H
Renderer3D_Sky_TopLoop:
        PUSH    HL
        DJNZ    Renderer3D_Sky_TopLoop

Renderer3D_Sky_NoTop:

        INC     D
        LD      A,D
        CP      64
        JR      NZ,Renderer3D_Sky_Column

        LD      A,(Renderer3D_Sky_Bank)
        INC     A
        LD      (Renderer3D_Sky_Bank),A
        CP      RENDER3D_BANKS
        JR      NZ,Renderer3D_Sky_BankLoop

        LD      SP,(Renderer3D_Sky_SavedSP)
        CALL    Renderer3D_UnmapLayer2
        XOR     A
        RET

; Fair weather: copies the 256 x 32 cloud tile over the sky in the visible banks, turned with the heading
; (4 pixels to an angle unit). The tile is stored by column, like Layer 2. LDIX leaves the gaps alone.
CLOUD_TOP               EQU 42                  ; screen row at level pitch
CLOUD_FAR_TOP           EQU 76                  ; the distant strip: rows 76..107
CLOUD_STORM_TOP         EQU 10                  ; the storm sky: rows 10..105
CLOUD_HIGH_TOP          EQU 10                  ; the large clouds overhead: rows 10..41
        ASSERT CLOUD_HIGH_TOP + 32 > 40, "at the largest downward pitch (40) some of the strip must stay on screen"
        ASSERT MESH_VIEW_BANKS == 4, "the tile is one view (256 columns) wide"

Cloud_Paint:
        LD      A,(Cloud_Fair)
        OR      A
        JR      Z,.over
        LD      A,PAGE_FAR                      ; the distant strip first, the near puffs over it
        LD      L,CLOUD_FAR_TOP
        CALL    Cloud_Strip
        LD      A,PAGE_HIGH
        LD      L,CLOUD_HIGH_TOP
        CALL    Cloud_Strip
        LD      A,PAGE_CLOUD
        LD      L,CLOUD_TOP
        JR      Cloud_Strip
.over:  LD      A,(Cloud_On)
        CP      5
        JR      NZ,.flat
        LD      A,PAGE_STORM_FAR
        LD      L,CLOUD_STORM_TOP + 64
        CALL    Cloud_Strip
        LD      A,PAGE_STORM_MID
        LD      L,CLOUD_STORM_TOP + 32
        CALL    Cloud_Strip
        LD      A,PAGE_STORM_TOP
        LD      L,CLOUD_STORM_TOP
        JR      Cloud_Strip
.flat:  CP      3                               ; overcast has texture; drizzle is plain
        RET     NZ
        LD      A,PAGE_OVER
        LD      L,CLOUD_TOP
; In: A = tile page, L = screen row of its top at level pitch.
Cloud_Strip:
        LD      (Cloud_Page),A
        LD      BC,$243B
        LD      A,$56
        OUT     (C),A
        INC     B
        IN      A,(C)
        LD      (Cloud_Slot),A                  ; put back afterwards
        LD      A,(Cloud_Page)
        NEXTREG $56,A
        LD      A,(Pitch_Offset)
        ADD     A,L
        LD      C,0                             ; C = rows cut off by the top of the screen
        JP      P,.on
        NEG
        LD      C,A
        XOR     A
.on:    LD      (Cloud_Row),A
        LD      A,C
        LD      (Cloud_Skip),A
        ADD     A,A                             ; an LDIX is two bytes
        LD      HL,.copy
        ADD     HL,A
        LD      (.into + 1),HL                  ; copy that many rows fewer
        LD      A,(Renderer3D_Camera_Angle)
        ADD     A,A
        ADD     A,A
        LD      (Cloud_Col),A                   ; tile column at the left edge
        XOR     A
        LD      (Cloud_Bank),A
.bank:  LD      A,(Cloud_Bank)
        LD      E,A
        CALL    Renderer3D_MapBank
        LD      D,0                             ; D = column within the bank
.column:
        LD      HL,Cloud_Col
        LD      A,(HL)
        INC     (HL)                            ; wraps at 256
        LD      L,A
        LD      H,0
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL                           ; x32
        LD      A,H
        OR      $C0
        LD      H,A
        LD      A,(Cloud_Skip)
        OR      L                               ; (L is a multiple of 32)
        LD      L,A
        LD      A,(Cloud_Row)
        LD      E,A
        LD      BC,32
        XOR     A                               ; the value LDIX skips
.into:  JP      .copy                           ; (patched above)
.copy:
        DUP     32
        LDIX
        EDUP
        INC     D
        LD      A,D
        CP      64
        JR      NZ,.column
        LD      HL,Cloud_Bank
        INC     (HL)
        LD      A,(HL)
        CP      MESH_VIEW_BANKS
        JP      NZ,.bank
        LD      A,(Cloud_Slot)
        NEXTREG $56,A
        JP      Renderer3D_UnmapLayer2

Cloud_Fair:     DEFB    0                       ; 1 = fair weather (set by the game page)
Cloud_Slot:     DEFB    0
Cloud_Page:     DEFB    0
Cloud_Skip:     DEFB    0
Cloud_Row:      DEFB    0
Cloud_Col:      DEFB    0
Cloud_Bank:     DEFB    0

Renderer3D_Sky_Bottom:
        DEFB    0
Renderer3D_Sky_Full:
        DEFB    0
Renderer3D_Sky_Part:
        DEFB    0
Renderer3D_Sky_Top:
        DEFB    0
Renderer3D_Sky_Bank:
        DEFB    0
Renderer3D_Sky_SavedSP:
        DEFW    0
