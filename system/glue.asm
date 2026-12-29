; ============================================================
; glue.asm - merged-build glue code, slot 3, assembled right after the engine code.
; Included by development.asm (ORG ENGINE_END, then this file).
; Free to call the terrain's Font_* routines and the engine. Never above $C000.
; ============================================================

; ------------------------------------------------------------
; Wireframe line colour (merge step 7).
; The outline is the single palette entry MESH_COLOUR, so the lines can follow the light with no renderer change.
; Glue_LineUpdate runs at the start of every frame:
;   1. base colour: the keyframe line colours of the two phases on screen, blended with the palette's weights;
;   2. Moon: at night, a bright Moon above the horizon lifts the lines toward Glue_MoonTint;
;   3. Sun glare: facing within 45 degrees of a Sun below LIGHT_GLARE_HIGH fades the lines toward the horizon
;      haze (the colour of sky band 9), up to LIGHT_GLARE_MAX / 32.
; ------------------------------------------------------------

GLUE_MOON_EVERY         EQU     10              ; game minutes between Moon calculations
LIGHT_MOON_ALT          EQU     150             ; tenths of a degree: the Moon counts as fully up from here
LIGHT_GLARE_LOW         EQU     200             ; Sun below this altitude (tenths of a degree): full glare factor
LIGHT_GLARE_HIGH        EQU     450             ; Sun above this: no glare
LIGHT_GLARE_MAX         EQU     30              ; the most the lines are faded toward the haze (0..32)

; Called from Glue_SunUpdate: recalculate the Moon every GLUE_MOON_EVERY game minutes (or at once the first time).
Glue_MoonCheck:
        LD      A,(Glue_MoonValid)
        OR      A
        JR      Z,Glue_MoonDo
        LD      HL,(T_STATE)
        LD      DE,(Glue_MoonT)
        OR      A
        SBC     HL,DE                           ; minutes since the last Moon update
        LD      DE,GLUE_MOON_EVERY
        OR      A
        SBC     HL,DE
        RET     C                               ; too soon
Glue_MoonDo:
        CALL    Glue_MoonUpdate
        OR      A
        RET     NZ
        LD      HL,(T_STATE)
        LD      (Glue_MoonT),HL
        LD      A,1
        LD      (Glue_MoonValid),A
        RET

; The Moon's altitude (signed tenths of a degree) and illuminated eighths (0 new .. 8 full), from T_STATE.
; Maps data page A over slot 6 for the call only.  Out: A = 0 ok.  Clobbers AF, BC, DE, HL, IX.
Glue_MoonUpdate:
        LD      A,6
        LD      B,ENG_A_PAGE
        CALL    MMU_MapPage
        OR      A
        RET     NZ
        CALL    MOON_ILLUM
        LD      (Glue_MoonIllum),A
        CALL    MOON_LAT
        PUSH    HL
        CALL    MOON_LON
        POP     DE                              ; HL = longitude, DE = latitude
        CALL    STAR_XYZ
        CALL    STAR_ALTAZ                      ; HL = altitude (signed angle16)
        LD      (Glue_MoonAlt16),HL
        PUSH    HL
        LD      HL,(SG_AZ)
        LD      (Glue_MoonAz16),HL              ; the Moon's azimuth as angle16, for the slope light
        CALL    ENG_TENTHS_U                    ; and in tenths of a degree
        LD      DE,3600
        OR      A
        SBC     HL,DE
        JR      NC,.azwrap                      ; rounded up to 360.0: HL = 0 now
        ADD     HL,DE
.azwrap: LD     (Glue_MoonAz),HL
        POP     HL
        CALL    ENG_TENTHS_S
        LD      (Glue_MoonAlt),HL
        CALL    MMU_RestorePage
        XOR     A
        RET

; Out: A = moonlight on the lines, 0..32 = illumination * how high the Moon is * how dark the Sun has left it.
Glue_MoonLight:
        LD      HL,(Glue_MoonAlt)
        BIT     7,H
        JR      NZ,Glue_NoLight                 ; below the horizon
        LD      DE,LIGHT_MOON_ALT
        PUSH    HL
        OR      A
        SBC     HL,DE
        POP     HL
        JR      C,.lt
        LD      HL,LIGHT_MOON_ALT
.lt:    ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL                           ; * 32
        CALL    Glue_Div                        ; HL = 0..32, how far up the Moon is (DE = LIGHT_MOON_ALT)
        LD      E,L
        LD      A,(Glue_MoonIllum)
        ADD     A,A
        ADD     A,A                             ; eighths * 4 = 0..32
        LD      D,A
        CALL    Glue_Scale32                    ; illumination * altitude
        LD      D,A
        LD      A,(Glue_Night)
        LD      E,A
        JP      Glue_Scale32                    ; * darkness
Glue_NoLight:
        XOR     A
        RET

; Out: A = glare on the lines, 0..LIGHT_GLARE_MAX = (how low the Sun is) * (how directly the camera faces it).
Glue_GlareLight:
        LD      HL,(Glue_SunAlt)
        BIT     7,H
        JR      NZ,Glue_NoLight                 ; Sun below the horizon
        LD      DE,LIGHT_GLARE_LOW
        PUSH    HL
        OR      A
        SBC     HL,DE
        POP     HL
        LD      A,32
        JR      C,.angle                        ; low Sun: full factor
        LD      DE,LIGHT_GLARE_HIGH
        PUSH    HL
        OR      A
        SBC     HL,DE
        POP     HL
        JR      NC,Glue_NoLight                 ; high Sun: no glare
        EX      DE,HL                           ; DE = altitude, HL = LIGHT_GLARE_HIGH
        OR      A
        SBC     HL,DE                           ; HL = LIGHT_GLARE_HIGH - altitude
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL                           ; * 32
        LD      DE,LIGHT_GLARE_HIGH-LIGHT_GLARE_LOW
        CALL    Glue_Div
        LD      A,L                             ; 0..32
.angle: LD      C,A                             ; C = altitude factor
        LD      A,(Renderer3D_Camera_Angle)
        LD      H,A
        LD      L,0                             ; camera heading as angle16
        LD      DE,(Glue_SunAz16)
        OR      A
        SBC     HL,DE                           ; heading - Sun azimuth (wraps correctly)
        BIT     7,H
        JR      Z,.pos
        LD      A,L
        CPL
        LD      L,A
        LD      A,H
        CPL
        LD      H,A
        INC     HL
.pos:   LD      A,H                             ; |difference| / 256
        CP      32                              ; 32 = 45 degrees
        JR      NC,Glue_NoLight
        LD      B,A
        LD      A,32
        SUB     B
        LD      D,A                             ; angle factor = 32 - difference/256
        LD      E,C
        CALL    Glue_Scale32
        CP      LIGHT_GLARE_MAX
        RET     C
        LD      A,LIGHT_GLARE_MAX
        RET

; D, E = 0..32 -> A = D * E / 32.  Clobbers DE.
Glue_Scale32:
        MUL     D,E
        LD      A,E
        RLCA
        RLCA
        RLCA
        AND     7                               ; E / 32
        LD      E,A
        LD      A,D
        ADD     A,A
        ADD     A,A
        ADD     A,A                             ; D * 8
        OR      E
        RET

; ------------------------------------------------------------
; Wireframe lines in the colour of their neighbour (merge step 9b).
; The renderer picks the line colour of a curtain from its fill colour through Glue_LineTab (below): ground colours
; (light levels 0..4) of height-band group g (ramp entry / 4: 0 water .. 7 rock) use the palette entry MESH_LINE_FIRST + g;
; hazed colours (levels 5, 6) keep their own colour, so the lines fade out with distance.
; ------------------------------------------------------------
MESH_LINE_FIRST         EQU     $E4             ; $E4..$EB: eight free palette entries
GLUE_LINE_LEVEL         EQU     3               ; the contour is this light level of the group's colour (2 = no contrast, 4 = strong)

; A = light level (0..4); the group is Glue_LineG.  Out: Glue_ColOut = that ramp colour (entry 4 * g + 2) of the two
; phases on screen, blended with the palette's weight t.  Clobbers AF, BC, DE, HL.
Glue_GroupColour:
        LD      L,A
        LD      H,0
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL                           ; level * 32
        LD      A,(Glue_LineG)
        ADD     A,A
        ADD     A,A
        ADD     A,2                             ; entry = 4 * g + 2
        LD      E,A
        LD      D,0
        ADD     HL,DE                           ; palette index within the terrain block
        ADD     HL,HL                           ; byte offset, 2 bytes per colour
        PUSH    HL
        LD      DE,(Glue_TerA)
        ADD     HL,DE
        EX      (SP),HL                         ; (SP) = colour A address, HL = the offset again
        LD      DE,(Glue_TerB)
        ADD     HL,DE
        EX      DE,HL                           ; DE = colour B address
        POP     HL                              ; HL = colour A address
        LD      A,(Glue_LightKey+2)
        LD      C,A
        JP      Glue_MixColour

Glue_LineUpdate:
        CALL    Glue_HorizonUpdate              ; sky and haze: the glow toward the Sun's side of the horizon
        CALL    Glue_GlareLight
        LD      (Glue_Glare),A
        CALL    Glue_MoonLight
        LD      (Glue_Moon),A
        ; nothing to do if the light, the Moon and the glare are what they were
        LD      HL,Glue_LineKey
        LD      A,(Glue_LightKey)
        CP      (HL)
        JR      NZ,.go
        INC     HL
        LD      A,(Glue_LightKey+1)
        CP      (HL)
        JR      NZ,.go
        INC     HL
        LD      A,(Glue_LightKey+2)
        CP      (HL)
        JR      NZ,.go
        INC     HL
        LD      A,(Glue_Moon)
        CP      (HL)
        JR      NZ,.go
        INC     HL
        LD      A,(Glue_Glare)
        CP      (HL)
        RET     Z
