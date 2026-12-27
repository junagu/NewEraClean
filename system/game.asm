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
        CALL    Rain_Light
        CALL    Cloud_Key
        CALL    Cloud_Light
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
        ; levels: 0 clear, 3 overcast, 4 drizzle, 5 storm (1 and 2, the patchy ones, are still to do)
        LD      A,(Cloud_On)
        INC     A
        CP      1
        JR      NZ,.upper
        LD      A,3
.upper: CP      6
        JR      C,Cloud_SetLevel
        XOR     A
        ; fall through

; In: A = level. The rain is stopped first: the interrupt and this code both select sprites with NextReg $34.
Cloud_SetLevel:
        LD      (Cloud_Next),A
        CALL    Rain_Stop
        LD      A,(Cloud_Next)
        OR      A
        JP      Z,Cloud_Stop
        LD      HL,Cloud_On
        LD      B,(HL)
        LD      (HL),A
        LD      A,B
        OR      A
        CALL    Z,Cloud_Start                   ; from a clear sky
        LD      A,$80
        LD      (Cloud_Shade),A                 ; no such shade: load the copper again
        CALL    Cloud_Light
        NEXTREG $62,%11000000                   ; run, restarting every frame
        LD      A,(Cloud_On)
        CP      4
        RET     C                               ; overcast: dry
        CALL    Rain_Start
        LD      A,(Cloud_On)
        CP      5
        RET     NC                              ; storm: both layers
        DI                                      ; drizzle: the far layer only
        NEXTREG $34,RAIN_SPRITE
        LD      B,RAIN_COUNT
.hide:  NEXTREG $78,0
        DJNZ    .hide
        EI
        RET

Cloud_Start:
        CALL    Mask_Show
        CALL    Cloud_ClearSky
        LD      A,1
        LD      (Development_Redraw),A          ; redraw without the Sun, Moon and stars
        RET

; Loads the copper list again if the shade has changed: (6 - level) less the darkness, -3..3.
Cloud_Light:
        LD      A,(Cloud_On)
        OR      A
        RET     Z
        CALL    Sun_Darkness
        LD      A,B
        CP      4
        JR      NZ,.dark
        LD      A,(Glue_Moon)                   ; moonlight 0..32
        CP      8
        JR      C,.dark
        DEC     B                               ; a moonlit night is one step lighter
.dark:  LD      A,6
        LD      HL,Cloud_On
        SUB     (HL)
        SUB     B
        LD      HL,Cloud_Shade
        CP      (HL)
        RET     Z
        LD      (HL),A
        LD      C,A                             ; C = shade
        NEXTREG $61,0
        LD      HL,Cloud_Bands
        LD      B,CLOUD_BAND_COUNT
.band:  NEXTREG $60,$D0                         ; WAIT, at the right hand end of line ...
        LD      A,(HL)
        NEXTREG $60,A                           ; ... this one
        INC     HL
        NEXTREG $60,$4A                         ; MOVE to the fallback colour
        LD      A,(HL)
        ADD     A,C
        CALL    Cloud_Colour
        NEXTREG $60,A
        INC     HL
        DJNZ    .band
        NEXTREG $60,$FF                         ; wait for ever (until the next frame)
        NEXTREG $60,$FF
        LD      A,C
        CALL    Cloud_Colour
        NEXTREG $4A,A                           ; the top of the screen
        RET

; In: A = signed ramp index. Out: A = colour. Keeps BC and HL.
Cloud_Colour:
        BIT     7,A
        JR      Z,.positive
        XOR     A
.positive:
        CP      7
        JR      C,.ok
        LD      A,6
.ok:    PUSH    HL
        LD      HL,Cloud_Ramp
        ADD     HL,A
        LD      A,(HL)
        POP     HL
        RET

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
        LD      A,(Cloud_OldFallback)
        NEXTREG $4A,A
        CALL    Mask_Hide
        XOR     A
        LD      (Cloud_On),A
        LD      (Glue_SkyReady),A               ; rewrite the Sun and Moon colours
        DEC     A
        LD      (Glue_HorizonKey),A             ; rewrite the sky bands
        LD      A,1
        LD      (Development_Redraw),A
        RET

; ------------------------------------------------------------
; Mask: Layer 2 is clipped to the 256 x 208 view, so outside it the fallback colour shows, which the
; copper is changing. Seven 16 x 16 black sprites at 4x cover the panel below the mini map and the
; bottom strip. Sprites numbered above MASK_SPRITE + 6 draw on top of them.
; ------------------------------------------------------------
MASK_SPRITE             EQU     114             ; first sprite (0..113 = mini map and rain)
MASK_PATTERN            EQU     20
MASK_COUNT              EQU     7

Mask_Show:
        LD      A,$4A
        CALL    Cloud_ReadReg
        LD      (Cloud_OldFallback),A           ; put back by Cloud_Stop
        LD      BC,$303B
        LD      A,MASK_PATTERN
        OUT     (C),A
        LD      BC,$005B
        XOR     A                               ; black
        LD      D,A
