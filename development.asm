; ============================================================
; ZX Spectrum Next — development entry point
;
; Tile: Terrain/SD97.t50 (200 x 200 samples, heights in dm).
; Set TERRAIN_FILE_SIZE and Terrain_Filename in terrain_loader.asm
; to change tile.
; NU00 reference heights: (0,0)=1989  (100,100)=2829  (199,199)=1049
;
; Controls: Q forward, A back, Z strafe left, X strafe right,
; O turn left, P turn right (one sample or TURN_STEP angle units
; per redraw; the camera stays inside the tile, X and Y 0..199),
; R raise and F lower the eye height, keys 1..5 set the speed
; (1 fastest, 4 the default, 5 slowest), L steps the lighting phase
; (Dawn, Day, Dusk, Night), T / G load the next / previous tile in
; Terrain/terrain_tiles.asm (a few seconds; the border shows loading).
;
; Memory: code and data live in MMU slots 4 and 5 ($8000-$BFFF).
; Slot 6 ($C000-$DFFF) is the terrain loader's data window
; (TERRAIN_WINDOW) and is remapped during every terrain access, so
; NOTHING may be placed at or above it. The ASSERT at the end of this
; file enforces it.
; ============================================================

; Debug switches (see patch_debug.py): set DEBUG to 0 for a build without the debug keys, text and readout.
DEBUG                   EQU     0
DEBUG_KEYS              EQU     DEBUG           ; L, M, J, K, S
DEBUG_TEXT              EQU     DEBUG           ; every text line except the compass
DEBUG_STATS             EQU     DEBUG           ; the frame-time readout

; The Raspberry Pi bridge (pi_glue.asm, pi_page.asm, pi_bridge.asm, pilink.asm).  Stage 1: the Pi keeps a copy
; of the resident terrain blocks and key D compares its pass 1 with the Z80's (result on the debug text).
        DEFINE  PI_BRIDGE 1                             ; 0 = a build without it (nothing is sent, nothing is included)
        DEFINE  PI_INIT   1                             ; 0 = the bridge is built in but Pi_Init is not called (for tracing a problem)
        DEFINE  PI_COMPARE 0                            ; 1 = key D compares the Pi's rows (use with PI_STAGE2 0)
        DEFINE  PI_STAGE2 1                             ; 1 = the Pi supplies the 26 fine rows of the mesh (stage 2); 0 = the Z80 does them
PI_PAGE_A               EQU     42              ; bridge code page, mapped at slot 1 during a call
PI_PAGE_B               EQU     43              ; the Pi service text, mapped at slot 0 while it is sent

        DEVICE ZXSPECTRUMNEXT
        ORG     $8000
;       NEXTREG $07,3

Development_Start:
        JP      Development_Main

; ------------------------------------------------------------
; Module includes
; ------------------------------------------------------------

        INCLUDE "system/memory_manager.asm"
        INCLUDE "Terrain/terrain_world.asm"

        INCLUDE "Graphics/TerrainRendering/renderer.asm"   ; Layer 2 setup / clear / flip, then the wireframe renderer
        INCLUDE "Graphics/Palette/palette.asm"             ; palette code, palette_data.asm (included inside), lighting code
        INCLUDE "Graphics/TerrainRendering/renderer_sky.asm"
        INCLUDE "Graphics/Fonts/fonts.asm"
        INCLUDE "system/tilemap.asm"
; (the font tables are assembled in bank 5: see TILE_FONT after the glue code)
        IF PI_BRIDGE && DEBUG_TEXT
        INCLUDE "pi/pi_text.asm"                          ; Pi_DrawStatus: the Pi comparison result line (about 75 bytes)
        ENDIF

; ------------------------------------------------------------
; Shared storage: the loader's row buffers are only used while the
; tile loads, before the first frame, so they live in the mesh buffers
; (Renderer3D_Mesh_Points, then Renderer3D_Mesh_Top, which follows it).
; ------------------------------------------------------------

Terrain_EncodedRowBuffer EQU Renderer3D_Mesh_Points
Terrain_UnpackBuffer     EQU Renderer3D_Mesh_Points + TERRAIN_ENCODED_BUFFER_SIZE

        ASSERT Renderer3D_Mesh_Top == Renderer3D_Mesh_Points + MESH_COLUMNS * 2 * MESH_ROWS_ALL, "Mesh_Top must follow Mesh_Points"
        ASSERT MESH_COLUMNS * 2 * MESH_ROWS_ALL + 64 >= TERRAIN_ENCODED_BUFFER_SIZE + TERRAIN_UNPACK_BUFFER_SIZE, "Mesh buffers too small to hold the loader's row buffers"


; ------------------------------------------------------------
; Main
; ------------------------------------------------------------
; Allocation failure injection disabled in development build
Terrain_TestAllocFailAfter:
        DEFB    0

Development_Main:
        CALL    MMU_Reset
        CALL    Irq_Install                     ; our own IM 2 frame interrupt; Irq_Frames counts frames
        CALL    Game_Check
        JP      NZ,Development_Game_Failure

        CALL    ENG_INIT                        ; astronomy engine: its data page is mapped only during the call
        OR      A
        JP      NZ,Development_Engine_Failure
        CALL    MMU_GetDepth                    ; the engine must leave no mapping on the restore stack
        OR      A
        JP      NZ,Development_Engine_Failure


        LD      HL,Development_T0               ; start at the anchor eclipse for now
        CALL    Clock_SetTime

        IF PI_BRIDGE && PI_INIT
        CALL    Pi_Init                         ; the Pi mirrors every block the loader reads; no Pi = Z80 only
        ENDIF
        CALL    Terrain_LoadTile
        OR      A
        JP      NZ,Development_Terrain_Failure

; ------------------------------------------------------------
; Terrain is loaded
; ------------------------------------------------------------

Development_Terrain_Ready:

; (the start-up height check was here)
        CALL    Renderer_Init
        OR      A
        JP      NZ,Development_Terrain_Failure

        ; Palettes: the sky bands ($F0-$F9) and the terrain height ramp
        ; for the starting lighting phase (Day).
        CALL    Lighting_Init

        ; Start from a blank screen: clear the back buffer and show it.
        CALL    Renderer_Clear
        CALL    Renderer_Flip

        ; Text: font 0 in white ($FF in the default Layer 2 palette).
        XOR     A
        CALL    Font_Select
        OR      A
        JP      NZ,Development_Terrain_Failure
        LD      A,DEVELOPMENT_TEXT_COLOUR
        CALL    Font_SetColour
        CALL    Tilemap_Init                    ; after Renderer_Init, so the loading border still shows

        ; The distant backdrop window around the starting position.
        LD      A,(Renderer3D_Camera_X)
        LD      B,A
        LD      A,(Renderer3D_Camera_Y)
        LD      C,A
        CALL    Terrain_BackdropUpdate          ; A = 1: no backdrop file (not fatal)

        LD      HL,Development_Rate             ; one game minute per 125 frames
        CALL    Clock_SetRate
        CALL    Development_ReadFrames
        LD      (Development_LastFrames),DE     ; time spent loading does not count
        CALL    Stats_Init
        LD      HL,(T_STATE)
        LD      (Development_LastMinute),HL
        CALL    Palette_SunUpdate               ; first Sun and palette before the first frame

