; renderer.asm - Layer 2 setup, clear, flip and shutdown (was renderer.asm), then the wireframe terrain
; renderer (was renderer.asm), in that order.
; ============================== (was renderer.asm) ==============================

; ============================================================
; ZX Spectrum Next - Top-down Terrain Height Map Renderer
; File: renderer.asm
; Assembler: SjASMPlus
;
; PURPOSE
;   Layer 2 setup, clear, flip and shutdown for the terrain
;   renderers. The top-down height map (Renderer_Draw) and the
;   Layer 2 test square were removed to free memory; see the
;   milestone rollback.
;
; DISPLAY MODE
;   Layer 2 at 320 x 256, 256 colours (NextReg $70 bits 5-4 = 01), which
;   covers the paper and 32 pixels of border all round; a thin outer
;   border strip remains. Each buffer is five 16 KB banks (80 KB) and the
;   memory is organised BY COLUMN: a bank holds 64 columns of 256 bytes,
;   address = (X AND 63) * 256 + Y within bank X / 64. The clip window
;   (NextReg $18) is set to the whole 320 x 256 area.
;
; DOUBLE BUFFERING
;   Layer 2 has two 80 KB buffers: the visible one (NextReg $12) and
;   the back one (NextReg $13), each five 16 KB banks. All drawing
;   writes to the BACK buffer by mapping one bank (two 8 KB pages) into
;   MMU slots 0 and 1 ($0000-$3FFF, replacing the ROM) with
;   Renderer3D_MapBank in renderer.asm; interrupts must be
;   off meanwhile, and Renderer3D_UnmapLayer2 puts the ROM back.
;   Renderer_Flip swaps the two registers, so a finished frame appears
;   at once and the clear and the progressive drawing are never visible.
;   Renderer_Init takes the visible bank from NextReg $12 and sets the
;   back buffer to the five banks after it (9 and 14 under NextZXOS).
;
; DEPENDENCIES
;   memory_manager.asm
;   Terrain/terrain_loader.asm
;   Terrain/terrain_t50d.asm
;
; PUBLIC ENTRY POINTS
;   Renderer_Init
;       Initialise Layer 2 and the back buffer.
;
;   Renderer_Clear
;       Clear the back buffer.
;
;   Renderer_Flip
;       Show the back buffer (swap the buffers).
;
;   Renderer_Shutdown
;       Restore the original Layer 2 settings.
;
; INTERFACE
;   All public routines:
;       A = 0  Success
;       A = 1  Failure
;
; TERRAIN INTERFACE
;   Uses Terrain_GetHeight:
;       B = X coordinate (0-199)
;       C = Y coordinate (0-199)
;       HL = elevation in decimetres
;       A = 0 success, carry clear
;       A = 1 error, carry set
;
; DISPLAY
;   Layer 2, 320 x 256, 8 bits per pixel.
;
; REGISTER CONVENTIONS
;   To be documented for each implementation.
;
; MEMORY
;   To be documented when framebuffer and workspace
;   requirements are finalised.
;
; HARDWARE RESOURCES
;   Layer 2 display and its associated video memory.
;
; ERROR HANDLING
;   Errors returned through A as described above.
;
; ============================================================




; Layer 2 geometry (see renderer.asm): 320 x 256, five 16 KB
; banks per buffer, so a double buffer needs ten banks in a row.
RENDERER_BANKS          EQU 5

; ============================================================
; Renderer_Init
;
; Configure the 320 x 256 Layer 2 mode and the two buffers.
; Preserve the original display settings for shutdown.
;
; The terrain pages (Terrain_PageIds) must not overlap the visible
; buffer or the back buffer: if any 16 KB bank from the visible
; bank to the visible bank + 9 holds a terrain page, nothing is
; changed and the routine fails.
;
; Input:  None (the terrain tile must already be loaded)
; Output: A=0 success
;         A=1 terrain page overlaps a Layer 2 buffer
; Uses:   AF, BC, DE, HL
; ============================================================

Renderer_Init:

        ; Save current Layer 2 control port value.
        LD      BC,$123B
        IN      A,(C)
        LD      (Renderer_SavedControl),A

        ; Save current Layer 2 resolution/palette register.
        LD      BC,$243B
        LD      A,$70
        OUT     (C),A
        INC     B
        IN      A,(C)
        LD      (Renderer_SavedResolution),A

        ; Select 320 x 256 resolution (bits 5-4 = 01).
        ; Preserve the existing palette offset (bits 3-0).
        LD      BC,$243B
        LD      A,$70
        OUT     (C),A
        INC     B
        LD      A,(Renderer_SavedResolution)
        AND     $0F
        OR      $10
        OUT     (C),A

        ; Save and read the Layer 2 banks.
        ; NextReg $12 = visible buffer, $13 = back buffer (16 KB banks).
        LD      BC,$243B
        LD      A,$12
        OUT     (C),A
        INC     B
        IN      A,(C)
        LD      (Renderer_SavedBank),A
        LD      D,A                     ; D = visible bank

        DEC     B
        LD      A,$13
        OUT     (C),A
        INC     B
        IN      A,(C)
        LD      (Renderer_SavedShadowBank),A

        ; No terrain page (file or flat map) may lie in banks D .. D + 9.
        LD      HL,Terrain_PageIds
        LD      B,TERRAIN_TOTAL_PAGES

Renderer_Init_PageLoop:

        LD      A,(HL)
        INC     HL
        SRL     A                       ; 8 KB page -> 16 KB bank
        SUB     D
        CP      2 * RENDERER_BANKS
        JR      C,Renderer_Init_Overlap
        DJNZ    Renderer_Init_PageLoop

        ; Back buffer = the five banks after the visible buffer.
        LD      A,D
        ADD     A,RENDERER_BANKS
        LD      E,A

        LD      BC,$243B
        LD      A,$13
        OUT     (C),A
        INC     B
        OUT     (C),E

        ; Clip window: the whole 320 x 256 area (X in units of 2 pixels).
        NEXTREG $1C,%00000001           ; reset the Layer 2 clip index
        NEXTREG $18,0
        NEXTREG $18,MESH_VIEW_BANKS * 32 - 1
        NEXTREG $18,0
        NEXTREG $18,MESH_VIEW_ROWS - 1

        ; Enable Layer 2 display.
        ; Do not enable framebuffer memory mapping yet.
        LD      BC,$123B
        LD      A,$02
        OUT     (C),A

        XOR     A
        RET

Renderer_Init_Overlap:

        ; Put the original resolution back (it was changed first).
        LD      BC,$243B
        LD      A,$70
        OUT     (C),A
        INC     B
        LD      A,(Renderer_SavedResolution)
        OUT     (C),A

        LD      A,1
        RET


; ============================================================
; Renderer_Shutdown
;
; Restore original Layer 2 settings, including both buffer banks.
; The visible bank is restored too, so whatever the original
; buffer held is shown again.
;
; Input:  None
; Output: A=0 success
; Uses:   AF, BC
; ============================================================

Renderer_Shutdown:

        ; Restore original resolution/palette register.
        LD      BC,$243B
        LD      A,$70
        OUT     (C),A
        INC     B
        LD      A,(Renderer_SavedResolution)
        OUT     (C),A

        ; Clip window back to the standard 256 x 192 area.
        NEXTREG $1C,%00000001
        NEXTREG $18,0
        NEXTREG $18,255
        NEXTREG $18,0
        NEXTREG $18,191

        ; Restore the original Layer 2 banks.
        LD      BC,$243B
        LD      A,$12
        OUT     (C),A
        INC     B
        LD      A,(Renderer_SavedBank)
        OUT     (C),A

        DEC     B
        LD      A,$13
        OUT     (C),A
        INC     B
        LD      A,(Renderer_SavedShadowBank)
        OUT     (C),A

        ; Restore original Layer 2 control port.
        LD      BC,$123B
        LD      A,(Renderer_SavedControl)
        OUT     (C),A

        XOR     A
        RET


; ------------------------------------------------------------
; Renderer_Clear
;
; Clears all 80 KB of the BACK 320 x 256 Layer 2 buffer, bank by bank
; (each mapped into slots 0 and 1 with Renderer3D_MapBank).
; Fills with PUSH (stack pointer as fill pointer), about 7 times
; faster than a byte loop. Disables interrupts while it runs and
; enables them again at the end (Renderer3D_UnmapLayer2).
;
; Returns A=0.
; ------------------------------------------------------------

Renderer_Clear:

        ; The stack pointer is the fill pointer, so nothing may be called
        ; while it points into a bank: it is put back before every
        ; Renderer3D_MapBank. Each 16 KB bank is filled downwards from
        ; $4000 with 256 passes of 32 PUSHes (8192 words).
        LD      (Renderer_ClearSavedSP),SP

        LD      HL,$0000                ; clear value: colour 0, both bytes
        LD      D,0                     ; D = bank 0..4

Renderer_Clear_Bank:

        LD      SP,(Renderer_ClearSavedSP)
        LD      E,D
        CALL    Renderer3D_MapBank      ; keeps DE and HL

        LD      SP,$4000
        LD      B,0                     ; 0 = 256 passes

Renderer_Clear_Fill:

        DUP     32
        PUSH    HL
        EDUP
        DJNZ    Renderer_Clear_Fill

        INC     D
        LD      A,D
        CP      RENDERER_BANKS
        JR      NZ,Renderer_Clear_Bank

        LD      SP,(Renderer_ClearSavedSP)

        CALL    Renderer3D_UnmapLayer2  ; ROM back, interrupts on

        XOR     A
        RET

Renderer_ClearSavedSP:
        DEFW    0


; ============================================================
; Renderer_Flip
;
; Makes the finished back buffer visible and turns the old
; visible buffer into the new back buffer, by swapping NextReg
; $12 and $13. Waits for the next frame interrupt first, so the
; swap happens at the top of the frame and does not tear.
;
; Input:  None. Layer 2 must be unmapped (interrupts enabled);
;         EI is executed before the wait.
; Output: A=0
; Uses:   AF, BC, DE
; ============================================================

Renderer_Flip:

        EI
        HALT

        ; D = visible bank (NextReg $12), E = back bank ($13).
        LD      BC,$243B
        LD      A,$12
        OUT     (C),A
        INC     B
        IN      A,(C)
        LD      D,A

        DEC     B
        LD      A,$13
        OUT     (C),A
        INC     B
        IN      A,(C)
        LD      E,A

        ; Swap them.
        DEC     B
        LD      A,$12
        OUT     (C),A
        INC     B
        OUT     (C),E

        DEC     B
        LD      A,$13
        OUT     (C),A
        INC     B
        OUT     (C),D

        XOR     A
        RET



; ============================================================
; Renderer private state
; ============================================================

Renderer_SavedControl:
        DEFB    0

Renderer_SavedResolution:
        DEFB    0

Renderer_SavedBank:
        DEFB    0

Renderer_SavedShadowBank:
        DEFB    0


RENDERER_HEIGHTMAP_MODULE_END:

