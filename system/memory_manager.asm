; ============================================================
; ZX Spectrum Next — 8KB MMU page manager
; File: memory_manager.asm
; Assembler: SjASMPlus
;
; Include after DEVICE/ORG in the host program. No physical RAM
; pages are allocated by this module: the caller supplies pages
; known to be free and safe for its application.
;
; MMU slots / CPU windows:
;   slot 0 $0000-$1FFF   slot 4 $8000-$9FFF
;   slot 1 $2000-$3FFF   slot 5 $A000-$BFFF
;   slot 2 $4000-$5FFF   slot 6 $C000-$DFFF
;   slot 3 $6000-$7FFF   slot 7 $E000-$FFFF
;
; NextReg $50-$57 select the 8KB physical page in each slot.
;
; API (all routines return A=0 success, A=1 error; Z/NZ also set):
;   MMU_MapPage: A=slot (0..7), B=physical 8KB page.
;       Saves the old page on an 8-entry LIFO restore stack.
;   MMU_RestorePage: restores the most recently saved mapping.
;   MMU_GetDepth: returns A=current restore-stack depth.
;   MMU_Reset: clears the restore stack (does not change MMU).
;   MMU_CopyBytes: HL=source, DE=destination, BC=byte count.
;       Copies within the currently visible address space (LDIR).
;
; Clobbers AF, BC, DE, HL. Not re-entrant. The mapping transaction
; preserves the caller's interrupt-enable state (IFF2). Do not map
; out the slot containing the executing code, active stack, or data
; required before the mapping is restored. NMI handlers must obey
; the same rule. Maximum nested map depth: 8.
; ============================================================

MMU_NEXTREG_SELECT       EQU $243B
MMU_NEXTREG_DATA         EQU $253B
MMU_NEXTREG_MMU0         EQU $50
MMU_MAX_DEPTH            EQU 8
MMU_STATUS_OK            EQU 0
MMU_STATUS_ERROR         EQU 1

; ------------------------------------------------------------
; MMU_MapPage
; Input: A=MMU slot 0..7, B=physical page number.
; The supplied page must be reserved/known safe by the caller.
; ------------------------------------------------------------
MMU_MapPage:
        LD (MMU_SLOT_TEMP),A
        LD A,B
        LD (MMU_PAGE_TEMP),A

        ; Save IFF2, then make the select/read/write sequence atomic.
        LD A,I
        PUSH AF
        DI

        LD A,(MMU_SLOT_TEMP)
        CP 8
        JP NC,MMU_MapPage_Error

        LD A,(MMU_DEPTH)
        CP MMU_MAX_DEPTH
        JP NC,MMU_MapPage_Error

        ; Select NextReg $50 + slot and read the previous page.
        LD A,(MMU_SLOT_TEMP)
        ADD A,MMU_NEXTREG_MMU0
        LD BC,MMU_NEXTREG_SELECT
        OUT (C),A
        INC B
        IN A,(C)
        LD (MMU_OLD_PAGE_TEMP),A

        ; Push slot and previous page onto the private LIFO stack.
        LD A,(MMU_DEPTH)
        ADD A,A
        LD E,A
        LD D,0
        LD HL,MMU_STACK
        ADD HL,DE
        LD A,(MMU_SLOT_TEMP)
        LD (HL),A
        INC HL
        LD A,(MMU_OLD_PAGE_TEMP)
        LD (HL),A

        ; Write requested physical page to the selected slot.
        LD A,(MMU_SLOT_TEMP)
        ADD A,MMU_NEXTREG_MMU0
        LD BC,MMU_NEXTREG_SELECT
        OUT (C),A
        INC B
        LD A,(MMU_PAGE_TEMP)
        OUT (C),A

        LD A,(MMU_DEPTH)
        INC A
        LD (MMU_DEPTH),A
        XOR A
        JP MMU_MapPage_Exit

MMU_MapPage_Error:
        LD A,MMU_STATUS_ERROR
        JP MMU_MapPage_Exit

; ------------------------------------------------------------
; MMU_RestorePage
; Restores the last mapping saved by MMU_MapPage.
; ------------------------------------------------------------
MMU_RestorePage:
        LD A,I
        PUSH AF
        DI

        LD A,(MMU_DEPTH)
        OR A
        JP Z,MMU_RestorePage_Error

        DEC A
        LD (MMU_DEPTH),A
        ADD A,A
        LD E,A
        LD D,0
        LD HL,MMU_STACK
        ADD HL,DE

        LD A,(HL)             ; saved slot
        LD (MMU_SLOT_TEMP),A
        INC HL
        LD A,(HL)             ; saved physical page
        LD (MMU_PAGE_TEMP),A

        LD A,(MMU_SLOT_TEMP)
        ADD A,MMU_NEXTREG_MMU0
        LD BC,MMU_NEXTREG_SELECT
        OUT (C),A
        INC B
        LD A,(MMU_PAGE_TEMP)
        OUT (C),A

        XOR A
        JP MMU_RestorePage_Exit

MMU_RestorePage_Error:
        LD A,MMU_STATUS_ERROR

MMU_RestorePage_Exit:
        LD (MMU_STATUS_TEMP),A
        POP AF
        JP PO,MMU_RestorePage_Interrupts_Off
        LD A,(MMU_STATUS_TEMP)
        OR A
        EI
        RET
MMU_RestorePage_Interrupts_Off:
        LD A,(MMU_STATUS_TEMP)
        OR A
        RET

; Map exit is separate so both success and error paths restore IFF2.
MMU_MapPage_Exit:
        LD (MMU_STATUS_TEMP),A
        POP AF
        JP PO,MMU_MapPage_Interrupts_Off
        LD A,(MMU_STATUS_TEMP)
        OR A
        EI
        RET
MMU_MapPage_Interrupts_Off:
        LD A,(MMU_STATUS_TEMP)
        OR A
        RET

; ------------------------------------------------------------
; MMU_CopyBytes
; Input: HL=source, DE=destination, BC=byte count.
; Copies bytes in the current CPU mapping. The caller maps any
; required bank windows before calling and restores them afterward.
; A zero byte count is a no-op (LDIR with BC=0 would copy 64KB).
; Output: A=0. Clobbers AF, BC, DE, HL.
; ------------------------------------------------------------
MMU_CopyBytes:
        LD A,B
        OR C
        RET Z
        LDIR
        XOR A
        RET

; ------------------------------------------------------------
; MMU_GetDepth — A=current number of saved mappings.
; MMU_Reset — clears the restore stack only; MMU is untouched.
; ------------------------------------------------------------
MMU_GetDepth:
        LD A,(MMU_DEPTH)
        RET

MMU_Reset:
        XOR A
        LD (MMU_DEPTH),A
        RET

; ------------------------------------------------------------
; Private state. Do not access directly from game/engine code.
; ------------------------------------------------------------
MMU_DEPTH:
        DEFB 0
MMU_SLOT_TEMP:
        DEFB 0
MMU_PAGE_TEMP:
        DEFB 0
MMU_OLD_PAGE_TEMP:
        DEFB 0
MMU_STATUS_TEMP:
        DEFB 0
MMU_STACK:
        DEFS MMU_MAX_DEPTH*2,0

MMU_MODULE_END:
