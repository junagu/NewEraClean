; runtime.asm - slot 3 (bank 5), the modules that sit above the engine: the stats module at $7A00 (frame-time readout,
; clock pause and speed keys, pitch keys) and our own frame interrupt at $7E00 (IM 2). Formerly stats.asm and
; interrupt.asm, included in this order from development.asm: interrupt first, then stats.
; ============================== (was interrupt.asm) ==============================
; ============================================================
; interrupt.asm - our own 50 Hz frame interrupt (IM 2), slot 3 (bank 5), $7E00-$7FFF.
; Included by development.asm after engine.asm.
;
; Why: the ROM handler lives in slots 0/1, which the renderers map to Layer 2 banks, so every
; routine that draws had to run with DI and the frames that came meanwhile were lost (the clock
; stopped while you moved). This handler is in RAM and touches nothing but its own counter, so
; it can run whatever is mapped at $0000-$3FFF. It switches to its own small stack first, so it
; is also safe while a routine uses SP as a fill pointer.
;
; IM 2 reads the vector at I*256 + (byte on the bus). The bus byte is not known for sure
; (it is $FF unless the hardware IM 2 mode is on), so the table is 257 bytes that are all
; IRQ_VEC: whatever the byte, the vector is IRQ_VEC*257 = $7F7F, where Irq_Handler sits.
; ============================================================

IRQ_TABLE_HI    EQU     $7E                     ; I register: table at $7E00..$7F00
IRQ_VEC         EQU     $7F                     ; every table byte; handler at $7F7F (not inside the table)

        ORG     $7E00
Irq_Table:
        DEFS    257,IRQ_VEC

Irq_Frames:     DEFW    0                       ; frames since Irq_Install (wraps at 65536, 21.8 minutes)
Irq_SaveSP:     DEFW    0
Irq_StackBase:  DEFS    16                      ; the handler's own stack (it uses 4 bytes)
Irq_StackTop:

; Switches to IM 2 with interrupts on. Call once, early. Clobbers AF, HL.
Irq_Install:
        DI
        LD      HL,0
        LD      (Irq_Frames),HL
        LD      A,IRQ_TABLE_HI
        LD      I,A
        IM      2
        EI
        RET

; Rain. It lives here because the interrupt runs whatever is paged in. It writes the sprites through
; NextRegs only, so it does not disturb a sprite upload through port $303B that it interrupts.
RAIN_SPRITE     EQU     18                      ; first sprite and the pattern (0..17 = mini map)
RAIN_COUNT      EQU     24
RAIN_HEIGHT     EQU     192
RAIN_SPEED      EQU     6                       ; lines per video frame

Rain_On:        DEFB    0
Rain_Phase:     DEFB    0                       ; y of the first near drop
Rain_FarPhase:  DEFB    0                       ; ... and of the first far one
RAIN_FAR_SPEED  EQU     3                       ; far layer, lines per video frame

; From Irq_Handler (which has saved AF and HL) and from Rain_Start (under DI).
; A drop's position is worked out from the phase and its number, so there are no tables:
; x = its own start + y * slope / 256, mirrored to lean the other way.
Rain_Tick:
        PUSH    BC
        PUSH    DE
        NEXTREG $34,RAIN_SPRITE
        LD      HL,Rain_Phase
        LD      E,31                            ; x of the first drop
Rain_SetSpeed:                                  ; patched by Snow_Fall
        LD      A,RAIN_SPEED
        CALL    Rain_Layer
        NEXTREG $34,RAIN_SPRITE + RAIN_COUNT
        LD      HL,Rain_FarPhase
        LD      E,151
Rain_SetFarSpeed:
        LD      A,RAIN_FAR_SPEED
        JP      Rain_Tail

; In: A = speed, HL = phase, E = x start. The first sprite is already selected.
Rain_Layer:
        ADD     A,(HL)
        CP      RAIN_HEIGHT
        JR      C,Rain_Store
        SUB     RAIN_HEIGHT