; ============================== (was renderer.asm) ==============================
; ============================================================
; ZX Spectrum Next - Layer 2 wireframe terrain renderer
; File: renderer.asm
; Assembler: SjASMPlus
;
; Contents:
;   - Layer 2 pixel plotting
;   - Vertical projection of terrain heights
;   - Sine table (Renderer3D_Sin / Renderer3D_Cos)
;   - Fan-shaped, camera-relative terrain mesh with hidden-surface
;     removal and a height-ramp fill (Renderer3D_DrawMesh)
;
; Requires terrain_loader.asm (Terrain_GetHeight and friends: direct reads
; from the flat height map the loader builds at load time) and the
; Layer 2 setup in renderer.asm (Renderer_Init and
; Renderer_Clear) to be included.
;
; Conventions:
;   - Terrain X/Y are integer sample positions (0..199).
;   - Heights, camera height and eye height are in decimetres.
;   - The camera has a position (8.8 fixed point, terrain samples)
;     and an angle (0..255, 256 = full turn, 0 = looking towards
;     increasing terrain Y, increasing angle turns clockwise
;     seen from above, i.e. towards +X).
;   - Screen is Layer 2, 256 x 192. Screen X 0..255, Y 0..191.
;
; The mesh (16 columns x 16 rows):
;   - Column i is always drawn at screen X = 17 * i, so every row
;     reaches both edges of the screen.
;   - There are MESH_ROWS rows. Row j lies at forward distance DEPTH
;     taken from Renderer3D_Mesh_Depths, in 1/64 samples. The rows
;     are spaced by perspective: very close together near the camera
;     (the first is about 1.5 m ahead), then growing geometrically,
;     so the ground reaches the bottom of the screen. The columns of
;     a row are spread across the view at that depth: neighbouring
;     columns are DEPTH / 2^MESH_COLUMN_SHIFT samples apart sideways,
;     so the grid is a fan (view frustum), not a rectangle. The
;     horizontal field of view is 2 * atan(128 / (17 * 2^SHIFT)):
;     shift 2 = 124 degrees, shift 3 = 86, shift 4 = 47.
;   - The terrain position of each point is rotated by the camera
;     angle (sin and cos in Q6: 64 = 1.0) and clamped to the tile
;     (0..199), so terrain edges repeat. Its height is interpolated
;     between the four surrounding samples (Terrain_GetHeightInterp),
;     so the ground between samples is smooth, not stepped.
;   - The camera height uses the same interpolation at the camera
;     position (rounded down to 1/64 sample, like the mesh), so the
;     ground at your feet is exactly eye height below you.
;   - Screen Y comes from the height:
;       ScreenY = HORIZON +/- |CameraHeight - Height| * RELIEF / DEPTH
;     with RELIEF = RENDER3D_RELIEF_NUM / 2^RENDER3D_RELIEF_SHIFT.
;     The geometrically true value for 50 m sample spacing is
;     17 * 2^MESH_COLUMN_SHIFT / 500 (0.136 for shift 2).
;
; Hidden surfaces: rows are drawn from the nearest to the farthest. A
; 256-byte buffer (Renderer3D_Mesh_Top) holds, for every screen X,
; the highest screen position drawn so far (smallest Y). A row pixel
; that is above that is visible: the column from that pixel down to
; the old top is filled (a vertical run) and the top is lowered, so
; ridges hide what is behind them and every screen pixel is written
; at most once.
;
; Ramp: every grid point also stores a shade. Water points (the world
; file's class bits: 1 lake, 2 river, 3 sea) get shade 8, 16, 0; land gets
; 36..252 from its height through Renderer3D_Mesh_LandShade (28 bands).
; Along a row segment the shade is interpolated per
; pixel (8.8 fixed point, like the screen Y) and the colour is
; ramp entry (shade / 8), palette index MESH_RAMP_FIRST + 0..31: entries
; 0..3 are sea, lake, river, shore, 4..31 land. The 32 ramp colours are loaded into
; the Layer 2 palette by Lighting_ApplyPalette (Graphics/Palette),
; one ramp per lighting phase (palette_data.asm).
; Ground that ends above the horizon line, beyond the last row, is
; filled with MESH_HAZE_COLOUR (the sky's colour at the horizon).
;
; Out-of-range heights: screen Y is clamped to 0..191 and a
; quotient overflow saturates (off-screen anyway). The unclamped
; value stays in Renderer3D_Project_ScreenY16.
;
; Layer 2 mapping: Renderer3D_PlotPixel disables interrupts when
; it maps the Layer 2 back buffer for writing (LAYER2_MAP_BACK, from
; renderer.asm); Renderer3D_UnmapLayer2 re-enables them.
; Renderer3D_DrawMesh does its drawing with interrupts disabled and
; ends with UnmapLayer2. Drawing is invisible until Renderer_Flip
; shows the back buffer.
; ============================================================

; Screen: Layer 2 at 320 x 256 (see renderer.asm). The memory is
; organised by column: a 16 KB bank holds 64 columns of 256 bytes, so a
; vertical run of pixels is a run of consecutive bytes.
RENDER3D_SCREEN_WIDTH   EQU 320
RENDER3D_SCREEN_HEIGHT  EQU 256
RENDER3D_BANKS          EQU 5           ; 16 KB banks per buffer (320 / 64)
MESH_VIEW_BANKS         EQU 4           ; banks of terrain shown, from the left (5 = full width)
MESH_VIEW_ROWS          EQU 208         ; screen rows shown, from the top (256 = full height)

RENDER3D_HORIZON_Y      EQU 133         ; screen Y of the horizon

; Vertical relief: screen pixels per decimetre of height difference at
; depth 1 = RELIEF_NUM / 2^RELIEF_SHIFT. 5/32 = 0.156. Raise
; RELIEF_NUM for more relief, lower it for less.
RENDER3D_RELIEF_NUM     EQU 5           ; numerator (1..255)
RENDER3D_RELIEF_SHIFT   EQU 4           ; denominator = 2^shift (1..8)

        ASSERT RENDER3D_RELIEF_NUM >= 1 && RENDER3D_RELIEF_NUM <= 255, "RELIEF_NUM must be 1..255"
        ASSERT RENDER3D_RELIEF_SHIFT >= 1 && RENDER3D_RELIEF_SHIFT <= 8, "RELIEF_SHIFT must be 1..8"

; Depths (forward distances) are in 1/64 samples (Q6).
RENDER3D_DEPTH_FRAC     EQU 6

; Mesh grid: MESH_COLUMNS points (screen X = 16 * column, 0..320) x
; MESH_ROWS rows. The row depths are the table Renderer3D_Mesh_Depths
; (end of file). Point 8 is at the view centre (X = 128).
MESH_ROWS               EQU 26          ; fine rows (depth in Q6 samples), out to 9 samples = 450 m
MESH_BD_ROWS            EQU 10          ; backdrop rows after them (depth in Q6 posts of 800 m)
MESH_ROWS_ALL           EQU MESH_ROWS + MESH_BD_ROWS
        ASSERT MESH_ROWS_ALL <= 255, "too many rows"
MESH_COLUMNS            EQU 21
MESH_COLUMN_SHIFT       EQU 3           ; field of view: 2 = 136, 3 = 102, 4 = 64 degrees
MESH_COLUMN_SPACING     EQU 16          ; screen pixels between columns (20 segments of 16)
MESH_COLOUR             EQU $E2         ; Layer 2 palette index of the outline (MESH_OUTLINE)

; Height ramp: 32 consecutive Layer 2 palette entries starting here
; (the sky uses $F0..$F9, the outline colour is $E2, $E3 is transparent).
; The first index must be a multiple of 32.
MESH_RAMP_FIRST         EQU $00
MESH_RAMP_COUNT         EQU 32                  ; entries in one light level's block
MESH_LIGHT_LEVELS       EQU 7                   ; blocks: colour = FIRST + 32 * level + entry (0..4 light, 5..6 haze fades)
        ASSERT MESH_RAMP_FIRST + MESH_RAMP_COUNT * MESH_LIGHT_LEVELS <= $E0, "Light blocks must stay below the outline and transparent colours"

; Water comes from the world file's class bits. As an extra, land (class 0)
; at or below this height (decimetres) is also drawn as sea (shade 0).
; -1 = off (the default now that the data has real water). 2500 floods the
; valleys, for a preview.
MESH_WATER_LEVEL        EQU -1

; Colour of the ground between the last row and the horizon: the sky's
; palette index at the horizon (SKY_FIRST_INDEX + SKY_BAND_COUNT - 1).
MESH_HAZE_COLOUR        EQU $F9

; 1 = draw each row's line in MESH_COLOUR over the fill (a contour look);
; 0 = the fill only.
MESH_OUTLINE            EQU 1

; 1 = dither the colour bands: a small offset (Renderer3D_Mesh_Dither, by
; (X + Y) AND 3) is added to the shade before the band is chosen, so the
; ground alternates between two neighbouring bands near a band edge.
; 0 = plain bands.
MESH_DITHER             EQU 0

; 1 = low-pass filter the light (fine rows) and the altitude band (backdrop rows) across the points of each row.
MESH_SMOOTH             EQU 1
; The first fine row that is smoothed (the nearest rows are too dense to need it).
MESH_SMOOTH_FROM        EQU 0

; 1 = fill tall curtains with a vertical colour gradient (see Renderer3D_Mesh_FillGradient); 0 = plain fill.
MESH_GRADIENT           EQU 1
; Curtains shorter than this many rows are filled plainly (the higher, the cheaper).
MESH_GRAD_MIN           EQU 6
; Most colour runs a curtain is split into (2..4).
MESH_GRAD_RUNS          EQU 4
        ASSERT MESH_GRAD_RUNS >= 2 && MESH_GRAD_RUNS <= 4, "MESH_GRAD_RUNS must be 2..4"
        ASSERT MESH_GRADIENT == 0 || MESH_DITHER == 0, "the gradient fill needs MESH_DITHER 0"
        ASSERT MESH_GRADIENT == 0 || MESH_RAMP_FIRST == 0, "the gradient fill needs MESH_RAMP_FIRST 0"
        ASSERT MESH_GRAD_MIN >= MESH_GRAD_RUNS, "every run needs at least one row"

; NOT USED any more: the branch that took the nearest sample for far fine rows was removed
; (patch_deadcode.py); every fine row interpolates. The constant stays so that tools that
; read it still work.
MESH_INTERP_DEPTH       EQU 1200
; Slope baseline for the light (see Renderer3D_Mesh_Slope): rows at this depth (Q6)
; or beyond measure the slope over 2 samples, and over 4 beyond the second.
MESH_LIGHT_LOD1         EQU 2000                ; 2000 = wide baseline off (no row is that deep)
MESH_LIGHT_LOD2         EQU 2000
; The wide-baseline code is assembled only if one of the two thresholds is below 2000.
MESH_LIGHT_WIDE         EQU (MESH_LIGHT_LOD1 < 2000) || (MESH_LIGHT_LOD2 < 2000)

        ASSERT MESH_ROWS >= 2 && MESH_ROWS <= 255, "MESH_ROWS must be 2..255"
        ASSERT (MESH_RAMP_FIRST & 31) == 0 && MESH_RAMP_FIRST + MESH_RAMP_COUNT <= $100, "Ramp must start on a multiple of 32 and fit the palette"
        ASSERT MESH_RAMP_COUNT == 32, "The shade to colour step assumes 32 ramp entries"
        ASSERT MESH_RAMP_FIRST + MESH_RAMP_COUNT <= $E2 || MESH_RAMP_FIRST > $E3, "Ramp must not cover the outline or transparent colours"
        ASSERT MESH_COLUMN_SHIFT >= 2 && MESH_COLUMN_SHIFT <= 4, "MESH_COLUMN_SHIFT must be 2..4"
        ASSERT MESH_COLUMNS == 21 && MESH_COLUMN_SPACING == 16 && (MESH_COLUMNS - 1) * MESH_COLUMN_SPACING == RENDER3D_SCREEN_WIDTH, "The mesh must span the 320 pixel screen in 16 pixel segments"
        ASSERT RENDER3D_DEPTH_FRAC == 6, "The depth table and Renderer3D_Mesh_DepthMul assume Q6"

; Diagnostic: set to 1 to show the mesh phases as a 4 x 4 square in the top
; left corner of the VISIBLE buffer (Renderer3D_DebugMark): red during
; pass 1 (sampling), yellow during pass 2 (drawing), white while idle.
; A slow phase shows as the colour that stays on screen longest. The square is
; drawn only into the visible buffer, so the next frame replaces it. 0
; generates no code (the square can be dropped altogether).
MESH_BORDER_DEBUG       EQU DEBUG
MESH_MARK_SAMPLE        EQU $E0         ; red
MESH_MARK_DRAW          EQU $FC         ; yellow
MESH_MARK_IDLE          EQU $FF         ; white

        MACRO MeshBorder colour
        IF MESH_BORDER_DEBUG
        LD      A,colour
        CALL    Renderer3D_DebugMark
        ENDIF
        ENDM

; ============================================================
; Renderer3D_MapBank
;
; Maps one 16 KB bank (64 columns) of the BACK buffer into MMU slots 0
; and 1 ($0000-$3FFF), replacing the ROM. Interrupts must be off while
; it is mapped (the interrupt routine lives in the ROM); undo it with
; Renderer3D_UnmapLayer2.
;
; Input:  E = bank 0..4 (screen X / 64)
; Clobbers: AF, BC. Preserves DE, HL.
; ============================================================

Renderer3D_MapBank:

        LD      BC,$243B
        LD      A,$13                           ; back buffer: first 16 KB bank
        OUT     (C),A
        INC     B
        IN      A,(C)
        ADD     A,E
        ADD     A,A                             ; 16 KB bank -> 8 KB page
        NEXTREG $50,A
        INC     A
        NEXTREG $51,A
        RET


; ============================================================
; Renderer3D_PlotPixel
;
; Input:
;   HL = screen X (0..319)
;   C  = screen Y (0..255)
;   D  = Layer 2 palette index
;
; Output:
;   A = 0 success
;   A = 1 X out of range
;
; Preserves BC, DE and HL.
; Maps the bank holding the pixel (the last one stays cached in
; Renderer3D_CurrentBank). Interrupts are disabled when a bank is
; mapped; call Renderer3D_UnmapLayer2 when finished to restore them.
; ============================================================

Renderer3D_PlotPixel:

        PUSH    BC
        PUSH    DE
        PUSH    HL

        ; Bank = X / 64.
        LD      A,H
        CP      2
        JR      NC,Renderer3D_PlotPixel_Error
        ADD     A,A
        ADD     A,A
        LD      E,A
        LD      A,L
        RLCA
        RLCA
        AND     3
        OR      E
        CP      RENDER3D_BANKS
        JR      NC,Renderer3D_PlotPixel_Error
        LD      E,A                             ; E = bank

        ; Address = column * 256 + row (column = X AND 63).
        LD      A,L
        AND     63
        LD      H,A
        LD      L,C

        ; Only change the mapping if the bank has changed.
        LD      A,(Renderer3D_CurrentBank)
        CP      E
        JR      Z,Renderer3D_PlotPixel_Mapped

        LD      A,E
        LD      (Renderer3D_CurrentBank),A
        PUSH    HL
        CALL    Renderer3D_MapBank
        POP     HL

Renderer3D_PlotPixel_Mapped:

        LD      (HL),D

        POP     HL
        POP     DE
        POP     BC

        XOR     A
        RET

Renderer3D_PlotPixel_Error:

        POP     HL
        POP     DE
        POP     BC

        LD      A,1
        RET


; ============================================================
; Restore normal memory mapping after Layer 2 drawing
; and re-enable interrupts (disabled when a bank was mapped).
; ============================================================

Renderer3D_UnmapLayer2:

        NEXTREG $50,$FF                         ; ROM again in slots 0 and 1
        NEXTREG $51,$FF

        LD      A,$FF
        LD      (Renderer3D_CurrentBank),A

        EI
        RET


; ============================================================
; Renderer3D_DebugMark
;
; Draws a 4 x 4 square of one colour in the top left corner of the
; VISIBLE buffer, through MMU slot 2 ($4000) for the moment. Interrupts
; are off meanwhile (the interrupt routine writes to the system
; variables in slot 2) and put back as they were.
;
; Input:  A = Layer 2 palette index
; Clobbers: AF, BC, DE, HL
; ============================================================

Renderer3D_DebugMark:

        LD      E,A
        LD      A,I
        PUSH    AF                              ; P/V = were interrupts enabled?
        DI

        LD      BC,$243B
        LD      A,$52
        OUT     (C),A
        INC     B
        IN      A,(C)
        LD      D,A                             ; D = page now in slot 2

        DEC     B
        LD      A,$12                           ; visible buffer: first 16 KB bank
        OUT     (C),A
        INC     B
        IN      A,(C)
        ADD     A,A
        NEXTREG $52,A

        LD      HL,$4000
        LD      B,4

Renderer3D_DebugMark_Column:

        PUSH    HL
        LD      (HL),E
        INC     L
        LD      (HL),E
        INC     L
        LD      (HL),E
        INC     L
        LD      (HL),E
        POP     HL
        INC     H
        DJNZ    Renderer3D_DebugMark_Column

        LD      A,D
        NEXTREG $52,A                           ; slot 2 as it was

        POP     AF
        RET     PO                              ; interrupts were off
        EI
        RET

; ============================================================
; Renderer3D_ClampY
;
; Input:  HL = signed 16-bit screen Y
; Output: A  = Y clamped to 1..255 (row 0 is left to the sky: the top
;              buffer holds "last visible row" = first covered row - 1)
; ============================================================

Renderer3D_ClampY:

        BIT     7,H
        JR      NZ,Renderer3D_ClampY_Low

        LD      A,H
        OR      A
        JR      NZ,Renderer3D_ClampY_High

        LD      A,L
        OR      A
        RET     NZ                              ; 1..255

Renderer3D_ClampY_Low:

        LD      A,1
        RET

Renderer3D_ClampY_High:

        LD      A,255
        RET

; ============================================================
; Renderer3D_CalculateScreenY
;
; Input:
;   HL = terrain height in decimetres
;   DE = depth
;
; Output:
;   C = projected screen Y, clamped to 1..255
;   A = 0 success
;   A = 1 error (zero depth or depth overflow)
;
; Formula:
;   ScreenY = HORIZON +/- (ABS(CameraHeight - Height)
;                         * RENDER3D_RELIEF_NUM)
;                         / (Depth * 2^RENDER3D_RELIEF_SHIFT)
;
; Terrain above camera moves upwards.
; Terrain below camera moves downwards.
; A numerator or quotient overflow saturates at 255 (off-screen).
; The unclamped signed value is saved in
; Renderer3D_Project_ScreenY16.
; ============================================================

Renderer3D_CalculateScreenY:

        ; Reject zero depth.
        LD      A,D
        OR      E
        JP      Z,Renderer3D_ScreenY_Error      ; (was JR: the routine is now too long for it)

        ; Save input values.
        LD      (Renderer3D_ScreenY_Height),HL
        LD      (Renderer3D_ScreenY_Depth),DE

        ; Default: terrain is below camera.
        XOR     A
        LD      (Renderer3D_ScreenY_Above),A

        ; Calculate camera height minus terrain height.
        LD      HL,(Renderer3D_Camera_Height)
        LD      DE,(Renderer3D_ScreenY_Height)

        OR      A
        SBC     HL,DE
        JR      NC,Renderer3D_ScreenY_DifferenceReady

        ; Terrain is above camera.
        ; Calculate terrain height minus camera height.
        LD      HL,(Renderer3D_ScreenY_Height)
        LD      DE,(Renderer3D_Camera_Height)

        OR      A
        SBC     HL,DE

        LD      A,1
        LD      (Renderer3D_ScreenY_Above),A

Renderer3D_ScreenY_DifferenceReady:

        ; Clamp the difference so that difference * RELIEF_NUM cannot overflow 16 bits (13,107 dm for
        ; RELIEF_NUM 5). Before this fix an overflow was read as 'a huge offset' and gave 255, which is
        ; wrong for far rows (spikes in the distance).
        LD      DE,65535 / RENDER3D_RELIEF_NUM + 1
        PUSH    HL
        OR      A
        SBC     HL,DE
        POP     HL
        JR      C,Renderer3D_ScreenY_DiffOk
        LD      HL,65535 / RENDER3D_RELIEF_NUM
Renderer3D_ScreenY_DiffOk:

        ; Numerator = absolute height difference * RELIEF_NUM.
        PUSH    HL
        POP     DE

        LD      B,RENDER3D_RELIEF_NUM
        LD      HL,0

Renderer3D_ScreenY_NumeratorLoop:

        ADD     HL,DE
        JR      C,Renderer3D_ScreenY_Saturate
        DJNZ    Renderer3D_ScreenY_NumeratorLoop

        ; The depth is in 1/2^DEPTH_FRAC samples, so the quotient needs 2^(DEPTH_FRAC - RELIEF_SHIFT) when
        ; that is positive: applied to the denominator below (a right shift), not to the numerator,
        ; which would overflow.
        LD      (Renderer3D_ScreenY_Numerator),HL

        ; ... and the denominator gets 2^(RELIEF_SHIFT - DEPTH_FRAC)
        ; when that is positive.
        LD      HL,(Renderer3D_ScreenY_Depth)

        IF RENDER3D_RELIEF_SHIFT > RENDER3D_DEPTH_FRAC
        LD      B,RENDER3D_RELIEF_SHIFT - RENDER3D_DEPTH_FRAC

Renderer3D_ScreenY_DenominatorLoop:

        ADD     HL,HL
        JR      C,Renderer3D_ScreenY_Error
        DJNZ    Renderer3D_ScreenY_DenominatorLoop
        ENDIF

        IF RENDER3D_DEPTH_FRAC > RENDER3D_RELIEF_SHIFT
        LD      B,RENDER3D_DEPTH_FRAC - RENDER3D_RELIEF_SHIFT

Renderer3D_ScreenY_DenominatorShr:

        SRL     H
        RR      L
        DJNZ    Renderer3D_ScreenY_DenominatorShr

        LD      A,H                             ; never divide by 0 (an odd depth of 1)
        OR      L
        JR      NZ,Renderer3D_ScreenY_DenomOk
        INC     L
Renderer3D_ScreenY_DenomOk:
        ENDIF

        LD      DE,HL
        LD      (Renderer3D_ScreenY_Denominator),DE

        ; Divide numerator by denominator.
        LD      HL,(Renderer3D_ScreenY_Numerator)
        LD      DE,(Renderer3D_ScreenY_Denominator)

        CALL    Renderer3D_Divide16
        JR      NC,Renderer3D_ScreenY_HaveQuotient

Renderer3D_ScreenY_Saturate:

        LD      A,255

Renderer3D_ScreenY_HaveQuotient:

        LD      E,A
        LD      D,0

        ; Start at the horizon (it moves with the pitch).
        LD      HL,(Renderer3D_Horizon)

        ; Apply the vertical offset.
        LD      A,(Renderer3D_ScreenY_Above)
        OR      A
        JR      NZ,Renderer3D_ScreenY_AboveHorizon16

        ; Terrain below camera: screen Y = horizon + offset.
        ADD     HL,DE
        JR      Renderer3D_ScreenY_Store

Renderer3D_ScreenY_AboveHorizon16:

        ; Terrain above camera: screen Y = horizon - offset.
        OR      A
        SBC     HL,DE

Renderer3D_ScreenY_Store:

        ; Save the full signed 16-bit coordinate.
        LD      (Renderer3D_Project_ScreenY16),HL

        ; Return the clamped 8-bit coordinate.
        CALL    Renderer3D_ClampY
        LD      C,A

        XOR     A
        RET

Renderer3D_ScreenY_Error:

        LD      A,1
        RET

; ============================================================
; Renderer3D_Divide16
;
; Unsigned 16-bit division, shift and subtract (16 steps, constant
; time).
;
; Input:
;   HL = numerator
;   DE = divisor (1..32767)
;
; Output:
;   A  = quotient (0..255)
;   HL = remainder
;   Carry clear = success
;   Carry set   = divisor zero or quotient above 255
;
; Clobbers: AF, BC, HL
; Preserves: DE
; ============================================================

Renderer3D_Divide16:

        ; Check for division by zero
        LD      A,D
        OR      E
        JR      Z,Renderer3D_Divide16_Error

        ; Dividend in A:C, remainder in HL, quotient bits shift into C.
        LD      A,H
        LD      C,L
        LD      HL,0
        LD      B,16

Renderer3D_Divide16_Loop:

        SLA     C
        RLA                             ; carry = next dividend bit
        ADC     HL,HL                   ; remainder = remainder * 2 + bit
        SBC     HL,DE                   ; carry is clear here (divisor < 32768)
        JR      NC,Renderer3D_Divide16_Fits

        ADD     HL,DE                   ; did not fit: restore
        DJNZ    Renderer3D_Divide16_Loop
        JR      Renderer3D_Divide16_Done

Renderer3D_Divide16_Fits:

        INC     C                       ; quotient bit = 1
        DJNZ    Renderer3D_Divide16_Loop

Renderer3D_Divide16_Done:

        ; Quotient is in A:C. Above 255 counts as overflow.
        OR      A
        JR      NZ,Renderer3D_Divide16_Error

        LD      A,C
        OR      A                       ; clears carry
        RET

Renderer3D_Divide16_Error:

        SCF
        RET

; ============================================================
; Renderer3D_UpdateCameraHeight
;
; Calculates absolute camera elevation from terrain height
; plus the player's eye-height offset.
;
; Input:
;   Renderer3D_Camera_X
;   Renderer3D_Camera_Y
;   Renderer3D_EyeHeight
;
; Output:
;   A = 0 success
;   A = 1 terrain lookup error or height overflow
;
; Updates Renderer3D_Camera_Height.
; ============================================================

Renderer3D_UpdateCameraHeight:

        ; Interpolated terrain height beneath the player. The
        ; fractions are cut to 1/64 sample, like the mesh positions.
        LD      A,(Renderer3D_Camera_X)
        LD      B,A
        LD      A,(Renderer3D_Camera_Y)
        LD      C,A
        LD      A,(Renderer3D_Camera_XFrac)
        AND     $FC
        LD      D,A
        LD      A,(Renderer3D_Camera_YFrac)
        AND     $FC
        LD      E,A

        CALL    Terrain_GetHeightInterp
        OR      A
        JR      NZ,Renderer3D_UpdateCameraHeight_Error

        ; Add player's eye height.
        LD      DE,(Renderer3D_EyeHeight)
        ADD     HL,DE
        JR      C,Renderer3D_UpdateCameraHeight_Error

        ; Store absolute camera elevation.
        LD      (Renderer3D_Camera_Height),HL

        XOR     A
        RET

Renderer3D_UpdateCameraHeight_Error:

        LD      A,1
        RET



; ============================================================
; Renderer3D Camera configuration
; ============================================================

; Camera position in terrain samples, 8.8 fixed point: each
; coordinate is a fraction byte followed by an integer byte, so a
; word read at ..._XFrac gives X * 256. The integer bytes
; (Camera_X, Camera_Y) are the sample under the camera.
Renderer3D_Camera_XFrac:
        DEFB    0
Renderer3D_Camera_X:
        DEFB    100

Renderer3D_Camera_YFrac:
        DEFB    0
Renderer3D_Camera_Y:
        DEFB    100

; Camera angle: 0..255 = full turn. 0 looks towards +Y, 64 towards +X.
Renderer3D_Camera_Angle:
        DEFB    0

; Player eye height above the terrain, in decimetres. The nearest mesh
; row is about 1.5 m ahead, so about 18 or more (1.8 m) lets the ground
; reach the bottom edge of the screen.
Renderer3D_EyeHeight:
        DW      20

; Calculated absolute camera elevation, in decimetres.
Renderer3D_Camera_Height:
        DW      0

; The horizon and relief are the assembly-time constants
; RENDER3D_HORIZON_Y and RENDER3D_RELIEF_NUM / _SHIFT (top of file).


; ============================================================
; Projection private state
; ============================================================

Renderer3D_ScreenY_Height:
        DW      0

Renderer3D_ScreenY_Depth:
        DW      0

Renderer3D_ScreenY_Numerator:
        DW      0

Renderer3D_ScreenY_Denominator:
        DW      0


; ============================================================
; Renderer3D_DrawMesh
;
; Samples the 21 x MESH_ROWS terrain mesh described in the file
; header and draws it as a filled, height-coloured surface with
; hidden surfaces removed.
;
; Pass 1: for every grid point, work out its terrain position
;         (rotated by the camera angle), read the interpolated
;         height there (Terrain_GetHeightInterp) and project it to
;         a screen Y. Done inside a Terrain_BeginSampling /
;         Terrain_EndSampling session (direct page mapping,
;         interrupts off; the drawing pass that follows keeps them
;         off until Renderer3D_UnmapLayer2).
; Pass 2: for each 64-column bank in turn, draw the rows nearest
;         first, filling each visible column run with the height ramp
;         (see the file header), then fill any gap between the last
;         row and the horizon with haze.
;
; Output:
;   A = 0 success
;   A = 1 error (terrain lookup or projection failed)
;
; Colour: the height ramp, MESH_RAMP_FIRST..+31 (loaded by the
; lighting module).
; ============================================================

Renderer3D_DrawMesh:


        ; ----------------------------------------------------
        ; Pass 1: sample, look up and project the grid points
        ; ----------------------------------------------------

        MeshBorder MESH_MARK_SAMPLE

        IFDEF PI_STAGE2
        IF PI_STAGE2 && PI_BRIDGE
        ; Stage 2: the Pi supplies the MESH_ROWS fine rows (already smoothed); pass 1 then does the backdrop
        ; rows only. Before Terrain_BeginSampling: the call waits for the Pi, so no terrain mapping is open.
        XOR     A
        LD      (Renderer3D_Mesh_PiRows),A
        CALL    Pi_Rows                         ; carry clear = rows 0..MESH_ROWS-1 of Renderer3D_Mesh_Points are filled
        JR      C,Renderer3D_Mesh_NoPi
        LD      (Renderer3D_Mesh_PiRows),A      ; A from Pi_Rows: 1 = the fine rows, 2 = every row
Renderer3D_Mesh_NoPi:
        ENDIF
        ENDIF

        ; Height lookups in one burst: direct page mapping (interrupts stay on).
        ; Every way out of pass 1 must call Terrain_EndSampling.
        CALL    Terrain_BeginSampling

        CALL    Renderer3D_Mesh_Setup

        LD      HL,Renderer3D_Mesh_Points
        LD      (Renderer3D_Mesh_Pointer),HL

        LD      HL,Renderer3D_Mesh_Depths
        LD      (Renderer3D_Mesh_DepthPtr),HL

        LD      A,MESH_ROWS_ALL
        LD      (Renderer3D_Mesh_RowCount),A
        LD      (Renderer3D_Mesh_Rows),A
        XOR     A
        LD      (Renderer3D_Mesh_Backdrop),A

        IFDEF PI_STAGE2
        IF PI_STAGE2 && PI_BRIDGE
        LD      A,(Renderer3D_Mesh_PiRows)
        OR      A
        JR      Z,Renderer3D_Mesh_PiNone
        CP      2
        JP      Z,Renderer3D_Mesh_Pass1Done     ; the Pi did the backdrop too: nothing left to sample
        LD      HL,Renderer3D_Mesh_Points + MESH_COLUMNS * 2 * MESH_ROWS
        LD      (Renderer3D_Mesh_Pointer),HL    ; the fine rows are already in place
        LD      HL,Renderer3D_Mesh_Depths + MESH_ROWS * 2
        LD      (Renderer3D_Mesh_DepthPtr),HL
        LD      A,MESH_BD_ROWS
        LD      (Renderer3D_Mesh_RowCount),A    ; start at the first backdrop row
Renderer3D_Mesh_PiNone:
        ENDIF
        ENDIF

Renderer3D_Mesh_SampleRow:

        ; Depth of this row (Q6, 1/64 samples).
        LD      HL,(Renderer3D_Mesh_DepthPtr)
        LD      E,(HL)
        INC     HL
        LD      D,(HL)
        INC     HL
        LD      (Renderer3D_Mesh_DepthPtr),HL
        LD      (Renderer3D_Mesh_Depth),DE
        LD      (Renderer3D_Mesh_ProjDepth),DE
        LD      A,(Renderer3D_Mesh_RowCount)
        CP      MESH_BD_ROWS + 1
        JP      C,Renderer3D_Mesh_BdRowStart    ; the backdrop rows are the last MESH_BD_ROWS

        IF MESH_LIGHT_WIDE
        ; Baseline of the slope for the light: shift 0, 1 or 2 = 1, 2 or 4 samples.
        LD      HL,(Renderer3D_Mesh_Depth)
        LD      DE,MESH_LIGHT_LOD2
        OR      A
        SBC     HL,DE
        JR      C,Renderer3D_Mesh_Lod_Try1
        LD      A,2
        LD      B,4
        JR      Renderer3D_Mesh_Lod_Set
Renderer3D_Mesh_Lod_Try1:
        LD      HL,(Renderer3D_Mesh_Depth)
        LD      DE,MESH_LIGHT_LOD1
        OR      A
        SBC     HL,DE
        JR      C,Renderer3D_Mesh_Lod_Zero
        LD      A,1
        LD      B,2
        JR      Renderer3D_Mesh_Lod_Set
Renderer3D_Mesh_Lod_Zero:
        XOR     A
        LD      B,1
Renderer3D_Mesh_Lod_Set:
        LD      (Renderer3D_Mesh_LightLod),A
        LD      A,B
        LD      (Renderer3D_Mesh_LightStep),A
        ENDIF

Renderer3D_Mesh_Geometry:
        ; Geometry of this row (Q6, 64 = one sample):
        ;   column step = DEPTH * (cos, -sin) / 2^MESH_COLUMN_SHIFT
        ;   first point = camera + DEPTH * (sin, cos) - 8 * column step
        ; The depths are even, so DEPTH * sin / 64 = (DEPTH / 2) * sin / 32.
        LD      HL,(Renderer3D_Mesh_Depth)
        SRL     H
        RR      L
        LD      A,(Renderer3D_Mesh_Sin)
        CALL    Renderer3D_Mesh_DepthMul        ; HL = DEPTH * sin
        LD      (Renderer3D_Mesh_DSin),HL

        LD      HL,(Renderer3D_Mesh_Depth)
        SRL     H
        RR      L
        LD      A,(Renderer3D_Mesh_Cos)
        CALL    Renderer3D_Mesh_DepthMul        ; HL = DEPTH * cos
        LD      (Renderer3D_Mesh_DCos),HL

        ; X: step = DEPTH * cos >> shift
        CALL    Renderer3D_Mesh_ShiftStep
        LD      (Renderer3D_Mesh_ColDX),HL
        CALL    Renderer3D_Mesh_Times8
        EX      DE,HL                           ; DE = 8 * step X
        LD      HL,(Renderer3D_Mesh_CamX)
        LD      BC,(Renderer3D_Mesh_DSin)
        ADD     HL,BC
        OR      A
        SBC     HL,DE
        LD      (Renderer3D_Mesh_PX),HL

        ; Y: step = -(DEPTH * sin >> shift)
        LD      HL,(Renderer3D_Mesh_DSin)
        CALL    Renderer3D_Mesh_ShiftStep
        XOR     A
        SUB     L
        LD      L,A
        SBC     A,A
        SUB     H
        LD      H,A                             ; HL = -HL
        LD      (Renderer3D_Mesh_ColDY),HL
        CALL    Renderer3D_Mesh_Times8
        EX      DE,HL                           ; DE = 8 * step Y
        LD      HL,(Renderer3D_Mesh_CamY)
        LD      BC,(Renderer3D_Mesh_DCos)
        ADD     HL,BC
        OR      A
        SBC     HL,DE
        LD      (Renderer3D_Mesh_PY),HL

        LD      A,MESH_COLUMNS
        LD      (Renderer3D_Mesh_ColumnCount),A

Renderer3D_Mesh_SampleColumn:

        LD      A,(Renderer3D_Mesh_Backdrop)
        OR      A
        JP      NZ,Renderer3D_Mesh_BdSample

        ; Near rows: terrain position of this grid point as sample
        ; (B, C) and fractions (D, E), interpolated.
        LD      HL,(Renderer3D_Mesh_PX)
        CALL    Renderer3D_Mesh_ToSample
        LD      B,A
        LD      D,E

        LD      HL,(Renderer3D_Mesh_PY)
        CALL    Renderer3D_Mesh_ToSample
        LD      C,A

        ; The water class is that of the nearest sample (fraction >= 1/2 rounds up).
        LD      A,D
        ADD     A,A                             ; carry = X fraction >= 128
        LD      A,B
        ADC     A,0
        CP      200
        JR      C,Renderer3D_Mesh_NearXOk
        LD      A,199
Renderer3D_Mesh_NearXOk:
        LD      (Renderer3D_Mesh_NearX),A
        LD      A,E
        ADD     A,A
        LD      A,C
        ADC     A,0
        CP      200
        JR      C,Renderer3D_Mesh_NearYOk
        LD      A,199
Renderer3D_Mesh_NearYOk:
        LD      (Renderer3D_Mesh_NearY),A

        CALL    Terrain_GetHeightInterp         ; HL = height
        OR      A
        JP      NZ,Renderer3D_Mesh_Fail
        PUSH    HL                              ; the height
        CALL    Renderer3D_Mesh_Slope           ; HL = east - north per sample; A = 0 ok, 1 error
        OR      A
        JR      Z,Renderer3D_Mesh_SlopeOk
        POP     DE
        JP      Renderer3D_Mesh_Fail
Renderer3D_Mesh_SlopeOk:
        CALL    Renderer3D_Mesh_LightLevel      ; A = 0..4
        LD      (Renderer3D_Mesh_Light),A
        LD      A,(Renderer3D_Mesh_NearX)
        LD      B,A
        LD      A,(Renderer3D_Mesh_NearY)
        LD      C,A
        CALL    Terrain_GetWord                 ; HL = word of the nearest sample
        POP     DE                              ; DE = height (POP keeps the flags)
        JP      C,Renderer3D_Mesh_Fail
        LD      A,H
        RLCA
        RLCA
        AND     3
        LD      (Renderer3D_Mesh_Class),A
        EX      DE,HL                           ; HL = height
        XOR     A

Renderer3D_Mesh_SampleHave:

        OR      A
        JP      NZ,Renderer3D_Mesh_Fail

        ; Water class: sea shade 0 (entry 0), lake 8 (entry 1), river 16 (entry 2).
        LD      A,(Renderer3D_Mesh_Class)
        OR      A
        JR      NZ,Renderer3D_Mesh_ShadeClass

        IF MESH_WATER_LEVEL >= 0
        ; Extra: land at or below MESH_WATER_LEVEL is drawn as sea.
        PUSH    HL
        LD      DE,MESH_WATER_LEVEL + 1
        OR      A
        SBC     HL,DE
        POP     HL                              ; carry = height <= level
        JR      C,Renderer3D_Mesh_ShadeWater
        ENDIF

        ; Land: shade = Renderer3D_Mesh_LandShade[height / 64] (36..252).
        LD      A,L
        RLCA
        RLCA
        AND     3                               ; (L AND $C0) / 64
        LD      E,A
        LD      A,H                             ; 0..63
        ADD     A,A
        ADD     A,A
        OR      E                               ; height / 64, 0..255
        LD      E,A
        LD      D,0
        PUSH    HL                              ; the height is needed for the screen Y
        LD      HL,Renderer3D_Mesh_LandShade
        ADD     HL,DE
        LD      A,(HL)
        POP     HL
        AND     $F8                             ; the band (the table holds band centres)
        LD      E,A
        LD      A,(Renderer3D_Mesh_Light)
        OR      E                               ; shade = band * 8 + light level
        JR      Renderer3D_Mesh_ShadeStore

Renderer3D_Mesh_ShadeClass:

        CP      3
        JR      Z,Renderer3D_Mesh_ShadeWater    ; sea
        ADD     A,A
        ADD     A,A
        ADD     A,A                             ; lake 8, river 16
        JR      Renderer3D_Mesh_ShadeStore

Renderer3D_Mesh_ShadeWater:

        XOR     A

Renderer3D_Mesh_ShadeStore:

        LD      (Renderer3D_Mesh_Shade),A

        ; Project to a screen Y (DE = depth of this row).
        LD      DE,(Renderer3D_Mesh_ProjDepth)
        CALL    Renderer3D_CalculateScreenY     ; C = screen Y
        OR      A
        JP      NZ,Renderer3D_Mesh_Fail

        ; Store screen Y and shade (two bytes per grid point, row by row).
        LD      HL,(Renderer3D_Mesh_Pointer)
        LD      (HL),C
        INC     HL
        LD      A,(Renderer3D_Mesh_Shade)
        LD      (HL),A
        INC     HL
        LD      (Renderer3D_Mesh_Pointer),HL

        ; Next column: advance the point by the column step.
        LD      IX,Renderer3D_Mesh_PX
        CALL    Renderer3D_Mesh_AddVector

        LD      A,(Renderer3D_Mesh_ColumnCount)
        DEC     A
        LD      (Renderer3D_Mesh_ColumnCount),A
        JP      NZ,Renderer3D_Mesh_SampleColumn

        ; Next row.
        LD      A,(Renderer3D_Mesh_RowCount)
        DEC     A
        LD      (Renderer3D_Mesh_RowCount),A
        JP      NZ,Renderer3D_Mesh_SampleRow

Renderer3D_Mesh_Pass1Done:
        CALL    Stone_Prepare
        CALL    Stats_FramePass1                ; frame-time readout (stats.asm): keeps every register
        CALL    Terrain_EndSampling

        IF MESH_SMOOTH
        CALL    Renderer3D_Mesh_Smooth          ; low-pass the light / band across each row's points
        ENDIF


        ; ----------------------------------------------------
        ; Pass 2: draw the rows, nearest first, one 64-column bank at a time
        ; ----------------------------------------------------

        MeshBorder MESH_MARK_DRAW

        CALL    Stats_FramePass2                ; frame-time readout (stats.asm): keeps every register
        XOR     A
        LD      (Renderer3D_Mesh_Bank),A

Renderer3D_Mesh_BankLoop:

        LD      E,A
        CALL    Renderer3D_MapBank              ; columns 64 * bank .. + 63

        ; Nothing drawn yet in these 64 columns: the last visible row of
        ; every column is 255 (the top buffer holds first covered row - 1).
        LD      HL,Renderer3D_Mesh_Top
        LD      DE,Renderer3D_Mesh_Top + 1
        LD      BC,63
        LD      (HL),MESH_VIEW_ROWS - 1
        LDIR
        CALL    Foam_Reset

        ; This bank's part of each row starts 4 points (8 bytes) per bank
        ; into the row; rows are MESH_COLUMNS * 2 bytes apart.
        LD      A,(Renderer3D_Mesh_Bank)
        ADD     A,A
        ADD     A,A
        ADD     A,A
        LD      E,A
        LD      D,0
        LD      HL,Renderer3D_Mesh_Points
        ADD     HL,DE
        LD      (Renderer3D_Mesh_NextRow),HL

        LD      A,(Renderer3D_Mesh_Rows)
        LD      (Renderer3D_Mesh_RowCount),A

Renderer3D_Mesh_RenderRow:

        CALL    Stone_SaveClip
        LD      HL,(Renderer3D_Mesh_NextRow)
        CALL    Renderer3D_Mesh_DrawRow

        LD      HL,(Renderer3D_Mesh_NextRow)
        LD      DE,MESH_COLUMNS * 2
        ADD     HL,DE
        LD      (Renderer3D_Mesh_NextRow),HL

        LD      A,(Renderer3D_Mesh_RowCount)
        DEC     A
        LD      (Renderer3D_Mesh_RowCount),A
        JR      NZ,Renderer3D_Mesh_RenderRow

        ; Haze: where the last row's line is still below the horizon, the
        ; ground between them is too far away to have a row. Fill it from
        ; the horizon down to the last visible row, in the sky's horizon
        ; colour.
        LD      B,0                             ; B = column within the bank

Renderer3D_Mesh_Haze_Column:

        LD      HL,Renderer3D_Mesh_Top
        LD      E,B
        LD      D,0
        ADD     HL,DE
        LD      A,(HL)                          ; A = last visible row
        LD      HL,(Renderer3D_Horizon)         ; L = the horizon row (it moves with the pitch)
        CP      L
        JR      C,Renderer3D_Mesh_Haze_Next     ; the horizon row is covered

        SUB     L
        INC     A
        LD      E,A                             ; E = rows from the horizon down
        PUSH    BC
        LD      C,L
        LD      D,MESH_HAZE_COLOUR
        CALL    Renderer3D_Mesh_Fill
        POP     BC

Renderer3D_Mesh_Haze_Next:

        INC     B
        LD      A,B
        CP      64
        JR      NZ,Renderer3D_Mesh_Haze_Column

        CALL    Stone_Draw
        LD      A,(Renderer3D_Mesh_Bank)
        INC     A
        LD      (Renderer3D_Mesh_Bank),A
        CP      MESH_VIEW_BANKS
        JP      NZ,Renderer3D_Mesh_BankLoop

        CALL    Renderer3D_UnmapLayer2

        XOR     A
        RET

Renderer3D_Mesh_Fail:

        ; A lookup or projection failed in pass 1: end the sampling session.
        CALL    Terrain_EndSampling
        LD      A,1
        RET


; ============================================================
; Renderer3D_Mesh_DrawRow
;
; Draws one row across the 64 columns of the mapped bank, joining its
; points (screen X = 16 * point): four segments of 16 pixels. Every
; pixel of the row's line that is not hidden fills the column below it
; down to the last visible row, in the ramp colour of the interpolated
; shade, and raises the top buffer.
;
; Input:  HL = address of this bank's first point of the row (screen
;              Y, shade); the row has five points here (4 segments)
; Clobbers: everything
; ============================================================

Renderer3D_Mesh_DrawRow:

        LD      (Renderer3D_Mesh_RowPtr),HL
        LD      B,0                             ; B = column within the bank
        LD      A,4
        LD      (Renderer3D_Mesh_SegCount),A

Renderer3D_Mesh_DrawRow_Segment:

        ; RowPtr = the start point of this segment (Y byte, then shade).
        ; Screen Y: step per pixel in Q8, start value plus half a pixel.
        LD      HL,(Renderer3D_Mesh_RowPtr)
        LD      C,(HL)                          ; C = start Y
        INC     HL
        INC     HL
        LD      E,(HL)                          ; E = end Y

        ; Hidden segment test. No pixel is higher on the screen than the smaller
        ; end Y, so if all 16 columns are filled above that, skip the segment.
        LD      A,C
        CP      E
        JR      C,Renderer3D_Mesh_Seg_MinOk
        LD      A,E
Renderer3D_Mesh_Seg_MinOk:
        LD      D,A                             ; D = smaller Y
        LD      HL,Renderer3D_Mesh_Top
        LD      A,B
        ADD     HL,A
        LD      IXL,4                           ; 4 x 4 columns
Renderer3D_Mesh_Seg_Hid:
        DUP     4
        LD      A,(HL)                          ; last visible row
        CP      D
        JR      NC,Renderer3D_Mesh_Seg_Show     ; something may show
        INC     HL
        EDUP
        DEC     IXL
        JR      NZ,Renderer3D_Mesh_Seg_Hid

        CALL    Foam_Hidden
        LD      A,B                             ; all hidden: on to the next segment
        ADD     A,16
        LD      B,A
        LD      HL,(Renderer3D_Mesh_RowPtr)
        INC     HL
        INC     HL
        LD      (Renderer3D_Mesh_RowPtr),HL
        JP      Renderer3D_Mesh_Seg_Next
Renderer3D_Mesh_Seg_Show:
        CALL    Renderer3D_Mesh_StepQ8          ; HL = step (keeps B, C)
        LD      (Renderer3D_Mesh_SegK),HL
        LD      H,C
        LD      L,128
        LD      (Renderer3D_Mesh_SegY),HL

        ; Shade: the same from the two shade bytes.
        LD      HL,(Renderer3D_Mesh_RowPtr)
        INC     HL
        LD      C,(HL)                          ; C = start shade
        INC     HL
        INC     HL
        LD      E,(HL)                          ; E = end shade

        ; Water (shade < 32) at either end: the whole segment is water, in the
        ; lowest of the water shades (sea 0, lake 8, river 16), with no shade step.
        LD      A,C
        CP      32
        JR      C,Renderer3D_Mesh_Seg_StartWater
        LD      A,E
        CP      32
        JR      NC,Renderer3D_Mesh_Seg_Land     ; neither end is water
        LD      C,A                             ; only the end is water
        JR      Renderer3D_Mesh_Seg_Flat
Renderer3D_Mesh_Seg_StartWater:
        LD      A,E
        CP      32
        JR      NC,Renderer3D_Mesh_Seg_Flat     ; only the start is water
        CP      C
        JR      NC,Renderer3D_Mesh_Seg_Flat     ; both: the start is the lower
        LD      C,A
Renderer3D_Mesh_Seg_Flat:
        LD      E,C                             ; end = start: step 0
Renderer3D_Mesh_Seg_Land:
        ; Light: bits 0..2 of the two shades, as level * 32 + 16, interpolated like the shade.
        PUSH    BC
        PUSH    DE
        LD      A,E
        AND     7
        RRCA
        RRCA
        RRCA
        ADD     A,16
        LD      E,A                             ; end light
        LD      A,C
        AND     7
        RRCA
        RRCA
        RRCA
        ADD     A,16
        LD      C,A                             ; start light
        CALL    Renderer3D_Mesh_StepQ8          ; keeps B and C
        LD      (Renderer3D_Mesh_LightK),HL
        LD      H,C
        LD      L,128
        LD      (Renderer3D_Mesh_LightAcc),HL
        POP     DE
        POP     BC

        CALL    Renderer3D_Mesh_StepQ8
        LD      (Renderer3D_Mesh_ShadeK),HL
        LD      H,C
        LD      L,128
        LD      (Renderer3D_Mesh_ShadeAcc),HL

        ; The end point starts the next segment.
        LD      HL,(Renderer3D_Mesh_RowPtr)
        INC     HL
        INC     HL
        LD      (Renderer3D_Mesh_RowPtr),HL

        CALL    Foam_Segment         ; plots 16 pixels, B += 16
Renderer3D_Mesh_Seg_Next:

        LD      A,(Renderer3D_Mesh_SegCount)
        DEC     A
        LD      (Renderer3D_Mesh_SegCount),A
        JP      NZ,Renderer3D_Mesh_DrawRow_Segment
        RET


; ============================================================
; Renderer3D_Mesh_Slope
;
; HL = east minus north height difference (dm, signed) per sample, for the light.
; Baseline 1 sample (Renderer3D_Mesh_LightLod = 0): the corners of the cell fetched
; by the last Terrain_GetHeightInterp. Otherwise the nearest sample (NearX, NearY)
; against the samples k = 2 or 4 to the east and to the north (clamped to the tile),
; the difference shifted right by LightLod so that it is per sample.
; Out: A = 0 ok, 1 read error. Clobbers BC, DE, HL (and IX/IY as Terrain_GetWord does).
; ============================================================

Renderer3D_Mesh_Slope:

        IF MESH_LIGHT_WIDE
        LD      A,(Renderer3D_Mesh_LightLod)
        OR      A
        JR      NZ,Renderer3D_Mesh_Slope_Wide
        ENDIF
        CALL    Terrain_CellSlope
        XOR     A
        RET

        IF MESH_LIGHT_WIDE
Renderer3D_Mesh_Slope_Wide:

        ; East: (NearX + k, NearY)
        LD      A,(Renderer3D_Mesh_NearX)
        LD      B,A
        LD      A,(Renderer3D_Mesh_LightStep)
        ADD     A,B
        CP      200
        JR      C,Renderer3D_Mesh_Slope_EOk
        LD      A,199
Renderer3D_Mesh_Slope_EOk:
        LD      B,A
        LD      A,(Renderer3D_Mesh_NearY)
        LD      C,A
        CALL    Terrain_GetWord
        JR      C,Renderer3D_Mesh_Slope_Err
        LD      A,H
        AND     $3F                             ; drop the water class
        LD      H,A
        LD      (Renderer3D_Mesh_SlopeE),HL

        ; North: (NearX, NearY + k)
        LD      A,(Renderer3D_Mesh_NearY)
        LD      C,A
        LD      A,(Renderer3D_Mesh_LightStep)
        ADD     A,C
        CP      200
        JR      C,Renderer3D_Mesh_Slope_NOk
        LD      A,199
Renderer3D_Mesh_Slope_NOk:
        LD      C,A
        LD      A,(Renderer3D_Mesh_NearX)
        LD      B,A
        CALL    Terrain_GetWord
        JR      C,Renderer3D_Mesh_Slope_Err
        LD      A,H
        AND     $3F
        LD      H,A
        EX      DE,HL                           ; DE = north
        LD      HL,(Renderer3D_Mesh_SlopeE)
        OR      A
        SBC     HL,DE                           ; east - north

        LD      A,(Renderer3D_Mesh_LightLod)
        LD      B,A                             ; 1 or 2
Renderer3D_Mesh_Slope_Shift:
        SRA     H
        RR      L
        DJNZ    Renderer3D_Mesh_Slope_Shift
        XOR     A
        RET

Renderer3D_Mesh_Slope_Err:

        LD      A,1
        RET
        ENDIF


; ============================================================
; Renderer3D_Mesh_LightLevel
;
; Light level 0..4 from D = east - north corner height (dm, signed) in HL:
; -300 and under -> 0, -299..-100 -> 1, -99..99 -> 2 (flat), 100..299 -> 3,
; 300 and over -> 4 (symmetrical). Sun in the north west: ground facing it is bright.
; Clobbers AF, BC, DE, HL.
; ============================================================

Renderer3D_Mesh_LightLevel:

        LD      C,0
        BIT     7,H
        JR      Z,Renderer3D_Mesh_LightAbs
        XOR     A
        SUB     L
        LD      L,A
        SBC     A,A
        SUB     H
        LD      H,A                             ; HL = -D
        LD      C,1

Renderer3D_Mesh_LightAbs:                       ; HL = |D|

        LD      DE,100
        OR      A
        SBC     HL,DE
        JR      C,Renderer3D_Mesh_LightFlat
        LD      DE,200
        OR      A
        SBC     HL,DE
        LD      A,1
        JR      C,Renderer3D_Mesh_LightDir      ; 100..299: one step
        INC     A                               ; 300 or more: two steps

Renderer3D_Mesh_LightDir:

        BIT     0,C
        JR      NZ,Renderer3D_Mesh_LightDark
        ADD     A,2
        RET

Renderer3D_Mesh_LightDark:

        NEG
        ADD     A,2
        RET

Renderer3D_Mesh_LightFlat:

        LD      A,2
        RET


; ============================================================
; Renderer3D_Mesh_StepQ8
;
; Step per pixel of a 16-pixel segment, in 8.8 fixed point.
;
; Input:  C = start value, E = end value (both 0..255)
; Output: HL = 256 * (E - C) / 16 = 16 * (E - C), signed
; Clobbers: AF, DE. Preserves B and C.
; ============================================================

Renderer3D_Mesh_StepQ8:

        LD      A,E
        SUB     C
        LD      E,A
        SBC     A,A
        LD      D,A                             ; DE = dy (signed 16-bit)
        EX      DE,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL                           ; 16 * dy
        RET


; ============================================================
; Renderer3D_Mesh_Segment
;
; Plots 16 pixels of one row segment, from column B of the mapped
; bank, with Y, shade and light stepped per pixel from SegY/SegK,
; ShadeAcc/ShadeK and LightAcc/LightK. B is incremented by 16.
;
; Most pixels of the far rows are hidden, so that path stays in
; registers (the loop is written out 16 times):
;   one set:   HL = Y (Q8), DE = its step, BC = this column's top
;   other set: HL = shade (8.8), DE = its step, BC = light step
;   IX = light (8.8)
; Only a visible pixel stores shade and light and calls PlotTop.
; IX and both register sets are used; PlotTop and the fills use
; neither, and the interrupt handler uses only AF and HL.
;
; Clobbers: AF, C, DE, HL, IX and the alternate BC, DE, HL.
; ============================================================

Renderer3D_Mesh_Segment:

        LD      A,B                             ; A = first column
        EXX
        LD      HL,(Renderer3D_Mesh_SegY)
        LD      DE,(Renderer3D_Mesh_SegK)
        ADD     A,Renderer3D_Mesh_Top & $FF
        LD      C,A
        ADC     A,Renderer3D_Mesh_Top >> 8
        SUB     C
        LD      B,A                             ; BC = Top + column
        EXX
        LD      A,B
        ADD     A,16
        LD      (Renderer3D_Mesh_Segment_End + 1),A
        LD      HL,(Renderer3D_Mesh_ShadeAcc)
        LD      DE,(Renderer3D_Mesh_ShadeK)
        LD      BC,(Renderer3D_Mesh_LightK)
        LD      IX,(Renderer3D_Mesh_LightAcc)
        EXX                                     ; the Y / top set stays current

        DUP     16
        LD      A,(BC)                          ; A = last visible row of the column
        CP      H                               ; H = screen Y
        CALL    NC,Renderer3D_Mesh_Segment_Visible
        ADD     HL,DE
        INC     BC
        EXX
        ADD     HL,DE                           ; shade
        ADD     IX,BC                           ; light
        EXX
        EDUP

        EXX
Renderer3D_Mesh_Segment_End:
        LD      B,0                             ; (patched above) first column + 16
        RET

; A visible pixel: BC = Top + column and H = Y in the current set.  Keeps both sets and IX.
Renderer3D_Mesh_Segment_Visible:
        SUB     H                               ; A was the last visible row, H = Y
        INC     A                               ; rows to fill
        EXX
        PUSH    DE
        LD      E,A                             ; E = rows, for PlotTop
        EXX
        LD      A,H
        DEC     A
        LD      (BC),A                          ; the last visible row is now Y - 1
        LD      A,C
        SUB     Renderer3D_Mesh_Top & $FF
        LD      (Renderer3D_Mesh_Segment_Column + 1),A
        LD      A,H
        EXX
        LD      (Renderer3D_Mesh_ShadeAcc),HL   ; PlotTop reads shade and light from memory
        LD      (Renderer3D_Mesh_LightAcc),IX
        PUSH    BC
        LD      C,A                             ; C = screen Y
Renderer3D_Mesh_Segment_Column:
        LD      B,0                             ; (patched above) column
        CALL    Renderer3D_Mesh_PlotTop
        POP     BC
        POP     DE
        LD      HL,(Renderer3D_Mesh_ShadeAcc)
        EXX
        RET


; ============================================================
; Renderer3D_Mesh_PlotTop
;
; One pixel of a row line. The top buffer holds, for every column of
; the bank, the last visible row (first covered row - 1). Unless that
; is above Y (something nearer hides the pixel), the column is filled
; from Y down to the last visible row with the ramp colour of the
; current shade (high byte of Renderer3D_Mesh_ShadeAcc), and the last
; visible row becomes Y - 1.
;
; Input:  B = column within the bank (0..63), C = screen Y (1..255)
; Preserves BC. Clobbers AF, DE, HL.
; ============================================================

Renderer3D_Mesh_PlotTop:                        ; also needs E = rows to fill (1..255)

        ; Ramp colour = MESH_RAMP_FIRST + shade / 8, with the shade
        ; first raised by the dither offset when MESH_DITHER is on.
        IF MESH_DITHER
        LD      A,B
        ADD     A,C
        AND     3                               ; (column + Y) AND 3
        LD      HL,Renderer3D_Mesh_Dither
        ADD     A,L
        LD      L,A
        ADC     A,H
        SUB     L
        LD      H,A                             ; HL = table entry
        LD      L,(HL)                          ; L = offset
        LD      A,(Renderer3D_Mesh_ShadeAcc + 1)
        ADD     A,L
        JR      NC,Renderer3D_Mesh_PlotTop_Band
        LD      A,255                           ; saturate
Renderer3D_Mesh_PlotTop_Band:
        ELSE
        LD      A,(Renderer3D_Mesh_ShadeAcc + 1)
        ENDIF
        RRCA
        RRCA
        RRCA
        AND     $1F                             ; ramp entry
        LD      D,A
        LD      A,(Renderer3D_Mesh_LightAcc + 1)
        AND     $E0                             ; light level * 32
        OR      D
        ADD     A,MESH_RAMP_FIRST
        LD      D,A

        IF MESH_GRADIENT
        LD      A,E
        CP      MESH_GRAD_MIN
        JR      NC,Renderer3D_Mesh_PlotTop_Tall
        LD      H,Renderer3D_Mesh_TopC >> 8     ; a short curtain: remember the colour, plain fill
        LD      L,B
        LD      (HL),D
        IF MESH_OUTLINE
        ; Filled here, without a call: the line pixel first, then the rows below it.
        LD      H,Glue_LineTab >> 8
        LD      L,D
        LD      A,(HL)                          ; the line colour
        LD      H,B
        LD      L,C
        LD      (HL),A
        DEC     E
        RET     Z
Renderer3D_Mesh_PlotTop_Short:
        INC     L
        LD      (HL),D
        DEC     E
        JR      NZ,Renderer3D_Mesh_PlotTop_Short
        RET
        ELSE
        CALL    Renderer3D_Mesh_Fill            ; keeps B and C
        JR      Renderer3D_Mesh_PlotTop_Filled
        ENDIF
Renderer3D_Mesh_PlotTop_Tall:
        IF MESH_OUTLINE
        PUSH    DE                              ; keep the fill colour: the line colour is chosen from it
        ENDIF
        CALL    Renderer3D_Mesh_FillGradient    ; a vertical colour gradient; keeps B and C
Renderer3D_Mesh_PlotTop_Filled:
        ELSE
        IF MESH_OUTLINE
        PUSH    DE                              ; keep the fill colour: the line colour is chosen from it
        ENDIF
        CALL    Renderer3D_Mesh_Fill           ; keeps B and C
        ENDIF

        IF MESH_OUTLINE
        POP     DE                              ; D = the colour the curtain was filled with
        LD      H,Glue_LineTab >> 8             ; the line colour that goes with it (table in glue.asm)
        LD      L,D
        LD      E,(HL)
        LD      H,B
        LD      L,C
        LD      (HL),E
        ENDIF

        RET


; ============================================================
; Renderer3D_Mesh_Fill
;
; Fills part of one column of the mapped bank: E rows from row C
; down, at column B, with colour D. The memory is organised by
; column, so the run is consecutive bytes. Interrupts may be on (see the
; comment at the end of the PUSH path).
;
; Short runs (under MESH_FILL_PUSH_MIN rows) are written a byte at a
; time. Longer runs use PUSH, two bytes per instruction, with the stack
; pointer as the fill pointer: it is pointed just past the run and the
; pushes work downwards (an odd count is made up with a one byte step
; of SP). Nothing may be called while SP is in the bank.
;
; Input:  B = column within the bank (0..63), C = first row,
;         E = number of rows (1..255; C + E <= 256), D = palette index
; Preserves B and C. Clobbers AF, DE, HL (SP is restored).
; ============================================================

MESH_FILL_PUSH_MIN      EQU 8                           ; was 12: the PUSH fill beats the byte loop from about 6 rows

Renderer3D_Mesh_Fill:

        LD      A,E
        CP      MESH_FILL_PUSH_MIN
        JR      NC,Renderer3D_Mesh_Fill_Push

        LD      H,B
        LD      L,C

Renderer3D_Mesh_Fill_Short:

        LD      (HL),D
        INC     L
        DEC     E
        JR      NZ,Renderer3D_Mesh_Fill_Short
        RET

Renderer3D_Mesh_Fill_Push:

        ; HL = column * 256 + first row + rows = just past the run (this
        ; may be the start of the next column).
        LD      H,B
        LD      A,C
        ADD     A,E
        LD      L,A
        JR      NC,Renderer3D_Mesh_Fill_NoCarry
        INC     H

Renderer3D_Mesh_Fill_NoCarry:

        LD      (Renderer3D_Mesh_FillSP),SP
        LD      SP,HL
        LD      H,D
        LD      L,D                             ; HL = the colour twice

        SRL     E                               ; E = pairs, carry = odd count
        JR      NC,Renderer3D_Mesh_Fill_Pairs
        PUSH    HL
        INC     SP                              ; keep only the upper byte of that push

Renderer3D_Mesh_Fill_Pairs:

        DEC     E                               ; the lowest pair is written below, after SP is back
                                                ; (E was at least 4: runs are MESH_FILL_PUSH_MIN rows or more)
Renderer3D_Mesh_Fill_Loop:

        PUSH    HL
        DEC     E
        JR      NZ,Renderer3D_Mesh_Fill_Loop

        ; An interrupt pushes its return address just below SP. While SP is still in the run that is the
        ; part not yet written, which the next PUSH overwrites. After the last PUSH SP would be at the run
        ; start and the interrupt would hit the two pixels above it, so SP is put back first and the last
        ; two bytes (BC = column * 256 + first row, as passed in) are stored directly.
        LD      SP,(Renderer3D_Mesh_FillSP)
        LD      A,D
        LD      (BC),A
        INC     C
        LD      (BC),A
        DEC     C
        RET

Renderer3D_Mesh_FillSP:
        DEFW    0


        IF MESH_GRADIENT

; ============================================================
; Renderer3D_Mesh_FillGradient
;
; PlotTop's fill for a curtain of MESH_GRAD_MIN rows or more. In: B = column, C = first row,
; E = rows, D = the colour at the new line. Keeps B and C; clobbers AF, DE, HL.
; Renderer3D_Mesh_TopC holds the colour at the old top of every column (colour = level * 32 +
; band; band 0..3 = water). The curtain is split into k runs, k - 1 being the larger of the band
; difference and the level difference (at most MESH_GRAD_RUNS - 1), and run j takes the band and
; the level a fraction (2 j + 1) / (2 k) of the way from the new colour to the old one (rounded).
; Plain fill instead when: nothing is below yet (C + E = 256), either end is water, the levels
; are not both 0..4 (then only the band is blended and the new level kept), or there is no
; difference to blend.
; ============================================================
Renderer3D_Mesh_FillGradient:

        LD      H,Renderer3D_Mesh_TopC >> 8
        LD      L,B
        LD      A,(HL)                          ; the colour at the old top
        CP      D
        JP      Z,Renderer3D_Mesh_Fill          ; same colour: nothing to blend, TopC already holds it
        LD      (HL),D                          ; record the new one
        LD      (Renderer3D_Mesh_GC0),A

        LD      A,C
        ADD     A,E
        CP      MESH_VIEW_ROWS & $FF
        JP      Z,Renderer3D_Mesh_Fill          ; C + E = view bottom: nothing below the curtain yet

        LD      A,D                             ; bands: water (0..3) at either end is a plain fill
        AND     31
        CP      4
        JP      C,Renderer3D_Mesh_Fill
        LD      (Renderer3D_Mesh_GB1),A
        LD      L,A
        LD      A,(Renderer3D_Mesh_GC0)
        AND     31
        CP      4
        JP      C,Renderer3D_Mesh_Fill
        SUB     L                               ; b0 - b1
        LD      HL,Renderer3D_Mesh_GBs
        LD      (HL),0
        JR      NC,Renderer3D_Mesh_Grad_BAbs
        NEG
        LD      (HL),1
Renderer3D_Mesh_Grad_BAbs:
        LD      (Renderer3D_Mesh_GBd),A

        XOR     A                               ; levels: blended only when both are 0..4
        LD      (Renderer3D_Mesh_GLd),A
        LD      (Renderer3D_Mesh_GLs),A
        LD      A,D
        RLCA
        RLCA
        RLCA
        AND     7
        LD      (Renderer3D_Mesh_GL1),A
        LD      L,A
        CP      5
        JR      NC,Renderer3D_Mesh_Grad_NoLight
        LD      A,(Renderer3D_Mesh_GC0)
        RLCA
        RLCA
        RLCA
        AND     7
        CP      5
        JR      NC,Renderer3D_Mesh_Grad_NoLight
        SUB     L                               ; l0 - l1
        LD      HL,Renderer3D_Mesh_GLs
        JR      NC,Renderer3D_Mesh_Grad_LAbs
        NEG
        LD      (HL),1
Renderer3D_Mesh_Grad_LAbs:
        LD      (Renderer3D_Mesh_GLd),A
Renderer3D_Mesh_Grad_NoLight:

        LD      A,(Renderer3D_Mesh_GBd)         ; k - 1 = the larger difference
        LD      L,A
        LD      A,(Renderer3D_Mesh_GLd)
        CP      L
        JR      NC,Renderer3D_Mesh_Grad_MaxOk
        LD      A,L
Renderer3D_Mesh_Grad_MaxOk:
        OR      A
        JP      Z,Renderer3D_Mesh_Fill          ; nothing to blend (D and E are still intact)
        INC     A
        CP      MESH_GRAD_RUNS + 1
        JR      C,Renderer3D_Mesh_Grad_KOk
        LD      A,MESH_GRAD_RUNS
Renderer3D_Mesh_Grad_KOk:
        LD      (Renderer3D_Mesh_GLeft),A

        SUB     2                               ; the table row of k: (rows / k as x / 256, R = 256 / (2 k))
        ADD     A,A
        LD      HL,Renderer3D_Mesh_Grad_Tab
        ADD     A,L
        LD      L,A
        ADC     A,H
        SUB     L
        LD      H,A
        LD      A,(HL)
        INC     HL
        LD      L,(HL)
        LD      H,A                             ; H = the reciprocal, L = R
        LD      A,L
        LD      (Renderer3D_Mesh_GR),A
        LD      A,E
        LD      (Renderer3D_Mesh_GRem),A
        LD      D,E
        LD      E,H
        MUL     D,E                             ; DE = rows / k (x 256)
        LD      (Renderer3D_Mesh_GLen16),DE
        LD      HL,128                          ; the cumulative run boundary, starting at 1/2 for rounding
        LD      (Renderer3D_Mesh_GAcc),HL
        XOR     A
        LD      (Renderer3D_Mesh_GPrev),A
        LD      A,C
        LD      (Renderer3D_Mesh_GRow),A
        LD      (Renderer3D_Mesh_GRow0),A

        ; The band: v = b1 * 256 + 128 +/- |db| * R, then steps of twice that (8.8, the band is the high byte).
        LD      A,(Renderer3D_Mesh_GBd)
        LD      D,A
        LD      A,(Renderer3D_Mesh_GR)
        LD      E,A
        MUL     D,E                             ; DE = |db| * R
        LD      A,(Renderer3D_Mesh_GB1)
        LD      H,A
        LD      L,128
        LD      A,(Renderer3D_Mesh_GBs)
        OR      A
        JR      NZ,Renderer3D_Mesh_Grad_BDown
        ADD     HL,DE
        LD      (Renderer3D_Mesh_GVB),HL
        EX      DE,HL
        ADD     HL,HL                           ; the step: + 2 * |db| * R
        JR      Renderer3D_Mesh_Grad_BStep
Renderer3D_Mesh_Grad_BDown:
        SBC     HL,DE                           ; (the carry is clear after OR A)
        LD      (Renderer3D_Mesh_GVB),HL
        EX      DE,HL
        ADD     HL,HL
        LD      A,L                             ; the step: - 2 * |db| * R
        CPL
        LD      L,A
        LD      A,H
        CPL
        LD      H,A
        INC     HL
Renderer3D_Mesh_Grad_BStep:
        LD      (Renderer3D_Mesh_GSB),HL

        LD      A,(Renderer3D_Mesh_GLd)         ; the level, the same way
        LD      D,A
        LD      A,(Renderer3D_Mesh_GR)
        LD      E,A
        MUL     D,E
        LD      A,(Renderer3D_Mesh_GL1)
        LD      H,A
        LD      L,128
        LD      A,(Renderer3D_Mesh_GLs)
        OR      A
        JR      NZ,Renderer3D_Mesh_Grad_LDown
        ADD     HL,DE
        LD      (Renderer3D_Mesh_GVL),HL
        EX      DE,HL
        ADD     HL,HL
        JR      Renderer3D_Mesh_Grad_LStep
Renderer3D_Mesh_Grad_LDown:
        SBC     HL,DE
        LD      (Renderer3D_Mesh_GVL),HL
        EX      DE,HL
        ADD     HL,HL
        LD      A,L
        CPL
        LD      L,A
        LD      A,H
        CPL
        LD      H,A
        INC     HL
Renderer3D_Mesh_Grad_LStep:
        LD      (Renderer3D_Mesh_GSL),HL

Renderer3D_Mesh_Grad_Run:

        LD      HL,(Renderer3D_Mesh_GAcc)       ; rows of this run: boundaries at round(rows * (j + 1) / k)
        LD      DE,(Renderer3D_Mesh_GLen16)
        ADD     HL,DE
        LD      (Renderer3D_Mesh_GAcc),HL
        LD      A,H                             ; this run ends here
        LD      HL,Renderer3D_Mesh_GPrev
        LD      E,(HL)
        LD      (HL),A
        SUB     E                               ; rows of this run
        LD      HL,Renderer3D_Mesh_GLeft
        DEC     (HL)                            ; Z = the last run
        JR      NZ,Renderer3D_Mesh_Grad_NotLast
        LD      A,(Renderer3D_Mesh_GRem)        ; the last run takes exactly what is left
Renderer3D_Mesh_Grad_NotLast:
        LD      (Renderer3D_Mesh_GCur),A
        LD      E,A
        LD      A,(Renderer3D_Mesh_GRem)
        SUB     E
        LD      (Renderer3D_Mesh_GRem),A

        LD      HL,(Renderer3D_Mesh_GVB)        ; this run's band, then on to the next run's
        LD      A,H
        LD      DE,(Renderer3D_Mesh_GSB)
        ADD     HL,DE
        LD      (Renderer3D_Mesh_GVB),HL
        LD      C,A
        LD      HL,(Renderer3D_Mesh_GVL)        ; and level
        LD      A,H
        LD      DE,(Renderer3D_Mesh_GSL)
        ADD     HL,DE
        LD      (Renderer3D_Mesh_GVL),HL
        RRCA
        RRCA
        RRCA
        AND     $E0                             ; level * 32
        OR      C
        LD      D,A                             ; this run's colour

        LD      A,(Renderer3D_Mesh_GCur)
        LD      E,A
        LD      A,(Renderer3D_Mesh_GRow)
        LD      C,A
        ADD     A,E
        LD      (Renderer3D_Mesh_GRow),A
        CALL    Renderer3D_Mesh_Fill            ; keeps B and C

        LD      A,(Renderer3D_Mesh_GLeft)
        OR      A
        JP      NZ,Renderer3D_Mesh_Grad_Run

        LD      A,(Renderer3D_Mesh_GRow0)
        LD      C,A
        RET

; Per k = 2, 3, 4: rows / k as x / 256 (rounded up), and R = 256 / (2 k): run j is a fraction (2 j + 1) R / 256 of the way.
Renderer3D_Mesh_Grad_Tab:
        DEFB    128,64
        DEFB    86,43
        DEFB    64,32

        ENDIF

        IF MESH_SMOOTH

; ============================================================
; Renderer3D_Mesh_Smooth
;
; A 1-2-1 low-pass filter across the points of every stored row (Renderer3D_Mesh_Rows of them),
; applied to the shade byte (band * 8 + light): the LIGHT (bits 0..2) on the fine rows from
; MESH_SMOOTH_FROM on, the BAND (bits 3..7) on the backdrop rows. A water point (shade under 32) is
; left as it is and is not averaged into its neighbours (they use their own value instead); the two
; end points repeat themselves. Clobbers everything.
; ============================================================
Renderer3D_Mesh_Smooth:
        LD      A,(Renderer3D_Mesh_Rows)
        LD      B,A
        LD      C,0                             ; the row number
        LD      HL,Renderer3D_Mesh_Points + 1   ; the shade byte of point 0 of row 0
Renderer3D_Mesh_Sm_Row:
        PUSH    BC
        PUSH    HL
        LD      A,C
        CP      MESH_ROWS
        JR      NC,Renderer3D_Mesh_Sm_Back
        IFDEF PI_STAGE2
        IF PI_STAGE2 && PI_BRIDGE
        LD      A,(Renderer3D_Mesh_PiRows)
        OR      A
        JR      NZ,Renderer3D_Mesh_Sm_Skip      ; the Pi's rows are already smoothed
        LD      A,C
        ENDIF
        ENDIF
        CP      MESH_SMOOTH_FROM
        JR      C,Renderer3D_Mesh_Sm_Skip       ; the nearest rows are left alone
        LD      A,1                             ; fine row: the light
        JR      Renderer3D_Mesh_Sm_Go
Renderer3D_Mesh_Sm_Back:
        IFDEF PI_STAGE2
        IF PI_STAGE2 && PI_BRIDGE
        LD      A,(Renderer3D_Mesh_PiRows)
        CP      2
        JR      Z,Renderer3D_Mesh_Sm_Skip       ; the Pi's backdrop rows are already smoothed
        ENDIF
        ENDIF
        XOR     A                               ; backdrop row: the band
Renderer3D_Mesh_Sm_Go:
        LD      (Renderer3D_Mesh_SmMode),A
        CALL    Renderer3D_Mesh_SmoothRow
Renderer3D_Mesh_Sm_Skip:
        POP     HL
        LD      DE,MESH_COLUMNS * 2
        ADD     HL,DE
        POP     BC
        INC     C
        DJNZ    Renderer3D_Mesh_Sm_Row
        RET

; HL = the shade byte of point 0 of a row. Keeps HL.
Renderer3D_Mesh_SmoothRow:
        PUSH    HL
        LD      DE,Renderer3D_Mesh_SmT + 1      ; the field of every point; $FF = water
        LD      B,MESH_COLUMNS
Renderer3D_Mesh_Sm_Gather:
        LD      A,(HL)
        CP      32
        JR      NC,Renderer3D_Mesh_Sm_Land
        LD      A,$FF
        JR      Renderer3D_Mesh_Sm_Put
Renderer3D_Mesh_Sm_Land:
        LD      C,A
        LD      A,(Renderer3D_Mesh_SmMode)
        OR      A
        LD      A,C
        JR      NZ,Renderer3D_Mesh_Sm_FieldLight
        RRCA
        RRCA
        RRCA
        AND     31                              ; the band
        JR      Renderer3D_Mesh_Sm_Put
Renderer3D_Mesh_Sm_FieldLight:
        AND     7                               ; the light
Renderer3D_Mesh_Sm_Put:
        LD      (DE),A
        INC     DE
        INC     HL
        INC     HL
        DJNZ    Renderer3D_Mesh_Sm_Gather
        LD      A,(Renderer3D_Mesh_SmT + 1)     ; the ends repeat themselves
        LD      (Renderer3D_Mesh_SmT),A
        LD      A,(Renderer3D_Mesh_SmT + MESH_COLUMNS)
        LD      (Renderer3D_Mesh_SmT + MESH_COLUMNS + 1),A
        POP     HL
        PUSH    HL
        LD      DE,Renderer3D_Mesh_SmT + 1
        LD      B,MESH_COLUMNS
Renderer3D_Mesh_Sm_Out:
        LD      A,(DE)                          ; this point's field
        CP      $FF
        JR      Z,Renderer3D_Mesh_Sm_Next       ; water: unchanged
        LD      C,A
        DEC     DE
        LD      A,(DE)                          ; the previous point's (water: this one's)
        INC     DE
        CP      $FF
        JR      NZ,Renderer3D_Mesh_Sm_PrevOk
        LD      A,C
