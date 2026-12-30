; glue_main.asm - glue code that runs from main memory (moved out of glue.asm to free bank 5).
; Included by development.asm just before the memory guard.

        IF DEBUG_TEXT
; ------------------------------------------------------------
; Development_DrawSun (merge step 2b): "Sun alt -12.3 az 245.6", degrees, from the engine.
; Called from Development_DrawText once per redraw. Nothing is printed if the engine call fails.
; ------------------------------------------------------------

Development_DrawSun:
        LD      HL,(Glue_SunAlt)                ; cached once per game minute by Glue_SunUpdate
        LD      DE,(Glue_SunAz)
        PUSH    DE                              ; azimuth
        PUSH    HL                              ; altitude
        LD      A,DEVELOPMENT_TEXT_COLOUR
        CALL    Font_SetColour
        LD      HL,4
        LD      C,74
        CALL    Font_SetPosition
        LD      HL,Development_Text_Sun
        CALL    Font_PrintString
        POP     HL                              ; altitude
        BIT     7,H
        JR      Z,Development_Sun_Alt
        LD      A,L
        CPL
        LD      L,A
        LD      A,H
        CPL
        LD      H,A
        INC     HL                              ; magnitude
        PUSH    HL
        LD      HL,Development_Text_Minus
        CALL    Font_PrintString
        POP     HL
Development_Sun_Alt:
        CALL    Font_PrintTenths
        LD      HL,Development_Text_Az
        CALL    Font_PrintString
        POP     HL                              ; azimuth
        JP      Font_PrintTenths

Development_Text_Sun:
        DEFB    "Sun alt ",0
Development_Text_Minus:
        DEFB    "-",0
Development_Text_Az:
        DEFB    " az ",0
        ENDIF

; Start time until the game clock exists: T0 = 2^31 = the anchor eclipse (little-endian).
Development_T0:
        DEFB    0,0,0,$80

; ------------------------------------------------------------
; Game clock (merge step 3).
; One game minute per 125 frames (60.1-minute day). Time is counted from our own frame
; counter (Irq_Frames, interrupt.asm), so it stays right while a redraw takes several frames.
; ------------------------------------------------------------

DEVELOPMENT_FRAMES      EQU Irq_Frames                  ; our own frame counter (interrupt.asm)

; Out: DE = low word of the frame counter (read twice: an interrupt may land between the bytes).
Development_ReadFrames:
        LD      DE,(DEVELOPMENT_FRAMES)
        LD      HL,(DEVELOPMENT_FRAMES)
        OR      A
        SBC     HL,DE
        JR      NZ,Development_ReadFrames
        RET

; Out: A = 1 if the game minute changed, else 0.
Development_ClockStep:
        CALL    Development_ReadFrames
        LD      HL,(Development_LastFrames)
        LD      (Development_LastFrames),DE
        EX      DE,HL                           ; DE = before, HL = now
        OR      A
        SBC     HL,DE                           ; HL = frames elapsed (wraps correctly)
        LD      A,H
        OR      L
        RET     Z                               ; A = 0
        LD      A,(Stats_ClockPaused)           ; key Y: the frames pass, the clock does not
        OR      A
        JR      Z,Development_Clock_Run
        XOR     A
        RET
Development_Clock_Run:
        LD      A,(Stats_ClockShift)            ; keys W E: game speed x (1 << shift)
        OR      A
        JR      Z,Development_Clock_Go
        LD      B,A
Development_Clock_Shift:
        ADD     HL,HL
        DJNZ    Development_Clock_Shift
Development_Clock_Go:
        LD      (Development_Elapsed),HL
        LD      HL,Development_Elapsed
        CALL    Clock_Tick
        LD      HL,(T_STATE)
        LD      DE,(Development_LastMinute)
        LD      (Development_LastMinute),HL
        OR      A
        SBC     HL,DE
        LD      A,H
        OR      L
        RET     Z                               ; same minute
        LD      A,1
        RET

        IF DEBUG_TEXT
