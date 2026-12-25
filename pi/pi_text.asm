; ============================================================================
; pi_text.asm  -  the Pi bridge's line of debug text.  Included in main memory (about 75 bytes), from
; development.asm, because it calls the font routines.  Only with DEBUG_TEXT.
; ============================================================================

        IF DEBUG_TEXT
        IF PI_COMPARE
; Pi_DrawStatus: "PI OFF / SAME / DIFF n AT i Z a P b / NO ANS".  Call from Development_DrawText (colour already set).
Pi_DrawStatus:
        LD      HL,4
        LD      C,144
        CALL    Font_SetPosition
        LD      HL,Pi_TextPi
        CALL    Font_PrintString
        LD      A,(PI_CmpState)
        ADD     A,A
        ADD     A,A
        ADD     A,A                             ; 8 bytes per text
        LD      E,A
        LD      D,0
        LD      HL,Pi_TextState
        ADD     HL,DE
        CALL    Font_PrintString
        LD      A,(PI_CmpState)
        OR      A
        JR      NZ,Pi_DrawCmp
        LD      A,(PI_Stage)                    ; no comparison yet: how far Pi_Init got (7 = all went well)
        LD      L,A
        LD      H,0
        JP      Font_PrintNumber
Pi_DrawCmp:
        CP      4
        JR      NZ,Pi_DrawNotWait
        LD      A,(PI_Waiting)
        LD      L,A
        LD      H,0
        JP      Font_PrintNumber
Pi_DrawNotWait:
        CP      2
        RET     NZ
        LD      HL,(PI_CmpBad)
        CALL    Font_PrintNumber
        LD      HL,Pi_TextAt
        CALL    Font_PrintString
        LD      HL,(PI_CmpFirst)
        CALL    Font_PrintNumber
        LD      HL,Pi_TextZ                     ; the first difference: the Z80's byte and the Pi's
        CALL    Font_PrintString
        LD      A,(PI_CmpZ80)
        LD      L,A
        LD      H,0
        CALL    Font_PrintNumber
        LD      HL,Pi_TextP
        CALL    Font_PrintString
        LD      A,(PI_CmpPi)
        LD      L,A
        LD      H,0
        JP      Font_PrintNumber

Pi_TextPi:      DEFB    "PI ",0
Pi_TextAt:      DEFB    " AT ",0
Pi_TextZ:       DEFB    " Z ",0
Pi_TextP:       DEFB    " P ",0
Pi_TextState:   DEFB    "OFF",0,0,0,0,0
                DEFB    "SAME",0,0,0,0
                DEFB    "DIFF ",0,0,0
                DEFB    "NO ANS",0,0
                DEFB    "WAIT ",0,0,0
        ELSE
; Pi_DrawStatus: "PI ON" or "PI OFF n" (n = how far Pi_Init got; 7 = it started, then was dropped)
Pi_DrawStatus:
        LD      HL,4
        LD      C,144
        CALL    Font_SetPosition
        LD      A,(PI_Active)
        OR      A
        JR      Z,Pi_DrawOff
        LD      A,(Renderer3D_Mesh_PiRows)      ; rows from the Pi in this frame: 1 = fine, 2 = all
        LD      HL,Pi_TextAll
        CP      2
        JP      Z,Font_PrintString
        LD      HL,Pi_TextRows
        OR      A
        JP      NZ,Font_PrintString
        LD      HL,Pi_TextCpu
        CALL    Font_PrintString
        LD      A,(PI_Waiting)
        LD      L,A
        LD      H,0
        JP      Font_PrintNumber
Pi_DrawOff:
        LD      HL,Pi_TextOff
        CALL    Font_PrintString
        LD      A,(PI_Stage)
        LD      L,A
        LD      H,0
        JP      Font_PrintNumber

Pi_TextRows:    DEFB    "PI ROWS",0
Pi_TextAll:     DEFB    "PI ROWS 36",0
Pi_TextCpu:     DEFB    "PI Z80 ",0
Pi_TextOff:     DEFB    "PI OFF ",0
        ENDIF
        ENDIF
