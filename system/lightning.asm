; lightning.asm - included at the end of system/game.asm (page 45). Nothing here maps slot 1.
; Storms only (level 5). Distant: a double flicker in the sky just above the horizon, on one bearing;
; the land hides it, being opaque. Overhead (about 1 in 10): the whole sky and land flash.
; A flash holds the main loop for about a quarter of a second.
; Test key (DEBUG_KEYS, any cloud level): S = a strike, in turn distant (dead ahead) and overhead.

LIGHTNING_GLOW_ROWS     EQU     40              ; lines of glow above the horizon
LIGHTNING_LINES         EQU     142             ; copper lines built one by one (the horizon is never lower)

Lightning_Step:
        LD      A,(Cloud_On)
        OR      A
        JP      Z,.idle                         ; no copper sky
        IF DEBUG_KEYS
        LD      BC,$FDFE
        IN      A,(C)
        CPL
        AND     2                               ; S
        LD      HL,Lightning_KeyPrev
        CP      (HL)
        LD      (HL),A
        JR      Z,.auto
        OR      A
        JR      Z,.auto                         ; released
        LD      HL,Lightning_TestTurn
        LD      A,(HL)
        XOR     1
        LD      (HL),A
        JP      Z,Lightning_Overhead            ; every second press
        LD      A,(Renderer3D_Camera_Angle)
        JP      Lightning_Distant
        ENDIF
.auto:  LD      A,(Cloud_On)
        CP      5
        JP      NZ,.idle
        LD      A,(Weather_Auto)
        OR      A
        JR      Z,.thunder                      ; a storm chosen by hand is always thundery
        LD      HL,Weather_Period               ; automatic: about half the storm spells
        LD      A,(HL)
        INC     HL
        XOR     (HL)
        AND     2
        JP      NZ,.idle
.thunder:
        LD      A,(Lightning_Armed)
        OR      A
        JP      Z,.begin
        LD      HL,(Irq_Frames)
        LD      DE,(Lightning_Since)
        OR      A
        SBC     HL,DE                           ; frames waited
        LD      DE,(Lightning_Delay)
        SBC     HL,DE
        RET     C
        CALL    Lightning_Timer                 ; HL = a new random number
        LD      A,H
        CP      26                              ; about 1 in 10
        JP      C,Lightning_Overhead
        ; the cell drifts downwind, 3 units a strike, with a little scatter
        LD      A,L
        AND     7
        SUB     4
        LD      C,A
        LD      A,(Lightning_Bearing)
        ADD     A,C
        LD      C,A
        LD      A,(Wind_Dir)
        SWAPNIB
        ADD     A,128                           ; where the wind goes to
        SUB     C
        JR      Z,.aim
        BIT     7,A
        LD      A,3
        JR      Z,.turn
        LD      A,-3
.turn:  ADD     A,C
        LD      C,A
.aim:   LD      A,C
        LD      (Lightning_Bearing),A
        JP      Lightning_Distant
.begin: CALL    Lightning_Timer                 ; a new storm: wait first, and pick a bearing
        LD      A,H
        LD      (Lightning_Bearing),A
        LD      A,1
        LD      (Lightning_Armed),A
        RET
.idle:  XOR     A
        LD      (Lightning_Armed),A
        RET

; The next strike comes 20 to 61 seconds from now. Out: HL = random.
Lightning_Timer:
        LD      HL,(Irq_Frames)
        LD      (Lightning_Since),HL
        LD      DE,(Lightning_Seed)
        LD      A,L
        XOR     E
        LD      L,A
        LD      A,H
        XOR     D
        LD      H,A
        SET     0,L                             ; the generator must not start at 0
        CALL    Weather_Random
        CALL    Weather_Random
        LD      (Lightning_Seed),HL
        PUSH    HL
        LD      A,H
        AND     7
        LD      H,A
        LD      DE,1000
        ADD     HL,DE
        LD      (Lightning_Delay),HL
        POP     HL
        CALL    Weather_Random
        RET

; In: A = bearing of the strike (256 units a turn).
Lightning_Distant:
        LD      HL,Renderer3D_Camera_Angle
        SUB     (HL)
        ADD     A,40
        CP      81
        RET     NC                              ; not in view: nothing to see
        SUB     40
        LD      (Bolt_Rel),A
        CALL    Bolt_Prepare                    ; find the skyline and load the picture
        LD      E,1
        CALL    Lightning_Wait                  ; start on a new frame
        CALL    Lightning_List
        CALL    Bolt_Show
        LD      E,3
        CALL    Lightning_Wait
        CALL    Bolt_Hide
        CALL    Lightning_Sky
        LD      E,5
        CALL    Lightning_Wait
        CALL    Lightning_List
        CALL    Bolt_Show
        LD      E,4
        CALL    Lightning_Wait
        CALL    Bolt_Hide
        JP      Lightning_Sky