; Debug text: "Time hh:mm" (local solar time) and "Y4143 M07 D09" (calendar date).
; The date is recomputed only when the day number T / 1440 changes (Calendar_GetDate is slow).
Development_DrawClock:
        LD      A,DEVELOPMENT_TEXT_COLOUR
        CALL    Font_SetColour
        LD      HL,4
        LD      C,84
        CALL    Font_SetPosition
        LD      HL,Development_Text_Time
        CALL    Font_PrintString
        LD      HL,(Glue_SolarMin)              ; solar minute of day, cached once per game minute
        LD      B,0
        LD      DE,60
Development_Clock_Hours:
        OR      A
        SBC     HL,DE
        JR      C,Development_Clock_Done
        INC     B
        JR      Development_Clock_Hours
Development_Clock_Done:
        ADD     HL,DE                           ; HL = minutes
        PUSH    HL
        LD      H,0
        LD      L,B
        CALL    Development_Print2D
        LD      HL,Development_Text_Colon
        CALL    Font_PrintString
        POP     HL
        CALL    Development_Print2D

        ; The date runs on T + 652 minutes, so the day changes at solar midnight at Star Carr
        ; (at T0 the calendar clock reads 02:08 when solar time is 13:00: 780 - 128 = 652).
        LD      HL,T_STATE
        LD      DE,Development_SaveT
        LD      BC,4
        LDIR
        LD      HL,(T_STATE)
        LD      DE,DEVELOPMENT_DATE_SHIFT
        ADD     HL,DE
        LD      (T_STATE),HL
        LD      HL,(T_STATE+2)
        LD      DE,0
        ADC     HL,DE
        LD      (T_STATE+2),HL

        LD      HL,(T_STATE)
        LD      (DIVQ),HL
        LD      HL,(T_STATE+2)
        LD      (DIVQ+2),HL
        LD      DE,1440
        CALL    DIV32_16                        ; DIVQ = day number
        LD      HL,DIVQ
        LD      DE,Development_DayNo
        LD      B,4
Development_Clock_Cmp:
        LD      A,(DE)
        CP      (HL)
        JR      NZ,Development_Clock_NewDay
        INC     HL
        INC     DE
        DJNZ    Development_Clock_Cmp
        JR      Development_Clock_Date
Development_Clock_NewDay:
        LD      HL,DIVQ
        LD      DE,Development_DayNo
        LD      BC,4
        LDIR
        CALL    Glue_DateCalc
Development_Clock_Date:
        LD      HL,Development_SaveT            ; put the real T back
        LD      DE,T_STATE
        LD      BC,4
        LDIR
        LD      HL,4
        LD      C,94
        CALL    Font_SetPosition
        LD      HL,Development_Text_Y
        CALL    Font_PrintString
        LD      HL,(Date_Year)
        CALL    Font_PrintNumber
        LD      A,(Date_Month)
        OR      A
        JR      NZ,Development_Clock_Month
        LD      A,(Date_Day)                    ; month 0: day 1 = Year Day, day 2 = Leap Day
        LD      HL,Development_Text_YearDay
        CP      2
        JP      C,Font_PrintString
        LD      HL,Development_Text_LeapDay
        JP      Font_PrintString
Development_Clock_Month:
        LD      L,A
        LD      H,0
        PUSH    HL
        LD      HL,Development_Text_M
        CALL    Font_PrintString
        POP     HL
        CALL    Development_Print2D
        LD      HL,Development_Text_D
        CALL    Font_PrintString
        LD      A,(Date_Day)
        LD      L,A
        LD      H,0

; HL = 0..99: prints at least two digits.
Development_Print2D:
        LD      A,L
        CP      10
        JR      NC,Development_Print2D_Num
        PUSH    HL
        LD      HL,Development_Text_Zero
        CALL    Font_PrintString
        POP     HL
Development_Print2D_Num:
        JP      Font_PrintNumber

        ENDIF
Development_Rate:       DEFW    1,125           ; game minutes = frames * 1 / 125
Development_Elapsed:    DEFW    0
Development_LastFrames: DEFW    0
Development_LastMinute: DEFW    0
Development_Redraw:     DEFB    0
Development_DayNo:      DEFB    $FF,$FF,$FF,$FF
Development_SaveT:      DEFB    0,0,0,0
DEVELOPMENT_DATE_SHIFT  EQU     652

        IF DEBUG_TEXT
Development_Text_Time:
        DEFB    "Time ",0
