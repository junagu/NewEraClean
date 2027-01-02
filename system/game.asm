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
        IF DEBUG_KEYS
        CALL    Wind_Keys                       ; keys 8 9
        ENDIF
        CALL    Wind_Apply
        CALL    Wind_Sound
        CALL    Rain_Light
        IF DEBUG_KEYS
        CALL    Cloud_Key                       ; ENTER
        ENDIF
        CALL    Weather_Step
        CALL    Dusk_Step
        CALL    Snow_Step
        CALL    Weather_Report
        CALL    Cloud_Light
        CALL    Cloud_Drift
        CALL    Fair_Light
        CALL    Foam_Animate
        CALL    Lightning_Step
        IF DEBUG_KEYS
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
        ELSE
        RET
        ENDIF

Rain_Start:
        DI                                      ; the interrupt selects sprites too
        NEXTREG $34,RAIN_SPRITE
        LD      B,RAIN_COUNT
.near:  NEXTREG $37,0
        NEXTREG $78,$80 | RAIN_SPRITE           ; visible, pattern; on to the next sprite
        DJNZ    .near
        LD      B,RAIN_COUNT
.far:   NEXTREG $37,0
        NEXTREG $78,$80 | RAIN_FAR_PATTERN
        DJNZ    .far
        CALL    Rain_Tick                       ; place them
        LD      A,$FF
        LD      (Snow_Falling),A                ; Snow_Fall sets the sprites up again
        LD      A,1
        LD      (Rain_On),A
        EI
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
        ; ENTER steps: clear, overcast (3), drizzle (4), storm (5), automatic weather
        LD      A,(Weather_Auto)
        OR      A
        JR      Z,Cloud_Manual
        XOR     A
        LD      (Weather_Auto),A
        LD      HL,Cloud_Fair
        CP      (HL)
        JR      Z,Cloud_NotFair
        LD      (HL),A                          ; fair to clear
        INC     A
        LD      (Development_Redraw),A
        RET
Cloud_NotFair:
        LD      A,(Cloud_On)
        OR      A
        RET     Z                               ; the sky is clear already
        XOR     A
        JR      Cloud_SetLevel
Cloud_Manual:
        LD      A,(Cloud_On)
        OR      A
        JR      NZ,Cloud_Upper
        LD      HL,Cloud_Fair                   ; clear -> fair -> overcast
        LD      A,(HL)
        XOR     1
        LD      (HL),A
        LD      A,1
        LD      (Development_Redraw),A          ; (flags kept)
        RET     NZ                              ; now fair
        LD      A,3
        JR      Cloud_SetLevel
Cloud_Upper:
        INC     A
        CP      6
        JR      C,Cloud_SetLevel
        LD      HL,$FFFF
        LD      (Weather_Period),HL             ; work it out afresh
        LD      A,1
        LD      (Weather_Auto),A
        RET

; In: A = level. The rain is stopped first: the interrupt and this code both select sprites with NextReg $34.
Cloud_SetLevel:
        LD      (Cloud_Next),A
        LD      A,1
        LD      (Development_Redraw),A          ; texture on or off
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
        LD      C,A
        LD      A,(HL)
        CP      5                               ; storm: one step lighter behind the bands
        LD      A,C
        JR      NZ,.shade
        INC     A
.shade: LD      HL,Cloud_Shade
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

; ------------------------------------------------------------
; Drift: each cloud line is one colour, so only the head or tail part of the wind can show. Wind from
; ahead brings the streaks up the screen (overhead), wind from behind takes them down to the horizon.
; The new lines go into Cloud_Bands, so Cloud_Light keeps them, and straight into the copper list.
; ------------------------------------------------------------
Cloud_Drift:
        LD      A,(Irq_Frames)
        LD      HL,Drift_Last
        LD      B,(HL)
        LD      (HL),A
        SUB     B
        RET     Z                               ; same video frame
        CP      50
        JR      C,.time
        LD      A,50
.time:  LD      E,A                             ; E = frames passed
        LD      A,(Renderer3D_Camera_Angle)
        LD      B,A
        LD      A,(Wind_Dir)
        SWAPNIB
        SUB     B
        ADD     A,8
        SWAPNIB
        AND     15                              ; 0 = head on, 8 = from behind
        LD      C,A
        AND     7
        CP      5
        JR      C,.quarter
        NEG
        ADD     A,8
.quarter:
        NEG
        ADD     A,4                             ; 4 = along the view, 0 = across it
        LD      B,A
        LD      A,(Wind_Strength)
        LD      D,A
        ADD     A,A
        ADD     A,A
        ADD     A,D                             ; x5
        ADD     A,B
        LD      HL,Wind_Table
        ADD     HL,A
        LD      D,(HL)                          ; speed 0..3, in 1/64 line a frame
        MUL     D,E
        LD      HL,(Drift_Pos)
        LD      A,C
        ADD     A,4
        BIT     3,A
        JR      NZ,.behind
        OR      A
        SBC     HL,DE
        JR      .moved
.behind:
        ADD     HL,DE