; The cloud copper list again, with the glow cut into its lines.
Lightning_List:
        NEXTREG $62,0
        NEXTREG $61,0
        LD      A,(Renderer3D_Horizon)
        SUB     32 + LIGHTNING_GLOW_ROWS        ; copper line 0 is screen row 32
        LD      (Lightning_Top),A
        LD      A,(Cloud_Shade)
        CALL    Cloud_Colour
        LD      C,A                             ; C = the sky's colour on this line
        LD      HL,Cloud_Bands
        LD      B,CLOUD_BAND_COUNT
        LD      E,0                             ; E = copper line
.line:  LD      A,E
        CP      (HL)
        JR      C,.glow
        INC     HL
        LD      A,(Cloud_Shade)
        ADD     A,(HL)
        CALL    Cloud_Colour
        LD      C,A
        INC     HL
        NEXTREG $60,$D0
        LD      A,E
        NEXTREG $60,A
        NEXTREG $60,$4A
        LD      A,C
        NEXTREG $60,A
        DEC     B
.glow:  LD      A,(Lightning_Top)               ; set the colour of the NEXT line, at the end of this one
        LD      D,A
        LD      A,E
        INC     A
        SUB     D                               ; next line, counted from the top of the glow
        CP      LIGHTNING_GLOW_ROWS
        JR      C,.bright
        JR      NZ,.next
        LD      D,C                             ; just below the glow: the sky again
        JR      .move
.bright:
        SRL     A
        SRL     A                               ; one colour for every four lines
        PUSH    HL
        LD      HL,Lightning_Shape
        ADD     HL,A
        LD      D,(HL)
        POP     HL
.move:  NEXTREG $60,$D0
        LD      A,E
        NEXTREG $60,A
        NEXTREG $60,$4A
        LD      A,D
        NEXTREG $60,A
.next:  INC     E
        LD      A,E
        CP      LIGHTNING_LINES
        JP      C,.line
.tail:  NEXTREG $60,$D0                         ; the bands below, as usual
        LD      A,(HL)
        NEXTREG $60,A
        INC     HL
        NEXTREG $60,$4A
        LD      A,(Cloud_Shade)
        ADD     A,(HL)
        CALL    Cloud_Colour
        NEXTREG $60,A
        INC     HL
        DJNZ    .tail
        NEXTREG $60,$FF
        NEXTREG $60,$FF
        NEXTREG $62,%11000000
        RET

; The ordinary sky again.
Lightning_Sky:
        NEXTREG $62,0
        LD      A,$80
        LD      (Cloud_Shade),A                 ; no such shade: load the copper again
        CALL    Cloud_Light
        NEXTREG $62,%11000000
        RET

Lightning_Overhead:
        LD      A,$43
        CALL    Cloud_ReadReg
        LD      (Lightning_Old43),A
        LD      A,$40
        CALL    Cloud_ReadReg
        LD      (Lightning_Old40),A
        NEXTREG $43,$10                         ; first Layer 2 palette
        LD      HL,Lightning_Pal                ; keep all 256 entries, 9 bits each
        LD      D,0
.save:  LD      A,D
        NEXTREG $40,A
        LD      A,$41
        CALL    Cloud_ReadReg
        LD      (HL),A
        INC     HL
        LD      A,$44
        CALL    Cloud_ReadReg
        LD      (HL),A
        INC     HL
        INC     D
        JR      NZ,.save
        LD      E,1
        CALL    Lightning_Wait
        CALL    Lightning_White
        LD      E,3
        CALL    Lightning_Wait
        CALL    Lightning_Normal
        LD      E,4
        CALL    Lightning_Wait
        CALL    Lightning_White
        LD      E,6
        CALL    Lightning_Wait
        CALL    Lightning_Normal
        LD      A,(Lightning_Old40)
        NEXTREG $40,A
        LD      A,(Lightning_Old43)
        NEXTREG $43,A
        RET

; White sky, and every solid colour half way to white. $E3 (transparent) is left alone.
Lightning_White:
        NEXTREG $62,0
        NEXTREG $4A,$FF
        LD      HL,Lightning_Pal
        LD      D,0
.entry: LD      A,(HL)
        CP      $E3
        JR      Z,.next
        SRL     A
        AND     $6D
        ADD     A,$92
        LD      E,A
        LD      A,D
        NEXTREG $40,A
        LD      A,E
        NEXTREG $41,A
.next:  INC     HL
        INC     HL
        INC     D
        JR      NZ,.entry
        RET

Lightning_Normal:
        NEXTREG $40,0
        LD      HL,Lightning_Pal
        LD      B,0                             ; 256