Development_Text_Colon:
        DEFB    ":",0
Development_Text_Y:
        DEFB    "Y",0
Development_Text_M:
        DEFB    " M",0
Development_Text_D:
        DEFB    " D",0
Development_Text_Zero:
        DEFB    "0",0
Development_Text_YearDay:
        DEFB    " Year Day",0
Development_Text_LeapDay:
        DEFB    " Leap Day",0
        ENDIF

; ------------------------------------------------------------
; The calendar (merge step 4a).
; Year = 12053/33 days (365 days + 8 leap days in every 33 years), the engine's solar year.
; Year  = floor((D + C) * 33 / 12053), remainder r;  day of year d = floor(r / 33), 0..365.
; D = (T + 652) / 1440 is the day number (the date changes at solar midnight at Star Carr).
; C = 5035 is chosen so that d = 0 on the day of the winter solstice (Sun longitude 270 deg) in every
; one of the 8,166 years in range: New Year is midwinter, so the date and the seasons never drift apart.
; Months: 13 x 28 days (d 0..363); d = 364 is the Year Day, d = 365 (leap years only) the Leap Day.
; Two divisions, no year loop. Called only when the day number changes, with T_STATE already shifted.
; Out: Date_Year = year count + 1; Date_Month = 1..13, or 0 for a Year/Leap Day; Date_Day = 1..28
;      (month 0: day 1 = Year Day, day 2 = Leap Day).  Clobbers AF, BC, DE, HL, IX and DIVQ.
; ------------------------------------------------------------

DATE_YEAR_C             EQU     5035

Glue_DateCalc:
        LD      HL,(T_STATE)
        LD      (DIVQ),HL
        LD      HL,(T_STATE+2)
        LD      (DIVQ+2),HL
        LD      DE,1440
        CALL    DIV32_16                        ; DIVQ = day number D
        LD      HL,(DIVQ)
        LD      DE,DATE_YEAR_C
        ADD     HL,DE
        LD      (DIVQ),HL
        LD      HL,(DIVQ+2)
        LD      DE,0
        ADC     HL,DE
        LD      (DIVQ+2),HL                     ; DIVQ = D + C
        LD      HL,DIVQ
        LD      DE,Date_D
        LD      BC,4
        LDIR
        LD      IX,DIVQ
        LD      B,5
.sh:    SLA     (IX+0)
        RL      (IX+1)
        RL      (IX+2)
        RL      (IX+3)
        DJNZ    .sh                             ; DIVQ = (D + C) * 32
        LD      HL,Date_D
        LD      DE,DIVQ
        LD      B,4
        OR      A
.ad:    LD      A,(DE)
        ADC     A,(HL)
        LD      (DE),A
        INC     HL
        INC     DE
        DJNZ    .ad                             ; DIVQ = (D + C) * 33
        LD      DE,12053
        CALL    DIV32_16                        ; DIVQ = years counted, HL = remainder
        PUSH    HL
        LD      HL,(DIVQ)
        INC     HL
        LD      (Date_Year),HL
        POP     HL
        LD      (DIVQ),HL
        LD      HL,0
        LD      (DIVQ+2),HL
        LD      DE,33
        CALL    DIV32_16                        ; DIVQ = day of year, 0..365
        LD      HL,(DIVQ)
        LD      B,0
        LD      DE,28
.mo:    OR      A
        SBC     HL,DE
        JR      C,.mdone
        INC     B
        JR      .mo
.mdone: ADD     HL,DE                           ; HL = day index in the month
        LD      A,L
        INC     A
        LD      (Date_Day),A
        LD      A,B
        CP      13
        JR      NC,.yd
        INC     A
        JR      .st
.yd:    XOR     A                               ; 13 whole months used: Year Day or Leap Day
.st:    LD      (Date_Month),A
        RET

Date_D:                 DEFB    0,0,0,0
Date_Year:              DEFW    0
Date_Month:             DEFB    0
Date_Day:               DEFB    0

; ------------------------------------------------------------
; Sleep (merge step 5). Keys C, V, B, N (once per press) jump the game clock forward:
;   C catnap 20 minutes, V snooze 1 hour, B 4 hours, N 8 hours.
; The jump is made in steps, one per pass of Development_Idle, each followed by a redraw,
; so the light sweeps instead of snapping. Keys are ignored while a sleep is running.
; ------------------------------------------------------------

