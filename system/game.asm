; ============================================================
; Game logic page: PAGE_GAME (45), mapped at slot 1 ($2000-$3FFF).
; Reached only through Game_Check / Game_Frame in development.asm.
; Code here must not map slot 1 (it would page itself out), so it
; cannot call anything that does (mini map, palette data, Pi bridge).
; ============================================================

GAME_SIGNATURE          EQU     $A5

; out: A = GAME_SIGNATURE. Proves the page was loaded and can be called.
Game_Signature:
        LD      A,GAME_SIGNATURE
        RET

; Once per drawn frame. For now it only counts frames.
Game_Update:
        LD      HL,(Game_FrameCount)
        INC     HL
        LD      (Game_FrameCount),HL
        RET

Game_FrameCount:
        DEFW    0

; ------------------------------------------------------------
; Rain: key I (half-row $DFFE, bit 2) turns it on and off, once per press.
; ------------------------------------------------------------
RAIN_COLOUR             EQU     $B7             ; pale blue (RRRGGGBB)
RAIN_CLEAR              EQU     $E3             ; sprite transparent colour

Game_Keys:
        LD      BC,$DFFE
        IN      A,(C)
        CPL
        AND     %00000100
        LD      HL,Game_KeyPrev
        CP      (HL)
        RET     Z                               ; no change
        LD      (HL),A
        OR      A
        RET     Z                               ; released
        LD      A,(Rain_On)
        OR      A
        JR      NZ,Rain_Stop
        ; fall through

Rain_Start:
        LD      BC,$303B
        LD      A,RAIN_SPRITE
        OUT     (C),A                           ; selects pattern RAIN_SPRITE
        LD      BC,$005B
        LD      D,0                             ; D = pixel 0..255, row in the top nibble
.pixel: LD      E,RAIN_CLEAR
        LD      A,D
        CP      10 * 16                         ; a streak in rows 0..9
        JR      NC,.put
        AND     15
        CP      7                               ; column 7
        JR      NZ,.put
        BIT     4,D                             ; dotted: every other row
        JR      NZ,.put
        LD      E,RAIN_COLOUR
.put:   OUT     (C),E
        INC     D
        JR      NZ,.pixel

        NEXTREG $34,RAIN_SPRITE
        LD      HL,Rain_X
        LD      DE,Rain_Y
        LD      B,RAIN_COUNT
.drop:  LD      A,(HL)
        NEXTREG $35,A                           ; x
        LD      A,(DE)
        NEXTREG $36,A                           ; y
        NEXTREG $37,0
        NEXTREG $78,$80 | RAIN_SPRITE           ; visible, pattern; on to the next sprite
        INC     HL
        INC     DE
        DJNZ    .drop
        CALL    Rain_FarStart
        LD      A,1
        LD      (Rain_On),A
        RET

Rain_Stop:
        XOR     A
        LD      (Rain_On),A                     ; first, so the interrupt leaves the sprites alone
        NEXTREG $34,RAIN_SPRITE
        LD      B,RAIN_COUNT * 2                ; near and far
.hide:  NEXTREG $78,0
        DJNZ    .hide
        RET

RAIN_FAR_COLOUR         EQU     $92             ; grey
RAIN_FAR_PATTERN        EQU     RAIN_SPRITE + 1

; Pattern and sprites of the far layer (from Rain_Start).
Rain_FarStart:
        LD      BC,$303B
        LD      A,RAIN_FAR_PATTERN
        OUT     (C),A
        LD      BC,$005B
        LD      D,0
.pixel: LD      E,RAIN_CLEAR
        LD      A,D
        CP      4 * 16                          ; rows 0..3
        JR      NC,.put
        AND     15
        CP      7
        JR      NZ,.put
        LD      E,RAIN_FAR_COLOUR
.put:   OUT     (C),E
        INC     D
        JR      NZ,.pixel

        NEXTREG $34,RAIN_SPRITE + RAIN_COUNT
        LD      HL,Rain_FarX
        LD      DE,Rain_FarY
        LD      B,RAIN_COUNT
.drop:  LD      A,(HL)
        NEXTREG $35,A
        LD      A,(DE)
        NEXTREG $36,A
        NEXTREG $37,0
        NEXTREG $78,$80 | RAIN_FAR_PATTERN
        INC     HL
        INC     DE
        DJNZ    .drop
        RET

Rain_FarX:
        DEFB    31,205,29,197,157,238,105,186,215,233,227,138
        DEFB    20,73,37,94,132,44,46,179,105,194,60,8
        DEFB    128,162,14,89,175,215,121,69,206,75,183,16
        DEFB    169,224,151,57,84,54,118,3,115,148,144,98
Game_KeyPrev:
        DEFB    0
Rain_X:
        DEFB    103,127,218,196,183,191,229,174,111,33,0,108
        DEFB    48,81,59,93,21,13,118,208,163,205,60,176
        DEFB    41,19,157,145,66,74,77,96,147,121,211,155
        DEFB    136,236,188,170,222,130,52,8,38,233,89,26
