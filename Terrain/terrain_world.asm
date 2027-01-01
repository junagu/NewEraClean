; ============================================================
; ZX Spectrum Next - world file terrain module
; File: Terrain/terrain_world.asm
; Assembler: SjASMPlus
;
; Replaces terrain_loader.asm (and the T50D decoder). Same public
; calls, same 0..199 x 0..199 square as before, but the heights come
; from the world file Terrain/world.bin (see WORLD_FORMAT.md):
;
;   Terrain_LoadTile   Opens the world file, checks the header, works
;                      out where the square named in Terrain_Name (the
;                      start-up square, "SD97") lies in the grid,
;                      allocates the window pages (first load only) and
;                      reads the 5 x 5 blocks that cover the square.
;                      A=0 success, A=1 failure.
;   Terrain_UnloadTile Frees the pages. A=0 success, A=1 failure.
;   Terrain_GetHeight  B = X (0..199), C = Y (0..199)
;                      HL = height in decimetres, A=0 and carry clear;
;                      A=1 and carry set on error.
;   Terrain_GetHeightInterp  B = X, C = Y (lower corner of the cell),
;                      D = X fraction, E = Y fraction (1/256 sample):
;                      HL = bilinear height. The edge repeats at 199.
;   Terrain_Scroll     B = block step in X (-1, 0 or +1), C = block step
;                      in Y. Slides the square 64 samples that way and
;                      reads only the blocks not already held. The caller
;                      moves the camera by -64 * step so that it stays
;                      at the same place on the ground. A=0 success,
;                      A=2 the square would leave the world grid (or the
;                      file would not open): nothing changed, A=1 fatal.
;   Terrain_GotoWorld  HL = world X, DE = world Y (50 m samples from the OS
;                      grid origin): loads the square around that place.
;                      A=0 success, B = camera X, C = camera Y (0..199);
;                      A=2 the place is outside the world grid (nothing
;                      changed); A=1 fatal (terrain freed).
;   Terrain_Prefetch   B = camera X, C = camera Y. Call once per frame. Near
;                      the edge of the square, in the direction the camera
;                      is on, it reads ONE missing block of the next column
;                      or row every TERRAIN_PREFETCH_INTERVAL calls, so a
;                      later Terrain_Scroll finds its blocks already loaded.
;   Terrain_GridRef    B = X, C = Y: HL = a zero-terminated string such as
;                      "SD 960 788" (OS grid reference, 100 m figures).
;   Terrain_GetWorldXY B = X, C = Y: HL = world X, DE = world Y in 50 m
;                      samples from the OS grid origin (E = HL * 50 m).
;   Terrain_GetWord    B = X, C = Y: HL = the whole sample word, height
;                      in bits 0..13 and the water class in bits 14..15
;                      (0 none, 1 lake, 2 river, 3 sea).
;   Terrain_BeginSampling / Terrain_EndSampling: as before (a burst of
;                      lookups with interrupts off; nothing inside may
;                      use the MMU manager or load a square).
;
; Window: 36 RAM pages hold 6 x 6 blocks of 64 x 64 samples. The square
; (200 samples) starts at an arbitrary place inside a block, so it needs
; 4 or 5 blocks in each direction (Terrain_NCols / Terrain_NRows); the
; sixth is the spare that Terrain_Prefetch fills ahead of the camera. A
; block lives in the page slot (block row MOD 6) * 6 + (block column
; MOD 6), so sliding the square only replaces the blocks that scrolled in
; (Terrain_ResBx/ResBy remember which block each slot holds).
; Terrain_Sx0 / Terrain_Sy0 = the square's south-west corner in samples
; from the south-west corner of the world grid (for the debug text).
;
; Per-square tables (each 256-byte aligned, 200 used) turn X or Y into
; the page slot and the address in the data window with no arithmetic:
;   slot    = Terrain_XSlotTab[X] + Terrain_YSlotTab[Y]
;   address = Terrain_YHiTab[Y]:Terrain_YLoTab[Y] + Terrain_XOffTab[X]
;
; Orientation: block row 0 is the south edge, so Y = 0 is south, +Y is
; north and +X is east, as before.
;
; Loading and sliding run with the CPU at 28 MHz (NextReg $07) and put the
; programmed speed back afterwards; the file reads are CPU-bound.
;
; Uses MMU slot TERRAIN_MMU_SLOT (6, $C000-$DFFF) as the data window.
; Requires memory_manager.asm first. Needs the Z80N MUL instruction.
; ============================================================

TERRAIN_PAGE_SIZE       EQU 8192
TERRAIN_WIN_BLOCKS      EQU 6
TERRAIN_FINE_PAGES      EQU TERRAIN_WIN_BLOCKS * TERRAIN_WIN_BLOCKS     ; the 6 x 6 fine window
TERRAIN_BD_PAGES        EQU 4                                           ; the 2 x 2 backdrop window (pages 36..39)
TERRAIN_TOTAL_PAGES     EQU TERRAIN_FINE_PAGES + TERRAIN_BD_PAGES

; 8 KB pages that hold the astronomy engine's data (16 KB bank 20 = pages 40, 41).
; The OS allocator may hand them out: such a page is skipped and stays held.
        IFNDEF PI_BRIDGE
        DEFINE  PI_BRIDGE 0                     ; development.asm defines it as 1 to build the Raspberry Pi bridge
        ENDIF
ENGINE_PAGE_FIRST       EQU 40
PAGE_COLD               EQU 44                   ; banked data (palettes), in both builds
PAGE_GAME               EQU 45                   ; game logic (system/game.asm)
PAGE_CLOUD              EQU 46                   ; the fair weather cloud tile
PAGE_OVER               EQU 47                   ; the overcast texture tile
PAGE_FAR                EQU 48                   ; the distant cloud tile
PAGE_HIGH               EQU 49                   ; the overhead cloud tile
PAGE_STORM_TOP          EQU 50                   ; the storm sky, three tiles
PAGE_STORM_MID          EQU 51
PAGE_STORM_FAR          EQU 52
ENGINE_PAGE_LAST        EQU PAGE_STORM_FAR         ; 40, 41: engine data; 42, 43: the Pi bridge pages (pi_page.asm)
        ASSERT ENGINE_PAGE_LAST >= ENGINE_PAGE_FIRST, "engine page range"

; Backdrop window (see Terrain_BackdropUpdate): the camera stays at least MARGIN posts
; (800 m each, 26 = 20.8 km) from the edge of the 128-post window. A re-centre puts it
; between CENTRE and CENTRE + 64 posts inside, so the hysteresis is CENTRE - MARGIN posts.
TERRAIN_BD_MARGIN       EQU 26
TERRAIN_BD_CENTRE       EQU 32
        ASSERT TERRAIN_BD_PAGES == 4, "the backdrop code assumes a 2 x 2 window"
        ASSERT TERRAIN_BD_CENTRE > TERRAIN_BD_MARGIN && TERRAIN_BD_CENTRE + 64 <= 128 - TERRAIN_BD_MARGIN, "backdrop margin / centre do not fit"

TERRAIN_MMU_SLOT        EQU 6
TERRAIN_WINDOW          EQU $C000
TERRAIN_WINDOW_HIGH     EQU TERRAIN_WINDOW >> 8

        ASSERT TERRAIN_WINDOW == TERRAIN_MMU_SLOT * $2000, "TERRAIN_WINDOW must match TERRAIN_MMU_SLOT"

; development.asm still defines the old decoder row buffers from these.
; There is no decoder any more, so they are empty.
TERRAIN_ENCODED_BUFFER_SIZE EQU 0
TERRAIN_UNPACK_BUFFER_SIZE  EQU 0

TERRAIN_SEA_WORD        EQU $C000       ; height 0, water class 3

; The block data is in files Terrain/wNNN.bin of 2^SHIFT pages (2 MB) each, made by
; "build_world.py split"; Terrain/world.bin keeps only the header, block table and
; coarse levels (version 2). A seek costs time in proportion to its offset in the
; file, so small data files keep every seek short.
TERRAIN_FILE_PAGES_SHIFT EQU 8
        ASSERT TERRAIN_FILE_PAGES_SHIFT == 8, "the block code assumes 256 pages per data file"

; The camera keeps this far from the edge of the 200-sample square (the
; mesh reaches about 50 samples), then the square slides one block.
; The safe band (MARGIN .. 199 - MARGIN) must be wider than one block so
; a slide cannot immediately ask for the opposite slide.
TERRAIN_SCROLL_MARGIN   EQU 52

; Look-ahead: one block every this many Terrain_Prefetch calls, while the
; camera is at or beyond HIGH (east / north) or below LOW (west / south).
TERRAIN_PREFETCH_INTERVAL EQU 6
TERRAIN_PREFETCH_HIGH   EQU 112
TERRAIN_PREFETCH_LOW    EQU 88
        ASSERT 200 - 2 * TERRAIN_SCROLL_MARGIN > 64, "Scroll margin too large"

; ------------------------------------------------------------
; Load / switch / unload
; ------------------------------------------------------------

Terrain_LoadTile:
        LD      A,(Terrain_Loaded)
        OR      A
        JP      NZ,Terrain_Load_AlreadyLoaded
        CALL    Terrain_SpeedUp
        CALL    Terrain_LoadTile_Body
        JP      Terrain_SpeedRestoreKeepA

Terrain_LoadTile_Body:

        LD      A,3
        OUT     ($FE),A
        LD      A,$FF
        LD      (Terrain_CellX),A
        XOR     A
        LD      (Terrain_ErrorCode),A
        LD      (Terrain_FileOpen),A

        ; Stage 1: open the world file.
        LD      A,1
        LD      (Terrain_ErrorCode),A
        LD      A,'*'
        LD      IX,Terrain_Filename
        LD      B,$01
        RST     $08
        DEFB    $9A
        LD      (Terrain_OpenError),A
        JP      C,Terrain_Load_Early
        LD      (Terrain_FileHandle),A
        LD      A,1
        LD      (Terrain_FileOpen),A

        ; Stage 2: the 128-byte header.
        LD      A,2
        LD      (Terrain_ErrorCode),A
        LD      A,(Terrain_FileHandle)
        LD      IX,Terrain_HdrBuf
        LD      BC,128
        RST     $08
        DEFB    $9D
        JP      C,Terrain_Load_Early

        ; Stage 3: check the header, find the square.
        LD      A,3
        LD      (Terrain_ErrorCode),A
        CALL    Terrain_CheckHeader
        OR      A
        JP      NZ,Terrain_Load_Early
        CALL    Terrain_ComputeSquare
        OR      A
        JP      NZ,Terrain_Load_Early

        ; Stage 4: allocate the window pages (first load only).
        LD      A,4
        LD      (Terrain_ErrorCode),A
        LD      A,(Terrain_AllocCount)
        CP      TERRAIN_TOTAL_PAGES
        JR      Z,Terrain_Allocate_Done

Terrain_Allocate_Loop:
        CALL    Terrain_AllocZXPage
        JP      NC,Terrain_Load_Failed
        LD      A,E
        SUB     ENGINE_PAGE_FIRST
        CP      ENGINE_PAGE_LAST - ENGINE_PAGE_FIRST + 1
        JR      C,Terrain_Allocate_Loop         ; engine page: leave it held, ask again
        LD      A,E
        PUSH    AF
        LD      A,(Terrain_AllocCount)
        LD      E,A
        LD      D,0
        LD      HL,Terrain_PageIds
        ADD     HL,DE
        POP     AF
        LD      (HL),A
        LD      A,(Terrain_AllocCount)
        INC     A
        LD      (Terrain_AllocCount),A
        CP      TERRAIN_TOTAL_PAGES
        JR      NZ,Terrain_Allocate_Loop

Terrain_Allocate_Done:

        ; Stage 5: per-square tables, then the 25 blocks.
        LD      A,5
        LD      (Terrain_ErrorCode),A
        CALL    Terrain_BuildTables
        LD      A,4
        OUT     ($FE),A
        CALL    Terrain_LoadWindow
        OR      A
        JP      NZ,Terrain_Load_Failed

        CALL    Terrain_CloseFile
        LD      A,9
        LD      (Terrain_ErrorCode),A
        LD      A,1
        LD      (Terrain_Loaded),A
        XOR     A
        RET