; Called once per pass of Development_Idle, after Development_ClockStep.
Glue_SleepStep:
        CALL    Glue_ReadSleepKeys              ; A = keys down
        LD      B,A
        LD      A,(Glue_SleepPrev)
        CPL
        AND     B
        LD      C,A                             ; C = keys newly pressed
        LD      A,B
        LD      (Glue_SleepPrev),A
        LD      HL,(Glue_SleepLeft)
        LD      A,H
        OR      L
        JR      NZ,Glue_Sleep_Run
        LD      A,C
        OR      A
        RET     Z                               ; nothing pressed
        LD      HL,Glue_SleepTable
.find:  SRL     A                               ; lowest newly pressed key picks the length
        JR      C,.found
        INC     HL
        INC     HL
        INC     HL
        INC     HL
        JR      .find
.found: LD      E,(HL)
        INC     HL
        LD      D,(HL)
        INC     HL
        LD      (Glue_SleepLeft),DE
        LD      E,(HL)
        INC     HL
        LD      D,(HL)
        LD      (Glue_SleepStepLen),DE
        RET

; A sleep is running: advance by one step (the last step may be shorter) and ask for a redraw.
Glue_Sleep_Run:
        LD      DE,(Glue_SleepStepLen)
        OR      A
        SBC     HL,DE                           ; HL = left - step
        JR      NC,.full
        ADD     HL,DE                           ; HL = left
        LD      D,H
        LD      E,L                             ; DE = the last, shorter step
        LD      HL,0
.full:  LD      (Glue_SleepLeft),HL
        LD      (Glue_SleepAdd),DE
        LD      HL,Glue_SleepAdd
        CALL    Clock_AdvanceBy                 ; four-byte minutes; high word stays 0
        LD      HL,(T_STATE)
        LD      (Development_LastMinute),HL     ; this jump is not a second "minute changed"
        LD      A,1
        LD      (Development_Redraw),A
        RET

; Out: A bit 0 = C, bit 1 = V, bit 2 = B, bit 3 = N (1 = down).
Glue_ReadSleepKeys:
        LD      D,0
        LD      BC,$FEFE
        IN      A,(C)
        CPL                                     ; 1 = pressed
        BIT     3,A                             ; C
        JR      Z,.v
        SET     0,D
.v:     BIT     4,A                             ; V
        JR      Z,.b
        SET     1,D
.b:     LD      BC,$7FFE
        IN      A,(C)
        CPL
        BIT     4,A                             ; B
        JR      Z,.n
        SET     2,D
.n:     BIT     3,A                             ; N
        JR      Z,.done
        SET     3,D
.done:
        IF DEBUG_KEYS
        LD      BC,$7FFE
        IN      A,(C)
        CPL
        BIT     2,A                             ; M  (test key: +1 day)
        JR      Z,.j
        SET     4,D
.j:     LD      BC,$BFFE
        IN      A,(C)
        CPL
        BIT     3,A                             ; J  (test key: +7 days)
        JR      Z,.k
        SET     5,D
.k:     BIT     2,A                             ; K  (test key: +28 days)
        JR      Z,.end
        SET     6,D
        ENDIF
.end:   LD      A,D
        RET

Glue_SleepTable:
        DEFW    20,2                            ; C: 20 minutes, 2 per step   (10 steps)
        DEFW    60,4                            ; V: 1 hour, 4 per step       (15 steps)
        DEFW    240,15                          ; B: 4 hours, 15 per step     (16 steps)
        DEFW    480,30                          ; N: 8 hours, 30 per step     (16 steps)
        IF DEBUG_KEYS
        DEFW    1440,90                         ; M: 1 day, 90 per step       (16 steps)  test key
        DEFW    10080,630                       ; J: 7 days, 630 per step     (16 steps)  test key
        DEFW    40320,2520                      ; K: 28 days = one month      (16 steps)  test key
        ENDIF
Glue_SleepLeft:         DEFW    0
Glue_SleepStepLen:      DEFW    0
Glue_SleepPrev:         DEFB    0
Glue_SleepAdd:          DEFW    0,0