Development_Frame:

        CALL    Stats_FrameStart
        CALL    Palette_LineUpdate              ; wireframe line colour: light, Moon, glare

        ; Camera elevation for the current position. Also kept
        ; for inspection in DeZog.
        CALL    Renderer3D_UpdateCameraHeight
        OR      A
        JP      NZ,Development_Terrain_Failure
        CALL    Development_SmoothGround

        LD      HL,(Renderer3D_Camera_Height)
        LD      (Renderer3D_Test_CameraHeight),HL

        ; No Renderer_Clear here: the sky (rows 0..139), the mesh and the
        ; haze (rows 133..255 of every column) write every pixel of the back
        ; buffer each frame, so a clear would only repeat that work.
        CALL    Renderer3D_DrawSky
        OR      A
        JP      NZ,Development_Terrain_Failure
        CALL    Glue_DrawSky                    ; the Sun disc, before the mesh covers the horizon
        CALL    Cloud_Paint                     ; over the Sun, Moon and stars
        CALL    Stats_FrameSky


        CALL    Renderer3D_DrawMesh
        OR      A
        JP      NZ,Development_Terrain_Failure

        CALL    Stats_FrameMesh
        IF PI_BRIDGE
        IF PI_COMPARE
        CALL    Pi_FrameCheck                   ; key D: the Pi's rows against Renderer3D_Mesh_Points
        ENDIF
        ENDIF
        CALL    Minimap_Frame
        CALL    Game_Frame
        CALL    Development_DrawText

        ; The frame was drawn into the back buffer: show it.
        CALL    Renderer_Flip
        CALL    Tilemap_TextShow                ; the text changes with the picture
        CALL    Stats_FrameEnd


        MeshBorder MESH_MARK_IDLE

Development_Idle:
        HALT
        CALL    Stats_IdleStart                 ; work per idle pass (the wait is not counted)
        CALL    Glue_Twinkle                    ; star shimmer (palette only)
        CALL    Glue_StarStep                   ; the star update job, a few dozen stars per pass
        CALL    Development_ClockStep           ; A = 1 when the game minute changed
        LD      (Development_Redraw),A
        CALL    Glue_SleepStep                  ; keys C V B N: jump the clock forward
        LD      A,(Development_Redraw)
        OR      A
        CALL    NZ,Palette_SunUpdate            ; the Sun and the light: once per game minute
        CALL    Glue_UTurnStep                  ; key U: turn through 180 degrees
        CALL    Glue_TextKey                    ; key H: show or hide the text
        IF PI_BRIDGE && DEBUG_KEYS && PI_COMPARE
        CALL    Pi_KeyStep                      ; key D: compare with the Pi
        ENDIF
        CALL    Stats_KeyStep                   ; keys Y W E S: clock pause, speed, maxima reset
        CALL    Game_Idle                       ; key I: rain
        LD      A,(Renderer3D_Camera_X)
        LD      B,A
        LD      A,(Renderer3D_Camera_Y)
        LD      C,A
        CALL    Terrain_Prefetch                ; read a block ahead of the camera
        IF PI_BRIDGE
        CALL    Pi_Step                         ; one chunk of a waiting block to the Pi
        ENDIF
        CALL    Development_MoveCamera
        CALL    Stats_IdleEnd                   ; keeps every register, A = moved
        LD      B,A
        LD      A,(Development_Redraw)
        OR      B
        LD      HL,Development_Easing
        OR      (HL)                            ; still easing: redraw
        JR      Z,Development_Idle
        JP      Development_Frame

; ------------------------------------------------------------
; Development_SmoothGround: move the ground height under the camera
; half way to the true height on each redraw. Never lower than half
; the eye height above the true ground. Snaps when within 2 dm, or
; when 25.6 m or more out (a jump). Sets Development_Easing while
; more redraws are needed. Uses AF, BC, DE, HL.
; ------------------------------------------------------------
Development_SmoothGround:
        XOR     A
        LD      (Development_Easing),A
        LD      HL,(Renderer3D_Camera_Height)
        LD      DE,(Renderer3D_EyeHeight)
        OR      A
        SBC     HL,DE                           ; HL = true ground
        PUSH    HL
        LD      DE,(Development_Ground)
        OR      A
        SBC     HL,DE                           ; HL = true - eased
        LD      B,H
        LD      C,L                             ; BC = signed difference
        BIT     7,H
        JR      Z,.abs
        XOR     A
        SUB     L
        LD      L,A
        SBC     A,A
        SUB     H
        LD      H,A
.abs:   LD      A,H
        OR      A
        JR      NZ,.snap
        LD      A,L
        CP      3
        JR      C,.snap
        SRA     B
        RR      C
        LD      H,B
        LD      L,C
        ADD     HL,DE
        EX      DE,HL                           ; DE = new eased height
        LD      HL,(Renderer3D_EyeHeight)
        SRL     H
        RR      L
        LD      B,H
        LD      C,L
        POP     HL
        PUSH    HL
        OR      A
        SBC     HL,BC                           ; HL = lowest allowed
        JR      C,.keep
        OR      A
        SBC     HL,DE
        ADD     HL,DE                           ; carry = lowest < eased
        JR      C,.keep
        EX      DE,HL
.keep:  POP     HL
        EX      DE,HL                           ; HL = eased
        LD      A,1
        LD      (Development_Easing),A
        JR      .store
.snap:  POP     HL
.store: LD      (Development_Ground),HL
        LD      DE,(Renderer3D_EyeHeight)
        ADD     HL,DE
        LD      (Renderer3D_Camera_Height),HL
        RET

Development_Ground:
        DEFW    0
Development_Easing:
        DEFB    0

; ------------------------------------------------------------
; Development_DrawText
;
; Draws the text overlay into the back buffer (after the terrain,
; before the flip): the ground height at the player in metres,
; Renderer3D_Camera_Height minus Renderer3D_EyeHeight (decimetres).
; ------------------------------------------------------------

DEVELOPMENT_TEXT_COLOUR EQU $FF
COMPASS_NORTH_COLOUR    EQU $E0                 ; red in the default palette

Development_DrawText:

        CALL    Tilemap_TextBegin               ; also when hidden, so key H empties the tilemap
        LD      A,(Glue_TextOff)
        OR      A
        RET     NZ                              ; key H: text hidden

        CALL    Development_DrawCompass
        CALL    Development_DrawClock           ; time and date
        IF DEBUG_STATS
        CALL    Stats_Draw                      ; clock rate and frame times
        ENDIF
        IF DEBUG_TEXT
        CALL    Development_DrawSun
        CALL    Development_DrawMoon
        ENDIF

        LD      A,DEVELOPMENT_TEXT_COLOUR
        CALL    Font_SetColour

        LD      HL,4
        LD      C,24
        CALL    Font_SetPosition

        LD      HL,Development_Text_Height
        CALL    Font_PrintString

        LD      HL,(Renderer3D_Camera_Height)
        LD      DE,(Renderer3D_EyeHeight)
        OR      A
        SBC     HL,DE
        CALL    Font_PrintTenths

        LD      HL,Development_Text_Metres
        CALL    Font_PrintString

        ; Fourth line: the place last jumped to with T / G.
        LD      HL,4
        LD      C,54
        CALL    Font_SetPosition
        LD      HL,Development_Text_Place
        CALL    Font_PrintString
        LD      A,(Development_TileIndex)
        INC     A
        JR      Z,Development_Text_NoPlace      ; $FF: no jump yet, leave the name blank
        DEC     A
        CALL    Development_TilePtr             ; the name is the start of the entry
        CALL    Font_PrintString
Development_Text_NoPlace:

        IF DEBUG_TEXT
        LD      HL,104
        LD      C,144
        CALL    Font_SetPosition
        LD      HL,Weather_Text
        CALL    Font_PrintString

        ; Second line: the lighting phase name (6 bytes per name).
        LD      HL,4
        LD      C,34
        CALL    Font_SetPosition
        LD      HL,Development_Text_Light
        CALL    Font_PrintString
        LD      A,(Lighting_Phase)
        LD      E,A
        ADD     A,A
        ADD     A,E
        ADD     A,A                             ; phase * 6
        LD      E,A
        LD      D,0
        LD      HL,Development_Text_Phases
        ADD     HL,DE
        CALL    Font_PrintString

        ; Third line: the loaded tile.
        LD      HL,4
        LD      C,44
        CALL    Font_SetPosition
        LD      HL,Development_Text_Tile
        CALL    Font_PrintString
        LD      A,(Renderer3D_Camera_X)
        LD      B,A
        LD      A,(Renderer3D_Camera_Y)
        LD      C,A
        CALL    Terrain_GridRef                 ; HL = "SD 960 788"
        CALL    Font_PrintString

        IF PI_BRIDGE
        CALL    Pi_DrawStatus                   ; the Pi comparison result (row 144)
        ENDIF

        ; Fifth line (stage 2 check): the distant backdrop height under the camera, m.
        LD      HL,4
        LD      C,64
        CALL    Font_SetPosition
        LD      HL,Development_Text_Back
        CALL    Font_PrintString
        LD      A,(Renderer3D_Camera_XFrac)
        LD      D,A
        LD      A,(Renderer3D_Camera_YFrac)
        LD      E,A
        LD      A,(Renderer3D_Camera_X)
        LD      B,A
        LD      A,(Renderer3D_Camera_Y)
        LD      C,A
        CALL    Terrain_BackdropLocate          ; B, C = local post, D, E = fractions
        OR      A
        JR      NZ,Development_DrawText_NoBack
        CALL    Terrain_BackdropInterp          ; HL = height in dm
        OR      A
        JR      NZ,Development_DrawText_NoBack
        CALL    Font_PrintTenths
        LD      HL,Development_Text_Metres
        JP      Font_PrintString
Development_DrawText_NoBack:
        LD      HL,Development_Text_None
        JP      Font_PrintString
        ELSE
        RET
        ENDIF

; ------------------------------------------------------------
; Development_DrawCompass
;
; A compass tape along the top of the screen: each of the eight
; points (N, NE, E ... NW) is drawn at the screen X where that
; direction actually appears, using the renderer's projection
; (X = 160 + 64 x tan(angle from the view centre); 64 = 16 x
; 2^MESH_COLUMN_SHIFT), so a letter sits over its direction in the
; landscape. N is red. Below the centre is the heading in degrees
; (0..359, 0 = north, clockwise).
; ------------------------------------------------------------

        ASSERT MESH_COLUMN_SHIFT == 3 && MESH_COLUMN_SPACING == 16, "Development_Compass_Offsets assumes MESH_COLUMN_SHIFT 3 and 16 pixel columns"

Development_DrawCompass:

        XOR     A
        LD      (Development_Compass_Index),A

Development_Compass_Label:

        ; dx = the point's bearing (index x 32) minus the camera angle,
        ; as a signed 8-bit number of angle units.
        LD      A,(Development_Compass_Index)
        ADD     A,A
        ADD     A,A
        ADD     A,A
        ADD     A,A
        ADD     A,A                             ; index x 32
        LD      B,A
        LD      A,(Renderer3D_Camera_Angle)
        LD      C,A
        LD      A,B
        SUB     C
        LD      C,A                             ; C = dx (sign in bit 7)
        BIT     7,A
        JR      Z,Development_Compass_Abs
        NEG
Development_Compass_Abs:
        CP      37
        JP      NC,Development_Compass_Next     ; outside the view

        LD      E,A
        LD      D,0
        LD      HL,Development_Compass_Offsets
        ADD     HL,DE
        LD      L,(HL)
        LD      H,0                             ; HL = distance from the centre
        BIT     7,C
        JR      NZ,Development_Compass_Left
        LD      DE,128
        ADD     HL,DE                           ; centre + distance
        JR      Development_Compass_HaveX
Development_Compass_Left:
        EX      DE,HL                           ; DE = distance
        LD      HL,128
        OR      A
        SBC     HL,DE                           ; centre - distance
Development_Compass_HaveX:
        ; HL = centre X of the label. X = centre - half the label width
        ; (4 for N E S W, 8 for NE etc.); a label that ends up off the screen
        ; is dropped by the font module.
        LD      A,(Development_Compass_Index)
        AND     1
        ADD     A,A
        ADD     A,A
        ADD     A,4
        LD      E,A
        LD      D,0
        OR      A
        SBC     HL,DE
        LD      C,4
        CALL    Font_SetPosition

        LD      A,(Development_Compass_Index)
        OR      A
        LD      A,DEVELOPMENT_TEXT_COLOUR
        JR      NZ,Development_Compass_Colour
        LD      A,COMPASS_NORTH_COLOUR
Development_Compass_Colour:
        CALL    Font_SetColour

        LD      A,(Development_Compass_Index)
        LD      E,A
        ADD     A,A
        ADD     A,E                             ; index x 3
        LD      E,A
        LD      D,0
        LD      HL,Development_Compass_Names
        ADD     HL,DE
        CALL    Font_PrintString

Development_Compass_Next:

        LD      A,(Development_Compass_Index)
        INC     A
        LD      (Development_Compass_Index),A
        CP      8
        JP      NZ,Development_Compass_Label

        ; Heading in degrees = angle x 45 / 32, centred under the tape.
        LD      A,DEVELOPMENT_TEXT_COLOUR
        CALL    Font_SetColour
        LD      A,(Renderer3D_Camera_Angle)
        LD      L,A
        LD      H,0
        LD      D,H
        LD      E,L                             ; DE = angle
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL                           ; 8 x angle
        ADD     HL,DE                           ; 9 x angle
        LD      D,H
        LD      E,L
        ADD     HL,HL
        ADD     HL,HL                           ; 36 x angle
        ADD     HL,DE                           ; 45 x angle
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L                               ; HL = degrees

        LD      A,H
        OR      A
        JR      NZ,Development_Compass_Three
        LD      A,L
        CP      100
        JR      NC,Development_Compass_Three
        CP      10
        JR      NC,Development_Compass_Two
        LD      A,124                           ; one digit: 128 - 4
        JR      Development_Compass_Degrees
Development_Compass_Two:
        LD      A,120
        JR      Development_Compass_Degrees
Development_Compass_Three:
        LD      A,116
Development_Compass_Degrees:
        PUSH    HL                              ; the degrees
        LD      L,A
        LD      H,0
        LD      C,13
        CALL    Font_SetPosition
        POP     HL
        JP      Font_PrintNumber

; The mini map (system/minimap.asm) is in page 44.
Minimap_Frame:
        CALL    Palette_MapData
        RET     NZ
        CALL    Minimap_Update
        JP      MMU_RestorePage

; The game page (system/game.asm), mapped at slot 1 during a call.
Game_Map:
        LD      A,1
        LD      B,PAGE_GAME
        JP      MMU_MapPage

Game_Check:                             ; out: Z if the game page answers
        CALL    Game_Map
        RET     NZ
        CALL    Game_Signature
        PUSH    AF
        CALL    MMU_RestorePage
        POP     AF
        CP      GAME_SIGNATURE
        RET

Game_Frame:
        CALL    Game_Map
        RET     NZ
        CALL    Game_Update
        JP      MMU_RestorePage

Game_Idle:
        CALL    Game_Map
        RET     NZ
        CALL    Game_Keys
        CALL    MMU_RestorePage
        JP      Cloud_Relight

Weather_Text:   DEFS    28,0                    ; filled by Weather_Report (system/game.asm)
Cloud_On:       DEFB    0               ; 1 = overcast (system/game.asm)

; Lying snow. Glue_BlendBlock passes every colour through here: D = RRRGGGBB, E = blue 0..7.
; Land ramps from Snow_From upwards turn to snow; the shade comes from the brighter of red and
; green, so light, time of day and cloud still show. Water (ramps 0..3) and sky are left alone.
Snow_Apply:
        PUSH    HL
        LD      HL,Snow_Index
        LD      A,(HL)                          ; the palette entry being written
        INC     (HL)
        CP      3                               ; keep the two spume colours as they are blended
        JR      NZ,.not3
        LD      (Foam_Blue),DE
.not3:  CP      35
        JR      NZ,.not35
        LD      (Foam_White),DE
.not35:
        CP      PALETTE_TERRAIN_ENTRY_COUNT     ; the terrain block starts at entry 0
        JR      C,.ramp                         ; its ramp is the low 5 bits
        SUB     MESH_LINE_FIRST
        CP      8
        JR      NC,.done                        ; not a contour line either
        ADD     A,A
        ADD     A,A
        ADD     A,2                             ; a line takes its group's ramp 4g + 2
.ramp:  AND     31
        LD      HL,Snow_From
        CP      (HL)
        JR      NC,.full
        CP      SNOW_DUST
        JR      NZ,.done
        LD      A,(HL)
        CP      SNOW_DUST + 1                   ; only the hills have a dusted band
        JR      NZ,.done
        PUSH    BC
        LD      B,D
        LD      C,E                             ; B, C = the bare ground
        CALL    Snow_Colour
        LD      A,E                             ; halfway between the two
        ADD     A,C
        SRL     A
        LD      E,A                             ; blue 0..7
        LD      A,D
        XOR     B
        AND     $DA                             ; drop each field's low bit, then halve
        RRCA
        LD      L,A
        LD      A,D
        AND     B
        ADD     A,L                             ; red and green averaged
        AND     $FC
        LD      D,A
        LD      A,E
        SRL     A
        OR      D
        LD      D,A
        POP     BC
        JR      .done
.full:  CALL    Snow_Colour
.done:  POP     HL
        RET

SNOW_DUST       EQU     16                      ; the ramp under the hill snow line (about 210 to 250 m)

; In: D, E = the ground colour. Out: the snow colour for it. Clobbers AF, HL.
Snow_Colour:
        LD      A,D
        RRCA
        RRCA
        AND     7
        LD      L,A                             ; L = green
        LD      A,D
        RLCA
        RLCA
        RLCA
        AND     7                               ; A = red
        CP      L
        JR      NC,.shade
        LD      A,L
.shade: ADD     A,A
        LD      HL,Snow_Shades
        ADD     HL,A
        LD      D,(HL)
        INC     HL
        LD      E,(HL)
        RET

Foam_Blue:      DEFB    7,$77                   ; blue 0..7, then RRRGGGBB (refreshed by Snow_Apply)
Foam_White:     DEFB    7,$FF
Snow_Shades:    ; RRRGGGBB, blue: from moonless night to full day
        DEFB    $00,1, $49,3, $6E,4, $92,5, $B7,6, $DB,7, $DF,7, $FF,7
Snow_Want:      DEFB    $FF             ; first snowy ramp, set by system/game.asm ($FF = none)
Snow_From:      DEFB    $FF             ; the one the colours on screen were made with
Snow_Index:     DEFB    0

; Sea spume, in place of Renderer3D_Mesh_Segment (B = column in the bank): a broken pale line
; where one row's sea meets the next row's low ground, in front of it or behind it. It lives
; here because the renderer has almost no room before its aligned tables.
; Kinds: 0 other, 1 sea, 2 low ground (under about 20 m), $FF nothing yet.
FOAM_TOP        EQU     3                       ; terrain ramp 3, light 0
FOAM_LOW        EQU     35                      ; terrain ramp 3, light 1

Foam_Reset:                                     ; a new bank of columns. Clobbers HL.
        LD      HL,$FFFF
        LD      (Foam_Prev),HL
        LD      (Foam_Prev + 2),HL
        RET

Foam_Hidden:                                    ; this row's segment is out of sight
        LD      A,B
        SWAPNIB
        AND     3
        LD      HL,Foam_Prev
        ADD     HL,A
        LD      (HL),0
        RET

Foam_Segment:
        LD      A,(Renderer3D_Mesh_ShadeAcc + 1)        ; the shade at the start
        LD      E,1
        CP      8
        JR      C,.kind                         ; sea
        LD      E,0
        CP      32
        JR      C,.kind                         ; lake or river
        CP      56
        JR      NC,.kind                        ; higher ground
        LD      E,2
.kind:  LD      A,B
        SWAPNIB
        AND     3                               ; which of the bank's four segments
        LD      HL,Foam_Prev
        ADD     HL,A
        LD      A,(HL)
        LD      (HL),E
        ADD     A,E
        CP      3                               ; only sea (1) with low ground (2)
        JP      NZ,Renderer3D_Mesh_Segment
        PUSH    DE                              ; E = this row's kind
        PUSH    BC                              ; B = first column
        LD      HL,Renderer3D_Mesh_Top
        LD      A,B
        ADD     HL,A
        LD      DE,Foam_Old
        LD      BC,16
        LDIR                                    ; the tops before this row is drawn
        POP     BC
        PUSH    BC
        CALL    Renderer3D_Mesh_Segment
        POP     HL                              ; H = first column
        POP     DE
        PUSH    BC                              ; B has moved on 16
        LD      B,H
        DEC     E                               ; 0 = sea in front of us now, 1 = land now
        LD      HL,Foam_Old
.column:
        PUSH    HL
        LD      HL,Renderer3D_Mesh_Top
        LD      A,B
        ADD     HL,A
        LD      A,(HL)
        POP     HL
        CP      (HL)
        JR      NC,.next                        ; nothing drawn in this column
        LD      A,(HL)
        ADD     A,E
        ADD     A,E
        DEC     A                               ; the upper of the two sea rows at the join
        LD      C,A
        PUSH    HL
        LD      H,B
        LD      L,C
        LD      (HL),FOAM_TOP
        INC     L
        LD      (HL),FOAM_LOW
        POP     HL
.next:  INC     HL
        INC     B
        LD      A,B
        AND     15
        JR      NZ,.column
        POP     BC
        RET

Foam_Prev:      DEFS    4,$FF
Foam_Old:       DEFS    16,0

; Cloud dims the land: Glue_BlendBlock mixes each colour channel (0..7) through Cloud_Mix.
Cloud_Mix:                              ; as Glue_Mix, then looked up in the row for the cloud level
        CALL    Glue_Mix
        PUSH    HL
        LD      HL,(Dim_Row)
        ADD     HL,A
        LD      A,(HL)
        POP     HL
        RET

; When the cloud level has changed: pick the row and write the land colours again.
; Not for the game page to call: the palette routines map slot 1.
Cloud_Relight:
        LD      A,(Snow_Want)
        LD      HL,Snow_From
        CP      (HL)
        LD      (HL),A
        LD      A,(Cloud_On)
        LD      HL,Dim_Level
        JR      NZ,.relight                     ; the snow line moved (the LDs keep the flags)
        CP      (HL)
        RET     Z
.relight:
        LD      (HL),A
        OR      A
        JR      Z,.row
        SUB     2                       ; levels 3, 4, 5 = rows 1, 2, 3
.row:   ADD     A,A
        ADD     A,A
        ADD     A,A
        LD      HL,Dim_Rows
        ADD     HL,A
        LD      (Dim_Row),HL
        LD      A,$FF
        LD      (Glue_LightKey),A
        LD      (Glue_LineKey),A
        CALL    Palette_SunUpdate
        JP      Palette_LineUpdate

Dim_Level:      DEFB    0
Dim_Row:        DEFW    Dim_Rows
Development_Game_Failure:
        LD      A,5                             ; cyan border = no game page
        OUT     ($FE),A
        JR      Development_Failed

Development_Terrain_Failure:
        LD      A,2
        OUT     ($FE),A

Development_Failed:
        HALT
        JR      Development_Failed

Development_Engine_Failure:
        LD      A,3                             ; magenta border = the engine did not start
        OUT     ($FE),A
        JR      Development_Failed


; ------------------------------------------------------------
; Development_MoveCamera
;
; Reads the keyboard. Movement is relative to the camera angle
; (sin and cos are Q6, 64 = 1.0, so a step is one sample):
;   Q = forward (sin, cos)       A = back   (-sin, -cos)
;   Z = strafe left (-cos, sin)  X = strafe right (cos, -sin)
;   O = turn left  (angle - TURN_STEP)
;   P = turn right (angle + TURN_STEP)
;   R = eye height up, F = eye height down (EYE_STEP dm per redraw,
;       limited to EYE_MIN..EYE_MAX)
;   1..5 = speed: movement per redraw is 1 / 2^(key - 1) sample
; A move that would leave the tile (X or Y outside 0..199) is
; ignored on that axis, so the camera slides along the edge.
;
; Output:
;   A = 1 camera moved or turned
;   A = 0 nothing changed
;
; Uses AF, BC, DE, HL, IX. Keys read as 0 when pressed.
; ------------------------------------------------------------

TURN_STEP               EQU 16           ; angle units per redraw (256 = full turn)

; Distance per redraw is 1 sample / 2^shift: 3 = 1/8 sample (about 6 m
; at 50 m spacing). 0 = a full sample. CAMERA_SPEED_SHIFT is the shift at
; start-up; keys 1..5 change it while running (Development_SpeedShift).
CAMERA_SPEED_SHIFT      EQU 3

; Eye height keys (decimetres): step per redraw and the limits.
EYE_STEP                EQU 5
EYE_MIN                 EQU 10
EYE_MAX                 EQU 2000

        ASSERT CAMERA_SPEED_SHIFT >= 0 && CAMERA_SPEED_SHIFT <= 7, "CAMERA_SPEED_SHIFT must be 0..7"

Development_MoveCamera:

        XOR     A
        LD      (Development_Moved),A

        LD      A,(Renderer3D_Camera_Angle)
        CALL    Renderer3D_Cos
        LD      (Development_Cos),A

        LD      A,(Renderer3D_Camera_Angle)
        CALL    Renderer3D_Sin
        LD      (Development_Sin),A

        ; Q (half-row $FBFE, bit 0): forward
        LD      BC,$FBFE
        IN      A,(C)
        BIT     0,A
        JR      NZ,Development_Move_NoQ

        LD      A,(Development_Sin)
        LD      B,A
        LD      A,(Development_Cos)
        LD      C,A
        CALL    Development_StepCamera

