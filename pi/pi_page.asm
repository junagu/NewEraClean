; ============================================================================
; pi_page.asm  -  the Pi bridge page, included near the end of development.asm (like engine.asm: it moves
; the assembler's ORG and MMU, so nothing may follow it except SAVENEX).
;
;   PI_PAGE_A  (42, slot 1 = $2000)  code: pi_bridge.asm and the link library pilink.asm, the reply buffer
;   PI_PAGE_B  (43, slot 0 = $0000)  the Pi service text (a compressed script), only mapped while it is sent
; Pages 42 and 43 are NEX bank 21; terrain_world.asm's page guard keeps the OS allocator away from them.
; ============================================================================

        IF PI_BRIDGE

PIL_FRAMES      EQU Irq_Frames          ; the frame counter the link library times its waits with
        DEFINE  PIB_SVC_PAGE PI_PAGE_B          ; pilink.asm tests it with IFDEF (EQU would not do): the text goes there

; The renderer layout the Pi's rows are made for (see terrain.py / terrain.c).  If one of these changes the
; Pi's rows no longer equal the Z80's: change the Pi side first.
        ASSERT MESH_COLUMNS == 21 && MESH_ROWS_ALL == 36 && MESH_BD_ROWS == 10, "the Pi bridge assumes 26 fine rows of 21 points"
        ASSERT MESH_SMOOTH_FROM == 0, "the Pi smooths every fine row (terrain.py smooth_row)"
        ASSERT MESH_LIGHT_WIDE == 0, "the Pi uses the one sample light baseline"
        ASSERT MESH_WATER_LEVEL < 0, "the Pi has no water level override"

        MMU 1, PI_PAGE_A
        ORG $2000
        INCLUDE "pi/pi_bridge.asm"

; The code and variables must stay out of $3D00-$3DFF (the DivMMC auto-map traps instruction fetches there) and
; inside the page; the reply buffer after them is data only.
        ASSERT PIB_RBuf <= $3D00, "bridge page: code reaches $3D00"
        ASSERT PIB_PageEnd <= $4000, "bridge page A is full"
        ASSERT PIB_SvcEnd <= $2000, "the Pi service text does not fit page B"
        DISPLAY "Pi bridge page A ends at: ", /A, PIB_PageEnd, "  (code ends at ", /A, PIB_RBuf, ")"
        DISPLAY "Pi service text page B ends at: ", /A, PIB_SvcEnd

        ENDIF