; ------------------------------------------------------------
; The Sun and the light (merge step 6).
; Glue_SunUpdate runs once per game minute (and after each sleep step): it caches the Sun's altitude and azimuth
; (tenths of a degree) and the solar minute of day, then blends the palette.
; Light: altitude below -12 deg = Night; -12..0 deg = Night -> Dawn (morning) or Dusk (afternoon);
;        0..+15 deg = Dawn/Dusk -> Day; above +15 deg = Day.
; The blend is done per colour channel in 0..7 space: out = (a * (32 - t) + b * t + 16) / 32, t = 0..32.
; ------------------------------------------------------------

LIGHT_NIGHT_ALT         EQU     120             ; tenths of a degree below the horizon where full night begins
LIGHT_DAY_ALT           EQU     150             ; tenths of a degree above the horizon where full day is reached

Glue_SunUpdate:
        CALL    Site_Update                     ; the site from the camera position (runtime.asm)
        CALL    ENG_SUN                         ; HL = altitude, DE = azimuth, A = 0
        OR      A
        RET     NZ                              ; keep the old values if the call failed
        LD      (Glue_SunAlt),HL
        LD      (Glue_SunAz),DE
        LD      HL,(SG_AZ)                      ; the same azimuth as angle16, for the glare
        LD      (Glue_SunAz16),HL
        LD      HL,(SG_ALT)                     ; and the altitude as angle16, for the sky drawing
        LD      (Glue_SunAlt16),HL
        CALL    ENG_SOLAR
        LD      (Glue_SolarMin),HL
        CALL    Glue_MoonCheck                  ; the Moon: every 10 game minutes
        CALL    Glue_StarCheck                  ; the stars: a job every GLUE_STAR_EVERY game minutes while it is dark (and at start-up)
        CALL    Glue_PlanetCheck                ; the planets: every 10 game minutes
        CALL    Glue_SlopeWeights               ; the light's direction for the slope shading

Glue_LightUpdate:
        LD      HL,(Glue_SunAlt)
        BIT     7,H
        JR      NZ,.below
        ; above the horizon: Dawn/Dusk -> Day, t = alt * 32 / LIGHT_DAY_ALT (capped)
        LD      DE,LIGHT_DAY_ALT
        PUSH    HL
        OR      A
        SBC     HL,DE
        POP     HL
        JR      C,.ab
        LD      HL,LIGHT_DAY_ALT
.ab:    ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL                           ; * 32
        CALL    Glue_Div                        ; HL = t (DE = LIGHT_DAY_ALT still)
        LD      C,L
        CALL    Glue_TwilightPhase              ; A = Dawn or Dusk
        LD      D,A
        LD      E,LIGHTING_PHASE_DAY
        JR      .apply
.below: ; below the horizon: Night -> Dawn/Dusk, t = (alt + LIGHT_NIGHT_ALT) * 32 / LIGHT_NIGHT_ALT
        LD      DE,LIGHT_NIGHT_ALT
        ADD     HL,DE
        BIT     7,H
        JR      Z,.bl
        LD      HL,0                            ; deeper than -12 deg: night
.bl:    ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL                           ; * 32
        CALL    Glue_Div                        ; HL = t (DE = LIGHT_NIGHT_ALT still)
        LD      C,L
        CALL    Glue_TwilightPhase
        LD      E,A
        LD      D,LIGHTING_PHASE_NIGHT
.apply: ; D = phase A, E = phase B, C = t (0..32).  Nothing to do if it is the same as last time.
        LD      A,D                             ; how dark it is (for the moonlight): 32 - t on the night side, else 0
        CP      LIGHTING_PHASE_NIGHT
        LD      A,0
        JR      NZ,.nn
        LD      A,32
        SUB     C
.nn:    LD      (Glue_Night),A
        LD      HL,Glue_LightKey
        LD      A,(HL)
        CP      D
        JR      NZ,.go
        INC     HL
        LD      A,(HL)
        CP      E
        JR      NZ,.go
        INC     HL
        LD      A,(HL)
        CP      C
        RET     Z