Terrain_Load_AlreadyLoaded:
        LD      A,1
        RET

; Nothing has been changed yet: an ordinary failure (there is no old square to put back).
Terrain_Load_Early:
Terrain_Load_Failed:
        CALL    Terrain_CloseFile
        CALL    Terrain_UnloadTile
        LD      A,1
        RET


; ------------------------------------------------------------
; Allocate / free one physical ZX RAM page (as in the old loader).
; ------------------------------------------------------------

Terrain_AllocZXPage:
        LD      A,(Terrain_TestAllocFailAfter)
        OR      A
        JR      Z,Terrain_AllocZXPage_Real
        DEC     A
        LD      B,A
        LD      A,(Terrain_AllocCount)
        CP      B
        JR      NZ,Terrain_AllocZXPage_Real
        XOR     A
        RET
Terrain_AllocZXPage_Real:
        EXX
        LD      HL,$0001
        LD      E,0
        EXX
        LD      DE,$01BD
        LD      C,7
        RST     $08
        DEFB    $94
        RET

Terrain_FreeZXPage:
        EXX
        LD      E,A
        LD      HL,$0003
        EXX
        LD      DE,$01BD
        LD      C,7
        RST     $08
        DEFB    $94
        RET

Terrain_CloseFile:
        CALL    Terrain_CloseData
        LD      A,(Terrain_FileOpen)
        OR      A
        JR      Z,Terrain_Close_OK
        LD      A,(Terrain_FileHandle)
        RST     $08
        DEFB    $9B
        JR      C,Terrain_Close_Error
        XOR     A
        LD      (Terrain_FileOpen),A
Terrain_Close_OK:
        XOR     A
        RET
Terrain_Close_Error:
        LD      A,1
        RET

Terrain_UnloadTile:
        LD      A,(Terrain_AllocCount)
        OR      A
        JR      Z,Terrain_Unload_Complete
Terrain_Free_Loop:
        LD      A,(Terrain_FreeIndex)
        LD      B,A
        LD      A,(Terrain_AllocCount)
        CP      B
        JR      Z,Terrain_Unload_Complete
        LD      A,(Terrain_FreeIndex)
        LD      E,A
        LD      D,0
        LD      HL,Terrain_PageIds
        ADD     HL,DE
        LD      A,(HL)
        CALL    Terrain_FreeZXPage
        JR      NC,Terrain_Free_Error
        LD      A,(Terrain_FreeIndex)
        INC     A
        LD      (Terrain_FreeIndex),A
        JR      Terrain_Free_Loop
Terrain_Free_Error:
        LD      A,1
        RET
Terrain_Unload_Complete:
        LD      A,$FF
        LD      (Terrain_CellX),A
        LD      HL,Terrain_ResBx                ; no block is resident any more
        LD      DE,Terrain_ResBx + 1
        LD      BC,2 * 2 * TERRAIN_TOTAL_PAGES - 1
        LD      (HL),$FF
        LDIR
        XOR     A
        LD      (Terrain_AllocCount),A
        LD      (Terrain_FreeIndex),A
        LD      (Terrain_Loaded),A
        LD      (Terrain_BdValid),A             ; the backdrop pages are gone too
        LD      HL,$FFFF
        LD      (Terrain_BdPx0),HL
        LD      (Terrain_BdPy0),HL
        RET


; ------------------------------------------------------------
; Terrain_CheckHeader
; The header is in Terrain_HdrBuf. A=0 acceptable, A=1 not.
; ------------------------------------------------------------

Terrain_CheckHeader:
        LD      HL,Terrain_HdrBuf
        LD      DE,Terrain_Magic
        LD      B,4
Terrain_CH_Magic:
        LD      A,(DE)
        CP      (HL)
        JR      NZ,Terrain_CH_Bad
        INC     HL
        INC     DE
        DJNZ    Terrain_CH_Magic
        LD      A,(Terrain_HdrBuf + 4)          ; version 2 = split data files
        CP      2
        JR      NZ,Terrain_CH_Bad
        LD      A,(Terrain_HdrBuf + 124)        ; pages per data file (log2)
        CP      TERRAIN_FILE_PAGES_SHIFT
        JR      NZ,Terrain_CH_Bad
        LD      A,(Terrain_HdrBuf + 8)          ; 50 m samples
        CP      50
        JR      NZ,Terrain_CH_Bad
        LD      A,(Terrain_HdrBuf + 10)         ; 64 samples per block
        CP      64
        JR      NZ,Terrain_CH_Bad
        LD      A,(Terrain_HdrBuf + 36)         ; first section = block table
        CP      1
        JR      NZ,Terrain_CH_Bad
        XOR     A
        RET
Terrain_CH_Bad:
        LD      A,1
        RET


; ------------------------------------------------------------
; Terrain_ComputeSquare
; Turns the name in Terrain_Name (letter, letter, digit, digit) into
; the square's south-west corner in samples from the grid origin:
; Terrain_NewSx0, Terrain_NewSy0. The whole square (200 samples) must
; lie inside the grid. A=0 success, A=1 not a valid square or not in
; the file.
;   OS letters: l1 = 5q + 2 or 3, e100 = 5 (l1 - 5q - 2) + l2 MOD 5,
;               n100 = 19 - (5q + l2 DIV 5)   (letters A..Z, no I)
; ------------------------------------------------------------

Terrain_ComputeSquare:
        LD      A,(Terrain_Name)
        CALL    Terrain_LetterIndex
        JP      C,Terrain_CS_Fail
        CALL    Terrain_Div5                    ; B = q, A = remainder
        LD      C,A
        LD      A,B
        LD      (Terrain_CS_Q),A
        LD      A,C
        SUB     2
        CP      2
        JP      NC,Terrain_CS_Fail              ; remainder must be 2 or 3
        LD      B,A
        ADD     A,A
        ADD     A,A
        ADD     A,B                             ; * 5
        LD      (Terrain_CS_E100),A

        LD      A,(Terrain_Name + 1)
        CALL    Terrain_LetterIndex
        JP      C,Terrain_CS_Fail
        CALL    Terrain_Div5                    ; B = l2 DIV 5, A = l2 MOD 5
        LD      C,A
        LD      A,(Terrain_CS_E100)
        ADD     A,C
        LD      (Terrain_CS_E100),A
        LD      A,(Terrain_CS_Q)
        LD      C,A
        ADD     A,A
        ADD     A,A
        ADD     A,C                             ; q * 5
        ADD     A,B                             ; + l2 DIV 5
        LD      C,A
        LD      A,19
        SUB     C
        JP      C,Terrain_CS_Fail
        LD      (Terrain_CS_N100),A

        LD      A,(Terrain_Name + 2)
        SUB     '0'
        CP      10
        JP      NC,Terrain_CS_Fail
        LD      (Terrain_CS_D1),A
        LD      A,(Terrain_Name + 3)
        SUB     '0'
        CP      10
        JP      NC,Terrain_CS_Fail
        LD      (Terrain_CS_D2),A

        ; sx0 = (e100 * 10 + d1) * 200 - origin_block_x * 64
        LD      A,(Terrain_CS_E100)
        LD      D,A
        LD      E,10
        MUL     D,E
        LD      A,E
        LD      B,A
        LD      A,(Terrain_CS_D1)
        ADD     A,B
        LD      D,A
        LD      E,200
        MUL     D,E
        LD      HL,(Terrain_HdrBuf + 120)
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        EX      DE,HL                           ; HL = square, DE = origin
        OR      A
        SBC     HL,DE
        JP      C,Terrain_CS_Fail
        LD      (Terrain_NewSx0),HL

        ; sy0 = (n100 * 10 + d2) * 200 - origin_block_y * 64
        LD      A,(Terrain_CS_N100)
        LD      D,A
        LD      E,10
        MUL     D,E
        LD      A,E
        LD      B,A
        LD      A,(Terrain_CS_D2)
        ADD     A,B
        LD      D,A
        LD      E,200
        MUL     D,E
        LD      HL,(Terrain_HdrBuf + 122)
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        EX      DE,HL
        OR      A
        SBC     HL,DE
        JP      C,Terrain_CS_Fail
        LD      (Terrain_NewSy0),HL

        JP      Terrain_CheckBounds
Terrain_CS_Fail:
        LD      A,1
        RET

; Terrain_CheckBounds: Terrain_NewSx0 / NewSy0 must leave the whole
; 200-sample square inside the world grid. A=0 yes, A=1 no.
Terrain_CheckBounds:
        ; The last sample (sx0 + 199) must be inside blocks_across * 64.
        LD      HL,(Terrain_NewSx0)
        LD      DE,199
        ADD     HL,DE
        EX      DE,HL
        LD      HL,(Terrain_HdrBuf + 20)
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        OR      A
        SBC     HL,DE                           ; limit - last
        JP      C,Terrain_CS_Fail
        LD      A,H
        OR      L
        JP      Z,Terrain_CS_Fail

        LD      HL,(Terrain_NewSy0)
        LD      DE,199
        ADD     HL,DE
        EX      DE,HL
        LD      HL,(Terrain_HdrBuf + 22)
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        OR      A
        SBC     HL,DE
        JP      C,Terrain_CS_Fail
        LD      A,H
        OR      L
        JP      Z,Terrain_CS_Fail

        XOR     A
        RET

; A = character 'A'..'Z' (not 'I') -> A = 0..24; carry set if invalid.
Terrain_LetterIndex:
        SUB     'A'
        RET     C
        CP      26
        JR      NC,Terrain_LI_Bad
        CP      8                               ; 'I'
        JR      Z,Terrain_LI_Bad
        JR      C,Terrain_LI_Ok
        DEC     A
Terrain_LI_Ok:
        OR      A
        RET
Terrain_LI_Bad:
        SCF
        RET

; A = value (0..255) -> B = A DIV 5, A = A MOD 5.
Terrain_Div5:
        LD      B,0
Terrain_Div5_Loop:
        CP      5
        RET     C
        SUB     5
        INC     B
        JR      Terrain_Div5_Loop


; ------------------------------------------------------------
; Terrain_BuildTables
; Commits the new square position, works out how many blocks it needs and
; fills the five lookup tables for X and Y = 0..199.
; ------------------------------------------------------------

Terrain_BuildTables:
        LD      HL,(Terrain_NewSx0)
        LD      (Terrain_Sx0),HL
        LD      DE,(Terrain_NewSy0)
        LD      (Terrain_Sy0),DE

        ; first block of the window = sample position >> 6
        LD      B,6
Terrain_BT_ShiftX:
        SRL     H
        RR      L
        DJNZ    Terrain_BT_ShiftX
        LD      (Terrain_Wbx0),HL
        LD      H,D
        LD      L,E
        LD      B,6
Terrain_BT_ShiftY:
        SRL     H
        RR      L
        DJNZ    Terrain_BT_ShiftY
        LD      (Terrain_Wby0),HL

        ; blocks needed: 4, or 5 when the square starts 57..63 samples into one
        LD      A,(Terrain_Sx0)
        AND     63
        CP      57
        LD      A,4
        JR      C,Terrain_BT_NCx
        INC     A
Terrain_BT_NCx:
        LD      (Terrain_NCols),A
        LD      A,(Terrain_Sy0)
        AND     63
        CP      57
        LD      A,4
        JR      C,Terrain_BT_NCy
        INC     A
Terrain_BT_NCy:
        LD      (Terrain_NRows),A

        ; window origin block MOD 6 (the slot of the first column and row)
        LD      HL,(Terrain_Wbx0)
        CALL    Terrain_ModW
        LD      (Terrain_Col0),A
        LD      HL,(Terrain_Wby0)
        CALL    Terrain_ModW
        LD      (Terrain_Row0),A

        ; ---- X: slot = (Col0 + block column) MOD 6, offset = (x AND 63) * 2
        LD      DE,(Terrain_Sx0)
        LD      C,0