Renderer3D_Mesh_Sm_PrevOk:
        ADD     A,C
        ADD     A,C                             ; previous + 2 * this
        LD      (Renderer3D_Mesh_SmSum),A
        INC     DE
        LD      A,(DE)                          ; the next point's (water: this one's)
        DEC     DE
        CP      $FF
        JR      NZ,Renderer3D_Mesh_Sm_NextOk
        LD      A,C
Renderer3D_Mesh_Sm_NextOk:
        LD      C,A
        LD      A,(Renderer3D_Mesh_SmSum)
        ADD     A,C
        ADD     A,2                             ; rounding
        SRL     A
        SRL     A                               ; / 4
        LD      C,A                             ; the smoothed field
        LD      A,(Renderer3D_Mesh_SmMode)
        OR      A
        LD      A,(HL)
        JR      Z,Renderer3D_Mesh_Sm_PutBand
        AND     $F8
        OR      C                               ; the light replaced
        JR      Renderer3D_Mesh_Sm_Write
Renderer3D_Mesh_Sm_PutBand:
        AND     7                               ; the haze fade level bits stay
        LD      (Renderer3D_Mesh_SmSum),A
        LD      A,C
        ADD     A,A
        ADD     A,A
        ADD     A,A
        LD      C,A                             ; band * 8
        LD      A,(Renderer3D_Mesh_SmSum)
        OR      C