.go:    LD      HL,Glue_LightKey
        LD      (HL),D
        INC     HL
        LD      (HL),E
        INC     HL
        LD      (HL),C
        ; the phase name shown in the debug text: whichever keyframe has more than half the weight
        LD      A,C
        CP      16
        LD      A,D
        JR      C,.name
        LD      A,E
.name:  LD      (Lighting_Phase),A
        LD      A,32
        SUB     C
        LD      (Glue_BlendU),A
        LD      A,C
        LD      (Glue_BlendT),A
        ; the four colour-block addresses
        LD      A,(Glue_LightKey)
        CALL    Glue_PhaseEntry
        LD      E,(HL)
        INC     HL
        LD      D,(HL)
        INC     HL
        LD      (Glue_SkyA),DE
        LD      E,(HL)
        INC     HL
        LD      D,(HL)
        LD      (Glue_TerA),DE
        LD      A,(Glue_LightKey+1)
        CALL    Glue_PhaseEntry
        LD      E,(HL)
        INC     HL
        LD      D,(HL)
        INC     HL
        LD      (Glue_SkyB),DE
        LD      E,(HL)
        INC     HL
        LD      D,(HL)
        LD      (Glue_TerB),DE
        LD      A,$FF
        LD      (Glue_HorizonKey),A             ; the sky and the haze are redone by Glue_HorizonUpdate
        LD      HL,(Glue_TerA)
        LD      DE,(Glue_TerB)
        LD      A,PALETTE_TERRAIN_FIRST_INDEX
        LD      B,GLUE_LIGHT_COUNT                      ; light levels 0..4 only
        JP      Glue_BlendBlock

; Out: A = Dawn before solar noon, Dusk after it.  Clobbers HL, DE.
Glue_TwilightPhase:
        LD      HL,(Glue_SolarMin)
        LD      DE,720
        OR      A
        SBC     HL,DE
        LD      A,LIGHTING_PHASE_DAWN
        RET     C
        LD      A,LIGHTING_PHASE_DUSK
        RET

; A = phase id -> HL = Lighting_PhaseTable + 4 * A (sky colours, then terrain colours).  Clobbers A.
Glue_PhaseEntry:
        ADD     A,A
        ADD     A,A
        LD      HL,Lighting_PhaseTable
        ADD     A,L
        LD      L,A
        RET     NC
        INC     H
        RET

; HL = HL / DE (16-bit).  Clobbers AF, HL; keeps DE.
Glue_Div:
        LD      (DIVQ),HL
        LD      HL,0
        LD      (DIVQ+2),HL
        CALL    DIV32_16
        LD      HL,(DIVQ)
        RET

; One colour channel: in D = a, E = b (0..7); out A = (a * (32 - t) + b * t + 16) / 32.
; Uses Glue_BlendT and Glue_BlendU = 32 - t.  The sum never exceeds 240, so it fits one byte.
Glue_Mix:
        LD      A,E
        LD      (Glue_MixB),A
        LD      A,(Glue_BlendU)
        LD      E,A
        MUL     D,E                             ; DE = a * (32 - t)
        LD      A,E
        LD      (Glue_MixP),A
        LD      A,(Glue_MixB)
        LD      D,A
        LD      A,(Glue_BlendT)
        LD      E,A
        MUL     D,E                             ; DE = b * t
        LD      A,(Glue_MixP)
        ADD     A,E
        ADD     A,16
        RLCA
        RLCA
        RLCA
        AND     7                               ; / 32
        RET

; Glue_BlendBlock: blend two colour blocks and stream the result to the Layer 2 first palette.
;   A = first palette index, B = number of entries, HL = colours A, DE = colours B
;   (2 bytes per colour, as palette_data.asm), weights in Glue_BlendT / Glue_BlendU.
; Same register protocol as Palette_LoadBlock ($43, $40, $44); interrupts are held off only around each
; register sequence, so the frame counter does not lose ticks.  Clobbers AF, BC, DE, HL, IX; keeps IY.
Glue_BlendBlock:
        LD      (Glue_BlendFirst),A
        LD      (Snow_Index),A
        LD      A,B
        LD      (Glue_BlendCount),A
        PUSH    HL
        POP     IX                              ; IX = colours A
        PUSH    IY
        PUSH    DE
        POP     IY                              ; IY = colours B
        DI
        LD      BC,PALETTE_NEXTREG_SELECT
        LD      A,$43
        OUT     (C),A
        INC     B
        IN      A,(C)
        LD      (Glue_PalCtl),A                 ; save the control register
        LD      A,$10
        OUT     (C),A                           ; first Layer 2 palette, auto-increment
        DEC     B
        LD      A,$40
        OUT     (C),A
        INC     B
        IN      A,(C)
        LD      (Glue_PalIdx),A                 ; save the palette index
        DEC     B
        LD      A,$40
        OUT     (C),A
        INC     B
        LD      A,(Glue_BlendFirst)
        OUT     (C),A                           ; first entry to write
        EI