Terrain_BT_X:
        LD      H,D
        LD      L,E
        LD      B,6
Terrain_BT_XS:
        SRL     H
        RR      L
        DJNZ    Terrain_BT_XS
        PUSH    DE
        LD      DE,(Terrain_Wbx0)
        OR      A
        SBC     HL,DE
        POP     DE
        LD      A,(Terrain_Col0)
        ADD     A,L
        CP      TERRAIN_WIN_BLOCKS
        JR      C,Terrain_BT_XOk
        SUB     TERRAIN_WIN_BLOCKS
Terrain_BT_XOk:
        LD      H,Terrain_XSlotTab >> 8
        LD      L,C
        LD      (HL),A
        LD      A,E
        AND     63
        ADD     A,A
        LD      H,Terrain_XOffTab >> 8
        LD      (HL),A
        INC     DE
        INC     C
        LD      A,C
        CP      200
        JR      NZ,Terrain_BT_X

        ; ---- Y: slot = ((Row0 + block row) MOD 6) * 6,
        ;         address = $C0 + ((y AND 63) >> 1)
        ;         high byte, (y AND 1) * 128 low byte
        LD      DE,(Terrain_Sy0)
        LD      C,0
Terrain_BT_Y:
        LD      H,D
        LD      L,E
        LD      B,6
Terrain_BT_YS:
        SRL     H
        RR      L
        DJNZ    Terrain_BT_YS
        PUSH    DE
        LD      DE,(Terrain_Wby0)
        OR      A
        SBC     HL,DE
        POP     DE
        LD      A,(Terrain_Row0)
        ADD     A,L
        CP      TERRAIN_WIN_BLOCKS
        JR      C,Terrain_BT_YOk
        SUB     TERRAIN_WIN_BLOCKS
Terrain_BT_YOk:
        LD      B,A
        ADD     A,A
        ADD     A,B
        ADD     A,A                             ; * 6
        LD      H,Terrain_YSlotTab >> 8
        LD      L,C
        LD      (HL),A
        LD      A,E
        AND     63
        SRL     A
        ADD     A,TERRAIN_WINDOW_HIGH
        LD      H,Terrain_YHiTab >> 8
        LD      (HL),A
        LD      A,E
        AND     1
        RRCA                                    ; 0 or 128
        LD      H,Terrain_YLoTab >> 8
        LD      (HL),A
        INC     DE
        INC     C
        LD      A,C
        CP      200
        JR      NZ,Terrain_BT_Y
        LD      A,$FF
        LD      (Terrain_CellX),A               ; the cached cell is no longer valid
        RET

; HL MOD TERRAIN_WIN_BLOCKS -> A (HL is a block number, so the loop is short).
Terrain_ModW:
        LD      BC,TERRAIN_WIN_BLOCKS
Terrain_ModW_Loop:
        OR      A
        SBC     HL,BC
        JR      NC,Terrain_ModW_Loop
        ADD     HL,BC
        LD      A,L
        RET


; ------------------------------------------------------------
; Terrain_LoadWindow
; Reads the NCols x NRows blocks (Terrain_Wbx0 + x, Terrain_Wby0 + y) the
; square needs that are not already resident. A block lives in slot
; (row MOD 6) * 6 + (column MOD 6), page Terrain_PageIds[slot].
; A=0 success, A=1 failure.
; ------------------------------------------------------------

Terrain_LoadWindow:
        XOR     A
        LD      (Terrain_LW_Y),A
Terrain_LW_Row:
        XOR     A
        LD      (Terrain_LW_X),A
Terrain_LW_Col:
        ; slot = ((Row0 + y) MOD 6) * 6 + (Col0 + x) MOD 6
        LD      A,(Terrain_Row0)
        LD      B,A
        LD      A,(Terrain_LW_Y)
        ADD     A,B
        CP      TERRAIN_WIN_BLOCKS
        JR      C,Terrain_LW_RowOk
        SUB     TERRAIN_WIN_BLOCKS
Terrain_LW_RowOk:
        LD      B,A
        ADD     A,A
        ADD     A,B
        ADD     A,A                             ; * 6
        LD      B,A
        LD      A,(Terrain_Col0)
        LD      C,A
        LD      A,(Terrain_LW_X)
        ADD     A,C
        CP      TERRAIN_WIN_BLOCKS
        JR      C,Terrain_LW_ColOk
        SUB     TERRAIN_WIN_BLOCKS
Terrain_LW_ColOk:
        ADD     A,B
        LD      (Terrain_LW_Slot),A

        ; block = (Wbx0 + x, Wby0 + y)
        LD      A,(Terrain_LW_X)
        LD      E,A
        LD      D,0
        LD      HL,(Terrain_Wbx0)
        ADD     HL,DE
        LD      (Terrain_BlkX),HL
        LD      A,(Terrain_LW_Y)
        LD      E,A
        LD      D,0
        LD      HL,(Terrain_Wby0)
        ADD     HL,DE
        LD      (Terrain_BlkY),HL

        CALL    Terrain_IsResident
        JR      Z,Terrain_LW_Next

        CALL    Terrain_SlotPage                ; Terrain_BlkPage = page of the slot
        CALL    Terrain_LoadBlock
        OR      A
        RET     NZ
        CALL    Terrain_SetResident

Terrain_LW_Next:
        LD      A,(Terrain_LW_X)
        INC     A
        LD      (Terrain_LW_X),A
        LD      B,A
        LD      A,(Terrain_NCols)
        CP      B
        JP      NZ,Terrain_LW_Col
        LD      A,(Terrain_LW_Y)
        INC     A
        LD      (Terrain_LW_Y),A
        LD      B,A
        LD      A,(Terrain_NRows)
        CP      B
        JP      NZ,Terrain_LW_Row
        XOR     A
        RET


; Terrain_SlotPage: Terrain_BlkPage = Terrain_PageIds[Terrain_LW_Slot].
Terrain_SlotPage:
        LD      A,(Terrain_LW_Slot)
        LD      E,A
        LD      D,0
        LD      HL,Terrain_PageIds
        ADD     HL,DE
        LD      A,(HL)
        LD      (Terrain_BlkPage),A
        RET

; Terrain_IsResident: Z if slot Terrain_LW_Slot already holds block
; (Terrain_BlkX, Terrain_BlkY). Clobbers AF, BC, DE, HL.
Terrain_IsResident:
        LD      A,(Terrain_LW_Slot)
        ADD     A,A
        LD      C,A
        LD      B,0
        LD      HL,Terrain_ResBx
        ADD     HL,BC
        LD      E,(HL)
        INC     HL
        LD      D,(HL)
        LD      HL,(Terrain_BlkX)
        OR      A
        SBC     HL,DE
        RET     NZ
        LD      HL,Terrain_ResBy
        ADD     HL,BC
        LD      E,(HL)
        INC     HL
        LD      D,(HL)
        LD      HL,(Terrain_BlkY)
        OR      A
        SBC     HL,DE
        RET

; Terrain_SetResident: slot Terrain_LW_Slot now holds (BlkX, BlkY).
Terrain_SetResident:
        LD      A,(Terrain_LW_Slot)
        ADD     A,A
        LD      C,A
        LD      B,0
        LD      HL,Terrain_ResBx
        ADD     HL,BC
        LD      DE,(Terrain_BlkX)
        LD      (HL),E
        INC     HL
        LD      (HL),D
        LD      HL,Terrain_ResBy
        ADD     HL,BC
        LD      DE,(Terrain_BlkY)
        LD      (HL),E
        INC     HL
        LD      (HL),D
        RET

; Terrain_ClearResident: slot Terrain_LW_Slot holds nothing valid.
Terrain_ClearResident:
        LD      A,(Terrain_LW_Slot)
        ADD     A,A
        LD      C,A
        LD      B,0
        LD      HL,Terrain_ResBx
        ADD     HL,BC
        LD      (HL),$FF
        INC     HL
        LD      (HL),$FF
        LD      HL,Terrain_ResBy
        ADD     HL,BC
        LD      (HL),$FF
        INC     HL
        LD      (HL),$FF
        RET

; Terrain_SlotOfBlock: A = slot of block (Terrain_BlkX, Terrain_BlkY).
Terrain_SlotOfBlock:
        LD      HL,(Terrain_BlkX)
        CALL    Terrain_ModW
        LD      (Terrain_SB_Col),A
        LD      HL,(Terrain_BlkY)
        CALL    Terrain_ModW
        LD      B,A
        ADD     A,A
        ADD     A,B
        ADD     A,A                             ; * 6
        LD      B,A
        LD      A,(Terrain_SB_Col)
        ADD     A,B
        RET


; ------------------------------------------------------------
; Terrain_LoadBlock
; In: Terrain_BlkX, Terrain_BlkY = block, Terrain_BlkPage = page to
; fill. A block outside the grid or marked absent is filled with sea.
; A=0 success, A=1 failure.
; ------------------------------------------------------------

Terrain_LoadBlock:
        LD      HL,(Terrain_BlkX)
        LD      DE,(Terrain_HdrBuf + 20)
        OR      A
        SBC     HL,DE
        JP      NC,Terrain_LB_Sea               ; east of the grid
        LD      HL,(Terrain_BlkY)
        LD      DE,(Terrain_HdrBuf + 22)
        OR      A
        SBC     HL,DE
        JP      NC,Terrain_LB_Sea               ; north of the grid

        ; idx = by * blocks_across + bx
        LD      BC,(Terrain_HdrBuf + 20)
        LD      DE,(Terrain_BlkY)
        CALL    Terrain_Mul16                   ; HL:DE
        LD      (Terrain_Idx),DE
        LD      (Terrain_Idx + 2),HL
        LD      HL,(Terrain_Idx)
        LD      DE,(Terrain_BlkX)
        ADD     HL,DE
        LD      (Terrain_Idx),HL
        JR      NC,Terrain_LB_NoCarry
        LD      HL,(Terrain_Idx + 2)
        INC     HL
        LD      (Terrain_Idx + 2),HL
Terrain_LB_NoCarry:

        ; Off32 = idx * 4 + block table offset
        LD      HL,(Terrain_Idx)
        LD      DE,(Terrain_Idx + 2)
        ADD     HL,HL
        RL      E
        RL      D
        ADD     HL,HL
        RL      E
        RL      D
        LD      BC,(Terrain_HdrBuf + 40)
        ADD     HL,BC
        LD      BC,(Terrain_HdrBuf + 42)
        EX      DE,HL
        ADC     HL,BC
        LD      (Terrain_Off32),DE
        LD      (Terrain_Off32 + 2),HL

        CALL    Terrain_SeekTo
        JP      C,Terrain_LB_Error
        LD      A,(Terrain_FileHandle)
        LD      IX,Terrain_TabBuf
        LD      BC,4
        RST     $08
        DEFB    $9D
        JP      C,Terrain_LB_Error

        LD      HL,(Terrain_TabBuf + 2)         ; page numbers must fit 16 bits
        LD      A,H
        OR      L
        JP      NZ,Terrain_LB_Error
        LD      HL,(Terrain_TabBuf)
        LD      A,H
        OR      L
        JP      Z,Terrain_LB_Sea                ; 0 = absent block

        ; q = page - page0; data file = q >> 8; offset in it = (q AND 255) << 13
        LD      DE,(Terrain_HdrBuf + 34)
        OR      A
        SBC     HL,DE
        JP      C,Terrain_LB_Error
        LD      A,H
        LD      (Terrain_WantIdx),A
        LD      A,L
        AND     7
        RRCA
        RRCA
        RRCA
        LD      (Terrain_Off32 + 1),A
        XOR     A
        LD      (Terrain_Off32),A
        LD      A,L
        RRCA
        RRCA
        RRCA
        AND     $1F                             ; (q AND 255) >> 3
        LD      L,A
        LD      H,0
        LD      (Terrain_Off32 + 2),HL
        CALL    Terrain_OpenData
        OR      A
        JP      NZ,Terrain_LB_Error
        CALL    Terrain_SeekData
        JP      C,Terrain_LB_Error

        LD      A,(Terrain_BlkPage)
        LD      B,A
        LD      A,TERRAIN_MMU_SLOT
        CALL    MMU_MapPage
        OR      A
        JP      NZ,Terrain_LB_Error
        LD      A,(Terrain_DataHandle)
        LD      IX,TERRAIN_WINDOW
        LD      BC,TERRAIN_PAGE_SIZE
        RST     $08
        DEFB    $9D
        JR      C,Terrain_LB_ReadError
        LD      A,B
        CP      $20                             ; a full 8192 bytes?
        JR      NZ,Terrain_LB_ReadError
        IF PI_BRIDGE
        LD      HL,PIP_MarkBlock                ; the Pi keeps a copy of every resident block (pi_glue.asm)
        CALL    Pi_Hook
        ENDIF
        CALL    MMU_RestorePage
        OR      A
        JP      NZ,Terrain_LB_Error
        XOR     A
        RET