Development_Move_NoQ:

        ; A (half-row $FDFE, bit 0): back
        LD      BC,$FDFE
        IN      A,(C)
        BIT     0,A
        JR      NZ,Development_Move_NoA

        LD      A,(Development_Sin)
        NEG
        LD      B,A
        LD      A,(Development_Cos)
        NEG
        LD      C,A
        CALL    Development_StepCamera

Development_Move_NoA:

        ; Z (half-row $FEFE, bit 1): strafe left
        LD      BC,$FEFE
        IN      A,(C)
        BIT     1,A
        JR      NZ,Development_Move_NoZ

        LD      A,(Development_Cos)
        NEG
        LD      B,A
        LD      A,(Development_Sin)
        LD      C,A
        CALL    Development_StepCamera

Development_Move_NoZ:

        ; X (half-row $FEFE, bit 2): strafe right
        LD      BC,$FEFE
        IN      A,(C)
        BIT     2,A
        JR      NZ,Development_Move_NoX

        LD      A,(Development_Cos)
        LD      B,A
        LD      A,(Development_Sin)
        NEG
        LD      C,A
        CALL    Development_StepCamera

Development_Move_NoX:

        ; O and P share half-row $DFFE: O = bit 1, P = bit 0
        LD      BC,$DFFE
        IN      A,(C)
        LD      D,A

        BIT     1,D
        JR      NZ,Development_Move_NoO

        LD      A,(Renderer3D_Camera_Angle)
        SUB     TURN_STEP
        LD      (Renderer3D_Camera_Angle),A
        LD      A,1
        LD      (Development_Moved),A

Development_Move_NoO:

        BIT     0,D
        JR      NZ,Development_Move_NoP

        LD      A,(Renderer3D_Camera_Angle)
        ADD     A,TURN_STEP
        LD      (Renderer3D_Camera_Angle),A
        LD      A,1
        LD      (Development_Moved),A

Development_Move_NoP:

        ; R (half-row $FBFE, bit 3): eye height up
        LD      BC,$FBFE
        IN      A,(C)
        BIT     3,A
        JR      NZ,Development_Move_NoR

        LD      HL,(Renderer3D_EyeHeight)
        LD      DE,EYE_STEP
        ADD     HL,DE
        LD      DE,EYE_MAX + 1
        PUSH    HL
        OR      A
        SBC     HL,DE
        POP     HL                              ; flags survive: carry = within limit
        JR      NC,Development_Move_NoR
        LD      (Renderer3D_EyeHeight),HL
        LD      A,1
        LD      (Development_Moved),A

Development_Move_NoR:

        ; F (half-row $FDFE, bit 3): eye height down
        LD      BC,$FDFE
        IN      A,(C)
        BIT     3,A
        JR      NZ,Development_Move_NoF

        LD      HL,(Renderer3D_EyeHeight)
        LD      DE,EYE_STEP
        OR      A
        SBC     HL,DE
        LD      DE,EYE_MIN
        PUSH    HL
        OR      A
        SBC     HL,DE
        POP     HL                              ; carry = below the limit
        JR      C,Development_Move_NoF
        LD      (Renderer3D_EyeHeight),HL
        LD      A,1
        LD      (Development_Moved),A

Development_Move_NoF:

        ; Keys 1..5 (half-row $F7FE, bits 0..4): speed shift 0..4.
        ; Selecting rather than stepping, so holding a key is harmless.
        LD      BC,$F7FE
        IN      A,(C)
        LD      B,0                             ; B = candidate shift
        LD      D,5

Development_Move_SpeedLoop:

        RRA
        JR      NC,Development_Move_SpeedFound  ; bit was 0: pressed
        INC     B
        DEC     D
        JR      NZ,Development_Move_SpeedLoop
        JR      Development_Move_SpeedDone

Development_Move_SpeedFound:

        LD      A,B
        LD      (Development_SpeedShift),A

Development_Move_SpeedDone:

        IF DEBUG_KEYS
        ; L (half-row $BFFE, bit 1): next lighting phase, once per press.
        ; The palettes change at once; the redraw updates the text.
        LD      BC,$BFFE
        IN      A,(C)
        BIT     1,A
        JR      NZ,Development_Move_LUp

        LD      A,(Development_LDown)
        OR      A
        JR      NZ,Development_Move_LDone       ; still held from last time
        INC     A
        LD      (Development_LDown),A
        LD      A,(Lighting_Phase)
        INC     A
        AND     LIGHTING_PHASE_COUNT - 1
        CALL    Lighting_SetPhase
        LD      A,1
        LD      (Development_Moved),A           ; redraw so the text shows the phase
        JR      Development_Move_LDone

Development_Move_LUp:

        XOR     A
        LD      (Development_LDown),A

Development_Move_LDone:
        ENDIF

        ; T (half-row $FBFE, bit 4): next tile, once per press.
        LD      BC,$FBFE
        IN      A,(C)
        BIT     4,A
        JR      NZ,Development_Move_TUp

        LD      A,(Development_TDown)
        OR      A
        JR      NZ,Development_Move_TDone       ; still held from last time
        INC     A
        LD      (Development_TDown),A
        LD      A,(Development_TileIndex)
        INC     A
        CP      TERRAIN_TILE_COUNT
        JR      NZ,Development_Move_TGo
        XOR     A                               ; after the last comes the first
Development_Move_TGo:
        CALL    Development_ChangeTile
        JR      Development_Move_TDone

Development_Move_TUp:

        XOR     A
        LD      (Development_TDown),A

Development_Move_TDone:

        ; G (half-row $FDFE, bit 4): previous tile, once per press.
        LD      BC,$FDFE
        IN      A,(C)
        BIT     4,A
        JR      NZ,Development_Move_GUp

        LD      A,(Development_GDown)
        OR      A
        JR      NZ,Development_Move_GDone
        INC     A
        LD      (Development_GDown),A
        LD      A,(Development_TileIndex)
        DEC     A
        CP      TERRAIN_TILE_COUNT - 1
        JR      C,Development_Move_GGo
        LD      A,TERRAIN_TILE_COUNT - 1        ; from the first, or before any jump: the last
Development_Move_GGo:
        CALL    Development_ChangeTile
        JR      Development_Move_GDone

Development_Move_GUp:

        XOR     A
        LD      (Development_GDown),A

Development_Move_GDone:

        LD      A,(Development_Moved)
        RET


; ------------------------------------------------------------
; Development_TilePtr
; Input:  A = tile index. Output: HL = its four-character name.
; Clobbers DE.
; ------------------------------------------------------------