Renderer3D_Mesh_Sm_Write:
        LD      (HL),A
Renderer3D_Mesh_Sm_Next:
        INC     DE
        INC     HL
        INC     HL
        DJNZ    Renderer3D_Mesh_Sm_Out
        POP     HL
        RET

        ENDIF

; ============================================================
; Renderer3D_Mesh_ToSample
;
; Input:  HL = signed Q6 terrain coordinate (64 = one sample)
; Output: A  = sample (whole part) clamped to 0..199
;         E  = fraction, 0..255 (the Q6 fraction times 4)
; Clobbers: HL. Preserves B, C and D.
;
; Below the tile gives sample 0, fraction 0; at or beyond the last
; sample gives 199, fraction 0, so the edge repeats.
; ============================================================

Renderer3D_Mesh_ToSample:

        BIT     7,H
        JR      NZ,Renderer3D_Mesh_ToSample_Low

        LD      A,L
        AND     63
        ADD     A,A
        ADD     A,A
        LD      E,A                             ; E = fraction

        SRA     H
        RR      L
        SRA     H
        RR      L
        SRA     H
        RR      L
        SRA     H
        RR      L
        SRA     H
        RR      L
        SRA     H
        RR      L                               ; HL = HL / 64

        LD      A,H
        OR      A
        JR      NZ,Renderer3D_Mesh_ToSample_High

        LD      A,L
        CP      199
        RET     C