Terrain_LB_ReadError:
        CALL    MMU_RestorePage
        JP      Terrain_LB_Error

Terrain_LB_Sea:
        LD      A,(Terrain_BlkPage)
        LD      B,A
        LD      A,TERRAIN_MMU_SLOT
        CALL    MMU_MapPage
        OR      A
        JP      NZ,Terrain_LB_Error
        LD      HL,TERRAIN_WINDOW
        LD      (HL),TERRAIN_SEA_WORD & $FF
        INC     HL
        LD      (HL),TERRAIN_SEA_WORD >> 8
        LD      HL,TERRAIN_WINDOW
        LD      DE,TERRAIN_WINDOW + 2
        LD      BC,TERRAIN_PAGE_SIZE - 2
        LDIR
        IF PI_BRIDGE
        LD      HL,PIP_PushSea                  ; an all-sea block: 4 bytes to the Pi instead of 8 KB
        CALL    Pi_Hook
        ENDIF
        CALL    MMU_RestorePage
        OR      A
        JP      NZ,Terrain_LB_Error
        XOR     A
        RET

Terrain_LB_Error:
        LD      A,1
        RET


; ------------------------------------------------------------
; Terrain_Scroll (see the notes at the top)
; In: B = block step in X, C = block step in Y (each -1, 0 or +1)
; ------------------------------------------------------------

Terrain_Scroll:
        PUSH    BC
        CALL    Terrain_SpeedUp
        POP     BC
        CALL    Terrain_Scroll_Body
        JP      Terrain_SpeedRestoreKeepA

Terrain_Scroll_Body:
        LD      A,(Terrain_Loaded)
        OR      A
        JR      Z,Terrain_Scroll_Edge
        LD      A,C
        PUSH    AF
        LD      A,B
        CALL    Terrain_Step64                  ; HL = 64 * step
        LD      DE,(Terrain_Sx0)
        ADD     HL,DE
        BIT     7,H
        JR      NZ,Terrain_Scroll_EdgePop       ; below the grid origin
        LD      (Terrain_NewSx0),HL
        POP     AF
        CALL    Terrain_Step64
        LD      DE,(Terrain_Sy0)
        ADD     HL,DE
        BIT     7,H
        JR      NZ,Terrain_Scroll_Edge
        LD      (Terrain_NewSy0),HL
        CALL    Terrain_CheckBounds
        OR      A
        JR      NZ,Terrain_Scroll_Edge

        ; Open the file; nothing has been changed yet.
        XOR     A
        LD      (Terrain_FileOpen),A
        LD      A,'*'
        LD      IX,Terrain_Filename
        LD      B,$01
        RST     $08
        DEFB    $9A
        JR      C,Terrain_Scroll_Edge
        LD      (Terrain_FileHandle),A
        LD      A,1
        LD      (Terrain_FileOpen),A

        CALL    Terrain_BuildTables
        CALL    Terrain_LoadWindow
        OR      A
        JP      NZ,Terrain_Load_Failed          ; the window is damaged: fatal
        CALL    Terrain_CloseFile
        XOR     A
        RET

Terrain_Scroll_EdgePop:
        POP     AF
Terrain_Scroll_Edge:
        LD      A,2
        RET

; A = -1, 0 or +1 -> HL = A * 64 (signed).
Terrain_Step64:
        LD      L,A
        ADD     A,A
        SBC     A,A
        LD      H,A
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        RET


; ------------------------------------------------------------
; Terrain_GetWorldXY
; In:  B = X, C = Y (0..199)
; Out: HL = world X, DE = world Y: samples of 50 m from the OS grid
;      origin, so easting = HL * 50 m, northing = DE * 50 m.
; ------------------------------------------------------------

Terrain_GetWorldXY:
        LD      HL,(Terrain_HdrBuf + 120)
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        LD      DE,(Terrain_Sx0)
        ADD     HL,DE
        LD      E,B
        LD      D,0
        ADD     HL,DE
        PUSH    HL
        LD      HL,(Terrain_HdrBuf + 122)
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        LD      DE,(Terrain_Sy0)
        ADD     HL,DE
        LD      E,C
        LD      D,0
        ADD     HL,DE
        EX      DE,HL
        POP     HL
        RET


; ------------------------------------------------------------
; Terrain_GotoWorld (see the notes at the top)
; In: HL = world X, DE = world Y (50 m samples from the OS grid origin)
; ------------------------------------------------------------

Terrain_GotoWorld:
        PUSH    HL
        PUSH    DE
        CALL    Terrain_SpeedUp
        POP     DE
        POP     HL
        CALL    Terrain_GotoWorld_Body
        JP      Terrain_SpeedRestoreKeepA       ; keeps A, B and C

Terrain_GotoWorld_Body:
        LD      (Terrain_GW_WX),HL
        LD      (Terrain_GW_WY),DE
        LD      A,(Terrain_Loaded)
        OR      A
        JP      Z,Terrain_GW_Edge

        ; target in samples from the grid origin
        LD      HL,(Terrain_HdrBuf + 120)
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        EX      DE,HL
        LD      HL,(Terrain_GW_WX)
        OR      A
        SBC     HL,DE
        JP      C,Terrain_GW_Edge
        LD      (Terrain_GW_TX),HL
        LD      HL,(Terrain_HdrBuf + 122)
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        EX      DE,HL
        LD      HL,(Terrain_GW_WY)
        OR      A
        SBC     HL,DE
        JP      C,Terrain_GW_Edge
        LD      (Terrain_GW_TY),HL

        ; square origin = target - 100, kept inside the grid
        LD      HL,(Terrain_GW_TX)
        LD      DE,(Terrain_HdrBuf + 20)
        CALL    Terrain_Clamp100
        JP      C,Terrain_GW_Edge
        LD      (Terrain_NewSx0),HL
        LD      HL,(Terrain_GW_TY)
        LD      DE,(Terrain_HdrBuf + 22)
        CALL    Terrain_Clamp100
        JP      C,Terrain_GW_Edge
        LD      (Terrain_NewSy0),HL
        CALL    Terrain_CheckBounds
        OR      A
        JP      NZ,Terrain_GW_Edge

        XOR     A
        LD      (Terrain_FileOpen),A
        LD      A,'*'
        LD      IX,Terrain_Filename
        LD      B,$01
        RST     $08
        DEFB    $9A
        JP      C,Terrain_GW_Edge
        LD      (Terrain_FileHandle),A
        LD      A,1
        LD      (Terrain_FileOpen),A

        LD      A,4
        OUT     ($FE),A
        CALL    Terrain_BuildTables
        CALL    Terrain_LoadWindow
        OR      A
        JP      NZ,Terrain_Load_Failed          ; the window is damaged: fatal
        CALL    Terrain_CloseFile

        LD      HL,(Terrain_GW_TX)
        LD      DE,(Terrain_Sx0)
        OR      A
        SBC     HL,DE
        LD      B,L                             ; camera X = target - origin
        LD      HL,(Terrain_GW_TY)
        LD      DE,(Terrain_Sy0)
        OR      A
        SBC     HL,DE
        LD      C,L
        PUSH    BC
        CALL    Terrain_BackdropSync            ; the backdrop around the new place (a failure is not fatal)
        POP     BC
        XOR     A
        RET

Terrain_GW_Edge:
        LD      A,2
        RET

; HL = target t (samples from the grid origin), DE = blocks across the grid.
; Out: HL = the square's origin t - 100, clamped to 0 .. blocks * 64 - 200;
;      carry set if t is outside the grid.
Terrain_Clamp100:
        LD      (Terrain_GW_T),HL
        EX      DE,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        LD      (Terrain_GW_L),HL               ; L = blocks * 64
        LD      DE,(Terrain_GW_T)
        OR      A
        SBC     HL,DE                           ; L - t
        JR      Z,Terrain_Clamp_Out
        JR      C,Terrain_Clamp_Out
        LD      HL,(Terrain_GW_T)
        LD      DE,100
        OR      A
        SBC     HL,DE
        JR      NC,Terrain_Clamp_Low
        LD      HL,0
Terrain_Clamp_Low:
        LD      (Terrain_GW_O),HL
        LD      HL,(Terrain_GW_L)
        LD      DE,200
        OR      A
        SBC     HL,DE                           ; largest origin
        LD      DE,(Terrain_GW_O)
        OR      A
        SBC     HL,DE                           ; largest - o
        JR      NC,Terrain_Clamp_Ok
        LD      HL,(Terrain_GW_L)
        LD      DE,200
        OR      A
        SBC     HL,DE
        RET                                     ; carry clear
Terrain_Clamp_Ok:
        LD      HL,(Terrain_GW_O)
        OR      A
        RET
Terrain_Clamp_Out:
        SCF
        RET


; ------------------------------------------------------------
; Terrain_Prefetch (see the notes at the top)
; In: B = camera X, C = camera Y (integer parts)
; Safe because the spare column or row never holds a block the square
; needs: the block it replaces is 6 columns (or rows) away, and the square
; needs at most 5 in a row. Nothing depends on it: Terrain_Scroll loads
; whatever is still missing.
; ------------------------------------------------------------

Terrain_Prefetch:
        LD      A,(Terrain_Loaded)
        OR      A
        RET     Z
        PUSH    BC
        CALL    Terrain_BackdropUpdate          ; re-centre the distant backdrop if needed
        POP     BC
        LD      A,(Terrain_PF_Count)
        INC     A
        LD      (Terrain_PF_Count),A
        CP      TERRAIN_PREFETCH_INTERVAL
        RET     C
        LD      A,B
        LD      (Terrain_PF_CamX),A
        LD      A,C
        LD      (Terrain_PF_CamY),A

        ; ---- ahead in X
        LD      A,(Terrain_PF_CamX)
        CP      TERRAIN_PREFETCH_HIGH
        JR      NC,Terrain_PF_East
        CP      TERRAIN_PREFETCH_LOW
        JR      NC,Terrain_PF_TryY              ; dead band: nothing ahead
        LD      HL,(Terrain_Wbx0)               ; west: column Wbx0 - 1
        LD      A,H
        OR      L
        JR      Z,Terrain_PF_TryY
        DEC     HL
        JR      Terrain_PF_XGo
Terrain_PF_East:
        LD      A,(Terrain_NCols)               ; east: column Wbx0 + NCols
        LD      E,A
        LD      D,0
        LD      HL,(Terrain_Wbx0)
        ADD     HL,DE
        LD      DE,(Terrain_HdrBuf + 20)
        PUSH    HL
        OR      A
        SBC     HL,DE
        POP     HL
        JR      NC,Terrain_PF_TryY              ; beyond the grid
Terrain_PF_XGo:
        LD      (Terrain_BlkX),HL
        LD      A,(Terrain_NRows)
        LD      B,A
        LD      HL,(Terrain_Wby0)
Terrain_PF_XRow:
        PUSH    BC
        PUSH    HL
        LD      (Terrain_BlkY),HL
        CALL    Terrain_PF_Try                  ; A = 1 if it read a block
        POP     HL
        POP     BC
        OR      A
        JR      NZ,Terrain_PF_Done
        INC     HL
        DJNZ    Terrain_PF_XRow