.moved: LD      (Drift_Pos),HL
        ADD     HL,HL
        ADD     HL,HL
        LD      A,H
        AND     15                              ; phase = whole lines, 0..15
        LD      HL,Drift_Phase
        CP      (HL)
        RET     Z
        LD      (HL),A
        LD      C,A
        LD      HL,Drift_Streaks
        LD      B,4
.streak:
        LD      A,(HL)                          ; phase offset
        INC     HL
        ADD     A,C
        AND     15
        ADD     A,(HL)                          ; + top of its range
        INC     HL
        LD      D,A                             ; D = first line
        LD      A,(HL)                          ; its first band
        INC     HL
        LD      E,(HL)                          ; height
        INC     HL
        PUSH    HL
        CALL    Drift_Line
        INC     A                               ; the band that ends it
        PUSH    AF
        LD      A,D
        ADD     A,E
        LD      D,A
        POP     AF
        CALL    Drift_Line
        POP     HL
        DJNZ    .streak
        RET

; In: A = band, D = line. Keeps A, BC and DE.
Drift_Line:
        PUSH    AF
        ADD     A,A
        LD      HL,Cloud_Bands
        ADD     HL,A
        LD      (HL),D
        ADD     A,A
        INC     A                               ; the WAIT's line byte: 4 x band + 1
        NEXTREG $61,A
        LD      A,D
        NEXTREG $60,A
        POP     AF
        RET

Drift_Streaks:                                  ; offset, top of range, first band, height
        DEFB    0,6,1,4
        DEFB    4,31,4,3
        DEFB    8,47,6,3
        DEFB    12,84,9,3
Drift_Pos:      DEFW    0                       ; 1/64 lines
Drift_Phase:    DEFB    $FF
Drift_Last:     DEFB    0

; Palette entry $E1: the fair weather cloud (follows the Sun), or under a full sky the texture patches (the darkest
; band colour for the shade in use).
CLOUD_ENTRY             EQU     $E1

Fair_Light:
        LD      A,(Cloud_On)
        OR      A
        JR      Z,.fair
        CP      5
        LD      A,(Cloud_Shade)
        JR      NZ,.full
        DEC     A
.full:  CALL    Cloud_Colour
        JR      .have
.fair:  CALL    Sun_Darkness
        LD      A,B
        LD      HL,Fair_Ramp
        ADD     HL,A
        LD      A,(HL)
.have:  LD      HL,Fair_Shown
        CP      (HL)
        RET     Z
        LD      (HL),A
        LD      L,A                             ; L = colour
        LD      A,$43
        CALL    Cloud_ReadReg
        LD      E,A
        LD      A,$40
        CALL    Cloud_ReadReg
        LD      D,A
        NEXTREG $43,$10
        NEXTREG $40,CLOUD_ENTRY
        LD      A,L
        NEXTREG $41,A
        LD      A,D
        NEXTREG $40,A
        LD      A,E
        NEXTREG $43,A
        RET

Fair_Ramp:      DEFB    $FF,$DB,$92,$49,$25     ; day .. night
Fair_Shown:     DEFB    $E3                     ; the colour in $E1 now ($E3: none yet)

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

; ------------------------------------------------------------
; Automatic weather. A period is 64 game minutes. Every 16 periods a new chain starts, seeded by
; the clock alone, so a given date and time always has the same weather.
; Types: 0 clear, 1 overcast, 2 drizzle, 3 storm.
; ------------------------------------------------------------
Weather_Step:
        LD      A,(Weather_Auto)
        OR      A
        RET     Z
        LD      HL,(T_STATE)                    ; minutes
        LD      A,(T_STATE + 2)
        ADD     HL,HL
        RLA
        ADD     HL,HL
        RLA
        LD      L,H
        LD      H,A                             ; HL = minutes / 64
        LD      DE,(Weather_Period)
        OR      A
        SBC     HL,DE
        ADD     HL,DE
        RET     Z
        LD      (Weather_Period),HL
        CALL    Weather_SetSeason               ; from the time, not the (text only) date
        LD      A,L
        AND     15
        LD      B,A                             ; B = steps along this chain
        LD      A,L
        AND     $F0
        LD      L,A
        ; Multiply by $9E37 (mod 65536), so that neighbouring chains start far apart.
        LD      D,L
        LD      E,$37
        MUL     D,E
        PUSH    DE                              ; L * low byte
        LD      D,H
        LD      E,$37
        MUL     D,E
        LD      C,E
        LD      D,L
        LD      E,$9E
        MUL     D,E
        LD      A,E
        ADD     A,C                             ; A = what the cross terms add to the high byte
        POP     HL
        ADD     A,H
        XOR     $A5
        LD      H,A
        LD      A,L
        XOR     $C3
        LD      L,A
        SET     0,L                             ; the generator must not start at 0
        CALL    Weather_Random
        CALL    Weather_Random
        CALL    Weather_Random
        LD      A,H
        AND     3
        PUSH    HL
        LD      HL,(Weather_Table)              ; the season's four starting types
        ADD     HL,A
        LD      C,(HL)                          ; C = type
        POP     HL
        LD      A,L
        AND     15
        LD      E,A                             ; E = wind direction
        INC     B
        JR      Weather_Test