Rain_Store:
        LD      (HL),A
        LD      L,A                             ; L = y
        LD      H,E                             ; H = x before the lean
        LD      BC,RAIN_COUNT * 256 + 97        ; B = drops, C = x step
Rain_Drop:
        LD      D,L
Rain_SetSlope:
        LD      E,0                             ; patched by Wind_Apply
        MUL     D,E
        LD      A,D
        ADD     A,H
Rain_SetMirror:
        XOR     0                               ; patched: $FF = lean left
        CP      241                             ; 16 wide: further right it covers the mini map
        JR      C,Rain_PutX
        SUB     241
Rain_PutX:
        NEXTREG $35,A                           ; x
        LD      A,L
        NEXTREG $76,A                           ; y, then on to the next sprite
        ADD     A,53                            ; next drop's y
        CP      RAIN_HEIGHT
        JR      C,Rain_Next
        SUB     RAIN_HEIGHT
Rain_Next:
        LD      L,A
        LD      A,H
        ADD     A,C
        LD      H,A
        LD      A,C
        ADD     A,38
        LD      C,A
        DJNZ    Rain_Drop
        RET

        ASSERT  $ <= $7F7F, "Irq_Install runs into the handler address"
        ORG     $7F7F
Irq_Handler:
        LD      (Irq_SaveSP),SP
        LD      SP,Irq_StackTop
        PUSH    AF
        PUSH    HL
        LD      HL,(Irq_Frames)
        INC     HL
        LD      (Irq_Frames),HL
        LD      A,(Rain_On)
        OR      A
        CALL    NZ,Rain_Tick
        POP     HL
        POP     AF
        LD      SP,(Irq_SaveSP)
        EI
        RETI
; The end of Rain_Tick (no room for it below the handler). In: as for Rain_Layer, far layer.
; The distant snow then takes over the second half of the far sprites.
Rain_Tail:
        CALL    Rain_Layer
        LD      A,(Rain_Deep)
        OR      A
        JR      Z,Rain_TailOut
        NEXTREG $34,RAIN_SPRITE + RAIN_COUNT + RAIN_COUNT / 2
        LD      HL,Rain_DeepPhase
        ADD     A,(HL)
        CP      RAIN_HEIGHT
        JR      C,Rain_DeepStore
        SUB     RAIN_HEIGHT
Rain_DeepStore:
        LD      (HL),A
        LD      L,A
        LD      H,89                            ; x of the first flake
        LD      BC,RAIN_COUNT / 2 * 256 + 97
        CALL    Rain_Drop
Rain_TailOut:
        POP     DE
        POP     BC
        RET
Rain_Deep:      DEFB    0                       ; speed of the distant snow, 0 = none
Rain_DeepPhase: DEFB    0

Irq_End:
        ASSERT  Irq_Handler == IRQ_VEC * 257, "handler must sit at the address every table byte points to"
        ASSERT  Irq_Table / 256 == IRQ_TABLE_HI, "table is not on the page the I register names"
        ASSERT  Irq_End <= $8000, "interrupt module runs into the terrain code at $8000"
        DISPLAY "Interrupt module: ", /A, Irq_Table, " to ", /A, Irq_End

; ============================== (was stats.asm) ==============================
; ============================================================
; stats.asm - frame-time readout and clock pause / speed keys. Slot 3 (bank 5), $7A00-$7DFF.
; Included by development.asm after interrupt.asm.
;
; Stamps come from Irq_Frames (our own frame counter): whole frames, 0 = under one frame. Spans are clamped to 255.
;   Stats_Init        start-up: first stamp (after loading, so the load is not counted)
;   Stats_IdleStart   in Development_Idle, right after the HALT          \ w = the work done in the pass
;   Stats_IdleEnd     at the end of the pass (keeps every register)      /   (the wait is not counted); maximum kept
;   Stats_FrameStart  top of Development_Frame
;   Stats_FrameSky    after the sky and sky objects        s
;   Stats_FramePass1  mesh: pass 1 done (sampled, projected)  p
;   Stats_FramePass2  mesh: smoothing done, pass 2 starts     z
;   Stats_FrameMesh   after the mesh                      d
;   Stats_FrameEnd    after Renderer_Flip                 t (text + the wait for the frame); updates the maxima
;   Stats_KeyStep     once per idle pass: Y pause, W slower, E faster, S reset the maxima
;   Stats_Draw        from Development_DrawText: the three text rows
; Glue's Development_ClockStep reads Stats_ClockPaused and Stats_ClockShift (elapsed frames << shift).
; ============================================================

STATS_SHIFT_MAX         EQU     6               ; x64
PITCH_STEP              EQU     4               ; rows per step (even: the sky is filled two rows at a time)
PITCH_MAX               EQU     40              ; rows up or down (about 32 degrees)

        ORG     $7A00

        IF DEBUG_STATS
Stats_Init:
        CALL    Development_ReadFrames          ; DE = frames
        LD      (Stats_T3),DE
        RET

; In: HL = start stamp, DE = end stamp. Out: A = end - start, clamped to 255. Clobbers HL.
Stats_Span:
        EX      DE,HL                           ; HL = end, DE = start
        OR      A
        SBC     HL,DE
        LD      A,H
        OR      A
        LD      A,L
        RET     Z
        LD      A,255
        RET

Stats_IdleStart:
        CALL    Development_ReadFrames
        LD      (Stats_W0),DE
        RET

Stats_IdleEnd:
        PUSH    AF
        PUSH    BC
        PUSH    DE
        PUSH    HL
        CALL    Development_ReadFrames
        LD      HL,(Stats_W0)
        CALL    Stats_Span
        LD      (Stats_W),A
        LD      HL,Stats_MaxW
        CP      (HL)                            ; carry if below the maximum
        JR      C,Stats_IdleEnd_Keep
        LD      (HL),A
Stats_IdleEnd_Keep:
        POP     HL
        POP     DE
        POP     BC
        POP     AF
        RET

Stats_FrameStart:
        CALL    Development_ReadFrames
        LD      (Stats_T0),DE
        RET

Stats_FrameSky:
        PUSH    AF
        PUSH    BC
        PUSH    DE
        PUSH    HL
        CALL    Development_ReadFrames
        LD      (Stats_T1),DE
        LD      HL,(Stats_T0)
        CALL    Stats_Span
        LD      (Stats_S),A
        POP     HL
        POP     DE
        POP     BC
        POP     AF
        RET

Stats_FramePass1:
        PUSH    AF
        PUSH    BC
        PUSH    DE
        PUSH    HL
        CALL    Development_ReadFrames
        LD      (Stats_Tp1),DE
        LD      HL,(Stats_T1)
        CALL    Stats_Span
        LD      (Stats_P),A
        POP     HL
        POP     DE
        POP     BC
        POP     AF
        RET

Stats_FramePass2:
        PUSH    AF
        PUSH    BC
        PUSH    DE
        PUSH    HL
        CALL    Development_ReadFrames
        LD      (Stats_Tp2),DE
        LD      HL,(Stats_Tp1)
        CALL    Stats_Span
        LD      (Stats_Z),A
        POP     HL
        POP     DE
        POP     BC
        POP     AF
        RET

Stats_FrameMesh:
        PUSH    AF
        PUSH    BC
        PUSH    DE
        PUSH    HL
        CALL    Development_ReadFrames
        LD      (Stats_T2),DE
        LD      HL,(Stats_Tp2)
        CALL    Stats_Span
        LD      (Stats_D),A
        POP     HL
        POP     DE
        POP     BC
        POP     AF
        RET

Stats_FrameEnd:
        CALL    Development_ReadFrames
        LD      (Stats_T3),DE
        LD      HL,(Stats_T2)
        CALL    Stats_Span
        LD      (Stats_T),A
        LD      HL,Stats_S                      ; the five frame spans s p z d t ...
        LD      DE,Stats_MaxS                   ; ... against their maxima
        LD      B,5
Stats_Max_Loop:
        LD      A,(DE)
        CP      (HL)                            ; carry if the maximum is below this span
        JR      NC,Stats_Max_Keep
        LD      A,(HL)
        LD      (DE),A
Stats_Max_Keep:
        INC     HL
        INC     DE
        DJNZ    Stats_Max_Loop
        RET

        ELSE
Stats_Init:
Stats_IdleStart:
Stats_IdleEnd:
Stats_FrameStart:
Stats_FrameSky:
Stats_FramePass1:
Stats_FramePass2:
Stats_FrameMesh:
Stats_FrameEnd:
Stats_Draw:
        RET                             ; no readout in this build
        ENDIF
; Keys 7 (up), 6 (down), 0 (straight) in the half-row $EFFE (bit 3 = 7, bit 4 = 6, bit 0 = 0). A held key repeats once
; per idle pass. Pitch_Offset (signed rows, a multiple of PITCH_STEP, -PITCH_MAX..PITCH_MAX) moves the horizon to row
; 133 + offset: looking up moves it DOWN the screen. Asks for a redraw when it changes. Clobbers AF, BC, DE, HL.
Stats_PitchKeys:
        LD      BC,$EFFE
        IN      A,(C)
        CPL
        LD      B,A                             ; B = keys down
        LD      A,(Pitch_Offset)
        LD      C,A                             ; C = the new offset
        BIT     0,B                             ; 0: straight ahead
        JR      Z,Stats_Pitch_NotStraight
        LD      C,0
Stats_Pitch_NotStraight:
        BIT     3,B                             ; 7: look up
        JR      Z,Stats_Pitch_NotUp
        LD      A,C
        CP      PITCH_MAX
        JR      Z,Stats_Pitch_NotUp
        ADD     A,PITCH_STEP
        LD      C,A
Stats_Pitch_NotUp:
        BIT     4,B                             ; 6: look down
        JR      Z,Stats_Pitch_NotDown
        LD      A,C
        CP      256 - PITCH_MAX                 ; -PITCH_MAX as a byte
        JR      Z,Stats_Pitch_NotDown
        SUB     PITCH_STEP
        LD      C,A
Stats_Pitch_NotDown:
        LD      A,(Pitch_Offset)
        CP      C
        RET     Z                               ; no change
        LD      A,C
        LD      (Pitch_Offset),A
        LD      E,A
        ADD     A,A
        SBC     A,A
        LD      D,A                             ; DE = the offset, sign extended
        LD      HL,RENDER3D_HORIZON_Y
        ADD     HL,DE
        LD      (Renderer3D_Horizon),HL
        LD      A,1
        LD      (Development_Redraw),A
        RET

; Keys: Y (half-row $DFFE bit 4), W (half-row $FBFE bit 1), E ($FBFE bit 2), S ($FDFE bit 1). Once per press.
Stats_KeyStep:
        CALL    Stats_PitchKeys                 ; keys 7 6 0: look up, down, straight
        LD      D,0                             ; D = keys down: bit 0 W, 1 E, 2 Y, 3 S
        LD      BC,$FBFE
        IN      A,(C)
        CPL
        BIT     1,A
        JR      Z,Stats_Key_NoW
        SET     0,D
Stats_Key_NoW:
        BIT     2,A
        JR      Z,Stats_Key_NoE
        SET     1,D
Stats_Key_NoE:
        LD      BC,$DFFE
        IN      A,(C)
        CPL
        BIT     4,A
        JR      Z,Stats_Key_NoY
        SET     2,D
Stats_Key_NoY:
        IF DEBUG_KEYS && DEBUG_STATS
        LD      BC,$FDFE
        IN      A,(C)
        CPL
        BIT     1,A
        JR      Z,Stats_Key_NoS
        SET     3,D
