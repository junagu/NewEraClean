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
        CALL    Cloud_Key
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
; ------------------------------------------------------------
; Overcast: ENTER (half-row $BFFE, bit 0) turns it on and off, once per press.
; ------------------------------------------------------------
Cloud_Key:
        LD      BC,$BFFE
        IN      A,(C)
        CPL
        AND     1
        LD      HL,Cloud_KeyPrev
        CP      (HL)
        RET     Z                               ; no change
        LD      (HL),A
        OR      A
        RET     Z                               ; released
        LD      A,(Cloud_On)
        OR      A
        JR      NZ,Cloud_Stop
        ; fall through

Cloud_Start:
        LD      A,1
        LD      (Cloud_On),A                    ; glue now leaves the sky colours alone
        NEXTREG $62,0                           ; copper stopped while it is loaded
        NEXTREG $61,0
        LD      HL,Cloud_List
        LD      B,Cloud_ListEnd - Cloud_List
.load:  LD      A,(HL)
        NEXTREG $60,A
        INC     HL
        DJNZ    .load
        NEXTREG $4A,CLOUD_TOP
        NEXTREG $62,%11000000                   ; run, restarting every frame
        ; fall through

; Makes the sky bands ($F0-$F9) and the Sun and Moon ($EC, $ED) transparent in the first Layer 2 palette.
Cloud_ClearSky:
        LD      A,$43
        CALL    Cloud_ReadReg
        LD      E,A
        LD      A,$40
        CALL    Cloud_ReadReg
        LD      D,A
        NEXTREG $43,$10
        NEXTREG $40,$F0
        LD      B,10
.band:  NEXTREG $41,$E3
        DJNZ    .band
        NEXTREG $40,$EC
        NEXTREG $41,$E3
        NEXTREG $41,$E3
        LD      A,D
        NEXTREG $40,A
        LD      A,E
        NEXTREG $43,A
        RET

; In: A = register. Out: A = its value. Clobbers BC.
Cloud_ReadReg:
        LD      BC,$243B
        OUT     (C),A
        INC     B
        IN      A,(C)
        RET

Cloud_Stop:
        NEXTREG $62,0
        NEXTREG $4A,$E3                         ; the reset value
        XOR     A
        LD      (Cloud_On),A
        LD      (Glue_SkyReady),A               ; rewrite the Sun and Moon colours
        DEC     A
        LD      (Glue_HorizonKey),A             ; rewrite the sky bands
        LD      A,1
        LD      (Development_Redraw),A
        RET

CLOUD_TOP               EQU     $6D
Cloud_KeyPrev:
        DEFB    0
Cloud_List:
        DEFB    $D0,$00,$4A,$6D
        DEFB    $D0,$0E,$4A,$92
        DEFB    $D0,$12,$4A,$6D
        DEFB    $D0,$1A,$4A,$92
        DEFB    $D0,$2C,$4A,$B6
        DEFB    $D0,$2F,$4A,$92
        DEFB    $D0,$3A,$4A,$B6
        DEFB    $D0,$3D,$4A,$92
        DEFB    $D0,$42,$4A,$B6
        DEFB    $D0,$5C,$4A,$DB
        DEFB    $D0,$5F,$4A,$B6
        DEFB    $D0,$67,$4A,$DB
        DEFB    $D0,$F0,$4A,$6D
        DEFB    $FF,$FF                         ; wait for ever (until the next frame)
Cloud_ListEnd:

Game_KeyPrev:
        DEFB    0
Rain_X:
        DEFB    103,127,218,196,183,191,229,174,111,33,0,108
        DEFB    48,81,59,93,21,13,118,208,163,205,60,176
        DEFB    41,19,157,145,66,74,77,96,147,121,211,155
        DEFB    136,236,188,170,222,130,52,8,38,233,89,26
