; glue_cold.asm: glue code in page 44 (slot 1).  It is only visible while that page is mapped:
; call it only from under Palette_SunUpdate.  It must not draw or map slot 1.

; Called from Glue_SunUpdate (once per game minute): choose the light and set Glue_LightWE / Glue_LightWN.
Glue_SlopeWeights:
        LD      HL,(Glue_SunAlt)
        LD      DE,(Glue_SunAz16)
        LD      BC,60
        ADD     HL,BC
        BIT     7,H
        JR      Z,.sun                          ; the Sun is above -6 degrees: it is the light
        LD      HL,(Glue_MoonAlt)
        BIT     7,H
        JR      NZ,.sun                         ; the Moon is below the horizon too: keep the Sun's direction
        LD      DE,(Glue_MoonAz16)
        JR      .have
.sun:   LD      HL,(Glue_SunAlt)
.have:  BIT     7,H
        JR      Z,.up
        LD      HL,0                            ; below the horizon: elevation 0
.up:    LD      (Glue_SlopeAz),DE
        ; elevation as angle16 = tenths * 4096 / 225
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL                           ; tenths * 16 (at most 14400)
        LD      (DIVQ+1),HL                     ; DIVQ = tenths * 16 * 256 = tenths * 4096
        XOR     A
        LD      (DIVQ),A
        LD      (DIVQ+3),A
        LD      DE,225
        CALL    DIV32_16
        LD      HL,(DIVQ)
        LD      (Glue_SlopeEl),HL
        LD      A,6
        LD      B,ENG_A_PAGE
        CALL    MMU_MapPage
        OR      A
        RET     NZ
        LD      HL,(Glue_SlopeEl)
        CALL    COS16
        LD      (Glue_SlopeCos),HL              ; cos(elevation), Q15
        LD      HL,(Glue_SlopeAz)
        CALL    SIN16                           ; east component of the direction to the light
        LD      DE,(Glue_SlopeCos)
        CALL    MULQ15
        CALL    Glue_ToWeight
        LD      (Glue_LightWE),A
        LD      HL,(Glue_SlopeAz)
        CALL    COS16                           ; north component
        LD      DE,(Glue_SlopeCos)
        CALL    MULQ15
        CALL    Glue_ToWeight
        LD      (Glue_LightWN),A
        JP      MMU_RestorePage                 ; slot 6 back to the terrain

; HL = signed Q15 -> A = -(HL * 90 / 32768) as a signed byte (-90..90).  Clobbers BC, DE, HL.
Glue_ToWeight:
        LD      A,H
        LD      C,0
        BIT     7,A
        JR      Z,.p
        NEG
        INC     C
.p:     LD      D,A
        LD      E,90
        MUL     D,E
        SLA     E
        RL      D
        LD      A,D                             ; |value| * 90 / 32768 (|H| * 90 / 128)
        BIT     0,C
        RET     NZ                              ; value < 0: weight = +|..|
        NEG
        RET