Stats_Key_NoS:
        ENDIF
        LD      A,(Stats_KeyPrev)
        CPL
        AND     D
        LD      E,A                             ; E = keys newly pressed
        LD      A,D
        LD      (Stats_KeyPrev),A
        LD      A,E
        OR      A
        RET     Z

        LD      A,(Stats_ClockShift)
        BIT     0,E                             ; W: slower
        JR      Z,Stats_Key_NotSlower
        OR      A
        JR      Z,Stats_Key_NotSlower
        DEC     A
Stats_Key_NotSlower:
        BIT     1,E                             ; E: faster
        JR      Z,Stats_Key_NotFaster
        CP      STATS_SHIFT_MAX
        JR      NC,Stats_Key_NotFaster
        INC     A
Stats_Key_NotFaster:
        LD      (Stats_ClockShift),A
        BIT     2,E                             ; Y: pause or resume
        JR      Z,Stats_Key_NotPause
        LD      A,(Stats_ClockPaused)
        XOR     1
        LD      (Stats_ClockPaused),A
Stats_Key_NotPause:
        IF DEBUG_KEYS && DEBUG_STATS
        BIT     3,E                             ; S: reset the maxima
        JR      Z,Stats_Key_NotReset
        LD      HL,Stats_MaxW
        LD      DE,Stats_MaxW + 1
        LD      BC,5
        LD      (HL),0
        LDIR
Stats_Key_NotReset:
        ENDIF
        LD      A,1
        LD      (Development_Redraw),A          ; redraw to show the new rate or maxima
        RET

        IF DEBUG_STATS
; The three rows of text (from Development_DrawText, after the Moon line).
Stats_Draw:
        LD      A,DEVELOPMENT_TEXT_COLOUR
        CALL    Font_SetColour
        LD      HL,4
        LD      C,114
        CALL    Font_SetPosition
        LD      HL,Stats_TextClock
        CALL    Font_PrintString
        LD      A,(Stats_ClockPaused)
        OR      A
        JR      Z,Stats_Draw_Rate
        LD      HL,Stats_TextPaused
        CALL    Font_PrintString
        JR      Stats_Draw_Rows
Stats_Draw_Rate:
        LD      HL,Stats_TextX
        CALL    Font_PrintString
        LD      HL,1
        LD      A,(Stats_ClockShift)
        OR      A
        JR      Z,Stats_Draw_Num
        LD      B,A
Stats_Draw_Shift:
        ADD     HL,HL
        DJNZ    Stats_Draw_Shift
Stats_Draw_Num:
        CALL    Font_PrintNumber
Stats_Draw_Rows:
        LD      HL,Stats_TextF                  ; raw frame counter: 50 per second if no tick is lost
        CALL    Font_PrintString
        LD      HL,(Irq_Frames)
        CALL    Font_PrintNumber
        LD      HL,Stats_TextPitch
        CALL    Font_PrintString
        LD      A,(Pitch_Offset)
        LD      L,A
        BIT     7,A
        JR      Z,Stats_Draw_PitchNum
        NEG
        LD      L,A
        PUSH    HL
        LD      HL,Stats_TextMinus
        CALL    Font_PrintString
        POP     HL
Stats_Draw_PitchNum:
        LD      H,0
        CALL    Font_PrintNumber
        LD      HL,4
        LD      C,124
        CALL    Font_SetPosition
        LD      HL,Stats_TextFrames
        LD      DE,Stats_W
        CALL    Stats_PrintRow
        LD      HL,4
        LD      C,134
        CALL    Font_SetPosition
        LD      HL,Stats_TextMax
        LD      DE,Stats_MaxW
        ; falls into Stats_PrintRow