.pixel: OUT     (C),A
        DEC     D
        JR      NZ,.pixel
        NEXTREG $34,MASK_SPRITE
        LD      HL,Mask_List
        LD      B,MASK_COUNT
.next:  LD      A,(HL)
        NEXTREG $35,A                           ; x
        INC     HL
        LD      A,(HL)
        NEXTREG $36,A                           ; y
        INC     HL
        LD      A,(HL)
        NEXTREG $37,A                           ; x bit 8
        INC     HL
        NEXTREG $38,$C0 | MASK_PATTERN          ; visible, with a fifth attribute byte
        NEXTREG $79,$14                         ; 4x wide, 4x high; on to the next sprite
        DJNZ    .next
        RET

Mask_Hide:
        NEXTREG $34,MASK_SPRITE
        LD      B,MASK_COUNT
.next:  NEXTREG $78,0
        DJNZ    .next
        RET

Mask_List:                                      ; x low, y, x bit 8
        DEFB    0,64,1, 0,128,1, 0,192,1                ; right panel, x = 256
        DEFB    0,208,0, 64,208,0, 128,208,0, 192,208,0 ; bottom strip
Cloud_OldFallback:
        DEFB    0

CLOUD_BAND_COUNT        EQU     13
Cloud_Bands:                                    ; line, ramp step
        DEFB    0,0
        DEFB    14,1
        DEFB    18,0
        DEFB    26,1
        DEFB    44,2
        DEFB    47,1
        DEFB    58,2
        DEFB    61,1
        DEFB    66,2
        DEFB    92,3
        DEFB    95,2
        DEFB    103,3
        DEFB    240,0
Cloud_Ramp:                                     ; dark to light (RRRGGGBB)
        DEFB    $00,$25,$49,$6D,$92,$B6,$DB
Cloud_Shade:
        DEFB    0
Cloud_Next:
        DEFB    0
Cloud_KeyPrev:
        DEFB    0

; Out: B = darkness from the Sun's height, 0 = day .. 4 = night. Clobbers AF, DE, HL.
Sun_Darkness:
        LD      HL,(Glue_SunAlt)                ; signed tenths of a degree
        LD      DE,900
        ADD     HL,DE                           ; 0..1800
        LD      B,4
        LD      DE,780                          ; below -12 degrees
        OR      A
        SBC     HL,DE
        RET     C
        DEC     B
        LD      DE,60                           ; below -6 (no carry after a SBC that did not borrow)
        SBC     HL,DE
        RET     C
        DEC     B
        SBC     HL,DE                           ; below 0
        RET     C
        DEC     B
        LD      DE,80                           ; below 8
        SBC     HL,DE
        RET     C
        DEC     B
        RET

; The rain's colour follows the Sun: redraws the two drop patterns when the darkness changes.
Rain_Light:
        CALL    Sun_Darkness
        LD      A,(Rain_Dark)
        CP      B
        RET     Z
        LD      A,B
        LD      (Rain_Dark),A
        LD      HL,Rain_NearRamp
        ADD     HL,A
        LD      E,(HL)                          ; E = colour
        LD      A,RAIN_SPRITE                   ; near: 10 rows, dotted
        LD      HL,$A010                        ; H = pixels used, L = row bit left out
        CALL    Rain_Pattern
        LD      A,(Rain_Dark)
        LD      HL,Rain_FarRamp
        ADD     HL,A
        LD      E,(HL)
        LD      A,RAIN_FAR_PATTERN              ; far: 4 rows, solid
        LD      HL,$4000
        ; fall through

; A = pattern: a 1 pixel streak in column 7, colour E.
Rain_Pattern:
        LD      BC,$303B
        OUT     (C),A
        LD      BC,$005B
        LD      D,0                             ; D = pixel 0..255, row in the top nibble
.pixel: LD      A,D
        CP      H
        JR      NC,.clear
        AND     L
        JR      NZ,.clear
        LD      A,D
        AND     15
        CP      7
        JR      NZ,.clear
        OUT     (C),E
        JR      .next
.clear: LD      A,RAIN_CLEAR
        OUT     (C),A
.next:  INC     D
        JR      NZ,.pixel
        RET

Rain_NearRamp:  DEFB    $B7,$92,$6D,$25,$00     ; day .. night
Rain_FarRamp:   DEFB    $92,$6D,$49,$25,$00
Rain_Dark:      DEFB    $FF

Game_KeyPrev:
        DEFB    0
Rain_X:
        DEFB    103,127,218,196,183,191,229,174,111,33,0,108
        DEFB    48,81,59,93,21,13,118,208,163,205,60,176
        DEFB    41,19,157,145,66,74,77,96,147,121,211,155
        DEFB    136,236,188,170,222,130,52,8,38,233,89,26
