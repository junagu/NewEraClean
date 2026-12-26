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