; In: HL = the row's first label, DE = six bytes (w s p z d t). Prints  label n " s" n " p" n " z" n " d" n " t" n.
Stats_PrintRow:
        LD      (Stats_RowPtr),DE
        CALL    Font_PrintString
        CALL    Stats_PrintNext
        LD      HL,Stats_TextS
        CALL    Font_PrintString
        CALL    Stats_PrintNext
        LD      HL,Stats_TextP
        CALL    Font_PrintString
        CALL    Stats_PrintNext
        LD      HL,Stats_TextZ
        CALL    Font_PrintString
        CALL    Stats_PrintNext
        LD      HL,Stats_TextD
        CALL    Font_PrintString
        CALL    Stats_PrintNext
        LD      HL,Stats_TextT
        CALL    Font_PrintString
Stats_PrintNext:                                ; prints the byte at Stats_RowPtr and steps on (the last call is a jump)
        LD      HL,(Stats_RowPtr)
        LD      A,(HL)
        INC     HL
        LD      (Stats_RowPtr),HL
        LD      L,A
        LD      H,0
        JP      Font_PrintNumber
        ENDIF

        IF DEBUG_STATS
Stats_TextClock:        DEFB    "Clock ",0
Stats_TextPaused:       DEFB    "paused",0
Stats_TextX:            DEFB    "x",0
Stats_TextFrames:       DEFB    "Frames w",0
Stats_TextMax:          DEFB    "Max    w",0
Stats_TextS:            DEFB    " s",0
Stats_TextP:            DEFB    " p",0
Stats_TextZ:            DEFB    " z",0
Stats_TextD:            DEFB    " d",0
Stats_TextT:            DEFB    " t",0
Stats_TextF:            DEFB    " f",0
Stats_TextPitch:        DEFB    " pitch ",0
Stats_TextMinus:        DEFB    "-",0
        ENDIF

Stats_ClockPaused:      DEFB    0
Stats_ClockShift:       DEFB    0               ; game speed x (1 << shift)
Stats_KeyPrev:          DEFB    0
        IF DEBUG_STATS
Stats_W:                DEFB    0               ; the six spans, in this order
Stats_S:                DEFB    0
Stats_P:                DEFB    0
Stats_Z:                DEFB    0
Stats_D:                DEFB    0
Stats_T:                DEFB    0
Stats_MaxW:             DEFB    0               ; and their maxima, same order
Stats_MaxS:             DEFB    0
Stats_MaxP:             DEFB    0
Stats_MaxZ:             DEFB    0
Stats_MaxD:             DEFB    0
Stats_MaxT:             DEFB    0
Stats_W0:               DEFW    0
Stats_T0:               DEFW    0
Stats_T1:               DEFW    0
Stats_Tp1:              DEFW    0
Stats_Tp2:              DEFW    0
Stats_T2:               DEFW    0
Stats_T3:               DEFW    0
Stats_RowPtr:           DEFW    0
        ENDIF
Pitch_Offset:           DEFB    0               ; signed rows the horizon is off its normal row (+ = looking up)
Renderer3D_Horizon:     DEFW    RENDER3D_HORIZON_Y  ; the horizon row now: 133 + Pitch_Offset (read by the mesh, sky and glue)
Stats_End:
        ASSERT  Stats_End <= $7E00, "stats module runs into the interrupt module at $7E00"
        DISPLAY "Stats module: ", /A, Stats_Init, " to ", /A, Stats_End

; ============================================================
; Site from the terrain position. Site_Update is called at the start of every Glue_SunUpdate: it reads the camera's
; absolute grid position, converts it to latitude and longitude, and when the camera has moved 10 km or more since the last
; time (or at the first call) hands the new site to the engine (ENG_SETSITE). The conversion is a quadratic fit to the
; Ordnance Survey projection over Britain, in integer arithmetic: within 0.02 degrees in latitude (2 km) and 0.06 degrees in
; longitude (4 km) over the land, far below what the sky can show.
;   p = (E - 7000) * 4  and  q = (N - 12500) * 2   (E and N in 50 m samples; signed Q15, p = 1.0 is 409.6 km)
;   angle16 = c0 + p * (a1 + a3 * q + a4 * p) + q * (a2 + a5 * q),   every product Q15: (x * y) / 32768 toward zero.
; After a change of site the Moon and planets are recalculated at once and a star job is due at the next check.
; ============================================================
SITE_P_ORIGIN           EQU     7000
SITE_Q_ORIGIN           EQU     12500
SITE_MOVE               EQU     200             ; samples (10 km)
SITE_RESUME             EQU     $               ; the main part continues here, after the stats module