.entry: LD      A,(HL)
        NEXTREG $44,A
        INC     HL
        LD      A,(HL)
        NEXTREG $44,A
        INC     HL
        DJNZ    .entry
        JP      Lightning_Sky

; In: E = video frames to wait. Clobbers AF, D, E.
Lightning_Wait:
.frame: LD      A,(Irq_Frames)
        LD      D,A
.same:  LD      A,(Irq_Frames)
        CP      D
        JR      Z,.same
        DEC     E
        JR      NZ,.frame
        RET

Lightning_Shape:                                ; four lines each, top to bottom
        DEFB    $6D,$92,$92,$B6,$B6,$DB,$B6,$B6,$92,$6D

Lightning_Armed:        DEFB    0
Lightning_Bearing:      DEFB    0
Lightning_Since:        DEFW    0
Lightning_Delay:        DEFW    0
Lightning_Seed:         DEFW    $1D2B
Lightning_Centre:       DEFB    0
Lightning_Top:          DEFB    0
Lightning_KeyPrev:      DEFB    0
Lightning_TestTurn:     DEFB    0
Lightning_Old43:        DEFB    0
Lightning_Old40:        DEFB    0
Lightning_Pal:          DEFS    512,0

; ------------------------------------------------------------
; The bolt: one 16 x 16 sprite whose tip sits on the first land under it, so it seems to strike behind it.
; ------------------------------------------------------------
BOLT_SPRITE             EQU     66              ; free since rain and snow use 18..65
BOLT_PATTERN            EQU     22
BOLT_SCAN_TOP           EQU     24              ; below the compass and heading
BOLT_SCAN_END           EQU     200

; Bolt_Rel = bearing less heading, -40..40. Sets Bolt_Ready.
Bolt_Prepare:
        XOR     A
        LD      (Bolt_Ready),A
        LD      A,(Bolt_Rel)
        ADD     A,30
        CP      61
        RET     NC                              ; too near the edge: glow only
        SUB     30
        LD      L,A
        LD      H,0
        BIT     7,A
        JR      Z,.sign
        DEC     H
.sign:  ADD     HL,HL
        ADD     HL,HL                           ; 4 pixels a unit
        LD      DE,128
        ADD     HL,DE                           ; 8..248, on the bearing
        PUSH    HL
        LD      HL,(Lightning_Seed)             ; fresh numbers for every bolt
        LD      A,(Irq_Frames)
        XOR     L
        LD      L,A
        SET     0,L
        CALL    Weather_Random
        CALL    Weather_Random
        LD      (Lightning_Seed),HL
        LD      A,H
        AND     3                               ; about 1 in 4 is nearer
        LD      A,0                             ; (flags kept)
        JR      NZ,.far
        LD      A,H
        RRCA
        RRCA
        AND     7
        ADD     A,6                             ; how far its tip comes down over the land: 6..13
.far:   LD      (Bolt_Drop),A                   ; 0 = distant
        LD      A,L
        AND     127
        SUB     64                              ; -64..63 pixels off the bearing
        LD      E,A
        LD      D,0
        BIT     7,A
        JR      Z,.off
        DEC     D
.off:   POP     HL
        ADD     HL,DE
        BIT     7,H
        JR      NZ,.low
        LD      A,H
        OR      A
        JR      NZ,.high
        LD      A,L
        CP      16
        JR      C,.low
        CP      240
        JR      C,.have
.high:  LD      A,239
        JR      .have
.low:   LD      A,16
.have:  LD      (Bolt_X),A
        ; read that column of the picture on screen (320 x 256: x * 256 + y, 32 columns an 8K page)
        LD      A,$56
        CALL    Cloud_ReadReg
        LD      (Bolt_OldPage),A
        LD      A,$12
        CALL    Cloud_ReadReg
        ADD     A,A
        LD      E,A                             ; first 8K page of the visible buffer
        LD      A,(Bolt_X)
        SWAPNIB
        SRL     A
        AND     7                               ; x / 32
        ADD     A,E
        LD      E,A
        LD      A,(Bolt_X)
        AND     31
        OR      $C0
        LD      H,A
        LD      L,BOLT_SCAN_TOP
        DI
        LD      A,E
        NEXTREG $56,A
.scan:  LD      A,(HL)                          ; sky: the bands, Sun, Moon, cloud patches
        CP      $F0
        JR      C,.other
        CP      $FA
        JR      C,.sky
.other: CP      $EC
        JR      Z,.sky
        CP      $ED
        JR      Z,.sky
        CP      $E1
        JR      Z,.sky
        CP      $E3
        JR      NZ,.land
.sky:   INC     L
        LD      A,L
        CP      BOLT_SCAN_END
        JR      C,.scan