Glue_Blend_Col:
        ; red
        LD      A,(IX+0)
        RLCA
        RLCA
        RLCA
        AND     7
        LD      D,A
        LD      A,(IY+0)
        RLCA
        RLCA
        RLCA
        AND     7
        LD      E,A
        CALL    Cloud_Mix
        RRCA
        RRCA
        RRCA
        AND     $E0                             ; red << 5
        LD      (Glue_OutByte),A
        ; green
        LD      A,(IX+0)
        RRCA
        RRCA
        AND     7
        LD      D,A
        LD      A,(IY+0)
        RRCA
        RRCA
        AND     7
        LD      E,A
        CALL    Cloud_Mix
        ADD     A,A
        ADD     A,A                             ; green << 2
        LD      E,A
        LD      A,(Glue_OutByte)
        OR      E
        LD      (Glue_OutByte),A
        ; blue (3 bits: two in byte 1, one in byte 2)
        LD      A,(IX+0)
        AND     3
        ADD     A,A
        LD      D,A
        LD      A,(IX+1)
        AND     1
        OR      D
        LD      D,A
        LD      A,(IY+0)
        AND     3
        ADD     A,A
        LD      E,A
        LD      A,(IY+1)
        AND     1
        OR      E
        LD      E,A
        CALL    Cloud_Mix
        LD      E,A                             ; blue, 0..7
        SRL     A
        LD      D,A
        LD      A,(Glue_OutByte)
        OR      D                               ; byte 1 = RRRGGGBB
        LD      D,A
        CALL    Snow_Apply
        DI
        DEC     B
        LD      A,$44
        OUT     (C),A                           ; select the 9-bit colour register
        INC     B
        LD      A,D
        OUT     (C),A
        LD      A,E
        AND     1
        OUT     (C),A                           ; byte 2 = blue bit 0
        EI
        INC     IX
        INC     IX
        INC     IY
        INC     IY
        LD      A,(Glue_BlendCount)
        DEC     A
        LD      (Glue_BlendCount),A
        JP      NZ,Glue_Blend_Col               ; (the loop is over 130 bytes: too far for JR)
        DI
        DEC     B
        LD      A,$40
        OUT     (C),A
        INC     B
        LD      A,(Glue_PalIdx)
        OUT     (C),A                           ; restore the palette index
        DEC     B
        LD      A,$43
        OUT     (C),A
        INC     B
        LD      A,(Glue_PalCtl)
        OUT     (C),A                           ; restore the control register
        EI
        POP     IY
        XOR     A
        RET

; The cache: one Sun calculation per game minute.
Glue_SunAlt:            DEFW    0               ; signed tenths of a degree
Glue_SunAz:             DEFW    0               ; tenths of a degree, 0..3599
Glue_SolarMin:          DEFW    0               ; local solar minute of day
Glue_LightKey:          DEFB    $FF,$FF,$FF     ; phase A, phase B, t of the palette on screen
Glue_BlendT:            DEFB    0
Glue_BlendU:            DEFB    0
Glue_BlendCount:        DEFB    0
Glue_BlendFirst:        DEFB    0
Glue_MixB:              DEFB    0
Glue_MixP:              DEFB    0
Glue_OutByte:           DEFB    0
Glue_PalCtl:            DEFB    0
Glue_PalIdx:            DEFB    0
Glue_SkyA:              DEFW    0
Glue_SkyB:              DEFW    0
Glue_TerA:              DEFW    0
Glue_TerB:              DEFW    0