; The arithmetic helpers sit in the gap between the engine and the stats module ($7A00); the rest follows the stats module.
        ORG     $7900
        ASSERT  ENGINE_END <= $7900, "the engine has grown into the site helpers at $7900"


; HL = |HL - DE|.
Site_AbsDiff:
        OR      A
        SBC     HL,DE
        RET     NC
        LD      A,L
        CPL
        LD      L,A
        LD      A,H
        CPL
        LD      H,A
        INC     HL
        RET

; DE = the word at HL; HL steps on by two.
Site_Rd:
        LD      E,(HL)
        INC     HL
        LD      D,(HL)
        INC     HL
        RET

; HL = HL * DE / 32768, both signed, the result truncated toward zero. Clobbers AF, BC, DE.
Site_MulQ15:
        LD      B,0                             ; bit 0 of B: the result is negative
        BIT     7,H
        JR      Z,Site_Mul_A
        LD      A,L
        CPL
        LD      L,A
        LD      A,H
        CPL
        LD      H,A
        INC     HL
        INC     B
Site_Mul_A:
        BIT     7,D
        JR      Z,Site_Mul_B
        LD      A,E
        CPL
        LD      E,A
        LD      A,D
        CPL
        LD      D,A
        INC     DE
        INC     B
Site_Mul_B:
        PUSH    BC                              ; keep the sign
        LD      B,H
        LD      C,L                             ; BC = |a|
        LD      HL,0
        LD      A,16
Site_Mul_Loop:
        BIT     0,E
        JR      Z,Site_Mul_NoAdd
        ADD     HL,BC
        JR      Site_Mul_Shift
Site_Mul_NoAdd:
        OR      A
Site_Mul_Shift:
        RR      H
        RR      L
        RR      D
        RR      E
        DEC     A
        JR      NZ,Site_Mul_Loop                ; HL:DE = |a| * |b|
        RL      D                               ; carry = bit 15 of the product
        ADC     HL,HL                           ; HL = the product / 32768
        POP     BC
        LD      A,B
        AND     1
        RET     Z
        LD      A,L
        CPL
        LD      L,A
        LD      A,H
        CPL
        LD      H,A
        INC     HL
        RET

Site_HelpEnd:
        ASSERT  Site_HelpEnd <= $7A00, "the site helpers run into the stats module at $7A00"

        ORG     SITE_RESUME

Site_Update:
        LD      A,(Renderer3D_Camera_X)
        LD      B,A
        LD      A,(Renderer3D_Camera_Y)
        LD      C,A
        CALL    Terrain_GetWorldXY              ; HL = easting, DE = northing, in 50 m samples
        LD      (Site_NowE),HL
        LD      (Site_NowN),DE
        LD      A,(Site_Valid)
        OR      A
        JR      Z,Site_Set                      ; the first time: always
        LD      DE,(Site_LastE)
        CALL    Site_AbsDiff                    ; HL = |easting - last|
        LD      DE,SITE_MOVE
        OR      A
        SBC     HL,DE
        JR      NC,Site_Set
        LD      HL,(Site_NowN)
        LD      DE,(Site_LastN)
        CALL    Site_AbsDiff
        LD      DE,SITE_MOVE
        OR      A
        SBC     HL,DE
        RET     C                               ; moved less than 10 km: the same site