Development_TilePtr:

        LD      L,A
        LD      H,0
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL                   ; * 8
        LD      D,H
        LD      E,L
        ADD     HL,HL                   ; * 16
        ADD     HL,DE                   ; * 24 = TERRAIN_PLACE_SIZE
        LD      DE,Terrain_Places
        ADD     HL,DE
        ; the table is in the game page: copy this entry down
        PUSH    BC
        PUSH    HL
        CALL    Game_Map
        POP     HL
        JR      NZ,.done                        ; cannot happen once Game_Check has passed
        LD      DE,Development_PlaceBuf
        LD      BC,TERRAIN_PLACE_SIZE
        LDIR
        CALL    MMU_RestorePage
.done:  POP     BC
        LD      HL,Development_PlaceBuf
        RET

Development_PlaceBuf:
        DEFS    TERRAIN_PLACE_SIZE


; ------------------------------------------------------------
; Development_ChangeTile
; Input:  A = index of the tile to load (0..TERRAIN_TILE_COUNT-1)
; Loads it in place of the current tile (a few seconds; the border
; shows the stages). On success the frame is redrawn. If the file is
; missing the old tile stays. Any other failure is fatal.
; ------------------------------------------------------------

Development_ChangeTile:

        LD      (Development_NewTile),A
        MeshBorder MESH_MARK_SAMPLE             ; a red square while the place loads
        LD      A,(Development_NewTile)
        CALL    Development_TilePtr             ; HL = the place's entry
        LD      DE,20
        ADD     HL,DE                           ; skip the name
        LD      E,(HL)
        INC     HL
        LD      D,(HL)
        INC     HL
        PUSH    DE                              ; world X
        LD      E,(HL)
        INC     HL
        LD      D,(HL)                          ; DE = world Y
        POP     HL                              ; HL = world X
        CALL    Terrain_GotoWorld               ; A, B = camera X, C = camera Y
        OR      A
        JR      Z,Development_ChangeTile_Done
        CP      2
        JP      NZ,Development_Terrain_Failure  ; the terrain is gone
        RET                                     ; outside the world file: stay put

Development_ChangeTile_Done:

        LD      A,B
        LD      (Renderer3D_Camera_X),A
        LD      A,C
        LD      (Renderer3D_Camera_Y),A
        XOR     A
        LD      (Renderer3D_Camera_XFrac),A
        LD      (Renderer3D_Camera_YFrac),A
        LD      A,(Development_NewTile)
        LD      (Development_TileIndex),A

        LD      A,1
        LD      (Development_Moved),A           ; redraw the new terrain
        RET


; ------------------------------------------------------------
; Development_StepCamera
;
; Input:  B = signed X step, C = signed Y step (Q6: 64 = 1 sample)
; Effect: adds the step to the 8.8 camera position, per axis.
; Sets Development_Moved if either axis moved.
; Uses AF, B, DE, HL, IX. Preserves C.
; ------------------------------------------------------------

Development_StepCamera:

        LD      IX,Renderer3D_Camera_XFrac
        XOR     A
        LD      (Development_Axis),A            ; 0 = X axis
        LD      A,B
        CALL    Development_StepAxis

        LD      IX,Renderer3D_Camera_YFrac
        LD      A,1
        LD      (Development_Axis),A            ; 1 = Y axis
        LD      A,C

        ; Falls through for the Y axis.

; ------------------------------------------------------------
; Development_StepAxis
;
; Input:  A = signed step (Q6), IX = address of a camera
;         coordinate (fraction byte, then integer byte)
; Effect: coordinate += step * 4 (Q8). The move is ignored if
;         the integer part would leave 0..199 (a move below zero
;         wraps to $FF, which is also rejected).
; Uses AF, DE, HL. Preserves C and IX (clobbers B).
; ------------------------------------------------------------

Development_StepAxis:

        LD      E,A
        ADD     A,A                     ; carry = sign
        SBC     A,A
        LD      D,A                     ; DE = sign-extended step
        EX      DE,HL                   ; HL = step (Q6)
        ADD     HL,HL
        ADD     HL,HL                   ; HL = step (Q8)

        LD      A,(Development_SpeedShift)      ; slow it down: / 2^shift
        OR      A
        JR      Z,Development_StepAxis_Add      ; shift 0: full speed
        LD      B,A
Development_StepAxis_Slow:
        SRA     H
        RR      L
        DJNZ    Development_StepAxis_Slow

Development_StepAxis_Add:

        LD      E,(IX+0)
        LD      D,(IX+1)
        ADD     HL,DE                   ; HL = new coordinate

        LD      A,H
        CP      TERRAIN_SCROLL_MARGIN
        JR      C,Development_StepAxis_Edge
        CP      200 - TERRAIN_SCROLL_MARGIN
        JR      C,Development_StepAxis_Store    ; inside the safe band

Development_StepAxis_Edge:

        ; Near the edge of the square (or past it): slide the terrain window
        ; one block that way and move the camera by -64 / +64 to match.
        ; H = $FF..$F0 means the move went below zero.
        PUSH    BC
        PUSH    IX
        PUSH    HL
        LD      A,H
        CP      201
        JR      NC,Development_StepAxis_Low
        CP      100
        JR      C,Development_StepAxis_Low
        LD      D,1                             ; high side: terrain +1 block
        LD      A,-64
        JR      Development_StepAxis_Go
Development_StepAxis_Low:
        LD      D,$FF                           ; low side: terrain -1 block
        LD      A,64
Development_StepAxis_Go:
        LD      (Development_ScrollAdj),A
        LD      A,(Development_Axis)
        OR      A
        LD      B,D
        LD      C,0
        JR      Z,Development_StepAxis_Call     ; X axis
        LD      B,0
        LD      C,D
Development_StepAxis_Call:
        CALL    Terrain_Scroll                  ; A = 0 slid, 2 refused, 1 fatal
        POP     HL
        POP     IX
        POP     BC
        OR      A
        JR      NZ,Development_StepAxis_NoScroll
        LD      A,(Development_ScrollAdj)
        ADD     A,H
        LD      H,A                             ; camera moves with the terrain
        JR      Development_StepAxis_Store

Development_StepAxis_NoScroll:

        CP      2
        JP      NZ,Development_Terrain_Failure  ; the terrain is gone
        LD      A,H
        CP      200
        RET     NC                              ; the world ends here: ignore

Development_StepAxis_Store:

        LD      (IX+0),L
        LD      (IX+1),H

        LD      A,1
        LD      (Development_Moved),A
        RET

Development_Moved:
        DEFB    0

Development_Axis:
        DEFB    0                       ; axis being stepped: 0 = X, 1 = Y

Development_ScrollAdj:
        DEFB    0                       ; camera adjustment after a slide

Development_SpeedShift:
        DEFB    CAMERA_SPEED_SHIFT