Renderer3D_Mesh_ToSample_High:

        LD      A,199
        LD      E,0
        RET

Renderer3D_Mesh_ToSample_Low:

        XOR     A
        LD      E,A
        RET


; ============================================================
; Renderer3D_Mesh_ShiftStep
;
; Input:  HL = signed value
; Output: HL = HL >> MESH_COLUMN_SHIFT (arithmetic)
; Clobbers: AF, B
; ============================================================

Renderer3D_Mesh_ShiftStep:

        LD      B,MESH_COLUMN_SHIFT

Renderer3D_Mesh_ShiftStep_Loop:

        SRA     H
        RR      L
        DJNZ    Renderer3D_Mesh_ShiftStep_Loop
        RET


; ============================================================
; Renderer3D_Mesh_Times8
;
; Input:  HL = signed value S (|8 * S| < 32768)
; Output: HL = 8 * S
; Clobbers: AF, DE
; ============================================================

Renderer3D_Mesh_Times8:

        ADD     HL,HL
        ADD     HL,HL                           ; 4 * S
        ADD     HL,HL                           ; 8 * S
        RET


; ============================================================
; Renderer3D_Mesh_Setup
;
; Once per frame: sine and cosine of the camera angle, and the
; camera position in Q6 (64 = one sample), rounded down.
; Clobbers: everything.
; ============================================================

