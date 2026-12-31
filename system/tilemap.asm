; tilemap.asm - 40 x 32 tilemap text above Layer 2. Text mode (1 bit per pixel), no attribute bytes: the tile number
; is the ASCII code and the font at TILE_FONT is the tile data. Only rows 3..18 (y 24..151) are shown; the bytes of
; rows 0..2 lie in the glue code and are clipped away. Palette: 0 = transparent, 1 = white.
;
; Text at Y >= TEXT_TILE_Y goes here instead of into Layer 2 (Font_PrintChar calls Tilemap_PutChar). The lines are
; 10 pixels apart in the callers (24, 34 .. 144); line k is shown in tile row 3 + k. A frame's text is built in
; Tilemap_Shadow and copied to the map after the flip, so it does not flicker and short lines leave nothing behind.

TILE_MAP_BASE           EQU TILE_MAP_START - TEXT_MAP_ROW * 40  ; row 0
TILE_DEF_BASE           EQU TILE_FONT - 32 * 8                  ; tile 0
TEXT_TILE_Y             EQU 24                                  ; Y of the first text line
TEXT_TILE_PITCH         EQU 10                                  ; Y step between the callers' lines
        IF DEBUG_TEXT
TEXT_TILE_ROWS          EQU 13                                  ; rows built each frame
TEXT_MAP_ROW            EQU 3                                   ; tile row at TILE_MAP_START
TEXT_CLEAR_ROWS         EQU 16
TEXT_CLIP_TOP           EQU 24
TEXT_CLIP_BOTTOM        EQU 151
        ELSE                                                    ; the bottom border
TEXT_TILE_ROWS          EQU 5
TEXT_MAP_ROW            EQU 27
TEXT_CLEAR_ROWS         EQU 5
TEXT_CLIP_TOP           EQU 216
TEXT_CLIP_BOTTOM        EQU 255
        ENDIF

        ASSERT (TILE_MAP_BASE & $FF) == 0 && (TILE_DEF_BASE & $FF) == 0, "tilemap bases must be on 256 byte boundaries"

; Call once, after Renderer_Init. Clobbers AF, BC, DE, HL.
Tilemap_Init:
        LD      HL,TILE_MAP_START               ; rows 3..18 all spaces
        LD      DE,TILE_MAP_START + 1
        LD      BC,TEXT_CLEAR_ROWS * 40 - 1
        LD      (HL),32
        LDIR

        LD      A,$43
        CALL    Tilemap_ReadReg
        LD      E,A                             ; E = palette control as it was
        AND     %10001111
        OR      %00110000                       ; write to the first tilemap palette
        NEXTREG $43,A
        NEXTREG $40,0
        NEXTREG $41,$E3                         ; 0: the global transparency colour
        NEXTREG $41,$FF                         ; 1: white
        LD      A,E
        NEXTREG $43,A

        NEXTREG $6C,0                           ; default attribute: palette offset 0
        NEXTREG $6E,(TILE_MAP_BASE - $4000) >> 8
        NEXTREG $6F,(TILE_DEF_BASE - $4000) >> 8
        NEXTREG $2F,0                           ; no scroll
        NEXTREG $30,0
        NEXTREG $31,0
        NEXTREG $1C,%00001000                   ; reset the tilemap clip index
        NEXTREG $1B,0                           ; x 0..319 (in 2 pixel units)
        NEXTREG $1B,159
        NEXTREG $1B,TEXT_CLIP_TOP
        NEXTREG $1B,TEXT_CLIP_BOTTOM
        NEXTREG $6B,%10101001                   ; on, 40 x 32, no attributes, text mode, above the ULA

        LD      A,$68                           ; ULA output off (bank 5 holds code and the tilemap)
        CALL    Tilemap_ReadReg
        OR      %10000000
        NEXTREG $68,A

        LD      A,$15                           ; layer order: sprites, ULA + tilemap, Layer 2
        CALL    Tilemap_ReadReg
        AND     %11100011
        OR      %00010000
        NEXTREG $15,A
        RET

; In: A = register. Out: A = its value. Clobbers BC.
Tilemap_ReadReg:
        LD      BC,$243B
        OUT     (C),A
        INC     B
        IN      A,(C)
        RET

; Start a frame's text: all spaces. Clobbers BC, DE, HL.
Tilemap_TextBegin:
        LD      HL,Tilemap_Shadow
        LD      DE,Tilemap_Shadow + 1
        LD      BC,TEXT_TILE_ROWS * 40 - 1
        LD      (HL),32
        LDIR
        RET

; Show the frame's text. Clobbers BC, DE, HL.
Tilemap_TextShow:
        LD      HL,Tilemap_Shadow
        LD      DE,TILE_MAP_START
        LD      BC,TEXT_TILE_ROWS * 40
        LDIR
        RET

; In: A = ASCII 32..127, position from Font_X (0..312) and Font_Y (>= TEXT_TILE_Y). Clobbers AF, BC, DE, HL.
Tilemap_PutChar:
        LD      C,A                             ; C = the character
        LD      A,(Font_Y)
        SUB     TEXT_TILE_Y
        LD      B,0                             ; B = line number
.line:  SUB     TEXT_TILE_PITCH
        JR      C,.got
        INC     B
        JR      .line
.got:   LD      A,B
        IF DEBUG_TEXT
        CP      TEXT_TILE_ROWS
        RET     NC
        ADD     A,A
        ADD     A,A
        ADD     A,A
        LD      L,A
        LD      H,0                             ; HL = line * 8
        LD      E,L
        LD      D,H
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,DE                           ; line * 40
        ELSE
        CP      13
        RET     NC
        LD      HL,Tilemap_Slots
        ADD     HL,A
        LD      A,(HL)                          ; where this line starts in the shadow
        CP      $FF
        RET     Z                               ; no room for it in the border
        LD      L,A
        LD      H,0
        ENDIF
        LD      DE,(Font_X)
        SRL     D
        RR      E
        SRL     D
        RR      E
        SRL     D
        RR      E                               ; column = X / 8
        ADD     HL,DE
        LD      DE,Tilemap_Shadow
        ADD     HL,DE
        LD      (HL),C
        RET

        IF DEBUG_TEXT
        ELSE
; The callers' lines 0..12 (Y 24, 34 .. 144) -> row * 40 + column in the five bottom rows.
Tilemap_Slots:
        DEFB    18,  $FF, $FF, 58               ; height, -, -, jump place
        DEFB    $FF, $FF, 1,   41               ; -, -, time, date
        DEFB    $FF, 80,  120, 160              ; -, three lines of frame stats
        DEFB    $FF
        ENDIF

Tilemap_Shadow:
        DEFS    TEXT_TILE_ROWS * 40,32