Development_LDown:
        DEFB    0

Development_TDown:
        DEFB    0

Development_GDown:
        DEFB    0

Development_NewTile:
        DEFB    0

Development_TileIndex:
        DEFB    $FF                             ; $FF = no jump yet (T then goes to the first)

Development_TileName:
        DEFB    "SD97",0

Development_Sin:
        DEFB    0

Development_Cos:
        DEFB    0


; (the start-up height check's results were here)
        INCLUDE "system/glue_main.asm"             ; moved out of bank 5 (room for the tilemap)

; ------------------------------------------------------------
; Memory guard: everything must stay below the slot 5 window
; ------------------------------------------------------------

        DISPLAY "Code and data end at: ", /A, $
        DISPLAY "Terrain window at: ", /A, TERRAIN_WINDOW
        DISPLAY "Bytes free below the window: ", /D, TERRAIN_WINDOW - $
        ASSERT $ <= TERRAIN_WINDOW, "Code/data overlaps the terrain window"

; ------------------------------------------------------------
; Astronomy engine (library): code at $6000 (slot 3), data pages ENG_A_PAGE / ENG_B_PAGE,
; variables from $E000. Included last because it moves the assembler's ORG and MMU 6.
; Needs engine_core.asm, engine_state.asm, constants.inc, star_catalogue.inc in this folder.
; ------------------------------------------------------------

        INCLUDE "engine/engine.asm"
        ASSERT ENG_A_PAGE == ENGINE_PAGE_FIRST && ENG_B_PAGE + 3 == PAGE_COLD && PAGE_HIGH == ENGINE_PAGE_LAST && PAGE_HIGH == PAGE_FAR + 1 && PAGE_FAR == PAGE_OVER + 1 && PAGE_OVER == PAGE_CLOUD + 1 && PAGE_CLOUD == PAGE_GAME + 1, "engine or Pi pages differ from the guard in terrain_world.asm"
        ASSERT PI_PAGE_A == ENG_B_PAGE + 1 && PI_PAGE_B == ENG_B_PAGE + 2, "the Pi bridge pages must follow the engine pages"

; The runtime module, slot 3: our own frame interrupt (IM 2) at $7E00..$7FFF and the frame-time readout, clock keys and
; pitch keys at $7A00.., between the engine and the interrupt module (runtime.asm = interrupt.asm + stats.asm).
        INCLUDE "system/runtime.asm"

; Glue code lives at $4000 (slot 2: the ULA screen, which is hidden under Layer 2). $4000-$5BFF is free:
; the system variables start at $5C00 and nothing in the terrain uses this area. The NEX already carries bank 5.
        ORG $4000
        INCLUDE "system/glue.asm"
        ; IF PI_BRIDGE
        ; INCLUDE "pi_glue.asm"                   ; the resident part of the Pi bridge (about 200 bytes)
        ; ENDIF
GLUE_END:
        IF DEBUG_TEXT
TILE_MAP_START          EQU $5578       ; tile map rows 3..18 (40 bytes each), up to $57F7
        ELSE
TILE_MAP_START          EQU $5738       ; tile map rows 27..31, up to $57FF
        ENDIF
TILE_FONT               EQU $5800       ; the font: also the tile definitions (1 bit per pixel)
        ASSERT GLUE_END <= TILE_MAP_START, "Glue code runs into the tile map"
        DISPLAY "Glue code ends at: ", /A, GLUE_END
        DISPLAY "Glue bytes free below the tile map: ", /D, TILE_MAP_START-GLUE_END

        ORG TILE_FONT
        IF FONT_USE_DOCKINGBAY
        INCLUDE "Graphics/Fonts/font_dockingbay.asm"
        ENDIF
        IF FONT_USE_SPACEHIGHWAY
        INCLUDE "Graphics/Fonts/font_spacehighway.asm"
        ENDIF
        ASSERT $ == $5B00, "One 768 byte font must fill $5800-$5AFF"

        IF PI_BRIDGE
        ORG $7958
PI_GLUE_START:
        INCLUDE "pi/pi_glue.asm"
PI_GLUE_END:
        ASSERT PI_GLUE_END <= $7A00, "pi_glue runs into the stats module"
        DISPLAY "Pi glue: ", /A, PI_GLUE_START, " to ", /A, PI_GLUE_END
        ENDIF

; The Pi bridge page (pages 42, 43 = NEX bank 21).  Last, like the engine: it moves ORG and MMU 0 / 1.
        IF PI_BRIDGE
        INCLUDE "pi/pi_page.asm"
        ENDIF

; ------------------------------------------------------------
; Next executable
; ------------------------------------------------------------

; Page 44 (slot 1 = $2000): data that is mapped only while it is read.  It moves ORG and MMU 1.
        MMU 1, PAGE_COLD
        ORG $2000
        INCLUDE "Graphics/Palette/palette_data.asm"
        INCLUDE "system/glue_cold.asm"
        INCLUDE "system/minimap.asm"
        ASSERT $ <= $4000, "page 44 is full"
        DISPLAY "Cold page ends at: ", /A, $

; Page 45 (slot 1 = $2000): game logic.
        MMU 1, PAGE_GAME
        ORG $2000
        INCLUDE "system/game.asm"
        INCLUDE "Terrain/terrain_places.asm"
        ASSERT $ <= $4000, "game page is full"
        DISPLAY "Game page ends at: ", /A, $

; Page 46 (slot 6 = $C000): the cloud tile, mapped only while Cloud_Paint copies it.
        MMU 6, PAGE_CLOUD
        ORG $C000
        INCBIN "Graphics/Clouds/clouds_fair.bin"
        ASSERT $ == $E000, "the cloud tile must be 256 x 32"

; Page 47 (slot 6): the overcast texture tile.
        MMU 6, PAGE_OVER
        ORG $C000
        INCBIN "Graphics/Clouds/clouds_over.bin"
        ASSERT $ == $E000, "the overcast tile must be 256 x 32"

; Page 48 (slot 6): the distant cloud tile.
        MMU 6, PAGE_FAR
        ORG $C000
        INCBIN "Graphics/Clouds/clouds_far.bin"
        ASSERT $ == $E000, "the distant cloud tile must be 256 x 32"

; Page 49 (slot 6): the overhead cloud tile.
        MMU 6, PAGE_HIGH
        ORG $C000
        INCBIN "Graphics/Clouds/clouds_high.bin"
        ASSERT $ == $E000, "the overhead cloud tile must be 256 x 32"

        SAVENEX OPEN "development.nex", Development_Start, $FFFE
        SAVENEX CORE 2, 0, 0
        SAVENEX CFG 0
        SAVENEX AUTO
        SAVENEX CLOSE