.go:    LD      HL,Glue_LineKey
        LD      A,(Glue_LightKey)
        LD      (HL),A
        INC     HL
        LD      A,(Glue_LightKey+1)
        LD      (HL),A
        INC     HL
        LD      A,(Glue_LightKey+2)
        LD      (HL),A
        INC     HL
        LD      A,(Glue_Moon)
        LD      (HL),A
        INC     HL
        LD      A,(Glue_Glare)
        LD      (HL),A
        XOR     A
        LD      (Glue_LineG),A
.group: ; the plain ground colour of this height-band group is what the lines fade to in the glare
        LD      A,(Glue_Glare)
        OR      A
        JR      Z,.contour
        LD      A,2                             ; light level 2 = flat ground
        CALL    Glue_GroupColour
        LD      HL,(Glue_ColOut)
        LD      (Glue_ColHaze),HL
.contour:
        LD      A,GLUE_LINE_LEVEL
        CALL    Glue_GroupColour                ; Glue_ColOut = the neighbour colour of this group
        LD      A,(Glue_Moon)
        OR      A
        JR      Z,.nomoon
        LD      C,A
        LD      A,(Cloud_On)            ; under cloud the Moon lifts the lines less:
        SUB     2                       ; a quarter less for each level above 2
        JR      C,.moonfull
        JR      Z,.moonfull
        LD      B,A                     ; 1 overcast, 2 drizzle, 3 storm
        LD      A,C
        SRL     A
        SRL     A
        LD      E,A                     ; E = a quarter of the moonlight
        LD      A,C
.moonless:
        SUB     E
        DJNZ    .moonless
        LD      C,A
.moonfull:
        LD      HL,Glue_ColOut
        LD      DE,Glue_MoonTint
        CALL    Glue_MixColour
.nomoon: LD     A,(Glue_Glare)
        OR      A
        JR      Z,.store
        LD      C,A
        LD      HL,Glue_ColOut
        LD      DE,Glue_ColHaze
        CALL    Glue_MixColour
.store: LD      A,(Glue_LineG)
        ADD     A,A
        LD      E,A
        LD      D,0
        LD      HL,Glue_LineBuf
        ADD     HL,DE
        EX      DE,HL                           ; DE -> this group's slot
        LD      HL,Glue_ColOut
        LD      BC,2
        LDIR
        LD      A,(Glue_LineG)
        INC     A
        LD      (Glue_LineG),A
        CP      8
        JP      NZ,.group
        XOR     A
        LD      (Glue_BlendT),A
        LD      A,32
        LD      (Glue_BlendU),A
        LD      HL,Glue_LineBuf
        LD      D,H
        LD      E,L
        LD      A,MESH_LINE_FIRST
        LD      B,8
        JP      Glue_BlendBlock                 ; the eight line colours, each blended with itself (t = 0)

; Glue_MixColour: HL -> colour a, DE -> colour b (2 bytes each, as palette_data.asm), C = t (0..32).
; Glue_ColOut = (a * (32 - t) + b * t + 16) / 32 per channel.  The sources are copied first, so HL may be Glue_ColOut.
Glue_MixColour:
        LD      A,32
        SUB     C
        LD      (Glue_BlendU),A
        LD      A,C
        LD      (Glue_BlendT),A
        LD      A,(HL)
        LD      (Glue_ColA),A
        INC     HL
        LD      A,(HL)
        LD      (Glue_ColA+1),A
        EX      DE,HL
        LD      A,(HL)
        LD      (Glue_ColB),A
        INC     HL
        LD      A,(HL)
        LD      (Glue_ColB+1),A
        ; red
        LD      A,(Glue_ColA)
        RLCA
        RLCA
        RLCA
        AND     7
        LD      D,A
        LD      A,(Glue_ColB)
        RLCA
        RLCA
        RLCA
        AND     7
        LD      E,A
        CALL    Glue_Mix
        RRCA
        RRCA
        RRCA
        AND     $E0
        LD      (Glue_ColOut),A
        ; green
        LD      A,(Glue_ColA)
        RRCA
        RRCA
        AND     7
        LD      D,A
        LD      A,(Glue_ColB)
        RRCA
        RRCA
        AND     7
        LD      E,A
        CALL    Glue_Mix
        ADD     A,A
        ADD     A,A
        LD      E,A
        LD      A,(Glue_ColOut)
        OR      E
        LD      (Glue_ColOut),A
        ; blue
        LD      A,(Glue_ColA)
        AND     3
        ADD     A,A
        LD      D,A
        LD      A,(Glue_ColA+1)
        AND     1
        OR      D
        LD      D,A
        LD      A,(Glue_ColB)
        AND     3
        ADD     A,A
        LD      E,A
        LD      A,(Glue_ColB+1)
        AND     1
        OR      E
        LD      E,A
        CALL    Glue_Mix
        LD      E,A
        SRL     A
        LD      D,A
        LD      A,(Glue_ColOut)
        OR      D
        LD      (Glue_ColOut),A
        LD      A,E
        AND     1
        LD      (Glue_ColOut+1),A
        RET

; Where a full, high Moon lifts the lines to (palette_data.asm format: RRRGGGBB, then blue bit 0): near white, RGB 6,6,7.
Glue_MoonTint:
        DEFB    $DB,$01

Glue_SunAz16:           DEFW    0               ; the Sun's azimuth as angle16
Glue_MoonAlt:           DEFW    0               ; signed tenths of a degree
Glue_MoonIllum:         DEFB    0               ; 0..8
Glue_MoonT:             DEFW    0               ; T (low word) at the last Moon calculation
Glue_MoonValid:         DEFB    0
Glue_Night:             DEFB    0               ; 0..32: how far the Sun is into the night side of twilight
Glue_Glare:             DEFB    0
Glue_ColA:              DEFW    0
Glue_ColB:              DEFW    0
Glue_ColOut:            DEFW    0
Glue_ColHaze:           DEFW    0

; ------------------------------------------------------------
; Horizon glow (merge step 8).
; The sky (10 entries) and the terrain haze ramp (light levels 5 and 6, 64 entries) are blended with weight t' instead
; of t. s = how directly the camera faces the Sun (+32 facing it .. -32 facing away, 0 at right angles).
;   Sun below the horizon (Night -> Dawn/Dusk, weight t):  t' = t + s * k,  k = K * t / 32      (K = LIGHT_GLOW_K)
;   Sun above the horizon (Dawn/Dusk -> Day, weight t):    t' = t - s * k,  k = K * (32 - t) / 32
; so the horizon toward a setting or rising Sun glows with the twilight colours, the opposite one is darker (or bluer),
; and nothing changes at deep night or with a high Sun. The terrain's light levels 0..4 keep the plain weight t.
; ------------------------------------------------------------

LIGHT_GLOW_K            EQU     16              ; largest shift of t (0..32)
GLUE_LIGHT_COUNT        EQU     MESH_RAMP_COUNT * (MESH_LIGHT_LEVELS - 2)      ; palette entries of light levels 0..4
GLUE_HAZE_FIRST         EQU     GLUE_LIGHT_COUNT                                ; then the haze levels 5 and 6
GLUE_HAZE_COUNT         EQU     MESH_RAMP_COUNT * 2
        ASSERT GLUE_LIGHT_COUNT + GLUE_HAZE_COUNT == PALETTE_TERRAIN_ENTRY_COUNT, "light + haze entries differ from the terrain block"

; Called at the start of every frame (from Glue_LineUpdate).
Glue_HorizonUpdate:
        LD      A,(Renderer3D_Camera_Angle)
        LD      H,A
        LD      L,0                             ; camera heading as angle16
        LD      DE,(Glue_SunAz16)
        OR      A
        SBC     HL,DE                           ; heading - Sun azimuth (wraps correctly)
        BIT     7,H
        JR      Z,.pos
        LD      A,L
        CPL
        LD      L,A
        LD      A,H
        CPL
        LD      H,A
        INC     HL
.pos:   LD      A,H
        SRL     A                               ; |difference| / 512 = 0..64
        LD      B,A
        LD      A,32
        SUB     B                               ; s = +32 .. -32
        LD      C,0
        BIT     7,A
        JR      Z,.sp
        NEG
        LD      C,1                             ; facing away
.sp:    LD      (Glue_FacingMag),A
        LD      A,C
        LD      (Glue_FacingNeg),A
        ; k: strongest at the horizon, none at deep night or with a high Sun
        LD      A,(Glue_LightKey+2)
        LD      B,A
        LD      A,(Glue_LightKey)
        CP      LIGHTING_PHASE_NIGHT
        LD      A,B
        JR      Z,.nx                           ; night side: x = t
        LD      A,32
        SUB     B                               ; day side: x = 32 - t
.nx:    LD      E,A
        LD      D,LIGHT_GLOW_K
        CALL    Glue_Scale32                    ; A = k
        LD      E,A
        LD      A,(Glue_FacingMag)
        LD      D,A
        CALL    Glue_Scale32                    ; A = |shift of t|, 0..16
        LD      B,A
        ; night side: add when facing the Sun, subtract when facing away; day side: the other way round
        LD      A,(Glue_LightKey)
        CP      LIGHTING_PHASE_NIGHT
        LD      A,(Glue_FacingNeg)              ; (loads keep the flags)
        JR      Z,.below
        XOR     1
.below: LD      C,A                             ; 0 = add, 1 = subtract
        LD      A,(Glue_LightKey+2)
        BIT     0,C
        JR      NZ,.sub
        ADD     A,B
        CP      33
        JR      C,.have
        LD      A,32
        JR      .have
.sub:   SUB     B
        JR      NC,.have
        XOR     A