Weather_Chain:
        CALL    Weather_Random
        LD      A,H
        RLCA
        RLCA
        AND     3
        LD      D,A                             ; which of the four choices
        LD      A,C
        ADD     A,A
        ADD     A,A
        ADD     A,D
        ADD     A,4                             ; past the four starting types
        PUSH    HL
        LD      HL,(Weather_Table)
        ADD     HL,A
        LD      C,(HL)
        POP     HL
        LD      A,L
        AND     3                               ; 0 backs, 3 veers, else steady
        JR      NZ,Weather_Veer
        DEC     E
Weather_Veer:
        CP      3
        JR      NZ,Weather_Test
        INC     E
Weather_Test:
        DJNZ    Weather_Chain
        LD      A,E
        AND     15
        LD      (Wind_Dir),A
        LD      A,H
        AND     1
        LD      E,A
        LD      A,C
        ADD     A,A                             ; two bytes a type: level, least wind
        LD      HL,Weather_Types
        ADD     HL,A
        LD      D,(HL)                          ; D = cloud level
        INC     HL
        LD      A,(HL)
        ADD     A,E
        LD      (Wind_Strength),A
        LD      E,0                             ; E = fair
        LD      A,D
        DEC     A
        JR      NZ,Weather_Fair
        LD      D,E                             ; fair: cloud level 0
        INC     E
Weather_Fair:
        LD      HL,Cloud_Fair
        LD      A,(HL)
        CP      E
        JR      Z,Weather_Level
        LD      (HL),E
        LD      A,1
        LD      (Development_Redraw),A          ; puffs on or off
Weather_Level:
        LD      A,(Cloud_On)
        CP      D
        RET     Z
        LD      A,D
        JP      Cloud_SetLevel

; ------------------------------------------------------------
; Dusk colours: warm or cold, picked once each afternoon as the Sun gets low.
; Cold is likelier under cloud, and likelier again near the sea.
; ------------------------------------------------------------
DUSK_COLD_TEST          EQU     0               ; 1 = every dusk is cold, for testing

Dusk_Step:
        LD      HL,(Glue_SolarMin)
        LD      DE,720
        OR      A
        SBC     HL,DE
        JR      NC,.pm
        XOR     A
        LD      (Dusk_Picked),A                 ; morning: pick again this afternoon
        RET
.pm:    LD      A,(Dusk_Picked)
        OR      A
        RET     NZ
        LD      HL,(Glue_SunAlt)
        BIT     7,H
        JR      NZ,.pick
        LD      DE,LIGHT_DAY_ALT
        OR      A
        SBC     HL,DE
        RET     NC                              ; the Sun is still high
.pick:  LD      A,1
        LD      (Dusk_Picked),A
        LD      C,154                           ; chance in 256: cloud 60%
        LD      A,(Cloud_On)
        CP      3
        JR      NC,.sea
        LD      C,51                            ; clear 20%
        LD      A,(Cloud_Fair)
        OR      A
        JR      Z,.sea
        LD      C,90                            ; fair 35%
.sea:   PUSH    BC
        CALL    Dusk_NearSea
        POP     BC
        JR      NC,.roll
        LD      A,C
        ADD     A,77                            ; near the sea: 30% more
        LD      C,A
.roll:  LD      HL,(Dusk_Seed)
        LD      A,(Irq_Frames)
        XOR     L
        LD      L,A
        SET     0,L
        CALL    Weather_Random
        CALL    Weather_Random
        CALL    Weather_Random
        LD      (Dusk_Seed),HL
        LD      A,H
        CP      C
        LD      A,4                             ; table 4 = cold (the flags are kept)
        JR      C,.set
        LD      A,LIGHTING_PHASE_DUSK
.set:
        IF DUSK_COLD_TEST
        LD      A,4
        ENDIF
        LD      HL,Dusk_Table
        CP      (HL)
        RET     Z
        LD      (HL),A
        LD      A,$FF
        LD      (Glue_LightKey),A               ; blend again at the next game minute
        RET

; Out: carry set if there is sea about 2.4 km away (8 directions).
Dusk_NearSea:
        LD      HL,Dusk_Ring
        LD      B,8
.next:  PUSH    BC
        PUSH    HL
        LD      A,(Renderer3D_Camera_X)
        ADD     A,(HL)
        LD      B,A
        INC     HL
        LD      A,(Renderer3D_Camera_Y)
        ADD     A,(HL)
        LD      C,A
        CALL    Terrain_GetWord                 ; HL = sample, A = 0 if it is loaded
        OR      A
        LD      A,H
        POP     HL
        POP     BC
        JR      NZ,.no
        CP      $C0                             ; water class 3 = sea
        JR      C,.no
        SCF
        RET
.no:    INC     HL
        INC     HL
        DJNZ    .next
        OR      A
        RET

