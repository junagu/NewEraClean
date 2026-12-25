; ============================================================================
; pi_glue.asm  -  the Pi bridge, the part that stays in memory.  Included right after glue.asm, so it sits
; in the glue area ($4000-$5BFF, slot 2) and is counted by GLUE_END.  About 150 bytes.
;
;   PI_Far         call a routine of the bridge page (HL = its address)
;   Pi_Init        start the Pi service (call once, after Irq_Install, before the first Terrain_LoadTile)
;   Pi_Hook        send the block Terrain_LoadBlock has just loaded (called from terrain_world.asm)
;   Pi_KeyStep     key D (once per press) asks for a comparison at the next redraw
;   Pi_FrameCheck  after Renderer3D_DrawMesh: does that comparison
; (Pi_DrawStatus, the result line of the debug text, is in pi_text.asm, in main memory.)
; The bridge page can not call drawing routines (they map Layer 2 into slots 0 and 1), so everything that
; draws is outside it.
; ============================================================================

PI_Active:      DEFB 0                  ; 1 = the Pi mirror is complete and in use
        IF PI_COMPARE
PI_CmpReq:      DEFB 0                  ; 1 = compare after the next DrawMesh
PI_CmpState:    DEFB 0                  ; 0 not done, 1 same, 2 differs, 3 no answer
PI_CmpBad:      DEFW 0                  ; bytes that differ
PI_CmpFirst:    DEFW 0                  ; position of the first one (0..1091)
PI_CmpZ80:      DEFB 0                  ; and the two values
PI_CmpPi:       DEFB 0
PI_KeyPrev:     DEFB 0
        ENDIF
PI_Waiting:     DEFB 0                  ; blocks not yet on the Pi: the Z80 does the fine rows meanwhile
PI_Stage:       DEFB 0                  ; how far Pi_Init got: 1 entered, 2 page mapped, 3 UART, 4 shell, 5 service up, 6 built, 7 done

; PI_Far: HL = a routine in the bridge page.  Maps the page into slot 1, calls it, puts the slot back.  A and
; carry come back from the routine; the other registers are lost.  Carry is set if the page could not be mapped.
PI_Far:
        PUSH    HL
        LD      A,1
        LD      B,PI_PAGE_A
        CALL    MMU_MapPage
        POP     HL
        OR      A
        JR      NZ,PI_FarFail
        LD      DE,PI_FarBack
        PUSH    DE
        JP      (HL)
PI_FarBack:
        PUSH    AF
        CALL    MMU_RestorePage
        POP     AF
        RET
PI_FarFail:
        SCF
        RET

; Pi_Init: start the service, wait for its build, switch the baud rate.  Sets PI_Active if all went well.  Takes
; a couple of seconds (about half a minute the first time after terrain.c changed: the border shows it).
Pi_Init:
        LD      A,1
        LD      (PI_Stage),A
        LD      A,2                             ; border red: in Pi_Init (a hang shows the colour of its stage, see pi_bridge.asm)
        OUT     ($FE),A
        XOR     A
        LD      B,PI_PAGE_B
        CALL    MMU_MapPage                     ; the service text at $0000 (slot 0)
        OR      A
        RET     NZ
        LD      HL,PIP_Init
        CALL    PI_Far
        PUSH    AF
        CALL    MMU_RestorePage
        POP     AF
        RET     C
        LD      A,1
        LD      (PI_Active),A
        RET

; Pi_Step: send one chunk, if any block is waiting.
Pi_Step:
        LD      A,(PI_Waiting)
        OR      A
        RET     Z
        LD      HL,PIP_Step
        JP      Pi_Hook

; Pi_Hook: HL = PIP_PushBlock or PIP_PushSea.  Does nothing unless the Pi is in use.  A push that fails drops the
; Pi for good: its copy of the blocks would be incomplete.
Pi_Hook:
        LD      A,(PI_Active)
        OR      A
        RET     Z
        CALL    PI_Far
        RET     NC
        XOR     A
        LD      (PI_Active),A
        RET

        IF DEBUG_KEYS && PI_COMPARE
; Key D (half-row $FDFE bit 2), once per press.
Pi_KeyStep:
        LD      BC,$FDFE
        IN      A,(C)
        CPL
        AND     4                               ; 4 = D is down
        LD      B,A
        LD      A,(PI_KeyPrev)
        CPL
        AND     B                               ; 4 = newly pressed
        LD      C,A
        LD      A,B
        LD      (PI_KeyPrev),A
        LD      A,C
        OR      A
        RET     Z
        LD      A,1
        LD      (PI_CmpReq),A
        LD      (Development_Redraw),A          ; a redraw, so that the check has a frame to run after
        RET
        ENDIF

        IF PI_COMPARE
; Pi_FrameCheck: call right after Renderer3D_DrawMesh (the camera variables still match the frame).
Pi_FrameCheck:
        LD      A,(PI_CmpReq)
        OR      A
        RET     Z
        XOR     A
        LD      (PI_CmpReq),A
        LD      A,(PI_Active)
        OR      A
        RET     Z                               ; no Pi: the state stays "off"
        LD      A,(PI_Waiting)
        OR      A
        JR      Z,Pi_CheckGo
        LD      A,4                             ; blocks still to send: a compare would be wrong
        LD      (PI_CmpState),A
        RET
Pi_CheckGo:
        LD      HL,PIP_Compare
        JP      PI_Far
        ENDIF

; Pi_Rows (stage 2): called at the start of Renderer3D_DrawMesh.  Carry clear = the Pi filled rows 0..25 of
; Renderer3D_Mesh_Points; carry set = the Z80 does them (no Pi, interrupts off, or no answer).  A Pi that does not
; answer is dropped (PI_Active = 0) so the game is not slowed down by timeouts.
        IFDEF PI_STAGE2
        IF PI_STAGE2
Pi_Rows:
        LD      A,(PI_Active)
        OR      A
        SCF
        RET     Z
        LD      A,(PI_Waiting)
        OR      A
        SCF
        RET     NZ
        LD      A,I
        SCF
        RET     PO                              ; interrupts off: waiting for the Pi could never end
        LD      HL,PIP_Rows
        CALL    PI_Far
        RET     NC
        XOR     A
        LD      (PI_Active),A
        SCF
        RET
        ENDIF
        ENDIF