.have:  LD      E,A                             ; E = t'
        ; nothing to do if the phases and t' are what is on screen already
        LD      HL,Glue_HorizonKey
        LD      A,(Glue_LightKey)
        CP      (HL)
        JR      NZ,.go
        INC     HL
        LD      A,(Glue_LightKey+1)
        CP      (HL)
        JR      NZ,.go
        INC     HL
        LD      A,E
        CP      (HL)
        RET     Z
.go:    LD      HL,Glue_HorizonKey
        LD      A,(Glue_LightKey)
        LD      (HL),A
        INC     HL
        LD      A,(Glue_LightKey+1)
        LD      (HL),A
        INC     HL
        LD      (HL),E
        LD      A,32
        SUB     E
        LD      (Glue_BlendU),A
        LD      A,E
        LD      (Glue_BlendT),A
        LD      HL,(Glue_SkyA)
        LD      DE,(Glue_SkyB)
        LD      A,(Cloud_On)
        OR      A                               ; flags last to the CALL
        LD      A,PALETTE_SKY_FIRST_INDEX
        LD      B,PALETTE_SKY_ENTRY_COUNT
        CALL    Z,Glue_BlendBlock               ; overcast: leave the sky transparent
        LD      HL,(Glue_TerA)
        LD      DE,GLUE_HAZE_FIRST*2
        ADD     HL,DE
        PUSH    HL
        LD      HL,(Glue_TerB)
        ADD     HL,DE
        EX      DE,HL                           ; DE = haze colours of phase B
        POP     HL                              ; HL = haze colours of phase A
        LD      A,PALETTE_TERRAIN_FIRST_INDEX+GLUE_HAZE_FIRST
        LD      B,GLUE_HAZE_COUNT
        JP      Glue_BlendBlock

Glue_HorizonKey:        DEFB    $FF,$FF,$FF     ; phase A, phase B, t' of the sky and haze on screen
Glue_FacingMag:         DEFB    0
Glue_FacingNeg:         DEFB    0

; ------------------------------------------------------------
; U-turn (merge step 12). Key U (half-row $DFFE, bit 3) turns the camera through 180 degrees in GLUE_UTURN_STEPS redraw
; steps of GLUE_UTURN_STEP (1/256 of a turn each). Called once per pass of Development_Idle.
; ------------------------------------------------------------
GLUE_UTURN_HALF         EQU     128             ; half of 256 angle units

Glue_UTurnStep:
        LD      BC,$DFFE
        IN      A,(C)
        CPL
        AND     8                               ; 8 = U is down
        LD      B,A
        LD      A,(Glue_UTurnPrev)
        CPL
        AND     B                               ; 8 = newly pressed
        LD      C,A
        LD      A,B
        LD      (Glue_UTurnPrev),A
        LD      A,C
        OR      A
        RET     Z                               ; no new press
        LD      A,(Renderer3D_Camera_Angle)
        ADD     A,GLUE_UTURN_HALF               ; one move: face the opposite way
        LD      (Renderer3D_Camera_Angle),A
        LD      A,1
        LD      (Development_Redraw),A
        RET

Glue_UTurnPrev:         DEFB    0

; ------------------------------------------------------------
; Sky objects (merge step 1): the Sun disc. Glue_DrawSky is called from Development_Frame between the sky fill and the
; mesh, so the terrain covers whatever lies below the horizon. Projection, as the terrain's: X = 160 + 64 x tan(azimuth
; - heading); Y = HORIZON - 64 x tan(altitude) / cos(azimuth - heading). Angles are angle16 (65536 = 360 degrees,
; 128 units = 0.7 degree per table step, linear between). Tables are Q2 (tan, x4) and Q6 (secant, x64).
; ------------------------------------------------------------
GLUE_SUN_COLOUR         EQU     $EC             ; palette entry for the Sun (free until now)
GLUE_DISC_R             EQU     7               ; Sun radius in pixels (much larger than the real 0.27 degree)

Glue_DrawSky:
        LD      A,(Cloud_On)
        CP      3
        RET     NC                              ; cloud: no Sun, Moon or stars
        CALL    Glue_SkyColours
        CALL    Glue_StarFade                   ; the star colours follow the twilight (palette only)
        CALL    Glue_DrawStars                  ; the stars first: the Moon and the Sun cover them
        CALL    Glue_DrawPlanets
        CALL    Glue_DrawMoon                   ; the Moon first, so the Sun is in front of it
        LD      HL,(Glue_SunAz16)
        LD      DE,(Glue_SunAlt16)
        CALL    Glue_SkyProject
        RET     C                               ; not in the field of view
        LD      A,GLUE_SUN_COLOUR
        JP      Glue_DrawDisc

; Write the Sun's colour into the Layer 2 palette, once.
Glue_SkyColours:
        LD      A,(Glue_SkyReady)
        OR      A
        RET     NZ
        INC     A
        LD      (Glue_SkyReady),A
        LD      BC,PALETTE_NEXTREG_SELECT
        DI
        LD      A,$43
        OUT     (C),A
        INC     B
        IN      A,(C)
        LD      (Glue_PalCtl),A                 ; save the control register
        LD      A,$10
        OUT     (C),A                           ; first Layer 2 palette, auto-increment
        DEC     B
        LD      A,$40
        OUT     (C),A
        INC     B
        IN      A,(C)
        LD      (Glue_PalIdx),A                 ; save the palette index
        DEC     B
        LD      A,$40
        OUT     (C),A
        INC     B
        LD      A,GLUE_SUN_COLOUR
        OUT     (C),A                           ; entry to write
        DEC     B
        LD      A,$44
        OUT     (C),A
        INC     B
        LD      A,$FD
        OUT     (C),A                           ; RRRGGGBB: a warm white
        LD      A,$01
        OUT     (C),A                           ; blue bit 0
        DEC     B
        LD      A,$44
        OUT     (C),A
        INC     B
        LD      A,$DB
        OUT     (C),A                           ; entry $ED, the Moon: RRRGGGBB, a cool white
        LD      A,$00
        OUT     (C),A                           ; blue bit 0
        DEC     B
        LD      A,$40
        OUT     (C),A
        INC     B
        LD      A,(Glue_PalIdx)
        OUT     (C),A                           ; restore the palette index
        DEC     B
        LD      A,$43
        OUT     (C),A
        INC     B
        LD      A,(Glue_PalCtl)
        OUT     (C),A                           ; restore the control register
        EI
        RET

; Glue_SkyProject. In: HL = azimuth (angle16), DE = altitude (signed angle16).
; Out: carry clear: HL = screen X, DE = screen Y (signed 16 bit; may be off the screen); carry set: out of view.
Glue_SkyProject:
        PUSH    DE                              ; the altitude, for later
        LD      A,(Renderer3D_Camera_Angle)
        LD      B,A
        LD      A,H
        SUB     B
        LD      H,A                             ; HL = azimuth - heading (signed angle16)
        XOR     A
        LD      (Glue_ProjSide),A               ; 0 = right of the centre
        BIT     7,H
        JR      Z,.right
        LD      A,L
        CPL
        LD      L,A
        LD      A,H
        CPL
        LD      H,A
        INC     HL                              ; magnitude
        LD      A,1
        LD      (Glue_ProjSide),A               ; 1 = left of the centre
.right: CALL    Glue_TanOf                      ; HL = 4 x 64 x tan
        JP      C,.off                          ; (a long way for JR)
        LD      (Glue_ProjTx),HL
        CALL    Glue_SecOf                      ; A = secant (Q6) from the same table position
        LD      (Glue_ProjSec),A
        POP     HL                              ; the altitude
        XOR     A
        LD      (Glue_ProjUp),A                 ; 0 = above the horizon
        BIT     7,H
        JR      Z,.up
        LD      A,L
        CPL
        LD      L,A
        LD      A,H
        CPL
        LD      H,A
        INC     HL                              ; magnitude
        LD      A,1
        LD      (Glue_ProjUp),A                 ; 1 = below the horizon
.up:    CALL    Glue_TanOf
        RET     C                               ; more than 70 degrees up or down
        LD      B,H                             ; high byte of 4 x 64 x tan(altitude) (0..3)
        LD      A,(Glue_ProjSec)
        LD      E,A
        LD      D,L
        MUL     D,E                             ; DE = low byte x secant
        LD      HL,64
        ADD     HL,DE
        ADD     HL,HL                           ; the carry is bit 8 of the result
        LD      L,H
        LD      H,0
        RL      H                               ; HL = (low x secant + 64) / 128
        LD      D,B
        LD      A,(Glue_ProjSec)
        LD      E,A
        MUL     D,E                             ; DE = high byte x secant
        ADD     HL,DE
        ADD     HL,DE                           ; HL = rows from the horizon (twice the high part)
        LD      A,H
        OR      A
        JR      NZ,.far                         ; more than 255 rows
        EX      DE,HL                           ; DE = rows
        LD      HL,(Renderer3D_Horizon)         ; the horizon row (it moves with the pitch)
        LD      A,(Glue_ProjUp)
        OR      A
        JR      NZ,.below
        SBC     HL,DE                           ; above the horizon: Y = horizon - rows
        JR      .gotY
.below: ADD     HL,DE                           ; below the horizon: Y = horizon + rows
.gotY:  EX      DE,HL                           ; DE = Y
        LD      HL,(Glue_ProjTx)
        INC     HL
        SRL     H
        RR      L                               ; HL = columns from the centre = (4 x 64 x tan + 1) / 2
        LD      A,(Glue_ProjSide)
        OR      A
        JR      NZ,.left
        LD      BC,128
        ADD     HL,BC                           ; right of the centre
        OR      A                               ; carry clear
        RET
.left:  LD      B,H
        LD      C,L
        LD      HL,128
        OR      A
        SBC     HL,BC                           ; left of the centre
        OR      A                               ; carry clear
        RET
.far:   SCF
        RET
.off:   POP     HL
        SCF
        RET