Dusk_Ring:      DEFB    48,0, 34,34, 0,48, -34,34, -48,0, -34,-34, 0,-48, 34,-34
Dusk_Picked:    DEFB    0
Dusk_Seed:      DEFW    $1D0F

; 16-bit xorshift. In and out: HL (never 0). Clobbers AF.
Weather_Random:
        LD      A,H
        RRA
        LD      A,L
        RRA
        XOR     H
        LD      H,A
        LD      A,L
        RRA
        LD      A,H
        RRA
        XOR     L
        LD      L,A
        XOR     H
        LD      H,A
        RET

; Each season: four starting types, then four equal choices from each type
; (0 clear, 1 overcast, 2 drizzle, 3 storm, 4 fair). 24 bytes a season.
Weather_Seasons:
        ; winter
        DEFB    0,1,2,3
        DEFB    0,0,4,4,  1,1,1,2,  1,1,2,3,  2,2,3,3,  0,4,4,4
        ; spring
        DEFB    1,2,3,4
        DEFB    0,4,4,4,  4,4,1,2,  1,1,2,3,  1,2,2,3,  0,0,1,1
        ; summer
        DEFB    0,1,4,4
        DEFB    0,4,4,4,  4,1,1,2,  1,2,2,3,  1,1,3,3,  0,0,0,1
        ; autumn
        DEFB    0,1,2,3
        DEFB    0,4,4,4,  4,1,2,2,  1,1,3,3,  1,1,1,2,  0,0,1,1

; The season of the period that is starting, from T itself. New Year is the winter solstice and
; the seasons turn about three weeks before each solstice and equinox (days 345, 70, 162, 254).
; Same sums as Glue_DateCalc: the remainder below is the day of the year times 33.
; Sets Weather_Season (0 winter .. 3 autumn) and Weather_Table. Keeps HL and IX.
Weather_SetSeason:
        PUSH    HL
        PUSH    IX
        LD      HL,(T_STATE)
        LD      A,L
        AND     $C0                             ; the first minute of the period
        LD      L,A
        LD      DE,DEVELOPMENT_DATE_SHIFT
        ADD     HL,DE
        LD      (DIVQ),HL
        LD      HL,(T_STATE + 2)
        LD      DE,0
        ADC     HL,DE
        LD      (DIVQ + 2),HL
        LD      DE,1440
        CALL    DIV32_16                        ; DIVQ = day number
        LD      HL,(DIVQ)
        LD      DE,DATE_YEAR_C
        ADD     HL,DE
        LD      (DIVQ),HL
        LD      HL,(DIVQ + 2)
        LD      DE,0
        ADC     HL,DE
        LD      (DIVQ + 2),HL
        LD      HL,(DIVQ)
        LD      DE,(DIVQ + 2)
        LD      B,5
.times: ADD     HL,HL
        RL      E
        RL      D
        DJNZ    .times                          ; DE:HL = value * 32
        LD      BC,(DIVQ)
        ADD     HL,BC
        LD      (DIVQ),HL
        LD      HL,(DIVQ + 2)
        ADC     HL,DE
        LD      (DIVQ + 2),HL                   ; value * 33
        LD      DE,12053
        CALL    DIV32_16                        ; HL = day of year * 33 (+ under 33)
        XOR     A                               ; winter
        LD      DE,70 * 33
        SBC     HL,DE
        JR      C,.set
        INC     A                               ; spring
        LD      DE,92 * 33
        SBC     HL,DE
        JR      C,.set
        INC     A                               ; summer
        LD      DE,92 * 33
        SBC     HL,DE
        JR      C,.set
        INC     A                               ; autumn
        LD      DE,91 * 33
        SBC     HL,DE
        JR      C,.set
        XOR     A                               ; winter again
.set:   LD      (Weather_Season),A
        LD      D,A
        LD      E,24
        MUL     D,E
        LD      HL,Weather_Seasons
        ADD     HL,DE
        LD      (Weather_Table),HL
        POP     IX
        POP     HL
        RET

Weather_Season: DEFB    0
Weather_Table:  DEFW    Weather_Seasons
Season_Names:   DEFB    "WISPSUAU"

Weather_Types:  DEFB    0,0, 3,1, 4,1, 5,2, 1,1 ; level (1 = fair), least wind (the most is one more)
Weather_Auto:   DEFB    1                       ; automatic from the start
Weather_Period: DEFW    $FFFF

; ------------------------------------------------------------
; Lying snow, by date only. A spell is 64 periods (about 2.8 days); each takes one of eight
; states from its season's row (0 none, 1 hills, 2 everywhere). SPACE forces a state for
; testing: by date, none, hills, everywhere.
; ------------------------------------------------------------
SNOW_HILLS      EQU     17                      ; first fully snowy ramp on the hills: about 250 m up
SNOW_ALL        EQU     4                       ; all land

Snow_Step:
        IF DEBUG_KEYS
        LD      BC,$7FFE                        ; SPACE
        IN      A,(C)
        CPL
        AND     1
        LD      HL,Snow_KeyPrev
        CP      (HL)
        JR      Z,Snow_Time
        LD      (HL),A
        OR      A
        JR      Z,Snow_Time
        LD      A,(Snow_Force)
        INC     A
        AND     3
        LD      (Snow_Force),A
        ENDIF