Renderer3D_Mesh_Setup:

        LD      A,(Renderer3D_Camera_Angle)
        CALL    Renderer3D_Cos
        LD      (Renderer3D_Mesh_Cos),A

        LD      A,(Renderer3D_Camera_Angle)
        CALL    Renderer3D_Sin
        LD      (Renderer3D_Mesh_Sin),A

        ; 8.8 divided by 4 = Q6 (rounded down, like the camera height).
        LD      HL,(Renderer3D_Camera_XFrac)
        SRL     H
        RR      L
        SRL     H
        RR      L
        LD      (Renderer3D_Mesh_CamX),HL

        LD      HL,(Renderer3D_Camera_YFrac)
        SRL     H
        RR      L
        SRL     H
        RR      L
        LD      (Renderer3D_Mesh_CamY),HL

        RET


; ============================================================
; Renderer3D_Cos / Renderer3D_Sin
;
; Input:  A = angle (0..255, 256 = full turn)
; Output: A = sin (or cos) of the angle, signed, Q6 (64 = 1.0)
; Clobbers: DE, HL
; ============================================================

Renderer3D_Cos:

        ADD     A,64                    ; cos(a) = sin(a + quarter turn)

Renderer3D_Sin:

        LD      E,A
        LD      D,0
        LD      HL,Renderer3D_SinTable
        ADD     HL,DE
        LD      A,(HL)
        RET