; Glue_TanOf. In: HL = angle magnitude (unsigned angle16, up to 32768). Out: carry clear: HL = 4 x 64 x tan(angle),
; interpolated; carry set: beyond the table (about 72 degrees). Leaves the table position in Glue_TanI / Glue_TanR.
Glue_TanOf:
        LD      A,H
        CP      $33
        JR      C,.near
        SCF
        RET
.near:  ADD     A,A                             ; 2 x high byte
        BIT     7,L
        JR      Z,.even
        INC     A
.even:  LD      (Glue_TanI),A                   ; table index = angle / 128 (0..101)
        LD      A,L
        AND     $7F
        LD      (Glue_TanR),A                   ; remainder 0..127
        LD      A,(Glue_TanI)
        ADD     A,A                             ; two bytes per entry
        LD      E,A
        LD      D,0
        LD      HL,Glue_TanTab
        ADD     HL,DE
        LD      E,(HL)
        INC     HL
        LD      D,(HL)                          ; DE = this entry
        INC     HL
        LD      A,(HL)                          ; low byte of the next entry
        SUB     E                               ; the step to it (0..31)
        PUSH    DE
        LD      D,A
        LD      A,(Glue_TanR)
        LD      E,A
        MUL     D,E                             ; DE = step x remainder
        LD      HL,64
        ADD     HL,DE
        ADD     HL,HL                           ; H = (step x remainder + 64) / 128
        LD      L,H
        LD      H,0
        POP     DE
        ADD     HL,DE
        OR      A                               ; carry clear
        RET

; Glue_SecOf. Out: A = secant (Q6) at the table position left by the last Glue_TanOf.
Glue_SecOf:
        LD      A,(Glue_TanI)
        LD      E,A
        LD      D,0
        LD      HL,Glue_SecTab
        ADD     HL,DE
        LD      B,(HL)                          ; this entry
        INC     HL
        LD      A,(HL)
        SUB     B                               ; the step to the next (0..7)
        LD      D,A
        LD      A,(Glue_TanR)
        LD      E,A
        MUL     D,E
        LD      HL,64
        ADD     HL,DE
        ADD     HL,HL
        LD      A,H
        ADD     A,B
        RET

; Glue_DrawDisc. In: HL = centre X, DE = centre Y (signed 16 bit), A = palette index. A filled disc of radius
; GLUE_DISC_R into the back buffer, clipped to the screen. Interrupts are off while a bank is mapped.
Glue_DrawDisc:
        LD      (Glue_DiscCol),A
        LD      (Glue_DiscCX),HL
        LD      (Glue_DiscCY),DE
        LD      HL,GLUE_DISC_R
        ADD     HL,DE
        LD      A,H
        OR      A
        RET     NZ                              ; centre too far above or below
        LD      A,L
        CP      GLUE_DISC_R + 201
        RET     NC                              ; centre below row 200
        LD      A,$FF
        LD      (Glue_DiscBank),A
        LD      A,-GLUE_DISC_R
.column:
        LD      (Glue_DiscDX),A
        LD      E,A
        ADD     A,A
        SBC     A,A
        LD      D,A                             ; DE = dx, sign extended
        LD      HL,(Glue_DiscCX)
        ADD     HL,DE                           ; HL = screen X of this column
        LD      A,H
        OR      A
        JR      Z,.xok
        DEC     A
        JP      NZ,.skip                        ; left of the screen
        LD      A,L
        CP      64
        JP      NC,.skip                        ; right of the screen (X >= 320)
.xok:   LD      A,L
        AND     63
        LD      (Glue_DiscColumn),A             ; the column inside the bank = the high byte of the address
        LD      A,L
        RLCA
        RLCA
        AND     3
        LD      B,A
        LD      A,H
        ADD     A,A
        ADD     A,A
        OR      B
        LD      B,A                             ; B = bank 0..4
        LD      A,(Glue_DiscBank)
        CP      B
        JR      Z,.mapped
        LD      A,B
        LD      (Glue_DiscBank),A
        LD      E,A
        CALL    Renderer3D_MapBank              ; clobbers AF, BC; keeps DE and HL
.mapped:
        LD      A,(Glue_DiscDX)
        BIT     7,A
        JR      Z,.abs
        NEG
.abs:   LD      E,A
        LD      D,0
        LD      HL,Glue_DiscHalf
        ADD     HL,DE
        LD      E,(HL)                          ; E = half height of this column (D = 0)
        LD      HL,(Glue_DiscCY)
        ADD     HL,DE                           ; bottom row
        BIT     7,H
        JP      NZ,.skip                        ; wholly above the screen
        LD      C,L                             ; C = bottom row
        LD      HL,(Glue_DiscCY)
        OR      A
        SBC     HL,DE                           ; top row
        BIT     7,H
        JR      Z,.top
        LD      HL,0                            ; starts above the screen: begin at row 0
.top:   LD      A,C
        SUB     L
        INC     A
        LD      B,A                             ; B = rows to write
        LD      A,(Glue_DiscColumn)
        LD      H,A                             ; HL = column x 256 + top row
        LD      A,(Glue_DiscCol)
.fill:  LD      (HL),A
        INC     L
        DJNZ    .fill
.skip:  LD      A,(Glue_DiscDX)
        INC     A
        CP      GLUE_DISC_R + 1
        JP      NZ,.column
        JP      Renderer3D_UnmapLayer2          ; ROM back, interrupts on

Glue_SunAlt16:          DEFW    0               ; the Sun's altitude as signed angle16 (cached with the azimuth)
Glue_SkyReady:          DEFB    0
Glue_ProjSide:          DEFB    0
Glue_ProjUp:            DEFB    0
Glue_ProjTx:            DEFW    0
Glue_ProjSec:           DEFB    0
Glue_TanI:              DEFB    0
Glue_TanR:              DEFB    0
Glue_DiscCol:           DEFB    0
Glue_DiscCX:            DEFW    0
Glue_DiscCY:            DEFW    0
Glue_DiscDX:            DEFB    0
Glue_DiscColumn:        DEFB    0
Glue_DiscBank:          DEFB    0

Glue_TanTab:
        DEFW    0,3,6,9,13,16,19,22
        DEFW    25,28,32,35,38,41,44,48
        DEFW    51,54,57,61,64,67,71,74
        DEFW    78,81,85,88,92,95,99,102
        DEFW    106,110,113,117,121,125,129,133
        DEFW    137,141,145,149,153,158,162,167
        DEFW    171,176,180,185,190,195,200,205
        DEFW    210,215,221,226,232,238,244,250
        DEFW    256,262,269,276,282,290,297,304
        DEFW    312,320,328,336,345,354,363,373
        DEFW    383,394,404,415,427,439,452,465
        DEFW    479,493,509,525,541,559,578,597
        DEFW    618,640,664,689,715,744,775
Glue_SecTab:
        DEFB    64,64,64,64,64,64,64,64,64,64,64,65,65,65,65,65
        DEFB    65,65,66,66,66,66,66,67,67,67,67,68,68,68,69,69
        DEFB    69,70,70,70,71,71,72,72,73,73,74,74,75,75,76,76
        DEFB    77,78,78,79,80,80,81,82,83,84,85,85,86,87,88,89
        DEFB    91,92,93,94,95,97,98,99,101,102,104,106,107,109,111,113
        DEFB    115,117,120,122,124,127,130,133,136,139,142,146,150,154,158,162
        DEFB    167,172,178,184,190,197,204
Glue_DiscHalf:         DEFB    7,7,7,6,6,5,4,2
        ASSERT  Glue_SecTab - Glue_TanTab == 206, "the tangent table must have 103 entries"
        ASSERT  Glue_DiscHalf - Glue_SecTab == 103, "the secant table must have 103 entries"
        ASSERT  GLUE_DISC_R == 7, "Glue_DiscHalf is for radius 7"

; ------------------------------------------------------------
; The Moon (sky step 2): a disc of the lit part only, from the illuminated eighths. The lit side is the side facing the Sun
; (the Sun's azimuth to the right of the Moon's = lit on the right; a rough stand-in for the true tilt of the horns).
; Glue_PhaseTab holds, for 0..8 eighths lit and the 15 columns of the disc (right side lit), the first and last row
; (distance from the centre row) of the lit part; $FF = nothing lit in that column.
; ------------------------------------------------------------
GLUE_MOON_COLOUR        EQU     $ED

Glue_DrawMoon:
        LD      A,(Glue_MoonValid)
        OR      A
        RET     Z                               ; no Moon calculation yet
        LD      A,(Glue_MoonIllum)
        OR      A
        RET     Z                               ; new Moon: nothing to see
        LD      E,A
        LD      D,30                            ; 30 bytes per phase
        MUL     D,E
        LD      HL,Glue_PhaseTab
        ADD     HL,DE
        LD      (Glue_DiscTab),HL
        LD      HL,(Glue_SunAz16)
        LD      DE,(Glue_MoonAz16)
        OR      A
        SBC     HL,DE                           ; the Sun's azimuth minus the Moon's (signed)
        LD      A,H
        RLCA
        AND     1
        LD      (Glue_DiscFlip),A               ; 1 = the Sun is to the left, so the lit side is left
        LD      HL,(Glue_MoonAz16)
        LD      DE,(Glue_MoonAlt16)
        CALL    Glue_SkyProject
        RET     C                               ; not in the field of view
        LD      A,GLUE_MOON_COLOUR
        ; falls into Glue_DrawPhase

; Glue_DrawPhase. In: HL = centre X, DE = centre Y (signed 16 bit), A = palette index; Glue_DiscTab = the 15 (first, last)
; row pairs of the lit part, Glue_DiscFlip = 1 to mirror it. Clipped to the screen, like Glue_DrawDisc.
Glue_DrawPhase:
        LD      (Glue_DiscCol),A
        LD      (Glue_DiscCX),HL
        LD      (Glue_DiscCY),DE
        LD      HL,GLUE_DISC_R
        ADD     HL,DE
        LD      A,H
        OR      A
        RET     NZ                              ; centre too far above or below
        LD      A,L
        CP      GLUE_DISC_R + 201
        RET     NC                              ; centre below row 200
        LD      A,$FF
        LD      (Glue_DiscBank),A
        LD      A,-GLUE_DISC_R