Snow_Time:
        LD      HL,(T_STATE)
        LD      A,(T_STATE + 2)
        ADD     HL,HL
        RLA
        ADD     HL,HL
        RLA
        LD      L,H
        LD      H,A                             ; HL = the period
        LD      DE,(Snow_Period)
        OR      A
        SBC     HL,DE
        ADD     HL,DE
        JR      Z,Snow_Choose
        LD      (Snow_Period),HL
        CALL    Weather_SetSeason               ; keeps HL
        ADD     HL,HL
        ADD     HL,HL                           ; H = the spell
        LD      D,H
        LD      E,157
        MUL     D,E
        LD      A,D
        XOR     E
        RLCA
        RLCA
        RLCA
        AND     7
        LD      E,A
        LD      A,(Weather_Season)
        ADD     A,A
        ADD     A,A
        ADD     A,A
        ADD     A,E
        LD      HL,Snow_Seasons
        ADD     HL,A
        LD      A,(HL)
        LD      (Snow_Date),A
Snow_Choose:
        LD      A,(Snow_Force)
        DEC     A
        JP      P,Snow_Set
        LD      A,(Snow_Date)
Snow_Set:
        LD      (Snow_State),A
        LD      HL,Snow_Lines
        ADD     HL,A
        LD      A,(HL)
        LD      (Snow_Want),A                   ; Cloud_Relight (main memory) repaints
        RET

Snow_Seasons:
        DEFB    0,0,0,1,1,1,2,2                 ; winter
        DEFB    0,0,0,0,0,0,1,1                 ; spring
        DEFB    0,0,0,0,0,0,0,0                 ; summer
        DEFB    0,0,0,0,0,0,0,0                 ; autumn
Snow_Lines:     DEFB    $FF,SNOW_HILLS,SNOW_ALL
Snow_Period:    DEFW    $FFFF
Snow_Date:      DEFB    0
Snow_State:     DEFB    0
Snow_Force:     DEFB    0
Snow_KeyPrev:   DEFB    0

; The spume moves by colour alone: every 32 frames the two spume entries change places.
Foam_Animate:
        LD      A,(Irq_Frames)
        AND     $20
        LD      HL,Foam_Phase
        CP      (HL)
        RET     Z
        LD      (HL),A
        LD      HL,Foam_Blue                    ; HL: for the upper line, DE: for the lower
        LD      DE,Foam_White
        OR      A
        JR      Z,.write
        EX      DE,HL
.write: LD      BC,$243B
        LD      A,$43
        OUT     (C),A
        INC     B
        IN      A,(C)
        PUSH    AF
        NEXTREG $43,$10                         ; first Layer 2 palette
        NEXTREG $40,FOAM_TOP
        CALL    Foam_Put
        NEXTREG $40,FOAM_LOW
        EX      DE,HL
        CALL    Foam_Put
        POP     AF
        NEXTREG $43,A
        RET
Foam_Put:                                       ; HL = blue, RRRGGGBB. Keeps HL, DE.
        INC     HL
        LD      A,(HL)
        NEXTREG $44,A
        DEC     HL
        LD      A,(HL)
        AND     1
        NEXTREG $44,A
        RET
Foam_Phase:     DEFB    $FF

; The debug line, built here and printed by Development_DrawText (which cannot see this page).
; "A 0016/0016 L3 WE S2": A = automatic, M = manual; period now / period last used (hex);
; cloud level; wind from (16ths, hex); strength.
Weather_Report:
        LD      DE,Weather_Text
        LD      C,0                             ; C = 1 once anything differs
        LD      A,(Weather_Auto)
        OR      A
        LD      A,"M"
        JR      Z,Report_Mode
        LD      A,"A"
Report_Mode:
        CALL    Report_Char
        LD      A," "
        CALL    Report_Char
        LD      HL,(T_STATE)
        LD      A,(T_STATE + 2)
        ADD     HL,HL
        RLA
        ADD     HL,HL
        RLA
        LD      L,H
        LD      H,A                             ; HL = the period now
        PUSH    HL
        LD      A,H
        CALL    Report_Hex
        POP     HL
        LD      A,L
        CALL    Report_Hex
        LD      A,"/"
        CALL    Report_Char
        LD      A,(Weather_Period + 1)
        CALL    Report_Hex
        LD      A,(Weather_Period)
        CALL    Report_Hex
        LD      A," "
        CALL    Report_Char
        LD      A,"L"
        CALL    Report_Char
        LD      A,(Cloud_On)
        OR      A
        JR      NZ,Report_Level
        LD      A,(Cloud_Fair)                  ; L1 = fair