Terrain_PF_TryY:
        ; ---- ahead in Y
        LD      A,(Terrain_PF_CamY)
        CP      TERRAIN_PREFETCH_HIGH
        JR      NC,Terrain_PF_North
        CP      TERRAIN_PREFETCH_LOW
        RET     NC
        LD      HL,(Terrain_Wby0)               ; south: row Wby0 - 1
        LD      A,H
        OR      L
        RET     Z
        DEC     HL
        JR      Terrain_PF_YGo
Terrain_PF_North:
        LD      A,(Terrain_NRows)               ; north: row Wby0 + NRows
        LD      E,A
        LD      D,0
        LD      HL,(Terrain_Wby0)
        ADD     HL,DE
        LD      DE,(Terrain_HdrBuf + 22)
        PUSH    HL
        OR      A
        SBC     HL,DE
        POP     HL
        RET     NC
Terrain_PF_YGo:
        LD      (Terrain_BlkY),HL
        LD      A,(Terrain_NCols)
        LD      B,A
        LD      HL,(Terrain_Wbx0)
Terrain_PF_YCol:
        PUSH    BC
        PUSH    HL
        LD      (Terrain_BlkX),HL
        CALL    Terrain_PF_Try
        POP     HL
        POP     BC
        OR      A
        JR      NZ,Terrain_PF_Done
        INC     HL
        DJNZ    Terrain_PF_YCol
        RET
Terrain_PF_Done:
        XOR     A
        LD      (Terrain_PF_Count),A
        RET

; Terrain_PF_Try: block (Terrain_BlkX, Terrain_BlkY). A = 0 already resident,
; A = 1 it tried to read it (success or not).
Terrain_PF_Try:
        CALL    Terrain_SlotOfBlock
        LD      (Terrain_LW_Slot),A
        CALL    Terrain_IsResident
        JR      NZ,Terrain_PF_Load
        XOR     A
        RET
Terrain_PF_Load:
        CALL    Terrain_SlotPage
        CALL    Terrain_ClearResident           ; the old block in that page is going
        CALL    Terrain_SpeedUp
        XOR     A
        LD      (Terrain_FileOpen),A
        LD      A,'*'
        LD      IX,Terrain_Filename
        LD      B,$01
        RST     $08
        DEFB    $9A
        JR      C,Terrain_PF_End
        LD      (Terrain_FileHandle),A
        LD      A,1
        LD      (Terrain_FileOpen),A
        CALL    Terrain_LoadBlock
        OR      A
        JR      NZ,Terrain_PF_Close
        CALL    Terrain_SetResident
Terrain_PF_Close:
        CALL    Terrain_CloseFile
Terrain_PF_End:
        CALL    Terrain_SpeedRestoreKeepA
        LD      A,1
        RET


; ------------------------------------------------------------
; CPU speed for loading. NextReg $07: write bits 1..0 = speed (3 = 28 MHz);
; read bits 1..0 = the programmed speed.
; ------------------------------------------------------------

Terrain_SpeedUp:
        LD      BC,MMU_NEXTREG_SELECT
        LD      A,$07
        OUT     (C),A
        INC     B
        IN      A,(C)
        AND     3
        LD      (Terrain_SavedSpeed),A
        LD      A,3
        OUT     (C),A
        RET

; Puts the speed back, keeping A and the flags.
Terrain_SpeedRestoreKeepA:
        PUSH    AF
        PUSH    BC
        LD      BC,MMU_NEXTREG_SELECT
        LD      A,$07
        OUT     (C),A
        INC     B
        LD      A,(Terrain_SavedSpeed)
        OUT     (C),A
        POP     BC
        POP     AF
        RET


; ------------------------------------------------------------
; Terrain_GridRef
; In:  B = X, C = Y (0..199)
; Out: HL = "SD 960 788", zero-terminated: the 100 km square letters, then
;      easting and northing within it in 100 m (3 figures each).
;      OS letters: a = 19 - n100, l1 = 5 (a DIV 5) + 2 + e100 DIV 5,
;      l2 = 5 (a MOD 5) + e100 MOD 5 (A..Z without I).
; ------------------------------------------------------------

Terrain_GridRef:
        CALL    Terrain_GetWorldXY              ; HL = E, DE = N (50 m samples)
        SRL     H
        RR      L                               ; E in 100 m
        EX      DE,HL
        SRL     H
        RR      L                               ; N in 100 m
        PUSH    HL
        EX      DE,HL
        CALL    Terrain_DivMod1000              ; B = 100 km squares, HL = 0..999
        LD      A,B
        LD      (Terrain_GR_E100),A
        LD      DE,Terrain_GridRefBuf + 3
        CALL    Terrain_Digits3
        POP     HL
        CALL    Terrain_DivMod1000
        LD      A,B
        LD      (Terrain_GR_N100),A
        LD      DE,Terrain_GridRefBuf + 7
        CALL    Terrain_Digits3

        LD      A,19
        LD      HL,Terrain_GR_N100
        SUB     (HL)                            ; a = 19 - n100
        CALL    Terrain_Div5                    ; B = a DIV 5, A = a MOD 5
        LD      (Terrain_GR_R),A
        LD      A,B
        LD      C,A
        ADD     A,A
        ADD     A,A
        ADD     A,C                             ; 5 * (a DIV 5)
        ADD     A,2
        LD      (Terrain_GR_L1),A
        LD      A,(Terrain_GR_E100)
        CALL    Terrain_Div5                    ; B = e100 DIV 5, A = e100 MOD 5
        LD      C,A
        LD      A,(Terrain_GR_L1)
        ADD     A,B
        CALL    Terrain_LetterChar
        LD      (Terrain_GridRefBuf),A
        LD      A,(Terrain_GR_R)
        LD      B,A
        ADD     A,A
        ADD     A,A
        ADD     A,B                             ; 5 * (a MOD 5)
        ADD     A,C
        CALL    Terrain_LetterChar
        LD      (Terrain_GridRefBuf + 1),A
        LD      HL,Terrain_GridRefBuf
        RET

; A = letter index 0..24 -> character (no I).
Terrain_LetterChar:
        CP      8
        JR      C,Terrain_LC_Ok
        INC     A
Terrain_LC_Ok:
        ADD     A,'A'
        RET

; HL -> B = HL DIV 1000, HL = HL MOD 1000.
Terrain_DivMod1000:
        LD      B,0
        LD      DE,1000
Terrain_DM_Loop:
        OR      A
        SBC     HL,DE
        JR      C,Terrain_DM_Done
        INC     B
        JR      Terrain_DM_Loop
Terrain_DM_Done:
        ADD     HL,DE
        RET

; HL = 0..999 -> three digit characters written at DE (DE advances).
Terrain_Digits3:
        LD      BC,100
        CALL    Terrain_Digit
        LD      BC,10
        CALL    Terrain_Digit
        LD      A,L
        ADD     A,'0'
        LD      (DE),A
        INC     DE
        RET

Terrain_Digit:
        LD      A,'0'
Terrain_Digit_Loop:
        OR      A
        SBC     HL,BC
        JR      C,Terrain_Digit_Done
        INC     A
        JR      Terrain_Digit_Loop
Terrain_Digit_Done:
        ADD     HL,BC
        LD      (DE),A
        INC     DE
        RET


; Terrain_SeekTo: seek to the 32-bit offset Terrain_Off32 from the start
; of the file. Carry set on error. The mode (0 = from the start) is given
; in both L and IXL, as in worldtest.asm (which proved it on JNEXT).
Terrain_SeekTo:
        LD      A,(Terrain_FileHandle)
Terrain_SeekHandle:
        LD      BC,(Terrain_Off32 + 2)
        LD      DE,(Terrain_Off32)
        LD      IX,0
        LD      L,0
        RST     $08
        DEFB    $9F
        RET

; Terrain_SeekData: as Terrain_SeekTo, in the open data file.
Terrain_SeekData:
        LD      A,(Terrain_DataHandle)
        JR      Terrain_SeekHandle

; Terrain_OpenData: make data file number (Terrain_WantIdx) the open one,
; closing the previous one if it differs. Terrain/w000.bin .. w255.bin.
; A=0 ok, A=1 error. Clobbers AF, BC, DE, HL, IX.
Terrain_OpenData:
        LD      A,(Terrain_DataOpen)
        OR      A
        JR      Z,Terrain_OD_Open
        LD      A,(Terrain_DataIdx)
        LD      B,A
        LD      A,(Terrain_WantIdx)
        CP      B
        JR      Z,Terrain_OD_Ok                 ; already the right file
        CALL    Terrain_CloseData
        OR      A
        JR      NZ,Terrain_OD_Fail
Terrain_OD_Open:
        LD      A,(Terrain_WantIdx)
        LD      HL,Terrain_DataName + 9         ; the three digits
        LD      B,100
        CALL    Terrain_OD_Digit
        LD      B,10
        CALL    Terrain_OD_Digit
        ADD     A,'0'
        LD      (HL),A
        LD      A,'*'
        LD      IX,Terrain_DataName
        LD      B,$01
        RST     $08
        DEFB    $9A
        JR      C,Terrain_OD_Fail
        LD      (Terrain_DataHandle),A
        LD      A,(Terrain_WantIdx)
        LD      (Terrain_DataIdx),A
        LD      A,1
        LD      (Terrain_DataOpen),A
Terrain_OD_Ok:
        XOR     A
        RET
Terrain_OD_Fail:
        LD      A,1
        RET

; In: A = number left, B = divisor, HL = where to put the digit.
; Out: (HL) = digit, HL + 1, A = remainder.
Terrain_OD_Digit:
        LD      C,'0'
Terrain_OD_Dig_L:
        CP      B
        JR      C,Terrain_OD_Dig_Done
        SUB     B
        INC     C
        JR      Terrain_OD_Dig_L
Terrain_OD_Dig_Done:
        LD      (HL),C
        INC     HL
        RET

; Terrain_CloseData: closes the data file if one is open. A=0 ok, A=1 error.
Terrain_CloseData:
        LD      A,(Terrain_DataOpen)
        OR      A
        RET     Z
        XOR     A
        LD      (Terrain_DataOpen),A
        LD      A,(Terrain_DataHandle)
        RST     $08
        DEFB    $9B
        JR      C,Terrain_CD_Error
        XOR     A
        RET
Terrain_CD_Error:
        LD      A,1
        RET

; Terrain_Mul16: BC * DE -> HL:DE (HL = high word)
Terrain_Mul16:
        LD      HL,0
        LD      A,16
        LD      (Terrain_MulCnt),A
Terrain_Mul16_Loop:
        BIT     0,E
        JR      Z,Terrain_Mul16_Skip
        ADD     HL,BC
        JR      Terrain_Mul16_Shift
Terrain_Mul16_Skip:
        OR      A
Terrain_Mul16_Shift:
        RR      H
        RR      L
        RR      D
        RR      E
        LD      A,(Terrain_MulCnt)
        DEC     A
        LD      (Terrain_MulCnt),A
        JR      NZ,Terrain_Mul16_Loop
        RET


; ============================================================
; Terrain_ReadWord
; In:  B = X (0..199), C = Y (0..199), both already range-checked
; Out: HL = sample word, A=0 and carry clear; A=1 and carry set on error
; Clobbers AF, BC, DE, HL.
; ============================================================

Terrain_ReadWord:
        LD      H,Terrain_XSlotTab >> 8
        LD      L,B
        LD      A,(HL)
        LD      H,Terrain_YSlotTab >> 8
        LD      L,C
        ADD     A,(HL)
        LD      E,A
        LD      D,0
        LD      HL,Terrain_PageIds
        ADD     HL,DE
        LD      A,(HL)
        LD      (Terrain_RWPage),A

        LD      H,Terrain_XOffTab >> 8
        LD      L,B
        LD      E,(HL)
        LD      H,Terrain_YLoTab >> 8
        LD      L,C
        LD      A,(HL)
        ADD     A,E
        LD      E,A
        LD      H,Terrain_YHiTab >> 8
        LD      L,C
        LD      D,(HL)                          ; DE = address in the window