.column:
        LD      (Glue_DiscDX),A
        LD      E,A
        ADD     A,A
        SBC     A,A
        LD      D,A                             ; DE = dx, sign extended
        LD      HL,(Glue_DiscCX)
        ADD     HL,DE                           ; HL = screen X of this column
        LD      A,H
        OR      A
        JR      Z,.xok
        DEC     A
        JP      NZ,.skip                        ; left of the screen
        LD      A,L
        CP      64
        JP      NC,.skip                        ; right of the screen (X >= 320)
.xok:   LD      A,L
        AND     63
        LD      (Glue_DiscColumn),A             ; the column inside the bank = the high byte of the address
        LD      A,L
        RLCA
        RLCA
        AND     3
        LD      B,A
        LD      A,H
        ADD     A,A
        ADD     A,A
        OR      B
        LD      B,A                             ; B = bank 0..4
        LD      A,(Glue_DiscBank)
        CP      B
        JR      Z,.mapped
        LD      A,B
        LD      (Glue_DiscBank),A
        LD      E,A
        CALL    Renderer3D_MapBank              ; clobbers AF, BC; keeps DE and HL
.mapped:
        LD      A,(Glue_DiscDX)
        LD      B,A
        LD      A,(Glue_DiscFlip)
        OR      A
        LD      A,B
        JR      Z,.noflip
        NEG
.noflip: ADD    A,GLUE_DISC_R                   ; 0..14
        ADD     A,A
        LD      E,A
        LD      D,0
        LD      HL,(Glue_DiscTab)
        ADD     HL,DE
        LD      A,(HL)                          ; first row of the lit part
        CP      $FF
        JP      Z,.skip                         ; nothing lit in this column
        LD      (Glue_DiscY0),A
        INC     HL
        LD      A,(HL)
        LD      (Glue_DiscY1),A                 ; last row
        LD      A,(Glue_DiscY0)
        OR      A
        JR      NZ,.two
        LD      A,(Glue_DiscY1)                 ; one run through the centre: cy - y1 .. cy + y1
        LD      C,A
        LD      B,0
        LD      HL,(Glue_DiscCY)
        PUSH    HL
        ADD     HL,BC
        EX      DE,HL                           ; DE = bottom
        POP     HL
        OR      A
        SBC     HL,BC                           ; HL = top
        CALL    Glue_FillRun
        JP      .skip
.two:   LD      A,(Glue_DiscY1)                 ; upper run: cy - y1 .. cy - y0
        LD      C,A
        LD      B,0
        LD      HL,(Glue_DiscCY)
        OR      A
        SBC     HL,BC
        PUSH    HL                              ; top
        LD      A,(Glue_DiscY0)
        LD      C,A
        LD      HL,(Glue_DiscCY)
        OR      A
        SBC     HL,BC
        EX      DE,HL                           ; DE = bottom
        POP     HL
        CALL    Glue_FillRun
        LD      A,(Glue_DiscY0)                 ; lower run: cy + y0 .. cy + y1
        LD      C,A
        LD      B,0
        LD      HL,(Glue_DiscCY)
        ADD     HL,BC
        PUSH    HL                              ; top
        LD      A,(Glue_DiscY1)
        LD      C,A
        LD      HL,(Glue_DiscCY)
        ADD     HL,BC
        EX      DE,HL                           ; DE = bottom
        POP     HL
        CALL    Glue_FillRun
.skip:  LD      A,(Glue_DiscDX)
        INC     A
        CP      GLUE_DISC_R + 1
        JP      NZ,.column
        JP      Renderer3D_UnmapLayer2          ; ROM back, interrupts on

; Glue_FillRun. In: HL = top row, DE = bottom row (signed 16 bit, bottom <= 255). Fills the column Glue_DiscColumn of the
; mapped bank with Glue_DiscCol, clipped at row 0.
Glue_FillRun:
        BIT     7,D
        RET     NZ                              ; bottom above the screen
        BIT     7,H
        JR      Z,.top
        LD      HL,0                            ; starts above the screen: begin at row 0
.top:   LD      A,E
        SUB     L
        RET     C
        INC     A
        LD      B,A                             ; rows to write
        LD      A,(Glue_DiscColumn)
        LD      H,A                             ; HL = column x 256 + top row
        LD      A,(Glue_DiscCol)
.fill:  LD      (HL),A
        INC     L
        DJNZ    .fill
        RET

Glue_MoonAlt16:         DEFW    0               ; the Moon's altitude as signed angle16
Glue_MoonAz:            DEFW    0               ; the Moon's azimuth in tenths of a degree (debug line)
Glue_DiscTab:           DEFW    0
Glue_DiscFlip:          DEFB    0
Glue_DiscY0:            DEFB    0
Glue_DiscY1:            DEFB    0

Glue_PhaseTab:
        DEFB    255,0,255,0,255,0,255,0,255,0,255,0,255,0,255,0,255,0,255,0,255,0,255,0,255,0,255,0,255,0    ; 0 eighths lit, lit side right
        DEFB    255,0,255,0,255,0,255,0,255,0,255,0,255,0,255,0,255,0,255,0,255,0,6,6,4,5,0,4,0,2    ; 1 eighths lit, lit side right
        DEFB    255,0,255,0,255,0,255,0,255,0,255,0,255,0,255,0,255,0,7,7,5,6,0,6,0,5,0,4,0,2    ; 2 eighths lit, lit side right
        DEFB    255,0,255,0,255,0,255,0,255,0,255,0,255,0,255,0,7,7,0,7,0,6,0,6,0,5,0,4,0,2    ; 3 eighths lit, lit side right
        DEFB    255,0,255,0,255,0,255,0,255,0,255,0,255,0,0,7,0,7,0,7,0,6,0,6,0,5,0,4,0,2    ; 4 eighths lit, lit side right
        DEFB    255,0,255,0,255,0,255,0,255,0,255,0,0,6,0,7,0,7,0,7,0,6,0,6,0,5,0,4,0,2    ; 5 eighths lit, lit side right
        DEFB    255,0,255,0,255,0,255,0,0,4,0,6,0,7,0,7,0,7,0,7,0,6,0,6,0,5,0,4,0,2    ; 6 eighths lit, lit side right
        DEFB    255,0,255,0,0,3,0,5,0,6,0,7,0,7,0,7,0,7,0,7,0,6,0,6,0,5,0,4,0,2    ; 7 eighths lit, lit side right
        DEFB    0,2,0,4,0,5,0,6,0,6,0,7,0,7,0,7,0,7,0,7,0,6,0,6,0,5,0,4,0,2    ; 8 eighths lit, lit side right


; ------------------------------------------------------------
; Stars (sky step 3a). The star update is a job (Glue_StarCheck starts one every GLUE_STAR_EVERY game minutes while the Sun is
; below -6 degrees, and at start-up; Glue_StarStep runs GLUE_STAR_CHUNK catalogue stars per idle pass). It
; turns the engine's cached star vectors into altitude and azimuth (angle16) and keeps every star above the horizon in
; Glue_StarList: 5 bytes each (altitude, azimuth, catalogue attribute byte: level in bits 7-5). The catalogue is brightest
; first, so a full list drops the faintest. Glue_DrawStars projects the list on every redraw (same projection as the Sun).
; One pixel each, colour from the brightness level through Glue_StarLut; entries $EE $EF $FA $FB $FD hold the colours.
; ------------------------------------------------------------
GLUE_STAR_MAX           EQU     255
GLUE_STAR_EVERY         EQU     2               ; game minutes between star updates
GLUE_STAR_CHUNK         EQU     64              ; catalogue stars worked through per idle pass (the update is a job)