; ============================================================
; Renderer3D_Mesh_DepthMul
;
; Input:  HL = half a depth (unsigned, at most 576)
;         A  = signed sine or cosine, Q6 (-64..64)
; Output: HL = (HL * A) / 32 = depth * A / 64, signed Q6 samples
; Clobbers: AF, BC, DE
; ============================================================

Renderer3D_Mesh_DepthMul:

        LD      C,A                             ; bit 7 = sign
        OR      A
        JP      P,Renderer3D_Mesh_DepthMul_Positive
        NEG

Renderer3D_Mesh_DepthMul_Positive:

        EX      DE,HL                           ; DE = multiplicand
        LD      HL,0
        LD      B,8

Renderer3D_Mesh_DepthMul_Loop:

        ADD     HL,HL
        RLCA
        JR      NC,Renderer3D_Mesh_DepthMul_Skip
        ADD     HL,DE

Renderer3D_Mesh_DepthMul_Skip:

        DJNZ    Renderer3D_Mesh_DepthMul_Loop

        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L                               ; / 32

        BIT     7,C
        RET     Z

        XOR     A
        SUB     L
        LD      L,A
        SBC     A,A
        SUB     H
        LD      H,A                             ; HL = -HL
        RET

; ============================================================
; Renderer3D_Mesh_AddVector
;
; Input:  IX = block of four words: X, Y, DX, DY
; Effect: X = X + DX, Y = Y + DY
; Clobbers: AF, DE, HL
; ============================================================

Renderer3D_Mesh_AddVector:

        LD      L,(IX+0)
        LD      H,(IX+1)
        LD      E,(IX+4)
        LD      D,(IX+5)
        ADD     HL,DE
        LD      (IX+0),L
        LD      (IX+1),H

        LD      L,(IX+2)
        LD      H,(IX+3)
        LD      E,(IX+6)
        LD      D,(IX+7)
        ADD     HL,DE
        LD      (IX+2),L
        LD      (IX+3),H
        RET

; ============================================================
; Sine table: round(64 * sin(2 * pi * k / 256)), k = 0..255
; ============================================================

Renderer3D_SinTable:
        DEFB    0,2,3,5,6,8,9,11,12,14,16,17,19,20,22,23
        DEFB    24,26,27,29,30,32,33,34,36,37,38,39,41,42,43,44
        DEFB    45,46,47,48,49,50,51,52,53,54,55,56,56,57,58,59
        DEFB    59,60,60,61,61,62,62,62,63,63,63,64,64,64,64,64
        DEFB    64,64,64,64,64,64,63,63,63,62,62,62,61,61,60,60
        DEFB    59,59,58,57,56,56,55,54,53,52,51,50,49,48,47,46
        DEFB    45,44,43,42,41,39,38,37,36,34,33,32,30,29,27,26
        DEFB    24,23,22,20,19,17,16,14,12,11,9,8,6,5,3,2
        DEFB    0,-2,-3,-5,-6,-8,-9,-11,-12,-14,-16,-17,-19,-20,-22,-23
        DEFB    -24,-26,-27,-29,-30,-32,-33,-34,-36,-37,-38,-39,-41,-42,-43,-44
        DEFB    -45,-46,-47,-48,-49,-50,-51,-52,-53,-54,-55,-56,-56,-57,-58,-59
        DEFB    -59,-60,-60,-61,-61,-62,-62,-62,-63,-63,-63,-64,-64,-64,-64,-64
        DEFB    -64,-64,-64,-64,-64,-64,-63,-63,-63,-62,-62,-62,-61,-61,-60,-60
        DEFB    -59,-59,-58,-57,-56,-56,-55,-54,-53,-52,-51,-50,-49,-48,-47,-46
        DEFB    -45,-44,-43,-42,-41,-39,-38,-37,-36,-34,-33,-32,-30,-29,-27,-26
        DEFB    -24,-23,-22,-20,-19,-17,-16,-14,-12,-11,-9,-8,-6,-5,-3,-2


; ============================================================
; Row depths: forward distance of each mesh row, nearest first, in
; 1/64 samples (even values). The first rows are 1/32 sample (about
; 1.5 m) apart so the ground fills the bottom of the screen; after
; that they grow geometrically (about 1.32 times per row) so that
; the cells stay roughly square. The last row is 18 samples ahead.
; The rows (MESH_ROWS) must match the number of entries.
; ============================================================

Renderer3D_Mesh_Depths:
        DW      2,4,6,8,10,12,14,16
        DW      18,24,32,42,56,72,96,126
        DW      166,220
        DW      248,280,316,356,402,452,510,576
        ; The backdrop rows, in Q6 POSTS (64 = 800 m): 0.8, 1.15, 1.65, 2.35, 3.35, 4.75, 6.75, 9.6, 13.6, 17.6 km
        DW      64,92,132,188,268,380,540,768,1088,1408

Renderer3D_Mesh_DepthsEnd:

        ASSERT (Renderer3D_Mesh_DepthsEnd - Renderer3D_Mesh_Depths) / 2 == MESH_ROWS_ALL, "Depth table must have MESH_ROWS_ALL entries"
        ASSERT 1408 * 16 <= 32767, "Last backdrop depth too far for the relief maths (Q6 samples)"
        ; Q6 sample positions (camera 200 + forward + 10 columns) must stay inside 15 bits.
        ASSERT 1152 <= 6400, "Last depth too far for the Q6 arithmetic"


; ============================================================
; Backdrop rows (handover 14.7, stage 3)
;
; The last MESH_BD_ROWS rows of the mesh lie beyond the fine rows. They share the
; row loop of pass 1 (geometry, shade, projection, storage) and differ only in
; where the height comes from: Terrain_BackdropInterp, on the 800 m posts of the
; backdrop window. Their depths (the end of Renderer3D_Mesh_Depths) are in Q6
; POSTS, and the camera is moved into the window's post coordinates (Q6 posts)
; at the first of them, so no position leaves 16 bits. The projection needs the
; depth in Q6 samples (posts * 16). No class (height 0 is sea) and no slope
; (flat light). Positions outside the window repeat its edge.
; ============================================================

; Entered from the row loop with RowCount <= MESH_BD_ROWS; Renderer3D_Mesh_Depth is set.
Renderer3D_Mesh_BdRowStart:
        LD      A,(Renderer3D_Mesh_RowCount)
        CP      MESH_BD_ROWS
        JR      NZ,Renderer3D_Mesh_BdRowGo

        ; The first backdrop row: the camera into the window (Q6 posts = 8.8 / 4).
        LD      A,(Renderer3D_Camera_X)
        LD      B,A
        LD      A,(Renderer3D_Camera_Y)
        LD      C,A
        LD      A,(Renderer3D_Camera_XFrac)
        LD      D,A
        LD      A,(Renderer3D_Camera_YFrac)
        LD      E,A
        CALL    Terrain_BackdropLocate          ; B, C = local post, D, E = fraction of a post
        OR      A
        JR      NZ,Renderer3D_Mesh_BdNone
        LD      H,B
        LD      L,D
        SRL     H
        RR      L
        SRL     H
        RR      L
        LD      (Renderer3D_Mesh_CamX),HL
        LD      H,C
        LD      L,E
        SRL     H
        RR      L
        SRL     H
        RR      L
        LD      (Renderer3D_Mesh_CamY),HL
        LD      A,1
        LD      (Renderer3D_Mesh_Backdrop),A

Renderer3D_Mesh_BdRowGo:
        LD      A,(Renderer3D_Mesh_RowCount)    ; row number 0.. = MESH_BD_ROWS - RowCount
        CPL
        ADD     A,MESH_BD_ROWS + 1
        LD      E,A
        LD      D,0
        LD      HL,Renderer3D_Mesh_BdLights
        ADD     HL,DE
        LD      A,(HL)
        LD      (Renderer3D_Mesh_BdLight),A     ; light level (2 = none, 5 / 6 = haze fades)
        LD      HL,Renderer3D_Mesh_BdTaps
        ADD     HL,DE                           ; DE = the row number
        LD      A,(HL)
        LD      (Renderer3D_Mesh_BdTap),A       ; 1 = three taps across the column, 0 = one
        LD      HL,(Renderer3D_Mesh_Depth)      ; posts -> samples for the relief maths
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        LD      (Renderer3D_Mesh_ProjDepth),HL
        JP      Renderer3D_Mesh_Geometry

Renderer3D_Mesh_BdNone:
        ; No backdrop (no file, or the camera is outside the window): fine rows only.
        LD      A,MESH_ROWS
        LD      (Renderer3D_Mesh_Rows),A
        JP      Renderer3D_Mesh_Pass1Done

; One backdrop grid point: the position (Renderer3D_Mesh_PX, PY: Q6 posts of the window)
; to a height, then on into the shared shading, projection and storage.
Renderer3D_Mesh_BdSample:
        LD      A,(Renderer3D_Mesh_BdTap)
        OR      A
        JP      NZ,Renderer3D_Mesh_BdMulti
        LD      HL,(Renderer3D_Mesh_PX)
        LD      DE,(Renderer3D_Mesh_PY)
        CALL    Renderer3D_Mesh_BdHeight        ; HL = height in dm
Renderer3D_Mesh_BdHave:
        OR      A
        JP      NZ,Renderer3D_Mesh_Fail
        LD      A,H
        OR      L
        JR      Z,Renderer3D_Mesh_BdSea         ; height 0 = sea
        LD      A,L                             ; land: LandShade[height / 64], the band
        RLCA
        RLCA
        AND     3
        LD      E,A
        LD      A,H
        ADD     A,A
        ADD     A,A
        OR      E
        LD      E,A
        LD      D,0
        PUSH    HL                              ; the height is needed for the screen Y
        LD      HL,Renderer3D_Mesh_LandShade
        ADD     HL,DE
        LD      A,(HL)
        POP     HL
        AND     $F8
        JR      Renderer3D_Mesh_BdShade
Renderer3D_Mesh_BdSea:
        XOR     A
