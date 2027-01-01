; ============================================================
; ZX Spectrum Next - Layer 2 palette utility
; File: Graphics/Palette/palette.asm
;
; Palette_LoadBlock
;   A  = first palette index
;   B  = number of entries (1..255)
;   HL = pointer to colour data (2 bytes per entry)
;
; Colour format: byte 1 = RRRGGGBB (blue bits 2..1),
;               byte 2 = blue bit 0 in bit 0.
; Uses the Layer 2 FIRST palette. Preserves NextRegs $40 and $43.
; Returns A=0. Clobbers AF, BC, HL (DE preserved).
; ============================================================

PALETTE_NEXTREG_SELECT EQU $243B
Palette_LoadBlock:
        LD      (Palette_Load_Start),A
        LD      A,B                     ; there is no LD (nn),B
        LD      (Palette_Load_Count),A
        LD      (Palette_Load_Source),HL

        ; A zero count is a valid no-op. Return success without touching
        ; palette hardware or the caller's palette-control register.
        LD      A,(Palette_Load_Count)
        OR      A
        JR      Z,Palette_Load_Empty

        ; Save palette-control register $43.
        LD      BC,PALETTE_NEXTREG_SELECT
        LD      A,$43
        OUT     (C),A
        INC     B
        IN      A,(C)
        LD      (Palette_Load_SavedControl),A

        ; Select first Layer 2 palette, auto-increment enabled.
        LD      A,$10
        OUT     (C),A

        ; Save palette index NextReg $40 before changing it.
        DEC     B
        LD      A,$40
        OUT     (C),A
        INC     B
        IN      A,(C)
        LD      (Palette_Load_SavedIndex),A

        ; Set NextReg $40 to the first palette entry to write.
        DEC     B
        LD      A,$40
        OUT     (C),A
        INC     B
        LD      A,(Palette_Load_Start)
        OUT     (C),A

        ; Stream 9-bit colours through NextReg $44.
        DEC     B
        LD      A,$44
        OUT     (C),A
        INC     B
        LD      HL,(Palette_Load_Source)
Palette_Load_Loop:
        LD      A,(HL)
        INC     HL
        OUT     (C),A
        LD      A,(HL)
        INC     HL
        OUT     (C),A
        LD      A,(Palette_Load_Count)
        DEC     A
        LD      (Palette_Load_Count),A
        JR      NZ,Palette_Load_Loop

        ; Restore the caller's palette index NextReg $40.
        DEC     B
        LD      A,$40
        OUT     (C),A
        INC     B
        LD      A,(Palette_Load_SavedIndex)
        OUT     (C),A

        ; Restore the caller's $43 control setting.
        DEC     B
        LD      A,$43
        OUT     (C),A
        INC     B
        LD      A,(Palette_Load_SavedControl)
        OUT     (C),A
        XOR     A                       ; status: success
        RET

Palette_Load_Empty:
        XOR     A                       ; status: success
        RET

Palette_Load_Start:
        DEFB    0
Palette_Load_Count:
        DEFB    0
Palette_Load_Source:
        DEFW    0
Palette_Load_SavedControl:
        DEFB    0
Palette_Load_SavedIndex:
        DEFB    0

; ============================================================
; The palette data (its own file, so it is easy to change), then the lighting code (was lighting.asm).
; ============================================================
; The palette data is in page 44 (see the end of development.asm).  It is only visible while mapped:
; every reader goes through one of the routines below.
Palette_MapData:                        ; out: A = 0 and Z if mapped
        LD      A,1
        LD      B,PAGE_COLD
        JP      MMU_MapPage

Palette_LineUpdate:                     ; Glue_LineUpdate (sky, haze and line colours) with the data mapped
        CALL    Palette_MapData
        RET     NZ
        CALL    Glue_LineUpdate
        JP      MMU_RestorePage

Palette_SunUpdate:                      ; Glue_SunUpdate (the light on the ground) with the data mapped
        CALL    Palette_MapData
        RET     NZ
        CALL    Glue_SunUpdate
        JP      MMU_RestorePage

; ============================== (was lighting.asm) ==============================
; ============================================================
; ZX Spectrum Next - lighting preset selector (framework)
; File: Graphics/Palette/lighting.asm
;
; Lighting_Init: applies the default DAY preset.
; Lighting_SetPhase: A = phase ID, validates and applies it.
; Lighting_ApplyPalette: reapplies the currently selected phase.
;
; A phase sets two palette blocks: the ten sky bands (PALETTE_SKY_*)
; and the terrain height ramp (PALETTE_TERRAIN_*).
; Presets are keyframes only at this stage. Time-based interpolation
; and celestial calculations are deliberately not implemented yet.
; ============================================================

LIGHTING_PHASE_DAWN     EQU 0
LIGHTING_PHASE_DAY      EQU 1
LIGHTING_PHASE_DUSK     EQU 2
LIGHTING_PHASE_NIGHT    EQU 3
LIGHTING_PHASE_COUNT    EQU 4

Lighting_Phase:
        DEFB    LIGHTING_PHASE_DAY


; Output: A = 0 success.
Lighting_Init:
        LD      A,LIGHTING_PHASE_DAY
        JP      Lighting_SetPhase


; Input A = phase ID. Output A=0 success, A=1 invalid phase.
Lighting_SetPhase:
        CP      LIGHTING_PHASE_COUNT
        JR      NC,Lighting_SetPhase_Error
        LD      (Lighting_Phase),A
        JP      Lighting_ApplyPalette

Lighting_SetPhase_Error:
        LD      A,1
        RET


; Loads the sky bands and the terrain ramp of the selected phase.
; Output: A = 0. Clobbers AF, BC, DE, HL.
Lighting_ApplyPalette:
        CALL    Palette_MapData
        RET     NZ
        CALL    Lighting_ApplyMapped
        JP      MMU_RestorePage
Lighting_ApplyMapped:
        LD      A,(Lighting_Phase)
        ADD     A,A
        ADD     A,A                             ; 4 bytes per phase
        LD      E,A
        LD      D,0
        LD      HL,Lighting_PhaseTable
        ADD     HL,DE

        LD      E,(HL)
        INC     HL
        LD      D,(HL)                          ; DE = sky colours
        INC     HL
        LD      A,(HL)
        INC     HL
        LD      H,(HL)
        LD      L,A                             ; HL = terrain colours
        PUSH    HL

        EX      DE,HL
        LD      A,PALETTE_SKY_FIRST_INDEX
        LD      B,PALETTE_SKY_ENTRY_COUNT
        CALL    Palette_LoadBlock

        POP     HL
        LD      A,PALETTE_TERRAIN_FIRST_INDEX
        LD      B,PALETTE_TERRAIN_ENTRY_COUNT
        JP      Palette_LoadBlock


; Sky colours, then terrain ramp, in phase ID order.
Lighting_PhaseTable:
        DW      Palette_Sky_Dawn,  Palette_Terrain_Dawn
        DW      Palette_Sky_Day,   Palette_Terrain_Day
        DW      Palette_Sky_Dusk,  Palette_Terrain_Dusk
        DW      Palette_Sky_Night, Palette_Terrain_Night
        DW      Palette_Sky_DuskCold, Palette_Terrain_DuskCold     ; 4: used in place of Dusk