; Terrain_RW_Map: Terrain_RWPage = the page, DE = the address in the window -> HL = the word
; (also entered from Terrain_BackdropGet).
Terrain_RW_Map:
        LD      A,(Terrain_SessionActive)
        OR      A
        JR      NZ,Terrain_RW_Fast

        PUSH    DE
        LD      A,(Terrain_RWPage)
        LD      B,A
        LD      A,TERRAIN_MMU_SLOT
        CALL    MMU_MapPage
        OR      A
        POP     DE                              ; POP leaves the flags alone
        JR      NZ,Terrain_RW_Error
        LD      A,(DE)
        LD      L,A
        INC     DE
        LD      A,(DE)
        LD      H,A
        PUSH    HL
        CALL    MMU_RestorePage
        OR      A
        POP     HL
        JR      NZ,Terrain_RW_Error
        XOR     A
        RET

Terrain_RW_Fast:
        ; Inside a sampling session: write the MMU register directly,
        ; unless that page is already mapped.
        LD      A,(Terrain_RWPage)
        LD      B,A
        LD      A,(Terrain_CurrentPage)
        CP      B
        JR      Z,Terrain_RW_Read
        LD      A,B
        LD      (Terrain_CurrentPage),A
        LD      L,B                             ; keep the page in L
        LD      BC,MMU_NEXTREG_SELECT
        LD      A,MMU_NEXTREG_MMU0 + TERRAIN_MMU_SLOT
        OUT     (C),A
        INC     B                               ; BC = MMU_NEXTREG_DATA
        OUT     (C),L
Terrain_RW_Read:
        LD      A,(DE)
        LD      L,A
        INC     DE
        LD      A,(DE)
        LD      H,A
        XOR     A
        RET

Terrain_RW_Error:
        LD      A,1
        SCF
        RET

; Terrain_ReadHeight: as Terrain_ReadWord but with the water bits removed.
Terrain_ReadHeight:
        CALL    Terrain_ReadWord
        RET     C
        LD      A,H
        AND     $3F
        LD      H,A
        XOR     A
        RET


; ------------------------------------------------------------
; Terrain_BeginSampling / Terrain_EndSampling
; Brackets a burst of lookups (see the notes at the top).
; ------------------------------------------------------------

Terrain_BeginSampling:
        LD      A,I
        LD      A,0                             ; LD does not change the flags
        JP      PO,Terrain_Begin_Off            ; P/V = IFF2: interrupts were off
        INC     A
Terrain_Begin_Off:
        LD      (Terrain_SessionEI),A
        ; No DI here: interrupts stay on during the burst. Our own frame handler (interrupt.asm) uses no port and no
        ; mapping, and each page change below is a self-contained select + write.
        LD      BC,MMU_NEXTREG_SELECT
        LD      A,MMU_NEXTREG_MMU0 + TERRAIN_MMU_SLOT
        OUT     (C),A
        INC     B
        IN      A,(C)
        LD      (Terrain_SavedPage),A
        LD      A,$FF
        LD      (Terrain_CurrentPage),A
        LD      A,1
        LD      (Terrain_SessionActive),A
        RET

Terrain_EndSampling:
        LD      BC,MMU_NEXTREG_SELECT
        LD      A,MMU_NEXTREG_MMU0 + TERRAIN_MMU_SLOT
        OUT     (C),A
        INC     B
        LD      A,(Terrain_SavedPage)
        OUT     (C),A
        XOR     A
        LD      (Terrain_SessionActive),A
        LD      A,(Terrain_SessionEI)
        OR      A
        RET     Z
        EI
        RET


; ============================================================
; Distant backdrop window (handover 14.7, stage 2)
;
; Terrain/bd800.bin (build_world.py backdrop) holds one u16 per 800 m post:
; the highest fine height (dm) of its 16 x 16 samples, sea = 0, in blocks
; of 64 x 64 posts (8 KB), dense, row 0 = south. Block (BX, BY) is at file
; offset (BY * NBX + BX) * 8192, NBX = (blocks across the world + 15) / 16.
;
; A 2 x 2 block window (the 4 extra pages Terrain_PageIds[36..39]; block
; (BX, BY) lives in slot 36 + (BY AND 1) * 2 + (BX AND 1)) keeps the camera
; at least TERRAIN_BD_MARGIN posts (20 km) from every edge: the window
; origin is (camera post - 32) rounded down to a block, 0 at the west and
; south edge of the grid. It is re-read, only the blocks not already held,
; when the camera comes within the margin of an edge. Blocks beyond the file
; read as sea (0). With no file the backdrop stays invalid (A = 1 below).
;
;   Terrain_BackdropUpdate  B, C = camera X, Y (0..199). Once per frame
;                           (Terrain_Prefetch does it) and after a jump
;                           (Terrain_GotoWorld does it). Loads at 28 MHz.
;                           Clobbers everything; A = 0 nothing to do or loaded,
;                           A = 1 a read failed (the backdrop is invalid).
;   Terrain_BackdropLocate  B, C = camera X, Y; D, E = the camera's X and Y
;                           fraction bytes (1/256 sample).
;                           -> B, C = local post X, Y (0..127), D, E = fractions
;                           of a post (1/256); A = 0. A = 1: invalid or outside.
;   Terrain_BackdropGet     B, C = local post (0..127) -> HL = height in dm,
;                           A = 0, carry clear; A = 1, carry set on error.
;   Terrain_BackdropInterp  B, C = lower corner post, D, E = fractions -> HL.
;                           Bilinear, the edge repeats at 127. Clobbers
;                           Terrain_H00..H11 and the fine cell cache.
; Both lookups work inside a sampling session (they share Terrain_RW_Map).
; A post's value sits at its south-west corner (sample 16 * post).
; ============================================================

; Terrain_BackdropPlan: B, C = camera X, Y. A = 0 nothing to do, A = 1 the
; window must move (Terrain_BdNewPx0 / Py0 = the new origin, in posts).
Terrain_BackdropPlan:
        LD      A,(Terrain_Loaded)
        OR      A
        RET     Z                               ; A = 0
        LD      HL,(Terrain_Sx0)
        LD      E,B
        LD      D,0
        ADD     HL,DE                           ; camera X in samples from the grid origin
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L                               ; / 16 = post
        LD      (Terrain_BdPx),HL
        CALL    Terrain_BD_Origin
        LD      (Terrain_BdNewPx0),HL
        LD      HL,(Terrain_Sy0)
        LD      E,C
        LD      D,0
        ADD     HL,DE
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L
        LD      (Terrain_BdPy),HL
        CALL    Terrain_BD_Origin
        LD      (Terrain_BdNewPy0),HL

        LD      A,(Terrain_BdValid)
        OR      A
        JR      Z,Terrain_BD_Plan_Cmp
        LD      HL,(Terrain_BdPx)
        LD      DE,(Terrain_BdPx0)
        CALL    Terrain_BD_InBand
        JR      C,Terrain_BD_Plan_Cmp
        LD      HL,(Terrain_BdPy)
        LD      DE,(Terrain_BdPy0)
        CALL    Terrain_BD_InBand
        JR      C,Terrain_BD_Plan_Cmp
        XOR     A                               ; still well inside the window
        RET
Terrain_BD_Plan_Cmp:
        LD      HL,(Terrain_BdNewPx0)
        LD      DE,(Terrain_BdPx0)
        OR      A
        SBC     HL,DE
        JR      NZ,Terrain_BD_Plan_Go
        LD      HL,(Terrain_BdNewPy0)
        LD      DE,(Terrain_BdPy0)
        OR      A
        SBC     HL,DE
        JR      NZ,Terrain_BD_Plan_Go
        XOR     A                               ; same window (an edge of the grid, or a failed read)
        RET
Terrain_BD_Plan_Go:
        LD      A,1
        RET

; HL = camera post -> HL = window origin (posts): (post - 32) AND $FFC0, 0 below 32.
Terrain_BD_Origin:
        LD      DE,TERRAIN_BD_CENTRE
        OR      A
        SBC     HL,DE
        JR      NC,Terrain_BD_Origin_Ok
        LD      HL,0
Terrain_BD_Origin_Ok:
        LD      A,L
        AND     $C0
        LD      L,A
        RET

; HL = camera post, DE = window origin. Carry clear if the camera is at least
; TERRAIN_BD_MARGIN posts inside the window, carry set if not.
Terrain_BD_InBand:
        OR      A
        SBC     HL,DE
        RET     C                               ; west / south of the window
        LD      DE,TERRAIN_BD_MARGIN
        OR      A
        SBC     HL,DE
        RET     C                               ; too near the west / south edge
        LD      DE,128 - 2 * TERRAIN_BD_MARGIN
        OR      A
        SBC     HL,DE                           ; carry = inside
        CCF
        RET

; HL = blocks of 50 m across or up -> HL = backdrop blocks (HL + 15) / 16. Clobbers DE.
Terrain_BD_Blocks:
        LD      DE,15
        ADD     HL,DE
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L
        RET

; ------------------------------------------------------------
; Terrain_BackdropUpdate (see the notes above). In: B, C = camera X, Y.
; ------------------------------------------------------------
Terrain_BackdropUpdate:
        CALL    Terrain_BackdropPlan
        OR      A
        RET     Z
        CALL    Terrain_SpeedUp
        CALL    Terrain_BackdropLoad
        JP      Terrain_SpeedRestoreKeepA

; As Terrain_BackdropUpdate, for a caller that has already raised the CPU speed.
Terrain_BackdropSync:
        CALL    Terrain_BackdropPlan
        OR      A
        RET     Z
        JP      Terrain_BackdropLoad

; ------------------------------------------------------------
; Terrain_BackdropLoad: moves the window to (Terrain_BdNewPx0, Py0), reading
; the blocks that are not resident. A = 0 success, A = 1 failure (the window
; is left invalid, and the attempted origin is kept so that a failing read is
; not retried every frame).
; ------------------------------------------------------------
Terrain_BackdropLoad:
        XOR     A
        LD      (Terrain_BdValid),A
        LD      HL,(Terrain_BdNewPx0)
        LD      (Terrain_BdPx0),HL
        LD      HL,(Terrain_BdNewPy0)
        LD      (Terrain_BdPy0),HL

        LD      A,'*'
        LD      IX,Terrain_BdFilename
        LD      B,$01
        RST     $08
        DEFB    $9A
        JP      C,Terrain_BD_Fail
        LD      (Terrain_BdHandle),A

        LD      HL,(Terrain_BdPx0)              ; origin block = origin post / 64
        LD      B,6
Terrain_BD_ShX:
        SRL     H
        RR      L
        DJNZ    Terrain_BD_ShX
        LD      (Terrain_BdOx),HL
        LD      HL,(Terrain_BdPy0)
        LD      B,6
Terrain_BD_ShY:
        SRL     H
        RR      L
        DJNZ    Terrain_BD_ShY
        LD      (Terrain_BdOy),HL

        XOR     A
        LD      (Terrain_BdQ),A                 ; quadrant 0..3 = (row * 2) + column
Terrain_BD_Quad:
        LD      A,(Terrain_BdQ)
        AND     1
        LD      E,A
        LD      D,0
        LD      HL,(Terrain_BdOx)
        ADD     HL,DE
        LD      (Terrain_BlkX),HL
        LD      A,(Terrain_BdQ)
        SRL     A
        LD      E,A
        LD      HL,(Terrain_BdOy)
        ADD     HL,DE
        LD      (Terrain_BlkY),HL

        LD      A,(Terrain_BlkY)                ; slot = 36 + (BlkY AND 1) * 2 + (BlkX AND 1)
        AND     1
        ADD     A,A
        LD      B,A
        LD      A,(Terrain_BlkX)
        AND     1
        ADD     A,B
        ADD     A,TERRAIN_FINE_PAGES
        LD      (Terrain_LW_Slot),A
        CALL    Terrain_SlotPage                ; Terrain_BlkPage = its page

        LD      A,(Terrain_BdQ)                 ; the page of this quadrant, for the lookups
        LD      E,A
        LD      D,0
        LD      HL,Terrain_BdQuad
        ADD     HL,DE
        LD      A,(Terrain_BlkPage)
        LD      (HL),A

        CALL    Terrain_IsResident
        JR      Z,Terrain_BD_Next
        CALL    Terrain_ClearResident           ; the old block in that page is going
        CALL    Terrain_BackdropLoadBlock
        OR      A
        JP      NZ,Terrain_BD_FailClose
        CALL    Terrain_SetResident