.land:  LD      A,(Bolt_OldPage)
        NEXTREG $56,A
        EI
        LD      A,L
        CP      BOLT_SCAN_TOP + 16
        RET     C                               ; a mountain fills the sky here
        LD      A,(Bolt_Drop)
        OR      A
        JR      Z,.small
        ADD     A,L                             ; the tip, below the skyline
        CP      BOLT_SCAN_END
        JR      C,.tip
        LD      A,BOLT_SCAN_END
.tip:   CP      BOLT_SCAN_TOP + 32
        JR      C,.small                        ; no room for the big one
        SUB     32
        LD      (Bolt_Y),A
        LD      A,16
        LD      (Bolt_Half),A
        LD      A,$0A                           ; 2 x wide, 2 x high
        JR      .sized
.small: LD      A,L
        SUB     16
        LD      (Bolt_Y),A
        LD      A,8
        LD      (Bolt_Half),A
        XOR     A                               ; 1 x
.sized: LD      (Bolt_Scale),A
        LD      BC,$303B
        LD      A,BOLT_PATTERN
        OUT     (C),A
        LD      BC,$005B
        LD      HL,Bolt_Picture
        LD      D,0                             ; 256 pixels
.load:  LD      A,(HL)
        OUT     (C),A
        INC     HL
        DEC     D
        JR      NZ,.load
        LD      A,1
        LD      (Bolt_Ready),A
        RET

Bolt_Show:
        LD      A,(Bolt_Ready)
        OR      A
        RET     Z
        DI                                      ; the interrupt selects sprites too
        NEXTREG $34,BOLT_SPRITE
        LD      A,(Bolt_Half)
        LD      E,A
        LD      A,(Bolt_X)
        SUB     E
        NEXTREG $35,A
        LD      A,(Bolt_Y)
        NEXTREG $36,A
        LD      A,(Lightning_Seed)
        AND     8                               ; mirrored or not
        NEXTREG $37,A
        NEXTREG $38,$C0 | BOLT_PATTERN          ; visible, with a fifth byte
        LD      A,(Bolt_Scale)
        NEXTREG $39,A
        EI
        RET

Bolt_Hide:
        DI
        NEXTREG $34,BOLT_SPRITE
        NEXTREG $38,0
        EI
        RET

Bolt_Rel:       DEFB    0
Bolt_Ready:     DEFB    0
Bolt_X:         DEFB    0
Bolt_Y:         DEFB    0
Bolt_OldPage:   DEFB    0
Bolt_Drop:      DEFB    0
Bolt_Half:      DEFB    8
Bolt_Scale:     DEFB    0

BT      EQU     $E3                             ; clear
BW      EQU     $FF                             ; white
BB      EQU     $B7                             ; pale blue branch
Bolt_Picture:
        DEFB    BT,BT,BT,BT,BT,BT,BT,BT,BT,BW,BT,BT,BT,BT,BT,BT
        DEFB    BT,BT,BT,BT,BT,BT,BT,BT,BW,BT,BT,BT,BT,BT,BT,BT
        DEFB    BT,BT,BT,BT,BT,BT,BT,BW,BT,BT,BT,BT,BT,BT,BT,BT
        DEFB    BT,BT,BT,BT,BT,BT,BW,BT,BT,BT,BT,BT,BT,BT,BT,BT
        DEFB    BT,BT,BT,BT,BT,BT,BT,BW,BW,BT,BT,BT,BT,BT,BT,BT
        DEFB    BT,BT,BT,BT,BT,BT,BT,BT,BT,BW,BT,BT,BT,BT,BT,BT
        DEFB    BT,BT,BT,BT,BT,BT,BT,BT,BW,BT,BB,BT,BT,BT,BT,BT
        DEFB    BT,BT,BT,BT,BT,BT,BT,BW,BT,BT,BT,BB,BT,BT,BT,BT
        DEFB    BT,BT,BT,BT,BT,BT,BW,BT,BT,BT,BT,BT,BB,BT,BT,BT
        DEFB    BT,BT,BT,BT,BT,BW,BT,BT,BT,BT,BT,BT,BB,BT,BT,BT
        DEFB    BT,BT,BT,BT,BT,BW,BW,BT,BT,BT,BT,BT,BT,BB,BT,BT
        DEFB    BT,BT,BT,BT,BT,BT,BT,BW,BT,BT,BT,BT,BT,BT,BT,BT
        DEFB    BT,BT,BT,BT,BT,BT,BT,BT,BW,BT,BT,BT,BT,BT,BT,BT
        DEFB    BT,BT,BT,BT,BT,BT,BT,BW,BT,BT,BT,BT,BT,BT,BT,BT
        DEFB    BT,BT,BT,BT,BT,BT,BT,BW,BT,BT,BT,BT,BT,BT,BT,BT
        DEFB    BT,BT,BT,BT,BT,BT,BT,BT,BW,BT,BT,BT,BT,BT,BT,BT