Report_Level:
        CALL    Report_Nibble
        LD      A," "
        CALL    Report_Char
        LD      A,"W"
        CALL    Report_Char
        LD      A,(Wind_Dir)
        CALL    Report_Nibble
        LD      A," "
        CALL    Report_Char
        LD      A,"S"
        CALL    Report_Char
        LD      A,(Wind_Strength)
        CALL    Report_Nibble
        LD      A," "
        CALL    Report_Char
        LD      A,(Weather_Season)
        ADD     A,A
        LD      HL,Season_Names
        ADD     HL,A
        LD      A,(HL)
        CALL    Report_Char
        INC     HL
        LD      A,(HL)
        CALL    Report_Char
        LD      A,(Snow_Force)
        OR      A
        LD      A,":"                           ; by date
        JR      Z,Snow_Mark
        LD      A,"!"                           ; forced with SPACE
Snow_Mark:
        CALL    Report_Char
        LD      A,(Snow_State)
        CALL    Report_Nibble
        LD      A,C
        OR      A
        RET     Z
        LD      (Development_Redraw),A          ; show the new line
        RET

Report_Hex:
        PUSH    AF
        RRCA
        RRCA
        RRCA
        RRCA
        CALL    Report_Nibble
        POP     AF
Report_Nibble:
        AND     15
        ADD     A,"0"
        CP      "9" + 1
        JR      C,Report_Char
        ADD     A,7
; In: A = character, DE = where. Sets C to 1 if it changes. Clobbers B.
Report_Char:
        LD      B,A
        LD      A,(DE)
        CP      B
        JR      Z,Report_Same
        LD      C,1
Report_Same:
        LD      A,B
        LD      (DE),A
        INC     DE
        RET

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
        CALL    Snow_Fall
        CALL    Sun_Darkness
        LD      A,(Rain_Dark)
        CP      B
        RET     Z
        LD      A,B
        LD      (Rain_Dark),A
        LD      A,(Snow_Falling)
        OR      A
        JR      Z,Rain_Streaks
        LD      A,B
        LD      HL,Snow_NearRamp
        ADD     HL,A
        LD      E,(HL)
        LD      A,RAIN_SPRITE
        LD      HL,Snow_NearFlakes
        CALL    Snow_Pattern
        LD      A,(Rain_Dark)
        LD      HL,Snow_FarRamp
        ADD     HL,A
        LD      E,(HL)
        LD      A,RAIN_FAR_PATTERN
        LD      HL,Snow_FarFlakes
        CALL    Snow_Pattern
        LD      A,(Rain_Dark)
        LD      HL,Snow_DeepRamp
        ADD     HL,A
        LD      E,(HL)
        LD      A,RAIN_DEEP_PATTERN
        LD      HL,Snow_DeepFlakes
        JP      Snow_Pattern
Rain_Streaks:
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

; A = pattern: a 1 pixel streak, leaning with the wind, colour E.
Rain_Pattern:
        LD      BC,$303B
        OUT     (C),A
        LD      BC,$005B
        LD      D,0                             ; D = pixel 0..255, row in the top nibble
.pixel: LD      A,D
        CALL    Rain_OnStreak                   ; first streak: from row 0, column 1
        JR      Z,.on
        LD      A,D
        ADD     A,H                             ; second: 16 - (H / 16) rows lower
        XOR     8                               ; and 8 columns across
        CALL    Rain_OnStreak
        JR      Z,.on
        LD      A,RAIN_CLEAR
        OUT     (C),A
        JR      .next
.on:    OUT     (C),E
.next:  INC     D
        JR      NZ,.pixel
        RET

; In: A = pixel, H = pixels used, L = row bit left out. Z = on the streak. Clobbers A.
Rain_OnStreak:
        CP      H
        JR      NC,.off
        PUSH    DE
        LD      E,A
        AND     L
        JR      NZ,.out
        LD      A,E
        SWAPNIB
        AND     15
        LD      D,A                             ; row
        LD      A,E
        PUSH    AF                              ; the pixel
        LD      A,(Rain_SetSlope + 1)
        LD      E,A
        MUL     D,E
        LD      A,(Rain_SetMirror + 1)
        AND     15
        LD      E,A
        LD      A,D
        INC     A
        XOR     E                               ; the streak's column in this row
        LD      E,A
        POP     AF
        XOR     E
        AND     15
.out:   POP     DE
        RET
.off:   OR      1                               ; NZ
        RET

; Falling snow: whenever it is raining and snow lies. 0 rain, 1 snow, 2 blizzard (storm).
; Three depths out of the same 48 sprites: near flakes, then the far layer split into a
; middle half and a distant half (which the interrupt moves on its own, see Rain_Tail).
RAIN_DEEP_PATTERN EQU   21
Snow_Fall:
        LD      A,(Rain_On)
        OR      A
        JR      Z,Snow_Kind
        LD      A,(Snow_State)
        OR      A
        JR      Z,Snow_Kind
        LD      A,(Cloud_On)
        CP      5
        LD      A,1
        JR      C,Snow_Kind
        INC     A