Terrain_BD_Next:
        LD      A,(Terrain_BdQ)
        INC     A
        LD      (Terrain_BdQ),A
        CP      4
        JP      NZ,Terrain_BD_Quad

        LD      A,(Terrain_BdHandle)
        RST     $08
        DEFB    $9B
        LD      A,1
        LD      (Terrain_BdValid),A
        XOR     A
        RET

Terrain_BD_FailClose:
        LD      A,(Terrain_BdHandle)
        RST     $08
        DEFB    $9B
Terrain_BD_Fail:
        LD      A,1
        RET

; ------------------------------------------------------------
; Terrain_BackdropLoadBlock: block (Terrain_BlkX, Terrain_BlkY) into the
; page Terrain_BlkPage, from the open file Terrain_BdHandle. A block outside
; the file is filled with 0 (sea). A = 0 success, A = 1 failure.
; ------------------------------------------------------------
Terrain_BackdropLoadBlock:
        LD      HL,(Terrain_HdrBuf + 20)        ; blocks across the world
        CALL    Terrain_BD_Blocks
        EX      DE,HL                           ; DE = NBX
        LD      HL,(Terrain_BlkX)
        OR      A
        SBC     HL,DE
        JP      NC,Terrain_BD_Zero              ; east of the file
        LD      HL,(Terrain_HdrBuf + 22)        ; blocks up the world
        CALL    Terrain_BD_Blocks
        EX      DE,HL                           ; DE = NBY
        LD      HL,(Terrain_BlkY)
        OR      A
        SBC     HL,DE
        JP      NC,Terrain_BD_Zero              ; north of the file

        ; idx = BlkY * NBX + BlkX (all below 256)
        LD      HL,(Terrain_HdrBuf + 20)
        CALL    Terrain_BD_Blocks
        LD      E,L
        LD      A,(Terrain_BlkY)
        LD      D,A
        MUL     D,E                             ; DE = BlkY * NBX
        LD      HL,(Terrain_BlkX)
        ADD     HL,DE                           ; HL = idx

        ; offset = idx * 8192: low word (idx AND 7) << 13, high word idx >> 3
        LD      A,L
        AND     7
        RRCA
        RRCA
        RRCA
        LD      (Terrain_Off32 + 1),A
        XOR     A
        LD      (Terrain_Off32),A
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L
        LD      (Terrain_Off32 + 2),HL
        LD      A,(Terrain_BdHandle)
        CALL    Terrain_SeekHandle
        JP      C,Terrain_BD_BlkErr

        LD      A,(Terrain_BlkPage)
        LD      B,A
        LD      A,TERRAIN_MMU_SLOT
        CALL    MMU_MapPage
        OR      A
        JP      NZ,Terrain_BD_BlkErr
        LD      A,(Terrain_BdHandle)
        LD      IX,TERRAIN_WINDOW
        LD      BC,TERRAIN_PAGE_SIZE
        RST     $08
        DEFB    $9D
        JR      C,Terrain_BD_ReadErr
        LD      A,B
        CP      $20                             ; a full 8192 bytes?
        JR      NZ,Terrain_BD_ReadErr
        IF PI_BRIDGE
        LD      HL,PIP_MarkBlock                ; the Pi keeps the backdrop blocks too
        CALL    Pi_Hook
        ENDIF
        CALL    MMU_RestorePage
        OR      A
        JP      NZ,Terrain_BD_BlkErr
        XOR     A
        RET
Terrain_BD_ReadErr:
        CALL    MMU_RestorePage
Terrain_BD_BlkErr:
        LD      A,1
        RET

Terrain_BD_Zero:
        LD      A,(Terrain_BlkPage)
        LD      B,A
        LD      A,TERRAIN_MMU_SLOT
        CALL    MMU_MapPage
        OR      A
        JP      NZ,Terrain_BD_BlkErr
        LD      HL,TERRAIN_WINDOW
        LD      DE,TERRAIN_WINDOW + 1
        LD      BC,TERRAIN_PAGE_SIZE - 1
        LD      (HL),0
        LDIR
        IF PI_BRIDGE
        LD      HL,PIP_MarkBlock                ; an all-sea backdrop block is sent like any other
        CALL    Pi_Hook
        ENDIF
        CALL    MMU_RestorePage
        OR      A
        JP      NZ,Terrain_BD_BlkErr
        XOR     A
        RET

; ------------------------------------------------------------
; Terrain_BackdropGet: B = local post X, C = local post Y (0..127)
; -> HL = height in dm, A = 0 and carry clear; A = 1 and carry set when the
; backdrop is not valid or X / Y is 128 or more.
; ------------------------------------------------------------
Terrain_BackdropGet:
        LD      A,(Terrain_BdValid)
        OR      A
        JR      Z,Terrain_BD_GetErr
        LD      A,B
        OR      C
        AND     $80
        JR      NZ,Terrain_BD_GetErr

        LD      A,C                             ; quadrant = (Y >> 6) * 2 + (X >> 6)
        RLCA
        RLCA
        AND     1
        ADD     A,A
        LD      E,A
        LD      A,B
        RLCA
        RLCA
        AND     1
        ADD     A,E
        LD      E,A
        LD      D,0
        LD      HL,Terrain_BdQuad
        ADD     HL,DE
        LD      A,(HL)
        LD      (Terrain_RWPage),A

        LD      A,C                             ; address = $C000 + (Y AND 63) * 128 + (X AND 63) * 2
        AND     63
        SRL     A
        ADD     A,TERRAIN_WINDOW_HIGH
        LD      D,A
        LD      A,C
        AND     1
        RRCA                                    ; 0 or 128
        LD      E,A
        LD      A,B
        AND     63
        ADD     A,A
        ADD     A,E                             ; at most 126 + 128: no carry
        LD      E,A
        JP      Terrain_RW_Map                  ; maps Terrain_RWPage, reads (DE) -> HL

Terrain_BD_GetErr:
        LD      A,1
        SCF
        RET

; ------------------------------------------------------------
; Terrain_BackdropInterp: B, C = local post (lower corner), D = X fraction,
; E = Y fraction (1/256 post) -> HL = bilinear height in dm, A = 0;
; A = 1 and carry set on error.
; ------------------------------------------------------------
Terrain_BackdropInterp:
        LD      A,$FF
        LD      (Terrain_CellX),A               ; H00..H11 are about to be overwritten
        LD      A,D
        LD      (Terrain_FracX),A
        LD      A,E
        LD      (Terrain_FracY),A
        LD      A,B
        LD      (Terrain_FetchX),A
        CP      127
        JR      Z,Terrain_BD_IX1
        INC     A
Terrain_BD_IX1:
        LD      (Terrain_FetchX1),A
        LD      A,C
        LD      (Terrain_FetchY),A
        CP      127
        JR      Z,Terrain_BD_IY1
        INC     A
Terrain_BD_IY1:
        LD      (Terrain_FetchY1),A

        LD      A,(Terrain_FetchX)
        LD      B,A
        LD      A,(Terrain_FetchY)
        LD      C,A
        CALL    Terrain_BackdropGet
        RET     C
        LD      (Terrain_H00),HL
        LD      A,(Terrain_FetchX1)
        LD      B,A
        LD      A,(Terrain_FetchY)
        LD      C,A
        CALL    Terrain_BackdropGet
        RET     C
        LD      (Terrain_H10),HL
        LD      A,(Terrain_FetchX)
        LD      B,A
        LD      A,(Terrain_FetchY1)
        LD      C,A
        CALL    Terrain_BackdropGet
        RET     C
        LD      (Terrain_H01),HL
        LD      A,(Terrain_FetchX1)
        LD      B,A
        LD      A,(Terrain_FetchY1)
        LD      C,A
        CALL    Terrain_BackdropGet
        RET     C
        LD      (Terrain_H11),HL
        JP      Terrain_Interp_Lerp             ; lerp on H00..H11, Terrain_FracX / FracY

; ------------------------------------------------------------
; Terrain_BackdropLocate (see the notes above)
; ------------------------------------------------------------
Terrain_BackdropLocate:
        LD      A,(Terrain_BdValid)
        OR      A
        JR      Z,Terrain_BD_LocErr
        LD      A,C
        LD      (Terrain_BdCamY),A
        LD      A,E
        LD      (Terrain_BdFy),A
        LD      A,D                             ; X: A = camera fraction byte
        LD      HL,(Terrain_Sx0)
        LD      E,B
        LD      D,0
        ADD     HL,DE                           ; HL = samples from the grid origin
        LD      DE,(Terrain_BdPx0)
        CALL    Terrain_BD_Local                ; B = local post, A = fraction; carry = outside
        JR      C,Terrain_BD_LocErr
        LD      (Terrain_BdFx),A
        LD      A,B
        LD      (Terrain_BdLx),A
        LD      A,(Terrain_BdCamY)              ; Y
        LD      E,A
        LD      D,0
        LD      HL,(Terrain_Sy0)
        ADD     HL,DE
        LD      DE,(Terrain_BdPy0)
        LD      A,(Terrain_BdFy)
        CALL    Terrain_BD_Local
        JR      C,Terrain_BD_LocErr
        LD      C,B                             ; C = local Y
        LD      E,A                             ; E = Y fraction
        LD      A,(Terrain_BdFx)
        LD      D,A
        LD      A,(Terrain_BdLx)
        LD      B,A
        XOR     A
        RET
Terrain_BD_LocErr:
        LD      A,1
        SCF
        RET

; HL = samples from the grid origin, DE = window origin (posts), A = camera
; fraction byte. Out (carry clear): B = local post (0..127), A = fraction of
; a post: ((HL AND 15) << 4) + (camera fraction >> 4). Carry set: outside.
Terrain_BD_Local:
        LD      C,A
        LD      A,L
        AND     15
        ADD     A,A
        ADD     A,A
        ADD     A,A
        ADD     A,A
        LD      B,A
        LD      A,C
        RRCA
        RRCA
        RRCA
        RRCA
        AND     $0F
        OR      B
        LD      C,A                             ; C = the fraction
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L                               ; HL = post
        OR      A
        SBC     HL,DE                           ; HL = local post
        RET     C
        LD      A,H
        OR      A
        JR      NZ,Terrain_BD_Local_Out
        LD      A,L
        CP      128
        JR      NC,Terrain_BD_Local_Out
        LD      B,A
        LD      A,C
        OR      A                               ; carry clear
        RET
Terrain_BD_Local_Out:
        SCF
        RET


; ============================================================
; Terrain_GetWord / Terrain_GetHeight
; In:  B = X (0..199), C = Y (0..199)
; Out: HL = sample word / height in dm, A=0 and carry clear;
;      A=1 and carry set on error.
; ============================================================

Terrain_GetWord:
        LD      A,B
        CP      200
        JR      NC,Terrain_GetHeight_Error
        LD      A,C
        CP      200
        JR      NC,Terrain_GetHeight_Error
        JP      Terrain_ReadWord

Terrain_GetHeight:
        LD      A,B
        CP      200
        JR      NC,Terrain_GetHeight_Error
        LD      A,C
        CP      200
        JR      NC,Terrain_GetHeight_Error
        JP      Terrain_ReadHeight

Terrain_GetHeight_Error:
        LD      A,1
        SCF
        RET

; Terrain_CellSlope: HL = east minus north corner height, h(x+1,y) - h(x,y+1) in dm
; (signed), of the cell fetched by the last Terrain_GetHeightInterp. Clobbers AF, DE.
Terrain_CellSlope:
        JP      Glue_Slope                      ; weighted by the light's direction (glue.asm); was h10 - h01 (a Sun in the north-west)