; Called from Glue_SunUpdate when a game minute has passed: start a star update if it is dark and the last one was
; GLUE_STAR_EVERY or more game minutes ago and none is running. The first time (empty list) the whole job runs at once.
Glue_StarCheck:
        LD      A,(Glue_StarValid)
        OR      A
        JR      Z,Glue_StarFirst                ; first time: the whole job now (it builds the engine's cache)
        LD      HL,(Glue_SunAlt)
        LD      DE,60
        ADD     HL,DE
        BIT     7,H
        RET     Z                               ; the Sun is above -6 degrees: the stars keep their old positions
        LD      A,(Glue_StarJob)
        OR      A
        RET     NZ                              ; an update is still running
        LD      HL,(T_STATE)
        LD      DE,(Glue_StarT)
        OR      A
        SBC     HL,DE                           ; game minutes since the last one started
        JR      C,Glue_StarBegin                ; the clock went backwards: start one now
        LD      DE,GLUE_STAR_EVERY
        OR      A
        SBC     HL,DE
        RET     C                               ; too soon
        ; falls into Glue_StarBegin

; Start a job: nothing is mapped or calculated yet; Glue_StarStep does the work. Clobbers AF, HL.
Glue_StarBegin:
        LD      HL,(T_STATE)
        LD      (Glue_StarT),HL
        LD      HL,STAR_CACHE
        LD      (Glue_StarSrc),HL
        LD      HL,STAR_TABLE+3
        LD      (Glue_StarAttrP),HL
        LD      HL,Glue_StarList
        LD      (Glue_StarDst),HL
        LD      HL,STAR_COUNT
        LD      (Glue_StarLeft),HL
        XOR     A
        LD      (Glue_StarNew),A
        LD      (Glue_StarPrep),A               ; the cache check is still to do
        INC     A
        LD      (Glue_StarJob),A
        RET

Glue_StarFirst:
        CALL    Glue_StarBegin
Glue_StarFirst_Loop:
        CALL    Glue_StarStep
        LD      A,(Glue_StarJob)
        OR      A
        JR      NZ,Glue_StarFirst_Loop
        RET

; Called every pass of Development_Idle. If a job is running, work through the next GLUE_STAR_CHUNK catalogue stars: the
; engine's data page is mapped over slot 6 for this call only. The finished list is committed (Glue_StarN) at the end.
; Clobbers AF, BC, DE, HL, IX.
Glue_StarStep:
        LD      A,(Glue_StarJob)
        OR      A
        RET     Z
        LD      A,6
        LD      B,ENG_A_PAGE
        CALL    MMU_MapPage
        OR      A
        JP      NZ,Glue_Star_Abort              ; (too far for JR)
        LD      A,(Glue_StarPrep)
        OR      A
        JR      NZ,Glue_Star_Prepared
        CALL    STAR_CACHE_CHECK                ; builds the vector cache on the first call (slow), later only for precession
        LD      A,1
        LD      (Glue_StarPrep),A
Glue_Star_Prepared:
        CALL    STAR_SIDEREAL                   ; every chunk: the Moon and planets may have used the engine state meanwhile
        LD      A,GLUE_STAR_CHUNK
        LD      (Glue_StarChunk),A
Glue_Star_Next:
        LD      HL,(Glue_StarSrc)
        LD      DE,SK_X
        LD      BC,6
        LDIR
        LD      (Glue_StarSrc),HL
        CALL    STAR_ALTAZ_U                    ; HL = up (negative = below the horizon)
        BIT     7,H
        JR      NZ,Glue_Star_Skip
        LD      A,(Glue_StarNew)
        CP      GLUE_STAR_MAX
        JR      NC,Glue_Star_Skip               ; list full
        CALL    STAR_ALTAZ_C                    ; HL = altitude, SG_AZ = azimuth
        EX      DE,HL                           ; DE = altitude
        LD      HL,(Glue_StarDst)
        LD      (HL),E
        INC     HL
        LD      (HL),D
        INC     HL
        LD      DE,(SG_AZ)
        LD      (HL),E
        INC     HL
        LD      (HL),D
        INC     HL
        EX      DE,HL                           ; DE = where the attribute goes
        LD      HL,(Glue_StarAttrP)
        LD      A,(HL)
        EX      DE,HL
        LD      (HL),A
        INC     HL
        LD      (Glue_StarDst),HL
        LD      A,(Glue_StarNew)
        INC     A
        LD      (Glue_StarNew),A
Glue_Star_Skip:
        LD      HL,(Glue_StarAttrP)
        LD      DE,4
        ADD     HL,DE
        LD      (Glue_StarAttrP),HL
        LD      HL,(Glue_StarLeft)
        DEC     HL
        LD      (Glue_StarLeft),HL
        LD      A,H
        OR      L
        JR      Z,Glue_Star_Done                ; the whole catalogue is through
        LD      A,(Glue_StarChunk)
        DEC     A
        LD      (Glue_StarChunk),A
        JP      NZ,Glue_Star_Next
        JP      MMU_RestorePage                 ; this chunk is done, the job goes on in a later pass (slot 6 back to the terrain)
Glue_Star_Done:
        CALL    MMU_RestorePage
        LD      A,(Glue_StarNew)
        LD      (Glue_StarN),A                  ; commit: the drawing now uses the new list
        LD      A,1
        LD      (Glue_StarValid),A
Glue_Star_Abort:
        XOR     A
        LD      (Glue_StarJob),A
        RET

; Draw the stars into the back buffer (before the Moon and the Sun, so they cover them). Only above row HORIZON.
; The brightest (levels 6 and 7) get four arms, a plus shape, in the colour of the next level down.
Glue_DrawStars:
        LD      A,(Glue_StarValid)
        OR      A
        RET     Z
        LD      HL,(Glue_SunAlt)
        LD      DE,60
        ADD     HL,DE
        BIT     7,H
        RET     Z                               ; daylight (Sun above -6 degrees): no stars
        LD      A,(Glue_StarN)
        OR      A
        RET     Z
        LD      (Glue_StarCnt),A
        LD      HL,Glue_StarList
        LD      (Glue_StarPtr),HL
        LD      A,$FF
        LD      (Glue_StarBank),A
.star:  LD      HL,(Glue_StarPtr)
        LD      E,(HL)
        INC     HL
        LD      D,(HL)                          ; DE = altitude
        INC     HL
        LD      C,(HL)
        INC     HL
        LD      B,(HL)                          ; BC = azimuth
        INC     HL
        LD      A,(HL)                          ; attribute: level in bits 7-5
        INC     HL
        LD      (Glue_StarPtr),HL
        RLCA
        RLCA
        RLCA
        AND     7
        LD      (Glue_StarLvl),A
        LD      L,A
        LD      H,0
        PUSH    DE
        LD      DE,Glue_StarLut
        ADD     HL,DE
        LD      A,(HL)
        LD      (Glue_StarPix),A                ; palette index for this level
        LD      A,(Glue_StarLvl)
        SUB     2
        CP      4
        JR      NC,.steady                      ; only levels 2..5 shimmer
        LD      A,(Glue_StarCnt)
        AND     3
        JR      Z,.shim1
        CP      2
        JR      NZ,.steady
        LD      A,$FE                           ; shimmer entry B
        JR      .shimset
.shim1: LD      A,$E2                           ; shimmer entry A
.shimset: LD    (Glue_StarPix),A
.steady: POP    DE
        LD      H,B
        LD      L,C                             ; HL = azimuth, DE = altitude
        CALL    Glue_SkyProject                 ; HL = X, DE = Y
        JP      C,.next                         ; not in the field of view
        LD      (Glue_StarX),HL
        LD      (Glue_StarYY),DE
        LD      A,(Glue_StarPix)
        CALL    Glue_PlotPix                    ; the star itself
        LD      A,(Glue_StarLvl)
        CP      6
        JP      C,.next                         ; faint: one pixel
        DEC     A
        LD      E,A
        LD      D,0
        LD      HL,Glue_StarLut
        ADD     HL,DE
        LD      A,(HL)
        LD      (Glue_StarArm),A                ; arm colour = the colour of the level below
        LD      HL,(Glue_StarX)
        DEC     HL
        LD      DE,(Glue_StarYY)
        CALL    Glue_PlotArm
        LD      HL,(Glue_StarX)
        INC     HL
        LD      DE,(Glue_StarYY)
        CALL    Glue_PlotArm
        LD      HL,(Glue_StarX)
        LD      DE,(Glue_StarYY)
        DEC     DE
        CALL    Glue_PlotArm
        LD      HL,(Glue_StarX)
        LD      DE,(Glue_StarYY)
        INC     DE
        CALL    Glue_PlotArm
.next:  LD      A,(Glue_StarCnt)
        DEC     A
        LD      (Glue_StarCnt),A
        JP      NZ,.star
        JP      Renderer3D_UnmapLayer2          ; ROM back, interrupts on

Glue_PlotArm:
        LD      A,(Glue_StarArm)
        ; falls into Glue_PlotPix

; Glue_PlotPix. In: HL = X, DE = Y (signed 16 bit), A = palette index. Clips to X 0..319 and the rows above HORIZON.
; Keeps the mapped bank in Glue_StarBank ($FF = none yet). Interrupts must be off.
Glue_PlotPix:
        LD      (Glue_StarPix2),A
        LD      A,D
        OR      A
        RET     NZ                              ; above the screen
        LD      A,(Renderer3D_Horizon)          ; the horizon row (it moves with the pitch)
        CP      E
        RET     C                               ; below the horizon row: the terrain's
        RET     Z                               ; at the horizon row: the terrain's
        LD      A,E
        LD      (Glue_StarY),A
        LD      A,H
        OR      A
        JR      Z,.xok
        DEC     A
        RET     NZ                              ; left of the screen
        LD      A,L
        CP      64
        RET     NC                              ; right of the screen (X >= 320)
.xok:   LD      A,L
        AND     63
        LD      (Glue_StarColumn),A
        LD      A,L
        RLCA
        RLCA
        AND     3
        LD      B,A
        LD      A,H
        ADD     A,A
        ADD     A,A
        OR      B
        LD      B,A                             ; B = bank 0..4
        LD      A,(Glue_StarBank)
        CP      B
        JR      Z,.mapped
        LD      A,B
        LD      (Glue_StarBank),A
        LD      E,A
        CALL    Renderer3D_MapBank              ; clobbers AF, BC
.mapped:
        LD      A,(Glue_StarColumn)
        LD      H,A
        LD      A,(Glue_StarY)
        LD      L,A                             ; HL = column x 256 + row
        LD      A,(Glue_StarPix2)
        LD      (HL),A
        RET

; Glue_StarFade: the star colours fade in from the twilight sky. t = (Night - 16) x 2: 0 when the Sun is at -6 degrees,
; 32 from -12 degrees on. The five palette entries are rewritten only when t has changed (first call: always).
Glue_StarFade:
        LD      A,(Glue_Night)
        SUB     16
        JR      NC,.up
        XOR     A
.up:    ADD     A,A
        LD      C,A
        LD      A,(Glue_StarFadeT)
        CP      C
        RET     Z
        LD      A,C
        LD      (Glue_StarFadeT),A
        LD      HL,Glue_StarPal
        LD      B,7
.loop:  PUSH    BC
        LD      A,(HL)                          ; palette index
        LD      (Glue_StarIdx),A
        INC     HL
        PUSH    HL                              ; -> this colour (RRRGGGBB, blue bit 0)
        LD      D,H
        LD      E,L                             ; DE -> the star's own colour
        LD      HL,Glue_StarBg                  ; HL -> the twilight sky colour
        LD      A,(Glue_StarFadeT)
        LD      C,A
        CALL    Glue_MixColour                  ; Glue_ColOut = sky + (star - sky) x t / 32
        LD      A,(Glue_ColOut)
        LD      D,A
        LD      A,(Glue_ColOut+1)
        LD      E,A
        LD      A,(Glue_StarIdx)
        CALL    Glue_PutColour
        POP     HL
        INC     HL
        INC     HL                              ; next entry
        POP     BC
        DJNZ    .loop
        RET

Glue_StarBg:            DEFB    $2A,$00         ; a dim twilight blue: the colour the stars fade in from
Glue_StarFadeT:         DEFB    $FF             ; $FF = nothing written yet
Glue_StarIdx:           DEFB    0
Glue_StarLvl:           DEFB    0
Glue_StarArm:           DEFB    0
Glue_StarPix2:          DEFB    0
Glue_StarX:             DEFW    0
Glue_StarYY:            DEFW    0

; Glue_PutColour. In: A = Layer 2 palette index, D = RRRGGGBB, E = blue bit 0.
Glue_PutColour:
        LD      (Glue_PutIdx),A
        LD      BC,PALETTE_NEXTREG_SELECT
        DI
        LD      A,$43
        OUT     (C),A
        INC     B
        IN      A,(C)
        LD      (Glue_PalCtl),A                 ; save the control register
        LD      A,$10
        OUT     (C),A                           ; first Layer 2 palette, auto-increment
        DEC     B
        LD      A,$40
        OUT     (C),A
        INC     B
        IN      A,(C)
        LD      (Glue_PalIdx),A                 ; save the palette index
        DEC     B
        LD      A,$40
        OUT     (C),A
        INC     B
        LD      A,(Glue_PutIdx)
        OUT     (C),A                           ; entry to write
        DEC     B
        LD      A,$44
        OUT     (C),A
        INC     B
        LD      A,D
        OUT     (C),A
        LD      A,E
        OUT     (C),A                           ; blue bit 0
        DEC     B
        LD      A,$40
        OUT     (C),A
        INC     B
        LD      A,(Glue_PalIdx)
        OUT     (C),A                           ; restore the palette index
        DEC     B
        LD      A,$43
        OUT     (C),A
        INC     B
        LD      A,(Glue_PalCtl)
        OUT     (C),A                           ; restore the control register
        EI
        RET

Glue_StarPal:                                   ; palette index, RRRGGGBB, blue bit 0 (from the engine's white-star column)
        DEFB    $EE,$49,1
        DEFB    $EF,$92,0
        DEFB    $FA,$B6,0
        DEFB    $FB,$DB,1
        DEFB    $FD,$FF,1
        DEFB    $E2,$DB,1
        DEFB    $FE,$DB,1
Glue_StarLut:                                   ; catalogue level 0 (faint) .. 7 (bright) -> palette index
        DEFB    $EE,$EE,$EF,$EF,$FA,$FA,$FB,$FD


; ------------------------------------------------------------
; Planets (sky step 4): Glue_PlanetCheck (from Glue_SunUpdate) recalculates the five planets every GLUE_MOON_EVERY game
; minutes (and once at start-up): GEO_LAT > STAR_XYZ > STAR_ALTAZ, as the engine's own sky routine does. Glue_PlanetList holds
; altitude and azimuth (angle16) for Mercury .. Saturn. Drawn as a plus shape while it is dark (Sun below -6 degrees).
; Colours are existing palette entries: $FA grey, $FF white, $E0 red, $FB pale, $FC yellow.
; ------------------------------------------------------------
Glue_PlanetCheck:
        LD      A,(Glue_PlanetValid)
        OR      A
        JR      Z,.do
        LD      HL,(T_STATE)
        LD      DE,(Glue_PlanetT)
        OR      A
        SBC     HL,DE                           ; game minutes since the last planet update
        LD      DE,GLUE_MOON_EVERY
        OR      A
        SBC     HL,DE
        RET     C                               ; too soon
.do:    CALL    Glue_PlanetUpdate
        OR      A
        RET     NZ
        LD      HL,(T_STATE)
        LD      (Glue_PlanetT),HL
        LD      A,1
        LD      (Glue_PlanetValid),A
        RET

; Maps data page A over slot 6 for the call only. Out: A = 0 ok. Clobbers AF, BC, DE, HL, IX.
Glue_PlanetUpdate:
        LD      A,6
        LD      B,ENG_A_PAGE
        CALL    MMU_MapPage
        OR      A
        RET     NZ
        XOR     A
        LD      (Glue_PlanetK),A
.pl:    LD      A,(Glue_PlanetK)
        CALL    GEO_LAT                         ; HL = latitude, PG_TH = longitude
        EX      DE,HL
        LD      HL,(PG_TH)
        CALL    STAR_XYZ
        CALL    STAR_ALTAZ                      ; HL = altitude, SG_AZ = azimuth
        EX      DE,HL                           ; DE = altitude
        LD      A,(Glue_PlanetK)
        ADD     A,A
        ADD     A,A                             ; 4 bytes per planet
        LD      C,A
        LD      B,0
        LD      HL,Glue_PlanetList
        ADD     HL,BC
        LD      (HL),E
        INC     HL
        LD      (HL),D
        INC     HL
        LD      DE,(SG_AZ)
        LD      (HL),E
        INC     HL
        LD      (HL),D
        LD      HL,Glue_PlanetK
        INC     (HL)
        LD      A,(HL)
        CP      5
        JR      NZ,.pl
        CALL    MMU_RestorePage                 ; slot 6 back to the terrain
        XOR     A
        RET

; Draw the planets into the back buffer (after the stars, before the Moon and the Sun).
Glue_DrawPlanets:
        LD      A,(Glue_PlanetValid)
        OR      A
        RET     Z
        LD      HL,(Glue_SunAlt)
        LD      DE,60
        ADD     HL,DE
        BIT     7,H
        RET     Z                               ; daylight (Sun above -6 degrees): no planets
        LD      A,$FF
        LD      (Glue_StarBank),A
        XOR     A
        LD      (Glue_PlanetK),A
.pl:    LD      A,(Glue_PlanetK)
        LD      C,A
        LD      B,0
        LD      HL,Glue_PlanetCol
        ADD     HL,BC
        LD      A,(HL)
        LD      (Glue_StarArm),A                ; colour of the centre and the arms
        LD      A,C
        ADD     A,A
        ADD     A,A
        LD      E,A
        LD      D,0
        LD      HL,Glue_PlanetList
        ADD     HL,DE
        LD      E,(HL)
        INC     HL
        LD      D,(HL)                          ; DE = altitude
        INC     HL
        LD      C,(HL)
        INC     HL
        LD      B,(HL)                          ; BC = azimuth
        LD      H,B
        LD      L,C
        CALL    Glue_SkyProject                 ; HL = X, DE = Y
        JR      C,.next                         ; not in the field of view
        LD      (Glue_StarX),HL
        LD      (Glue_StarYY),DE
        LD      A,(Glue_StarArm)
        CALL    Glue_PlotPix                    ; the centre
        CALL    Glue_PlotPlus                   ; and the four arms
.next:  LD      HL,Glue_PlanetK
        INC     (HL)
        LD      A,(HL)
        CP      5
        JP      NZ,.pl
        JP      Renderer3D_UnmapLayer2          ; ROM back, interrupts on

; The four arms of a plus around Glue_StarX / Glue_StarYY in the colour Glue_StarArm.
Glue_PlotPlus:
        LD      HL,(Glue_StarX)
        DEC     HL
        LD      DE,(Glue_StarYY)
        CALL    Glue_PlotArm
        LD      HL,(Glue_StarX)
        INC     HL
        LD      DE,(Glue_StarYY)
        CALL    Glue_PlotArm
        LD      HL,(Glue_StarX)
        LD      DE,(Glue_StarYY)
        DEC     DE
        CALL    Glue_PlotArm
        LD      HL,(Glue_StarX)
        LD      DE,(Glue_StarYY)
        INC     DE
        JP      Glue_PlotArm

; Shimmer: called once per frame from Development_Idle. Every fourth frame, one of the two shimmer palette entries ($E2,
; $FE; the mid-brightness stars that use them are the ones that twinkle) gets a random brightness between about half and
; full of the star white, scaled by the twilight fade.
Glue_Twinkle:
        LD      A,(Glue_StarFadeT)
        OR      A
        RET     Z                               ; no stars yet
        INC     A
        RET     Z                               ; $FF: the palette has not been set yet
        LD      A,(Glue_TwinkleN)
        INC     A
        LD      (Glue_TwinkleN),A
        AND     3
        RET     NZ
        LD      A,R
        AND     15
        ADD     A,16                            ; 16..31
        LD      E,A
        LD      A,(Glue_StarFadeT)
        LD      D,A
        CALL    Glue_Scale32                    ; A = fade x random / 32
        LD      C,A
        LD      HL,Glue_StarBg
        LD      DE,Glue_StarWhite
        CALL    Glue_MixColour                  ; Glue_ColOut = sky + (white - sky) x C / 32
        LD      A,(Glue_ColOut)
        LD      D,A
        LD      A,(Glue_ColOut+1)
        LD      E,A
        LD      A,(Glue_TwinkleN)
        AND     4
        LD      A,$E2
        JR      Z,.go
        LD      A,$FE
.go:    JP      Glue_PutColour

; Key H: show or hide the text (the compass, Sun, clock and Moon lines). Called once per pass of Development_Idle.
Glue_TextKey:
        LD      BC,$BFFE
        IN      A,(C)
        CPL
        AND     16                              ; 16 = H is down
        LD      B,A
        LD      A,(Glue_TextPrev)
        CPL
        AND     B                               ; 16 = newly pressed
        LD      C,A
        LD      A,B
        LD      (Glue_TextPrev),A
        LD      A,C
        OR      A
        RET     Z                               ; no new press
        LD      A,(Glue_TextOff)
        XOR     1
        LD      (Glue_TextOff),A
        LD      A,1
        LD      (Development_Redraw),A          ; redraw to show or hide it
        RET

Glue_PlanetCol:         DEFB    $FA,$FF,$E0,$FB,$FC     ; Mercury .. Saturn
Glue_StarWhite:         DEFB    $DB,$01
Glue_PlanetValid:       DEFB    0
Glue_PlanetK:           DEFB    0
Glue_PlanetT:           DEFW    0
Glue_TwinkleN:          DEFB    0
Glue_TextOff:           DEFB    0               ; 1 = text hidden
Glue_TextPrev:          DEFB    0
Glue_PlanetList:        DEFS    20

Glue_StarValid:         DEFB    0
Glue_StarN:             DEFB    0               ; stars in the list that is drawn
Glue_StarJob:           DEFB    0               ; 1 = an update is running
Glue_StarPrep:          DEFB    0               ; 1 = the job has done its cache check
Glue_StarNew:           DEFB    0               ; stars written so far by the running job
Glue_StarChunk:         DEFB    0               ; catalogue stars left in this pass
Glue_StarT:             DEFW    0               ; game minute (T_STATE) the last job started
Glue_StarColDone:       DEFB    0
Glue_StarSrc:           DEFW    0
Glue_StarAttrP:         DEFW    0
Glue_StarDst:           DEFW    0
Glue_StarLeft:          DEFW    0
Glue_StarPtr:           DEFW    0
Glue_StarCnt:           DEFB    0
Glue_StarBank:          DEFB    0
Glue_StarY:             DEFB    0
Glue_StarColumn:        DEFB    0
Glue_StarPix:           DEFB    0
Glue_PutIdx:            DEFB    0
Glue_StarList:          DEFS    GLUE_STAR_MAX * 5


        IF DEBUG_TEXT
; ------------------------------------------------------------
; Debug text: "Moon alt 12.3 ill 8" (the Moon's altitude in degrees, its illuminated eighths 0..8), from the 10-minute cache.
; ------------------------------------------------------------
Development_DrawMoon:
        LD      A,DEVELOPMENT_TEXT_COLOUR
        CALL    Font_SetColour
        LD      HL,4
        LD      C,104
        CALL    Font_SetPosition
        LD      HL,Development_Text_Moon
        CALL    Font_PrintString
        LD      HL,(Glue_MoonAlt)
        BIT     7,H
        JR      Z,.pos
        LD      A,L
        CPL
        LD      L,A
        LD      A,H
        CPL
        LD      H,A
        INC     HL                              ; magnitude
        PUSH    HL
        LD      HL,Development_Text_Minus
        CALL    Font_PrintString
        POP     HL
.pos:   CALL    Font_PrintTenths
        LD      HL,Development_Text_Ill
        CALL    Font_PrintString
        LD      A,(Glue_MoonIllum)
        LD      L,A
        LD      H,0
        CALL    Font_PrintNumber
        LD      HL,Development_Text_Az
        CALL    Font_PrintString
        LD      HL,(Glue_MoonAz)
        JP      Font_PrintTenths

Development_Text_Moon:
        DEFB    "Moon alt ",0
Development_Text_Ill:
        DEFB    " ill ",0
        ENDIF

Glue_LineKey:           DEFB    $FF,$FF,$FF,$FF,$FF     ; phase A, phase B, t, Moon, glare of the line colours on screen
Glue_Moon:              DEFB    0
Glue_LineG:             DEFB    0
Glue_LineBuf:           DEFS    16                      ; the eight line colours (2 bytes each)

; ------------------------------------------------------------
; Slope light (merge step 11).
; Terrain_CellSlope (terrain_world.asm) jumps here. D = (wE * (h10 - h00) + wN * (h01 - h00)) / 64 in dm, signed;
; a slope that descends toward the light is brighter. Glue_SlopeWeights sets wE and wN once per game minute:
;   light = the Sun, or the Moon when the Sun is below -6 degrees and the Moon is up;
;   wE = -sin(az) * cos(el) * 90,  wN = -cos(az) * cos(el) * 90  (signed bytes; el below the horizon counts as 0).
; For a Sun in the north-west at the horizon wE = +63, wN = -63: the old h10 - h01.
; ------------------------------------------------------------

; Out: HL = D.  Clobbers AF, BC, DE, HL.
Glue_Slope:
        LD      HL,(Terrain_H10)
        LD      DE,(Terrain_H00)
        OR      A
        SBC     HL,DE                           ; east gradient
        LD      A,(Glue_LightWE)
        CALL    Glue_ScaleGrad
        PUSH    HL
        LD      HL,(Terrain_H01)
        LD      DE,(Terrain_H00)
        OR      A
        SBC     HL,DE                           ; north gradient
        LD      A,(Glue_LightWN)
        CALL    Glue_ScaleGrad
        POP     DE
        ADD     HL,DE
        RET

; HL = signed gradient (dm), A = signed weight (-90..90).  Out: HL = HL * A / 64 (toward zero), |HL| limited to 511 first.
Glue_ScaleGrad:
        LD      C,0                             ; bit 0 of C = result negative
        LD      B,A
        BIT     7,A
        JR      Z,.wp
        NEG
        LD      B,A                             ; B = |w|
        INC     C
.wp:    BIT     7,H
        JR      Z,.gp
        LD      A,L
        CPL
        LD      L,A
        LD      A,H
        CPL
        LD      H,A
        INC     HL                              ; |g|
        INC     C
.gp:    LD      A,H
        CP      2
        JR      C,.ok
        LD      HL,511
.ok:    LD      D,L
        LD      E,B
        MUL     D,E                             ; DE = low byte * |w|
        BIT     0,H
        JR      Z,.nohi
        LD      A,D
        ADD     A,B
        LD      D,A                             ; + |w| * 256 when |g| >= 256
.nohi:  EX      DE,HL                           ; HL = |g| * |w| (at most 45990)
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L
        SRL     H
        RR      L                               ; / 64
        BIT     0,C
        RET     Z
        LD      A,L
        CPL
        LD      L,A
        LD      A,H
        CPL
        LD      H,A
        INC     HL
        RET

; Glue_SlopeWeights and Glue_ToWeight are in page 44: glue_cold.asm.
Glue_LightWE:           DEFB    63              ; the old north-west Sun until the first Glue_SlopeWeights
Glue_LightWN:           DEFB    -63
Glue_SlopeAz:           DEFW    0
Glue_SlopeEl:           DEFW    0
Glue_SlopeCos:          DEFW    0
Glue_MoonAz16:          DEFW    0

; The line colour for every fill colour the renderer can produce (index = fill colour):
; $00..$9F (light levels 0..4): MESH_LINE_FIRST + ramp entry / 4;  $A0 and up (haze levels, marks): the colour itself.
        ALIGN   256
Glue_LineTab:
        DEFB    $E4,$E4,$E4,$E4,$E5,$E5,$E5,$E5,$E6,$E6,$E6,$E6,$E7,$E7,$E7,$E7
        DEFB    $E8,$E8,$E8,$E8,$E9,$E9,$E9,$E9,$EA,$EA,$EA,$EA,$EB,$EB,$EB,$EB
        DEFB    $E4,$E4,$E4,$E4,$E5,$E5,$E5,$E5,$E6,$E6,$E6,$E6,$E7,$E7,$E7,$E7
        DEFB    $E8,$E8,$E8,$E8,$E9,$E9,$E9,$E9,$EA,$EA,$EA,$EA,$EB,$EB,$EB,$EB
        DEFB    $E4,$E4,$E4,$E4,$E5,$E5,$E5,$E5,$E6,$E6,$E6,$E6,$E7,$E7,$E7,$E7
        DEFB    $E8,$E8,$E8,$E8,$E9,$E9,$E9,$E9,$EA,$EA,$EA,$EA,$EB,$EB,$EB,$EB
        DEFB    $E4,$E4,$E4,$E4,$E5,$E5,$E5,$E5,$E6,$E6,$E6,$E6,$E7,$E7,$E7,$E7
        DEFB    $E8,$E8,$E8,$E8,$E9,$E9,$E9,$E9,$EA,$EA,$EA,$EA,$EB,$EB,$EB,$EB
        DEFB    $E4,$E4,$E4,$E4,$E5,$E5,$E5,$E5,$E6,$E6,$E6,$E6,$E7,$E7,$E7,$E7
        DEFB    $E8,$E8,$E8,$E8,$E9,$E9,$E9,$E9,$EA,$EA,$EA,$EA,$EB,$EB,$EB,$EB
        DEFB    $A0,$A1,$A2,$A3,$A4,$A5,$A6,$A7,$A8,$A9,$AA,$AB,$AC,$AD,$AE,$AF
        DEFB    $B0,$B1,$B2,$B3,$B4,$B5,$B6,$B7,$B8,$B9,$BA,$BB,$BC,$BD,$BE,$BF
        DEFB    $C0,$C1,$C2,$C3,$C4,$C5,$C6,$C7,$C8,$C9,$CA,$CB,$CC,$CD,$CE,$CF
        DEFB    $D0,$D1,$D2,$D3,$D4,$D5,$D6,$D7,$D8,$D9,$DA,$DB,$DC,$DD,$DE,$DF
        DEFB    $E0,$E1,$E2,$E3,$E4,$E5,$E6,$E7,$E8,$E9,$EA,$EB,$EC,$ED,$EE,$EF
        DEFB    $F0,$F1,$F2,$F3,$F4,$F5,$F6,$F7,$F8,$F9,$FA,$FB,$FC,$FD,$FE,$FF
        ASSERT (Glue_LineTab & 255) == 0, "Glue_LineTab must sit on a 256-byte boundary"