Snow_Kind:
        LD      HL,Snow_Falling
        CP      (HL)
        RET     Z
        LD      (HL),A
        LD      E,A
        ADD     A,A
        ADD     A,E                             ; x3
        LD      HL,Snow_Speeds
        ADD     HL,A
        LD      A,(HL)
        LD      (Rain_SetSpeed + 1),A
        INC     HL
        LD      A,(HL)
        LD      (Rain_SetFarSpeed + 1),A
        INC     HL
        LD      A,(HL)
        LD      (Rain_Deep),A                   ; 0 = no distant layer
        LD      A,$FF
        LD      (Rain_Dark),A                   ; draw the patterns again
        LD      A,(Rain_On)
        OR      A
        RET     Z
        LD      A,E                             ; D = near sprites to show
        LD      D,8                             ; snow
        CP      1
        JR      Z,Snow_Show
        LD      D,RAIN_COUNT                    ; blizzard
        CP      2
        JR      Z,Snow_Show
        LD      A,(Cloud_On)                    ; rain: all in a storm, none in drizzle
        CP      5
        JR      NC,Snow_Show
        LD      D,0
Snow_Show:
        DI                                      ; the interrupt selects sprites too
        NEXTREG $34,RAIN_SPRITE
        LD      B,0
.near:  LD      A,B
        CP      D
        LD      A,$80 | RAIN_SPRITE
        JR      C,.on
        LD      A,RAIN_SPRITE                   ; hidden
.on:    NEXTREG $78,A
        INC     B
        LD      A,B
        CP      RAIN_COUNT
        JR      C,.near
        NEXTREG $34,RAIN_SPRITE + RAIN_COUNT + RAIN_COUNT / 2
        LD      A,E
        OR      A
        LD      A,$80 | RAIN_FAR_PATTERN
        JR      Z,.deep
        LD      A,$80 | RAIN_DEEP_PATTERN
.deep:  LD      B,RAIN_COUNT / 2
.set:   NEXTREG $78,A
        DJNZ    .set
        EI
        RET

; In: A = pattern, E = colour, HL = 20 pixel positions (row * 16 + column).
Snow_Pattern:
        LD      BC,$303B
        OUT     (C),A
        LD      C,$5B                           ; only the low byte of the port counts
        LD      D,0
.pixel: PUSH    HL
        LD      A,D
        LD      B,20
.find:  CP      (HL)
        JR      Z,.on
        INC     HL
        DJNZ    .find
        LD      A,RAIN_CLEAR
        JR      .put
.on:    LD      A,E
.put:   OUT     (C),A
        POP     HL
        INC     D
        JR      NZ,.pixel
        RET

Snow_Speeds:    DEFB    RAIN_SPEED,RAIN_FAR_SPEED,0, 3,2,1, 4,3,2  ; near, middle, distant: rain, snow, blizzard
Snow_DeepRamp:  DEFB    $B6,$92,$6D,$49,$25
Snow_DeepFlakes: DEFB   $37,$C2,$0C,$99,$37,$C2,$0C,$99,$37,$C2   ; four single pixels
                DEFB    $0C,$99,$37,$C2,$0C,$99,$37,$C2,$0C,$99
Snow_NearRamp:  DEFB    $FF,$DB,$B6,$92,$6D     ; day .. night
Snow_FarRamp:   DEFB    $DB,$B6,$92,$6D,$49
Snow_NearFlakes: DEFB   $13,$22,$23,$24,$33, $9B,$AA,$AB,$AC,$BB    ; four small crosses
                DEFB    $4C,$5B,$5C,$5D,$6C, $C4,$D3,$D4,$D5,$E4
Snow_FarFlakes: DEFB    $35,$36,$45,$46, $BD,$BE,$CD,$CE           ; four dots
                DEFB    $1B,$1C,$2B,$2C, $92,$93,$A2,$A3, $35,$35,$35,$35
Snow_Falling:   DEFB    0

Rain_NearRamp:  DEFB    $B7,$92,$6D,$25,$00     ; day .. night
Rain_FarRamp:   DEFB    $92,$6D,$49,$25,$00
Rain_Dark:      DEFB    $FF

Game_KeyPrev:
        DEFB    0
; ------------------------------------------------------------
; Wind. Direction is where it comes FROM, in 16ths of a turn (0 = north, 4 = east).
; Keys (half-row $EFFE): 9 veers it one step, 8 steps the strength 0..3.
; ------------------------------------------------------------
Wind_Keys:
        LD      BC,$EFFE
        IN      A,(C)
        CPL
        AND     %00000110
        LD      HL,Wind_KeyPrev
        LD      B,(HL)
        LD      (HL),A
        LD      C,A
        LD      A,B
        CPL
        AND     C                               ; newly pressed
        RET     Z
        BIT     1,A                             ; 9
        JR      Z,Wind_Key8
        LD      HL,Wind_Dir
        INC     (HL)
        RES     4,(HL)                          ; 0..15
Wind_Key8:
        BIT     2,A                             ; 8
        RET     Z
        LD      HL,Wind_Strength
        INC     (HL)
        RES     2,(HL)                          ; 0..3
        RET

; ------------------------------------------------------------
; Wind sound: AY noise on channel A. Strength sets loudness and pitch; slow random gusts on top.
; ------------------------------------------------------------
SOUND_STEP              EQU     6               ; video frames between steps