; ============================================================
; Terrain_GetHeightInterp
; In:  B = X, C = Y (lower corner of the cell), D = X fraction,
;      E = Y fraction (1/256 sample)
; Out: HL = height in dm, A=0 and carry clear; A=1, carry set on error.
; The four corners are (X, Y) (X+1, Y) (X, Y+1) (X+1, Y+1); at 199 the
; missing neighbour repeats the edge sample. The last cell fetched is
; kept, so repeated calls in one cell only interpolate.
; ============================================================

Terrain_GetHeightInterp:
        LD      A,D
        LD      (Terrain_FracX),A
        LD      A,E
        LD      (Terrain_FracY),A

        LD      A,B
        CP      200
        JP      NC,Terrain_Interp_Error
        LD      A,C
        CP      200
        JP      NC,Terrain_Interp_Error

        LD      A,(Terrain_CellX)
        CP      B
        JR      NZ,Terrain_Interp_Fetch
        LD      A,(Terrain_CellY)
        CP      C
        JP      Z,Terrain_Interp_Lerp

Terrain_Interp_Fetch:
        LD      A,$FF
        LD      (Terrain_CellX),A               ; invalid until the fetch completes

        LD      A,B
        LD      (Terrain_FetchX),A
        CP      199
        JR      Z,Terrain_Interp_X1
        INC     A
Terrain_Interp_X1:
        LD      (Terrain_FetchX1),A
        LD      A,C
        LD      (Terrain_FetchY),A
        CP      199
        JR      Z,Terrain_Interp_Y1
        INC     A
Terrain_Interp_Y1:
        LD      (Terrain_FetchY1),A

        LD      A,(Terrain_FetchX)
        LD      B,A
        LD      A,(Terrain_FetchY)
        LD      C,A
        CALL    Terrain_ReadHeight
        JP      C,Terrain_Interp_Error
        LD      (Terrain_H00),HL

        LD      A,(Terrain_FetchX1)
        LD      B,A
        LD      A,(Terrain_FetchY)
        LD      C,A
        CALL    Terrain_ReadHeight
        JP      C,Terrain_Interp_Error
        LD      (Terrain_H10),HL

        LD      A,(Terrain_FetchX)
        LD      B,A
        LD      A,(Terrain_FetchY1)
        LD      C,A
        CALL    Terrain_ReadHeight
        JP      C,Terrain_Interp_Error
        LD      (Terrain_H01),HL

        LD      A,(Terrain_FetchX1)
        LD      B,A
        LD      A,(Terrain_FetchY1)
        LD      C,A
        CALL    Terrain_ReadHeight
        JP      C,Terrain_Interp_Error
        LD      (Terrain_H11),HL

        LD      A,(Terrain_FetchX)
        LD      (Terrain_CellX),A
        LD      A,(Terrain_FetchY)
        LD      (Terrain_CellY),A

Terrain_Interp_Lerp:
        ; top = lerp(H00, H10, fx)
        LD      HL,(Terrain_H00)
        LD      DE,(Terrain_H10)
        LD      A,(Terrain_FracX)
        CALL    Terrain_Lerp
        PUSH    HL

        ; bottom = lerp(H01, H11, fx)
        LD      HL,(Terrain_H01)
        LD      DE,(Terrain_H11)
        LD      A,(Terrain_FracX)
        CALL    Terrain_Lerp

        ; height = lerp(top, bottom, fy)
        EX      DE,HL
        POP     HL
        LD      A,(Terrain_FracY)
        CALL    Terrain_Lerp

        XOR     A
        RET

Terrain_Interp_Error:
        LD      A,1
        SCF
        RET


; ------------------------------------------------------------
; Terrain_Lerp
; In:  HL = a, DE = b (both below 32768), A = fraction 0..255
; Out: HL = a + (b - a) * fraction / 256
; Clobbers AF, BC, DE.
; ------------------------------------------------------------

Terrain_Lerp:
        LD      (Terrain_LerpA),HL
        LD      C,A
        EX      DE,HL                           ; HL = b, DE = a
        OR      A
        SBC     HL,DE                           ; HL = b - a
        XOR     A
        LD      (Terrain_LerpNegative),A
        BIT     7,H
        JR      Z,Terrain_Lerp_Magnitude
        XOR     A
        SUB     L
        LD      L,A
        SBC     A,A
        SUB     H
        LD      H,A                             ; HL = -HL
        LD      A,1
        LD      (Terrain_LerpNegative),A

Terrain_Lerp_Magnitude:
        ; HL = |b - a|. (HL * fraction) / 256 = H * fraction + (L * fraction) / 256
        PUSH    HL
        LD      E,H
        LD      A,C
        CALL    Terrain_Mul8                    ; HL = H * fraction
        EX      (SP),HL                         ; HL = |b - a|, stack = H * fraction
        LD      E,L
        LD      A,C
        CALL    Terrain_Mul8                    ; HL = L * fraction
        LD      L,H
        LD      H,0                             ; HL = (L * fraction) / 256
        POP     DE
        ADD     HL,DE
        LD      A,(Terrain_LerpNegative)
        OR      A
        JR      Z,Terrain_Lerp_Add
        XOR     A
        SUB     L
        LD      L,A
        SBC     A,A
        SUB     H
        LD      H,A                             ; HL = -HL

Terrain_Lerp_Add:
        LD      DE,(Terrain_LerpA)
        ADD     HL,DE
        RET

; Terrain_Mul8: A = multiplier, E = multiplicand -> HL = A * E (Z80N MUL).
; Clobbers AF, D, E. Preserves B and C.
Terrain_Mul8:
        LD      D,A
        MUL     D,E                             ; DE = A * E
        EX      DE,HL
        RET


; ------------------------------------------------------------
; Data
; ------------------------------------------------------------

Terrain_Filename:
        DEFB    "Terrain/world.bin",0

Terrain_Magic:
        DEFB    "NXWD"

; The square to load: letter, letter, digit, digit.
Terrain_Name:
        DEFB    "SD97"

Terrain_PageIds:
        DEFS    TERRAIN_TOTAL_PAGES,0

Terrain_AllocCount:     DEFB    0
Terrain_FreeIndex:      DEFB    0
Terrain_FileHandle:     DEFB    0
Terrain_FileOpen:       DEFB    0
Terrain_Loaded:         DEFB    0
Terrain_ErrorCode:      DEFB    0               ; stage: 1 open 2 header 3 check/square 4 alloc 5 tables+blocks 9 done
Terrain_OpenError:      DEFB    0
Terrain_DataHandle:     DEFB    0               ; the open block-data file
Terrain_DataOpen:       DEFB    0
Terrain_DataIdx:        DEFB    0               ; its number
Terrain_WantIdx:        DEFB    0               ; the number wanted
Terrain_DataName:       DEFB    "Terrain/w000.bin",0
Terrain_MulCnt:         DEFB    0
Terrain_LW_X:           DEFB    0
Terrain_LW_Y:           DEFB    0
Terrain_LW_Slot:        DEFB    0
Terrain_Col0:           DEFB    0               ; window origin block MOD 5
Terrain_SavedSpeed:     DEFB    0
Terrain_GR_E100:        DEFB    0
Terrain_GR_N100:        DEFB    0
Terrain_GR_R:           DEFB    0
Terrain_GR_L1:          DEFB    0
Terrain_GridRefBuf:     DEFB    "XX 000 000",0
Terrain_Row0:           DEFB    0
Terrain_NCols:          DEFB    4               ; blocks the square needs across / up
Terrain_NRows:          DEFB    4
Terrain_SB_Col:         DEFB    0
Terrain_PF_Count:       DEFB    0
Terrain_PF_CamX:        DEFB    0
Terrain_PF_CamY:        DEFB    0
Terrain_BlkPage:        DEFB    0
Terrain_RWPage:         DEFB    0
Terrain_CS_Q:           DEFB    0
Terrain_CS_E100:        DEFB    0
Terrain_CS_N100:        DEFB    0
Terrain_CS_D1:          DEFB    0
Terrain_CS_D2:          DEFB    0

; The loaded square's south-west corner, in samples from the world grid
; origin (Terrain_New* are the values being validated).
Terrain_Sx0:            DEFW    0
Terrain_Sy0:            DEFW    0
Terrain_NewSx0:         DEFW    0
Terrain_NewSy0:         DEFW    0
Terrain_Wbx0:           DEFW    0               ; window's first block
Terrain_Wby0:           DEFW    0
Terrain_BlkX:           DEFW    0
Terrain_GW_WX:          DEFW    0
Terrain_GW_WY:          DEFW    0
Terrain_GW_TX:          DEFW    0
Terrain_GW_TY:          DEFW    0
Terrain_GW_T:           DEFW    0
Terrain_GW_L:           DEFW    0
Terrain_GW_O:           DEFW    0
Terrain_BlkY:           DEFW    0

; Distant backdrop window (see Terrain_BackdropUpdate)
Terrain_BdFilename:     DEFB    "Terrain/bd800.bin",0
Terrain_BdValid:        DEFB    0               ; 1 = the window holds good data
Terrain_BdPx0:          DEFW    $FFFF           ; window origin, posts (800 m) from the grid origin
Terrain_BdPy0:          DEFW    $FFFF
Terrain_BdNewPx0:       DEFW    0
Terrain_BdNewPy0:       DEFW    0
Terrain_BdPx:           DEFW    0               ; camera post
Terrain_BdPy:           DEFW    0
Terrain_BdOx:           DEFW    0               ; origin block
Terrain_BdOy:           DEFW    0
Terrain_BdQ:            DEFB    0
Terrain_BdHandle:       DEFB    0
Terrain_BdQuad:         DEFS    4,0             ; page of local quadrant (Y >> 6) * 2 + (X >> 6)
Terrain_BdFx:           DEFB    0
Terrain_BdFy:           DEFB    0
Terrain_BdLx:           DEFB    0
Terrain_BdCamY:         DEFB    0
; The block each page slot holds ($FFFF = none): one word of X per slot, then one of Y.
Terrain_ResBx:          DEFS    2 * TERRAIN_TOTAL_PAGES,$FF
Terrain_ResBy:          DEFS    2 * TERRAIN_TOTAL_PAGES,$FF
Terrain_Idx:            DEFS    4,0
Terrain_Off32:          DEFS    4,0
Terrain_TabBuf:         DEFS    4,0
Terrain_HdrBuf:         DEFS    128,0

Terrain_FracX:          DEFB    0
Terrain_FracY:          DEFB    0
; The last cell fetched ($FF = none).
Terrain_CellX:          DEFB    $FF
Terrain_CellY:          DEFB    0
Terrain_FetchX:         DEFB    0
Terrain_FetchX1:        DEFB    0
Terrain_FetchY:         DEFB    0
Terrain_FetchY1:        DEFB    0
Terrain_H00:            DEFW    0
Terrain_H10:            DEFW    0
Terrain_H01:            DEFW    0
Terrain_H11:            DEFW    0
Terrain_LerpA:          DEFW    0
Terrain_LerpNegative:   DEFB    0

; Sampling session.
Terrain_SessionActive:  DEFB    0
Terrain_SessionEI:      DEFB    0               ; 1 if interrupts were on
Terrain_SavedPage:      DEFB    0               ; slot 6's page before the session
Terrain_CurrentPage:    DEFB    $FF             ; page the session has mapped

        INCLUDE "system/pad_terrain.asm"
Terrain_TabPad:
; Lookup tables, 256-byte aligned (200 entries used each).
        ALIGN   256
Terrain_XSlotTab:       DEFS    256,0
Terrain_XOffTab:        DEFS    256,0
Terrain_YSlotTab:       DEFS    256,0
Terrain_YHiTab:         DEFS    256,0
Terrain_YLoTab:         DEFS    256,0
Terrain_ModuleEnd:
        DISPLAY "Alignment padding before the terrain tables (bytes): ", Terrain_XSlotTab - Terrain_TabPad