Site_Set:
        LD      HL,(Site_NowE)
        LD      DE,-SITE_P_ORIGIN
        ADD     HL,DE
        ADD     HL,HL
        ADD     HL,HL
        LD      (Site_P),HL
        LD      HL,(Site_NowN)
        LD      DE,-SITE_Q_ORIGIN
        ADD     HL,DE
        ADD     HL,HL
        LD      (Site_Q),HL
        LD      HL,Site_CoefLat
        CALL    Site_Eval                       ; HL = latitude, angle16
        PUSH    HL
        LD      HL,Site_CoefLon
        CALL    Site_Eval                       ; HL = longitude, angle16
        EX      DE,HL                           ; DE = longitude
        POP     HL                              ; HL = latitude
        CALL    ENG_SETSITE
        OR      A
        RET     NZ                              ; the page could not be mapped: try again at the next game minute
        LD      HL,(Site_NowE)
        LD      (Site_LastE),HL
        LD      HL,(Site_NowN)
        LD      (Site_LastN),HL
        LD      A,1
        LD      (Site_Valid),A
        XOR     A
        LD      (Glue_MoonValid),A              ; the Moon and the planets were worked out for the old site
        LD      (Glue_PlanetValid),A
        LD      HL,(T_STATE)
        INC     HL
        LD      (Glue_StarT),HL                 ; "the last star job started in the future": the next check starts one at once
        RET

; HL -> six signed words c0 a1 a2 a3 a4 a5. Out: HL = c0 + p*(a1 + a3*q + a4*p) + q*(a2 + a5*q), all products Q15.
Site_Eval:
        CALL    Site_Rd
        LD      (Site_Acc),DE                   ; c0
        CALL    Site_Rd
        LD      (Site_T),DE                     ; a1
        CALL    Site_Rd
        LD      (Site_U),DE                     ; a2
        CALL    Site_Rd                         ; a3
        PUSH    HL
        EX      DE,HL
        LD      DE,(Site_Q)
        CALL    Site_MulQ15
        LD      DE,(Site_T)
        ADD     HL,DE
        LD      (Site_T),HL
        POP     HL
        CALL    Site_Rd                         ; a4
        PUSH    HL
        EX      DE,HL
        LD      DE,(Site_P)
        CALL    Site_MulQ15
        LD      DE,(Site_T)
        ADD     HL,DE
        LD      (Site_T),HL
        POP     HL
        CALL    Site_Rd                         ; a5
        EX      DE,HL
        LD      DE,(Site_Q)
        CALL    Site_MulQ15
        LD      DE,(Site_U)
        ADD     HL,DE
        LD      (Site_U),HL
        LD      HL,(Site_T)
        LD      DE,(Site_P)
        CALL    Site_MulQ15
        LD      DE,(Site_Acc)
        ADD     HL,DE
        LD      (Site_Acc),HL
        LD      HL,(Site_U)
        LD      DE,(Site_Q)
        CALL    Site_MulQ15
        LD      DE,(Site_Acc)
        ADD     HL,DE
        RET

; c0 a1 a2 a3 a4 a5 for latitude and longitude (angle16: 65536 = 360 degrees)
Site_CoefLat:           DEFW    10106,8,1339,3,-29,0
Site_CoefLon:           DEFW    -508,1188,-26,213,-1,-5

Site_Valid:             DEFB    0
Site_NowE:              DEFW    0
Site_NowN:              DEFW    0
Site_LastE:             DEFW    0
Site_LastN:             DEFW    0
Site_P:                 DEFW    0
Site_Q:                 DEFW    0
Site_Acc:               DEFW    0
Site_T:                 DEFW    0
Site_U:                 DEFW    0
Site_End:
        ASSERT  Site_End <= $7E00, "the site module runs into the interrupt module at $7E00"
        DISPLAY "Site helpers: ", /A, Site_AbsDiff, " to ", /A, Site_HelpEnd
        DISPLAY "Site module: ", /A, Site_Update, " to ", /A, Site_End