Wind_Sound:
        LD      BC,$7FFE                        ; SYMBOL SHIFT: sound on / off, once per press
        IN      A,(C)
        CPL
        AND     %00000010
        LD      HL,Sound_KeyPrev
        CP      (HL)
        JR      Z,.held
        LD      (HL),A
        OR      A
        JR      Z,.held
        LD      HL,Sound_On
        LD      A,(HL)
        XOR     1
        LD      (HL),A
        JR      NZ,.held
        LD      DE,$0800                        ; just switched off: volume 0
        CALL    AY_Put
.held:  LD      A,(Sound_On)
        OR      A
        RET     Z
        LD      A,(Irq_Frames)
        LD      B,A
        LD      HL,Sound_Last
        SUB     (HL)
        CP      SOUND_STEP
        RET     C
        LD      (HL),B
        LD      HL,Sound_Hold
        DEC     (HL)
        JR      NZ,.ease
        LD      HL,(Sound_Seed)                 ; a new gust: how strong, and for how long
        CALL    Weather_Random
        LD      (Sound_Seed),HL
        LD      A,H
        AND     15
        ADD     A,4
        LD      (Sound_Hold),A
        LD      A,L
        AND     3
        LD      (Sound_Target),A
.ease:  LD      HL,Sound_Gust                   ; one step towards the target
        LD      A,(Sound_Target)
        CP      (HL)
        JR      Z,.play
        JR      C,.down
        INC     (HL)
        INC     (HL)
.down:  DEC     (HL)
.play:  LD      E,(HL)                          ; E = gust 0..3
        LD      A,(Wind_Strength)
        ADD     A,A
        LD      HL,Sound_Levels
        ADD     HL,A
        LD      D,(HL)                          ; D = base volume
        INC     HL
        LD      A,(HL)
        SUB     E
        LD      L,A                             ; L = noise period: higher pitch in a gust
        LD      A,D
        OR      A
        JR      Z,.volume                       ; calm: silent
        ADD     A,E
.volume:
        LD      H,A                             ; H = volume
        LD      D,6
        LD      E,L
        CALL    AY_Put
        LD      DE,$0737                        ; mixer: noise on A only, no tones
        CALL    AY_Put
        LD      D,8
        LD      E,H
; In: D = AY register, E = value. Clobbers BC.
AY_Put:
        LD      BC,$FFFD
        OUT     (C),D
        LD      B,$BF
        OUT     (C),E
        RET

Sound_Levels:   DEFB    0,31, 6,28, 9,23, 11,18 ; strength 0..3: volume, noise period
Sound_Last:     DEFB    0
Sound_Hold:     DEFB    1
Sound_Target:   DEFB    0
Sound_Gust:     DEFB    0
Sound_Seed:     DEFW    $2B67
Sound_On:       DEFB    0               ; off at the start
Sound_KeyPrev:  DEFB    0

; The lean seen on screen is the crosswind: it changes with the wind and with the heading.
Wind_Apply:
        LD      A,(Renderer3D_Camera_Angle)
        LD      B,A
        LD      A,(Wind_Dir)
        SWAPNIB                                 ; x16 = angle units
        SUB     B
        ADD     A,8
        SWAPNIB
        AND     15                              ; 0 = head on, 4 = from the right, 12 = from the left
        LD      C,A
        AND     7
        CP      5
        JR      C,Wind_Quarter
        NEG
        ADD     A,8                             ; 5,6,7 -> 3,2,1
Wind_Quarter:
        LD      E,A
        LD      A,(Wind_Strength)
        LD      D,A
        ADD     A,A
        ADD     A,A
        ADD     A,D                             ; x5
        ADD     A,E
        LD      HL,Wind_Table
        ADD     HL,A
        LD      A,(HL)                          ; lean 0..3
        OR      A
        JR      Z,Wind_Store
        BIT     3,C
        JR      NZ,Wind_Store
        SET     7,A                             ; from the right: the rain goes left
Wind_Store:
        LD      HL,Wind_Lean
        CP      (HL)
        RET     Z
        LD      (HL),A
        LD      B,A
        AND     3
        LD      HL,Wind_Slopes
        ADD     HL,A
        LD      A,(HL)
        LD      (Rain_SetSlope + 1),A
        LD      A,B
        RLCA
        AND     1
        NEG                                     ; 0 or $FF
        LD      (Rain_SetMirror + 1),A
        LD      A,$FF
        LD      (Rain_Dark),A                   ; redraw the streaks
        RET

Wind_Table:                                     ; strength 0..3, by angle off the nose 0..4
        DEFB    0,0,0,0,0
        DEFB    0,0,1,1,1
        DEFB    0,1,1,2,2
        DEFB    0,1,2,3,3
Wind_Slopes:    DEFB    0,64,128,192            ; x per line of fall, in 256ths
Wind_Dir:       DEFB    12                      ; west
Wind_Strength:  DEFB    2
Wind_Lean:      DEFB    $7F                     ; none yet
Wind_KeyPrev:   DEFB    0

        INCLUDE "lightning.asm"