Renderer3D_Mesh_BdShade:
        LD      E,A
        LD      A,(Renderer3D_Mesh_BdLight)
        OR      E                               ; shade = band * 8 + light level
        JP      Renderer3D_Mesh_ShadeStore      ; A = shade, HL = height

; Renderer3D_Mesh_BdHeight: HL = X, DE = Y (Q6 posts of the window) -> HL = height in dm, A = 0
; (A = 1 and carry on an error). A position beyond the window repeats its edge.
Renderer3D_Mesh_BdHeight:
        PUSH    DE                              ; Y
        CALL    Renderer3D_Mesh_ToSample        ; A = post (0..199), E = fraction
        CP      128
        JR      C,Renderer3D_Mesh_BdXOk
        LD      A,127
        LD      E,0
Renderer3D_Mesh_BdXOk:
        LD      B,A
        LD      D,E
        POP     HL                              ; Y
        CALL    Renderer3D_Mesh_ToSample
        CP      128
        JR      C,Renderer3D_Mesh_BdYOk
        LD      A,127
        LD      E,0
Renderer3D_Mesh_BdYOk:
        LD      C,A
        JP      Terrain_BackdropInterp          ; HL = height in dm

; Renderer3D_Mesh_BdMulti: the mean of three taps across the column, P - off, P, P + off, with
; off = 0.3125 * (ColDX, ColDY): a box filter at the sampling resolution (mean = sum * 0.332).
Renderer3D_Mesh_BdMulti:
        LD      HL,(Renderer3D_Mesh_ColDX)
        CALL    Renderer3D_Mesh_BdOffset
        LD      (Renderer3D_Mesh_BdOffX),HL
        LD      HL,(Renderer3D_Mesh_ColDY)
        CALL    Renderer3D_Mesh_BdOffset
        LD      (Renderer3D_Mesh_BdOffY),HL
        LD      HL,0
        LD      (Renderer3D_Mesh_BdSum),HL
        LD      HL,(Renderer3D_Mesh_PX)         ; P - off
        LD      DE,(Renderer3D_Mesh_BdOffX)
        OR      A
        SBC     HL,DE
        PUSH    HL
        LD      HL,(Renderer3D_Mesh_PY)
        LD      DE,(Renderer3D_Mesh_BdOffY)
        OR      A
        SBC     HL,DE
        EX      DE,HL
        POP     HL
        CALL    Renderer3D_Mesh_BdTapAdd
        JP      NZ,Renderer3D_Mesh_Fail
        LD      HL,(Renderer3D_Mesh_PX)         ; P
        LD      DE,(Renderer3D_Mesh_PY)
        CALL    Renderer3D_Mesh_BdTapAdd
        JP      NZ,Renderer3D_Mesh_Fail
        LD      HL,(Renderer3D_Mesh_PX)         ; P + off
        LD      DE,(Renderer3D_Mesh_BdOffX)
        ADD     HL,DE
        PUSH    HL
        LD      HL,(Renderer3D_Mesh_PY)
        LD      DE,(Renderer3D_Mesh_BdOffY)
        ADD     HL,DE
        EX      DE,HL
        POP     HL
        CALL    Renderer3D_Mesh_BdTapAdd
        JP      NZ,Renderer3D_Mesh_Fail
        LD      HL,(Renderer3D_Mesh_BdSum)      ; / 3, as sum * (1/4 + 1/16 + 1/64 + 1/256)
        LD      D,H
        LD      E,L
        LD      HL,0
        LD      B,4
Renderer3D_Mesh_BdDiv:
        SRL     D
        RR      E
        SRL     D
        RR      E
        ADD     HL,DE
        DJNZ    Renderer3D_Mesh_BdDiv
        XOR     A
        JP      Renderer3D_Mesh_BdHave

; HL = signed column step (Q6 posts) -> HL = step * 0.3125 (step / 4 + step / 16).
Renderer3D_Mesh_BdOffset:
        SRA     H
        RR      L
        SRA     H
        RR      L
        LD      D,H
        LD      E,L
        SRA     D
        RR      E
        SRA     D
        RR      E
        ADD     HL,DE
        RET

; HL = X, DE = Y -> adds the height there to Renderer3D_Mesh_BdSum. A = 0, or A = 1 on an error.
Renderer3D_Mesh_BdTapAdd:
        CALL    Renderer3D_Mesh_BdHeight
        OR      A
        RET     NZ
        LD      DE,(Renderer3D_Mesh_BdSum)
        ADD     HL,DE
        LD      (Renderer3D_Mesh_BdSum),HL
        XOR     A
        RET

; ============================================================
; Mesh private state
; ============================================================

Renderer3D_Mesh_Pointer:
        DW      0

; Rows pass 2 draws (all of them, or the fine rows only when there is no backdrop).
Renderer3D_Mesh_Rows:
        DEFB    MESH_ROWS_ALL

; 1 = the Pi supplied the fine rows this frame (stage 2): pass 1 starts at the backdrop rows and
; Renderer3D_Mesh_Smooth leaves the fine rows alone.
Renderer3D_Mesh_PiRows:
        DEFB    0
; 1 while pass 1 is on the backdrop rows.
Renderer3D_Mesh_Backdrop:
        DEFB    0
; The depth of the current row for the projection (Q6 samples).
Renderer3D_Mesh_ProjDepth:
        DW      0

        IF MESH_SMOOTH
Renderer3D_Mesh_SmMode: DEFB    0               ; 1 = smooth the light (fine rows), 0 = the band (backdrop rows)
Renderer3D_Mesh_SmSum:  DEFB    0
Renderer3D_Mesh_SmT:    DEFS    MESH_COLUMNS + 2,0
        ENDIF
; The light level of the current backdrop row, from the table below (by row, nearest first):
; 2 = flat light, no fade; 5 = fade FADE_NEAR, 6 = fade FADE_FAR towards the haze colour.
Renderer3D_Mesh_BdLight:
        DEFB    2
Renderer3D_Mesh_BdTap:
        DEFB    0
Renderer3D_Mesh_BdOffX:
        DW      0
Renderer3D_Mesh_BdOffY:
        DW      0
Renderer3D_Mesh_BdSum:
        DW      0
; Backdrop rows that take three taps across the column (1) or one (0), nearest first. The column spacing is
; row depth / 4, so rows nearer than about 3 km (under one 800 m post) gain nothing. Each tapped point costs
; two more window interpolations (about 500 instructions each): only the two farthest rows by default.
Renderer3D_Mesh_BdTaps:
        DEFB    0,0,0,0,0,0,0,0,1,1
        ASSERT $ - Renderer3D_Mesh_BdTaps == MESH_BD_ROWS, "one tap flag per backdrop row"
Renderer3D_Mesh_BdLights:
        DEFB    2,2,2,2,5,5,5,6,6,6
        ASSERT $ - Renderer3D_Mesh_BdLights == MESH_BD_ROWS, "one light level per backdrop row"

; Four words, in this order: Renderer3D_Mesh_AddVector adds the
; last two to the first two. Current grid point (Q6 terrain
; coordinates) and the column step of the current row.
Renderer3D_Mesh_PX:
        DW      0
Renderer3D_Mesh_PY:
        DW      0
Renderer3D_Mesh_ColDX:
        DW      0
Renderer3D_Mesh_ColDY:
        DW      0

Renderer3D_Mesh_CamX:
        DW      0
Renderer3D_Mesh_CamY:
        DW      0

Renderer3D_Mesh_Sin:
        DEFB    0
Renderer3D_Mesh_Cos:
        DEFB    0

Renderer3D_Mesh_DSin:
        DW      0
Renderer3D_Mesh_DCos:
        DW      0

; Depth of the row being sampled (Q6), and the next table entry.
Renderer3D_Mesh_Depth:
        DW      0

Renderer3D_Mesh_DepthPtr:
        DW      0

Renderer3D_Mesh_RowCount:
        DEFB    0
Renderer3D_Mesh_ColumnCount:
        DEFB    0

; Drawing state.
Renderer3D_Mesh_NextRow:
        DW      0
Renderer3D_Mesh_RowPtr:
        DW      0
Renderer3D_Mesh_SegCount:
        DEFB    0
Renderer3D_Mesh_SegY:
        DW      0
Renderer3D_Mesh_SegK:
        DW      0

; Shade (0..255, see the top of the file) of the grid point being sampled, and the
; interpolated shade along a row segment (8.8, integer part in the
; high byte) with its step per pixel.
Renderer3D_Mesh_Shade:
        DEFB    0
; Water class of the point being sampled (0 land, 1 lake, 2 river, 3 sea) and
; the nearest sample used to find it in the interpolated rows.
Renderer3D_Mesh_Class:
        DEFB    0
; Light level (0..4) of the point being sampled; along a row segment the light is
; interpolated as level * 32 + 16 (8.8, integer part in the high byte) with its step.
Renderer3D_Mesh_Light:
        DEFB    0
Renderer3D_Mesh_LightAcc:
        DW      0
Renderer3D_Mesh_LightK:
        DW      0
; Slope baseline of the current row: shift (0, 1, 2) and step (1, 2, 4 samples), and
; the east height while the north one is read.
Renderer3D_Mesh_LightLod:
        DEFB    0
Renderer3D_Mesh_LightStep:
        DEFB    1
Renderer3D_Mesh_SlopeE:
        DW      0
Renderer3D_Mesh_NearX:
        DEFB    0
Renderer3D_Mesh_NearY:
        DEFB    0

; Land shade by height / 64 (index 0..255, 6.4 m steps). The values are the middle
; of 28 bands (ramp entries 4..31), narrow in the lowlands and about 100 m wide on
; the high tops, so the colour steps follow the ground rather than a fixed height.
Renderer3D_Mesh_LandShade:
        DEFB    36,44,52,60,60,68,68,76,76,84,84,84,92,92,92,92   ; 0..102 m
        DEFB    100,100,100,100,108,108,108,116,116,116,116,116,124,124,124,124   ; 102..204 m
        DEFB    124,132,132,132,132,132,132,140,140,140,140,140,140,140,140,148   ; 204..307 m
        DEFB    148,148,148,148,148,148,148,156,156,156,156,156,156,156,164,164   ; 307..409 m
        DEFB    164,164,164,164,164,164,164,164,172,172,172,172,172,172,172,172   ; 409..511 m
        DEFB    172,180,180,180,180,180,180,180,180,180,180,180,188,188,188,188   ; 512..614 m
        DEFB    188,188,188,188,188,188,188,196,196,196,196,196,196,196,196,196   ; 614..716 m
        DEFB    196,196,196,196,204,204,204,204,204,204,204,204,204,204,204,204   ; 716..819 m
        DEFB    204,204,212,212,212,212,212,212,212,212,212,212,212,212,212,212   ; 819..921 m
        DEFB    212,220,220,220,220,220,220,220,220,220,220,220,220,220,220,220   ; 921..1023 m
        DEFB    220,228,228,228,228,228,228,228,228,228,228,228,228,228,228,228   ; 1024..1126 m
        DEFB    228,236,236,236,236,236,236,236,236,236,236,236,236,236,236,236   ; 1126..1228 m
        DEFB    244,244,244,244,244,244,244,244,244,244,244,244,244,244,244,244   ; 1228..1331 m
        DEFB    252,252,252,252,252,252,252,252,252,252,252,252,252,252,252,252   ; 1331..1433 m
        DEFB    252,252,252,252,252,252,252,252,252,252,252,252,252,252,252,252   ; 1433..1535 m
        DEFB    252,252,252,252,252,252,252,252,252,252,252,252,252,252,252,252   ; 1536..1638 m
        ASSERT $ - Renderer3D_Mesh_LandShade == 256, "land shade table must hold 256 bytes"
Renderer3D_Mesh_ShadeAcc:
        DW      0
Renderer3D_Mesh_ShadeK:
        DW      0


        IF MESH_DITHER
; Dither offsets (0..7) by (X + Y) AND 3, an ordered pattern.
Renderer3D_Mesh_Dither:
        DEFB    1,5,3,7
        ENDIF

; Screen Y and shade of each grid point (two bytes: Y, then shade;
; screen X is 16 * column), stored row by row (MESH_COLUMNS * 2 bytes
; per row, nearest row first).
Renderer3D_Mesh_Points:
        DEFS    MESH_COLUMNS * 2 * MESH_ROWS_ALL,0

; For each of the 64 columns of the bank being drawn, the last visible
; row (the first row already covered, minus one; 255 = none covered).
Renderer3D_Mesh_Top:
        DEFS    64,0

        IF MESH_GRADIENT
; Renderer3D_Mesh_FillGradient work area.
Renderer3D_Mesh_GC0:    DEFB    0               ; the colour at the old top
Renderer3D_Mesh_GB1:    DEFB    0               ; the new band
Renderer3D_Mesh_GL1:    DEFB    0               ; the new level
Renderer3D_Mesh_GBs:    DEFB    0               ; 1 when the old band is below the new (b0 < b1)
Renderer3D_Mesh_GLs:    DEFB    0
Renderer3D_Mesh_GBd:    DEFB    0               ; |b0 - b1|, |l0 - l1| (the level difference is 0 when not blended)
Renderer3D_Mesh_GLd:    DEFB    0
Renderer3D_Mesh_GR:     DEFB    0
Renderer3D_Mesh_GLeft:  DEFB    0               ; runs left
Renderer3D_Mesh_GLen16: DW      0               ; rows / k (x 256), the cumulative run boundary, and the last one
Renderer3D_Mesh_GAcc:   DW      0
Renderer3D_Mesh_GPrev:  DEFB    0
Renderer3D_Mesh_GCur:   DEFB    0               ; rows of the run being drawn
Renderer3D_Mesh_GRem:   DEFB    0               ; rows left
Renderer3D_Mesh_GRow:   DEFB    0               ; the next run's first row
Renderer3D_Mesh_GRow0:  DEFB    0               ; the curtain's first row
Renderer3D_Mesh_GVB:    DW      0               ; the band / level (8.8) at the next run's centre, and the step per run
Renderer3D_Mesh_GSB:    DW      0
Renderer3D_Mesh_GVL:    DW      0
Renderer3D_Mesh_GSL:    DW      0
        ENDIF

; The bank (0..4) pass 2 is drawing.
Renderer3D_Mesh_Bank:
        DEFB    0

; The Layer 2 bank mapped into slots 0 and 1 by PlotPixel ($FF = none).
Renderer3D_CurrentBank:
        DEFB    $FF

Renderer3D_Test_CameraHeight:
        DW      0

Renderer3D_ScreenY_Above:
        DEFB    0

; Full signed 16-bit projected screen Y.
Renderer3D_Project_ScreenY16:
        DW      0

        INCLUDE "system/pad_topc.asm"

        IF MESH_GRADIENT
; The colour (level * 32 + band) at the current top of each column of the bank, recorded on every
; fill; valid wherever Renderer3D_Mesh_Top is not 255. Page-aligned: the address is TopC high, column.
Renderer3D_Mesh_TopC_Pad:
        ALIGN   256
Renderer3D_Mesh_TopC:
        DEFS    64,0
        DISPLAY "Alignment padding before TopC (bytes): ", Renderer3D_Mesh_TopC - Renderer3D_Mesh_TopC_Pad

        ENDIF
